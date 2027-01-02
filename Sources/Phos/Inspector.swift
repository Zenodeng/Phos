import SwiftUI
import CoreImage
import CoreGraphics
import AppKit
import UniformTypeIdentifiers

@MainActor
func bind(_ kp: WritableKeyPath<EditParams, Double>, _ s: AppState) -> Binding<Double> {
    Binding(get: { s.params[keyPath: kp] }, set: { s.set(kp, $0) })
}

/// 「对比」滑块的响应指数：>1 时中段更精细 —— 靠近零位每拖一像素走过的数值更小，
/// 不容易一拖就过；两端仍能到达 ±100。数值本身的意义不变（引擎映射没动）。
/// 想让手感更钝就调大，想更接近线性就调小。
let contrastResponse = 1.8

enum InspectorCategory: String, CaseIterable {
    case light = "明暗", color = "色彩", detail = "细节", geometry = "变换", masks = "蒙版"
    var localizedTitle: String { L10n.isEnglish && self == .geometry ? "Crop" : L10n.tr(rawValue) }
    /// L05：辅助功能名称包含可见标题；英文的可见标签是 Crop，读屏名称用 Crop & Transform（含可见词，也说明还能调透视）。
    var accessibilityTitle: String {
        if L10n.isEnglish && self == .geometry { return "Crop & Transform" }
        return localizedTitle
    }
    /// 帮助说明该页还能调整透视；窄栏仍只显示 localizedTitle。
    var helpText: String {
        if self == .geometry {
            return L10n.tr("变换：裁剪、旋转、校正与透视调整")
        }
        return localizedTitle
    }
    var symbol: String {
        switch self {
        case .light: return "sun.max"
        case .color: return "paintpalette"
        case .detail: return "sparkles.rectangle.stack"
        case .geometry: return "crop"
        case .masks: return "circle.dashed"
        }
    }
    static func category(for title: String) -> Self {
        switch title {
        case "白平衡", "基本", "质感与饱和度": return .light
        case "曲线", "颜色分级", "HSL · 混色", "黑白", "校准", "胶片 CLUT": return .color
        case "细节", "人像", "效果", "焦外散景", "镜头校正": return .detail
        case "变换与裁剪": return .geometry
        default: return .masks
        }
    }
}
private struct InspectorCategoryKey: EnvironmentKey {
    static let defaultValue: InspectorCategory? = nil
}
extension EnvironmentValues {
    var inspectorCategory: InspectorCategory? {
        get { self[InspectorCategoryKey.self] }
        set { self[InspectorCategoryKey.self] = newValue }
    }
}

// MARK: - 自动影调
//
// 一键自动 + 强度滑杆。滑杆按增量调，所以拖回 0% 等于把自动加的那部分减掉，
// 中途手动改过的滑块不会被覆盖（见 AppState.setAutoStrength）。
private struct AutoToneRow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject var s: AppState

    private var strengthBinding: Binding<Double> {
        Binding(get: { s.autoStrength }, set: { s.setAutoStrength($0, persist: false) })
    }
    private var busy: Bool { s.autoRunning }
    private var blocked: Bool { s.source == nil || busy || s.cropMode || s.syncRunning || s.editingLocked }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button { s.runAutoTone() } label: {
                    HStack(spacing: 5) {
                        if busy {
                            ProgressView().controlSize(.small).scaleEffect(0.62).frame(width: 13, height: 13)
                        } else {
                            Image(systemName: "sparkles").font(.system(size: 11.5))
                        }
                        Text(L10n.tr(busy ? "分析中…" : "自动"))
                            .font(.system(size: 11.5, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity).frame(height: 26)
                    .foregroundStyle(blocked ? Color.secondary.opacity(0.5) : WorkspaceTokens.primaryText)
                    .modifier(WorkspaceGlassDecoration(selected: false, prominent: true, radius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButtonStyle(chrome: false))
                .disabled(blocked)
                .help(L10n.tr("在本机分析照片，保留手动白平衡、曲线和蒙版。强度调至 0% 可恢复初修前的效果。"))

                Button { s.requestCropSuggestions() } label: {
                    HStack(spacing: 4) {
                        if s.cropSuggestionRunning {
                            ProgressView().controlSize(.small).scaleEffect(0.62).frame(width: 12, height: 12)
                        } else {
                            Image(systemName: "crop").font(.system(size: 11))
                        }
                        Text(L10n.tr(s.cropSuggestionRunning ? "构图中…" : "构图建议"))
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .foregroundStyle(blocked ? Color.secondary.opacity(0.5) : WorkspaceTokens.primaryText)
                    .modifier(WorkspaceGlassDecoration(selected: s.showCropSuggestionsPopover, radius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButtonStyle(chrome: false))
                .disabled(blocked || s.cropSuggestionRunning)
                .help(L10n.tr("使用本机 Vision 分析主体与地平线，生成 3 个可撤销的构图建议。"))
                .popover(isPresented: $s.showCropSuggestionsPopover, arrowEdge: .leading) {
                    CropSuggestionsPopover()
                        .environmentObject(s)
                        .workspacePopoverSurface()
                }

                if s.autoSolution != nil || s.autoScene != nil || s.neuralAutoTarget != nil {
                    Button { s.revertAutoTone() } label: {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 11.5))
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .controlSize(.mini)
                    .disabled(blocked)
                    .help(L10n.tr("撤销自动调整"))
                    .accessibilityLabel(L10n.tr("撤销自动调整"))
                }
            }
            if let activeStyle = s.neuralAutoStyle {
                HStack(spacing: 8) {
                    Text(L10n.tr("风格"))
                        .frame(width: 58, alignment: .leading)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Menu {
                        ForEach(AestheticBaseStyle.allCases) { st in
                            Button {
                                s.runAutoTone(forcedNeuralStyle: st)
                            } label: {
                                if st == activeStyle {
                                    Label(L10n.tr(st.label), systemImage: "checkmark")
                                } else {
                                    Text(L10n.tr(st.label))
                                }
                            }
                        }
                        Divider()
                        Menu(L10n.tr("改用规则场景…")) {
                            ForEach(PhotoScene.allCases) { scene in
                                Button(L10n.tr(scene.label)) { s.runAutoTone(forcedScene: scene) }
                            }
                        }
                    } label: {
                        Text(L10n.tr(activeStyle.label))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(StudioStyle.accent)
                            .workspaceGlassMenuChrome(compact: true)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(s.autoRunning)
                    .help(L10n.tr("切换 AI 审美底座预设风格，或改用规则场景分析"))
                    Spacer(minLength: 0)
                    Text(L10n.tr("AI 审美底座"))
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.tail)
                }
                .frame(minHeight: 24)
            } else if let guess = s.autoScene {
                HStack(spacing: 8) {
                    Text(L10n.tr("场景"))
                        .frame(width: 58, alignment: .leading)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    // 识别错了可以自己换一个重跑 —— 不让「魔法」不可控
                    Menu {
                        ForEach(PhotoScene.allCases) { scene in
                            Button(L10n.tr(scene.label)) { s.runAutoTone(forcedScene: scene) }
                        }
                    } label: {
                        Text(L10n.tr(guess.scene.label))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(StudioStyle.accent)
                            .workspaceGlassMenuChrome(compact: true)
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(s.autoRunning)
                    .help(L10n.tr("识别有误？从这里选一个题材重新自动"))
                    Text(L10n.tr("\(Int((guess.confidence * 100).rounded()))%"))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(L10n.tr(guess.scene.hint))
                        .font(.system(size: 10)).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.tail)
                }
                .frame(minHeight: 24)
            }
            if s.autoSolution != nil || s.neuralAutoTarget != nil {
                let maxStrength: Double = s.neuralAutoTarget != nil ? 1.5 : 1.0
                HStack(spacing: 10) {
                    Text(L10n.tr("自动强度"))
                        .frame(minWidth: 58, alignment: .leading)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Slider(value: strengthBinding, in: 0...maxStrength) { editing in
                        if editing { s.beginInteractiveEdit() }
                        else { s.endInteractiveEdit(); s.setAutoStrength(s.autoStrength, persist: true) }
                    }.controlSize(.small)
                    .disabled(blocked)
                    .accessibilityLabel(L10n.tr("自动强度"))
                    .accessibilityValue("\(Int((s.autoStrength * 100).rounded()))%")
                    Text(L10n.tr("\(Int((s.autoStrength * 100).rounded()))%"))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(StudioStyle.accent)
                        .frame(width: 52, alignment: .trailing)
                }
                .frame(minHeight: 28)
            }
        }
        .padding(.bottom, 2)
        .alert(L10n.tr("替换当前手动裁切？"), isPresented: $s.showReplaceCropAlert) {
            Button(L10n.tr("取消"), role: .cancel) {
                s.pendingSuggestedCrop = nil
            }
            Button(L10n.tr("应用构图建议")) {
                if let pending = s.pendingSuggestedCrop {
                    s.applySuggestedCrop(pending)
                }
            }
        } message: {
            Text(L10n.tr("应用构图建议会替换当前的手动裁切，之后可随时撤销。"))
        }
    }
}

private struct CropSuggestionsPopover: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.workspaceAccessibility) private var accessOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.tr("构图建议"), systemImage: "crop")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    s.requestCropSuggestions()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .workspaceSymbolEffect(WorkspaceMotion.inProgress(options: accessOptions), isActive: s.cropSuggestionRunning)
                }
                .buttonStyle(.borderless)
                .disabled(s.cropSuggestionRunning || s.source == nil)
                .accessibilityLabel(L10n.tr("重新分析"))
                .help(L10n.tr("重新分析"))
            }

            if s.cropSuggestionRunning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在分析主体与构图…"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 84, alignment: .center)
            } else if s.suggestedCrops.isEmpty {
                Text(L10n.tr("暂无可用的构图建议"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .center)
            } else {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(s.suggestedCrops) { crop in
                        Button {
                            s.selectSuggestedCrop(crop)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color.primary.opacity(0.08))
                                    if let cg = s.suggestedCropThumbnails[crop.id] {
                                        Image(decorative: cg, scale: 1.0)
                                            .resizable()
                                            .scaledToFit()
                                            .overlay(RuleOfThirdsOverlay())
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                    } else {
                                        Image(systemName: "photo")
                                            .font(.system(size: 16))
                                            .foregroundStyle(.tertiary)
                                    }
                                    if abs(crop.straightenDeg) >= 0.05 {
                                        VStack {
                                            HStack {
                                                Spacer()
                                                Text(String(format: "%+.1f°", crop.straightenDeg))
                                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                                    .foregroundStyle(.white)
                                                    .padding(.horizontal, 4)
                                                    .padding(.vertical, 1.5)
                                                    .background(Color.black.opacity(0.65), in: Capsule())
                                                    .padding(4)
                                            }
                                            Spacer()
                                        }
                                    }
                                }
                                .frame(width: 112, height: 84)

                                HStack(spacing: 4) {
                                    Text(L10n.tr(crop.aspectLabel))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(WorkspaceTokens.primaryText)
                                    Spacer(minLength: 0)
                                }
                                Text(L10n.tr(crop.reason))
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(6)
                            .workspaceGlassChip(selected: false, capsule: false, compact: true, cornerRadius: 8)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 424)
    }
}

private struct RuleOfThirdsOverlay: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            Path { path in
                path.move(to: CGPoint(x: w / 3, y: 0))
                path.addLine(to: CGPoint(x: w / 3, y: h))
                path.move(to: CGPoint(x: w * 2 / 3, y: 0))
                path.addLine(to: CGPoint(x: w * 2 / 3, y: h))
                path.move(to: CGPoint(x: 0, y: h / 3))
                path.addLine(to: CGPoint(x: w, y: h / 3))
                path.move(to: CGPoint(x: 0, y: h * 2 / 3))
                path.addLine(to: CGPoint(x: w, y: h * 2 / 3))
            }
            .stroke(Color.white.opacity(0.45), lineWidth: 0.6)
        }
        .allowsHitTesting(false)
    }
}

/// 复合参数分组内的轻量子卡片容器，统一层次与发丝边。
struct InspectorSubCard<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title {
                Text(L10n.tr(title))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            content()
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.032), in: RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius - 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius - 2, style: .continuous)
                .stroke(WorkspaceTokens.hairline, lineWidth: 0.5)
                .allowsHitTesting(false)
        )
    }
}

