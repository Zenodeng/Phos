import SwiftUI

// MARK: - Premium workspace shell
// The editing engine and Inspector remain unchanged; this file owns the visual shell,
// so the high-frequency editing controls stay stable while the workspace gains hierarchy.

struct PremiumMainWindow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(spacing: 0) {
            PremiumTopBar()
            HSplitView {
                PremiumBrowserPane()
                    .frame(width: 320)
                PremiumWorkspace()
                    .frame(minWidth: 540, maxWidth: .infinity)
                InspectorPane()
                    .frame(width: 360)
                    .disabled(s.source == nil)
            }
            PremiumStatusBar()
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .disabled(s.syncRunning)
        .sheet(isPresented: $s.showExport) { ExportSheet() }
        .sheet(isPresented: $s.showBatch) { BatchSheet() }
        .sheet(isPresented: $s.showMerge) { MergeSheet() }
        .sheet(isPresented: $s.showSync) { SyncSheet() }
        .sheet(isPresented: $s.showSnapshots) { SnapshotSheet() }
        .alert("操作未完成", isPresented: Binding(get: { s.workflowError != nil }, set: { if !$0 { s.workflowError = nil } })) {
            Button(L10n.tr("好")) { s.workflowError = nil }
        } message: { Text(L10n.tr(s.workflowError ?? "")) }
    }
}

struct PremiumTopBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.accentColor.gradient)
                            .frame(width: 30, height: 30)
                        Image(systemName: "camera.aperture")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(L10n.tr("PHOS"))
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .tracking(1.4)
                        Text(s.folder?.lastPathComponent ?? "编辑工作区")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .frame(width: 176, alignment: .leading)

                HStack(spacing: 4) {
                    PremiumToolButton(icon: "folder", label: "打开", help: "打开文件夹（⌘O）") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true; panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { s.openFolder(url) }
                    }
                    PremiumToolButton(icon: "square.on.square", label: "对比", active: s.showBefore, help: "前后对比 (B)") { s.showBefore.toggle() }
                    PremiumToolButton(icon: "scissors", label: "裁剪", active: s.cropMode, help: "裁剪（⌘R）") { s.toggleCropMode() }
                }
                .padding(4)
                .workspaceGlassSurface(cornerRadius: 10)

                Spacer(minLength: 10)

                HStack(spacing: 6) {
                    PremiumIconButton(icon: "arrow.uturn.backward", help: "撤销（⌘Z）", disabled: !s.history.canUndo) { s.undo() }
                    PremiumIconButton(icon: "arrow.uturn.forward", help: "重做（⇧⌘Z）", disabled: !s.history.canRedo) { s.redo() }
                    Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 1, height: 18).padding(.horizontal, 2)
                    Menu {
                        ForEach(s.loadPresets()) { preset in Button(preset.name) { s.commit(preset.params) } }
                        Divider()
                        Button(L10n.tr("保存当前为预设…")) { savePreset() }
                    } label: {
                        Label(L10n.tr("预设"), systemImage: "wand.and.stars")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .menuStyle(.borderlessButton)
                    .padding(.horizontal, 8)
                    .frame(height: 28)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }

                HStack(spacing: 5) {
                    PremiumIconButton(icon: "clock.arrow.circlepath", help: "命名快照", disabled: s.source == nil) { s.showSnapshots = true }
                    PremiumIconButton(icon: "doc.on.doc", help: "复制调整", disabled: s.source == nil) { s.copyAdjustments() }
                    PremiumIconButton(icon: "arrow.triangle.2.circlepath", help: "同步调整", disabled: s.source == nil) { s.showSync = true }
                    PremiumActionButton(title: "导出", icon: "square.and.arrow.down") { s.showExport = true }
                }
                .padding(4)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            HStack(spacing: 14) {
                Text(s.current?.url.lastPathComponent ?? "未选择照片")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(s.current == nil ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if s.source != nil {
                    Text(L10n.tr("•")).foregroundStyle(.tertiary)
                    Text(L10n.tr(s.showBefore ? "原图预览" : "调整预览"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(s.showBefore ? .orange : .accentColor)
                }
                Spacer()
                HStack(spacing: 6) {
                    PremiumToggle(title: "全像素", isOn: $s.fullResPreview)
                    PremiumToggle(title: "1:1", isOn: $s.oneToOne) { s.fullResPreview = true }
                    if s.previewing { ProgressView().controlSize(.small).padding(.leading, 4) }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1) }
    }

    private func savePreset() {
        let alert = NSAlert(); alert.messageText = L10n.tr("预设名称")
        alert.addButton(withTitle: L10n.tr("保存")); alert.addButton(withTitle: L10n.tr("取消"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = L10n.tr("我的风格"); alert.accessoryView = field
        guard alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty else { return }
        var presets = s.loadPresets()
        presets.append(Preset(name: field.stringValue, params: s.params)); s.savePresets(presets)
    }
}

struct PremiumToolButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let icon: String
    let label: String
    var active = false
    var help = ""
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(L10n.tr(label)).font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(active ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9).frame(height: 26)
            .background((active ? Color.accentColor.opacity(0.13) : hovering ? Color.primary.opacity(0.07) : .clear), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(WorkspacePlainButtonStyle()).help(L10n.tr(help)).onHover { hovering = $0 }
    }
}

struct PremiumIconButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let icon: String
    let help: String
    var disabled = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 28)
                .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : Color.primary)
                .background(hovering ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(WorkspacePlainButtonStyle()).disabled(disabled).help(L10n.tr(help)).onHover { hovering = $0 }
    }
}

