import AppKit
import SwiftUI
import Combine
import UniformTypeIdentifiers

@MainActor
final class WorkspaceWindowModel: ObservableObject {
    let state: AppState
    let session: WorkspaceSessionState
    let selection: PhotoSelectionController
    let environment = WorkspaceEnvironment()
    let router: WorkspaceSheetRouter
    weak var window: NSWindow? { didSet { state.hostWindow = window } }
    private(set) var folderPanel: NSOpenPanel?
    private var languageObservation: AnyCancellable?
    private var themeObservation: AnyCancellable?

    init(state: AppState, session: WorkspaceSessionState? = nil) {
        self.state = state
        self.session = session ?? WorkspaceSessionState()
        selection = PhotoSelectionController(state: state)
        router = WorkspaceSheetRouter(state: state)
        state.workspaceSession = self.session
        languageObservation = NotificationCenter.default.publisher(for: AppLanguage.didChange).sink { [weak self] _ in
            self?.state.objectWillChange.send(); self?.objectWillChange.send()
        }
        themeObservation = NotificationCenter.default.publisher(for: AppTheme.didChange).sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func finishEditing() {
        state.parameterNudge.flushPendingCommit()
        selection.finishEditing()
    }
    func undo() { state.undo() }
    func redo() { state.redo() }
    func fit() {
        state.oneToOne = false
        session.viewport.mode = .fit
        state.canvasResetID = UUID()
    }
    func openFolder() {
        guard !state.syncRunning, let window, window.attachedSheet == nil, folderPanel == nil, router.presented == nil else { return }
        finishEditing()
        guard state.confirmLeaveCurrentPhotoInUI(on: window) else { return }
        let panel = Self.makeFolderPanel(directory: state.folder)
        folderPanel = panel
        router.nativePanelOpen = true
        // The current host also reproduces a disabled directory confirmation in a
        // minimal AppKit sheet. The native application-modal panel validates normally.
        let response = panel.runModal()
        folderPanel = nil
        router.nativePanelOpen = false
        if response == .OK, let url = panel.url { state.openFolder(url) }
        DispatchQueue.main.async { [weak self] in self?.router.resumePending() }
    }
    static func makeFolderPanel(directory: URL?, canCreateDirectories: Bool = false) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = canCreateDirectories
        panel.allowedContentTypes = [.folder]
        panel.prompt = L10n.tr("选择文件夹")
        panel.directoryURL = directory
        return panel
    }
    func toggleSidebars() {
        let anyVisible = session.browserVisible || session.inspectorVisible
        session.browserVisible = !anyVisible
        session.inspectorVisible = !anyVisible
    }
    func toggleFullscreen() {
        window?.toggleFullScreen(nil)
    }
    func present(_ route: WorkspacePresentation) {
        finishEditing()
        router.request(route)
    }
    func savePreset() {
        guard let window, window.attachedSheet == nil, router.presented == nil, state.source != nil else { return }
        finishEditing()
        let alert = NSAlert(); alert.messageText = L10n.tr("保存预设")
        alert.addButton(withTitle: L10n.tr("保存")); alert.addButton(withTitle: L10n.tr("取消"))
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = L10n.tr("预设名称"); alert.accessoryView = field
        router.nativePanelOpen = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            self.router.nativePanelOpen = false
            defer { DispatchQueue.main.async { [weak self] in self?.router.resumePending() } }
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            var presets = self.state.loadPresets()
            presets.append(Preset(name: name, params: self.state.params)); self.state.savePresets(presets)
        }
    }
}

private struct WorkspaceCommandsKey: FocusedValueKey { typealias Value = WorkspaceWindowModel }
extension FocusedValues {
    var workspaceCommands: WorkspaceWindowModel? {
        get { self[WorkspaceCommandsKey.self] }
        set { self[WorkspaceCommandsKey.self] = newValue }
    }
}

