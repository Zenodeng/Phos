import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceExportValidation {
    static func error(_ p: ExportSettings, edge: String, cutout: Bool = false, sizeLimitMB: String? = nil) -> String? {
        guard ["jpg","png","tiff","heic"].contains(p.format) else { return "请选择支持的输出格式" }
        guard let n = Int(edge), (0...100000).contains(n) else { return "长边请输入 0 至 100000 的整数，0 表示原尺寸" }
        if let sizeLimitMB, p.limitFileSize, ["jpg","heic"].contains(p.format) {
            let trimmed = sizeLimitMB.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let mb = Double(trimmed), mb.isFinite, (0.1...100.0).contains(mb) else {
                return "文件大小上限请输入 0.1 至 100 MB"
            }
        }
        guard p.quality.isFinite, (0.3...1).contains(p.quality) else { return "质量应在 0.3 至 1 之间" }
        guard [8,16].contains(p.tiffBitDepth) else { return "TIFF 位深应为 8 或 16 位" }
        if cutout && !["png","tiff"].contains(p.format) { return "透明背景请使用 PNG 或 TIFF" }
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
            .background(WorkspaceTokens.readoutColor.opacity(0.7),in:RoundedRectangle(cornerRadius:10))
    }
}

struct ExportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    var body: some View { WorkspaceOutputSheet(batch:false) }
}
struct BatchSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    var body: some View { WorkspaceOutputSheet(batch:true) }
}

