import SwiftUI
import UniformTypeIdentifiers

struct ProofingExportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var options = ProofingOptions()
    @State private var directory = ExportPaths.defaultDir
    @State private var filePanelOpen = false

    private var targetCount: Int { s.deliverableTargetItems.count }
    private var estMB: Double {
        ProofingOptions.estimatedSizeMB(count: targetCount, thumbLongEdge: options.thumbLongEdge)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("导出选片网页")).font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(L10n.tr("\(targetCount) 张照片"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            WorkspaceFormSection(title: "页面信息") {
                HStack {
                    Text(L10n.tr("标题")).frame(width: 68, alignment: .leading)
                    TextField(L10n.tr("选片"), text: $options.title)
                        .textFieldStyle(.roundedBorder)
                }.font(.system(size: 12))
                HStack {
                    Text(L10n.tr("摄影师")).frame(width: 68, alignment: .leading)
                    TextField(L10n.tr("可选署名"), text: $options.photographer)
                        .textFieldStyle(.roundedBorder)
                }.font(.system(size: 12))
                HStack {
                    Image(systemName: "folder")
                    Text(directory.path)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L10n.tr("更改…")) { chooseDirectory() }
                        .controlSize(.small)
                }
            }

            WorkspaceFormSection(title: "规格与隐私") {
                Picker(L10n.tr("预览长边"), selection: $options.thumbLongEdge) {
                    Text("1200 px").tag(1200)
                    Text("1600 px").tag(1600)
                    Text("2048 px").tag(2048)
                }.pickerStyle(.segmented)

                Picker(L10n.tr("主题"), selection: $options.theme) {
                    Text(L10n.tr("跟随系统")).tag("auto")
                    Text(L10n.tr("浅色")).tag("light")
                    Text(L10n.tr("深色")).tag("dark")
                }.pickerStyle(.segmented)

                Toggle(L10n.tr("保留原文件名"), isOn: $options.showFilename)
                Toggle(L10n.tr("允许客户打星"), isOn: $options.allowStar)
                Toggle(L10n.tr("允许客户备注"), isOn: $options.allowNote)
                Toggle(L10n.tr("叠加当前导出水印"), isOn: $options.includeWatermark)
                    .disabled(!s.exportSettings.watermarkEnabled)

                Text(String(format: L10n.tr("预计体积约 %.1f MB · 默认移除 EXIF 与 GPS"), estMB))
                    .font(.caption)
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            HStack {
                Button(L10n.tr("取消"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("导出选片网页")) {
                    s.proofingOptions = options
                    ExportPaths.setDefaultDir(directory)
                    s.startProofingExport(to: directory, options: options)
                    dismiss()
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(targetCount == 0 || s.jobRunning || filePanelOpen)
            }
        }
        .padding(20)
        .frame(width: 440)
        .workspaceGlassPanel()
        .onAppear {
            options = s.proofingOptions
            directory = ExportPaths.defaultDir
        }
    }

    private func chooseDirectory() {
        guard !filePanelOpen else { return }
        filePanelOpen = true
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: directory, canCreateDirectories: true)
        panel.begin { response in
            let picked = (response == .OK) ? panel.url : nil
            Task { @MainActor in
                filePanelOpen = false
                if let url = picked { directory = url }
            }
        }
    }
}

struct ContactSheetExportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var options = ContactSheetOptions()
    @State private var directory = ExportPaths.defaultDir
    @State private var filePanelOpen = false

    private var preparedCount: Int {
        ContactSheetRenderer.filterAndSort(s.deliverableTargetItems, options: options).count
    }

    private var pageCount: Int {
        let perPage = max(1, options.columns * options.rows)
        return preparedCount == 0 ? 0 : Int(ceil(Double(preparedCount) / Double(perPage)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("导出联系表")).font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(L10n.tr("\(preparedCount) 张 · \(pageCount) 页"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            WorkspaceFormSection(title: "页面排版") {
                HStack {
                    Text(L10n.tr("标题")).frame(width: 56, alignment: .leading)
                    TextField(L10n.tr("可选页眉标题"), text: $options.title)
                        .textFieldStyle(.roundedBorder)
                }.font(.system(size: 12))

                Picker(L10n.tr("纸张"), selection: $options.paper) {
                    Text("A4").tag("A4")
                    Text("A3").tag("A3")
                    Text("Letter").tag("Letter")
                }.pickerStyle(.segmented)

                Picker(L10n.tr("方向"), selection: $options.landscape) {
                    Text(L10n.tr("横向")).tag(true)
                    Text(L10n.tr("纵向")).tag(false)
                }.pickerStyle(.segmented)

                HStack(spacing: 14) {
                    Stepper(value: $options.columns, in: 1...8) {
                        Text("\(L10n.tr("列数")) \(options.columns)")
                    }
                    Stepper(value: $options.rows, in: 1...10) {
                        Text("\(L10n.tr("行数")) \(options.rows)")
                    }
                }.font(.system(size: 12))

                HStack(spacing: 12) {
                    Picker(L10n.tr("排序"), selection: $options.sort) {
                        Text(L10n.tr("文件名")).tag("filename")
                        Text(L10n.tr("拍摄时间")).tag("captureTime")
                        Text(L10n.tr("星级")).tag("rating")
                    }
                    Stepper(value: $options.minRating, in: 0...5) {
                        Text("\(L10n.tr("最低星级")) \(options.minRating)★")
                    }
                }.font(.system(size: 12))
            }

            WorkspaceFormSection(title: "每格信息") {
                HStack(spacing: 12) {
                    Toggle(L10n.tr("显示序号"), isOn: $options.showIndex)
                    Toggle(L10n.tr("显示文件名"), isOn: $options.showFilename)
                }
                HStack(spacing: 12) {
                    Toggle(L10n.tr("显示星级"), isOn: $options.showRating)
                    Toggle(L10n.tr("显示拍摄参数"), isOn: $options.showExif)
                }
                Toggle(L10n.tr("深色背景"), isOn: $options.darkBackground)
            }

            HStack {
                Button(L10n.tr("取消"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.tr("导出 JPEG 预览")) {
                    pickAndExport(jpegOnly: true)
                }
                .disabled(preparedCount == 0 || s.jobRunning || filePanelOpen)
                Button(L10n.tr("导出联系表")) {
                    pickAndExport(jpegOnly: false)
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(preparedCount == 0 || s.jobRunning || filePanelOpen)
            }
        }
        .padding(20)
        .frame(width: 460)
        .workspaceGlassPanel()
        .onAppear {
            options = s.contactSheetOptions
            directory = ExportPaths.defaultDir
        }
    }

    private func pickAndExport(jpegOnly: Bool) {
        guard !filePanelOpen else { return }
        filePanelOpen = true
        let panel = NSSavePanel()
        panel.directoryURL = directory
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [jpegOnly ? .jpeg : .pdf]
        let baseTitle = options.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = baseTitle.isEmpty ? "Phos" : baseTitle
        panel.nameFieldStringValue = jpegOnly ? "\(stem)-联系表.jpg" : "\(stem)-联系表.pdf"
        panel.begin { response in
            let picked = (response == .OK) ? panel.url : nil
            Task { @MainActor in
                filePanelOpen = false
                guard let url = picked else { return }
                s.contactSheetOptions = options
                ExportPaths.setDefaultDir(url.deletingLastPathComponent())
                s.startContactSheetExport(to: url, options: options, jpegPreviewOnly: jpegOnly)
                dismiss()
            }
        }
    }
}
