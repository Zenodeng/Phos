import AppKit
import Foundation

/// A parsed batch is reconciled with the disk catalogue only on the main actor.
/// Never use the popover's snapshot for an asynchronous import.
enum WorkspacePresetImport {
    enum Conflict { case keepBoth, skip, replace }
    struct Input: Hashable { let url: URL; let group: String }
    struct Batch {
        var presets: [Preset] = []
        var failed: [Input] = []
        var details: [String] = []
        mutating func fail(_ item: Input, _ reason: String) {
            failed.append(item)
            details.append("\(item.url.path) — \(reason)")
        }
    }
    struct Change {
        let before, after: [Preset]
        let groupsBefore, groupsAfter: [String]
    }
    struct Status {
        var running = false
        var message = ""
        var details = ""
        var failed: [Input] = []
        var previous: Change?
    }
    struct Result {
        var presets: [Preset]
        var added = 0, replaced = 0, skipped = 0, warnings = 0
        var conflicts: [String] = []
        var groups = Set<String>()
        var lastID: UUID?
    }

    static func parse(_ roots: [Input]) -> Batch {
        let fm = FileManager.default
        var result = Batch()
        var items: [Input] = []
        var seen = Set<String>()
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.url.path, isDirectory: &isDir) else {
                result.fail(root, L10n.tr("文件不存在或无法访问"))
                continue
            }
            if isDir.boolValue {
                let start = items.count
                if let en = fm.enumerator(at: root.url, includingPropertiesForKeys: [.isRegularFileKey],
                                          options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                          errorHandler: { url, error in
                    result.fail(Input(url: url, group: root.group), error.localizedDescription)
                    return true
                }) {
                    for case let file as URL in en where file.pathExtension.lowercased() == "xmp" {
                        items.append(Input(url: file, group: file.deletingLastPathComponent().lastPathComponent))
                    }
                }
                if items.count == start { result.fail(root, L10n.tr("未找到任何 .xmp 文件")) }
            } else if root.url.pathExtension.lowercased() == "xmp" {
                items.append(root)
            } else { result.fail(root, L10n.tr("请选择 XMP 预设或文件夹")) }
        }
        for item in items.sorted(by: { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }) {
            guard seen.insert(item.url.standardizedFileURL.path).inserted else { continue }
            do {
                if let size = try item.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 8 * 1024 * 1024 {
                    result.fail(item, L10n.tr("文件超过 8 MB"))
                    continue
                }
                let data = try Data(contentsOf: item.url, options: .mappedIfSafe)
                guard let preset = XMPSidecar.parsePreset(data: data, fallbackName: item.url.deletingPathExtension().lastPathComponent,
                                                         defaultGroup: item.group) else {
                    result.fail(item, L10n.tr("XMP 损坏或不含可识别的调色参数"))
                    continue
                }
                result.presets.append(preset)
            } catch { result.fail(item, error.localizedDescription) }
        }
        return result
    }

    static func merge(_ incoming: [Preset], into existing: [Preset], conflict: Conflict) -> Result {
        var r = Result(presets: existing)
        var index = [String: Int]()
        var identifiers = Set(existing.map(\.id))
        func key(_ value: Preset) -> String { value.group + "\u{0}" + value.name }
        for (i, preset) in existing.enumerated() {
            if !preset.builtin { index[key(preset)] = i }
        }
        for source in incoming {
            var preset = source
            var replace: Int?
            if let i = index[key(source)] {
                r.conflicts.append(source.group.isEmpty ? source.name : "\(source.group) / \(source.name)")
                switch conflict {
                case .skip: r.skipped += 1; continue
                case .replace: replace = i
                case .keepBoth:
                    var number = 2
                    repeat {
                        let suffix = " (\(number))"
                        preset.name = String(source.name.prefix(max(0, 120 - suffix.count))) + suffix
                        number += 1
                    } while index[key(preset)] != nil
                }
            }
            if let replace {
                preset.id = r.presets[replace].id
                r.presets[replace] = preset
                r.replaced += 1
            } else {
                if identifiers.contains(preset.id) { preset.id = UUID() }
                identifiers.insert(preset.id)
                index[key(preset)] = r.presets.count
                r.presets.append(preset)
                r.added += 1
            }
            if !preset.group.isEmpty { r.groups.insert(preset.group) }
            if !preset.importWarnings.isEmpty { r.warnings += 1 }
            r.lastID = preset.id
        }
        return r
    }
}

