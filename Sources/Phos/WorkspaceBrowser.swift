import AppKit
import Combine
import SwiftUI

/// Both browser layouts and every navigation command share this single selection policy.
@MainActor
final class PhotoSelectionController {
    let state: AppState
    weak var window: NSWindow?
    private var anchor: UUID?
    init(state: AppState) { self.state = state }
    func finishEditing() {
        let finish = state.finishPendingPhotoEdit
        state.finishPendingPhotoEdit = nil; state.pendingPhotoEditID = nil; finish?()
        window?.makeFirstResponder(nil)
    }
    func activate(_ index: Int, modifiers: NSEvent.ModifierFlags = []) {
        guard state.items.indices.contains(index), !state.syncRunning else { return }
        let item = state.items[index]
        if modifiers.contains(.command) {
            toggleMultiSelection(at: index)
            return
        }
        let visible = state.visiblePhotoIndices
        if modifiers.contains(.shift), let end = visible.firstIndex(of: index) {
            let anchorID = anchor ?? state.current?.id
            let start = visible.firstIndex { state.items[$0].id == anchorID } ?? end
            let range = min(start, end)...max(start, end)
            state.selectedPhotos = Set(range.map { state.items[visible[$0]].id })
        } else {
            state.selectedPhotos = []
            anchor = item.id
        }
        finishEditing()
        state.select(index)
    }
    func navigate(_ delta: Int, extending: Bool = false) {
        let target = delta < 0 ? state.previousVisiblePhotoIndex : state.nextVisiblePhotoIndex
        if let target { activate(target, modifiers: extending ? [.shift] : []) }
    }
    func toggleMultiSelection(at index: Int) {
        guard state.items.indices.contains(index), !state.syncRunning else { return }
        let item = state.items[index]
        if state.selectedPhotos.contains(item.id) { state.selectedPhotos.remove(item.id) }
        else { state.selectedPhotos.insert(item.id) }
        anchor = item.id
    }
    func selectAllVisible() { state.selectedPhotos = Set(state.visiblePhotoIndices.map { state.items[$0].id }) }
    /// Native text fields consume arrows and rating digits themselves.
    @discardableResult func handleKey(_ event: NSEvent, firstResponder: NSResponder?) -> Bool {
        guard state.pendingPhotoEditID == nil, !(firstResponder is NSTextView), !(firstResponder is NSTextField), !(firstResponder is WorkspaceModeSegmentButton), !state.syncRunning,
              event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.keyCode {
        case 123, 126: navigate(-1, extending: event.modifierFlags.contains(.shift)); return true
        case 124, 125: navigate(1, extending: event.modifierFlags.contains(.shift)); return true
        default:
            if let text = event.charactersIgnoringModifiers, let rating = Int(text), (0...5).contains(rating), state.current != nil {
                finishEditing(); state.setRating(rating); return true
            }
            return false
        }
    }
}

struct WorkspaceBrowser: NSViewRepresentable {
    let model: WorkspaceWindowModel
    func makeNSView(context: Context) -> WorkspaceBrowserView { WorkspaceBrowserView(model: model) }
    func updateNSView(_ view: WorkspaceBrowserView, context: Context) {}
}