struct WorkspaceWindow: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @StateObject private var model: WorkspaceWindowModel
    #if PHOS_QA
    private static var didOpenQAFixture = false
    #endif
    init(state: AppState? = nil) { _model = StateObject(wrappedValue: WorkspaceWindowModel(state: state ?? AppState())) }
    var body: some View {
        WorkspaceWindowContent(model: model, router: model.router)
            .environmentObject(model.state)
            .focusedSceneValue(\.workspaceCommands, model)
            .task {
                model.state.checkForUpdates(silent: true)
                #if PHOS_QA
                if !Self.didOpenQAFixture, model.state.folder == nil {
                    Self.didOpenQAFixture = true
                    WorkspaceReviewBench.launchBegin = ProcessInfo.processInfo.systemUptime
                    model.state.openFolder(QAWorkspace.fixtureFolder)
                }
                #endif
                #if !PHOS_TESTING && !PHOS_APP_TESTING && !PHOS_QA
                if ProcessInfo.processInfo.environment["PHOS_DISABLE_ONBOARDING"] != "1",
                   !UserDefaults.standard.bool(forKey: "phos.onboarding.completed.v1"),
                   model.state.folder == nil {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    if model.state.folder == nil && !model.state.showWelcomeGuide {
                        model.state.showWelcomeGuide = true
                    }
                }
                #endif
            }
    }
}

private struct WorkspaceWindowContent: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var router: WorkspaceSheetRouter
    @AppStorage("rf.appearance") private var appearance = "system"
    var body: some View {
        WorkspaceHost(model: model)
            .ignoresSafeArea()
            .frame(minWidth: WorkspaceLayout.minimumSize.width, minHeight: WorkspaceLayout.minimumSize.height)
            .overlay(alignment: .bottomTrailing) {
                AgentActivity(agent:model.state.photoAgent) { model.perform(.agentWorkspace) }
                    .tint(WorkspaceTokens.accent)
                    .environment(\.workspaceAccessibility, model.environment.accessibility)
                    .environment(\.workspaceNativeGlassDisabled, model.environment.disableNativeGlass)
                    .padding(WorkspaceTokens.Space.lg)
            }
            // X01：导出回执条（真实文件名 + 在访达显示 + 查看报告），浮在工作区底部上方。
            .overlay(alignment: .bottom) {
                ExportReceiptBar(session: model.session)
                    .environmentObject(model.state)
                    .tint(WorkspaceTokens.accent)
                    .environment(\.workspaceAccessibility, model.environment.accessibility)
                    .environment(\.workspaceNativeGlassDisabled, model.environment.disableNativeGlass)
                    .buttonStyle(WorkspaceButtonStyle())
            }
            .environment(\.locale, AppLanguage.shared.locale)
            .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
            .sheet(item: Binding(get: { router.presented }, set: { if $0 == nil { router.beginDismissal() } }),
                   onDismiss: { router.didDismiss() }) { route in
                WorkspaceSheetContent(route: route, model: model)
                    .environmentObject(model.state)
                    .environment(\.locale, AppLanguage.shared.locale)
                    .environment(\.workspaceAccessibility, model.environment.accessibility)
                    .environment(\.workspaceNativeGlassDisabled, model.environment.disableNativeGlass)
                    .workspaceSheetSurface()
            }
            .onExitCommand {
                if model.session.quickReviewActive { model.session.quickReviewActive = false }
                else if model.state.cropSession != nil { model.state.cancelCrop() }
                else if model.state.parameterEdits.token != nil { model.state.parameterEdits.invalidate() }
                else { model.state.cancelMaskDrawing() }
            }
    }
}

private struct WorkspaceSheetContent: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    let route: WorkspacePresentation
    @ObservedObject var model: WorkspaceWindowModel
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder var body: some View {
        switch route {
        case .photoAI: PhotoAISheet()
        case .nativeAI: NativeAISheet()
        case .modelHub: ModelHubSheet()
        case .welcomeGuide: WelcomeGuideSheet()
        case .themeCustomizer: ThemeCustomizationSheet()
        case .userManual: InteractiveManualSheet()
        case .shortcuts: ShortcutGuideSheet()
        case .cameraSupport: CameraSupportSheet()
        case .export: ExportSheet(router: model.router)
        case .batch: BatchSheet(router: model.router)
        case .batchExportReport: BatchExportReportSheet()
        case .proofingExport: ProofingExportSheet()
        case .clientReceipts: ClientReceiptSheet(router: model.router)
        case .cloudGalleries: CloudflareGalleriesSheet()
        case .contactSheet: ContactSheetExportSheet()
        case .merge: MergeSheet()
        case .sync: SyncSheet()
        case .snapshots: SnapshotSheet()
        case .batchRename: BatchRenameSheet()
        case .organizeFiles: OrganizeFilesSheet()
        case .cardImport: CardImportSheet()
        case .error:
            if let report = model.state.lastTrashReport, model.router.errorMessage == report.checklist {
                TrashReportSheet(report: report)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Label(L10n.tr("操作未完成"), systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(WorkspaceTokens.error)
                    ScrollView {
                        Text(L10n.tr(model.router.errorMessage))
                            .font(.system(size: 12))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    HStack {
                        Button(L10n.tr("复制错误信息")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(L10n.tr(model.router.errorMessage), forType: .string)
                        }
                        .controlSize(.small)
                        Spacer()
                        Button(L10n.tr("好")) { dismiss() }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .keyboardShortcut(.defaultAction)
                    }
                }.padding(24).frame(width: 420)
            }
        case .update:
            UpdateSheetView(model: model)
        }
    }
}

