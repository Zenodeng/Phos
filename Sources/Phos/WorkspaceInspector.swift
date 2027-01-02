import SwiftUI
import ImageIO
import CoreImage
import UniformTypeIdentifiers

struct WorkspaceInspector: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject var state: AppState
    @ObservedObject private var ui: WorkspaceInspectorState
    @State private var confirmReset = false
    init(state: AppState) { self.state = state; ui = state.inspectorUI }
    var body: some View {
        VStack(spacing:0) {
            VStack(spacing:5) {
                HStack {
                    Text(L10n.tr(state.showBefore ? "原图" : state.cropMode ? "裁剪参考" : "调整后"))
                    Spacer()
                    if state.previewing { ProgressView().controlSize(.mini) }
                    Text(L10n.tr("RGB")).monospaced()
                }.font(.system(size:10.5,weight:.medium)).foregroundStyle(WorkspaceTokens.secondaryText)
                HistogramView(
                    bins: state.hist,
                    showClippingIndicators: true,
                    clippingWarningActive: state.showClippingWarning,
                    onToggleClipping: { state.showClippingWarning.toggle() }
                )
                .frame(height: 74)
                .accessibilityLabel(L10n.tr("当前照片 RGB 直方图"))
                if let item = state.current {
                    let parts = Self.exifSummaryParts(for: item)
                    if !parts.isEmpty {
                        Text(parts.joined(separator: " · "))
                            .workspaceNumericFont(size: 10.5)
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.padding(.horizontal,12).padding(.top,10).padding(.bottom,8)
            HStack(spacing:4) {
                Button {
                    if state.showNativeAI || state.showNativeAISheet {
                        state.previewParamsLive(nil)
                        state.showNativeAI = false
                        state.showNativeAISheet = false
                    } else {
                        state.parameterEdits.finishCurrent()
                        if state.nativeAITab == .models {
                            state.nativeAITab = .edit
                        }
                        state.showNativeAI = true
                    }
                } label: {
                    Label(L10n.tr("AI 修图"),systemImage:"sparkles").font(.system(size:11)).lineLimit(1)
                }.buttonStyle(WorkspaceButtonStyle(selected: state.showNativeAI || state.showNativeAISheet)).controlSize(.small).disabled(state.source == nil).help(L10n.tr("用本地模型调整照片 (A / ⇧⌘A)"))
                    .popover(isPresented:$state.showNativeAI,arrowEdge:.leading) {
                        NativeAIPopover().environmentObject(state)
                    }
                Spacer(minLength: 4)
                Button { state.parameterEdits.invalidate(); confirmReset = true } label: {
                    Image(systemName:"arrow.counterclockwise").font(.system(size:12)).frame(width:16,height:16)
                }.buttonStyle(WorkspaceButtonStyle()).controlSize(.small).disabled(state.source == nil || state.editingLocked).help(L10n.tr("恢复所有默认参数")).accessibilityLabel(L10n.tr("恢复所有默认参数"))
                Button { state.parameterEdits.finishCurrent(); ui.showPresets.toggle() } label: {
                    Label(L10n.tr("预设"),systemImage:"square.grid.2x2").font(.system(size:11)).lineLimit(1).frame(height:16)
                }.buttonStyle(WorkspaceButtonStyle(selected:ui.showPresets)).controlSize(.small).help(L10n.tr("浏览预设"))
                    .popover(isPresented:$ui.showPresets,arrowEdge:.leading) {
                        WorkspacePresetBrowser().environmentObject(state)
                    }
                Button { ui.showInformation.toggle() } label: {
                    Image(systemName:"info.circle").font(.system(size:13)).frame(width:16,height:16)
                }.buttonStyle(WorkspaceButtonStyle(selected:ui.showInformation)).controlSize(.small).help(L10n.tr("照片信息 (I)")).accessibilityLabel(L10n.tr("照片信息 (I)"))
            }.padding(.horizontal,10).frame(height:36)
            Divider()
            if state.isSourceProtected {
                Label(state.protectedSourceHint, systemImage: "lock.fill")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12).padding(.top, 8)
            }
            InspectorPane(transparent:true,ui:ui).disabled(state.source == nil || state.editingLocked)
        }.environmentObject(ui)
            .alert(L10n.tr("恢复所有默认参数？"),isPresented:$confirmReset) {
                Button(L10n.tr("取消"),role:.cancel) {}
                Button(L10n.tr("恢复默认"),role:.destructive) {
                    state.selectedMask = nil
                    state.autoSolution = nil; state.neuralAutoTarget = nil; state.autoScene = nil; state.neuralAutoStyle = nil
                    state.commit(EditParams())
                }
            } message: { Text(L10n.tr("此操作可撤销，原始照片不会改变。")) }
    }

    private static func exifSummaryParts(for item: PhotoItem) -> [String] {
        var parts: [String] = []
        if let f = item.focalLength, f > 0 { parts.append(String(format: "%.0fmm", f)) }
        if let a = item.aperture, a > 0 { parts.append(String(format: "f/%.1f", a)) }
        if let iso = item.iso, iso > 0 { parts.append("ISO \(iso)") }
        return parts
    }
}

struct WorkspacePresetCatalog {
    let presets:[Preset]
    let error:String?
    static func load(_ url:URL, fallback:[Preset]) -> Self {
        guard FileManager.default.fileExists(atPath:url.path) else { return Self(presets:fallback,error:nil) }
        do { return Self(presets:try JSONDecoder().decode([Preset].self,from:Data(contentsOf:url)),error:nil) }
        catch { return Self(presets:fallback,error:"预设文件无法读取，已保留原文件。可使用内置预设。") }
    }
}

enum PresetCollection: String, CaseIterable { case all = "全部", ai = "AI 预设", builtin = "内置", personal = "我的预设" }

enum WorkspacePresetGroupStore {
    static let key = "phos.presets.customGroups.v1"

    private static func normalize(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func load(defaults: UserDefaults = .standard) -> [String] {
        deduplicatedSorted(defaults.stringArray(forKey: key) ?? [])
    }

    @discardableResult
    static func save(_ groups: [String], defaults: UserDefaults = .standard) -> [String] {
        let normalized = deduplicatedSorted(groups)
        defaults.set(normalized, forKey: key)
        return normalized
    }

    @discardableResult
    static func add(_ name: String, defaults: UserDefaults = .standard) -> [String] {
        let clean = normalize(name)
        guard !clean.isEmpty else { return load(defaults: defaults) }
        var existing = load(defaults: defaults)
        existing.append(clean)
        return save(existing, defaults: defaults)
    }

    @discardableResult
    static func rename(from oldName: String, to newName: String, defaults: UserDefaults = .standard) -> [String] {
        let cleanOld = normalize(oldName)
        let cleanNew = normalize(newName)
        var existing = load(defaults: defaults).filter { $0 != cleanOld }
        if !cleanNew.isEmpty { existing.append(cleanNew) }
        return save(existing, defaults: defaults)
    }

    @discardableResult
    static func remove(_ name: String, defaults: UserDefaults = .standard) -> [String] {
        let clean = normalize(name)
        return save(load(defaults: defaults).filter { $0 != clean }, defaults: defaults)
    }

    static func mergedGroups(presets: [Preset], customGroups: [String]) -> [String] {
        deduplicatedSorted(presets.filter { !$0.builtin }.map(\.group) + customGroups)
    }

    private static func deduplicatedSorted(_ raw: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in raw {
            let clean = normalize(item)
            guard !clean.isEmpty, seen.insert(clean).inserted else { continue }
            result.append(clean)
        }
        return result.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}

enum WorkspacePresetPolicy {
    struct Section: Identifiable {
        let key: String
        let title: String
        let isCustomGroup: Bool
        let presets: [Preset]
        var id: String { key }
    }

    static func groups(in presets: [Preset]) -> [String] {
        let seen = Set(presets.map(\.group).filter { !$0.isEmpty })
        return seen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func sortKey(for preset: Preset) -> String {
        preset.builtin ? L10n.tr(preset.name) : preset.name
    }

    static func sorted(_ presets: [Preset]) -> [Preset] {
        // 保留内置预设的固定顺序（确保快捷预设 1/2/3 与 TourBox / 键盘快捷键始终对应「通透 / 黑白 / 提亮暗部」），
        // 仅对自定义与导入的 XMP 预设按本地化自然名称排序。
        let builtins = presets.filter(\.builtin)
        let customs = presets.filter { !$0.builtin }.sorted { a, b in
            let ka = sortKey(for: a), kb = sortKey(for: b)
            let ord = ka.localizedStandardCompare(kb)
            if ord != .orderedSame { return ord == .orderedAscending }
            return a.id.uuidString < b.id.uuidString
        }
        return builtins + customs
    }

    static func filtered(_ presets:[Preset], query:String, collection:PresetCollection, group: String = "") -> [Preset] {
        if collection == .ai { return [] }
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let matches = presets.filter { preset in
            let colOK = (collection == .all || (preset.builtin ? collection == .builtin : collection == .personal))
            let grpOK = group.isEmpty || preset.group == group
            let qOK = q.isEmpty
                || preset.name.localizedStandardContains(q)
                || preset.group.localizedStandardContains(q)
                || (preset.builtin && L10n.tr(preset.name).localizedStandardContains(q))
            return colOK && grpOK && qOK
        }
        return sorted(matches)
    }

    static func sections(for presets: [Preset], customGroups: [String] = [], includeEmptyGroups: Bool = false) -> [Section] {
        let builtins = sorted(presets.filter(\.builtin))
        let customs = presets.filter { !$0.builtin }
        var out: [Section] = []
        if !builtins.isEmpty {
            out.append(Section(key: "__builtin__", title: L10n.tr("内置预设"), isCustomGroup: false, presets: builtins))
        }
        let groupNames = includeEmptyGroups
            ? WorkspacePresetGroupStore.mergedGroups(presets: customs, customGroups: customGroups)
            : Set(customs.map(\.group).filter { !$0.isEmpty })
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for g in groupNames {
            let items = sorted(customs.filter { $0.group == g })
            if includeEmptyGroups || !items.isEmpty {
                out.append(Section(key: "grp:\(g)", title: g, isCustomGroup: true, presets: items))
            }
        }
        let ungrouped = sorted(customs.filter { $0.group.isEmpty })
        if !ungrouped.isEmpty {
            out.append(Section(key: "__ungrouped__", title: L10n.tr("未分组"), isCustomGroup: false, presets: ungrouped))
        }
        return out
    }
}

private struct PresetGroupPrompt: Identifiable {
    enum Mode {
        case createEmptyGroup, createForPreset(UUID), renameGroup(String)
        var title: String {
            switch self {
            case .createEmptyGroup, .createForPreset: return L10n.tr("新建分组")
            case .renameGroup: return L10n.tr("重命名分组")
            }
        }
    }
    let id = UUID()
    let mode: Mode
    var initialText: String
}

/// The list is lazy. Make selection and section layout part of each value so
/// the search results cannot reuse an unselected row from the preceding group.
private struct PresetListRow: Identifiable {
    let preset: Preset
    let selected: Bool
    let highlighted: Bool
    let showGroup: Bool
    var id: UUID { preset.id }
}

/// A dedicated tracking area keeps the whole row active while the pointer crosses
/// its nested Rename and Group controls. It never takes clicks or keyboard focus.
private struct PresetTrackingArea: NSViewRepresentable {
    var changed: (Bool) -> Void
    final class Tracker: NSView {
        var changed: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncTracking()
        }
        override func setFrameSize(_ size: NSSize) {
            super.setFrameSize(size)
            syncTracking()
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            syncTracking()
        }
        private func syncTracking() {
            // A SwiftUI host may report the whole scroll viewport as visibleRect.
            // Restrict this area to the row, including the controls on the right.
            let rect = bounds.intersection(visibleRect)
            guard window == nil || tracking?.rect != rect else { return }
            if let tracking { removeTrackingArea(tracking); self.tracking = nil }
            guard window != nil, !rect.isEmpty else { return }
            let area = NSTrackingArea(rect: rect, options: [.activeInActiveApp, .mouseEnteredAndExited],
                                      owner: self, userInfo: nil)
            tracking = area
            addTrackingArea(area)
        }
        override func mouseEntered(with event: NSEvent) { changed?(true) }
        override func mouseExited(with event: NSEvent) { changed?(false) }
    }
    func makeNSView(context: Context) -> Tracker {
        let view = Tracker()
        view.setAccessibilityElement(false)
        return view
    }
    func updateNSView(_ view: Tracker, context: Context) { view.changed = changed }
    static func dismantleNSView(_ view: Tracker, coordinator: ()) { view.changed = nil }
}

private struct PresetChoices<Value: Hashable & RawRepresentable>: View where Value.RawValue == String {
    let title: String
    let choices: [Value]
    @Binding var choice: Value
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(WorkspaceTokens.secondaryText)
                .accessibilityHidden(true)
            WorkspaceGlassSegmentedControl(selection: $choice, options: choices) { value in
                Text(L10n.tr(value.rawValue))
            }
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(L10n.tr(choice.rawValue))
            .accessibilityHint(L10n.tr("使用左右方向键切换"))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(focused ? WorkspaceTokens.accent : .clear, lineWidth: 2).allowsHitTesting(false))
        }
        .focusable(true, interactions: .edit)
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { key in
            guard key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty,
                  let old = choices.firstIndex(of: choice) else { return .ignored }
            let next = old + (key.key == .leftArrow ? -1 : 1)
            if choices.indices.contains(next) { choice = choices[next] }
            return .handled
        }
    }
}