private struct WorkspaceOutputSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let batch:Bool
    @EnvironmentObject private var s:AppState
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ExportSettings()
    @State private var edge = "0"
    @State private var sizeLimitMB = "4.0"
    @State private var directory = ExportPaths.defaultDir
    @State private var scope: BatchExportScope = .all
    @State private var cutout = false
    @State private var capturedPhoto:UUID?
    @State private var exportPresets: [ExportPreset] = []
    @State private var activePresetID: UUID?
    @State private var addingPreset = false
    @State private var newPresetName = ""

    private var supportsSizeLimit: Bool { ["jpg","heic"].contains(settings.format) && !cutout }
    private var validation:String? {
        WorkspaceExportValidation.error(settings, edge: edge, cutout: cutout, sizeLimitMB: supportsSizeLimit ? sizeLimitMB : nil)
    }
    private var targetCount:Int { s.exportItems(for: scope).count }
    private var disabled:Bool { validation != nil || (batch ? s.batchRunning || targetCount == 0 : s.source == nil || s.exportRunning || capturedPhoto != s.current?.id) }
    private var scopeSummary: String {
        switch scope {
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
                Text(batch ? L10n.tr("使用各张照片已保存的调整") : s.current?.url.lastPathComponent ?? L10n.tr("未选择照片"))
                    .font(.system(size:11)).foregroundStyle(WorkspaceTokens.secondaryText).lineLimit(1).truncationMode(.middle)
            }

            presetBar

            ScrollView {
                VStack(spacing:10) {
                    if batch {
                        WorkspaceFormSection(title: "导出范围") {
                            Picker(L10n.tr("导出范围"), selection: $scope) {
                                ForEach(BatchExportScope.allCases) { item in
                                    Text(L10n.tr(item.label)).tag(item)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            Text(L10n.tr(scopeSummary))
                                .font(.system(size: 11))
                                .foregroundStyle(targetCount == 0 ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                        }
                    }

                    WorkspaceFormSection(title:"文件与格式") {
                        HStack {
                            Image(systemName:"folder")
                            Text(directory.path).font(.system(size:11)).lineLimit(2).truncationMode(.middle).help(L10n.tr(directory.path))
                            Spacer(); Button(L10n.tr("更改…")) { chooseDirectory() }
                        }
                        Picker(L10n.tr("格式"),selection:$settings.format) {
                            if !cutout { Text(L10n.tr("JPEG")).tag("jpg") }
                            Text(L10n.tr("PNG")).tag("png"); Text(L10n.tr("TIFF")).tag("tiff")
                            if !cutout { Text(L10n.tr("HEIC")).tag("heic") }
                        }.pickerStyle(.segmented)
                        OutputPrecisionControls(settings:$settings)
                    }
                    WorkspaceFormSection(title:"尺寸与质量") {
                        HStack {
                            Text(L10n.tr("长边")); Spacer()
                            TextField("0",text:$edge).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width:92).accessibilityLabel(L10n.tr("输出长边"))
                            Text(L10n.tr("px")).foregroundStyle(WorkspaceTokens.secondaryText)
                        }.font(.system(size:12))
                        Text(L10n.tr("0 保留原尺寸")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)

                        if supportsSizeLimit {
                            Toggle(L10n.tr("限制文件大小上限"), isOn: $settings.limitFileSize)
                                .font(.system(size: 12))
                        }
                        if supportsSizeLimit && settings.limitFileSize {
                            HStack {
                                Text(L10n.tr("大小上限"))
                                Spacer()
                                TextField("4.0", text: $sizeLimitMB)
                                    .textFieldStyle(.roundedBorder)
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
                                .disabled(!s.params.masks.contains { $0.kind == .foreground && $0.enabled })
                        }
                    }
                    WorkspaceFormSection(title:"元数据与 HDR") {
                        Toggle(L10n.tr("保留 EXIF / IPTC / 相机元数据"), isOn: $settings.preserveMetadata)
                        Toggle(L10n.tr("移除 GPS 位置隐私信息"), isOn: $settings.stripGPS)
                            .disabled(!settings.preserveMetadata)
                        HStack {
                            Text(L10n.tr("版权署名")).font(.system(size: 11))
                            TextField(L10n.tr("例：© 2026 Photographer"), text: $settings.copyrightText)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 11))
                        }
                        Toggle(L10n.tr("导出 HDR / 广色域（Gain Map / 10-bit PQ）"), isOn: $settings.exportHDR)
                            .help(L10n.tr("HEIC（优先 10-bit）与 JPEG 均附加 ISO HDR Gain Map，兼容 SDR 与 EDR 显示；TIFF/PNG 输出 16-bit 广色域"))
                    }
                    WorkspaceFormSection(title:"水印") {
                        Toggle(L10n.tr("添加水印"),isOn:$settings.watermarkEnabled)
                        if settings.watermarkEnabled { WatermarkControls(settings:$settings) }
                    }
                    if let validation { Label(L10n.tr(validation),systemImage:"exclamationmark.circle").font(.system(size:12)).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
                }.padding(1)
            }.frame(maxHeight:485)
            Divider()
            HStack {
                Button(L10n.tr("取消"),role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr(batch ? "导出 \(targetCount) 张" : "导出…")) { confirm() }
                    .buttonStyle(WorkspaceButtonStyle(prominent:true)).keyboardShortcut(.defaultAction).disabled(disabled)
            }
        }.padding(20).frame(width:452).workspaceGlassPanel()
            .onAppear {
                settings = s.exportSettings
                edge = String(settings.maxLongEdge)
                sizeLimitMB = Self.formatMB(settings.maxFileSizeKB)
                scope = s.defaultBatchExportScope
                capturedPhoto = s.current?.id
                exportPresets = s.loadExportPresets()
                activePresetID = exportPresets.first(where: { $0.settings == settings })?.id
            }
            .onChange(of: cutout) { _, on in
                if on && !["png","tiff"].contains(settings.format) { settings.format = "png" }
            }
            .onChange(of: settings) { _, _ in syncPresetHighlight() }
            .onChange(of: edge) { _, _ in syncPresetHighlight() }
            .onChange(of: sizeLimitMB) { _, _ in syncPresetHighlight() }
    }

    @ViewBuilder
    private var presetBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tr("导出预设"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(exportPresets) { preset in
                            Button(preset.builtin ? L10n.tr(preset.name) : preset.name) {
                                applyPreset(preset)
                            }
                            .buttonStyle(WorkspaceButtonStyle(selected: activePresetID == preset.id))
                            .controlSize(.mini)
                            .contextMenu {
                                Button(L10n.tr("套用预设")) { applyPreset(preset) }
                                if !preset.builtin {
                                    Divider()
                                    Button(L10n.tr("删除预设"), role: .destructive) { deletePreset(preset) }
                                }
                            }
                        }
                    }
                }
                Button {
                    newPresetName = ""
                    addingPreset.toggle()
                } label: {
                    Image(systemName: addingPreset ? "xmark" : "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(WorkspaceButtonStyle(selected: addingPreset))
                .controlSize(.mini)
                .help(L10n.tr("将当前导出设置存为新预设"))
            }

            if addingPreset {
                HStack(spacing: 6) {
                    TextField(L10n.tr("输入预设名称，如：朋友圈 2560px"), text: $newPresetName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit { saveNewPreset() }
                    Button(L10n.tr("保存")) { saveNewPreset() }
                        .controlSize(.mini)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .disabled(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || validation != nil)
                }
            }
        }
    }

    private static func formatMB(_ kb: Int) -> String {
        let mb = Double(max(kb, 100)) / 1024.0
        return String(format: "%.1f", mb)
    }

    private func builtSettingsSnapshot() -> ExportSettings? {
        guard let n = Int(edge), (0...100000).contains(n) else { return nil }
        var committed = settings
        committed.maxLongEdge = n
        if supportsSizeLimit && committed.limitFileSize {
            let trimmed = sizeLimitMB.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let mb = Double(trimmed), mb.isFinite, (0.1...100.0).contains(mb) else { return nil }
            committed.maxFileSizeKB = max(100, Int((mb * 1024.0).rounded()))
        }
        return committed
    }

    private func applyPreset(_ preset: ExportPreset) {
        var next = preset.settings
        if cutout && !["png","tiff"].contains(next.format) {
            next.format = "png"
        }
        settings = next
        edge = String(next.maxLongEdge)
        sizeLimitMB = Self.formatMB(next.maxFileSizeKB)
        activePresetID = preset.id
    }

    private func saveNewPreset() {
        let clean = String(newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !clean.isEmpty, let snap = builtSettingsSnapshot() else { return }
        let preset = ExportPreset(name: clean, settings: snap, builtin: false)
        var next = exportPresets
        next.append(preset)
        if s.saveExportPresets(next) {
            exportPresets = next
            activePresetID = preset.id
            addingPreset = false
            newPresetName = ""
        }
    }

    private func deletePreset(_ preset: ExportPreset) {
        guard !preset.builtin else { return }
        let next = exportPresets.filter { $0.id != preset.id }
        if s.saveExportPresets(next) {
            exportPresets = next
            if activePresetID == preset.id { activePresetID = nil }
        }
    }

    private func syncPresetHighlight() {
        guard let snap = builtSettingsSnapshot() else { activePresetID = nil; return }
        activePresetID = exportPresets.first(where: { $0.settings == snap })?.id
    }

    private func chooseDirectory() {
        let p = WorkspaceWindowModel.makeFolderPanel(directory: directory, canCreateDirectories: true)
        if p.runModal() == .OK, let url = p.url { directory = url }
    }
    private func confirm() {
        guard !disabled, let committed = builtSettingsSnapshot() else { return }
        if batch {
            s.exportSettings = committed
            UserDefaults.standard.set(directory.path,forKey:ExportPaths.key)
            let destination = directory, chosenScope = scope
            s.startBatchExport(to: destination, scope: chosenScope)
            dismiss()
        } else {
            let p = NSSavePanel(); p.directoryURL = directory
            p.canCreateDirectories = true
            p.nameFieldStringValue = (s.current?.url.deletingPathExtension().lastPathComponent ?? "out")+"."+committed.format
            if p.runModal() == .OK, let url = p.url {
                guard capturedPhoto == s.current?.id else { return }
                s.exportSettings = committed
                UserDefaults.standard.set(directory.path,forKey:ExportPaths.key)
                if cutout { s.exportCutout(to:url) } else { s.exportCurrent(to:url) }
                dismiss()
            }
        }
    }
}