// MARK: - 分组容器
struct GroupBox<Content: View>: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    let title: String
    @ViewBuilder var content: Content
    @EnvironmentObject private var s: AppState
    @EnvironmentObject private var ui: WorkspaceInspectorState
    @Environment(\.inspectorCategory) private var category
    @Environment(\.workspaceAccessibility) private var glassOptions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bypassing = false
    private var modified: Bool { ParameterGroupSchema.modified(title,in:s.params) }
    private var matchesFilter: Bool {
        if ui.modifiedOnly && !modified { return false }
        let q = ui.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty { return true }
        if L10n.tr(title).localizedStandardContains(q) || title.localizedStandardContains(q) { return true }
        return ParameterDescriptor.all.contains { d in
            d.group == title && (L10n.tr(d.label).localizedStandardContains(q) || d.label.localizedStandardContains(q) || d.id.localizedStandardContains(q))
        }
    }
    var body: some View {
        let isSearching = !ui.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ui.modifiedOnly
        let showGroup = isSearching ? matchesFilter : (category == nil || category == InspectorCategory.category(for:title))
        if showGroup {
            let expanded = isSearching ? true : ui.isExpanded(title)
            VStack(spacing:0) {                HStack(spacing:5) {
                    Button {
                        s.parameterEdits.finishCurrent()
                        if NSEvent.modifierFlags.contains(.option) {
                            withAnimation(reduceMotion || glassOptions.reduceMotion ? nil : WorkspaceMotion.Spring.panel) {
                                ui.expanded[title] = !ui.isExpanded(title)
                            }
                        } else {
                            withAnimation(reduceMotion || glassOptions.reduceMotion ? nil : WorkspaceMotion.Spring.panel) {
                                ui.toggleExpanded(title, category: InspectorCategory.category(for: title))
                            }
                        }
                    } label: {
                        HStack(spacing:7) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size:8.5,weight:.semibold)).frame(width:10)
                                // 展开/收起时箭头转 90°，而不是直接换成另一个图标 ——
                                // 旋转能让人看出「是同一个东西翻开了」。
                                .rotationEffect(.degrees(expanded ? 90 : 0))
                                .workspaceMotion(
                                    reduceMotion || glassOptions.reduceMotion ? nil : WorkspaceMotion.Spring.select,
                                    value: expanded
                                )
                            Text(L10n.tr(title)).font(.system(size:12.5,weight:.semibold))
                            if modified { Circle().fill(WorkspaceTokens.accent).frame(width:4.5,height:4.5).accessibilityLabel(L10n.tr("已修改")) }
                            Spacer(minLength:0)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .accessibilityLabel(L10n.tr(title+"分组"))
                    .contextMenu {
                        Button(L10n.tr("展开当前页全部分组")) { ui.setAllExpanded(true, in: category) }
                        Button(L10n.tr("折叠当前页全部分组")) { ui.setAllExpanded(false, in: category) }
                        Divider()
                        Toggle(L10n.tr("单组展开模式（手风琴）"), isOn: $ui.soloMode)
                    }
                    if title == "白平衡" {
                        Button {
                            s.parameterEdits.finishCurrent(); s.showBefore = false; s.whiteBalancePicker.toggle()
                        } label: { Image(systemName:"eyedropper").font(.system(size:11)).frame(width:22,height:22) }
                            .buttonStyle(WorkspacePlainButtonStyle()).foregroundStyle(s.whiteBalancePicker ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                            .disabled(s.source == nil || s.previewing || s.whiteBalanceRunning || s.cropMode)
                            .help(L10n.tr("白平衡灰点取样")).accessibilityLabel(L10n.tr("白平衡灰点取样"))
                    }
                    if modified && title != "变换与裁剪" {
                        Image(systemName: bypassing ? "eye.slash" : "eye")
                            .font(.system(size: 10.5))
                            .foregroundStyle(bypassing ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in
                                        if !bypassing {
                                            bypassing = true
                                            s.previewParamsLive(ParameterGroupSchema.reset(title, in: s.params))
                                        }
                                    }
                                    .onEnded { _ in
                                        bypassing = false
                                        s.previewParamsLive(nil)
                                    }
                            )
                            .help(L10n.tr("按住临时关闭此分组以对比效果"))
                            .accessibilityLabel(L10n.tr("按住对比分组"))
                    }
                    Button {
                        s.parameterEdits.invalidate()
                        if title == "局部调整（蒙版）" { s.selectedMask = nil }
                        if title == "变换与裁剪" {
                            s.resetCropAndGeometry()
                        } else {
                            if title == "基本" {
                                s.autoSolution = nil
                                s.neuralAutoTarget = nil
                                s.autoScene = nil
                                s.neuralAutoStyle = nil
                            }
                            s.commit(ParameterGroupSchema.reset(title,in:s.params))
                        }
                    } label: { Image(systemName:"arrow.counterclockwise").font(.system(size:10.5)).frame(width:16,height:16) }
                        .buttonStyle(WorkspaceButtonStyle()).controlSize(.mini).disabled(!modified).opacity(modified ? 1 : 0.35)
                        .help(L10n.tr("复位"+title)).accessibilityLabel(L10n.tr("复位"+title))
                }.frame(minHeight:34)
                if expanded {
                    // 展开的内容本身带 transition：展开/收起时这一段是
                    // 「被插入」或「被移除」的，transition 才有播放时机。
                    //
                    // 挂在分组外层（那一圈 Container）上不会播 ——
                    // 外层身份从不改变，没有视图被插入或移除。
                    VStack(spacing:0) { content }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.bottom,10)
                        .transition(
                            reduceMotion || glassOptions.reduceMotion
                                ? .opacity
                                : .opacity.combined(with: .move(edge: .top).combined(with: .scale(scale: 0.98)))
                        )
                }
            }.padding(.horizontal,12)
                .overlay(alignment:.bottom) { WorkspaceTokens.hairline.frame(height:0.5).padding(.horizontal,12) }
                // 分组展开/收起：淡入 + 轻微位移，读起来是「展开」而不是「闪现」。
                .transition(
                    reduceMotion || glassOptions.reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .move(edge: .top).combined(with: .scale(scale: 0.98)))
                )
        }
    }
}

