import SwiftUI
import CoreImage
import UniformTypeIdentifiers

// MARK: - 便捷改参（拖动时实时渲染，松手才进历史栈）
extension AppState {
    func set<T>(_ kp: WritableKeyPath<EditParams, T>, _ v: T) {
        if showBefore || splitComparison || lensCompare {
            showBefore = false
            splitComparison = false
            lensCompare = false
        }
        params[keyPath: kp] = v
        render()
    }
    func endEdit() {
        guard cropSession == nil else { return }
        history.push(params)
        updateTutorialMilestones()
        reloadSourceIfRawSettingsChanged()
        saveCurrent()
    }
}

// MARK: - 通用滑块行
enum SliderRoundTripPolicy {
    /// A native slider can echo a few ULPs of normalization noise while refreshing.
    /// It is not an edit and must not change the stored photo parameters.
    static func isEdit(_ proposed: Double, current: Double, range: ClosedRange<Double>) -> Bool {
        guard proposed.isFinite, current.isFinite else { return false }
        let tolerance = 8 * max(max(current.ulp, proposed.ulp), (range.upperBound - range.lowerBound).ulp)
        return abs(proposed - current) > tolerance
    }
}

private struct ParameterRowIdentityModifier: ViewModifier {
    let parameterID: String?
    func body(content: Content) -> some View {
        if let parameterID { content.id(parameterID) }
        else { content }
    }
}

struct SliderRow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var photoState: AppState
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var response: Double = 1
    var defaultValue: Double = 0
    var unit = ""
    var decimals: Int? = nil
    var step: Double = 1
    var photoScoped = true
    var parameterID: String? = nil
    var onEdit: () -> Void = {}
    @State private var draft = ""
    @State private var initialDraft = ""
    @State private var invalid = false
    @State private var inputToken: ParameterEditCoordinator.Token?
    @State private var sliderToken: ParameterEditCoordinator.Token?
    @State private var localStart: Double = 0
    @State private var sliderActive = false
    @State private var sliderCancelled = false
    @State private var numericActive = false
    @FocusState private var focused: Bool
    private var precision: Int { decimals ?? (range.upperBound - range.lowerBound >= 50 ? 0 : 2) }
    private var formatted: String { String(format:"%.*f",precision,value) }
    private var modified: Bool { value != defaultValue }
    private var bipolar: Bool { range.lowerBound < 0 && range.upperBound > 0 }
    private var shortcutFocused: Bool {
        guard let parameterID else { return false }
        return photoState.activeParameterHighlighted && photoState.activeParameterID == parameterID
    }
    private func position(_ v: Double) -> Double {
        let span = range.upperBound - range.lowerBound
        if response == 1 { return (v-range.lowerBound)/span }
        if bipolar {
            let n = min(max(v/max(abs(range.lowerBound),abs(range.upperBound)),-1),1)
            return ((n < 0 ? -1 : 1)*pow(abs(n),1/response)+1)/2
        }
        return pow(min(max((v-range.lowerBound)/span,0),1),1/response)
    }
    private func actual(_ position: Double) -> Double {
        let u = min(max(position,0),1), span = range.upperBound-range.lowerBound
        if response == 1 { return range.lowerBound+u*span }
        if bipolar { let n = (u-0.5)*2; return (n < 0 ? -1 : 1)*pow(abs(n),response)*max(abs(range.lowerBound),abs(range.upperBound)) }
        return range.lowerBound+pow(u,response)*span
    }
    private var sliderBinding: Binding<Double> {
        Binding(get:{ position(value) },set:{ next in
            guard !sliderCancelled else { return }
            if photoScoped, let sliderToken, !photoState.parameterEdits.valid(sliderToken) { sliderCancelled = true; return }
            let candidate = actual(next)
            guard SliderRoundTripPolicy.isEdit(candidate,current:value,range:range) else { return }
            beginSlider(); value = candidate
        })
    }
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:6) {
                Text(L10n.tr(label)).font(.system(size:12)).foregroundStyle(WorkspaceTokens.primaryText)
                    .lineLimit(1).help(L10n.tr(label))
                if modified { Circle().fill(WorkspaceTokens.accent).frame(width:3,height:3).accessibilityLabel(L10n.tr("已修改")) }
                Spacer(minLength:4)
                if !unit.isEmpty { Text(L10n.tr(unit)).font(.system(size:10)).foregroundStyle(WorkspaceTokens.secondaryText) }
                TextField(L10n.tr(label),text:$draft)
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .font(.system(size:11,design:.monospaced)).monospacedDigit()
                    .foregroundStyle(invalid ? WorkspaceTokens.error : WorkspaceTokens.primaryText)
                    .padding(.horizontal,6).frame(width:62,height:22)
                    .background(WorkspaceTokens.readoutColor,in:RoundedRectangle(cornerRadius:5))
                    .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(invalid ? WorkspaceTokens.error : focused ? WorkspaceTokens.accent : WorkspaceTokens.hairline,lineWidth:focused || invalid ? 1.5 : 0.5).allowsHitTesting(false))
                    .focused($focused).onSubmit { commitInput(leaving:false) }
                    .onExitCommand { cancelInput() }
                    .onChange(of:focused) { _, active in if active { startInput() } else { commitInput(leaving:true) } }
                    .accessibilityLabel(L10n.tr(label+"数值")).accessibilityHint(L10n.tr(invalid ? "请输入有效数字" : "Enter确认，Esc取消"))
                    .help(L10n.tr("输入数值，Enter确认，Esc取消；范围 \(range.lowerBound) 至 \(range.upperBound)"))
            }.frame(height:24)
            ZStack(alignment:.leading) {
                Slider(value:sliderBinding,in:0...1) { editing in
                    if editing { sliderCancelled = false; beginSlider() }
                    else { if sliderActive { finishSlider() }; sliderCancelled = false }
                }.controlSize(.mini).tint(WorkspaceTokens.accent).accessibilityLabel(L10n.tr(label+"滑杆"))
                GeometryReader { g in
                    Rectangle().fill(WorkspaceTokens.secondaryText.opacity(0.5)).frame(width:1,height:4)
                        .position(x:6+CGFloat(position(defaultValue))*(g.size.width-12),y:g.size.height/2)
                }.allowsHitTesting(false)
            }.frame(height:18)
            if invalid { Text(L10n.tr("请输入有效数字")).font(.system(size:10)).foregroundStyle(WorkspaceTokens.error).frame(maxWidth:.infinity,alignment:.trailing) }
        }.frame(minHeight:44)
        .background(shortcutFocused ? WorkspaceTokens.accent.opacity(0.085) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(alignment: .leading) {
            if shortcutFocused {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(WorkspaceTokens.accent)
                    .frame(width: 2.5, height: 28)
                    .offset(x: -5)
            }
        }
        .modifier(ParameterRowIdentityModifier(parameterID: parameterID))
        .onHover { inside in
            guard let parameterID else { return }
            if inside { photoState.hoveredParameterID = parameterID }
            else if photoState.hoveredParameterID == parameterID { photoState.hoveredParameterID = nil }
        }
        .onAppear { draft = formatted }
        .onChange(of:value) { _, _ in if !focused { draft = formatted } }
        .onChange(of:photoState.parameterInputGeneration) { _, _ in resetInput() }
        .onExitCommand {
            if numericActive { cancelInput() }
            else if sliderToken != nil { photoState.parameterEdits.invalidate(); sliderToken = nil }
        }
        .contextMenu { Button(L10n.tr("复位")+label) { photoState.parameterEdits.invalidate(); if value != defaultValue { value = defaultValue; onEdit() } }.disabled(!modified) }
    }
    private func startInput() {
        initialDraft = String(value); draft = initialDraft; invalid = false; numericActive = true
        if photoScoped { inputToken = photoState.parameterEdits.begin(finish:{ commitInput(leaving:true) },cancel:{ resetInput() }) }
    }
    private func commitInput(leaving: Bool) {
        guard numericActive else { return }
        if photoScoped && !photoState.parameterEdits.valid(inputToken) { resetInput(); return }
        guard draft != initialDraft else { finishInput(); return }
        guard let parsed = ParameterInputPolicy.value(draft,in:range) else {
            invalid = true
            if leaving { cancelInput() }
            return
        }
        if photoScoped { _ = photoState.parameterEdits.complete(inputToken) }
        numericActive = false
        if parsed != value { value = parsed; onEdit() }
        resetInput()
    }
    private func finishInput() {
        if photoScoped { _ = photoState.parameterEdits.complete(inputToken) }
        resetInput()
    }
    private func resetInput() {
        let wasSlider = sliderActive
        if sliderActive { sliderCancelled = true }
        numericActive = false; inputToken = nil; sliderToken = nil; sliderActive = false; invalid = false; draft = formatted; focused = false
        if wasSlider, photoScoped { photoState.cancelInteractiveEdit() }
    }
    private func cancelInput() {
        if photoScoped && photoState.parameterEdits.valid(inputToken) { photoState.parameterEdits.invalidate() }
        resetInput()
    }
    private func beginSlider() {
        guard !sliderActive else { return }
        sliderActive = true; localStart = value
        if let parameterID {
            photoState.activeParameterID = parameterID
            photoState.activeParameterHighlighted = true
        }
        if photoScoped {
            photoState.beginInteractiveEdit()
            sliderToken = photoState.parameterEdits.begin()
        }
    }
    private func finishSlider() {
        if photoScoped { guard photoState.parameterEdits.complete(sliderToken) else { sliderToken = nil; return } }
        sliderToken = nil; sliderActive = false
        if photoScoped { photoState.endInteractiveEdit() }
        if value != localStart { onEdit() }
    }
}

// MARK: - 主窗口
#if PHOS_TESTING || PHOS_BASELINE || PHOS_APPEARANCE_TEST || DEBUG
// Retained only for historical baselines and developer previews.
struct MainWindow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            Divider()
            HSplitView {
                BrowserPane().frame(minWidth: 200, idealWidth: 250, maxWidth: 380)
                VStack(spacing: 0) {
                    CanvasPane()
                    HistogramBar()
                }
                .overlay(alignment: .leading) { Rectangle().fill(Color(nsColor: .rfDivider)).frame(width: 1) }
                .overlay(alignment: .trailing) { Rectangle().fill(Color(nsColor: .rfDivider)).frame(width: 1) }
                .frame(minWidth: 520)
                InspectorPane().frame(minWidth: 300, idealWidth: 340, maxWidth: 420)
                    .disabled(s.source == nil)
            }
            StatusBar()
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .top) { Rectangle().fill(Color.accentColor.opacity(0.65)).frame(height: 2) }
        .disabled(s.syncRunning)
        .sheet(isPresented: $s.showExport) { ExportSheet() }
        .sheet(isPresented: $s.showBatch) { BatchSheet() }
        .sheet(isPresented: $s.showMerge) { MergeSheet() }
        .sheet(isPresented: $s.showSync) { SyncSheet() }
        .sheet(isPresented: $s.showSnapshots) { SnapshotSheet() }
        .alert(L10n.tr("操作未完成"), isPresented: Binding(get: { s.workflowError != nil },
                                                set: { if !$0 { s.workflowError = nil } })) {
            Button(L10n.tr("好")) { s.workflowError = nil }
        } message: { Text(L10n.tr(s.workflowError ?? "")) }
    }
}

#endif

