import SwiftUI
import ImageIO
import CoreImage
import UniformTypeIdentifiers

struct WorkspaceInspector: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @ObservedObject private var ui: WorkspaceInspectorState
    @State private var confirmReset = false
    init(state: AppState) { self.state = state; ui = state.inspectorUI }
    var body: some View {
        VStack(spacing:0) {
            VStack(spacing:5) {
                HStack {
                    Text(L10n.tr(state.showBefore ? "原图" : state.cropMode ? "裁剪参考" : "调整后"))
                    Spacer()
                    if state.previewing { ProgressView().controlSize(.mini) }
                    Text(L10n.tr("RGB")).monospaced()
                }.font(.system(size:10,weight:.medium)).foregroundStyle(WorkspaceTokens.secondaryText)
                HistogramView(bins:state.hist).frame(height:46)
                    .accessibilityLabel(L10n.tr("当前照片 RGB 直方图"))
            }.padding(.horizontal,12).padding(.top,12).padding(.bottom,10)
            HStack(spacing:4) {
                Button { state.parameterEdits.finishCurrent(); state.nativeAITab = .edit; state.showNativeAI = true } label: {
                    Label(L10n.tr("AI 修图"),systemImage:"sparkles").font(.system(size:11))
                }.buttonStyle(WorkspaceButtonStyle()).disabled(state.source == nil).help(L10n.tr("用本地模型调整照片 (A / ⇧⌘A)"))
                Spacer()
                Button { state.parameterEdits.invalidate(); confirmReset = true } label: {
                    Image(systemName:"arrow.counterclockwise").font(.system(size:12)).frame(width:18,height:18)
                }.buttonStyle(WorkspaceButtonStyle()).disabled(state.source == nil).help(L10n.tr("恢复所有默认参数")).accessibilityLabel(L10n.tr("恢复所有默认参数"))
                Button { state.parameterEdits.finishCurrent(); ui.showPresets.toggle() } label: {
                    Label(L10n.tr("预设"),systemImage:"square.grid.2x2").font(.system(size:11)).frame(height:18)
                }.buttonStyle(WorkspaceButtonStyle(selected:ui.showPresets)).help(L10n.tr("浏览预设"))
                    .popover(isPresented:$ui.showPresets,arrowEdge:.leading) {
                        WorkspacePresetBrowser().environmentObject(state)
                    }
                Button { ui.showInformation.toggle() } label: {
                    Image(systemName:"info.circle").font(.system(size:13)).frame(width:18,height:18)
                }.buttonStyle(WorkspaceButtonStyle(selected:ui.showInformation)).help(L10n.tr("照片信息 (I)")).accessibilityLabel(L10n.tr("照片信息 (I)"))
                    .popover(isPresented:$ui.showInformation,arrowEdge:.leading) {
                        WorkspacePhotoInformation().environmentObject(state)
                    }
            }.padding(.horizontal,10).frame(height:36)
            Divider()
            InspectorPane(transparent:true,ui:ui).disabled(state.source == nil)
        }.environmentObject(ui)
            .alert(L10n.tr("恢复所有默认参数？"),isPresented:$confirmReset) {
                Button(L10n.tr("取消"),role:.cancel) {}
                Button(L10n.tr("恢复默认"),role:.destructive) { state.selectedMask = nil; state.commit(EditParams()) }
            } message: { Text(L10n.tr("此操作可撤销，原始照片不会改变。")) }
    }
}

struct WorkspacePresetCatalog {
    let presets:[Preset]
    let error:String?
    static func load(_ url:URL, fallback:[Preset]) -> Self {
        guard FileManager.default.fileExists(atPath:url.path) else { return Self(presets:fallback,error:nil) }
        do { return Self(presets:try JSONDecoder().decode([Preset].self,from:Data(contentsOf:url)),error:nil) }
        catch { return Self(presets:fallback,error:"预设文件无法读取，已保留原文件。可使用内置预设。") }
    }
}

enum PresetCollection: String, CaseIterable { case all = "全部", builtin = "内置", personal = "我的预设" }

enum WorkspacePresetGroupStore {
    static let key = "phos.presets.customGroups.v1"