// MARK: - 检视器
@MainActor struct InspectorPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject var s: AppState
    @ObservedObject private var ui: WorkspaceInspectorState
    private var category: InspectorCategory { ui.category }
    @State private var confirmReset = false
    @State private var showCustomCropPopover = false
    @State private var hoveredTab: InspectorCategory? = nil
    @Namespace private var categoryGlass
    @Environment(\.workspaceAccessibility) private var glassOptions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var transparent: Bool

    init(initialCategory: InspectorCategory = .light, transparent: Bool = false, ui: WorkspaceInspectorState? = nil) {
        let context = ui ?? WorkspaceInspectorState()
        if ui == nil { context.category = initialCategory }
        self.ui = context
        self.transparent = transparent
    }

    private func categoryModified(_ tab: InspectorCategory) -> Bool {
        if tab == .masks { return !s.params.masks.isEmpty }
        return ParameterGroupSchema.allGroupTitles.contains { title in
            InspectorCategory.category(for: title) == tab && ParameterGroupSchema.modified(title, in: s.params)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if !transparent {
            HStack {
                Text(L10n.tr("参数")).font(.system(size:10.5,weight:.medium)).foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button { s.parameterEdits.invalidate(); confirmReset = true } label: { Image(systemName:"arrow.counterclockwise").font(.system(size:11)) }
                    .buttonStyle(WorkspacePlainButtonStyle()).disabled(s.source == nil).help(L10n.tr("恢复所有默认参数")).accessibilityLabel(L10n.tr("恢复所有默认参数"))
            }.padding(.horizontal,12).frame(height:24)
            }
            HStack(spacing: 2) {
                ForEach(InspectorCategory.allCases, id: \.self) { tab in
                    let isSelected = category == tab
                    let isMod = categoryModified(tab)
                    Button {
                        s.parameterEdits.finishCurrent()
                        if ui.category != tab {
                            s.resetCanvasTools()
                            if tab != .masks { s.selectedMask = nil }
                        }
                        // 分类切换：分组内容淡入淡出，而不是硬切。
                        withAnimation(reduceMotion || glassOptions.reduceMotion ? nil : WorkspaceMotion.Spring.panel) {
                            ui.category = tab
                        }
                    } label: {
                        VStack(spacing: 5) {
                            ZStack(alignment: .topTrailing) {
                                Image(systemName: tab.symbol).font(.system(size: 13)).frame(width: 24, height: 17)
                                if tab == .masks && !s.params.masks.isEmpty {
                                    Text("\(s.params.masks.count)")
                                        .workspaceNumericFont(size: 8.5, weight: .bold)
                                        .foregroundStyle(WorkspaceTokens.primaryText)
                                        .padding(.horizontal, 3)
                                        .frame(minWidth: 13, minHeight: 12)
                                        .background(WorkspaceTokens.glassTint.opacity(0.28), in: Capsule())
                                        .offset(x: 8, y: -4)
                                } else if isMod {
                                    Circle()
                                        .fill(WorkspaceTokens.accent)
                                        .frame(width: 4.5, height: 4.5)
                                        .offset(x: 4, y: -2)
                                }
                            }
                            Text(tab.localizedTitle).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8).frame(height: 13)
                        }
                        .frame(maxWidth: .infinity).frame(height: 46)
                        .foregroundStyle(isSelected ? (transparent ? WorkspaceTokens.primaryText : StudioStyle.accent) : Color.secondary)
                        .background {
                            if isSelected {
                                Color.clear.modifier(WorkspaceGlassDecoration(selected: true, radius: 9))
                                    .matchedGeometryEffect(id: "inspectorCategory", in: categoryGlass)
                            } else if hoveredTab == tab {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.primary.opacity(0.055))
                            }
                        }
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .onHover { inside in hoveredTab = inside ? tab : (hoveredTab == tab ? nil : hoveredTab) }
                    .help(tab.helpText)
                    .accessibilityLabel(tab.accessibilityTitle)
                    .accessibilityValue(isSelected ? L10n.tr("已选中") : L10n.tr("未选中"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 3)
            .workspaceMotion(reduceMotion || glassOptions.reduceMotion ? nil : WorkspaceMotion.Spring.panel, value: category)

            HStack(spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    TextField(L10n.tr("搜索参数…"), text: $ui.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                    if !ui.searchQuery.isEmpty {
                        Button { ui.searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .accessibilityLabel(L10n.tr("清空"))
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                Button {
                    ui.modifiedOnly.toggle()
                } label: {
                    Image(systemName: ui.modifiedOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(ui.modifiedOnly ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                        .frame(width: 22, height: 22)
                        .modifier(WorkspaceGlassDecoration(selected: ui.modifiedOnly, radius: 6))
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .help(L10n.tr("仅显示已修改分组"))
                .accessibilityLabel(L10n.tr("仅显示已修改分组"))
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 5)
            WorkspaceHairlineDivider()
        GeometryReader { viewport in
        ScrollViewReader { scrollProxy in
        ScrollView {
            VStack(spacing: 0) {
                if let fb = s.currentPhotoClientFeedback {
                    ClientFeedbackInlineCard(item: fb, compact: true) {
                        s.showClientFeedbackWindow()
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                }
                GroupBox(title: "白平衡") {
                    WorkspacePhotoParameter(id: "temperature")
                    WorkspacePhotoParameter(id: "tint")
                }
                GroupBox(title: "基本") {
                    AutoToneRow()
                    WorkspacePhotoParameter(id: "exposure")
                    WorkspacePhotoParameter(id: "contrast")
                    SliderRow(label: "对比中心", value: Binding(
                        get: { s.params.contrastPivot },
                        set: { s.set(\.contrastPivot, $0) }
                    ), range: -50...50, defaultValue: 0, decimals: 0, step: 1, parameterID: "contrastPivot") { s.endEdit() }
                    SliderRow(label: "高光滚降", value: Binding(
                        get: { s.params.highlightRolloff },
                        set: { s.set(\.highlightRolloff, $0) }
                    ), range: 0...100, defaultValue: 0, parameterID: "highlightRolloff") { s.endEdit() }
                    WorkspacePhotoParameter(id: "highlights")
                    WorkspacePhotoParameter(id: "shadows")
                    WorkspacePhotoParameter(id: "whites")
                    WorkspacePhotoParameter(id: "blacks")
                }
                GroupBox(title: "质感与饱和度") {
                    WorkspacePhotoParameter(id: "texture")
                    WorkspacePhotoParameter(id: "clarity")
                    WorkspacePhotoParameter(id: "dehaze")
                    WorkspacePhotoParameter(id: "vibrance")
                    WorkspacePhotoParameter(id: "saturation")
                    Divider().padding(.vertical, 2)
                    Toggle(L10n.tr("HDR（压高光、拉暗部）"),
                           isOn: Binding(get: { s.params.hdrMode },
                                         set: { s.set(\.hdrMode, $0); s.endEdit() }))
                        .font(.system(size: 11))
                    if s.params.hdrMode {
                        WorkspacePhotoParameter(id: "hdrLimit")
                    }
                }

                GroupBox(title: "曲线") {
                    CurvePane()
                }

                GroupBox(title: "颜色分级") {
                    ColorGradePane()
                    ColorMatchMiniSection()
                }

                GroupBox(title: "HSL · 混色") {
                    HSLPane()
                    Divider().padding(.vertical, 4)
                    PointColorPane()
                }

                GroupBox(title: "黑白") {
                    Toggle(L10n.tr("转为黑白"), isOn: Binding(get: { s.params.mono }, set: { s.set(\.mono, $0); s.endEdit() }))
                        .font(.system(size: 11))
                    if s.params.mono {
                        WorkspacePhotoParameter(id: "monoRed")
                        WorkspacePhotoParameter(id: "monoGreen")
                        WorkspacePhotoParameter(id: "monoBlue")
                    }
                }

                GroupBox(title: "细节") {
                    WorkspacePhotoParameter(id: "sharpen")
                    WorkspacePhotoParameter(id: "sharpenRadius")
                    WorkspacePhotoParameter(id: "sharpenDetail")
                    WorkspacePhotoParameter(id: "sharpenMask")
                    WorkspacePhotoParameter(id: "denoise")
                    WorkspacePhotoParameter(id: "denoiseColor")
                    WorkspacePhotoParameter(id: "grain")
                    WorkspacePhotoParameter(id: "grainSize")
                    SliderRow(label: "颗粒粗糙度", value: Binding(
                        get: { s.params.grainRoughness },
                        set: { s.set(\.grainRoughness, $0) }
                    ), range: 0...1, defaultValue: 0.5, decimals: 2, step: 0.05, parameterID: "grainRoughness") { s.endEdit() }
                    Divider().padding(.vertical, 4)
                    NeuralDenoiseControls()
                    Divider().padding(.vertical, 4)
                    RetouchPane()
                }

                GroupBox(title: "人像") {
                    PortraitPane()
                }

                GroupBox(title: "效果") {
                    WorkspacePhotoParameter(id: "vignette")
                    WorkspacePhotoParameter(id: "vignetteStart")
                    Divider().padding(.vertical, 2)
                    WorkspacePhotoParameter(id: "halation")
                    if s.params.halation > 0 {
                        WorkspacePhotoParameter(id: "halationThreshold")
                        WorkspacePhotoParameter(id: "halationRadius")
                    }
                }

                GroupBox(title: "焦外散景") {
                    WorkspacePhotoParameter(id: "bokehAmount")
                    BokehAdvancedControls()
                }

                GroupBox(title: "镜头校正") {
                    LensCorrectionPane()
                    WorkspacePhotoParameter(id: "caAmount")
                    Text(L10n.tr("横向色差：R/B 通道反向微缩放（正=收红边）"))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    WorkspacePhotoParameter(id: "purpleFringe")
                    Text(L10n.tr("抑制高亮度区域的蓝紫镶边（向灰度收敛）"))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                GroupBox(title: "校准") {
                    InspectorSubCard {
                        RAWProfilePane()
                    }
                    .padding(.bottom, 6)
                    InspectorSubCard(title: "RGB 原色校准") {
                        CalibrationPane()
                    }
                }

                GroupBox(title: "胶片 CLUT") {
                    InspectorSubCard {
                        FilmPrintPane()
                    }
                    .padding(.bottom, 6)
                    ClutPicker()
                    WorkspacePhotoParameter(id: "clutStrength")
                    if !s.params.clutName.isEmpty {
                        Toggle(L10n.tr("高光宽容度保护"), isOn: Binding(
                            get: { s.params.clutHighlightProtect },
                            set: { s.set(\.clutHighlightProtect, $0); s.endEdit() }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(.system(size: 11))
                        .help(L10n.tr("进入 .cube / HALD LUT 前平滑压缩 >1.0 线性高光，避免 RAW 亮部截断发死"))
                    }
                }

                GroupBox(title: "变换与裁剪") {
                    VStack(alignment: .leading, spacing: 8) {
                        // 1. 画布裁剪入口 + 90° 旋转 / 翻转 / 复位
                        HStack(spacing: 4) {
                            Button { s.toggleCropMode() } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "crop")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Text(L10n.tr(s.cropMode ? "完成裁剪" : "裁剪画面"))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                            }
                            .controlSize(.mini)
                            .buttonStyle(WorkspaceButtonStyle(prominent: s.cropMode))
                            .help(L10n.tr("进入画布裁剪模式（R）：拖角/边裁剪、外区旋转、拉线找平"))

                            Spacer(minLength: 2)

                            Button { s.rotateBy90(clockwise: false) } label: {
                                Image(systemName: "rotate.left").font(.system(size: 10.5))
                            }
                            .controlSize(.mini)
                            .help(L10n.tr("逆时针旋转 90°"))

                            Button { s.rotateBy90(clockwise: true) } label: {
                                Image(systemName: "rotate.right").font(.system(size: 10.5))
                            }
                            .controlSize(.mini)
                            .help(L10n.tr("顺时针旋转 90°"))

                            Button { s.flipHorizontal() } label: {
                                Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right").font(.system(size: 10.5))
                            }
                            .controlSize(.mini)
                            .help(L10n.tr("水平翻转"))
                        }

                        // 2. 画幅比例预设与方向/锁定控制（替代旧版 4 个小数坐标滑杆）
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 4) {
                                Text(L10n.tr("画幅比例"))
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                                Spacer(minLength: 2)
                                Button {
                                    s.flipCropAspect()
                                } label: {
                                    Image(systemName: "rectangle.portrait.rotate")
                                        .font(.system(size: 10.5))
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                                .padding(3)
                                .help(L10n.tr("切换横竖构图比例"))

                                Button {
                                    if s.cropAspectLocked {
                                        s.cropAspectLocked = false
                                    } else {
                                        let full = s.rotatedCanvasSize()
                                        let curRatio = max(0.1, (s.params.cropW * Double(full.width)) / max(1.0, s.params.cropH * Double(full.height)))
                                        s.cropLockedRatio = s.cropLockedRatio ?? curRatio
                                        s.cropAspectLocked = true
                                    }
                                } label: {
                                    Image(systemName: s.cropAspectLocked ? "lock.fill" : "lock.open")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(s.cropAspectLocked ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                                }
                                .buttonStyle(WorkspacePlainButtonStyle())
                                .padding(3)
                                .help(L10n.tr(s.cropAspectLocked ? "已锁定画幅比例，拖动角点保持比例" : "未锁定比例，可自由改变画幅"))
                            }

                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 46), spacing: 4)], spacing: 4) {
                                ForEach(AppState.CropAspectPreset.allCases) { preset in
                                    if preset == .custom {
                                        let selected = s.cropPreset == .custom && s.cropAspectLocked
                                        Button {
                                            showCustomCropPopover.toggle()
                                        } label: {
                                            Text(L10n.tr(selected ? s.cropCustomRatioLabel : preset.rawValue))
                                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 3.5)
                                                .foregroundStyle(WorkspaceTokens.primaryText)
                                                .workspaceGlassChip(selected: selected, capsule: false, compact: true, cornerRadius: 6)
                                        }
                                        .buttonStyle(WorkspacePlainButtonStyle())
                                        .help(L10n.tr("输入或选择自定义宽高比（如 21:9）"))
                                        .popover(isPresented: $showCustomCropPopover, arrowEdge: .leading) {
                                            CustomCropAspectPopover(isPresented: $showCustomCropPopover)
                                                .environmentObject(s)
                                                .workspacePopoverSurface()
                                        }
                                    } else {
                                        let selected = s.cropPreset == preset && (preset == .free ? !s.cropAspectLocked : true)
                                        Button {
                                            s.selectCropPreset(preset)
                                        } label: {
                                            Text(L10n.tr(preset.rawValue))
                                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 3.5)
                                                .foregroundStyle(WorkspaceTokens.primaryText)
                                                .workspaceGlassChip(selected: selected, capsule: false, compact: true, cornerRadius: 6)
                                        }
                                        .buttonStyle(WorkspacePlainButtonStyle())
                                    }
                                }
                            }

                            if s.params.cropX > 0.001 || s.params.cropY > 0.001 || s.params.cropW < 0.999 || s.params.cropH < 0.999 {
                                let px = s.currentCroppedPixelSize()
                                HStack(spacing: 6) {
                                    Image(systemName: "aspectratio")
                                        .font(.system(size: 10))
                                        .foregroundStyle(WorkspaceTokens.accent)
                                    Text("\(Int(px.width)) × \(Int(px.height)) px")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(WorkspaceTokens.secondaryText)
                                    Spacer(minLength: 0)
                                    Button(L10n.tr("恢复全幅")) {
                                        s.parameterEdits.finishCurrent()
                                        s.set(\.cropX, 0); s.set(\.cropY, 0)
                                        s.set(\.cropW, 1); s.set(\.cropH, 1)
                                        s.syncDefaultOriginalCropLock()
                                        s.endEdit()
                                    }
                                    .controlSize(.mini)
                                }
                            }
                        }

                        Divider().padding(.vertical, 1)

                        // 3. 精密滑动水平刻度尺 + 拉线找平 + 自动水平
                        LevelRulerControl(compact: false)

                        Divider().padding(.vertical, 1)

                        // 4. Guided Upright（2–4 条参考线透视校正）与自动透视
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Button {
                                    s.guidedUprightActive.toggle()
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "skew")
                                        Text(L10n.tr(s.guidedUprightActive ? "完成参考线" : "参考线透视"))
                                    }
                                    .font(.system(size: 11, weight: .medium))
                                }
                                .controlSize(.small)
                                .buttonStyle(WorkspaceButtonStyle(prominent: s.guidedUprightActive))
                                .disabled(s.source == nil || s.cropMode)
                                .help(L10n.tr("在画布沿建筑竖线或横线画 2–4 条参考线，精确拉直透视"))

                                if !s.params.uprightGuides.isEmpty {
                                    Text(L10n.tr("已画 \(s.params.uprightGuides.count)/4"))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 0)
                                    Button(L10n.tr("清除")) {
                                        s.set(\.uprightGuides, [])
                                        s.endEdit()
                                    }
                                    .controlSize(.small)
                                }
                            }
                            if !s.params.uprightGuides.isEmpty || s.guidedUprightActive {
                                Toggle(L10n.tr("自动去黑边（内接裁切）"),
                                       isOn: Binding(get: { s.params.uprightConstrainCrop },
                                                     set: { s.set(\.uprightConstrainCrop, $0); s.endEdit() }))
                                    .font(.system(size: 10.5))
                            }
                        }
                        Divider().padding(.vertical, 1)
                        Toggle(L10n.tr("自动透视（Vision 检测画面内四边形）"),
                               isOn: Binding(get: { s.params.perspectiveAuto },
                                             set: { s.set(\.perspectiveAuto, $0); s.endEdit() }))
                            .font(.system(size: 11))
                            .disabled(s.params.uprightGuides.count >= 2)
                        if !s.params.perspectiveAuto && s.params.uprightGuides.count < 2 {
                            WorkspacePhotoParameter(id: "perspectiveV")
                            WorkspacePhotoParameter(id: "perspectiveH")
                        } else if s.params.uprightGuides.count >= 2 {
                            Text(L10n.tr("当前由 Guided Upright 参考线接管透视；清除参考线后可恢复手动/自动滑块"))
                                .font(.system(size: 9.5)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(L10n.tr("已按画面内检测到的四边形自动校正；手动滑块仅在关闭自动时生效"))
                                .font(.system(size: 9.5)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }

                GroupBox(title: "局部调整（蒙版）") {
                    MaskPane()
                }
            }
            .environment(\.inspectorCategory, category)
            .disabled(s.source == nil)
            .padding(.bottom, 16)
            .frame(width: viewport.size.width, alignment: .leading)
        }
        .onChange(of: s.parameterScrollRevision) { _, _ in
            guard let target = s.parameterScrollTargetID else { return }
                DispatchQueue.main.async {
                    withAnimation(WorkspaceMotion.scroll(options: glassOptions)) {
                        scrollProxy.scrollTo(target, anchor: .center)
                    }
                }
        }
        }
        }
        
        }
        .environmentObject(ui)
        .background(transparent ? Color.clear : StudioStyle.panel)
        .onChange(of: s.cropMode) { _, active in if active { s.parameterEdits.finishCurrent(); ui.category = .geometry } }
        .onChange(of: s.selectedMask) { _, id in if id != nil { s.parameterEdits.finishCurrent(); ui.category = .masks } }
        .alert(L10n.tr("恢复所有默认参数？"), isPresented: $confirmReset) {
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("恢复默认"), role: .destructive) {
                s.selectedMask = nil
                s.autoSolution = nil; s.neuralAutoTarget = nil; s.autoScene = nil; s.neuralAutoStyle = nil
                s.commit(EditParams())
            }
        } message: { Text(L10n.tr("此操作可撤销，原始照片不会改变。")) }
    }
}

// MARK: - 曲线（色调 / 亮度 / 单通道）
struct CurvePane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @EnvironmentObject private var ui: WorkspaceInspectorState
    private var mode: Int { ui.curveChannel }
    @State private var showExpanded = false

    private let names = ["色调", "亮度", "R", "G", "B"]
    private var colors: [Color] {
        [WorkspaceTokens.accent, WorkspaceTokens.primaryText, WorkspaceTokens.channelRed,
         WorkspaceTokens.channelGreen, WorkspaceTokens.channelBlue]
    }
    private var hints: [String] {
        ["RGB 合成曲线，三通道共用一条",
         "只动明暗，色调与饱和度基本不动（调曝光感最顺）",
         "红通道，往下压加青、往上提加红",
         "绿通道，往下压加洋红、往上提加绿",
         "蓝通道，往下压加黄、往上提加蓝"]
    }

    private func keyPath(_ i: Int) -> WritableKeyPath<EditParams, ToneCurve> {
        switch i {
        case 1: return \.lumaCurve
        case 2: return \.curveR
        case 3: return \.curveG
        case 4: return \.curveB
        default: return \.curve
        }
    }

    private var channelBinding: Binding<Int> {
        Binding(
            get: { mode },
            set: {
                s.parameterEdits.finishCurrent()
                ui.curveChannel = $0
            }
        )
    }

    private func channelTitle(_ i: Int) -> String {
        if L10n.isEnglish {
            if i == 0 { return "RGB" }
            if i == 1 { return "Luma" }
        }
        return names[i]
    }

    @State private var curveReadout: String? = nil

    private func channelModified(_ i: Int) -> Bool {
        let curve = s.params[keyPath: keyPath(i)]
        return curve != ToneCurve()
    }

    private func channelHistogram(_ i: Int) -> [Int] {
        switch i {
        case 2: return s.hist.r
        case 3: return s.hist.g
        case 4: return s.hist.b
        default: return s.hist.l
        }
    }

    var body: some View {
        VStack(spacing: 4) {
            WorkspaceGlassSegmentedControl(
                selection: channelBinding,
                options: Array(0..<5)
            ) { i in
                HStack(spacing: 2.5) {
                    Text(channelTitle(i))
                        .font(.system(size: 10.5))
                    if channelModified(i) {
                        Circle().fill(colors[i]).frame(width: 4, height: 4)
                    }
                }
                .help(L10n.tr(names[i]))
                .accessibilityLabel(L10n.tr(names[i]))
            }
            .controlSize(.mini)
            .accessibilityLabel(L10n.tr("曲线通道"))

            CurveEditor(points: Binding(
                get: { s.params[keyPath: keyPath(mode)].points },
                set: { s.set(keyPath(mode), ToneCurve(points: $0)) }),
                color: colors[mode],
                histogram: channelHistogram(mode),
                onReadout: { curveReadout = $0 }) { s.endEdit() }
                .frame(height: 200)

            HStack {
                Text(curveReadout ?? L10n.tr("输入 → 输出"))
                    .workspaceNumericFont(size: 10.5, monospaced: true)
                    .foregroundStyle(curveReadout != nil ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr("展开曲线…")) { s.parameterEdits.finishCurrent(); showExpanded = true }.controlSize(.small)
                    .popover(isPresented:$showExpanded) {
                        VStack(spacing:12) {
                            HStack {
                                Text(L10n.tr("曲线 · \(names[mode])")).font(.headline)
                                Spacer()
                                Button(L10n.tr("复位当前通道")) { s.parameterEdits.invalidate(); s.set(keyPath(mode), ToneCurve()); s.endEdit() }
                                    .controlSize(.small)
                                Button(L10n.tr("完成")) { s.parameterEdits.finishCurrent(); showExpanded = false }
                                    .keyboardShortcut(.cancelAction)
                            }
                            CurveEditor(points:Binding(get:{s.params[keyPath:keyPath(mode)].points},set:{s.set(keyPath(mode),ToneCurve(points:$0))}),color:colors[mode],histogram:channelHistogram(mode)) { s.endEdit() }
                                .frame(width:320,height:320)
                        }.padding(16).environmentObject(s).workspacePopoverSurface()
                    }
            }.padding(.vertical,5)
            SliderRow(label: "曲线高光", value: Binding(
                get: { s.params.parametricCurve.highlights },
                set: { var c = s.params.parametricCurve; c.highlights = $0; s.set(\.parametricCurve, c) }
            ), range: -100...100, defaultValue: 0, parameterID: "parametricHighlights", trackStyle: .luma) { s.endEdit() }
            SliderRow(label: "曲线亮色调", value: Binding(
                get: { s.params.parametricCurve.lights },
                set: { var c = s.params.parametricCurve; c.lights = $0; s.set(\.parametricCurve, c) }
            ), range: -100...100, defaultValue: 0, parameterID: "parametricLights", trackStyle: .luma) { s.endEdit() }
            SliderRow(label: "曲线暗色调", value: Binding(
                get: { s.params.parametricCurve.darks },
                set: { var c = s.params.parametricCurve; c.darks = $0; s.set(\.parametricCurve, c) }
            ), range: -100...100, defaultValue: 0, parameterID: "parametricDarks", trackStyle: .luma) { s.endEdit() }
            SliderRow(label: "曲线阴影", value: Binding(
                get: { s.params.parametricCurve.shadows },
                set: { var c = s.params.parametricCurve; c.shadows = $0; s.set(\.parametricCurve, c) }
            ), range: -100...100, defaultValue: 0, parameterID: "parametricShadows", trackStyle: .luma) { s.endEdit() }
            WorkspacePhotoParameter(id: "refineSat")
            Text(L10n.tr("Refine Sat：曲线改完调子后把饱和度拉回来（只改明暗不改颜色浓淡）"))
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 2)

            HStack(spacing: 6) {
                Button(L10n.tr("复位当前通道")) { s.parameterEdits.invalidate(); s.set(keyPath(mode), ToneCurve()); s.endEdit() }
                    .controlSize(.small)
                Text(L10n.tr("单击空白加点 · 拖动任意移动 · 双击点删除"))
                    .font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
            }
            Text(L10n.tr(hints[mode]))
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 曲线编辑器（正方形、控制点自由拖，像 Lightroom）
struct CurveEditor: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @Binding var points: [[Double]]
    var color: Color = WorkspaceTokens.accent
    var histogram: [Int] = []
    var onReadout: ((String?) -> Void)? = nil
    var onEnd: () -> Void
    @State private var dragIndex: Int?
    @EnvironmentObject private var s: AppState
    @State private var editToken: ParameterEditCoordinator.Token?

    /// 绘图区内边距：让四角的控制点圆圈不被切掉
    private let inset: CGFloat = 7

    var body: some View {
        GeometryReader { geo in
            // 整个编辑器就是一个固定边长的正方形坐标系：
            // 底板、网格、对角参考线、曲线、控制点全部用它，不允许各算各的
            // （之前底板只加了 frame 被对齐到左边，曲线却按居中偏移算，整条线右偏了 30pt）
            let side = max(min(geo.size.width, geo.size.height), 40)
            let plot = max(side - inset * 2, 10)
            let curve = ToneCurve(points: points)
            ZStack(alignment: .topLeading) {
                // 底板
                RoundedRectangle(cornerRadius:8, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
                    .overlay(RoundedRectangle(cornerRadius:8, style: .continuous).stroke(WorkspaceTokens.hairline, lineWidth: 0.6).allowsHitTesting(false))
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture(count: 2).onEnded { v in
                        let p = norm(v.location, plot: plot)
                        // 双击已有点 = 删掉它
                        if let i = nearestPoint(to: p, plot: plot),
                           i != 0, i != points.count - 1 {
                            var pts = points; pts.remove(at: i); points = pts; onEnd()
                        }
                    })
                    .gesture(SpatialTapGesture(count: 1).onEnded { v in
                        let p = norm(v.location, plot: plot)
                        guard p[0] >= 0, p[0] <= 1, p[1] >= 0, p[1] <= 1 else { return }
                        guard nearestPoint(to: p, plot: plot) == nil else { return }
                        var pts = points
                        pts.append(p)
                        points = ToneCurve.sanitize(pts)
                        onEnd()
                    })

                // 背景直方图
                if histogram.count > 4 {
                    Canvas { ctx, size in
                        let hi = histogram.count - 3
                        var maxV = 1
                        for idx in 2...hi { maxV = max(maxV, histogram[idx]) }
                        var p = Path()
                        for idx in 0..<histogram.count {
                            let x = inset + CGFloat(idx) / CGFloat(max(1, histogram.count - 1)) * plot
                            let h = min(1.0, CGFloat(histogram[idx]) / CGFloat(maxV)) * plot * 0.85
                            let y = inset + plot - h
                            if idx == 0 { p.move(to: CGPoint(x: x, y: inset + plot)) }
                            p.addLine(to: CGPoint(x: x, y: y))
                        }
                        p.addLine(to: CGPoint(x: inset + plot, y: inset + plot))
                        p.closeSubpath()
                        ctx.fill(p, with: .color(WorkspaceTokens.secondaryText.opacity(0.14)))
                    }
                    .allowsHitTesting(false)
                }

                // 网格 + 对角参考线
                Path { p in
                    for i in 1..<4 {
                        let v = inset + CGFloat(i) / 4 * plot
                        p.move(to: CGPoint(x: v, y: inset)); p.addLine(to: CGPoint(x: v, y: inset + plot))
                        p.move(to: CGPoint(x: inset, y: v)); p.addLine(to: CGPoint(x: inset + plot, y: v))
                    }
                    p.move(to: CGPoint(x: inset, y: inset + plot))
                    p.addLine(to: CGPoint(x: inset + plot, y: inset))
                }
                .stroke(WorkspaceTokens.secondaryText.opacity(0.20), lineWidth: 0.5)

                // 曲线本体
                Path { path in
                    let steps = 180
                    for i in 0...steps {
                        let x = Double(i) / Double(steps)
                        let y = curve.value(at: x)
                        let pt = CGPoint(x: inset + CGFloat(x) * plot,
                                         y: inset + CGFloat(1 - y) * plot)
                        if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
                    }
                }
                .stroke(color, lineWidth: 1.8)

                // 控制点
                ForEach(points.indices, id: \.self) { i in
                    Circle()
                        .fill(dragIndex == i ? color : WorkspaceTokens.readoutColor)
                        .overlay(Circle().stroke(color, lineWidth: 1.2))
                        .frame(width: dragIndex == i ? 14 : 11, height: dragIndex == i ? 14 : 11)
                        .position(x: inset + CGFloat(points[i][0]) * plot,
                                  y: inset + CGFloat(1 - points[i][1]) * plot)
                        .accessibilityElement(children:.ignore)
                        .accessibilityLabel(L10n.tr("曲线控制点 \(i+1)"))
                        .accessibilityValue(String(format:L10n.tr("输入 %.2f，输出 %.2f"),points[i][0],points[i][1]))
                        .accessibilityAdjustableAction { direction in
                            s.parameterEdits.finishCurrent()
                            var next = points; next[i][1] = min(max(next[i][1] + (direction == .increment ? 0.01 : -0.01),0),1); points = next; onEnd()
                        }
                        .contextMenu {
                            Button(L10n.tr("删除该控制点")) {
                                guard i != 0, i != points.count - 1 else { return }
                                var pts = points; pts.remove(at: i); points = pts; onEnd()
                            }
                            .disabled(i == 0 || i == points.count - 1)
                        }
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace:.named("curvePlot"))
                            .onChanged { v in
                                if editToken == nil { editToken = s.parameterEdits.beginInteractive() }
                                guard s.parameterEdits.valid(editToken) else { return }
                                dragIndex = i
                                var pts = points
                                var x = Double((v.location.x - inset) / plot)
                                var y = Double(1 - (v.location.y - inset) / plot)
                                x = min(max(x, 0), 1); y = min(max(y, 0), 1)
                                // 首尾点只锁 x，中间点不许越过左右邻居，保证曲线是函数
                                if i == 0 { x = 0 }
                                else if i == points.count - 1 { x = 1 }
                                else {
                                    let lo = pts[i - 1][0] + 0.004
                                    let hi = pts[i + 1][0] - 0.004
                                    x = min(max(x, lo), hi)
                                }
                                pts[i] = [x, y]
                                points = pts
                                onReadout?(String(format: "In %d → Out %d", Int((x * 255).rounded()), Int((y * 255).rounded())))
                            }
                            .onEnded { _ in
                                dragIndex = nil
                                onReadout?(nil)
                                if s.parameterEdits.complete(editToken) { onEnd() }; editToken = nil
                            })
                }
            }
            .coordinateSpace(name:"curvePlot")
            .frame(width: side, height: side, alignment: .topLeading)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 屏幕坐标 → 归一化曲线坐标（y 向上）
    private func norm(_ loc: CGPoint, plot: CGFloat) -> [Double] {
        [Double((loc.x - inset) / max(plot, 1)), Double(1 - (loc.y - inset) / max(plot, 1))]
    }

    /// 命中检测：离控制点小于 14pt 视为点到它了
    private func nearestPoint(to p: [Double], plot: CGFloat) -> Int? {
        let tol = 14.0 / Double(max(plot, 1))
        var best: Int?
        var bestD = tol
        for (i, q) in points.enumerated() {
            let d = ((q[0] - p[0]) * (q[0] - p[0]) + (q[1] - p[1]) * (q[1] - p[1])).squareRoot()
            if d < bestD { bestD = d; best = i }
        }
        return best
    }
}

// MARK: - 颜色分级（LR 式色轮：一次一个大球，三个圆点切换）
struct ColorGradePane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @EnvironmentObject private var ui: WorkspaceInspectorState
    private var band: Int { ui.gradeBand }
    @State private var showExpanded = false

    private let names = ["阴影", "中间调", "高光", "全局"]
    private func keyPath(_ i: Int) -> WritableKeyPath<EditParams, ColorGrade> {
        switch i {
        case 0: return \.gradeShadow
        case 2: return \.gradeHigh
        case 3: return \.gradeGlobal
        default: return \.gradeMid
        }
    }

    private var gradeBandBinding: Binding<Int> {
        Binding(
            get: { band },
            set: {
                s.parameterEdits.finishCurrent()
                ui.gradeBand = $0
            }
        )
    }

    var body: some View {
        VStack(spacing: 8) {
            WorkspaceGlassSegmentedControl(
                selection: gradeBandBinding,
                options: Array(0..<4)
            ) { i in
                HStack(spacing: 3) {
                    Circle()
                        .fill(dotColor(i))
                        .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 0.4))
                        .frame(width: 7, height: 7)
                    Text(L10n.tr(names[i]))
                        .font(.system(size: 10.5))
                }
                .accessibilityLabel(L10n.tr(names[i]))
            }
            .controlSize(.mini)

            // 大色轮：拖到哪就是哪个色相/饱和度，双击复位
            GradeWheel(grade: Binding(
                get: { s.params[keyPath: keyPath(band)] },
                set: { s.set(keyPath(band), $0) })) { s.endEdit() }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: 176)
            HStack(spacing: 6) {
                Button(L10n.tr("复位当前色轮")) { s.parameterEdits.invalidate(); s.set(keyPath(band), ColorGrade()); s.endEdit() }
                    .controlSize(.small)
                Spacer()
                Button(L10n.tr("展开色轮…")) { s.parameterEdits.finishCurrent(); showExpanded = true }.controlSize(.small)
                    .popover(isPresented:$showExpanded) {
                        VStack(spacing:12) {
                            HStack {
                                Text(L10n.tr("颜色分级 · \(names[band])")).font(.headline)
                                Spacer()
                                Button(L10n.tr("复位当前色轮")) { s.parameterEdits.invalidate(); s.set(keyPath(band), ColorGrade()); s.endEdit() }
                                    .controlSize(.small)
                                Button(L10n.tr("完成")) { s.parameterEdits.finishCurrent(); showExpanded = false }
                                    .keyboardShortcut(.cancelAction)
                            }
                            GradeWheel(grade:Binding(get:{s.params[keyPath:keyPath(band)]},set:{s.set(keyPath(band),$0)})) { s.endEdit() }.frame(width:280,height:280)
                        }.padding(16).environmentObject(s).workspacePopoverSurface()
                    }
            }

            SliderRow(label:"色相",value:Binding(get:{s.params[keyPath:keyPath(band)].hue},set:{var g = s.params[keyPath:keyPath(band)]; g.hue = $0; s.set(keyPath(band),g)}),range:0...360,unit:"°",parameterID:"gradeActiveHue",trackStyle:.hueSpectrum) { s.endEdit() }
            SliderRow(label:"饱和度",value:Binding(get:{s.params[keyPath:keyPath(band)].sat},set:{var g = s.params[keyPath:keyPath(band)]; g.sat = $0; s.set(keyPath(band),g)}),range:0...100,parameterID:"gradeActiveSat",trackStyle:.saturation) { s.endEdit() }
            SliderRow(label: "明亮", value: Binding(
                get: { s.params[keyPath: keyPath(band)].lum },
                set: { var g = s.params[keyPath: keyPath(band)]; g.lum = $0; s.set(keyPath(band), g) }),
                range: -100...100, parameterID: "gradeActiveLum", trackStyle: .luma) { s.endEdit() }

            WorkspaceHairlineDivider().padding(.vertical, 2)
            WorkspacePhotoParameter(id: "gradeBlend")
            WorkspacePhotoParameter(id: "gradeBalance")
            Text(L10n.tr("混合 50 = 标准量，0 不上色；平衡决定三档分界往哪边挪"))
                .font(.system(size: 10.5)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func dotColor(_ i: Int) -> Color {
        let g = s.params[keyPath: keyPath(i)]
        guard g.sat > 0 else { return WorkspaceTokens.secondaryText.opacity(0.45) }
        return Color(hue: (g.hue.truncatingRemainder(dividingBy: 360)) / 360,
                     saturation: max(g.sat / 100, 0.15), brightness: 0.90)
    }
}