struct PremiumActionButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11).frame(height: 28)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(WorkspacePlainButtonStyle()).help(L10n.tr(title))
    }
}

struct PremiumToggle: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title: String
    @Binding var isOn: Bool
    var onTurnOn: (() -> Void)? = nil
    var body: some View {
        Button {
            isOn.toggle(); if isOn { onTurnOn?() }
        } label: {
            Text(L10n.tr(title)).font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isOn ? .white : .secondary)
                .padding(.horizontal, 9).frame(height: 23)
                .background(isOn ? Color.accentColor : Color.primary.opacity(0.06), in: Capsule())
        }.buttonStyle(WorkspacePlainButtonStyle())
    }
}

struct PremiumBrowserPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    private let columns = [GridItem(.adaptive(minimum: 116, maximum: 166), spacing: 12)]
    private var count: Int { s.items.filter { s.filterRating == 0 || $0.rating >= s.filterRating }.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "square.stack.3d.up.fill").foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("素材浏览")).font(.system(size: 12, weight: .bold))
                    Text(L10n.tr("\(count) 张照片")).font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    Button(L10n.tr("全部照片")) { s.filterRating = 0 }
                    ForEach(1...5, id: \.self) { rating in Button(L10n.tr("≥ \(rating) 星")) { s.filterRating = rating } }
                } label: {
                    Image(systemName: s.filterRating == 0 ? "line.3.horizontal.decrease.circle" : "star.fill")
                        .foregroundStyle(s.filterRating == 0 ? Color.secondary : Color.yellow)
                        .frame(width: 28, height: 28)
                }.menuStyle(.borderlessButton).help(L10n.tr("筛选照片"))
            }
            .padding(.horizontal, 18).padding(.vertical, 16)

            if s.items.isEmpty {
                VStack(spacing: 11) {
                    Image(systemName: "photo.stack").font(.system(size: 30, weight: .light)).foregroundStyle(.tertiary)
                    Text(L10n.tr("还没有照片")).font(.system(size: 12, weight: .semibold))
                    Text(L10n.tr("从顶部打开一个素材文件夹")).font(.system(size: 10)).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(Array(s.items.enumerated()), id: \.element.id) { index, item in
                            if s.filterRating == 0 || item.rating >= s.filterRating {
                                PremiumThumbCell(item: item, selected: index == s.currentIndex, checked: s.selectedPhotos.contains(item.id))
                                    .onTapGesture {
                                        if NSEvent.modifierFlags.contains(.command) {
                                            if s.selectedPhotos.contains(item.id) { s.selectedPhotos.remove(item.id) } else { s.selectedPhotos.insert(item.id) }
                                        } else { s.select(index) }
                                    }
                                    .onTapGesture(count: 2) { s.select(index) }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 10)
                }
            }

            HStack(spacing: 8) {
                Label(L10n.tr("已选 \(s.selectedPhotos.count)"), systemImage: "checkmark.circle")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                PremiumIconButton(icon: "checkmark.square", help: "选择当前筛选的所有照片") {
                    s.selectedPhotos = Set(s.items.filter { s.filterRating == 0 || $0.rating >= s.filterRating }.map(\.id))
                }
                PremiumIconButton(icon: "xmark", help: "清除选择") { s.selectedPhotos = [] }
                PremiumIconButton(icon: "arrow.triangle.2.circlepath", help: "同步所选照片", disabled: s.selectedPhotos.isEmpty || s.source == nil) { s.showSync = true }
            }.padding(.horizontal, 12).padding(.vertical, 9)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1) }
    }
}

