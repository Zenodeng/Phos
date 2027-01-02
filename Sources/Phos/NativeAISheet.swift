import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum NativeAITab: String, CaseIterable {
    case edit
    case qwen
    case agent
    case colorMatch
    case styleProfile
    case models

    var label: String {
        switch self {
        case .edit: return "原生智能修图"
        case .agent: return "我的 Agent"
        case .qwen: return "Qwen 视觉大模型"
        case .colorMatch: return "参考图对色"
        case .styleProfile: return "个人风格 AI"
        case .models: return "扩展与模型中心"
        }
    }

    var shortLabel: String {
        switch self {
        case .edit: return "智能"
        case .agent: return "Agent"
        case .qwen: return "Qwen"
        case .colorMatch: return "对色"
        case .styleProfile: return "风格"
        case .models: return "模型"
        }
    }
}

/// 跨小窗（Popover）↔ 展开大窗（Sheet）共享的 AI 工作台会话草稿，切换呈现形态时不丢失当前参数、指令与 Qwen 建议。
@MainActor
final class NativeAIWorkspaceDraftState: ObservableObject {
    var baseSnapshot: EditParams = EditParams()
    var basePhotoID: UUID? = nil

    @Published var selectedIntentID: String? = nil
    @Published var showCustomInstruction = false
    @Published var instruction: String = "" {
        didSet {
            guard instruction != oldValue else { return }
            instructionRevision &+= 1
            selectedIntentID = nil
            planResult = nil
        }
    }
    private(set) var instructionRevision: UInt64 = 0
    private(set) var previewInstruction: String?
    @Published var planStrength: Double = 1.0
    @Published var planResult: NativeAIPlanResult? = nil {
        didSet { previewInstruction = planResult == nil ? nil : trimmedInstruction }
    }

    var trimmedInstruction: String { instruction.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Use the same candidate and current strength for rendering and Apply.
    var stagedPlan: EditParams? {
        guard let result = planResult, previewInstruction == trimmedInstruction else { return nil }
        return EditParams.blended(from: baseSnapshot, to: result.params, amount: planStrength)
    }

    #if PHOS_APP_TESTING
    /// Tests can hold one real planner request while driving the AppKit controls.
    var plannerGate: (@Sendable () async -> Void)?
    #endif

    let inspiration = InspirationSearch()
    @Published var matchOptions = ColorMatchOptions()
    @Published var matchResult: ColorMatchResult? = nil
    var matchReference: (url: URL, copyID: UUID?, stamp: PhotoSourceStamp)?

    @Published var styleStrength: Double = 1.0
    @Published var styleMode: StyleApplicationMode = .automatic
    @Published var styleResult: StyleApplyResult? = nil

    @Published var qwenInstruction: String = L10n.tr("自然通透，平衡明暗，保留现场氛围；必要时用蒙版做局部调整。")
    @Published var qwenAutoCrop: Bool = true
    let qwenEditor = PhotoAIEditor()

    /// 大小窗互切期间保持已生成候选，不触发 onDisappear 的临时预览撤销。
    var transitioningPresentation: Bool = false

    func matches(photoID: UUID?, params: EditParams) -> Bool {
        photoID != nil && basePhotoID == photoID && baseSnapshot == params
    }

    func rebase(photoID: UUID?, params: EditParams, force: Bool = false) {
        guard force || !matches(photoID: photoID, params: params) else { return }
        clearResultsForPhotoChange()
        basePhotoID = photoID
        baseSnapshot = params
    }

    func clearResultsForPhotoChange() {
        selectedIntentID = nil
        planResult = nil
        matchResult = nil
        matchReference = nil
        styleMode = .automatic
        styleResult = nil
        qwenEditor.reset()
    }
}

struct NativeAIQuickIntent: Identifiable, Hashable {
    let id: String
    let title: String
    let prompt: String
    let icon: String

    static let presets: [NativeAIQuickIntent] = [
        .init(id: "natural", title: "自然通透 · 平衡明暗", prompt: "自然通透，平衡明暗", icon: "sun.max"),
        .init(id: "japanese", title: "日系清新通透 · 柔和暗部", prompt: "日系清新通透，柔和暗部", icon: "leaf"),
        .init(id: "cinema", title: "温暖电影感 · 颗粒与光晕", prompt: "温暖电影感，加少量颗粒与光晕", icon: "film"),
        .init(id: "sky", title: "压暗过曝天空 · 增强层次", prompt: "压暗过曝天空，增强蓝天层次", icon: "cloud.sun"),
        .init(id: "night", title: "夜景纯净降噪 · 高光柔滑", prompt: "夜景纯净降噪，高光柔滑", icon: "moon.stars"),
        .init(id: "bw", title: "高反差银盐黑白", prompt: "高反差银盐黑白", icon: "circle.lefthalf.filled")
    ]
}

/// 右侧栏旁轻量原生 AI 浮层：精简文字/Qwen/参考图交互，支持一键展开为完整大窗，结果直接实时作用于主图画布。
struct NativeAIPopover: View {
    @EnvironmentObject var s: AppState

    var body: some View {
        NativeAIWorkspaceView(expanded: false)
            .environmentObject(s)
            .workspacePopoverSurface()
    }
}

struct NativeAIWorkspaceView: View {
    @EnvironmentObject var s: AppState
    let expanded: Bool

    var body: some View {
        NativeAIWorkspaceContent(expanded: expanded, s: s, draft: s.nativeAIDraft, qwenEditor: s.nativeAIDraft.qwenEditor)
    }
}

private struct NativeAIWorkspaceContent: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    let expanded: Bool
    @ObservedObject var s: AppState
    @ObservedObject var draft: NativeAIWorkspaceDraftState
    @ObservedObject var qwenEditor: PhotoAIEditor
    @ObservedObject private var qwenInstaller = PhotoAIEnvironmentInstaller.shared
    @Environment(\.dismiss) private var dismiss

    @State private var activeTab: NativeAITab = .edit
    @State private var committed: Bool = false
    // The incoming window may appear before the outgoing one disappears.
    // Its onAppear must not clear the outgoing view's handoff flag.
    @State private var handingOff = false
    @State private var taskGeneration: UInt64 = 0

    // 1. 智能修图
    @FocusState private var instructionFocused: Bool
    @State private var planBusy = false
    @State private var planTask: Task<Void, Never>? = nil

    // 2. Qwen 视觉大模型
    @State private var qwenPreferChinaMirror: Bool = AIModelHub.defaultUseChinaMirror
    @State private var showQwenEnvTools: Bool = false
    @State private var didInitQwenDisclosure: Bool = false

    // 3. 参考图对色（参考图状态由 AppState 托管，不因面板打开系统文件对话框失焦而丢失）
    @State private var searchingReferences = false
    @State private var refDropTargeted = false
    @State private var showMatchOptions = false
    @State private var matchBusy = false
    @State private var matchTask: Task<Void, Never>? = nil

    private var referenceTitle: String {
        if let model = s.learnedMaster { return model.name + " · " + String(model.members.count) + " " + L10n.tr("张样本") }
        return s.inspirationCredit?.title ?? refURL?.lastPathComponent ?? L10n.tr("选择或拖入参考图…")
    }
    private var matchSettings: ColorMatchOptions {
        var options = draft.matchOptions
        options.learned = s.learnedMaster
        return options
    }
    private var refURL: URL? { s.nativeAIRefURL }
    private var refCopyID: UUID? { s.nativeAIRefCopyID }
    private var refThumb: CGImage? { s.nativeAIRefThumb }
    private var refError: String? { s.nativeAIRefError }

    // 4. 个人风格 AI
    @State private var styleBusy = false
    @State private var styleTask: Task<Void, Never>? = nil

    private var activeStyleProfile: PersonalStyleProfile? {
        guard let id = s.activeStyleProfileID else { return nil }
        return s.styleProfiles.first { $0.id == id }
    }

    private var activeStagedParams: EditParams? {
        guard draft.matches(photoID: s.current?.id, params: s.params) else { return nil }
        switch activeTab {
        case .agent: return nil
        case .edit:
            return draft.stagedPlan
        case .qwen:
            guard !qwenEditor.comparing, let cand = qwenEditor.candidate,
                  qwenEditor.photoID == s.current?.id,
                  qwenEditor.base == s.params else { return nil }
            return cand
        case .colorMatch:
            guard refError == nil, let bound = draft.matchReference,
                  bound.url == refURL, bound.copyID == refCopyID,
                  draft.matchOptions.strength.isFinite, draft.matchOptions.strength > 1e-6 else { return nil }
            return draft.matchResult?.params
        case .styleProfile, .models:
            if s.styleCollection != nil { return nil }
            if let pair = s.stylePair { return pair.confirmed ? s.stagedStylePair : nil }
            guard !s.styleTrainingRunning, s.styleLearningReview?.awaitingSelection != true else { return nil }
            guard draft.styleStrength.isFinite, draft.styleStrength > 0 else { return nil }
            return draft.styleResult?.params
        }
    }