/// LR 式色轮：色相沿圆周、饱和度沿半径（外圈最浓，圆心中性柔灰）
struct GradeWheel: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @Binding var grade: ColorGrade
    var onEnd: () -> Void
    @State private var dragging = false
    @EnvironmentObject private var s: AppState
    @Environment(\.colorScheme) private var colorScheme
    @State private var editToken: ParameterEditCoordinator.Token?

    private let hueColors: [Color] = (0..<121).map {
        Color(hue: Double($0) / 120, saturation: 0.92, brightness: 0.92)
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let r = side / 2
            let center = CGPoint(x: r, y: r)
            let dot = dotPosition(radius: r)
            let centerTone = colorScheme == .dark ? Color(white: 0.22) : Color(white: 0.86)
            ZStack {
                Circle()
                    .fill(AngularGradient(colors: hueColors, center: .center,
                                          startAngle: .degrees(-90), endAngle: .degrees(270)))
                    .overlay(Circle().fill(RadialGradient(colors: [centerTone, centerTone.opacity(0)],
                                                          center: .center, startRadius: 0, endRadius: r)))
                    .overlay(Circle().stroke(WorkspaceTokens.hairline, lineWidth: 1))

                // 圆心到当前取色点的径向引导线
                if grade.sat > 0.5 {
                    Path { p in
                        p.move(to: center)
                        p.addLine(to: dot)
                    }
                    .stroke(WorkspaceTokens.primaryText.opacity(0.45), lineWidth: 1)
                    .allowsHitTesting(false)
                }

                // 高对比中心十字准星
                Path { p in
                    p.move(to: CGPoint(x: center.x - 5, y: center.y))
                    p.addLine(to: CGPoint(x: center.x + 5, y: center.y))
                    p.move(to: CGPoint(x: center.x, y: center.y - 5))
                    p.addLine(to: CGPoint(x: center.x, y: center.y + 5))
                }
                .stroke(WorkspaceTokens.primaryText.opacity(0.55), lineWidth: 1)
                .allowsHitTesting(false)

                // 当前选色点
                Circle()
                    .fill(colorScheme == .dark ? Color(white: 0.96) : Color.white)
                    .frame(width: dragging ? 15 : 12, height: dragging ? 15 : 12)
                    .overlay(Circle().stroke(dragging ? WorkspaceTokens.accent : Color.black.opacity(0.55), lineWidth: dragging ? 1.8 : 1.1))
                    .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
                    .position(dot)
                    .allowsHitTesting(false)
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    if editToken == nil { editToken = s.parameterEdits.beginInteractive() }
                    guard s.parameterEdits.valid(editToken) else { return }
                    dragging = true
                    let flags = NSEvent.modifierFlags
                    let dx = Double(v.location.x - center.x)
                    let dy = Double(v.location.y - center.y)
                    let dist = (dx * dx + dy * dy).squareRoot()
                    let scale = flags.contains(.option) ? 0.35 : 1.0
                    let sat = min((dist / Double(r)) * scale + (flags.contains(.option) ? grade.sat / 100 * (1 - scale) : 0), 1) * 100
                    var hue = atan2(dx, -dy) * 180 / .pi
                    if hue < 0 { hue += 360 }
                    var next = grade
                    if !flags.contains(.shift) || grade.sat < 1 { next.hue = hue }
                    next.sat = sat
                    grade = next
                }
                .onEnded { _ in dragging = false; if s.parameterEdits.complete(editToken) { onEnd() }; editToken = nil })
            .onTapGesture(count: 2) { s.parameterEdits.invalidate(); grade = ColorGrade(); onEnd() }
        }
    }

    private func dotPosition(radius: CGFloat) -> CGPoint {
        let rad = CGFloat(grade.sat / 100) * radius * 0.98
        let a = CGFloat(grade.hue) * .pi / 180
        return CGPoint(x: radius + rad * sin(a), y: radius - rad * cos(a))
    }
}

