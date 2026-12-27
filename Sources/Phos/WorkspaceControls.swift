import SwiftUI

struct WorkspaceButtonStyle: ButtonStyle {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    var selected = false
    var previewPressed = false
    var prominent = false
    var chrome = true
    @Environment(\.controlActiveState) private var active
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var options

    private var paddingInsets: EdgeInsets {
        switch controlSize {
        case .mini: return EdgeInsets(top: 2.5, leading: 6, bottom: 2.5, trailing: 6)
        case .small: return EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        case .large: return EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
        default: return EdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        }
    }

    private var cornerRadius: CGFloat {
        switch controlSize {
        case .mini: return 6
        case .small: return 7
        case .large: return 10
        default: return 8
        }
    }

    func makeBody(configuration:Configuration) -> some View {
        let motionDisabled = reduceMotion || options.reduceMotion
        let isPressed = configuration.isPressed || previewPressed
        configuration.label
            .foregroundStyle(configuration.role == .destructive ? WorkspaceTokens.error : WorkspaceTokens.primaryText)
            .padding(chrome ? paddingInsets : EdgeInsets())
            .background {
                if chrome {
                    Color.clear.modifier(WorkspaceGlassDecoration(selected: selected, prominent: prominent, radius: cornerRadius))
                }
            }
            .scaleEffect(!enabled || motionDisabled ? 1 : isPressed ? WorkspaceMotion.Scale.pressControl : hover ? WorkspaceMotion.Scale.hoverControl : 1)
            .workspaceMotion(motionDisabled ? nil : WorkspaceMotion.Spring.press, value: isPressed)
            .workspaceMotion(motionDisabled ? nil : WorkspaceMotion.Spring.hover, value: hover)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(!enabled ? 0.38 : active == .inactive ? 0.80 : 1)
            .onHover { hover = $0 }
    }
}

/// 无玻璃外壳的按钮样式：只给按压反馈，不加任何底色。
///
/// SwiftUI 的 `.plain` 样式**完全没有按压反馈** —— 按下去和松开之间
/// 没有任何视觉变化。Apple 的每一个可点元素都会有按压响应，
/// 这是「这地方可以点」的第一层提示。仓库里原本有 162 处 `.plain`，
/// 相当于 162 个「按了没反应」的按钮。
///
/// 这个样式不加底色（保持 .plain 的视觉），只加按压缩放与悬停反馈，
/// 因此可以安全地套用到已经有自己背景的按钮上。
struct WorkspacePlainButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var options
    @Environment(\.isEnabled) private var enabled

    private var motionDisabled: Bool { reduceMotion || options.reduceMotion }

    func makeBody(configuration: Configuration) -> some View {
        let isPressed = configuration.isPressed
        configuration.label
            .scaleEffect(!enabled || motionDisabled ? 1 : isPressed ? WorkspaceMotion.Scale.pressControl : 1)
            .workspaceMotion(motionDisabled ? nil : WorkspaceMotion.Spring.press, value: isPressed)
            // 按下时整体压暗一点：给文字型按钮一个明确的按压回应。
            // 用 opacity 而不是 foregroundStyle —— 后者会覆盖掉调用方
            // 自己设的强调色（比如选中态的琥珀色）。
            .opacity(!enabled ? 1 : isPressed ? 0.68 : 1)
            .contentShape(Rectangle())
    }
}

