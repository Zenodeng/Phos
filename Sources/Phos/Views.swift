import SwiftUI
import CoreImage
import UniformTypeIdentifiers

// MARK: - 便捷改参（拖动时实时渲染，松手才进历史栈）
extension AppState {
    func set<T>(_ kp: WritableKeyPath<EditParams, T>, _ v: T) {
        guard !isSourceProtected else { status = protectedSourceHint; return }
        guard !sidecarReadFailed else {
            status = "旁档损坏只读，请先备份恢复后再调整"
            return
        }
        if showBefore || splitComparison || lensCompare {
            showBefore = false
            splitComparison = false
            lensCompare = false
        }
        params[keyPath: kp] = v
        render()
    }
    func endEdit() {
        guard cropSession == nil, !editingLocked else { return }
        history.push(params)
        updateTutorialMilestones()
        reloadSourceIfRawSettingsChanged()
        saveAfterInteraction()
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

/// 参数滑杆的语义轨道样式。
enum SliderTrackStyle: Equatable {
    case automatic
    case standard
    case bipolar
    case temperature
    case tint
    case vibrance
    case saturation
    case hueSpectrum
    case hslBandHue(Int)
    case hslBandSat(Int)
    case hslBandLum(Int)
    case luma
}

struct SliderRow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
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
    var trackStyle: SliderTrackStyle = .automatic
    var onEdit: () -> Void = {}
    @State private var draft = ""
    @State private var initialDraft = ""
    @State private var invalid = false
    @State private var clampedNotice: String? = nil
    @State private var inputToken: ParameterEditCoordinator.Token?
    @State private var sliderToken: ParameterEditCoordinator.Token?
    @State private var localStart: Double = 0
    @State private var sliderActive = false
    @State private var sliderCancelled = false
    @State private var numericActive = false
    @State private var rowHover = false
    @State private var dragStartPos: Double? = nil
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.workspaceAccessibility) private var accessOptions
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var precision: Int { decimals ?? (range.upperBound - range.lowerBound >= 50 ? 0 : 2) }
    private var formatted: String { String(format:"%.*f",precision,value) }
    private var formattedRange: String {
        "\(String(format: "%.*f", precision, range.lowerBound))...\(String(format: "%.*f", precision, range.upperBound))"
    }
    private var modified: Bool { abs(value - defaultValue) > 1e-4 }
    private var bipolar: Bool { range.lowerBound < 0 && range.upperBound > 0 }
    private var effectiveTrackStyle: SliderTrackStyle {
        if trackStyle != .automatic { return trackStyle }
        return bipolar ? .bipolar : .standard
    }
    private var shortcutFocused: Bool {
        guard let parameterID else { return false }
        return photoState.activeParameterHighlighted && photoState.activeParameterID == parameterID
    }
    private func position(_ v: Double) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        if response == 1 { return min(max((v-range.lowerBound)/span, 0), 1) }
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
    private func resetToDefault() {
        photoState.parameterEdits.invalidate()
        if abs(value - defaultValue) > 1e-9 {
            value = defaultValue
            onEdit()
        }
    }
    static func trackGradientColors(for style: SliderTrackStyle, dark: Bool) -> [Color]? {
        switch style {
        case .temperature:
            return [
                Color(red: 0.28, green: 0.50, blue: 0.88).opacity(dark ? 0.65 : 0.55),
                Color.primary.opacity(dark ? 0.14 : 0.08),
                Color(red: 0.90, green: 0.70, blue: 0.28).opacity(dark ? 0.68 : 0.60)
            ]
        case .tint:
            // Phos uses Core Image target-neutral Y: negative magenta, positive green.
            // The same sign convention is used for masks and shadow calibration.
            return [
                Color(red: 0.78, green: 0.34, blue: 0.68).opacity(dark ? 0.62 : 0.52),
                Color.primary.opacity(dark ? 0.14 : 0.08),
                Color(red: 0.28, green: 0.68, blue: 0.42).opacity(dark ? 0.62 : 0.52)
            ]
        case .vibrance, .saturation:
            return [
                Color(white: dark ? 0.36 : 0.62).opacity(0.60),
                Color(red: 0.85, green: 0.65, blue: 0.32).opacity(0.55),
                Color(red: 0.88, green: 0.36, blue: 0.48).opacity(0.58)
            ]
        case .hueSpectrum:
            return (0...8).map { Color(hue: Double($0) / 8.0, saturation: 0.68, brightness: dark ? 0.85 : 0.78).opacity(0.75) }
        case .hslBandHue(let idx):
            let baseHue = Double(max(0, min(7, idx))) / 8.0
            let left = (baseHue - 0.08 + 1.0).truncatingRemainder(dividingBy: 1.0)
            let right = (baseHue + 0.08).truncatingRemainder(dividingBy: 1.0)
            return [
                Color(hue: left, saturation: 0.68, brightness: dark ? 0.86 : 0.76).opacity(0.72),
                Color(hue: baseHue, saturation: 0.72, brightness: dark ? 0.88 : 0.78).opacity(0.78),
                Color(hue: right, saturation: 0.68, brightness: dark ? 0.86 : 0.76).opacity(0.72)
            ]
        case .hslBandSat(let idx):
            let baseHue = Double(max(0, min(7, idx))) / 8.0
            return [
                Color(white: dark ? 0.36 : 0.66).opacity(0.55),
                Color(hue: baseHue, saturation: 0.75, brightness: dark ? 0.86 : 0.74).opacity(0.78)
            ]
        case .hslBandLum(let idx):
            let baseHue = Double(max(0, min(7, idx))) / 8.0
            return [
                Color(white: dark ? 0.14 : 0.25).opacity(0.72),
                Color(hue: baseHue, saturation: 0.55, brightness: 0.68).opacity(0.60),
                Color(white: 0.94).opacity(0.72)
            ]
        case .luma:
            return [
                Color(white: dark ? 0.18 : 0.28).opacity(0.45),
                Color.primary.opacity(dark ? 0.18 : 0.12),
                Color(white: dark ? 0.92 : 0.86).opacity(dark ? 0.42 : 0.65)
            ]
        case .automatic, .standard, .bipolar:
            return nil
        }
    }
    @ViewBuilder private func sliderThumb(width: CGFloat, height: CGFloat) -> some View {
        let dark = colorScheme == .dark
        let motionDisabled = reduceMotion || accessOptions.reduceMotion
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !accessOptions.reduceTransparency && !reduceTransparency && !disabledGlass {
            let tintStrength = appTheme.glassTintStrength
            let thumbTint = (sliderActive && tintStrength > 0.01)
                ? appTheme.glassTintColor(dark: dark).opacity(tintStrength * 0.34)
                : nil
            Capsule(style: .continuous)
                .fill(Color.white.opacity(sliderActive ? (dark ? 0.14 : 0.22) : (dark ? 0.10 : 0.18)))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(
                            sliderActive ? appTheme.accentColor(dark: dark).opacity(0.76) : Color.primary.opacity(dark ? 0.18 : 0.12),
                            lineWidth: sliderActive ? 1.0 : 0.45
                        )
                )
                .frame(width: width, height: height)
                .glassEffect(.regular.tint(thumbTint).interactive(!motionDisabled), in: Capsule())
        } else {
            sliderThumbFallback(width: width, height: height)
        }
        #else
        sliderThumbFallback(width: width, height: height)
        #endif
    }
    private func sliderThumbFallback(width: CGFloat, height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark ? Color(white: 0.94) : Color.white)
            .overlay(
                Capsule(style: .continuous)
                    .stroke(
                        sliderActive ? WorkspaceTokens.accent.opacity(0.85) : Color.black.opacity(0.24),
                        lineWidth: sliderActive ? 1.2 : 0.65
                    )
            )
            .shadow(color: .black.opacity(sliderActive ? 0.28 : 0.16), radius: sliderActive ? 2.5 : 1.2, x: 0, y: 1)
            .frame(width: width, height: height)
    }
    var body: some View {
        let currentPos = position(value)
        let defaultPos = position(defaultValue)
        let gradient = Self.trackGradientColors(for: effectiveTrackStyle, dark: colorScheme == .dark)
        let isBipolarFill = bipolar || effectiveTrackStyle == .bipolar
        VStack(spacing:0) {
            HStack(spacing:5) {
                Text(L10n.tr(label)).font(.system(size:12)).foregroundStyle(WorkspaceTokens.primaryText)
                    .lineLimit(1).help(L10n.tr("双击复位") + " · " + L10n.tr(label))
                    .onTapGesture(count: 2) { resetToDefault() }
                if modified {
                    Button { resetToDefault() } label: {
                        Circle()
                            .fill(WorkspaceTokens.accent)
                            .frame(width: 4.5, height: 4.5)
                            .padding(3)
                            .contentShape(Circle())
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .accessibilityLabel(L10n.tr("已修改") + "，" + L10n.tr("复位") + L10n.tr(label))
                    .help(L10n.tr("点击复位"))
                }
                Spacer(minLength:4)
                if !unit.isEmpty { Text(L10n.tr(unit)).font(.system(size:10.5)).foregroundStyle(WorkspaceTokens.secondaryText) }
                TextField(L10n.tr(label),text:$draft)
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .font(.system(size:11,design:.monospaced)).monospacedDigit()
                    .foregroundStyle(invalid ? WorkspaceTokens.error : (modified ? WorkspaceTokens.accent : WorkspaceTokens.primaryText))
                    .padding(.horizontal,6).frame(width:62,height:21)
                    .background(WorkspaceTokens.readoutColor,in:RoundedRectangle(cornerRadius:5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius:5, style: .continuous).strokeBorder(invalid ? WorkspaceTokens.error : (focused || sliderActive) ? WorkspaceTokens.accent : WorkspaceTokens.hairline,lineWidth:(focused || invalid || sliderActive) ? 1.4 : 0.5).allowsHitTesting(false))
                    .focused($focused).onSubmit { commitInput(leaving:false) }
                    .onExitCommand { cancelInput() }
                    .onChange(of:focused) { _, active in if active { startInput() } else { commitInput(leaving:true) } }
                    .accessibilityLabel(L10n.tr(label+"数值")).accessibilityHint(L10n.tr(invalid ? "请输入有效数字" : "Enter确认，Esc取消"))
                    .help(L10n.tr("输入数值，Enter确认，Esc取消；范围 \(range.lowerBound) 至 \(range.upperBound)"))
            }.frame(height:23)
            GeometryReader { g in
                let thumbW: CGFloat = sliderActive ? 22 : 18
                let thumbH: CGFloat = sliderActive ? 13.5 : 11
                let pad: CGFloat = 11
                let usable = max(1, g.size.width - pad * 2)
                let centerY = g.size.height / 2
                let thumbX = pad + CGFloat(currentPos) * usable
                let anchorX = pad + CGFloat(isBipolarFill ? defaultPos : 0) * usable
                let fillMinX = min(thumbX, anchorX)
                let fillW = abs(thumbX - anchorX)

                ZStack(alignment: .leading) {
                    // 轨道底色（语义渐变或中性暗/浅槽）
                    Capsule(style: .continuous)
                        .fill(
                            gradient.map {
                                AnyShapeStyle(LinearGradient(colors: $0, startPoint: .leading, endPoint: .trailing))
                            } ?? AnyShapeStyle(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.10))
                        )
                        .frame(height: gradient != nil ? 4.5 : 3.5)
                        .padding(.horizontal, pad)
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08), lineWidth: 0.4)
                                .padding(.horizontal, pad)
                        )

                    // 从零点（双极）或左端（单极）出发的填充指示条
                    if fillW > 0.5 && (gradient == nil || effectiveTrackStyle == .luma) {
                        Capsule(style: .continuous)
                            .fill(appTheme.fillColor(dark: colorScheme == .dark).opacity(sliderActive ? 0.94 : 0.82))
                            .frame(width: fillW, height: 3.5)
                            .offset(x: fillMinX)
                    }

                    // 清晰零点 / 默认刻度标线
                    Rectangle()
                        .fill(WorkspaceTokens.primaryText.opacity(colorScheme == .dark ? 0.46 : 0.36))
                        .frame(width: 1.2, height: 9)
                        .position(x: pad + CGFloat(defaultPos) * usable, y: centerY)
                        .allowsHitTesting(false)

                    // 液态玻璃胶囊手柄
                    sliderThumb(width: thumbW, height: thumbH)
                        .position(x: thumbX, y: centerY)
                        .workspaceMotion(
                            reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.Spring.thumb,
                            value: sliderActive
                        )
                }
                .contentShape(Rectangle())
                .gesture(
                    TapGesture(count: 2).onEnded { resetToDefault() }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { v in
                            guard !sliderCancelled else { return }
                            if photoScoped, let tok = sliderToken, !photoState.parameterEdits.valid(tok) {
                                sliderCancelled = true
                                return
                            }
                            if !sliderActive {
                                sliderCancelled = false
                                beginSlider()
                                dragStartPos = position(value)
                            }
                            let fine = NSEvent.modifierFlags.contains(.option)
                            let targetPos: Double
                            if fine, let startPos = dragStartPos {
                                targetPos = min(max(startPos + Double(v.translation.width / usable) * 0.2, 0), 1)
                            } else {
                                targetPos = min(max(Double((v.location.x - pad) / usable), 0), 1)
                            }
                            let candidate = actual(targetPos)
                            guard SliderRoundTripPolicy.isEdit(candidate, current: value, range: range) else { return }
                            value = candidate
                        }
                        .onEnded { _ in
                            dragStartPos = nil
                            if sliderActive { finishSlider() }
                            sliderCancelled = false
                        }
                )
            }
            .frame(height: 20)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.tr(label+"滑杆"))
            .accessibilityValue(formatted + (unit.isEmpty ? "" : " " + L10n.tr(unit)))
            .accessibilityHint(L10n.tr("双击复位，按住 Option 慢速微调"))
            .accessibilityAdjustableAction { direction in
                photoState.parameterEdits.finishCurrent()
                let delta = direction == .increment ? step : -step
                let next = min(max(value + delta, range.lowerBound), range.upperBound)
                if next != value { value = next; onEdit() }
            }
            if invalid { Text(L10n.tr("未应用：输入无效，已保留原值")).font(.system(size:10.5)).foregroundStyle(WorkspaceTokens.error).frame(maxWidth:.infinity,alignment:.trailing) }
            else if let clampedNotice { Text(clampedNotice).font(.system(size:10.5)).foregroundStyle(WorkspaceTokens.secondaryText).frame(maxWidth:.infinity,alignment:.trailing) }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 1)
        .frame(minHeight: 43)
        .background(
            shortcutFocused ? WorkspaceTokens.accent.opacity(0.095)
                : (rowHover ? Color.primary.opacity(0.038) : .clear),
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .overlay(alignment: .leading) {
            if shortcutFocused {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(WorkspaceTokens.accent)
                    .frame(width: 2.5, height: 28)
                    .offset(x: -2)
            }
        }
        .modifier(ParameterRowIdentityModifier(parameterID: parameterID))
        .onHover { inside in
            rowHover = inside
            guard let parameterID else { return }
            if inside { photoState.hoveredParameterID = parameterID }
            else if photoState.hoveredParameterID == parameterID { photoState.hoveredParameterID = nil }
        }
        .onAppear { draft = formatted }
        .onChange(of:value) { _, _ in if !focused { draft = formatted } }
        .onChange(of:photoState.parameterInputGeneration) { _, generation in
            if inputToken?.generation == generation || sliderToken?.generation == generation { return }
            if numericActive || sliderActive || invalid { resetInput() }
            clampedNotice = nil
        }
        .onExitCommand {
            if numericActive { cancelInput() }
            else if sliderToken != nil { photoState.parameterEdits.invalidate(); sliderToken = nil }
        }
        .contextMenu {
            Button(L10n.tr("复位")+L10n.tr(label)) { resetToDefault() }.disabled(!modified)
        }
    }
    private func startInput() {
        let compact = abs(value - (Double(formatted) ?? value)) < 1e-6 ? formatted : String(value)
        initialDraft = compact; draft = compact; invalid = false; clampedNotice = nil; numericActive = true
        if photoScoped { inputToken = photoState.parameterEdits.begin(finish:{ commitInput(leaving:true) },cancel:{ resetInput() }) }
    }
    private func commitInput(leaving: Bool) {
        guard numericActive else { return }
        if photoScoped && !photoState.parameterEdits.valid(inputToken) { resetInput(); return }
        guard draft != initialDraft else { finishInput(); return }
        guard let parsed = ParameterInputPolicy.parse(draft, in: range) else {
            invalid = true
            clampedNotice = nil
            // Keep the draft on Return. On blur, finish this token immediately.
            // Invalidating the shared generation after the next field has begun
            // editing makes it lose focus and routes ⌘A/⌘V to the photo list.
            if leaving {
                finishInput()
                photoState.parameterNudge.showBriefMessage(
                    title: L10n.tr(label),
                    detail: L10n.tr("未应用：输入无效，已保留原值")
                )
            }
            return
        }
        if photoScoped { _ = photoState.parameterEdits.complete(inputToken) }
        numericActive = false
        if parsed.value != value { value = parsed.value; onEdit() }
        resetInput()
        if parsed.clamped {
            let corrected = String(format: "%.*f", precision, parsed.value)
            let msg = "\(L10n.tr("已按允许范围修正"))：\(corrected) (\(formattedRange))"
            clampedNotice = msg
            photoState.parameterNudge.showBriefMessage(title: L10n.tr(label), detail: msg)
        } else {
            clampedNotice = nil
        }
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
        clampedNotice = nil
        resetInput()
    }
    private func beginSlider() {
        guard !sliderActive else { return }
        sliderActive = true; localStart = value; clampedNotice = nil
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
        let token = sliderToken
        sliderToken = nil
        sliderActive = false
        if photoScoped {
            let completed = photoState.parameterEdits.complete(token)
            photoState.endInteractiveEdit()
            guard completed else { return }
        }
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
            ToolButton(systemImage: "square.on.square", title: L10n.tr("前后对比 (B)"),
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
                                    }.buttonStyle(WorkspacePlainButtonStyle()).help(L10n.tr("选择用于同步：\(it.url.lastPathComponent)"))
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
    @Environment(\.workspaceAccessibility) private var accessOptions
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
                        .foregroundStyle(i <= item.rating ? WorkspaceTokens.rating : .white.opacity(0.75))
                }
            }
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(.black.opacity(0.45), in: Capsule())
            .padding(4)

            if item.picked {
                Image(systemName: "checkmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, WorkspaceTokens.success)
                    .font(.system(size: 15))
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }
        }
        .scaleEffect(hover && !selected && !reduceMotion && !accessOptions.reduceMotion ? WorkspaceMotion.Scale.hoverListItem : 1)
        .overlay(RoundedRectangle(cornerRadius: 6)
            .stroke(selected ? WorkspaceTokens.accent : Color(nsColor: .rfCardBorder),
                    lineWidth: selected ? 2.5 : 0.5))
        .shadow(color: selected ? WorkspaceTokens.accent.opacity(0.35) : .clear,
                radius: 5, x: 0, y: 2)
        .workspaceMotion(reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions), value: hover)
        .onHover { hover = $0 }
    }
}