// MARK: - 校准（改 RGB 三原色的原色）
struct CalibrationPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @EnvironmentObject private var ui: WorkspaceInspectorState
    private var band: Int { ui.calibrationBand }

    private let names = ["红原色", "绿原色", "蓝原色"]
    private func keyPath(_ i: Int) -> WritableKeyPath<EditParams, PrimaryAdj> {
        switch i { case 1: return \.primGreen; case 2: return \.primBlue; default: return \.primRed }
    }

    private var bandBinding: Binding<Int> {
        Binding(
            get: { band },
            set: {
                s.parameterEdits.finishCurrent()
                ui.calibrationBand = $0
            }
        )
    }

    var body: some View {
        VStack(spacing: 4) {
            WorkspaceGlassSegmentedControl(
                selection: bandBinding,
                options: Array(0..<3)
            ) { i in
                Text(L10n.tr(names[i]))
                    .font(.system(size: 10.5))
            }
            .controlSize(.mini)
            .accessibilityLabel(L10n.tr("校准原色"))
            SliderRow(label: "色相", value: Binding(
                get: { s.params[keyPath: keyPath(band)].hue },
                set: { var v = s.params[keyPath: keyPath(band)]; v.hue = $0; s.set(keyPath(band), v) }),
                range: -100...100, parameterID: "calibPrimaryHue", trackStyle: .hueSpectrum) { s.endEdit() }
            SliderRow(label: "饱和", value: Binding(
                get: { s.params[keyPath: keyPath(band)].sat },
                set: { var v = s.params[keyPath: keyPath(band)]; v.sat = $0; s.set(keyPath(band), v) }),
                range: -100...100, parameterID: "calibPrimarySat", trackStyle: .saturation) { s.endEdit() }
            WorkspaceHairlineDivider().padding(.vertical, 2)
            WorkspacePhotoParameter(id: "calibShadowTint", trackStyle: .tint)
            HStack(spacing: 6) {
                Text(L10n.tr("正值偏绿 · 负值偏洋红")).font(.system(size: 10.5)).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("复位三原色")) {
                    s.parameterEdits.invalidate()
                    s.set(\.primRed, PrimaryAdj()); s.set(\.primGreen, PrimaryAdj())
                    s.set(\.primBlue, PrimaryAdj()); s.set(\.calibShadowTint, 0); s.endEdit()
                }
                .controlSize(.small)
            }
        }
    }
}

// MARK: - HSL
struct HSLPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @EnvironmentObject private var ui: WorkspaceInspectorState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var band: Int { ui.hslBand }
    private func swatchColor(_ index: Int) -> Color {
        let rgb = HSLMix.swatchRGBs[index]
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ForEach(0..<8, id: \.self) { i in
                    let active = (band == i)
                    let modified = !s.params.hsl[i].isNeutral
                    let c = swatchColor(i)
                    Button {
                        s.parameterEdits.finishCurrent()
                        ui.hslBand = i
                    } label: {
                        VStack(spacing: 3) {
                            ZStack {
                                if active {
                                    Circle()
                                        .stroke(WorkspaceTokens.primaryText, lineWidth: 1.5)
                                        .frame(width: 22, height: 22)
                                }
                                Circle()
                                    .fill(c)
                                    .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 0.6))
                                    .frame(width: 16, height: 16)
                                    .scaleEffect(active && !reduceMotion ? 1.06 : 1.0)
                            }
                            .frame(width: 22, height: 22)
                            Circle()
                                .fill(modified ? WorkspaceTokens.accent : Color.clear)
                                .frame(width: 3.5, height: 3.5)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .help(L10n.tr(HSLMix.names[i]))
                    .accessibilityLabel(L10n.tr(HSLMix.names[i]))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .id(interfaceLanguage.code)

            HStack(spacing: 6) {
                Circle()
                    .fill(swatchColor(band))
                    .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 0.5))
                    .frame(width: 8, height: 8)
                Text(L10n.tr(HSLMix.names[band]))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                Spacer()
                if !s.params.hsl[band].isNeutral {
                    Button(L10n.tr("重置当前色")) {
                        s.parameterEdits.invalidate()
                        var h = s.params.hsl
                        h[band] = HSLBand()
                        s.set(\.hsl, h)
                        s.endEdit()
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.accent)
                }
            }
            .padding(.horizontal, 2)

            SliderRow(label: "色相", value: Binding(
                get: { s.params.hsl[band].hue },
                set: { var h = s.params.hsl; h[band].hue = $0; s.set(\.hsl, h) }), range: -100...100, parameterID: "hslActiveHue", trackStyle: .hslBandHue(band)) { s.endEdit() }
            SliderRow(label: "饱和", value: Binding(
                get: { s.params.hsl[band].sat },
                set: { var h = s.params.hsl; h[band].sat = $0; s.set(\.hsl, h) }), range: -100...100, parameterID: "hslActiveSat", trackStyle: .hslBandSat(band)) { s.endEdit() }
            SliderRow(label: "明亮", value: Binding(
                get: { s.params.hsl[band].lum },
                set: { var h = s.params.hsl; h[band].lum = $0; s.set(\.hsl, h) }), range: -100...100, parameterID: "hslActiveLum", trackStyle: .hslBandLum(band)) { s.endEdit() }
            Button(L10n.tr("清空 HSL")) { s.parameterEdits.invalidate(); s.set(\.hsl, HSLMix()); s.endEdit() }
                .controlSize(.small)
                .disabled(s.params.hsl.isNeutral)
        }
    }
}

// MARK: - 物理胶片显影控制
struct FilmPrintPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tr("胶片显影"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: 54, alignment: .leading)
                Picker("", selection: Binding(
                    get: { s.params.filmPrintPreset },
                    set: { s.applyFilmPrintPreset($0) }
                )) {
                    ForEach(FilmPrintPreset.allCases, id: \.self) { preset in
                        Text(L10n.tr(preset.label)).tag(preset)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }
            if s.params.filmPrintPreset == .none {
                Text(L10n.tr("物理对数显影 + DIR 抑色 + OKLCH 色域保护"))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                SliderRow(label: "显影强度", value: Binding(
                    get: { s.params.filmPrintStrength },
                    set: { s.set(\.filmPrintStrength, $0) }
                ), range: 0...1, defaultValue: 1.0, decimals: 2, step: 0.01) { s.endEdit() }
                SliderRow(label: "宽容度保护", value: Binding(
                    get: { s.params.filmPrintLatitude },
                    set: { s.set(\.filmPrintLatitude, $0) }
                ), range: -100...100, defaultValue: 0) { s.endEdit() }
                SliderRow(label: "成色剂 DIR", value: Binding(
                    get: { s.params.filmPrintDIR },
                    set: { s.set(\.filmPrintDIR, $0) }
                ), range: -100...100, defaultValue: 0) { s.endEdit() }
                SliderRow(label: "暗部预闪", value: Binding(
                    get: { s.params.filmPrintPreFlash },
                    set: { s.set(\.filmPrintPreFlash, $0) }
                ), range: -100...100, defaultValue: 0) { s.endEdit() }
                SliderRow(label: "滤色暖冷", value: Binding(
                    get: { s.params.filmPrintWarmth },
                    set: { s.set(\.filmPrintWarmth, $0) }
                ), range: -100...100, defaultValue: 0) { s.endEdit() }
            }
        }
    }
}