// MARK: - 顶栏
struct TopBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        HStack(spacing: 6) {
            ToolButton(systemImage: "folder", title: L10n.tr("打开文件夹（⌘O）")) {
                let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                if p.runModal() == .OK, let u = p.url { s.openFolder(u) }
            }
            ToolDivider()
            ToolButton(systemImage: "square.on.square", title: L10n.tr("前后对比（⌘B）"),
                       active: s.showBefore) { s.showBefore.toggle() }
            ToolDivider()
            PillToggle(title: "全像素", isOn: $s.fullResPreview,
                       helpText: "关：预览走 2200px 代理图（快）。开：整条管线按原图全分辨率渲染（慢但所见即所得）")
            PillButton(title: "1:1", active: s.oneToOne,
                       helpText: "按屏幕像素 1:1 显示，检查锐度用") {
                s.fullResPreview = true
                s.oneToOne.toggle()
            }
            ToolDivider()
            ToolButton(systemImage: "arrow.uturn.backward", title: L10n.tr("撤销（⌘Z）"),
                       disabled: !s.history.canUndo) { s.undo() }
            ToolButton(systemImage: "arrow.uturn.forward", title: L10n.tr("重做（⇧⌘Z）"),
                       disabled: !s.history.canRedo) { s.redo() }
            ToolDivider()
            Menu {
                ForEach(s.loadPresets()) { p in
                    Button(p.name) { s.commit(p.params) }
                }
                Divider()
                Button(L10n.tr("保存当前为预设…")) { savePreset() }
            } label: {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 30, height: 26)
                    .foregroundStyle(Color.primary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(L10n.tr("预设"))
            ToolButton(systemImage: "clock.arrow.circlepath", title: L10n.tr("命名快照"),
                       disabled: s.source == nil) { s.showSnapshots = true }
            ToolButton(systemImage: "doc.on.doc", title: L10n.tr("复制调整"),
                       disabled: s.source == nil) { s.copyAdjustments() }
            ToolButton(systemImage: "arrow.triangle.2.circlepath", title: L10n.tr("同步调整"),
                       disabled: s.source == nil) { s.showSync = true }
            ToolDivider()
            ToolButton(systemImage: "square.and.arrow.down", title: L10n.tr("导出当前照片（⌘E）")) {
                s.showExport = true
            }
            ToolButton(systemImage: "tray.and.arrow.down", title: L10n.tr("批量导出")) {
                s.showBatch = true
            }
            ToolDivider()
            ToolButton(systemImage: "scissors", title: L10n.tr("裁剪（⌘R）"),
                       active: s.cropMode, shortcut: "r") { s.toggleCropMode() }
            ToolButton(systemImage: "rectangle.stack", title: L10n.tr("多重曝光合成（⇧⌘M）")) {
                s.showMerge = true
            }
            Spacer()
            if s.previewing {
                ProgressView().controlSize(.small).padding(.trailing, 2)
            }
            Text(s.current?.url.lastPathComponent ?? "未打开")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.trailing, 4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    func savePreset() {
        let a = NSAlert()
        a.messageText = "预设名称"
        a.addButton(withTitle: L10n.tr("保存")); a.addButton(withTitle: L10n.tr("取消"))
        let tf = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        tf.placeholderString = L10n.tr("我的风格")
        a.accessoryView = tf
        guard a.runModal() == .alertFirstButtonReturn, !tf.stringValue.isEmpty else { return }
        var ps = s.loadPresets()
        ps.append(Preset(name: tf.stringValue, params: s.params))
        s.savePresets(ps)
    }
}

// MARK: - 浏览器
struct BrowserPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    let cols = [GridItem(.adaptive(minimum: 92), spacing: 8)]
    var visibleCount: Int {
        s.items.filter { s.filterRating == 0 || $0.rating >= s.filterRating }.count
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text(s.folder?.lastPathComponent ?? "未选择文件夹")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Text(L10n.tr("\(visibleCount)"))
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color(nsColor: .rfPill)))
                Menu {
                    Button(L10n.tr("全部")) { s.filterRating = 0 }
                    ForEach(1...5, id: \.self) { r in
                        Button(L10n.tr("≥ \(r) 星")) { s.filterRating = r }
                    }
                } label: {
                    Image(systemName: s.filterRating == 0 ? "line.3.horizontal.decrease" : "star.fill")
                        .font(.system(size: 11))
                        .frame(width: 22, height: 20)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 9).padding(.vertical, 7)

            ScrollView {
                LazyVGrid(columns: cols, spacing: 8) {
                    ForEach(Array(s.items.enumerated()), id: \.element.id) { idx, it in
                        if s.filterRating == 0 || it.rating >= s.filterRating {
                            ThumbCell(item: it, selected: idx == s.currentIndex)
                                .onTapGesture {
                                    if NSEvent.modifierFlags.contains(.command) {
                                        if s.selectedPhotos.contains(it.id) { s.selectedPhotos.remove(it.id) }
                                        else { s.selectedPhotos.insert(it.id) }
                                    } else if NSEvent.modifierFlags.contains(.shift) {
                                        let start = max(0, min(s.currentIndex, idx)), end = max(s.currentIndex, idx)
                                        for index in start...end where s.filterRating == 0 || s.items[index].rating >= s.filterRating {
                                            s.selectedPhotos.insert(s.items[index].id)
                                        }
                                    } else { s.select(idx) }
                                }
                                .overlay(alignment: .topLeading) {
                                    Button {
                                        if s.selectedPhotos.contains(it.id) { s.selectedPhotos.remove(it.id) }
                                        else { s.selectedPhotos.insert(it.id) }
                                    } label: {
                                        Image(systemName: s.selectedPhotos.contains(it.id) ? "checkmark.square.fill" : "square")
                                            .foregroundStyle(.white)
                                            .padding(4).background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
                                    }.buttonStyle(.plain).help(L10n.tr("选择用于同步：\(it.url.lastPathComponent)"))
                                        .padding(3)
                                }
                        }
                    }
                }
                .padding(8)
            }
            Divider()
            HStack {
                Text(L10n.tr("已选 \(s.selectedPhotos.count)")).font(.caption).monospacedDigit()
                Spacer()
                ToolButton(systemImage: "checkmark.square", title: L10n.tr("选择当前筛选的所有照片")) {
                    s.selectedPhotos = Set(s.items.filter { s.filterRating == 0 || $0.rating >= s.filterRating }.map(\.id))
                }
                ToolButton(systemImage: "xmark", title: L10n.tr("清除选择")) { s.selectedPhotos = [] }
                ToolButton(systemImage: "arrow.triangle.2.circlepath", title: L10n.tr("同步所选照片"),
                           disabled: s.selectedPhotos.isEmpty || s.source == nil) { s.showSync = true }
            }.padding(6)
        }
        .background(Color(nsColor: .controlBackgroundColor))
    }
}

struct ThumbCell: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: PhotoItem
    let selected: Bool
    @State private var hover = false
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let cg = item.thumb {
                    Image(decorative: cg, scale: 1).resizable().scaledToFill()
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            .frame(width: 92, height: 92).clipped()
            .cornerRadius(6)

            HStack(spacing: 1) {
                ForEach(1...5, id: \.self) { i in
                    Image(systemName: i <= item.rating ? "star.fill" : "star")
                        .font(.system(size: 7))
                        .foregroundStyle(i <= item.rating ? .yellow : .white.opacity(0.75))
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(.black.opacity(0.45), in: Capsule())
            .padding(4)

            if item.picked {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .green)
                    .font(.system(size: 15))
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .scaleEffect(hover && !selected ? 1.03 : 1)
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(selected ? Color.accentColor : Color(nsColor: .rfCardBorder),
                    lineWidth: selected ? 2.5 : 0.5))
        .shadow(color: selected ? Color.accentColor.opacity(0.35) : .clear,
                radius: 5, x: 0, y: 2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hover)
        .onHover { hover = $0 }
    }
}