// MARK: - 画布
struct CanvasPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var accessOptions
    @ObservedObject var session: WorkspaceSessionState = WorkspaceSessionState(persist: false)
    /// 视图模式的动画滞后副本：模式切换时在动画事务内提交，
    /// 让交叉淡入真正播放出来（而不是在 onChange 里改状态时错过时机）。
    @State private var animatedMode: CanvasDisplayMode = .single
    /// 换片淡入的触发令牌：照片 ID 或渲染修订号变化时 +1，驱动一次淡入。
    @State private var canvasArrivalToken: Int = 0
    /// 画布当前的不透明度：换片时短暂降到 0 再升回 1，形成交叉淡入。
    @State private var canvasOpacity: CGFloat = 1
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
    @State private var isDropTargeted = false
    @State private var hoveringSplitHandle = false

    private var activeBrushCursorSpec: BrushCursorSpec? {
        guard !s.cropMode, !s.showBefore, !usingHand, !s.splitComparison,
              !s.guidedUprightActive, !s.straightenLineToolActive,
              !s.whiteBalancePicker, !s.pointColorPicker, !s.bokehFocusPicker else { return nil }
        if s.retouchActive {
            guard retouchDraft == nil else { return nil }
            let f = min(max(s.retouchFeather, 0.05), 1.0)
            return BrushCursorSpec(radius: s.retouchRadius, innerFactor: max(0.05, 1.0 - f * 0.45), kind: .retouch)
        }
        guard s.maskDrawingKind == nil else { return nil }
        if s.pendingBrushCreation {
            let f = min(max(s.brushFeather, 0), 1)
            return BrushCursorSpec(radius: s.brushRadius, innerFactor: max(0.05, 1.0 - f), kind: .maskPaint)
        }
        guard let id = s.selectedMask,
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
        s.cropMode || s.whiteBalancePicker || s.pointColorPicker || s.retouchActive || s.guidedUprightActive || s.straightenLineToolActive || s.selectedMask != nil || s.maskDrawingKind != nil || s.pendingBrushCreation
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
        if s.cropMode { safe.origin.y += 50; safe.size.height = max(1, safe.height - 134) }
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
            let isBrowse = session.mode == .browse
            let showSingle = !isBrowse && s.canvasDisplayMode == .single
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    StudioStyle.canvas
                    BridgeStageView(session: session)
                        .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                        .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                }
                .opacity(isBrowse ? 1 : 0)
                .allowsHitTesting(isBrowse)
                .accessibilityHidden(!isBrowse)
                // 浏览态 ↔ 编辑态的交叉淡入。
                // 改动前是纯 opacity 硬切：切换的瞬间两层同时可见，
                // 画面会有一次「重影」，读起来像是渲染出错。
                .workspaceMotion(
                    reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions),
                    value: isBrowse
                )

                singleCanvas(geo: geo, shell: shell, isActive: showSingle)
                    .opacity(showSingle ? 1 : 0)
                    .allowsHitTesting(showSingle)
                    .accessibilityHidden(!showSingle)
                    .workspaceMotion(
                        reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions),
                        value: showSingle
                    )

                if isBrowse && session.quickReviewActive {
                    BridgeQuickReviewOverlay(session: session)
                        .frame(width: max(1, geo.size.width), height: max(1, geo.size.height))
                } else if !isBrowse {
                    // 模式切换：交叉淡入 + 轻微缩放，而不是硬切。
                    // 这是画布上最显眼的过渡，Apple 的 Photos / Lightroom 都是这样切换视图的。
                    switch animatedMode {
                    case .grid:
                        ZStack(alignment: .topLeading) {
                            StudioStyle.canvas
                            GridCanvasView()
                                .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                        }
                        .transition(.opacity)
                        .scaleEffect(1.0)
                    case .compare:
                        ZStack(alignment: .topLeading) {
                            StudioStyle.canvas
                            CompareCanvasView()
                                .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                        }
                        .transition(.opacity)
                    case .reference:
                        ZStack(alignment: .topLeading) {
                            StudioStyle.canvas
                            ReferenceCanvasView()
                                .frame(width: max(1, shell.safeCanvas.width), height: max(1, shell.safeCanvas.height))
                                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                        }
                        .transition(.opacity)
                    case .single:
                        // 单图模式由上面 singleCanvas 那一层承担，
                        // 这里留一个带 transition 的空视图：
                        // 若没有它，从网格切回单图时那一层是「突然出现」的，
                        // 因为 transition 只在视图身份变化时才有插入/移除可播。
                        EmptyView()
                            .transition(.opacity)
                    }
                }
                if s.tutorialActive && s.isCurrentPhotoInTutorialSession {
                    let coachBottomPadding: CGFloat = {
                        if isBrowse && session.bridgeStageMode == .filmstripReview { return 104 }
                        if !isBrowse && s.canvasDisplayMode == .single {
                            if s.cropMode { return 90 }
                            if s.splitComparison { return 58 }
                        }
                        return 8
                    }()
                    InteractiveCoachBanner()
                        .frame(maxWidth: min(720, max(280, shell.safeCanvas.width - 24)))
                        .padding(.bottom, coachBottomPadding)
                        .frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height, alignment: .bottom)
                        .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                }
                if s.sidecarReadFailed || s.saveFailurePending != nil || s.currentSuspendedCropDraft != nil {
                    VStack(spacing: 6) {
                        if s.sidecarReadFailed {
                            let corruptNames = s.sidecarCorruptFileURLs.map(\.lastPathComponent).joined(separator: "、")
                            HStack(spacing: 8) {
                                Image(systemName: "lock.trianglebadge.exclamationmark")
                                    .foregroundStyle(.orange)
                                Text(corruptNames.isEmpty
                                     ? L10n.tr("旁档损坏，当前为只读保护模式（调整与快照已锁定）")
                                     : L10n.tr("旁档损坏，当前为只读保护模式") + "（\(corruptNames)）")
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Button(L10n.tr("备份并解锁")) {
                                    s.recoverReadOnlyPhotoByBackingUpCorruptSidecar()
                                }
                                .disabled(s.isSourceProtected)
                                .controlSize(.mini)
                                Button(L10n.tr("在访达中显示")) {
                                    if let u = s.sidecarCorruptFileURLs.first ?? s.current?.url {
                                        NSWorkspace.shared.activateFileViewerSelecting([u])
                                    }
                                }
                                .controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .workspaceGlassSurface(cornerRadius: 10)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.orange.opacity(0.6), lineWidth: 0.8).allowsHitTesting(false))
                        }
                        if s.saveFailurePending != nil {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text(L10n.tr("编辑记录尚未写入磁盘，可重试或放弃未保存更改以切换照片"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Button(L10n.tr("重试保存")) { _ = s.retrySaveCurrent() }
                                    .controlSize(.mini)
                                Button(L10n.tr("放弃并恢复")) { s.discardUnsavedCurrentChangesAndContinue() }
                                    .controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .workspaceGlassSurface(cornerRadius: 10)
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.red.opacity(0.55), lineWidth: 0.8).allowsHitTesting(false))
                        }
                        if s.currentSuspendedCropDraft != nil && !s.cropMode {
                            HStack(spacing: 8) {
                                Image(systemName: "crop")
                                    .foregroundStyle(WorkspaceTokens.accent)
                                Text(L10n.tr("检测到上次切换离开前尚未应用的裁剪草稿"))
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Button(L10n.tr("恢复裁剪草稿")) { s.restoreSuspendedCropDraft() }
                                    .controlSize(.mini)
                                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                                Button(L10n.tr("丢弃")) { s.discardSuspendedCropDraft() }
                                    .controlSize(.mini)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .workspaceGlassSurface(cornerRadius: 10)
                        }
                    }
                    .frame(maxWidth: min(680, max(280, shell.safeCanvas.width - 24)))
                    .padding(.top, 10)
                    .frame(width: shell.safeCanvas.width, alignment: .top)
                    .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
                }
            }
            .onAppear {
                canvasSize = geo.size
                animatedMode = s.canvasDisplayMode
            }
            .onChange(of: geo.size) { _, size in canvasSize = size }
            .onChange(of: s.current?.id) { _, _ in
                dragOwner = nil; dragPhoto = nil; loadingView = nil
                retouchDraft = nil; retouchAdjustingSource = false; retouchToken = nil
                maskOrigin = nil; maskGestureStart = nil; lastBrush = nil
                drawingStart = nil; drawingOriginal = nil; painting = false; sampled = false; maskToken = nil
                if session.lockViewportOnSwitch {
                    session.clampViewportCenterForSwitch()
                } else {
                    session.resetManualViewport()
                    originalViewport = CanvasViewport()
                }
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
            // 视图模式切换：交叉淡入。硬切会让「换了视图」这件事显得生硬，
            // Apple 的 Photos / Lightroom 在这里都是渐变过去的。
            //
            // 注意：不能在 onChange 里 withAnimation —— 状态此刻已经变了，
            // transition 早已错过播放时机。这里用滞后的 @State 在动画块内
            // 提交新值，视图身份才会真正在动画事务中切换。
            .onChange(of: s.canvasDisplayMode) { _, next in
                guard !reduceMotion, !accessOptions.reduceMotion else {
                    animatedMode = next
                    return
                }
                withAnimation(WorkspaceMotion.Spring.panel) {
                    animatedMode = next
                }
            }
            // 换片淡入：新的照片渲染到位时溶解进来，而不是硬切。
            // 只按「照片身份」触发 —— 参数微调时 revision 也会变，若按它触发，
            // 每拖一次滑杆整张图就会闪一下，那是噪音而不是质感。
            //
            // 不淡到全透明：画布底色是深色，完全消失会「黑一下」再亮起来，
            // 比硬切更刺眼。停在 0.35 上做一次快速溶解，既能柔化切换，
            // 又不会露出背景。
            .onChange(of: s.displayFrame?.key.photoID) { old, new in
                guard let new, new != old, !reduceMotion, !accessOptions.reduceMotion else { return }
                canvasOpacity = 0.35
                // 推到下一个 runloop 再淡入，保证 0.35 这一帧真的被渲染出来，
                // 否则同一个 turn 里的两次赋值会被合并成一次，溶解就消失了。
                DispatchQueue.main.async {
                    withAnimation(WorkspaceMotion.fade(options: accessOptions)) {
                        canvasOpacity = 1
                    }
                }
                canvasArrivalToken &+= 1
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
                    let topWarningRows = (s.sidecarReadFailed ? 1 : 0) + (s.saveFailurePending != nil ? 1 : 0) + (s.currentSuspendedCropDraft != nil && !s.cropMode ? 1 : 0)
                    let hasToolBanner = s.cropMode || s.lensCompare || s.guidedUprightActive || s.straightenLineToolActive || s.softProof.enabled || s.maskDrawingKind != nil || (s.oneToOne && s.displayFrame?.fullResolution != true)
                    let yOffset = CGFloat(topWarningRows) * 38 + (hasToolBanner ? 44 : 0) + 34
                    ParameterAdjustHUDView(hud: hud)
                        .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.minY + yOffset)
                }
                .allowsHitTesting(false)
                .transition(reduceMotion || accessOptions.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
                .workspaceMotion(reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions), value: s.parameterHUD?.id)
            }
        }
    }

    @ViewBuilder
    private func singleCanvas(geo: GeometryProxy, shell: WorkspaceLayout, isActive: Bool) -> some View {
        let displayed = frame
        let rect = imageRect(displayed, layout: shell)
        let pixelReady = s.oneToOne && displayed?.fullResolution == true
        let currentViewport = activeViewport
        let activeMaskConsumesDrag: Bool = {
            guard !s.showBefore, !usingHand, !s.splitComparison else { return false }
            if s.pendingBrushCreation { return true }
            guard let id = s.selectedMask,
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
        let crosshairCursorActive = !s.cropMode && !usingHand && !s.showBefore && !s.splitComparison
            && (s.maskDrawingKind != nil || s.guidedUprightActive || s.straightenLineToolActive)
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
                    placeholderMonochrome: displayed == nil && s.params.mono,
                    isActive: isActive
                )
                // 换片淡入：新照片到位时不是硬切。
                // Apple Photos 换片是极短的交叉淡入，读起来「照片滑进来了」而不是「闪了一下」。
                .opacity(canvasOpacity)
                .workspaceMotion(
                    reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions),
                    value: canvasArrivalToken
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
                                // 校准网格淡入淡出：它是「按住拖动时」才出现的辅助层，
                                // 硬切会像画面坏了一样闪一下。
                                .transition(.opacity)
                        }
                        if s.straightenLineToolActive && !s.cropMode && !s.showBefore {
                            StraightenLineOverlay(frameSize: rect.size)
                                .allowsHitTesting(!usingHand)
                                .transition(.opacity)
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
                            let splitX = rect.width * s.splitPosition
                            Image(decorative: before.image, scale: 1).resizable().frame(width: rect.width, height: rect.height)
                                .mask(alignment: .leading) { Rectangle().frame(width: splitX) }
                                .allowsHitTesting(false)
                            // 暗色投影底线 + 白色中心线，在雪景/天空等亮部仍清晰可见
                            Rectangle().fill(Color.black.opacity(0.42)).frame(width: 2.5, height: rect.height)
                                .position(x: splitX, y: rect.height / 2).allowsHitTesting(false)
                            Rectangle().fill(Color.white.opacity(0.95)).frame(width: 1, height: rect.height)
                                .position(x: splitX, y: rect.height / 2).allowsHitTesting(false)
                            // 居中可拖拽液态玻璃圆柄，支持双击归中
                            Circle()
                                .fill(Color.black.opacity(0.45))
                                .frame(width: 28, height: 28)
                                .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.2))
                                .overlay(
                                    Image(systemName: "chevron.left.and.right")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(.white)
                                )
                                .shadow(color: .black.opacity(0.35), radius: 4, y: 1)
                                .position(x: splitX, y: rect.height / 2)
                                .contentShape(Circle().inset(by: -8))
                                .onHover { inside in
                                    if inside != hoveringSplitHandle {
                                        hoveringSplitHandle = inside
                                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                                    }
                                }
                                .onDisappear {
                                    if hoveringSplitHandle {
                                        NSCursor.pop()
                                        hoveringSplitHandle = false
                                    }
                                }
                                .onTapGesture(count: 2) { s.splitPosition = 0.5 }
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { v in
                                            s.splitPosition = min(max(Double(v.location.x / max(1, rect.width)), 0.04), 0.96)
                                        }
                                )
                                .accessibilityLabel(L10n.tr("分割对比位置"))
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
                let empty = canvasEmptyState
                VStack(spacing: 12) {
                    if s.previewing || s.folderLoading { ProgressView().controlSize(.small) }
                    else { Image(systemName: s.current == nil ? "photo.on.rectangle.angled" : "exclamationmark.triangle").font(.system(size: 32, weight: .light)) }
                    if s.current != nil {
                        // L04：解码失败等有当前照片的场景保留原状态文字与重试入口。
                        Text(L10n.tr(s.previewing ? "正在准备照片…" : s.status)).font(.system(size: 13))
                    } else {
                        // N05/N06：区分未打开 / 读取中 / 空目录（目录名 + 下一步）/ 不可读（重试）/ 无匹配。
                        Text(empty.title).font(.system(size: 14, weight: .medium))
                        if !empty.detail.isEmpty {
                            Text(empty.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        }
                        canvasEmptyActions(empty)
                    }
                    if s.current == nil { Text(L10n.tr("RAW · HEIF · JPEG · PNG · TIFF · AVIF")).font(.system(size: 11)).foregroundStyle(.secondary) }
                    if s.current != nil, s.decodeFailure != nil, !s.previewing {
                        HStack(spacing: 8) {
                            Button(L10n.tr("重试")) { s.retryCurrentDecode() }
                            Button(L10n.tr("在访达中显示")) { s.revealDecodeFailureInFinder() }
                        }
                        .controlSize(.small)
                    }
                }
                .frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height)
                .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.midY)
            }
            let topAlertCount = (s.sidecarReadFailed ? 1 : 0) + (s.saveFailurePending != nil ? 1 : 0) + (s.currentSuspendedCropDraft != nil && !s.cropMode ? 1 : 0)
            let topOverlayInset: CGFloat = topAlertCount > 0 ? CGFloat(topAlertCount) * 38 + 12 : 10
            let hasToolBanner = (s.lensCompare && displayed != nil && !s.cropMode)
                || (s.guidedUprightActive && displayed != nil && !s.cropMode && !s.showBefore)
                || (s.straightenLineToolActive && displayed != nil && !s.cropMode && !s.showBefore)
                || (s.softProof.enabled && displayed != nil && !s.cropMode)
                || (displayed == nil && placeholderCG != nil)
                || (s.oneToOne && !pixelReady && displayed != nil)
                || (s.maskDrawingKind != nil && !s.cropMode && !s.showBefore && !usingHand)

            if hasToolBanner {
                VStack(spacing: 6) {
                    if s.lensCompare, displayed != nil, !s.cropMode {
                        Text(L10n.tr("镜头校正前 · 其他调整保留")).font(.caption.weight(.medium))
                            .padding(.horizontal, 10).padding(.vertical, 6).workspaceGlassCapsule()
                            .allowsHitTesting(false)
                    }
                    if s.guidedUprightActive, displayed != nil, !s.cropMode, !s.showBefore {
                        HStack(spacing: 8) {
                            Image(systemName: "skew").font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.accent)
                            Text(L10n.tr("参考线透视（\(s.params.uprightGuides.count)/4）：沿建筑竖线或横线拖动，至少 2 条自动生效"))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            if !s.params.uprightGuides.isEmpty {
                                Button {
                                    s.set(\.uprightGuides, []); s.endEdit()
                                } label: {
                                    Text(L10n.tr("清除"))
                                        .font(.system(size: 11, weight: .medium))
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .workspaceGlassChip(selected: false, capsule: true, compact: true)
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                            }
                            Button {
                                s.guidedUprightActive = false
                            } label: {
                                Text(L10n.tr("完成"))
                                    .font(.system(size: 11, weight: .semibold))
                                    .padding(.horizontal, 10).padding(.vertical, 3)
                                    .workspaceGlassChip(selected: true, capsule: true, compact: true)
                                    .foregroundStyle(WorkspaceTokens.primaryText)
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .environment(\.workspaceInsideGlassSurface, true)
                        .workspaceGlassCapsule()
                    } else if s.straightenLineToolActive, displayed != nil, !s.cropMode, !s.showBefore {
                        HStack(spacing: 8) {
                            Image(systemName: "level").font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.accent)
                            Text(L10n.tr("拉线找平：在照片沿地平线或竖直边缘拖一条线，松手自动校平"))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                            Button {
                                s.straightenLineToolActive = false
                            } label: {
                                Text(L10n.tr("取消"))
                                    .font(.system(size: 11, weight: .medium))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .workspaceGlassChip(selected: false, capsule: true, compact: true)
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())
                        }
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .environment(\.workspaceInsideGlassSurface, true)
                        .workspaceGlassCapsule()
                    } else if s.softProof.enabled, displayed != nil, !s.cropMode {
                        #if !PHOS_TESTING || PHOS_APP_TESTING
                        SoftProofBannerView()
                            .frame(maxWidth: max(240, shell.safeCanvas.width - 16))
                        #endif
                    }
                    if displayed == nil && placeholderCG != nil {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(L10n.tr("正在准备照片…")).font(.system(size: 11))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6).workspaceGlassCapsule()
                        .allowsHitTesting(false)
                    }
                    if s.oneToOne && !pixelReady && displayed != nil {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.mini)
                            Text(L10n.tr("正在准备完整像素…")).font(.system(size: 11))
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6).workspaceGlassCapsule()
                        .allowsHitTesting(false)
                    }
                    if let drawKind = s.maskDrawingKind, !s.cropMode, !s.showBefore, !usingHand {
                        Label(
                            drawKind == .linear
                                ? L10n.tr("在画面内外拖动绘制线性渐变 · Shift 锁定角度 · Esc 取消")
                                : L10n.tr("在画面内外拖动绘制径向渐变 · Shift 正圆 · Esc 取消"),
                            systemImage: drawKind.icon
                        )
                        .font(.system(size: 11))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .workspaceGlassCapsule()
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: max(240, shell.safeCanvas.width - 16))
                .padding(.top, topOverlayInset)
                .frame(width: shell.safeCanvas.width, alignment: .top)
                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
            }
            if s.cropMode, displayed != nil, !pixelReady {
                CropOverlay(frame: rect)
                if s.straightenLineToolActive {
                    StraightenLineOverlay(frameSize: rect.size)
                        .offset(x: rect.minX, y: rect.minY)
                }
                CropBar(maxWidth: max(260, shell.safeCanvas.width - 16))
                    .frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height)
                    .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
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
                isActive: isActive,
                canPanByScroll: canPanByScroll,
                panCursorActive: panCursorActive,
                panCursorDragging: isDraggingPan,
                crosshairCursorActive: crosshairCursorActive,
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
                let topHasBanner = s.softProof.enabled || s.lensCompare || s.guidedUprightActive || s.straightenLineToolActive || s.sidecarReadFailed || s.saveFailurePending != nil
                VStack(spacing:0) {
                    HStack {
                        Text(L10n.tr("同几何 · 调整前")).padding(.horizontal, 10).padding(.vertical, 4).workspaceGlassCapsule()
                        Spacer()
                        Text(L10n.tr("调整后")).padding(.horizontal, 10).padding(.vertical, 4).workspaceGlassCapsule()
                    }.font(.system(size:11,weight:.medium)).padding(.horizontal, 10).padding(.top, topHasBanner ? 54 : 10)
                    Spacer()
                    Slider(value:$s.splitPosition,in:0.04...0.96)
                        .accessibilityLabel(L10n.tr("分割对比位置"))
                        .frame(width:180)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .environment(\.workspaceInsideGlassSurface, true)
                        .workspaceGlassCapsule()
                        .padding(.bottom, 8)
                }.frame(width:shell.safeCanvas.width,height:shell.safeCanvas.height).offset(x:shell.safeCanvas.minX,y:shell.safeCanvas.minY)
            } else if s.showEyeLoupe, !s.cropMode, let frame = displayed, let curID = s.current?.id {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        AutoEyeLoupeCard(photoID: curID, cgImage: frame.image)
                            .padding(14)
                    }
                }
                .frame(width: shell.safeCanvas.width, height: shell.safeCanvas.height)
                .offset(x: shell.safeCanvas.minX, y: shell.safeCanvas.minY)
            }
        }
        // N06：空画布 / 任意画布拖入入口——JPG 单图定位到同级列表，文件夹直接打开，错误类型给原因。
        .onDrop(of: [UTType.fileURL], isTargeted: $isDropTargeted) { providers in
            handleCanvasDropProviders(providers)
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(WorkspaceTokens.accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                        .frame(width: max(40, shell.safeCanvas.width - 16), height: max(40, shell.safeCanvas.height - 16))
                        .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.midY)
                        .allowsHitTesting(false)
                    Text(L10n.tr("松开以打开：JPG / 支持的图片，或文件夹"))
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .workspaceGlassCapsule()
                        .position(x: shell.safeCanvas.midX, y: shell.safeCanvas.midY)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: - N05/N06 画布空状态与拖入

    private var canvasEmptyState: EditCanvasEmptyState {
        let folder = s.folder
        var subfolders: [String] = []
        if let folder, s.items.isEmpty, s.folderFailure == nil, !s.folderLoading {
            subfolders = EditCanvasEmptyState.subfolders(of: folder)
        }
        return EditCanvasEmptyState.resolve(folder: folder, folderLoading: s.folderLoading,
                                            folderFailure: s.folderFailure, itemCount: s.items.count,
                                            visibleCount: s.visiblePhotoIndices.count, subfolders: subfolders)
    }

    @ViewBuilder
    private func canvasEmptyActions(_ state: EditCanvasEmptyState) -> some View {
        switch state.kind {
        case .loading:
            EmptyView()
        case .unopened:
            HStack(spacing: 10) {
                Button(L10n.tr("打开文件夹…")) { presentCanvasFolderPanel() }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                Button(L10n.tr("载入内置练习样张")) { s.loadDemoPhotos(startTutorial: false) }
                    .buttonStyle(WorkspaceButtonStyle())
            }
            .controlSize(.small)
        case .emptyFolder:
            VStack(spacing: 8) {
                if !state.subfolders.isEmpty {
                    HStack(spacing: 6) {
                        Text(L10n.tr("子文件夹：")).font(.system(size: 11)).foregroundStyle(.secondary)
                        ForEach(state.subfolders.prefix(6), id: \.self) { name in
                            Button(name) {
                                if let f = s.folder {
                                    s.openFolder(f.appendingPathComponent(name, isDirectory: true))
                                }
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                            .controlSize(.small)
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button(L10n.tr("包含子文件夹重新读取")) { s.includeSubfolders = true }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    Button(L10n.tr("换一个文件夹…")) { presentCanvasFolderPanel() }
                        .buttonStyle(WorkspaceButtonStyle())
                }
                .controlSize(.small)
            }
        case .unreadable:
            HStack(spacing: 10) {
                Button(L10n.tr("重试")) { if let f = s.folder { s.openFolder(f) } }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                Button(L10n.tr("换一个文件夹…")) { presentCanvasFolderPanel() }
                    .buttonStyle(WorkspaceButtonStyle())
            }
            .controlSize(.small)
        case .noMatch:
            Button(L10n.tr("清除筛选与搜索")) { s.clearAllPhotoFilters() }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.small)
        case .noSelection:
            EmptyView()
        }
    }

    private func presentCanvasFolderPanel() {
        let panel = WorkspaceWindowModel.makeFolderPanel(directory: s.folder)
        if panel.runModal() == .OK, let url = panel.url { s.openFolder(url) }
    }

    private func handleCanvasDropProviders(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        Task { @MainActor in
            var urls: [URL] = []
            for provider in providers {
                if let url = await Self.loadDroppedFileURL(from: provider) { urls.append(url) }
            }
            guard !urls.isEmpty else {
                s.status = L10n.tr("拖入的内容无法读取为文件或文件夹")
                return
            }
            _ = s.handleCanvasDrop(urls)
        }
        return true
    }

    private static func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let string = item as? String, let url = URL(string: string) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    @ViewBuilder
    func selectionOverlay(width: CGFloat, height: CGFloat) -> some View {
        let expectedMaskID = s.showPortraitMaskOverlay ? PortraitMaskID.preview : (s.maskDraft?.id ?? s.selectedMask)
        if (s.showMaskOverlay || s.showPortraitMaskOverlay), !s.showBefore, !s.cropMode,
           s.previewFrame?.maskID == expectedMaskID, let mask = s.previewFrame?.mask {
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
                    } else if s.maskDrawingKind != nil {
                        // 允许线性/径向渐变的起手落点位于画面外安全区（黑边区域）
                        dragOwner = .gradient
                    } else if !frame.contains(v.startLocation) {
                        dragOwner = .pan
                    } else if s.retouchActive {
                        dragOwner = .retouch
                    } else if s.pendingBrushCreation {
                        dragOwner = .mask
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
                if dragOwner == .mask {
                    if s.pendingBrushCreation, let created = s.materializePendingBrushMask() {
                        paint(v.location, frame: frame, mask: created, refining: false, erasing: false)
                        return
                    }
                    guard let id = s.selectedMask,
                          let m = s.params.masks.first(where: { $0.id == id }),
                          Self.maskConsumesCanvasDrag(mask: m, componentID: s.selectedMaskComponentID, tool: s.maskTool)
                    else { return }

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
            guard hypot(localEnd.x - localStart.x, localEnd.y - localStart.y) >= 4 else { return }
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
            .stroke(Color.black.opacity(0.45), style: StrokeStyle(lineWidth: 2.2, dash: [5, 4]))
            .allowsHitTesting(false)
            Path { path in
                path.move(to: CGPoint(x: p0.x - nx * reach, y: p0.y - ny * reach))
                path.addLine(to: CGPoint(x: p0.x + nx * reach, y: p0.y + ny * reach))
                path.move(to: CGPoint(x: c.x - nx * reach, y: c.y - ny * reach))
                path.addLine(to: CGPoint(x: c.x + nx * reach, y: c.y + ny * reach))
                path.move(to: CGPoint(x: p1.x - nx * reach, y: p1.y - ny * reach))
                path.addLine(to: CGPoint(x: p1.x + nx * reach, y: p1.y + ny * reach))
            }
            .stroke(Color.white.opacity(0.90), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            .allowsHitTesting(false)
            Handle(position: p0, color: WorkspaceTokens.goldFill, onMove: { start, end in
                edit(.linearStart, from: start, to: end)
            }, onEnd: { endDrag() })
            Handle(position: p1, color: WorkspaceTokens.goldFill, onMove: { start, end in
                edit(.linearEnd, from: start, to: end)
            }, onEnd: { endDrag() })
            Handle(position: c, color: .white, size: 12, onMove: { start, end in
                edit(.move, from: start, to: end)
            }, onEnd: { endDrag() })
            Handle(position: CGPoint(x: c.x + nx * 26, y: c.y + ny * 26), color: WorkspaceTokens.goldFill, size: 11,
                   onMove: { start, end in edit(.rotate, from: start, to: end) },
                   onEnd: { endDrag() })
        }
    }

    private var radialGuides: some View {
            let c = center
        let rx = radii.width, ry = radii.height
        return ZStack {
            Ellipse()
                .stroke(Color.black.opacity(0.42), lineWidth: 2.6)
                .frame(width: rx * 2, height: ry * 2)
                .rotationEffect(.degrees(-angle))
                .position(c)
                .allowsHitTesting(false)
            Ellipse()
                .stroke(WorkspaceTokens.goldFill.opacity(0.95), lineWidth: 1.4)
                .frame(width: rx * 2, height: ry * 2)
                .rotationEffect(.degrees(-angle))
                .position(c)
                .allowsHitTesting(false)
            Ellipse()
                .stroke(Color.white.opacity(0.60), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(width: rx * 2 * CGFloat(MaskGeometry.innerRatio(mask)),
                       height: ry * 2 * CGFloat(MaskGeometry.innerRatio(mask)))
                .rotationEffect(.degrees(-angle))
                .position(c)
                .allowsHitTesting(false)
            Handle(position: c, color: WorkspaceTokens.goldFill, size: 13, onMove: { start, end in
                edit(.move, from: start, to: end)
            }, onEnd: { endDrag() })
            // angle 是 Double、rx/ry 是 CGFloat，混算会让 cos/sin 同时匹配
            // CoreGraphics 的 CGFloat 版和 _math 的 Double 版，这里统一按 Double 算再转回。
            let a = angle * Double.pi / 180
            let rxD = Double(rx), ryD = Double(ry)
            let xHandle = CGPoint(x: c.x + CGFloat(rxD * cos(a)), y: c.y - CGFloat(rxD * sin(a)))
            let yHandle = CGPoint(x: c.x + CGFloat(ryD * sin(a)), y: c.y + CGFloat(ryD * cos(a)))
            Handle(position: xHandle, color: .white, size: 11,
                   onMove: { start, end in edit(.radialX, from: start, to: end) }, onEnd: { endDrag() })
            Handle(position: yHandle, color: .white, size: 11,
                   onMove: { start, end in edit(.radialY, from: start, to: end) }, onEnd: { endDrag() })
            Handle(position: CGPoint(x: c.x + CGFloat((rxD + 24) * cos(a)),
                                     y: c.y - CGFloat((rxD + 24) * sin(a))), color: WorkspaceTokens.goldFill, size: 11,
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
    var color: Color = WorkspaceTokens.goldFill
    var size: CGFloat = 12
    var onMove: (CGPoint, CGPoint) -> Void
    var onEnd: () -> Void = {}
    @State private var hover = false
    var body: some View {
        ZStack {
            Color.clear.frame(width: 24, height: 24)
            Circle()
                .fill(color)
                .frame(width: hover ? size + 2 : size, height: hover ? size + 2 : size)
                .overlay(Circle().stroke(Color.black.opacity(0.45), lineWidth: 2))
                .overlay(Circle().stroke(.white, lineWidth: 1.2))
                .shadow(color: .black.opacity(0.32), radius: 2, y: 1)
        }
        .contentShape(Circle())
        .position(position)
        .onHover { hover = $0 }
        .gesture(DragGesture().onChanged { v in
            onMove(v.startLocation, v.location)
        }.onEnded { _ in onEnd() })
    }
}

// MARK: - 直方图
struct HistogramBar: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var accessOptions
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            HistogramView(bins: s.hist)
                .frame(width: 260, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(s.showBefore ? Color.orange : Color.accentColor)
                        .frame(width: 6, height: 6)
                        // 原图/调整后指示点：换色时渐变，不要硬切。
                        .workspaceMotion(
                            reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions),
                            value: s.showBefore
                        )
                    Text(L10n.tr(s.showBefore ? "原图" : "调整后"))
                        .font(.system(size: 11, weight: .semibold))
                        .workspaceMotion(
                            reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions),
                            value: s.showBefore
                        )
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
    var showClippingIndicators = false
    var clippingWarningActive = false
    var onToggleClipping: (() -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    private var shadowClipColor: Color? {
        guard bins.r.count > 0, bins.g.count > 0, bins.b.count > 0 else { return nil }
        let total = max(1, bins.l.reduce(0, +))
        let thresh = max(12, total / 2500)
        let r = bins.r[0] > thresh, g = bins.g[0] > thresh, b = bins.b[0] > thresh
        if r && g && b { return colorScheme == .dark ? .white : WorkspaceTokens.primaryText }
        if r { return WorkspaceTokens.channelRed }
        if g { return WorkspaceTokens.channelGreen }
        if b { return WorkspaceTokens.channelBlue }
        return nil
    }

    private var highlightClipColor: Color? {
        guard let rn = bins.r.last, let gn = bins.g.last, let bn = bins.b.last, !bins.l.isEmpty else { return nil }
        let total = max(1, bins.l.reduce(0, +))
        let thresh = max(12, total / 2500)
        let r = rn > thresh, g = gn > thresh, b = bn > thresh
        if r && g && b { return colorScheme == .dark ? .white : WorkspaceTokens.primaryText }
        if r { return WorkspaceTokens.channelRed }
        if g { return WorkspaceTokens.channelGreen }
        if b { return WorkspaceTokens.channelBlue }
        return nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            Canvas { ctx, size in
                guard bins.l.count > 4 else { return }
                // 忽略 0/255 极端单列尖峰，避免高光死白/暗部死黑将中间调压扁成一条细线。
                let lo = 2, hi = bins.l.count - 3
                var maxV = 1
                for i in lo...hi {
                    maxV = max(maxV, bins.r[i], bins.g[i], bins.b[i], bins.l[i])
                }
                let denom = Double(maxV)

                // 五段影调参考线
                var grid = Path()
                for q in 1..<5 {
                    let x = size.width * CGFloat(q) / 5.0
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                ctx.stroke(grid, with: .color(WorkspaceTokens.hairline), lineWidth: 0.5)

                func path(_ v: [Int]) -> Path {
                    var p = Path()
                    let n = v.count
                    for i in 0..<n {
                        let x = Double(i) / Double(max(1, n - 1)) * size.width
                        let norm = min(1.0, Double(v[i]) / denom)
                        let y = size.height - norm * (size.height - 2)
                        if i == 0 { p.move(to: CGPoint(x: x, y: size.height)) }
                        p.addLine(to: CGPoint(x: x, y: y))
                    }
                    p.addLine(to: CGPoint(x: size.width, y: size.height))
                    p.closeSubpath()
                    return p
                }

                let dark = colorScheme == .dark
                ctx.fill(path(bins.l), with: .color(WorkspaceTokens.secondaryText.opacity(dark ? 0.22 : 0.16)))
                if dark {
                    ctx.blendMode = .plusLighter
                    ctx.fill(path(bins.r), with: .color(WorkspaceTokens.channelRed.opacity(0.42)))
                    ctx.fill(path(bins.g), with: .color(WorkspaceTokens.channelGreen.opacity(0.42)))
                    ctx.fill(path(bins.b), with: .color(WorkspaceTokens.channelBlue.opacity(0.42)))
                } else {
                    ctx.fill(path(bins.r), with: .color(WorkspaceTokens.channelRed.opacity(0.36)))
                    ctx.fill(path(bins.g), with: .color(WorkspaceTokens.channelGreen.opacity(0.36)))
                    ctx.fill(path(bins.b), with: .color(WorkspaceTokens.channelBlue.opacity(0.36)))
                }
            }
            .background(colorScheme == .dark ? Color.black.opacity(0.28) : WorkspaceTokens.chartColor)
            .clipShape(RoundedRectangle(cornerRadius: WorkspaceTokens.controlRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: WorkspaceTokens.controlRadius, style: .continuous)
                .stroke(WorkspaceTokens.hairline, lineWidth: 0.5))

            if showClippingIndicators {
                HStack {
                    clippingButton(isShadow: true, color: shadowClipColor)
                    Spacer()
                    clippingButton(isShadow: false, color: highlightClipColor)
                }
                .padding(4)
            }
        }
    }

    private func clippingButton(isShadow: Bool, color: Color?) -> some View {
        let active = clippingWarningActive
        return Button {
            onToggleClipping?()
        } label: {
            Image(systemName: isShadow ? "triangle.fill" : "triangle.fill")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(color ?? WorkspaceTokens.secondaryText.opacity(0.40))
                .frame(width: 15, height: 15)
                .background(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(active ? WorkspaceTokens.accent.opacity(0.26) : Color.primary.opacity(color != nil ? 0.14 : 0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .stroke(active ? WorkspaceTokens.accent : WorkspaceTokens.hairline, lineWidth: active ? 1 : 0.4)
                )
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .help(L10n.tr(isShadow ? "暗部溢出警示 (J)" : "高光溢出警示 (J)"))
        .accessibilityLabel(L10n.tr(isShadow ? "暗部溢出警示 (J)" : "高光溢出警示 (J)"))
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
                            .foregroundStyle(WorkspaceTokens.primaryText)
                            .workspaceGlassChip(selected: isCur, capsule: false, compact: true, cornerRadius: 6)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                }
            }

            Divider()

            HStack(spacing: 6) {
                Text(L10n.tr("宽"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("21", text: $widthText)
                    .textFieldStyle(WorkspaceTextFieldStyle())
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
                    .textFieldStyle(WorkspaceTextFieldStyle())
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
                        .workspaceGlassChip(selected: false, capsule: false, compact: true, cornerRadius: 6)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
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
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .workspaceGlassChip(selected: true, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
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
    var maxWidth: CGFloat? = nil
    @State private var showCustomAspectPopover = false

    var body: some View {
        VStack(spacing: 0) {
            // 顶部：画幅比例预设（窄窗横向滚动）+ 旋转翻转 + 重置 / 取消 / 完成
            HStack(spacing: 3) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        Text(L10n.tr("画幅"))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .lineLimit(1)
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
                                        .workspacePopoverSurface()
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
                            .fill(WorkspaceTokens.hairline)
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
                    }
                }
                .fixedSize(horizontal: false, vertical: true)

                Rectangle()
                    .fill(WorkspaceTokens.hairline)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                BarButton(title: "重置", help: "恢复未裁剪与 0° 水平") {
                    s.resetCropAndGeometry()
                }
                .fixedSize()
                Button { s.cancelCrop() } label: {
                    Text(L10n.tr("取消"))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .workspaceGlassChip(selected: false, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .fixedSize()
                Button {
                    s.finishCrop()
                } label: {
                    Text(L10n.tr("完成"))
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .workspaceGlassChip(selected: true, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .fixedSize()
                .keyboardShortcut(.return)
                .padding(.trailing, 2)
            }
            .padding(.horizontal, 6).padding(.vertical, 5)
            .frame(maxWidth: maxWidth)
            .environment(\.workspaceInsideGlassSurface, true)
            .workspaceGlassCapsule()
            .shadow(color: .black.opacity(0.28), radius: 12, x: 0, y: 4)
            .padding(.top, 8)

            Spacer()

            // 底部：精密滑动水平刻度尺 + 防黑角锁定开关 + 裁切像素读数（弹性适配窄窗双侧栏）
            HStack(spacing: 12) {
                LevelRulerControl(compact: true)
                    .frame(minWidth: 220, idealWidth: 360, maxWidth: 390)

                Rectangle()
                    .fill(WorkspaceTokens.hairline)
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
                            .foregroundStyle(WorkspaceTokens.primaryText)
                    }
                    .toggleStyle(.checkbox)
                    .help(L10n.tr("旋转或移动裁切框时自动限制在有效画面内，防止黑角"))

                    let px = s.currentCroppedPixelSize()
                    Text("\(Int(px.width)) × \(Int(px.height)) px")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .frame(maxWidth: maxWidth)
            .environment(\.workspaceInsideGlassSurface, true)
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
                .lineLimit(1)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .foregroundStyle(active || hover ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                .workspaceGlassChip(selected: active, capsule: true, compact: true)
                .contentShape(Capsule())
        }
        .buttonStyle(WorkspacePlainButtonStyle())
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
                .foregroundStyle(active || hover ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                .workspaceGlassChip(selected: active, capsule: true, compact: true)
                .contentShape(Capsule())
        }
        .buttonStyle(WorkspacePlainButtonStyle())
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
    @State private var cropCursorRole: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var accessOptions

    private func updateCropCursor(_ role: String?) {
        guard role != cropCursorRole else { return }
        if cropCursorRole != nil { NSCursor.pop() }
        cropCursorRole = role
        guard let role else { return }
        switch role {
        case "l", "r": NSCursor.resizeLeftRight.push()
        case "t", "b": NSCursor.resizeUpDown.push()
        case "move": NSCursor.openHand.push()
        default: NSCursor.crosshair.push()
        }
    }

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
            } else if activeHandle != nil && activeHandle != "move" {
                let px = s.currentCroppedPixelSize()
                Text("\(Int(px.width)) × \(Int(px.height)) px")
                    .workspaceNumericFont(size: 11.5, weight: .semibold, monospaced: true)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 9).padding(.vertical, 3.5)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.72)))
                    .overlay(Capsule(style: .continuous).stroke(Color.white.opacity(0.20), lineWidth: 0.6))
                    .position(x: r.midX, y: r.midY)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: frame.width, height: frame.height)
        .overlay {
            Color.clear
                .frame(width: frame.width + 64, height: frame.height + 64)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let pt):
                        let local = CGPoint(x: pt.x - 32, y: pt.y - 32)
                        updateCropCursor(CropHitTesting.role(at: local, in: r) ?? "rotate")
                    case .ended:
                        updateCropCursor(nil)
                    }
                }
                .onDisappear { updateCropCursor(nil) }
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
                                // 网格淡入（而不是硬切出现）。
                                withAnimation(reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions)) {
                                    s.straightenGridActive = true
                                }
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
                            // 网格淡出，与淡入对称。
                            withAnimation(reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions)) {
                                s.straightenGridActive = false
                            }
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
                .buttonStyle(WorkspacePlainButtonStyle())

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
                .buttonStyle(WorkspacePlainButtonStyle())
            }
            Button {
                s.showClippingWarning.toggle()
            } label: {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 10.5))
                    .foregroundStyle(s.showClippingWarning ? .orange : .secondary)
            }
            .buttonStyle(WorkspacePlainButtonStyle())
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
            .buttonStyle(WorkspacePlainButtonStyle())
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

// MARK: - 多重曝光合成（G01–G04）
/// 合成输入模型：目录原图与外部文件共用同一有序列表。
/// - 默认输入只取当前筛选内可见的原片（G01）；
/// - 「全不选」清空两种来源（G02）；
/// - 任一帧（含外部文件）可上移/下移/设为 #1（G04）。
struct MergeInputModel: Equatable {
    enum Entry: Equatable, Identifiable {
        case library(UUID)
        case external(URL)

        var id: String {
            switch self {
            case .library(let id): return "lib-\(id.uuidString)"
            case .external(let url): return "ext-\(AppState.canonicalPathKey(url))"
            }
        }
        var externalURL: URL? {
            if case .external(let url) = self { return url }
            return nil
        }
    }

    private(set) var entries: [Entry] = []

    init(entries: [Entry] = []) { self.entries = entries }

    /// 按统一顺序解析出的有效 URL（同源去重，保留先出现者）。
    func urls(library: [PhotoItem]) -> [URL] {
        let byID = Dictionary(uniqueKeysWithValues: library.map { ($0.id, $0.url) })
        var seen = Set<String>()
        var result: [URL] = []
        for entry in entries {
            let resolved: URL?
            switch entry {
            case .library(let id): resolved = byID[id]
            case .external(let ext): resolved = ext
            }
            guard let resolved, seen.insert(AppState.canonicalPathKey(resolved)).inserted else { continue }
            result.append(resolved)
        }
        return result
    }

    func index(ofLibrary id: UUID) -> Int? { entries.firstIndex(of: .library(id)) }

    mutating func toggleLibrary(_ id: UUID) {
        if let index = entries.firstIndex(of: .library(id)) {
            entries.remove(at: index)
        } else {
            entries.append(.library(id))
        }
    }

    mutating func addExternal(_ url: URL) {
        let key = AppState.canonicalPathKey(url)
        let exists = entries.contains {
            if case .external(let existing) = $0 { return AppState.canonicalPathKey(existing) == key }
            return false
        }
        guard !exists else { return }
        entries.append(.external(url))
    }

    mutating func remove(at index: Int) {
        guard entries.indices.contains(index) else { return }
        entries.remove(at: index)
    }

    mutating func removeAll(where predicate: (Entry) -> Bool) {
        entries.removeAll(where: predicate)
    }

    mutating func move(from index: Int, by delta: Int) {
        let target = index + delta
        guard entries.indices.contains(index), entries.indices.contains(target), index != target else { return }
        entries.swapAt(index, target)
    }

    /// 「设为基准」：把任一帧（含外部文件）移到 #1。
    mutating func setBaseline(at index: Int) {
        guard entries.indices.contains(index), index != 0 else { return }
        let entry = entries.remove(at: index)
        entries.insert(entry, at: 0)
    }

    mutating func clear() { entries.removeAll() }

    /// 「全选」/「带入整个目录」：把尚未在输入中的目录原片按目录顺序追加到现有顺序之后；
    /// 保留已有外部帧、已有手工排序与基准帧（#1）。重复带入不重排、不重复（第三轮 G01 后续）。
    mutating func selectAllLibrary(_ library: [PhotoItem]) {
        let present = Set(entries.compactMap { entry -> UUID? in
            if case .library(let id) = entry { return id }
            return nil
        })
        for item in library where !present.contains(item.id) {
            entries.append(.library(item.id))
        }
    }

    /// 第三轮 G01 后续：当前筛选外、仍未进入合成输入的目录原片。
    /// 只按「目录原片 ID」判定已在输入中——外部帧（哪怕 URL 相同）与虚拟副本都不能冲抵目录原片。
    static func remainingHiddenLibraryItems(library: [PhotoItem], visibleIDs: Set<UUID>, input: MergeInputModel) -> [PhotoItem] {
        library.filter { !visibleIDs.contains($0.id) && input.index(ofLibrary: $0.id) == nil }
    }

    /// 第三轮 G01 后续：范围提示文案的同一公式（MergeSheet.scopeNote 调用）。剩余未带入为 0 时不再写「未带入」。
    static func scopeNote(hasActiveFilter: Bool, visibleCount: Int, remainingHiddenCount: Int, excludedCopyCount: Int) -> String {
        var parts: [String] = []
        if hasActiveFilter {
            parts.append(String(format: L10n.tr("当前筛选内原片 %d 张"), visibleCount))
            if remainingHiddenCount > 0 {
                parts.append(String(format: L10n.tr("筛选外还有 %d 张未带入"), remainingHiddenCount))
            }
        }
        if excludedCopyCount > 0 {
            parts.append(String(format: L10n.tr("已排除 %d 张虚拟副本"), excludedCopyCount))
        }
        return parts.joined(separator: " · ")
    }

    /// 第三轮 G01 后续：「带入整个目录（含筛选外 N 张）」按钮：仅当仍有筛选外未带入的目录原片时显示（nil=不显示）。
    static func bringAllButtonTitle(remainingHiddenCount: Int) -> String? {
        guard remainingHiddenCount > 0 else { return nil }
        return String(format: L10n.tr("带入整个目录（含筛选外 %d 张）"), remainingHiddenCount)
    }

    /// 「仅已精选」：只保留已精选的目录原片；外部帧不是“已精选”，一并移出（G02）。
    mutating func selectPickedLibrary(_ library: [PhotoItem]) {
        entries = library.filter(\.picked).map { .library($0.id) }
    }

    /// 进入合成页的默认输入（G01）：只取当前筛选可见的原片。
    /// 有可见勾选取勾选；否则取可见的已精选原片；虚拟副本永远不作为合成输入。
    @MainActor
    static func defaultInput(state s: AppState, library: [PhotoItem]) -> MergeInputModel {
        let visibleIDs = s.visiblePhotoIDSet
        let visibleLibrary = library.filter { visibleIDs.contains($0.id) }
        let selected = visibleLibrary.filter { s.selectedPhotos.contains($0.id) }
        let base = selected.isEmpty ? visibleLibrary.filter(\.picked) : selected
        var seen = Set<String>()
        let entries = base.compactMap { item -> Entry? in
            guard seen.insert(AppState.canonicalPathKey(item.url)).inserted else { return nil }
            return .library(item.id)
        }
        return MergeInputModel(entries: entries)
    }

    /// 合成能否开始（G03）：至少 2 张有效输入、未超出模式帧数上限，且没有其他后台任务正在运行。
    static func canStart(urlCount: Int, mode: MergeMode = .fusion, jobRunning: Bool) -> Bool {
        urlCount >= 2 && !MergeLimits.exceedsLimit(count: urlCount, mode: mode) && !jobRunning
    }
}

struct MergeSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss

    /// 合成输入：目录原图 + 外部文件共用统一顺序（G01–G04）。
    @State private var input = MergeInputModel()
    @State private var externalThumbs: [URL: CGImage] = [:]
    @State private var cachedPredictedOutputURL: URL?
    @State private var mergeSheetInitialized = false
    @State private var mergeMode:MergeMode = .fusion
    @State private var alignEnabled = true
    @State private var alignMethod:AlignMethod = .translation
    @State private var panoramaProjection: PanoramaProjection = .cylindrical
    @State private var panoramaAutoCrop = true

    private var mergeableItems: [PhotoItem] {
        var seen = Set<String>()
        return s.items.filter { item in
            guard !item.isVirtualCopy else { return false }
            return seen.insert(AppState.canonicalPathKey(item.url)).inserted
        }
    }

    private var visibleMergeableItems: [PhotoItem] {
        let ids = s.visiblePhotoIDSet
        return mergeableItems.filter { ids.contains($0.id) }
    }

    /// 第三轮 G01 后续：筛选外「可合成原片」中尚未带入的剩余数
    /// = 筛选外可合成原片 ID 集合 − 已在输入中的对应原片。外部帧与虚拟副本不冲抵目录原片。
    /// 全带入后为 0：不再显示「未带入」提示和「带入整个目录」按钮；移除一张后回到 1，清空后回到 6。
    private var hiddenMergeableCount: Int {
        MergeInputModel.remainingHiddenLibraryItems(library: mergeableItems, visibleIDs: s.visiblePhotoIDSet, input: input).count
    }

    /// 当前筛选内被排除、不能作为合成输入的虚拟副本数（G01：排除副本要说明原因）。
    private var excludedCopyCount: Int { s.visiblePhotos.filter(\.isVirtualCopy).count }

    /// 最终合成顺序：统一列表里的真实顺序（#1 为基准帧，目录内外一致）。
    var list: [URL] { input.urls(library: mergeableItems) }

    private func refreshPredictedOutputURL() {
        let urls = list
        guard let first = urls.first else {
            cachedPredictedOutputURL = nil
            return
        }
        cachedPredictedOutputURL = Engine.resolveUniqueMergeOutputURL(firstInputURL: first, mode: mergeMode, inputURLs: urls)
    }

    /// 当前面板范围提示：只带入当前筛选内的原片；「筛选外还有 N 张未带入」的 N 是
    /// 筛选外可合成原片 − 已在输入中的对应原片（G01 后续，全带入后为 0，不再显示）。
    private var scopeNote: String {
        MergeInputModel.scopeNote(hasActiveFilter: s.hasActivePhotoFilter,
                                  visibleCount: visibleMergeableItems.count,
                                  remainingHiddenCount: hiddenMergeableCount,
                                  excludedCopyCount: excludedCopyCount)
    }

    /// 其他后台任务正在运行：合成不能开始，明确说明并给出取消入口（G03）。
    private var blockedByOtherJob: Bool { s.jobRunning && !s.mergeRunning }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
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
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(L10n.tr("合成方式"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Picker(L10n.tr("合成方式"), selection: $mergeMode) {
                        ForEach(MergeMode.allCases, id: \.self) { m in Text(L10n.tr(m.label)).tag(m) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .disabled(s.mergeRunning)
                }
                Text(L10n.tr(mergeMode.hint))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if mergeMode == .panorama {
                VStack(alignment: .leading, spacing: 5) {
                    WorkspaceGlassSegmentedControl(selection: $panoramaProjection, options: PanoramaProjection.allCases) { p in
                        Text(L10n.tr(p.label))
                    }
                    .controlSize(.small)
                    .disabled(s.mergeRunning)
                    .accessibilityLabel(L10n.tr("投影方式"))
                    Text(L10n.tr(panoramaProjection.hint))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Toggle(L10n.tr("自动裁切边缘黑边（最大有效内接矩形）"), isOn: $panoramaAutoCrop)
                        .font(.system(size: 10.5))
                        .disabled(s.mergeRunning)
                }
            } else {
                // 对齐选项
                VStack(alignment: .leading, spacing: 5) {
                    Toggle(L10n.tr("先对齐帧（重叠区 NCC < 0.7 的帧自动剔除）"), isOn: Binding(
                        get: { alignEnabled || mergeMode == .denoise },
                        set: { alignEnabled = $0 }))
                        .font(.system(size: 10.5))
                        .disabled(mergeMode == .denoise || s.mergeRunning)
                    if alignEnabled || mergeMode == .denoise {
                        WorkspaceGlassSegmentedControl(selection: $alignMethod, options: AlignMethod.allCases) { m in
                            Text(L10n.tr(m.label))
                        }
                        .controlSize(.small)
                        .disabled(s.mergeRunning)
                        .accessibilityLabel(L10n.tr("对齐方式"))
                        Text(L10n.tr("平移：只补偿手持位移，快。透视：额外抗旋转/透视错位，帧歪得厉害时用"))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            // 当前筛选范围说明（G01：默认输入不越出当前筛选；排除副本说明原因；整目录需显式带入）
            if s.hasActivePhotoFilter || excludedCopyCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(scopeNote)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let bringAllTitle = MergeInputModel.bringAllButtonTitle(remainingHiddenCount: hiddenMergeableCount) {
                        Button(bringAllTitle) {
                            input.selectAllLibrary(mergeableItems)
                        }
                        .controlSize(.mini)
                        .help(L10n.tr("显式把当前筛选外的目录原片也加入合成输入"))
                    }
                }
            }

            // 照片多选列表（仅原图，排除虚拟副本）；目录内与外部帧统一顺序，可设为基准（G04）
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(L10n.tr("点击勾选要合成的原图（#1 为基准帧，可上下移动或设为基准）"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button(L10n.tr("全选")) { input.selectAllLibrary(mergeableItems) }
                    Button(L10n.tr("全不选")) { input.clear() }
                    Button(L10n.tr("仅已精选")) { input.selectPickedLibrary(mergeableItems) }
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .disabled(s.mergeRunning)

                ScrollView {
                    VStack(spacing: 2) {
                        if mergeableItems.isEmpty && input.entries.isEmpty {
                            Text(L10n.tr("还没有可合成的原图：点下面「添加文件…」直接选，或先 ⌘O 打开文件夹"))
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .padding(10)
                        }
                        // 已选帧：目录原图与外部文件统一排序；#1 可为任一来源。
                        ForEach(Array(input.entries.enumerated()), id: \.element.id) { index, entry in
                            switch entry {
                            case .library(let id):
                                if let item = mergeableItems.first(where: { $0.id == id }) {
                                    MergeRow(
                                        title: item.url.lastPathComponent,
                                        thumb: item.thumb,
                                        checked: true,
                                        orderIndex: index,
                                        canMoveUp: index > 0,
                                        canMoveDown: index + 1 < input.entries.count,
                                        onMoveUp: { input.move(from: index, by: -1) },
                                        onMoveDown: { input.move(from: index, by: 1) },
                                        onSetBaseline: index > 0 ? { input.setBaseline(at: index) } : nil
                                    ) {
                                        input.remove(at: index)
                                    }
                                }
                            case .external(let url):
                                MergeRow(
                                    title: url.lastPathComponent,
                                    thumb: externalThumbs[url],
                                    checked: true,
                                    removable: true,
                                    sourceTag: "外部",
                                    orderIndex: index,
                                    canMoveUp: index > 0,
                                    canMoveDown: index + 1 < input.entries.count,
                                    onMoveUp: { input.move(from: index, by: -1) },
                                    onMoveDown: { input.move(from: index, by: 1) },
                                    onSetBaseline: index > 0 ? { input.setBaseline(at: index) } : nil
                                ) {
                                    input.remove(at: index)
                                }
                            }
                        }
                        // 未勾选的目录原图：按目录顺序列在后面。
                        ForEach(mergeableItems.filter { input.index(ofLibrary: $0.id) == nil }) { item in
                            MergeRow(
                                title: item.url.lastPathComponent,
                                thumb: item.thumb,
                                checked: false,
                                removable: false
                            ) {
                                input.toggleLibrary(item.id)
                            }
                        }
                    }
                    .padding(6)
                }
                .frame(height: 196)
                .background(Color.primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(WorkspaceTokens.hairline, lineWidth: 0.5))
                .disabled(s.mergeRunning)
                .opacity(s.mergeRunning ? 0.6 : 1.0)

                HStack(spacing: 8) {
                    Button {
                        choose()
                    } label: {
                        Label(L10n.tr("添加文件夹外的文件…"), systemImage: "doc.badge.plus")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .disabled(s.mergeRunning)
                    Spacer()
                    if MergeLimits.exceedsLimit(count: list.count, mode: mergeMode) {
                        Text(L10n.tr(MergeLimits.limitNotice(for: mergeMode) ?? "帧数超出上限"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.orange)
                    } else {
                        Text(L10n.tr("已选 \(list.count) 张") + (list.count < 2 ? L10n.tr("（至少选 2 张）") : ""))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(list.count >= 2 ? Color.green : .secondary)
                    }
                }
            }

            if let report = s.lastMergeReport, !s.mergeRunning {
                mergeReportView(report)
            }

            if s.mergeRunning {
                VStack(alignment: .leading, spacing: 4) {
                    ProgressView(value: s.mergeFraction, total: 1.0)
                        .progressViewStyle(.linear)
                    Text(L10n.tr(s.mergeProgress))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if blockedByOtherJob {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(L10n.tr("当前有后台任务正在运行（导出 / 批量 / 同步 / 合成）。合成暂不能开始：请等它完成，或先取消当前任务。"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(L10n.tr("取消当前任务")) { s.cancelJobs() }
                        .controlSize(.mini)
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            if let outPreview = cachedPredictedOutputURL {
                let inCurrent = s.isURLInCurrentFolderScope(outPreview) || s.folder == nil
                Label(
                    inCurrent
                        ? "\(L10n.tr("将安全生成并载入"))：\(outPreview.lastPathComponent)"
                        : "\(L10n.tr("将输出到外部目录"))：\(outPreview.path)",
                    systemImage: "arrow.right.doc.on.clipboard"
                )
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            } else {
                Label(L10n.tr("输出独立 16 位 TIFF 到首张所在目录（不覆盖既有文件与旁档；同目录自动加入列表并选中）"),
                      systemImage: "info.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if s.mergeRunning {
                    Spacer()
                    Button(role: .destructive) {
                        s.cancelMerge()
                    } label: {
                        Label(L10n.tr(s.mergeCancelling ? "正在取消…" : "取消合成"), systemImage: "xmark.circle")
                    }
                    .disabled(s.mergeCancelling)
                } else {
                    Button(L10n.tr("关闭")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    Button {
                        let urls = list
                        s.mergeMode = mergeMode; s.alignEnabled = alignEnabled; s.alignMethod = alignMethod
                        s.panoramaProjection = panoramaProjection; s.panoramaAutoCrop = panoramaAutoCrop
                        s.startMergeExposures(urls)
                    } label: {
                        Label(L10n.tr(mergeMode == .panorama ? "开始拼接" : "开始合成"), systemImage: "play.fill")
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent:true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(!MergeInputModel.canStart(urlCount: list.count, mode: mergeMode, jobRunning: s.jobRunning))
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(18).frame(width: 470)
        .interactiveDismissDisabled(s.mergeRunning)
        .onAppear {
            mergeMode = s.mergeMode; alignEnabled = s.alignEnabled; alignMethod = s.alignMethod
            panoramaProjection = s.panoramaProjection; panoramaAutoCrop = s.panoramaAutoCrop
            if !s.mergeRunning { s.lastMergeReport = nil }
            // G01：默认输入只取当前筛选内的可见原片（有可见勾选取勾选，否则取可见已精选）。
            input = MergeInputModel.defaultInput(state: s, library: mergeableItems)
            loadExternalThumbnails()
            refreshPredictedOutputURL()
            DispatchQueue.main.async {
                mergeSheetInitialized = true
            }
        }
        .onChange(of: input.entries) { _, _ in
            loadExternalThumbnails()
            refreshPredictedOutputURL()
        }
        .onChange(of: s.mergeRunning) { wasRunning, isRunning in
            if wasRunning && !isRunning {
                refreshPredictedOutputURL()
            }
        }
        .onChange(of: mergeMode) { oldMode, nextMode in
            refreshPredictedOutputURL()
            guard mergeSheetInitialized else { return }
            if nextMode == .focusStack {
                alignEnabled = true
                alignMethod = .homography
            } else if nextMode == .maxStack || nextMode == .medianStack {
                alignEnabled = false
            } else if nextMode == .denoise {
                alignEnabled = true
            } else if (oldMode == .maxStack || oldMode == .medianStack || oldMode == .focusStack)
                        && (nextMode == .average || nextMode == .fusion) {
                alignEnabled = true
            }
        }
    }

    private func loadExternalThumbnails() {
        let urls = input.entries.compactMap(\.externalURL)
        for url in urls where externalThumbs[url] == nil {
            Task { @MainActor in
                let cg = await Task.detached(priority: .utility) {
                    FastCullPreviewEngine.extractFastPreview(for: url, maxPixelSize: 64)
                }.value
                if let cg, externalThumbs[url] == nil { externalThumbs[url] = cg }
            }
        }
    }

    @ViewBuilder
    private func mergeReportView(_ report: MergeRunReport) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let outURL = report.outputURL {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(L10n.tr("成品已保存"))
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    Button(L10n.tr("打开成品")) {
                        s.openFolderAndSelect(outURL)
                        dismiss()
                    }
                    .controlSize(.mini)
                    Button(L10n.tr("在访达中显示")) {
                        NSWorkspace.shared.activateFileViewerSelecting([outURL])
                    }
                    .controlSize(.mini)
                }
                Text(outURL.path)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if let msg = report.failureMessage {
                HStack(spacing: 6) {
                    Image(systemName: report.cancelled ? "info.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(report.cancelled ? Color.secondary : Color.orange)
                    Text(L10n.tr(msg))
                        .font(.system(size: 11, weight: .semibold))
                }
            }

            if !report.allFrameIssues.isEmpty {
                HStack {
                    Text("\(L10n.tr("异常或被剔除帧"))（\(report.allFrameIssues.count)）")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.tr("取消勾选问题帧")) {
                        let bad = report.problematicURLSet
                        let badLibraryIDs = Set(mergeableItems.filter { bad.contains(AppState.canonicalPathKey($0.url)) }.map(\.id))
                        input.removeAll { entry in
                            switch entry {
                            case .library(let id): return badLibraryIDs.contains(id)
                            case .external(let url): return bad.contains(AppState.canonicalPathKey(url))
                            }
                        }
                    }
                    .controlSize(.mini)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(report.allFrameIssues) { issue in
                            Text("• \(issue.url.lastPathComponent) — \(L10n.tr(issue.stage.label))：\(L10n.tr(issue.reason))")
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(maxHeight: 68)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = false
        p.allowsMultipleSelection = true
        p.allowedContentTypes = Engine.browseSet.sorted().compactMap { UTType(filenameExtension: $0) }
        p.message = L10n.tr("选择要加入合成的照片（可按住 ⌘ 多选）")
        p.begin { response in
            let pickedURLs = (response == .OK) ? p.urls : []
            guard !pickedURLs.isEmpty else { return }
            Task { @MainActor in
                for u in pickedURLs { input.addExternal(u) }
            }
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
    var sourceTag: String? = nil
    var orderIndex: Int? = nil
    var canMoveUp: Bool = false
    var canMoveDown: Bool = false
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil
    var onSetBaseline: (() -> Void)? = nil
    let action: () -> Void

    var body: some View {
        HStack(spacing: 6) {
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
                    .frame(width: 28, height: 28)
                    .clipped()
                    .cornerRadius(4)

                    if let orderIndex {
                        Text("#\(orderIndex + 1)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background((orderIndex == 0 ? WorkspaceTokens.accent : Color.secondary).opacity(0.18), in: Capsule())
                            .foregroundStyle(orderIndex == 0 ? WorkspaceTokens.accent : .secondary)
                    }

                    Text(L10n.tr(title))
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let sourceTag {
                        Text(L10n.tr(sourceTag))
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 4).padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.16), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(WorkspacePlainButtonStyle())

            if checked {
                HStack(spacing: 2) {
                    if let onSetBaseline {
                        Button(L10n.tr("设为基准")) { onSetBaseline() }
                            .controlSize(.mini)
                            .buttonStyle(.borderless)
                            .help(L10n.tr("把这一帧移到 #1，作为对齐基准与输出目录"))
                    }
                    if let onMoveUp {
                        Button(action: onMoveUp) {
                            Image(systemName: "chevron.up").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canMoveUp)
                    }
                    if let onMoveDown {
                        Button(action: onMoveDown) {
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .buttonStyle(.borderless)
                        .disabled(!canMoveDown)
                    }
                }
            }

            Button(action: action) {
                Image(systemName: removable ? "xmark.circle.fill"
                    : (checked ? "checkmark.circle.fill" : "circle"))
                    .font(.system(size: 14))
                    .foregroundStyle(removable ? AnyShapeStyle(Color.secondary)
                        : (checked ? AnyShapeStyle(WorkspaceTokens.accent)
                           : AnyShapeStyle(HierarchicalShapeStyle.tertiary)))
            }
            .buttonStyle(WorkspacePlainButtonStyle())
        }
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(checked && !removable
                      ? WorkspaceTokens.accent.opacity(0.08) : .clear))
    }
}

// MARK: - N05 编辑画布空状态（未打开 / 读取中 / 空目录 / 不可读 / 无匹配）

/// N05：编辑画布中央不再一律说「打开文件夹开始编辑」。
/// - 未打开：说明怎样开始（按钮 / ⌘O / 拖入）；
/// - 已打开的空目录：就地显示目录名、子文件夹与下一步（进入子目录 / 包含子文件夹重新读取）；
/// - 不可读：显示失败原因与「重试」；
/// - 有照片但筛选无匹配：说明并给清除入口。
struct EditCanvasEmptyState: Equatable {
    enum Kind: Equatable { case loading, unopened, emptyFolder, unreadable, noMatch, noSelection }
    let kind: Kind
    let folderName: String
    let subfolders: [String]
    let title: String
    let detail: String

    static func subfolders(of folder: URL) -> [String] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isHiddenKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                      options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url -> String? in
            guard (try? url.resourceValues(forKeys: keys).isDirectory) == true else { return nil }
            return url.lastPathComponent
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func resolve(folder: URL?, folderLoading: Bool, folderFailure: String?,
                        itemCount: Int, visibleCount: Int, subfolders: [String]) -> EditCanvasEmptyState {
        let name = folder?.lastPathComponent ?? ""
        if folderLoading {
            return EditCanvasEmptyState(kind: .loading, folderName: name, subfolders: [],
                                        title: L10n.tr("正在读取「\(name)」…"), detail: "")
        }
        if let failure = folderFailure, !failure.isEmpty {
            return EditCanvasEmptyState(kind: .unreadable, folderName: name, subfolders: [],
                                        title: L10n.tr("无法读取「\(name)」"),
                                        detail: L10n.tr("\(failure)；请检查目录是否存在、是否有访问权限，或换一个文件夹。"))
        }
        guard folder != nil else {
            return EditCanvasEmptyState(kind: .unopened, folderName: "", subfolders: [],
                                        title: L10n.tr("尚未打开文件夹"),
                                        detail: L10n.tr("点「打开文件夹…」或按 ⌘O，也可以把 JPG / 支持的图片或文件夹直接拖到画布上。"))
        }
        if itemCount == 0 {
            let detail: String
            if subfolders.isEmpty {
                detail = L10n.tr("这里没有支持的图像文件，可换一个文件夹，或把 JPG / 文件夹拖到画布上。")
            } else {
                detail = L10n.tr("发现 \(subfolders.count) 个子文件夹：点名称进入，或打开「包含子文件夹」一次读取。")
            }
            return EditCanvasEmptyState(kind: .emptyFolder, folderName: name, subfolders: subfolders,
                                        title: L10n.tr("「\(name)」里没有直接可显示的图片"), detail: detail)
        }
        if visibleCount == 0 {
            return EditCanvasEmptyState(kind: .noMatch, folderName: name, subfolders: [],
                                        title: L10n.tr("当前筛选没有匹配的照片"),
                                        detail: L10n.tr("清除筛选或搜索词后重试。"))
        }
        return EditCanvasEmptyState(kind: .noSelection, folderName: name, subfolders: [],
                                    title: L10n.tr("请选择一张照片开始编辑"),
                                    detail: L10n.tr("在照片列表中点一张照片，或按 ← / → 切换。"))
    }
}