// MARK: - CLUT 选择
struct ClutPicker: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @EnvironmentObject private var ui: WorkspaceInspectorState
    private var q: String { ui.clutQuery }
    @State private var available: [String] = []
    @State private var scanning = true
    @State private var scanRevision = 0
    @ObservedObject private var install = ExtensionInstallSession.shared
    @State private var installOwner = UUID()
    private var installingLUTs: Bool { install.job == .films }
    private var lutProgressText: String { install.lastJob == .films ? install.message : "" }
    var body: some View {
        VStack(spacing: 4) {
            TextField(L10n.tr("搜索胶片…"), text: $ui.clutQuery).textFieldStyle(WorkspaceTextFieldStyle()).controlSize(.small)
            HStack(spacing: 4) {
                Button(L10n.tr("清除")) { s.applyCLUT("") }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .controlSize(.mini)
                    .disabled(s.params.clutName.isEmpty)
                Button(L10n.tr("导入…")) { importExternalLUTs() }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .controlSize(.mini)
                    .help(L10n.tr("从磁盘导入外部 .cube / HALD LUT 到「我的LUT/已导入」并立即应用"))
                if installingLUTs {
                    Button(L10n.tr("取消")) { install.cancel() }
                        .lineLimit(1)
                        .controlSize(.mini)
                        .disabled(!install.canCancel)
                } else {
                    Button(L10n.tr("精选包")) { install.start(.films, owner: installOwner, state: s) }
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .controlSize(.mini)
                        .disabled(install.busy)
                        .help(L10n.tr("应用内一键下载 34 款精选 sRGB 胶片 LUT（Portra / 富士模拟 / Kodak 2383）"))
                }
                Spacer(minLength: 0)
                Button(L10n.tr("刷新")) { s.cluts.invalidate(); scanRevision &+= 1 }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .controlSize(.mini)
                    .disabled(scanning)
                    .help(L10n.tr("重新扫描 HaldCLUT 目录：往 ~/Documents/RawTherapee/HaldCLUT 里放了新 LUT 后点这里（HALD 的 PNG/TIF 与 .cube 都认）"))
            }
            let all = available
            let trimmedQuery = q.trimmingCharacters(in: .whitespacesAndNewlines)
            let shown = trimmedQuery.isEmpty ? all
                : all.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
            CLUTPopupButton(
                title: s.params.clutName.isEmpty ? L10n.tr("选择胶片…") : s.params.clutName,
                selectedName: s.params.clutName,
                items: shown,
                flatList: !trimmedQuery.isEmpty,
                noneTitle: L10n.tr("无（不使用 LUT）"),
                onSelect: { name in s.applyCLUT(name) },
                onImport: { importExternalLUTs() }
            )
            if scanning { HStack { ProgressView().controlSize(.mini); Text(L10n.tr("正在扫描胶片…")).font(.caption) } }
            if !lutProgressText.isEmpty {
                HStack(spacing: 5) {
                    if installingLUTs { ProgressView().controlSize(.mini) }
                    Text(lutProgressText).font(.system(size: 9.5)).foregroundStyle(WorkspaceTokens.accent).lineLimit(2)
                    Spacer()
                }
            }
            Text(L10n.tr(all.isEmpty ? "暂无胶片 LUT，可点上方「精选包」一键下载或导入本地 LUT" : shown.isEmpty ? "没有匹配的胶片" : "共 \(all.count) 个可用 · 搜索结果 \(shown.count) 个")).font(.system(size: 9.5)).foregroundStyle(.secondary).opacity(scanning ? 0 : 1)
        }
        .onChange(of: installingLUTs) { _, busy in
            if !busy { scanRevision &+= 1 }
        }
        .task(id: scanRevision) {
            scanning = true
            let result = await Task.detached(priority: .utility) { CLUTLibrary.shared.list() }.value
            guard !Task.isCancelled else { return }
            available = result; scanning = false
        }
    }

    private func importExternalLUTs() {
        let panel = NSOpenPanel()
        panel.title = L10n.tr("导入外部 LUT (.cube / HALD)…")
        panel.message = L10n.tr("选择要导入的 3D .cube 或 HALD LUT 文件")
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "cube") ?? .data,
            .png,
            .tiff
        ]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        var lastImported: String?
        do {
            for url in panel.urls {
                lastImported = try s.cluts.importLUT(from: url)
            }
            scanRevision &+= 1
            if let name = lastImported {
                s.applyCLUT(name)
                s.status = L10n.tr("已导入 LUT：\(name)")
            }
        } catch {
            s.workflowError = L10n.tr("导入 LUT 失败：\(error.localizedDescription)")
        }
    }
}

private final class CLUTMenuAnchorBox: ObservableObject {
    weak var view: NSView?
}

private struct CLUTMenuAnchor: NSViewRepresentable {
    let box: CLUTMenuAnchorBox
    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        DispatchQueue.main.async { box.view = v }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { box.view = nsView }
    }
}

private final class CLUTMenuActionTarget: NSObject {
    private let onSelect: (String) -> Void
    private let onImport: (() -> Void)?
    init(onSelect: @escaping (String) -> Void, onImport: (() -> Void)?) {
        self.onSelect = onSelect
        self.onImport = onImport
    }
    @objc func pick(_ sender: NSMenuItem) {
        onSelect((sender.representedObject as? String) ?? "")
    }
    @objc func importExternal(_ sender: NSMenuItem) {
        onImport?()
    }
}

struct CLUTPopupButton: View {
    let title: String
    let selectedName: String
    let items: [String]
    var flatList: Bool = false
    var noneTitle: String = L10n.tr("无")
    let onSelect: (String) -> Void
    var onImport: (() -> Void)? = nil
    var compact: Bool = false
    @StateObject private var anchorBox = CLUTMenuAnchorBox()

    var body: some View {
        Button {
            popUp()
        } label: {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: compact ? 10.5 : 11))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 3 : 4)
            .workspaceGlassChip(selected: !selectedName.isEmpty, capsule: false, compact: compact, cornerRadius: 6)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .accessibilityLabel(title)
        .background(CLUTMenuAnchor(box: anchorBox))
    }

    private func popUp() {
        guard let view = anchorBox.view else { return }
        let target = CLUTMenuActionTarget(onSelect: onSelect, onImport: onImport)
        let menu = Self.buildMenu(
            items: items,
            selectedName: selectedName,
            flatList: flatList,
            noneTitle: noneTitle,
            target: target,
            includeImport: onImport != nil
        )
        withExtendedLifetime(target) {
            _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 2), in: view)
        }
    }

    private final class FolderNode {
        var dirs: [String: FolderNode] = [:]
        var files: [(label: String, fullName: String)] = []
    }

    private static func buildMenu(
        items: [String],
        selectedName: String,
        flatList: Bool,
        noneTitle: String,
        target: CLUTMenuActionTarget,
        includeImport: Bool
    ) -> NSMenu {
        let menu = NSMenu()
        let clearItem = NSMenuItem(title: noneTitle, action: #selector(CLUTMenuActionTarget.pick(_:)), keyEquivalent: "")
        clearItem.target = target
        clearItem.representedObject = "" as NSString
        clearItem.state = selectedName.isEmpty ? .on : .off
        menu.addItem(clearItem)

        if includeImport {
            let imp = NSMenuItem(title: L10n.tr("导入外部 LUT (.cube / HALD)…"),
                                 action: #selector(CLUTMenuActionTarget.importExternal(_:)),
                                 keyEquivalent: "")
            imp.target = target
            if let img = NSImage(systemSymbolName: "folder.badge.plus", accessibilityDescription: nil) {
                imp.image = img.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
            }
            menu.addItem(imp)
        }
        guard !items.isEmpty else { return menu }
        menu.addItem(.separator())

        if flatList {
            for name in items {
                let it = NSMenuItem(title: name, action: #selector(CLUTMenuActionTarget.pick(_:)), keyEquivalent: "")
                it.target = target
                it.representedObject = name as NSString
                it.state = (name == selectedName) ? .on : .off
                menu.addItem(it)
            }
            return menu
        }

        let root = FolderNode()
        for name in items {
            let comps = name.split(separator: "/").map(String.init)
            var node = root
            for dir in comps.dropLast() {
                let next = node.dirs[dir] ?? FolderNode()
                node.dirs[dir] = next
                node = next
            }
            node.files.append((label: comps.last ?? name, fullName: name))
        }

        let priorityOrder = ["常用推荐": 0, "我的LUT": 1]
        func populate(_ node: FolderNode, into parentMenu: NSMenu, topLevel: Bool) -> Bool {
            var containsSelection = false
            let sortedDirs = node.dirs.keys.sorted { a, b in
                if topLevel {
                    let pa = priorityOrder[a] ?? 100
                    let pb = priorityOrder[b] ?? 100
                    if pa != pb { return pa < pb }
                }
                return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
            }
            for dir in sortedDirs {
                guard let child = node.dirs[dir] else { continue }
                let sub = NSMenu(title: dir)
                let childHasSel = populate(child, into: sub, topLevel: false)
                let item = NSMenuItem(title: dir, action: nil, keyEquivalent: "")
                item.submenu = sub
                if childHasSel {
                    item.state = .mixed
                    containsSelection = true
                }
                parentMenu.addItem(item)
            }
            for file in node.files {
                let it = NSMenuItem(title: file.label, action: #selector(CLUTMenuActionTarget.pick(_:)), keyEquivalent: "")
                it.target = target
                it.representedObject = file.fullName as NSString
                if file.fullName == selectedName {
                    it.state = .on
                    containsSelection = true
                }
                parentMenu.addItem(it)
            }
            return containsSelection
        }
        _ = populate(root, into: menu, topLevel: true)
        return menu
    }
}

// MARK: - 蒙版面板
extension MaskKind {
    var icon: String {
        switch self {
        case .linear: return "arrow.up.right"
        case .radial: return "scope"
        case .brush: return "paintbrush"
        case .colorRange: return "eyedropper"
        case .luminanceRange: return "sun.max"
        case .subject: return "lasso"
        case .person: return "person.crop.square"
        case .foreground: return "scissors"
        case .sky: return "cloud.sun"
        case .background: return "rectangle.dashed"
        case .faceSkin: return "face.smiling"
        case .bodySkin: return "figure.arms.open"
        case .eyes: return "eye"
        case .eyebrows: return "eyebrow"
        case .lips: return "mouth"
        case .teeth: return "sparkles"
        case .hair: return "person.crop.circle"
        case .clothes: return "tshirt"
        case .depth: return "square.3.layers.3d"
        }
    }
}

struct MaskAddButton: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    let kind: MaskKind
    var body: some View {
        Button {
            if kind == .brush { s.enterBrushTool() }
            else { s.createMask(kind) }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: kind.icon)
                    .frame(width: 14)
                Text(L10n.tr(kind.label))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.system(size: 10.5, weight: .medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
        }
        .buttonStyle(WorkspaceButtonStyle(selected: s.maskDrawingKind == kind || (kind == .brush && s.pendingBrushCreation)))
        .controlSize(.small)
        .help(L10n.tr(kind.label))
    }
}

struct MaskPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState

    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var renaming = false
    private var maskHint: String {
        guard let id = s.selectedMask,
              let m = s.params.masks.first(where: { $0.id == id }) else {
            return "点上方按钮新建一个蒙版，然后在这里给它单独设参数"
        }
        switch m.kind {
        case .brush: return "已在画笔模式：直接在画布上按住拖动涂抹（一次拖动算一笔）；调「笔刷」改大小、「羽化」改边缘软硬"
        case .linear: return "从「新建蒙版」选择线性渐变后，在画布上拖出三线渐变；拖中心移动，拖端点改宽度，拖旋转柄改变方向"
        case .radial: return "从「新建蒙版」选择径向渐变后，在画布上拖出椭圆；拖中心移动，拖横/竖边缩放，拖旋转柄改变角度，羽化控制内外过渡"
        case .colorRange: return "在画布上按住拖动，取哪点算哪点的颜色；「容差」控制收进来的颜色范围"
        case .luminanceRange: return "在画布上按住拖动取样亮度；也可用下面的上下界滑块手动框定"
        case .subject: return "系统视觉模型算显著性主体（本地跑，不联网），第一次算要等一两秒，结果会缓存"
        case .person: return "系统人物分割（本地跑），自动圈出画面里的人；换图或结果不准时点「重算」"
        case .foreground: return "前景实例抠图（本地跑）：软边 float 蒙版，可直接在导出时选「透明背景抠图」；结果不准点「重算」"
        case .sky: return "AI 天空分割：自动识别天空区域并支持布尔子蒙版加减与 Guided Filter 边缘精修"
        case .background: return "自动反选非前景主体区域，适合独立压暗背景或虚化/冷暖分离"
        case .faceSkin: return "人脸皮肤语义分割（本地 Vision 关键点驱动），适合美肤调色而不影响五官"
        case .bodySkin: return "身体裸露皮肤分割（结合人物轮廓与肤色识别），适合匀称身体肤色"
        case .eyes: return "眼睛与虹膜定位蒙版，适合局部提亮眼神光与清晰度"
        case .eyebrows: return "眉毛轮廓语义分割，适合局部加深立体感与自然修整"
        case .lips: return "嘴唇语义分割，单独调整唇色饱和度或红润度"
        case .teeth: return "牙齿语义分割，配合高饱和压低或曝光微提快速自然亮白"
        case .hair: return "发丝/头顶部语义分割，可开启 Guided Filter 提升发丝过渡精度"
        case .clothes: return "人物服装分割（扣除头脸与裸露皮肤），独立调整衣物颜色与质感"
        case .depth: return "散景深度涂绘：在画布上把想虚化的背景涂白、要清晰的主体留黑；配合「焦外散景」强度使用"
        }
    }
    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Menu {
                    ForEach(MaskKind.allCases,id:\.self) { kind in
                        Button {
                            if kind == .brush { s.enterBrushTool() }
                            else { s.createMask(kind) }
                        } label: { Label(L10n.tr(kind.label),systemImage:kind.icon) }
                    }
                } label: {
                    Label(L10n.tr("新建蒙版"), systemImage: "plus")
                        .workspaceGlassMenuChrome(compact: true)
                }
                .menuStyle(.borderlessButton).fixedSize()
                Spacer()
                Button { s.showMaskOverlay.toggle() } label: { Image(systemName:"square.3.layers.3d") }
                    .buttonStyle(WorkspaceButtonStyle()).accessibilityLabel(L10n.tr("显示或隐藏当前蒙版")).help(L10n.tr("显示或隐藏当前蒙版")).disabled(s.selectedMask == nil || !s.params.masks.contains(where: { $0.id == s.selectedMask }))
            }.font(.system(size:11,weight:.medium))
            Label(L10n.tr(maskHint), systemImage: "text.bubble")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(s.params.masks) { m in
                let isSel = s.selectedMask == m.id
                let maskName = m.name
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: isSel ? "circle.inset.filled" : "circle")
                            .font(.system(size: 9))
                            .foregroundStyle(isSel ? WorkspaceTokens.accent : .secondary)
                            .onTapGesture {
                                s.selectedMaskComponentID = nil
                                if isSel {
                                    s.selectedMask = nil
                                } else {
                                    s.selectedMask = m.id
                                    s.maskTool = .position
                                }
                            }
                        Image(systemName: m.kind.icon)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        Button(maskName) {
                            s.selectedMaskComponentID = nil
                            if isSel {
                                s.selectedMask = nil
                            } else {
                                s.selectedMask = m.id
                                s.maskTool = .position
                            }
                        }
                            .buttonStyle(WorkspacePlainButtonStyle()).font(.system(size:11,weight:.medium)).lineLimit(1)
                            .help(L10n.tr("选择蒙版；右键重命名"))
                            .contextMenu { Button(L10n.tr("重命名…")) { renameID = m.id; renameText = m.name; renaming = true } }
                        Spacer()
                        Toggle("", isOn: Binding(get: { m.enabled }, set: { var x = m; x.enabled = $0; s.updateMask(x) }))
                            .labelsHidden().controlSize(.mini).accessibilityLabel(L10n.tr("启用蒙版：") + maskName)
                        Button {
                            var x = m; x.inverted.toggle(); s.updateMask(x)
                        } label: {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 10))
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                        .controlSize(.mini)
                        .help(L10n.tr(m.inverted ? "取消反转" : "反转蒙版")).accessibilityLabel(L10n.tr(m.inverted ? "取消反转蒙版" : "反转蒙版"))
                        Button {
                            s.duplicateMask(m.id)
                        } label: {
                            Image(systemName: "plus.square.on.square")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                        .controlSize(.mini)
                        .help(L10n.tr("复制蒙版")).accessibilityLabel(L10n.tr("复制蒙版"))
                        Button {
                            s.removeMask(m.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                        .controlSize(.mini)
                        .help(L10n.tr("删除蒙版")).accessibilityLabel(L10n.tr("删除蒙版"))
                    }
                    if s.selectedMask == m.id {
                        HStack {
                            Button(L10n.tr("重命名…")) { renameID = m.id; renameText = m.name; renaming = true }
                            Spacer()
                            Button(L10n.tr("复位调整")) { var x = m; x.adjust = LocalAdjust(); s.updateMask(x) }
                        }.font(.system(size:10)).buttonStyle(WorkspaceButtonStyle())
                        MaskEditingControls()
                        MaskAdvancedControls(mask: m)
                        if m.kind.usesVision {
                            HStack(spacing: 6) {
                                Button(L10n.tr("重算 AI 蒙版")) {
                                    s.recomputeMask(m.id)
                                }
                                .controlSize(.small)
                                Spacer()
                            }
                        }
                        if m.kind == .colorRange {
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(Color(red: m.sampleRGB[0], green: m.sampleRGB[1], blue: m.sampleRGB[2]))
                                    .frame(width: 30, height: 18)
                                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.primary.opacity(0.25), lineWidth: 1))
                    Text(L10n.tr("取样色（也可直接在画布上拖）"))
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                            }
                            SliderRow(label: "容差", value: Binding(
                                get: { m.tolerance },
                                set: { var x = m; x.tolerance = $0; s.updateMaskLive(x) }), range: 0.02...0.8, defaultValue:Mask().tolerance) { s.endEdit() }
                        }
                        if m.kind == .luminanceRange {
                            SliderRow(label: "下限", value: Binding(
                                get: { m.lumLow },
                                set: { var x = m; x.lumLow = min($0, x.lumHigh); s.updateMaskLive(x) }), range: 0...1, defaultValue:Mask().lumLow) { s.endEdit() }
                            SliderRow(label: "上限", value: Binding(
                                get: { m.lumHigh },
                                set: { var x = m; x.lumHigh = max($0, x.lumLow); s.updateMaskLive(x) }), range: 0...1, defaultValue:Mask().lumHigh) { s.endEdit() }
                            SliderRow(label: "软边", value: Binding(
                                get: { m.lumSoft },
                                set: { var x = m; x.lumSoft = $0; s.updateMaskLive(x) }), range: 0.01...0.5, defaultValue:Mask().lumSoft) { s.endEdit() }
                        }
                        if (m.kind == .brush || m.kind == .depth) && s.maskTool == .position {
                            SliderRow(label: "笔刷", value: $s.brushRadius,
                                      range: 0.005...0.3, defaultValue: 0.05, photoScoped: false,
                                      parameterID: "brushRadius")
                        }
                        if m.kind == .radial {
                            SliderRow(label: "横半径", value: Binding(
                                get: { m.radiusX ?? m.radius },
                                set: { var x = MaskGeometry.ellipse(m); x.radiusX = $0; s.updateMaskLive(x) }), range: 0.05...1.5, defaultValue:Mask().radius) { s.endEdit() }
                            SliderRow(label: "纵半径", value: Binding(
                                get: { m.radiusY ?? m.radius },
                                set: { var x = MaskGeometry.ellipse(m); x.radiusY = $0; s.updateMaskLive(x) }), range: 0.05...1.5, defaultValue:Mask().radius) { s.endEdit() }
                            SliderRow(label: "旋转", value: Binding(
                                get: { m.radialAngle },
                                set: { var x = MaskGeometry.ellipse(m); x.radialAngle = $0; s.updateMaskLive(x) }), range: -180...180) { s.endEdit() }
                        }
                        if m.kind != .linear && m.kind != .luminanceRange {
                            SliderRow(label: "蒙版羽化", value: Binding(
                                get: { m.feather },
                                set: { var x = m; x.feather = $0; s.updateMaskLive(x) }), range: 0...1, defaultValue:Mask().feather) { s.endEdit() }
                        }
                        if m.kind != .depth {
                            Divider()
                            SliderRow(label: "曝光", value: Binding(
                                get: { m.adjust.exposure },
                                set: { var x = m; x.adjust.exposure = $0; s.updateMaskLive(x) }), range: -4...4, parameterID: "maskExposure", trackStyle: .luma) { s.endEdit() }
                            SliderRow(label: "对比", value: Binding(
                                get: { m.adjust.contrast },
                                set: { var x = m; x.adjust.contrast = $0; s.updateMaskLive(x) }),
                                response: contrastResponse, parameterID: "maskContrast") { s.endEdit() }
                            SliderRow(label: "饱和", value: Binding(
                                get: { m.adjust.saturation },
                                set: { var x = m; x.adjust.saturation = $0; s.updateMaskLive(x) }), parameterID: "maskSaturation", trackStyle: .saturation) { s.endEdit() }
                            SliderRow(label: "色温", value: Binding(
                                get: { m.adjust.temperature },
                                set: { var x = m; x.adjust.temperature = $0; s.updateMaskLive(x) }), parameterID: "maskTemperature", trackStyle: .temperature) { s.endEdit() }
                            SliderRow(label: "色调", value: Binding(
                                get: { m.adjust.tint },
                                set: { var x = m; x.adjust.tint = $0; s.updateMaskLive(x) }), parameterID: "maskTint", trackStyle: .tint) { s.endEdit() }
                            SliderRow(label: "清晰", value: Binding(
                                get: { m.adjust.clarity },
                                set: { var x = m; x.adjust.clarity = $0; s.updateMaskLive(x) }), range: 0...100) { s.endEdit() }
                            SliderRow(label: "锐化", value: Binding(
                                get: { m.adjust.sharpen },
                                set: { var x = m; x.adjust.sharpen = $0; s.updateMaskLive(x) }), range: 0...100) { s.endEdit() }
                            SliderRow(label: "高光", value: Binding(
                                get: { m.adjust.highlights },
                                set: { var x = m; x.adjust.highlights = $0; s.updateMaskLive(x) })) { s.endEdit() }
                            SliderRow(label: "阴影", value: Binding(
                                get: { m.adjust.shadows },
                                set: { var x = m; x.adjust.shadows = $0; s.updateMaskLive(x) })) { s.endEdit() }
                            SliderRow(label: "白色", value: Binding(
                                get: { m.adjust.whites },
                                set: { var x = m; x.adjust.whites = $0; s.updateMaskLive(x) })) { s.endEdit() }
                            SliderRow(label: "黑色", value: Binding(
                                get: { m.adjust.blacks },
                                set: { var x = m; x.adjust.blacks = $0; s.updateMaskLive(x) })) { s.endEdit() }
                            SliderRow(label: "纹理", value: Binding(
                                get: { m.adjust.texture },
                                set: { var x = m; x.adjust.texture = $0; s.updateMaskLive(x) }), range: -100...100) { s.endEdit() }
                            SliderRow(label: "去朦胧", value: Binding(
                                get: { m.adjust.dehaze },
                                set: { var x = m; x.adjust.dehaze = $0; s.updateMaskLive(x) }), range: -100...100) { s.endEdit() }
                            SliderRow(label: "降噪", value: Binding(
                                get: { m.adjust.denoise },
                                set: { var x = m; x.adjust.denoise = $0; s.updateMaskLive(x) }), range: 0...100) { s.endEdit() }
                            Divider().padding(.vertical, 2)
                            MaskLocalExtraControls(mask: m)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSel ? WorkspaceTokens.accent.opacity(0.09)
                               : Color.primary.opacity(0.04))
                )
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(isSel ? WorkspaceTokens.accent.opacity(0.4)
                            : Color(nsColor: .rfCardBorder), lineWidth: isSel ? 1 : 0.5))
            }
        }
        .alert(L10n.tr("重命名蒙版"),isPresented:$renaming) {
            TextField(L10n.tr("蒙版名称"),text:$renameText)
            Button(L10n.tr("取消"),role:.cancel) {}
            Button(L10n.tr("保存")) { if let id = renameID { s.renameMask(id,name:renameText) } }
                .disabled(renameText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
    }
}