struct PremiumThumbCell: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let item: PhotoItem
    let selected: Bool
    let checked: Bool
    @EnvironmentObject var s: AppState
    @Environment(\.workspaceAccessibility) private var accessOptions
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1.35, contentMode: .fit)
                    .overlay {
                        if let cg = item.thumb { Image(decorative: cg, scale: 1).resizable().scaledToFill() }
                        else { Rectangle().fill(.quaternary); ProgressView().controlSize(.small) }
                    }
                    .clipped()
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 1) {
                        ForEach(1...5, id: \.self) { i in Image(systemName: i <= item.rating ? "star.fill" : "star").font(.system(size: 7)).foregroundStyle(i <= item.rating ? .yellow : .white.opacity(0.8)) }
                    }.padding(.horizontal, 5).padding(.vertical, 4).background(.black.opacity(0.55), in: Capsule()).padding(6)
                }
                Button {
                    if checked { s.selectedPhotos.remove(item.id) } else { s.selectedPhotos.insert(item.id) }
                } label: {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(checked ? Color.accentColor : .white)
                        .shadow(radius: 2).padding(7)
                }.buttonStyle(WorkspacePlainButtonStyle()).help(L10n.tr("选择用于同步"))
            }
            .background(Color.black.opacity(0.12), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(selected ? Color.accentColor : Color.primary.opacity(0.10), lineWidth: selected ? 2 : 1))
            Text(item.url.deletingPathExtension().lastPathComponent)
                .font(.system(size: 10, weight: selected ? .bold : .medium)).foregroundStyle(selected ? .primary : .secondary)
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .scaleEffect(hovering && !selected && !accessOptions.reduceMotion ? WorkspaceMotion.Scale.hoverSubtle : 1)
        .workspaceMotion(accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions), value: hovering)
        .onHover { hovering = $0 }
    }
}

struct PremiumWorkspace: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        VStack(spacing: 0) {
            CanvasPane()
                .overlay(alignment: .topLeading) {
                    if s.source != nil {
                        HStack(spacing: 7) {
                            Circle().fill(s.showBefore ? .orange : .green).frame(width: 6, height: 6)
                            Text(L10n.tr(s.showBefore ? "原图" : "实时预览")).font(.system(size: 10, weight: .bold))
                            Text(L10n.tr(s.oneToOne ? "100%" : "适合窗口")).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).frame(height: 27)
                        .workspaceGlassCapsule().padding(14)
                    }
                }
            PremiumHistogramBar()
        }
        .background(Color(nsColor: .rfCanvas))
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1) }
        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1) }
    }
}

struct PremiumHistogramBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        HStack(spacing: 12) {
            HistogramView(bins: s.hist).frame(width: 238, height: 54)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr(s.showBefore ? "原始影像" : "调整后影像")).font(.system(size: 11, weight: .bold))
                Text(s.sourceSize == .zero ? "等待载入" : String(format: "%d × %d", Int(s.sourceSize.width), Int(s.sourceSize.height)))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(L10n.tr("预览质量")).font(.system(size: 9, weight: .medium)).foregroundStyle(.secondary)
                Text(s.lastPreviewScale >= 0.999 ? "全像素" : String(format: L10n.tr("%d%% 代理"), Int(s.lastPreviewScale * 100)))
                    .font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundStyle(s.lastPreviewScale >= 0.999 ? .green : .secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.92))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1) }
    }
}

/// V06：底栏预览质量胶囊的读数——把「请求模式」与「实际显示帧」分开。
/// 请求代理时显示「代理 1467×2200 · 67%」；开启全像素后显示实际帧「全像素 4128×6192」；
/// 全像素尚未渲完时标「加载中…」；悬停帮助同时给出原片尺寸。
struct PreviewQualityReadout: Equatable {
    /// 请求模式（开关状态）：全像素 / 代理。
    var mode: String
    /// 实际显示帧：尺寸 · 实际比例，或加载中提示。
    var detail: String
    var help: String
    /// 实际帧是否是降采样代理（不是请求模式）。
    var showsProxy: Bool
    var loading: Bool

