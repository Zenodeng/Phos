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
        }
    }
}

/// 首次启动 / 帮助菜单入口的 3 页新手入门向导（全部点按化，零终端操作）
struct WelcomeGuideSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var libRawInstalling = false
    @State private var libRawInstalled = LibRawEngine.shared.isAvailable
    @State private var lutInstalling = false
    @State private var lutCount = FilmLUTHub.shared.installedCuratedCount
    @State private var modelInstalling = false
    @State private var modelCount = AIModelHub.shared.installedCount
    @State private var extensionNote = ""
    @State private var extensionTask: Task<Void, Never>?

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
                Picker("", selection: $page) {
                    Text(L10n.tr("1. 认识工作区")).tag(0)
                    Text(L10n.tr("2. 30 秒上手")).tag(1)
                    Text(L10n.tr("3. 按需装扩展")).tag(2)
                }
                .pickerStyle(.segmented)
                .frame(width: 340)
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
                    markCompleted()
                    dismiss()
                }
                .controlSize(.regular)

                Button {
                    markCompleted()
                    dismiss()
                    s.showUserManual = true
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
                        markCompleted()
                        dismiss()
                        s.loadDemoPhotos(startTutorial: true)
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .controlSize(.regular)
                }
            }
        }
        .padding(22)
        .frame(width: 660)
        .onDisappear {
            extensionTask?.cancel()
            markCompleted()
        }
    }

    private var welcomeWorkspacePage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("零账号、零订阅、照片永不上传。所有 RAW 解码、32-bit 调色与本地 AI 都在这台 Mac 上直接完成。"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                guideCard(
                    icon: "rectangle.leftthird.inset.filled",
                    title: "A · 沉浸编辑",
                    desc: "左侧纵向列表 + 中央大画布，适合逐张精修、拉曲线、加蒙版与透视校正。快捷键 ⌃⌘A。"
                )
                guideCard(
                    icon: "film.stack",
                    title: "B · 连续选片",
                    desc: "底部横向胶片条 + 网格/双图同屏对比，用 1–5 打星、P 标记、X 淘汰快速筛片。快捷键 ⌃⌘B。"
                )
            }

            HStack(spacing: 12) {
                Button {
                    markCompleted()
                    dismiss()
                    s.loadDemoPhotos(startTutorial: true)
                } label: {
                    Label(L10n.tr("载入 3 张内置练习样张并开始 4 步导览"), systemImage: "wand.and.stars")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))

                Button {
                    markCompleted()
                    dismiss()
                    if let win = NSApp.keyWindow {
                        let p = WorkspaceWindowModel.makeFolderPanel(directory: s.folder)
                        if p.runModal() == .OK, let u = p.url { s.openFolder(u) }
                        _ = win
                    }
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
                                detail: "键盘 ←/→ 切换照片，按 1–5 打星，P 标记保留，X 淘汰；按 G 进网格视图、C 双图对比。")
                workflowStepRow(num: "2", icon: "sun.max.fill", title: "调光影与 32-bit 场景参考 OpenDRT",
                                detail: "先点顶部「自动影调」打底，大光比或 HDR 照片可在「校准 → 色彩管线」切到 OpenDRT，高光平滑滚降不刺眼。")
                workflowStepRow(num: "3", icon: "theatermasks.fill", title: "局部蒙版与物理胶片印片",
                                detail: "切到「蒙版」页一键选天空/主体/皮肤独立微调；在「色彩 → 物理胶片印片 / 胶片 CLUT」套用电影质感。")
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
                busy: libRawInstalling,
                actionTitle: "一键安装"
            ) {
                libRawInstalling = true
                extensionNote = L10n.tr("正在安装可选 LibRaw 动态库…")
                extensionTask = Task {
                    do {
                        try await LibRawEngine.shared.installOneClick { msg in
                            Task { @MainActor in extensionNote = L10n.tr(msg) }
                        }
                        await MainActor.run {
                            libRawInstalled = LibRawEngine.shared.isAvailable
                            libRawInstalling = false
                            extensionNote = L10n.tr("LibRaw 已就绪！")
                        }
                    } catch LibRawInstallError.needsCommandLineTools {
                        await MainActor.run {
                            libRawInstalling = false
                            extensionNote = L10n.tr("需要 Apple 命令行工具：点击下方可唤起系统安装弹窗，完成后再点一键安装。")
                            let p = Process()
                            p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
                            p.arguments = ["--install"]
                            try? p.run()
                        }
                    } catch {
                        await MainActor.run {
                            libRawInstalling = false
                            extensionNote = error.localizedDescription
                        }
                    }
                }
            }

            extensionRow(
                icon: "film",
                title: "34 款精选胶片 LUT 包（sRGB 适配）",
                subtitle: "已安装 \(lutCount)/\(FilmLUTHub.totalCuratedCount) 款（包含 Portra / Ektar / 富士模拟 / Kodak 2383）",
                ready: lutCount >= FilmLUTHub.totalCuratedCount,
                busy: lutInstalling,
                actionTitle: lutCount > 0 ? "补全安装" : "一键下载"
            ) {
                lutInstalling = true
                extensionNote = L10n.tr("正在下载并校验精选胶片 LUT…")
                extensionTask = Task {
                    do {
                        let res = try await FilmLUTHub.shared.installAll(preferChinaMirror: AIModelHub.defaultUseChinaMirror) { msg in
                            Task { @MainActor in extensionNote = msg }
                        }
                        await MainActor.run {
                            lutCount = FilmLUTHub.shared.installedCuratedCount
                            lutInstalling = false
                            extensionNote = L10n.tr("胶片 LUT 已就绪（新增 \(res.written) 款）")
                        }
                    } catch {
                        await MainActor.run {
                            lutInstalling = false
                            extensionNote = error.localizedDescription
                        }
                    }
                }
            }

            extensionRow(
                icon: "cpu",
                title: "5 槽位 Core ML 智能引擎（去物体 / 天空 / 景深 / 降噪 / 2x超分）",
                subtitle: "已安装 \(modelCount)/\(AIModelSlot.allCases.count) 个可选模型（不装也会用内置 Metal/Vision 算法）",
                ready: modelCount == AIModelSlot.allCases.count,
                busy: modelInstalling,
                actionTitle: "一键安装全部"
            ) {
                modelInstalling = true
                extensionNote = L10n.tr("正在下载并编译未安装的 Core ML 模型…")
                extensionTask = Task {
                    do {
                        let added = try await AIModelHub.shared.downloadAllMissing(preferChinaMirror: AIModelHub.defaultUseChinaMirror) { msg in
                            Task { @MainActor in extensionNote = msg }
                        }
                        await MainActor.run {
                            modelCount = AIModelHub.shared.installedCount
                            modelInstalling = false
                            extensionNote = L10n.tr("已完成安装（本次新增 \(added) 个模型）")
                        }
                    } catch {
                        await MainActor.run {
                            modelInstalling = false
                            extensionNote = error.localizedDescription
                        }
                    }
                }
            }

            if !extensionNote.isEmpty {
                HStack(spacing: 6) {
                    if libRawInstalling || lutInstalling || modelInstalling {
                        ProgressView().controlSize(.mini)
                    }
                    Text(extensionNote)
                        .font(.caption)
                        .foregroundStyle(WorkspaceTokens.accent)
                        .lineLimit(2)
                    Spacer()
                    if libRawInstalling || lutInstalling || modelInstalling {
                        Button(L10n.tr("取消")) {
                            extensionTask?.cancel()
                            libRawInstalling = false
                            lutInstalling = false
                            modelInstalling = false
                        }
                        .controlSize(.mini)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func guideCard(icon: String, title: String, desc: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(L10n.tr(title), systemImage: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(WorkspaceTokens.accent)
            Text(L10n.tr(desc))
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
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
                .foregroundStyle(ready ? Color.green : WorkspaceTokens.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.tr(title)).font(.system(size: 12, weight: .semibold))
                Text(L10n.tr(subtitle)).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if ready {
                Text(L10n.tr("已就绪"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.green)
            } else {
                Button(L10n.tr(actionTitle), action: action)
                    .controlSize(.small)
                    .disabled(busy || libRawInstalling || lutInstalling || modelInstalling)
            }
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    private func markCompleted() {
        UserDefaults.standard.set(true, forKey: "phos.onboarding.completed.v1")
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
            return "第 1/4 步：拖动右侧「曝光 / 高光」或点击顶部「自动影调」，观察右上角直方图与高光过渡"
        }
        if !s.tutorialStepMaskDone {
            return "第 2/4 步：切到右侧「蒙版」标签，点「新建蒙版 → 选择天空 / 选择主体」体验局部调整"
        }
        if !s.tutorialStepFilmDone {
            return "第 3/4 步：打开右侧「色彩 → 物理胶片印片」或选择「胶片 CLUT」，赋予照片电影质感"
        }
        if !s.tutorialStepCompareDone {
            return "第 4/4 步：按下键盘 B 查看修图前后对比（或按 ⌘E 体验无损导出面板）"
        }
        return "恭喜！你已经走完核心修图流程，可以自由继续精修或打开自己的照片文件夹。"
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                stepBadge("光影", done: s.tutorialStepLightDone)
                stepBadge("蒙版", done: s.tutorialStepMaskDone)
                stepBadge("胶片", done: s.tutorialStepFilmDone)
                stepBadge("对比", done: s.tutorialStepCompareDone)
            }
            Divider().frame(height: 16)
            Text(L10n.tr(currentHint))
                .font(.system(size: 11, weight: .medium))
                .lineLimit(2)
            Spacer(minLength: 4)
            if allDone {
                Button {
                    s.tutorialActive = false
                } label: {
                    Text(L10n.tr("完成导览"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(WorkspaceTokens.accent, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            Button {
                s.tutorialActive = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.borderless)
            .help(L10n.tr("关闭新手导览条"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .workspaceGlassSurface(cornerRadius: 14)
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func stepBadge(_ title: String, done: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 10))
                .foregroundStyle(done ? Color.green : .secondary)
            Text(L10n.tr(title))
                .font(.system(size: 10.5, weight: done ? .semibold : .regular))
                .foregroundStyle(done ? .primary : .secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background((done ? Color.green.opacity(0.14) : Color.primary.opacity(0.06)), in: Capsule())
    }
}

/// 快捷键速查表 (`⌘/`)
struct ShortcutGuideSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    private let sections: [(title: String, items: [(key: String, desc: String)])] = [
        ("参数调节（LR 兼容与外设）", [
            (", / .", "在基本参数游标间切换上一项 / 下一项"),
            ("= / -", "增减当前选中参数（⌥ 微调，⇧ 粗调）"),
            ("悬停 + ↑ / ↓", "鼠标悬停滑块时直接微调该参数"),
            ("⌘U / ⇧⌘U / ⇧⌘R", "自动影调 / 自动白平衡 / 全部参数复位"),
            ("[ / ] · ⇧[ / ⇧]", "调整局部画笔或修补大小 / 软边羽化")
        ]),
        ("浏览与选片", [
            ("← / →", "切换上一张 / 下一张照片"),
            ("1 – 5 / 0", "为照片评 1–5 星或清除星级"),
            ("P / X", "标记保留 / 淘汰当前照片"),
            ("G / C / N / ⇧R", "网格视图 / 双图对比 / 多图同屏 / 参考锁定")
        ]),
        ("视图与对比", [
            ("B / \\ / ⌥⌘B", "整图前后对比 / 同几何分屏对比"),
            ("⇧ + 滚轮", "以指针为中心缩放画布（亦支持 ⌥/⌘ + 滚轮与双指捏合）"),
            ("⌘0 / ⌘1", "适合窗口 / 1:1 像素放大检视锐度"),
            ("⇧⌘1", "全像素预览开关（关闭加速代理）"),
            ("J / ⇧S", "高光暗部溢出警示 / 印刷软打样切换")
        ]),
        ("调色、工具与批处理", [
            ("R / M / K / O", "裁剪 / 蒙版 / 局部画笔 / 蒙版叠加显示"),
            ("A / ⇧⌘A · I", "打开 AI 修图工作台 / 查看照片信息"),
            ("⌘C / ⌘V / ⇧⌘V", "拷贝调整 / 直接粘贴 / 同步到多选照片"),
            ("⌘Z / ⇧⌘Z", "撤销 / 重做"),
            ("⌘E / ⇧⌥⌘E", "打开导出弹窗 / 按上次设置快速导出")
        ]),
        ("工作区与导航", [
            ("⌃⌘1 / ⌃⌘2 · ⌥⌘L", "切换 选片 / 编辑 工作区 · 开关横竖构图自动切换"),
            ("⌥⌘1 / ⌥⌘2", "显示或隐藏左侧照片浏览器 / 右侧调整面板"),
            ("⌘O / ⌘/", "打开照片文件夹 / 打开本快捷键与映射面板")
        ])
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Label(L10n.tr("Phos 快捷键与外设映射"), systemImage: "keyboard")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Picker("", selection: $s.shortcutGuideTab) {
                    Text(L10n.tr("快捷键速查")).tag(0)
                    Text(L10n.tr("参数键位与外设映射")).tag(1)
                    Text(L10n.tr("TourBox 原生直连")).tag(2)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 390)
                Button(L10n.tr("关闭")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Divider()
            if s.shortcutGuideTab == 0 {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(sections, id: \.title) { sec in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(L10n.tr(sec.title))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.accent)
                            ForEach(sec.items, id: \.key) { row in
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
    @State private var catalog = LibRawEngine.supportedCameraCatalog()
    @State private var installing = false
    @State private var installStatus = ""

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
                Button(L10n.tr("关闭")) { dismiss() }.keyboardShortcut(.defaultAction)
            }

            Text(L10n.tr("已覆盖 \(catalog.rawExtensions.count) 种 RAW 扩展名：\(catalog.rawExtensions.joined(separator: " "))"))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                TextField(L10n.tr("搜索相机型号（如 X-T5、A7M4、Z6、R5）…"), text: $query)
                    .textFieldStyle(.roundedBorder)
                if !LibRawEngine.shared.isAvailable {
                    Button(L10n.tr(installing ? "正在安装…" : "一键安装 LibRaw 扩充支持")) {
                        installing = true
                        Task {
                            do {
                                try await LibRawEngine.shared.installOneClick { msg in
                                    Task { @MainActor in installStatus = L10n.tr(msg) }
                                }
                                await MainActor.run {
                                    catalog = LibRawEngine.supportedCameraCatalog()
                                    installing = false
                                    installStatus = L10n.tr("LibRaw 已就绪！")
                                }
                            } catch {
                                await MainActor.run {
                                    installing = false
                                    installStatus = error.localizedDescription
                                }
                            }
                        }
                    }
                    .disabled(installing)
                }
            }

            if !installStatus.isEmpty {
                Text(installStatus).font(.caption).foregroundStyle(WorkspaceTokens.accent)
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
                    emptyText: LibRawEngine.shared.isAvailable ? "无匹配的 LibRaw 机型" : "安装可选 LibRaw 后可查看完整扩展机身列表（含最新无反与富士 X-Trans）"
                )
            }
            .frame(height: 330)
        }
        .padding(20)
        .frame(width: 680)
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
                }
                .listStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