// MARK: - 导出
/// 水印设置（导出 / 批量导出共用）：文字或图片，九宫格定位、大小、不透明度、旋转
struct WatermarkControls: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Binding var settings: ExportSettings
    var batch: Bool = false
    var scope: BatchExportScope = .all
    var revealPosition: () -> Void = {}

    /// X10：文字/图片水印各自记住自己的「占长边比例」；切换类型只切换生效值，绝不改写对方。
    private var scaleBinding: Binding<Double> {
        Binding(
            get: { settings.watermarkScale },
            set: { value in
                settings.watermarkScale = value
                if settings.watermarkKind == "text" { settings.watermarkTextScale = value }
                else { settings.watermarkImageScale = value }
            }
        )
    }

    /// X10：只有用户亲手改「类型」选择器时才换生效值；套用预设不会触发，避免覆盖预设里的数值。
    private var kindBinding: Binding<String> {
        Binding(
            get: { settings.watermarkKind },
            set: { newKind in settings.switchWatermarkKind(to: newKind) }
        )
    }

    private var sizeLabel: String { settings.watermarkKind == "text" ? "字号（占长边）" : "宽度（占长边）" }
    private var scalePercent: Int { Int((settings.watermarkScale * 100).rounded()) }
    private var opacityPercent: Int { Int((settings.watermarkOpacity * 100).rounded()) }
    private var rotationDegrees: Int { Int(settings.watermarkRotation.rounded()) }

    /// X09：小样规格 —— 用最终裁剪幅面（与导出一致）与输出像素，不是整图缩略图。
    private var sampleSpecs: [WatermarkPreviewSpec] {
        if !batch {
            if let src = s.source {
                let e = Engine.geometry(src, s.params).extent
                if e.width > 1, e.height > 1 {
                    let long = max(e.width, e.height)
                    let limit = CGFloat(max(settings.maxLongEdge, 0))
                    var ow = e.width, oh = e.height
                    if limit > 0 && long > limit { ow = e.width * limit / long; oh = e.height * limit / long }
                    return [WatermarkPreviewSpec(label: s.current?.displayName ?? L10n.tr("当前照片"),
                                                 aspect: e.width / e.height,
                                                 pixelWidth: max(1, Int(ow.rounded())),
                                                 pixelHeight: max(1, Int(oh.rounded())))]
                }
            }
            if let ps = s.current?.pixelSize, ps.width > 1, ps.height > 1,
               let spec = Self.makeSpec(label: s.current?.displayName ?? "", width: ps.width, height: ps.height,
                                        cropW: CGFloat(s.params.cropW), cropH: CGFloat(s.params.cropH),
                                        maxLongEdge: settings.maxLongEdge) {
                return [spec]
            }
            return []
        }
        // 批量：抽看横、竖各一张（按各自已保存的裁剪 + 输出长边）。
        let items = s.exportItems(for: scope)
        var landscape: WatermarkPreviewSpec?
        var portrait: WatermarkPreviewSpec?
        for it in items.prefix(200) {
            guard let ps = it.pixelSize, ps.width > 1, ps.height > 1 else { continue }
            let params = (try? SidecarStore.resolveExportParams(for: it.url, virtualCopyID: it.virtualCopyID, cameraModel: it.cameraModel)) ?? s.params
            guard let spec = Self.makeSpec(label: it.displayName, width: ps.width, height: ps.height,
                                           cropW: CGFloat(params.cropW), cropH: CGFloat(params.cropH),
                                           maxLongEdge: settings.maxLongEdge) else { continue }
            if spec.aspect >= 1, landscape == nil { landscape = spec }
            if spec.aspect < 1, portrait == nil { portrait = spec }
            if landscape != nil && portrait != nil { break }
        }
        return [landscape, portrait].compactMap { $0 }
    }

    private static func makeSpec(label: String, width: CGFloat, height: CGFloat, cropW: CGFloat, cropH: CGFloat,
                                 maxLongEdge: Int) -> WatermarkPreviewSpec? {
        let cw = width * min(max(cropW, 0.02), 1), ch = height * min(max(cropH, 0.02), 1)
        guard cw > 1, ch > 1 else { return nil }
        let long = max(cw, ch)
        let limit = CGFloat(max(maxLongEdge, 0))
        var ow = cw, oh = ch
        if limit > 0 && long > limit { ow = cw * limit / long; oh = ch * limit / long }
        return WatermarkPreviewSpec(label: label, aspect: cw / ch,
                                    pixelWidth: max(1, Int(ow.rounded())), pixelHeight: max(1, Int(oh.rounded())))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceGlassSegmentedControl(selection: kindBinding, options: ["text", "image"]) { kind in
                Text(L10n.tr(kind == "text" ? "文字" : "图片"))
            }
            .controlSize(.small)
            .accessibilityLabel(L10n.tr("类型"))

            if settings.watermarkKind == "text" {
                TextField(L10n.tr("水印文字"), text: $settings.watermarkText)
                    .textFieldStyle(WorkspaceTextFieldStyle())
                    .font(.system(size: 11))
                Toggle(L10n.tr("黑字（浅色画面用）"), isOn: $settings.watermarkDarkText)
                    .font(.system(size: 10.5))
            } else {
                HStack(spacing: 6) {
                    Button(L10n.tr("选择图片…")) {
                        let p = NSOpenPanel()
                        p.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
                        if p.runModal() == .OK, let u = p.url {
                            settings.watermarkImagePath = u.path
                        }
                    }
                    Text(settings.watermarkImagePath.isEmpty
                         ? L10n.tr("未选择（PNG 带透明最佳）")
                         : URL(fileURLWithPath: settings.watermarkImagePath).lastPathComponent)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                }
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("位置")).font(.system(size: 10)).foregroundStyle(.secondary)
                    WMPosGrid(pos: $settings.watermarkPosition, revealPosition: revealPosition)
                        .id("wm.position")
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(L10n.tr(sizeLabel)) \(scalePercent)%")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: scaleBinding, in: 0.01...0.30)
                        .accessibilityLabel(L10n.tr(sizeLabel))
                        .accessibilityValue("\(scalePercent)%")
                    Text(L10n.tr("不透明度 \(opacityPercent)%"))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: $settings.watermarkOpacity, in: 0.05...1)
                        .accessibilityLabel(L10n.tr("不透明度"))
                        .accessibilityValue("\(opacityPercent)%")
                    Text(L10n.tr("旋转 \(rotationDegrees)°"))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Slider(value: $settings.watermarkRotation, in: -45...45)
                        .accessibilityLabel(L10n.tr("旋转角度"))
                        .accessibilityValue("\(rotationDegrees)°")
                }
            }
            SliderRow(label: "边距", value: $settings.watermarkMargin, range: 0...0.12, photoScoped:false)
                        Text(L10n.tr("水印只叠在导出文件上，不进预览、不进副档"))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            if !sampleSpecs.isEmpty {
                WatermarkSamplePreview(specs: sampleSpecs, settings: settings)
            }
        }
    }
}

