import SwiftUI
import AppKit

/// 轻量名词提示气泡（在专业控件旁提供 2 句人话说明，不打扰主操作）
struct HelpTipButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title: String
    let bodyText: String
    @State private var open = false

    var body: some View {
        Button {
            open.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help(L10n.tr(title))
        .popover(isPresented: $open, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr(title)).font(.system(size: 12, weight: .semibold))
                Text(L10n.tr(bodyText))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(width: 260, alignment: .leading)
            .workspacePopoverSurface()
        }
    }
}

/// These panels all write the same support directories. Keep ownership until a cancelled
/// worker actually returns, including Core ML compilation that cannot be interrupted.
@MainActor
final class ExtensionInstallSession: ObservableObject {
    static let shared = ExtensionInstallSession()

    enum Job: Equatable {
        case libRaw, films, models, model(AIModelSlot), local(AIModelSlot, URL)

        var isLocal: Bool { if case .local = self { return true }; return false }
        var startingMessage: String {
            switch self {
            case .libRaw: return L10n.tr("正在安装可选 LibRaw 动态库…")
            case .films: return L10n.tr("正在下载并校验精选胶片 LUT…")
            case .models: return L10n.tr("正在准备一键安装未装模型…")
            case .model(let slot): return L10n.tr("正在准备下载 \(slot.fileName)…")
            case .local(let slot, _): return L10n.tr("正在导入 \(slot.fileName)…")
            }
        }
    }

    @Published private(set) var job: Job?
    @Published private(set) var message = ""
    @Published private(set) var cancelling = false
    @Published private(set) var needsTools = false
    private(set) var owner: UUID?
    private(set) var lastJob: Job?
    private var task: Task<Void, Never>?
    private var generation = UUID()
    var busy: Bool { job != nil }
    var canCancel: Bool { busy && job?.isLocal != true && !cancelling }

    func start(_ request: Job, owner: UUID, mirror: Bool = AIModelHub.defaultUseChinaMirror, state: AppState) {
        guard !busy else { return }
        let id = UUID()
        generation = id
        self.owner = owner
        lastJob = request
        message = request.startingMessage
        needsTools = false
        cancelling = false
        job = request
        let progress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                guard let self, self.generation == id, self.busy, !self.cancelling else { return }
                self.message = L10n.tr(text)
            }
        }
        task = Task { [weak state] in
            let outcome: String
            do {
                try Task.checkCancellation()
                switch request {
                case .libRaw:
                    try await LibRawEngine.shared.installOneClick(progress: progress)
                    outcome = L10n.tr("LibRaw 已安装并验证通过！")
                case .films:
                    let result = try await FilmLUTHub.shared.installAll(preferChinaMirror: mirror, progress: progress)
                    outcome = result.summary
                case .models:
                    let count = try await AIModelHub.shared.downloadAllMissing(preferChinaMirror: mirror, progress: progress)
                    outcome = L10n.tr("一键安装完成，新增 \(count) 个模型")
                case .model(let slot):
                    try await AIModelHub.shared.downloadAndInstall(slot: slot, preferChinaMirror: mirror, progress: progress)
                    outcome = L10n.tr("已下载并安装 \(slot.fileName)")
                case .local(let slot, let url):
                    try await Task.detached(priority: .userInitiated) {
                        try AIModelHub.shared.install(slot: slot, from: url)
                    }.value
                    outcome = L10n.tr("已导入 \(slot.fileName)")
                }
            } catch LibRawInstallError.needsCommandLineTools {
                needsTools = !Task.isCancelled
                outcome = L10n.tr("需先安装 Apple 命令行工具（无需懂代码，点击下方按钮安装后重试）")
            } catch {
                outcome = L10n.tr("安装未完成：\(error.localizedDescription)")
            }
            message = Task.isCancelled ? L10n.tr("已取消下载，已完成的部分会保留。") : outcome
            task = nil
            job = nil
            cancelling = false
            // Resolve partial installs from disk, even if the last file failed or was cancelled.
            switch request {
            case .libRaw:
                if LibRawEngine.shared.isAvailable { state?.reloadSourceIfRawSettingsChanged() }
            case .films:
                CLUTLibrary.shared.invalidate()
            case .models, .model, .local:
                NotificationCenter.default.post(name: .phosAIModelsChanged, object: nil)
                if (request == .models || request == .model(.lama)), AIModelHub.shared.isInstalled(.lama) {
                    CoreMLInpaintingEngine.shared.preloadInBackground()
                }
                state?.render()
            }
        }
    }

    func cancel() {
        guard canCancel else { return }
        cancelling = true
        message = L10n.tr("正在取消，已安装的项目会保留…")
        task?.cancel()
    }

    func requestCommandLineTools() {
        guard !busy, needsTools else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        process.arguments = ["--install"]
        do { try process.run() }
        catch { message = error.localizedDescription }
    }
}