// MARK: - 画布
struct CanvasPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @ObservedObject var session: WorkspaceSessionState = WorkspaceSessionState(persist: false)
    @State private var canvasSize: CGSize = .zero
    @State private var gestureScale: CGFloat?
    enum DragOwner: Equatable {
        case pan, picker, retouch, gradient, mask, ignored
    }
    @State private var dragOwner: DragOwner?
    @State private var dragPhoto: UUID?
    @State private var panOrigin: CGRect?
    @State private var loadingView: (id: UUID, rect: CGRect)?
    private var usingHand: Bool { dragOwner.map { $0 == .pan } ?? s.temporaryPan }
    @State private var isDraggingPan = false
    @State private var maskOrigin: Mask?
    @State private var maskGestureStart: CGPoint?
    @State private var drawingStart: CGPoint?
    @State private var drawingOriginal: Mask?
    @State private var maskOriginSize: CGSize = .zero
    @State private var lastBrush: CGPoint?
    private enum BrushCursorKind {
        case retouch
        case maskPaint
        case maskErase
    }

    private struct BrushCursorSpec {
        let radius: Double
        let innerFactor: Double
        let kind: BrushCursorKind
    }

    @State private var painting = false
    @State private var sampled = false
    @State private var maskToken: ParameterEditCoordinator.Token?
    @State private var retouchDraft: RetouchSpot?
    @State private var retouchAdjustingSource = false
    @State private var retouchToken: ParameterEditCoordinator.Token?
    @State private var retouchHandleToken: ParameterEditCoordinator.Token?
    @State private var canvasHoverLocation: CGPoint?
    @State private var originalViewport = CanvasViewport()

    private var activeBrushCursorSpec: BrushCursorSpec? {
        guard !s.cropMode, !s.showBefore, !usingHand, !s.splitComparison,
              !s.guidedUprightActive, !s.straightenLineToolActive,
              !s.whiteBalancePicker, !s.pointColorPicker, !s.bokehFocusPicker else { return nil }
        if s.retouchActive {
            guard retouchDraft == nil else { return nil }
            let f = min(max(s.retouchFeather, 0.05), 1.0)
            return BrushCursorSpec(radius: s.retouchRadius, innerFactor: max(0.05, 1.0 - f * 0.45), kind: .retouch)
        }
        guard s.maskDrawingKind == nil,
              let id = s.selectedMask,
              let m = s.params.masks.first(where: { $0.id == id }) else { return nil }
        if s.maskTool == .paint {
            let f = min(max(s.brushFeather, 0), 1)
            return BrushCursorSpec(radius: s.brushRadius, innerFactor: max(0.05, 1.0 - f), kind: .maskPaint)
        }
        if s.maskTool == .erase {
            let f = min(max(s.brushFeather, 0), 1)
            return BrushCursorSpec(radius: s.brushRadius, innerFactor: max(0.05, 1.0 - f), kind: .maskErase)
        }
        if let compID = s.selectedMaskComponentID,
           let comp = m.components.first(where: { $0.id == compID }) {
            if comp.kind == .brush || comp.kind == .depth {
                let f = min(max(comp.feather, 0), 1)
                return BrushCursorSpec(radius: s.brushRadius, innerFactor: max(0.05, 1.0 - f), kind: .maskPaint)
            }
            return nil
        }
        if m.kind == .brush || m.kind == .depth {
            let f = min(max(m.feather, 0), 1)
            return BrushCursorSpec(radius: s.brushRadius, innerFactor: max(0.05, 1.0 - f), kind: .maskPaint)
        }
        return nil
    }

    /// 当前可以在画布上直接拖控制点的蒙版：位置调整模式、非裁剪、非对比、非取样或污点修复。
    private var editableMask: Mask? {
        guard !s.cropMode, !s.showBefore, !s.whiteBalancePicker, !s.pointColorPicker, !s.bokehFocusPicker, !s.splitComparison, !s.retouchActive, s.maskTool == .position else { return nil }
        if let draft = s.maskDraft { return draft }
        guard let id = s.selectedMask,
              let m = s.params.masks.first(where: { $0.id == id }) else { return nil }
        if let compID = s.selectedMaskComponentID,
           let comp = m.components.first(where: { $0.id == compID }),
           comp.kind == .linear || comp.kind == .radial {
            return comp.asMask()
        }
        return m
    }

    private var retouchTransform: RetouchSpaceTransform {
        RetouchSpaceTransform(preStraightenSize: s.preStraightenImageSize(), params: s.params)
    }

    private var preciseTool: Bool {
        s.cropMode || s.whiteBalancePicker || s.pointColorPicker || s.retouchActive || s.guidedUprightActive || s.straightenLineToolActive || s.selectedMask != nil || s.maskDrawingKind != nil
    }

    /// 只有交互式蒙版组件（或处于涂绘/擦除工具）会消费画布拖拽；仅选中 AI 蒙版定位时应放行画布平移。
    static func maskConsumesCanvasDrag(mask: Mask, componentID: UUID?, tool: MaskTool) -> Bool {
        if tool != .position { return true }
        let interactiveKind: (MaskKind) -> Bool = { kind in
            switch kind {
            case .brush, .depth, .linear, .radial, .colorRange, .luminanceRange:
                return true
            case .subject, .person, .foreground, .sky, .background,
                 .faceSkin, .bodySkin, .eyes, .eyebrows, .lips, .teeth, .hair, .clothes:
                return false
            }
        }
        if let componentID, let comp = mask.components.first(where: { $0.id == componentID }) {
            return interactiveKind(comp.kind)
        }
        return interactiveKind(mask.kind)
    }

    static func canPanCanvas(temporaryPan: Bool, oneToOne: Bool, viewportMode: CanvasViewMode,
                             imageRect: CGRect, safeCanvas: CGRect) -> Bool {
        !imageRect.isEmpty && !safeCanvas.isEmpty
    }

    private func updateLoadingRect(_ rect: CGRect, in area: CGRect) {
        guard let id = s.current?.id, !rect.isEmpty else { return }
        loadingView = (id, CanvasViewport.bounded(rect, in: area))
    }

    private func layout(_ size: CGSize) -> WorkspaceLayout {
        WorkspaceLayout.resolve(size: size, topInset: session.topInset, browserVisible: session.browserVisible,
                                inspectorVisible: session.inspectorVisible, mode: session.mode,
                                dock: session.resolvedDock,
                                browserWidth: session.browserWidth, inspectorWidth: session.inspectorWidth)
    }
    private var usesSharedOriginalViewport: Bool {
        CanvasViewport.sharesOriginalViewport(
            params: s.params,
            editedExtent: s.previewFrame?.editedExtent,
            sourceExtent: s.source?.extent
        )
    }

    private var activeViewport: CanvasViewport {
        (s.showBefore && !usesSharedOriginalViewport) ? originalViewport : session.viewport
    }

    private func setActiveViewport(_ next: CanvasViewport) {
        if s.showBefore && !usesSharedOriginalViewport {
            originalViewport = next
        } else {
            session.viewport = next
        }
    }

    private func imageRect(_ frame: PreviewFrame?, layout: WorkspaceLayout) -> CGRect {
        guard let frame else { return .zero }
        var safe = layout.safeCanvas
        if s.cropMode { safe.origin.y += 46; safe.size.height = max(1, safe.height - 118) }
        if s.cropMode { return DisplayTransform.rect(bitmap: frame.bitmapSize, in: safe, fill: false) }
        let vp = activeViewport
        if s.oneToOne {
            let factor = 1 / max(session.backingScale, 1)
            let size = frame.fullResolution
                ? CGSize(width: CGFloat(frame.image.width) * factor, height: CGFloat(frame.image.height) * factor)
                : CGSize(width: frame.editedExtent.width * factor, height: frame.editedExtent.height * factor)
            let c = vp.editedImageCenter
            return CGRect(x: safe.midX - c.x * size.width, y: safe.midY - (1 - c.y) * size.height,
                          width: size.width, height: size.height)
        }
        if vp.mode == .manual {
            let factor = vp.screenPixelsPerEditedPixel / max(session.backingScale, 1)
            let size = CGSize(width: frame.editedExtent.width * factor, height: frame.editedExtent.height * factor)
            let center = vp.editedImageCenter
            return CGRect(x: safe.midX - center.x * size.width, y: safe.midY - (1 - center.y) * size.height,
                          width: size.width, height: size.height)
        }
        return DisplayTransform.rect(bitmap: frame.bitmapSize, in: session.usesFill ? layout.canvas : safe, fill: session.usesFill)
    }
    private var frame: PreviewFrame? {
        guard let frame = s.displayFrame, frame.key.photoID == s.current?.id else { return nil }
        let purpose: PreviewPurpose = s.showBefore ? .beforeOriginal : s.cropMode ? .cropReference : .edited
        return frame.key.purpose == purpose ? frame : nil
    }
    var body: some View {
        GeometryReader { geo in
            let shell = layout(geo.size)
            ZStack(alignment: .topLeading) {
                if session.mode == .browse {
                    ZStack(alignment: .topLeading) {
                        StudioStyle.canvas
                        BridgeStageView(session: session)
                            .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                            .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                    }
                    if session.quickReviewActive {
                        BridgeQuickReviewOverlay(session: session)
                            .frame(width: max(1, geo.size.width), height: max(1, geo.size.height))
                    }
                } else {
                    switch s.canvasDisplayMode {
                    case .grid:
                        ZStack(alignment: .topLeading) {
                            StudioStyle.canvas
                            GridCanvasView()
                                .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                        }
                    case .compare:
                        ZStack(alignment: .topLeading) {
                            StudioStyle.canvas
                            CompareCanvasView()
                                .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                        }
                    case .reference:
                        ZStack(alignment: .topLeading) {
                            StudioStyle.canvas
                            ReferenceCanvasView()
                                .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                        }
                    case .single:
                        singleCanvas(geo: geo, shell: shell)
                    }
                }
                if s.tutorialActive {
                    InteractiveCoachBanner()
                        .frame(maxWidth: min(720, max(280, shell.safeCanvas.width - 24)))
                        .frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height, alignment: .bottom)
                        .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                }
            }
            .onAppear { canvasSize = geo.size }
            .onChange(of: geo.size) { _, size in canvasSize = size }
            .onChange(of: s.current?.id) { _, _ in
                dragOwner = nil; dragPhoto = nil; loadingView = nil
                retouchDraft = nil; retouchAdjustingSource = false; retouchToken = nil
                maskOrigin = nil; maskGestureStart = nil; lastBrush = nil
                drawingStart = nil; drawingOriginal = nil; painting = false; sampled = false; maskToken = nil
                session.resetManualViewport()
                originalViewport = CanvasViewport()
                panOrigin = nil
                isDraggingPan = false
                gestureScale = nil
            }
            .onChange(of: s.canvasResetID) { _, _ in
                loadingView = nil
                session.viewport.editedImageCenter = CGPoint(x: 0.5, y: 0.5)
                originalViewport = CanvasViewport()
                panOrigin = nil
                isDraggingPan = false
                gestureScale = nil
            }
            .onDisappear {
                dragOwner = nil; panOrigin = nil; loadingView = nil
                isDraggingPan = false
            }
        }
        .overlay(alignment: .top) {
            if let hud = s.parameterHUD {
                GeometryReader { geo in
                    let shell = layout(geo.size)
                    ParameterAdjustHUDView(hud: hud)
                        .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + 34)
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
                .animation(.easeOut(duration: 0.14), value: s.parameterHUD?.id)
            }
        }
    }

    @ViewBuilder
    private func singleCanvas(geo: GeometryProxy, shell: WorkspaceLayout) -> some View {
        let displayed = frame
        let rect = imageRect(displayed, layout: shell)
        let pixelReady = s.oneToOne && displayed?.fullResolution == true
        let currentViewport = activeViewport
        let activeMaskConsumesDrag: Bool = {
            guard !s.showBefore, !usingHand, !s.splitComparison,
                  let id = s.selectedMask,
                  let m = s.params.masks.first(where: { $0.id == id }) else { return false }
            return Self.maskConsumesCanvasDrag(mask: m, componentID: s.selectedMaskComponentID, tool: s.maskTool)
        }()
        let activeToolConsumesDrag = !usingHand && !s.splitComparison && (
            s.whiteBalancePicker || s.pointColorPicker || s.bokehFocusPicker
            || (!s.showBefore && (s.retouchActive || s.maskDrawingKind != nil || activeMaskConsumesDrag))
        )
        let placeholderCG: CGImage? = {
            guard displayed == nil, !s.cropMode, !s.showBefore,
                  let cur = s.current,
                  s.params.rotation == 0, !s.params.flipped,
                  s.params.cropW >= 0.999, s.params.cropH >= 0.999 else { return nil }
            if let fc = s.fastCullPreview, fc.photoID == cur.id { return fc.image }
            return s.cachedFastCullPreview(for: cur.url) ?? cur.thumb
        }()
        let activeFallbackCG: CGImage? = displayed?.image ?? placeholderCG
        let activeRect: CGRect = {
            if displayed != nil { return rect }
            if let pending = loadingView, pending.id == s.current?.id, placeholderCG != nil { return pending.rect }
            if let pcg = placeholderCG {
                return DisplayTransform.rect(
                    bitmap: CGSize(width: pcg.width, height: pcg.height),
                    in: session.usesFill ? shell.canvas : shell.safeCanvas,
                    fill: session.usesFill
                )
            }
            return .zero
        }()
        let canPanByScroll = !s.cropMode && !activeRect.isEmpty && (
            activeRect.width > shell.safeCanvas.width + 1 || activeRect.height > shell.safeCanvas.height + 1 ||
            abs(activeRect.midX - shell.safeCanvas.midX) > 1 || abs(activeRect.midY - shell.safeCanvas.midY) > 1)
        let panCursorActive = !s.cropMode && (usingHand || (!s.guidedUprightActive && !s.straightenLineToolActive && !activeToolConsumesDrag))
            && Self.canPanCanvas(temporaryPan: usingHand, oneToOne: s.oneToOne,
                                viewportMode: currentViewport.mode, imageRect: activeRect, safeCanvas: shell.safeCanvas)
        ZStack(alignment: .topLeading) {
            StudioStyle.canvas
            if let activeFallbackCG {
                MetalCanvasView(
                    metalImage: displayed?.metalImage,
                    fallbackCG: activeFallbackCG,
                    viewportSize: geo.size,
                    imageRect: activeRect,
                    edrEnabled: s.edrEnabled,
                    clippingWarning: displayed != nil && s.showClippingWarning,
                    placeholderMonochrome: displayed == nil && s.params.mono
                )
            }
            if let displayed {
                Color.clear
                    .frame(width: rect.width, height: rect.height)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let pt): canvasHoverLocation = pt
                        case .ended: canvasHoverLocation = nil
                        }
                    }
                    .overlay { selectionOverlay(width: rect.width, height: rect.height) }
                    .overlay(alignment: .topLeading) {
                        if let mask = editableMask, !usingHand { MaskOverlay(mask: mask, frame: CGRect(origin: .zero, size: rect.size)) }
                        if s.straightenGridActive && !s.cropMode && !s.showBefore {
                            PrecisionAlignmentGrid()
                        }
                        if s.straightenLineToolActive && !s.cropMode && !s.showBefore {
                            StraightenLineOverlay(frameSize: rect.size).allowsHitTesting(!usingHand)
                        }
                        #if !PHOS_TESTING || PHOS_APP_TESTING
                        if s.guidedUprightActive, !s.cropMode, !s.showBefore, let src = s.source {
                            let orientedExtent = Engine.oriented(src, s.params).extent
                            let sol = GuidedUprightEngine.solve(guides: s.params.uprightGuides,
                                                                extent: orientedExtent,
                                                                constrainCrop: s.params.uprightConstrainCrop)
                            GuidedUprightOverlay(frameSize: rect.size, solution: sol).allowsHitTesting(!usingHand)
                        }
                        #endif
                        if s.retouchActive, s.showRetouchOverlay, !usingHand, !s.cropMode, !s.showBefore {
                            let spots = retouchDraft.map { s.params.retouchSpots + [$0] } ?? s.params.retouchSpots
                            RetouchOverlay(
                                spots: spots,
                                selectedSpotID: retouchDraft?.id ?? s.selectedRetouchSpotID,
                                draftSpotID: retouchDraft?.id,
                                frameSize: rect.size,
                                transform: retouchTransform,
                                onSelect: { id in
                                    if retouchDraft == nil { s.selectedRetouchSpotID = id }
                                },
                                onBeginDrag: {
                                    retouchHandleToken = s.parameterEdits.begin()
                                    s.beginInteractiveEdit()
                                },
                                onLiveUpdate: { updated in
                                    if s.parameterEdits.valid(retouchHandleToken) {
                                        s.updateRetouchSpotLive(updated)
                                    }
                                },
                                onEndDrag: {
                                    s.endInteractiveEdit()
                                    if s.parameterEdits.complete(retouchHandleToken) { s.endEdit() }
                                    retouchHandleToken = nil
                                }
                            )
                        }
                        if let cursor = activeBrushCursorSpec,
                           let hPt = canvasHoverLocation {
                            let r = max(4, CGFloat(cursor.radius) * min(rect.width, rect.height))
                            let innerR = max(2, r * CGFloat(cursor.innerFactor))
                            ZStack {
                                Circle()
                                    .stroke(.black.opacity(0.42), lineWidth: 2.2)
                                    .frame(width: r * 2, height: r * 2)
                                Circle()
                                    .stroke(.white.opacity(0.92), lineWidth: 1.15)
                                    .frame(width: r * 2, height: r * 2)
                                if innerR < r - 2 {
                                    Circle()
                                        .stroke(.white.opacity(0.55), style: StrokeStyle(lineWidth: 0.9, dash: [3, 3]))
                                        .frame(width: innerR * 2, height: innerR * 2)
                                }
                                switch cursor.kind {
                                case .maskPaint:
                                    Path { path in
                                        path.move(to: CGPoint(x: -3.5, y: 0)); path.addLine(to: CGPoint(x: 3.5, y: 0))
                                        path.move(to: CGPoint(x: 0, y: -3.5)); path.addLine(to: CGPoint(x: 0, y: 3.5))
                                    }
                                    .stroke(.white.opacity(0.92), lineWidth: 1.2)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: .black.opacity(0.6), radius: 1)
                                case .maskErase:
                                    Path { path in
                                        path.move(to: CGPoint(x: -3.5, y: 0)); path.addLine(to: CGPoint(x: 3.5, y: 0))
                                    }
                                    .stroke(.white.opacity(0.92), lineWidth: 1.3)
                                    .frame(width: 8, height: 8)
                                    .shadow(color: .black.opacity(0.6), radius: 1)
                                case .retouch:
                                    Circle()
                                        .fill(.white.opacity(0.88))
                                        .frame(width: 2.5, height: 2.5)
                                }
                            }
                            .position(hPt)
                            .allowsHitTesting(false)
                        }
                        if s.splitComparison, let before = s.geometryBeforeFrame,
                           before.key.photoID == displayed.key.photoID, before.key.revision == displayed.key.revision {
                            Image(decorative:before.image,scale:1).resizable().frame(width:rect.width,height:rect.height)
                                .mask(alignment:.leading) { Rectangle().frame(width:rect.width*s.splitPosition) }
                                .allowsHitTesting(false)
                            Rectangle().fill(.white.opacity(0.85)).frame(width:1,height:rect.height)
                                .position(x:rect.width*s.splitPosition,y:rect.height/2).allowsHitTesting(false)
                        }
                    }
                    .overlay {
                        if s.lensGrid && !s.cropMode && !s.showBefore {
                            Canvas { context, size in
                                var path = Path()
                                for i in 1..<8 {
                                    let x = size.width * CGFloat(i) / 8, y = size.height * CGFloat(i) / 8
                                    path.move(to: CGPoint(x:x,y:0)); path.addLine(to:CGPoint(x:x,y:size.height))
                                    path.move(to: CGPoint(x:0,y:y)); path.addLine(to:CGPoint(x:size.width,y:y))
                                }
                                context.stroke(path, with:.color(.black.opacity(0.5)),lineWidth:2)
                                context.stroke(path, with:.color(.white.opacity(0.7)),lineWidth:0.7)
                            }.allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .clipped()
                    .position(x: rect.midX, y: rect.midY)
            } else if activeFallbackCG == nil {
                VStack(spacing: 12) {
                    if s.previewing || s.folderLoading { ProgressView().controlSize(.small) }
                    else { Image(systemName: s.current == nil ? "photo.on.rectangle.angled" : "exclamationmark.triangle").font(.system(size: 32, weight: .light)) }
                    Text(L10n.tr(s.previewing ? "正在准备照片…" : s.current == nil ? "打开文件夹开始编辑" : s.status)).font(.system(size: 13))
                    if s.current == nil { Text(L10n.tr("RAW · HEIF · JPEG · PNG · TIFF · AVIF")).font(.system(size: 11)).foregroundStyle(.secondary) }
                }
                .frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height)
                .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.midY)
            }
            if s.lensCompare, displayed != nil, !s.cropMode {
                Text(L10n.tr("镜头校正前 · 其他调整保留")).font(.caption.weight(.medium))
                    .padding(.horizontal, 10).padding(.vertical, 6).workspaceGlassCapsule()
                    .position(x:shell.safeCanvas.midX,y:shell.safeCanvas.minY+22).allowsHitTesting(false)
            }
            if s.guidedUprightActive, displayed != nil, !s.cropMode, !s.showBefore {
                HStack(spacing: 8) {
                    Image(systemName: "skew").font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.accent)
                    Text(L10n.tr("参考线透视（\(s.params.uprightGuides.count)/4）：沿建筑竖线或横线拖动，至少 2 条自动生效"))
                        .font(.system(size: 11, weight: .medium))
                    if !s.params.uprightGuides.isEmpty {
                        Button {
                            s.set(\.uprightGuides, []); s.endEdit()
                        } label: {
                            Text(L10n.tr("清除"))
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.primary.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    Button {
                        s.guidedUprightActive = false
                    } label: {
                        Text(L10n.tr("完成"))
                            .font(.system(size: 11, weight: .semibold))
                            .padding(.horizontal, 10).padding(.vertical, 3)
                            .background(WorkspaceTokens.accent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .workspaceGlassCapsule()
                .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + 24)
            } else if s.straightenLineToolActive, displayed != nil, !s.cropMode, !s.showBefore {
                HStack(spacing: 8) {
                    Image(systemName: "level").font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.accent)
                    Text(L10n.tr("拉线找平：在照片沿地平线或竖直边缘拖一条线，松手自动校平"))
                        .font(.system(size: 11, weight: .medium))
                    Button {
                        s.straightenLineToolActive = false
                    } label: {
                        Text(L10n.tr("取消"))
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.primary.opacity(0.10), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .workspaceGlassCapsule()
                .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + 24)
            } else if s.softProof.enabled, displayed != nil, !s.cropMode {
                #if !PHOS_TESTING || PHOS_APP_TESTING
                SoftProofBannerView()
                    .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + 24)
                #endif
            }
            if s.cropMode, displayed != nil, !pixelReady {
                CropOverlay(frame: rect)
                if s.straightenLineToolActive {
                    StraightenLineOverlay(frameSize: rect.size)
                        .offset(x: rect.minX, y: rect.minY)
                }
                CropBar().frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height)
                    .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
            }
            if displayed == nil && placeholderCG != nil {
                Label(L10n.tr("正在准备照片…"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 6).workspaceGlassCapsule()
                    .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + 20).allowsHitTesting(false)
            }
            if s.oneToOne && !pixelReady && displayed != nil {
                Label(L10n.tr("正在准备完整像素…"), systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11)).padding(.horizontal, 10).padding(.vertical, 6).workspaceGlassCapsule()
                    .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + 20)
            }
        }
        .frame(width: geo.size.width, height: geo.size.height)
        .contentShape(Rectangle())
        .onChange(of: displayed?.key.photoID) { _, id in
            guard let pending = loadingView else { return }
            defer { loadingView = nil }
            guard id == pending.id, id == s.current?.id, let displayed, !s.cropMode, !s.showBefore, !s.oneToOne else { return }
            let transform = DisplayTransform(frame: displayed, imageRect: rect, backingScale: session.backingScale)
            var next = activeViewport
            next.zoom(factor: pending.rect.width / max(1, rect.width),
                      anchor: CGPoint(x: rect.midX, y: rect.midY), transform: transform,
                      viewport: shell.safeCanvas, backingScale: session.backingScale)
            let scale = next.screenPixelsPerEditedPixel / max(session.backingScale, 1)
            let size = CGSize(width: displayed.editedExtent.width * scale, height: displayed.editedExtent.height * scale)
            let target = CGRect(x: pending.rect.midX - size.width/2, y: pending.rect.midY - size.height/2,
                                width: size.width, height: size.height)
            next.pan(delta: .zero, imageRect: target, viewport: shell.safeCanvas)
            setActiveViewport(next)
        }
        .gesture(canvasGesture(frame: activeRect, safeCanvas: shell.safeCanvas), including: s.cropMode ? .subviews : .all)
        .overlay {
            WorkspaceCanvasInput(
                state: s,
                safeRect: shell.safeCanvas,
                canPanByScroll: canPanByScroll,
                panCursorActive: panCursorActive,
                panCursorDragging: isDraggingPan,
                zoom: { factor, anchor in
                    guard !s.cropMode, dragOwner == nil else { return }
                    guard let displayed else {
                        guard !activeRect.isEmpty else { return }
                        let f = min(max(factor, shell.safeCanvas.width * 0.05 / activeRect.width),
                                    shell.safeCanvas.width * 16 / activeRect.width)
                        updateLoadingRect(CGRect(x: anchor.x + (activeRect.minX - anchor.x)*f,
                                                 y: anchor.y + (activeRect.minY - anchor.y)*f,
                                                 width: activeRect.width*f, height: activeRect.height*f), in: shell.safeCanvas)
                        return
                    }
                    let transform = DisplayTransform(frame: displayed, imageRect: rect, backingScale: session.backingScale)
                    var next = activeViewport
                    next.zoom(factor: factor, anchor: anchor, transform: transform, viewport: shell.safeCanvas, backingScale: session.backingScale)
                    setActiveViewport(next)
                    if s.oneToOne { s.oneToOne = false }
                },
                pan: { delta in
                    guard !s.cropMode, dragOwner == nil else { return }
                    guard let displayed else {
                        updateLoadingRect(activeRect.offsetBy(dx: delta.width, dy: delta.height), in: shell.safeCanvas)
                        return
                    }
                    var next = activeViewport
                    if next.mode != .manual && !s.oneToOne {
                        let transform = DisplayTransform(frame: displayed, imageRect: rect, backingScale: session.backingScale)
                        next.screenPixelsPerEditedPixel = transform.screenPixelsPerEditedPixel
                        next.mode = .manual
                    }
                    next.pan(delta: delta, imageRect: rect, viewport: shell.safeCanvas)
                    setActiveViewport(next)
                }
            ).allowsHitTesting(false)
        }
        .overlay(alignment:.topLeading) {
            if s.splitComparison, displayed != nil {
                VStack(spacing:0) {
                    HStack {
                        Text(L10n.tr("同几何 · 调整前")).padding(.horizontal, 10).padding(.vertical, 4).workspaceGlassCapsule()
                        Spacer()
                        Text(L10n.tr("调整后")).padding(.horizontal, 10).padding(.vertical, 4).workspaceGlassCapsule()
                    }.font(.system(size:11,weight:.medium)).padding(10)
                    Spacer()
                    Slider(value:$s.splitPosition,in:0.05...0.95).accessibilityLabel(L10n.tr("分割对比位置")).frame(width:180).padding(.horizontal, 12).padding(.vertical, 8).workspaceGlassCapsule()
                }.frame(width:shell.safeCanvas.width,height:shell.safeCanvas.height).offset(x:shell.safeCanvas.minX,y:shell.safeCanvas.minY)
            }
        }
    }

    @ViewBuilder
    func selectionOverlay(width: CGFloat, height: CGFloat) -> some View {
        if s.showMaskOverlay, !s.showBefore, !s.cropMode,
           s.previewFrame?.maskID == (s.maskDraft?.id ?? s.selectedMask), let mask = s.previewFrame?.mask {
            Image(decorative: mask, scale: 1)
                .resizable()
                .frame(width: width, height: height)
                .allowsHitTesting(false)
        }
    }

    /// 只挂一个拖拽手势，内部按当前状态分流 —— 以前挂了三个 gesture，
    /// 平移手势在最外层会把事件吞掉，画笔永远收不到点，这是画笔失效的根因。
    func canvasGesture(frame: CGRect, safeCanvas: CGRect, pixelView: Bool = false) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragOwner == nil {
                    dragPhoto = s.current?.id
                    guard !s.cropMode, !frame.isEmpty, safeCanvas.contains(v.startLocation),
                          s.temporaryPan || (!s.guidedUprightActive && !s.straightenLineToolActive) else {
                        dragOwner = .ignored; return
                    }
                    if s.temporaryPan || s.splitComparison || s.showBefore || self.frame == nil {
                        dragOwner = .pan
                    } else if s.whiteBalancePicker || s.pointColorPicker || s.bokehFocusPicker {
                        dragOwner = .picker
                    } else if !frame.contains(v.startLocation) {
                        dragOwner = .pan
                    } else if s.retouchActive {
                        dragOwner = .retouch
                    } else if s.maskDrawingKind != nil {
                        dragOwner = .gradient
                    } else if let mask = s.params.masks.first(where: { $0.id == s.selectedMask }),
                              Self.maskConsumesCanvasDrag(mask: mask, componentID: s.selectedMaskComponentID, tool: s.maskTool) {
                        dragOwner = .mask
                    } else { dragOwner = .pan }
                }
                guard dragPhoto == s.current?.id, !s.cropMode else { return }
                if dragOwner == .retouch, s.retouchActive {
                    handleRetouchDrag(v.location, frame: frame)
                    return
                }
                if dragOwner == .gradient, let drawingKind = s.maskDrawingKind {
                    drawGradient(v.location, start: v.startLocation, frame: frame, kind: drawingKind)
                    return
                }
                if dragOwner == .mask, let id = s.selectedMask,
                   let m = s.params.masks.first(where: { $0.id == id }),
                   Self.maskConsumesCanvasDrag(mask: m, componentID: s.selectedMaskComponentID, tool: s.maskTool) {
                    if let compID = s.selectedMaskComponentID,
                       let comp = m.components.first(where: { $0.id == compID }),
                       comp.kind == .brush || comp.kind == .depth {
                        paintComponent(v.location, frame: frame, maskID: m.id, comp: comp,
                                       erasing: s.maskTool == .erase)
                        return
                    }
                    if s.maskTool != .position {
                        let isPureMainBrush = (m.kind == .brush || m.kind == .depth)
                            && m.components.isEmpty
                            && m.refinements.isEmpty
                        paint(v.location, frame: frame, mask: m,
                              refining: !isPureMainBrush,
                              erasing: s.maskTool == .erase)
                        return
                    }
                    if let compID = s.selectedMaskComponentID,
                       let comp = m.components.first(where: { $0.id == compID }) {
                        switch comp.kind {
                        case .brush, .depth:
                            paintComponent(v.location, frame: frame, maskID: m.id, comp: comp, erasing: false)
                        case .linear, .radial:
                            if maskGestureStart == nil {
                                s.beginInteractiveEdit()
                                maskToken = s.parameterEdits.begin()
                                maskGestureStart = v.startLocation
                                maskOrigin = comp.asMask()
                                maskOriginSize = CGSize(width: frame.width, height: frame.height)
                            }
                            let start = maskGestureStart ?? v.startLocation
                            let origin = maskOrigin ?? comp.asMask()
                            let updated = MaskGeometry.dragging(origin, control: .move,
                                                                from: start, to: v.location,
                                                                size: maskOriginSize,
                                                                constrained: NSEvent.modifierFlags.contains(.shift))
                            if s.parameterEdits.valid(maskToken) {
                                var nextComp = comp
                                nextComp.applyGeometry(from: updated)
                                s.updateMaskComponentLive(maskID: m.id, component: nextComp)
                            }
                        case .colorRange, .luminanceRange:
                            sampleComponent(v.location, frame: frame, maskID: m.id, comp: comp)
                        default:
                            break
                        }
                        return
                    }
                    switch m.kind {
                    case .brush, .depth:
                        paint(v.location, frame: frame, mask: m,
                              refining: !m.refinements.isEmpty || !m.components.isEmpty,
                              erasing: false)
                    case .linear, .radial:
                        if maskGestureStart == nil {
                            s.beginInteractiveEdit()
                            maskToken = s.parameterEdits.begin()
                            maskGestureStart = v.startLocation
                            maskOrigin = m
                            maskOriginSize = CGSize(width: frame.width, height: frame.height)
                        }
                        let start = maskGestureStart ?? v.startLocation
                        let origin = maskOrigin ?? m
                        let updated = MaskGeometry.dragging(origin, control: .move,
                                                            from: start, to: v.location,
                                                            size: maskOriginSize,
                                                            constrained: NSEvent.modifierFlags.contains(.shift))
                        if s.parameterEdits.valid(maskToken) { s.updateMaskLive(updated) }
                    case .colorRange, .luminanceRange:
                        // 取样类蒙版：在画布上拖到哪儿就取哪儿的颜色/亮度
                        sample(v.location, frame: frame, mask: m)
                    case .subject, .person, .foreground, .sky, .background,
                         .faceSkin, .bodySkin, .eyes, .eyebrows, .lips, .teeth, .hair, .clothes:
                        break
                    }
                } else if dragOwner == .pan {
                    if panOrigin == nil {
                        guard hypot(v.translation.width, v.translation.height) >= 3 else { return }
                        panOrigin = frame
                        isDraggingPan = true
                    }
                    guard let origin = panOrigin else { return }
                    guard let displayed = self.frame else {
                        updateLoadingRect(origin.offsetBy(dx: v.translation.width, dy: v.translation.height), in: safeCanvas)
                        return
                    }
                    var next = activeViewport
                    let transform = DisplayTransform(frame: displayed, imageRect: origin, backingScale: session.backingScale)
                    next.pan(delta: v.translation, imageRect: origin, viewport: safeCanvas)
                    if !s.oneToOne && next.mode != .manual {
                        next.screenPixelsPerEditedPixel = transform.screenPixelsPerEditedPixel
                        next.mode = .manual
                    }
                    setActiveViewport(next)
                }
            }
            .onEnded { value in
                let owner = dragOwner
                dragOwner = nil
                defer { panOrigin = nil; isDraggingPan = false; dragPhoto = nil }
                guard dragPhoto == s.current?.id, owner != .pan, owner != .ignored, owner != nil else { return }
                if owner == .picker, !s.splitComparison, s.whiteBalancePicker, !s.cropMode, !s.showBefore, panOrigin == nil, frame.contains(value.location) {
                    s.sampleWhiteBalance(at: CGPoint(x: (value.location.x - frame.minX) / frame.width,
                                                    y: 1 - (value.location.y - frame.minY) / frame.height))
                } else if owner == .picker, !s.splitComparison, s.pointColorPicker, !s.cropMode, !s.showBefore, panOrigin == nil, frame.contains(value.location) {
                    s.samplePointColor(at: CGPoint(x: (value.location.x - frame.minX) / frame.width,
                                                   y: 1 - (value.location.y - frame.minY) / frame.height))
                } else if owner == .picker, !s.splitComparison, s.bokehFocusPicker, !s.cropMode, !s.showBefore, panOrigin == nil, frame.contains(value.location) {
                    s.sampleBokehFocus(at: CGPoint(x: (value.location.x - frame.minX) / frame.width,
                                                   y: 1 - (value.location.y - frame.minY) / frame.height))
                }
                if owner == .retouch {
                    if retouchAdjustingSource {
                        s.endInteractiveEdit()
                        if s.parameterEdits.complete(retouchToken) { s.endEdit() }
                    } else if s.retouchActive, let draft = retouchDraft {
                        s.addRetouchSpot(draft)
                    }
                    retouchDraft = nil; retouchAdjustingSource = false; retouchToken = nil; lastBrush = nil
                }
                if owner == .gradient, drawingStart != nil, s.maskDraft != nil {
                    s.finishMaskDrawing()
                } else if painting || maskOrigin != nil || sampled {
                    s.endInteractiveEdit()
                    if s.parameterEdits.complete(maskToken) { s.endEdit() }
                    painting = false; maskToken = nil
                }
                maskOrigin = nil; maskGestureStart = nil
                drawingStart = nil; drawingOriginal = nil; maskOriginSize = .zero
                lastBrush = nil; sampled = false
            }
    }

    private func handleRetouchDrag(_ loc: CGPoint, frame: CGRect) {
        guard frame.width > 1, frame.height > 1 else { return }
        let clampedX = min(max(loc.x - frame.minX, 0), frame.width)
        let clampedY = min(max(loc.y - frame.minY, 0), frame.height)
        canvasHoverLocation = CGPoint(x: clampedX, y: clampedY)
        let nx = min(max(clampedX / frame.width, 0), 1)
        let ny = min(max(1 - clampedY / frame.height, 0), 1)
        let viewNorm = CGPoint(x: nx, y: ny)
        let tf = retouchTransform
        if !retouchAdjustingSource, retouchDraft == nil,
           NSEvent.modifierFlags.contains(.option),
           let selID = s.selectedRetouchSpotID,
           let spot = s.params.retouchSpots.first(where: { $0.id == selID }) {
            retouchAdjustingSource = true
            s.beginInteractiveEdit()
            retouchToken = s.parameterEdits.begin()
            let mapped = spot.preGeometrySpace ? tf.viewToPreSpace(viewNorm) : viewNorm
            var updated = spot
            updated.sourceX = Double(mapped.x)
            updated.sourceY = Double(mapped.y)
            s.updateRetouchSpotLive(updated)
            return
        }
        if retouchAdjustingSource, let selID = s.selectedRetouchSpotID,
           let spot = s.params.retouchSpots.first(where: { $0.id == selID }),
           s.parameterEdits.valid(retouchToken) {
            let mapped = spot.preGeometrySpace ? tf.viewToPreSpace(viewNorm) : viewNorm
            var updated = spot
            updated.sourceX = Double(mapped.x)
            updated.sourceY = Double(mapped.y)
            s.updateRetouchSpotLive(updated)
            return
        }
        let p = tf.viewToPreSpace(viewNorm)
        if retouchDraft == nil {
            let rPre = min(max(tf.viewRadiusToPreSpace(s.retouchRadius), 0.002), 0.25)
            var spot = RetouchSpot(mode: s.retouchMode, pts: [[Double(p.x), Double(p.y)]],
                                   radius: rPre, feather: s.retouchFeather, preGeometrySpace: true)
            spot.opacity = s.retouchOpacity
            retouchDraft = spot
            lastBrush = p
            return
        }
        guard var draft = retouchDraft else { return }
        let from = lastBrush ?? p
        let step = max(0.0025, draft.radius * 0.18)
        let dx = Double(p.x - from.x), dy = Double(p.y - from.y)
        let dist = (dx * dx + dy * dy).squareRoot()
        guard dist >= step else { return }
        let n = max(1, Int(dist / step))
        for i in 1...n {
            let t = Double(i) / Double(n)
            draft.points.append([Double(from.x) + dx * t, Double(from.y) + dy * t])
        }
        retouchDraft = draft
        lastBrush = p
    }

    private func tabletPressureIfAny() -> Double? {
        guard let ev = NSApp.currentEvent, ev.subtype == .tabletPoint else { return nil }
        return min(max(Double(ev.pressure), 0.15), 1.0)
    }

    private func sampleDisplayedRGB(at norm: CGPoint) -> [Double]? {
        guard let displayed = self.frame, displayed.key.purpose == .edited,
              displayed.key.photoID == s.current?.id else { return nil }
        let cg = displayed.image
        let w = cg.width, h = cg.height
        guard w > 2, h > 2 else { return nil }
        let px = min(max(Int((norm.x * CGFloat(w)).rounded()), 0), w - 1)
        let py = min(max(Int((norm.y * CGFloat(h)).rounded()), 0), h - 1)
        let rx = max(0, min(px - 2, w - 5))
        let ry = max(0, min(py - 2, h - 5))
        let rect = CGRect(x: rx, y: ry, width: min(5, w), height: min(5, h))
        let cnt = Int(rect.width) * Int(rect.height)
        guard cnt > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: cnt * 4)
        Engine.ctx.render(CIImage(cgImage: cg), toBitmap: &buf, rowBytes: Int(rect.width) * 4,
                          bounds: rect, format: .RGBA8, colorSpace: Engine.srgb)
        var rSum = 0.0, gSum = 0.0, bSum = 0.0
        for i in 0..<cnt {
            rSum += Double(buf[i * 4]) / 255.0
            gSum += Double(buf[i * 4 + 1]) / 255.0
            bSum += Double(buf[i * 4 + 2]) / 255.0
        }
        return [rSum / Double(cnt), gSum / Double(cnt), bSum / Double(cnt)]
    }

    /// 画笔：屏幕点 → 归一化坐标（y 向上，跟引擎里的笔刷位图一致）
    func paint(_ loc: CGPoint, frame: CGRect, mask m: Mask, refining: Bool = false, erasing: Bool? = nil) {
        guard frame.width > 1, frame.height > 1 else { return }
        let clampedX = min(max(loc.x - frame.minX, 0), frame.width)
        let clampedY = min(max(loc.y - frame.minY, 0), frame.height)
        canvasHoverLocation = CGPoint(x: clampedX, y: clampedY)
        let p = CGPoint(x: min(max(clampedX / frame.width, 0), 1),
                        y: min(max(1 - clampedY / frame.height, 0), 1))
        var mm = m
        var strokes = refining ? mm.refinements : mm.strokes
        let curPressure = tabletPressureIfAny()
        let isErasing = erasing ?? (refining && s.maskTool == .erase)
        if !painting {
            s.beginInteractiveEdit()
            maskToken = s.parameterEdits.begin()
            painting = true
            let rad = s.brushRadius
            let useAuto = (isErasing ? s.eraseAutoMask : s.brushAutoMask) && m.kind != .depth
            let autoRGB = useAuto ? sampleDisplayedRGB(at: p) : nil
            strokes.append(Stroke(
                pts: [[Double(p.x), Double(p.y)]],
                radius: rad,
                feather: refining ? s.brushFeather : mm.feather,
                erasing: isErasing,
                autoMask: useAuto && autoRGB != nil,
                autoMaskTolerance: 0.16,
                sampleRGB: autoRGB,
                pressures: curPressure.map { [$0] } ?? []
            ))
            if refining { mm.refinements = strokes } else { mm.strokes = strokes }
            lastBrush = p
            s.updateMaskLive(mm)
            return
        }
        guard s.parameterEdits.valid(maskToken), !strokes.isEmpty else { return }
        let from = lastBrush ?? p
        // 中间补点：手快拖过时不会画成一串断开的圆点
        let step = max(0.003, s.brushRadius / 4)
        let dx = Double(p.x - from.x), dy = Double(p.y - from.y)
        let dist = (dx * dx + dy * dy).squareRoot()
        let n = max(1, Int(dist / step))
        let lastP = strokes[strokes.count - 1].pressures.last ?? curPressure ?? 1.0
        let hadPressures = !strokes[strokes.count - 1].pressures.isEmpty || curPressure != nil
        for i in 1...n {
            let t = Double(i) / Double(n)
            strokes[strokes.count - 1].pts.append([Double(from.x) + dx * t, Double(from.y) + dy * t])
            if hadPressures {
                let targetP = curPressure ?? lastP
                strokes[strokes.count - 1].pressures.append(lastP + (targetP - lastP) * t)
            }
        }
        if refining { mm.refinements = strokes } else { mm.strokes = strokes }
        lastBrush = p
        s.updateMaskLive(mm)
    }

    private func paintComponent(_ loc: CGPoint, frame: CGRect, maskID: UUID, comp: MaskComponent, erasing: Bool = false) {
        guard frame.width > 1, frame.height > 1 else { return }
        let clampedX = min(max(loc.x - frame.minX, 0), frame.width)
        let clampedY = min(max(loc.y - frame.minY, 0), frame.height)
        canvasHoverLocation = CGPoint(x: clampedX, y: clampedY)
        let p = CGPoint(x: min(max(clampedX / frame.width, 0), 1),
                        y: min(max(1 - clampedY / frame.height, 0), 1))
        var next = comp
        let curPressure = tabletPressureIfAny()
        if !painting {
            s.beginInteractiveEdit()
            maskToken = s.parameterEdits.begin()
            painting = true
            let rad = s.brushRadius
            let useAuto = (erasing ? s.eraseAutoMask : s.brushAutoMask) && next.kind != .depth
            let autoRGB = useAuto ? sampleDisplayedRGB(at: p) : nil
            next.strokes.append(Stroke(
                pts: [[Double(p.x), Double(p.y)]],
                radius: rad,
                feather: next.feather,
                erasing: erasing,
                autoMask: useAuto && autoRGB != nil,
                autoMaskTolerance: 0.16,
                sampleRGB: autoRGB,
                pressures: curPressure.map { [$0] } ?? []
            ))
            lastBrush = p
            s.updateMaskComponentLive(maskID: maskID, component: next)
            return
        }
        guard s.parameterEdits.valid(maskToken), !next.strokes.isEmpty else { return }
        let from = lastBrush ?? p
        let step = max(0.003, s.brushRadius / 4)
        let dx = Double(p.x - from.x), dy = Double(p.y - from.y)
        let dist = (dx * dx + dy * dy).squareRoot()
        let n = max(1, Int(dist / step))
        let lastP = next.strokes[next.strokes.count - 1].pressures.last ?? curPressure ?? 1.0
        let hadPressures = !next.strokes[next.strokes.count - 1].pressures.isEmpty || curPressure != nil
        for i in 1...n {
            let t = Double(i) / Double(n)
            next.strokes[next.strokes.count - 1].pts.append([Double(from.x) + dx * t, Double(from.y) + dy * t])
            if hadPressures {
                let targetP = curPressure ?? lastP
                next.strokes[next.strokes.count - 1].pressures.append(lastP + (targetP - lastP) * t)
            }
        }
        lastBrush = p
        s.updateMaskComponentLive(maskID: maskID, component: next)
    }

    private func sampleComponent(_ loc: CGPoint, frame: CGRect, maskID: UUID, comp: MaskComponent) {
        guard frame.contains(loc), let displayed = self.frame, displayed.key.purpose == .edited,
              displayed.key.photoID == s.current?.id else { return }
        let nx = min(max((loc.x - frame.minX) / max(frame.width, 1), 0), 1)
        let ny = min(max(1 - (loc.y - frame.minY) / max(frame.height, 1), 0), 1)
        guard let rgb = sampleDisplayedRGB(at: CGPoint(x: nx, y: ny)) else { return }
        var next = comp
        if comp.kind == .colorRange {
            next.sampleRGB = rgb
        } else {
            let y = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
            let half = max(next.lumSoft, 0.08) * 0.7
            next.lumLow = min(max(y - half, 0), 1)
            next.lumHigh = min(max(y + half, 0), 1)
        }
        if !sampled { maskToken = s.parameterEdits.begin(); sampled = true }
        if s.parameterEdits.valid(maskToken) { s.updateMaskComponentLive(maskID: maskID, component: next) }
    }

    /// 颜色范围 / 亮度范围蒙版：在画布上拖到哪儿就取哪儿
    func sample(_ loc: CGPoint, frame: CGRect, mask m: Mask) {
        guard frame.contains(loc), let displayed = self.frame, displayed.key.purpose == .edited,
              displayed.key.photoID == s.current?.id else { return }
        let cg = displayed.image
        let nx = min(max((loc.x - frame.minX) / max(frame.width, 1), 0), 1)
        let ny = min(max(1 - (loc.y - frame.minY) / max(frame.height, 1), 0), 1)
        let px = min(cg.width - 1, Int(nx * CGFloat(cg.width))), py = min(cg.height - 1, Int(ny * CGFloat(cg.height)))
        var buf = [UInt8](repeating: 0, count: 4)
        Engine.ctx.render(CIImage(cgImage: cg), toBitmap: &buf, rowBytes: 4,
                          bounds: CGRect(x: px, y: py, width: 1, height: 1),
                          format: .RGBA8, colorSpace: Engine.srgb)
        let r = Double(buf[0]) / 255, g = Double(buf[1]) / 255, b = Double(buf[2]) / 255
        var mm = m
        if m.kind == .colorRange {
            mm.sampleRGB = [r, g, b]
        } else {
            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let half = max(mm.lumSoft, 0.08) * 0.7
            mm.lumLow = min(max(y - half, 0), 1)
            mm.lumHigh = min(max(y + half, 0), 1)
        }
        if !sampled { maskToken = s.parameterEdits.begin(); sampled = true }
        if s.parameterEdits.valid(maskToken) { s.updateMaskLive(mm) }
    }

    /// 线性 / 径向蒙版：在画布上直接拖，整体位移（旧手势兼容入口）
    func moveMask(_ t: CGSize, frame: CGRect, mask m: Mask) {
        let start = CGPoint(x: frame.midX, y: frame.midY)
        let end = CGPoint(x: start.x + t.width, y: start.y + t.height)
        let updated = MaskGeometry.dragging(m, control: .move, from: start, to: end,
                                            size: frame.size)
        s.updateMaskLive(updated)
    }

    func drawGradient(_ loc: CGPoint, start: CGPoint, frame: CGRect, kind: MaskKind) {
        guard frame.width > 1, frame.height > 1 else { return }
        let localStart = CGPoint(x: start.x - frame.minX, y: start.y - frame.minY)
        let localEnd = CGPoint(x: loc.x - frame.minX, y: loc.y - frame.minY)
        let size = frame.size
        var original = drawingOriginal
        if original == nil {
            var mask = s.maskDrawingTarget.flatMap { id in
                s.params.masks.first(where: { $0.id == id })
            } ?? Mask()
            mask.kind = kind
            mask.name = mask.name == "蒙版" ? kind.label : mask.name
            mask.id = s.maskDrawingTarget ?? mask.id
            original = mask
            drawingOriginal = mask
            drawingStart = localStart
        }
        guard let original, let drawingStart else { return }
        let draft = MaskGeometry.drawing(original, from: drawingStart, to: localEnd,
                                         size: size,
                                         constrained: NSEvent.modifierFlags.contains(.shift))
        s.updateMaskDraft(draft)
    }
}

