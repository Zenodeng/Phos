import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - 持久侧边槽位包装（保证 4 个 contentHosts 在工作区切换时永不销毁重建）

struct WorkspaceBrowserSlotView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var session: WorkspaceSessionState

    init(model: WorkspaceWindowModel) {
        self.model = model
        self.session = model.session
    }

    var body: some View {
        ZStack {
            if session.needsPanels(for: .edit) {
                WorkspaceBrowser(model: model)
                    .opacity(session.mode == .edit ? 1 : 0)
                    .allowsHitTesting(session.mode == .edit)
            }
            if session.needsPanels(for: .browse) {
                BridgeNavigationSidebar(session: session)
                    .opacity(session.mode == .browse ? 1 : 0)
                    .allowsHitTesting(session.mode == .browse)
            }
        }
    }
}

struct WorkspaceInspectorSlotView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var session: WorkspaceSessionState
    @ObservedObject private var ui: WorkspaceInspectorState

    init(model: WorkspaceWindowModel) {
        self.model = model
        self.session = model.session
        self.ui = model.state.inspectorUI
    }

    var body: some View {
        ZStack {
            if session.needsPanels(for: .edit, inspector: true) {
                WorkspaceInspector(state: model.state)
                    .opacity(session.mode == .edit ? 1 : 0)
                    .allowsHitTesting(session.mode == .edit)
            }
            if session.needsPanels(for: .browse, inspector: true) {
                BridgeReviewInspector(session: session)
                    .opacity(session.mode == .browse ? 1 : 0)
                    .allowsHitTesting(session.mode == .browse)
            }
        }
        .overlay(alignment: .topTrailing) {
            Color.clear
                .frame(width: 24, height: 24)
                .padding(.top, 92)
                .padding(.trailing, 10)
                .allowsHitTesting(false)
                .popover(isPresented: $ui.showInformation, arrowEdge: .leading) {
                    WorkspacePhotoInformation().environmentObject(model.state)
                }
        }
    }
}

// MARK: - Bridge 左侧栏（文件导航与筛选上下连贯排布）

