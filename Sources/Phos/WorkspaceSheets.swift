import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceExportValidation {
    /// X07：长边输入统一去掉首尾空白（含换行）后按 0…100000 的整数解析；校验与保存共用这一个解析器。
    static func parseLongEdge(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let n = Int(trimmed), (0...100000).contains(n) else { return nil }
        return n
    }

    static func error(_ p: ExportSettings, edge: String, cutout: Bool = false, sizeLimitMB: String? = nil) -> String? {
        guard ["jpg","png","tiff","heic"].contains(p.format) else { return "请选择支持的输出格式" }
        guard ExportSettings.validCropAspects.contains(p.cropAspect) else { return "请选择支持的画幅裁切比例" }
        guard parseLongEdge(edge) != nil else { return "长边请输入 0 至 100000 的整数，0 表示原尺寸" }
        if let sizeLimitMB, p.limitFileSize, ["jpg","heic"].contains(p.format) {
            let trimmed = sizeLimitMB.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let mb = NumericTextParser.parseFiniteDouble(trimmed) else {
                return "文件大小上限请输入有效数字（如 0.5 或 4.0）"
            }
            guard (0.1...100.0).contains(mb) else {
                return "文件大小上限请输入 0.1 至 100 MB"
            }
        }
        guard p.quality.isFinite, (0.3...1).contains(p.quality) else { return "质量应在 0.3 至 1 之间" }
        guard [8,16].contains(p.tiffBitDepth) else { return "TIFF 位深应为 8 或 16 位" }
        if cutout && !["png","tiff"].contains(p.format) { return "透明背景请使用 PNG 或 TIFF" }
        if p.photoFrame.enabled {
            if cutout { return "透明背景抠图不能同时启用相框，请关闭抠图或相框" }
            guard p.photoFrame.borderScale.isFinite, (0.02...0.16).contains(p.photoFrame.borderScale) else {
                return "相框边框比例应在 0.02 至 0.16 之间"
            }
        }
        if p.watermarkEnabled {
            guard [p.watermarkScale,p.watermarkOpacity,p.watermarkRotation,p.watermarkMargin].allSatisfy(\.isFinite),
                  (0.01...0.3).contains(p.watermarkScale), (0.05...1).contains(p.watermarkOpacity),
                  (-45...45).contains(p.watermarkRotation), (0...0.12).contains(p.watermarkMargin) else { return "请检查水印大小、不透明度、旋转和边距" }
            guard ExportSettings.wmPositions.contains(p.watermarkPosition) else { return "请选择水印位置" }
            if p.watermarkKind == "text" {
                if p.watermarkText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { return "请输入水印文字" }
            } else if p.watermarkKind == "image" {
                guard NSImage(contentsOfFile:p.watermarkImagePath) != nil else { return "请选择可读取的水印图片" }
            } else { return "请选择水印类型" }
        }
        if let preflightError = ExportPreflightValidator.validate(p, cutout: cutout) {
            return preflightError
        }
        return nil
    }
}

struct WorkspaceFormSection<Content:View>: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title:String
    @ViewBuilder var content:Content
    var body: some View {
        VStack(alignment:.leading,spacing:9) {
            Text(L10n.tr(title)).font(.system(size:12,weight:.semibold))
            content
        }.padding(12).frame(maxWidth:.infinity,alignment:.leading)
            .background(Color.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius:10, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false))
    }
}

struct ExportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    var router: WorkspaceSheetRouter? = nil
    var body: some View { WorkspaceOutputSheet(batch: false, router: router) }
}
struct BatchSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    var router: WorkspaceSheetRouter? = nil
    var body: some View { WorkspaceOutputSheet(batch: true, router: router) }
}

/// Keep this list separate from the export form. Return here applies the
/// selected settings and can never trigger an export or remove a preset.
struct ExportPresetManager: View {
    @ObservedObject private var language = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @Binding var presets: [ExportPreset]
    @Binding var activeID: UUID?
    let initialSelection: UUID?
    let apply: (ExportPreset) -> Void
    @State private var selected: UUID?
    @State private var renaming: ExportPreset?
    @State private var name = ""
    @State private var deleteTarget: ExportPreset?
    @State private var issue: String?
    @FocusState private var listFocused: Bool
    @FocusState private var nameFocused: Bool

    private var current: ExportPreset? { presets.first { $0.id == selected } }
    private var clean: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60)) }
    private var taken: Bool { presets.contains { $0.id != renaming?.id && $0.hasName(clean) } }

    var body: some View {
        let names = ExportPreset.menuNames(presets)
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("管理导出预设")).font(.system(size: 17, weight: .semibold))
            Text(L10n.tr("用上下方向键选择，回车套用。自建预设可按 ⌘R 改名，按 Delete 删除。"))
                .font(.callout).foregroundStyle(WorkspaceTokens.secondaryText)
            ScrollViewReader { proxy in
                List(selection: $selected) {
                    ForEach(presets) { preset in
                        let title = names[preset.id] ?? preset.displayName
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(title).fontWeight(.medium).lineLimit(2).truncationMode(.middle)
                                Text(preset.summary).font(.callout).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 2)
                            if preset.builtin { Text(L10n.tr("内置")).font(.caption).foregroundStyle(.secondary) }
                            if preset.id == activeID { Image(systemName: "checkmark").accessibilityLabel(L10n.tr("已套用")) }
                        }
                        .padding(.vertical, 4)
                        .tag(preset.id)
                        .id(preset.id)
                        .help(title + "\n" + preset.summary)
                        .accessibilityElement(children: .combine)
                        .contextMenu {
                            Button(L10n.tr("套用")) { use(preset) }
                            if !preset.builtin {
                                Button(L10n.tr("重命名")) { rename(preset) }
                                Button(L10n.tr("删除预设"), role: .destructive) { deleteTarget = preset }
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false))
                .frame(height: 265)
                .accessibilityLabel(L10n.tr("导出预设"))
                .focused($listFocused)
                .disabled(renaming != nil)
                .onDeleteCommand {
                    if listFocused, renaming == nil, let current, !current.builtin { deleteTarget = current }
                }
                .onChange(of: selected, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
            if let issue {
                HStack {
                    Text(issue).foregroundStyle(WorkspaceTokens.error).textSelection(.enabled)
                    Button(L10n.tr("重新载入")) {
                        presets = s.loadExportPresets()
                        selected = presets.first?.id
                        if !presets.contains(where: { $0.id == activeID }) { activeID = nil }
                        renaming = nil
                        self.issue = s.exportPresetCatalogError
                        listFocused = true
                    }
                }
            }
            if let renaming {
                TextField(L10n.tr("预设名称"), text: $name)
                    .textFieldStyle(WorkspaceTextFieldStyle()).focused($nameFocused)
                if taken {
                    Text(L10n.tr("已有同名预设，请使用其他名称。")).foregroundStyle(WorkspaceTokens.error)
                } else if name.trimmingCharacters(in: .whitespacesAndNewlines).count > 60 {
                    Text(L10n.tr("名称超过 60 字，将截断保存为：") + clean).font(.callout)
                }
                HStack {
                    Spacer()
                    Button(L10n.tr("取消"), role: .cancel) { self.renaming = nil; listFocused = true }
                        .keyboardShortcut(.cancelAction)
                    Button(L10n.tr("保存")) {
                        guard !clean.isEmpty, !taken, let index = presets.firstIndex(where: { $0.id == renaming.id }) else { return }
                        var next = presets
                        next[index].name = clean
                        if save(next) { self.renaming = nil; listFocused = true }
                    }
                    .keyboardShortcut(.defaultAction).disabled(clean.isEmpty || taken)
                }
            } else {
                HStack {
                    Button(L10n.tr("重命名")) { if let current { rename(current) } }
                        .keyboardShortcut("r", modifiers: .command).disabled(current?.builtin != false)
                    Button(L10n.tr("删除预设"), role: .destructive) { deleteTarget = current }
                        .disabled(current?.builtin != false)
                    Spacer()
                    Button(L10n.tr("关闭"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(L10n.tr("套用")) { if let current { use(current) } }
                        .keyboardShortcut(.defaultAction).disabled(current == nil)
                }
            }
        }
        .frame(width: 480).padding(20)
        .onAppear {
            if !presets.contains(where: { $0.id == selected }) {
                selected = initialSelection ?? activeID ?? presets.first?.id
            }
            if renaming == nil { listFocused = true }
        }
        .alert(L10n.tr("删除导出预设？"), isPresented: Binding(
            get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }
        ), presenting: deleteTarget) { target in
            Button(L10n.tr("取消"), role: .cancel) {
                selected = target.id
                listFocused = true
            }
            Button(L10n.tr("删除"), role: .destructive) {
                guard !target.builtin, let idx = presets.firstIndex(where: { $0.id == target.id }) else { return }
                var next = presets
                next.remove(at: idx)
                if save(next) {
                    if activeID == target.id { activeID = nil }
                    selected = next.isEmpty ? nil : next[min(idx, next.count - 1)].id
                    listFocused = true
                }
            }
        } message: { target in
            Text((names[target.id] ?? target.displayName) + "\n" + target.summary)
        }
    }

    private func use(_ preset: ExportPreset) { apply(preset); dismiss() }

    private func rename(_ preset: ExportPreset) {
        guard !preset.builtin else { return }
        selected = preset.id
        name = preset.name
        renaming = preset
        nameFocused = true
    }

    private func save(_ next: [ExportPreset]) -> Bool {
        guard s.saveExportPresets(next, replacing: presets, onFailure: { issue = L10n.tr($0) }) else { return false }
        issue = nil
        presets = next
        return true
    }
}