// MARK: - 蒙版操作层
struct MaskOverlay: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    let mask: Mask
    let frame: CGRect

    private var size: CGSize { frame.size }
    private var center: CGPoint {
        let p = MaskGeometry.center(mask, size: size)
        return CGPoint(x: p.x, y: frame.height - p.y)
    }
    private var angle: Double { -MaskGeometry.angle(mask, size: size) }
    private var radii: CGSize { MaskGeometry.radii(mask, size: size) }

    var body: some View {
        ZStack {
            if mask.kind == .linear {
                linearGuides
            } else if mask.kind == .radial {
                radialGuides
            }
        }
        .frame(width: frame.width, height: frame.height)
        .offset(x: frame.minX, y: frame.minY)
    }

    private var linearGuides: some View {
        let p0 = CGPoint(x: frame.width * CGFloat(mask.x0), y: frame.height * CGFloat(1 - mask.y0))
        let p1 = CGPoint(x: frame.width * CGFloat(mask.x1), y: frame.height * CGFloat(1 - mask.y1))
        let c = CGPoint(x: (p0.x + p1.x) / 2, y: (p0.y + p1.y) / 2)
        let dx = p1.x - p0.x, dy = p1.y - p0.y
        let len = max(hypot(dx, dy), 1)
        let nx = -dy / len, ny = dx / len
        // 参考线沿法线双向延伸的长度。原先取画面高度，宽幅照片（长边 2200、高很小）时
        // 不够长，三条线画不到画面边缘；取对角线长度在任何画幅下都覆盖得住。
        let reach: CGFloat = hypot(frame.width, frame.height)
        return ZStack {
            Path { path in
                path.move(to: CGPoint(x: p0.x - nx * reach, y: p0.y - ny * reach))
                path.addLine(to: CGPoint(x: p0.x + nx * reach, y: p0.y + ny * reach))
                path.move(to: CGPoint(x: c.x - nx * reach, y: c.y - ny * reach))
                path.addLine(to: CGPoint(x: c.x + nx * reach, y: c.y + ny * reach))
                path.move(to: CGPoint(x: p1.x - nx * reach, y: p1.y - ny * reach))
                path.addLine(to: CGPoint(x: p1.x + nx * reach, y: p1.y + ny * reach))
            }
            .stroke(Color.white.opacity(0.78), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            Handle(position: p0, color: .cyan, onMove: { start, end in
                edit(.linearStart, from: start, to: end)
            }, onEnd: { endDrag() })
            Handle(position: p1, color: .cyan, onMove: { start, end in
                edit(.linearEnd, from: start, to: end)
            }, onEnd: { endDrag() })
            Handle(position: c, color: .white, size: 12, onMove: { start, end in
                edit(.move, from: start, to: end)
            }, onEnd: { endDrag() })
            Handle(position: CGPoint(x: c.x + nx * 26, y: c.y + ny * 26), color: .orange, size: 12,
                   onMove: { start, end in edit(.rotate, from: start, to: end) },
                   onEnd: { endDrag() })
        }
    }

    private var radialGuides: some View {
            let c = center
        let rx = radii.width, ry = radii.height
        return ZStack {
            Ellipse()
                .stroke(Color.yellow.opacity(0.9), lineWidth: 1.5)
                .frame(width: rx * 2, height: ry * 2)
                .rotationEffect(.degrees(-angle))
                .position(c)
                .allowsHitTesting(false)
            Ellipse()
                .stroke(Color.yellow.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: rx * 2 * CGFloat(MaskGeometry.innerRatio(mask)),
                       height: ry * 2 * CGFloat(MaskGeometry.innerRatio(mask)))
                .rotationEffect(.degrees(-angle))
                .position(c)
                .allowsHitTesting(false)
            Handle(position: c, color: .yellow, size: 14, onMove: { start, end in
                edit(.move, from: start, to: end)
            }, onEnd: { endDrag() })
            // angle 是 Double、rx/ry 是 CGFloat，混算会让 cos/sin 同时匹配
            // CoreGraphics 的 CGFloat 版和 _math 的 Double 版，这里统一按 Double 算再转回。
            let a = angle * Double.pi / 180
            let rxD = Double(rx), ryD = Double(ry)
            let xHandle = CGPoint(x: c.x + CGFloat(rxD * cos(a)), y: c.y - CGFloat(rxD * sin(a)))
            let yHandle = CGPoint(x: c.x + CGFloat(ryD * sin(a)), y: c.y + CGFloat(ryD * cos(a)))
            Handle(position: xHandle, color: .yellow, size: 12,
                   onMove: { start, end in edit(.radialX, from: start, to: end) }, onEnd: { endDrag() })
            Handle(position: yHandle, color: .yellow, size: 12,
                   onMove: { start, end in edit(.radialY, from: start, to: end) }, onEnd: { endDrag() })
            Handle(position: CGPoint(x: c.x + CGFloat((rxD + 24) * cos(a)),
                                     y: c.y - CGFloat((rxD + 24) * sin(a))), color: .orange, size: 12,
                   onMove: { start, end in edit(.rotate, from: start, to: end) },
                   onEnd: { endDrag() })
        }
    }

    /// 当前这次拖动的会话：记住按下点和按下那一刻的蒙版。
    /// 不能拿「当前蒙版」去叠加 DragGesture 的累计位移，否则控制点越拖越远。
    @State private var drag: MaskDragSession?
    @State private var dragToken: ParameterEditCoordinator.Token?

    private func edit(_ control: MaskGeometry.Control, from start: CGPoint, to end: CGPoint) {
        // 按下点变了说明是新的拖动：重建会话，避免上一次拖动没收到 onEnded 时残留
        if drag == nil || drag?.start != start {
            dragToken = s.parameterEdits.begin()
            drag = MaskDragSession(start: start, base: mask)
        }
        guard let session = drag, s.parameterEdits.valid(dragToken) else { return }
        let updated = session.updated(control, to: end, size: frame.size,
                                      constrained: NSEvent.modifierFlags.contains(.shift))
        if let compID = s.selectedMaskComponentID,
           let maskID = s.selectedMask,
           compID == updated.id,
           var comp = s.params.masks.first(where: { $0.id == maskID })?.components.first(where: { $0.id == compID }) {
            comp.applyGeometry(from: updated)
            s.updateMaskComponentLive(maskID: maskID, component: comp)
        } else {
            s.updateMaskLive(updated)
        }
    }

    private func endDrag() {
        drag = nil
        if s.parameterEdits.complete(dragToken) { s.endEdit() }
        dragToken = nil
    }
}

