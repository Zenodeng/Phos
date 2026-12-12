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
            WorkspaceBrowser(model: model)
                .opacity(session.mode == .edit ? 1 : 0)
                .allowsHitTesting(session.mode == .edit)
            BridgeNavigationSidebar(session: session)
                .opacity(session.mode == .browse ? 1 : 0)
                .allowsHitTesting(session.mode == .browse)
        }
    }
}

struct WorkspaceInspectorSlotView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var session: WorkspaceSessionState

    init(model: WorkspaceWindowModel) {
        self.model = model
        self.session = model.session
    }

    var body: some View {
        ZStack {
            WorkspaceInspector(state: model.state)
                .opacity(session.mode == .edit ? 1 : 0)
                .allowsHitTesting(session.mode == .edit)
            BridgeReviewInspector(session: session)
                .opacity(session.mode == .browse ? 1 : 0)
                .allowsHitTesting(session.mode == .browse)
        }
    }
}

// MARK: - Bridge 左侧栏（文件导航与筛选上下连贯排布）

struct BridgeNavigationSidebar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState

    @State private var mountedVolumes: [URL] = []
    @State private var expandedPaths: Set<String> = []
    @State private var expandedCardIDs: Set<String> = []
    @State private var childCache: [String: [URL]] = [:]
    @State private var ratingExactMode: Bool = true
    @State private var sectionExpanded: [String: Bool] = [:]

    static let browseFilterSectionOrder = [
        "rating", "color", "flag",
        "camera", "cameraSerial", "lens", "focal", "orientation",
        "format", "cull", "date", "keyword"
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
                mountedVolumes = BridgeFolderStore.mountedVolumeURLs()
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
                childCache[key] = BridgeFolderStore.subfolders(of: nextFolder)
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
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: starred))
                        .help(L10n.tr(starred ? "取消收藏当前文件夹" : "收藏当前文件夹"))
                    }
                }

                Button {
                    s.openCardImport()
                } label: {
                    Label(L10n.tr("从存储卡导入…"), systemImage: "sdcard.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: !s.detectedCameraCards.isEmpty))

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
                        s.refreshCameraCards()
                        for card in s.detectedCameraCards where expandedCardIDs.contains(card.id) {
                            s.loadCardDateIndex(for: card, force: true)
                        }
                    },
                    trailingSymbol: "arrow.clockwise"
                ) {
                        ForEach(s.detectedCameraCards) { card in
                            let isCardActive = s.folder?.standardizedFileURL.path == card.scanRootURL.standardizedFileURL.path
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
                                    .buttonStyle(.plain)

                                    Button {
                                        expandedCardIDs.insert(card.id)
                                        s.loadCardDateIndex(for: card)
                                        s.openCameraCard(card, preferLatestDate: true)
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
                                    .buttonStyle(.plain)
                                    .help(card.scanRootURL.path)

                                    Button {
                                        s.openCardImport(source: card.scanRootURL)
                                    } label: {
                                        Image(systemName: "tray.and.arrow.down")
                                            .font(.system(size: 10))
                                            .foregroundStyle(WorkspaceTokens.accent)
                                            .frame(width: 20, height: 22)
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.tr("从此存储卡筛选并导入"))

                                    Button {
                                        s.ejectCameraCard(card)
                                    } label: {
                                        Image(systemName: "eject.fill")
                                            .font(.system(size: 9.5))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18, height: 22)
                                    }
                                    .buttonStyle(.plain)
                                    .help(L10n.tr("安全推出存储卡"))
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
                                                    .buttonStyle(.plain)

                                                    Button {
                                                        s.openCardImport(source: card.scanRootURL, initialDay: dayFolder.day)
                                                    } label: {
                                                        Image(systemName: "tray.and.arrow.down")
                                                            .font(.system(size: 9.5))
                                                            .foregroundStyle(WorkspaceTokens.accent.opacity(0.85))
                                                            .frame(width: 18, height: 18)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .help(L10n.tr("从此日期导入"))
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
                                                .buttonStyle(.plain)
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
                            .buttonStyle(.plain)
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
                    mountedVolumes = BridgeFolderStore.mountedVolumeURLs()
                    s.refreshCameraCards()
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
                            if childCache[stdPath] == nil {
                                childCache[stdPath] = BridgeFolderStore.subfolders(of: url)
                            }
                            expandedPaths.insert(stdPath)
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 18)
                    }
                    .buttonStyle(.plain)

                    Button {
                        if s.folder?.standardizedFileURL.path != stdPath {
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
                    .buttonStyle(.plain)
                    .help(url.path)
                    .modifier(FolderDropTargetModifier(s: s, targetURL: url))
                }

                if isExpanded {
                    if children.isEmpty {
                        Text(L10n.tr("无子文件夹"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary.opacity(0.7))
                            .padding(.leading, CGFloat(min(depth + 1, 4)) * 10 + 18)
                            .padding(.vertical, 2)
                    } else {
                        ForEach(children.prefix(40), id: \.path) { child in
                            folderTreeRow(url: child, depth: depth + 1)
                        }
                    }
                }
            }
        )
    }

    private func folderShortcutButton(url: URL, icon: String, accent: Bool) -> some View {
        Button {
            s.openFolder(url)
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
        }
        .buttonStyle(.plain)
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

                if !s.visiblePhotoIndices.isEmpty || s.hasActivePhotoFilter {
                    HStack(spacing: 8) {
                        if !s.visiblePhotoIndices.isEmpty {
                            Button(L10n.tr("复制结果…")) {
                                s.showOrganizeFiles = true
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.accent)
                            .buttonStyle(.plain)
                        }
                        Spacer()
                        if s.hasActivePhotoFilter {
                            Button(L10n.tr("清除全部")) {
                                s.clearAllPhotoFilters()
                            }
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.accent)
                            .buttonStyle(.plain)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField(L10n.tr("搜索名称/相机/关键词"), text: $s.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                    if !s.searchText.isEmpty {
                        Button { s.searchText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }

            sidebarSection(id: "rating", title: "星级评分", symbol: "star", defaultExpanded: true, activeIndicator: ratingActive) {
                HStack(spacing: 4) {
                    ForEach([true, false], id: \.self) { isExact in
                        let active = ratingExactMode == isExact
                        Button {
                            ratingExactMode = isExact
                            if isExact {
                                s.filterRating = 0
                            } else {
                                s.filterExactRatings.removeAll()
                            }
                        } label: {
                            Text(L10n.tr(isExact ? "精确多选" : "最低 ≥"))
                                .font(.system(size: 10, weight: active ? .semibold : .regular))
                                .foregroundStyle(active ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(active ? WorkspaceTokens.accent.opacity(0.20) : Color.primary.opacity(0.04))
                                )
                        }
                        .buttonStyle(.plain)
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
                    facetRow(
                        label: L10n.tr(flag.title),
                        count: count,
                        active: s.filterFlag == flag && !(flag == .all && !s.filterPicked)
                    ) {
                        s.filterPicked = false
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
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(active ? WorkspaceTokens.accent.opacity(0.22) : Color.primary.opacity(0.05))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .stroke(active ? WorkspaceTokens.accent.opacity(0.65) : Color.clear, lineWidth: 0.7)
                                        )
                                }
                                .buttonStyle(.plain)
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

            if !summary.dateCounts.isEmpty {
                sidebarSection(id: "date", title: "拍摄日期", symbol: "calendar", defaultExpanded: false, activeIndicator: dateActive) {
                    ForEach(summary.dateCounts.prefix(15), id: \.day) { row in
                        facetRow(
                            label: row.day,
                            count: row.count,
                            active: s.filterDateDay == row.day
                        ) {
                            s.filterDateDay = s.filterDateDay == row.day ? nil : row.day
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
                    sectionExpanded[id] = !expanded
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary.opacity(0.8))
                            .frame(width: 10)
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
                .buttonStyle(.plain)

                if let trailingAction, let trailingSymbol {
                    Button(action: trailingAction) {
                        Image(systemName: trailingSymbol)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            if expanded {
                content()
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
        Button(action: action) {
            HStack(spacing: 6) {
                if showsCheckbox {
                    Image(systemName: active ? "checkmark.square.fill" : "square")
                        .font(.system(size: 10))
                        .foregroundStyle(active ? WorkspaceTokens.accent : .secondary.opacity(0.65))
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
                    .fill(active ? WorkspaceTokens.accent.opacity(0.16) : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }

    private func chooseAndOpenFolder() {
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: s.folder)
        if panel.runModal() == .OK, let url = panel.url {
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
            Divider().opacity(0.45)

            Group {
                if s.items.isEmpty && !s.folderLoading {
                    emptyFolderState
                } else {
                    switch session.bridgeStageMode {
                    case .grid:
                        GridCanvasView(embeddedInBridge: true) {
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
        .alert(L10n.tr("确认移入废纸篓"), isPresented: $showTrashConfirm) {
            Button(L10n.tr("取消"), role: .cancel) { confirmTrashIDs = [] }
            Button(L10n.tr("移入废纸篓"), role: .destructive) {
                let ids = confirmTrashIDs
                confirmTrashIDs = []
                _ = s.trashPhotos(ids: ids)
            }
        } message: {
            Text("\(L10n.tr("将把选中的")) \(confirmTrashIDs.count) \(L10n.tr("个文件连同旁档安全移至系统废纸篓，可从废纸篓找回。"))")
        }
    }

    private var stageToolbar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                breadcrumbBar
                Spacer(minLength: 8)
                if let firstCard = s.detectedCameraCards.first {
                    Button {
                        s.openCardImport(source: firstCard.scanRootURL)
                    } label: {
                        Label(firstCard.name, systemImage: "sdcard.fill")
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(L10n.tr("从已插入的相机存储卡导入"))
                }
                Button {
                    s.browseFastCullEnabled.toggle()
                } label: {
                    Label(L10n.tr("极速看片"), systemImage: s.browseFastCullEnabled ? "bolt.fill" : "bolt")
                        .font(.system(size: 11))
                }
                .buttonStyle(WorkspaceButtonStyle(selected: s.browseFastCullEnabled))
                .help(L10n.tr("选片时优先秒开内嵌高清预览，跳过无用 RAW 解码"))

                Button {
                    session.quickReviewActive = true
                } label: {
                    Label(L10n.tr("快速审片"), systemImage: "viewfinder")
                        .font(.system(size: 11))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.current == nil)
                .help(L10n.tr("空格全屏审片 (Space)"))

                Button {
                    session.mode = .edit
                    s.canvasDisplayMode = .single
                } label: {
                    Label(L10n.tr("进入编辑"), systemImage: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(s.current == nil)
                .help(L10n.tr("在编辑工作区打开当前照片 (E / Return)"))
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
                        ForEach(PhotoSortKey.allCases, id: \.self) { key in
                            Button {
                                if s.sortKey == key {
                                    s.sortAscending.toggle()
                                } else {
                                    s.sortKey = key
                                    s.sortAscending = key.defaultAscending
                                }
                            } label: {
                                if s.sortKey == key {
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
                            Text(L10n.tr(s.sortKey.title))
                                .font(.system(size: 11))
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .controlSize(.small)

                    Button {
                        s.sortAscending.toggle()
                    } label: {
                        Image(systemName: s.sortAscending ? "arrow.up" : "arrow.down")
                            .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .help(L10n.tr(s.sortAscending ? "当前升序，点击改为降序" : "当前降序，点击改为升序"))

                    Button {
                        s.stackBursts.toggle()
                    } label: {
                        Label(L10n.tr("连拍堆叠"), systemImage: s.stackBursts ? "square.stack.3d.up.fill" : "square.stack.3d.up")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(WorkspaceButtonStyle(selected: s.stackBursts))
                    .help(L10n.tr("将智能挑片识别的连拍组折叠堆叠"))

                    Menu {
                        Button(L10n.tr("从存储卡导入…")) { s.openCardImport() }
                        Divider()
                        Button(L10n.tr("批量重命名…")) { s.showBatchRename = true }
                            .disabled(s.items.isEmpty)
                        Button(L10n.tr("整理移动或复制…")) { s.showOrganizeFiles = true }
                            .disabled(s.items.isEmpty)
                        if s.lastBatchRenameReceipt != nil {
                            Button(L10n.tr("撤销上次批量重命名")) { _ = s.undoLastBatchRename() }
                        }
                        Divider()
                        Button(L10n.tr("同步调整…")) { s.showSync = true }
                            .disabled(s.selectedPhotos.isEmpty || s.source == nil)
                        Button(L10n.tr("批量导出…")) { s.showBatch = true }
                            .disabled(s.items.isEmpty)
                        Divider()
                        let selectedOrCur = s.targetBatchPhotoIDs()
                        Button(L10n.tr("将所选移入废纸篓…"), role: .destructive) {
                            confirmTrashIDs = selectedOrCur
                            showTrashConfirm = !confirmTrashIDs.isEmpty
                        }
                        .disabled(selectedOrCur.isEmpty || s.syncRunning)
                        let rejectedIDs = s.visibleRejectedIDs
                        Button(L10n.tr("将已淘汰移入废纸篓…"), role: .destructive) {
                            confirmTrashIDs = rejectedIDs
                            showTrashConfirm = !confirmTrashIDs.isEmpty
                        }
                        .disabled(rejectedIDs.isEmpty || s.syncRunning)
                    } label: {
                        Label(L10n.tr("批处理与文件"), systemImage: "tray.full")
                            .font(.system(size: 11))
                    }
                    .menuStyle(.borderlessButton)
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
        .background(.bar)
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
                            if crumb.standardizedFileURL.path != folder.standardizedFileURL.path {
                                s.openFolder(crumb)
                            }
                        } label: {
                            Text(crumb.lastPathComponent.isEmpty ? "/" : crumb.lastPathComponent)
                                .font(.system(size: 11.5, weight: idx == crumbs.count - 1 ? .semibold : .regular))
                                .foregroundStyle(idx == crumbs.count - 1 ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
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
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 36))
                .foregroundStyle(.secondary.opacity(0.65))
            Text(L10n.tr(s.folder == nil ? "打开文件夹开始选片" : "文件夹里没有支持的图像"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(WorkspaceTokens.secondaryText)
            HStack(spacing: 10) {
                Button(L10n.tr("打开文件夹…")) {
                    let panel = WorkspaceWindowModel.makeFolderPanel(directory: s.folder)
                    if panel.runModal() == .OK, let url = panel.url {
                        s.openFolder(url)
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))

                Button(L10n.tr("载入内置练习样张")) {
                    s.loadDemoPhotos(startTutorial: false)
                }
                .buttonStyle(WorkspaceButtonStyle())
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

    @State private var zoomed = false
    @State private var panOffset: CGSize = .zero
    @State private var panStart: CGSize = .zero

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
                            } else {
                                ProgressView()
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
                        session.mode = .edit
                        s.canvasDisplayMode = .single
                    }
                    .onTapGesture(count: 1) {
                        guard s.current != nil else { return }
                        zoomed.toggle()
                        if zoomed {
                            s.ensureCurrentSourceLoadedIfDeferred()
                        } else {
                            panOffset = .zero
                            panStart = .zero
                        }
                    }

                    VStack {
                        Spacer()
                        HStack(spacing: 8) {
                            if let cur = s.current {
                                ForEach(1...5, id: \.self) { star in
                                    Button {
                                        s.setRating(cur.rating == star ? 0 : star, for: cur.id)
                                    } label: {
                                        Image(systemName: star <= cur.rating ? "star.fill" : "star")
                                            .font(.system(size: 12))
                                            .foregroundStyle(star <= cur.rating ? WorkspaceTokens.accent : .secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                Divider().frame(height: 14)
                                Button {
                                    s.togglePick(for: cur.id)
                                } label: {
                                    Image(systemName: cur.picked ? "flag.fill" : "flag")
                                        .foregroundStyle(cur.picked ? .green : .secondary)
                                }
                                .buttonStyle(.plain)
                                Button {
                                    s.toggleReject(for: cur.id)
                                } label: {
                                    Image(systemName: cur.rejected ? "xmark.circle.fill" : "xmark.circle")
                                        .foregroundStyle(cur.rejected ? .red : .secondary)
                                }
                                .buttonStyle(.plain)
                                Divider().frame(height: 14)
                                Button {
                                    zoomed.toggle()
                                    if zoomed {
                                        s.ensureCurrentSourceLoadedIfDeferred()
                                    } else {
                                        panOffset = .zero; panStart = .zero
                                    }
                                } label: {
                                    Text(zoomed ? "1:1" : L10n.tr("适合"))
                                        .font(.system(size: 11, weight: .medium))
                                }
                                .buttonStyle(.plain)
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

            Divider().opacity(0.45)

            ScrollView(.horizontal, showsIndicators: true) {
                LazyHStack(spacing: 8) {
                    ForEach(s.visiblePhotoIndices, id: \.self) { idx in
                        if s.items.indices.contains(idx) {
                            let item = s.items[idx]
                            let isCur = idx == s.currentIndex
                            let isMulti = s.selectedPhotos.contains(item.id)
                            VStack(spacing: 3) {
                                ZStack(alignment: .topTrailing) {
                                    if let thumb = item.thumb {
                                        Image(decorative: thumb, scale: 1)
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        Color.primary.opacity(0.08)
                                    }
                                }
                                .frame(width: 82, height: 56)
                                .clipped()
                                .cornerRadius(5)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(isCur ? WorkspaceTokens.accent : (isMulti ? WorkspaceTokens.accent.opacity(0.6) : Color.clear), lineWidth: isCur ? 2 : 1)
                                )
                                .opacity(item.rejected ? 0.42 : 1)

                                Text(item.displayName)
                                    .font(.system(size: 9.5, weight: isCur ? .semibold : .regular))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(width: 82)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) {
                                s.select(idx)
                                session.mode = .edit
                                s.canvasDisplayMode = .single
                            }
                            .onTapGesture(count: 1) {
                                s.select(idx)
                            }
                            .onDrag {
                                s.draggedPhotoIDs = s.targetPhotoIDs(forAnchor: item.id)
                                return NSItemProvider(object: item.url as NSURL)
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
            .frame(height: 92)
            .background(.bar)
        }
    }
}

// MARK: - Bridge 右侧检视器（放大镜 + 直方图 + EXIF + 单/批元数据与操作）

struct BridgeReviewInspector: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @ObservedObject var session: WorkspaceSessionState

    @State private var loupeEnabled = false
    @State private var loupeAnchor = UnitPoint.center
    @State private var compareInPreview = false
    @State private var extraExif: [String: String] = [:]
    @State private var newKeyword = ""
    @State private var showTrashConfirm = false

    private var batchIDs: [UUID] { s.targetBatchPhotoIDs() }
    private var isMultiBatch: Bool { s.selectedPhotos.count > 1 }

    private var secondaryCompareItem: PhotoItem? {
        guard isMultiBatch else { return nil }
        let curID = s.current?.id
        if let hit = s.items.first(where: { s.selectedPhotos.contains($0.id) && $0.id != curID }) {
            return hit
        }
        return nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                headerRow
                previewBox
                HistogramView(bins: s.hist)
                    .frame(height: 44)
                metadataSection
                taggingSection
                actionsSection
            }
            .padding(12)
        }
        .task(id: "\(session.mode.rawValue)-\(s.current?.id.uuidString ?? "none")") {
            guard session.mode == .browse, let url = s.current?.url else {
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
        .alert(L10n.tr("确认移入废纸篓"), isPresented: $showTrashConfirm) {
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("移入废纸篓"), role: .destructive) {
                _ = s.trashPhotos(ids: batchIDs)
            }
        } message: {
            Text("\(L10n.tr("将把选中的")) \(batchIDs.count) \(L10n.tr("个文件连同旁档安全移至系统废纸篓，可从废纸篓找回。"))")
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Text(isMultiBatch ? "\(L10n.tr("已选")) \(s.selectedPhotos.count) \(L10n.tr("张"))" : (s.current?.displayName ?? L10n.tr("未选择照片")))
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let cur = s.current, cur.cameraProtected, !isMultiBatch {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .help(L10n.tr("机内保护锁定"))
            }
            if let badge = s.current?.fileFormat, !badge.isEmpty, !isMultiBatch {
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
                                previewTile(for: s.current, size: CGSize(width: max(1, (geo.size.width - 2) / 2), height: geo.size.height))
                                previewTile(for: alt, size: CGSize(width: max(1, (geo.size.width - 2) / 2), height: geo.size.height))
                            }
                        } else if let cur = s.current {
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
                        } else {
                            Color.primary.opacity(0.05)
                                .overlay {
                                    Image(systemName: "photo")
                                        .foregroundStyle(.secondary)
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

                HStack(spacing: 4) {
                    if secondaryCompareItem != nil {
                        Button {
                            compareInPreview.toggle()
                            if compareInPreview, session.mode == .browse {
                                if let cur = s.current { s.ensureMultiViewFrame(for: cur) }
                                if let alt = secondaryCompareItem { s.ensureMultiViewFrame(for: alt) }
                            }
                        } label: {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 10))
                                .padding(4)
                                .background(compareInPreview ? WorkspaceTokens.accent.opacity(0.85) : Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .help(L10n.tr("对比多选的两张照片"))
                    }

                    Button {
                        loupeEnabled.toggle()
                        if !loupeEnabled { loupeAnchor = .center }
                    } label: {
                        Image(systemName: loupeEnabled ? "minus.magnifyingglass" : "plus.magnifyingglass")
                            .font(.system(size: 10))
                            .padding(4)
                            .background(loupeEnabled ? WorkspaceTokens.accent.opacity(0.85) : Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 5))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("点击或拖拽图像查看局部细节放大"))
                }
                .padding(6)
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
            return s.multiViewFrames[it.id]?.image ?? it.thumb
        }
        if let cg {
            Image(decorative: cg, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size.width, height: size.height)
                .clipped()
        } else {
            ProgressView().frame(width: size.width, height: size.height)
        }
    }

    private var metadataSection: some View {
        let item = s.current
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
        let cur = s.current
        let sectionTitle = isMultiBatch ? "批量标记" : "标记与关键词"
        return WorkspaceFormSection(title: sectionTitle) {
            if isMultiBatch {
                Text("\(L10n.tr("将同步应用到所选")) \(batchIDs.count) \(L10n.tr("张照片"))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.accent)
            }

            HStack(spacing: 4) {
                ForEach(1...5, id: \.self) { star in
                    let active = (cur?.rating ?? 0) >= star
                    Button {
                        if isMultiBatch {
                            s.batchSetRating(star, ids: batchIDs)
                        } else {
                            s.setRating(cur?.rating == star ? 0 : star)
                        }
                    } label: {
                        Image(systemName: active ? "star.fill" : "star")
                            .font(.system(size: 13))
                            .foregroundStyle(active ? WorkspaceTokens.accent : .secondary.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                Button {
                    if isMultiBatch {
                        s.batchSetPicked(!(cur?.picked == true), ids: batchIDs)
                    } else {
                        s.togglePick()
                    }
                } label: {
                    Image(systemName: cur?.picked == true ? "flag.fill" : "flag")
                        .font(.system(size: 12))
                        .foregroundStyle(cur?.picked == true ? .green : .secondary)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: cur?.picked == true))

                Button {
                    if isMultiBatch {
                        s.batchSetRejected(!(cur?.rejected == true), ids: batchIDs)
                    } else {
                        s.toggleReject()
                    }
                } label: {
                    Image(systemName: cur?.rejected == true ? "xmark.circle.fill" : "xmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(cur?.rejected == true ? .red : .secondary)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: cur?.rejected == true))
            }
            .disabled(batchIDs.isEmpty)

            HStack(spacing: 8) {
                ForEach(ColorLabel.allCases, id: \.self) { lbl in
                    let active = cur?.colorLabel == lbl
                    Button {
                        if isMultiBatch {
                            s.batchSetColorLabel(lbl, ids: batchIDs)
                        } else if lbl == .none {
                            if let old = cur?.colorLabel, old != .none {
                                s.setColorLabel(old)
                            }
                        } else {
                            s.setColorLabel(lbl)
                        }
                    } label: {
                        if lbl == .none {
                            Image(systemName: "slash.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Circle()
                                .fill(bridgeSwiftUIColor(lbl))
                                .frame(width: 12, height: 12)
                                .overlay(Circle().stroke(active ? Color.primary : Color.clear, lineWidth: 1.5))
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr(lbl.label))
                }
                Spacer()
            }
            .disabled(batchIDs.isEmpty)

            HStack(spacing: 6) {
                TextField(L10n.tr("添加关键词…"), text: $newKeyword)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .onSubmit(addKeyword)
                Button(L10n.tr("添加"), action: addKeyword)
                    .controlSize(.small)
                    .disabled(newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || batchIDs.isEmpty)
            }

            let tags = s.currentKeywords
            if !tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(tags, id: \.self) { tag in
                            HStack(spacing: 3) {
                                Text(tag).font(.system(size: 10.5))
                                Button {
                                    if isMultiBatch {
                                        s.batchRemoveKeyword(tag, ids: batchIDs)
                                    } else {
                                        s.setKeywords(tags.filter { $0 != tag })
                                    }
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private var actionsSection: some View {
        VStack(spacing: 6) {
            Button {
                session.mode = .edit
                s.canvasDisplayMode = .single
            } label: {
                Label(L10n.tr("在编辑中精修当前照片"), systemImage: "slider.horizontal.3")
                    .font(.system(size: 11.5, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(WorkspaceButtonStyle(prominent: true))
            .disabled(s.current == nil)

            HStack(spacing: 6) {
                Button {
                    s.showBatchRename = true
                } label: {
                    Label(L10n.tr("重命名"), systemImage: "pencil")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.items.isEmpty)

                Button {
                    s.showOrganizeFiles = true
                } label: {
                    Label(L10n.tr("整理"), systemImage: "folder.badge.gearshape")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.items.isEmpty)

                Button(role: .destructive) {
                    showTrashConfirm = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .frame(width: 28)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(batchIDs.isEmpty || s.syncRunning)
                .help(L10n.tr("移入废纸篓"))
            }
        }
    }

    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if isMultiBatch {
            s.batchAddKeyword(trimmed, ids: batchIDs)
        } else if !s.currentKeywords.contains(trimmed) {
            s.setKeywords(s.currentKeywords + [trimmed])
        }
        newKeyword = ""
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
                        } else {
                            ProgressView().tint(.white)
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
                        session.quickReviewActive = false
                        session.mode = .edit
                        s.canvasDisplayMode = .single
                    }
                    .onTapGesture(count: 1) {
                        session.quickReviewZoomed.toggle()
                        if session.quickReviewZoomed {
                            s.ensureCurrentSourceLoadedIfDeferred()
                        } else {
                            panOffset = .zero
                            panStart = .zero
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
                        session.quickReviewActive = false
                    } label: {
                        Label(L10n.tr("退出审片 (Space / Esc)"), systemImage: "xmark.circle.fill")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(.white.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 38)
                .padding(.horizontal, 24)

                Spacer()

                HStack {
                    if let prev = s.previousVisiblePhotoIndex {
                        Button { s.select(prev) } label: {
                            Image(systemName: "chevron.left.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if let next = s.nextVisiblePhotoIndex {
                        Button { s.select(next) } label: {
                            Image(systemName: "chevron.right.circle.fill")
                                .font(.system(size: 28))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24)

                Spacer()

                if let cur = s.current {
                    HStack(spacing: 12) {
                        ForEach(1...5, id: \.self) { star in
                            Button {
                                s.setRating(cur.rating == star ? 0 : star, for: cur.id)
                            } label: {
                                Image(systemName: star <= cur.rating ? "star.fill" : "star")
                                    .font(.system(size: 14))
                                    .foregroundStyle(star <= cur.rating ? WorkspaceTokens.accent : .white.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                        }

                        Divider().frame(height: 16).background(.white.opacity(0.25))

                        Button { s.togglePick(for: cur.id) } label: {
                            Label(L10n.tr("精选 (P)"), systemImage: cur.picked ? "flag.fill" : "flag")
                                .font(.system(size: 11.5))
                                .foregroundStyle(cur.picked ? .green : .white)
                        }
                        .buttonStyle(.plain)

                        Button { s.toggleReject(for: cur.id) } label: {
                            Label(L10n.tr("淘汰 (X)"), systemImage: cur.rejected ? "xmark.circle.fill" : "xmark.circle")
                                .font(.system(size: 11.5))
                                .foregroundStyle(cur.rejected ? .red : .white)
                        }
                        .buttonStyle(.plain)

                        Divider().frame(height: 16).background(.white.opacity(0.25))

                        HStack(spacing: 6) {
                            ForEach([ColorLabel.red, .yellow, .green, .blue], id: \.self) { lbl in
                                Button { s.setColorLabel(lbl, for: cur.id) } label: {
                                    Circle()
                                        .fill(bridgeSwiftUIColor(lbl))
                                        .frame(width: 11, height: 11)
                                        .overlay(Circle().stroke(cur.colorLabel == lbl ? .white : .clear, lineWidth: 1.5))
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Divider().frame(height: 16).background(.white.opacity(0.25))

                        Button {
                            session.quickReviewZoomed.toggle()
                            if session.quickReviewZoomed {
                                s.ensureCurrentSourceLoadedIfDeferred()
                            } else {
                                panOffset = .zero; panStart = .zero
                            }
                        } label: {
                            Text(session.quickReviewZoomed ? "100% (Z)" : L10n.tr("适合 (Z)"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(session.quickReviewZoomed ? WorkspaceTokens.accent : .white)
                        }
                        .buttonStyle(.plain)

                        Button {
                            session.quickReviewActive = false
                            session.mode = .edit
                            s.canvasDisplayMode = .single
                        } label: {
                            Label(L10n.tr("进入编辑 (E)"), systemImage: "slider.horizontal.3")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(WorkspaceTokens.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 24)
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

private enum BridgeRenameScope: String, CaseIterable, Identifiable {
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

    private var targetItems: [PhotoItem] {
        let raw: [PhotoItem]
        switch scope {
        case .selected:
            raw = s.selectedPhotos.isEmpty ? (s.current.map { [$0] } ?? []) : s.items.filter { s.selectedPhotos.contains($0.id) }
        case .filtered:
            raw = s.visiblePhotoIndices.compactMap { s.items.indices.contains($0) ? s.items[$0] : nil }
        case .all:
            raw = s.items
        }
        var seen = Set<String>()
        return raw.filter { !$0.isVirtualCopy && seen.insert($0.url.standardizedFileURL.path).inserted }
    }

    private var previewRows: [BatchRenamePreviewRow] {
        BatchRenameEngine.preview(items: targetItems, config: config)
    }

    private var conflictCount: Int {
        previewRows.filter(\.hasConflict).count
    }

    var body: some View {
        let rows = previewRows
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
                Picker("", selection: $scope) {
                    ForEach(BridgeRenameScope.allCases) { item in
                        Text(L10n.tr(item.title)).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                HStack(spacing: 8) {
                    Text(L10n.tr("文件名模板"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    TextField("{日期}_{原名}_{序号}", text: $config.template)
                        .textFieldStyle(.roundedBorder)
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
                            .textFieldStyle(.roundedBorder)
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
            }

            WorkspaceFormSection(title: "重命名实时预览") {
                if rows.isEmpty {
                    Text(L10n.tr("没有可重命名的源图像文件"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(maxWidth: .infinity, minHeight: 120)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(rows) { row in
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
                                    if let conflict = row.conflictReason {
                                        Text(L10n.tr(conflict))
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(WorkspaceTokens.error)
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
                }
            }

            if conflictCount > 0 {
                Text("\(L10n.tr("存在")) \(conflictCount) \(L10n.tr("处命名冲突，请先调整模板或起始序号"))")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.error)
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
                    .buttonStyle(WorkspaceButtonStyle())
                Button(L10n.tr("执行重命名")) {
                    if s.applyBatchRename(rows: rows) { dismiss() }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(rows.isEmpty || conflictCount > 0 || s.syncRunning)
            }
        }
        .padding(20)
        .frame(width: 650)
        .workspaceGlassPanel()
        .onAppear {
            if s.selectedPhotos.isEmpty {
                scope = .filtered
            }
        }
    }
}

// MARK: - 整理移动 / 复制 Sheet

private enum BridgeOrganizeScope: String, CaseIterable, Identifiable {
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

    private var targetItems: [PhotoItem] {
        let raw: [PhotoItem]
        switch scope {
        case .selected:
            raw = s.selectedPhotos.isEmpty ? (s.current.map { [$0] } ?? []) : s.items.filter { s.selectedPhotos.contains($0.id) }
        case .picked:
            raw = s.items.filter { $0.picked }
        case .filtered:
            raw = s.visiblePhotoIndices.compactMap { s.items.indices.contains($0) ? s.items[$0] : nil }
        case .all:
            raw = s.items
        }
        var seen = Set<String>()
        var result: [PhotoItem] = []
        for it in raw where !it.isVirtualCopy {
            let p = it.url.standardizedFileURL.path
            if seen.insert(p).inserted { result.append(it) }
        }
        return result
    }

    private var resolvedDestination: URL {
        let trimmed = subfolderName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
        if trimmed.isEmpty { return destinationFolder }
        return destinationFolder.appendingPathComponent(trimmed, isDirectory: true)
    }

    var body: some View {
        let itemsToOrganize = targetItems
        let onCard = s.isCurrentFolderOnCameraCard
        let effectiveOperation: OrganizeOperationKind = onCard ? .copy : operation

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "folder.badge.gearshape").foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("整理移动或复制文件")).font(.system(size: 17, weight: .semibold))
                Spacer()
                Text("\(itemsToOrganize.count) \(L10n.tr("个文件"))")
                    .font(.monospacedDigit(.system(size: 11.5))())
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            WorkspaceFormSection(title: "整理范围与方式") {
                Picker("", selection: $scope) {
                    ForEach(BridgeOrganizeScope.allCases) { item in
                        Text(L10n.tr(item.title)).tag(item)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)

                Picker("", selection: $operation) {
                    ForEach(OrganizeOperationKind.allCases, id: \.self) { kind in
                        Text(L10n.tr(kind.title)).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(onCard)

                if onCard {
                    Text(L10n.tr("当前处于存储卡目录，已锁定为仅复制（不改动原卡）"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.accent)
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
                        if panel.runModal() == .OK, let picked = panel.url {
                            destinationFolder = picked
                        }
                    }
                    .controlSize(.small)
                }

                HStack(spacing: 8) {
                    Text(L10n.tr("新建子文件夹"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    TextField(L10n.tr("可选（留空则直接放入所选目录）"), text: $subfolderName)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11.5))
                }
            }

            if let feedbackText {
                Text(feedbackText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.success)
            }

            HStack {
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }
                    .buttonStyle(WorkspaceButtonStyle())
                Button(L10n.tr(effectiveOperation == .copy ? "开始复制" : "开始移动")) {
                    if let res = s.runOrganizeGrouped(
                        items: itemsToOrganize,
                        to: resolvedDestination,
                        grouping: grouping,
                        operation: effectiveOperation,
                        conflictPolicy: conflictPolicy,
                        includeSidecars: includeSidecars
                    ) {
                        feedbackText = "\(L10n.tr("成功")) \(res.succeeded) · \(L10n.tr("跳过")) \(res.skipped) · \(L10n.tr("失败")) \(res.failed.count)"
                        if res.failed.isEmpty { dismiss() }
                    }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(itemsToOrganize.isEmpty || s.syncRunning)
            }
        }
        .padding(20)
        .frame(width: 580)
        .workspaceGlassPanel()
        .onAppear {
            if !s.selectedPhotos.isEmpty {
                scope = .selected
            } else if s.hasActivePhotoFilter {
                scope = .filtered
            } else if s.items.contains(where: \.picked) {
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
                _ = s.handleDropPhotos(to: targetURL, moveIfLocal: moveIfLocal)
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
                onOpenEdit()
            }
            Divider()
        }

        Menu(L10n.tr("使用预设快速导出")) {
            let presets = s.loadExportPresets()
            ForEach(presets) { preset in
                Button(L10n.tr(preset.name)) {
                    s.promptAndQuickExport(preset: preset, anchorPhotoID: item.id)
                }
            }
            Divider()
            Button(L10n.tr("管理导出预设…")) {
                if !s.selectedPhotos.contains(item.id) { s.select(index) }
                s.showBatch = true
            }
        }
        .disabled(s.exportRunning || s.batchRunning || s.syncRunning)

        Button(L10n.tr("复制到文件夹…")) {
            s.promptAndCopyToFolder(anchorPhotoID: item.id)
        }
        .disabled(item.isVirtualCopy || s.syncRunning)

        Button(L10n.tr("整理 / 按星级分目录…")) {
            if !s.selectedPhotos.contains(item.id) { s.select(index) }
            s.showOrganizeFiles = true
        }
        .disabled(item.isVirtualCopy || s.syncRunning)

        Button(L10n.tr("在访达中显示")) {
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
