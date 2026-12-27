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
                    Text(L10n.tr("标题")).frame(minWidth: 78, alignment: .leading)
                    TextField(L10n.tr("选片"), text: $options.title)
                        .textFieldStyle(WorkspaceTextFieldStyle())
                }.font(.system(size: 12))
                HStack {
                    Text(L10n.tr("摄影师")).frame(minWidth: 78, alignment: .leading)
                    TextField(L10n.tr("可选署名"), text: $options.photographer)
                        .textFieldStyle(WorkspaceTextFieldStyle())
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
                HStack {
                    Text(L10n.tr("预览长边")).font(.system(size: 12)).foregroundStyle(WorkspaceTokens.secondaryText).frame(minWidth: 64, alignment: .leading)
                    WorkspaceGlassSegmentedControl(selection: $options.thumbLongEdge, options: [1200, 1600, 2048]) { edge in
                        Text("\(edge) px")
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("预览长边"))
                }

                HStack {
                    Text(L10n.tr("主题")).font(.system(size: 12)).foregroundStyle(WorkspaceTokens.secondaryText).frame(minWidth: 64, alignment: .leading)
                    WorkspaceGlassSegmentedControl(selection: $options.theme, options: ["auto", "light", "dark"]) { theme in
                        Text(L10n.tr(theme == "auto" ? "跟随系统" : theme == "light" ? "浅色" : "深色"))
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("主题"))
                }

                Toggle(L10n.tr("保留原文件名"), isOn: $options.showFilename)
                Toggle(L10n.tr("允许客户打星"), isOn: $options.allowStar)
                Toggle(L10n.tr("允许客户备注"), isOn: $options.allowNote)
                Toggle(L10n.tr("叠加当前导出水印"), isOn: $options.includeWatermark)
                    .disabled(!s.exportSettings.watermarkEnabled)
                    .help(s.exportSettings.watermarkEnabled ? L10n.tr("将导出水印叠在选片预览图上") : L10n.tr("请先在导出设置中开启水印"))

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
                    Text(L10n.tr("标题")).frame(minWidth: 56, alignment: .leading)
                    TextField(L10n.tr("可选页眉标题"), text: $options.title)
                        .textFieldStyle(WorkspaceTextFieldStyle())
                }.font(.system(size: 12))

                HStack {
                    Text(L10n.tr("纸张")).font(.system(size: 12)).foregroundStyle(WorkspaceTokens.secondaryText).frame(minWidth: 56, alignment: .leading)
                    WorkspaceGlassSegmentedControl(selection: $options.paper, options: ["A4", "A3", "Letter"]) { paper in
                        Text(paper)
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("纸张"))
                }

                HStack {
                    Text(L10n.tr("方向")).font(.system(size: 12)).foregroundStyle(WorkspaceTokens.secondaryText).frame(minWidth: 56, alignment: .leading)
                    WorkspaceGlassSegmentedControl(selection: $options.landscape, options: [true, false]) { isLandscape in
                        Text(L10n.tr(isLandscape ? "横向" : "纵向"))
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("方向"))
                }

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

            // 实时版面网格缩略预览
            let cols = max(1, min(8, options.columns))
            let rows = max(1, min(10, options.rows))
            let ratio: CGFloat = options.paper == "Letter" ? (options.landscape ? 11.0 / 8.5 : 8.5 / 11.0) : (options.landscape ? 1.414 : 0.707)
            HStack {
                Spacer()
                VStack(spacing: 3) {
                    if !options.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(options.title)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(options.darkBackground ? .white.opacity(0.85) : .black.opacity(0.75))
                            .lineLimit(1)
                    }
                    VStack(spacing: 2.5) {
                        ForEach(0..<min(rows, 5), id: \.self) { r in
                            HStack(spacing: 2.5) {
                                ForEach(0..<min(cols, 6), id: \.self) { c in
                                    RoundedRectangle(cornerRadius: 1.5)
                                        .fill(options.darkBackground ? Color.white.opacity(0.18) : Color.black.opacity(0.10))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .stroke(options.darkBackground ? Color.white.opacity(0.22) : Color.black.opacity(0.14), lineWidth: 0.4)
                                        )
                                }
                            }
                        }
                    }
                }
                .padding(8)
                .frame(width: min(220, 118 * ratio), height: min(140, 118 / (ratio > 1 ? 1 : ratio)))
                .aspectRatio(ratio, contentMode: .fit)
                .background(options.darkBackground ? Color(white: 0.12) : Color(white: 0.97), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(WorkspaceTokens.hairline, lineWidth: 0.7))
                Spacer()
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