struct Handle: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let position: CGPoint
    var color: Color = .cyan
    var size: CGFloat = 14
    /// 回调给出「按下点」和「当前点」，都在叠加层本地坐标里。
    /// 不要在这里算 position + v.translation：translation 是从按下那一刻算起的累计值，
    /// 而叠加层每一帧都会按新蒙版重算 position，两者相加会让控制点越拖越远（参考线飘走）。
    var onMove: (CGPoint, CGPoint) -> Void
    var onEnd: () -> Void = {}
    var body: some View {
        Circle().fill(color).frame(width: size, height: size)
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
            .position(position)
            .gesture(DragGesture().onChanged { v in
                onMove(v.startLocation, v.location)
            }.onEnded { _ in onEnd() })
    }
}

// MARK: - 直方图
struct HistogramBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HistogramView(bins: s.hist)
                .frame(width: 260, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(s.showBefore ? Color.orange : Color.accentColor)
                        .frame(width: 6, height: 6)
                    Text(L10n.tr(s.showBefore ? "原图" : "调整后"))
                        .font(.system(size: 11, weight: .semibold))
                }
                Text(String(format: L10n.tr("原图 %d × %d"),
                            Int(s.sourceSize.width), Int(s.sourceSize.height)))
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(s.lastPreviewScale >= 0.999
                     ? "预览：全像素"
                     : String(format: L10n.tr("预览：%d%%（代理图）"), Int(s.lastPreviewScale * 100)))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(s.lastPreviewScale >= 0.999 ? Color.green : .secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
        .overlay(Rectangle().fill(Color(nsColor: .rfCardBorder)).frame(height: 0.5),
                 alignment: .top)
    }
}

