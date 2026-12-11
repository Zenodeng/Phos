import SwiftUI
import AppKit

/// 原生 SwiftUI 液态玻璃「Phos 交互式使用手册」，从 帮助 → Phos 交互式使用手册… 或 更多(⋯) 菜单打开。
struct InteractiveManualSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspaceAccessibility) private var glassOptions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabGlass

    @State private var selectedTab = 0
    @State private var searchQuery = ""
    @State private var selectedZoneID = "viewing"
    @State private var selectedCategory: ManualFeatureCategory = .all
    @State private var completedSteps: Set<String> = []

    private var en: Bool { L10n.isEnglish }

    private let tabs: [(id: Int, icon: String, title: String)] = [
        (0, "macwindow", "界面图解"),
        (1, "magnifyingglass", "功能速查"),
        (2, "checklist", "实战流程"),
        (3, "keyboard", "快捷键与外设")
    ]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.6)
            tabBar
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
            Divider().opacity(0.45)

            Group {
                if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedTab != 1 {
                    featureSearchBanner
                }
                switch selectedTab {
                case 0: workspaceDiagramTab
                case 1: featureCatalogTab
                case 2: workflowChecklistsTab
                default: shortcutsAndPeripheralsTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().opacity(0.55)
            footerBar
        }
        .frame(width: 820, height: 600)
    }

    // MARK: - 顶部栏与分页切换
    private var headerBar: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(L10n.tr("Phos 交互式使用手册"))
                        .font(.system(size: 16, weight: .bold))
                    Text("v\(UpdateChecker.currentVersion)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(WorkspaceTokens.accent.opacity(0.18), in: Capsule())
                        .overlay(Capsule().stroke(WorkspaceTokens.accent.opacity(0.45), lineWidth: 0.5))
                }
                Text(en ? "Click any workspace capsule, search all features & menu paths, or track editing checklists."
                        : "点击界面图解查看各胶囊按钮职责，搜索功能入口与菜单路径，或按实战清单逐步修片。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                TextField(L10n.tr("搜索功能、菜单或快捷键…"), text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .frame(width: 175)
                    .onChange(of: searchQuery) { _, next in
                        if !next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedTab == 0 {
                            selectedTab = 1
                        }
                    }
                if !searchQuery.isEmpty {
                    Button { searchQuery = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.primary.opacity(0.05), in: Capsule())
            .overlay(Capsule().stroke(Color.primary.opacity(0.10), lineWidth: 0.5))

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 28, height: 28)
                    .workspaceGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help(L10n.tr("关闭"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(tabs, id: \.id) { tab in
                let active = selectedTab == tab.id
                Button {
                    selectedTab = tab.id
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 12, weight: .medium))
                        Text(L10n.tr(tab.title))
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                    }
                    .foregroundStyle(active ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background {
                        if active {
                            Color.clear
                                .modifier(WorkspaceGlassDecoration(selected: true, radius: 10))
                                .matchedGeometryEffect(id: "manualTab", in: tabGlass)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        .animation(reduceMotion || glassOptions.reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.82), value: selectedTab)
    }

    private var featureSearchBanner: some View {
        HStack {
            Text(en ? "Filter active in Feature Finder tab." : "检测到搜索关键词，点击右侧按钮跳转到「功能速查」查看匹配结果。")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Spacer()
            Button(L10n.tr("查看功能速查")) { selectedTab = 1 }
                .buttonStyle(ManualSheetButtonStyle(compact: true))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: - 1. 界面图解
    private var workspaceDiagramTab: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(en ? "Interactive Phos Workspace Map (Click a Zone)" : "点击画布中的任意浮空胶囊或面板，查看详细按键说明")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)

                workspaceSchematicCanvas

                HStack(spacing: 10) {
                    Label(en ? "Tip: UI language moved to top menu \"Phos -> Interface Language\" (defaults to System)."
                             : "说明：界面语言已精简至顶部「Phos → 界面语言」（默认跟随系统）；全像素开关保留在底部状态栏。",
                          systemImage: "sparkles")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
            }
            .frame(maxWidth: .infinity)

            zoneInspectorCard
                .frame(width: 288)
        }
        .padding(20)
    }

    private var workspaceSchematicCanvas: some View {
        VStack(spacing: 8) {
            // 顶部胶囊区：导航 / 观看与视图 / A-B 模式 + 标题 / 对比与导出与更多
            HStack(spacing: 6) {
                zonePillButton(id: "navigation", labelZh: "导航\n列表·撤销", labelEn: "Nav\nBrowser·Undo", width: 82)
                zonePillButton(id: "viewing", labelZh: "看片与缩放\n< > · 视图▾ · 缩放▾", labelEn: "View\n< > · Mode▾ · Zoom▾", width: 122)
                zonePillButton(id: "mode", labelZh: "选片 | 编辑 + 文件名", labelEn: "Browse | Edit + Name", width: nil)
                zonePillButton(id: "actions", labelZh: "对比▾ · 打开 · 导出▾ · 面板 · ⋯", labelEn: "Cmp▾ · Open · Exp▾ · ⋯", width: 148)
            }

            // 中部工作区：照片列表 + 中央画布 + 右侧参数面板 + 右侧 6 键垂直工具条
            HStack(spacing: 8) {
                zonePanelButton(id: "browser", title: en ? "Photo List / Filmstrip\nFilter · Stars · Pick · Sync" : "照片列表 / 胶片条\n搜索 · 筛选 · 星标 · 同步", width: 92)
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                    VStack(spacing: 6) {
                        Image(systemName: "photo.artframe")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.secondary)
                        Text(en ? "32-bit EDR Metal Canvas\nScroll to Pan · ⌥/⌘ Scroll to Zoom" : "32-bit EDR Metal 画布\n双指平移 · ⌥/⌘ 滚轮缩放 · 裁剪/画笔直作用于主图")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                zonePanelButton(id: "inspector", title: en ? "Inspector\nRGB · AI · Presets\nLight · Color · Masks" : "调整面板\n直方图 · AI · 预设\n明暗 · 色彩 · 细节 · 蒙版", width: 112)
                zonePanelButton(id: "rail", title: en ? "6 Tools\nCrop\nWB\nHeal\nMask\nBrush\nUpright" : "工具条\n裁剪\n白平衡\n消除\n蒙版\n画笔\n透视", width: 52)
            }
            .frame(maxHeight: .infinity)

            // 底部状态栏
            zonePillButton(id: "status", labelZh: "底部状态栏：处理状态胶囊  |  全像素预览 (⇧⌘1) + 分辨率读数  |  格式 · 五星 · 旗标", labelEn: "Status Bar: Job Status  |  Full-Res Preview (⇧⌘1) + Pixel Readout  |  Ext · Stars · Flag", width: nil, height: 32)
        }
        .padding(10)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
    }

    @ViewBuilder
    private func zonePillButton(id: String, labelZh: String, labelEn: String, width: CGFloat?, height: CGFloat = 38) -> some View {
        let selected = selectedZoneID == id
        Button { selectedZoneID = id } label: {
            Text(en ? labelEn : labelZh)
                .font(.system(size: 9.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 6)
                .frame(maxWidth: width == nil ? .infinity : width, minHeight: height, maxHeight: height)
                .workspaceGlassSurface(cornerRadius: 10, selected: selected, interactive: true)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func zonePanelButton(id: String, title: String, width: CGFloat) -> some View {
        let selected = selectedZoneID == id
        Button { selectedZoneID = id } label: {
            Text(title)
                .font(.system(size: 9.5, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                .multilineTextAlignment(.center)
                .padding(6)
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .workspaceGlassSurface(cornerRadius: 12, selected: selected, interactive: true)
        }
        .buttonStyle(.plain)
    }

    private var zoneInspectorCard: some View {
        let zone = Self.zones.first(where: { $0.id == selectedZoneID }) ?? Self.zones[0]
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: zone.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(WorkspaceTokens.accent)
                    Text(en ? zone.titleEn : zone.titleZh)
                        .font(.system(size: 14, weight: .bold))
                }
                Text(en ? zone.summaryEn : zone.summaryZh)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.45)

                ForEach(zone.controls, id: \.nameZh) { item in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(en ? item.nameEn : item.nameZh)
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if !item.shortcut.isEmpty {
                                Text(item.shortcut)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                            }
                        }
                        Text(en ? item.descEn : item.descZh)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
                }
            }
            .padding(14)
        }
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
    }

    // MARK: - 2. 功能速查
    private var featureCatalogTab: some View {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = Self.features.filter { item in
            let catOK = selectedCategory == .all || item.category == selectedCategory
            guard catOK else { return false }
            guard !q.isEmpty else { return true }
            return item.titleZh.localizedStandardContains(q)
                || item.titleEn.localizedStandardContains(q)
                || item.menuPathZh.localizedStandardContains(q)
                || item.menuPathEn.localizedStandardContains(q)
                || item.tipZh.localizedStandardContains(q)
                || item.tipEn.localizedStandardContains(q)
                || item.shortcut.localizedStandardContains(q)
        }

        return VStack(spacing: 12) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(ManualFeatureCategory.allCases, id: \.self) { cat in
                        let active = selectedCategory == cat
                        Button {
                            selectedCategory = cat
                        } label: {
                            Text(L10n.tr(cat.rawValue))
                                .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                .foregroundStyle(active ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .workspaceGlassCapsule(selected: active, interactive: true)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 20)
            }

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(.secondary)
                    Text(L10n.tr("没有匹配的功能条目"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                        ForEach(filtered) { item in
                            featureCard(item)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }
            }
        }
        .padding(.top, 12)
    }

    private func featureCard(_ item: ManualFeature) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: item.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(en ? item.titleEn : item.titleZh)
                    .font(.system(size: 12.5, weight: .bold))
                Spacer()
                if !item.shortcut.isEmpty {
                    Text(item.shortcut)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                }
            }

            HStack(spacing: 5) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(en ? item.menuPathEn : item.menuPathZh)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Text(en ? item.tipEn : item.tipZh)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let action = item.quickAction {
                HStack {
                    Spacer()
                    Button(en ? action.labelEn : action.labelZh) {
                        triggerQuickAction(action.kind)
                    }
                    .buttonStyle(ManualSheetButtonStyle(compact: true))
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
    }

    // MARK: - 3. 实战流程
    private var workflowChecklistsTab: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(Self.workflows) { wf in
                    let doneCount = wf.steps.indices.filter { completedSteps.contains("\(wf.id)-\($0)") }.count
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: wf.icon)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(WorkspaceTokens.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(en ? wf.titleEn : wf.titleZh)
                                    .font(.system(size: 13.5, weight: .bold))
                                Text(en ? wf.subtitleEn : wf.subtitleZh)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            let allDone = doneCount == wf.steps.count
                            Text("\(doneCount)/\(wf.steps.count)")
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(allDone ? WorkspaceTokens.accent.opacity(0.18) : Color.primary.opacity(0.06), in: Capsule())
                                .overlay(Capsule().stroke(allDone ? WorkspaceTokens.accent.opacity(0.45) : Color.primary.opacity(0.10), lineWidth: 0.5))
                            if doneCount > 0 {
                                Button(L10n.tr("重置")) {
                                    for i in wf.steps.indices { completedSteps.remove("\(wf.id)-\(i)") }
                                }
                                .buttonStyle(ManualSheetButtonStyle(compact: true))
                            }
                        }

                        ProgressView(value: Double(doneCount), total: Double(max(1, wf.steps.count)))
                            .tint(WorkspaceTokens.accent)

                        VStack(spacing: 6) {
                            ForEach(Array(wf.steps.enumerated()), id: \.offset) { idx, step in
                                let key = "\(wf.id)-\(idx)"
                                let checked = completedSteps.contains(key)
                                Button {
                                    if checked { completedSteps.remove(key) }
                                    else { completedSteps.insert(key) }
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 13))
                                            .foregroundStyle(checked ? WorkspaceTokens.accent : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(en ? step.titleEn : step.titleZh)
                                                .font(.system(size: 12, weight: .medium))
                                                .strikethrough(checked, color: .secondary)
                                                .foregroundStyle(checked ? .secondary : WorkspaceTokens.primaryText)
                                            Text(en ? step.detailEn : step.detailZh)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
                }
            }
            .padding(20)
        }
    }

    // MARK: - 4. 快捷键与外设
    private var shortcutsAndPeripheralsTab: some View {
        VStack(spacing: 12) {
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    ForEach(Self.shortcutGroups, id: \.titleZh) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Label(en ? group.titleEn : group.titleZh, systemImage: group.icon)
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(WorkspaceTokens.accent)

                            ForEach(group.items, id: \.actionZh) { item in
                                HStack {
                                    Text(en ? item.actionEn : item.actionZh)
                                        .font(.system(size: 11.5))
                                    Spacer()
                                    Text(item.key)
                                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.08), in: Capsule())
                                }
                            }
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.primary.opacity(0.10), lineWidth: 0.5))
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)
                .padding(.bottom, 8)
            }

            HStack(spacing: 10) {
                Button {
                    triggerQuickAction(.shortcutCustomization)
                } label: {
                    Label(L10n.tr("快捷键与外设映射…"), systemImage: "command")
                }
                .buttonStyle(ManualSheetButtonStyle())

                Button {
                    triggerQuickAction(.tourBox)
                } label: {
                    Label(L10n.tr("TourBox 外设连接与表格映射…"), systemImage: "dial.medium")
                }
                .buttonStyle(ManualSheetButtonStyle())

                Button {
                    triggerQuickAction(.shortcutSheet)
                } label: {
                    Label(L10n.tr("快捷键速查…"), systemImage: "keyboard")
                }
                .buttonStyle(ManualSheetButtonStyle())
            }
            .padding(.bottom, 12)
        }
    }

    // MARK: - 底部操作条
    private var footerBar: some View {
        HStack(spacing: 10) {
            Button {
                triggerQuickAction(.welcomeGuide)
            } label: {
                Label(L10n.tr("新手入门向导…"), systemImage: "sparkles.rectangle.stack")
            }
            .buttonStyle(ManualSheetButtonStyle())

            Button {
                triggerQuickAction(.cameraSupport)
            } label: {
                Label(L10n.tr("查看支持的相机清单…"), systemImage: "camera")
            }
            .buttonStyle(ManualSheetButtonStyle())

            Spacer()

            Button {
                triggerQuickAction(.demoTutorial)
            } label: {
                Label(L10n.tr("开始 4 步交互演练"), systemImage: "play.circle")
            }
            .buttonStyle(ManualSheetButtonStyle())

            Button(L10n.tr("好")) {
                dismiss()
            }
            .buttonStyle(ManualSheetButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func triggerQuickAction(_ kind: ManualQuickAction.Kind) {
        dismiss()
        DispatchQueue.main.async {
            switch kind {
            case .welcomeGuide:
                s.showWelcomeGuide = true
            case .demoTutorial:
                s.loadDemoPhotos(startTutorial: true)
            case .nativeAI:
                s.nativeAITab = .edit
                s.showNativeAI = true
            case .modelHub:
                s.nativeAITab = .models
                s.showNativeAI = true
            case .shortcutCustomization:
                s.shortcutGuideTab = 1
                s.showShortcuts = true
            case .tourBox:
                s.shortcutGuideTab = 2
                s.showShortcuts = true
            case .shortcutSheet:
                s.shortcutGuideTab = 0
                s.showShortcuts = true
            case .cameraSupport:
                s.showCameraSupport = true
            }
        }
    }
}

// MARK: - 结构化手册数据模型

private enum ManualFeatureCategory: String, CaseIterable {
    case all = "全部"
    case viewing = "看片与选片"
    case tone = "光影与色彩"
    case local = "局部与消除"
    case geometry = "裁剪与透视"
    case ai = "端侧 AI"
    case export = "批处理与导出"
    case system = "外设与系统"
}

private struct ManualQuickAction {
    enum Kind {
        case welcomeGuide, demoTutorial, nativeAI, modelHub, shortcutCustomization, tourBox, shortcutSheet, cameraSupport
    }
    let kind: Kind
    let labelZh: String
    let labelEn: String
}

private struct ManualZoneControl {
    let nameZh, nameEn, shortcut, descZh, descEn: String
}

private struct ManualZoneInfo: Identifiable {
    let id, icon, titleZh, titleEn, summaryZh, summaryEn: String
    let controls: [ManualZoneControl]
}

private struct ManualFeature: Identifiable {
    let id = UUID()
    let category: ManualFeatureCategory
    let icon, titleZh, titleEn, shortcut, menuPathZh, menuPathEn, tipZh, tipEn: String
    var quickAction: ManualQuickAction? = nil
}

private struct ManualWorkflowStep {
    let titleZh, titleEn, detailZh, detailEn: String
}

private struct ManualWorkflow: Identifiable {
    let id, icon, titleZh, titleEn, subtitleZh, subtitleEn: String
    let steps: [ManualWorkflowStep]
}

private struct ManualShortcutRow {
    let actionZh, actionEn, key: String
}

private struct ManualShortcutGroup {
    let icon, titleZh, titleEn: String
    let items: [ManualShortcutRow]
}

extension InteractiveManualSheet {
    private static let zones: [ManualZoneInfo] = [
        ManualZoneInfo(
            id: "navigation",
            icon: "sidebar.left",
            titleZh: "左上 · 导航与历史胶囊",
            titleEn: "Top-Left · Navigation & History",
            summaryZh: "控制左侧照片列表显示、一步撤销与重做；在任意工具交互完成后自动压入 ⌘Z 撤销栈。",
            summaryEn: "Toggles photo browser visibility and performs non-destructive undo/redo steps.",
            controls: [
                ManualZoneControl(nameZh: "照片浏览器开关", nameEn: "Browser Toggle", shortcut: "⌥⌘1", descZh: "展开或收起左侧照片列表 / 底部胶片条，不影响当前参数。", descEn: "Shows or hides the sidebar list or bottom filmstrip."),
                ManualZoneControl(nameZh: "撤销", nameEn: "Undo", shortcut: "⌘Z", descZh: "回退上一次调色、裁剪、消除或预设操作。", descEn: "Reverts the most recent adjustment step."),
                ManualZoneControl(nameZh: "重做", nameEn: "Redo", shortcut: "⇧⌘Z", descZh: "恢复刚撤销的编辑状态。", descEn: "Reapplies an undone edit.")
            ]
        ),
        ManualZoneInfo(
            id: "viewing",
            icon: "rectangle.grid.2x2",
            titleZh: "中左 · 看片视图与缩放胶囊",
            titleEn: "Top-Mid · Viewing Mode & Zoom",
            summaryZh: "把「单张 / 网格 / 双图 / 多图 / 参考锁定」看片模式集中到同一菜单，并与缩放选项紧邻。",
            summaryEn: "Unifies previous/next navigation, 5 viewing modes, and canvas zoom presets.",
            controls: [
                ManualZoneControl(nameZh: "上一张 / 下一张", nameEn: "Previous / Next Photo", shortcut: "⌘← / ⌘→", descZh: "在当前筛选可见的集合内切换照片，已有最近浏览缓存时秒开不重解码。", descEn: "Navigates across visible filtered photos with instant frame-cache hits."),
                ManualZoneControl(nameZh: "看片视图选择器 ▾", nameEn: "Viewing Mode ▾", shortcut: "G / C / N / ⇧R", descZh: "一键切换单张精修、网格看片 (G)、双图对比 (C)、多图选片 (N)、参考锁定 (⇧R)。", descEn: "Switches between Single, Grid, Compare, Survey, and Reference views."),
                ManualZoneControl(nameZh: "画布缩放比例 ▾", nameEn: "Canvas Zoom ▾", shortcut: "⌘0 / ⌘1", descZh: "切换适合窗口、铺满窗口、跟随 A/B 布局或 1:1 真实像素检查。", descEn: "Switches Fit, Fill, Layout-Auto, and 1:1 pixel inspection.")
            ]
        ),
        ManualZoneInfo(
            id: "mode",
            icon: "rectangle.split.2x1",
            titleZh: "顶部中央 · 工作区切换与文件名徽章",
            titleEn: "Center · Workspace Mode & Active Filename",
            summaryZh: "采用原生液态玻璃双层胶囊，快速在 Bridge 式「选片」与「编辑」工作区之间切换（编辑模式下默认固定照片列表位置，也可按需开启竖左横底自动切换）；拖动标题区可移动窗口。",
            summaryEn: "Dual Liquid Glass pill to switch between Bridge-style Browse and Edit workspaces (Edit locks filmstrip position by default, with an optional portrait/landscape auto-dock toggle).",
            controls: [
                ManualZoneControl(nameZh: "选片工作区", nameEn: "Browse Mode", shortcut: "⌃⌘1", descZh: "左侧上下连贯的文件与筛选边栏、连拍堆叠网格、快速审片、批量重命名与文件整理。", descEn: "Stacked folders-then-filters sidebar, burst-stacked grid, quick review lightbox, and batch file tools."),
                ManualZoneControl(nameZh: "编辑工作区", nameEn: "Edit Mode", shortcut: "⌃⌘2 / ⌥⌘L", descZh: "默认固定底部或左侧照片列表保持画面稳定，按 ⌥⌘L 或停靠开关可切换横竖构图自动跟随。", descEn: "Maximized editing canvas with a locked bottom/left strip by default, plus an optional ⌥⌘L portrait/landscape auto-dock toggle.")
            ]
        ),
        ManualZoneInfo(
            id: "actions",
            icon: "square.and.arrow.up",
            titleZh: "右上 · 对比、文件夹、导出与⋯更多",
            titleEn: "Top-Right · Compare, Folder, Export & More",
            summaryZh: "对比与导出升级为复合触发器：左键直达最常用操作，点击小箭头▾或右键弹出扩展子菜单；移除了多余语言按钮。",
            summaryEn: "Composite primary+chevron triggers for Compare and Export, plus a 6-group More menu.",
            controls: [
                ManualZoneControl(nameZh: "对比主按钮 + ▾", nameEn: "Compare + ▾", shortcut: "B / ⌥⌘B / J / ⇧S", descZh: "左键切换原图前后对比；▾ 含同几何分割、溢出警示、软打样与 EDR 开关。", descEn: "Click toggles Before/After; chevron opens Split, Clipping, Soft Proof, and EDR."),
                ManualZoneControl(nameZh: "打开文件夹", nameEn: "Open Folder", shortcut: "⌘O", descZh: "打开本地照片目录；导出选目录面板同时内置「新建文件夹」按钮。", descEn: "Opens a local folder of RAW/HEIF/JPEG/PNG/TIFF/AVIF photos."),
                ManualZoneControl(nameZh: "导出主按钮 + ▾", nameEn: "Export + ▾", shortcut: "⌘E / ⇧⌘V", descZh: "左键弹出完整导出面板；▾ 含按上次设置快速导出、批量导出、同步与 XMP 旁档。", descEn: "Click opens Export; chevron offers Quick Export, Batch, Sync, and XMP sidecar actions."),
                ManualZoneControl(nameZh: "⋯ 更多（精简 6 组）", nameEn: "⋯ More Menu", shortcut: "—", descZh: "收纳快照/批处理、预设与拷贝、副本与 XMP、端侧 AI、快捷键与 TourBox、使用手册及外观宽窄。", descEn: "Cleanly grouped into Batch/Merge, Adjustments/Presets, XMP, AI, Peripherals/Manual, and Appearance.")
            ]
        ),
        ManualZoneInfo(
            id: "rail",
            icon: "wrench.and.screwdriver",
            titleZh: "右缘 · 6 键画布直达工具条",
            titleEn: "Right Rail · 6 Direct Canvas Tools",
            summaryZh: "仅保留真正需要在主画布上直接落笔/拖框的 6 个工具；原「自动影调」在右侧面板顶部，「1:1」在顶部缩放菜单。",
            summaryEn: "Reserved exclusively for interactive canvas tools that draw or sample directly on the photo.",
            controls: [
                ManualZoneControl(nameZh: "裁剪与校平", nameEn: "Crop & Straighten", shortcut: "R / ⌘R", descZh: "进入交互式裁剪框、90° 旋转、防黑角自动内接与拉线找平。", descEn: "Opens interactive crop handles, aspect lock, and horizon straighten line."),
                ManualZoneControl(nameZh: "白平衡灰点取样", nameEn: "WB Eyedropper", shortcut: "—", descZh: "点击画面中性灰区域一键中和偏色。", descEn: "Click neutral gray pixels on the photo to calibrate white balance."),
                ManualZoneControl(nameZh: "污点修复与消除", nameEn: "Spot Heal & Remove", shortcut: "—", descZh: "框选或涂抹路人、传感器灰尘或杂物，裁剪顺序调换后点位依然对齐。", descEn: "Removes blemishes and objects with geometry-invariant coordinate mapping."),
                ManualZoneControl(nameZh: "局部蒙版", nameEn: "Local Masks", shortcut: "M", descZh: "切换到蒙版面板，新建 AI 天空/主体/人像、线性或径向渐变。", descEn: "Jumps to Local Masks tab for AI Sky/Subject, Linear, and Radial gradients."),
                ManualZoneControl(nameZh: "局部画笔", nameEn: "Adjustment Brush", shortcut: "K", descZh: "直接在画布涂抹或擦除局部蒙版，自动记忆笔刷半径与羽化。", descEn: "Directly paints or erases local mask strokes on the canvas."),
                ManualZoneControl(nameZh: "参考线透视校正", nameEn: "Guided Upright", shortcut: "—", descZh: "沿建筑竖线/横线画 2–4 条参考线，自动拉正广角畸变与倾斜。", descEn: "Draw 2–4 perspective guides along architecture lines for automatic keystone correction.")
            ]
        ),
        ManualZoneInfo(
            id: "inspector",
            icon: "slider.horizontal.3",
            titleZh: "右侧 · 浮空液态玻璃参数面板",
            titleEn: "Right · Liquid Glass Parameter Inspector",
            summaryZh: "实时 RGB 直方图 + AI 修图 / 全部参数一键重置 / 预设浏览 / 照片信息 + 5 大分类调色模块。",
            summaryEn: "Live RGB histogram, top action bar, and 5 precision adjustment categories.",
            controls: [
                ManualZoneControl(nameZh: "5 大分类标签", nameEn: "5 Categories", shortcut: "—", descZh: "明暗（自动影调·白平衡·基本·质感）/ 色彩（曲线·分级·HSL·胶片）/ 细节（锐化·降噪·消除·散景）/ 变换 / 蒙版。", descEn: "Light, Color, Detail, Crop/Geometry, and Masks with per-group reset buttons."),
                ManualZoneControl(nameZh: "悬停滑块键盘微调", nameEn: "Hover Nudge", shortcut: "↑ / ↓", descZh: "鼠标悬停任一滑块直接按 ↑/↓ 微调；按住 ⌥ 更精细、⇧ 大步进。", descEn: "Hover over any slider and press Up/Down arrows for rapid keyboard fine-tuning."),
                ManualZoneControl(nameZh: "名称排序与分节预设", nameEn: "Sorted Presets", shortcut: "—", descZh: "内置 3 组固定经典预设置顶，导入的 XMP 预设与个人预设按名称自然排序并支持自定义分组。", descEn: "Natural name sorting and custom group organization for XMP and personal presets.")
            ]
        ),
        ManualZoneInfo(
            id: "browser",
            icon: "photo.stack",
            titleZh: "左侧 / 底部 · 照片浏览器与多选",
            titleEn: "Left / Bottom · Browser & Multi-Selection",
            summaryZh: "支持语义检索（相机/镜头/关键词/场景）、星级与淘汰筛选、⌘/⇧ 多选以及独立勾选框批量指定导出。",
            summaryEn: "Semantic search, rating/pick/label filters, and independent multi-selection checkboxes.",
            controls: [
                ManualZoneControl(nameZh: "多选复选框 / ⌘点击", nameEn: "Multi-Select", shortcut: "⌘ / ⇧ + Click", descZh: "选中特定几张照片后点「批量导出」，自动默认仅导出已选定照片。", descEn: "Check specific photos and Batch Export defaults automatically to Selected scope."),
                ManualZoneControl(nameZh: "右键菜单", nameEn: "Context Menu", shortcut: "Right-Click", descZh: "创建/重命名虚拟副本、设为参考锁定图、查找视觉相似照片或快速拷贝/粘贴参数。", descEn: "Create Virtual Copies, Set as Reference, Find Visually Similar, or Copy/Paste edits."),
                ManualZoneControl(nameZh: "AI 修图与照片信息", nameEn: "AI Edit & Photo Info", shortcut: "A / I", descZh: "按 A（或 ⇧⌘A）打开端侧 AI 修图工作台；按 I（或 ⌘I）查看 EXIF 参数与关键词。", descEn: "Press A (or ⇧⌘A) for Native AI Edit; press I (or ⌘I) for Photo Info & Keywords.")
            ]
        ),
        ManualZoneInfo(
            id: "status",
            icon: "capsule",
            titleZh: "底部 · 29pt 液态玻璃状态栏",
            titleEn: "Bottom · 29pt Liquid Glass Status Bar",
            summaryZh: "左侧展示渲染/批处理实时状态，右侧容纳「全像素 ⇧⌘1」原图尺寸胶囊与快捷评级/旗标。",
            summaryEn: "Displays engine status, clickable Full-Res Preview pill with pixel readout, and quick rating.",
            controls: [
                ManualZoneControl(nameZh: "全像素预览开关", nameEn: "Full-Res Preview", shortcut: "⇧⌘1", descZh: "开启后松手按原图完整分辨率渲染，实时显示 W×H 像素尺寸；关闭时使用 2200px 流畅代理。", descEn: "Renders native full resolution when idle; displays live pixel dimensions."),
                ManualZoneControl(nameZh: "快捷格式与五星旗标", nameEn: "Quick Metadata & Flag", shortcut: "1–5 / P", descZh: "直接点击星标或旗标为当前照片评级打标，实时写入无损旁档。", descEn: "One-click rating and pick flag synced immediately to sidecar.")
            ]
        )
    ]

    private static let features: [ManualFeature] = [
        ManualFeature(category: .viewing, icon: "square.grid.2x2", titleZh: "看片视图切换（网格 / 双图 / 多图 / 参考）", titleEn: "Viewing Modes (Grid / Compare / Survey / Reference)", shortcut: "G / C / N / ⇧R", menuPathZh: "顶部「看片视图 ▾」 · 顶部「显示」菜单", menuPathEn: "Toolbar Viewing ▾ · View Menu", tipZh: "网格与多图共用独立按需缩略图调度，切换回单张不会拖慢主图流畅度。", tipEn: "Scoped thumbnail scheduling ensures zero lag when jumping back to Single editing."),
        ManualFeature(category: .viewing, icon: "rectangle.lefthalf.inset.filled", titleZh: "原图对比与同几何分割对比", titleEn: "Before/After & Geometry-Aligned Split", shortcut: "B / ⌥⌘B", menuPathZh: "右上「对比 ▾」 · 显示菜单", menuPathEn: "Toolbar Compare ▾ · View Menu", tipZh: "左键点击「对比」立即切换修图前后原图；按 ⌥⌘B 或下拉选择可在裁剪旋转后按同几何拖拽对比。", tipEn: "Click Compare for instant original toggle; ⌥⌘B splits side-by-side aligned to your crop."),
        ManualFeature(category: .viewing, icon: "viewfinder", titleZh: "全像素预览与 1:1 局部查验", titleEn: "Full-Resolution Preview & 1:1 Check", shortcut: "⇧⌘1 / ⌘1", menuPathZh: "底部状态栏「全像素」胶囊 · 顶部缩放「▾」 · 显示菜单", menuPathEn: "Status Bar Full-Res Pill · Zoom ▾ · View Menu", tipZh: "平时保持 2200px 代理顺滑修图，检查锐度或输出前再按 ⇧⌘1 或 ⌘1 检验原图细节。", tipEn: "Stay on 2200px proxy for speed, toggle ⇧⌘1 or ⌘1 to inspect native pixels."),
        ManualFeature(category: .viewing, icon: "sun.max.trianglebadge.exclamationmark", titleZh: "高光/暗部溢出警示、软打样与 EDR", titleEn: "Clipping Warning, Soft Proof & EDR", shortcut: "J / ⇧S", menuPathZh: "右上「对比 ▾」 · 显示菜单", menuPathEn: "Toolbar Compare ▾ · View Menu", tipZh: "开启高光/暗部溢出可精确把控不过曝死黑；软打样支持导入自定义 ICC 印刷配置。", tipEn: "Catch clipped highlights/blacks immediately and proof against custom ICC printer profiles."),
        ManualFeature(category: .tone, icon: "sparkles", titleZh: "场景识别自动影调与自动白平衡", titleEn: "Scene-Aware Auto Tone & Auto WB", shortcut: "⌘U / ⇧⌘U", menuPathZh: "右侧面板「明暗 → 自动」 · 顶部「调整」菜单", menuPathEn: "Inspector Light → Auto · Adjust Menu", tipZh: "支持一键分析并附带「自动强度」增量滑杆；如场景识别有误可直接更换人像/风光题材重算。", tipEn: "Includes incremental Strength slider and manual scene override if needed."),
        ManualFeature(category: .tone, icon: "camera.metering.matrix", titleZh: "32-bit 浮点曲线、色彩校准与相机预设 (.dcp)", titleEn: "32-bit Tone Curve, Calibration & DCP Profiles", shortcut: "—", menuPathZh: "右侧面板「色彩 → 曲线 / 校准 / 胶片 CLUT」", menuPathEn: "Inspector Color → Curve / Calibration / CLUT", tipZh: "无损 32-bit EDR 浮点链，支持亮暗高光分通道曲线与相机 .dcp / 3D .cube LUT。", tipEn: "Lossless 32-bit EDR pipeline with Tone Curves, Camera Calibration, and 3D .cube LUTs."),
        ManualFeature(category: .tone, icon: "film", titleZh: "物理胶片印片模拟与 34 款精选胶片 LUT", titleEn: "Film Print Emulation & 34 Curated Film LUTs", shortcut: "—", menuPathZh: "右侧面板「色彩 → 物理胶片印片」 · 欢迎向导扩展示区", menuPathEn: "Inspector Color → Film Print · Extensions Setup", tipZh: "从化学密度曲线与颗粒感模拟电影胶片，可在扩展中心一键补齐 34 款 sRGB 适配胶片包。", tipEn: "True film density curve + grain simulation; 34 curated LUTs available via Extensions.", quickAction: ManualQuickAction(kind: .welcomeGuide, labelZh: "去安装扩展", labelEn: "Open Extensions")),
        ManualFeature(category: .tone, icon: "camera.aperture", titleZh: "光学真散景景深虚化", titleEn: "Optical Bokeh & Focus Depth", shortcut: "—", menuPathZh: "右侧面板「细节 → 焦外散景」", menuPathEn: "Inspector Detail → Bokeh Depth", tipZh: "支持在主图点选对焦平面并单独调节近景/远景过渡与光斑风格。", tipEn: "Click focal plane directly on canvas with adjustable foreground/background blur rolloff."),
        ManualFeature(category: .local, icon: "bandage", titleZh: "污点修复与智能消除", titleEn: "Spot Healing & Object Removal", shortcut: "—", menuPathZh: "右缘垂直工具条第 3 键 · 细节面板 · 顶部「调整」菜单", menuPathEn: "Right Rail #3 · Detail Tab · Adjust Menu", tipZh: "新增消除点按原图参考域存储：先消除后裁剪或先裁剪后消除，点位与采样源均精准对齐。", tipEn: "Spot coordinates remain geometrically aligned whether you crop before or after healing."),
        ManualFeature(category: .local, icon: "square.3.layers.3d", titleZh: "局部蒙版（AI 天空 / 主体 / 渐变 / 画笔）", titleEn: "Local Masks (AI Sky / Subject / Gradient / Brush)", shortcut: "M / K", menuPathZh: "右缘第 4/5 键 · 调整面板「蒙版」标签 · 调整菜单", menuPathEn: "Right Rail #4/#5 · Inspector Masks · Adjust Menu", tipZh: "每个蒙版支持独立曝光、色温、HSL 色彩与点颜色微调；画笔按 K 直刷，按 H/菜单可显隐红膜。", tipEn: "Full local tone, WB, and Point Color sliders per mask; press K for instant brush painting."),
        ManualFeature(category: .local, icon: "eyedropper.halffull", titleZh: "点颜色精细选区调色", titleEn: "Point Color Selective Grading", shortcut: "—", menuPathZh: "⋯ 更多菜单 · 色彩面板 · 顶部「调整」菜单", menuPathEn: "More Menu · Color Tab · Adjust Menu", tipZh: "吸取画面中的特定色相（如肤色、天空蓝或秋叶黄），精确收缩色相/饱和/明度容差单独调整。", tipEn: "Sample any hue on canvas and tune hue/saturation/luminance range tolerances precisely."),
        ManualFeature(category: .geometry, icon: "crop", titleZh: "无黑角自动裁切、角度找平与防抖预览", titleEn: "Corner-Safe Crop & Horizon Straighten", shortcut: "R / ⌘R", menuPathZh: "右缘第 1 键 · 顶部「调整 → 裁剪」", menuPathEn: "Right Rail #1 · Adjust → Crop", tipZh: "带旋转角度时再微调明暗也不会出现画面抖动；底部水平仪支持拉线直接贴合地平线。", tipEn: "Rotation-locked geometry cache prevents sub-pixel shimmer when toning tilted photos."),
        ManualFeature(category: .geometry, icon: "skew", titleZh: "参考线透视校正与镜头配置", titleEn: "Guided Upright & Lens Correction", shortcut: "—", menuPathZh: "右缘第 6 键 · 细节 → 镜头校正 · 调整菜单", menuPathEn: "Right Rail #6 · Detail → Lens Correction · Adjust Menu", tipZh: "内置相机与镜头几何畸变/暗角配置文件库，同时提供 2–4 条手动建筑参考线自动拉正。", tipEn: "Combines bundled camera/lens calibration database with 2–4 user-drawn perspective lines."),
        ManualFeature(category: .ai, icon: "wand.and.stars", titleZh: "端侧原生 AI 工作台（局部/天空/2x超分/降噪）", titleEn: "On-Device Native AI Studio", shortcut: "A / ⇧⌘A", menuPathZh: "面板左上「AI 修图」 · 顶部「AI」菜单 · ⋯ 更多", menuPathEn: "Inspector Header 'AI Edit' · AI Menu · More", tipZh: "所有模型完全在本机 Apple Silicon NPU/GPU 上离线运行，可选装 Core ML 或回退内置 Metal 算法。", tipEn: "100% offline on Apple Silicon; runs Core ML models or seamless Metal/Vision fallbacks.", quickAction: ManualQuickAction(kind: .nativeAI, labelZh: "打开 AI 工作台", labelEn: "Open AI Studio")),
        ManualFeature(category: .ai, icon: "paintpalette", titleZh: "参考图智能对色", titleEn: "AI Reference Color Match", shortcut: "—", menuPathZh: "顶部「AI」菜单 · ⋯ 更多 → 端侧 AI", menuPathEn: "AI Menu · More → On-Device AI", tipZh: "载入一张喜欢的样片或调色参考图，分析其主色调、影调分布与饱和关系自动匹配到当前图。", tipEn: "Matches tone and color palette distribution from any target reference photograph."),
        ManualFeature(category: .ai, icon: "eyes", titleZh: "智能挑片（闭眼/跑焦识别与连拍精选）", titleEn: "Smart Culling (Blink / Blur / Burst Best)", shortcut: "—", menuPathZh: "顶部「AI」菜单 · ⋯ 更多 → 端侧 AI", menuPathEn: "AI Menu · More → On-Device AI", tipZh: "一键扫描文件夹标出最佳表情与清晰瞬间，配合浏览器的「筛选」一键淘汰跑焦/闭眼废片。", tipEn: "Detects closed eyes, motion blur, and burst winners for instant batch rejection."),
        ManualFeature(category: .ai, icon: "cpu", titleZh: "端侧 Core ML 模型中心", titleEn: "On-Device Core ML Model Hub", shortcut: "—", menuPathZh: "顶部「AI」菜单 · 帮助 → 扩展与模型中心", menuPathEn: "AI Menu · Help → Extensions & Model Hub", tipZh: "支持国内外线路切换下载或导入自定义 .mlpackage 模型并自动编译为 .mlmodelc。", tipEn: "Manage, download (with mirror support), and compile Core ML enhancement models locally.", quickAction: ManualQuickAction(kind: .modelHub, labelZh: "管理模型", labelEn: "Open Model Hub")),
        ManualFeature(category: .export, icon: "square.and.arrow.up", titleZh: "HDR Gain Map / 10-bit PQ 与预设大小导出", titleEn: "HDR Gain Map Export, Size Cap & Presets", shortcut: "⌘E / ⌥⇧⌘E", menuPathZh: "右上「导出 ▾」 · 顶部「文件」菜单", menuPathEn: "Toolbar Export ▾ · File Menu", tipZh: "支持原汁原味 ISO 21496-1 Gain Map（HEIC/JPEG），并支持设置 MB 上限、长边尺寸及一键导出预设。", tipEn: "Preserves ISO 21496-1 Gain Map + EXIF; includes MB file-size target and reusable export presets."),
        ManualFeature(category: .export, icon: "square.and.arrow.up.on.square", titleZh: "选定 / 筛选 / 全部 智能范围批量导出", titleEn: "Smart Scope Batch Export (Selected / Filtered / All)", shortcut: "—", menuPathZh: "右上「导出 ▾ → 批量导出…」 · 文件菜单 · ⋯ 更多", menuPathEn: "Toolbar Export ▾ → Batch… · File Menu", tipZh: "先勾选特定照片时默认仅导出「已选照片」；若设置了 5 星或旗标筛选且未额外勾选，则自动匹配「筛选结果」。", tipEn: "Automatically targets Checked photos first, then current Filter scope, so you never over-export."),
        ManualFeature(category: .export, icon: "arrow.triangle.2.circlepath", titleZh: "拷贝 / 粘贴 / 分组同步参数", titleEn: "Copy, Paste & Selective Group Sync", shortcut: "⌘C / ⌘V / ⇧⌘V", menuPathZh: "顶部「编辑」菜单 · 右上「导出 ▾」 · ⋯ 更多", menuPathEn: "Edit Menu · Toolbar Export ▾ · More Menu", tipZh: "同步参数默认排除局部污点消除（避免误复制人像瑕疵点到其他照片），也可按需自由勾选。", tipEn: "Smart defaults exclude photo-specific Heal spots unless explicitly checked."),
        ManualFeature(category: .export, icon: "doc.on.doc", titleZh: "虚拟副本与 Lightroom 兼容 XMP 旁档", titleEn: "Virtual Copies & XMP Sidecar Workflow", shortcut: "⌘'", menuPathZh: "顶部「照片 / 文件」菜单 · 浏览器右键 · ⋯ 更多", menuPathEn: "Photo / File Menu · Context Menu · More", tipZh: "不复制体积庞大的 RAW 原文件即可试验多种色调风格；XMP 旁档可单张或整文件夹互导。", tipEn: "Create unlimited lightweight virtual variations and import/export standard XMP sidecars."),
        ManualFeature(category: .system, icon: "dial.medium", titleZh: "TourBox 原生连接与 360 槽位自定义", titleEn: "TourBox Console & Full Shortcut Mapping", shortcut: "⌘/", menuPathZh: "顶部「帮助」菜单 · ⋯ 更多", menuPathEn: "Help Menu · More Menu", tipZh: "免装第三方驱动直接串口通信；支持拨盘控制曝光/对比/刷子大小及按「单键」或「组合键」触发 45 项参数。", tipEn: "Driver-free TourBox integration plus full shortcut customization table.", quickAction: ManualQuickAction(kind: .tourBox, labelZh: "配置 TourBox", labelEn: "TourBox Setup"))
    ]

    private static let workflows: [ManualWorkflow] = [
        ManualWorkflow(
            id: "cull",
            icon: "tray.full",
            titleZh: "1. 快速导片、筛选与挑片工作流",
            titleEn: "1. Fast Import, Filtering & Smart Culling",
            subtitleZh: "适合一次拍摄数百张 RAW 后快速筛出精品片",
            subtitleEn: "Turn hundreds of raw shots into a tight shortlist in minutes.",
            steps: [
                ManualWorkflowStep(titleZh: "打开拍摄文件夹（⌘O）", titleEn: "Open Photo Folder (⌘O)", detailZh: "点右上文件夹图标或 File → 打开文件夹，可在 ⌃⌘B 切入 B 连续选片模式获得横向大胶片条。", detailEn: "Open your shoot folder and press ⌃⌘B for wide Filmstrip culling."),
                ManualWorkflowStep(titleZh: "运行智能挑片分析（AI 菜单）", titleEn: "Run Smart Culling (AI Menu)", detailZh: "使用「AI → 智能挑片分析」自动标记闭眼、跑焦与连拍最佳张。", detailEn: "Run AI → Smart Culling to flag blinks, blur, and burst peaks."),
                ManualWorkflowStep(titleZh: "网格与双图对比定稿（G / C）", titleEn: "Grid & Dual Compare (G / C)", detailZh: "按 G 总览筛选结果，按 C 进入双图 100% 同步放大比较两张连拍的锐度与神态。", detailEn: "Use Grid (G) to shortlist and Dual Compare (C) with locked pan/zoom to pick the sharper frame."),
                ManualWorkflowStep(titleZh: "打星 1–5 / 旗标 P / 淘汰 X", titleEn: "Rate 1–5 / Pick P / Reject X", detailZh: "键盘 1–5 打星、X 淘汰废片，顶部筛选器仅看标星或未淘汰照片。", detailEn: "Use 1–5 keys and X to reject, then filter down cleanly.")
            ]
        ),
        ManualWorkflow(
            id: "portrait",
            icon: "person.crop.rectangle",
            titleZh: "2. 人像光影、肤色与自然立体精修",
            titleEn: "2. Portrait Light, Skin Tone & Retouch",
            subtitleZh: "保留皮肤自然质感的通透人像流程",
            subtitleEn: "Balanced exposure, clean skin healing, and natural dimensional light.",
            steps: [
                ManualWorkflowStep(titleZh: "先做自动白平衡或灰点吸色", titleEn: "Calibrate White Balance", detailZh: "点右缘工具条第 2 键吸取白衣或中性灰，或按 ⇧⌘U 自动校正肤色偏色。", detailEn: "Sample neutral gray via the eyedropper or press ⇧⌘U."),
                ManualWorkflowStep(titleZh: "利用污点修复（右缘第 3 键）清理瑕疵", titleEn: "Clean Blemishes with Spot Heal", detailZh: "切换到消除笔点选痘印、碎发或背景路人，可拖动黄色源圈寻找更自然纹理。", detailEn: "Click blemishes or stray objects; drag source rings if needed."),
                ManualWorkflowStep(titleZh: "微调 HSL 橙色与点颜色控制肤色", titleEn: "Tune Orange HSL & Point Color", detailZh: "进入「色彩 → HSL」微抬橙色明度、适当收一点饱和，肤色透亮不发黄。", detailEn: "Lift Orange luminance slightly and refine skin saturation via Point Color."),
                ManualWorkflowStep(titleZh: "添加 AI 人像主体蒙版提亮面部", titleEn: "Add AI Subject Mask", detailZh: "在「蒙版」面板新建「选择主体 / 选择人像」或径向渐变，+0.2 EV 提亮目光神采。", detailEn: "Create an AI Subject or Radial mask for subtle facial dodging.")
            ]
        ),
        ManualWorkflow(
            id: "landscape",
            icon: "mountain.2",
            titleZh: "3. 风光大光比 HDR 与天空渐变平衡",
            titleEn: "3. High-Dynamic-Range Landscape & Sky Mask",
            subtitleZh: "充分挖掘 14-bit RAW 与 Gain Map 高光动态范围",
            subtitleEn: "Recover dramatic highlights while lifting natural shadow detail.",
            steps: [
                ManualWorkflowStep(titleZh: "进入「变换」拉正地平线（R + 参考线）", titleEn: "Level Horizon & Upright", detailZh: "用水平仪拉线校平海平面，或用右缘第 6 键「参考线透视」校正广角建筑。", detailEn: "Use Straighten Line or Guided Upright for clean geometry."),
                ManualWorkflowStep(titleZh: "压低高光 + 适度高光滚降，提亮阴影", titleEn: "Recover Highlights & Lift Shadows", detailZh: "先开启 J 溢出警示检查云层过曝，配合「高光滚降」让高光过渡柔和。", detailEn: "Toggle J Clipping Warning and combine Highlights with Highlight Rolloff."),
                ManualWorkflowStep(titleZh: "新建「选择天空」或「线性渐变」蒙版", titleEn: "Mask the Sky Separately", detailZh: "在天空蒙版里适度降曝光、微降清晰度或加冷暖对比，避免压暗前景树木。", detailEn: "Use AI Sky or Linear Gradient to shape sky drama independently."),
                ManualWorkflowStep(titleZh: "点右上「对比 ▾ → 切换 EDR 动态范围」", titleEn: "Enable EDR Display Preview", detailZh: "在 Mac XDR/Mini-LED 屏幕上直观查看超过 SDR 1.0 的高亮金属与云彩层次。", detailEn: "Preview true extended dynamic range above 1.0 on XDR displays.")
            ]
        ),
        ManualWorkflow(
            id: "film",
            icon: "camera.filters",
            titleZh: "4. 胶片电影感与参考图跨片对色",
            titleEn: "4. Film Print Look & Reference Color Matching",
            subtitleZh: "统一整组组图色调风格的高效做法",
            subtitleEn: "Build a cohesive cinema look and match across your entire shoot.",
            steps: [
                ManualWorkflowStep(titleZh: "悬停预设列表实时看主图效果", titleEn: "Live-Hover Presets Directly on Canvas", detailZh: "打开「预设」后直接上下划过各项预设即可实时在主图预览，无需再看缩略小窗。", detailEn: "Hover presets in the browser to preview live on the main canvas."),
                ManualWorkflowStep(titleZh: "叠加物理胶片印片或 .cube LUT", titleEn: "Combine Film Print & 3D LUT", detailZh: "在「色彩」里开启物理胶片印片并配微弱颗粒，调节混色与曲线阴影锚点（轻微上翘褪色黑）。", detailEn: "Layer Film Print density, subtle grain, and lifted shadow curve toe."),
                ManualWorkflowStep(titleZh: "使用 ⇧R「参考锁定视图」对齐多张", titleEn: "Align Across Photos via ⇧R Reference", detailZh: "右键一张定好调的成片「设为参考图」，按 ⇧R 并排调色确保整套图白平衡一致。", detailEn: "Pin your hero frame via Context Menu and color-match sibling photos side by side.")
            ]
        ),
        ManualWorkflow(
            id: "export",
            icon: "square.and.arrow.up.fill",
            titleZh: "5. 多图批量同步与 HDR Gain Map 导出",
            titleEn: "5. Selective Sync & ISO HDR Gain Map Export",
            subtitleZh: "一键打包交付高画质原图或社交平台定额大小成片",
            subtitleEn: "Batch sync adjustments cleanly and export true HDR or size-capped files.",
            steps: [
                ManualWorkflowStep(titleZh: "复制参数（⌘C / ⇧⌘C）或「导出 ▾ → 同步调整…」", titleEn: "Copy or Selective Sync Adjustments", detailZh: "按 ⌘C 复制、按 ⌘V 直接粘贴，或在多选同场景照片后同步参数（系统默认跳过特定局部消除点，安全高效）。", detailEn: "Press ⌘C / ⌘V for instant copy & paste, or select target photos and sync only the groups you want."),
                ManualWorkflowStep(titleZh: "在左下角复选框精准勾选要导出的照片", titleEn: "Check Only Intended Photos", detailZh: "点选或 ⌘ 多选几张想重新输出的照片后，「批量导出」自动锁定为「已选照片」。", detailEn: "Checked photos automatically set Batch Export scope to Selected."),
                ManualWorkflowStep(titleZh: "选择 HDR Gain Map 或「体积上限 / 长边预设」", titleEn: "Pick HDR Gain Map or Size/Edge Preset", detailZh: "开启「导出 HDR / Gain Map」保留 Apple 相册与网页自适应高光；发布社交媒体的 JPEG 可限 4MB 上限。", detailEn: "Export ISO 21496-1 Gain Map HEIC/JPG or apply a 4MB / 3500px preset."),
                ManualWorkflowStep(titleZh: "后续改版点「按上次设置快速导出」", titleEn: "Fast Re-Export Anytime", detailZh: "从右上「导出 ▾」一键快速落盘，无需每次重新选目录与格式。", detailEn: "Use Export ▾ → Quick Export with Last Settings for zero-dialog re-exports.")
            ]
        )
    ]

    private static let shortcutGroups: [ManualShortcutGroup] = [
        ManualShortcutGroup(
            icon: "eye",
            titleZh: "视图、布局与缩放",
            titleEn: "Views, Layouts & Zoom",
            items: [
                ManualShortcutRow(actionZh: "选片 / 编辑 / 停靠锁定", actionEn: "Browse / Edit / Dock Lock", key: "⌃⌘1 / ⌃⌘2 / ⌥⌘L"),
                ManualShortcutRow(actionZh: "显隐浏览器 / 调整面板", actionEn: "Toggle Browser / Inspector", key: "⌥⌘1 / ⌥⌘2"),
                ManualShortcutRow(actionZh: "网格 / 双图 / 多图 / 参考", actionEn: "Grid / Compare / Survey / Ref", key: "G / C / N / ⇧R"),
                ManualShortcutRow(actionZh: "原图对比 / 同几何分割", actionEn: "Before-After / Split Align", key: "B / ⌥⌘B"),
                ManualShortcutRow(actionZh: "适合窗口 / 1:1 / 全像素", actionEn: "Fit / 1:1 / Full-Res Preview", key: "⌘0 / ⌘1 / ⇧⌘1")
            ]
        ),
        ManualShortcutGroup(
            icon: "photo.on.rectangle",
            titleZh: "看片、评级与检视",
            titleEn: "Navigation, Rating & Inspection",
            items: [
                ManualShortcutRow(actionZh: "上一张 / 下一张", actionEn: "Previous / Next Photo", key: "← / → 或 ⌘← / ⌘→"),
                ManualShortcutRow(actionZh: "设定星级（1–5 星）", actionEn: "Set Rating (1–5)", key: "1 – 5"),
                ManualShortcutRow(actionZh: "色标（红/黄/绿/蓝）", actionEn: "Color Labels", key: "6 / 7 / 8 / 9"),
                ManualShortcutRow(actionZh: "淘汰 / 取消淘汰", actionEn: "Reject / Unreject", key: "X"),
                ManualShortcutRow(actionZh: "溢出警示 / 软打样", actionEn: "Clipping / Soft Proof", key: "J / ⇧S"),
                ManualShortcutRow(actionZh: "照片信息（EXIF / 关键词）", actionEn: "Photo Info (EXIF / Keywords)", key: "I 或 ⌘I")
            ]
        ),
        ManualShortcutGroup(
            icon: "slider.horizontal.3",
            titleZh: "调色、工具与蒙版",
            titleEn: "Adjustments, Tools & Masks",
            items: [
                ManualShortcutRow(actionZh: "自动影调 / 自动白平衡", actionEn: "Auto Tone / Auto WB", key: "⌘U / ⇧⌘U"),
                ManualShortcutRow(actionZh: "重置全部参数", actionEn: "Reset All Parameters", key: "⇧⌘R"),
                ManualShortcutRow(actionZh: "进入或退出裁剪", actionEn: "Toggle Crop Mode", key: "R 或 ⌘R"),
                ManualShortcutRow(actionZh: "打开 AI 修图工作台", actionEn: "Open AI Edit Studio", key: "A 或 ⇧⌘A"),
                ManualShortcutRow(actionZh: "局部蒙版 / 局部画笔", actionEn: "Masks Tab / Paint Brush", key: "M / K"),
                ManualShortcutRow(actionZh: "撤销 / 重做", actionEn: "Undo / Redo", key: "⌘Z / ⇧⌘Z")
            ]
        ),
        ManualShortcutGroup(
            icon: "square.and.arrow.up",
            titleZh: "拷贝、副本与导出",
            titleEn: "Copy, Virtual Copy & Export",
            items: [
                ManualShortcutRow(actionZh: "打开照片文件夹", actionEn: "Open Folder", key: "⌘O"),
                ManualShortcutRow(actionZh: "拷贝调整 / 直接粘贴 / 同步", actionEn: "Copy / Paste / Sync", key: "⌘C / ⌘V / ⇧⌘V"),
                ManualShortcutRow(actionZh: "新建虚拟副本 / 命名快照", actionEn: "Virtual Copy / Snapshot", key: "⌘' / ⇧⌘S"),
                ManualShortcutRow(actionZh: "导出当前 / 快速按上次导出", actionEn: "Export / Quick Re-Export", key: "⌘E / ⌥⇧⌘E"),
                ManualShortcutRow(actionZh: "多重曝光合成 / 快捷键速查", actionEn: "Merge Exposure / Shortcuts", key: "⇧⌘M / ⌘/")
            ]
        )
    ]
}

/// 手册弹窗内单层原生液态玻璃按钮样式：底层已切换为非玻璃磨砂面板，此处作为唯一最上层液态玻璃控件。
private struct ManualSheetButtonStyle: ButtonStyle {
    var prominent = false
    var compact = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var options
    @State private var hover = false

    func makeBody(configuration: Configuration) -> some View {
        let radius: CGFloat = compact ? 7 : 9
        configuration.label
            .font(.system(size: compact ? 11 : 12, weight: prominent ? .semibold : .medium))
            .foregroundStyle(WorkspaceTokens.primaryText)
            .padding(.horizontal, compact ? 9 : 12)
            .padding(.vertical, compact ? 4 : 6)
            .workspaceGlassSurface(cornerRadius: radius, selected: prominent, interactive: true)
            .scaleEffect(!enabled || reduceMotion || options.reduceMotion ? 1 : configuration.isPressed ? 0.97 : hover ? 1.02 : 1)
            .animation(reduceMotion || options.reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: configuration.isPressed)
            .animation(reduceMotion || options.reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.8), value: hover)
            .opacity(enabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .onHover { hover = $0 }
    }
}