    private var activeApplyBusy: Bool {
        switch activeTab {
        case .agent: return false
        case .edit: return planBusy
        case .qwen: return qwenEditor.busy || (qwenEditor.cloud == nil && qwenInstaller.isInstalling)
        case .colorMatch: return matchBusy
        case .styleProfile, .models: return styleBusy || s.stylePair?.isRunning == true
        }
    }

    private var agentViewportHeight: CGFloat? {
        guard activeTab == .agent else { return nil }
        let screenHeight = s.hostWindow?.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 800
        return min(expanded ? 450 : 410, max(220, screenHeight - (expanded ? 230 : 205)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 12 : 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: expanded ? 15 : 13, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr(expanded ? "AI 修图工作台" : "AI 修图"))
                    .font(.system(size: expanded ? 16 : 15, weight: .semibold))
                Spacer()
                Button {
                    togglePresentationMode()
                } label: {
                    Image(systemName: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help(L10n.tr(expanded ? "收起为小窗" : "展开为大窗"))
                .accessibilityLabel(L10n.tr(expanded ? "收起为小窗" : "展开为大窗"))

                Button {
                    draft.transitioningPresentation = false
                    cancelPendingTasks()
                    if !committed { s.previewParamsLive(nil) }
                    s.showNativeAI = false
                    s.showNativeAISheet = false
                    dismiss()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { s.showModelHub = true }
                } label: {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 12))
                }
                .buttonStyle(WorkspaceButtonStyle())
                .help(L10n.tr("扩展与端侧模型中心…"))
                .accessibilityLabel(L10n.tr("扩展与端侧模型中心…"))

                Button(L10n.tr(activeTab == .agent ? "关闭" : "取消")) {
                    closeWithoutApply()
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
            }

            WorkspaceGlassSegmentedControl(selection: $activeTab, options: [NativeAITab.edit, .agent, .qwen, .colorMatch, .styleProfile]) { tab in
                Text(L10n.tr(expanded ? tab.label : tab.shortLabel))
            }
            .controlSize(.small)

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch activeTab {
                    case .agent: PhosAgentPanel(agent:s.photoAgent, state:s, expanded:expanded)
                    case .edit: editTabBody
                    case .qwen: qwenTabBody
                    case .colorMatch: colorMatchTabBody
                    case .styleProfile, .models: styleProfileTabBody
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(minHeight: agentViewportHeight, maxHeight: agentViewportHeight ?? (expanded ? 430 : 390))

            WorkspaceHairlineDivider()

            HStack(spacing: 6) {
                Button {
                    s.showBefore.toggle()
                } label: {
                    Label(L10n.tr("对比 (B)"), systemImage: "rectangle.lefthalf.inset.filled")
                        .font(.system(size: 11))
                }
                .buttonStyle(WorkspaceButtonStyle(selected: s.showBefore))
                .controlSize(.small)
                .disabled(s.source == nil)

                Spacer()

                if s.editingLocked {
                    Text(s.isSourceProtected ? s.protectedSourceHint : L10n.tr("旁档只读，仅可预览")).font(.caption).foregroundStyle(.secondary)
                }
                if activeStagedParams != nil {
                    Button(L10n.tr("还原")) {
                        clearCurrentTabPreview()
                    }
                    .controlSize(.small)
                }

                if activeTab == .styleProfile, let review = s.styleCollection {
                    StyleCollectionFooter(s: s, review: review)
                } else if activeTab != .agent {
                    Button(activeTab == .styleProfile && s.stylePair != nil
                           ? L10n.tr("应用到此版本") : L10n.tr(activeTab == .colorMatch ? "应用风格" : "应用")) {
                        commitActiveResult()
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .controlSize(.small)
                    .keyboardShortcut(activeTab == .colorMatch && searchingReferences ? nil : KeyboardShortcut.defaultAction)
                    .disabled(activeApplyBusy || s.syncRunning || s.editingLocked || s.source == nil || activeStagedParams == nil || activeStagedParams == s.params || (s.stylePair != nil && s.styleTrainingRunning))
                }
            }
        }
        .padding(expanded ? 20 : 14)
        .frame(width: expanded ? 720 : 340)
        .onAppear {
            committed = false
            handingOff = false
            draft.transitioningPresentation = false
            if s.nativeAIEntryShowBefore == nil {
                s.nativeAIEntryShowBefore = s.showBefore
            }
            s.ensureCurrentSourceLoaded()
            syncBaseSnapshotIfNeeded()
            activeTab = s.nativeAITab == .models ? .edit : s.nativeAITab
            if s.nativeAIRefURL == nil, let lockedURL = s.referencePhotoURL {
                s.setNativeAIReferenceImage(lockedURL, copyID: s.referenceCopyID)
            }
            s.reloadStyleProfiles()
            qwenInstaller.refreshStatus()
            if !didInitQwenDisclosure {
                showQwenEnvTools = !qwenInstaller.isFullyReady
                didInitQwenDisclosure = true
            }
            if activeTab == .edit, let staged = draft.stagedPlan {
                s.previewParamsLive(staged)
            } else if activeTab == .qwen, let cand = qwenEditor.live, qwenEditor.photoID == s.current?.id, qwenEditor.base == s.params {
                s.previewParamsLive(cand)
            } else if activeTab == .colorMatch {
                if let res = draft.matchResult, refError == nil {
                    s.previewParamsLive(res.params)
                } else if refURL != nil && refError == nil {
                    runColorMatchLive()
                }
            } else if activeTab == .styleProfile {
                if s.styleCollection != nil {
                    s.previewParamsLive(s.collectionPreview?.params)
                } else if s.stylePair != nil {
                    s.previewParamsLive(s.stagedStylePair)
                } else if s.styleTrainingRunning || s.styleLearningReview?.awaitingSelection == true {
                    s.previewParamsLive(nil)
                } else if let res = draft.styleResult {
                    s.previewParamsLive(res.params)
                } else if let prof = activeStyleProfile {
                    runStyleProfileLive(prof)
                }
            }
        }
        .onDisappear {
            let preserveState = committed || handingOff || s.nativeAIRefPicking || draft.transitioningPresentation
                || (expanded ? s.showNativeAI : s.showNativeAISheet)
            cancelPendingTasks(keepQwenEditor: preserveState)
            if !handingOff && !draft.transitioningPresentation && !s.nativeAIRefPicking && qwenEditor.cloud != nil {
                qwenEditor.useCloud(nil)
            }
            if !preserveState {
                s.endStyleCollection()
                s.endStylePair()
                s.previewParamsLive(nil)
                if let entryShowBefore = s.nativeAIEntryShowBefore {
                    s.showBefore = entryShowBefore
                    s.nativeAIEntryShowBefore = nil
                }
            }
        }
        .onChange(of: s.nativeAITab) { _, next in
            if next != .models && next != activeTab {
                activeTab = next
            }
        }
        .onChange(of: activeTab) { _, next in
            cancelPendingTasks(keepQwenEditor: true)
            if next != .styleProfile, next != .models { s.endStyleCollection(); s.endStylePair() }
            s.nativeAITab = next
            applyTabStagedPreview(next)
        }
        .onChange(of: s.current?.id) { _, _ in
            cancelPendingTasks()
            syncBaseSnapshotIfNeeded(force: true)
            s.previewParamsLive(nil)
        }
        .onChange(of: s.params) { _, _ in
            guard !committed, !draft.matches(photoID: s.current?.id, params: s.params) else { return }
            s.clearCollectionPreview()
            if let result = s.stylePair?.estimate, result.input.base != s.params { s.invalidateStylePairPreview() }
            cancelPendingTasks()
            syncBaseSnapshotIfNeeded()
            s.previewParamsLive(nil)
        }
        .onChange(of: draft.instructionRevision) { _, _ in
            if activeTab == .edit && draft.planResult == nil { s.previewParamsLive(nil) }
        }
        .onChange(of: draft.planStrength) { _, _ in
            if activeTab == .edit && draft.matches(photoID: s.current?.id, params: s.params),
               let staged = draft.stagedPlan { s.previewParamsLive(staged) }
        }
        .onChange(of: qwenEditor.live) { _, _ in
            if activeTab == .qwen && !committed { applyTabStagedPreview(.qwen) }
        }
    }

    // MARK: - 1. 智能修图（纯文字指令列表 -> 直接作用于主图）
    private var editTabBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("点选后直接作用于主图，满意再点「应用」"))
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceTokens.secondaryText)