struct HistogramView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let bins: (r: [Int], g: [Int], b: [Int], l: [Int])
    var body: some View {
        Canvas { ctx, size in
            guard !bins.l.isEmpty else { return }
            let maxV = max(bins.r.max() ?? 1, bins.g.max() ?? 1, bins.b.max() ?? 1, 1)
            func path(_ v: [Int]) -> Path {
                var p = Path()
                let n = v.count
                for i in 0..<n {
                    let x = Double(i) / Double(max(1,n - 1)) * size.width
                    let y = size.height - Double(v[i]) / Double(maxV) * size.height
                    if i == 0 { p.move(to: CGPoint(x: x, y: size.height)) }
                    p.addLine(to: CGPoint(x: x, y: y))
                }
                p.addLine(to: CGPoint(x: size.width, y: size.height))
                p.closeSubpath()
                return p
            }
            ctx.fill(path(bins.l), with: .color(WorkspaceTokens.secondaryText.opacity(0.24)))
            ctx.fill(path(bins.r), with: .color(.red.opacity(0.45)))
            ctx.fill(path(bins.g), with: .color(.green.opacity(0.45)))
            ctx.fill(path(bins.b), with: .color(.blue.opacity(0.45)))
        }
        .background(WorkspaceTokens.chartColor)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .stroke(Color(nsColor: .rfCardBorder), lineWidth: 0.5))
    }
}

