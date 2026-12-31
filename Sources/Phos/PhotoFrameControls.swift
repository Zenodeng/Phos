import SwiftUI
import CoreImage

extension PhotoFrameMetadata {
    static func from(item: PhotoItem?) -> PhotoFrameMetadata {
        guard let item else { return sample }
        var meta = extract(from: item.url)
        if meta.cameraModel.isEmpty { meta.cameraModel = item.cameraModel }
        if meta.lensModel.isEmpty { meta.lensModel = item.lensModel }
        if meta.focalLengthMM == nil { meta.focalLengthMM = item.focalLength }
        if meta.aperture == nil { meta.aperture = item.aperture }
        if meta.iso == nil { meta.iso = item.iso }
        if meta.captureDateText.isEmpty, !item.captureDay.isEmpty {
            meta.captureDateText = formatExifDate(item.captureDay)
        }
        return meta
    }
}

// MARK: - 导出面板相框设置控件（严格遵守 Docs/UI-Design-Guide.md）

struct PhotoFrameControls: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @Binding var settings: ExportSettings
    let previewPhoto: CGImage?
    let previewMetadata: PhotoFrameMetadata
    let basePixelSize: CGSize

    private var estimatedOutputSize: (width: Int, height: Int) {
        var pw = Int(max(0, basePixelSize.width).rounded())
        var ph = Int(max(0, basePixelSize.height).rounded())
        if pw <= 0 || ph <= 0 {
            pw = 3000; ph = 2000
        }
        if let targetRatio = ExportSettings.cropAspectRatioValue(for: settings.cropAspect) {
            let curRatio = Double(pw) / Double(max(1, ph))
            if curRatio > targetRatio {
                pw = max(1, Int((Double(ph) * targetRatio).rounded()))
            } else {
                ph = max(1, Int((Double(pw) / targetRatio).rounded()))
            }
        }
        if settings.maxLongEdge > 0 {
            let curMax = max(pw, ph)
            if curMax > settings.maxLongEdge {
                let s = Double(settings.maxLongEdge) / Double(curMax)
                pw = max(1, Int((Double(pw) * s).rounded()))
                ph = max(1, Int((Double(ph) * s).rounded()))
            }
        }
        let hasText = settings.photoFrame.hasAnyTextOption
        return PhotoFrameRenderer.framedPixelSize(photoWidth: pw, photoHeight: ph, settings: settings.photoFrame, hasText: hasText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("相框样式"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(WorkspaceTokens.secondaryText)

            let firstRow: [PhotoFrameStyle] = [.whiteGallery, .exifBar, .polaroid]
            let secondRow: [PhotoFrameStyle] = [.filmSprocket, .blurredMatte]
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    ForEach(firstRow) { style in
                        styleButton(style)
                    }
                }
                HStack(spacing: 5) {
                    ForEach(secondRow) { style in
                        styleButton(style)
                    }
                }
            }

            WorkspaceGlassSegmentedControl(selection: $settings.photoFrame.theme, options: PhotoFrameTheme.allCases) { theme in
                Text(L10n.tr(theme.label))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .controlSize(.small)
            .accessibilityLabel(L10n.tr("相框配色"))

            SliderRow(
                label: "边框宽度",
                value: $settings.photoFrame.borderScale,
                range: 0.02...0.16,
                defaultValue: 0.06,
                decimals: 2,
                photoScoped: false
            )

            if settings.photoFrame.style != .whiteGallery {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
                    Toggle(L10n.tr("机型"), isOn: $settings.photoFrame.showCameraModel)
                        .font(.system(size: 11))
                    Toggle(L10n.tr("镜头"), isOn: $settings.photoFrame.showLens)
                        .font(.system(size: 11))
                    Toggle(L10n.tr("焦段光圈快门 ISO"), isOn: $settings.photoFrame.showExposureSettings)
                        .font(.system(size: 11))
                    Toggle(L10n.tr("拍摄日期"), isOn: $settings.photoFrame.showDate)
                        .font(.system(size: 11))
                }
            }

            HStack(spacing: 6) {
                Text(L10n.tr("自定义署名"))
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                TextField(L10n.tr("可选署名，如 @Photographer"), text: $settings.photoFrame.customSignature)
                    .textFieldStyle(WorkspaceTextFieldStyle())
                    .font(.system(size: 11))
            }

            PhotoFrameSamplePreview(
                photo: previewPhoto,
                metadata: previewMetadata,
                settings: $settings,
                estimatedSize: estimatedOutputSize
            )
            Text(L10n.tr("相框仅在导出时生成，不修改原片与旁档，且不含 GPS 位置"))
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
        }
    }

    private func styleButton(_ style: PhotoFrameStyle) -> some View {
        let selected = settings.photoFrame.style == style
        return Button {
            settings.photoFrame.style = style
        } label: {
            Text(L10n.tr(style.shortLabel))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(WorkspaceButtonStyle(selected: selected))
        .controlSize(.small)
        .help(L10n.tr(style.label))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PhotoFrameSamplePreview: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let photo: CGImage?
    let metadata: PhotoFrameMetadata
    @Binding var settings: ExportSettings
    let estimatedSize: (width: Int, height: Int)
    @State private var rendered: CGImage?
    @State private var showLargePreview = false

    private var key: String {
        let pf = settings.photoFrame
        return [
            pf.style.rawValue,
            pf.theme.rawValue,
            String(format: "%.3f", pf.borderScale),
            String(pf.showCameraModel),
            String(pf.showLens),
            String(pf.showExposureSettings),
            String(pf.showDate),
            pf.customSignature,
            settings.cropAspect,
            metadata.displayCamera,
            metadata.exposureLine,
            photo.map { "\($0.width)x\($0.height)" } ?? "gradient"
        ].joined(separator: "|")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                showLargePreview = true
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                    if let rendered {
                        Image(decorative: rendered, scale: 1, orientation: .up)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .padding(6)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    HStack(spacing: 3) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text(L10n.tr("放大预览"))
                            .font(.system(size: 9.5, weight: .medium))
                    }
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .workspaceGlassChip(selected: false, capsule: true, compact: true)
                    .padding(6)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 156)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(WorkspaceTokens.hairline, lineWidth: 0.5)
                        .allowsHitTesting(false)
                )
            }
            .buttonStyle(WorkspacePlainButtonStyle())
            .help(L10n.tr("点击打开高清大尺寸预览"))
            .accessibilityLabel(L10n.tr("相框小样预览 · 点击放大"))
            .accessibilityHint(L10n.tr("点击打开高清大尺寸预览"))

            HStack {
                Text(L10n.tr("相框小样预览 · 点击放大"))
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Text(verbatim: "\(estimatedSize.width) × \(estimatedSize.height) px")
                    .workspaceNumericFont(size: 10)
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
        }
        .task(id: key) {
            let p = photo
            let m = metadata
            let s = settings.photoFrame
            let crop = settings.cropAspect
            let aspect: CGFloat = p.map { CGFloat($0.width) / max(1, CGFloat($0.height)) } ?? (3.0 / 2.0)
            let img = await Task.detached(priority: .userInitiated) {
                PhotoFrameRenderer.renderPreviewSample(
                    aspect: aspect, photo: p, settings: s, metadata: m, longEdge: 720, cropAspect: crop
                )
            }.value
            guard !Task.isCancelled else { return }
            rendered = img
        }
        .sheet(isPresented: $showLargePreview) {
            PhotoFrameLargePreviewSheet(
                photo: photo,
                metadata: metadata,
                settings: $settings,
                estimatedSize: estimatedSize
            )
            .workspaceNestedSheet()
        }
    }
}