private struct WorkspaceOutputSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    let batch:Bool
    let router: WorkspaceSheetRouter?
    @EnvironmentObject private var s:AppState
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSettings()
    @State private var edge = "0"
    @State private var sizeLimitMB = "4.0"
    @State private var directory = ExportPaths.defaultDir
    @State private var scope: BatchExportScope = .all
    @State private var cutout = false
    @State private var cutoutSelection: CutoutMaskSelection = .combineAllEnabled
    @State private var capturedPhoto:UUID?
    @State private var exportPresets: [ExportPreset] = []
    @State private var activePresetID: UUID?
    @State private var addingPreset = false
    @State private var newPresetName = ""
    @State private var sizeSource: ExportGeometry.Source?
    @State private var measured: SizeRequest?
    @State private var confirmChangedEdits = false

    private struct SizeRequest: Equatable {
        var id: UUID
        var active: EditParams?
        var original: Bool
        var loaded: Bool
    }

    private var sizeTarget: PhotoItem? {
        if batch { return exportTargets.first { allowUnreadableSidecar || !unreadableIDs.contains($0.id) } }
        return s.current
    }

    private var sizeRequest: SizeRequest? {
        guard let first = sizeTarget else { return nil }
        let open = s.loadedPhotoID == first.id && s.current?.id == first.id
        return SizeRequest(id: first.id, active: open ? s.params : nil,
                           original: allowUnreadableSidecar && unreadableIDs.contains(first.id),
                           loaded: open && s.source != nil)
    }

    private var displayedSource: ExportGeometry.Source? { measured == sizeRequest ? sizeSource : nil }
    private var outputSize: ExportGeometry.Size? {
        guard let source = displayedSource, let edge = WorkspaceExportValidation.parseLongEdge(edge) else { return nil }
        var current = settings
        current.maxLongEdge = edge
        return source.size(for: current)
    }

    private func measureFirstTarget() async {
        let request = sizeRequest
        measured = nil
        sizeSource = nil
        guard let request, let first = sizeTarget else { return }
        let loaded = !batch && request.loaded ? s.source : nil
        let work = Task.detached(priority: .userInitiated) { () -> ExportGeometry.Source? in
            autoreleasepool {
                guard !Task.isCancelled else { return nil }
                let snapshot = request.original ? EditParams() : request.active
                guard let params = snapshot ?? (try? ProofingExporter.resolvedParams(for: first)),
                      let image = loaded ?? ExportGeometry.batchSource(first.url, params: params, shouldCancel: { Task.isCancelled }),
                      !Task.isCancelled else { return nil }
                return ExportGeometry.Source(image: image, params: params,
                                             metadata: PhotoFrameMetadata.extract(from: first.url))
            }
        }
        let source = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, request == sizeRequest else { return }
        sizeSource = source
        measured = request
    }

    private var changedTargets: [String] {
        guard let round = s.clientHistory.active, let report = s.clientReport, s.clientDelivery?.rejected == false,
              !batch || scope != .all else { return [] }
        return exportTargets.compactMap { photo in
            guard let proof = s.clientDelivery?.proofs[photo.id], s.clientSelectionIDs.contains(photo.id),
                  round.needsApproval(proof.sequence, report: report) else { return nil }
            return proof.sequence
        }
    }

    private var finalSummary: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !changedTargets.isEmpty {
                HStack {
                    Text(String(format: L10n.tr("%d 张入选照片在发样后有调整"), changedTargets.count))
                        .foregroundStyle(WorkspaceTokens.warning)
                    Spacer()
                    Button(L10n.tr("查看对照")) {
                        s.showClientReceipts = true
                        dismiss()
                    }.controlSize(.small).buttonStyle(WorkspaceButtonStyle())
                }
            }
            HStack {
                if let outputSize {
                    Text((batch ? L10n.tr("首张成品") : L10n.tr("成品")) + "  " + outputSize.text)
                        .monospacedDigit().fontWeight(.medium).lineLimit(1)
                        .help(sizeTarget?.displayName ?? "")
                } else if sizeTarget != nil, WorkspaceExportValidation.parseLongEdge(edge) != nil {
                    Text(measured == sizeRequest ? L10n.tr("尺寸暂不可用") : L10n.tr("正在计算尺寸…"))
                }
                Spacer()
                Text(willWriteGPS ? L10n.tr("文件保留原有 GPS") : L10n.tr("文件不含 GPS"))
                    .foregroundStyle(willWriteGPS ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                    .lineLimit(1)
            }
        }.font(.system(size: 11))
    }

    @State private var entryStripGPS = false
    @State private var entryPreserveMetadata = true
    @State private var presetRequestedKeepGPS = false
    @State private var allowUnreadableSidecar = false
    @State private var unreadableIDs = Set<UUID>()
    private struct CheckedSelection: Equatable {
        let scope: BatchExportScope?
        let ids: [UUID]
    }
    @State private var checkedSelection: CheckedSelection?
    private var selectionToCheck: CheckedSelection {
        CheckedSelection(scope: batch ? scope : nil, ids: exportTargets.map(\.id))
    }
    private var checkingSidecars: Bool { checkedSelection != selectionToCheck }

    private var availableCount: Int {
        max(0, targetCount - (allowUnreadableSidecar ? 0 : unreadableIDs.count))
    }
    private var exportButtonTitle: String {
        if checkingSidecars { return L10n.tr("正在检查旁档…") }
        return batch ? L10n.tr("导出 \(availableCount) 张") : L10n.tr("导出…")
    }

    private var exportTargets: [PhotoItem] {
        batch ? s.exportItems(for: scope) : s.current.map { [$0] } ?? []
    }

    private var hasUnreadableOriginals: Bool {
        !unreadableIDs.isEmpty || (!batch && s.sidecarReadFailed && s.current?.isVirtualCopy == false)
    }
    @State private var savedPreHDRColorSpace: ExportColorSpace?
    @State private var savedPreHDRBitDepth: Int?
    @State private var filePanelOpen = false
    @State private var pendingPresetName = ""
    @State private var pendingPresetSettings: ExportSettings?
    @State private var presetNameConflict: ExportPreset?
    @State private var managingPresets = false
    @State private var managerSelection: UUID?
    @State private var deleteTarget: ExportPreset?
    @State private var presetError: String?
    @FocusState private var namingPreset: Bool

    private var enabledForegroundMasks: [Mask] {
        s.params.masks.filter { $0.kind == .foreground && $0.enabled }
    }

    private var supportsSizeLimit: Bool { settings.supportsFileSizeLimit && !cutout }
    private var validation:String? {
        WorkspaceExportValidation.error(settings, edge: edge, cutout: cutout, sizeLimitMB: supportsSizeLimit ? sizeLimitMB : nil)
    }
    private var targetCount:Int { s.exportItems(for: scope).count }
    /// X12：是否真的会写出 GPS —— 与 MetadataIO.exportProperties 的判定（preserveMetadata && !stripGPS）一致。
    private var willWriteGPS: Bool { settings.preserveMetadata && !settings.stripGPS }
    private var entryWouldWriteGPS: Bool { entryPreserveMetadata && !entryStripGPS }
    /// X12：提示按最终设置实时计算，不再用一次性标志；四种组合与反向切换都随状态更新。
    private var gpsPrivacyNotice: (text: String, isWarning: Bool) {
        if willWriteGPS {
            if !entryWouldWriteGPS {
                return ("注意：当前设置将保留照片中的 GPS 位置信息；如不希望写入，请重新勾选「移除 GPS」", true)
            }
            return ("成品将保留原图的 GPS 位置信息", false)
        }
        if entryWouldWriteGPS {
            return ("当前设置将移除 GPS 位置信息", false)
        }
        return ("成品不会写入 GPS 位置信息", false)
    }
    private var presetPrivacyNoteVisible: Bool {
        presetRequestedKeepGPS && settings.preserveMetadata && settings.stripGPS
    }
    private var disabled: Bool {
        if validation != nil || checkingSidecars || s.jobRunning { return true }
        if batch { return availableCount == 0 || s.clientExportBlock(scope) != nil }
        return s.source == nil || capturedPhoto != s.current?.id || (hasUnreadableOriginals && !allowUnreadableSidecar)
    }
    private var scopeSummary: String {
        if !checkingSidecars && !allowUnreadableSidecar && !unreadableIDs.isEmpty {
            return String(format: L10n.tr("范围内 %d 张，可导出 %d 张，将跳过 %d 张"), targetCount, availableCount, unreadableIDs.count)
        }
        switch scope {
        case .client:
            return L10n.tr("仅导出回执中已核对的照片")
        case .selected:
            return targetCount > 0 ? "将导出列表/网格已选中的 \(targetCount) 张照片" : "尚未多选照片，请在列表或网格先勾选"
        case .filtered:
            return "将导出当前筛选结果的 \(targetCount) 张照片"
        case .picked:
            return "将导出已旗标标记的 \(targetCount) 张照片"
        case .all:
            return "将导出当前列表全部 \(targetCount) 张照片"
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:9) {
                Image(systemName:batch ? "tray.and.arrow.down" : "square.and.arrow.up").foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr(batch ? "批量导出" : "导出当前照片")).font(.system(size:17,weight:.semibold))
                Spacer()
                Text(batch ? L10n.tr("使用各张照片已保存的调整") : s.current?.displayName ?? L10n.tr("未选择照片"))
                    .font(.system(size:11)).foregroundStyle(WorkspaceTokens.secondaryText).lineLimit(1).truncationMode(.middle)
            }

            presetBar

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing:10) {
                        if batch {
                            let targetItems = s.exportItems(for: scope)
                            WorkspaceFormSection(title: "导出范围") {
                                WorkspaceGlassSegmentedControl(selection: $scope, options: s.availableBatchScopes) { item in
                                    Text(L10n.tr(item.label))
                                }
                                .controlSize(.small)
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel(L10n.tr("导出范围"))
                                if let receipt = s.clientDelivery {
                                    if s.usesClientSelection(scope) {
                                        if !receipt.rejected {
                                            Text(receipt.summary)
                                                .font(.system(size: WorkspaceTokens.TypeSize.metadata)).monospacedDigit()
                                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                        }
                                        if let block = s.clientExportBlock(scope) {
                                            Text(block).font(.system(size: WorkspaceTokens.TypeSize.metadata))
                                                .foregroundStyle(WorkspaceTokens.error)
                                                .fixedSize(horizontal: false, vertical: true)
                                        } else if !receipt.pending.isEmpty {
                                            Text(receipt.pending.prefix(4).joined(separator: "\n"))
                                                .font(.system(size: WorkspaceTokens.TypeSize.metadata))
                                                .foregroundStyle(WorkspaceTokens.warning)
                                                .lineLimit(4).truncationMode(.middle)
                                        }
                                    } else if scope == .all {
                                        Text(L10n.tr("普通全量导出，包含客户未选择的照片。"))
                                            .font(.system(size: WorkspaceTokens.TypeSize.metadata))
                                            .foregroundStyle(WorkspaceTokens.warning)
                                    }
                                }
                                Text(L10n.tr(scopeSummary))
                                    .font(.system(size: 11))
                                    .foregroundStyle(targetCount == 0 ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                                if !targetItems.isEmpty {
                                    let previewNames = targetItems.prefix(5).map(\.displayName).joined(separator: "、")
                                    let suffix = targetItems.count > 5 ? " " + L10n.tr("等 \(targetItems.count) 张") : ""
                                    Text(L10n.tr("目标文件：") + previewNames + suffix)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(WorkspaceTokens.secondaryText)
                                        .lineLimit(2)
                                        .truncationMode(.tail)
                                }
                            }
                        }

                        if hasUnreadableOriginals {
                            // X02：损坏旁档默认不导出；想拿到未调原始效果必须在这里明确勾选。
                            WorkspaceFormSection(title: "旁档不可读") {
                                Label(batch
                                      ? String(format: L10n.tr("有 %d 张原片的旁档无法读取，默认跳过这些照片。"), unreadableIDs.count)
                                      : L10n.tr("无法读取这张照片的旁档。要导出未调原片，请勾选下方选项。"),
                                      systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(WorkspaceTokens.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                                Toggle(L10n.tr("仍导出未调原始效果（忽略损坏旁档，不含任何编辑）"), isOn: $allowUnreadableSidecar)
                                    .font(.system(size: 11))
                            }
                        }

                        WorkspaceFormSection(title:"文件与格式") {
                            HStack {
                                Image(systemName:"folder")
                                Text(directory.path).font(.system(size:11)).lineLimit(2).truncationMode(.middle).help(L10n.tr(directory.path))
                                Spacer(); Button(L10n.tr("更改…")) { chooseDirectory() }
                            }
                            let exportFormats = cutout ? ["png", "tiff"] : ["jpg", "png", "tiff", "heic"]
                            WorkspaceGlassSegmentedControl(selection: $settings.format, options: exportFormats) { fmt in
                                Text(L10n.tr(fmt == "jpg" ? "JPEG" : fmt.uppercased()))
                            }
                            .controlSize(.small)
                            .accessibilityLabel(L10n.tr("格式"))
                            OutputPrecisionControls(settings:$settings, cutout: cutout)
                        }
                        WorkspaceFormSection(title:"尺寸与质量") {
                            HStack {
                                Text(L10n.tr("长边")); Spacer()
                                TextField("0",text:$edge).textFieldStyle(WorkspaceTextFieldStyle()).multilineTextAlignment(.trailing).frame(width:92).accessibilityLabel(L10n.tr("输出长边"))
                                Text(L10n.tr("px")).foregroundStyle(WorkspaceTokens.secondaryText)
                            }.font(.system(size:12))
                            if settings.photoFrame.enabled {
                                WorkspaceGlassSegmentedControl(selection: $settings.photoFrame.limitFinishedSize,
                                                               options: [false, true]) { final in
                                    Text(final ? L10n.tr("含框成品长边") : L10n.tr("照片长边"))
                                }
                                .controlSize(.small)
                                .accessibilityElement(children: .contain)
                                .accessibilityLabel(L10n.tr("长边计算方式"))
                                Text(settings.photoFrame.limitFinishedSize
                                     ? L10n.tr("限制加框后的最长边。0 表示不缩放。")
                                     : L10n.tr("先缩放照片再加框，成品可能更大。0 表示不缩放。"))
                                    .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                            } else {
                                Text(L10n.tr("0 保留原尺寸")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                            Picker(L10n.tr("画幅裁切"), selection: $settings.cropAspect) {
                                Text(L10n.tr("不裁切（原比例）")).tag("none")
                                Text("1:1").tag("1:1")
                                Text("4:5").tag("4:5")
                                Text("3:4").tag("3:4")
                                Text("9:16").tag("9:16")
                                Text("16:9").tag("16:9")
                            }
                            .font(.system(size: 12))

                            if supportsSizeLimit {
                                Toggle(L10n.tr("限制文件大小上限"), isOn: $settings.limitFileSize)
                                    .font(.system(size: 12))
                            }
                            if !supportsSizeLimit && settings.limitFileSize {
                                // X13：切到 PNG/TIFF 时上限暂不生效，但要立刻说明并保留原值，切回 JPEG/HEIC 自动恢复。
                                Toggle(L10n.tr("限制文件大小上限"), isOn: $settings.limitFileSize)
                                    .font(.system(size: 12))
                                    .disabled(true)
                                Label(L10n.tr("当前格式不支持限制文件体积；已保留大小上限，切回 JPEG 或 HEIC 后继续生效。"), systemImage: "info.circle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 6) {
                                    Button(L10n.tr("切回 JPEG")) { settings.format = "jpg" }
                                        .controlSize(.mini)
                                    Button(L10n.tr("切回 HEIC")) { settings.format = "heic" }
                                        .controlSize(.mini)
                                    Text(verbatim: "\(sizeLimitMB) MB")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceTokens.secondaryText)
                                    Spacer()
                                }
                            }
                            if supportsSizeLimit && settings.limitFileSize {
                                HStack {
                                    Text(L10n.tr("大小上限"))
                                    Spacer()
                                    TextField("4.0", text: $sizeLimitMB)
                                        .textFieldStyle(WorkspaceTextFieldStyle())
                                        .multilineTextAlignment(.trailing)
                                        .frame(width: 92)
                                        .accessibilityLabel(L10n.tr("文件大小上限"))
                                    Text("MB").foregroundStyle(WorkspaceTokens.secondaryText)
                                }.font(.system(size: 12))
                                Text(L10n.tr("自动二分压缩质量以满足体积上限")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                            } else {
                                SliderRow(label:"质量",value:$settings.quality,range:0.3...1,defaultValue:0.95,decimals:2,photoScoped:false)
                                    .disabled(settings.format == "tiff" || settings.format == "png")
                            }
                            Toggle(L10n.tr("输出锐化"),isOn:$settings.sharpenForOutput)
                            if !batch {
                                Toggle(L10n.tr("透明背景抠图"),isOn:$cutout)
                                    .disabled(enabledForegroundMasks.isEmpty)
                                if cutout && enabledForegroundMasks.count > 1 {
                                    Picker(L10n.tr("前景蒙版"), selection: $cutoutSelection) {
                                        Text(L10n.tr("合并全部已启用前景")).tag(CutoutMaskSelection.combineAllEnabled)
                                        ForEach(Array(enabledForegroundMasks.enumerated()), id: \.element.id) { idx, mask in
                                            Text(mask.name.isEmpty ? "\(L10n.tr("前景蒙版")) \(idx + 1)" : mask.name)
                                                .tag(CutoutMaskSelection.single(mask.id))
                                        }
                                    }
                                    .font(.system(size: 11))
                                }
                            }
                        }
                        WorkspaceFormSection(title:"元数据与 HDR") {
                            Toggle(L10n.tr("保留 EXIF / IPTC / 相机元数据"), isOn: $settings.preserveMetadata)
                            Toggle(L10n.tr("移除 GPS 位置隐私信息"), isOn: $settings.stripGPS)
                                .disabled(!settings.preserveMetadata)
                            // X12：提示按最终是否写出 GPS 实时计算（四种组合与反向切换都一致）。
                            let gpsNotice = gpsPrivacyNotice
                            Label(L10n.tr(gpsNotice.text), systemImage: gpsNotice.isWarning ? "exclamationmark.triangle" : "checkmark.shield")
                                .font(.system(size: 10.5))
                                .foregroundStyle(gpsNotice.isWarning ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            if presetPrivacyNoteVisible {
                                Label(L10n.tr("所选预设保存时未移除 GPS；已沿用当前「移除 GPS」偏好。要保留位置，请手动关闭「移除 GPS」。"), systemImage: "info.circle")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack {
                                Text(L10n.tr("版权署名")).font(.system(size: 11))
                                TextField(L10n.tr("例：© 2026 Photographer"), text: $settings.copyrightText)
                                    .textFieldStyle(WorkspaceTextFieldStyle())
                                    .font(.system(size: 11))
                            }
                            Toggle(L10n.tr("导出 HDR / 广色域（Gain Map / 10-bit PQ）"), isOn: Binding(
                                get: { settings.exportHDR },
                                set: { setExportHDR($0) }
                            ))
                                .help(L10n.tr("JPEG 使用 HDR 增益图。HEIC 优先使用增益图，编码器不支持时使用 PQ。TIFF 和 PNG 输出 16 位广色域。"))
                            if settings.exportHDR {
                                let headroomOptions: [Double] = [1.0, 2.0, 3.0, 4.0]
                                let selectedStop = Binding<Double>(
                                    get: {
                                        headroomOptions.min(by: { abs($0 - settings.hdrHeadroomStops) < abs($1 - settings.hdrHeadroomStops) }) ?? 2.0
                                    },
                                    set: { settings.hdrHeadroomStops = $0 }
                                )
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(L10n.tr("HDR 峰值余量"))
                                            .font(.system(size: 11))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                        Spacer()
                                        let nits = Int((100.0 * pow(2.0, selectedStop.wrappedValue)).rounded())
                                        Text(verbatim: "+\(Int(selectedStop.wrappedValue.rounded())) EV · \(nits) nit")
                                            .workspaceNumericFont(size: 10.5)
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                    }
                                    WorkspaceGlassSegmentedControl(selection: selectedStop, options: headroomOptions) { ev in
                                        Text(verbatim: "+\(Int(ev.rounded())) EV")
                                            .lineLimit(1)
                                    }
                                    .controlSize(.small)
                                    .accessibilityLabel(L10n.tr("HDR 峰值余量"))
                                    if settings.format == "jpg" || settings.format == "heic" {
                                        Toggle(L10n.tr("平滑高光滚降生成 SDR 兼容底图"), isOn: $settings.hdrPreferSDRToneMap)
                                            .font(.system(size: 11))
                                    }
                                    let hdrStandardText: String = {
                                        switch settings.format.lowercased() {
                                        case "jpg": return L10n.tr("JPEG 使用 8 位底图和 ISO HDR 增益图，普通屏幕显示 SDR 底图。")
                                        case "heic": return L10n.tr("HEIC 优先输出 10 位底图和 ISO HDR 增益图。根据编码器支持情况，也可能输出 8 位底图和增益图，或 10 位 PQ。")
                                        default: return L10n.tr("输出 16 位线性 Display P3 广色域图像，不附加 HDR 增益图。")
                                        }
                                    }()
                                    Text(hdrStandardText)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(WorkspaceTokens.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .padding(.top, 2)
                            }
                        }
                        WorkspaceFormSection(title: "相框与 EXIF 边框") {
                            Toggle(L10n.tr("添加相机 EXIF 相框 / 胶片边框"), isOn: $settings.photoFrame.enabled)
                                .disabled(cutout)
                            if cutout {
                                Text(L10n.tr("透明背景抠图不能同时启用相框"))
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            } else if settings.photoFrame.enabled {
                                let previewItem = sizeTarget
                                let fastPreviewImg: CGImage? = previewItem.flatMap { item in
                                    s.fastCullPreview?.photoID == item.id ? s.fastCullPreview?.image : nil
                                }
                                let previewImg = batch
                                    ? previewItem?.thumb
                                    : (s.previewFrame?.image ?? fastPreviewImg ?? previewItem?.thumb)
                                PhotoFrameControls(
                                    settings: $settings,
                                    previewPhoto: previewImg,
                                    previewMetadata: displayedSource?.metadata ?? PhotoFrameMetadata(),
                                    previewSource: displayedSource,
                                    validEdge: WorkspaceExportValidation.parseLongEdge(edge) != nil
                                )
                            }
                        }
                        WorkspaceFormSection(title:"水印") {
                            Toggle(L10n.tr("添加水印"),isOn:$settings.watermarkEnabled)
                            if settings.watermarkEnabled {
                                WatermarkControls(settings: $settings, batch: batch, scope: scope) {
                                    proxy.scrollTo("wm.position", anchor: .center)
                                }
                            }
                        }
                        WorkspaceFormSection(title:"交付") {
                            HStack(spacing: 6) {
                                Button(L10n.tr("导出选片网页…")) {
                                    dismiss()
                                    DispatchQueue.main.async { s.showProofingExport = true }
                                }
                                .controlSize(.small)
                                .disabled(s.visiblePhotoIndices.isEmpty || s.jobRunning)
                                Button(L10n.tr("导出联系表…")) {
                                    dismiss()
                                    DispatchQueue.main.async { s.showContactSheet = true }
                                }
                                .controlSize(.small)
                                .disabled(s.visiblePhotoIndices.isEmpty || s.jobRunning)
                                Button(L10n.tr("导入客户选择…")) {
                                    s.promptAndImportProofingCSV(router: router, after: batch ? .batch : .export)
                                    if router == nil { dismiss() }
                                }
                                .controlSize(.small)
                                .disabled(!s.canImportClientReceipt)
                            }
                        }
                    }.padding(1)
                }.frame(maxHeight:465)
            }
            if let validation {
                Label(L10n.tr(validation), systemImage: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceTokens.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WorkspaceHairlineDivider()
            finalSummary
            HStack {
                Button(L10n.tr(addingPreset ? "取消新建预设" : "取消"),role:.cancel) {
                    if addingPreset { toggleAdding() } else { dismiss() }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(exportButtonTitle) {
                    if changedTargets.isEmpty { confirm() } else { confirmChangedEdits = true }
                }
                    .buttonStyle(WorkspaceButtonStyle(prominent:true))
                    .keyboardShortcut(addingPreset ? nil : .defaultAction)
                    .disabled(addingPreset || disabled)
            }
        }.padding(20).frame(width:430)
            .onAppear {
                let loaded = s.exportSettings
                settings = normalizedHDR(loaded)
                entryStripGPS = loaded.stripGPS
                entryPreserveMetadata = loaded.preserveMetadata
                presetRequestedKeepGPS = false
                savedPreHDRColorSpace = nil
                savedPreHDRBitDepth = nil
                edge = String(settings.maxLongEdge)
                sizeLimitMB = Self.formatMB(settings.maxFileSizeKB)
                scope = batch && s.batchFromClientReceipt && s.clientDelivery != nil ? .client : s.defaultBatchExportScope
                if batch { s.batchFromClientReceipt = false }
                capturedPhoto = s.current?.id
                let fgMasks = enabledForegroundMasks
                if let sel = s.selectedMask, fgMasks.contains(where: { $0.id == sel }) {
                    cutoutSelection = .single(sel)
                } else if fgMasks.count == 1 {
                    cutoutSelection = .single(fgMasks[0].id)
                } else {
                    cutoutSelection = .combineAllEnabled
                }
                exportPresets = s.loadExportPresets()
                activePresetID = exportPresets.first(where: { $0.matches(settings) })?.id
                if s.openExportPresetManager {
                    s.openExportPresetManager = false
                    openManager(selected: activePresetID)
                }
            }
            .sheet(isPresented: $managingPresets) {
                ExportPresetManager(presets: $exportPresets, activeID: $activePresetID,
                                    initialSelection: managerSelection, apply: applyPreset)
                    .environmentObject(s)
                    .workspaceNestedSheet()
            }
            .alert(L10n.tr("删除导出预设？"), isPresented: Binding(
                get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } }
            ), presenting: deleteTarget) { target in
                Button(L10n.tr("取消"), role: .cancel) {}
                Button(L10n.tr("删除"), role: .destructive) { deletePreset(target) }
            } message: { target in Text(target.displayName + "\n" + target.summary) }
            .alert(L10n.tr("已有同名预设"), isPresented: Binding(
                get: { presetNameConflict != nil }, set: { if !$0 { presetNameConflict = nil } }
            ), presenting: presetNameConflict) { conflict in
                Button(L10n.tr("另存为") + "「\(uniquePresetName(basedOn: pendingPresetName))」") { savePresetAsUniqueName() }
                if !conflict.builtin {
                    Button(L10n.tr("替换现有"), role: .destructive) { replaceExistingPreset(conflict) }
                }
                Button(L10n.tr("取消"), role: .cancel) { pendingPresetSettings = nil; namingPreset = true }
            } message: { conflict in
                Text(conflict.displayName + "\n" + conflict.summary + "\n" +
                     L10n.tr(conflict.builtin ? "内置预设不能替换，请另存为新名称。" : "替换后将使用当前导出设置。"))
            }
            .task(id: sizeRequest) { await measureFirstTarget() }
            .onChange(of: edge) { _, text in
                if let n = WorkspaceExportValidation.parseLongEdge(text), settings.maxLongEdge != n {
                    settings.maxLongEdge = n
                }
            }
            .alert(L10n.tr("用最新调整交付？"), isPresented: $confirmChangedEdits) {
                Button(L10n.tr("确认使用最新调整")) {
                    let ids = Set(changedTargets)
                    let edits = s.clientReport?.currentEdits.filter { ids.contains($0.key) } ?? [:]
                    if edits.count == ids.count, s.approveReceiptEdits(edits) { confirm() }
                    else { Task { await s.reviewClientDelivery(); await s.refreshClientEdits() } }
                }
                Button(L10n.tr("取消"), role: .cancel) {}
            } message: {
                Text(L10n.tr("下列照片在发样后有调整。若需查看原小样，请取消并点「查看对照」。") +
                     "\n" + changedTargets.prefix(12).joined(separator: "、"))
            }
            .task(id: selectionToCheck) {
                let request = selectionToCheck
                checkedSelection = nil
                allowUnreadableSidecar = false
                unreadableIDs = []
                if batch && s.usesClientSelection(scope) {
                    await s.reviewClientDelivery()
                    guard !Task.isCancelled, request == selectionToCheck else { return }
                }
                await s.refreshClientEdits()
                guard !Task.isCancelled, request == selectionToCheck else { return }
                let targets = exportTargets
                let result = await AppState.unreadableOriginals(in: targets)
                guard !Task.isCancelled, request == selectionToCheck else { return }
                unreadableIDs = result
                checkedSelection = request
            }
            .onChange(of: cutout) { _, on in
                if on && !["png","tiff"].contains(settings.format) { settings.format = "png" }
                if on && settings.photoFrame.enabled { settings.photoFrame.enabled = false }
            }
            .onChange(of: settings) { _, _ in syncPresetHighlight() }
            .onChange(of: settings.format) { _, newFormat in
                // HDR TIFF 只能 16 位深。
                if settings.exportHDR && newFormat == "tiff" { settings.tiffBitDepth = 16 }
            }
            .onChange(of: edge) { _, _ in syncPresetHighlight() }
            .onChange(of: sizeLimitMB) { _, _ in syncPresetHighlight() }
    }

    private var presetBar: some View {
        let names = ExportPreset.menuNames(exportPresets)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tr("导出预设")).font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(exportPresets) { preset in
                                let title = names[preset.id] ?? preset.displayName
                                Button { applyPreset(preset) } label: {
                                    Text(title).lineLimit(1).truncationMode(.middle).frame(maxWidth: 155)
                                }
                                .buttonStyle(WorkspaceButtonStyle(selected: activePresetID == preset.id))
                                .controlSize(.mini)
                                .id(preset.id)
                                .help(title + "\n" + preset.summary)
                                .accessibilityLabel(title + " · " + preset.summary)
                                .accessibilityAddTraits(preset.id == activePresetID ? .isSelected : [])
                                .contextMenu {
                                    Button(L10n.tr("套用预设")) { applyPreset(preset) }
                                    Button(L10n.tr("管理导出预设…")) { openManager(selected: preset.id) }
                                    if !preset.builtin {
                                        Divider()
                                        Button(L10n.tr("删除预设"), role: .destructive) { deleteTarget = preset }
                                    }
                                }
                            }
                        }
                    }
                    .onChange(of: activePresetID, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
                Button { toggleAdding() } label: {
                    Image(systemName: addingPreset ? "xmark" : "plus").font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(WorkspaceButtonStyle(selected: addingPreset))
                .keyboardShortcut("s", modifiers: [.command, .option])
                .controlSize(.mini)
                .accessibilityLabel(L10n.tr(addingPreset ? "取消新建预设" : "将当前导出设置存为新预设"))
                .help(L10n.tr("将当前导出设置存为新预设") + "  ⌥⌘S")
                Button(L10n.tr("管理")) { openManager(selected: activePresetID) }
                    .buttonStyle(WorkspaceButtonStyle(selected: managingPresets))
                    .keyboardShortcut("p", modifiers: [.command, .option])
                    .controlSize(.mini).accessibilityLabel(L10n.tr("管理导出预设"))
                    .help(L10n.tr("管理导出预设") + "  ⌥⌘P")
            }
            if addingPreset {
                HStack(spacing: 6) {
                    TextField(L10n.tr("输入预设名称，如：朋友圈 2560px"), text: $newPresetName)
                        .textFieldStyle(WorkspaceTextFieldStyle()).font(.system(size: 11))
                        .focused($namingPreset).onSubmit { saveNewPreset() }
                    Button(L10n.tr("保存")) { saveNewPreset() }
                        .controlSize(.mini).buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || validation != nil || s.exportPresetCatalogError != nil)
                }
                let trimmedName = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedName.count > 60 {
                    Text(L10n.tr("名称超过 60 字，将截断保存为：") + String(trimmedName.prefix(60)))
                        .font(.system(size: 10.5)).foregroundStyle(WorkspaceTokens.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let presetError {
                HStack {
                    Text(presetError).font(.callout).foregroundStyle(WorkspaceTokens.error)
                    Button(L10n.tr("重新载入")) {
                        exportPresets = s.loadExportPresets()
                        syncPresetHighlight()
                        self.presetError = nil
                    }
                }
            }
            if let catalogErr = s.exportPresetCatalogError {
                HStack(spacing: 6) {
                    Label(L10n.tr(catalogErr), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(L10n.tr("备份并重建")) {
                        if s.backupCorruptExportPresetsAndReset() {
                            exportPresets = s.loadExportPresets()
                        }
                    }
                    .controlSize(.mini)
                }
            }
        }
    }

    /// X08：把 KB 整数显示成可往返的 MB 文本（1.25 不再显示成 1.2）。
    /// 取最少的小数位，使「文本 → 取整 KB」仍等于原 KB；用户不改文本时再保存不会漂移。
    static func formatMB(_ kb: Int) -> String {
        ExportSettings.fileSizeMBText(forKB: kb)
    }

    private func builtSettingsSnapshot() -> ExportSettings? {
        guard let n = WorkspaceExportValidation.parseLongEdge(edge) else { return nil }
        var committed = settings
        committed.maxLongEdge = n
        if supportsSizeLimit && committed.limitFileSize {
            let trimmed = sizeLimitMB.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let mb = NumericTextParser.parseFiniteDouble(trimmed), (0.1...100.0).contains(mb) else { return nil }
            committed.maxFileSizeKB = max(100, Int((mb * 1024.0).rounded()))
        }
        return committed
    }

    /// X06：HDR 的显示色域/位深是「整组设置」的一部分——套用预设或打开表单时按同一规则归一，
    /// 不再在 exportHDR 变化时回填旧的手动切换值（那是从 HDR 切回 SDR 预设变成 P3 的根因）。
    private func normalizedHDR(_ candidate: ExportSettings) -> ExportSettings {
        candidate.normalizedForHDR()
    }

    /// 仅用户手动切换 HDR 开关时：记住之前的色域/位深，关闭时回填；套用预设不经过这里。
    private func setExportHDR(_ on: Bool) {
        guard settings.exportHDR != on else { return }
        if on {
            savedPreHDRColorSpace = settings.colorSpace
            savedPreHDRBitDepth = settings.tiffBitDepth
            settings.exportHDR = true
            if settings.format == "tiff" { settings.tiffBitDepth = 16 }
            settings.colorSpace = .displayP3
        } else {
            settings.exportHDR = false
            if let cs = savedPreHDRColorSpace { settings.colorSpace = cs }
            if let depth = savedPreHDRBitDepth { settings.tiffBitDepth = depth }
            savedPreHDRColorSpace = nil
            savedPreHDRBitDepth = nil
        }
    }

    private func applyPreset(_ preset: ExportPreset) {
        var next = preset.resolvedSettings(inheritingFrom: settings)
        if cutout && !["png","tiff"].contains(next.format) {
            next.format = "png"
        }
        next = normalizedHDR(next)
        // 套用预设后 HDR 状态由预设本身决定，不能再被上一次手动切换的旧值回填。
        savedPreHDRColorSpace = nil
        savedPreHDRBitDepth = nil
        // X03：预设保存了「保留 GPS」，但当前隐私偏好把它压回「移除 GPS」时给出解释。
        presetRequestedKeepGPS = preset.settings.preserveMetadata && !preset.settings.stripGPS
        settings = next
        edge = String(next.maxLongEdge)
        sizeLimitMB = Self.formatMB(next.maxFileSizeKB)
        activePresetID = preset.id
    }

    private func saveNewPreset() {
        guard addingPreset, validation == nil, s.exportPresetCatalogError == nil else { return }
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let clean = String(trimmed.prefix(60))
        guard !clean.isEmpty, let snap = builtSettingsSnapshot() else { return }
        // X11：撞名（含仅大小写/宽度不同）不再静默生成两个同名菜单项，先让用户选替换 / 另存 / 取消。
        if let conflict = exportPresets.first(where: { $0.hasName(clean) }) {
            pendingPresetName = clean
            pendingPresetSettings = snap
            presetNameConflict = conflict
            return
        }
        commitNewPreset(name: clean, settings: snap)
    }

    private func commitNewPreset(name: String, settings: ExportSettings) {
        let preset = ExportPreset(name: name, settings: settings, builtin: false)
        var next = exportPresets
        next.append(preset)
        if persistPresets(next) {
            activePresetID = preset.id
            addingPreset = false
            newPresetName = ""
            presetNameConflict = nil
            pendingPresetSettings = nil
            pendingPresetName = ""
        }
    }

    private func replaceExistingPreset(_ conflict: ExportPreset) {
        guard !conflict.builtin, let snap = pendingPresetSettings else { return }
        var next = exportPresets
        guard let idx = next.firstIndex(where: { $0.id == conflict.id }) else { return }
        next[idx].settings = snap
        next[idx].name = pendingPresetName
        if persistPresets(next) {
            activePresetID = conflict.id
            addingPreset = false
            newPresetName = ""
            presetNameConflict = nil
            pendingPresetSettings = nil
            pendingPresetName = ""
        }
    }

    private func uniquePresetName(basedOn base: String) -> String {
        ExportPreset.uniqueName(basedOn: base, existing: exportPresets)
    }

    private func savePresetAsUniqueName() {
        guard let snap = pendingPresetSettings, !pendingPresetName.isEmpty else { return }
        commitNewPreset(name: uniquePresetName(basedOn: pendingPresetName), settings: snap)
    }

    private func openManager(selected: UUID?) {
        managerSelection = selected
        managingPresets = true
    }

    private func toggleAdding() {
        addingPreset.toggle()
        newPresetName = ""
        namingPreset = addingPreset
        presetNameConflict = nil
        pendingPresetSettings = nil
        presetError = nil
    }

    private func persistPresets(_ next: [ExportPreset]) -> Bool {
        guard s.saveExportPresets(next, replacing: exportPresets, onFailure: { presetError = L10n.tr($0) }) else { return false }
        presetError = nil
        exportPresets = next
        return true
    }

    private func deletePreset(_ preset: ExportPreset) {
        guard !preset.builtin else { return }
        let next = exportPresets.filter { $0.id != preset.id }
        if persistPresets(next) {
            if activePresetID == preset.id { activePresetID = nil }
        }
    }

    private func syncPresetHighlight() {
        guard let snap = builtSettingsSnapshot() else { activePresetID = nil; return }
        if !exportPresets.contains(where: { $0.id == activePresetID && $0.matches(snap) }) {
            activePresetID = exportPresets.first(where: { $0.matches(snap) })?.id
        }
    }

    private func chooseDirectory() {
        guard !filePanelOpen else { return }
        filePanelOpen = true
        let p = WorkspaceWindowModel.makeFolderPanel(directory: directory, canCreateDirectories: true)
        p.begin { response in
            let picked = (response == .OK) ? p.url : nil
            Task { @MainActor in
                filePanelOpen = false
                if let url = picked { directory = url }
            }
        }
    }
    private func confirm() {
        guard !disabled, !filePanelOpen, let committed = builtSettingsSnapshot() else { return }
        if batch {
            guard s.requireWritableDestination(directory) else { return }
            s.exportSettings = committed
            ExportSettingsStore.save(committed)
            ExportPaths.setDefaultDir(directory)
            let destination = directory, chosenScope = scope
            s.startBatchExport(to: destination, scope: chosenScope,
                               approvedOriginalIDs: allowUnreadableSidecar ? unreadableIDs : [])
            dismiss()
        } else {
            filePanelOpen = true
            let p = NSSavePanel(); p.directoryURL = directory
            p.canCreateDirectories = true
            p.allowedContentTypes = [committed.outputUTType]
            p.allowsOtherFileTypes = false
            p.nameFieldStringValue = s.current.map { AppState.suggestedExportFileName(for: $0, settings: committed) }
                ?? ("out." + committed.canonicalFileExtension)
            let expectedPhotoID = capturedPhoto
            let isCutout = cutout
            let selectedCutout = cutoutSelection
            let allowRaw = allowUnreadableSidecar && hasUnreadableOriginals
            p.begin { response in
                let picked = (response == .OK) ? p.url : nil
                Task { @MainActor in
                    filePanelOpen = false
                    guard let url = picked else { return }
                    guard expectedPhotoID == s.current?.id else { return }
                    let rawExt = url.pathExtension.lowercased()
                    let finalURL = committed.acceptedFileExtensions.contains(rawExt)
                        ? url
                        : url.deletingPathExtension().appendingPathExtension(committed.canonicalFileExtension)
                    guard s.requireWritableDestination(finalURL) else { return }
                    s.exportSettings = committed
                    ExportSettingsStore.save(committed)
                    ExportPaths.setDefaultDir(finalURL.deletingLastPathComponent())
                    if isCutout {
                        s.exportCutout(to: finalURL, selection: selectedCutout, allowingUnreadableSidecar: allowRaw)
                    } else if allowRaw {
                        s.exportCurrentIgnoringUnreadableSidecar(to: finalURL)
                    } else {
                        s.exportCurrent(to: finalURL)
                    }
                    dismiss()
                }
            }
        }
    }
}

struct BatchExportReportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let report = s.lastBatchExportReport {
                HStack(spacing: 8) {
                    let allSucceeded = report.failedItems.isEmpty && report.cancelledItems.isEmpty
                    let symbol = allSucceeded ? "checkmark.circle.fill" : (report.failedItems.isEmpty ? "pause.circle.fill" : "exclamationmark.triangle.fill")
                    let color = allSucceeded ? WorkspaceTokens.success : (report.failedItems.isEmpty ? WorkspaceTokens.warning : WorkspaceTokens.error)
                    Image(systemName: symbol)
                        .font(.system(size: 16))
                        .foregroundStyle(color)
                    Text(L10n.tr("\(report.labelPrefix)结果报告"))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text("\(L10n.tr("成功")) \(report.succeededItems.count) · \(L10n.tr("失败")) \(report.failedItems.count) · \(L10n.tr("未导出")) \(report.cancelledItems.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }

                Text("\(L10n.tr("输出目录"))：\(report.directory.path)")
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        if !report.failedItems.isEmpty {
                            Text(L10n.tr("失败项（\(report.failedItems.count)）"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.error)
                            ForEach(report.failedItems) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(WorkspaceTokens.error)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.displayName)
                                            .font(.system(size: 11, weight: .medium))
                                        Text(item.status.reasonText)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                            .textSelection(.enabled)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        if !report.cancelledItems.isEmpty {
                            Text(L10n.tr("尚未导出的剩余项（\(report.cancelledItems.count)）"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.warning)
                                .padding(.top, report.failedItems.isEmpty ? 0 : 6)
                            ForEach(report.cancelledItems) { item in
                                HStack(spacing: 6) {
                                    Image(systemName: "clock")
                                        .font(.system(size: 11))
                                        .foregroundStyle(WorkspaceTokens.warning)
                                    Text(item.displayName)
                                        .font(.system(size: 11))
                                }
                            }
                        }

                        if !report.succeededItems.isEmpty {
                            Text(L10n.tr("已导出成品（\(report.succeededItems.count)）"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                .padding(.top, report.failedItems.isEmpty && report.cancelledItems.isEmpty ? 0 : 6)
                            ForEach(report.succeededItems) { item in
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(WorkspaceTokens.success)
                                    // X01：显示真实落盘文件名（含同名自动编号），便于直接核对成品。
                                    Text("\(item.destinationURL.lastPathComponent)（\(item.status.reasonText)）")
                                        .font(.system(size: 11))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 140, maxHeight: 280)
                .padding(10)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false))

                if s.pendingBatchExports.contains(where: { $0.id == report.rootID }) {
                    HStack(spacing: 8) {
                        Text(L10n.tr("移除记录会保留原片和已导出文件。"))
                            .font(.caption)
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        Spacer()
                        Button(role: .destructive) {
                            dismiss()
                            s.forgetBatchRecovery(report)
                        } label: {
                            Text(L10n.tr("移除续传记录"))
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                        .controlSize(.small)
                        .help(L10n.tr("只移除此任务的续传记录，保留原片和已导出文件。"))
                    }
                }

                HStack(spacing: 8) {
                    Button(L10n.tr("复制明细")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report.plainTextSummary(), forType: .string)
                    }
                    .controlSize(.small)

                    Button(L10n.tr("在访达显示")) {
                        let files = report.succeededItems.map(\.destinationURL)
                        NSWorkspace.shared.activateFileViewerSelecting(files.isEmpty ? [report.directory] : files)
                    }
                    .controlSize(.small)

                    Spacer()

                    if !report.failedItems.isEmpty {
                        Button(L10n.tr("仅重试失败项")) {
                            dismiss()
                            s.startRetryBatchExport(report: report, mode: .failedOnly)
                        }
                        .controlSize(.small)
                    }
                    if !report.cancelledItems.isEmpty {
                        Button(L10n.tr("继续导出剩余项")) {
                            dismiss()
                            // X05：一次点击继续全部未完成（含之前失败的），与「仅重试失败项」不冲突。
                            s.startRetryBatchExport(report: report, mode: .allIncomplete)
                        }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .controlSize(.small)
                    }
                    Button(L10n.tr("好")) { dismiss() }
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.small)
                }
            } else {
                Text(L10n.tr("暂无批量导出报告"))
                HStack {
                    Spacer()
                    Button(L10n.tr("好")) { dismiss() }
                }
            }
        }
        .padding(20)
        .frame(width: 500)
    }
}

/// X01：导出成功后的低干扰回执条。显示真实成品文件名（含同名自动编号）与数量，
/// 并给「在访达显示」「查看报告」「关闭」——单张、多张成功都能一步定位真实成品。
struct ExportReceiptBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState
    @Environment(\.workspaceAccessibility) private var accessOptions

    private var bottomClearance: CGFloat {
        if session.mode == .browse {
            if session.quickReviewActive { return 84 }
            if session.bridgeStageMode == .filmstripReview { return 142 }
            return 46
        }
        if session.browserVisible && session.resolvedDock == .bottom {
            return 172
        }
        if s.cropMode || s.splitComparison || (s.tutorialActive && s.isCurrentPhotoInTutorialSession) {
            return 128
        }
        return 46
    }

    private func countLine(_ receipt: ExportReceipt) -> String {
        if receipt.failedCount == 0 && receipt.cancelledCount == 0 {
            return "\(L10n.tr("成功")) \(receipt.files.count) \(L10n.tr("张"))"
        }
        return "\(L10n.tr("成功")) \(receipt.files.count) · \(L10n.tr("失败")) \(receipt.failedCount) · \(L10n.tr("未导出")) \(receipt.cancelledCount)"
    }

    var body: some View {
        if s.showExportReceipt, let receipt = s.lastExportReceipt {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: receipt.failedCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(receipt.failedCount > 0 ? WorkspaceTokens.warning : WorkspaceTokens.success)
                VStack(alignment: .leading, spacing: 1) {
                    Text(receipt.title + " · " + countLine(receipt))
                        .font(.system(size: 11.5, weight: .semibold))
                    if !receipt.files.isEmpty {
                        Text(receipt.visibleFileNames.joined(separator: "、")
                             + (receipt.hiddenFileCount > 0 ? " " + L10n.tr("等 \(receipt.totalCount) 张") : ""))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(receipt.files.map(\.path).joined(separator: "\n"))
                    }
                }
                Spacer(minLength: 8)
                Button(L10n.tr("在访达显示")) { NSWorkspace.shared.activateFileViewerSelecting(receipt.files) }
                    .controlSize(.small)
                    .disabled(receipt.files.isEmpty)
                if s.lastBatchExportReport != nil && s.lastBatchExportReport?.directory == receipt.directory {
                    Button(L10n.tr("查看报告")) { s.showBatchExportReport = true }
                        .controlSize(.small)
                }
                Button { s.showExportReceipt = false } label: { Image(systemName: "xmark") }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .controlSize(.small)
                    .help(L10n.tr("关闭"))
                    .accessibilityLabel(L10n.tr("关闭导出回执"))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 560)
            .environment(\.workspaceInsideGlassSurface, true)
            .workspaceGlassSurface(cornerRadius: 12)
            .shadow(color: Color.black.opacity(0.20), radius: 12, y: 4)
            .padding(.bottom, bottomClearance)
            .transition(accessOptions.reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("导出回执") + " " + receipt.title + " " + countLine(receipt))
        }
    }
}