struct BridgeNavigationSidebar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState
    @Environment(\.workspaceAccessibility) private var accessOptions

    @State private var mountedVolumes: [URL] = []
    @State private var expandedPaths: Set<String> = []
    @State private var expandedCardIDs: Set<String> = []
    @State private var childCache: [String: [URL]] = [:]
    @State private var loadingFolders: Set<String> = []
    @State private var folderErrors: [String: String] = [:]
    @State private var expandedSubfolderLimit: [String: Int] = [:]
    @State private var dateSearchText = ""
    @State private var showAllDates = false
    @State private var ratingExactMode: Bool = true
    @State private var sectionExpanded: [String: Bool] = [:]
    @State private var renamingPersonCluster: PersonCluster? = nil
    @State private var renamePersonDraft = ""
    @State private var showIgnoredPeople = false
    @State private var showPeopleThreshold = false
    /// 侧栏文件夹行的悬停项（悬停底色反馈）。
    @State private var hoveredFolder: URL?
    /// 侧栏筛选行的悬停项（悬停底色反馈）。
    @State private var hoveredFacet: String?

    static let browseFilterSectionOrder = [
        "clientSelection",
        "rating", "color", "flag",
        "camera", "cameraSerial", "lens", "focal", "orientation",
        "format", "cull", "people", "date", "keyword"
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                foldersContentSection
                Divider().opacity(0.55)
                filtersContentSection
            }
            .padding(10)
        }
        .onAppear {
            if mountedVolumes.isEmpty {
                refreshMountedVolumesAsync()
            }
            if let firstCard = s.detectedCameraCards.first {
                if expandedCardIDs.isEmpty {
                    expandedCardIDs.insert(firstCard.id)
                }
                s.loadCardDateIndex(for: firstCard)
            }
        }
        .onChange(of: s.detectedCameraCards) { _, cards in
            if let firstCard = cards.first {
                if expandedCardIDs.isEmpty {
                    expandedCardIDs.insert(firstCard.id)
                }
                s.loadCardDateIndex(for: firstCard)
            }
        }
        .onChange(of: s.folder) { _, nextFolder in
            guard let nextFolder else { return }
            let key = nextFolder.standardizedFileURL.path
            if childCache[key] == nil {
                loadSubfolders(for: nextFolder)
            }
        }
    }

    private func refreshMountedVolumesAsync() {
        Task.detached(priority: .utility) {
            let vols = BridgeFolderStore.mountedVolumeURLs()
            await MainActor.run {
                mountedVolumes = vols
            }
        }
    }

    private func loadSubfolders(for url: URL) {
        let key = url.standardizedFileURL.path
        guard !loadingFolders.contains(key) else { return }
        loadingFolders.insert(key)
        Task.detached(priority: .userInitiated) {
            let outcome = BridgeFolderStore.subfoldersOutcome(of: url)
            await MainActor.run {
                loadingFolders.remove(key)
                switch outcome {
                case .loaded(let children):
                    childCache[key] = children
                    folderErrors.removeValue(forKey: key)
                case .failed(let reason):
                    childCache[key] = []
                    folderErrors[key] = reason
                }
            }
        }
    }

    @ViewBuilder
    private var foldersContentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Button {
                        chooseAndOpenFolder()
                    } label: {
                        Label(L10n.tr("打开文件夹…"), systemImage: "folder.badge.plus")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
                    }
                    .buttonStyle(WorkspaceButtonStyle())

                    if let cur = s.folder {
                        let starred = s.isFavoriteFolder(cur)
                        Button {
                            s.toggleFavoriteFolder(cur)
                        } label: {
                            Image(systemName: starred ? "star.fill" : "star")
                                .font(.system(size: 12))
                                .foregroundStyle(starred ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                                .frame(width: 20, height: 20)
                                .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: starred)
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: starred))
                        .help(L10n.tr(starred ? "取消收藏当前文件夹" : "收藏当前文件夹"))
                    }
                }

                // I09/I15：左栏入口与顶部横幅/顶栏按钮共用同一目标口径与禁用条件；零张时禁用，不自动改为整卡扫描。
                let browsingCard = s.activeBrowsingCameraCard
                let browseTargetCount = s.cardImportBrowseTargetCount
                let browseExplicit = s.cardImportBrowseHasExplicitSelection
                let browseVerb = browseExplicit ? "导入所选" : (s.hasActivePhotoFilter ? "导入当前筛选" : "导入当前视图")
                Button {
                    if let activeCard = browsingCard {
                        s.openCardImportForCurrentBrowse(card: activeCard)
                    } else if s.detectedCameraCards.count == 1, let firstCard = s.detectedCameraCards.first {
                        s.openCameraCard(firstCard, preferLatestDate: false)
                        s.status = "已打开存储卡，浏览并筛选后可点击上方「导入到本地…」"
                    } else {
                        s.openCardImport()
                    }
                } label: {
                    Label(
                        browsingCard != nil
                            ? "\(L10n.tr(browseVerb)) \(browseTargetCount) \(L10n.tr("张"))…"
                            : L10n.tr(s.detectedCameraCards.count == 1 ? "浏览相机存储卡" : "从存储卡导入…"),
                        systemImage: "sdcard.fill"
                    )
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 20)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: !s.detectedCameraCards.isEmpty))
                .disabled(!s.canUseCardImport)
                .accessibilityHint(s.cardImportMenuTitle)
                .help(browsingCard != nil
                      ? (browseTargetCount == 0
                         ? L10n.tr("当前没有可导入的照片（0 张）；不会自动改为整卡扫描。请调整筛选、重新勾选，或用「按日期整卡扫描…」。")
                         : (browseExplicit
                            ? L10n.tr("将已勾选的照片带入导入确认面板")
                            : L10n.tr("未勾选照片：将当前视图（筛选后）的照片带入导入确认面板") + "（\(browseTargetCount)）"))
                      : L10n.tr("打开存储卡浏览，或从存储卡按日期扫描导入"))

                Toggle(isOn: $s.includeSubfolders) {
                    Text(L10n.tr("包含子文件夹"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
            }

            if !s.detectedCameraCards.isEmpty {
                sidebarSection(
                    id: "cards",
                    title: "相机存储卡",
                    symbol: "sdcard.fill",
                    defaultExpanded: true,
                    trailingAction: {
                        s.refreshCameraCardsAsync()
                        for card in s.detectedCameraCards where expandedCardIDs.contains(card.id) {
                            s.loadCardDateIndex(for: card, force: true)
                        }
                    },
                    trailingSymbol: "arrow.clockwise"
                ) {
                        ForEach(s.detectedCameraCards) { card in
                            let isCardActive = s.activeBrowsingCameraCard?.id == card.id
                            let isCardExpanded = expandedCardIDs.contains(card.id)
                            let dateIndex = s.cardDateIndices[card.id]
                            let isIndexing = s.cardDateIndexing.contains(card.id)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Button {
                                        if isCardExpanded {
                                            expandedCardIDs.remove(card.id)
                                        } else {
                                            expandedCardIDs.insert(card.id)
                                            s.loadCardDateIndex(for: card)
                                        }
                                    } label: {
                                        Image(systemName: isCardExpanded ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 14, height: 20)
                                    }
                                    .buttonStyle(WorkspacePlainButtonStyle())
                                    .accessibilityLabel("\(L10n.tr("按日期浏览")) \(card.name)")
                                    .accessibilityValue(isCardExpanded ? L10n.tr("已展开") : L10n.tr("已折叠"))

                                    Button {
                                        expandedCardIDs.insert(card.id)
                                        s.loadCardDateIndex(for: card)
                                        s.openCameraCard(card, preferLatestDate: false)
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "sdcard.fill")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(isCardActive ? WorkspaceTokens.accent : .secondary)
                                            Text(card.name)
                                                .font(.system(size: 11.5, weight: isCardActive ? .semibold : .regular))
                                                .foregroundStyle(isCardActive ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            if let brand = card.brandHint {
                                                Text(brand)
                                                    .font(.system(size: 8.5, weight: .bold))
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1)
                                                    .background(WorkspaceTokens.accent.opacity(0.20), in: Capsule())
                                            }
                                            Spacer(minLength: 2)
                                        }
                                        .padding(.vertical, 4)
                                        .padding(.horizontal, 6)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isCardActive ? WorkspaceTokens.accent.opacity(0.16) : Color.primary.opacity(0.04))
                                        )
                                    }
                                    .buttonStyle(WorkspacePlainButtonStyle())
                                    .help(card.scanRootURL.path)
                                    .accessibilityLabel("\(L10n.tr("浏览存储卡")) \(card.name)")
                                    .accessibilityValue(isCardActive ? L10n.tr("当前正在浏览") : L10n.tr("未在浏览"))
                                    .disabled(s.jobRunning || s.syncRunning)

                                    Button {
                                        s.openCardImport(source: card.scanRootURL)
                                    } label: {
                                        Image(systemName: "tray.and.arrow.down")
                                            .font(.system(size: 10))
                                            .foregroundStyle(WorkspaceTokens.accent)
                                            .frame(width: 20, height: 22)
                                    }
                                    .buttonStyle(WorkspacePlainButtonStyle())
                                    .help(L10n.tr("从此存储卡筛选并导入"))
                                    .accessibilityLabel("\(L10n.tr("按日期整卡扫描…")) \(card.name)")
                                    .disabled(s.jobRunning || s.syncRunning)

                                    Button {
                                        s.ejectCameraCard(card)
                                    } label: {
                                        Image(systemName: "eject.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18, height: 22)
                                    }
                                    .buttonStyle(WorkspacePlainButtonStyle())
                                    .help(L10n.tr("安全推出存储卡"))
                                    .accessibilityLabel("\(L10n.tr("安全推出存储卡")) \(card.name)")
                                    .disabled(s.jobRunning || s.syncRunning || s.folderLoading)
                                }

                                if isCardExpanded {
                                    VStack(alignment: .leading, spacing: 2) {
                                        if isIndexing && dateIndex == nil {
                                            HStack(spacing: 6) {
                                                ProgressView().controlSize(.mini)
                                                Text(L10n.tr("正在按日期分组…"))
                                                    .font(.system(size: 10.5))
                                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                            }
                                            .padding(.vertical, 3)
                                            .padding(.leading, 6)
                                        } else if let dateIndex {
                                            ForEach(dateIndex.dateFolders) { dayFolder in
                                                let dayActive = isCardActive && s.activeCardDateDay == dayFolder.day
                                                HStack(spacing: 4) {
                                                    Button {
                                                        s.openCameraCardDate(card, day: dayFolder.day)
                                                    } label: {
                                                        HStack(spacing: 5) {
                                                            Image(systemName: dayActive ? "folder.fill" : "calendar")
                                                                .font(.system(size: 10))
                                                                .foregroundStyle(dayActive ? WorkspaceTokens.accent : .secondary)
                                                            Text(L10n.tr(dayFolder.day))
                                                                .font(.monospacedDigit(.system(size: 11, weight: dayActive ? .semibold : .regular))())
                                                                .foregroundStyle(dayActive ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                                                .lineLimit(1)
                                                            Spacer(minLength: 2)
                                                            if dayFolder.protectedCount > 0 {
                                                                HStack(spacing: 1) {
                                                                    Image(systemName: "lock.fill")
                                                                        .font(.system(size: 8))
                                                                    Text("\(dayFolder.protectedCount)")
                                                                        .font(.monospacedDigit(.system(size: 9))())
                                                                }
                                                                .foregroundStyle(WorkspaceTokens.accent)
                                                            }
                                                            Text("\(dayFolder.photoCount)")
                                                                .font(.monospacedDigit(.system(size: 10))())
                                                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                                        }
                                                        .padding(.vertical, 3)
                                                        .padding(.horizontal, 6)
                                                        .background(
                                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                                .fill(dayActive ? WorkspaceTokens.accent.opacity(0.16) : Color.clear)
                                                        )
                                                    }
                                                    .buttonStyle(WorkspacePlainButtonStyle())

                                                    Button {
                                                        s.openCardImport(source: card.scanRootURL, initialDay: dayFolder.day)
                                                    } label: {
                                                        Image(systemName: "tray.and.arrow.down")
                                                            .font(.system(size: 9.5))
                                                            .foregroundStyle(WorkspaceTokens.accent.opacity(0.85))
                                                            .frame(width: 18, height: 18)
                                                    }
                                                    .buttonStyle(WorkspacePlainButtonStyle())
                                                    .help(L10n.tr("从此日期导入"))
                                                    .accessibilityLabel("\(L10n.tr("从此日期导入")) \(dayFolder.day) · \(card.name)")
                                                    .disabled(s.jobRunning || s.syncRunning)
                                                }
                                            }

                                            if dateIndex.dateFolders.count > 1 {
                                                let allActive = isCardActive && s.activeCardDateDay == nil
                                                Button {
                                                    s.openCameraCard(card, preferLatestDate: false)
                                                } label: {
                                                    HStack(spacing: 5) {
                                                        Image(systemName: "photo.on.rectangle.angled")
                                                            .font(.system(size: 10))
                                                            .foregroundStyle(allActive ? WorkspaceTokens.accent : .secondary)
                                                        Text(L10n.tr("全部照片"))
                                                            .font(.system(size: 11, weight: allActive ? .semibold : .regular))
                                                            .foregroundStyle(allActive ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                                        Spacer(minLength: 2)
                                                        Text("\(dateIndex.totalPhotoCount)")
                                                            .font(.monospacedDigit(.system(size: 10))())
                                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                                    }
                                                    .padding(.vertical, 3)
                                                    .padding(.horizontal, 6)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                            .fill(allActive ? WorkspaceTokens.accent.opacity(0.16) : Color.clear)
                                                    )
                                                }
                                                .buttonStyle(WorkspacePlainButtonStyle())
                                            }
                                        }
                                    }
                                    .padding(.leading, 14)
                                }
                            }
                        }
                    }
                }

            if let currentFolder = s.folder {
                sidebarSection(id: "currentFolder", title: "当前目录", symbol: "folder.fill", defaultExpanded: true) {
                    folderTreeRow(url: currentFolder, depth: 0)
                }
            }

            sidebarSection(id: "favorites", title: "收藏夹", symbol: "star.fill", defaultExpanded: !s.favoriteFolders.isEmpty) {
                if s.favoriteFolders.isEmpty {
                    Text(L10n.tr("暂无收藏文件夹"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .padding(.vertical, 2)
                } else {
                    ForEach(s.favoriteFolders, id: \.path) { url in
                        HStack(spacing: 4) {
                            folderShortcutButton(url: url, icon: "folder.fill", accent: s.folder?.standardizedFileURL.path == url.standardizedFileURL.path)
                            Button {
                                s.toggleFavoriteFolder(url)
                            } label: {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(WorkspaceTokens.accent)
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                            .help(L10n.tr("移除收藏"))
                        }
                    }
                }
            }

            sidebarSection(
                id: "volumes",
                title: "卷宗与位置",
                symbol: "externaldrive",
                defaultExpanded: false,
                trailingAction: {
                    refreshMountedVolumesAsync()
                    s.refreshCameraCardsAsync()
                },
                trailingSymbol: "arrow.clockwise"
            ) {
                ForEach(mountedVolumes, id: \.path) { vol in
                    folderTreeRow(url: vol, depth: 0)
                }
            }

            sidebarSection(id: "recents", title: "最近访问", symbol: "clock", defaultExpanded: false) {
                if s.recentFolders.isEmpty {
                    Text(L10n.tr("暂无最近访问记录"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .padding(.vertical, 2)
                } else {
                    ForEach(s.recentFolders, id: \.path) { url in
                        folderShortcutButton(
                            url: url,
                            icon: "folder",
                            accent: s.folder?.standardizedFileURL.path == url.standardizedFileURL.path
                        )
                    }
                }
            }
        }
    }

    private func folderTreeRow(url: URL, depth: Int) -> AnyView {
        let stdPath = url.standardizedFileURL.path
        let isExpanded = expandedPaths.contains(stdPath)
        let isCurrent = s.folder?.standardizedFileURL.path == stdPath
        let children = childCache[stdPath] ?? []

        return AnyView(
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if depth > 0 {
                        Spacer().frame(width: CGFloat(min(depth, 4)) * 10)
                    }
                    Button {
                        if isExpanded {
                            expandedPaths.remove(stdPath)
                        } else {
                            if childCache[stdPath] == nil || folderErrors[stdPath] != nil {
                                loadSubfolders(for: url)
                            }
                            expandedPaths.insert(stdPath)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 18)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())

                    Button {
                        // N01：目录树切换也走离开确认（dirty crop / 保存失败），不再静默取消裁剪。
                        if s.folder?.standardizedFileURL.path != stdPath,
                           s.confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) {
                            s.openFolder(url)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: isCurrent ? "folder.fill" : "folder")
                                .font(.system(size: 11))
                                .foregroundStyle(isCurrent ? WorkspaceTokens.accent : .secondary)
                            Text(url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent)
                                .font(.system(size: 11.5, weight: isCurrent ? .semibold : .regular))
                                .foregroundStyle(isCurrent ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 2)
                        }
                        .padding(.vertical, 3)
                        .padding(.horizontal, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isCurrent ? WorkspaceTokens.accent.opacity(0.16) : Color.clear)
                        )
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .help(url.path)
                    .modifier(FolderDropTargetModifier(s: s, targetURL: url))
                }

                if isExpanded {
                    if let err = folderErrors[stdPath] {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.orange)
                            Text("\(L10n.tr("目录读取失败"))：\(err)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Button(L10n.tr("重试")) {
                                loadSubfolders(for: url)
                            }
                            .controlSize(.mini)
                        }
                        .padding(.leading, CGFloat(min(depth + 1, 4)) * 10 + 18)
                        .padding(.vertical, 2)
                    } else if loadingFolders.contains(stdPath) && children.isEmpty {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(L10n.tr("正在扫描子文件夹…"))
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.leading, CGFloat(min(depth + 1, 4)) * 10 + 18)
                        .padding(.vertical, 2)
                    } else if children.isEmpty {
                        Text(L10n.tr("无子文件夹"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary.opacity(0.7))
                            .padding(.leading, CGFloat(min(depth + 1, 4)) * 10 + 18)
                            .padding(.vertical, 2)
                    } else {
                        let limit = expandedSubfolderLimit[stdPath] ?? 60
                        ForEach(Array(children.prefix(limit)), id: \.path) { child in
                            folderTreeRow(url: child, depth: depth + 1)
                        }
                        if children.count > limit {
                            let remaining = children.count - limit
                            Button {
                                expandedSubfolderLimit[stdPath] = children.count
                            } label: {
                                Text("\(L10n.tr("显示更多子文件夹")) (+\(remaining))")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(WorkspaceTokens.accent)
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                            .padding(.leading, CGFloat(min(depth + 1, 4)) * 10 + 18)
                            .padding(.vertical, 3)
                        }
                    }
                }
            }
        )
    }

    private func folderShortcutButton(url: URL, icon: String, accent: Bool) -> some View {
        Button {
            if s.confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) { s.openFolder(url) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundStyle(accent ? WorkspaceTokens.accent : .secondary)
                Text(url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent)
                    .font(.system(size: 11.5, weight: accent ? .semibold : .regular))
                    .foregroundStyle(accent ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(accent ? WorkspaceTokens.accent.opacity(0.15) : Color.primary.opacity(0.03))
            )
            .overlay(
                // 悬停：底色淡入。这是侧栏行最基本的一层反馈 ——
                // 没有它，鼠标扫过一长串目录项完全不知道自己在哪儿。
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(hoveredFolder == url ? 0.05 : 0))
            )
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .onHover { hovering in
            hoveredFolder = hovering ? url : (hoveredFolder == url ? nil : hoveredFolder)
        }
        .workspaceMotion(
            accessOptions.reduceMotion ? nil : WorkspaceMotion.hoverFade(options: accessOptions),
            value: hoveredFolder == url
        )
        .help(url.path)
        .modifier(FolderDropTargetModifier(s: s, targetURL: url))
    }

    private var filtersContentSection: some View {
        let summary = s.facetSummary
        let ratingActive = !s.filterExactRatings.isEmpty || s.filterRating > 0
        let flagActive = s.filterFlag != .all || s.filterPicked || s.filterProtectedOnly
        let focalActive = !s.filterFocalRanges.isEmpty || !s.filterFocalLengths.isEmpty
        let lensActive = !s.filterLenses.isEmpty || s.filterLens != nil
        let formatActive = !s.filterFormats.isEmpty || s.filterFormat != nil
        let orientationActive = s.filterOrientation != nil
        let colorActive = s.filterColorLabel != nil
        let cullActive = s.cullingFilter != .all
        let peopleActive = s.filterPersonClusterID != nil
        let dateActive = s.filterDateDay != nil
        let cameraActive = !s.filterCameras.isEmpty || s.filterCamera != nil
        let cameraSerialActive = !s.filterCameraSerials.isEmpty
        let keywordActive = s.filterKeyword != nil

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(s.hasActivePhotoFilter ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                    Text(L10n.tr("筛选"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                    if s.hasActivePhotoFilter {
                        Circle()
                            .fill(WorkspaceTokens.accent)
                            .frame(width: 5, height: 5)
                    }
                    Spacer(minLength: 4)
                    Text("\(L10n.tr("显示")) \(s.visiblePhotoIndices.count) / \(summary.totalCount)")
                        .font(.monospacedDigit(.system(size: 10.5))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }

                HStack(spacing: 8) {
                    if !s.visiblePhotoIndices.isEmpty {
                        Button(L10n.tr("复制结果…")) {
                            s.showOrganizeFiles = true
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                    if let review = s.clientFeedbackReview {
                        Button(L10n.tr("客户选择") + " (\(review.items.count))") {
                            s.showClientFeedbackWindow()
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .buttonStyle(WorkspacePlainButtonStyle())
                    } else if s.cloudProofingConfig?.isConfigured == true {
                        Button(L10n.tr("查看客户选择…")) {
                            s.showCloudGalleries = true
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .buttonStyle(WorkspacePlainButtonStyle())
                    } else {
                        Button(L10n.tr("客户选片…")) {
                            s.showProofingExport = true
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                    Spacer()
                    if s.hasActivePhotoFilter {
                        Button(L10n.tr("清除全部")) {
                            s.clearAllPhotoFilters()
                        }
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.accent)
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField(L10n.tr("搜索名称/相机/关键词"), text: $s.librarySearchInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !s.librarySearchInput.isEmpty {
                        Button { s.librarySearchInput = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }

            if s.folder != nil {
                HStack(spacing: 6) {
                    Button {
                        s.showClientReceipts = true
                    } label: {
                        Label(L10n.tr("客户回执"), systemImage: "heart.text.square")
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(L10n.tr("导入回执、查看备注和切换轮次"))
                    if s.clientDelivery != nil {
                        Button {
                            if s.filterClientSelection { s.filterClientSelection = false }
                            else { s.showClientSelection() }
                        } label: {
                            Text(String(format: L10n.tr("入选 %d"), s.clientSelectionIDs.count)).monospacedDigit()
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: s.filterClientSelection))
                        .disabled(s.clientSelectionIDs.isEmpty)
                        .help(L10n.tr("仅显示本次客户选择"))
                    }
                }
                .controlSize(.small)
                .disabled(s.folderLoading || s.jobRunning || s.syncRunning || s.metadataWriting || s.cropSession != nil)
            }

            sidebarSection(
                id: "clientSelection",
                title: "客户选择",
                symbol: "heart.text.square",
                defaultExpanded: true,
                activeIndicator: s.filterClientSelection || s.filterClientNoted
            ) {
                facetRow(
                    label: L10n.tr(s.clientDelivery?.rejected == true ? "旧轮次客户选择" : "客户选中照片"),
                    count: s.clientSelectionIDs.count,
                    active: s.filterClientSelection
                ) {
                    guard !s.clientSelectionIDs.isEmpty else { return }
                    if s.filterClientSelection { s.filterClientSelection = false } else { s.showClientSelection() }
                }
                facetRow(
                    label: L10n.tr("含客户备注"),
                    count: s.clientNotedPhotoIDs.count,
                    active: s.filterClientNoted
                ) {
                    guard !s.clientNotedPhotoIDs.isEmpty else { return }
                    s.filterClientNoted.toggle()
                }
                if let review = s.clientFeedbackReview {
                    Text("\(review.title) · ♥ \(review.pickedCount) · \(L10n.tr("备注")) \(review.notedCount)")
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.horizontal, 6)
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if s.clientFeedbackReview != nil {
                            Button(L10n.tr("反馈明细…")) {
                                s.showClientFeedbackWindow()
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: false))
                            .controlSize(.small)
                        }
                        if s.cloudProofingConfig?.isConfigured == true {
                            Button(L10n.tr("拉取云端…")) {
                                s.showCloudGalleries = true
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: false))
                            .controlSize(.small)
                        } else {
                            Button(L10n.tr("发布/选片…")) {
                                s.showProofingExport = true
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: false))
                            .controlSize(.small)
                        }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 6) {
                        Button(L10n.tr("导入 CSV…")) {
                            s.promptAndImportProofingCSV(router: nil)
                        }
                        .buttonStyle(WorkspaceButtonStyle(prominent: false))
                        .controlSize(.small)
                        .disabled(s.items.isEmpty || s.jobRunning || s.folderLoading)
                        if s.clientDelivery != nil {
                            Button(L10n.tr("结束客户核对")) {
                                s.endClientDelivery()
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: false))
                            .controlSize(.small)
                            .disabled(s.jobRunning || s.folderLoading)
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(.top, 2)
            }

            sidebarSection(id: "rating", title: "星级评分", symbol: "star", defaultExpanded: true, activeIndicator: ratingActive) {
                WorkspaceGlassSegmentedControl(selection: $ratingExactMode, options: [true, false]) { isExact in
                    Text(L10n.tr(isExact ? "精确多选" : "最低 ≥"))
                        .font(.system(size: 10))
                }
                .controlSize(.mini)
                .onChange(of: ratingExactMode) { _, isExact in
                    if isExact {
                        s.filterRating = 0
                    } else {
                        s.filterExactRatings.removeAll()
                    }
                }

                if ratingExactMode {
                    facetRow(
                        label: L10n.tr("所有星级"),
                        count: summary.totalCount,
                        active: s.filterExactRatings.isEmpty && s.filterRating == 0
                    ) {
                        s.filterExactRatings.removeAll()
                        s.filterRating = 0
                    }
                    facetRow(
                        label: L10n.tr("无星"),
                        count: summary.ratingExactCounts[0] ?? summary.unratedCount,
                        active: s.filterExactRatings.contains(0),
                        showsCheckbox: true
                    ) {
                        s.filterRating = 0
                        if s.filterExactRatings.contains(0) { s.filterExactRatings.remove(0) }
                        else { s.filterExactRatings.insert(0) }
                    }
                    ForEach((1...5).reversed(), id: \.self) { star in
                        facetRow(
                            label: "\(star) ★",
                            count: summary.ratingExactCounts[star] ?? 0,
                            active: s.filterExactRatings.contains(star),
                            showsCheckbox: true
                        ) {
                            s.filterRating = 0
                            if s.filterExactRatings.contains(star) { s.filterExactRatings.remove(star) }
                            else { s.filterExactRatings.insert(star) }
                        }
                    }
                } else {
                    facetRow(label: L10n.tr("所有星级"), count: summary.totalCount, active: s.filterRating == 0) {
                        s.filterRating = 0
                    }
                    ForEach((1...5).reversed(), id: \.self) { star in
                        facetRow(
                            label: "\(star) ★ +",
                            count: summary.ratingAtLeastCounts[star] ?? 0,
                            active: s.filterRating == star
                        ) {
                            s.filterExactRatings.removeAll()
                            s.filterRating = s.filterRating == star ? 0 : star
                        }
                    }
                }
            }

            sidebarSection(id: "color", title: "颜色标签", symbol: "tag", defaultExpanded: false, activeIndicator: colorActive) {
                facetRow(label: L10n.tr("全部色标"), count: summary.totalCount, active: s.filterColorLabel == nil) {
                    s.filterColorLabel = nil
                }
                ForEach([ColorLabel.red, .yellow, .green, .blue, .purple], id: \.self) { lbl in
                    facetRow(
                        label: L10n.tr(lbl.label),
                        count: summary.colorCounts[lbl] ?? 0,
                        active: s.filterColorLabel == lbl,
                        dotColor: bridgeSwiftUIColor(lbl)
                    ) {
                        s.filterColorLabel = s.filterColorLabel == lbl ? nil : lbl
                    }
                }
            }

            sidebarSection(id: "flag", title: "标记状态", symbol: "flag", defaultExpanded: true, activeIndicator: flagActive) {
                ForEach(PhotoFlagFilter.allCases, id: \.self) { flag in
                    let count = summary.flagCounts[flag] ?? 0
                    let rowActive: Bool = {
                        switch flag {
                        case .all: return s.filterFlag == .all && !s.filterPicked && !s.hideRejected
                        case .picked: return s.filterFlag == .picked || s.filterPicked
                        case .rejected: return s.filterFlag == .rejected
                        case .unflagged: return s.filterFlag == .unflagged
                        }
                    }()
                    facetRow(
                        label: L10n.tr(flag.title),
                        count: count,
                        active: rowActive
                    ) {
                        s.filterPicked = false
                        if flag == .all { s.hideRejected = false }
                        s.filterFlag = flag
                    }
                }
                if summary.protectedCount > 0 || s.filterProtectedOnly {
                    facetRow(
                        label: L10n.tr("机内保护锁"),
                        count: summary.protectedCount,
                        active: s.filterProtectedOnly
                    ) {
                        s.filterProtectedOnly.toggle()
                    }
                }
            }

            if !summary.cameraCounts.isEmpty {
                sidebarSection(id: "camera", title: "相机机型", symbol: "camera", defaultExpanded: true, activeIndicator: cameraActive) {
                    ForEach(summary.cameraCounts, id: \.name) { row in
                        let active = s.filterCameras.contains(row.name) || (s.filterCameras.isEmpty && s.filterCamera == row.name)
                        facetRow(
                            label: row.name,
                            count: row.count,
                            active: active,
                            showsCheckbox: true
                        ) {
                            if let legacy = s.filterCamera {
                                s.filterCameras.insert(legacy)
                                s.filterCamera = nil
                            }
                            if s.filterCameras.contains(row.name) { s.filterCameras.remove(row.name) }
                            else { s.filterCameras.insert(row.name) }
                        }
                    }
                }
            }

            if !summary.cameraSerialCounts.isEmpty || cameraSerialActive {
                sidebarSection(id: "cameraSerial", title: "相机序列号", symbol: "barcode", defaultExpanded: false, activeIndicator: cameraSerialActive) {
                    ForEach(summary.cameraSerialCounts, id: \.serial) { row in
                        let active = s.filterCameraSerials.contains(row.serial)
                        facetRow(
                            label: row.serial,
                            count: row.count,
                            active: active,
                            showsCheckbox: true
                        ) {
                            if s.filterCameraSerials.contains(row.serial) { s.filterCameraSerials.remove(row.serial) }
                            else { s.filterCameraSerials.insert(row.serial) }
                        }
                    }
                }
            }

            if !summary.lensCounts.isEmpty {
                sidebarSection(id: "lens", title: "镜头型号", symbol: "camera.aperture", defaultExpanded: true, activeIndicator: lensActive) {
                    ForEach(summary.lensCounts, id: \.name) { row in
                        let active = s.filterLenses.contains(row.name) || (s.filterLenses.isEmpty && s.filterLens == row.name)
                        facetRow(
                            label: row.name,
                            count: row.count,
                            active: active,
                            showsCheckbox: true
                        ) {
                            if let legacy = s.filterLens {
                                s.filterLenses.insert(legacy)
                                s.filterLens = nil
                            }
                            if s.filterLenses.contains(row.name) { s.filterLenses.remove(row.name) }
                            else { s.filterLenses.insert(row.name) }
                        }
                    }
                }
            }

            sidebarSection(id: "focal", title: "焦段范围", symbol: "scope", defaultExpanded: true, activeIndicator: focalActive) {
                facetRow(
                    label: L10n.tr("全部焦段"),
                    count: summary.totalCount,
                    active: s.filterFocalRanges.isEmpty && s.filterFocalLengths.isEmpty
                ) {
                    s.filterFocalRanges.removeAll()
                    s.filterFocalLengths.removeAll()
                }
                ForEach(PhotoFocalRange.allCases, id: \.self) { range in
                    let cnt = summary.focalRangeCounts[range] ?? 0
                    if cnt > 0 || s.filterFocalRanges.contains(range) {
                        facetRow(
                            label: L10n.tr(range.title),
                            count: cnt,
                            active: s.filterFocalRanges.contains(range),
                            showsCheckbox: true
                        ) {
                            if s.filterFocalRanges.contains(range) { s.filterFocalRanges.remove(range) }
                            else { s.filterFocalRanges.insert(range) }
                        }
                    }
                }
                if !summary.focalLengthCounts.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(summary.focalLengthCounts, id: \.mm) { entry in
                                let active = s.filterFocalLengths.contains(entry.mm)
                                Button {
                                    if active { s.filterFocalLengths.remove(entry.mm) }
                                    else { s.filterFocalLengths.insert(entry.mm) }
                                } label: {
                                    Text("\(entry.mm)mm (\(entry.count))")
                                        .font(.monospacedDigit(.system(size: 10, weight: active ? .semibold : .regular))())
                                        .foregroundStyle(active ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2.5)
                                        .workspaceGlassChip(selected: active, capsule: true, compact: true)
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                            }
                        }
                    }
                }
            }

            sidebarSection(id: "orientation", title: "画面方向", symbol: "aspectratio", defaultExpanded: false, activeIndicator: orientationActive) {
                facetRow(label: L10n.tr("全部方向"), count: summary.totalCount, active: s.filterOrientation == nil) {
                    s.filterOrientation = nil
                }
                ForEach(PhotoOrientation.allCases, id: \.self) { ori in
                    facetRow(
                        label: L10n.tr(ori.title),
                        count: summary.orientationCounts[ori] ?? 0,
                        active: s.filterOrientation == ori
                    ) {
                        s.filterOrientation = s.filterOrientation == ori ? nil : ori
                    }
                }
            }

            if !summary.formatCounts.isEmpty {
                sidebarSection(id: "format", title: "文件格式", symbol: "doc", defaultExpanded: true, activeIndicator: formatActive) {
                    ForEach(summary.formatCounts, id: \.format) { row in
                        let active = s.filterFormats.contains(row.format) || (s.filterFormats.isEmpty && s.filterFormat == row.format)
                        facetRow(
                            label: row.format,
                            count: row.count,
                            active: active,
                            showsCheckbox: true
                        ) {
                            if let legacy = s.filterFormat {
                                s.filterFormats.insert(legacy)
                                s.filterFormat = nil
                            }
                            if s.filterFormats.contains(row.format) { s.filterFormats.remove(row.format) }
                            else { s.filterFormats.insert(row.format) }
                        }
                    }
                }
            }

            sidebarSection(id: "cull", title: "智能挑片", symbol: "sparkles.rectangle.stack", defaultExpanded: false, activeIndicator: cullActive) {
                ForEach(CullingFilter.allCases, id: \.self) { cf in
                    facetRow(
                        label: L10n.tr(cf.label),
                        count: summary.cullCounts[cf] ?? 0,
                        active: s.cullingFilter == cf
                    ) {
                        s.cullingFilter = cf
                    }
                }
            }

            sidebarSection(
                id: "people",
                title: "人物",
                symbol: "person.2.crop.square.stack",
                defaultExpanded: false,
                activeIndicator: peopleActive,
                trailingAction: { showPeopleThreshold.toggle() },
                trailingSymbol: "slider.horizontal.3"
            ) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Button {
                            if s.faceIndexingRunning {
                                s.cancelFaceIndexing()
                            } else {
                                s.startFaceIndexing(forceRecluster: false)
                            }
                        } label: {
                            Label(L10n.tr(s.faceIndexingRunning ? "取消识别" : "识别人物"),
                                  systemImage: s.faceIndexingRunning ? "xmark.circle" : "person.crop.rectangle.stack")
                                .font(.system(size: 10.5, weight: .medium))
                        }
                        .controlSize(.small)
                        .disabled(s.items.isEmpty || s.folderLoading)
                        Spacer(minLength: 0)
                    }

                    if s.faceIndexingRunning {
                        ProgressView(value: s.faceIndexingProgress, total: 1.0)
                            .progressViewStyle(.linear)
                    }

                    if showPeopleThreshold {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(L10n.tr("聚类阈值")).font(.system(size: 10)).foregroundStyle(.secondary)
                                Spacer()
                                Text(String(format: "%.2f", s.faceClusterThreshold))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $s.faceClusterThreshold, in: 0.40...0.75, step: 0.05)
                                .controlSize(.mini)
                            Button(L10n.tr("重新聚类")) {
                                s.startFaceIndexing(forceRecluster: true)
                            }
                            .controlSize(.mini)
                            .disabled(s.items.isEmpty || s.faceIndexingRunning)
                        }
                        .padding(6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }

                    let visibleClusters = showIgnoredPeople ? s.personClusters : s.personClusters.filter { !$0.ignored }
                    let ignoredCount = s.personClusters.filter(\.ignored).count

                    if !s.personClusters.isEmpty {
                        facetRow(label: L10n.tr("全部人物"), count: summary.totalCount, active: s.filterPersonClusterID == nil) {
                            s.filterPersonClusterID = nil
                        }
                        ForEach(visibleClusters) { cluster in
                            Button {
                                s.filterPersonClusterID = (s.filterPersonClusterID == cluster.id ? nil : cluster.id)
                            } label: {
                                HStack(spacing: 6) {
                                    PersonAvatarThumb(cluster: cluster)
                                    Text(cluster.name)
                                        .font(.system(size: 11, weight: s.filterPersonClusterID == cluster.id ? .semibold : .regular))
                                        .foregroundStyle(cluster.ignored ? .secondary : WorkspaceTokens.primaryText)
                                        .lineLimit(1)
                                    Spacer(minLength: 2)
                                    Text("\(cluster.photoCount)")
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(s.filterPersonClusterID == cluster.id ? WorkspaceTokens.accent.opacity(0.18) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                            .contextMenu {
                                Button(L10n.tr("重命名…")) {
                                    renamePersonDraft = cluster.name
                                    renamingPersonCluster = cluster
                                }
                                let targets = s.personClusters.filter { $0.id != cluster.id && !$0.ignored }
                                if !targets.isEmpty {
                                    Menu(L10n.tr("合并到…")) {
                                        ForEach(targets) { other in
                                            Button(other.name) {
                                                s.mergePersonCluster(cluster.id, into: other.id)
                                            }
                                        }
                                    }
                                }
                                Button(L10n.tr(cluster.ignored ? "取消忽略" : "忽略此人")) {
                                    s.setPersonClusterIgnored(cluster.id, ignored: !cluster.ignored)
                                }
                                Divider()
                                Button(L10n.tr("只看此人的 ≥4 星")) {
                                    s.filterPersonWithMinRating(cluster.id, minRating: 4)
                                }
                            }
                        }
                        if ignoredCount > 0 {
                            Button(L10n.tr(showIgnoredPeople ? "隐藏已忽略人物" : "显示已忽略人物")) {
                                showIgnoredPeople.toggle()
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        }
                    } else if !s.faceIndexingRunning {
                        Text(L10n.tr("点击「识别人物」在本地按人脸聚类"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .onAppear { s.refreshCachedPersonClusters() }
                .alert(L10n.tr("重命名人物"), isPresented: Binding(
                    get: { renamingPersonCluster != nil },
                    set: { if !$0 { renamingPersonCluster = nil } }
                )) {
                    TextField(L10n.tr("人物名称"), text: $renamePersonDraft)
                    Button(L10n.tr("取消"), role: .cancel) { renamingPersonCluster = nil }
                    Button(L10n.tr("好")) {
                        if let target = renamingPersonCluster {
                            s.renamePersonCluster(target.id, to: renamePersonDraft)
                        }
                        renamingPersonCluster = nil
                    }
                }
            }

            if !summary.dateCounts.isEmpty {
                sidebarSection(id: "date", title: "拍摄日期", symbol: "calendar", defaultExpanded: false, activeIndicator: dateActive) {
                    if summary.dateCounts.count > 10 || !dateSearchText.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            TextField(L10n.tr("搜索日期"), text: $dateSearchText)
                                .textFieldStyle(.plain)
                                .font(.system(size: 10.5))
                            if !dateSearchText.isEmpty {
                                Button { dateSearchText = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                    let needle = dateSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let matchingDates = needle.isEmpty
                        ? summary.dateCounts
                        : summary.dateCounts.filter { $0.day.localizedStandardContains(needle) }
                    let displayedDates = (!needle.isEmpty || showAllDates) ? matchingDates : Array(matchingDates.prefix(15))
                    if displayedDates.isEmpty {
                        Text(L10n.tr("未找到匹配日期"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(displayedDates, id: \.day) { row in
                            facetRow(
                                label: row.day,
                                count: row.count,
                                active: s.filterDateDay == row.day
                            ) {
                                s.filterDateDay = s.filterDateDay == row.day ? nil : row.day
                            }
                        }
                        if needle.isEmpty && matchingDates.count > 15 {
                            Button {
                                showAllDates.toggle()
                            } label: {
                                Text(showAllDates ? L10n.tr("收起日期") : "\(L10n.tr("展开全部日期")) (\(matchingDates.count))")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(WorkspaceTokens.accent)
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                            .padding(.top, 2)
                        }
                    }
                }
            }

            if !summary.keywordCounts.isEmpty {
                sidebarSection(id: "keyword", title: "关键词标签", symbol: "number", defaultExpanded: false, activeIndicator: keywordActive) {
                    ForEach(summary.keywordCounts, id: \.tag) { row in
                        facetRow(
                            label: row.tag,
                            count: row.count,
                            active: s.filterKeyword == row.tag
                        ) {
                            s.filterKeyword = s.filterKeyword == row.tag ? nil : row.tag
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarSection<Content: View>(
        id: String,
        title: String,
        symbol: String,
        defaultExpanded: Bool = true,
        activeIndicator: Bool = false,
        trailingAction: (() -> Void)? = nil,
        trailingSymbol: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let expanded = sectionExpanded[id] ?? (defaultExpanded || activeIndicator)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Button {
                    // 在动画事务里提交，展开/收起的 transition 才会播。
                    if accessOptions.reduceMotion {
                        sectionExpanded[id] = !expanded
                    } else {
                        withAnimation(WorkspaceMotion.Spring.panel) {
                            sectionExpanded[id] = !expanded
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.8))
                            .frame(width: 10)
                            // 箭头旋转而不是换图标：旋转能看出是同一个东西翻开了。
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .workspaceMotion(
                                accessOptions.reduceMotion ? nil : WorkspaceMotion.Spring.select,
                                value: expanded
                            )
                        Image(systemName: symbol)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(activeIndicator ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                        Text(L10n.tr(title))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(activeIndicator ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                        if activeIndicator {
                            Circle()
                                .fill(WorkspaceTokens.accent)
                                .frame(width: 5, height: 5)
                        }
                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())

                if let trailingAction, let trailingSymbol {
                    Button(action: trailingAction) {
                        Image(systemName: trailingSymbol)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                }
            }
            if expanded {
                content()
                    // 分组展开：淡入 + 轻微下落。硬切会让长侧栏显得很「生」。
                    .transition(
                        accessOptions.reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .move(edge: .top).combined(with: .scale(scale: 0.98)))
                    )
            }
        }
    }

    private func facetRow(
        label: String,
        count: Int,
        active: Bool,
        dotColor: Color? = nil,
        showsCheckbox: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredFacet == label
        return Button(action: action) {
            HStack(spacing: 6) {
                if showsCheckbox {
                    Image(systemName: active ? "checkmark.square.fill" : "square")
                        .font(.system(size: 10))
                        .foregroundStyle(active ? WorkspaceTokens.accent : .secondary.opacity(0.65))
                        .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: active)
                }
                if let dotColor {
                    Circle().fill(dotColor).frame(width: 8, height: 8)
                }
                Text(label)
                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(count)")
                    .font(.monospacedDigit(.system(size: 10))())
                    .foregroundStyle(active ? WorkspaceTokens.accent : .secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    // 悬停底色：侧栏每一行都能被「点亮」一小下。
                    // Apple 的侧栏行在鼠标经过时都有这层反馈 ——
                    // 它是判断「这一行可点」的第一层线索。
                    .fill(active ? WorkspaceTokens.accent.opacity(0.16)
                                 : (isHovered ? Color.primary.opacity(0.055) : Color.clear))
            )
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .onHover { hovering in
            hoveredFacet = hovering ? label : (hoveredFacet == label ? nil : hoveredFacet)
        }
        .workspaceMotion(
            accessOptions.reduceMotion ? nil : WorkspaceMotion.hoverFade(options: accessOptions),
            value: isHovered
        )
    }

    private func chooseAndOpenFolder() {
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: s.folder)
        if panel.runModal() == .OK, let url = panel.url,
           s.confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) {
            s.openFolder(url)
        }
    }
}

// MARK: - Bridge 中央舞台区（面包屑、多形态看片、排序/堆叠/批处理、进入编辑）

struct BridgeStageView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState

    @State private var confirmTrashIDs: [UUID] = []
    @State private var showTrashConfirm = false

    var body: some View {
        VStack(spacing: 0) {
            stageToolbar
            cameraCardImportBanner
            hiddenSelectionBanner
            activeTaskBanner

            Group {
                if s.items.isEmpty && !s.folderLoading {
                    emptyFolderState
                } else {
                    switch session.bridgeStageMode {
                    case .grid:
                        GridCanvasView(embeddedInBridge: true) {
                            s.ensureCurrentSourceLoaded()
                            session.mode = .edit
                            s.canvasDisplayMode = .single
                        }
                    case .compare, .survey:
                        CompareCanvasView(embeddedInBridge: true)
                    case .filmstripReview:
                        BridgeFilmstripReviewView(session: session)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(StudioStyle.canvas)
        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers in
            guard let first = providers.first else { return false }
            Task { @MainActor in
                if let url = await withCheckedContinuation({ (cont: CheckedContinuation<URL?, Never>) in
                    _ = first.loadObject(ofClass: URL.self) { u, _ in cont.resume(returning: u) }
                }) {
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        s.openFolder(url)
                    } else {
                        _ = s.handleCanvasDrop([url])
                    }
                }
            }
            return true
        }
        .alert(L10n.tr(s.fileOperationSummary(for: confirmTrashIDs).confirmationTitle), isPresented: $showTrashConfirm) {
            let summary = s.fileOperationSummary(for: confirmTrashIDs)
            Button(L10n.tr("取消"), role: .cancel) { confirmTrashIDs = [] }
            Button(L10n.tr(summary.confirmButtonTitle), role: .destructive) {
                let captured = s.fileOperationSummary(for: confirmTrashIDs)
                confirmTrashIDs = []
                if captured.hasVirtualCopiesOnly {
                    _ = s.deleteVirtualCopies(ids: captured.standaloneVirtualCopyIDs)
                } else {
                    if !captured.originalItems.isEmpty {
                        _ = s.trashPhotos(ids: captured.originalItems.map(\.id))
                    }
                    if !captured.standaloneVirtualCopyIDs.isEmpty {
                        _ = s.deleteVirtualCopies(ids: captured.standaloneVirtualCopyIDs)
                    }
                }
            }
        } message: {
            Text(L10n.tr(s.fileOperationSummary(for: confirmTrashIDs).confirmationMessage))
        }
    }

    @ViewBuilder
    private var hiddenSelectionBanner: some View {
        let hiddenCount = s.hiddenSelectedPhotoCount
        if hiddenCount > 0 {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.accent)
                    Text("\(L10n.tr("另有")) \(hiddenCount) \(L10n.tr("张已勾选照片被当前筛选隐藏（已从当前批处理范围排除）"))")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Spacer(minLength: 6)
                    Button(L10n.tr("清除隐藏勾选")) {
                        s.clearHiddenSelectedPhotos()
                    }
                    .controlSize(.mini)
                    .buttonStyle(WorkspaceButtonStyle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(WorkspaceTokens.accent.opacity(0.06))
                Divider().opacity(0.4)
            }
        }
    }

    @ViewBuilder
    private var cameraCardImportBanner: some View {
        if let card = s.activeBrowsingCameraCard {
            let nonVirtualSelected = s.visibleSelectedPhotos.filter { !$0.isVirtualCopy }.count
            let nonVirtualVisible = s.visiblePhotos.filter { !$0.isVirtualCopy }.count
            // I09/I15：与左栏、顶栏共用同一目标口径（已勾选优先，其次当前视图）。
            let explicitSelection = s.cardImportBrowseHasExplicitSelection
            let targetCount = s.cardImportBrowseTargetCount
            let importVerb = explicitSelection ? "导入所选" : (s.hasActivePhotoFilter ? "导入当前筛选" : "导入当前视图")
            let dateIndex = s.cardDateIndices[card.id]

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "sdcard.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceTokens.accent)
                    Text(card.name)
                        .font(.system(size: 11.5, weight: .semibold))
                        .lineLimit(1)

                    if let dateIndex, dateIndex.dateFolders.count > 1 {
                        Menu {
                            Button {
                                s.openCameraCard(card, preferLatestDate: false)
                            } label: {
                                if s.activeCardDateDay == nil { Label(L10n.tr("全部日期"), systemImage: "checkmark") }
                                else { Text(L10n.tr("全部日期")) }
                            }
                            Divider()
                            ForEach(dateIndex.dateFolders) { df in
                                Button {
                                    s.openCameraCardDate(card, day: df.day)
                                } label: {
                                    if s.activeCardDateDay == df.day {
                                        Label("\(L10n.tr(df.day)) (\(df.photoCount))", systemImage: "checkmark")
                                    } else {
                                        Text("\(L10n.tr(df.day)) (\(df.photoCount))")
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "calendar")
                                    .font(.system(size: 10))
                                Text(s.activeCardDateDay.map { L10n.tr($0) } ?? L10n.tr("全部日期"))
                                    .font(.system(size: 11))
                                    .lineLimit(1)
                            }
                            .workspaceGlassMenuChrome(compact: true)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .controlSize(.small)
                    }

                    Text(nonVirtualSelected > 0
                         ? "\(L10n.tr("已选")) \(nonVirtualSelected) \(L10n.tr("张"))"
                         : (s.hasActivePhotoFilter
                            ? "\(L10n.tr("当前筛选")) \(nonVirtualVisible) \(L10n.tr("张"))"
                            : "\(L10n.tr("共")) \(nonVirtualVisible) \(L10n.tr("张"))"))
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)

                    // I01：明确告知浏览原卡是只读的，打星/旗标/改名不写卡；导入才写入本机目录。
                    Label(L10n.tr("原卡只读浏览 · 导入才写入本机"), systemImage: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(L10n.tr("当前浏览的是相机存储卡：星级、旗标、色标与改名不会写回原卡；请用「导入」复制到本机后再编辑。"))

                    Spacer(minLength: 6)

                    Button(L10n.tr("按日期整卡扫描…")) {
                        s.activeCardImportPreselectedCandidates = nil
                        s.openCardImport(source: card.scanRootURL)
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .controlSize(.small)
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(L10n.tr("主动改为按日期整卡扫描（会勾选最新一天）；与上方「导入所选/当前视图」不同"))

                    Button {
                        s.openCardImportForCurrentBrowse(card: card)
                    } label: {
                        Label("\(L10n.tr(importVerb)) \(targetCount) \(L10n.tr("张"))", systemImage: "tray.and.arrow.down")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .controlSize(.small)
                    .disabled(!s.canUseCardImport)
                    .help(targetCount == 0
                          ? L10n.tr("当前没有可导入的照片（0 张）；不会自动改为整卡扫描。请调整筛选、重新勾选，或用「按日期整卡扫描…」。")
                          : (explicitSelection
                             ? L10n.tr("将已勾选的照片带入导入确认面板")
                             : L10n.tr("未勾选照片：将当前视图（筛选后）的照片带入导入确认面板") + "（\(targetCount)）"))
                    .accessibilityLabel(Text("\(L10n.tr(importVerb)) \(targetCount) \(L10n.tr("张"))"))
                    .accessibilityHint(Text(targetCount == 0
                                            ? L10n.tr("当前没有可导入的照片")
                                            : L10n.tr("打开导入确认面板，不会自动改为整卡扫描")))

                    Button {
                        s.ejectCameraCard(card)
                    } label: {
                        Image(systemName: "eject.fill")
                            .font(.system(size: 10.5))
                    }
                    .controlSize(.small)
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(L10n.tr("安全推出存储卡"))
                    .accessibilityLabel("\(L10n.tr("安全推出存储卡")) \(card.name)")
                    .disabled(s.jobRunning || s.syncRunning || s.folderLoading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(WorkspaceTokens.accent.opacity(0.08))
                Divider().opacity(0.45)
            }
        }
    }

    @ViewBuilder
    private var activeTaskBanner: some View {
        if s.syncRunning || s.cullingRunning || s.styleTrainingRunning || s.batchRunning || s.exportRunning || s.backgroundBatchRunning {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    if s.syncRunning || s.backgroundBatchRunning {
                        ProgressView(value: min(1, max(0, s.syncProgress)))
                            .frame(width: 110)
                    } else if s.cullingRunning {
                        ProgressView(value: min(1, max(0, s.cullingProgress)))
                            .frame(width: 110)
                    } else if s.styleTrainingRunning {
                        ProgressView(value: min(1, max(0, s.styleTrainingProgress)))
                            .frame(width: 110)
                    } else if s.batchRunning {
                        ProgressView(value: min(1, max(0, s.batchProgress)))
                            .frame(width: 110)
                    } else {
                        ProgressView().controlSize(.mini)
                    }

                    Text(s.styleTrainingRunning && !s.styleTrainingNote.isEmpty ? s.styleTrainingNote : s.status)
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 6)

                    Button(L10n.tr("取消")) {
                        if s.cullingRunning {
                            s.cancelSmartCulling()
                        } else if s.styleTrainingRunning {
                            s.cancelStyleProfileTraining()
                        } else {
                            s.cancelJobs()
                        }
                    }
                    .controlSize(.mini)
                    .buttonStyle(WorkspaceButtonStyle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.04))
                Divider().opacity(0.4)
            }
        }
    }

    private var stageToolbar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                breadcrumbBar
                Spacer(minLength: 8)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        // I15：卡名按钮固定为「浏览位置」（多卡逐张可辨）；导入是独立按钮，标题随范围/数量与状态变化。
                        ForEach(s.detectedCameraCards) { card in
                            let isBrowsing = s.activeBrowsingCameraCard?.id == card.id
                            Button {
                                s.openCameraCard(card, preferLatestDate: false)
                            } label: {
                                Label(card.name, systemImage: "sdcard.fill")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .controlSize(.small)
                            .buttonStyle(WorkspaceButtonStyle(selected: isBrowsing))
                            .disabled(s.jobRunning || s.syncRunning)
                            .help("\(L10n.tr("浏览存储卡"))：\(card.name)\(isBrowsing ? L10n.tr("（当前）") : "")")
                            .accessibilityLabel(Text("\(L10n.tr("浏览存储卡")) \(card.name)"))
                            .accessibilityValue(Text(isBrowsing ? L10n.tr("当前正在浏览") : L10n.tr("未在浏览")))
                        }
                        if let browsingCard = s.activeBrowsingCameraCard {
                            let importCount = s.cardImportBrowseTargetCount
                            let explicitPick = s.cardImportBrowseHasExplicitSelection
                            let verb = explicitPick ? "导入所选" : (s.hasActivePhotoFilter ? "导入当前筛选" : "导入当前视图")
                            Button {
                                s.openCardImportForCurrentBrowse(card: browsingCard)
                            } label: {
                                Label("\(L10n.tr(verb)) \(importCount) \(L10n.tr("张"))", systemImage: "tray.and.arrow.down")
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                            }
                            .controlSize(.small)
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .disabled(!s.canUseCardImport)
                            .help(importCount == 0
                                  ? L10n.tr("当前没有可导入的照片（0 张）；不会自动改为整卡扫描")
                                  : (explicitPick
                                     ? L10n.tr("将已勾选的照片带入导入确认面板")
                                     : L10n.tr("未勾选照片：将当前视图（筛选后）的照片带入导入确认面板")))
                            .accessibilityLabel(Text("\(L10n.tr(verb)) \(importCount) \(L10n.tr("张"))"))
                            .accessibilityHint(Text(importCount == 0 ? L10n.tr("当前没有可导入的照片") : L10n.tr("打开导入确认面板")))
                        }
                        Button {
                            s.browseFastCullEnabled.toggle()
                        } label: {
                            Label(L10n.tr("极速看片"), systemImage: s.browseFastCullEnabled ? "bolt.fill" : "bolt")
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                        .controlSize(.small)
                        .buttonStyle(WorkspaceButtonStyle(selected: s.browseFastCullEnabled))
                        .help(L10n.tr("选片时优先秒开内嵌高清预览，跳过无用 RAW 解码"))

                        Button {
                            session.quickReviewActive = true
                        } label: {
                            Label(L10n.tr("快速审片"), systemImage: "viewfinder")
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                        .controlSize(.small)
                        .buttonStyle(WorkspaceButtonStyle())
                        .disabled(s.current == nil)
                        .help(L10n.tr("空格全屏审片 (Space)"))

                        Button {
                            s.editSelection(in: session)
                        } label: {
                            Label(L10n.tr("进入编辑"), systemImage: "slider.horizontal.3")
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .controlSize(.small)
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .disabled(s.current == nil)
                        .help(L10n.tr("在编辑工作区打开当前照片 (E / Return)"))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(BridgeStageMode.allCases, id: \.self) { stage in
                        let selected = session.bridgeStageMode == stage
                        Button {
                            selectStageMode(stage)
                        } label: {
                            Text(L10n.tr(stage.title))
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: selected))
                    }

                    Divider().frame(height: 16)

                    Menu {
                        if s.similarPhotoTargetID != nil || !s.similarPhotoOrder.isEmpty {
                            Button {
                                s.activateSimilarSort()
                            } label: {
                                if s.similarPhotoTargetID != nil {
                                    Label(L10n.tr("相似度"), systemImage: "checkmark")
                                } else {
                                    Text(L10n.tr("相似度"))
                                }
                            }
                            Divider()
                        }
                        ForEach(PhotoSortKey.allCases, id: \.self) { key in
                            Button {
                                // Q05：相似度开启时点任何普通排序键都退出相似模式并应用该排序；
                                // 同一键再次点击只切换方向，不再出现「只改箭头不改次序」。
                                if s.sortKey == key && s.similarPhotoTargetID == nil {
                                    s.sortAscending.toggle()
                                } else {
                                    s.sortKey = key
                                    s.sortAscending = key.defaultAscending
                                }
                            } label: {
                                if s.sortKey == key && s.similarPhotoTargetID == nil {
                                    Label(L10n.tr(key.title), systemImage: "checkmark")
                                } else {
                                    Text(L10n.tr(key.title))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 10))
                            Text(L10n.tr(s.similarPhotoTargetID != nil ? "相似度" : s.sortKey.title))
                                .font(.system(size: 11))
                                .lineLimit(1)
                        }
                        .workspaceGlassMenuChrome(compact: true)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .controlSize(.small)

                    Button {
                        s.sortAscending.toggle()
                    } label: {
                        Image(systemName: s.sortAscending ? "arrow.up" : "arrow.down")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(L10n.tr(s.similarPhotoTargetID != nil
                        ? (s.sortAscending ? "当前最相似在前，点击改为最不相似在前" : "当前最不相似在前，点击改为最相似在前")
                        : (s.sortAscending ? "当前升序，点击改为降序" : "当前降序，点击改为升序")))

                    Button {
                        s.stackBursts.toggle()
                    } label: {
                        Label(L10n.tr("连拍堆叠"), systemImage: s.stackBursts ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(WorkspaceButtonStyle(selected: s.stackBursts))
                    .help(L10n.tr("将智能挑片识别的连拍组折叠堆叠"))

                    Menu {
                        let allTargets = s.aiBatchTargets()
                        Text(s.aiBatchScopeTitle(count: allTargets.count))
                        Button("\(L10n.tr("AI 批量智能初修（EXIF + 场景）")) (\(allTargets.count) \(L10n.tr("张")))") {
                            s.startBatchAutoDevelop(targets: allTargets, adaptiveMasks: true)
                        }
                        .disabled(allTargets.isEmpty || s.autoRunning || s.jobRunning || s.cropSession != nil)

                        if let cur = s.current {
                            let matchTargets = s.aiBatchTargets(excludingReferenceURL: cur.url, excludingReferenceCopyID: cur.virtualCopyID)
                            Button(L10n.tr("以此图为基准统色") + " · " + s.aiBatchScopeTitle(count: matchTargets.count)) {
                                s.startBatchAIMatch(referenceURL: cur.url, referenceCopyID: cur.virtualCopyID, targets: matchTargets)
                            }
                            .disabled(matchTargets.isEmpty || s.autoRunning || s.jobRunning || s.cropSession != nil)
                        }

                        Divider()
                        Section("\(L10n.tr("按我的风格批量初修")) (\(allTargets.count) \(L10n.tr("张")))") {
                            ForEach(s.styleProfiles) { prof in
                                Button("\(prof.name)（\(prof.sampleCount)）") {
                                    s.startBatchApplyStyleProfile(prof, targets: allTargets)
                                }
                                .disabled(allTargets.isEmpty || s.autoRunning || s.jobRunning || s.cropSession != nil)
                            }
                            Button(L10n.tr("新建个人风格档案…")) {
                                s.enterEditView()
                                s.nativeAITab = .styleProfile
                                s.showNativeAI = true
                            }
                        }
                    } label: {
                        Label(L10n.tr("AI 批量修图"), systemImage: "sparkles")
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .workspaceGlassMenuChrome(compact: true)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .controlSize(.small)
                    .disabled(s.items.isEmpty || s.jobRunning || s.cropSession != nil)

                    Menu {
                        Button(s.cardImportMenuTitle) { s.requestCardImport() }
                            .disabled(!s.canUseCardImport)
                        Divider()
                        Button(L10n.tr("批量重命名…")) { s.showBatchRename = true }
                            .disabled(s.isSourceProtected || s.visiblePhotos.isEmpty || s.jobRunning)
                        Button(L10n.tr("整理移动或复制…")) { s.showOrganizeFiles = true }
                            .disabled(s.visiblePhotos.isEmpty)
                        if s.lastBatchRenameReceipt != nil {
                            Button(L10n.tr("撤销上次批量重命名")) { _ = s.undoLastBatchRename() }
                                .disabled(s.isSourceProtected || s.jobRunning)
                        }
                        Divider()
                        Button(s.syncHelpText) { s.showSync = true }
                            .disabled(!s.canOfferSync)
                        Button(L10n.tr("批量导出…")) { s.showBatch = true }
                            .disabled(s.visiblePhotos.isEmpty)
                        Divider()
                        let selectedOrCur = s.targetBatchPhotoIDs()
                        Button(L10n.tr("将所选移入废纸篓…"), role: .destructive) {
                            confirmTrashIDs = selectedOrCur
                            showTrashConfirm = !s.fileOperationSummary(for: selectedOrCur).isEmpty
                        }
                        .disabled(s.isSourceProtected || s.fileOperationSummary(for: selectedOrCur).isEmpty || s.syncRunning || s.jobRunning)
                        let rejectedIDs = s.visibleRejectedIDs
                        Button(L10n.tr("将已淘汰移入废纸篓…"), role: .destructive) {
                            confirmTrashIDs = rejectedIDs
                            showTrashConfirm = !s.fileOperationSummary(for: rejectedIDs).isEmpty
                        }
                        .disabled(s.isSourceProtected || s.fileOperationSummary(for: rejectedIDs).isEmpty || s.syncRunning || s.jobRunning)
                    } label: {
                        Label(L10n.tr("批处理与文件"), systemImage: "tray.full")
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .workspaceGlassMenuChrome(compact: true)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .controlSize(.small)

                    Spacer(minLength: 4)
                    Text("\(s.visiblePhotoIndices.count) \(L10n.tr("张"))")
                        .font(.monospacedDigit(.system(size: 10.5))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .environment(\.workspaceInsideGlassSurface, true)
        .workspaceGlassSurface(cornerRadius: 12)
        .padding(.horizontal, 8)
        .padding(.top, 6)
    }

    private var breadcrumbBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if let folder = s.folder {
                    let crumbs = folderBreadcrumbs(folder)
                    ForEach(Array(crumbs.enumerated()), id: \.element.path) { idx, crumb in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary.opacity(0.6))
                        }
                        Button {
                            if crumb.standardizedFileURL.path != folder.standardizedFileURL.path,
                               s.confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) {
                                s.openFolder(crumb)
                            }
                        } label: {
                            Text(crumb.lastPathComponent.isEmpty ? "/" : crumb.lastPathComponent)
                                .font(.system(size: 11.5, weight: idx == crumbs.count - 1 ? .semibold : .regular))
                                .foregroundStyle(idx == crumbs.count - 1 ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                .lineLimit(1)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                } else {
                    Text(L10n.tr("尚未打开文件夹"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
        }
    }

    private var emptyFolderState: some View {
        VStack(spacing: 12) {
            Image(systemName: s.folderFailure != nil ? "exclamationmark.triangle" : "photo.on.rectangle.angled")
                .font(.system(size: 36))
                .foregroundStyle(s.folderFailure != nil ? WorkspaceTokens.error : .secondary.opacity(0.65))
            Text(L10n.tr(s.folderFailure != nil ? "无法读取此文件夹" : (s.folder == nil ? "打开文件夹开始选片" : "文件夹里没有支持的图像")))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(WorkspaceTokens.primaryText)
            if let failure = s.folderFailure {
                Text(failure)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
            HStack(spacing: 10) {
                if s.folderFailure != nil, let folder = s.folder {
                    Button(L10n.tr("重试")) { s.openFolder(folder) }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                }
                Button(L10n.tr("打开文件夹…")) {
                    let panel = WorkspaceWindowModel.makeFolderPanel(directory: s.folder)
                    if panel.runModal() == .OK, let url = panel.url,
                       s.confirmLeaveCurrentPhotoInUI(on: NSApp.keyWindow ?? NSApp.mainWindow) {
                        s.openFolder(url)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: s.folderFailure == nil))

                if s.folderFailure == nil {
                    Button(L10n.tr("载入内置练习样张")) {
                        s.loadDemoPhotos(startTutorial: false)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func selectStageMode(_ stage: BridgeStageMode) {
        session.bridgeStageMode = stage
        switch stage {
        case .grid:
            s.canvasDisplayMode = .grid
        case .compare:
            s.compareSubMode = .sideBySide
            s.canvasDisplayMode = .compare
        case .survey:
            s.compareSubMode = .survey
            s.canvasDisplayMode = .compare
        case .filmstripReview:
            s.canvasDisplayMode = .single
        }
    }

    private func folderBreadcrumbs(_ url: URL) -> [URL] {
        var list: [URL] = []
        var cur = url.standardizedFileURL
        for _ in 0..<4 {
            list.insert(cur, at: 0)
            let parent = cur.deletingLastPathComponent().standardizedFileURL
            if parent.path == cur.path || parent.path == "/" { break }
            cur = parent
        }
        return list
    }
}

// MARK: - Bridge 审片大预览 + 底部横向胶片条

struct BridgeFilmstripReviewView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState
    @Environment(\.workspaceAccessibility) private var accessOptions

    @State private var zoomed = false
    @State private var panOffset: CGSize = .zero
    @State private var panStart: CGSize = .zero
    /// 胶片条当前悬停的片（悬停抬起反馈）。
    @State private var hoveredFilmstripItem: UUID?

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    StudioStyle.canvas
                    ZStack {
                        if let item = s.current {
                            let previewCG = bridgeBestPreviewCG(for: item, state: s)
                            if let cg = previewCG {
                                Image(decorative: cg, scale: 1)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .scaleEffect(zoomed ? 2.2 : 1.0)
                                    .offset(zoomed ? panOffset : .zero)
                            } else if s.previewing || s.folderLoading || s.isSourceLoading {
                                ProgressView()
                            } else {
                                Image(systemName: "photo")
                                    .font(.system(size: 28))
                                    .foregroundStyle(.secondary.opacity(0.6))
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 3)
                            .onChanged { v in
                                guard zoomed, s.current != nil else { return }
                                let maxX = max(0, geo.size.width * 1.2 * 0.55)
                                let maxY = max(0, geo.size.height * 1.2 * 0.55)
                                panOffset = CGSize(
                                    width: min(max(panStart.width + v.translation.width, -maxX), maxX),
                                    height: min(max(panStart.height + v.translation.height, -maxY), maxY)
                                )
                            }
                            .onEnded { _ in
                                if zoomed { panStart = panOffset }
                            }
                    )
                    .onTapGesture(count: 2) {
                        guard s.current != nil else { return }
                        s.ensureCurrentSourceLoaded()
                        session.mode = .edit
                        s.canvasDisplayMode = .single
                    }
                    .onTapGesture(count: 1) {
                        guard s.current != nil else { return }
                        zoomed.toggle()
                        if zoomed {
                            s.ensureCurrentSourceLoaded()
                        } else {
                            panOffset = .zero
                            panStart = .zero
                        }
                    }
                    .task(id: s.current?.id) {
                        if let cur = s.current, bridgeBestPreviewCG(for: cur, state: s) == nil, s.source == nil {
                            s.ensureCurrentSourceLoaded()
                        }
                    }

                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            if s.current != nil {
                                BridgeTagControls()
                                Divider().frame(height: 14)
                                Button {
                                    zoomed.toggle()
                                    if zoomed {
                                        s.ensureCurrentSourceLoadedIfDeferred()
                                    } else {
                                        panOffset = .zero; panStart = .zero
                                    }
                                } label: {
                                    Text(zoomed ? L10n.tr("适合 ×2.2") : L10n.tr("适合"))
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .workspaceGlassCapsule()
                        .padding(.bottom, 10)
                    }
                }
            }
            .onChange(of: s.current?.id) { _, _ in
                zoomed = false
                panOffset = .zero
                panStart = .zero
            }

            WorkspaceHairlineDivider()

            ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(s.visiblePhotoIndices, id: \.self) { idx in
                        if s.items.indices.contains(idx) {
                            let item = s.items[idx]
                            let isCur = idx == s.currentIndex
                            let isMulti = s.selectedPhotos.contains(item.id)
                            let isHovered = hoveredFilmstripItem == item.id
                            VStack(spacing: 3) {
                                ZStack(alignment: .topTrailing) {
                                    if let thumb = item.thumb {
                                        Image(decorative: thumb, scale: 1)
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        // 骨架占位：定向扫光（Apple 的 shimmer），
                                        // 而不是整块一起明暗 —— 均匀呼吸会让人
                                        // 以为这张已经加载好了。
                                        //
                                        // 用 phaseAnimator 而不是 .animation(_:value:)：
                                        // 后者只在 value 变化时播放一次，
                                        // 而这里需要一个无限往复的位移。
                                        RoundedRectangle(cornerRadius: 5)
                                            .fill(Color.primary.opacity(0.06))
                                            .overlay {
                                                LinearGradient(
                                                    colors: [
                                                        .clear,
                                                        Color.white.opacity(0.16),
                                                        .clear
                                                    ],
                                                    startPoint: .leading,
                                                    endPoint: .trailing
                                                )
                                                .phaseAnimator([false, true], trigger: item.id) { band, phase in
                                                    band.offset(x: phase ? 70 : -70)
                                                } animation: { phase in
                                                    WorkspaceMotion.skeletonSweepAnimation(options: accessOptions) ?? .linear
                                                }
                                            }
                                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    }
                                    HStack(spacing: 2) {
                                        if item.colorLabel != .none {
                                            Circle()
                                                .fill(colorLabelSwiftUI(item.colorLabel))
                                                .frame(width: 7, height: 7)
                                                .overlay(Circle().stroke(.white, lineWidth: 0.6))
                                        }
                                        if item.picked {
                                            Image(systemName: "flag.fill")
                                                .font(.system(size: 8))
                                                .foregroundStyle(WorkspaceTokens.success)
                                                .padding(2)
                                                .background(.black.opacity(0.55), in: Circle())
                                                .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: item.picked)
                                        } else if item.rejected {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.system(size: 8.5))
                                                .foregroundStyle(WorkspaceTokens.error)
                                                .padding(1.5)
                                                .background(.black.opacity(0.55), in: Circle())
                                        }
                                    }
                                    .padding(3)
                                }
                                .frame(width: 82, height: 56)
                                .clipped()
                                .cornerRadius(5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(isCur ? WorkspaceTokens.accent : (isMulti ? WorkspaceTokens.accent.opacity(0.6) : Color.clear), lineWidth: isCur ? 2 : 1)
                                )
                                .opacity(item.rejected ? 0.42 : 1)
                                // 当前片轻微放大：Apple Photos 的选中态是「长出来」而不是「变色」。
                                .scaleEffect(isCur ? WorkspaceMotion.Scale.hoverListItem : 1.0)
                                .workspaceMotion(
                                    accessOptions.reduceMotion ? nil : WorkspaceMotion.Spring.thumb,
                                    value: isCur
                                )
                                // 悬停：抬起 + 提亮，让鼠标扫过胶片条时能定位到具体是哪一张。
                                .shadow(
                                    color: .black.opacity(isHovered && !isCur ? 0.3 : 0),
                                    radius: isHovered && !isCur ? 7 : 0,
                                    y: isHovered && !isCur ? 3 : 0
                                )
                                .workspaceMotion(
                                    accessOptions.reduceMotion ? nil : WorkspaceMotion.Spring.hoverShadow,
                                    value: isHovered
                                )

                                Text(item.displayName)
                                    .font(.system(size: 10, weight: isCur ? .semibold : .regular))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(width: 82)
                            }
                            .id(idx)
                            .contentShape(Rectangle())
                            .onHover { hovering in
                                hoveredFilmstripItem = hovering ? item.id : (hoveredFilmstripItem == item.id ? nil : hoveredFilmstripItem)
                            }
                            .onTapGesture(count: 2) {
                                s.select(idx)
                                session.mode = .edit
                                s.canvasDisplayMode = .single
                            }
                            .onTapGesture(count: 1) {
                                let flags = NSEvent.modifierFlags
                                if flags.contains(.command) {
                                    if s.selectedPhotos.contains(item.id) { s.selectedPhotos.remove(item.id) }
                                    else { s.selectedPhotos.insert(item.id) }
                                } else {
                                    s.select(idx)
                                }
                            }
                            .onDrag {
                                s.makePhotoDragProvider(anchorID: item.id)
                            }
                            .contextMenu {
                                BridgePhotoMenuActions(s: s, index: idx, item: item) {
                                    session.mode = .edit
                                    s.canvasDisplayMode = .single
                                }
                            }
                            .onAppear {
                                if session.mode == .browse {
                                    s.requestThumbnails([item.id])
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }
            .onChange(of: s.currentIndex) { _, next in
                withAnimation(WorkspaceMotion.scroll(options: accessOptions)) {
                    proxy.scrollTo(next, anchor: .center)
                }
            }
            }
            .frame(height: 92)
            .environment(\.workspaceInsideGlassSurface, true)
            .workspaceGlassSurface(cornerRadius: 12)
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Bridge 右侧检视器（放大镜 + 直方图 + EXIF + 单/批元数据与操作）

struct BridgeReviewInspector: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState
    @Environment(\.workspaceAccessibility) private var accessOptions

    @State private var loupeEnabled = false
    @State private var loupeAnchor = UnitPoint.center
    @State private var compareInPreview = false
    @State private var extraExif: [String: String] = [:]
    @State private var newKeyword = ""
    @State private var showTrashConfirm = false

    private var activeTargets: [PhotoItem] { s.activeTargetPhotos }
    private var primaryTarget: PhotoItem? { activeTargets.first }
    private var batchIDs: [UUID] { activeTargets.map(\.id) }
    private var isMultiBatch: Bool { activeTargets.count > 1 }
    private var tagSummary: TargetTagSummary { TargetTagSummary.summarize(activeTargets) }
    private var trashSummary: FileOperationTargetSummary { s.fileOperationSummary(for: batchIDs) }

    private var secondaryCompareItem: PhotoItem? {
        guard isMultiBatch, let firstID = primaryTarget?.id else { return nil }
        return activeTargets.first(where: { $0.id != firstID })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerRow
                previewBox
                if primaryTarget != nil {
                    HistogramView(bins: s.hist)
                        .frame(height: 44)
                }
                if !isMultiBatch, let target = primaryTarget, let fb = s.clientFeedback(for: target.id) {
                    ClientFeedbackInlineCard(item: fb, compact: false) {
                        s.showClientFeedbackWindow()
                    }
                }
                metadataSection
                taggingSection
                actionsSection
            }
            .padding(12)
        }
        .task(id: "\(session.mode.rawValue)-\(primaryTarget?.id.uuidString ?? "none")") {
            guard session.mode == .browse, let url = primaryTarget?.url else {
                extraExif = [:]
                return
            }
            let parsed = await Task.detached(priority: .utility) {
                WorkspacePhotoMetadata.read(url)
            }.value
            if !Task.isCancelled {
                extraExif = parsed
            }
        }
        .alert(L10n.tr(trashSummary.confirmationTitle), isPresented: $showTrashConfirm) {
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr(trashSummary.confirmButtonTitle), role: .destructive) {
                let captured = s.fileOperationSummary(for: batchIDs)
                if captured.hasVirtualCopiesOnly {
                    _ = s.deleteVirtualCopies(ids: captured.standaloneVirtualCopyIDs)
                } else {
                    if !captured.originalItems.isEmpty {
                        _ = s.trashPhotos(ids: captured.originalItems.map(\.id))
                    }
                    if !captured.standaloneVirtualCopyIDs.isEmpty {
                        _ = s.deleteVirtualCopies(ids: captured.standaloneVirtualCopyIDs)
                    }
                }
            }
        } message: {
            Text(L10n.tr(trashSummary.confirmationMessage))
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            let titleText: String = {
                if isMultiBatch {
                    return "\(L10n.tr("已选")) \(activeTargets.count) \(L10n.tr("张"))"
                }
                if let target = primaryTarget {
                    return !s.visibleSelectedPhotos.isEmpty ? "\(L10n.tr("已选")) 1 \(L10n.tr("张")) · \(target.displayName)" : target.displayName
                }
                if s.hasActivePhotoFilter && !s.items.isEmpty {
                    let count = s.visiblePhotoIndices.count
                    return count > 0 ? String(format: L10n.tr("找到 %d 张，点选查看"), count) : L10n.tr("当前筛选无匹配照片")
                }
                return L10n.tr("未选择照片")
            }()
            Text(titleText)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let cur = primaryTarget, cur.cameraProtected, !isMultiBatch {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .help(L10n.tr("机内保护锁定"))
            }
            if let badge = primaryTarget?.fileFormat, !badge.isEmpty, !isMultiBatch {
                Text(badge)
                    .font(.system(size: 9.5, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.08), in: Capsule())
            }
        }
    }

    private var previewBox: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                GeometryReader { geo in
                    Group {
                        if compareInPreview, let alt = secondaryCompareItem {
                            HStack(spacing: 2) {
                                previewTile(for: primaryTarget, size: CGSize(width: max(1, (geo.size.width - 2) / 2), height: geo.size.height))
                                previewTile(for: alt, size: CGSize(width: max(1, (geo.size.width - 2) / 2), height: geo.size.height))
                            }
                        } else if let cur = primaryTarget {
                            let cg = bridgeBestPreviewCG(for: cur, state: s)
                            if let cg {
                                Image(decorative: cg, scale: 1)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .scaleEffect(loupeEnabled ? 2.6 : 1.0, anchor: loupeAnchor)
                                    .frame(width: geo.size.width, height: geo.size.height)
                                    .clipped()
                                    .contentShape(Rectangle())
                                    .gesture(
                                        DragGesture(minimumDistance: 0)
                                            .onChanged { v in
                                                guard geo.size.width > 1, geo.size.height > 1 else { return }
                                                let nx = min(max(v.location.x / geo.size.width, 0), 1)
                                                let ny = min(max(v.location.y / geo.size.height, 0), 1)
                                                loupeAnchor = UnitPoint(x: nx, y: ny)
                                                if !loupeEnabled { loupeEnabled = true }
                                            }
                                    )
                            } else {
                                Color.primary.opacity(0.06)
                            }
                        } else if s.hasActivePhotoFilter && !s.items.isEmpty {
                            VStack(spacing: 8) {
                                Image(systemName: "line.3.horizontal.decrease.circle")
                                    .font(.system(size: 20))
                                    .foregroundStyle(.secondary)
                                if let first = s.visiblePhotoIndices.first {
                                    Button(L10n.tr("定位第一张")) { _ = s.select(first) }
                                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                                }
                                Text(L10n.tr(s.visiblePhotoIndices.isEmpty ? "当前筛选无匹配照片" : "当前照片已被筛选隐藏"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                    .multilineTextAlignment(.center)
                                Button(L10n.tr("清除全部筛选")) {
                                    s.clearAllPhotoFilters()
                                }
                                .controlSize(.mini)
                                .buttonStyle(WorkspaceButtonStyle())
                            }
                            .padding(12)
                        } else {
                            VStack(spacing: 6) {
                                Image(systemName: "photo")
                                    .foregroundStyle(.secondary)
                                Text(L10n.tr("未选择照片"))
                                    .font(.system(size: 11))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
                .frame(height: 176)
                .background(StudioStyle.canvas)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(WorkspaceTokens.hairline, lineWidth: 0.75)
                )

                if primaryTarget != nil {
                HStack(spacing: 4) {
                    if secondaryCompareItem != nil {
                        Button {
                            compareInPreview.toggle()
                            if compareInPreview, session.mode == .browse {
                                if let cur = primaryTarget { s.ensureMultiViewFrame(for: cur) }
                                if let alt = secondaryCompareItem { s.ensureMultiViewFrame(for: alt) }
                            }
                        } label: {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 10))
                                .padding(5)
                                .workspaceGlassChip(selected: compareInPreview, capsule: false, compact: true, cornerRadius: 6)
                                .foregroundStyle(WorkspaceTokens.primaryText)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .help(L10n.tr("对比多选的两张照片"))
                    }

                    Button {
                        if let cur = primaryTarget, let cg = bridgeBestPreviewCG(for: cur, state: s) {
                            if let info = s.eyeFocusForPhoto(cur.id), let box = info.eyeBoxes.first, box.count >= 4 {
                                let cx = min(max(box[0] + box[2] * 0.5, 0.05), 0.95)
                                let cy = min(max(1.0 - (box[1] + box[3] * 0.5), 0.05), 0.95)
                                loupeAnchor = UnitPoint(x: cx, y: cy)
                                loupeEnabled = true
                            } else {
                                Task {
                                    await s.ensureOnDemandEyeFocus(for: cur.id, cgImage: cg)
                                    if let info = s.eyeFocusForPhoto(cur.id), let box = info.eyeBoxes.first, box.count >= 4 {
                                        let cx = min(max(box[0] + box[2] * 0.5, 0.05), 0.95)
                                        let cy = min(max(1.0 - (box[1] + box[3] * 0.5), 0.05), 0.95)
                                        loupeAnchor = UnitPoint(x: cx, y: cy)
                                        loupeEnabled = true
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "eye")
                            .font(.system(size: 10))
                            .padding(5)
                            .workspaceGlassChip(selected: false, capsule: false, compact: true, cornerRadius: 6)
                            .foregroundStyle(WorkspaceTokens.primaryText)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .help(L10n.tr("自动锁定人眼细节查看合焦与闭眼"))

                    Button {
                        loupeEnabled.toggle()
                        if !loupeEnabled { loupeAnchor = .center }
                    } label: {
                        Image(systemName: loupeEnabled ? "minus.magnifyingglass" : "plus.magnifyingglass")
                            .font(.system(size: 10))
                            .padding(5)
                            .workspaceGlassChip(selected: loupeEnabled, capsule: false, compact: true, cornerRadius: 6)
                            .foregroundStyle(WorkspaceTokens.primaryText)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .help(L10n.tr("点击或拖拽图像查看局部细节放大"))
                }
                .padding(6)
                }
            }

            if loupeEnabled && !compareInPreview {
                Text(L10n.tr("拖拽画面平移放大镜位置，再点放大镜退出"))
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
        }
    }

    @ViewBuilder
    private func previewTile(for item: PhotoItem?, size: CGSize) -> some View {
        let cg: CGImage? = item.flatMap { it in
            if s.previewFrame?.key.photoID == it.id { return s.previewFrame?.image }
            return s.multiViewFrames[it.id]?.image ?? s.cachedFastCullPreview(for: it.url) ?? it.thumb
        }
        if let cg {
            Image(decorative: cg, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size.width, height: size.height)
                .clipped()
        } else if let item, !s.multiViewFailedIDs.contains(item.id) {
            ProgressView()
                .frame(width: size.width, height: size.height)
                .task(id: "\(item.id.uuidString)-\(s.multiViewFrames[item.id] == nil ? 0 : 1)") {
                    if item.id == s.current?.id {
                        if s.source == nil { s.ensureCurrentSourceLoaded() }
                    } else if s.multiViewFrames[item.id] == nil {
                        s.ensureMultiViewFrame(for: item)
                    }
                }
        } else {
            Image(systemName: "photo")
                .foregroundStyle(.secondary.opacity(0.6))
                .frame(width: size.width, height: size.height)
        }
    }

    private var metadataSection: some View {
        let item = primaryTarget
        let dimsText: String = {
            if let px = item?.pixelSize, px.width > 0, px.height > 0 {
                return "\(Int(px.width)) × \(Int(px.height))"
            }
            return "—"
        }()
        return WorkspaceFormSection(title: "拍摄参数与文件") {
            VStack(spacing: 5) {
                metaRow("相机", value: item?.cameraModel.isEmpty == false ? (item?.cameraModel ?? "—") : (extraExif["相机"] ?? "—"))
                let serialText = (item?.cameraSerial.isEmpty == false ? item?.cameraSerial : nil) ?? extraExif["序列号"]
                if let serialText, !serialText.isEmpty {
                    metaRow("序列号", value: serialText)
                }
                metaRow("镜头", value: item?.lensModel.isEmpty == false ? (item?.lensModel ?? "—") : (extraExif["镜头"] ?? "—"))
                HStack(spacing: 8) {
                    metaChip("焦距", value: item?.focalLength.map { "\(Int($0.rounded())) mm" } ?? "—")
                    metaChip("光圈", value: item?.aperture.map { String(format: "ƒ/%.1f", $0) } ?? extraExif["光圈"] ?? "—")
                    metaChip("ISO", value: item?.iso.map { "\($0)" } ?? extraExif["ISO"] ?? "—")
                }
                metaRow("快门", value: extraExif["快门"] ?? "—")
                metaRow("尺寸", value: dimsText)
                metaRow("大小", value: BridgeFolderStore.formatFileSize(item?.fileSize ?? 0))
                metaRow("拍摄日期", value: extraExif["拍摄时间"] ?? item?.captureDayString ?? "—")
            }
        }
    }

    private func metaRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(L10n.tr(title))
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.primaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }

    private func metaChip(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(L10n.tr(title))
                .font(.system(size: 9))
                .foregroundStyle(WorkspaceTokens.secondaryText)
            Text(value)
                .font(.monospacedDigit(.system(size: 10.5, weight: .medium))())
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
    }

    private var taggingSection: some View {
        let summary = tagSummary
        let sectionTitle = isMultiBatch ? "批量标记" : "标记与关键词"
        return WorkspaceFormSection(title: sectionTitle) {
            if isMultiBatch {
                HStack(spacing: 6) {
                    Text("\(L10n.tr("将同步应用到所选")) \(activeTargets.count) \(L10n.tr("张照片"))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.accent)
                    if summary.hasMixedRatings || summary.somePicked || summary.someRejected || summary.hasMixedColorLabels {
                        Text(L10n.tr("（含混合状态）"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { star in
                    let active = summary.includesStar(star)
                    let mixedPossible = summary.hasPartialStar(star)
                    Button {
                        s.applyRatingToActiveTargets(star)
                    } label: {
                        Image(systemName: active ? "star.fill" : (mixedPossible ? "star.leadinghalf.filled" : "star"))
                            .font(.system(size: 13))
                            .foregroundStyle((active || mixedPossible) ? WorkspaceTokens.accent : .secondary.opacity(0.55))
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .accessibilityLabel(L10n.starAccessibilityLabel(star: star, selected: active, mixed: mixedPossible))
                    .accessibilityValue(active ? L10n.tr("已选中") : L10n.tr("未选中"))
                    .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: active)
                }
                Spacer()
                Button {
                    s.togglePickForActiveTargets()
                } label: {
                    Image(systemName: summary.allPicked ? "flag.fill" : (summary.somePicked ? "flag.badge.ellipsis" : "flag"))
                        .font(.system(size: 12))
                        .foregroundStyle((summary.allPicked || summary.somePicked) ? .green : .secondary)
                        .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: summary.allPicked)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: summary.allPicked || summary.somePicked))
                .accessibilityLabel(L10n.tr(summary.allPicked ? "取消精选" : "标为精选") + " · " + s.activeTargetTitle)
                .accessibilityValue(L10n.tr(summary.somePicked ? "部分选中" : (summary.allPicked ? "已选中" : "未选中")))
                .help(L10n.tr(summary.somePicked ? "部分已精选，点击将全部标精选" : (summary.allPicked ? "取消精选" : "标为精选")))
                .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: summary.allPicked)

                Button {
                    s.toggleRejectForActiveTargets()
                } label: {
                    Image(systemName: summary.allRejected ? "xmark.circle.fill" : (summary.someRejected ? "minus.circle" : "xmark.circle"))
                        .font(.system(size: 12))
                        .foregroundStyle((summary.allRejected || summary.someRejected) ? .red : .secondary)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: summary.allRejected || summary.someRejected))
                .accessibilityLabel(L10n.tr(summary.allRejected ? "取消淘汰" : "标为淘汰") + " · " + s.activeTargetTitle)
                .accessibilityValue(L10n.tr(summary.someRejected ? "部分选中" : (summary.allRejected ? "已选中" : "未选中")))
                .help(L10n.tr(summary.someRejected ? "部分已淘汰，点击将全部标淘汰" : (summary.allRejected ? "取消淘汰" : "标为淘汰")))
            }
            .disabled(!s.canMutateActiveTargets)

            HStack(spacing: 8) {
                ForEach(ColorLabel.allCases, id: \.self) { lbl in
                    let active = summary.uniformColorLabel == lbl
                    let mixedHit = summary.hasMixedColorLabels && activeTargets.contains(where: { $0.colorLabel == lbl })
                    Button {
                        s.applyColorLabelToActiveTargets(lbl)
                    } label: {
                        if lbl == .none {
                            Image(systemName: "slash.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(active ? Color.primary : .secondary)
                        } else {
                            Circle()
                                .fill(bridgeSwiftUIColor(lbl))
                                .frame(width: 12, height: 12)
                                .overlay(Circle().stroke(active ? Color.primary : (mixedHit ? Color.primary.opacity(0.45) : Color.clear), lineWidth: 1.5))
                        }
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .help(L10n.tr(lbl.label))
                }
                Spacer()
            }
            .disabled(!s.canMutateActiveTargets)

            Text(L10n.tr("关键词由原片和全部虚拟副本共享，移除时也会同步。"))
                .font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                TextField(L10n.tr("添加关键词…"), text: $newKeyword)
                    .textFieldStyle(WorkspaceTextFieldStyle())
                    .font(.system(size: 11))
                    .onSubmit(addKeyword)
                    .disabled(!s.canMutateActiveTargets)
                    .onChange(of: s.failedKeyword) { _, failed in
                        if newKeyword.isEmpty, let failed { newKeyword = failed }
                    }
                Button(L10n.tr("添加"), action: addKeyword)
                    .controlSize(.small)
                    .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !s.canMutateActiveTargets)
            }

            let allKeywords = summary.commonKeywords + summary.partialKeywords
            if !allKeywords.isEmpty {
                let partialSet = Set(summary.partialKeywords)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(allKeywords, id: \.self) { tag in
                            HStack(spacing: 3) {
                                Text(partialSet.contains(tag) ? "\(tag) (\(L10n.tr("部分")))" : tag)
                                    .font(.system(size: 10.5))
                                Button {
                                    s.batchRemoveKeyword(tag, ids: batchIDs)
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                                .disabled(!s.canMutateActiveTargets)
                                .accessibilityLabel(L10n.tr("从原片及所有副本移除关键词") + " " + tag)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(partialSet.contains(tag) ? 0.05 : 0.08), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 6) {
            Button {
                s.editSelection(in: session)
            } label: {
                Label(L10n.tr("精修所选照片"), systemImage: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(WorkspaceButtonStyle(prominent: true))
            .disabled(primaryTarget == nil)

            HStack(spacing: 6) {
                Button {
                    s.showBatchRename = true
                } label: {
                    Label(L10n.tr("重命名"), systemImage: "pencil")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.isSourceProtected || s.visiblePhotos.isEmpty || s.jobRunning)

                Button {
                    s.showOrganizeFiles = true
                } label: {
                    Label(L10n.tr("整理"), systemImage: "folder.badge.gearshape")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.visiblePhotos.isEmpty)

                Button(role: .destructive) {
                    showTrashConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .frame(width: 28)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.isSourceProtected || trashSummary.isEmpty || s.syncRunning || s.jobRunning)
                .help(L10n.tr(trashSummary.confirmButtonTitle))
            }
        }
    }

    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !batchIDs.isEmpty else { return }
        if s.batchAddKeyword(trimmed, ids: batchIDs) { newKeyword = "" }
    }
}

// MARK: - 空格快速审片全窗灯箱

struct BridgeQuickReviewOverlay: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState

    @State private var panOffset: CGSize = .zero
    @State private var panStart: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.opacity(0.96).ignoresSafeArea()

            if let cur = s.current {
                GeometryReader { geo in
                    ZStack {
                        if let cg = bridgeBestPreviewCG(for: cur, state: s) {
                            Image(decorative: cg, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .scaleEffect(session.quickReviewZoomed ? 2.4 : 1.0)
                                .offset(session.quickReviewZoomed ? panOffset : .zero)
                        } else if s.previewing || s.folderLoading || s.isSourceLoading {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 30))
                                .foregroundStyle(.white.opacity(0.45))
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                    .contentShape(Rectangle())
                    .highPriorityGesture(
                        DragGesture(minimumDistance: 3)
                            .onChanged { v in
                                guard session.quickReviewZoomed else { return }
                                let maxX = max(0, geo.size.width * 1.4 * 0.55)
                                let maxY = max(0, geo.size.height * 1.4 * 0.55)
                                panOffset = CGSize(
                                    width: min(max(panStart.width + v.translation.width, -maxX), maxX),
                                    height: min(max(panStart.height + v.translation.height, -maxY), maxY)
                                )
                            }
                            .onEnded { _ in
                                if session.quickReviewZoomed { panStart = panOffset }
                            }
                    )
                    .onTapGesture(count: 2) {
                        s.ensureCurrentSourceLoaded()
                        session.quickReviewActive = false
                        session.mode = .edit
                        s.canvasDisplayMode = .single
                    }
                    .onTapGesture(count: 1) {
                        session.quickReviewZoomed.toggle()
                        if session.quickReviewZoomed {
                            s.ensureCurrentSourceLoaded()
                        } else {
                            panOffset = .zero
                            panStart = .zero
                        }
                    }
                    .task(id: s.current?.id) {
                        if let cur = s.current, bridgeBestPreviewCG(for: cur, state: s) == nil, s.source == nil {
                            s.ensureCurrentSourceLoaded()
                        }
                    }
                }
                .onChange(of: s.current?.id) { _, _ in
                    panOffset = .zero
                    panStart = .zero
                }
                .onChange(of: session.quickReviewZoomed) { _, zoomed in
                    if !zoomed {
                        panOffset = .zero
                        panStart = .zero
                    }
                }
            }

            VStack {
                HStack(spacing: 12) {
                    if let cur = s.current {
                        Text(cur.displayName)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        if let pos = s.visiblePhotoPosition {
                            Text("\(pos) / \(s.visiblePhotoIndices.count)")
                                .font(.monospacedDigit(.system(size: 12))())
                                .foregroundStyle(.white.opacity(0.72))
                        }
                    }
                    Spacer()
                    Button {
                        s.showEyeLoupe.toggle()
                    } label: {
                        Label(L10n.tr("眼部放大镜"), systemImage: s.showEyeLoupe ? "eye.fill" : "eye")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .workspaceGlassChip(selected: s.showEyeLoupe, capsule: true, compact: true)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .help(L10n.tr("自动锁定人眼细节查看合焦与闭眼"))

                    Button {
                        session.quickReviewActive = false
                    } label: {
                        Label(L10n.tr("退出审片 (Space / Esc)"), systemImage: "xmark.circle.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .workspaceGlassChip(selected: false, capsule: true, compact: true)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                }
                .padding(.top, max(38, session.topInset + 12))
                .padding(.horizontal, 24)
                .environment(\.colorScheme, .dark)

                Spacer()

                HStack {
                    if let prev = s.previousVisiblePhotoIndex {
                        Button { s.select(prev) } label: {
                            Image(systemName: "chevron.left.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .help(L10n.tr("上一张照片 (←)"))
                        .accessibilityLabel(L10n.tr("上一张照片 (←)"))
                    }
                    Spacer()
                    if let next = s.nextVisiblePhotoIndex {
                        Button { s.select(next) } label: {
                            Image(systemName: "chevron.right.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .help(L10n.tr("下一张照片 (→)"))
                        .accessibilityLabel(L10n.tr("下一张照片 (→)"))
                    }
                }
                .padding(.horizontal, 24)

                Spacer()

                if s.current != nil {
                    HStack(spacing: 12) {
                        BridgeTagControls(expanded: true)
                        Divider().frame(height: 16).background(.white.opacity(0.25))

                        Button {
                            session.quickReviewZoomed.toggle()
                            if session.quickReviewZoomed {
                                s.ensureCurrentSourceLoadedIfDeferred()
                            } else {
                                panOffset = .zero; panStart = .zero
                            }
                        } label: {
                            Text(session.quickReviewZoomed ? L10n.tr("放大 (Z)") : L10n.tr("适合 (Z)"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(session.quickReviewZoomed ? WorkspaceTokens.goldFill : .white)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())

                        Button {
                            session.quickReviewActive = false
                            session.mode = .edit
                            s.canvasDisplayMode = .single
                        } label: {
                            Label(L10n.tr("进入编辑 (E)"), systemImage: "slider.horizontal.3")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .workspaceGlassChip(selected: true, capsule: true, compact: true)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .environment(\.colorScheme, .dark)
                    .environment(\.workspaceInsideGlassSurface, true)
                    .workspaceGlassCapsule()
                    .padding(.bottom, 24)
                }
            }

            if s.showEyeLoupe, let cur = s.current, let cg = bridgeBestPreviewCG(for: cur, state: s) {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        AutoEyeLoupeCard(photoID: cur.id, cgImage: cg)
                            .padding(.trailing, 24)
                            .padding(.bottom, 84)
                    }
                }
            }
        }
        .onChange(of: s.current?.id) { _, _ in
            panOffset = .zero
            panStart = .zero
        }
    }
}

// MARK: - 批量重命名 Sheet

enum BridgeRenameScope: String, CaseIterable, Identifiable {
    case selected, filtered, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .selected: return "仅已选照片"
        case .filtered: return "当前筛选结果"
        case .all: return "当前目录全部"
        }
    }
}

struct BatchRenameSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var scope: BridgeRenameScope = .selected
    @State private var config = BatchRenameConfig()
    @StateObject private var previewModel = BatchRenamePreviewModel()

    /// B09：仅已选严格取当前可见勾选，零勾选就是 0，不回退到当前照片。
    /// B10：范围先保留原始条目（含虚拟副本）用于排除计数，再只保留原片给重命名。
    private var scopedRawItems: [PhotoItem] {
        s.batchRenameRawItems(scope)
    }

    private var virtualCopyCount: Int {
        scopedRawItems.filter(\.isVirtualCopy).count
    }

    private var targetItems: [PhotoItem] {
        var seen = Set<String>()
        var result: [PhotoItem] = []
        for it in scopedRawItems where !it.isVirtualCopy {
            let p = it.url.standardizedFileURL.path
            if seen.insert(p).inserted { result.append(it) }
        }
        return result
    }

    private var requestKey: String {
        BatchRenamePreviewModel.requestKey(items: targetItems, config: config)
    }

    private var virtualCopyNotice: String {
        if targetItems.isEmpty && virtualCopyCount > 0 {
            return String(format: L10n.tr("仅选中了 %d 个虚拟副本：重命名只处理原片，当前没有可处理的原片。请改选原片或点「定位对应主片」。"), virtualCopyCount)
        }
        if virtualCopyCount > 0 {
            return String(format: L10n.tr("仅处理原片：可处理 %d 张，已排除 %d 个虚拟副本（不会自动改用主片）。"), targetItems.count, virtualCopyCount)
        }
        return String(format: L10n.tr("仅处理原片：可处理 %d 张。"), targetItems.count)
    }

    @ViewBuilder
    private var selectionScopeNote: some View {
        let hidden = s.hiddenSelectedPhotoCount
        if scope == .selected && hidden > 0 {
            Text(String(format: L10n.tr("另有 %d 张已勾选照片被当前筛选隐藏，未计入「仅已选照片」。"), hidden))
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
        } else if scope == .selected && targetItems.isEmpty && virtualCopyCount == 0 {
            Text(L10n.tr("当前没有勾选任何可见照片；「仅已选照片」处理 0 张，不会回退到当前照片。"))
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
        }
    }

    var body: some View {
        let rows = previewModel.rows
        let conflictCount = rows.filter(\.hasConflict).count
        let changeCount = rows.filter(\.willChange).count
        let unchangedCount = rows.count - changeCount
        let fresh = previewModel.isFresh(requestKey)

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "pencil.and.outline").foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("批量重命名")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("\(targetItems.count) \(L10n.tr("个文件"))")
                    .font(.monospacedDigit(.system(size: 11.5))())
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            WorkspaceFormSection(title: "重命名范围与模板") {
                WorkspaceGlassSegmentedControl(selection: $scope, options: BridgeRenameScope.allCases) { item in
                    Text(L10n.tr(item.title))
                }
                .controlSize(.small)

                // B10：入口先说明只处理原片；混选与纯副本时分别给出可处理数 / 排除数。
                VStack(alignment: .leading, spacing: 4) {
                    Text(virtualCopyNotice)
                        .font(.system(size: 10.5))
                        .foregroundStyle(targetItems.isEmpty && virtualCopyCount > 0 ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                    if targetItems.isEmpty && virtualCopyCount > 0 {
                        Button(L10n.tr("定位对应主片")) {
                            _ = s.selectOriginalMasters(forVirtualCopies: scopedRawItems.filter(\.isVirtualCopy))
                        }
                        .controlSize(.small)
                    }
                    selectionScopeNote
                }

                HStack(spacing: 8) {
                    Text(L10n.tr("文件名模板"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    TextField("{日期}_{原名}_{序号}", text: $config.template)
                        .textFieldStyle(WorkspaceTextFieldStyle())
                        .font(.system(size: 12, design: .monospaced))
                    Menu(L10n.tr("预设")) {
                        Button("{日期}_{原名}_{序号}") { config.template = "{日期}_{原名}_{序号}" }
                        Button("{原名}_{序号}") { config.template = "{原名}_{序号}" }
                        Button("{日期}_{相机}_{序号}") { config.template = "{日期}_{相机}_{序号}" }
                        Button("{自定义}_{日期}_{序号}") { config.template = "{自定义}_{日期}_{序号}" }
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 6) {
                    Text(L10n.tr("插入字段"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    ForEach(["{日期}", "{原名}", "{序号}", "{相机}", "{自定义}"], id: \.self) { token in
                        Button(token) {
                            config.template += (config.template.isEmpty || config.template.hasSuffix("_")) ? token : "_\(token)"
                        }
                        .controlSize(.mini)
                    }
                    Spacer()
                }

                HStack(spacing: 12) {
                    HStack(spacing: 4) {
                        Text(L10n.tr("自定义文字"))
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        TextField(L10n.tr("项目名"), text: $config.customText)
                            .textFieldStyle(WorkspaceTextFieldStyle())
                            .frame(width: 110)
                    }
                    Stepper("\(L10n.tr("起始")) \(config.startNumber)", value: $config.startNumber, in: 0...99999)
                        .font(.system(size: 11))
                    Picker(L10n.tr("位数"), selection: $config.zeroPad) {
                        ForEach(1...5, id: \.self) { p in
                            Text("\(p) \(L10n.tr("位"))").tag(p)
                        }
                    }
                    .frame(width: 115)
                    Picker(L10n.tr("大小写"), selection: $config.caseStyle) {
                        ForEach(BatchRenameCaseStyle.allCases, id: \.self) { cs in
                            Text(L10n.tr(cs.title)).tag(cs)
                        }
                    }
                    .frame(width: 135)
                }

                HStack(spacing: 10) {
                    Picker(L10n.tr("缺少拍摄日期时"), selection: $config.missingDatePolicy) {
                        ForEach(BatchRenameMissingDatePolicy.allCases, id: \.self) { policy in
                            Text(L10n.tr(policy.title)).tag(policy)
                        }
                    }
                    .frame(maxWidth: 280)
                    Text(L10n.tr("未知字段与缺日期会标在对应行，不会把花括号或零日期写进文件名。"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Spacer()
                }
            }

            WorkspaceFormSection(title: "重命名实时预览") {
                if rows.isEmpty {
                    Text(previewModel.isComputing ? L10n.tr("正在计算预览…") : L10n.tr("没有可重命名的源图像文件"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(row.originalName)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Image(systemName: "arrow.right")
                                            .font(.system(size: 9))
                                            .foregroundStyle(.secondary)
                                        Text(row.newName)
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                            .foregroundStyle(row.hasConflict ? WorkspaceTokens.error : WorkspaceTokens.primaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if row.isUnchanged && !row.hasConflict {
                                            Text(L10n.tr("无变化"))
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                        }
                                        if let conflict = row.conflictReason {
                                            Text(L10n.tr(conflict))
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(WorkspaceTokens.error)
                                                .lineLimit(3)
                                                .fixedSize(horizontal: false, vertical: true)
                                                .frame(maxWidth: 250, alignment: .trailing)
                                            if let conflictURL = row.conflictURL {
                                                Button(L10n.tr("在访达中显示")) {
                                                    NSWorkspace.shared.activateFileViewerSelecting([conflictURL])
                                                }
                                                .buttonStyle(.link)
                                                .font(.system(size: 10))
                                            }
                                        }
                                    }
                                    if let note = row.note {
                                        Text(note)
                                            .font(.system(size: 10))
                                            .foregroundStyle(WorkspaceTokens.accent)
                                    }
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(row.hasConflict ? WorkspaceTokens.error.opacity(0.10) : Color.primary.opacity(0.03))
                                )
                            }
                        }
                    }
                    .frame(height: 170)
                    .opacity(fresh ? 1 : 0.55)
                }
            }

            if !fresh && !rows.isEmpty {
                Text(L10n.tr("正在更新预览…"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            } else if fresh && conflictCount > 0 {
                Text("\(L10n.tr("存在")) \(conflictCount) \(L10n.tr("处命名冲突，请先调整模板或起始序号"))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.error)
            } else if fresh && rows.count > 0 && changeCount == 0 {
                Text(L10n.tr("没有会更名的文件：所有目标名都与原名相同。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.error)
            } else if fresh && unchangedCount > 0 {
                Text(String(format: L10n.tr("将重命名 %d 张，跳过 %d 张无变化的文件。"), changeCount, unchangedCount))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            HStack {
                if s.lastBatchRenameReceipt != nil {
                    Button(L10n.tr("撤销上次重命名")) {
                        if s.undoLastBatchRename() { dismiss() }
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                }
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle())
                Button(L10n.tr("执行重命名")) {
                    if s.applyBatchRename(rows: rows) { dismiss() }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .keyboardShortcut(.defaultAction)
                .disabled(rows.isEmpty || !fresh || previewModel.isComputing || conflictCount > 0
                    || changeCount == 0 || s.syncRunning || s.jobRunning || s.cropSession != nil)
            }
        }
        .padding(20)
        .frame(width: 650)
        .onAppear {
            if s.visibleSelectedPhotos.isEmpty {
                scope = .filtered
            }
            previewModel.submit(items: targetItems, config: config)
        }
        .onChange(of: requestKey) { _, _ in
            previewModel.submit(items: targetItems, config: config)
        }
        .onDisappear {
            previewModel.cancel()
        }
    }
}

// MARK: - 整理移动 / 复制 Sheet

enum BridgeOrganizeScope: String, CaseIterable, Identifiable {
    case selected, picked, filtered, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .selected: return "已选照片"
        case .picked: return "已标精选"
        case .filtered: return "当前筛选结果"
        case .all: return "当前目录全部"
        }
    }
}

@MainActor
extension AppState {
    /// B09/B10：重命名范围的原始条目（含虚拟副本，供排除计数）。调用方再过滤仅原片。
    /// `.selected` 严格取 `visibleSelectedPhotos`（零勾选 = 0，不回退到当前照片）。
    func batchRenameRawItems(_ scope: BridgeRenameScope) -> [PhotoItem] {
        switch scope {
        case .selected: return visibleSelectedPhotos
        case .filtered: return visiblePhotos
        case .all: return allPhotosInCurrentSortOrder
        }
    }

    /// B09/B10：整理范围的原始条目（含虚拟副本，供排除计数）。调用方再过滤仅原片。
    /// `.selected` 在显式传入整理目标时用该目标，否则严格取可见勾选，不回退当前照片。
    func organizeRawItems(_ scope: BridgeOrganizeScope) -> [PhotoItem] {
        switch scope {
        case .selected:
            if let overrideIDs = pendingOrganizePhotoIDs {
                let idSet = Set(overrideIDs)
                return items.filter { idSet.contains($0.id) }
            }
            return visibleSelectedPhotos
        case .picked:
            return visiblePhotos.filter(\.picked)
        case .filtered:
            return visiblePhotos
        case .all:
            return allPhotosInCurrentSortOrder
        }
    }
}

private struct OrganizeRunSnapshot: Equatable {
    let count: Int
    let operation: OrganizeOperationKind
    let grouping: OrganizeGroupingPolicy
    let conflictPolicy: OrganizeConflictPolicy
    let destinationPath: String
    let includeSidecars: Bool
    let scopeTitle: String
}

struct OrganizeFilesSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var scope: BridgeOrganizeScope = .picked
    @State private var operation: OrganizeOperationKind = .copy
    @State private var grouping: OrganizeGroupingPolicy = .flat
    @State private var conflictPolicy: OrganizeConflictPolicy = .autoNumber
    @State private var destinationFolder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
    @State private var subfolderName = ""
    @State private var includeSidecars = true
    @State private var feedbackText: String?
    @State private var plan = OrganizePlan()
    @State private var readyKey: Int?
    @State private var refreshID = UUID()
    @State private var previewDirectory: OrganizeDirectoryIdentity?
    @State private var previewIDs = [URL: String]()
    @State private var runTask: Task<Void, Never>?
    @State private var feedbackIsError = false
    @State private var runningSnapshot: OrganizeRunSnapshot?

    private var onCard: Bool { s.isCurrentFolderOnCameraCard }
    private var effectiveOperation: OrganizeOperationKind { onCard ? .copy : operation }
    private var isRunning: Bool { runningSnapshot != nil || s.backgroundBatchRunning }

    /// B09：仅已选严格取可见勾选（或显式传入的整理目标），零勾选不回退当前片。
    /// B10：范围先保留原始条目（含虚拟副本）用于排除计数，再只保留原片。
    private var scopedRawItems: [PhotoItem] {
        s.organizeRawItems(scope)
    }

    private var virtualCopyCount: Int {
        scopedRawItems.filter(\.isVirtualCopy).count
    }

    private var targetItems: [PhotoItem] {
        var seen = Set<String>()
        var result: [PhotoItem] = []
        for it in scopedRawItems where !it.isVirtualCopy {
            let p = it.url.standardizedFileURL.path
            if seen.insert(p).inserted { result.append(it) }
        }
        return result
    }

    /// 自填子目录的解析与校验：始终以用户最初选择的父目录 `destinationFolder` 为根。
    /// 不能用拼上子目录后的目标自身当根，否则 `..` 或指向外部的符号链接会把校验根一起带走。
    private var destinationResolution: OrganizeDestinationResolution {
        OrganizeFilesEngine.resolveOrganizeSubfolder(
            subfolderName, within: destinationFolder, cards: s.detectedCameraCards
        )
    }

    private var resolvedDestination: URL { destinationResolution.url }

    /// 子目录越界 / 指向存储卡或只读卷 / `.`「..」等非法名时的阻止原因；nil = 可用。
    private var destinationIssue: String? { destinationResolution.issue }

    private func planKey(_ items: [PhotoItem]) -> Int {
        var hash = Hasher()
        hash.combine(scope.rawValue)
        hash.combine(effectiveOperation.rawValue)
        hash.combine(grouping.rawValue)
        hash.combine(conflictPolicy.rawValue)
        hash.combine(includeSidecars)
        hash.combine(destinationFolder.path)
        hash.combine(subfolderName)
        hash.combine(interfaceLanguage.choice)
        hash.combine(refreshID)
        for card in s.detectedCameraCards {
            hash.combine(card.id)
            hash.combine(card.scanRootURL)
            hash.combine(card.isReadOnly)
        }
        for item in items {
            hash.combine(item.id)
            hash.combine(item.url)
            hash.combine(item.rating)
            hash.combine(item.focalLength)
            hash.combine(item.lensModel)
        }
        return hash.finalize()
    }

    private var virtualCopyNotice: String {
        if targetItems.isEmpty && virtualCopyCount > 0 {
            return String(format: L10n.tr("仅选中了 %d 个虚拟副本：整理只处理原片，当前没有可处理的原片。请改选原片或点「定位对应主片」。"), virtualCopyCount)
        }
        if virtualCopyCount > 0 {
            return String(format: L10n.tr("仅处理原片：可处理 %d 张，已排除 %d 个虚拟副本（不会自动改用主片）。"), targetItems.count, virtualCopyCount)
        }
        return String(format: L10n.tr("仅处理原片：可处理 %d 张。"), targetItems.count)
    }

    private var orphanMoveBlocked: Bool {
        effectiveOperation == .move && !includeSidecars && !plan.orphanEditedSidecarURLs.isEmpty
    }

    /// Keep disk I/O off the main thread. Only the preview for the current
    /// scope/options can enable the action, even while a previous scan winds down.
    private func refreshPlan(items: [PhotoItem], key: Int) async {
        guard !isRunning else { return }
        readyKey = nil
        previewDirectory = nil
        previewIDs = [:]
        if let issue = destinationIssue {
            plan = OrganizePlan(total: items.count, blockingReason: issue)
            readyKey = key
            return
        }
        let folder = resolvedDestination, root = destinationFolder
        let mode = effectiveOperation, policy = conflictPolicy, group = grouping
        let sidecars = includeSidecars, cards = s.detectedCameraCards
        do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
        let worker = Task.detached(priority: .userInitiated) { () -> (OrganizePlan, OrganizeDirectoryIdentity, [URL: String])? in
            let directory = OrganizeDirectoryIdentity(folder)
            var entries: [OrganizeFileEntry] = []
            var identities = [URL: String]()
            for item in items {
                guard !Task.isCancelled else { return nil }
                identities[item.url] = OrganizeDirectoryIdentity.fileID(item.url) ?? ""
                entries.append(OrganizeFileEntry(url: item.url, rating: item.rating,
                                                 focalLength: item.focalLength, lensModel: item.lensModel))
            }
            let preview = OrganizeFilesEngine.plan(entries: entries, to: folder, grouping: group, operation: mode,
                                                    conflictPolicy: policy, includeSidecars: sidecars,
                                                    cards: cards, containmentRoot: root)
            return (preview, directory, identities)
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, let result, !isRunning, key == planKey(targetItems) else { return }
        plan = result.0
        previewDirectory = result.1
        previewIDs = result.2
        readyKey = key
    }

    private func start(_ items: [PhotoItem], key: Int) {
        guard !isRunning, readyKey == key, key == planKey(targetItems),
              let directory = previewDirectory, !items.isEmpty else { return }
        let root = destinationFolder, ids = previewIDs
        let fresh = OrganizeFilesEngine.resolveOrganizeSubfolder(
            subfolderName, within: root, cards: s.detectedCameraCards
        )
        guard fresh.issue == nil, fresh.url == directory.url, directory.stillMatches else {
            feedbackText = fresh.issue ?? L10n.tr("目标位置已改变，请重新选择文件夹。")
            feedbackIsError = true
            readyKey = nil
            refreshID = UUID()
            return
        }
        let snapshot = OrganizeRunSnapshot(
            count: items.count, operation: effectiveOperation, grouping: grouping, conflictPolicy: conflictPolicy,
            destinationPath: fresh.url.path, includeSidecars: includeSidecars, scopeTitle: L10n.tr(scope.title)
        )
        runningSnapshot = snapshot
        feedbackText = nil
        readyKey = nil
        runTask = Task { @MainActor in
            defer { runTask = nil; runningSnapshot = nil; refreshID = UUID() }
            guard !Task.isCancelled else {
                feedbackIsError = false
                feedbackText = L10n.tr("已取消整理，未写入任何文件。")
                return
            }
            let result = await s.startOrganizeGrouped(
                items: items, to: fresh.url, grouping: snapshot.grouping, operation: snapshot.operation,
                conflictPolicy: snapshot.conflictPolicy, includeSidecars: snapshot.includeSidecars,
                within: root, expectedDirectory: directory, expectedFileIDs: ids
            )
            if let result {
                feedbackIsError = !result.failed.isEmpty
                let summary = String(format: L10n.tr("成功 %d · 跳过 %d · 失败 %d"), result.succeeded, result.skipped, result.failed.count)
                let details = result.failed.prefix(3).map { "\($0.url.lastPathComponent) — \($0.reason)" }
                feedbackText = ([(result.wasCancelled ? L10n.tr("已取消") + " · " : "") + summary] + details).joined(separator: "\n")
                if !feedbackIsError && !result.wasCancelled && result.succeeded > 0 { dismiss() }
            } else {
                feedbackIsError = true
                feedbackText = s.workflowError ?? L10n.tr(s.status)
            }
        }
    }

    var body: some View {
        let itemsToOrganize = targetItems
        let locked = isRunning
        let requestKey = planKey(itemsToOrganize)
        let planReady = readyKey == requestKey

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "folder.badge.gearshape").foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("整理移动或复制文件")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("\(runningSnapshot?.count ?? itemsToOrganize.count) \(L10n.tr("个文件"))")
                    .font(.monospacedDigit(.system(size: 11.5))())
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            WorkspaceFormSection(title: "整理范围与方式") {
                WorkspaceGlassSegmentedControl(selection: $scope, options: BridgeOrganizeScope.allCases) { item in
                    Text(L10n.tr(item.title))
                }
                .controlSize(.small)

                // B10：入口先说明仅处理原片；混选与纯副本时分别给出可处理数 / 排除数。
                VStack(alignment: .leading, spacing: 4) {
                    Text(virtualCopyNotice)
                        .font(.system(size: 10.5))
                        .foregroundStyle(targetItems.isEmpty && virtualCopyCount > 0 ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                    if targetItems.isEmpty && virtualCopyCount > 0 {
                        Button(L10n.tr("定位对应主片")) {
                            _ = s.selectOriginalMasters(forVirtualCopies: scopedRawItems.filter(\.isVirtualCopy))
                        }
                        .controlSize(.small)
                    }
                }

                WorkspaceGlassSegmentedControl(selection: $operation, options: OrganizeOperationKind.allCases) { kind in
                    Text(L10n.tr(kind.title))
                }
                .controlSize(.small)
                .disabled(onCard)

                if onCard {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("当前处于存储卡目录，已锁定为仅复制（不改动原卡）"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.accent)
                        Text("\(L10n.tr("写入位置：仅复制到本机目标目录")) \(resolvedDestination.path)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(L10n.tr("改名、打星、旗标、色标、淘汰等原地修改已禁用；请先导入到本机再编辑。"))
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                }

                Picker(L10n.tr("分目录整理方式"), selection: $grouping) {
                    ForEach(OrganizeGroupingPolicy.allCases, id: \.self) { g in
                        Text(L10n.tr(g.title)).tag(g)
                    }
                }

                Picker(L10n.tr("重名冲突处理"), selection: $conflictPolicy) {
                    ForEach(OrganizeConflictPolicy.allCases, id: \.self) { pol in
                        Text(L10n.tr(pol.title)).tag(pol)
                    }
                }

                Toggle(L10n.tr("连同调整旁档（.rawforge.json / .xmp）一起处理"), isOn: $includeSidecars)
                    .font(.system(size: 11.5))
            }
            .disabled(locked)

            WorkspaceFormSection(title: "目标目录") {
                HStack(spacing: 8) {
                    Text(resolvedDestination.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button(L10n.tr("选择文件夹…")) {
                        let panel = WorkspaceWindowModel.makeFolderPanel(directory: destinationFolder, canCreateDirectories: true)
                        panel.begin { response in
                            if response == .OK, let picked = panel.url {
                                Task { @MainActor in
                                    destinationFolder = picked
                                }
                            }
                        }
                    }
                    .controlSize(.small)
                }

                if let destinationIssue {
                    Text("⛔ \(destinationIssue)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.error)
                        .fixedSize(horizontal: false, vertical: true)
                } else if s.isURLOnCameraCardOrReadOnly(resolvedDestination) {
                    Text("⛔ \(L10n.tr("目标位于存储卡或只读卷，无法写入；请改选本机可写文件夹。"))")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.error)
                }

                HStack(spacing: 8) {
                    Text(L10n.tr("新建子文件夹"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    TextField(L10n.tr("可选（留空则直接放入所选目录）"), text: $subfolderName)
                        .textFieldStyle(WorkspaceTextFieldStyle())
                        .font(.system(size: 11.5))
                }
            }
            .disabled(locked)

            // B01：执行前先列实际可处理 / 将跳过的数量；全跳过时禁用并解释。
            if planReady && !locked {
                VStack(alignment: .leading, spacing: 3) {
                    if plan.total == 0 {
                        Text(L10n.tr("当前范围没有可整理的原片。"))
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    } else if plan.processable == 0 {
                        Text(plan.nothingToOrganizeMessage)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.error)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(spacing: 12) {
                            Text(String(format: L10n.tr("可处理 %d 张"), plan.processable))
                                .foregroundStyle(WorkspaceTokens.success)
                            Text(String(format: L10n.tr("将跳过 %d 张"), plan.skipped))
                                .foregroundStyle(plan.skipped > 0 ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                            if plan.skippedSameFolder > 0 {
                                Text(String(format: L10n.tr("其中已在目标目录 %d 张"), plan.skippedSameFolder))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                            if plan.skippedExisting > 0 {
                                Text(String(format: L10n.tr("其中目标已存在 %d 张"), plan.skippedExisting))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                            if plan.autoNumbered > 0 {
                                Text(String(format: L10n.tr("自动编号 %d 张"), plan.autoNumbered))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                        }
                        .font(.system(size: 11.5))
                    }
                }
            }

            // B08：只移动图片会让调整旁档失联时，先列出数量与位置，阻止并给出改复制的选择。
            if !locked && !planReady {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在核对文件和目标位置…")).font(.system(size: 11))
                }
            }
            if !locked && planReady && orphanMoveBlocked {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: L10n.tr("仅移动图片会让 %d 份调整旁档失联并留在原目录："), plan.orphanEditedSidecarURLs.count))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(WorkspaceTokens.error)
                    ForEach(Array(plan.orphanEditedSidecarURLs.prefix(6)), id: \.self) { url in
                        Text("\(url.lastPathComponent) — \(url.deletingLastPathComponent().path)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceTokens.error)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    if plan.orphanEditedSidecarURLs.count > 6 {
                        Text(String(format: L10n.tr("…另有 %d 份"), plan.orphanEditedSidecarURLs.count - 6))
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceTokens.error)
                    }
                    Text(L10n.tr("请勾选「连同调整旁档」；或改为仅复制，保留原图与编辑。"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Button(L10n.tr("改为仅复制（保留原图与编辑）")) {
                        operation = .copy
                    }
                    .controlSize(.small)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(WorkspaceTokens.error.opacity(0.08)))
            }

            if let runningSnapshot {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: L10n.tr("正在%@ %d 张 → %@"), L10n.tr(runningSnapshot.operation.title), runningSnapshot.count, runningSnapshot.destinationPath))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Text(L10n.tr("本次任务已锁定启动时的范围、方式与目标；完成后可编辑下一单。"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }

            if let feedbackText {
                ScrollView {
                    Text(feedbackText).textSelection(.enabled)
                        .font(.system(size: 11.5))
                        .foregroundStyle(feedbackIsError ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: feedbackIsError ? 62 : 22)
            }

            if s.backgroundBatchRunning {
                HStack(spacing: 8) {
                    ProgressView(value: min(1, max(0, s.syncProgress)))
                    Text(L10n.tr(s.status))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                }
            }

            HStack {
                Spacer()
                if isRunning {
                    Button(L10n.tr("取消处理"), role: .destructive) {
                        runTask?.cancel()
                        s.cancelJobs()
                    }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(WorkspaceButtonStyle())
                } else {
                    Button(L10n.tr("取消")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(WorkspaceButtonStyle())
                    Button(L10n.tr(effectiveOperation == .copy ? "开始复制" : "开始移动")) {
                        start(itemsToOrganize, key: requestKey)
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!planReady || itemsToOrganize.isEmpty || s.jobRunning || plan.processable == 0
                        || orphanMoveBlocked || destinationIssue != nil
                        || s.isURLOnCameraCardOrReadOnly(resolvedDestination))
                }
            }
        }
        .padding(20)
        .frame(width: 580)
        .interactiveDismissDisabled(isRunning)
        .onAppear {
            if s.pendingOrganizePhotoIDs != nil {
                scope = .selected
            } else if !s.visibleSelectedPhotos.isEmpty {
                scope = .selected
            } else if s.hasActivePhotoFilter {
                scope = .filtered
            } else if s.visiblePhotos.contains(where: \.picked) {
                scope = .picked
            } else {
                scope = .all
            }
            if onCard {
                operation = .copy
                destinationFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Phos", isDirectory: true)
            } else if let folder = s.folder {
                destinationFolder = folder
            }
        }
        .task(id: locked ? nil : requestKey) {
            if !locked { await refreshPlan(items: itemsToOrganize, key: requestKey) }
        }
        .onDisappear {
            s.pendingOrganizePhotoIDs = nil
        }
    }
}

private struct FolderDropTargetModifier: ViewModifier {
    @ObservedObject var s: AppState
    let targetURL: URL
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(isTargeted ? WorkspaceTokens.accent : Color.clear, lineWidth: 1.5)
            )
            .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
                guard !providers.isEmpty else { return false }
                let moveIfLocal = NSEvent.modifierFlags.contains(.command)
                let destination = targetURL
                Task { @MainActor in
                    _ = await s.handleFolderDrop(providers: providers, to: destination, moveIfLocal: moveIfLocal)
                }
                return true
            }
    }
}

struct BridgePhotoMenuActions: View {
    @ObservedObject var s: AppState
    let index: Int
    let item: PhotoItem
    var onOpenEdit: (() -> Void)? = nil

    var body: some View {
        if let onOpenEdit {
            Button(L10n.tr("单张编辑")) {
                s.select(index)
                s.ensureCurrentSourceLoaded()
                onOpenEdit()
            }
            Divider()
        }

        let ctxTargets = s.contextTargetPhotos(forAnchor: item.id)
        let ctxNonVirtualCount = ctxTargets.filter { !$0.isVirtualCopy }.count
        Button(L10n.tr("复制调整")) {
            s.copyAdjustments(forAnchor: item.id)
        }
        .disabled(s.syncRunning || s.cropSession != nil)

        Button(ctxTargets.count > 1 ? "\(L10n.tr("直接粘贴调整")) (\(ctxTargets.count) \(L10n.tr("张")))" : L10n.tr("直接粘贴调整")) {
            s.pasteAdjustments(to: ctxTargets, allGroups: false)
        }
        .disabled(s.copiedParams == nil || s.isSourceProtected || s.jobRunning || s.syncRunning || s.cropSession != nil || ctxTargets.isEmpty)

        Divider()

        Button(ctxTargets.count > 1 ? "\(L10n.tr("导出所选")) \(ctxTargets.count) \(L10n.tr("张"))…" : L10n.tr("导出当前照片…")) {
            if ctxTargets.count > 1 {
                s.selectedPhotos = Set(ctxTargets.map(\.id))
                s.showBatch = true
            } else {
                if s.current?.id != item.id { s.select(index) }
                s.ensureCurrentSourceLoaded()
                s.showExport = true
            }
        }
        .disabled(s.jobRunning || s.cropSession != nil)

        Menu(ctxTargets.count > 1 ? "\(L10n.tr("使用预设快速导出所选")) (\(ctxTargets.count))" : L10n.tr("使用预设快速导出")) {
            let presets = s.cachedExportPresets
            let names = ExportPreset.menuNames(presets, compact: true)
            ForEach(presets) { preset in
                Button((names[preset.id] ?? preset.displayName) + "  ·  " + preset.summary) {
                    s.promptAndQuickExport(preset: preset, anchorPhotoID: item.id)
                }
                .help(preset.displayName + "\n" + preset.summary)
            }
            Divider()
            Button(L10n.tr("管理导出预设…")) {
                s.openExportPresetManager = true
                s.showBatch = true
            }
        }
        .disabled(s.exportRunning || s.batchRunning || s.syncRunning || ctxTargets.isEmpty)

        Menu(L10n.tr("在外部编辑器中编辑")) {
            let apps = ExternalEditorStore.discoverInstalledApps()
            let preferred = ExternalEditorStore.preferredEditor()
            if let preferred {
                Button(String(format: L10n.tr("在 %@ 中编辑…"), preferred.name)) {
                    s.editInExternalEditor(anchorPhotoID: item.id, app: preferred)
                }
                Divider()
            }
            ForEach(apps) { app in
                Button(app.name) {
                    s.editInExternalEditor(anchorPhotoID: item.id, app: app)
                }
            }
            if !apps.isEmpty { Divider() }
            Button(L10n.tr("选择其他应用…")) {
                s.promptAndChooseExternalEditor(anchorPhotoID: item.id)
            }
        }
        .disabled(s.jobRunning || s.syncRunning || s.cropSession != nil)

        Section(L10n.tr("AI 批量修图")) {
            let batchTargets = s.aiBatchTargets(anchorPhotoID: item.id)
            Button("\(L10n.tr("AI 批量智能初修（EXIF + 场景）")) (\(batchTargets.count) \(L10n.tr("张")))") {
                s.startBatchAutoDevelop(targets: batchTargets, adaptiveMasks: true)
            }
            .disabled(batchTargets.isEmpty || s.autoRunning || s.jobRunning || s.cropSession != nil)

            let matchTargets = s.aiBatchTargets(excludingReferenceURL: item.url, excludingReferenceCopyID: item.virtualCopyID)
            Button(L10n.tr("以此图为基准统色") + " · " + s.aiBatchScopeTitle(count: matchTargets.count)) {
                s.startBatchAIMatch(referenceURL: item.url, referenceCopyID: item.virtualCopyID, targets: matchTargets)
            }
            .disabled(matchTargets.isEmpty || s.autoRunning || s.jobRunning || s.cropSession != nil)

            ForEach(s.styleProfiles.prefix(5)) { prof in
                Button(prof.name + " · " + String(format: L10n.tr("应用到 %d 张照片"), batchTargets.count)) {
                    s.startBatchApplyStyleProfile(prof, targets: batchTargets)
                }
                .disabled(batchTargets.isEmpty || s.autoRunning || s.jobRunning || s.cropSession != nil)
            }
            Button(L10n.tr("新建个人风格档案…")) {
                s.enterEditView()
                s.nativeAITab = .styleProfile
                s.showNativeAI = true
            }
        }

        Button(ctxNonVirtualCount > 1 ? "\(L10n.tr("复制所选")) \(ctxNonVirtualCount) \(L10n.tr("张到文件夹…"))" : L10n.tr("复制到文件夹…")) {
            s.promptAndCopyToFolder(anchorPhotoID: item.id)
        }
        .disabled(ctxNonVirtualCount == 0 || s.syncRunning)

        Button(ctxNonVirtualCount > 1 ? "\(L10n.tr("整理所选")) \(ctxNonVirtualCount) \(L10n.tr("张…"))" : L10n.tr("整理 / 按星级分目录…")) {
            s.pendingOrganizePhotoIDs = ctxTargets.map(\.id)
            s.showOrganizeFiles = true
        }
        .disabled(ctxNonVirtualCount == 0 || s.syncRunning)

        Button(ctxTargets.count > 1 ? "\(L10n.tr("在访达中显示")) (\(ctxTargets.count))" : L10n.tr("在访达中显示")) {
            s.revealInFinder(anchorPhotoID: item.id)
        }
    }
}

@MainActor
private func bridgeBestPreviewCG(for item: PhotoItem, state: AppState) -> CGImage? {
    if let pf = state.previewFrame, pf.key.photoID == item.id {
        return pf.image
    }
    if let fc = state.fastCullPreview, fc.photoID == item.id {
        return fc.image
    }
    if let cached = state.cachedFastCullPreview(for: item.url) {
        return cached
    }
    return item.thumb
}

private func bridgeSwiftUIColor(_ label: ColorLabel) -> Color {
    switch label {
    case .none: return .clear
    case .red: return .red
    case .yellow: return .yellow
    case .green: return .green
    case .blue: return .blue
    case .purple: return .purple
    }
}

/// Phase 1 浮动眼部自动放大镜（Auto Eye-Loupe）：自动裁剪并放大主角双眼区域，支持多人切换与合焦/闭眼状态提示。
struct AutoEyeLoupeCard: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    let photoID: UUID
    let cgImage: CGImage

    var body: some View {
        let focus = s.eyeFocusForPhoto(photoID)
        let boxes = focus?.eyeBoxes ?? []
        let faceIdx = boxes.isEmpty ? 0 : (s.eyeLoupeFaceIndex % boxes.count)
        let activeBox: [Double]? = boxes.indices.contains(faceIdx) ? boxes[faceIdx] : nil
        let cropped: CGImage? = activeBox.flatMap { box in
            guard let rect = SmartCullingEngine.eyeFocusCropRect(
                normalizedBox: box,
                imageWidth: cgImage.width,
                imageHeight: cgImage.height
            ) else { return nil }
            return cgImage.cropping(to: rect)
        }

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: "eye.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("眼部放大镜"))
                    .font(.system(size: 10.5, weight: .semibold))

                if let focus {
                    if focus.eyesClosed {
                        Text(L10n.tr("闭眼"))
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background(.red.opacity(0.88), in: Capsule())
                            .foregroundStyle(.white)
                    } else if let sh = focus.sharpness {
                        let sharpOK = sh >= 24.0
                        Text(L10n.tr(sharpOK ? "合焦" : "偏软"))
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5).padding(.vertical, 1.5)
                            .background((sharpOK ? Color.green : Color.orange).opacity(0.88), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }

                Spacer(minLength: 4)

                if boxes.count > 1 {
                    Button {
                        s.eyeLoupeFaceIndex = (faceIdx + 1) % boxes.count
                    } label: {
                        Text("\(faceIdx + 1)/\(boxes.count)")
                            .font(.monospacedDigit(.system(size: 9.5, weight: .medium))())
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .workspaceGlassChip(selected: false, capsule: true, compact: true)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                }

                Button {
                    s.showEyeLoupe = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.35))
                if let cropped {
                    Image(decorative: cropped, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 204, height: 112)
                        .clipped()
                } else if s.onDemandEyeFocus[photoID] != nil || s.cullMetrics[photoID] != nil {
                    Text(L10n.tr("未检测到人眼"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 204, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Color.white.opacity(0.16), lineWidth: 0.75)
            )
        }
        .padding(8)
        .frame(width: 220)
        .workspaceGlassPanel()
        .task(id: "\(photoID.uuidString)-\(max(cgImage.width, cgImage.height))") {
            await s.ensureOnDemandEyeFocus(for: photoID, cgImage: cgImage)
        }
    }
}


private struct BridgeTagControls: View {
    @EnvironmentObject var s: AppState
    var expanded = false
    var body: some View {
        let summary = s.activeTargetTagSummary
        let title = s.activeTargetTitle
        HStack(spacing: expanded ? 10 : 6) {
            if summary.targetCount > 1 || s.activeTargetPhotos.first?.id != s.current?.id {
                Text(title).font(.caption).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130)
            }
            ForEach(1...5, id: \.self) { star in
                let filled = summary.includesStar(star)
                let mixed = summary.hasPartialStar(star)
                Button { s.applyRatingToActiveTargets(star) } label: {
                    Image(systemName: filled ? "star.fill" : (mixed ? "star.leadinghalf.filled" : "star"))
                        .foregroundStyle(filled || mixed ? WorkspaceTokens.accent : Color.secondary)
                }
                .accessibilityLabel(L10n.starAccessibilityLabel(star: star, selected: filled, mixed: mixed, itemName: title))
            }
            Divider().frame(height: 14)
            Button { s.togglePickForActiveTargets() } label: {
                Label(L10n.tr(summary.allPicked ? "取消精选" : "精选 (P)"),
                      systemImage: summary.allPicked ? "flag.fill" : (summary.somePicked ? "flag.badge.ellipsis" : "flag"))
                    .foregroundStyle(summary.allPicked || summary.somePicked ? Color.green : Color.primary)
            }.accessibilityLabel(L10n.tr(summary.allPicked ? "取消精选" : "标为精选") + " · " + title)
            Button { s.toggleRejectForActiveTargets() } label: {
                Label(L10n.tr(summary.allRejected ? "取消淘汰" : "淘汰 (X)"),
                      systemImage: summary.allRejected ? "xmark.circle.fill" : (summary.someRejected ? "minus.circle" : "xmark.circle"))
                    .foregroundStyle(summary.allRejected || summary.someRejected ? Color.red : Color.primary)
            }.accessibilityLabel(L10n.tr(summary.allRejected ? "取消淘汰" : "标为淘汰") + " · " + title)
            if expanded {
                Divider().frame(height: 16)
                ForEach([ColorLabel.red, .yellow, .green, .blue], id: \.self) { lbl in
                    Button { s.applyColorLabelToActiveTargets(lbl) } label: {
                        Circle().fill(bridgeSwiftUIColor(lbl)).frame(width: 12, height: 12)
                            .overlay(Circle().stroke(summary.uniformColorLabel == lbl ? .white : .clear, lineWidth: 1.5))
                    }.accessibilityLabel(L10n.tr(lbl.rawValue))
                }
            }
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .labelStyle(.iconOnly)
        .font(.system(size: expanded ? 14 : 12))
        .disabled(!s.canMutateActiveTargets)
        .help(title)
    }
}

// MARK: - 废纸篓逐文件结果（B12）

/// 移入废纸篓部分失败时展示累计的逐文件清单：原片失败、旁档遗留与共享旁档保留。
/// 支持复制清单，以及在访达中定位仍留在原处的失败项 / 遗留旁档 / 共享旁档。
struct TrashReportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let report: PhotoTrashReport
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private var issueURLs: [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        let candidates = report.originalFailures.map(\.url) + report.sidecarLeftovers.map(\.url) + report.sharedSidecarsKept
        for url in candidates where seen.insert(url.standardizedFileURL.path).inserted {
            urls.append(url)
        }
        return urls
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "trash.slash").foregroundStyle(WorkspaceTokens.error)
                Text(L10n.tr("移入废纸篓：逐文件结果")).font(.system(size: 16, weight: .semibold))
                Spacer()
            }
            Text(report.headline)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(report.hasIssues ? WorkspaceTokens.error : WorkspaceTokens.secondaryText)

            ScrollView {
                Text(report.checklist)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 240)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))

            HStack(spacing: 8) {
                Button(L10n.tr(copied ? "已复制清单" : "复制清单")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report.checklist, forType: .string)
                    copied = true
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(report.checklist.isEmpty)
                Button(L10n.tr("在访达中显示问题项")) {
                    NSWorkspace.shared.activateFileViewerSelecting(issueURLs)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(issueURLs.isEmpty)
                Spacer()
                Button(L10n.tr("好")) { dismiss() }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 600)
        .onDisappear { s.lastTrashReport = nil }
    }
}


private struct PersonAvatarThumb: View {
    let cluster: PersonCluster
    @State private var image: CGImage? = nil

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(Circle())
        .task(id: cluster.representativeFaceID) {
            let snapshot = cluster
            let loaded = await Task.detached(priority: .utility) {
                FaceClusterEngine.avatarImage(for: snapshot, size: 64)
            }.value
            image = loaded
        }
    }
}
