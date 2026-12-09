import SwiftUI
import AppKit

struct CardImportSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var selectedSourceURL: URL? = nil
    @State private var scanGeneration: Int = 0
    @State private var indexTask: Task<Void, Never>? = nil
    @State private var scanTask: Task<Void, Never>? = nil
    @State private var activeScanPath: String? = nil
    @State private var indexingDates = false
    @State private var dateIndex: CardDateIndex? = nil
    @State private var selectedDays: Set<String> = []
    @State private var scannedByDay: [String: [CardImportCandidate]] = [:]
    @State private var scannedDaysComplete: Set<String> = []
    @State private var collapsedDays: Set<String> = []
    @State private var rawCandidates: [CardImportCandidate] = []
    @State private var scanCompleted: Int = 0
    @State private var scanTotal: Int = 0
    @State private var scanning = false
    @State private var candidates: [CardImportCandidate] = []
    @State private var selectedURLs: Set<URL> = []

    @State private var filterMode: CardImportFilterMode = .all
    @State private var exactRatings: Set<Int> = []
    @State private var minRating: Int = 0
    @State private var formatFilter: CardImportFormatFilter = .all
    @State private var syncPairedRatings: Bool = true

    @State private var destinationRoot: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Phos", isDirectory: true)
    @State private var subfolderPolicy: CardImportSubfolderPolicy = .byCaptureDate
    @State private var customSubfolder: String = ""
    @State private var skipExistingDuplicates: Bool = true
    @State private var unlockProtectedCopies: Bool = true
    @State private var writePhosSidecarForRatings: Bool = true
    @State private var markProtectedAsPicked: Bool = true
    @State private var openFolderAfterImport: Bool = true
    @State private var ejectCardAfterImport: Bool = false

    @State private var importing = false
    @State private var progressCompleted = 0
    @State private var progressTotal = 0
    @State private var progressFileName = ""
    @State private var statusFeedback: String? = nil

    private var activeCardVolume: CameraCardVolume? {
        guard let src = selectedSourceURL?.standardizedFileURL.path else { return nil }
        return s.detectedCameraCards.first { card in
            src == card.scanRootURL.standardizedFileURL.path || src == card.volumeURL.standardizedFileURL.path || src.hasPrefix(card.volumeURL.standardizedFileURL.path + "/")
        }
    }

    private var filteredCandidates: [CardImportCandidate] {
        candidates.filter { item in
            switch filterMode {
            case .all: break
            case .starredOnly:
                if item.rating <= 0 { return false }
            case .starredOrProtected:
                if item.rating <= 0 && !item.isCameraProtected { return false }
            case .protectedOnly:
                if !item.isCameraProtected { return false }
            }
            if !exactRatings.isEmpty {
                if !exactRatings.contains(item.rating) {
                    return false
                }
            } else if minRating > 0 && item.rating < minRating {
                return false
            }
            switch formatFilter {
            case .all: break
            case .rawOnly:
                if item.fileFormat != "RAW" { return false }
            case .jpegHeifOnly:
                if item.fileFormat != "JPEG" && item.fileFormat != "HEIF" { return false }
            }
            return true
        }
    }

    private var checkedCandidates: [CardImportCandidate] {
        filteredCandidates.filter { selectedURLs.contains($0.url) }
    }

    private var exactRatingCounts: [Int: Int] {
        var counts: [Int: Int] = [0: 0, 1: 0, 2: 0, 3: 0, 4: 0, 5: 0]
        for c in candidates {
            counts[min(max(c.rating, 0), 5), default: 0] += 1
        }
        return counts
    }

    private var starredTotalCount: Int {
        candidates.filter { $0.rating > 0 }.count
    }

    private var protectedTotalCount: Int {
        candidates.filter(\.isCameraProtected).count
    }

    private struct CandidateDayGroup: Identifiable {
        var id: String { day }
        let day: String
        let items: [CardImportCandidate]
    }

    private func groupCandidatesByDay(_ items: [CardImportCandidate]) -> [CandidateDayGroup] {
        var buckets: [String: [CardImportCandidate]] = [:]
        for item in items {
            buckets[item.captureDay, default: []].append(item)
        }
        let sortedDays = buckets.keys.sorted { lhs, rhs in
            if lhs == "未归档日期" { return false }
            if rhs == "未归档日期" { return true }
            return lhs > rhs
        }
        return sortedDays.compactMap { day in
            guard let list = buckets[day], !list.isEmpty else { return nil }
            return CandidateDayGroup(day: day, items: list)
        }
    }

    var body: some View {
        let visible = filteredCandidates
        let checked = checkedCandidates

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "sdcard.fill")
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("从相机存储卡导入"))
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                if indexingDates {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在按日期分组…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else if scanning {
                    ProgressView().controlSize(.small)
                    Text(scanTotal > 0 ? "\(L10n.tr("正在扫描存储卡与机内星标…")) \(scanCompleted)/\(scanTotal)" : L10n.tr("正在扫描存储卡与机内星标…"))
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else {
                    Text("\(L10n.tr("共")) \(candidates.count) · ★ \(starredTotalCount) · 🔒 \(protectedTotalCount)")
                        .font(.monospacedDigit(.system(size: 11.5))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }

            ScrollView {
                VStack(spacing: 10) {
                    sourceSection
                    dateFolderSection
                    filterSection
                    candidateListSection(visible: visible, checkedCount: checked.count)
                    destinationSection
                }
                .padding(1)
            }
            .frame(maxHeight: 540)

            Divider()

            if importing {
                HStack(spacing: 8) {
                    ProgressView(value: Double(progressCompleted), total: Double(max(1, progressTotal)))
                    Text("\(progressCompleted)/\(progressTotal) \(progressFileName)")
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                }
            } else if let statusFeedback {
                Text(statusFeedback)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.success)
            }

            HStack {
                Spacer()
                Button(L10n.tr("取消")) {
                    dismiss()
                }
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(importing)

                Button("\(L10n.tr("开始导入")) (\(checked.count))") {
                    startImport(checked: checked)
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
                .disabled(importing || indexingDates || scanning || checked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 720)
        .workspaceGlassPanel()
        .onAppear {
            s.refreshCameraCards()
            if selectedSourceURL == nil {
                selectedSourceURL = s.activeCardImportSource ?? s.detectedCameraCards.first?.scanRootURL
            }
            if !s.detectedCameraCards.contains(where: { $0.volumeURL == selectedSourceURL }), s.detectedCameraCards.isEmpty, selectedSourceURL == nil {
                statusFeedback = L10n.tr("未检测到相机存储卡，可点击下方按钮手动选择读卡器目录。")
            }
            if let root = selectedSourceURL {
                triggerScan(for: root)
            }
        }
        .onChange(of: selectedSourceURL) { _, newURL in
            triggerScan(for: newURL)
        }
        .onChange(of: syncPairedRatings) { _, _ in
            rebuildCandidatesFromSelectedDays()
        }
        .onDisappear {
            indexTask?.cancel()
            indexTask = nil
            scanTask?.cancel()
            scanTask = nil
        }
    }

    private var sourceSection: some View {
        WorkspaceFormSection(title: "存储卡与照片来源") {
            if !s.detectedCameraCards.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(s.detectedCameraCards) { card in
                            let isSelected = selectedSourceURL?.standardizedFileURL.path == card.scanRootURL.standardizedFileURL.path
                            Button {
                                selectedSourceURL = card.scanRootURL
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: card.hasDCIM ? "sdcard.fill" : "externaldrive.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(isSelected ? WorkspaceTokens.accent : .secondary)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 4) {
                                            Text(card.name)
                                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                                .lineLimit(1)
                                            if let brand = card.brandHint {
                                                Text(brand)
                                                    .font(.system(size: 9, weight: .bold))
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1)
                                                    .background(WorkspaceTokens.accent.opacity(0.22), in: Capsule())
                                            }
                                            if card.isReadOnly {
                                                Image(systemName: "lock.fill")
                                                    .font(.system(size: 9))
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text("\(BridgeFolderStore.formatFileSize(card.availableBytes)) / \(BridgeFolderStore.formatFileSize(card.totalBytes))")
                                            .font(.monospacedDigit(.system(size: 9.5))())
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(isSelected ? WorkspaceTokens.accent.opacity(0.18) : Color.primary.opacity(0.05))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(isSelected ? WorkspaceTokens.accent : Color.clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                Text(selectedSourceURL?.path ?? L10n.tr("尚未选择存储卡或目录"))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(L10n.tr("刷新读卡器")) {
                    s.refreshCameraCards()
                    if selectedSourceURL == nil {
                        selectedSourceURL = s.detectedCameraCards.first?.scanRootURL
                    } else {
                        triggerScan(for: selectedSourceURL, force: true)
                    }
                }
                .controlSize(.small)

                Button(L10n.tr("选择读卡器或文件夹…")) {
                    let panel = WorkspaceWindowModel.makeFolderPanel(directory: selectedSourceURL)
                    if panel.runModal() == .OK, let url = panel.url {
                        selectedSourceURL = url
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var dateFolderSection: some View {
        WorkspaceFormSection(title: "按日期选择文件夹") {
            HStack(spacing: 8) {
                if let dateIndex {
                    Text("\(L10n.tr("共")) \(dateIndex.dateFolders.count) \(L10n.tr("个日期")) · \(dateIndex.totalPhotoCount) \(L10n.tr("张")) · \(BridgeFolderStore.formatFileSize(dateIndex.totalBytes))")
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else if indexingDates {
                    Text(L10n.tr("正在按日期分组…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer()
                Button(L10n.tr("仅最新一天")) {
                    selectLatestDayOnly()
                }
                .controlSize(.mini)
                .disabled((dateIndex?.dateFolders.isEmpty ?? true))

                Button(L10n.tr("全部日期")) {
                    selectAllDays()
                }
                .controlSize(.mini)
                .disabled((dateIndex?.dateFolders.isEmpty ?? true))
            }

            if indexingDates {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在按日期分组…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 54)
            } else if let dateIndex, !dateIndex.dateFolders.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(dateIndex.dateFolders) { folder in
                            dateFolderRow(folder)
                        }
                    }
                }
                .frame(maxHeight: 116)
            }
        }
    }

    private func dateFolderRow(_ folder: CardDateFolder) -> some View {
        let isSelected = selectedDays.contains(folder.day)
        let isCached = scannedDaysComplete.contains(folder.day)
        return HStack(spacing: 8) {
            Button {
                toggleDaySelection(folder.day)
            } label: {
                Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? WorkspaceTokens.accent : .secondary)
            }
            .buttonStyle(.plain)

            Button {
                selectSingleDay(folder.day)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "folder.fill" : "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(isSelected ? WorkspaceTokens.accent : .secondary)
                    Text(L10n.tr(folder.day))
                        .font(.monospacedDigit(.system(size: 11.5, weight: isSelected ? .semibold : .regular))())
                        .foregroundStyle(isSelected ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                    Spacer()
                    if folder.protectedCount > 0 {
                        HStack(spacing: 2) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                            Text("\(folder.protectedCount)")
                                .font(.monospacedDigit(.system(size: 10))())
                        }
                        .foregroundStyle(WorkspaceTokens.accent)
                    }
                    if isCached {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(WorkspaceTokens.success)
                    }
                    Text("\(folder.photoCount) \(L10n.tr("张"))")
                        .font(.monospacedDigit(.system(size: 10.5))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 56, alignment: .trailing)
                    Text(BridgeFolderStore.formatFileSize(folder.totalBytes))
                        .font(.monospacedDigit(.system(size: 10))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 60, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? WorkspaceTokens.accent.opacity(0.14) : Color.primary.opacity(0.03))
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var filterSection: some View {
        WorkspaceFormSection(title: "导入筛选与机内星标") {
            Picker("", selection: $filterMode) {
                ForEach(CardImportFilterMode.allCases, id: \.self) { mode in
                    Text(L10n.tr(mode.title)).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            HStack(spacing: 12) {
                Picker(L10n.tr("最低星级"), selection: $minRating) {
                    Text(L10n.tr("所有星级")).tag(0)
                    ForEach(1...5, id: \.self) { r in
                        Text("\(r) ★ +").tag(r)
                    }
                }
                .frame(width: 155)
                .disabled(!exactRatings.isEmpty)

                Picker(L10n.tr("格式"), selection: $formatFilter) {
                    ForEach(CardImportFormatFilter.allCases, id: \.self) { fmt in
                        Text(L10n.tr(fmt.title)).tag(fmt)
                    }
                }
                .frame(width: 165)

                Toggle(isOn: $syncPairedRatings) {
                    Text(L10n.tr("RAW+JPG/HIF 星标联动"))
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                Spacer()
            }

            HStack(spacing: 5) {
                Text(L10n.tr("精确多选星级"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                ForEach([0, 1, 2, 3, 4, 5], id: \.self) { r in
                    let active = exactRatings.contains(r)
                    let cnt = exactRatingCounts[r] ?? 0
                    Button {
                        if active { exactRatings.remove(r) }
                        else { exactRatings.insert(r) }
                    } label: {
                        Text(r == 0 ? "\(L10n.tr("无星")) (\(cnt))" : "\(r)★ (\(cnt))")
                            .font(.monospacedDigit(.system(size: 10.5, weight: active ? .semibold : .regular))())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(active ? WorkspaceTokens.accent.opacity(0.22) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .stroke(active ? WorkspaceTokens.accent.opacity(0.7) : Color.clear, lineWidth: 0.8)
                            )
                    }
                    .buttonStyle(.plain)
                }
                if !exactRatings.isEmpty {
                    Button(L10n.tr("清除")) {
                        exactRatings.removeAll()
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .buttonStyle(.plain)
                }
                Spacer()
            }
        }
    }

    private func candidateListSection(visible: [CardImportCandidate], checkedCount: Int) -> some View {
        let dayGroups = groupCandidatesByDay(visible)
        return WorkspaceFormSection(title: "待导入照片预览") {
            HStack(spacing: 8) {
                Text("\(L10n.tr("匹配")) \(visible.count) · \(L10n.tr("已勾选")) \(checkedCount)")
                    .font(.monospacedDigit(.system(size: 11))())
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr("全选匹配项")) {
                    for c in visible { selectedURLs.insert(c.url) }
                }
                .controlSize(.mini)
                .disabled(visible.isEmpty)

                Button(L10n.tr("全不选")) {
                    for c in visible { selectedURLs.remove(c.url) }
                }
                .controlSize(.mini)
                .disabled(visible.isEmpty)
            }

            if selectedDays.isEmpty && !indexingDates {
                Text(L10n.tr("未选择日期文件夹"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else if visible.isEmpty {
                Text(L10n.tr((indexingDates || scanning) ? "正在读取存储卡内嵌 EXIF/XMP 星标…" : "当前筛选条件下没有符合的照片"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 150)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(dayGroups) { group in
                            candidateDayGroupView(group)
                        }
                    }
                }
                .frame(height: 170)
            }
        }
    }

    private func candidateDayGroupView(_ group: CandidateDayGroup) -> some View {
        let isCollapsed = collapsedDays.contains(group.day)
        let starCount = group.items.filter { $0.rating > 0 }.count
        let protCount = group.items.filter(\.isCameraProtected).count
        let allChecked = group.items.allSatisfy { selectedURLs.contains($0.url) }

        return VStack(spacing: 3) {
            HStack(spacing: 6) {
                Button {
                    if isCollapsed { collapsedDays.remove(group.day) }
                    else { collapsedDays.insert(group.day) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceTokens.accent)
                        Text(L10n.tr(group.day))
                            .font(.monospacedDigit(.system(size: 11, weight: .semibold))())
                        Text("\(group.items.count) \(L10n.tr("张"))")
                            .font(.monospacedDigit(.system(size: 10))())
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        if starCount > 0 {
                            Text("★ \(starCount)")
                                .font(.monospacedDigit(.system(size: 10))())
                                .foregroundStyle(WorkspaceTokens.accent)
                        }
                        if protCount > 0 {
                            Text("🔒 \(protCount)")
                                .font(.monospacedDigit(.system(size: 10))())
                                .foregroundStyle(WorkspaceTokens.accent)
                        }
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                Button(L10n.tr(allChecked ? "取消当天" : "全选当天")) {
                    if allChecked {
                        for item in group.items { selectedURLs.remove(item.url) }
                    } else {
                        for item in group.items { selectedURLs.insert(item.url) }
                    }
                }
                .controlSize(.mini)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.06)))

            if !isCollapsed {
                ForEach(group.items) { item in
                    candidatePhotoRow(item)
                }
            }
        }
    }

    private func candidatePhotoRow(_ item: CardImportCandidate) -> some View {
        let isChecked = selectedURLs.contains(item.url)
        return HStack(spacing: 8) {
            Button {
                if isChecked { selectedURLs.remove(item.url) }
                else { selectedURLs.insert(item.url) }
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .font(.system(size: 13))
                    .foregroundStyle(isChecked ? WorkspaceTokens.accent : .secondary)
            }
            .buttonStyle(.plain)

            Text(item.fileName)
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)

            if item.isCameraProtected {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .help(L10n.tr("机内保护锁定"))
            }

            if item.rating > 0 {
                Text(String(repeating: "★", count: item.rating))
                    .font(.system(size: 10))
                    .foregroundStyle(WorkspaceTokens.accent)
            }

            Text(item.fileFormat)
                .font(.system(size: 9.5, weight: .semibold))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(Color.primary.opacity(0.08), in: Capsule())

            Text(item.captureDay)
                .font(.monospacedDigit(.system(size: 10))())
                .foregroundStyle(WorkspaceTokens.secondaryText)

            Text(BridgeFolderStore.formatFileSize(item.fileSize))
                .font(.monospacedDigit(.system(size: 10))())
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .frame(width: 58, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.03)))
    }

    private var destinationSection: some View {
        WorkspaceFormSection(title: "本机保存目录与导入选项") {
            HStack(spacing: 8) {
                Text(destinationRoot.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button(L10n.tr("选择文件夹…")) {
                    let panel = WorkspaceWindowModel.makeFolderPanel(directory: destinationRoot)
                    panel.canCreateDirectories = true
                    if panel.runModal() == .OK, let url = panel.url {
                        destinationRoot = url
                    }
                }
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                Picker(L10n.tr("子目录规则"), selection: $subfolderPolicy) {
                    ForEach(CardImportSubfolderPolicy.allCases, id: \.self) { pol in
                        Text(L10n.tr(pol.title)).tag(pol)
                    }
                }
                .frame(minWidth: 260, maxWidth: 330)

                TextField(L10n.tr("自定义子目录（可选）"), text: $customSubfolder)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.tr("跳过同名同大小的重复文件"), isOn: $skipExistingDuplicates)
                    Toggle(L10n.tr("解除副本只读保护锁（不动原卡）"), isOn: $unlockProtectedCopies)
                    Toggle(L10n.tr("导入时将机内保护标为精选"), isOn: $markProtectedAsPicked)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.tr("保留机内评级并写入 Phos 旁档"), isOn: $writePhosSidecarForRatings)
                    Toggle(L10n.tr("导入后自动在 Phos 打开目录"), isOn: $openFolderAfterImport)
                    Toggle(L10n.tr("导入完成安全推出存储卡"), isOn: $ejectCardAfterImport)
                        .disabled(activeCardVolume == nil)
                }
            }
            .font(.system(size: 11))
        }
    }

    private func triggerScan(for root: URL?, force: Bool = false) {
        guard let root else {
            indexTask?.cancel()
            indexTask = nil
            scanTask?.cancel()
            scanTask = nil
            activeScanPath = nil
            indexingDates = false
            dateIndex = nil
            selectedDays = []
            scannedByDay = [:]
            scannedDaysComplete = []
            collapsedDays = []
            rawCandidates = []
            candidates = []
            selectedURLs = []
            scanCompleted = 0
            scanTotal = 0
            scanning = false
            return
        }

        let path = root.standardizedFileURL.path
        if !force && activeScanPath == path && (indexingDates || dateIndex != nil) {
            return
        }

        indexTask?.cancel()
        scanTask?.cancel()
        scanTask = nil
        scanGeneration &+= 1
        let gen = scanGeneration

        activeScanPath = path
        indexingDates = true
        dateIndex = nil
        selectedDays = []
        scannedByDay = [:]
        scannedDaysComplete = []
        collapsedDays = []
        rawCandidates = []
        candidates = []
        selectedURLs = []
        scanCompleted = 0
        scanTotal = 0
        scanning = false
        statusFeedback = nil

        indexTask = Task {
            let idx = await Task.detached(priority: .userInitiated) {
                CardDirectoryScanner.scanDateIndex(rootURL: root, recursive: true)
            }.value

            await MainActor.run {
                guard gen == scanGeneration, !Task.isCancelled else { return }
                indexingDates = false
                dateIndex = idx
                guard let idx else { return }

                let initialDays: Set<String>
                if let wanted = s.activeCardImportDay {
                    s.activeCardImportDay = nil
                    if idx.dateFolders.contains(where: { $0.day == wanted }) {
                        initialDays = [wanted]
                    } else if let latest = idx.dateFolders.first {
                        initialDays = [latest.day]
                    } else {
                        initialDays = []
                    }
                } else if let latest = idx.dateFolders.first {
                    initialDays = [latest.day]
                } else {
                    initialDays = []
                }
                selectedDays = initialDays

                for folder in idx.dateFolders where initialDays.contains(folder.day) {
                    if scannedByDay[folder.day] == nil {
                        scannedByDay[folder.day] = folder.files.map {
                            CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                        }
                    }
                    for f in folder.files {
                        selectedURLs.insert(f.url)
                    }
                }
                rebuildCandidatesFromSelectedDays()
                scanSelectedDaysIfNeeded()
            }
        }
    }

    private func toggleDaySelection(_ day: String) {
        guard let idx = dateIndex else { return }
        if selectedDays.contains(day) {
            selectedDays.remove(day)
            if let folder = idx.dateFolders.first(where: { $0.day == day }) {
                for f in folder.files { selectedURLs.remove(f.url) }
            }
        } else {
            selectedDays.insert(day)
            if let folder = idx.dateFolders.first(where: { $0.day == day }) {
                if scannedByDay[day] == nil {
                    scannedByDay[day] = folder.files.map {
                        CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                    }
                }
                for f in folder.files { selectedURLs.insert(f.url) }
            }
        }
        rebuildCandidatesFromSelectedDays()
        scanSelectedDaysIfNeeded()
    }

    private func selectSingleDay(_ day: String) {
        guard let idx = dateIndex, selectedDays != [day] else { return }
        selectedDays = [day]
        selectedURLs = []
        if let folder = idx.dateFolders.first(where: { $0.day == day }) {
            if scannedByDay[day] == nil {
                scannedByDay[day] = folder.files.map {
                    CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                }
            }
            for f in folder.files { selectedURLs.insert(f.url) }
        }
        rebuildCandidatesFromSelectedDays()
        scanSelectedDaysIfNeeded()
    }

    private func selectLatestDayOnly() {
        guard let latest = dateIndex?.dateFolders.first else { return }
        selectSingleDay(latest.day)
    }

    private func selectAllDays() {
        guard let idx = dateIndex else { return }
        for folder in idx.dateFolders {
            let wasSelected = selectedDays.contains(folder.day)
            selectedDays.insert(folder.day)
            if scannedByDay[folder.day] == nil {
                scannedByDay[folder.day] = folder.files.map {
                    CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                }
            }
            if !wasSelected {
                for f in folder.files { selectedURLs.insert(f.url) }
            }
        }
        rebuildCandidatesFromSelectedDays()
        scanSelectedDaysIfNeeded()
    }

    private func scanSelectedDaysIfNeeded() {
        guard let idx = dateIndex else { return }
        let pendingFolders = idx.dateFolders.filter { selectedDays.contains($0.day) && !scannedDaysComplete.contains($0.day) }

        scanTask?.cancel()
        scanTask = nil

        guard !pendingFolders.isEmpty else {
            scanning = false
            scanCompleted = 0
            scanTotal = 0
            rebuildCandidatesFromSelectedDays()
            return
        }

        let gen = scanGeneration
        let totalToScan = pendingFolders.reduce(0) { $0 + $1.files.count }
        scanning = true
        scanCompleted = 0
        scanTotal = totalToScan

        scanTask = Task {
            var completedBefore = 0
            for dayFolder in pendingFolders {
                if Task.isCancelled { return }
                let baseDone = completedBefore
                let folderRes = await CardImportEngine.scanEntriesStreaming(
                    entries: dayFolder.files,
                    sidecarMap: idx.sidecarMap,
                    volumeReadOnly: idx.volumeReadOnly,
                    syncPairedRatings: false,
                    concurrency: 4
                ) { progress in
                    Task { @MainActor in
                        guard gen == scanGeneration else { return }
                        scannedByDay[dayFolder.day] = progress.rawCandidates
                        scanCompleted = min(totalToScan, baseDone + progress.completed)
                        scanTotal = totalToScan
                        rebuildCandidatesFromSelectedDays()
                    }
                }
                if Task.isCancelled { return }
                await MainActor.run {
                    guard gen == scanGeneration, !Task.isCancelled else { return }
                    scannedByDay[dayFolder.day] = folderRes
                    scannedDaysComplete.insert(dayFolder.day)
                    rebuildCandidatesFromSelectedDays()
                }
                completedBefore += dayFolder.files.count
            }

            await MainActor.run {
                guard gen == scanGeneration, !Task.isCancelled else { return }
                scanning = false
                rebuildCandidatesFromSelectedDays()
            }
        }
    }

    private func rebuildCandidatesFromSelectedDays() {
        guard let idx = dateIndex else {
            rawCandidates = []
            candidates = []
            return
        }
        var combined: [CardImportCandidate] = []
        for folder in idx.dateFolders where selectedDays.contains(folder.day) {
            if let list = scannedByDay[folder.day] {
                combined.append(contentsOf: list)
            } else {
                combined.append(contentsOf: folder.files.map {
                    CardImportEngine.makePlaceholderCandidate(from: $0, volumeReadOnly: idx.volumeReadOnly)
                })
            }
        }
        rawCandidates = combined
        var next = combined
        if syncPairedRatings && !next.isEmpty {
            CardImportEngine.applyPairedRawJpgRatings(&next)
        }
        candidates = next
    }

    private func startImport(checked: [CardImportCandidate]) {
        guard !checked.isEmpty else { return }
        importing = true
        progressCompleted = 0
        progressTotal = checked.count
        progressFileName = checked.first?.fileName ?? ""
        statusFeedback = nil

        let options = CardImportOptions(
            destinationRoot: destinationRoot,
            subfolderPolicy: subfolderPolicy,
            customSubfolder: customSubfolder,
            skipExistingDuplicates: skipExistingDuplicates,
            unlockProtectedCopies: unlockProtectedCopies,
            writePhosSidecarForRatings: writePhosSidecarForRatings,
            markProtectedAsPicked: markProtectedAsPicked,
            syncPairedRawJpgRatings: syncPairedRatings,
            openFolderAfterImport: openFolderAfterImport,
            ejectCardAfterImport: ejectCardAfterImport
        )
        let syncXMP = s.autoSyncXMP
        let cardToEject = activeCardVolume

        Task.detached(priority: .userInitiated) {
            do {
                let res = try CardImportEngine.execute(
                    candidates: checked,
                    options: options,
                    autoSyncXMP: syncXMP
                ) { done, total, name in
                    Task { @MainActor in
                        progressCompleted = done
                        progressTotal = total
                        progressFileName = name
                    }
                }

                await MainActor.run {
                    importing = false
                    if options.openFolderAfterImport, let openTarget = res.firstDestinationFolder ?? res.importedURLs.first?.deletingLastPathComponent() {
                        s.includeSubfolders = false
                        s.openFolder(openTarget)
                    }
                    if options.ejectCardAfterImport, let cardToEject {
                        s.ejectCameraCard(cardToEject)
                    }
                    statusFeedback = "\(L10n.tr("已导入")) \(res.importedURLs.count) · \(L10n.tr("跳过重复")) \(res.skippedDuplicates) · \(L10n.tr("失败")) \(res.failed.count)"
                    s.status = statusFeedback ?? ""
                    if res.failed.isEmpty {
                        dismiss()
                    }
                }
            } catch {
                await MainActor.run {
                    importing = false
                    s.workflowError = "存储卡导入失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