@MainActor
private final class WorkspacePhotoCheckBox: NSButton {
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
final class WorkspacePhotoCell: NSButton {
    let thumbnail = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let currentMark = NSImageView()
    private let selectBox = WorkspacePhotoCheckBox()
    private let colorDot = NSView()
    var perform: () -> Void = {}
    var toggleMulti: () -> Void = {}
    var buildContextMenu: (() -> NSMenu)?
    let film: Bool
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func menu(for event: NSEvent) -> NSMenu? { buildContextMenu?() }
    init(film: Bool) {
        self.film = film
        super.init(frame: .zero)
        isBordered = false; title = ""; focusRingType = .none
        wantsLayer = true; layer?.cornerRadius = 7
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.wantsLayer = true; thumbnail.layer?.cornerRadius = 4; thumbnail.layer?.masksToBounds = true
        colorDot.wantsLayer = true; colorDot.layer?.cornerRadius = 4; colorDot.isHidden = true
        name.font = .systemFont(ofSize: 11, weight: .medium); name.lineBreakMode = .byTruncatingMiddle
        detail.font = .systemFont(ofSize: 10); detail.textColor = .secondaryLabelColor
        currentMark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "当前照片")
        selectBox.isBordered = false; selectBox.title = ""; selectBox.imagePosition = .imageOnly
        selectBox.focusRingType = .none; selectBox.setButtonType(.momentaryChange)
        selectBox.wantsLayer = true; selectBox.layer?.cornerRadius = 5
        selectBox.target = self; selectBox.action = #selector(toggleSelection)
        for view in [thumbnail, colorDot, name, detail, currentMark, selectBox] { addSubview(view) }
        target = self; action = #selector(activate)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    @objc private func activate() { perform() }
    @objc private func toggleSelection() { toggleMulti() }
    func configure(_ item: PhotoItem, current: Bool, multi: Bool, failed: Bool) {
        let title = item.url.lastPathComponent
        name.stringValue = item.displayName
        detail.stringValue = item.url.pathExtension.uppercased()
            + (item.picked ? L10n.tr(" · 已标记") : "")
            + (item.rejected ? L10n.tr(" · 已淘汰") : "")
            + (item.isVirtualCopy ? L10n.tr(" · 虚拟副本") : "")
            + (failed ? L10n.tr(" · 无法预览") : "")
        thumbnail.image = item.thumb.map { NSImage(cgImage: $0, size: .zero) }
            ?? NSImage(systemSymbolName: failed ? "exclamationmark.triangle" : "photo", accessibilityDescription: failed ? "缩略图加载失败" : "缩略图加载中")
        thumbnail.contentTintColor = .tertiaryLabelColor
        thumbnail.alphaValue = item.rejected ? 0.42 : 1.0
        colorDot.isHidden = item.colorLabel == .none
        colorDot.layer?.backgroundColor = Self.nsColor(for: item.colorLabel).cgColor
        currentMark.isHidden = !current
        currentMark.contentTintColor = .rfGold
        let symbol = multi ? "checkmark.square.fill" : "square"
        let weight: NSFont.Weight = multi ? .semibold : (film ? .medium : .regular)
        selectBox.image = NSImage(systemSymbolName: symbol, accessibilityDescription: multi ? "已加入多选" : "选择用于同步")?
            .withSymbolConfiguration(.init(pointSize: film ? 12.5 : 13, weight: weight))
        if film {
            selectBox.contentTintColor = multi ? .rfGold : NSColor.white.withAlphaComponent(0.92)
            selectBox.layer?.backgroundColor = NSColor.black.withAlphaComponent(multi ? 0.65 : 0.34).cgColor
        } else {
            selectBox.contentTintColor = multi ? .rfGold : NSColor.secondaryLabelColor.withAlphaComponent(0.65)
            selectBox.layer?.backgroundColor = NSColor.clear.cgColor
        }
        selectBox.toolTip = L10n.tr(multi ? "已加入多选" : "选择用于同步")
        selectBox.setAccessibilityLabel(L10n.tr("选择用于同步：\(title)"))
        selectBox.setAccessibilityValue(multi ? 1 : 0)
        layer?.backgroundColor = (current ? NSColor.rfGold.withAlphaComponent(0.14) : multi ? NSColor.rfGold.withAlphaComponent(0.08) : .clear).cgColor
        layer?.borderColor = (current ? NSColor.rfGold.withAlphaComponent(0.55) : multi ? NSColor.rfGold.withAlphaComponent(0.32) : .clear).cgColor
        layer?.borderWidth = (current || multi) ? 1 : 0
        toolTip = item.url.path
        setAccessibilityLabel(title + (current ? L10n.tr("，当前照片") : "") + (multi ? L10n.tr("，已多选") : ""))
        setAccessibilityHelp(L10n.isEnglish ? "\(item.url.pathExtension.uppercased()), \(item.rating) stars\(item.picked ? ", flagged" : ""). Click the checkbox or Command-click to toggle selection; Shift-click to select a range." : "\(item.url.pathExtension.uppercased())，\(item.rating)星\(item.picked ? "，已标记" : "")。点击选择框或 Command 点击切换多选，Shift 选择范围。")
        needsLayout = true
    }
    private static func nsColor(for label: ColorLabel) -> NSColor {
        switch label {
        case .none: return .clear
        case .red: return .systemRed
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        }
    }
    override func layout() {
        super.layout()
        if film {
            thumbnail.frame = CGRect(x: 7, y: 4, width: bounds.width - 14, height: 50)
            selectBox.frame = CGRect(x: 9, y: 6, width: 20, height: 20)
            colorDot.frame = CGRect(x: bounds.width - 17, y: 44, width: 8, height: 8)
            name.alignment = .center; name.frame = CGRect(x: 4, y: 59, width: bounds.width - 8, height: 15)
            detail.isHidden = true
            currentMark.frame = CGRect(x: bounds.width - 19, y: 6, width: 12, height: 12)
        } else {
            selectBox.frame = CGRect(x: 4, y: 11, width: 22, height: 24)
            thumbnail.frame = CGRect(x: 28, y: 5, width: 46, height: 36)
            colorDot.frame = CGRect(x: 66, y: 5, width: 8, height: 8)
            name.frame = CGRect(x: 82, y: 7, width: max(20, bounds.width - 102), height: 16)
            detail.frame = CGRect(x: 82, y: 25, width: max(20, bounds.width - 90), height: 14)
            currentMark.frame = CGRect(x: bounds.width - 18, y: 16, width: 12, height: 12)
        }
    }
}

@MainActor
private final class WorkspacePhotoTable: NSTableView {
    override var acceptsFirstResponder: Bool { false }
}

@MainActor
private final class WorkspaceFilmDocument: NSView {
    weak var browser: WorkspaceBrowserView?
    private var cells: [Int: WorkspacePhotoCell] = [:]
    private var pool: [WorkspacePhotoCell] = []
    override var isFlipped: Bool { true }
    func refresh() {

        guard let browser else { return }
        let indices = browser.indices
        let visible = enclosingScrollView?.contentView.bounds ?? .zero
        let lo = max(0, Int(floor(visible.minX / 90)) - 1), hi = min(indices.count, Int(ceil(visible.maxX / 90)) + 1)
        let wanted = Set(lo..<max(lo, hi))
        for index in Array(cells.keys) where !wanted.contains(index) {
            if let cell = cells.removeValue(forKey: index) { cell.removeFromSuperview(); pool.append(cell) }
        }
        for row in wanted.sorted() {
            guard indices.indices.contains(row),
                  browser.model.state.items.indices.contains(indices[row]) else { continue }
            let cell: WorkspacePhotoCell
            if let existing = cells[row] { cell = existing }
            else { cell = pool.popLast() ?? WorkspacePhotoCell(film: true); cells[row] = cell; addSubview(cell) }
            cell.frame = CGRect(x: CGFloat(row) * 90 + 4, y: 2, width: 84, height: 80)
            browser.configure(cell, row: row)
        }
    }
    func clear() { for cell in cells.values { cell.removeFromSuperview(); pool.append(cell) }; cells.removeAll() }
}

@MainActor
final class WorkspaceBrowserView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let model: WorkspaceWindowModel
    private let heading = NSTextField(labelWithString: "照片")
    private let folder = NSTextField(labelWithString: "")
    private let search = NSSearchField()
    private let filter = NSPopUpButton(frame: .zero, pullsDown: true)
    private let listScroll = NSScrollView(), filmScroll = NSScrollView()
    private let table = WorkspacePhotoTable()
    private let film = WorkspaceFilmDocument()
    private let empty = NSTextField(wrappingLabelWithString: "打开文件夹开始选片")
    private let footer = NSTextField(labelWithString: "")
    private var stars: [NSButton] = []
    private let pick = WorkspaceToolButton("flag", "标记当前照片", action: {}), sync = WorkspaceToolButton("arrow.triangle.2.circlepath", "同步所选照片", action: {})
    private let dockButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private var observations: [AnyCancellable] = []
    private var scrollObservations: [NSObjectProtocol] = []
    private(set) var indices: [Int] = []
    private var lastCurrent: UUID?
    private var lastDock: ResolvedBrowserDock?
    private var lastDemand: Set<UUID> = []
    private var lastFilterState: String?
    private var lastDockState: String?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    init(model: WorkspaceWindowModel) {
        self.model = model
        super.init(frame: .zero)
        film.browser = self
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        folder.font = .systemFont(ofSize: 11); folder.textColor = .secondaryLabelColor; folder.lineBreakMode = .byTruncatingMiddle
        search.placeholderString = L10n.tr("搜索照片"); search.font = .systemFont(ofSize: 11); search.controlSize = .small; search.delegate = self
        search.setAccessibilityLabel(L10n.tr("搜索照片"))
        filter.isBordered = false; filter.imagePosition = .imageOnly; (filter.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        filter.setAccessibilityLabel(L10n.tr("筛选与选择操作"))
        table.headerView = nil; table.backgroundColor = .clear; table.rowHeight = 46; table.intercellSpacing = .zero
        table.selectionHighlightStyle = .none
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("photo")); column.resizingMask = .autoresizingMask
        table.addTableColumn(column); table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self; table.dataSource = self; table.setAccessibilityLabel(L10n.tr("照片列表"))
        for scroll in [listScroll, filmScroll] {
            scroll.drawsBackground = false; scroll.borderType = .noBorder
            scroll.contentView.postsBoundsChangedNotifications = true
            scrollObservations.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVisible() }
            })
        }
        listScroll.hasVerticalScroller = true; listScroll.autohidesScrollers = true; listScroll.documentView = table
        filmScroll.hasHorizontalScroller = true; filmScroll.autohidesScrollers = true; filmScroll.documentView = film
        filmScroll.setAccessibilityLabel(L10n.tr("胶片条"))
        empty.alignment = .center; empty.font = .systemFont(ofSize: 12); empty.textColor = .secondaryLabelColor
        footer.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular); footer.textColor = .secondaryLabelColor
        for value in 1...5 {
            let button = WorkspaceToolButton("star", "评分\(value)星", action: {})
            button.target = self; button.action = #selector(rate(_:))
            button.isBordered = false; button.tag = value; button.toolTip = L10n.tr("\(value)星，再点一次清除"); button.setAccessibilityLabel(L10n.tr("评分\(value)星"))
            stars.append(button); addSubview(button)
        }
        pick.image = NSImage(systemSymbolName: "flag", accessibilityDescription: "标记当前照片")
        pick.isBordered = false; pick.target = self; pick.action = #selector(togglePick); pick.toolTip = L10n.tr("标记当前照片"); pick.setAccessibilityLabel(L10n.tr("标记当前照片"))
        sync.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: "同步所选照片")
        sync.isBordered = false; sync.target = self; sync.action = #selector(synchronize); sync.toolTip = L10n.tr("同步所选照片"); sync.setAccessibilityLabel(L10n.tr("同步所选照片"))
        dockButton.isBordered = false; dockButton.imagePosition = .imageOnly
        (dockButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        dockButton.setAccessibilityLabel(L10n.tr("照片列表停靠位置与自动切换"))
        for view in [heading, folder, search, dockButton, filter, listScroll, filmScroll, empty, footer, pick, sync] { addSubview(view) }
        model.state.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &observations)
        model.session.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &observations)
        model.environment.objectWillChange.debounce(for: .milliseconds(1), scheduler: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &observations)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    deinit { for observer in scrollObservations { NotificationCenter.default.removeObserver(observer) } }
    func numberOfRows(in tableView: NSTableView) -> Int { indices.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("photo-row")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? WorkspacePhotoCell) ?? WorkspacePhotoCell(film: false)
        cell.identifier = id; configure(cell, row: row); return cell
    }
    fileprivate func configure(_ cell: WorkspacePhotoCell, row: Int) {
        guard indices.indices.contains(row), model.state.items.indices.contains(indices[row]) else { return }
        let index = indices[row], s = model.state, item = s.items[index]
        cell.configure(item, current: index == s.currentIndex, multi: s.selectedPhotos.contains(item.id), failed: s.thumbnailFailures.contains(item.id))
        cell.perform = { [weak self] in
            guard let self, let index = model.state.items.firstIndex(where: { $0.id == item.id }) else { return }
            model.selection.activate(index, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
            window?.makeFirstResponder(self)
        }
        cell.toggleMulti = { [weak self] in
            guard let self, let index = model.state.items.firstIndex(where: { $0.id == item.id }) else { return }
            model.selection.toggleMultiSelection(at: index)
            window?.makeFirstResponder(self)
        }
        cell.buildContextMenu = { [weak self] in
            let m = NSMenu()
            let vcItem = NSMenuItem(title: L10n.tr("创建虚拟副本"), action: #selector(self?.ctxCreateVirtualCopy(_:)), keyEquivalent: "")
            vcItem.target = self; vcItem.representedObject = item.id; m.addItem(vcItem)
            if item.isVirtualCopy {
                let renVC = NSMenuItem(title: L10n.tr("重命名虚拟副本…"), action: #selector(self?.ctxRenameVirtualCopy(_:)), keyEquivalent: "")
                renVC.target = self; renVC.representedObject = item.id; m.addItem(renVC)
                let delVC = NSMenuItem(title: L10n.tr("删除虚拟副本"), action: #selector(self?.ctxDeleteVirtualCopy(_:)), keyEquivalent: "")
                delVC.target = self; delVC.representedObject = item.id; m.addItem(delVC)
            }
            m.addItem(.separator())
            let cmpItem = NSMenuItem(title: L10n.tr("设为双图对比基准"), action: #selector(self?.ctxSetComparePrimary(_:)), keyEquivalent: "")
            cmpItem.target = self; cmpItem.representedObject = item.id; m.addItem(cmpItem)
            let refItem = NSMenuItem(title: L10n.tr("设为参考图"), action: #selector(self?.ctxSetReference(_:)), keyEquivalent: "")
            refItem.target = self; refItem.representedObject = item.id; m.addItem(refItem)
            let simItem = NSMenuItem(title: L10n.tr("找相似照片"), action: #selector(self?.ctxFindSimilar(_:)), keyEquivalent: "")
            simItem.target = self; simItem.representedObject = item.id; simItem.isEnabled = !item.isVirtualCopy; m.addItem(simItem)

            let colorSub = NSMenu(title: L10n.tr("颜色标签"))
            for lbl in ColorLabel.allCases {
                let ci = NSMenuItem(title: L10n.tr(lbl.label), action: #selector(self?.ctxSetColorLabel(_:)), keyEquivalent: "")
                ci.target = self
                ci.representedObject = ["id": item.id, "label": lbl.rawValue] as NSDictionary
                ci.state = item.colorLabel == lbl ? .on : .off
                colorSub.addItem(ci)
            }
            let colorItem = NSMenuItem(title: L10n.tr("颜色标签"), action: nil, keyEquivalent: "")
            colorItem.submenu = colorSub; m.addItem(colorItem)

            m.addItem(.separator())
            let selCount = self?.model.state.selectedPhotos.count ?? 0
            let exportTitle = selCount > 0 ? L10n.tr("导出所选 \(selCount) 张…") : L10n.tr("导出当前照片…")
            let exportItem = NSMenuItem(title: exportTitle, action: #selector(self?.ctxExportSelectedOrCurrent(_:)), keyEquivalent: "")
            exportItem.target = self; exportItem.representedObject = item.id; m.addItem(exportItem)

            let presetSub = NSMenu(title: L10n.tr("使用预设快速导出"))
            let presets = self?.model.state.loadExportPresets() ?? ExportPreset.builtins
            for preset in presets {
                let pi = NSMenuItem(title: L10n.tr(preset.name), action: #selector(self?.ctxQuickExportPreset(_:)), keyEquivalent: "")
                pi.target = self
                pi.representedObject = ["anchorID": item.id, "presetID": preset.id] as NSDictionary
                presetSub.addItem(pi)
            }
            let presetMenuItem = NSMenuItem(title: L10n.tr("使用预设快速导出"), action: nil, keyEquivalent: "")
            presetMenuItem.submenu = presetSub; m.addItem(presetMenuItem)

            let copyItem = NSMenuItem(title: L10n.tr("复制到文件夹…"), action: #selector(self?.ctxCopyToFolder(_:)), keyEquivalent: "")
            copyItem.target = self; copyItem.representedObject = item.id; copyItem.isEnabled = !item.isVirtualCopy; m.addItem(copyItem)

            let revealItem = NSMenuItem(title: L10n.tr("在访达中显示"), action: #selector(self?.ctxRevealInFinder(_:)), keyEquivalent: "")
            revealItem.target = self; revealItem.representedObject = item.id; m.addItem(revealItem)

            m.addItem(.separator())
            let xmpItem = NSMenuItem(title: L10n.tr("导出 XMP 旁档"), action: #selector(self?.ctxExportXMP(_:)), keyEquivalent: "")
            xmpItem.target = self; xmpItem.representedObject = item.id; m.addItem(xmpItem)
            let importXMPItem = NSMenuItem(title: L10n.tr("从 XMP 旁档读取"), action: #selector(self?.ctxImportXMP(_:)), keyEquivalent: "")
            importXMPItem.target = self; importXMPItem.representedObject = item.id; m.addItem(importXMPItem)
            return m
        }
    }
    func refresh() {
        search.placeholderString = L10n.tr("搜索照片"); search.setAccessibilityLabel(L10n.tr("搜索照片"))
        table.setAccessibilityLabel(L10n.tr("照片列表")); filmScroll.setAccessibilityLabel(L10n.tr("胶片条"))
        filter.setAccessibilityLabel(L10n.tr("筛选与选择操作"))
        (stars + [pick, sync]).compactMap { $0 as? WorkspaceToolButton }.forEach { $0.refreshLanguage() }
        for button in (stars + [pick, sync]).compactMap({ $0 as? WorkspaceToolButton }) {
            button.motionReduced = model.environment.accessibility.reduceMotion
        }
        let s = model.state, isFilm = model.session.resolvedDock == .bottom
        let next = s.visiblePhotoIndices
        let membershipChanged = next != indices
        if membershipChanged {
            indices = next; table.reloadData(); film.clear(); lastDemand = []
        } else {
            table.enumerateAvailableRowViews { [weak self] _, row in
                guard let self, let cell = table.view(atColumn: 0, row: row, makeIfNecessary: false) as? WorkspacePhotoCell else { return }
                configure(cell, row: row)
            }
        }
        heading.stringValue = isFilm ? (s.folder?.lastPathComponent ?? L10n.tr("照片")) : L10n.tr("照片")
        folder.stringValue = (s.folder?.lastPathComponent ?? L10n.tr("尚未打开文件夹")) + " · " + L10n.tr("\(indices.count)张")
        folder.toolTip = s.folder?.path; heading.toolTip = s.folder?.path
        if search.stringValue != s.searchText { search.stringValue = s.searchText }
        let position = s.visiblePhotoPosition.map { "\($0) / \(indices.count)" } ?? (s.current == nil ? "\(indices.count)张" : "当前照片已被筛选隐藏")
        footer.stringValue = L10n.tr(s.selectedPhotos.isEmpty ? position : "已选 \(s.selectedPhotos.count) · \(position)")
        empty.stringValue = L10n.tr(s.folderLoading ? "正在读取文件夹…" : s.folderFailure ?? (s.items.isEmpty ? (s.folder == nil ? "打开文件夹开始选片" : "文件夹里没有支持的图像") : "没有符合筛选条件的照片"))
        empty.isHidden = !indices.isEmpty
        for button in stars {
            button.isEnabled = s.current != nil && !s.syncRunning
            button.image = NSImage(systemSymbolName: (s.current?.rating ?? 0) >= button.tag ? "star.fill" : "star", accessibilityDescription: "评分\(button.tag)星")
            button.contentTintColor = (s.current?.rating ?? 0) >= button.tag ? .rfGold : .secondaryLabelColor
        }
        pick.isEnabled = s.current != nil && !s.syncRunning; pick.contentTintColor = s.current?.picked == true ? .rfGold : .secondaryLabelColor
        pick.image = NSImage(systemSymbolName: s.current?.picked == true ? "flag.fill" : "flag", accessibilityDescription: "标记当前照片")
        sync.isEnabled = model.enabled(.sync)
        sync.contentTintColor = (!s.selectedPhotos.isEmpty && sync.isEnabled) ? .rfGold : .secondaryLabelColor
        listScroll.isHidden = isFilm; filmScroll.isHidden = !isFilm
        let changed = membershipChanged || lastCurrent != s.current?.id || lastDock != model.session.resolvedDock
        lastCurrent = s.current?.id; lastDock = model.session.resolvedDock
        updateFilter()
        updateDockControl()
        if membershipChanged || changed { needsLayout = true; layoutSubtreeIfNeeded() }
        if changed, let row = indices.firstIndex(of: s.currentIndex) {
            if isFilm { film.scrollToVisible(CGRect(x: CGFloat(row) * 90, y: 0, width: 90, height: 80)) }
            else { table.scrollRowToVisible(row) }
        }
        refreshVisible()
    }
    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height, isFilm = model.session.resolvedDock == .bottom
        if lastDock != model.session.resolvedDock {
            listScroll.isHidden = isFilm; filmScroll.isHidden = !isFilm
            lastDock = model.session.resolvedDock
            film.clear(); lastDemand = []
        }
        if isFilm {
            heading.frame = CGRect(x: 12, y: 8, width: min(140, w * 0.2), height: 16)
            folder.isHidden = true; footer.isHidden = true
            let searchX = min(160, w * 0.22)
            let searchW = max(80, min(200, min(w * 0.28, w - 234 - searchX)))
            search.frame = CGRect(x: searchX, y: 6, width: searchW, height: 22)
            dockButton.frame = CGRect(x: w - 224, y: 4, width: 24, height: 26)
            filter.frame = CGRect(x: w - 198, y: 4, width: 28, height: 26)
            for (i, button) in stars.enumerated() { button.frame = CGRect(x: w - 166 + CGFloat(i) * 22, y: 4, width: 22, height: 26) }
            pick.frame = CGRect(x: w - 54, y: 4, width: 22, height: 26); sync.frame = CGRect(x: w - 30, y: 4, width: 22, height: 26)
            filmScroll.frame = CGRect(x: 6, y: 32, width: max(1, w - 12), height: h - 36)
            film.frame = CGRect(x: 0, y: 0, width: max(filmScroll.contentSize.width, CGFloat(indices.count) * 90 + 8), height: 84)
        } else {
            heading.frame = CGRect(x: 12, y: 12, width: max(40, w - 80), height: 18)
            folder.isHidden = false; footer.isHidden = false
            folder.frame = CGRect(x: 12, y: 35, width: w - 24, height: 16)
            search.frame = CGRect(x: 10, y: 60, width: w - 20, height: 23)
            dockButton.frame = CGRect(x: w - 64, y: 7, width: 26, height: 28)
            filter.frame = CGRect(x: w - 36, y: 7, width: 28, height: 28)
            listScroll.frame = CGRect(x: 5, y: 93, width: w - 10, height: max(40, h - 155))
            for (i, button) in stars.enumerated() { button.frame = CGRect(x: 10 + CGFloat(i) * 25, y: h - 53, width: 24, height: 25) }
            pick.frame = CGRect(x: w - 59, y: h - 53, width: 24, height: 25); sync.frame = CGRect(x: w - 31, y: h - 53, width: 24, height: 25)
            footer.frame = CGRect(x: 12, y: h - 23, width: w - 24, height: 15)
        }
        empty.frame = CGRect(x: 12, y: isFilm ? 55 : max(110, h / 2 - 30), width: max(40, w - 24), height: 42)
        refreshVisible()
    }
    private func refreshVisible() {
        guard bounds.width > 0, !isHidden, model.session.browserVisible, model.session.mode == .edit else { return }
        let rows: [Int]
        if model.session.resolvedDock == .bottom {
            film.refresh()
            let rect = filmScroll.contentView.bounds
            let lo = max(0, Int(rect.minX / 90) - 2), hi = min(indices.count, Int(ceil(rect.maxX / 90)) + 3)
            rows = Array(lo..<max(lo, hi))
        } else {
            let range = table.rows(in: listScroll.contentView.bounds)
            if range.location == NSNotFound { rows = [] }
            else {
                let lo = max(0, range.location - 3), hi = min(indices.count, NSMaxRange(range) + 3)
                rows = Array(lo..<max(lo, hi))
            }
        }
        let items = model.state.items
        let ids = Set(rows.compactMap { row -> UUID? in
            guard indices.indices.contains(row) else { return nil }
            let idx = indices[row]
            guard items.indices.contains(idx) else { return nil }
            return items[idx].id
        })
        guard ids != lastDemand else { return }; lastDemand = ids
        model.state.requestThumbnails(ids)
    }
    func controlTextDidChange(_ notification: Notification) { model.state.searchText = search.stringValue }
    override func keyDown(with event: NSEvent) {
        if !model.selection.handleKey(event, firstResponder: self) { super.keyDown(with: event) }
    }
    @objc private func rate(_ sender: NSButton) { model.selection.finishEditing(); model.state.setRating(model.state.current?.rating == sender.tag ? 0 : sender.tag) }
    @objc private func togglePick() { model.selection.finishEditing(); model.state.togglePick() }
    @objc private func synchronize() { model.perform(.sync) }
    @objc private func toggleAutoDock() {
        model.selection.finishEditing()
        model.session.toggleAutoDock()
    }
    @objc private func selectDockPolicy(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let policy = EditBrowserDockPolicy(rawValue: raw) else { return }
        model.selection.finishEditing()
        model.session.dockPolicy = policy
    }
    private func updateDockControl() {
        let policy = model.session.dockPolicy
        let resolved = model.session.resolvedDock
        let stateKey = AppLanguage.shared.code + "-\(policy.rawValue)-\(resolved.rawValue)"
        guard lastDockState != stateKey else { return }
        lastDockState = stateKey
        let symbolName: String
        switch policy {
        case .auto: symbolName = "rectangle.2.swap"
        case .lockedLeft: symbolName = "sidebar.left"
        case .lockedBottom: symbolName = "dock.rectangle"
        }
        let menu = NSMenu()
        let titleItem = NSMenuItem(title: L10n.tr("照片列表停靠"), action: nil, keyEquivalent: "")
        titleItem.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: L10n.tr(policy.title))
            ?? NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: L10n.tr(policy.title))
        menu.addItem(titleItem)

        for (opt, sym) in [(EditBrowserDockPolicy.lockedBottom, "dock.rectangle"), (.lockedLeft, "sidebar.left")] {
            let item = NSMenuItem(title: L10n.tr(opt.title), action: #selector(selectDockPolicy(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = opt.rawValue
            item.state = policy == opt ? .on : .off
            item.image = NSImage(systemSymbolName: sym, accessibilityDescription: L10n.tr(opt.title))
            menu.addItem(item)
        }

        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: L10n.tr(EditBrowserDockPolicy.auto.title), action: #selector(toggleAutoDock), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = policy == .auto ? .on : .off
        autoItem.image = NSImage(systemSymbolName: "rectangle.2.swap", accessibilityDescription: L10n.tr(EditBrowserDockPolicy.auto.title))
        menu.addItem(autoItem)

        dockButton.menu = menu
        dockButton.contentTintColor = policy == .auto ? .rfGold : .secondaryLabelColor
        let tip = L10n.tr(policy.title) + " (⌥⌘L)"
        dockButton.toolTip = tip
        dockButton.setAccessibilityLabel(tip)
    }
    private func updateFilter() {
        let s = model.state
        let cams = s.availableCameras, lenses = s.availableLenses
        let filterState = AppLanguage.shared.code + "\(s.filterRating)-\(s.filterPicked)-\(s.filterColorLabel?.rawValue ?? "all")-\(s.hideRejected)-\(s.includeSubfolders)-\(s.filterCamera ?? "")-\(s.filterLens ?? "")-\(cams.count)-\(lenses.count)-\(s.cullingFilter.rawValue)-\(s.cullingRunning)-\(s.cullMetrics.isEmpty)-\(s.similarPhotoTargetID?.uuidString ?? "")"
        guard lastFilterState != filterState else { return }
        lastFilterState = filterState
        let menu = NSMenu()
        let title = NSMenuItem(title: L10n.tr("筛选"), action: nil, keyEquivalent: "")
        title.image = NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: "筛选")
        menu.addItem(title)
        for value in 0...5 {
            let item = NSMenuItem(title: L10n.tr(value == 0 ? "所有星级" : "至少\(value)星"), action: #selector(filterRating(_:)), keyEquivalent: "")
            item.tag = value; item.target = self; item.state = s.filterRating == value ? .on : .off; menu.addItem(item)
        }
        menu.addItem(.separator())
        let picked = NSMenuItem(title: L10n.tr("仅已标记"), action: #selector(filterPicked), keyEquivalent: ""); picked.target = self; picked.state = s.filterPicked ? .on : .off; menu.addItem(picked)
        let hideRej = NSMenuItem(title: L10n.tr("隐藏已淘汰"), action: #selector(toggleHideRejected), keyEquivalent: ""); hideRej.target = self; hideRej.state = s.hideRejected ? .on : .off; menu.addItem(hideRej)
        let subFolders = NSMenuItem(title: L10n.tr("包含子文件夹"), action: #selector(toggleIncludeSubfolders), keyEquivalent: ""); subFolders.target = self; subFolders.state = s.includeSubfolders ? .on : .off; menu.addItem(subFolders)
        menu.addItem(.separator())
        let allColor = NSMenuItem(title: L10n.tr("所有颜色标签"), action: #selector(filterColor(_:)), keyEquivalent: "")
        allColor.target = self; allColor.representedObject = nil; allColor.state = s.filterColorLabel == nil ? .on : .off; menu.addItem(allColor)
        for lbl in [ColorLabel.red, .yellow, .green, .blue, .purple] {
            let item = NSMenuItem(title: L10n.tr(lbl.label), action: #selector(filterColor(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = lbl.rawValue; item.state = s.filterColorLabel == lbl ? .on : .off; menu.addItem(item)
        }
        if !cams.isEmpty {
            let camSub = NSMenu(title: L10n.tr("按相机筛选"))
            let allCam = NSMenuItem(title: L10n.tr("全部相机"), action: #selector(filterByCamera(_:)), keyEquivalent: "")
            allCam.target = self; allCam.representedObject = nil; allCam.state = s.filterCamera == nil ? .on : .off
            camSub.addItem(allCam)
            for c in cams {
                let ci = NSMenuItem(title: c, action: #selector(filterByCamera(_:)), keyEquivalent: "")
                ci.target = self; ci.representedObject = c; ci.state = s.filterCamera == c ? .on : .off
                camSub.addItem(ci)
            }
            let camItem = NSMenuItem(title: L10n.tr("按相机筛选"), action: nil, keyEquivalent: "")
            camItem.submenu = camSub; menu.addItem(camItem)
        }
        if !lenses.isEmpty {
            let lensSub = NSMenu(title: L10n.tr("按镜头筛选"))
            let allLens = NSMenuItem(title: L10n.tr("全部镜头"), action: #selector(filterByLens(_:)), keyEquivalent: "")
            allLens.target = self; allLens.representedObject = nil; allLens.state = s.filterLens == nil ? .on : .off
            lensSub.addItem(allLens)
            for l in lenses {
                let li = NSMenuItem(title: l, action: #selector(filterByLens(_:)), keyEquivalent: "")
                li.target = self; li.representedObject = l; li.state = s.filterLens == l ? .on : .off
                lensSub.addItem(li)
            }
            let lensItem = NSMenuItem(title: L10n.tr("按镜头筛选"), action: nil, keyEquivalent: "")
            lensItem.submenu = lensSub; menu.addItem(lensItem)
        }
        menu.addItem(.separator())
        let cullSub = NSMenu(title: L10n.tr("智能挑片"))
        let runCull = NSMenuItem(title: L10n.tr(s.cullingRunning ? "取消智能挑片" : "开始智能挑片分析"),
                                 action: #selector(toggleSmartCulling), keyEquivalent: "")
        runCull.target = self; runCull.isEnabled = !s.items.isEmpty; cullSub.addItem(runCull)
        let pickBest = NSMenuItem(title: L10n.tr("一键精选最佳照片"),
                                  action: #selector(applyCullBest), keyEquivalent: "")
        pickBest.target = self; pickBest.isEnabled = !s.cullMetrics.isEmpty; cullSub.addItem(pickBest)
        let rejBad = NSMenuItem(title: L10n.tr("一键淘汰闭眼/跑焦"),
                                action: #selector(rejectCullBad), keyEquivalent: "")
        rejBad.target = self; rejBad.isEnabled = !s.cullMetrics.isEmpty; cullSub.addItem(rejBad)
        cullSub.addItem(.separator())
        for cf in CullingFilter.allCases {
            let fi = NSMenuItem(title: L10n.tr(cf.label), action: #selector(selectCullFilter(_:)), keyEquivalent: "")
            fi.target = self; fi.representedObject = cf.rawValue
            fi.state = s.cullingFilter == cf ? .on : .off
            cullSub.addItem(fi)
        }
        let cullItem = NSMenuItem(title: L10n.tr("智能挑片"), action: nil, keyEquivalent: "")
        cullItem.submenu = cullSub; menu.addItem(cullItem)

        if s.similarPhotoTargetID != nil {
            let clearSim = NSMenuItem(title: L10n.tr("清除相似排序"), action: #selector(clearSimilarSort), keyEquivalent: "")
            clearSim.target = self; menu.addItem(clearSim)
        }

        menu.addItem(.separator())
        for (title, action) in [("全选筛选结果", #selector(selectAllPhotos)), ("清除多选", #selector(clearSelection))] {
            let item = NSMenuItem(title: L10n.tr(title), action: action, keyEquivalent: ""); item.target = self; menu.addItem(item)
        }
        filter.menu = menu
        filter.contentTintColor = (s.filterRating > 0 || s.filterPicked || s.filterColorLabel != nil || s.hideRejected || s.includeSubfolders || s.filterCamera != nil || s.filterLens != nil || s.cullingFilter != .all || s.similarPhotoTargetID != nil) ? .rfGold : .secondaryLabelColor
    }
    @objc private func toggleSmartCulling() {
        if model.state.cullingRunning { model.state.cancelSmartCulling() }
        else { model.state.runSmartCulling() }
    }
    @objc private func applyCullBest() { model.state.applyCullBestPicks() }
    @objc private func rejectCullBad() { model.state.rejectCullDefects() }
    @objc private func selectCullFilter(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let cf = CullingFilter(rawValue: raw) {
            model.state.cullingFilter = cf
        }
    }
    @objc private func clearSimilarSort() { model.state.clearSimilarFilter() }
    @objc private func ctxFindSimilar(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID {
            model.state.findSimilarPhotos(to: id)
        }
    }
    @objc private func filterRating(_ item: NSMenuItem) { model.state.filterRating = item.tag }
    @objc private func filterPicked() { model.state.filterPicked.toggle() }
    @objc private func toggleHideRejected() { model.state.hideRejected.toggle() }
    @objc private func toggleIncludeSubfolders() { model.state.includeSubfolders.toggle() }
    @objc private func filterByCamera(_ item: NSMenuItem) { model.state.filterCamera = item.representedObject as? String }
    @objc private func filterByLens(_ item: NSMenuItem) { model.state.filterLens = item.representedObject as? String }
    @objc private func filterColor(_ item: NSMenuItem) {
        if let raw = item.representedObject as? String, let lbl = ColorLabel(rawValue: raw) {
            model.state.filterColorLabel = lbl
        } else {
            model.state.filterColorLabel = nil
        }
    }
    @objc private func ctxCreateVirtualCopy(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let idx = model.state.items.firstIndex(where: { $0.id == id }),
              model.state.select(idx), model.state.current?.id == id else { return }
        model.state.createVirtualCopy()
    }
    @objc private func ctxRenameVirtualCopy(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let target = model.state.items.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = L10n.tr("重命名虚拟副本")
        alert.addButton(withTitle: L10n.tr("保存"))
        alert.addButton(withTitle: L10n.tr("取消"))
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 22))
        tf.stringValue = target.virtualCopyName ?? "副本"
        alert.accessoryView = tf
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        model.state.renameVirtualCopy(id, name: tf.stringValue)
    }
    @objc private func ctxDeleteVirtualCopy(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let idx = model.state.items.firstIndex(where: { $0.id == id }),
              model.state.select(idx), model.state.current?.id == id else { return }
        model.state.deleteVirtualCopy()
    }
    @objc private func ctxSetComparePrimary(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID {
            model.state.comparePrimaryID = id
            model.state.compareSubMode = .sideBySide
            model.session.bridgeStageMode = .compare
            model.state.canvasDisplayMode = .compare
        }
    }
    @objc private func ctxSetReference(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID, let photo = model.state.items.first(where: { $0.id == id }) {
            model.state.setReferencePhoto(photo.url, copyID: photo.virtualCopyID)
            model.state.enterEditView(.reference)
        }
    }
    @objc private func ctxSetColorLabel(_ item: NSMenuItem) {
        guard let info = item.representedObject as? NSDictionary,
              let id = info["id"] as? UUID,
              let raw = info["label"] as? String,
              let lbl = ColorLabel(rawValue: raw) else { return }
        if lbl == .none {
            if let existing = model.state.items.first(where: { $0.id == id })?.colorLabel, existing != .none {
                model.state.setColorLabel(existing, for: id)
            }
        } else {
            model.state.setColorLabel(lbl, for: id)
        }
    }
    @objc private func ctxExportSelectedOrCurrent(_ item: NSMenuItem) {
        if model.state.selectedPhotos.isEmpty {
            if let id = item.representedObject as? UUID, let idx = model.state.items.firstIndex(where: { $0.id == id }) {
                model.state.select(idx)
            }
            model.perform(.export)
        } else {
            model.perform(.batch)
        }
    }
    @objc private func ctxQuickExportPreset(_ item: NSMenuItem) {
        guard let info = item.representedObject as? NSDictionary,
              let anchorID = info["anchorID"] as? UUID,
              let presetID = info["presetID"] as? UUID,
              let preset = model.state.loadExportPresets().first(where: { $0.id == presetID }) else { return }
        model.state.promptAndQuickExport(preset: preset, anchorPhotoID: anchorID)
    }
    @objc private func ctxCopyToFolder(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        model.state.promptAndCopyToFolder(anchorPhotoID: id)
    }
    @objc private func ctxRevealInFinder(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID else { return }
        model.state.revealInFinder(anchorPhotoID: id)
    }
    @objc private func ctxExportXMP(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let idx = model.state.items.firstIndex(where: { $0.id == id }),
              model.state.select(idx), model.state.current?.id == id else { return }
        model.state.exportCurrentXMP()
    }
    @objc private func ctxImportXMP(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let idx = model.state.items.firstIndex(where: { $0.id == id }),
              model.state.select(idx), model.state.current?.id == id else { return }
        model.state.importXMP()
    }
    @objc private func selectAllPhotos() { model.selection.selectAllVisible() }
    @objc private func clearSelection() { model.state.selectedPhotos = [] }
}