private enum ExportPreviewZoom: String, CaseIterable, Identifiable {
    case fit
    case p100
    case p150

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fit: return "适合"
        case .p100: return "100%"
        case .p150: return "150%"
        }
    }

    var scale: CGFloat {
        switch self {
        case .fit: return 1.0
        case .p100: return 1.0
        case .p150: return 1.5
        }
    }
}

private struct PhotoFrameLargePreviewSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @Environment(\.dismiss) private var dismiss
    let photo: CGImage?
    let metadata: PhotoFrameMetadata
    @Binding var settings: ExportSettings
    let estimatedSize: (width: Int, height: Int)

    @State private var rendered: CGImage?
    @State private var rendering = false
    @State private var zoom: ExportPreviewZoom = .fit

    private var renderKey: String {
        let pf = settings.photoFrame
        return [
            pf.style.rawValue,
            pf.theme.rawValue,
            String(format: "%.3f", pf.borderScale),
            String(pf.showCameraModel),
            String(pf.showLens),
            String(pf.showExposureSettings),
            String(pf.showDate),
            pf.customSignature,
            settings.cropAspect,
            String(settings.watermarkEnabled),
            settings.watermarkKind,
            settings.watermarkText,
            settings.watermarkImagePath,
            settings.watermarkPosition,
            String(format: "%.3f", settings.watermarkScale),
            String(format: "%.3f", settings.watermarkOpacity),
            String(format: "%.1f", settings.watermarkRotation),
            String(format: "%.3f", settings.watermarkMargin),
            String(settings.watermarkDarkText),
            metadata.displayCamera,
            metadata.exposureLine,
            photo.map { "\($0.width)x\($0.height)" } ?? "gradient"
        ].joined(separator: "|")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "photo.artframe")
                    .foregroundStyle(WorkspaceTokens.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("相框高清预览"))
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(L10n.tr(settings.photoFrame.style.label)) · \(estimatedSize.width) × \(estimatedSize.height) px")
                        .workspaceNumericFont(size: 11)
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer()
                WorkspaceGlassSegmentedControl(selection: $zoom, options: ExportPreviewZoom.allCases) { item in
                    Text(L10n.tr(item.label))
                        .lineLimit(1)
                }
                .controlSize(.small)
                .frame(width: 186)
                .accessibilityLabel(L10n.tr("预览缩放"))

                Button(L10n.tr("关闭"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }

            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: WorkspaceTokens.canvasNSColor))

                if let rendered {
                    if zoom == .fit {
                        Image(decorative: rendered, scale: 1, orientation: .up)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
                            .padding(18)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                zoom = .p100
                            }
                    } else {
                        ScrollView([.horizontal, .vertical]) {
                            let targetW = max(1, CGFloat(rendered.width) * zoom.scale)
                            let targetH = max(1, CGFloat(rendered.height) * zoom.scale)
                            Image(decorative: rendered, scale: 1, orientation: .up)
                                .resizable()
                                .frame(width: targetW, height: targetH)
                                .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
                                .padding(24)
                                .onTapGesture(count: 2) {
                                    zoom = .fit
                                }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if rendering && rendered != nil {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                        .workspaceGlassCapsule()
                        .padding(12)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(WorkspaceTokens.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(PhotoFrameStyle.allCases) { style in
                        let selected = settings.photoFrame.style == style
                        Button {
                            settings.photoFrame.style = style
                        } label: {
                            Text(L10n.tr(style.shortLabel))
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: selected))
                        .controlSize(.small)
                        .help(L10n.tr(style.label))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Spacer(minLength: 8)
                WorkspaceGlassSegmentedControl(selection: $settings.photoFrame.theme, options: PhotoFrameTheme.allCases) { theme in
                    Text(L10n.tr(theme.label))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .controlSize(.small)
                .frame(width: 240)
                .accessibilityLabel(L10n.tr("相框配色"))
            }
        }
        .padding(18)
        .frame(width: 840, height: 640)
        .task(id: renderKey) {
            rendering = true
            let p = photo
            let m = metadata
            let s = settings
            let aspect: CGFloat = p.map { CGFloat($0.width) / max(1, CGFloat($0.height)) } ?? (3.0 / 2.0)
            let img = await Task.detached(priority: .userInitiated) {
                PhotoFrameRenderer.renderExportPreview(
                    photo: p, aspect: aspect, settings: s, metadata: m, longEdge: 1800
                )
            }.value
            guard !Task.isCancelled else { return }
            rendered = img
            rendering = false
        }
    }
}