// MARK: - 裁剪叠加层与上下双浮层工具条
struct CustomCropAspectPopover: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Binding var isPresented: Bool
    @State private var widthText = "21"
    @State private var heightText = "9"
    @State private var errorMessage = ""

    private let quickRatios: [(w: Double, h: Double, title: String)] = [
        (21, 9, "21:9"),
        (2.39, 1, "2.39:1"),
        (65, 24, "65:24"),
        (16, 10, "16:10"),
        (7, 5, "7:5"),
        (2, 1, "2:1")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("自定义裁切比例"))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(L10n.tr("支持 1:10 – 10:1"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 5)], spacing: 5) {
                ForEach(quickRatios, id: \.title) { item in
                    let isCur = s.cropPreset == .custom
                        && abs(s.cropCustomWidth - item.w) < 0.01
                        && abs(s.cropCustomHeight - item.h) < 0.01
                    Button {
                        s.applyCustomCropAspect(width: item.w, height: item.h)
                        isPresented = false
                    } label: {
                        Text(item.title)
                            .font(.system(size: 10.5, weight: isCur ? .semibold : .medium, design: .monospaced))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .foregroundStyle(isCur ? .white : WorkspaceTokens.primaryText)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(isCur ? WorkspaceTokens.accent : Color.primary.opacity(0.08))
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack(spacing: 6) {
                Text(L10n.tr("宽"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("21", text: $widthText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 58)
                    .onSubmit { applyInputs() }
                Text(":")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(L10n.tr("高"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("9", text: $heightText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 58)
                    .onSubmit { applyInputs() }

                Button {
                    let tmp = widthText
                    widthText = heightText
                    heightText = tmp
                    errorMessage = ""
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11))
                        .padding(5)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(L10n.tr("互换宽高数值"))
            }

            if !errorMessage.isEmpty {
                Text(L10n.tr(errorMessage))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.error)
            }

            HStack {
                Spacer()
                Button {
                    applyInputs()
                } label: {
                    Text(L10n.tr("应用比例"))
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .foregroundStyle(.white)
                        .background(WorkspaceTokens.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 248)
        .onAppear {
            widthText = AppState.formatAspectNumber(s.cropCustomWidth)
            heightText = AppState.formatAspectNumber(s.cropCustomHeight)
            errorMessage = ""
        }
    }

    private func applyInputs() {
        guard let parsed = AppState.parseCustomCropAspect(widthText: widthText, heightText: heightText),
              s.applyCustomCropAspect(width: parsed.width, height: parsed.height) else {
            errorMessage = "请输入 1:10 ~ 10:1 的有效比例"
            return
        }
        errorMessage = ""
        isPresented = false
    }
}

struct CropBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @State private var showCustomAspectPopover = false

    var body: some View {
        VStack(spacing: 0) {
            // 顶部：画幅比例预设 + 旋转翻转 + 重置 / 取消 / 完成
            HStack(spacing: 3) {
                Text(L10n.tr("画幅"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.62))
                    .padding(.leading, 4)

                ForEach(AppState.CropAspectPreset.allCases) { preset in
                    if preset == .custom {
                        let isSelected = s.cropPreset == .custom && s.cropAspectLocked
                        BarButton(
                            title: isSelected ? s.cropCustomRatioLabel : preset.rawValue,
                            active: isSelected,
                            help: "输入或选择自定义宽高比（如 21:9）"
                        ) {
                            showCustomAspectPopover.toggle()
                        }
                        .popover(isPresented: $showCustomAspectPopover, arrowEdge: .bottom) {
                            CustomCropAspectPopover(isPresented: $showCustomAspectPopover)
                                .environmentObject(s)
                        }
                    } else {
                        let isSelected = s.cropPreset == preset && (preset == .free ? !s.cropAspectLocked : true)
                        BarButton(title: preset.rawValue, active: isSelected) {
                            s.selectCropPreset(preset)
                        }
                    }
                }

                BarIconButton(systemName: "rectangle.portrait.rotate", help: "切换横竖构图比例") {
                    s.flipCropAspect()
                }

                BarIconButton(
                    systemName: s.cropAspectLocked ? "lock.fill" : "lock.open",
                    active: s.cropAspectLocked,
                    help: s.cropAspectLocked ? "已锁定画幅比例（拖动角点保持比例）" : "未锁定比例（自由调整）"
                ) {
                    if s.cropAspectLocked {
                        s.cropAspectLocked = false
                    } else {
                        let full = s.rotatedCanvasSize()
                        let curRatio = max(0.1, (s.params.cropW * Double(full.width)) / max(1.0, s.params.cropH * Double(full.height)))
                        s.cropLockedRatio = s.cropLockedRatio ?? curRatio
                        s.cropAspectLocked = true
                    }
                }

                Rectangle()
                    .fill(.white.opacity(0.2))
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                BarIconButton(systemName: "rotate.left", help: "逆时针旋转 90°") {
                    s.rotateBy90(clockwise: false)
                }
                BarIconButton(systemName: "rotate.right", help: "顺时针旋转 90°") {
                    s.rotateBy90(clockwise: true)
                }
                BarIconButton(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right", help: "水平翻转") {
                    s.flipHorizontal()
                }

                Rectangle()
                    .fill(.white.opacity(0.2))
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                BarButton(title: "重置", help: "恢复未裁剪与 0° 水平") {
                    s.resetCropAndGeometry()
                }
                Button(L10n.tr("取消")) { s.cancelCrop() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 6)
                Button {
                    s.finishCrop()
                } label: {
                    Text(L10n.tr("完成"))
                        .font(.system(size: 11, weight: .semibold))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.return)
                .padding(.trailing, 2)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .workspaceGlassCapsule()
            .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 4)
            .padding(.top, 8)

            Spacer()

            // 底部：精密滑动水平刻度尺 + 防黑角锁定开关 + 裁切像素读数
            HStack(spacing: 12) {
                LevelRulerControl(compact: true)
                    .frame(width: 390)

                Rectangle()
                    .fill(.white.opacity(0.18))
                    .frame(width: 1, height: 32)

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(isOn: Binding(
                        get: { s.cropConstrainToImage },
                        set: { next in
                            s.cropConstrainToImage = next
                            if next && abs(s.params.straighten) >= 0.01 {
                                s.setStraighten(s.params.straighten, constrain: true)
                            }
                        }
                    )) {
                        Text(L10n.tr("防黑角"))
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                    }
                    .toggleStyle(.checkbox)
                    .help(L10n.tr("旋转或移动裁切框时自动限制在有效画面内，防止黑角"))

                    let px = s.currentCroppedPixelSize()
                    Text("\(Int(px.width)) × \(Int(px.height)) px")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .workspaceGlassSurface(cornerRadius: 16)
            .shadow(color: .black.opacity(0.30), radius: 14, x: 0, y: 4)
            .padding(.bottom, 8)
        }
    }
}

/// 裁剪浮动条里的小按钮
struct BarButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title: String
    var active: Bool = false
    var help: String = ""
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Text(L10n.tr(title))
                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                .padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(active ? .white : (hover ? .white : .white.opacity(0.75)))
                .background(Capsule().fill(active ? Color.accentColor.opacity(0.92) : (hover ? .white.opacity(0.18) : .clear)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.tr(help))
        .onHover { hover = $0 }
    }
}

private struct BarIconButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let systemName: String
    var active: Bool = false
    var help: String = ""
    let action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10.5, weight: .medium))
                .padding(.horizontal, 6).padding(.vertical, 4)
                .foregroundStyle(active ? .white : (hover ? .white : .white.opacity(0.78)))
                .background(Capsule().fill(active ? Color.accentColor.opacity(0.92) : (hover ? .white.opacity(0.18) : .clear)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(L10n.tr(help))
        .onHover { hover = $0 }
    }
}

/// Screen-point hit regions remain usable at every photo zoom level.
enum CropHitTesting {
    static func role(at p: CGPoint, in r: CGRect) -> String? {
        guard r.insetBy(dx: -16, dy: -16).contains(p) else { return nil }
        let left = abs(p.x-r.minX), right = abs(p.x-r.maxX)
        let top = abs(p.y-r.minY), bottom = abs(p.y-r.maxY)
        if min(left,right) <= 22 && min(top,bottom) <= 22 {
            return (top <= bottom ? "t" : "b") + (left <= right ? "l" : "r")
        }
        let edges = [("l",left),("r",right),("t",top),("b",bottom)]
        if let edge = edges.min(by: { $0.1 < $1.1 }), edge.1 <= 16 { return edge.0 }
        return r.contains(p) ? "move" : nil
    }
}

/// 裁剪框叠加：暗化外部 + 三分/对齐网格 + L 形高亮角标与边柄 + 框内拖动 + 框外自由旋转倾角
struct CropOverlay: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    let frame: CGRect          // 预览图在画布上的显示矩形
    @State private var dragOriginBox: (x: Double, y: Double, w: Double, h: Double)?
    @State private var activeHandle: String?
    @State private var dragRotateBaseAngle: Double?
    @State private var dragRotateStartRad: Double?
    @State private var isRotatingCanvas = false

    // 归一化裁剪参数 → 叠加层本地坐标（原点 = 显示图左上）
    private var rect: CGRect {
        CGRect(x: CGFloat(s.params.cropX) * frame.width,
               y: (1 - CGFloat(s.params.cropY) - CGFloat(s.params.cropH)) * frame.height,
               width: CGFloat(s.params.cropW) * frame.width,
               height: CGFloat(s.params.cropH) * frame.height)
    }

    var body: some View {
        let r = rect
        let showFineGrid = isRotatingCanvas || s.straightenGridActive
        ZStack {
            Path { p in
                p.addRect(CGRect(origin: .zero, size: frame.size))
                p.addRect(r)
            }
            .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))
            .allowsHitTesting(false)

            // 构图三分线或旋转时的 9×9 精密对齐参考网格
            Path { p in
                let div = showFineGrid ? 9 : 3
                for i in 1..<div {
                    let fx = r.minX + r.width * CGFloat(i) / CGFloat(div)
                    p.move(to: CGPoint(x: fx, y: r.minY)); p.addLine(to: CGPoint(x: fx, y: r.maxY))
                    let fy = r.minY + r.height * CGFloat(i) / CGFloat(div)
                    p.move(to: CGPoint(x: r.minX, y: fy)); p.addLine(to: CGPoint(x: r.maxX, y: fy))
                }
            }
            .stroke(Color.white.opacity(showFineGrid ? 0.42 : 0.34), lineWidth: showFineGrid ? 0.7 : 0.85)
            .allowsHitTesting(false)

            // 框边线 + 暗色外轮廓确保白背景下清晰
            Rectangle().stroke(Color.black.opacity(0.35), lineWidth: 2.0)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .allowsHitTesting(false)
            Rectangle().stroke(Color.white.opacity(0.95), lineWidth: 1.0)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .allowsHitTesting(false)

            // 四角 L 形括号与四边居中短囊柄
            cropCornerBrackets(in: r)
            cropEdgePills(in: r)

            // 旋转倾角时显示居中大角度悬浮胶囊
            if isRotatingCanvas {
                Text(String(format: "%+.1f°", s.params.straighten))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.75)))
                    .overlay(Capsule(style: .continuous).stroke(Color.white.opacity(0.22), lineWidth: 0.7))
                    .position(x: r.midX, y: r.midY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .overlay {
            Color.clear
                .frame(width: frame.width + 64, height: frame.height + 64)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { v in
                        let localStart = CGPoint(x: v.startLocation.x - 32, y: v.startLocation.y - 32)
                        let localCur = CGPoint(x: v.location.x - 32, y: v.location.y - 32)
                        if activeHandle == nil {
                            activeHandle = CropHitTesting.role(at: localStart, in: r) ?? "rotate"
                            dragOriginBox = (s.params.cropX, s.params.cropY, s.params.cropW, s.params.cropH)
                            if activeHandle == "rotate" {
                                dragRotateBaseAngle = s.params.straighten
                                dragRotateStartRad = atan2(localStart.y - r.midY, localStart.x - r.midX)
                                isRotatingCanvas = true
                                s.straightenGridActive = true
                            }
                        }
                        if activeHandle == "rotate" {
                            rotateOutside(to: localCur, center: CGPoint(x: r.midX, y: r.midY))
                        } else if activeHandle == "move" {
                            move(by: v.translation)
                        } else if let role = activeHandle {
                            resize(role, by: v.translation)
                        }
                    }
                    .onEnded { _ in
                        if isRotatingCanvas {
                            isRotatingCanvas = false
                            s.straightenGridActive = false
                        }
                        if activeHandle != nil { s.endEdit() }
                        activeHandle = nil
                        dragOriginBox = nil
                        dragRotateBaseAngle = nil
                        dragRotateStartRad = nil
                    })
        }
        .offset(x: frame.minX, y: frame.minY)
        .coordinateSpace(name: "cropSpace")
    }

    @ViewBuilder
    private func cropCornerBrackets(in r: CGRect) -> some View {
        let arm: CGFloat = min(16, max(8, min(r.width, r.height) * 0.25))
        Path { p in
            // Top-Left
            p.move(to: CGPoint(x: r.minX, y: r.minY + arm)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + arm, y: r.minY))
            // Top-Right
            p.move(to: CGPoint(x: r.maxX - arm, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + arm))
            // Bottom-Left
            p.move(to: CGPoint(x: r.minX, y: r.maxY - arm)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + arm, y: r.maxY))
            // Bottom-Right
            p.move(to: CGPoint(x: r.maxX - arm, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - arm))
        }
        .stroke(Color.black.opacity(0.45), style: StrokeStyle(lineWidth: 4.5, lineCap: .square))
        .allowsHitTesting(false)

        Path { p in
            p.move(to: CGPoint(x: r.minX, y: r.minY + arm)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.minX + arm, y: r.minY))
            p.move(to: CGPoint(x: r.maxX - arm, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY + arm))
            p.move(to: CGPoint(x: r.minX, y: r.maxY - arm)); p.addLine(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX + arm, y: r.maxY))
            p.move(to: CGPoint(x: r.maxX - arm, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - arm))
        }
        .stroke(Color.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .square))
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func cropEdgePills(in r: CGRect) -> some View {
        let len: CGFloat = min(20, max(10, min(r.width, r.height) * 0.28))
        let specs: [(CGPoint, CGSize)] = [
            (CGPoint(x: r.midX, y: r.minY), CGSize(width: len, height: 3)),
            (CGPoint(x: r.midX, y: r.maxY), CGSize(width: len, height: 3)),
            (CGPoint(x: r.minX, y: r.midY), CGSize(width: 3, height: len)),
            (CGPoint(x: r.maxX, y: r.midY), CGSize(width: 3, height: len))
        ]
        ForEach(0..<specs.count, id: \.self) { i in
            RoundedRectangle(cornerRadius: 1.5)
                .fill(.white)
                .frame(width: specs[i].1.width, height: specs[i].1.height)
                .shadow(color: .black.opacity(0.65), radius: 1.5, x: 0, y: 0)
                .position(specs[i].0)
                .allowsHitTesting(false)
        }
    }

    private func rotateOutside(to cur: CGPoint, center: CGPoint) {
        guard let base = dragRotateBaseAngle, let startRad = dragRotateStartRad else { return }
        let curRad = atan2(cur.y - center.y, cur.x - center.x)
        var dRad = curRad - startRad
        while dRad > .pi { dRad -= 2 * .pi }
        while dRad < -.pi { dRad += 2 * .pi }
        var next = min(max(base - Double(dRad) * 180.0 / .pi, -45.0), 45.0)
        if !NSEvent.modifierFlags.contains(.option), abs(next) < 0.28 { next = 0.0 }
        s.setStraighten(next)
    }

    private func resize(_ role: String, by t: CGSize) {
        guard let o = dragOriginBox else { return }
        let dx = Double(t.width / max(frame.width, 1))
        let dy = -Double(t.height / max(frame.height, 1))   // 显示 y 向下 → 归一化向上
        let x0 = o.x, y0 = o.y, x1 = o.x + o.w, y1 = o.y + o.h
        let minDim = 0.05

        let full = s.rotatedCanvasSize()
        let cw = Double(max(1, full.width)), ch = Double(max(1, full.height))
        let shiftLock = NSEvent.modifierFlags.contains(.shift)
        let lockedPixelRatio: Double? = (s.cropAspectLocked || shiftLock)
            ? (s.cropLockedRatio ?? ((o.w * cw) / max(1, o.h * ch)))
            : nil
        let normRatio = lockedPixelRatio.map { $0 * (ch / cw) }

        var nx = x0, ny = y0, nw = o.w, nh = o.h
        if role.count == 2, let nr = normRatio, nr > 0.01 {
            // 角点拖动且锁定比例：以对角为锚点严格保持像素比例
            let isLeft = role.hasSuffix("l"), isTop = role.hasPrefix("t")
            let ax = isLeft ? x1 : x0
            let ay = isTop ? y0 : y1
            let draggedX = isLeft ? (x0 + dx) : (x1 + dx)
            let draggedY = isTop ? (y1 + dy) : (y0 + dy)
            let rawW = max(minDim, isLeft ? (ax - draggedX) : (draggedX - ax))
            let rawH = max(minDim, isTop ? (draggedY - ay) : (ay - draggedY))
            let availW = max(minDim, isLeft ? ax : (1.0 - ax))
            let availH = max(minDim, isTop ? (1.0 - ay) : ay)
            let maxW = min(availW, availH * nr)
            let candW = max(rawW, rawH * nr)
            nw = min(max(candW, minDim), maxW)
            nh = nw / nr
            nx = isLeft ? (ax - nw) : ax
            ny = isTop ? ay : (ay - nh)
        } else if role.count == 1, let nr = normRatio, nr > 0.01 {
            // 边柄拖动且锁定比例：以对边为锚点并在垂直轴居中对称缩放
            switch role {
            case "l", "r":
                let isLeft = (role == "l")
                let ax = isLeft ? x1 : x0
                let rawW = max(minDim, isLeft ? (ax - (x0 + dx)) : ((x1 + dx) - ax))
                let availW = max(minDim, isLeft ? ax : (1.0 - ax))
                let midY = o.y + o.h * 0.5
                let availH = min(midY, 1.0 - midY) * 2.0
                nw = min(rawW, min(availW, availH * nr))
                nh = nw / nr
                nx = isLeft ? (ax - nw) : ax
                ny = midY - nh * 0.5
            case "t", "b":
                let isTop = (role == "t")
                let ay = isTop ? y0 : y1
                let rawH = max(minDim, isTop ? ((y1 + dy) - ay) : (ay - (y0 + dy)))
                let availH = max(minDim, isTop ? (1.0 - ay) : ay)
                let midX = o.x + o.w * 0.5
                let availW = min(midX, 1.0 - midX) * 2.0
                nh = min(rawH, min(availH, availW / nr))
                nw = nh * nr
                nx = midX - nw * 0.5
                ny = isTop ? ay : (ay - nh)
            default: break
            }
        } else {
            // 自由比例拖动
            var bx0 = x0, by0 = y0, bx1 = x1, by1 = y1
            switch role {
            case "tl": bx0 = min(max(x0 + dx, 0), x1 - minDim); by1 = max(min(y1 + dy, 1), y0 + minDim)
            case "tr": bx1 = max(min(x1 + dx, 1), x0 + minDim); by1 = max(min(y1 + dy, 1), y0 + minDim)
            case "bl": bx0 = min(max(x0 + dx, 0), x1 - minDim); by0 = min(max(y0 + dy, 0), y1 - minDim)
            case "br": bx1 = max(min(x1 + dx, 1), x0 + minDim); by0 = min(max(y0 + dy, 0), y1 - minDim)
            case "t":  by1 = max(min(y1 + dy, 1), y0 + minDim)
            case "b":  by0 = min(max(y0 + dy, 0), y1 - minDim)
            case "l":  bx0 = min(max(x0 + dx, 0), x1 - minDim)
            case "r":  bx1 = max(min(x1 + dx, 1), x0 + minDim)
            default: break
            }
            nx = bx0; ny = by0; nw = bx1 - bx0; nh = by1 - by0
        }

        if s.cropConstrainToImage && abs(s.params.straighten) >= 0.01 {
            let c = Engine.constrainCropRect(
                x: nx, y: ny, w: nw, h: nh,
                imageSize: s.preStraightenImageSize(),
                angleDeg: s.params.straighten,
                lockedAspect: lockedPixelRatio,
                isMoving: false
            )
            nx = c.x; ny = c.y; nw = c.w; nh = c.h
        }
        s.set(\.cropX, nx); s.set(\.cropY, ny)
        s.set(\.cropW, nw); s.set(\.cropH, nh)
    }

    private func move(by t: CGSize) {
        guard let o = dragOriginBox else { return }
        let dx = Double(t.width / max(frame.width, 1))
        let dy = -Double(t.height / max(frame.height, 1))
        var x0 = min(max(o.x + dx, 0), 1 - o.w)
        var y0 = min(max(o.y + dy, 0), 1 - o.h)
        var w = o.w, h = o.h
        if s.cropConstrainToImage && abs(s.params.straighten) >= 0.01 {
            let c = Engine.constrainCropRect(
                x: x0, y: y0, w: w, h: h,
                imageSize: s.preStraightenImageSize(),
                angleDeg: s.params.straighten,
                lockedAspect: s.cropAspectLocked ? s.cropLockedRatio : nil,
                isMoving: true
            )
            x0 = c.x; y0 = c.y; w = c.w; h = c.h
        }
        s.set(\.cropX, x0); s.set(\.cropY, y0)
        s.set(\.cropW, w); s.set(\.cropH, h)
    }
}