private struct UpdateSheetView: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var state: AppState
    @Environment(\.dismiss) private var dismiss

    init(model: WorkspaceWindowModel) {
        self.model = model
        self._state = ObservedObject(wrappedValue: model.state)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let info = state.availableUpdate {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(WorkspaceTokens.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("发现新版本"))
                            .font(.system(size: 16, weight: .semibold))
                        Text("v\(UpdateChecker.currentVersion) → v\(info.version)" + (info.released.map { " · \($0)" } ?? ""))
                            .font(.monospacedDigit(.system(size: 11.5))())
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                    Spacer()
                }

                if let notes = info.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    ScrollView {
                        Text(notes)
                            .font(.system(size: 12))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 130)
                    .padding(10)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }

                phaseStatusView

                HStack(spacing: 8) {
                    if info.page != nil && !state.updatePhase.isBusy {
                        Button(L10n.tr("网页下载")) {
                            state.openUpdatePage()
                            dismiss()
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                    }
                    Spacer()
                    if state.updatePhase.isBusy {
                        if case .downloading = state.updatePhase {
                            Button(L10n.tr("取消")) {
                                state.cancelInAppUpdate()
                            }
                            .buttonStyle(WorkspaceButtonStyle())
                        }
                    } else {
                        Button(L10n.tr("稍后")) {
                            dismiss()
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                        .keyboardShortcut(.cancelAction)
                        if !info.downloadURLs.isEmpty {
                            let isFailed: Bool = {
                                if case .failed = state.updatePhase { return true }
                                return false
                            }()
                            Button(L10n.tr(isFailed ? "重试" : "立即下载并更新")) {
                                state.startInAppUpdate()
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .keyboardShortcut(.defaultAction)
                        } else {
                            Button(L10n.tr("前往下载")) {
                                state.openUpdatePage()
                                dismiss()
                            }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .keyboardShortcut(.defaultAction)
                        }
                    }
                }
            } else {
                Label(L10n.tr("检查更新"), systemImage: state.updateNotice == nil ? "checkmark.circle.fill" : "info.circle")
                    .font(.headline)
                Text(state.updateNotice ?? L10n.tr("已是最新版本 \(UpdateChecker.currentVersion)。"))
                    .textSelection(.enabled)
                HStack {
                    Spacer()
                    Button(L10n.tr("好")) { dismiss() }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 440)
        .interactiveDismissDisabled(state.updatePhase.blocksSheetDismissal)
    }

    @ViewBuilder
    private var phaseStatusView: some View {
        switch state.updatePhase {
        case .idle, .checking:
            EmptyView()
        case .downloading(let progress, let received, let expected):
            VStack(alignment: .leading, spacing: 5) {
                if expected > 0 {
                    ProgressView(value: min(1, max(0, progress)))
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
                HStack {
                    Text(L10n.tr("正在下载安装包…"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Spacer()
                    Text(expected > 0
                         ? "\(BridgeFolderStore.formatFileSize(received)) / \(BridgeFolderStore.formatFileSize(expected))"
                         : BridgeFolderStore.formatFileSize(received))
                        .font(.monospacedDigit(.system(size: 11))())
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
        case .verifying:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("正在校验安装包与签名…"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
        case .installing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("正在替换应用并备份旧版…"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
        case .relaunching:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("更新完成，即将重启 Phos…"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.success)
            }
        case .failed(let msg):
            Text(msg)
                .font(.system(size: 11.5))
                .foregroundStyle(WorkspaceTokens.error)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