            VStack(spacing: 4) {
                ForEach(NativeAIQuickIntent.presets) { item in
                    let active = draft.selectedIntentID == item.id
                    Button {
                        // A second single click is still a preview. The Apply button commits.
                        if active && (draft.planResult != nil || planBusy) { return }
                        draft.instruction = L10n.tr(item.prompt)
                        draft.selectedIntentID = item.id
                        runNativePlanLive(prompt: draft.instruction)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.icon)
                                .font(.system(size: 11.5))
                                .foregroundStyle(active ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                                .frame(width: 16)
                            Text(L10n.tr(item.title))
                                .font(.system(size: 12, weight: active ? .semibold : .regular))
                                .lineLimit(1)
                            Spacer()
                            if active && planBusy {
                                ProgressView().controlSize(.mini)
                            } else if active && draft.planResult != nil {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(WorkspaceTokens.accent)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .workspaceGlassChip(selected: active, capsule: false, compact: true, cornerRadius: 7)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .disabled(s.source == nil)
                }
            }

            if draft.showCustomInstruction {
                HStack(spacing: 6) {
                    TextField(L10n.tr("输入修图指令（回车预览）"), text: Binding(get: { draft.instruction }, set: { text in
                        guard text != draft.instruction else { return }
                        clearCurrentTabPreview()
                        draft.instruction = text
                    }))
                        .textFieldStyle(WorkspaceTextFieldStyle())
                        .font(.system(size: 11))
                        .focused($instructionFocused)
                        .onSubmit {
                            draft.selectedIntentID = nil
                            runNativePlanLive(prompt: draft.instruction)
                        }
                    Button(L10n.tr("预览")) {
                        draft.selectedIntentID = nil
                        runNativePlanLive(prompt: draft.instruction)
                    }
                    .controlSize(.small)
                    .disabled(planBusy || s.source == nil || draft.instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } else {
                Button {
                    draft.showCustomInstruction = true
                    DispatchQueue.main.async { instructionFocused = true }
                } label: {
                    Label(L10n.tr("输入自定义修图指令…"), systemImage: "text.bubble")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
            }

            if planBusy || draft.planResult != nil {
                HStack(spacing: 8) {
                    Text(L10n.tr("强度"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Slider(value: $draft.planStrength, in: 0...1.5, step: 0.05) { _ in }
                        .controlSize(.small)
                        .accessibilityLabel(L10n.tr("强度"))
                        .accessibilityValue("\(Int((draft.planStrength * 100).rounded()))%")
                    Text("\(Int((draft.planStrength * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                }
            }

            if planBusy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在生成") + " · " + draft.trimmedInstruction).lineLimit(2).font(.caption)
                }
                .help(draft.trimmedInstruction)
            } else if let res = draft.planResult, let instruction = draft.previewInstruction {
                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.tr("当前预览") + " · " + instruction)
                        .font(.caption).lineLimit(2).textSelection(.enabled).help(instruction)
                    Text(L10n.tr(res.summary))
                        .font(.system(size: 11, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    if !res.detail.isEmpty {
                        Text(res.detail)
                            .font(.system(size: 10))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            }
        }
    }

    // MARK: - 2. Qwen3-VL 4B 多模态 AI 修图（直接预览主图 + 展开大窗对比预览）
    private var qwenTabBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            CloudAccessRow(editor:qwenEditor)
            if qwenEditor.cloud == nil {
                HStack(spacing: 6) {
                    Image(systemName: qwenInstaller.isFullyReady ? "checkmark.seal.fill" : "cpu")
                        .font(.system(size: 11.5))
                        .foregroundStyle(qwenInstaller.isFullyReady ? WorkspaceTokens.success : WorkspaceTokens.accent)
                    Text(L10n.tr("本地 · Qwen3-VL 4B · 微调实验版"))
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(L10n.tr(qwenInstaller.isFullyReady ? "已就绪" : (qwenInstaller.isBaseModelReady && qwenInstaller.isVenvReady ? "缺 DPO-v4d 权重" : "未安装")))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(qwenInstaller.isFullyReady ? WorkspaceTokens.success : WorkspaceTokens.secondaryText)
                }

            }
            QwenControls(state:s,editor:qwenEditor,instruction:$draft.qwenInstruction,autoCrop:draft.qwenAutoCrop) {
                commitActiveResult()
                return committed
            }
            TextField(L10n.tr(qwenEditor.turns.isEmpty ? "描述想要的效果…" : "继续微调当前建议…"), text: $draft.qwenInstruction, axis: .vertical)
                .lineLimit(expanded ? 2...4 : 2...3)
                .textFieldStyle(WorkspaceTextFieldStyle())
                .font(.system(size: 11.5))
                .disabled(qwenEditor.busy)

            HStack(spacing: 8) {
                Toggle(L10n.tr("按指令裁切"), isOn: $draft.qwenAutoCrop)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .disabled(qwenEditor.busy)
                Spacer()
                if qwenEditor.busy {
                    Button(L10n.tr("取消分析")) {
                        qwenEditor.cancel()
                        qwenEditor.message = "已取消。"
                    }
                    .controlSize(.small)
                } else {
                    Button(L10n.tr("生成建议")) {
                        qwenEditor.generate(state: s, instruction: draft.qwenInstruction, autoCrop: draft.qwenAutoCrop)
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: qwenEditor.candidate == nil))
                    .controlSize(.small)
                    .disabled(s.source == nil || s.previewing || s.syncRunning || draft.qwenInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if expanded {
                HStack(spacing: 10) {
                    qwenPreviewTile(qwenEditor.before ?? s.preview, title: "当前效果")
                    qwenPreviewTile(qwenEditor.candidate == nil ? nil : s.preview, title: qwenEditor.comparing ? "原图（对比中）" : "AI 建议预览")
                }
            }

            if !qwenEditor.summary.isEmpty || !qwenEditor.detail.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if !qwenEditor.summary.isEmpty {
                        Text(L10n.tr(qwenEditor.summary))
                            .font(.system(size: 11, weight: .medium))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !qwenEditor.detail.isEmpty {
                        Text(L10n.tr(qwenEditor.detail))
                            .font(.system(size: 10))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let candidate = qwenEditor.candidate, let base = qwenEditor.base {
                        let changedText = PhotoAIPlan.keys.keys.sorted().compactMap { key -> String? in
                            guard let path = PhotoAIPlan.keys[key], candidate[keyPath: path] != base[keyPath: path] else { return nil }
                            return "\(L10n.tr(ParameterDescriptor.named(key).label)) \(String(format: "%.2f", candidate[keyPath: path]))"
                        }.joined(separator: " · ")
                        let maskDelta = candidate.masks.count - base.masks.count
                        let maskText = maskDelta == 0 ? "" : L10n.tr(" · 新增蒙版 \(maskDelta)")
                        if !changedText.isEmpty || !maskText.isEmpty {
                            Text(changedText + maskText)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
            }

            HStack(spacing: 6) {
                if qwenEditor.busy {
                    ProgressView().controlSize(.mini)
                }
                Text(L10n.tr(qwenEditor.message))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if qwenEditor.cloud == nil {
                if qwenInstaller.isInstalling || !qwenInstaller.statusText.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            if qwenInstaller.isInstalling { ProgressView().controlSize(.mini) }
                            Text(qwenInstaller.statusText)
                                .font(.system(size: 10.5))
                                .foregroundStyle(WorkspaceTokens.accent)
                                .lineLimit(2)
                            Spacer()
                            if qwenInstaller.isInstalling {
                                Button(L10n.tr("取消配置")) { qwenInstaller.cancel() }
                                    .controlSize(.mini)
                            }
                        }
                        if !qwenInstaller.logTail.isEmpty {
                            Text(qwenInstaller.logTail)
                                .font(.system(size: 9.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(6)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                        }
                    }
                }

                DisclosureGroup(
                    L10n.tr("模型环境与下载配置"),
                    isExpanded: $showQwenEnvTools
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Toggle(L10n.tr("国内镜像"), isOn: $qwenPreferChinaMirror)
                                .toggleStyle(.checkbox)
                                .font(.system(size: 10.5))
                                .disabled(qwenInstaller.isInstalling || qwenEditor.busy)
                            Spacer()
                            if qwenInstaller.isBaseModelReady && qwenInstaller.isVenvReady && !qwenInstaller.isAdapterInstalled {
                                Button(L10n.tr("补装 DPO-v4d")) {
                                    qwenInstaller.startOneClickInstall(preferChinaMirror: qwenPreferChinaMirror, adapterOnly: true)
                                }
                                .controlSize(.mini)
                                .disabled(qwenInstaller.isInstalling || qwenEditor.busy)
                            }
                            Button(L10n.tr(qwenInstaller.isFullyReady ? "重检/更新权重" : "一键配置模型与环境")) {
                                qwenInstaller.startOneClickInstall(preferChinaMirror: qwenPreferChinaMirror, adapterOnly: false)
                            }
                            .controlSize(.mini)
                            .disabled(qwenInstaller.isInstalling || qwenEditor.busy)
                        }
                        HStack(spacing: 6) {
                            Button(L10n.tr("选择模型环境")) {
                                chooseQwenEnvironment()
                            }
                            .controlSize(.mini)
                            .disabled(qwenEditor.busy || qwenInstaller.isInstalling)

                            Spacer()

                            Button(L10n.tr("打开旧版 MLX-VLM 实验窗口…")) {
                                draft.transitioningPresentation = false
                                cancelPendingTasks()
                                if !committed { s.previewParamsLive(nil) }
                                s.showNativeAI = false
                                s.showNativeAISheet = false
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { s.showPhotoAI = true }
                            }
                            .controlSize(.mini)
                            .disabled(s.source == nil)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 11, weight: .medium))
            }
        }
    }

    private func qwenPreviewTile(_ cg: CGImage?, title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L10n.tr(title))
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.black.opacity(0.14))
                if let cg {
                    Image(decorative: cg, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .padding(4)
                } else {
                    Image(systemName: "photo")
                        .font(.title3)
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxWidth: .infinity)
    }

    private func chooseQwenEnvironment() {
        guard !s.nativeAIRefPicking else { return }
        let reopenPopover = !expanded && s.showNativeAI
        s.nativeAIRefPicking = true
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = L10n.tr("选择包含 model 和 .venv 的模型环境文件夹")
        let appState = s
        let installer = qwenInstaller
        let editor = qwenEditor
        panel.begin { response in
            let picked = (response == .OK) ? panel.url : nil
            Task { @MainActor in
                if let url = picked {
                    if FileManager.default.fileExists(atPath: url.appendingPathComponent(".venv/bin/python").path),
                       FileManager.default.fileExists(atPath: url.appendingPathComponent("model/config.json").path) {
                        UserDefaults.standard.set(url.path, forKey: "photoAIEnvironment")
                        installer.refreshStatus()
                        editor.message = "本地模型环境已更新。"
                    } else {
                        editor.message = "该文件夹缺少模型或启动脚本。"
                    }
                }
                if reopenPopover {
                    appState.nativeAITab = .qwen
                    appState.showNativeAI = true
                }
                appState.nativeAIRefPicking = false
            }
        }
    }

    private func togglePresentationMode() {
        handingOff = true
        draft.transitioningPresentation = true
        cancelPendingTasks(keepQwenEditor: true)
        committed = false
        if expanded {
            s.showNativeAISheet = false
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                s.showNativeAI = true
            }
        } else {
            s.showNativeAI = false
            dismiss()
            DispatchQueue.main.async {
                s.showNativeAISheet = true
            }
        }
    }

    // MARK: - 2. 参考图对色（紧凑拖放/选图框 -> 直接作用于主图）
    private var colorMatchTabBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            MasterLibraryPane { model in
                selectReference(model.representative, learned: model)
            }
            InspirationBrowser(search: draft.inspiration, selected: s.inspirationCredit?.id, expanded: expanded) { file, credit in
                selectReference(file, credit: credit)
            }
            .onReceive(draft.inspiration.$open) { searchingReferences = $0 }
            if let credit = s.inspirationCredit {
                HStack {
                    Link(credit.creator.isEmpty ? L10n.tr("作品来源") : credit.creator, destination: credit.source)
                        .lineLimit(1)
                    Spacer()
                    Link(credit.license, destination: credit.terms)
                }.font(.system(size: 11))
            }
            Button {
                pickReferenceImage()
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.primary.opacity(0.06))
                        if let refThumb {
                            Image(decorative: refThumb, scale: 1)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Image(systemName: "photo.badge.plus")
                                .font(.system(size: 16))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                        }
                    }
                    .frame(width: 68, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    VStack(alignment: .leading, spacing: 3) {
                        Text(referenceTitle)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(refURL == nil ? WorkspaceTokens.secondaryText : WorkspaceTokens.primaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(L10n.tr(refURL == nil ? "选中后即刻反解色调并预览主图" : "点击可更换参考样片"))
                            .font(.system(size: 10))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                    Spacer()
                    if matchBusy {
                        ProgressView().controlSize(.mini)
                    }
                }
                .padding(8)
                .workspaceGlassChip(selected: refDropTargeted, capsule: false, compact: false, cornerRadius: 8)
            }
            .buttonStyle(WorkspacePlainButtonStyle())
            .onDrop(of: [.fileURL], isTargeted: $refDropTargeted) { providers in
                handleDroppedReference(providers)
                return true
            }

            if s.nativeAIRefIsExport, let url = refURL, let current = s.current, StylePairEstimator.sameFile(url, current.url) {
                Text(L10n.tr("这张成片已设为参考。请切换到要调整的照片，再打开「对色」。"))
                    .font(.caption).foregroundStyle(WorkspaceTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            SliderRow(label: "匹配强度", value: $draft.matchOptions.strength, range: 0...1.5,
                      defaultValue: 1.0, decimals: 2, step: 0.05, photoScoped: false) {}

            DisclosureGroup(L10n.tr("匹配维度"), isExpanded: $showMatchOptions) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                    Toggle(L10n.tr("曝光与对比"), isOn: $draft.matchOptions.matchExposure).toggleStyle(.checkbox)
                    Toggle(L10n.tr("亮度曲线"), isOn: $draft.matchOptions.matchToneCurve).toggleStyle(.checkbox)
                    Toggle(L10n.tr("颜色分级"), isOn: $draft.matchOptions.matchColorGrade).toggleStyle(.checkbox)
                    Toggle(L10n.tr("HSL 色区"), isOn: $draft.matchOptions.matchHSL).toggleStyle(.checkbox)
                    Toggle(L10n.tr("颗粒/光晕"), isOn: $draft.matchOptions.matchFilmTexture).toggleStyle(.checkbox)
                    Toggle(L10n.tr("保护肤色"), isOn: $draft.matchOptions.protectSkinTones).toggleStyle(.checkbox)
                }
                .font(.system(size: 11))
                .padding(.top, 4)
            }
            .font(.system(size: 11, weight: .medium))
            .onChange(of: draft.matchOptions) { _, _ in
                if refURL != nil { runColorMatchLive() }
            }

            if let res = draft.matchResult {
                ReferenceToneSummary(result: res)
                HStack(spacing: 4) {
                    ForEach(Array(res.referencePalette.enumerated()), id: \.offset) { _, rgb in
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(Color(red: rgb[0], green: rgb[1], blue: rgb[2]))
                            .frame(width: 18, height: 11)
                    }
                    Spacer()
                    Text("ΔE \(String(format: "%.1f", res.initialDeltaE)) → \(String(format: "%.1f", res.finalDeltaE))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.success)
                }
            }

            if let refErr = refError {
                HStack(spacing: 6) {
                    Label(L10n.tr(refErr), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.error)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button(L10n.tr("清除")) {
                        cancelPendingTasks()
                        draft.matchResult = nil
                        s.setNativeAIReferenceImage(nil, copyID: nil)
                        s.previewParamsLive(nil)
                    }
                    .controlSize(.mini)
                }
            }

            let batchTargets = s.aiBatchTargets(excludingReferenceURL: refURL, excludingReferenceCopyID: refCopyID)
            if !batchTargets.isEmpty, let u = refURL {
                Button(L10n.tr("以参考图统色") + " · " + s.aiBatchScopeTitle(count: batchTargets.count)) {
                    let opts = matchSettings
                    let cid = refCopyID
                    closeWithoutApply()
                    s.startBatchAIMatch(referenceURL: u, referenceCopyID: cid, targets: batchTargets, options: opts,
                                        referenceParams: s.nativeAIRefIsExport ? EditParams() : nil)
                }
                .controlSize(.small)
                .disabled(matchBusy || refError != nil || draft.matchResult == nil || !matchSettings.strength.isFinite
                          || matchSettings.strength <= 1e-6 || s.jobRunning || s.cropSession != nil)
            }
        }
    }

    // MARK: - 3. 个人风格 AI（风格档案列表 -> 直接作用于主图）
    private func enterStylePair(_ reference: URL? = nil) {
        cancelPendingTasks(keepQwenEditor: true)
        s.beginStylePair(reference: reference)
    }

    private enum StyleTab: Hashable {
        case archive, collection, pair
        var label: String {
            switch self {
            case .archive: return L10n.tr("风格档案")
            case .collection: return L10n.tr("多张学习")
            case .pair: return L10n.tr("成片反解")
            }
        }
    }

    private func enterCollection(_ exports: [URL] = [], _ originals: [URL] = [],
                                 append: PersonalStyleProfile? = nil) {
        cancelPendingTasks(keepQwenEditor: true)
        s.beginStyleCollection(exports: exports, originals: originals, append: append)
    }

    private var styleProfileTabBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceGlassSegmentedControl(selection: Binding(
                get: { s.styleCollection != nil ? StyleTab.collection : (s.stylePair == nil ? .archive : .pair) },
                set: { next in
                    switch next {
                    case .collection: if s.styleCollection == nil { enterCollection() }
                    case .pair: if s.stylePair == nil { enterStylePair() }
                    case .archive: s.endStyleCollection(); s.endStylePair()
                    }
                }
            ), options: [StyleTab.archive, .collection, .pair]) { tab in
                Text(tab.label)
            }
            .controlSize(.small)
            .disabled(s.styleTrainingRunning)
            if let collection = s.styleCollection {
                StyleCollectionView(s: s, review: collection, expanded: expanded)
                    .id(collection.id)
            } else if let pair = s.stylePair {
                StylePairView(s: s, pair: pair)
            } else {
                styleArchives
            }
        }
        .onChange(of: activeStyleProfile) { _, profile in
            guard activeTab == .styleProfile, s.styleCollection == nil, s.stylePair == nil,
                  s.styleLearningReview?.awaitingSelection != true else { return }
            clearCurrentTabPreview()
            draft.styleMode = .automatic
            if let profile, s.styleLearningReview?.request.estimate == nil { runStyleProfileLive(profile) }
        }
    }

    private func profileSummary(_ profile: PersonalStyleProfile) -> String {
        let kind = L10n.tr(profile.engineBadgeText)
        let estimateCount = profile.exemplars.filter { $0.origin?.estimated == true }.count
        let count = String(format: L10n.tr("样片 %d"), profile.sampleCount)
        if estimateCount == 0 { return count + " · " + kind }
        let estimated = String(format: L10n.tr("成片估算 %d"), estimateCount)
        let adjusted = profile.exemplars.filter { $0.origin?.adjustedAfterEstimate == true }.count
        guard adjusted > 0 else { return count + " · " + estimated }
        return estimated + " · " + String(format: L10n.tr("手动调整 %d"), adjusted)
    }

    private var styleArchives: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(L10n.tr("从当前目录学习")) {
                    guard let folder = s.folder else { return }
                    clearCurrentTabPreview()
                    s.reviewStyleFolder(folder)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.mini)
                .disabled(s.folder == nil || s.styleTrainingRunning)

                Button(L10n.tr("选择文件夹…")) {
                    clearCurrentTabPreview()
                    StylePicker.create.present(s)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.mini)
                .disabled(s.styleTrainingRunning)
            }
            HStack(spacing: 6) {
                if s.styleTrainingRunning {
                    ProgressView(value: s.styleTrainingProgress).frame(maxWidth: .infinity)
                    Button(L10n.tr("取消")) { s.cancelStyleProfileTraining() }
                        .buttonStyle(WorkspaceButtonStyle()).controlSize(.mini)
                }
            }

            if !s.styleTrainingNote.isEmpty,
               !s.styleProfileProblems.contains(where: { $0.message == s.styleTrainingNote }) {
                Text(s.styleTrainingNote)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let review = s.styleLearningReview {
                StyleReviewView(s: s, review: review, onReference: { enterStylePair($0) }, onMatch: { url in
                    cancelPendingTasks(keepQwenEditor: true)
                    if s.useStyleExportAsReference(url) { activeTab = .colorMatch }
                }, onMany: { enterCollection($0, $1) })
                .id(review.id)
            }
            if s.styleLearningReview?.awaitingSelection != true {
                savedStyleProfiles
            }
        }
    }

    private var savedStyleProfiles: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(s.styleProfileProblems) { issue in
                StyleArchiveProblemView(s: s, issue: issue)
            }
            if let deleted = s.lastDeletedStyleID {
                Button(L10n.tr("撤销删除档案")) { s.restoreStyleProfile(deleted) }
                    .buttonStyle(WorkspaceButtonStyle()).controlSize(.mini)
                    .disabled(s.styleTrainingRunning)
            }
            if s.styleProfiles.isEmpty && s.styleProfileProblems.isEmpty && s.styleLearningReview == nil && !s.styleTrainingRunning {
                Text(L10n.tr("只有成片？选「多张学习」，无需原图。有调色记录时，可从 Phos JSON 或 XMP 学习。单张原图和成片可用「成片反解」。"))
                    .fixedSize(horizontal: false, vertical: true)
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .padding(.vertical, 12)
            } else {
                VStack(spacing: 4) {
                    ForEach(s.styleProfiles) { prof in
                        let selected = activeStyleProfile?.id == prof.id
                        HStack(spacing: 6) {
                            Button {
                                s.activeStyleProfileID = prof.id
                                runStyleProfileLive(prof)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: prof.effectiveModelKind == .knnAnchored ? "person.crop.rectangle.stack" : "cpu")
                                        .font(.system(size: 11))
                                        .foregroundStyle(selected ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(prof.name)
                                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                            .lineLimit(1)
                                        Text(profileSummary(prof))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if selected && styleBusy {
                                        ProgressView().controlSize(.mini)
                                    } else if selected && draft.styleResult != nil {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(WorkspaceTokens.accent)
                                    }
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(WorkspacePlainButtonStyle())

                            Menu {
                                if prof.confirmedPair == nil {
                                    Button(prof.isReference ? L10n.tr("追加或管理成片…") : L10n.tr("追加配对或管理样片…")) {
                                        enterCollection(append: prof)
                                    }
                                    .disabled(s.styleTrainingRunning)
                                }
                                if !prof.isReference {
                                    Button(L10n.tr("追加样片…")) {
                                        clearCurrentTabPreview()
                                        StylePicker.append(prof.id).present(s)
                                    }
                                    .disabled(s.styleTrainingRunning)
                                }
                                if StyleProfileStore.latestBackup(prof.id, in: PersonalStyleEngine.profilesDirectory) != nil {
                                    Button(L10n.tr("恢复上一版档案")) { s.restoreStyleProfile(prof.id) }
                                        .disabled(s.styleTrainingRunning)
                                }
                                Divider()
                                Button(L10n.tr("删除"), role: .destructive) {
                                    let wasActive = (activeStyleProfile?.id == prof.id)
                                    if s.deleteStyleProfile(prof.id), wasActive {
                                        cancelPendingTasks()
                                        draft.styleResult = nil
                                        s.previewParamsLive(nil)
                                        if let nextActive = activeStyleProfile {
                                            runStyleProfileLive(nextActive)
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 11))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                            .workspaceGlassMenuChrome(compact: true)
                            .fixedSize()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(selected ? WorkspaceTokens.goldFill.opacity(0.18) : Color.primary.opacity(0.045))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(selected ? WorkspaceTokens.accent.opacity(0.55) : WorkspaceTokens.hairline, lineWidth: selected ? 0.8 : 0.4)
                        )
                    }
                }
            }

            if let prof = activeStyleProfile, prof.confirmedPair != nil {
                WorkspaceGlassSegmentedControl(selection: Binding(
                    get: { draft.styleMode },
                    set: { mode in
                        draft.styleMode = mode
                        runStyleProfileLive(prof)
                    }
                ), options: [StyleApplicationMode.automatic, .adaptive]) { mode in
                    Text(mode == .automatic ? L10n.tr("同图复用") : L10n.tr("按画面适配"))
                }
                .controlSize(.small)
                Text(draft.styleMode == .automatic
                     ? L10n.tr("原图和版本一致时，强度 1.00 复用估算参数。其他照片按画面适配。")
                     : L10n.tr("按当前画面的明暗和颜色重新计算参数。"))
                    .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if activeStyleProfile != nil {
                SliderRow(label: "风格强度", value: $draft.styleStrength, range: 0...1.5,
                          defaultValue: 1.0, decimals: 2, step: 0.05, photoScoped: false) {}
                    .onChange(of: draft.styleStrength) { _, _ in
                        if let prof = activeStyleProfile {
                            runStyleProfileLive(prof)
                        }
                    }
            }

            if let res = draft.styleResult {
                HStack(spacing: 6) {
                    Text(L10n.tr(res.matchedScene))
                        .font(.system(size: 10.5, weight: .medium))
                    if !res.reusesEstimate && activeStyleProfile?.isReference != true {
                        Text("· \(res.engineKind.shortTag)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(WorkspaceTokens.accent)
                    }
                    Spacer()
                    Text(activeStyleProfile?.isReference == true
                         ? (res.usedAutomaticBase ? L10n.tr("自动后参考") : L10n.tr("保留已有调整"))
                         : res.reusesEstimate ? L10n.tr("复用估算参数")
                         : String(format: L10n.tr("样片相似度 %.0f%% · %d ms"), res.topSimilarity * 100.0, Int(res.elapsedMs.rounded())))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(WorkspaceTokens.success)
                }
            }

            let batchTargets = s.aiBatchTargets()
            if let prof = activeStyleProfile, !batchTargets.isEmpty {
                if draft.styleStrength <= 0 {
                    Text(L10n.tr("强度为 0，未更改任何照片")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Button(L10n.tr("应用风格") + " · " + s.aiBatchScopeTitle(count: batchTargets.count)) {
                    let str = draft.styleStrength
                    let mode = draft.styleMode
                    closeWithoutApply()
                    s.startBatchApplyStyleProfile(prof, targets: batchTargets, strength: str, mode: mode)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.small)
                .disabled(styleBusy || s.styleTrainingRunning || !draft.styleStrength.isFinite
                          || draft.styleStrength <= 0 || s.jobRunning || s.cropSession != nil)
            }
        }
    }

    // MARK: - 动作与异步预览
    private func syncBaseSnapshotIfNeeded(force: Bool = false) {
        draft.rebase(photoID: s.current?.id, params: s.params, force: force)
    }

    private func cancelPendingTasks(keepQwenEditor: Bool = false) {
        taskGeneration &+= 1
        planTask?.cancel(); planTask = nil; planBusy = false
        matchTask?.cancel(); matchTask = nil; matchBusy = false
        styleTask?.cancel(); styleTask = nil; styleBusy = false
        if !keepQwenEditor { qwenEditor.cancel() }
    }

    private func applyTabStagedPreview(_ tab: NativeAITab) {
        switch tab {
        case .agent: s.previewParamsLive(nil)
        case .edit:
            s.previewParamsLive(draft.stagedPlan)
        case .qwen:
            if let cand = qwenEditor.live, qwenEditor.photoID == s.current?.id, qwenEditor.base == s.params {
                s.previewParamsLive(cand)
            } else {
                s.previewParamsLive(nil)
            }
        case .colorMatch:
            if refError != nil {
                s.previewParamsLive(nil)
            } else if let res = draft.matchResult {
                s.previewParamsLive(res.params)
            } else if refURL != nil {
                runColorMatchLive()
            } else {
                s.previewParamsLive(nil)
            }
        case .styleProfile, .models:
            if s.styleCollection != nil {
                s.previewParamsLive(s.collectionPreview?.params)
            } else if s.stylePair != nil {
                s.previewParamsLive(s.stagedStylePair)
            } else if s.styleTrainingRunning || s.styleLearningReview?.awaitingSelection == true {
                s.previewParamsLive(nil)
            } else if let res = draft.styleResult {
                s.previewParamsLive(res.params)
            } else if let prof = activeStyleProfile {
                runStyleProfileLive(prof)
            } else {
                s.previewParamsLive(nil)
            }
        }
    }

    private func clearCurrentTabPreview() {
        taskGeneration &+= 1
        switch activeTab {
        case .agent: return
        case .edit:
            planTask?.cancel(); planTask = nil; planBusy = false; draft.selectedIntentID = nil; draft.planResult = nil
        case .qwen:
            qwenEditor.reset()
        case .colorMatch:
            matchTask?.cancel(); matchTask = nil; matchBusy = false; draft.matchResult = nil
        case .styleProfile, .models:
            styleTask?.cancel(); styleTask = nil; styleBusy = false; draft.styleResult = nil
            s.invalidateStylePairPreview()
        }
        s.previewParamsLive(nil)
    }

    private func closeWithoutApply() {
        draft.transitioningPresentation = false
        cancelPendingTasks()
        committed = false
        s.endStyleCollection()
        s.endStylePair()
        s.nativeAIRefPicking = false
        s.previewParamsLive(nil)
        if let entryShowBefore = s.nativeAIEntryShowBefore {
            s.showBefore = entryShowBefore
            s.nativeAIEntryShowBefore = nil
        }
        s.showNativeAI = false
        s.showNativeAISheet = false
        dismiss()
    }

    private func commitActiveResult() {
        guard !activeApplyBusy, !s.syncRunning, !s.editingLocked,
              let paramsToCommit = activeStagedParams, paramsToCommit != s.params else { return }
        let message: String
        switch activeTab {
        case .agent: return
        case .edit:
            message = L10n.tr("已应用原生 AI 参数，全部滑杆可继续微调")
        case .qwen:
            message = L10n.tr("已应用 Qwen AI 修图，可撤销")
        case .colorMatch:
            guard let bound = draft.matchReference, bound.stamp == PhotoSourceStamp.capture(bound.url) else {
                clearCurrentTabPreview()
                s.nativeAIRefError = L10n.tr("参考图已变化，请重新选择。")
                return
            }
            message = L10n.tr("已完成参考图对色（全部滑杆与曲线可继续微调）")
        case .styleProfile, .models:
            if let prof = activeStyleProfile, let res = draft.styleResult {
                message = res.status(prof)
            } else {
                message = L10n.tr("已应用个人风格参数，全部滑杆可继续微调")
            }
        }
        if activeTab == .styleProfile && s.stylePair != nil {
            guard s.commitStylePair() else { return }
        } else if activeTab == .styleProfile || activeTab == .models {
            guard let profile = activeStyleProfile, let res = draft.styleResult,
                  res.proof?.profileFile == StyleProfileStore.file(profile.id, in: s.styleProfileDirectory),
                  s.commitStylePreview(paramsToCommit, proof: res.proof, message: message) else { return }
        } else {
            guard s.applyAICandidate(paramsToCommit, statusMessage: message) else { return }
        }
        draft.transitioningPresentation = false
        committed = true
        s.nativeAIRefPicking = false
        s.nativeAIEntryShowBefore = nil
        s.showBefore = false
        draft.clearResultsForPhotoChange()
        s.showNativeAI = false
        s.showNativeAISheet = false
        dismiss()
    }

    private func runNativePlanLive(prompt: String) {
        guard let src = s.source else { return }
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == draft.trimmedInstruction else { return }
        let revision = draft.instructionRevision
        #if PHOS_APP_TESTING
        let gate = draft.plannerGate
        #endif
        planTask?.cancel()
        taskGeneration &+= 1
        let gen = taskGeneration
        let expectedPhotoID = s.current?.id
        syncBaseSnapshotIfNeeded()
        draft.planResult = nil
        s.previewParamsLive(nil)
        planBusy = true
        let base = draft.baseSnapshot
        let url = s.current?.url
        planTask = Task.detached(priority: .userInitiated) {
            #if PHOS_APP_TESTING
            await gate?()
            guard !Task.isCancelled else { return }
            #endif
            let disp = url.flatMap { Engine.disparityBokehMask(for: $0, target: src.extent) }
            if Task.isCancelled { return }
            let res = NativePhotoPlanner.plan(instruction: trimmed, source: src, base: base, disparityMask: disp)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled,
                      gen == taskGeneration,
                      activeTab == .edit,
                      s.current?.id == expectedPhotoID else { return }
                planBusy = false
                guard s.params == base, draft.instructionRevision == revision,
                      draft.trimmedInstruction == trimmed, draft.matches(photoID: expectedPhotoID, params: base) else { return }
                draft.planResult = res
                s.previewParamsLive(draft.stagedPlan)
            }
        }
    }

    private func pickReferenceImage() {
        matchTask?.cancel(); matchTask = nil; matchBusy = false
        draft.matchResult = nil
        s.previewParamsLive(nil)
        s.pickNativeAIReferenceImage(router: WorkspaceSheetRouter.panelOwner(for: s))
    }

    private func handleDroppedReference(_ providers: [NSItemProvider]) {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else { return }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in
                guard activeTab == .colorMatch else { return }
                selectReference(url)
            }
        }
    }

    private func selectReference(_ file: URL, credit: InspirationCredit? = nil, learned: ColorMatchEngine.LearnedStyle? = nil) {
        clearCurrentTabPreview()
        s.setNativeAIReferenceImage(file, copyID: nil, credit: credit, learned: learned)
        runColorMatchLive()
    }

    private func runColorMatchLive() {
        matchTask?.cancel()
        taskGeneration &+= 1
        matchBusy = false
        draft.matchResult = nil
        draft.matchReference = nil
        s.previewParamsLive(nil)
        guard let src = s.source, let u = refURL, let stamp = PhotoSourceStamp.capture(u),
              matchSettings.strength.isFinite, matchSettings.strength > 1e-6 else { return }
        let gen = taskGeneration
        let expectedPhotoID = s.current?.id
        matchBusy = true
        let base = draft.baseSnapshot
        let opts = matchSettings
        let copyID = refCopyID
        if s.nativeAIRefIsExport, let current = s.current, StylePairEstimator.sameFile(u, current.url) { matchBusy = false; return }
        let explicitParams = s.nativeAIRefIsExport ? EditParams()
            : ((u == s.referencePhotoURL && copyID == s.referenceCopyID) ? s.lockedReferenceParams : nil)
        matchTask = Task.detached(priority: .userInitiated) {
            guard let refCI = AppState.colorMatchSource(u, copyID: copyID, explicitParams: explicitParams) else {
                await MainActor.run {
                    guard gen == taskGeneration, s.nativeAIRefURL == u else { return }
                    matchBusy = false
                    draft.matchResult = nil
                    s.nativeAIRefError = "无法读取参考图「\(u.lastPathComponent)」，已清除上一张对色结果"
                    if activeTab == .colorMatch && s.current?.id == expectedPhotoID {
                        s.previewParamsLive(nil)
                    }
                }
                return
            }
            if Task.isCancelled { return }
            let res = ColorMatchEngine.solve(source: src, reference: refCI, base: base, options: opts, shouldCancel: { Task.isCancelled })
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled,
                      gen == taskGeneration,
                      activeTab == .colorMatch,
                      s.current?.id == expectedPhotoID,
                      s.nativeAIRefURL == u else { return }
                guard stamp == PhotoSourceStamp.capture(u), s.nativeAIRefCopyID == copyID, s.params == base else {
                    matchBusy = false
                    s.nativeAIRefError = L10n.tr("参考图已变化，请重新选择。")
                    return
                }
                s.nativeAIRefError = nil
                draft.matchReference = (u, copyID, stamp)
                draft.matchResult = res
                matchBusy = false
                s.previewParamsLive(res.params)
            }
        }
    }

    private func runStyleProfileLive(_ prof: PersonalStyleProfile) {
        guard s.styleCollection == nil, let url = s.current?.url, s.source != nil, s.loadedPhotoID == s.current?.id else { return }
        styleTask?.cancel()
        taskGeneration &+= 1
        let gen = taskGeneration
        let expectedPhotoID = s.current?.id
        let expectedProfileID = prof.id
        styleBusy = true
        draft.styleResult = nil
        s.previewParamsLive(nil)
        let base = draft.baseSnapshot
        let str = draft.styleStrength
        let copyID = s.current?.virtualCopyID
        let mode = draft.styleMode
        let directory = s.styleProfileDirectory
        guard str.isFinite, str > 0 else { styleBusy = false; return }
        styleTask = Task.detached(priority: .userInitiated) {
            let result = PersonalStyleEngine.apply(profile: prof, toFile: url, base: base, strength: str,
                                                    copyID: copyID, mode: mode, directory: directory, requireArchive: true)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled,
                      gen == taskGeneration,
                      (activeTab == .styleProfile || activeTab == .models),
                      s.current?.id == expectedPhotoID,
                      s.styleCollection == nil, activeStyleProfile?.id == expectedProfileID else { return }
                styleBusy = false
                guard draft.styleStrength == str, draft.styleMode == mode, s.params == base else { return }
                let advice = L10n.tr("原图、版本、调整或成片已变化。请重新反解，或选择「按画面适配」。")
                guard let res = result, s.styleProofIsCurrent(res.proof) else {
                    s.styleTrainingNote = prof.confirmedPair != nil && mode == .automatic
                        ? advice : L10n.tr("照片、版本、成片或档案已变化，请重新预览。")
                    return
                }
                if s.styleTrainingNote == advice { s.styleTrainingNote = "" }
                draft.styleResult = res
                s.previewParamsLive(res.params)
            }
        }
    }

}

/// 扩展与端侧 Core ML 模型管理独立弹窗（不再混占日常 AI 修图浮层）。
struct ModelHubSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var modelStatuses: [AIModelSlotStatus] = []
    @State private var modelNote: String = ""
    @State private var preferChinaMirror: Bool = AIModelHub.defaultUseChinaMirror
    @ObservedObject private var install = ExtensionInstallSession.shared
    @State private var installOwner = UUID()
    @State private var qwenInstallID: UUID?
    private var activeDownloadSlot: AIModelSlot? {
        guard case .model(let slot) = install.job else { return nil }
        return slot
    }
    private var importingSlot: AIModelSlot? {
        guard case .local(let slot, _) = install.job else { return nil }
        return slot
    }
    private var batchDownloadActive: Bool { install.job == .models }
    private var lutDownloadActive: Bool { install.job == .films }
    private var libRawDownloadActive: Bool { install.job == .libRaw }
    private var ownsQwenInstall: Bool {
        qwenInstaller.isInstalling && qwenInstallID != nil && qwenInstallID == qwenInstaller.installationID
    }
    private var needsLeaveConfirmation: Bool {
        (install.owner == installOwner && install.canCancel) || (ownsQwenInstall && !qwenInstaller.isCancelling)
    }
    private var visibleNote: String {
        if importingSlot != nil { return L10n.tr("正在导入本地模型，关闭后会继续安装。") }
        if install.busy || (install.owner == installOwner && modelNote.isEmpty) { return install.message }
        return modelNote
    }
    @State private var lutInstalledCount: Int = 0
    @State private var libRawInstalled: Bool = false
    @State private var libRawStatusSummary: String = ""
    @ObservedObject private var qwenInstaller = PhotoAIEnvironmentInstaller.shared
    @State private var leavePrompt = false

    private var anyHubBusy: Bool {
        install.busy || qwenInstaller.isInstalling
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.tr("扩展与端侧 Core ML 模型中心"), systemImage: "shippingbox")
                    .font(.title3.bold())
                Spacer()
                // N09：下载/安装进行中关闭会先确认（继续下载 or 取消下载并离开）。
                Button(L10n.tr("关闭")) { requestClose() }
                    .keyboardShortcut(.cancelAction)
            }