struct WorkspaceIconButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    let symbol: String
    let title: String
    var selected = false
    var disabled = false
    let action: () -> Void
    @FocusState private var keyboardFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var accessibility
    var body: some View {
        Button(action:action) {
            Image(systemName:symbol).symbolRenderingMode(.hierarchical)
                .font(.system(size:14,weight:.medium))
                .frame(width:WorkspaceTokens.symbolBox,height:WorkspaceTokens.symbolBox)
        }
        .buttonStyle(WorkspaceButtonStyle(selected:selected))
        .focused($keyboardFocused)
        .focusEffectDisabled()
        .overlay(RoundedRectangle(cornerRadius:8, style: .continuous).stroke(keyboardFocused ? WorkspaceTokens.accent : .clear,lineWidth:2).padding(1).allowsHitTesting(false))
        .opacity(disabled ? 0.35 : 1).disabled(disabled)
        .help(L10n.tr(title)).accessibilityLabel(L10n.tr(title))
        .accessibilityValue(selected ? L10n.tr("已选中") : L10n.tr("未选中"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .workspaceMotion(reduceMotion || accessibility.reduceMotion ? nil : WorkspaceMotion.fade(options: accessibility), value: selected)
    }
}

/// Draft text remains local; only a valid commit updates the image and history.
struct WorkspaceParameterRow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    let label: String
    @Binding var value: Double
    var range: ClosedRange<Double> = -100...100
    var decimals = 0
    var onCommit: () -> Void
    @State private var draft = ""
    @State private var didCommit = false
    @State private var invalid = false
    @State private var invalidNotice: String? = nil
    @State private var clampedNotice: String? = nil
    @State private var editStartText = ""
    @State private var beganEditing = false
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.workspaceInputResetGeneration) private var resetGeneration
    private var formatted: String { String(format:"%.*f",decimals,value) }
    private var formattedRange: String {
        "\(String(format: "%.*f", decimals, range.lowerBound))...\(String(format: "%.*f", decimals, range.upperBound))"
    }
    private var modified: Bool { abs(value) > 0.00001 }
    var body: some View {
        VStack(spacing:5) {
            HStack {
                Text(L10n.tr(label)).font(.system(size:WorkspaceTokens.TypeSize.parameter)).foregroundStyle(WorkspaceTokens.primaryText)
                    .fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:8)
                TextField(label,text:$draft)
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .font(.system(size:WorkspaceTokens.TypeSize.metadata,design:.monospaced)).monospacedDigit()
                    .foregroundStyle(invalid ? WorkspaceTokens.error : modified ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                    .padding(.horizontal,8)
                    .frame(width:WorkspaceTokens.readout.width,height:WorkspaceTokens.readout.height)
                    .background(RoundedRectangle(cornerRadius:WorkspaceTokens.controlRadius)
                        .fill(LinearGradient(colors:[WorkspaceTokens.readoutTop,WorkspaceTokens.readoutBottom],startPoint:.top,endPoint:.bottom)
                            .shadow(.inner(color:.white.opacity(colorScheme == .dark ? 0.03 : 0.65),radius:0.5,x:0,y:1)))
                        .shadow(color:.black.opacity(colorScheme == .dark ? 0.10 : 0.04),radius:0.5,x:0,y:1))
                    .overlay(RoundedRectangle(cornerRadius:WorkspaceTokens.controlRadius).stroke(invalid ? WorkspaceTokens.error : focused ? WorkspaceTokens.accent : WorkspaceTokens.hairline,lineWidth:focused ? 1.5 : 0.5).allowsHitTesting(false))
                    .focused($focused).onSubmit { commit(); if !invalid { focused = false } }
                    .onExitCommand { didCommit = true; invalid = false; invalidNotice = nil; clampedNotice = nil; draft = formatted; focused = false }
                    .onChange(of:focused) { _, active in
                        if active {
                            didCommit = false; invalid = false; invalidNotice = nil; clampedNotice = nil; beganEditing = true
                            draft = String(format:"%.2f",value)
                            editStartText = draft
                        }
                        else {
                            commit()
                            // E03：无效输入在失焦/点另一栏时保留并说明未应用，而不是悄悄恢复原值。
                            if invalid { invalidNotice = L10n.tr("未应用：输入无效，已保留原值") }
                            else { draft = formatted; invalid = false; invalidNotice = nil }
                        }
                    }
                    .accessibilityLabel(L10n.tr(label+"数值"))
                    .accessibilityValue(formatted)
                    .help(L10n.tr("输入数值，Enter 确认，Esc 取消"))
            }
            ZStack {
                Slider(value:$value,in:range,onEditingChanged:{ editing in if !editing { clampedNotice = nil; onCommit() } })
                    .controlSize(.small).tint(WorkspaceTokens.accent)
                    .accessibilityLabel(L10n.tr(label+"滑杆"))
                    .accessibilityValue(formatted)
                    .accessibilityAdjustableAction { direction in
                        // 语音控制上下滑动 = 微调。步进取范围跨度的 1%，与滑杆指针手感一致。
                        let step = (range.upperBound - range.lowerBound) / 100.0
                        guard step > 0 else { return }
                        let next: Double
                        switch direction {
                        case .increment: next = value + step
                        case .decrement: next = value - step
                        default: return
                        }
                        let clamped = min(range.upperBound, max(range.lowerBound, next))
                        if clamped != value { value = clamped; onCommit() }
                    }
                if range.lowerBound < 0 && range.upperBound > 0 {
                    Rectangle().fill(Color.primary.opacity(0.20)).frame(width:1,height:5).allowsHitTesting(false)
                }
            }.frame(height:20)
            if invalid, let invalidNotice {
                Text(invalidNotice)
                    .font(.system(size: WorkspaceTokens.TypeSize.micro))
                    .foregroundStyle(WorkspaceTokens.error)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else if let clampedNotice {
                Text(clampedNotice)
                    .font(.system(size: WorkspaceTokens.TypeSize.micro))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.vertical,4)
        .onAppear { draft = formatted }
        .onChange(of:value) { _, _ in
            if focused {
                draft = String(format:"%.2f",value); editStartText = draft
                invalid = false
            } else { draft = formatted }
        }
        .onChange(of:resetGeneration) { _, _ in
            didCommit = true; invalid = false; invalidNotice = nil; clampedNotice = nil; beganEditing = false
            draft = formatted; focused = false
        }
        .onDisappear { if beganEditing { commit() } }
    }
    private func commit() {
        guard !didCommit else { return }
        if beganEditing && draft == editStartText { didCommit = true; return }
        guard let parsed = ParameterInputPolicy.parse(draft, in: range) else { invalid = true; clampedNotice = nil; return }
        didCommit = true; invalid = false
        if parsed.clamped {
            let corrected = String(format: "%.*f", decimals, parsed.value)
            clampedNotice = "\(L10n.tr("已按允许范围修正"))：\(corrected) (\(formattedRange))"
        } else {
            clampedNotice = nil
        }
        if parsed.value != value { value = parsed.value; onCommit() }
        draft = formatted
    }
}

struct WorkspaceAdjustmentGroup<Content:View>: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let title: String
    var modified = false
    var initiallyExpanded = true
    var reset: () -> Void
    @ViewBuilder var content: () -> Content
    @State private var expanded: Bool
    @State private var localResetGeneration: UInt = 0
    @Environment(\.workspaceInputResetGeneration) private var parentResetGeneration
    init(title:String,modified:Bool = false,expanded:Bool = true,reset:@escaping () -> Void,@ViewBuilder content:@escaping () -> Content) {
        self.title = title; self.modified = modified; self.initiallyExpanded = expanded
        self.reset = reset; self.content = content; _expanded = State(initialValue:expanded)
    }
    var body: some View {
        VStack(spacing:8) {
            HStack(spacing:8) {
                Button { expanded.toggle() } label: {
                    HStack(spacing:8) {
                        Image(systemName:expanded ? "chevron.down" : "chevron.right").font(.system(size:9,weight:.semibold)).foregroundStyle(.secondary).frame(width:12)
                        Text(L10n.tr(title)).font(.system(size:WorkspaceTokens.TypeSize.group,weight:.semibold)).foregroundStyle(WorkspaceTokens.primaryText)
                        if modified { Circle().fill(WorkspaceTokens.accent).frame(width:4,height:4).accessibilityLabel(L10n.tr("已修改")) }
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(WorkspacePlainButtonStyle())
                    .accessibilityLabel(L10n.tr(title.hasSuffix("分组") ? title : title+"分组"))
                    .accessibilityValue(expanded ? L10n.tr("已展开") : L10n.tr("已折叠"))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: expanded = true
                        case .decrement: expanded = false
                        default: break
                        }
                    }
                Button { localResetGeneration &+= 1; reset() } label: { Image(systemName:"arrow.counterclockwise").symbolRenderingMode(.hierarchical).font(.system(size:12)).frame(width:24,height:24) }
                    .buttonStyle(WorkspacePlainButtonStyle()).foregroundStyle(.secondary).disabled(!modified).opacity(modified ? 1 : 0.4)
                    .accessibilityLabel(L10n.tr("复位")+title)
                    .help(L10n.tr("复位")+title)
            }.frame(minHeight:36)
            if expanded { content().environment(\.workspaceInputResetGeneration,(parentResetGeneration &* 131) &+ localResetGeneration) }
        }.padding(.vertical,8)
    }
}