// MARK: - 状态栏
struct StatusBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 5))
                .foregroundStyle(s.previewing ? Color.orange : Color.green)
            Text(L10n.tr(s.status))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if let it = s.current {
                HStack(spacing: 4) {
                    ForEach([ColorLabel.red, .yellow, .green, .blue, .purple], id: \.self) { lbl in
                        Circle()
                            .fill(colorForLabel(lbl))
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(.white, lineWidth: it.colorLabel == lbl ? 1.5 : 0))
                            .opacity(it.colorLabel == lbl ? 1.0 : 0.45)
                            .onTapGesture { s.setColorLabel(lbl) }
                            .help(L10n.tr(lbl.label))
                    }
                }
                .padding(.horizontal, 4)

                HStack(spacing: 3) {
                    ForEach(1...5, id: \.self) { i in
                        Image(systemName: i <= it.rating ? "star.fill" : "star")
                            .foregroundStyle(i <= it.rating ? .yellow : .secondary.opacity(0.5))
                            .font(.system(size: 11))
                            .onTapGesture { s.setRating(i == it.rating ? 0 : i) }
                    }
                }
                Button {
                    s.togglePick()
                } label: {
                    Label(L10n.tr(it.picked ? "已标记" : "标记"),
                          systemImage: it.picked ? "checkmark" : "flag")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .foregroundStyle(it.picked ? Color.white : Color.primary)
                        .background(Capsule().fill(it.picked ? Color.accentColor
                                                      : Color(nsColor: .rfPill)))
                }
                .buttonStyle(.plain)

                Button {
                    s.toggleReject()
                } label: {
                    Label(L10n.tr(it.rejected ? "已淘汰" : "淘汰"),
                          systemImage: "xmark")
                        .font(.system(size: 10.5, weight: .medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .foregroundStyle(it.rejected ? Color.white : Color.primary)
                        .background(Capsule().fill(it.rejected ? Color.red.opacity(0.85)
                                                               : Color(nsColor: .rfPill)))
                }
                .buttonStyle(.plain)
            }
            Button {
                s.showClippingWarning.toggle()
            } label: {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(s.showClippingWarning ? .orange : .secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.tr("高光/暗部溢出警示 (J)"))

            Button {
                s.edrEnabled.toggle()
            } label: {
                Text("EDR")
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .foregroundStyle(s.edrEnabled ? .white : .secondary)
                    .background(Capsule().fill(s.edrEnabled ? WorkspaceTokens.accent : Color(nsColor: .rfPill)))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("切换 HDR 扩展动态范围显示"))
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .background(.bar)
    }

    private func colorForLabel(_ l: ColorLabel) -> Color {
        switch l {
        case .none: return .clear
        case .red: return .red
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        }
    }
}

// MARK: - 多重曝光合成
struct MergeSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss

    /// 面板内直接勾选的当前文件夹照片
    @State private var selected: Set<UUID> = []
    /// 从文件夹外另外添加的文件
    @State private var external: [URL] = []
    @State private var mergeMode:MergeMode = .fusion
    @State private var alignEnabled = true
    @State private var alignMethod:AlignMethod = .translation
    @State private var panoramaProjection: PanoramaProjection = .cylindrical
    @State private var panoramaAutoCrop = true

    /// 最终合成顺序：文件夹照片按列表顺序，外部文件追加在后
    var list: [URL] {
        let inFolder = s.items.filter { selected.contains($0.id) }.map { $0.url }
        return inFolder + external
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(RoundedRectangle(cornerRadius: 8).fill(WorkspaceTokens.accent))
                Text(L10n.tr("多重曝光与全景合成"))
                    .font(.system(size: 15, weight: .bold))
            }

            // 合成方式
            VStack(alignment: .leading, spacing: 6) {
                Picker(L10n.tr("方式"), selection: $mergeMode) {
                    ForEach(MergeMode.allCases, id: \.self) { m in Text(L10n.tr(m.label)).tag(m) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(s.mergeRunning)
                Text(L10n.tr(mergeMode.hint))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if mergeMode == .panorama {
                VStack(alignment: .leading, spacing: 6) {
                    Picker(L10n.tr("投影方式"), selection: $panoramaProjection) {
                        ForEach(PanoramaProjection.allCases, id: \.self) { p in
                            Text(L10n.tr(p.label)).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(s.mergeRunning)
                    Text(L10n.tr(panoramaProjection.hint))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Toggle(L10n.tr("自动裁切边缘黑边（最大有效内接矩形）"), isOn: $panoramaAutoCrop)
                        .font(.system(size: 10.5))
                        .disabled(s.mergeRunning)
                }
            } else {
                // 对齐选项
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L10n.tr("先对齐帧（重叠区 NCC < 0.7 的帧自动剔除）"), isOn: Binding(
                        get: { alignEnabled || mergeMode == .denoise },
                        set: { alignEnabled = $0 }))
                        .font(.system(size: 10.5))
                        .disabled(mergeMode == .denoise || s.mergeRunning)
                    if alignEnabled || mergeMode == .denoise {
                        Picker(L10n.tr("对齐方式"), selection: $alignMethod) {
                            ForEach(AlignMethod.allCases, id: \.self) { m in
                                Text(L10n.tr(m.label)).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .disabled(s.mergeRunning)
                        Text(L10n.tr("平移：只补偿手持位移，快。透视：额外抗旋转/透视错位，帧歪得厉害时用"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 照片多选列表
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(L10n.tr("点击勾选要合成的照片"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button(L10n.tr("全选")) { selected = Set(s.items.map { $0.id }) }
                    Button(L10n.tr("全不选")) { selected.removeAll() }
                    Button(L10n.tr("选已标记")) {
                        selected = Set(s.items.filter { $0.picked }.map { $0.id })
                    }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(s.mergeRunning)

                ScrollView {
                    VStack(spacing: 2) {
                        if s.items.isEmpty {
                            Text(L10n.tr("还没有打开文件夹：点下面「添加文件…」直接选，或先 ⌘O 打开文件夹"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .padding(10)
                        }
                        ForEach(s.items) { item in
                            MergeRow(
                                title: item.url.lastPathComponent,
                                thumb: item.thumb,
                                checked: selected.contains(item.id)) {
                                    toggle(item.id)
                                }
                        }
                        // 文件夹外添加的文件
                        ForEach(Array(external.enumerated()), id: \.offset) { i, u in
                            MergeRow(title: u.lastPathComponent, thumb: nil,
                                     checked: true, removable: true) {
                                external.remove(at: i)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(height: 210)
                .background(Color(nsColor: .textBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(nsColor: .rfCardBorder), lineWidth: 0.5))

                HStack(spacing: 8) {
                    Button {
                        choose()
                    } label: {
                        Label(L10n.tr("添加文件夹外的文件…"), systemImage: "doc.badge.plus")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .disabled(s.mergeRunning)
                    Spacer()
                    Text(L10n.tr("已选 \(list.count) 张") + (list.count < 2 ? "（至少选 2 张）" : ""))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(list.count >= 2 ? Color.green : .secondary)
                }
            }

            if s.mergeRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr(s.mergeProgress)).font(.system(size: 11))
                }
            }
            Label(L10n.tr(mergeMode == .panorama
                          ? "输出 16 位全景 TIFF，文件名为「首张_全景.tif」，落在首张所在目录，拼接后自动载入继续调色"
                          : "输出 16 位 TIFF，文件名为「首张_合成.tif」，落在首张所在目录，合成后自动载入继续调色"),
                  systemImage: "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button(L10n.tr("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(s.mergeRunning)
                Button {
                    let urls = list
                    s.mergeMode = mergeMode; s.alignEnabled = alignEnabled; s.alignMethod = alignMethod
                    s.panoramaProjection = panoramaProjection; s.panoramaAutoCrop = panoramaAutoCrop
                    Task { await s.mergeExposures(urls) }
                } label: {
                    Label(L10n.tr(mergeMode == .panorama ? "开始拼接" : "开始合成"), systemImage: "play.fill")
                }
                .buttonStyle(WorkspaceButtonStyle(prominent:true))
                .keyboardShortcut(.defaultAction)
                .disabled(list.count < 2 || s.mergeRunning)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20).frame(width: 470).workspaceGlassPanel()
        .onAppear {
            mergeMode = s.mergeMode; alignEnabled = s.alignEnabled; alignMethod = s.alignMethod
            panoramaProjection = s.panoramaProjection; panoramaAutoCrop = s.panoramaAutoCrop
            // 默认带上之前已标记的照片
            selected = Set(s.items.filter { $0.picked }.map { $0.id })
        }
    }

    private func toggle(_ id: UUID) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.message = "选择要加入合成的照片（可按住 ⌘ 多选）"
        if p.runModal() == .OK {
            for u in p.urls where !external.contains(u) { external.append(u) }
        }
    }
}

// 合成面板里的可勾选行
struct MergeRow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title: String
    let thumb: CGImage?
    let checked: Bool
    var removable: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                ZStack {
                    if let thumb {
                        Image(decorative: thumb, scale: 1)
                            .resizable().scaledToFill()
                    } else {
                        Image(systemName: "doc")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 30, height: 30)
                .clipped()
                .cornerRadius(4)

                Text(L10n.tr(title))
                    .font(.system(size: 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Image(systemName: removable ? "xmark.circle.fill"
                    : (checked ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 14))
                    .foregroundStyle(removable ? AnyShapeStyle(Color.secondary)
                        : (checked ? AnyShapeStyle(WorkspaceTokens.accent)
                           : AnyShapeStyle(HierarchicalShapeStyle.tertiary)))
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(checked && !removable
                          ? WorkspaceTokens.accent.opacity(0.08) : .clear))
        }
        .buttonStyle(.plain)
    }
}