struct WorkspacePresetBrowser: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var name = ""
    @State private var catalogError: String?
    @State private var showingImportDetails = false
    @State private var collection: PresetCollection = .all
    @State private var selectedGroup: String = ""
    @State private var presets: [Preset] = []
    @State private var customGroups: [String] = WorkspacePresetGroupStore.load()
    @State private var saveTargetGroup: String? = nil
    @State private var selection: UUID?
    @State private var hoveredID: UUID?
    @State private var writeIssue: String?
    @State private var deleteAction: DeleteAction?
    @FocusState private var searching: Bool
    @FocusState private var editingRename: Bool
    @FocusState private var editingNewPreset: Bool
    @State private var applyWhenReady = false

    private enum DeleteAction {
        case preset(Preset)
        case group(String)
    }
    @State private var amount: Double = 1.0
    @AppStorage("phos.presetApplyMode.v1") private var applyModeRaw: String = PresetApplyMode.full.rawValue
    @State private var isDropTargeted: Bool = false
    @State private var renamingPreset: Preset? = nil
    @State private var renameDraft: String = ""
    @State private var collapsedGroups: Set<String> = []
    @State private var groupPrompt: PresetGroupPrompt? = nil
    @State private var groupDraft: String = ""
    @State private var selectedAIIntentID: String? = nil
    @State private var selectedStyleProfileID: UUID? = nil
    @State private var activeAIParams: EditParams? = nil
    @State private var activeAIStatus: String = ""
    @State private var styleProof: StyleApplicationProof?
    @State private var aiPreviewTask: Task<Void, Never>? = nil
    @State private var aiComputing: Bool = false
    @State private var aiBaseSnapshot: EditParams = EditParams()
    @State private var aiBaseRawParams: EditParams? = nil

    private var applyMode: PresetApplyMode {
        PresetApplyMode(rawValue: applyModeRaw) ?? .full
    }
    private var matchingAIIntents: [NativeAIQuickIntent] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return NativeAIQuickIntent.presets.filter { intent in
            q.isEmpty
                || intent.title.localizedStandardContains(q)
                || L10n.tr(intent.title).localizedStandardContains(q)
                || "AI".localizedStandardContains(q)
        }
    }
    private var matchingStyleProfiles: [PersonalStyleProfile] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.styleProfiles.filter { prof in
            q.isEmpty || prof.name.localizedStandardContains(q) || "个人风格".localizedStandardContains(q)
        }
    }
    private var showsAISection: Bool {
        collection == .ai || (collection == .all && selectedGroup.isEmpty)
    }
    private var activePreviewTarget: Preset? {
        guard let id = hoveredID ?? selection, let value = shown.first(where: { $0.id == id }) else { return nil }
        if useSectionedLayout {
            let key = value.builtin ? "__builtin__" : (value.group.isEmpty ? "__ungrouped__" : "grp:" + value.group)
            if collapsedGroups.contains(key) { return nil }
        }
        return value
    }
    private var aiSelectionVisible: Bool {
        guard showsAISection, collection == .ai || !collapsedGroups.contains("__ai__") else { return false }
        if let selectedAIIntentID { return matchingAIIntents.contains { $0.id == selectedAIIntentID } }
        if let selectedStyleProfileID { return matchingStyleProfiles.contains { $0.id == selectedStyleProfileID } }
        return false
    }
    private var targetTitle: String? {
        if let activePreviewTarget {
            return activePreviewTarget.builtin ? L10n.tr(activePreviewTarget.name) : activePreviewTarget.name
        }
        guard aiSelectionVisible else { return nil }
        if let selectedAIIntentID, let intent = matchingAIIntents.first(where: { $0.id == selectedAIIntentID }) {
            return L10n.tr(intent.title)
        }
        return matchingStyleProfiles.first { $0.id == selectedStyleProfileID }?.name
    }

    private var canApply: Bool {
        renamingPreset == nil && groupPrompt == nil && !editingNewPreset &&
            s.source != nil && !s.editingLocked && !s.syncRunning && !s.cropMode && amount > 0 &&
            (activePreviewTarget != nil || (aiSelectionVisible && !aiComputing && activeAIParams != nil && aiBaseSnapshot == s.params))
    }
    private var doubleClick: Bool {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown else { return false }
        return event.clickCount == 2
    }
    private var allGroups: [String] { WorkspacePresetGroupStore.mergedGroups(presets: presets, customGroups: customGroups) }
    private var shown: [Preset] { WorkspacePresetPolicy.filtered(presets, query:query, collection:collection, group:selectedGroup) }
    private var useSectionedLayout: Bool {
        selectedGroup.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var resolvedSaveGroupValue: String {
        if let target = saveTargetGroup { return target }
        return selectedGroup.isEmpty ? L10n.tr("我的预设") : selectedGroup
    }
    private var resolvedSaveGroupTitle: String {
        if let target = saveTargetGroup {
            return target.isEmpty ? L10n.tr("未分组") : target
        }
        return selectedGroup.isEmpty ? L10n.tr("默认分组") : selectedGroup
    }
    private func chipFill(_ active: Bool) -> Color {
        active ? WorkspaceTokens.accent.opacity(0.18) : Color.primary.opacity(0.06)
    }
    private func chipBorder(_ active: Bool) -> Color {
        active ? WorkspaceTokens.accent.opacity(0.45) : Color.primary.opacity(0.10)
    }

    var body: some View {
        let selected = selection, hovered = hoveredID
        let rows = { (items: [Preset], showGroup: Bool) in
            items.map { PresetListRow(preset: $0, selected: $0.id == selected,
                                      highlighted: $0.id == hovered, showGroup: showGroup) }
        }
        let grouped = useSectionedLayout
        let visible = shown
        let results = grouped ? [] : rows(visible, true)
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(L10n.tr("预设")).font(.system(size:16,weight:.semibold))
                Spacer()
                Button(L10n.tr("导入 LR .xmp / 文件夹…")) { importLRPresets() }
                    .controlSize(.small).disabled(s.presetImport.running || catalogError != nil)
                Button(L10n.tr("完成")) {
                    s.previewPresetLive(nil)
                    dismiss()
                }.keyboardShortcut(.cancelAction)
            }
            PresetChoices(title: L10n.tr("集合"), choices: PresetCollection.allCases, choice: $collection)
                .help(L10n.tr("集合") + " · " + L10n.tr(collection.rawValue))
            HStack(spacing: 6) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Button {
                            selectedGroup = ""
                        } label: {
                            Text(L10n.tr("全部分组"))
                                .font(.system(size: 11, weight: selectedGroup.isEmpty ? .semibold : .regular))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .workspaceGlassChip(selected: selectedGroup.isEmpty, capsule: true, compact: true)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())

                        ForEach(allGroups, id: \.self) { grp in
                            let count = presets.filter { !$0.builtin && $0.group == grp }.count
                            let active = selectedGroup == grp
                            Button {
                                if collection == .ai || collection == .builtin { collection = .personal }
                                selectedGroup = active ? "" : grp
                            } label: {
                                Text("\(grp) (\(count))")
                                    .font(.system(size: 11, weight: active ? .semibold : .regular))
                                    .lineLimit(1).truncationMode(.middle)
                                    .frame(maxWidth: 155)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .workspaceGlassChip(selected: active, capsule: true, compact: true)
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                            .help(grp)
                            .accessibilityLabel(grp)
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .contextMenu {
                                Button(L10n.tr("导入 .xmp 到此分组…")) {
                                    importLRPresets(targetGroup: grp)
                                }
                                Button(L10n.tr("重命名分组…")) {
                                    renamingPreset = nil
                                    groupDraft = grp
                                    groupPrompt = PresetGroupPrompt(mode: .renameGroup(grp), initialText: grp)
                                }
                                Divider()
                                Button(L10n.tr("解散分组（保留预设）")) { dissolveGroup(grp) }
                                Button(L10n.tr("删除整组及预设"), role: .destructive) { deleteAction = .group(grp) }
                            }
                        }
                    }
                }
                Button {
                    renamingPreset = nil
                    groupDraft = ""
                    groupPrompt = PresetGroupPrompt(mode: .createEmptyGroup, initialText: "")
                } label: {
                    Label(L10n.tr("+ 分组"), systemImage: "folder.badge.plus")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .workspaceGlassChip(selected: false, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .help(L10n.tr("新建预设分组"))
            }
            TextField(L10n.tr("搜索预设或分组（支持拖入 .xmp 文件/文件夹）"),text:$query)
                .textFieldStyle(WorkspaceTextFieldStyle())
                .focused($searching)
                .onSubmit { applyPreview() }
            if let target = renamingPreset {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("重命名预设")).font(.system(size: 11.5, weight: .semibold))
                    HStack(spacing: 6) {
                        TextField(L10n.tr("预设名称"), text: $renameDraft)
                            .textFieldStyle(WorkspaceTextFieldStyle())
                            .focused($editingRename)
                            .onSubmit { commitRename(target) }
                        Button(L10n.tr("取消")) { renamingPreset = nil; writeIssue = nil }
                            .controlSize(.small)
                        Button(L10n.tr("保存")) { commitRename(target) }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .controlSize(.small)
                            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8)
                .background(WorkspaceTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(WorkspaceTokens.accent.opacity(0.32), lineWidth: 0.7))
            } else if let prompt = groupPrompt {
                VStack(alignment: .leading, spacing: 6) {
                    Text(prompt.mode.title).font(.system(size: 11.5, weight: .semibold))
                    HStack(spacing: 6) {
                        TextField(L10n.tr("分组名称"), text: $groupDraft)
                            .textFieldStyle(WorkspaceTextFieldStyle())
                            .onSubmit {
                                applyGroupPrompt(prompt, name: groupDraft)
                            }
                        Button(L10n.tr("取消")) { groupPrompt = nil }
                            .controlSize(.small)
                        Button(L10n.tr("确定")) {
                            applyGroupPrompt(prompt, name: groupDraft)
                        }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .controlSize(.small)
                        .disabled(groupDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(8)
                .background(WorkspaceTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(WorkspaceTokens.accent.opacity(0.32), lineWidth: 0.7))
            }
            if let writeIssue {
                HStack(spacing: 6) {
                    Label(writeIssue, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(WorkspaceTokens.error)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(writeIssue)
                    Spacer(minLength: 0)
                    Button(L10n.tr("重新载入")) { renamingPreset = nil; groupPrompt = nil; load() }
                        .controlSize(.small)
                }
            }
            if let catalogError { Label(L10n.tr(catalogError),systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
            if catalogError != nil {
                HStack {
                    Button(L10n.tr("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([s.presetsURL]) }
                    Button(L10n.tr("重新载入")) { load() }
                }.controlSize(.small)
            }
            if !s.presetImport.message.isEmpty { importSummary }
            if let target = activePreviewTarget, !target.importWarnings.isEmpty {
                Label(target.importWarnings.joined(separator: "；"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                LazyVStack(spacing:3) {
                    if showsAISection && (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                           !matchingAIIntents.isEmpty || !matchingStyleProfiles.isEmpty) {
                        aiPresetSection
                    }
                    if collection == .ai {
                        if matchingAIIntents.isEmpty && matchingStyleProfiles.isEmpty {
                            Text(L10n.tr("没有匹配的 AI 预设")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).padding(.vertical,24)
                        }
                    } else if grouped {
                        let sections = WorkspacePresetPolicy.sections(
                            for: visible,
                            customGroups: customGroups,
                            includeEmptyGroups: collection != .builtin
                        )
                        if sections.isEmpty && (!showsAISection || (matchingAIIntents.isEmpty && matchingStyleProfiles.isEmpty)) {
                            Text(L10n.tr("没有匹配的预设")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).padding(.vertical,36)
                        } else {
                            ForEach(sections) { section in
                                sectionHeader(section)
                                if !collapsedGroups.contains(section.key) {
                                    if section.presets.isEmpty {
                                        Text(L10n.tr("暂无预设，可右键预设移入或直接保存至此"))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 22)
                                            .padding(.vertical, 6)
                                    } else {
                                        ForEach(rows(section.presets, false)) { row in
                                            presetRow(row)
                                        }
                                    }
                                }
                            }
                        }
                    } else if visible.isEmpty {
                        if !selectedGroup.isEmpty && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            VStack(spacing: 8) {
                                Text(L10n.tr("暂无预设，可右键预设移入或直接保存至此"))
                                    .font(.caption)
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                    .multilineTextAlignment(.center)
                                Button(L10n.tr("导入 .xmp 到此分组…")) {
                                    importLRPresets(targetGroup: selectedGroup)
                                }
                                .controlSize(.small)
                            }
                            .padding(.vertical, 28)
                            .padding(.horizontal, 12)
                        } else {
                            Text(L10n.tr("没有匹配的预设")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).padding(.vertical,36)
                        }
                    } else {
                        ForEach(results) { row in
                            presetRow(row)
                        }
                    }
                }
                // A preset can have two different rows with the same stable ID.
                // Switching from sections to search must rebuild that layout.
                .id(grouped)
            }.frame(height: renamingPreset != nil || groupPrompt != nil || writeIssue != nil ? 176 : 252)

            HStack(spacing: 8) {
                Text(L10n.tr("预设强度"))
                    .font(.system(size: 11)).foregroundStyle(WorkspaceTokens.secondaryText)
                Slider(value: $amount, in: 0...2.0, step: 0.05) { _ in }
                    .accessibilityLabel(L10n.tr("预设强度"))
                    .accessibilityValue("\(Int((amount * 100).rounded()))%")
                    .controlSize(.small)
                    .onChange(of: amount) { _, _ in applyWhenReady = false; refreshPreview() }
                Text("\(Int((amount * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 42, alignment: .trailing)
            }
            PresetChoices(title: L10n.tr("应用方式"), choices: PresetApplyMode.allCases,
                          choice: Binding(get: { applyMode }, set: { applyModeRaw = $0.rawValue }))
                .disabled(aiSelectionVisible && activePreviewTarget == nil)
                .onChange(of: applyModeRaw) { _, _ in refreshPreview() }
            .help(L10n.tr("完整：替换调色参数；保曝光白平衡：保留当前曝光与白平衡；叠加风格：保留 AI/手动影调与降噪，只叠色彩与胶片风格"))
            HStack(spacing: 6) {
                TextField(L10n.tr("保存当前调整为新预设"),text:$name).textFieldStyle(WorkspaceTextFieldStyle())
                    .focused($editingNewPreset)
                    .onSubmit { saveNewPreset() }
                Menu {
                    Button {
                        saveTargetGroup = nil
                    } label: {
                        if saveTargetGroup == nil { Label(L10n.tr("默认分组"), systemImage: "checkmark") }
                        else { Text(L10n.tr("默认分组")) }
                    }
                    Button {
                        saveTargetGroup = ""
                    } label: {
                        if saveTargetGroup == "" { Label(L10n.tr("未分组"), systemImage: "checkmark") }
                        else { Text(L10n.tr("未分组")) }
                    }
                    if !allGroups.isEmpty { Divider() }
                    ForEach(allGroups, id: \.self) { grp in
                        Button {
                            saveTargetGroup = grp
                        } label: {
                            if saveTargetGroup == grp { Label(grp, systemImage: "checkmark") }
                            else { Text(grp) }
                        }
                    }
                    Divider()
                    Button(L10n.tr("新建分组…")) {
                        renamingPreset = nil
                        groupDraft = ""
                        groupPrompt = PresetGroupPrompt(mode: .createEmptyGroup, initialText: "")
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                            .font(.system(size: 10))
                        Text(resolvedSaveGroupTitle)
                            .font(.system(size: 11))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .workspaceGlassMenuChrome(compact: true)
                }
                .menuStyle(.borderlessButton)
                .frame(maxWidth: 124)
                .accessibilityLabel(L10n.tr("选择保存到的预设分组"))
                .accessibilityValue(resolvedSaveGroupTitle)
                .help(L10n.tr("选择保存到的预设分组") + " · " + resolvedSaveGroupTitle)

                Button(L10n.tr("保存")) { saveNewPreset() }
                    .disabled(!canSaveNewPreset)
            }
            HStack(spacing: 8) {
                if let title = targetTitle {
                    HStack(spacing: 4) {
                        Text(L10n.tr(aiComputing && activePreviewTarget == nil ? "正在生成" : "将应用"))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .fixedSize()
                        Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                    .font(.caption).help(title)
                } else {
                    Text(L10n.tr("悬停或点选直接预览主图，双击套用"))
                        .lineLimit(2).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer(minLength: 0)
                Button(L10n.tr("取消"),role:.cancel) {
                    s.previewPresetLive(nil)
                    dismiss()
                }
                Button(L10n.tr("应用预设")) { applyPreview() }
                    .buttonStyle(WorkspaceButtonStyle(prominent:true)).keyboardShortcut(.defaultAction)
                    .disabled(!canApply)
                    .accessibilityValue(targetTitle ?? "")
            }
        }.padding(16).frame(width:460).workspacePopoverSurface()
            .alert(L10n.tr("确认删除？"), isPresented: Binding(
                get: { deleteAction != nil }, set: { if !$0 { deleteAction = nil } }
            ), presenting: deleteAction) { action in
                Button(L10n.tr("取消"), role: .cancel) {}
                Button(L10n.tr("删除"), role: .destructive) {
                    switch action {
                    case .group(let group): deleteGroup(group)
                    case .preset(let preset): deletePreset(preset)
                    }
                }
            } message: { action in
                switch action {
                case .group(let group):
                    Text(String(format: L10n.tr("将删除分组「%@」及其中的 %d 个预设。要保留预设，请使用「解散分组」。"),
                                group, presets.filter { !$0.builtin && $0.group == group }.count))
                case .preset(let preset): Text(preset.name)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isDropTargeted ? WorkspaceTokens.accent : .clear, lineWidth: 2)
                    .padding(2)
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                guard !s.presetImport.running, catalogError == nil else { return false }
                handleDroppedProviders(providers)
                return true
            }
            .onAppear {
                load()
                searching = true
                aiBaseSnapshot = s.params
                s.reloadStyleProfiles()
            }
            .onDisappear {
                aiPreviewTask?.cancel(); aiPreviewTask = nil
                s.previewPresetLive(nil)
            }
            .onChange(of: s.current?.id) { _, _ in resetPreviewBase() }
            .onChange(of: s.params) { _, _ in resetPreviewBase() }
            .onChange(of: query) { _, _ in reconcileSelection() }
            .onChange(of: collection) { _, next in
                if next == .builtin || next == .ai { selectedGroup = "" }
                reconcileSelection()
            }
            .onChange(of: collapsedGroups) { _, _ in reconcileSelection() }
            .onChange(of: s.presetImport.running) { _, running in if !running { load() } }
            .onChange(of: presets) { _, _ in reconcileSelection() }
            .onChange(of: selectedGroup) { _, next in
                if !next.isEmpty { saveTargetGroup = next }
                reconcileSelection()
            }
    }

    private func applyPreview() {
        guard canApply else { return }
        if let target = activePreviewTarget {
            applyPreset(target)
        } else if let ready = activeAIParams, ready == s.presetPreviewParams {
            if selectedStyleProfileID != nil {
                guard s.commitStylePreview(ready, proof: styleProof, message: activeAIStatus)
                else { clearAISelection(); return }
            } else if !s.applyAICandidate(ready, statusMessage: activeAIStatus) { return }
            dismiss()
        }
    }

    private var canSaveNewPreset: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && s.source != nil &&
            !s.sidecarReadFailed && catalogError == nil && !s.presetImport.running
    }

    private func saveNewPreset() {
        guard canSaveNewPreset else { return }
        let group = resolvedSaveGroupValue
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        let preset = Preset(name: clean, params: s.params, group: group)
        guard store(presets + [preset]) else { return }
        presets.append(preset)
        if !group.isEmpty {
            customGroups = WorkspacePresetGroupStore.add(group)
            collapsedGroups.remove("grp:\(group)")
        }
        name = ""
        editingNewPreset = false
    }

    private func store(_ next: [Preset]) -> Bool {
        guard s.savePresets(next, replacing: presets, onFailure: { writeIssue = L10n.tr($0) }) else { return false }
        writeIssue = nil
        return true
    }

    private func beginRename(_ preset: Preset) {
        groupPrompt = nil
        renameDraft = preset.name
        renamingPreset = preset
        editingRename = true
    }

    private func commitRename(_ target: Preset) {
        let clean = String(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        guard !clean.isEmpty else { return }
        if let idx = presets.firstIndex(where: { $0.id == target.id }) {
            var draft = presets
            draft[idx].name = clean
            guard store(draft) else { return }
            presets = draft
        }
        renamingPreset = nil
    }

    @ViewBuilder
    private func sectionHeader(_ section: WorkspacePresetPolicy.Section) -> some View {
        let collapsed = collapsedGroups.contains(section.key)
        HStack(spacing: 4) {
            Button {
                if collapsed { collapsedGroups.remove(section.key) }
                else { collapsedGroups.insert(section.key) }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .frame(width: 10)
                    Text(section.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle).help(section.title)
                    Spacer()
                    Text("\(section.presets.count)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspacePlainButtonStyle())

            if section.isCustomGroup {
                Menu {
                    Button(L10n.tr("导入 .xmp 到此分组…")) {
                        importLRPresets(targetGroup: section.title)
                    }
                    Button(L10n.tr("重命名分组…")) {
                        renamingPreset = nil
                        groupDraft = section.title
                        groupPrompt = PresetGroupPrompt(mode: .renameGroup(section.title), initialText: section.title)
                    }
                    Divider()
                    Button(L10n.tr("解散分组（保留预设）")) { dissolveGroup(section.title) }
                    Button(L10n.tr("删除整组及预设"), role: .destructive) { deleteAction = .group(section.title) }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 16, height: 16)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.tr("管理该分组"))
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 2)
        .contextMenu {
            if section.isCustomGroup {
                Button(L10n.tr("导入 .xmp 到此分组…")) {
                    importLRPresets(targetGroup: section.title)
                }
                Button(L10n.tr("重命名分组…")) {
                    renamingPreset = nil
                    groupDraft = section.title
                    groupPrompt = PresetGroupPrompt(mode: .renameGroup(section.title), initialText: section.title)
                }
                Divider()
                Button(L10n.tr("解散分组（保留预设）")) { dissolveGroup(section.title) }
                Button(L10n.tr("删除整组及预设"), role: .destructive) { deleteAction = .group(section.title) }
            }
        }
    }

    @ViewBuilder
    private func presetRow(_ row: PresetListRow) -> some View {
        let preset = row.preset
        let rowFocused = row.selected || row.highlighted
        HStack(spacing: 4) {
            Button {
                let commitNow = selection == preset.id && doubleClick
                editingNewPreset = false
                clearAISelection()
                hoveredID = nil
                selection = preset.id
                refreshPreview()
                if commitNow { applyPreset(preset) }
            } label: {
                HStack(spacing:7) {
                    Image(systemName:preset.builtin ? "sparkles" : (preset.isLRPreset ? "slider.horizontal.3" : "person.crop.square"))
                        .frame(width:16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(preset.builtin ? L10n.tr(preset.name) : preset.name)
                            .lineLimit(2)
                        if row.showGroup && !preset.group.isEmpty {
                            Text(preset.group)
                                .font(.system(size: 9.5))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    if !preset.importWarnings.isEmpty {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 10))
                            .foregroundStyle(WorkspaceTokens.warning)
                    }
                    if row.selected { Image(systemName:"checkmark").font(.caption).accessibilityHidden(true) }
                }
                .font(.system(size:12))
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspacePlainButtonStyle())
            .accessibilityAddTraits(row.selected ? .isSelected : [])

            if !preset.builtin && rowFocused {
                Button { beginRename(preset) } label: {
                    Image(systemName: "pencil").frame(width: 24, height: 23).contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .keyboardShortcut(row.selected && renamingPreset == nil && groupPrompt == nil ? KeyboardShortcut("r", modifiers: .command) : nil)
                .help(L10n.tr("重命名预设") + " · " + preset.name)
                .accessibilityLabel(L10n.tr("重命名预设") + " · " + preset.name)
                Menu {
                    ForEach(allGroups, id: \.self) { grp in
                        Button {
                            movePreset(preset.id, toGroup: grp)
                        } label: {
                            if preset.group == grp { Label(grp, systemImage: "checkmark") }
                            else { Text(grp) }
                        }
                    }
                    Divider()
                    Button(L10n.tr("新建分组…")) {
                        groupDraft = ""
                        groupPrompt = PresetGroupPrompt(mode: .createForPreset(preset.id), initialText: "")
                    }
                    if !preset.group.isEmpty {
                        Button(L10n.tr("移出分组")) { movePreset(preset.id, toGroup: "") }
                    }
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(width: 18, height: 18)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(L10n.tr("移动到分组"))
            }
        }
        .padding(.horizontal,8).padding(.vertical,5)
        .background(rowFocused ? WorkspaceTokens.accent.opacity(row.selected ? 0.14 : 0.06) : .clear,in:RoundedRectangle(cornerRadius:6))
        .background {
            PresetTrackingArea { inside in
                guard renamingPreset == nil, groupPrompt == nil else { return }
                if inside {
                    guard hoveredID != preset.id else { return }
                    applyWhenReady = false
                    hoveredID = preset.id
                } else {
                    guard hoveredID == preset.id else { return }
                    hoveredID = nil
                }
                refreshPreview()
            }
        }
        .onDisappear {
            if hoveredID == preset.id {
                hoveredID = nil
                refreshPreview()
            }
        }
        .contextMenu {
            Button(L10n.tr("应用预设")) {
                clearAISelection()
                selection = preset.id
                hoveredID = nil
                refreshPreview()
                applyPreset(preset)
            }
            if !preset.builtin {
                Button(L10n.tr("重命名…")) {
                    beginRename(preset)
                }
                Menu(L10n.tr("移动到分组")) {
                    ForEach(allGroups, id: \.self) { grp in
                        Button(grp) { movePreset(preset.id, toGroup: grp) }
                    }
                    Divider()
                    Button(L10n.tr("新建分组…")) {
                        groupDraft = ""
                        groupPrompt = PresetGroupPrompt(mode: .createForPreset(preset.id), initialText: "")
                    }
                    if !preset.group.isEmpty {
                        Button(L10n.tr("移出分组")) { movePreset(preset.id, toGroup: "") }
                    }
                }
                Divider()
                Button(L10n.tr("删除"), role: .destructive) { deleteAction = .preset(preset) }
            }
        }
    }

    private func load() {
        let catalog = WorkspacePresetCatalog.load(s.presetsURL,fallback:s.loadPresets())
        presets = catalog.presets; catalogError = catalog.error
        writeIssue = nil
        customGroups = WorkspacePresetGroupStore.load()
    }
    private func resetPreviewBase() {
        clearAISelection()
        hoveredID = nil
        selection = nil
        aiBaseSnapshot = s.params
        s.previewPresetLive(nil)
    }
    private func reconcileSelection() {
        applyWhenReady = false
        hoveredID = nil
        if activePreviewTarget == nil { selection = nil }
        if !aiSelectionVisible { clearAISelection() }
        refreshPreview()
    }
    private func refreshPreview() {
        if activePreviewTarget == nil, aiSelectionVisible, aiBaseSnapshot == s.params, let rawAI = aiBaseRawParams {
            let scaled = styleProof?.estimate != nil
                ? ColorMatchEngine.blend(from: aiBaseSnapshot, to: rawAI, strength: amount)
                : EditParams.blended(from: aiBaseSnapshot, to: rawAI, amount: amount)
            activeAIParams = scaled
            s.previewParamsLive(scaled)
            return
        }
        s.previewPresetLive(
            activePreviewTarget,
            amount: amount,
            preserveWBAndExposure: applyMode == .preserveExposureWB,
            styleOverlay: applyMode == .styleOverlay
        )
    }
    private func applyPreset(_ preset: Preset) {
        guard canApply, activePreviewTarget?.id == preset.id else { return }
        let expected = s.resolvedPresetParams(preset, amount: amount,
                                              preserveWBAndExposure: applyMode == .preserveExposureWB,
                                              styleOverlay: applyMode == .styleOverlay)
        guard s.presetPreviewParams == expected else { refreshPreview(); return }
        if s.applyAdjustmentPreset(preset, amount: amount, mode: applyMode) { dismiss() }
    }
    private func clearAISelection() {
        applyWhenReady = false
        aiPreviewTask?.cancel(); aiPreviewTask = nil
        selectedAIIntentID = nil
        selectedStyleProfileID = nil
        activeAIParams = nil
        aiBaseRawParams = nil
        styleProof = nil
        aiComputing = false
    }

    @ViewBuilder
    private var aiPresetSection: some View {
        let collapsed = collapsedGroups.contains("__ai__")
        let count = matchingAIIntents.count + matchingStyleProfiles.count
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Button {
                    if collapsed { collapsedGroups.remove("__ai__") }
                    else { collapsedGroups.insert("__ai__") }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .frame(width: 10)
                        Text(L10n.tr("✦ AI 智能预设"))
                            .font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Text("\(count)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                    .foregroundStyle(WorkspaceTokens.accent)
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)
            .padding(.bottom, 2)

            if !collapsed || collection == .ai {
                ForEach(matchingAIIntents) { intent in
                    let isSel = selectedAIIntentID == intent.id
                    Button {
                        editingNewPreset = false
                        hoveredID = nil
                        if isSel {
                            if doubleClick {
                                if aiComputing { applyWhenReady = true }
                                else { refreshPreview(); applyPreview() }
                            }
                        } else {
                            previewAIIntent(intent)
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: intent.icon)
                                .frame(width: 16)
                                .foregroundStyle(WorkspaceTokens.accent)
                            Text(L10n.tr(intent.title))
                                .lineLimit(1)
                            Spacer()
                            Text(L10n.tr("AI"))
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(WorkspaceTokens.accent.opacity(0.16), in: Capsule())
                                .foregroundStyle(WorkspaceTokens.accent)
                            if isSel && aiComputing {
                                ProgressView().controlSize(.mini)
                            } else if isSel {
                                Image(systemName: "checkmark").font(.caption)
                            }
                        }
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isSel ? WorkspaceTokens.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .disabled(s.source == nil)
                }

                ForEach(matchingStyleProfiles) { prof in
                    let isSel = selectedStyleProfileID == prof.id
                    Button {
                        editingNewPreset = false
                        hoveredID = nil
                        if isSel {
                            if doubleClick {
                                if aiComputing { applyWhenReady = true }
                                else { refreshPreview(); applyPreview() }
                            }
                        } else {
                            previewStylePreset(prof)
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "person.crop.rectangle.stack")
                                .frame(width: 16)
                                .foregroundStyle(WorkspaceTokens.accent)
                            Text(prof.name)
                                .lineLimit(1)
                            Spacer()
                            Text(L10n.tr("AI · 风格"))
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(WorkspaceTokens.accent.opacity(0.16), in: Capsule())
                                .foregroundStyle(WorkspaceTokens.accent)
                            if isSel && aiComputing {
                                ProgressView().controlSize(.mini)
                            } else if isSel {
                                Image(systemName: "checkmark").font(.caption)
                            }
                        }
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isSel ? WorkspaceTokens.accent.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .disabled(s.source == nil)
                }

                Button {
                    aiPreviewTask?.cancel(); aiPreviewTask = nil
                    s.previewPresetLive(nil)
                    s.inspectorUI.showPresets = false
                    dismiss()
                    DispatchQueue.main.async {
                        s.nativeAITab = .colorMatch
                        s.showNativeAI = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "swatchpalette")
                            .font(.system(size: 11))
                        Text(L10n.tr("参考图对色 / 自定义 AI 指令…"))
                            .font(.system(size: 11))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9.5))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                    .foregroundStyle(WorkspaceTokens.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .disabled(s.source == nil)
            }
        }
    }

    private func previewAIIntent(_ intent: NativeAIQuickIntent) {
        guard let src = s.source else { return }
        clearAISelection()
        s.previewPresetLive(nil)
        selection = nil
        hoveredID = nil
        selectedStyleProfileID = nil
        selectedAIIntentID = intent.id
        aiComputing = true
        let base = aiBaseSnapshot
        let targetID = s.current?.id
        let prompt = L10n.tr(intent.prompt)
        let url = s.current?.url
        aiPreviewTask = Task.detached(priority: .userInitiated) {
            let disp = url.flatMap { Engine.disparityBokehMask(for: $0, target: src.extent) }
            if Task.isCancelled { return }
            let res = NativePhotoPlanner.plan(instruction: prompt, source: src, base: base, disparityMask: disp)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled, s.current?.id == targetID, s.params == base, aiSelectionVisible else { return }
                aiComputing = false
                aiBaseRawParams = res.params
                activeAIStatus = "\(L10n.tr("已应用 AI 预设"))「\(L10n.tr(intent.title))」"
                refreshPreview()
                if applyWhenReady {
                    applyWhenReady = false
                    if activePreviewTarget == nil { applyPreview() }
                }
            }
        }
    }

    private func previewStylePreset(_ prof: PersonalStyleProfile) {
        guard let url = s.current?.url, s.source != nil, s.loadedPhotoID == s.current?.id else { return }
        clearAISelection()
        s.previewPresetLive(nil)
        selection = nil
        hoveredID = nil
        selectedAIIntentID = nil
        selectedStyleProfileID = prof.id
        aiComputing = true
        let base = aiBaseSnapshot
        let targetID = s.current?.id
        let directory = s.styleProfileDirectory
        let copyID = s.current?.virtualCopyID
        aiPreviewTask = Task.detached(priority: .userInitiated) {
            let result = PersonalStyleEngine.apply(profile: prof, toFile: url, base: base, strength: 1.0,
                                                   copyID: copyID, directory: directory, requireArchive: true)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled, s.current?.id == targetID, s.params == base, aiSelectionVisible else { return }
                aiComputing = false
                guard let res = result, s.styleProofIsCurrent(res.proof) else {
                    applyWhenReady = false
                    s.status = prof.confirmedPair == nil ? L10n.tr("无法读取原图，请重新打开照片")
                        : L10n.tr("无法复用估算，请检查原图、版本、成片和档案。")
                    return
                }
                styleProof = res.proof
                aiBaseRawParams = res.params
                activeAIStatus = res.status(prof)
                refreshPreview()
                if applyWhenReady {
                    applyWhenReady = false
                    if activePreviewTarget == nil { applyPreview() }
                }
            }
        }
    }
    @discardableResult
    private func movePreset(_ id: UUID, toGroup group: String) -> Bool {
        guard let idx = presets.firstIndex(where: { $0.id == id && !$0.builtin }) else { return false }
        var next = presets
        next[idx].group = group
        if store(next) {
            presets = next
            if !group.isEmpty {
                customGroups = WorkspacePresetGroupStore.add(group)
                collapsedGroups.remove("grp:\(group)")
            }
            return true
        }
        return false
    }
    private func dissolveGroup(_ group: String) {
        var next = presets
        var changed = false
        for i in next.indices where !next[i].builtin && next[i].group == group {
            next[i].group = ""
            changed = true
        }
        if changed {
            guard store(next) else { return }
            presets = next
        }
        customGroups = WorkspacePresetGroupStore.remove(group)
        if selectedGroup == group { selectedGroup = "" }
        if saveTargetGroup == group { saveTargetGroup = nil }
    }
    private func deleteGroup(_ group: String) {
        let next = presets.filter { $0.builtin || $0.group != group }
        if store(next) {
            presets = next
            customGroups = WorkspacePresetGroupStore.remove(group)
            if selectedGroup == group { selectedGroup = "" }
            if saveTargetGroup == group { saveTargetGroup = nil }
            if let sel = selection, !presets.contains(where: { $0.id == sel }) {
                selection = nil
                refreshPreview()
            }
        }
    }
    private func applyGroupPrompt(_ prompt: PresetGroupPrompt, name: String) {
        let clean = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        guard !clean.isEmpty else { return }
        switch prompt.mode {
        case .createEmptyGroup:
            customGroups = WorkspacePresetGroupStore.add(clean)
            if collection == .builtin { collection = .all }
            collapsedGroups.remove("grp:\(clean)")
            selectedGroup = clean
            saveTargetGroup = clean
        case .createForPreset(let id):
            guard movePreset(id, toGroup: clean) else { return }
        case .renameGroup(let old):
            var next = presets
            var changed = false
            for i in next.indices where !next[i].builtin && next[i].group == old {
                next[i].group = clean
                changed = true
            }
            if changed {
                guard store(next) else { return }
                presets = next
            }
            customGroups = WorkspacePresetGroupStore.rename(from: old, to: clean)
            if selectedGroup == old { selectedGroup = clean }
            if saveTargetGroup == old { saveTargetGroup = clean }
        }
        groupPrompt = nil
    }
    private func deletePreset(_ target: Preset) {
        guard !target.builtin else { return }
        let next = presets.filter { $0.id != target.id }
        if store(next) {
            presets = next
            if selection == target.id { selection = nil; refreshPreview() }
        }
    }
    private var importSummary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(s.presetImport.message).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !s.presetImport.running {
                HStack {
                    if !s.presetImport.failed.isEmpty {
                        Button(L10n.tr("失败清单")) { showingImportDetails = true }
                            .popover(isPresented: $showingImportDetails) {
                                VStack(alignment: .leading) {
                                    Text(L10n.tr("失败清单")).font(.headline)
                                    ScrollView {
                                        Text(s.presetImport.details).textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    HStack {
                                        Button(L10n.tr("复制清单")) {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(s.presetImport.details, forType: .string)
                                        }
                                        Spacer()
                                        Button(L10n.tr("完成")) { showingImportDetails = false }
                                    }
                                }.frame(width: 360, height: 210).padding().workspacePopoverSurface()
                            }
                        Button(L10n.tr("重试失败项")) { s.importPresetFiles(s.presetImport.failed) }
                    }
                    if s.presetImport.previous != nil {
                        Button(L10n.tr("撤回上次导入")) { if s.undoPresetImport() { load() } }
                    }
                    Spacer()
                    Button(L10n.tr("关闭")) { s.presetImport.message = "" }
                }.controlSize(.small)
            }
        }
    }

    private func handleDroppedProviders(_ providers: [NSItemProvider]) {
        let target = selectedGroup
        let state = s
        Task { @MainActor in
            var items: [WorkspacePresetImport.Input] = []
            for provider in providers {
                let url: URL? = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                }
                if let url { items.append(.init(url: url, group: target)) }
            }
            if items.isEmpty { state.presetImport.message = L10n.tr("无法读取拖入的文件，请使用导入按钮。") }
            else { state.importPresetFiles(items) }
        }
    }

    private func importLRPresets(targetGroup: String? = nil) {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        if let xmpType = UTType(filenameExtension: "xmp") { p.allowedContentTypes = [xmpType, .folder] }
        let target = targetGroup ?? selectedGroup
        let state = s
        p.begin { response in
            guard response == .OK, !p.urls.isEmpty else {
                state.inspectorUI.showPresets = true
                return
            }
            state.importPresetFiles(p.urls.map { .init(url: $0, group: target) })
            state.inspectorUI.showPresets = true
        }
    }
}

struct WorkspacePhotoInformation: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var metadata: [String:String] = [:]
    @State private var newKeyword: String = ""
    @State private var addingKeyword: Bool = false
    @FocusState private var keywordFocused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack { Text(L10n.tr("照片信息")).font(.system(size:16,weight:.semibold)); Spacer(); Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction) }
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
            Text(s.current?.url.lastPathComponent ?? L10n.tr("未选择照片")).font(.system(size:13,weight:.medium)).textSelection(.enabled)
            information("原图尺寸",value:s.sourceSize.width > 0 ? "\(Int(s.sourceSize.width)) × \(Int(s.sourceSize.height))" : "—")
            information("当前输出",value:s.displayFrame.map { "\(Int($0.editedExtent.width)) × \(Int($0.editedExtent.height))" } ?? "—")
            information("预览",value:s.displayFrame.map { "\($0.image.width) × \($0.image.height) · \($0.fullResolution ? L10n.tr("完整") : L10n.tr("代理"))" } ?? "—")
            ForEach(["相机","镜头","ISO","快门","光圈","拍摄时间"],id:\.self) { key in information(key,value:metadata[key] ?? "—") }
            if let serial = metadata["序列号"], !serial.isEmpty {
                information("序列号", value: serial)
            }
            WorkspaceHairlineDivider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("关键词")).font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.secondaryText)
                Text(L10n.tr("关键词由原片和全部虚拟副本共享，移除时也会同步。"))
                    .font(.caption).foregroundStyle(.secondary)
                if !s.currentKeywords.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(s.currentKeywords, id: \.self) { kw in
                                HStack(spacing: 3) {
                                    Text(kw).font(.system(size: 10.5))
                                    Button {
                                        if let id = s.current?.id { s.batchRemoveKeyword(kw, ids: [id]) }
                                    } label: {
                                        Image(systemName: "xmark").font(.system(size: 8))
                                    }.buttonStyle(WorkspacePlainButtonStyle())
                                        .accessibilityLabel(L10n.tr("从原片及所有副本移除关键词") + " " + kw)
                                }
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(WorkspaceTokens.accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }
                if addingKeyword {
                    HStack(spacing: 6) {
                        TextField(L10n.tr("添加关键词（回车保存）"), text: $newKeyword)
                            .textFieldStyle(WorkspaceTextFieldStyle())
                            .font(.system(size: 11))
                            .focused($keywordFocused)
                            .onSubmit { addKeyword() }
                            .disabled(s.current == nil)
                        Button(L10n.tr("添加")) { addKeyword() }
                            .controlSize(.small)
                            .disabled(s.current == nil || newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button {
                            cancelKeywordEdit()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .help(L10n.tr("取消"))
                        .accessibilityLabel(L10n.tr("取消"))
                    }
                } else {
                    Button {
                        addingKeyword = true
                        DispatchQueue.main.async { keywordFocused = true }
                    } label: {
                        Label(L10n.tr("添加关键词"), systemImage: "plus")
                            .font(.system(size: 11))
                    }
                    .controlSize(.small)
                    .disabled(s.current == nil)
                }
            }
            .disabled(s.editingLocked || !s.metadataActionsAvailable)
            WorkspaceHairlineDivider()
            Text(s.current?.url.path ?? "—").font(.system(size:11)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Button(L10n.tr("在访达中显示")) { if let url = s.current?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }.disabled(s.current == nil)
            if s.sidecarReadFailed {
                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.tr("旁档损坏，照片处于只读保护模式"), systemImage: "lock.trianglebadge.exclamationmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(WorkspaceTokens.warning)
                    Button(L10n.tr("备份损坏旁档并解锁编辑")) {
                        s.recoverReadOnlyPhotoByBackingUpCorruptSidecar()
                    }
                    .controlSize(.small)
                }
            }
            if let error = s.workflowError { Label(error,systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
                }
            }
            .frame(maxHeight: 420)
        }.padding(16).frame(width:330).workspacePopoverSurface()
            .task(id:s.current?.url) {
                cancelKeywordEdit()
                let targetURL = s.current?.url
                let loaded = await Task.detached(priority: .userInitiated) {
                    WorkspacePhotoMetadata.read(targetURL)
                }.value
                guard !Task.isCancelled else { return }
                metadata = loaded
            }
            .onDisappear { cancelKeywordEdit() }
    }
    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let id = s.current?.id, s.batchAddKeyword(trimmed, ids: [id]) { newKeyword = "" }
    }
    private func cancelKeywordEdit() {
        addingKeyword = false
        keywordFocused = false
        newKeyword = ""
        if NSApp?.keyWindow?.firstResponder is NSTextView || NSApp?.keyWindow?.firstResponder is NSTextField {
            NSApp?.keyWindow?.makeFirstResponder(nil)
        }
    }
    private func information(_ name:String,value:String) -> some View {
        HStack(alignment:.firstTextBaseline) { Text(L10n.tr(name)).foregroundStyle(WorkspaceTokens.secondaryText); Spacer(); Text(value).textSelection(.enabled) }.font(.system(size:12))
    }
}

enum WorkspacePhotoMetadata {
    /// 快门显示（V07）：只有倒数接近整数（如 1/125、1/4）才用分数；
    /// 0.4 / 0.6 / 0.8 秒保留小数秒，避免被四舍五入成「1/1 s」。
    static func shutterText(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "—" }
        if seconds < 1 {
            let reciprocal = 1.0 / seconds
            let denominator = reciprocal.rounded()
            if denominator >= 2, abs(reciprocal - denominator) / denominator <= 0.02 {
                return "1/\(Int(denominator)) s"
            }
            let oneDecimal = (seconds * 10).rounded() / 10
            if abs(oneDecimal - seconds) <= 0.005 { return String(format: "%.1f s", oneDecimal) }
            return String(format: "%.2f s", seconds)
        }
        if abs(seconds.rounded() - seconds) <= 0.005 { return String(format: "%.0f s", seconds.rounded()) }
        let oneDecimal = (seconds * 10).rounded() / 10
        if abs(oneDecimal - seconds) <= 0.005 { return String(format: "%.1f s", oneDecimal) }
        return String(format: "%.2f s", seconds)
    }

    static func read(_ url:URL?) -> [String:String] {
        guard let url, let src = CGImageSourceCreateWithURL(url as CFURL,nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any] else { return [:] }
        let exif = p[kCGImagePropertyExifDictionary as String] as? [String:Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String:Any] ?? [:]
        var result:[String:String] = [:]
        result["相机"] = tiff[kCGImagePropertyTIFFModel as String] as? String
        let serial = CameraRatingReader.extractImageIOSerialNumber(from: p)
        if !serial.isEmpty {
            result["序列号"] = serial
        } else {
            let fastSerial = CameraRatingReader.readFastMetadata(url: url).cameraSerial
            if !fastSerial.isEmpty { result["序列号"] = fastSerial }
        }
        result["镜头"] = exif[kCGImagePropertyExifLensModel as String] as? String
        result["拍摄时间"] = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = iso.first { result["ISO"] = first.stringValue }
        if let f = exif[kCGImagePropertyExifFNumber as String] as? NSNumber { result["光圈"] = "ƒ/"+f.stringValue }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? Double, t > 0 { result["快门"] = shutterText(t) }
        return result
    }
}