/// 3×3 九宫格位置选择
struct WMPosGrid: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @Binding var pos: String
    var revealPosition: () -> Void = {}
    @FocusState private var gridFocused: Bool
    private let rows = stride(from: 0, to: 9, by: 3).map { Array(ExportSettings.wmPositions[$0..<($0 + 3)]) }

    static func neighbor(_ position: String, dx: Int, dy: Int) -> String {
        let grid = ExportSettings.wmPositions
        let i = grid.firstIndex(of: position) ?? 8
        let x = max(0, min(2, i % 3 + dx))
        let y = max(0, min(2, i / 3 + dy))
        return grid[3 * y + x]
    }

    /// L07：九宫格位置的中文可读名称（不再是 topLeft 这类内部键）。
    static func positionLabel(_ p: String) -> String {
        switch p {
        case "topLeft": return L10n.tr("左上角")
        case "topCenter": return L10n.tr("顶部居中")
        case "topRight": return L10n.tr("右上角")
        case "midLeft": return L10n.tr("左侧居中")
        case "center": return L10n.tr("正中")
        case "midRight": return L10n.tr("右侧居中")
        case "bottomLeft": return L10n.tr("左下角")
        case "bottomCenter": return L10n.tr("底部居中")
        default: return L10n.tr("右下角")
        }
    }

    var body: some View {
        VStack(spacing: 3) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(row, id: \.self) { p in
                        Button { pos = p; gridFocused = true } label: {
                            ZStack {
                                Color.clear
                                if pos == p {
                                    Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(WorkspaceTokens.primaryText)
                                }
                            }
                            .frame(width: 26, height: 21)
                            .workspaceGlassChip(selected: pos == p, capsule: false, compact: true, cornerRadius: 5)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .keyboardShortcut(pos == p ? KeyboardShortcut("9", modifiers: [.option, .command]) : nil)
                        // L07：键盘聚焦/读屏能知道每个位置名称、当前选中状态与切换结果。
                        .accessibilityLabel(Self.positionLabel(p))
                        .accessibilityValue(pos == p ? L10n.tr("已选中") : L10n.tr("未选中"))
                        .accessibilityAddTraits(pos == p ? [.isSelected] : [])
                        .accessibilityHint(L10n.tr("将水印位置设为") + Self.positionLabel(p))
                        .help(Self.positionLabel(p))
                    }
                }
            }
            Text(L10n.tr("当前位置：") + Self.positionLabel(pos))
                .font(.system(size: 10))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(L10n.tr("水印当前位置") + " " + Self.positionLabel(pos))
        }
        .frame(maxWidth: 122)
        .padding(3)
        .focusable(true, interactions: .edit)
        .focused($gridFocused)
        .onChange(of: gridFocused) { _, focused in if focused { revealPosition() } }
        .focusEffectDisabled()
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(gridFocused ? WorkspaceTokens.accent : .clear, lineWidth: 2))
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { key in
            guard key.modifiers.intersection([.command, .option, .control, .shift]).isEmpty else { return .ignored }
            let dx = key.key == .leftArrow ? -1 : key.key == .rightArrow ? 1 : 0
            let dy = key.key == .upArrow ? -1 : key.key == .downArrow ? 1 : 0
            pos = Self.neighbor(pos, dx: dx, dy: dy)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("水印位置"))
        .accessibilityValue(Self.positionLabel(pos))
        .accessibilityHint(L10n.tr("按方向键移动水印位置"))
        .help(L10n.tr("按 ⌥⌘9 聚焦后，用方向键选择水印位置。"))
    }
}

// MARK: - X09 水印小样（最终裁剪幅面 + 输出尺寸）
/// 小样规格：最终裁剪后的宽高比与输出像素。
struct WatermarkPreviewSpec: Equatable {
    let label: String
    let aspect: CGFloat
    let pixelWidth: Int
    let pixelHeight: Int
}

/// X09：以最终裁剪幅面和输出长边为基准，用与成品相同的 `Engine.applyWatermark` 规则渲染的示意小样。
struct WatermarkSamplePreview: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let specs: [WatermarkPreviewSpec]
    let settings: ExportSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.tr("水印小样（按最终裁剪幅面与输出尺寸）"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(WorkspaceTokens.secondaryText)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(specs.enumerated()), id: \.offset) { _, spec in
                        WatermarkSampleTile(spec: spec, settings: settings)
                    }
                }
            }
            Text(L10n.tr("底色仅示意；水印的位置、大小和旋转与成品按同一规则计算。"))
                .font(.system(size: 9))
                .foregroundStyle(WorkspaceTokens.secondaryText)
        }
    }
}

private struct WatermarkSampleTile: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    let spec: WatermarkPreviewSpec
    let settings: ExportSettings
    @State private var image: CGImage?
    @State private var failed = false
    @State private var showLargePreview = false

    private var renderKey: String {
        let s = settings
        return [spec.aspect.description, String(spec.pixelWidth), String(spec.pixelHeight),
                s.watermarkKind, s.watermarkText, s.watermarkImagePath,
                s.watermarkPosition, String(s.watermarkScale), String(s.watermarkOpacity),
                String(s.watermarkRotation), String(s.watermarkMargin), String(s.watermarkDarkText),
                String(s.maxLongEdge)].joined(separator: "|")
    }

    var body: some View {
        let maxW: CGFloat = 190, maxH: CGFloat = 150
        let w = spec.aspect >= maxW / maxH ? maxW : maxH * spec.aspect
        let h = max(1, w / spec.aspect)
        VStack(alignment: .leading, spacing: 2) {
            Button {
                showLargePreview = true
            } label: {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1, orientation: .up)
                            .resizable()
                            .frame(width: w, height: h)
                    } else {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.12))
                            .frame(width: w, height: h)
                            .overlay { if failed { Image(systemName: "exclamationmark.triangle") } }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                        .padding(4)
                        .workspaceGlassChip(selected: false, capsule: true, compact: true)
                        .padding(4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.25), lineWidth: 0.5))
                .contentShape(RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(WorkspacePlainButtonStyle())
            .help(L10n.tr("点击打开高清大尺寸预览"))

            Text("\(spec.label) · \(spec.pixelWidth)×\(spec.pixelHeight) · \(Self.ratioText(spec.aspect))")
                .font(.system(size: 9))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: w, alignment: .leading)
        }
        .task(id: renderKey) {
            image = WatermarkSampleRenderer.render(aspect: spec.aspect, settings: settings)
            failed = image == nil
        }
        .sheet(isPresented: $showLargePreview) {
            WatermarkLargePreviewSheet(spec: spec, settings: settings)
                .workspaceNestedSheet()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("水印小样") + " \(spec.label) \(spec.pixelWidth)×\(spec.pixelHeight)")
        .accessibilityHint(L10n.tr("点击打开高清大尺寸预览"))
    }

    static func ratioText(_ aspect: CGFloat) -> String {
        let w = max(1, Int((aspect * 1000).rounded()))
        let h = 1000
        let g = gcd(w, h)
        let rw = w / g, rh = h / g
        if rw <= 32 && rh <= 32 { return "\(rw):\(rh)" }
        return String(format: "%.2f:1", aspect)
    }
    private static func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
}

private struct WatermarkLargePreviewSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @Environment(\.dismiss) private var dismiss
    let spec: WatermarkPreviewSpec
    let settings: ExportSettings
    @State private var rendered: CGImage?
    @State private var zoom100 = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "drop.halffull")
                    .foregroundStyle(WorkspaceTokens.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.tr("水印高清预览"))
                        .font(.system(size: 16, weight: .semibold))
                    Text("\(spec.label) · \(spec.pixelWidth)×\(spec.pixelHeight)")
                        .workspaceNumericFont(size: 11)
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer()
                WorkspaceGlassSegmentedControl(selection: $zoom100, options: [false, true]) { isFull in
                    Text(L10n.tr(isFull ? "100%" : "适合"))
                        .lineLimit(1)
                }
                .controlSize(.small)
                .frame(width: 128)
                .accessibilityLabel(L10n.tr("预览缩放"))

                Button(L10n.tr("关闭"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.small)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: WorkspaceTokens.canvasNSColor))
                if let rendered {
                    if !zoom100 {
                        Image(decorative: rendered, scale: 1, orientation: .up)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
                            .padding(18)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { zoom100 = true }
                    } else {
                        ScrollView([.horizontal, .vertical]) {
                            Image(decorative: rendered, scale: 1, orientation: .up)
                                .resizable()
                                .frame(width: CGFloat(rendered.width), height: CGFloat(rendered.height))
                                .shadow(color: Color.black.opacity(0.32), radius: 16, y: 6)
                                .padding(24)
                                .onTapGesture(count: 2) { zoom100 = false }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(WorkspaceTokens.hairline, lineWidth: 0.5)
                    .allowsHitTesting(false)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(18)
        .frame(width: 760, height: 560)
        .task {
            let aspect = spec.aspect
            let s = settings
            let img = await Task.detached(priority: .userInitiated) {
                WatermarkSampleRenderer.render(aspect: aspect, settings: s, longEdge: 1600)
            }.value
            guard !Task.isCancelled else { return }
            rendered = img
        }
    }
}

/// X09：小样渲染。与成品共用 `Engine.applyWatermark`（同一套字号/边距/旋转/九宫格规则），
/// 画布按最终裁剪幅面缩放，所以相对位置与大小随裁剪、长边、边距、旋转同步变化。
enum WatermarkSampleRenderer {
    static func render(aspect: CGFloat, settings: ExportSettings, longEdge: CGFloat = 1000) -> CGImage? {
        guard settings.watermarkEnabled, aspect.isFinite, aspect > 0.05, aspect < 20 else { return nil }
        let long = max(64, longEdge)
        let w = Int((aspect >= 1 ? long : long * aspect).rounded())
        let h = Int((aspect >= 1 ? long / aspect : long).rounded())
        guard w >= 16, h >= 16 else { return nil }
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                 space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let colors = [CGColor(srgbRed: 0.12, green: 0.14, blue: 0.18, alpha: 1),
                      CGColor(srgbRed: 0.72, green: 0.68, blue: 0.60, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: cs, colors: colors, locations: [0, 1]) {
            cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: CGFloat(w), y: CGFloat(h)), options: [])
        }
        guard let base = cg.makeImage() else { return nil }
        let canvas = CIImage(cgImage: base)
        guard let out = try? Engine.applyWatermark(canvas, settings) else { return nil }
        return Engine.ctx.createCGImage(out, from: out.extent)
    }
}

// MARK: - 导出目录行
/// 显示当前固定导出文件夹，可更改（写进 UserDefaults，源码不含个人路径）/ 在访达中显示
struct ExportDirRow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @AppStorage(ExportPaths.key) private var dir: String = ""

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(ExportPaths.defaultDir.path)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(L10n.tr(ExportPaths.defaultDir.path))
            Spacer()
            Button(L10n.tr("更改…")) {
                let p = NSOpenPanel()
                p.canChooseDirectories = true
                p.canChooseFiles = false
                p.canCreateDirectories = true
                p.directoryURL = ExportPaths.defaultDir
                if p.runModal() == .OK, let u = p.url { dir = u.path }
            }.controlSize(.small)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([ExportPaths.defaultDir])
            } label: {
                Image(systemName: "macwindow.on.rectangle")
            }
            .controlSize(.small)
            .buttonStyle(WorkspaceButtonStyle())
            .help(L10n.tr("在访达中显示"))
            .accessibilityLabel(L10n.tr("在访达中显示"))
            .disabled(!FileManager.default.fileExists(atPath: ExportPaths.defaultDir.path))
        }
    }
}