    @MainActor
    static func make(for s: AppState) -> PreviewQualityReadout {
        let requestedFull = s.fullResPreview || s.oneToOne
        let frame = s.displayFrame
        let actualFull = frame?.fullResolution == true
        let proxyScale = frame?.proxyScale ?? 1
        let showsProxy = frame != nil && !actualFull && proxyScale < 0.999
        let framePixels = frame.map { "\($0.image.width)×\($0.image.height)" }
        let originalDim: String? = {
            if let sz = s.current?.pixelSize, sz.width >= 1, sz.height >= 1 {
                return "\(Int(sz.width.rounded()))×\(Int(sz.height.rounded()))"
            }
            if s.sourceSize.width >= 1, s.sourceSize.height >= 1 {
                return "\(Int(s.sourceSize.width.rounded()))×\(Int(s.sourceSize.height.rounded()))"
            }
            return nil
        }()
        let originalText = originalDim.map { L10n.tr("原片") + " " + $0 } ?? L10n.tr("原片尺寸未知")

        if requestedFull {
            if actualFull, let fp = framePixels {
                return PreviewQualityReadout(
                    mode: L10n.tr("全像素"),
                    detail: fp,
                    help: "\(L10n.tr("已开启全像素预览，当前显示完整原片像素")) · \(originalText) · \(fp)",
                    showsProxy: false, loading: false
                )
            }
            let still = framePixels.map { L10n.tr("当前仍显示") + " " + $0 } ?? ""
            let detail = still.isEmpty ? L10n.tr("加载中…") : L10n.tr("加载中…") + " · " + still
            return PreviewQualityReadout(
                mode: L10n.tr("全像素"),
                detail: detail,
                help: "\(L10n.tr("正在按原片全分辨率渲染，完成前先显示上一帧")) · \(originalText)",
                showsProxy: showsProxy, loading: true
            )
        }

        if showsProxy, let fp = framePixels {
            let percent = Int((proxyScale * 100).rounded())
            return PreviewQualityReadout(
                mode: L10n.tr("代理"),
                detail: "\(fp) · \(percent)%",
                help: "\(L10n.tr("当前为代理预览，实际显示帧"))：\(fp)（\(String(format: L10n.tr("约为原片 %d%%"), percent))） · \(originalText) · \(L10n.tr("点击开启全像素预览"))",
                showsProxy: true, loading: false
            )
        }
        if let fp = framePixels {
            return PreviewQualityReadout(
                mode: L10n.tr("代理"),
                detail: fp + " · " + L10n.tr("原尺寸无需降采样"),
                help: "\(L10n.tr("原图不超过 2200px，无需代理降采样；实际帧即原尺寸")) · \(originalText) · \(fp)",
                showsProxy: false, loading: false
            )
        }
        return PreviewQualityReadout(
            mode: requestedFull ? L10n.tr("全像素") : L10n.tr("代理"),
            detail: L10n.tr("加载中…"),
            help: originalText,
            showsProxy: false, loading: true
        )
    }
}