    private static func normalize(_ name: String) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
    }

    static func load(defaults: UserDefaults = .standard) -> [String] {
        deduplicatedSorted(defaults.stringArray(forKey: key) ?? [])
    }

    @discardableResult
    static func save(_ groups: [String], defaults: UserDefaults = .standard) -> [String] {
        let normalized = deduplicatedSorted(groups)
        defaults.set(normalized, forKey: key)
        return normalized
    }

    @discardableResult
    static func add(_ name: String, defaults: UserDefaults = .standard) -> [String] {
        let clean = normalize(name)
        guard !clean.isEmpty else { return load(defaults: defaults) }
        var existing = load(defaults: defaults)
        existing.append(clean)
        return save(existing, defaults: defaults)
    }

    @discardableResult
    static func rename(from oldName: String, to newName: String, defaults: UserDefaults = .standard) -> [String] {
        let cleanOld = normalize(oldName)
        let cleanNew = normalize(newName)
        var existing = load(defaults: defaults).filter { $0 != cleanOld }
        if !cleanNew.isEmpty { existing.append(cleanNew) }
        return save(existing, defaults: defaults)
    }

    @discardableResult
    static func remove(_ name: String, defaults: UserDefaults = .standard) -> [String] {
        let clean = normalize(name)
        return save(load(defaults: defaults).filter { $0 != clean }, defaults: defaults)
    }

    static func mergedGroups(presets: [Preset], customGroups: [String]) -> [String] {
        deduplicatedSorted(presets.filter { !$0.builtin }.map(\.group) + customGroups)
    }

    private static func deduplicatedSorted(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let clean = normalize(item)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            result.append(clean)
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

enum WorkspacePresetPolicy {
    struct Section: Identifiable {
        let key: String
        let title: String
        let isCustomGroup: Bool
        let presets: [Preset]
        var id: String { key }
    }

    static func groups(in presets: [Preset]) -> [String] {
        let seen = Set(presets.map(\.group).filter { !$0.isEmpty })
        return seen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func sortKey(for preset: Preset) -> String {
        preset.builtin ? L10n.tr(preset.name) : preset.name
    }

    static func sorted(_ presets: [Preset]) -> [Preset] {
        // 保留内置预设的固定顺序（确保快捷预设 1/2/3 与 TourBox / 键盘快捷键始终对应「通透 / 黑白 / 提亮暗部」），
        // 仅对自定义与导入的 XMP 预设按本地化自然名称排序。
        let builtins = presets.filter(\.builtin)
        let customs = presets.filter { !$0.builtin }.sorted { a, b in
            let ka = sortKey(for: a), kb = sortKey(for: b)
            let ord = ka.localizedStandardCompare(kb)
            if ord != .orderedSame { return ord == .orderedAscending }
            return a.id.uuidString < b.id.uuidString
        }
        return builtins + customs
    }

    static func filtered(_ presets:[Preset], query:String, collection:PresetCollection, group: String = "") -> [Preset] {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = presets.filter { preset in
            let colOK = (collection == .all || (preset.builtin ? collection == .builtin : collection == .personal))
            let grpOK = group.isEmpty || preset.group == group
            let qOK = q.isEmpty
                || preset.name.localizedStandardContains(q)
                || preset.group.localizedStandardContains(q)
                || (preset.builtin && L10n.tr(preset.name).localizedStandardContains(q))
            return colOK && grpOK && qOK
        }
        return sorted(matches)
    }

    static func sections(for presets: [Preset], customGroups: [String] = [], includeEmptyGroups: Bool = false) -> [Section] {
        let builtins = sorted(presets.filter(\.builtin))
        let customs = presets.filter { !$0.builtin }
        var out: [Section] = []
        if !builtins.isEmpty {
            out.append(Section(key: "__builtin__", title: L10n.tr("内置预设"), isCustomGroup: false, presets: builtins))
        }
        let groupNames = includeEmptyGroups
            ? WorkspacePresetGroupStore.mergedGroups(presets: customs, customGroups: customGroups)
            : Set(customs.map(\.group).filter { !$0.isEmpty })
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for g in groupNames {
            let items = sorted(customs.filter { $0.group == g })
            if includeEmptyGroups || !items.isEmpty {
                out.append(Section(key: "grp:\(g)", title: g, isCustomGroup: true, presets: items))
            }
        }
        let ungrouped = sorted(customs.filter { $0.group.isEmpty })
        if !ungrouped.isEmpty {
            out.append(Section(key: "__ungrouped__", title: L10n.tr("未分组"), isCustomGroup: false, presets: ungrouped))
        }
        return out
    }
}

private struct PresetGroupPrompt: Identifiable {
    enum Mode {
        case createEmptyGroup, createForPreset(UUID), renameGroup(String)
        var title: String {
            switch self {
            case .createEmptyGroup, .createForPreset: return L10n.tr("新建分组")
            case .renameGroup: return L10n.tr("重命名分组")
            }
        }
    }
    let id = UUID()
    let mode: Mode
    var initialText: String
}

struct WorkspacePresetBrowser: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var name = ""
    @State private var catalogError: String?
    @State private var importNote: String?
    @State private var collection: PresetCollection = .all
    @State private var selectedGroup: String = ""
    @State private var presets: [Preset] = []
    @State private var customGroups: [String] = WorkspacePresetGroupStore.load()
    @State private var saveTargetGroup: String? = nil
    @State private var selection: UUID?
    @State private var hoveredID: UUID?
    @State private var amount: Double = 1.0
    @State private var preserveWBAndExposure: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var renamingPreset: Preset? = nil
    @State private var renameDraft: String = ""
    @State private var collapsedGroups: Set<String> = []
    @State private var groupPrompt: PresetGroupPrompt? = nil
    @State private var groupDraft: String = ""
    private var selected: Preset? { presets.first { $0.id == selection } }
    private var activePreviewTarget: Preset? { presets.first { $0.id == (hoveredID ?? selection) } }
    private var allGroups: [String] { WorkspacePresetGroupStore.mergedGroups(presets: presets, customGroups: customGroups) }
    private var shown: [Preset] { WorkspacePresetPolicy.filtered(presets, query:query, collection:collection, group:selectedGroup) }
    private var useSectionedLayout: Bool {
        selectedGroup.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var resolvedSaveGroupValue: String {
        if let target = saveTargetGroup { return target }
        return selectedGroup.isEmpty ? L10n.tr("我的预设") : selectedGroup
    }
    private var resolvedSaveGroupTitle: String {
        if let target = saveTargetGroup {
            return target.isEmpty ? L10n.tr("未分组") : target
        }
        return selectedGroup.isEmpty ? L10n.tr("默认分组") : selectedGroup
    }
    private func chipFill(_ active: Bool) -> Color {
        active ? WorkspaceTokens.accent.opacity(0.18) : Color.primary.opacity(0.06)
    }
    private func chipBorder(_ active: Bool) -> Color {
        active ? WorkspaceTokens.accent.opacity(0.45) : Color.primary.opacity(0.10)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(L10n.tr("预设")).font(.system(size:16,weight:.semibold))
                Spacer()
                Button(L10n.tr("导入 LR .xmp / 文件夹…")) { importLRPresets() }
                    .controlSize(.small)
                Button(L10n.tr("完成")) {
                    s.previewPresetLive(nil)
                    dismiss()
                }.keyboardShortcut(.cancelAction)
            }
            Picker(L10n.tr("集合"),selection:$collection) { ForEach(PresetCollection.allCases,id:\.self) { Text(L10n.tr($0.rawValue)).tag($0) } }.pickerStyle(.segmented)
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Button {
                            selectedGroup = ""
                        } label: {
                            Text(L10n.tr("全部分组"))
                                .font(.system(size: 11, weight: selectedGroup.isEmpty ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(chipFill(selectedGroup.isEmpty), in: Capsule())
                                .overlay(Capsule().stroke(chipBorder(selectedGroup.isEmpty), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)

                        ForEach(allGroups, id: \.self) { grp in
                            let count = presets.filter { !$0.builtin && $0.group == grp }.count
                            let active = selectedGroup == grp
                            Button {
                                selectedGroup = active ? "" : grp
                            } label: {
                                Text("\(grp) (\(count))")
                                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(chipFill(active), in: Capsule())
                                    .overlay(Capsule().stroke(chipBorder(active), lineWidth: 0.5))
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(L10n.tr("导入 .xmp 到此分组…")) {
                                    importLRPresets(targetGroup: grp)
                                }
                                Button(L10n.tr("重命名分组…")) {
                                    groupDraft = grp
                                    groupPrompt = PresetGroupPrompt(mode: .renameGroup(grp), initialText: grp)
                                }
                                Divider()
                                Button(L10n.tr("解散分组（保留预设）")) { dissolveGroup(grp) }
                                Button(L10n.tr("删除整组及预设"), role: .destructive) { deleteGroup(grp) }
                            }
                        }
                    }
                }
                Button {
                    groupDraft = ""
                    groupPrompt = PresetGroupPrompt(mode: .createEmptyGroup, initialText: "")
                } label: {
                    Label(L10n.tr("+ 分组"), systemImage: "folder.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(chipFill(false), in: Capsule())
                        .overlay(Capsule().stroke(chipBorder(false), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("新建预设分组"))
            }
            TextField(L10n.tr("搜索预设或分组（支持拖入 .xmp 文件/文件夹）"),text:$query).textFieldStyle(.roundedBorder)
            if let catalogError { Label(L10n.tr(catalogError),systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
            if let importNote { Text(importNote).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal:false,vertical:true) }
            if let target = activePreviewTarget, !target.importWarnings.isEmpty {
                Label(target.importWarnings.joined(separator: "；"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(spacing:3) {
                    if useSectionedLayout {
                        let sections = WorkspacePresetPolicy.sections(
                            for: shown,
                            customGroups: customGroups,
                            includeEmptyGroups: collection != .builtin
                        )
                        if sections.isEmpty {
                            Text(L10n.tr("没有匹配的预设")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).padding(.vertical,36)
                        } else {
                            ForEach(sections) { section in
                                sectionHeader(section)
                                if !collapsedGroups.contains(section.key) {
                                    if section.presets.isEmpty {
                                        Text(L10n.tr("暂无预设，可右键预设移入或直接保存至此"))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 22)
                                            .padding(.vertical, 6)
                                    } else {
                                        ForEach(section.presets) { preset in
                                            presetRow(preset)
                                        }
                                    }
                                }
                            }
                        }
                    } else if shown.isEmpty {
                        if !selectedGroup.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            VStack(spacing: 8) {
                                Text(L10n.tr("暂无预设，可右键预设移入或直接保存至此"))
                                    .font(.caption)
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                    .multilineTextAlignment(.center)
                                Button(L10n.tr("导入 .xmp 到此分组…")) {
                                    importLRPresets(targetGroup: selectedGroup)
                                }
                                .controlSize(.small)
                            }
                            .padding(.vertical, 28)
                            .padding(.horizontal, 12)
                        } else {
                            Text(L10n.tr("没有匹配的预设")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).padding(.vertical,36)
                        }
                    } else {
                        ForEach(shown) { preset in
                            presetRow(preset)
                        }
                    }
                }
            }.frame(height:252)

            HStack(spacing: 8) {
                Text(L10n.tr("预设强度"))
                    .font(.system(size: 11)).foregroundStyle(WorkspaceTokens.secondaryText)
                Slider(value: $amount, in: 0...2.0, step: 0.05) { _ in }
                    .controlSize(.small)
                    .onChange(of: amount) { _, _ in refreshPreview() }
                Text("\(Int((amount * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 42, alignment: .trailing)
            }
            Toggle(L10n.tr("保留当前白平衡与曝光"), isOn: $preserveWBAndExposure)
                .font(.system(size: 11))
                .toggleStyle(.checkbox)
                .onChange(of: preserveWBAndExposure) { _, _ in refreshPreview() }
            HStack(spacing: 6) {
                TextField(L10n.tr("保存当前调整为新预设"),text:$name).textFieldStyle(.roundedBorder)
                Menu {
                    Button {
                        saveTargetGroup = nil
                    } label: {
                        if saveTargetGroup == nil { Label(L10n.tr("默认分组"), systemImage: "checkmark") }
                        else { Text(L10n.tr("默认分组")) }
                    }
                    Button {
                        saveTargetGroup = ""
                    } label: {
                        if saveTargetGroup == "" { Label(L10n.tr("未分组"), systemImage: "checkmark") }
                        else { Text(L10n.tr("未分组")) }
                    }
                    if !allGroups.isEmpty { Divider() }
                    ForEach(allGroups, id: \.self) { grp in
                        Button {
                            saveTargetGroup = grp
                        } label: {
                            if saveTargetGroup == grp { Label(grp, systemImage: "checkmark") }
                            else { Text(grp) }
                        }
                    }
                    Divider()
                    Button(L10n.tr("新建分组…")) {
                        groupDraft = ""
                        groupPrompt = PresetGroupPrompt(mode: .createEmptyGroup, initialText: "")
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                            .font(.system(size: 10))
                        Text(resolvedSaveGroupTitle)
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(chipFill(false), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(chipBorder(false), lineWidth: 0.5))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help(L10n.tr("选择保存到的预设分组"))

                Button(L10n.tr("保存")) {
                    let grp = resolvedSaveGroupValue
                    let cleanName = String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(120))
                    let preset = Preset(name: cleanName, params: s.params, group: grp)
                    if s.savePresets(presets+[preset]) {
                        presets.append(preset)
                        if !grp.isEmpty {
                            customGroups = WorkspacePresetGroupStore.add(grp)
                            collapsedGroups.remove("grp:\(grp)")
                        }
                        name = ""
                        catalogError = nil
                    }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || s.source == nil || catalogError != nil)
            }
            HStack { Text(L10n.tr("悬停或点选直接预览主图，双击套用")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText); Spacer()
                Button(L10n.tr("取消"),role:.cancel) {
                    s.previewPresetLive(nil)
                    dismiss()
                }
                Button(L10n.tr("应用预设")) {
                    if let selected { applyPreset(selected) }
                }
                    .buttonStyle(WorkspaceButtonStyle(prominent:true)).keyboardShortcut(.defaultAction).disabled(selected == nil || s.source == nil || s.syncRunning)
            }
        }.padding(16).frame(width:340).workspaceGlassPanel()
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isDropTargeted ? WorkspaceTokens.accent : .clear, lineWidth: 2)
                    .padding(2)
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDroppedProviders(providers)
                return true
            }
            .onAppear { load() }
            .onDisappear { s.previewPresetLive(nil) }
            .onChange(of:s.current?.id) { _, _ in refreshPreview() }
            .onChange(of: selectedGroup) { _, next in
                if !next.isEmpty { saveTargetGroup = next }
            }
            .sheet(item: $renamingPreset) { target in
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("重命名预设")).font(.headline)
                    TextField(L10n.tr("预设名称"), text: $renameDraft).textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button(L10n.tr("取消"), role: .cancel) { renamingPreset = nil }
                        Button(L10n.tr("保存")) {
                            let clean = String(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
                            if !clean.isEmpty, let idx = presets.firstIndex(where: { $0.id == target.id }) {
                                presets[idx].name = clean
                                _ = s.savePresets(presets)
                            }
                            renamingPreset = nil
                        }.buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
                .frame(width: 280)
            }
            .sheet(item: $groupPrompt) { prompt in
                VStack(alignment: .leading, spacing: 10) {
                    Text(prompt.mode.title).font(.headline)
                    TextField(L10n.tr("分组名称"), text: $groupDraft).textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button(L10n.tr("取消"), role: .cancel) { groupPrompt = nil }
                        Button(L10n.tr("确定")) {
                            applyGroupPrompt(prompt, name: groupDraft)
                            groupPrompt = nil
                        }.buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .disabled(groupDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
                .frame(width: 280)
            }
    }

    @ViewBuilder
    private func sectionHeader(_ section: WorkspacePresetPolicy.Section) -> some View {
        let collapsed = collapsedGroups.contains(section.key)
        HStack(spacing: 4) {
            Button {
                if collapsed { collapsedGroups.remove(section.key) }
                else { collapsedGroups.insert(section.key) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .frame(width: 10)
                    Text(section.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Text("\(section.presets.count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if section.isCustomGroup {
                Menu {
                    Button(L10n.tr("导入 .xmp 到此分组…")) {
                        importLRPresets(targetGroup: section.title)
                    }
                    Button(L10n.tr("重命名分组…")) {
                        groupDraft = section.title
                        groupPrompt = PresetGroupPrompt(mode: .renameGroup(section.title), initialText: section.title)
                    }
                    Divider()
                    Button(L10n.tr("解散分组（保留预设）")) { dissolveGroup(section.title) }
                    Button(L10n.tr("删除整组及预设"), role: .destructive) { deleteGroup(section.title) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 16, height: 16)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.tr("管理该分组"))
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .contextMenu {
            if section.isCustomGroup {
                Button(L10n.tr("导入 .xmp 到此分组…")) {
                    importLRPresets(targetGroup: section.title)
                }
                Button(L10n.tr("重命名分组…")) {
                    groupDraft = section.title
                    groupPrompt = PresetGroupPrompt(mode: .renameGroup(section.title), initialText: section.title)
                }
                Divider()
                Button(L10n.tr("解散分组（保留预设）")) { dissolveGroup(section.title) }
                Button(L10n.tr("删除整组及预设"), role: .destructive) { deleteGroup(section.title) }
            }
        }
    }

    @ViewBuilder
    private func presetRow(_ preset: Preset) -> some View {
        let rowFocused = (selection == preset.id || hoveredID == preset.id)
        HStack(spacing: 4) {
            Button {
                if selection == preset.id {
                    applyPreset(preset)
                } else {
                    selection = preset.id
                    refreshPreview()
                }
            } label: {
                HStack(spacing:7) {
                    Image(systemName:preset.builtin ? "sparkles" : (preset.isLRPreset ? "slider.horizontal.3" : "person.crop.square"))
                        .frame(width:16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(preset.builtin ? L10n.tr(preset.name) : preset.name)
                            .lineLimit(2)
                        if !useSectionedLayout && !preset.group.isEmpty {
                            Text(preset.group)
                                .font(.system(size: 9.5))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    if !preset.importWarnings.isEmpty {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                    if selection == preset.id { Image(systemName:"checkmark").font(.caption) }
                }
                .font(.system(size:12))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !preset.builtin && rowFocused {
                Menu {
                    ForEach(allGroups, id: \.self) { grp in
                        Button {
                            movePreset(preset.id, toGroup: grp)
                        } label: {
                            if preset.group == grp { Label(grp, systemImage: "checkmark") }
                            else { Text(grp) }
                        }
                    }
                    Divider()
                    Button(L10n.tr("新建分组…")) {
                        groupDraft = ""
                        groupPrompt = PresetGroupPrompt(mode: .createForPreset(preset.id), initialText: "")
                    }
                    if !preset.group.isEmpty {
                        Button(L10n.tr("移出分组")) { movePreset(preset.id, toGroup: "") }
                    }
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 18, height: 18)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.tr("移动到分组"))
            }
        }
        .padding(.horizontal,8).padding(.vertical,5)
        .background(rowFocused ? WorkspaceTokens.accent.opacity(selection == preset.id ? 0.14 : 0.06) : .clear,in:RoundedRectangle(cornerRadius:6))
        .accessibilityAddTraits(selection == preset.id ? .isSelected : [])
        .onHover { inside in
            if inside {
                hoveredID = preset.id
                refreshPreview()
            } else if hoveredID == preset.id {
                hoveredID = nil
                refreshPreview()
            }
        }
        .contextMenu {
            Button(L10n.tr("应用预设")) { applyPreset(preset) }
            if !preset.builtin {
                Button(L10n.tr("重命名…")) {
                    renameDraft = preset.name
                    renamingPreset = preset
                }
                Menu(L10n.tr("移动到分组")) {
                    ForEach(allGroups, id: \.self) { grp in
                        Button(grp) { movePreset(preset.id, toGroup: grp) }
                    }
                    Divider()
                    Button(L10n.tr("新建分组…")) {
                        groupDraft = ""
                        groupPrompt = PresetGroupPrompt(mode: .createForPreset(preset.id), initialText: "")
                    }
                    if !preset.group.isEmpty {
                        Button(L10n.tr("移出分组")) { movePreset(preset.id, toGroup: "") }
                    }
                }
                Divider()
                Button(L10n.tr("删除"), role: .destructive) { deletePreset(preset) }
            }
        }
    }

    private func load() {
        let catalog = WorkspacePresetCatalog.load(s.presetsURL,fallback:s.loadPresets())
        presets = catalog.presets; catalogError = catalog.error
        customGroups = WorkspacePresetGroupStore.load()
    }
    private func refreshPreview() {
        s.previewPresetLive(activePreviewTarget, amount: amount, preserveWBAndExposure: preserveWBAndExposure)
    }
    private func applyPreset(_ preset: Preset) {
        let next = s.resolvedPresetParams(preset, amount: amount, preserveWBAndExposure: preserveWBAndExposure)
        s.previewPresetLive(nil)
        s.commit(next)
        dismiss()
    }
    private func movePreset(_ id: UUID, toGroup group: String) {
        guard let idx = presets.firstIndex(where: { $0.id == id && !$0.builtin }) else { return }
        var next = presets
        next[idx].group = group
        if s.savePresets(next) {
            presets = next
            if !group.isEmpty {
                customGroups = WorkspacePresetGroupStore.add(group)
                collapsedGroups.remove("grp:\(group)")
            }
        }
    }
    private func dissolveGroup(_ group: String) {
        var next = presets
        var changed = false
        for i in next.indices where !next[i].builtin && next[i].group == group {
            next[i].group = ""
            changed = true
        }
        if changed {
            guard s.savePresets(next) else { return }
            presets = next
        }
        customGroups = WorkspacePresetGroupStore.remove(group)
        if selectedGroup == group { selectedGroup = "" }
        if saveTargetGroup == group { saveTargetGroup = nil }
    }
    private func deleteGroup(_ group: String) {
        let next = presets.filter { $0.builtin || $0.group != group }
        if s.savePresets(next) {
            presets = next
            customGroups = WorkspacePresetGroupStore.remove(group)
            if selectedGroup == group { selectedGroup = "" }
            if saveTargetGroup == group { saveTargetGroup = nil }
            if let sel = selection, !presets.contains(where: { $0.id == sel }) {
                selection = nil
                refreshPreview()
            }
        }
    }
    private func applyGroupPrompt(_ prompt: PresetGroupPrompt, name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !clean.isEmpty else { return }
        switch prompt.mode {
        case .createEmptyGroup:
            customGroups = WorkspacePresetGroupStore.add(clean)
            if collection == .builtin { collection = .all }
            collapsedGroups.remove("grp:\(clean)")
            selectedGroup = clean
            saveTargetGroup = clean
        case .createForPreset(let id):
            movePreset(id, toGroup: clean)
        case .renameGroup(let old):
            var next = presets
            var changed = false
            for i in next.indices where !next[i].builtin && next[i].group == old {
                next[i].group = clean
                changed = true
            }
            if changed {
                guard s.savePresets(next) else { return }
                presets = next
            }
            customGroups = WorkspacePresetGroupStore.rename(from: old, to: clean)
            if selectedGroup == old { selectedGroup = clean }
            if saveTargetGroup == old { saveTargetGroup = clean }
        }
    }
    private func deletePreset(_ target: Preset) {
        guard !target.builtin else { return }
        let next = presets.filter { $0.id != target.id }
        if s.savePresets(next) {
            presets = next
            if selection == target.id { selection = nil; refreshPreview() }
        }
    }
    private func handleDroppedProviders(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    importXMPURLs([url])
                }
            }
        }
    }
    private func collectXMPURLs(from roots: [URL], fallbackGroup: String = "") -> [(url: URL, folderGroup: String)] {
        let fm = FileManager.default
        var collected: [(url: URL, folderGroup: String)] = []
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let rootName = root.lastPathComponent
                if let en = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                    for case let fileURL as URL in en where fileURL.pathExtension.lowercased() == "xmp" {
                        let parentName = fileURL.deletingLastPathComponent().lastPathComponent
                        let grp = parentName == rootName ? rootName : parentName
                        collected.append((fileURL, grp))
                    }
                }
            } else if root.pathExtension.lowercased() == "xmp" {
                collected.append((root, fallbackGroup))
            }
        }
        return collected.sorted {
            $0.url.deletingPathExtension().lastPathComponent
                .localizedStandardCompare($1.url.deletingPathExtension().lastPathComponent) == .orderedAscending
        }
    }
    private func importLRPresets(targetGroup: String? = nil) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        if let xmpType = UTType(filenameExtension: "xmp") {
            p.allowedContentTypes = [xmpType, .folder]
        }
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        importXMPURLs(p.urls, fallbackGroup: targetGroup)
    }
    private func importXMPURLs(_ roots: [URL], fallbackGroup: String? = nil) {
        let target = fallbackGroup ?? selectedGroup
        let pairs = collectXMPURLs(from: roots, fallbackGroup: target)
        guard !pairs.isEmpty else {
            importNote = L10n.tr("未找到任何 .xmp 文件")
            return
        }
        var next = presets
        var added = 0, updated = 0, warnCount = 0
        var lastID: UUID? = nil
        var importedGroups: Set<String> = []
        for item in pairs {
            guard let parsed = XMPSidecar.parsePreset(from: item.url, defaultGroup: item.folderGroup) else { continue }
            if !parsed.group.isEmpty { importedGroups.insert(parsed.group) }
            if !parsed.importWarnings.isEmpty { warnCount += 1 }
            if let existingIdx = next.firstIndex(where: { !$0.builtin && $0.name == parsed.name && $0.group == parsed.group }) {
                var replacement = parsed
                replacement.id = next[existingIdx].id
                next[existingIdx] = replacement
                updated += 1
                lastID = replacement.id
            } else {
                next.append(parsed)
                added += 1
                lastID = parsed.id
            }
        }
        guard added + updated > 0 else {
            importNote = L10n.tr("未从所选 XMP 中解析出有效调色预设")
            return
        }
        if s.savePresets(next) {
            presets = next
            for grp in importedGroups {
                customGroups = WorkspacePresetGroupStore.add(grp)
                collapsedGroups.remove("grp:\(grp)")
            }
            selection = lastID
            catalogError = nil
            if warnCount > 0 {
                importNote = String(format: L10n.tr("已导入 %d 个，更新 %d 个（%d 个含外部 Look/配置文件提醒）"), added, updated, warnCount)
            } else {
                importNote = String(format: L10n.tr("已导入 %d 个，更新 %d 个 XMP 预设"), added, updated)
            }
            refreshPreview()
        }
    }
}

struct WorkspacePhotoInformation: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var metadata: [String:String] = [:]
    @State private var newKeyword: String = ""
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(L10n.tr("照片信息")).font(.system(size:16,weight:.semibold)); Spacer(); Button(L10n.tr("完成")) { dismiss() } }
            Text(s.current?.url.lastPathComponent ?? "未选择照片").font(.system(size:13,weight:.medium)).textSelection(.enabled)
            information("原图尺寸",value:s.sourceSize.width > 0 ? "\(Int(s.sourceSize.width)) × \(Int(s.sourceSize.height))" : "—")
            information("当前输出",value:s.displayFrame.map { "\(Int($0.editedExtent.width)) × \(Int($0.editedExtent.height))" } ?? "—")
            information("预览",value:s.displayFrame.map { "\($0.image.width) × \($0.image.height) · \($0.fullResolution ? "完整" : "代理")" } ?? "—")
            ForEach(["相机","镜头","ISO","快门","光圈","拍摄时间"],id:\.self) { key in information(key,value:metadata[key] ?? "—") }
            if let serial = metadata["序列号"], !serial.isEmpty {
                information("序列号", value: serial)
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("关键词")).font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.secondaryText)
                if !s.currentKeywords.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(s.currentKeywords, id: \.self) { kw in
                                HStack(spacing: 3) {
                                    Text(kw).font(.system(size: 10.5))
                                    Button {
                                        s.setKeywords(s.currentKeywords.filter { $0 != kw })
                                    } label: {
                                        Image(systemName: "xmark").font(.system(size: 8))
                                    }.buttonStyle(.plain)
                                }
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(WorkspaceTokens.accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField(L10n.tr("添加关键词（回车保存）"), text: $newKeyword)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit { addKeyword() }
                        .disabled(s.current == nil)
                    Button(L10n.tr("添加")) { addKeyword() }
                        .controlSize(.small)
                        .disabled(s.current == nil || newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Divider()
            Text(s.current?.url.path ?? "—").font(.system(size:11)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Button(L10n.tr("在访达中显示")) { if let url = s.current?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }.disabled(s.current == nil)
            if let error = s.workflowError { Label(error,systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
        }.padding(16).frame(width:330).workspaceGlassPanel()
            .task(id:s.current?.url) { metadata = WorkspacePhotoMetadata.read(s.current?.url) }
    }
    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        s.setKeywords(s.currentKeywords + [trimmed])
        newKeyword = ""
    }
    private func information(_ name:String,value:String) -> some View {
        HStack(alignment:.firstTextBaseline) { Text(L10n.tr(name)).foregroundStyle(WorkspaceTokens.secondaryText); Spacer(); Text(value).textSelection(.enabled) }.font(.system(size:12))
    }
}

enum WorkspacePhotoMetadata {
    static func read(_ url:URL?) -> [String:String] {
        guard let url, let src = CGImageSourceCreateWithURL(url as CFURL,nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any] else { return [:] }
        let exif = p[kCGImagePropertyExifDictionary as String] as? [String:Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String:Any] ?? [:]
        var result:[String:String] = [:]
        result["相机"] = tiff[kCGImagePropertyTIFFModel as String] as? String
        let serial = CameraRatingReader.extractImageIOSerialNumber(from: p)
        if !serial.isEmpty {
            result["序列号"] = serial
        } else {
            let fastSerial = CameraRatingReader.readFastMetadata(url: url).cameraSerial
            if !fastSerial.isEmpty { result["序列号"] = fastSerial }
        }
        result["镜头"] = exif[kCGImagePropertyExifLensModel as String] as? String
        result["拍摄时间"] = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = iso.first { result["ISO"] = first.stringValue }
        if let f = exif[kCGImagePropertyExifFNumber as String] as? NSNumber { result["光圈"] = "ƒ/"+f.stringValue }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? Double, t > 0 { result["快门"] = t < 1 ? "1/\(Int((1/t).rounded())) s" : String(format:"%.2f s",t) }
        return result
    }
}