            Text(L10n.tr("所有可选 Core ML 模型均存放在 ~/Library/Application Support/Phos/Models，未安装时各功能均可使用内置零模型 Metal/Vision 算法正常运作。"))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Toggle(L10n.tr("优先使用国内镜像 (hf-mirror.com)"), isOn: $preferChinaMirror)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .disabled(anyHubBusy)
                Spacer()
                if batchDownloadActive {
                    ProgressView().controlSize(.mini)
                    Button(L10n.tr("取消")) { install.cancel() }.disabled(!install.canCancel)
                        .controlSize(.small)
                } else {
                    Button(L10n.tr("一键安装全部未装模型")) { start(.models) }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .controlSize(.small)
                        .disabled(anyHubBusy || modelStatuses.filter(\.slot.supportsRemoteDownload).allSatisfy(\.installed))
                }
            }

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(modelStatuses) { st in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: st.installed ? "checkmark.seal.fill" : "shippingbox")
                                .font(.system(size: 16))
                                .foregroundStyle(st.installed ? WorkspaceTokens.success : .secondary)
                                .frame(width: 22)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(L10n.tr(st.slot.title)).font(.system(size: 12, weight: .semibold))
                                    if let sz = st.sizeText {
                                        Text(sz).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                                    }
                                    Text(st.slot.fileName).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                                }
                                Text(L10n.tr(st.slot.fallbackDescription))
                                    .font(.system(size: 10)).foregroundStyle(.secondary)
                            }

                            Spacer()

                            if activeDownloadSlot == st.slot || importingSlot == st.slot {
                                ProgressView().controlSize(.mini)
                                if activeDownloadSlot == st.slot {
                                    Button(L10n.tr("取消")) { install.cancel() }.disabled(!install.canCancel).controlSize(.mini)
                                }
                            } else if st.slot.supportsRemoteDownload {
                                Button(L10n.tr(st.installed ? "重新下载" : "下载安装")) { start(.model(st.slot)) }
                                    .controlSize(.mini)
                                    .disabled(anyHubBusy)
                            } else {
                                Button(L10n.tr(st.installed ? "替换本地模型…" : "从本地导入…")) { importModel(st.slot) }
                                    .controlSize(.mini)
                                    .disabled(anyHubBusy)
                            }

                            Menu {
                                Button(L10n.tr(st.installed ? "从本地替换…" : "从本地导入…")) { importModel(st.slot) }
                                    .disabled(anyHubBusy)
                                if let cmd = st.slot.installScriptCommand(preferMirror: preferChinaMirror) {
                                    Button(L10n.tr("复制终端安装命令（高级）")) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(cmd, forType: .string)
                                        modelNote = L10n.tr("已复制终端安装命令：\(cmd)")
                                    }
                                }
                                if st.installed && (st.slot != .aestheticBase || NeuralAestheticEngine.shared.isUserInstalledModel) {
                                    Divider()
                                    let restoresBundled = st.slot == .aestheticBase && NeuralAestheticEngine.shared.bundledModelURL != nil
                                    Button(restoresBundled ? L10n.tr("移除自装版本，恢复内置") : L10n.tr("移除"), role: .destructive) { removeModel(st.slot) }
                                        .disabled(anyHubBusy)
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle").font(.system(size: 12))
                            }
                            .menuStyle(.borderlessButton)
                            .fixedSize()
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
                    }

                    Divider().padding(.vertical, 2)

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: lutInstalledCount >= FilmLUTHub.totalCuratedCount ? "checkmark.seal.fill" : "film.stack")
                            .font(.system(size: 16))
                            .foregroundStyle(lutInstalledCount >= FilmLUTHub.totalCuratedCount ? WorkspaceTokens.success : WorkspaceTokens.accent)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(L10n.tr("34 款精选胶片 LUT 包（sRGB 适配）")).font(.system(size: 12, weight: .semibold))
                                Text("\(lutInstalledCount)/\(FilmLUTHub.totalCuratedCount)")
                                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            Text(L10n.tr("含 Portra / Ektar / 富士模拟 / Kodak 2383 D65，自动分片拉取（约 35 MB）并保留「我的LUT」"))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if lutDownloadActive {
                            ProgressView().controlSize(.mini)
                            Button(L10n.tr("取消")) { install.cancel() }.disabled(!install.canCancel).controlSize(.mini)
                        } else {
                            Button(L10n.tr(lutInstalledCount >= FilmLUTHub.totalCuratedCount ? "校验补全" : "一键下载安装")) {
                                start(.films)
                            }
                            .controlSize(.mini)
                            .disabled(anyHubBusy)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: libRawInstalled ? "checkmark.seal.fill" : "camera.aperture")
                            .font(.system(size: 16))
                            .foregroundStyle(libRawInstalled ? WorkspaceTokens.success : WorkspaceTokens.accent)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("LibRaw 扩展相机解码（支持新机身与富士 X-Trans）"))
                                .font(.system(size: 12, weight: .semibold))
                            Text(L10n.tr(libRawStatusSummary.isEmpty ? "未安装扩展解码库" : libRawStatusSummary))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.tr("相机清单…")) {
                            requestClose(openCameraSupport: true)
                        }
                        .controlSize(.mini)
                        .disabled(anyHubBusy)
                        if !libRawInstalled {
                            if libRawDownloadActive {
                                ProgressView().controlSize(.mini)
                                Button(L10n.tr("取消")) { install.cancel() }.disabled(!install.canCancel).controlSize(.mini)
                            } else {
                                Button(L10n.tr("一键安装")) { start(.libRaw) }
                                    .controlSize(.mini)
                                    .disabled(anyHubBusy)
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))

                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: qwenInstaller.isFullyReady ? "checkmark.seal.fill" : "cpu")
                            .font(.system(size: 16))
                            .foregroundStyle(qwenInstaller.isFullyReady ? WorkspaceTokens.success : WorkspaceTokens.accent)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(L10n.tr("Qwen3-VL-4B 多模态 AI 修图（含 DPO-v4d 权重）"))
                                    .font(.system(size: 12, weight: .semibold))
                                Text(L10n.tr(qwenInstaller.isFullyReady ? "已就绪" : (qwenInstaller.isBaseModelReady && qwenInstaller.isVenvReady ? "缺微调权重" : "未安装")))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            Text(L10n.tr("自动检查/安装 Python 3.11、MLX 运行环境、3.1 GB 底模与 244 MB DPO-v4d 权重"))
                                .font(.system(size: 10)).foregroundStyle(.secondary)
                            if qwenInstaller.isInstalling || !qwenInstaller.statusText.isEmpty {
                                Text(qwenInstaller.statusText)
                                    .font(.system(size: 10))
                                    .foregroundStyle(WorkspaceTokens.accent)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if qwenInstaller.isInstalling {
                            ProgressView().controlSize(.mini)
                            Button(L10n.tr("取消")) { qwenInstaller.cancel() }.controlSize(.mini)
                        } else {
                            if qwenInstaller.isBaseModelReady && qwenInstaller.isVenvReady && !qwenInstaller.isAdapterInstalled {
                                Button(L10n.tr("补装 DPO-v4d")) {
                                    qwenInstaller.startOneClickInstall(preferChinaMirror: preferChinaMirror, adapterOnly: true)
                                    qwenInstallID = qwenInstaller.installationID
                                }
                                .controlSize(.mini)
                                .disabled(anyHubBusy)
                            }
                            Button(L10n.tr(qwenInstaller.isFullyReady ? "校验/更新" : "一键配置环境")) {
                                qwenInstaller.startOneClickInstall(preferChinaMirror: preferChinaMirror, adapterOnly: false)
                                qwenInstallID = qwenInstaller.installationID
                            }
                            .controlSize(.mini)
                            .disabled(anyHubBusy)
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.045)))
                }
            }

            if !visibleNote.isEmpty {
                HStack {
                    Text(visibleNote).font(.caption)
                        .foregroundStyle(visibleNote.contains("未完成") || visibleNote.contains("失败") ? WorkspaceTokens.error : WorkspaceTokens.accent)
                        .lineLimit(2).help(visibleNote)
                    if install.needsTools {
                        Button(L10n.tr("安装 Apple 命令行工具（弹框点安装即可）")) { install.requestCommandLineTools() }
                    }
                }
            }
        }
        .padding(22)
        .frame(width: 680, height: 540)
        .task(id: install.job) {
            qwenInstaller.refreshStatus()
            await refreshStatusesAsync()
        }
        .interactiveDismissDisabled(needsLeaveConfirmation)
        .alert(L10n.tr("仍在下载或安装扩展"), isPresented: $leavePrompt) {
            Button(L10n.tr("继续下载"), role: .cancel) {}
            Button(L10n.tr("取消下载并离开"), role: .destructive) {
                cancelOwnedTasks()
                dismiss()
            }
        } message: {
            Text(L10n.tr("关闭会取消当前下载；已完成的部分会保留，重新打开后可继续下载。"))
        }
        .onDisappear { cancelOwnedTasks() }
    }

    private func cancelOwnedTasks() {
        if install.owner == installOwner { install.cancel() }
        if ownsQwenInstall { qwenInstaller.cancel() }
    }

    /// N09：模型中心关闭按钮——空闲直接关；有任务时先确认，不静默取消。
    private func requestClose(openCameraSupport: Bool = false) {
        guard needsLeaveConfirmation else {
            dismiss()
            if openCameraSupport { s.showCameraSupport = true }
            return
        }
        leavePrompt = true
    }

    private func refreshStatusesAsync() async {
        let snap = await Task.detached(priority: .utility) {
            (
                AIModelHub.shared.slots,
                FilmLUTHub.shared.installedCuratedCount,
                LibRawEngine.shared.isAvailable,
                LibRawEngine.shared.statusSummary
            )
        }.value
        guard !Task.isCancelled else { return }
        modelStatuses = snap.0
        lutInstalledCount = snap.1
        libRawInstalled = snap.2
        libRawStatusSummary = snap.3
    }

    private func start(_ job: ExtensionInstallSession.Job) {
        guard !anyHubBusy else { return }
        modelNote = ""
        install.start(job, owner: installOwner, mirror: preferChinaMirror, state: s)
    }

    @MainActor
    static func makeImportPanel(for slot: AIModelSlot) -> NSOpenPanel {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false
        // On macOS 27 setting allowedContentTypes to [.item] resets canChooseDirectories.
        // CLIP needs its enclosing folder. Other slots also accept standalone packages.
        p.canChooseFiles = slot != .semanticSearch
        p.canChooseDirectories = true
        p.message = slot == .aestheticBase
            ? L10n.tr("选择训练导出的 AestheticBase.mlpackage / .zip / .mlmodelc")
            : (slot == .semanticSearch
               ? L10n.tr("选择包含 CLIPImage / CLIPText 与 CLIPVocab.txt 的模型文件夹")
               : L10n.tr("选择 \(slot.fileName) 或 .mlpackage 模型"))
        return p
    }

    private func importModel(_ slot: AIModelSlot) {
        guard !anyHubBusy else { return }
        let p = Self.makeImportPanel(for: slot)
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = p.url else { return }
            start(.local(slot, url))
        }
        if let window = NSApp.keyWindow { p.beginSheetModal(for: window, completionHandler: finish) }
        else { p.begin(completionHandler: finish) }
    }

    private func removeModel(_ slot: AIModelSlot) {
        do {
            try AIModelHub.shared.remove(slot: slot)
            modelNote = slot == .aestheticBase && NeuralAestheticEngine.shared.isBundledModel
                ? L10n.tr("已恢复内置模型") : L10n.tr("已移除 \(slot.fileName)")
            NotificationCenter.default.post(name: .phosAIModelsChanged, object: nil)
            s.render()
            Task { await refreshStatusesAsync() }
        } catch {
            modelNote = error.localizedDescription
        }
    }


}

/// 完整弹窗与模型中心路由入口（支持从 AI 小窗展开大窗，以及 `.models` 模型中心）。
struct NativeAISheet: View {
    @EnvironmentObject var s: AppState
    var body: some View {
        if s.nativeAITab == .models {
            ModelHubSheet()
        } else {
            NativeAIWorkspaceView(expanded: true)
        }
    }
}