struct PremiumStatusBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    private var statusDotColor: Color {
        if s.decodeFailure != nil || s.sidecarReadFailed || s.saveFailurePending != nil { return WorkspaceTokens.error }
        if s.previewing || s.jobRunning { return WorkspaceTokens.warning }
        return WorkspaceTokens.success
    }
    var body: some View {
        let quality = PreviewQualityReadout.make(for: s)
        WorkspaceGlassContainer(spacing: 8) {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle().fill(statusDotColor).frame(width: 6, height: 6)
                Text(L10n.tr(s.status))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(L10n.tr(s.status))
                if s.decodeFailure != nil {
                    Button(L10n.tr("重试")) { s.retryCurrentDecode() }
                        .buttonStyle(.borderless).font(.system(size: 10.5))
                    Button(L10n.tr("在访达中显示")) { s.revealDecodeFailureInFinder() }
                        .buttonStyle(.borderless).font(.system(size: 10.5))
                }
                if s.jobRunning {
                    if s.batchRunning { ProgressView(value: s.batchProgress).frame(width: 80) }
                    else if s.syncRunning { ProgressView(value: s.syncProgress).frame(width: 80) }
                    else if s.cullingRunning { ProgressView(value: s.cullingProgress).frame(width: 80) }
                    else if s.styleTrainingRunning { ProgressView(value: s.styleTrainingProgress).frame(width: 80) }
                    else if s.mergeRunning { ProgressView(value: s.mergeFraction).frame(width: 80) }
                    else { ProgressView().controlSize(.mini) }
                    Button(L10n.tr("取消处理")) { s.cancelJobs() }.buttonStyle(.borderless).font(.system(size: 10.5)).disabled(s.jobCancellation?.cancelled == true)
                }
            }
            .padding(.horizontal, 9).padding(.vertical, 3)
            .workspaceGlassCapsule()
            Spacer()
            Button {
                s.parameterEdits.finishCurrent()
                s.fullResPreview.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: quality.showsProxy ? "photo" : "viewfinder")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(s.fullResPreview ? WorkspaceTokens.accent : WorkspaceTokens.primaryText)
                    Text(quality.mode)
                        .font(.system(size: 10.5, weight: .semibold))
                    if quality.loading { ProgressView().controlSize(.mini).scaleEffect(0.6).frame(width: 10, height: 10) }
                    Text(quality.detail)
                        .workspaceNumericFont(size: 10, monospaced: true)
                        .opacity(0.85)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .foregroundStyle(WorkspaceTokens.primaryText)
                .workspaceGlassCapsule(selected: s.fullResPreview, interactive: true)
            }
            .buttonStyle(WorkspacePlainButtonStyle())
            .disabled(s.source == nil || s.syncRunning)
            .opacity((s.source == nil || s.syncRunning) ? 0.45 : 1)
            .help(quality.help)
            .accessibilityLabel(L10n.tr("预览质量") + "：" + quality.mode + " " + quality.detail)
            if s.current != nil {
                let summary = s.activeTargetTagSummary
                let targets = s.activeTargetPhotos
                let targetLabel = targets.count <= 1 ? s.activeTargetTitle : String(format: L10n.tr("已选 %d 张"), targets.count)
                HStack(spacing: 4) {
                    if targets.count == 1, let target = targets.first {
                        Text(target.url.pathExtension.uppercased())
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Text(targetLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: 118, alignment: .trailing)
                        .accessibilityLabel(L10n.tr("标记目标") + "：" + targetLabel)
                        .help(L10n.tr("标记目标") + "：" + targetLabel)
                    ForEach(1...5, id: \.self) { index in
                        let filled = summary.includesStar(index)
                        let mixed = summary.hasPartialStar(index)
                        Button { s.applyRatingToActiveTargets(index) } label: {
                            Image(systemName: filled ? "star.fill" : (mixed ? "star.leadinghalf.filled" : "star"))
                                .font(.system(size: 10.5)).foregroundStyle((filled || mixed) ? WorkspaceTokens.rating : .secondary.opacity(0.45))
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .disabled(!s.canMutateActiveTargets)
                        .accessibilityLabel(L10n.starAccessibilityLabel(star: index, selected: filled, mixed: mixed, itemName: targetLabel))
                        .accessibilityHint(L10n.tr("可用清除评分按钮恢复为 0 星"))
                        .help(L10n.tr("给当前目标评分：") + targetLabel)
                    }
                    Button { s.applyRatingToActiveTargets(0, allowToggleOffSingle: false) } label: {
                        Image(systemName: "star.slash")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary.opacity((summary.uniformRating ?? 0) > 0 || summary.hasMixedRatings ? 1 : 0.35))
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .disabled(!s.canMutateActiveTargets || ((summary.uniformRating ?? 0) == 0 && !summary.hasMixedRatings))
                    .accessibilityLabel(L10n.tr("清除评分") + " · " + targetLabel)
                    .help(L10n.tr("清除评分") + " · " + targetLabel)
                    Button { s.togglePickForActiveTargets() } label: {
                        Image(systemName: summary.allPicked ? "flag.fill" : (summary.somePicked ? "flag.badge.ellipsis" : "flag"))
                            .font(.system(size: 10.5))
                            .foregroundStyle((summary.allPicked || summary.somePicked) ? WorkspaceTokens.success : .secondary)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .disabled(!s.canMutateActiveTargets)
                    .help(L10n.tr(summary.allPicked ? "取消精选" : "标为精选") + " · " + targetLabel)
                    .accessibilityLabel(L10n.tr(summary.allPicked ? "取消精选" : "标为精选") + " · " + targetLabel)
                    .accessibilityValue(L10n.tr(summary.somePicked ? "部分选中" : (summary.allPicked ? "已选中" : "未选中")))
                }
                .padding(.horizontal, 9).padding(.vertical, 3)
                .workspaceGlassCapsule()
                .help(s.canMutateActiveTargets ? L10n.tr("标记目标") + "：" + targetLabel : s.isSourceProtected ? s.protectedSourceHint : L10n.tr("当前目标只读（旁档损坏或任务进行中），暂不能标记"))
            }
        }
        }
        .padding(.horizontal, 16).frame(height: 29)
    }
}