/// 首次启动 / 帮助菜单入口的 3 页新手入门向导（全部点按化，零终端操作）
struct WelcomeGuideSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @ObservedObject private var install = ExtensionInstallSession.shared
    @State private var installOwner = UUID()
    @State private var libRawInstalled = false
    @State private var lutCount = 0
    private var extensionNote: String {
        install.busy || install.owner == installOwner ? install.message : ""
    }
    @State private var installedModelSlots: Set<AIModelSlot> = []
    @State private var leavePrompt = false
    @State private var pendingLeave: PendingLeave? = nil
    @State private var showSlotBreakdown = false

    private enum PendingLeave { case close, later, manual, demo, openFolder, editWorkspace, browseWorkspace }
    private var anyInstalling: Bool { install.owner == installOwner && install.canCancel }
    private var modelSummary: AIModelInstallSummary { AIModelInstallSummary(installed: installedModelSlots) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 顶部页标
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 18))
                        .foregroundStyle(WorkspaceTokens.accent)
                    Text(L10n.tr("欢迎使用 Phos"))
                        .font(.system(size: 17, weight: .semibold))
                }
                Spacer()
                WorkspaceGlassSegmentedControl(selection: $page, options: [0, 1, 2]) { idx in
                    Text(L10n.tr(idx == 0 ? "1. 认识工作区" : idx == 1 ? "2. 30 秒上手" : "3. 按需装扩展"))
                }
                .controlSize(.small)
                .frame(width: 340)
                // N08/N09：关闭 = 稍后再看（下次启动仍会提醒）；下载中关闭会先确认。
                Button { leave(.close) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .workspaceGlassCapsule(interactive: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.tr("关闭"))
                .help(L10n.tr("关闭（下次启动仍会提醒）"))
            }

            Divider()

            Group {
                if page == 0 {
                    welcomeWorkspacePage
                } else if page == 1 {
                    quickWorkflowPage
                } else {
                    extensionsSetupPage
                }
            }
            .frame(maxWidth: .infinity, minHeight: 280, alignment: .topLeading)

            Divider()

            HStack {
                Button(L10n.tr("稍后再说")) {
                    leave(.later)
                }
                .controlSize(.regular)
                .help(L10n.tr("稍后再说：下次启动会再次提醒；也可从「帮助 → 新手入门向导…」重开"))

                Button {
                    leave(.manual)
                } label: {
                    Label(L10n.tr("打开交互式使用手册…"), systemImage: "book.pages")
                }
                .controlSize(.regular)

                Spacer()

                if page > 0 {
                    Button(L10n.tr("上一步")) { page -= 1 }
                        .controlSize(.regular)
                }
                if page < 2 {
                    Button(L10n.tr("下一步")) { page += 1 }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .controlSize(.regular)
                } else {
                    Button(L10n.tr("载入练习样张并演练")) {
                        leave(.demo)
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .controlSize(.regular)
                }
            }
        }
        .padding(22)
        .frame(width: 660)
        .task(id: install.job) {
            let snap = await Task.detached(priority: .utility) {
                (
                    LibRawEngine.shared.isAvailable,
                    FilmLUTHub.shared.installedCuratedCount,
                    Set(AIModelSlot.allCases.filter { AIModelHub.shared.isInstalled($0) })
                )
            }.value
            guard !Task.isCancelled else { return }
            libRawInstalled = snap.0
            lutCount = snap.1
            installedModelSlots = snap.2
        }
        // N09：下载中禁止 Esc 静默关窗；所有离开路径都先经过 leave() 确认。
        .interactiveDismissDisabled(anyInstalling)
        .alert(L10n.tr("扩展仍在下载"), isPresented: $leavePrompt) {
            Button(L10n.tr("继续下载"), role: .cancel) { pendingLeave = nil }
            Button(L10n.tr("取消下载并离开"), role: .destructive) {
                cancelAllInstalls()
                if let action = pendingLeave {
                    pendingLeave = nil
                    performLeave(action)
                }
            }
        } message: {
            Text(L10n.tr("离开会取消当前下载；已完成的部分会保留，下次打开可重新下载。"))
        }
        .onDisappear {
            // N08：关闭/稍后不再悄悄记为「已完成」——下次启动仍会提醒；帮助菜单始终可重开。
            // N09：正常情况下离开都会经过确认；万一被系统关闭也取消任务并保留已完成部分。
            if anyInstalling { cancelAllInstalls() }
        }
    }

    /// N09：下载中离开先确认——要么「继续下载」（留在本页），要么明确「取消下载并离开」。
    private func leave(_ action: PendingLeave) {
        if anyInstalling {
            pendingLeave = action
            leavePrompt = true
        } else {
            performLeave(action)
        }
    }

    private func performLeave(_ action: PendingLeave) {
        switch action {
        case .close:
            dismiss()
        case .later:
            markDeferred()
            dismiss()
        case .manual:
            markCompleted()
            dismiss()
            DispatchQueue.main.async { s.showUserManual = true }
        case .demo:
            markCompleted()
            dismiss()
            s.loadDemoPhotos(startTutorial: true)
        case .openFolder:
            markCompleted()
            let appState = s
            let startDir = s.folder
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                let p = WorkspaceWindowModel.makeFolderPanel(directory: startDir)
                p.begin { response in
                    let picked = (response == .OK) ? p.url : nil
                    Task { @MainActor in
                        guard let u = picked else { return }
                        // N01：欢迎页去打开照片也走同一套离开确认（dirty crop / 保存失败）。
                        if appState.confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) {
                            appState.openFolder(u)
                        }
                    }
                }
            }
        case .editWorkspace:
            s.enterWorkspaceFromOnboarding(.edit)
            dismiss()
        case .browseWorkspace:
            s.enterWorkspaceFromOnboarding(.browse)
            dismiss()
        }
    }

    private func cancelAllInstalls() {
        if anyInstalling { install.cancel() }
    }

    private var welcomeWorkspacePage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("零账号、零订阅、照片永不上传。所有 RAW 解码、32-bit 调色与本地 AI 都在这台 Mac 上直接完成。"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                guideCard(
                    icon: "slider.horizontal.3",
                    title: "A · 编辑工作区",
                    desc: "默认底部横向胶片条 + 中央画布 + 右侧调整面板，适合逐张精修、拉曲线、加蒙版与透视校正。快捷键 ⌃⌘2；照片列表停靠位置可在「显示 → 照片列表停靠」调整。",
                    action: { leave(.editWorkspace) }
                )
                guideCard(
                    icon: "square.grid.2x2",
                    title: "B · 选片工作区",
                    desc: "左侧照片列表与筛选 + 中央网格/双图同屏对比 + 右侧审片信息，用 1–5 打星、P 标记、X 淘汰快速筛片。快捷键 ⌃⌘1。",
                    action: { leave(.browseWorkspace) }
                )
            }

            HStack(spacing: 12) {
                Button {
                    leave(.demo)
                } label: {
                    Label(L10n.tr("载入 3 张内置练习样张并开始 4 步导览"), systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))

                Button {
                    leave(.openFolder)
                } label: {
                    Label(L10n.tr("打开我的照片文件夹…"), systemImage: "folder.badge.plus")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
            }
            .padding(.top, 4)

            Text(L10n.tr("提示：不会用命令行也没关系。所有附加组件（LibRaw、精选胶片 LUT、AI 工具）均可在软件内直接点按钮完成安装。"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var quickWorkflowPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("修完一张专业级 RAW 照片，只需要记住这四步："))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                workflowStepRow(num: "1", icon: "star.fill", title: "快速选片与打星",
                                detail: "按 ⌃⌘1 进选片工作区（左侧列表 + 中央网格）；键盘 ←/→ 切换照片，按 1–5 打星，P 标记保留，X 淘汰；按 G 进网格视图、C 双图对比。")
                workflowStepRow(num: "2", icon: "sun.max.fill", title: "调光影与 32-bit 场景参考 OpenDRT",
                                detail: "在右侧「明暗 → 基本」组点「自动」打底（面板收起时先按 ⌥⌘2 展开，或按 ⌘U）；大光比或 HDR 照片可在「色彩 → 校准 → 色彩管线」切到 OpenDRT。")
                workflowStepRow(num: "3", icon: "theatermasks.fill", title: "局部蒙版与物理胶片印片",
                                detail: "在右侧「蒙版」页一键选天空/主体/皮肤独立微调；在「色彩 → 胶片 CLUT」的「胶片显影」里套用电影质感。")
                workflowStepRow(num: "4", icon: "square.and.arrow.up", title: "前后对比与非破坏导出",
                                detail: "随时按 B 看原图对比；按 ⌘E 导出 JPEG/HEIC/16-bit TIFF（支持 HDR Gain Map 与软打样）。原图始终只读。")
            }
        }
    }

    private var extensionsSetupPage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.tr("以下扩展全部免费且可选 —— 不装也能立刻修图。需要哪项直接点击安装，无需复制终端命令："))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            extensionRow(
                icon: "camera.aperture",
                title: "LibRaw 扩展相机解码",
                subtitle: libRawInstalled ? "已安装就绪，支持最新机身与富士 X-Trans Markesteijn" : "Apple 原生 RAW 未覆盖的新相机建议安装（本机复用/自动构建）",
                ready: libRawInstalled,
                busy: install.job == .libRaw,
                actionTitle: "一键安装"
            ) {
                install.start(.libRaw, owner: installOwner, state: s)
            }

            extensionRow(
                icon: "film",
                title: "34 款精选胶片 LUT 包（sRGB 适配）",
                subtitle: "已安装 \(lutCount)/\(FilmLUTHub.totalCuratedCount) 款（包含 Portra / Ektar / 富士模拟 / Kodak 2383）",
                ready: lutCount >= FilmLUTHub.totalCuratedCount,
                busy: install.job == .films,
                actionTitle: lutCount > 0 ? "补全安装" : "一键下载"
            ) {
                install.start(.films, owner: installOwner, state: s)
            }

            extensionRow(
                icon: "cpu",
                title: modelSummary.title,
                subtitle: modelSummary.subtitle,
                ready: modelSummary.allDownloadableInstalled,
                busy: install.job == .models,
                actionTitle: modelSummary.installTitle
            ) {
                install.start(.models, owner: installOwner, state: s)
            }

            // N04：同一份 AIModelSlot 清单逐项展开——可下载 5 项与随包底座 1 项分开计数。
            DisclosureGroup(isExpanded: $showSlotBreakdown) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(modelSummary.rows) { row in
                        HStack(spacing: 6) {
                            Image(systemName: row.installed ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 10))
                                .foregroundStyle(row.installed ? WorkspaceTokens.success : Color.secondary)
                            Text(L10n.tr(row.slot.title)).font(.system(size: 10.5))
                            Text(L10n.tr(row.bundled ? "随包底座" : (row.localOnly ? "本地导入" : "可下载")))
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(L10n.tr(row.installed ? "已安装" : "未安装"))
                                .font(.system(size: 10))
                                .foregroundStyle(row.installed ? WorkspaceTokens.success : Color.secondary)
                        }
                        .padding(.horizontal, 4).padding(.vertical, 1)
                    }
                    Text(L10n.tr(modelSummary.remainingSummary))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .padding(.top, 2)
                }
                .padding(.top, 4)
            } label: {
                Text(L10n.tr("查看逐项状态（\(modelSummary.installedDownloadable)/\(AIModelInstallSummary.downloadable.count) 可下载 · \(modelSummary.installedBundled)/\(AIModelInstallSummary.bundled.count) 随包 · \(modelSummary.installedLocalOnly)/\(AIModelInstallSummary.localOnly.count) 本地）"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.accent)
            }
            .padding(.horizontal, 10)

            if !extensionNote.isEmpty {
                HStack(spacing: 6) {
                    if install.busy { ProgressView().controlSize(.mini) }
                    Text(extensionNote)
                        .font(.caption)
                        .foregroundStyle(WorkspaceTokens.accent)
                        .lineLimit(2)
                        .help(extensionNote)
                    Spacer()
                    if anyInstalling {
                        Button(L10n.tr("取消")) { cancelAllInstalls() }
                            .controlSize(.mini)
                    } else if install.needsTools {
                        Button(L10n.tr("安装 Apple 命令行工具（弹框点安装即可）")) { install.requestCommandLineTools() }
                            .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func guideCard(icon: String, title: String, desc: String, action: @escaping () -> Void) -> some View {
        // N02：两组提示本身可点，直接进入对应工作区（编辑 ⌃⌘2 / 选片 ⌃⌘1）。
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Label(L10n.tr(title), systemImage: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr(desc))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("点击进入此工作区 →"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .help(L10n.tr("点击进入对应工作区"))
    }

    private func workflowStepRow(num: String, icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(WorkspaceTokens.accent.opacity(0.18)).frame(width: 24, height: 24)
                Text(num).font(.system(size: 11, weight: .bold)).foregroundStyle(WorkspaceTokens.accent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Label(L10n.tr(title), systemImage: icon)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(L10n.tr(detail))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func extensionRow(icon: String, title: String, subtitle: String,
                              ready: Bool, busy: Bool, actionTitle: String,
                              action: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ready ? "checkmark.seal.fill" : icon)
                .font(.system(size: 16))
                .foregroundStyle(ready ? WorkspaceTokens.success : WorkspaceTokens.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr(title)).font(.system(size: 12, weight: .semibold))
                Text(L10n.tr(subtitle)).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if ready {
                Text(L10n.tr("已就绪"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.success)
            } else {
                Button(L10n.tr(actionTitle), action: action)
                    .controlSize(.small)
                    .disabled(busy || install.busy)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    private func markCompleted() {
        OnboardingProgress.record(.completed)
    }

    private func markDeferred() {
        OnboardingProgress.record(.deferred)
    }
}

/// 画布底部非模态 4 步交互演练进度条
struct InteractiveCoachBanner: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState

    private var allDone: Bool {
        s.tutorialStepLightDone && s.tutorialStepMaskDone && s.tutorialStepFilmDone && s.tutorialStepCompareDone
    }

    private var currentHint: String {
        if !s.tutorialStepLightDone {
            return "第 1/4 步：在右侧「明暗 → 基本」点「自动」（面板收起时先按 ⌥⌘2 展开），或拖动「曝光 / 高光」；观察右上角直方图与高光过渡"
        }
        if !s.tutorialStepMaskDone {
            return "第 2/4 步：切到右侧「蒙版」标签，点「新建蒙版 → 选择天空 / 选择主体」体验局部调整"
        }
        if !s.tutorialStepFilmDone {
            return "第 3/4 步：打开右侧「色彩 → 胶片 CLUT」→「胶片显影」选一款胶片，赋予照片电影质感"
        }
        if !s.tutorialStepCompareDone {
            return "第 4/4 步：按下键盘 B 查看修图前后对比（或按 ⌘E 体验无损导出面板）"
        }
        return "恭喜！你已经走完核心修图流程，可以自由继续精修或打开自己的照片文件夹。"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    stepBadge("光影", done: s.tutorialStepLightDone)
                    stepBadge("蒙版", done: s.tutorialStepMaskDone)
                    stepBadge("胶片", done: s.tutorialStepFilmDone)
                    stepBadge("对比", done: s.tutorialStepCompareDone)
                }
                Spacer(minLength: 4)
                // N03：允许点引导直接定位到当前步骤要操作的控件（面板收起时也会自动展开）。
                Button(L10n.tr("定位下一步")) { locateNextTutorialControl() }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .workspaceGlassChip(selected: true, capsule: true, compact: true)
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .help(L10n.tr("展开对应面板并定位到当前步骤要操作的控件"))
                if allDone {
                    Button {
                        s.tutorialActive = false
                    } label: {
                        Text(L10n.tr("完成导览"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .workspaceGlassChip(selected: true, capsule: true, compact: true)
                            .foregroundStyle(WorkspaceTokens.primaryText)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                }
                Button {
                    s.loadDemoPhotos(startTutorial: true, resetToFreshCopy: true)
                } label: {
                    Text(L10n.tr("用全新副本重来"))
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .workspaceGlassChip(selected: false, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .help(L10n.tr("归档当前演练修改并用原始样张重新开始"))
                Button {
                    s.tutorialActive = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                }
                .buttonStyle(.borderless)
                .help(L10n.tr("关闭新手导览条"))
            }
            Text(L10n.tr(currentHint))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(WorkspaceTokens.primaryText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .workspaceGlassSurface(cornerRadius: 14)
        .padding(.horizontal, 14)
    }

    /// N03：从收起的面板开始也能照文字完成——点一下自动展开调整面板并切到对应分类/控件。
    private func locateNextTutorialControl() {
        if !s.tutorialStepLightDone {
            s.workspaceSession?.inspectorVisible = true
            s.parameterNudge.focusParameter("exposure", revealInInspector: true)
        } else if !s.tutorialStepMaskDone {
            s.workspaceSession?.inspectorVisible = true
            s.inspectorUI.category = .masks
            s.inspectorUI.expanded["局部调整（蒙版）"] = true
        } else if !s.tutorialStepFilmDone {
            s.workspaceSession?.inspectorVisible = true
            s.inspectorUI.category = .color
            s.inspectorUI.expanded["胶片 CLUT"] = true
        } else if !s.tutorialStepCompareDone {
            s.showBefore.toggle()
        }
    }

    private func stepBadge(_ title: String, done: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 10))
                .foregroundStyle(done ? WorkspaceTokens.success : .secondary)
            Text(L10n.tr(title))
                .font(.system(size: 10.5, weight: done ? .semibold : .regular))
                .foregroundStyle(done ? .primary : .secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background((done ? WorkspaceTokens.success.opacity(0.14) : Color.primary.opacity(0.06)), in: Capsule())
    }
}

/// 快捷键速查表 (`⌘/`)
struct ShortcutGuideSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var shortcuts = ShortcutKeymapStore.shared
    private var sections: [(title: String, items: [(key: String, desc: String)])] {
        Self.quickReferenceSections(store: s.shortcutStore)
    }

    /// N14：速查表内容抽成模型层可断言的静态函数；键位统一走 `guideKeyOrNote`：
    /// 未改绑→默认键，改绑→现用键，未绑定/被占用→明确说明（不出现孤立「—」）。
    @MainActor
    static func quickReferenceSections(store: ShortcutKeymapStore) -> [(title: String, items: [(key: String, desc: String)])] {
        func keys(_ ids: String...) -> String {
            ids.map { store.guideKeyOrNote(for: $0) }.joined(separator: " / ")
        }
        return [
        ("参数调节（LR 兼容与外设）", [
            (keys("cursor.prevParam", "cursor.nextParam"), "在基本参数游标间切换上一项 / 下一项"),
            (keys("activeParam.inc", "activeParam.dec"), "增减当前选中参数（⌥ 微调，⇧ 粗调）"),
            ("悬停 + ↑ / ↓", "鼠标悬停滑块时直接微调该参数"),
            (keys("workflow.autoTone", "workflow.autoWhiteBalance", "workflow.resetAllParams"), "自动影调 / 自动白平衡 / 全部参数复位"),
            (keys("brush.sizeDec", "brush.sizeInc", "brush.featherDec", "brush.featherInc"), "调整局部画笔或修补大小 / 软边羽化")
        ]),
        ("浏览与选片", [
            ("← / →", "切换上一张 / 下一张照片"),
            ("1 – 5 / 0", "为照片评 1–5 星或清除星级"),
            (keys("workflow.pick", "builtin.reject"), "精选 / 淘汰已选照片，未勾选时作用于当前照片"),
            (keys("builtin.grid", "builtin.compare", "builtin.survey", "builtin.reference"), "网格视图 / 双图对比 / 多图同屏 / 参考锁定")
        ]),
        ("视图与对比", [
            (keys("workflow.beforeOriginal", "builtin.beforeSplit"), "整图前后对比 / 同几何分屏对比"),
            ("⇧ + 滚轮", "以指针为中心缩放画布（亦支持 ⌥/⌘ + 滚轮与双指捏合）"),
            (keys("builtin.fit", "builtin.pixel100"), "适合窗口 / 1:1 像素放大检视锐度"),
            ("⇧⌘1", "全像素预览开关（关闭加速代理）"),
            (keys("builtin.clipping", "builtin.softProof"), "高光暗部溢出警示 / 印刷软打样切换")
        ]),
        ("调色、工具与批处理", [
            (keys("workflow.cropToggle", "builtin.masks", "mask.addBrush", "mask.toggleOverlay"), "裁剪 / 蒙版 / 局部画笔 / 蒙版叠加显示"),
            (keys("workflow.aiEdit", "builtin.aiCmd", "workflow.photoInfo"), "打开 AI 修图工作台 / 查看照片信息"),
            (keys("workflow.copyAdjustments") + " · " + keys("workflow.pasteAdjustments") + " · " + keys("builtin.sync"), "拷贝调整 / 直接粘贴 / 同步到多选照片"),
            (keys("workflow.undo", "workflow.redo"), "撤销 / 重做"),
            (keys("builtin.export", "workflow.exportLastSettings"), "打开导出弹窗 / 按上次设置快速导出")
        ]),
        ("工作区与导航", [
            ("⌃⌘1 / ⌃⌘2 · ⌥⌘L", "切换 选片 / 编辑 工作区 · 开关横竖构图自动切换"),
            ("⌥⌘1 / ⌥⌘2", "显示或隐藏左侧照片浏览器 / 右侧调整面板"),
            ("⌘O / ⌘/", "打开照片文件夹 / 打开本快捷键与映射面板")
        ])
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label(L10n.tr("Phos 快捷键与外设映射"), systemImage: "keyboard")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                WorkspaceGlassSegmentedControl(selection: $s.shortcutGuideTab, options: [0, 1, 2]) { tab in
                    Text(L10n.tr(tab == 0 ? "快捷键速查" : tab == 1 ? "参数键位与外设映射" : "TourBox 原生直连"))
                }
                .controlSize(.small)
                .frame(width: 400)
                Button(L10n.tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            WorkspaceHairlineDivider()
            if s.shortcutGuideTab == 0 {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(sections, id: \.title) { sec in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(L10n.tr(sec.title))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.accent)
                            ForEach(sec.items, id: \.desc) { row in
                                HStack(alignment: .top, spacing: 8) {
                                    Text(row.key)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                                        .frame(minWidth: 96, alignment: .center)
                                    Text(L10n.tr(row.desc))
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
                }
                .frame(maxHeight: 460)
            } else if s.shortcutGuideTab == 1 {
                ShortcutCustomizationView(store: s.shortcutStore)
            } else {
                TourBoxSettingsView(controller: TourBoxController.shared)
            }
        }
        .padding(20)
        .frame(width: 780)
    }
}

/// RAW 扩展名与相机支持清单查询面板（合并 Apple CIRAWFilter + LibRaw）
struct CameraSupportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var catalog = LibRawEngine.CameraCatalogSummary(
        appleRAW: [],
        libRaw: [],
        libRawVersion: nil,
        rawExtensions: Engine.rawSet.sorted().map { ".\($0.uppercased())" }
    )
    @State private var libRawInstalled = false
    @State private var loadingCatalog = true
    @EnvironmentObject private var s: AppState
    @ObservedObject private var install = ExtensionInstallSession.shared
    @State private var installOwner = UUID()
    private var installing: Bool { install.job == .libRaw }
    private var installStatus: String { install.lastJob == .libRaw ? install.message : "" }

    private var filteredApple: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return catalog.appleRAW }
        return catalog.appleRAW.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    private var filteredLibRaw: [String] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return catalog.libRaw }
        return catalog.libRaw.filter { $0.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.tr("支持的 RAW 格式与相机机型"), systemImage: "camera.viewfinder")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button(L10n.tr("关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }

            Text(L10n.tr("已覆盖 \(catalog.rawExtensions.count) 种 RAW 扩展名：\(catalog.rawExtensions.joined(separator: " "))"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                TextField(L10n.tr("搜索相机型号（如 X-T5、A7M4、Z6、R5）…"), text: $query)
                    .textFieldStyle(WorkspaceTextFieldStyle())
                if !libRawInstalled && !loadingCatalog {
                    if installing {
                        Button(L10n.tr("取消")) { install.cancel() }
                            .disabled(!install.canCancel)
                    } else {
                        Button(L10n.tr("一键安装 LibRaw 扩充支持")) {
                            install.start(.libRaw, owner: installOwner, state: s)
                        }
                        .disabled(install.busy)
                    }
                }
            }

            if !installStatus.isEmpty {
                Text(installStatus).font(.caption).foregroundStyle(WorkspaceTokens.accent)
                if installing { Text(L10n.tr("关闭后会继续安装，可在模型中心查看进度。")).font(.caption) }
                if install.needsTools {
                    Button(L10n.tr("安装 Apple 命令行工具（弹框点安装即可）")) { install.requestCommandLineTools() }
                }
            }

            HStack(spacing: 12) {
                cameraListBox(
                    title: "Apple 系统原生 RAW（\(filteredApple.count) 款）",
                    items: filteredApple,
                    emptyText: "无匹配的 Apple RAW 机型"
                )
                cameraListBox(
                    title: catalog.libRawVersion != nil
                        ? "LibRaw \(catalog.libRawVersion!) 扩展（\(filteredLibRaw.count) 款）"
                        : "LibRaw 扩展支持（未安装）",
                    items: filteredLibRaw,
                    emptyText: libRawInstalled ? "无匹配的 LibRaw 机型" : "安装可选 LibRaw 后可查看完整扩展机身列表（含最新无反与富士 X-Trans）"
                )
            }
            .frame(height: 330)
        }
        .padding(20)
        .frame(width: 680)
        .task(id: installing) {
            let snap = await Task.detached(priority: .userInitiated) {
                (LibRawEngine.supportedCameraCatalog(), LibRawEngine.shared.isAvailable)
            }.value
            guard !Task.isCancelled else { return }
            catalog = snap.0
            libRawInstalled = snap.1
            loadingCatalog = false
        }
    }

    private func cameraListBox(title: String, items: [String], emptyText: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.tr(title))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WorkspaceTokens.accent)
            if items.isEmpty {
                Spacer()
                Text(L10n.tr(emptyText))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding()
                Spacer()
            } else {
                List(items, id: \.self) { name in
                    Text(name).font(.system(size: 11, design: .monospaced))
                        .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - N08 欢迎页离开方式与「稍后」承诺

/// N08：欢迎页三种离开方式的结果分开记：
/// - `.completed`：按「完成」类操作离开（开始演练 / 打开照片 / 打开手册）→ 不再自动弹欢迎页；
/// - `.deferred`：「稍后再说」或点关闭 → 不写 completed，下次启动继续提醒；帮助菜单始终可重开。
enum OnboardingProgress {
    enum Outcome: String { case completed, deferred }
    static let completedKey = "phos.onboarding.completed.v1"
    static let lastOutcomeKey = "phos.onboarding.lastOutcome.v1"
    static let reminderCountKey = "phos.onboarding.reminderCount.v1"

    static func shouldAutoShow(defaults: UserDefaults = .standard) -> Bool {
        !defaults.bool(forKey: completedKey)
    }

    static func record(_ outcome: Outcome, defaults: UserDefaults = .standard) {
        defaults.set(outcome.rawValue, forKey: lastOutcomeKey)
        switch outcome {
        case .completed:
            defaults.set(true, forKey: completedKey)
        case .deferred:
            // 关键：不写 completed —— 下次启动会自动重新显示欢迎页（稍后/关闭的承诺）。
            defaults.set(defaults.integer(forKey: reminderCountKey) + 1, forKey: reminderCountKey)
        }
    }
}

// MARK: - N04 模型计数（同一份 AIModelSlot 清单）

struct AIModelSlotRow: Identifiable {
    let slot: AIModelSlot
    let installed: Bool
    let bundled: Bool
    let localOnly: Bool
    var id: String { slot.rawValue }
}

/// N04：把「随包底座」「可下载」「本地导入扩展」从同一份 `AIModelSlot.allCases` 拆开计数，
/// 初装 / 部分安装 / 全部安装都能逐项核对（标题、计数、按钮和逐项列表共用这一份摘要）。
struct AIModelInstallSummary: Equatable {
    let installed: Set<AIModelSlot>

    static let all: [AIModelSlot] = AIModelSlot.allCases
    static let bundled: [AIModelSlot] = all.filter { $0.isBundled }
    static let downloadable: [AIModelSlot] = all.filter { $0.supportsRemoteDownload }
    static let localOnly: [AIModelSlot] = all.filter { !$0.isBundled && !$0.supportsRemoteDownload }

    var installedDownloadable: Int { Self.downloadable.filter { installed.contains($0) }.count }
    var installedBundled: Int { Self.bundled.filter { installed.contains($0) }.count }
    var installedLocalOnly: Int { Self.localOnly.filter { installed.contains($0) }.count }
    var missingDownloadable: Int { Self.downloadable.count - installedDownloadable }
    var allDownloadableInstalled: Bool { installedDownloadable == Self.downloadable.count }

    var title: String {
        "Core ML 扩展：\(Self.downloadable.count) 个可下载模型 + \(Self.bundled.count) 个随包底座 + \(Self.localOnly.count) 个本地扩展"
    }

    var subtitle: String {
        "可下载 \(installedDownloadable)/\(Self.downloadable.count) · 随包 \(installedBundled)/\(Self.bundled.count) · 本地扩展 \(installedLocalOnly)/\(Self.localOnly.count)（不装也会用内置 Metal/Vision 算法）"
    }

    var installTitle: String {
        allDownloadableInstalled ? "已全部安装" : "一键安装全部 \(missingDownloadable) 个可下载模型"
    }

    var remainingSummary: String {
        if allDownloadableInstalled { return "全部就绪" }
        let missing = Self.downloadable.filter { !installed.contains($0) }.map(\.title)
        return "待下载 \(missingDownloadable) 个：\(missing.joined(separator: "、"))"
    }

    var rows: [AIModelSlotRow] {
        Self.all.map {
            AIModelSlotRow(
                slot: $0,
                installed: installed.contains($0),
                bundled: $0.isBundled,
                localOnly: !$0.isBundled && !$0.supportsRemoteDownload
            )
        }
    }
}

// MARK: - N02 欢迎页两组提示直达工作区

enum OnboardingWorkspaceKind { case edit, browse }

@MainActor
extension AppState {
    /// N02：点欢迎页的 A/B 提示直接进入对应工作区（与 ⌃⌘2 / ⌃⌘1 的菜单动作等价）。
    func enterWorkspaceFromOnboarding(_ kind: OnboardingWorkspaceKind) {
        switch kind {
        case .edit:
            enterEditView(.single)
        case .browse:
            workspaceSession?.quickReviewActive = false
            workspaceSession?.bridgeStageMode = .grid
            workspaceSession?.mode = .browse
            canvasDisplayMode = .grid
        }
    }
}