extension AppState {
    func importPresetFiles(_ inputs: [WorkspacePresetImport.Input]) {
        guard !presetImport.running, !inputs.isEmpty else { return }
        presetImport.running = true
        presetImport.message = L10n.tr("正在读取 XMP 预设…")
        Task { [weak self] in
            let batch = await Task.detached(priority: .userInitiated) { WorkspacePresetImport.parse(inputs) }.value
            guard let self else { return }
            self.finishPresetImport(batch)
        }
    }

    private func finishPresetImport(_ batch: WorkspacePresetImport.Batch) {
        defer {
            presetImport.running = false
            inspectorUI.showPresets = true
        }
        presetImport.failed = batch.failed
        presetImport.details = batch.details.joined(separator: "\n")
        let original = loadPresets()
        var output = WorkspacePresetImport.merge(batch.presets, into: original, conflict: .keepBoth)
        if !output.conflicts.isEmpty {
            let alert = NSAlert()
            alert.messageText = String(format: L10n.tr("发现 %d 个同组同名预设"), output.conflicts.count)
            alert.informativeText = output.conflicts.prefix(6).joined(separator: "\n")
                + (output.conflicts.count > 6 ? "\n…" : "")
                + "\n\n" + L10n.tr("保留两份会给新预设加序号。所选处理方式适用于本次全部冲突。")
            alert.addButton(withTitle: L10n.tr("保留两份"))
            alert.addButton(withTitle: L10n.tr("跳过同名"))
            alert.addButton(withTitle: L10n.tr("替换同名")).hasDestructiveAction = true
            alert.addButton(withTitle: L10n.tr("取消")).keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn: break
            case .alertSecondButtonReturn:
                output = WorkspacePresetImport.merge(batch.presets, into: original, conflict: .skip)
            case .alertThirdButtonReturn:
                output = WorkspacePresetImport.merge(batch.presets, into: original, conflict: .replace)
            default:
                presetImport.message = L10n.tr("已取消导入")
                return
            }
        }
        if output.added + output.replaced > 0 {
            guard loadPresets() == original, savePresets(output.presets) else {
                presetImport.message = L10n.tr("预设库已变更或无法保存，请重新载入后重试。")
                return
            }
            let before = WorkspacePresetGroupStore.load()
            let after = WorkspacePresetGroupStore.save(before + Array(output.groups))
            presetImport.previous = .init(before: original, after: output.presets, groupsBefore: before, groupsAfter: after)
        }
        presetImport.message = String(format: L10n.tr("新增 %d，替换 %d，跳过 %d，失败 %d"), output.added, output.replaced, output.skipped, batch.failed.count)
        if output.warnings > 0 {
            presetImport.message += String(format: L10n.tr("，%d 个含配置文件提醒"), output.warnings)
        }
    }

    @discardableResult
    func undoPresetImport() -> Bool {
        guard !presetImport.running, let change = presetImport.previous else { return false }
        guard loadPresets() == change.after else {
            presetImport.message = L10n.tr("预设库已更改，为保留后续编辑，无法撤回此次导入。")
            presetImport.previous = nil
            return false
        }
        guard savePresets(change.before) else { return false }
        if WorkspacePresetGroupStore.load() == change.groupsAfter { _ = WorkspacePresetGroupStore.save(change.groupsBefore) }
        presetImport.previous = nil
        presetImport.message = L10n.tr("已撤回上次预设导入")
        return true
    }
}
