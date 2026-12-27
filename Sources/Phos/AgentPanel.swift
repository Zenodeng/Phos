import SwiftUI
import AppKit

struct AgentActivity: View {
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var agent: PhosAgent
    var show: () -> Void
    var body: some View {
        if agent.external || agent.relay != nil || agent.busy {
            HStack(spacing:WorkspaceTokens.Space.xs) {
                Button(action:show) {
                    Label(agent.workBuddy != nil ? L10n.tr("WorkBuddy 工作中") : agent.busy ? L10n.tr("Codex 工作中") : L10n.tr("MCP 已开启"),systemImage:"link")
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .padding(.horizontal,WorkspaceTokens.Space.sm)
                        .padding(.vertical,WorkspaceTokens.Space.xs)
                        .workspaceGlassChip(compact:true)
                }
                .buttonStyle(WorkspaceButtonStyle(chrome:false))
                .help(L10n.tr("我的 Agent"))
                WorkspaceIconButton(symbol:"stop.circle.fill",title:agent.desktopBusy ? "断开照片" : "停止并断开连接") {
                    agent.stopCodex()
                    agent.disconnect()
                }
            }
            .font(.callout).controlSize(.mini)
        }
    }
}

struct PhosAgentPanel: View {
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var agent: PhosAgent
    @ObservedObject var state: AppState
    let expanded: Bool
    @Environment(\.workspaceAccessibility) private var accessOptions
    @State private var showSetup = false
    @State private var copied = false
    @State private var handoffChangeCount: Int?
    @State private var workBuddyApps: [URL] = []
    @State private var workBuddyClients: [AgentWorkBuddy] = []
    @State private var confirmSwitch = false
    @State private var showBatch = false
    @State private var recentRooms = [AgentRoom]()
    private var ready: Bool { state.current != nil && state.current?.id == state.loadedPhotoID && state.source != nil }
    private var available: Bool { agent.useRelay || agent.room != nil || PhosCodex.executable != nil }
    private var canChat: Bool { agent.useRelay || ready || agent.room != nil }
    private var shared: Bool { agent.room != nil || agent.relay != nil }
    private var historyHeight: CGFloat {
        if showSetup || showBatch { return expanded ? 132 : 84 }
        if agent.relay != nil { return expanded ? 184 : 128 }
        return expanded ? 212 : 160
    }
    private var accessNote: String {
        if agent.useRelay {
            if agent.resumableTurns > 0 {
                if agent.resumableTurns == 1 { return L10n.tr("共享已到期。可重新共享上次问答，或开始空白对话。照片权限已收回。") }
                return String(format:L10n.tr("共享已到期。可重新共享最近 %d 组问答，或开始空白对话。照片权限已收回。"),agent.resumableTurns)
            }
            if agent.relay == nil { return L10n.tr("写下问题，再把接续指令粘贴到 WorkBuddy 或其他本机 Agent。仅共享这里的问答，15 分钟后关闭。") }
            if agent.workBuddy != nil {
                return L10n.tr("正在使用 WorkBuddy 命令行。答复会回到这里，问答和已授权的预览可能发往云端。")
            }
            if !workBuddyClients.isEmpty, agent.canRunWorkBuddy || agent.relay?.lastReadInPhos == true {
                return L10n.tr("在 WorkBuddy 菜单直接处理，或复制指令到桌面端。问答和已授权的预览可能发往云端。")
            }
            if agent.relay?.hasConnected == true {
                return L10n.tr("在同一任务里说「再读 Phos 并回传」。问答和已授权的预览可能发往云端。")
            }
            return L10n.tr("将接续指令粘贴到指定任务并发送。问答和已授权的预览可能发往云端。")
        }
        if agent.room == nil {
            return ready ? L10n.tr("新建共享对话会带入近期消息并开启本机 MCP。指令、参数与获准的预览可能发往云端。")
                : L10n.tr("可先新建或接续共享对话。消息保存在 Codex，打开照片并授权后才能修图。")
        }
        return agent.external ? L10n.tr("对话保存在 Codex。本机同一账户可通过 MCP 访问获准照片，切图或 15 分钟后断开。")
            : L10n.tr("聊天仍然同步。照片访问已关闭，重新授权后可继续修图。")
    }
    private var tooLong: Bool {
        agent.prompt.count > 4000 || (agent.useRelay && agent.prompt.utf8.count > 24000)
    }
    private var sendable: Bool {
        canChat && available && !agent.pairing && !agent.busy && agent.workBuddy == nil && agent.relay?.pending == nil &&
            agent.resumableTurns == 0 && !agent.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !tooLong
    }

    var body: some View {
        VStack(alignment:.leading,spacing:WorkspaceTokens.Space.sm) {
            HStack(spacing:WorkspaceTokens.Space.xs) {
                WorkspaceGlassSegmentedControl(selection:Binding(get:{ agent.useRelay },set:{ value in
                    guard value != agent.useRelay else { return }
                    if agent.active || !agent.events.isEmpty || !agent.prompt.isEmpty { confirmSwitch = true }
                    else { agent.chooseRelay(value) }
                }),options:[false,true],fillWidth:false) { relay in
                    Text(verbatim:relay ? "WorkBuddy / MCP" : "Codex")
                }.accessibilityElement(children:.contain).accessibilityLabel(L10n.tr("选择 Agent"))
                    .disabled(agent.busy || agent.pairing || agent.batch.running || agent.workBuddy != nil)
                    .confirmationDialog(L10n.tr("切换 Agent 会结束当前连接并清空面板，已保存的调整会保留。"),isPresented:$confirmSwitch,titleVisibility:.visible) {
                        Button(L10n.tr("切换 Agent"),role:.destructive) { agent.chooseRelay(!agent.useRelay) }
                        Button(L10n.tr("取消"),role:.cancel) {}
                    }
                Spacer()
                if agent.workBuddy != nil {
                    ProgressView().controlSize(.small)
                    Button(L10n.tr("停止")) { agent.stopWorkBuddy() }
                } else if agent.pairing {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在连接…")).foregroundStyle(WorkspaceTokens.secondaryText)
                } else if agent.busy {
                    ProgressView().controlSize(.small)
                    if agent.desktopBusy {
                        Button(L10n.tr("在桌面端查看")) { agent.openRoom() }
                    } else {
                        Button(L10n.tr(agent.queued ? "取消排队" : "停止")) { agent.stopCodex() }
                    }
                } else {
                    Button(L10n.tr(shared ? "结束共享" : "新对话")) { agent.reset() }
                        .help(L10n.tr(agent.room == nil ? "清空对话并关闭当前授权" : "退出对话并关闭照片访问，之后仍可接续。"))
                }
            }.lineLimit(1).minimumScaleFactor(0.8)
            if !available {
                Text(L10n.tr("未找到 Codex，请安装并登录 Codex。")).foregroundStyle(WorkspaceTokens.secondaryText)
            }
            if agent.useRelay { relayControls } else { roomControls }
            Text(accessNote)
                .font(.caption).monospacedDigit().foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal:false,vertical:true)
            HStack(spacing:WorkspaceTokens.Space.sm) {
                Toggle(L10n.tr("共享预览"), isOn:$agent.sharePreview)
                    .help(L10n.tr("允许 Agent 查看已授权照片的缩略图，可能发往云端。"))
                Toggle(L10n.tr("允许调整"), isOn:$agent.allowEdits).disabled(state.editingLocked)
                    .help(L10n.tr("调整和精选标记保存到旁档，不改原片。"))
                Spacer()
                if agent.canRestore {
                    Button(L10n.tr("撤销调整")) { agent.restore() }.disabled(!agent.allowEdits || agent.busy)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .toggleStyle(.checkbox).disabled(!ready || agent.chatOnly || agent.pairing)
            // A lazy stack can retain the old estimated offset after long,
            // variable-height replies disappear. Replace just the scroll view.
            conversation.id(agent.eventLogID)
            HStack(alignment:.bottom,spacing:WorkspaceTokens.Space.sm) {
                TextField(L10n.tr("描述想要的效果…"),text:$agent.prompt,axis:.vertical)
                    .textFieldStyle(WorkspaceTextFieldStyle()).lineLimit(1...4)
                    .accessibilityLabel(L10n.tr("描述想要的效果…"))
                    .disabled(!canChat)
                    .onSubmit { if sendable { agent.send(state) } }
                WorkspaceIconButton(symbol:"arrow.up",title:agent.useRelay ? "提交给外部 Agent" : "发送给 Codex",disabled:!sendable) {
                    if sendable { agent.send(state) }
                }
                .controlSize(.mini)
            }
            if tooLong { Text(L10n.tr("最多 4000 字")).monospacedDigit().foregroundStyle(WorkspaceTokens.warning) }
            WorkspaceHairlineDivider()
            AgentBatchPanel(agent:agent,state:state,batch:agent.batch,show:$showBatch)
                .disabled(!ready || agent.chatOnly || agent.pairing)
            if agent.useRelay {
                relaySetup
            } else {
                codexSetup
            }
        }
        .controlSize(.small)
        .buttonStyle(WorkspaceButtonStyle())
        .tint(WorkspaceTokens.accent)
        .onAppear {
            agent.bind(state)
            workBuddyApps = AgentWorkBuddy.applications
            workBuddyClients = workBuddyApps.compactMap(AgentWorkBuddy.init)
            recentRooms = AgentRoom.recent
            showSetup = agent.external && !agent.useRelay && agent.room == nil && !agent.batch.active
            showBatch = agent.batch.active
        }
        .onChange(of:agent.useRelay) { _,_ in showSetup = false; showBatch = false; copied = false }
        .onChange(of:agent.relay?.id) { _,_ in handoffChangeCount = nil }
        .onChange(of:agent.room) { _,_ in recentRooms = AgentRoom.recent; showSetup = false; showBatch = agent.batch.active }
        .onChange(of:agent.external) { _,connected in if !connected { showBatch = false } }
        .onChange(of:showBatch) { _,show in
            if show && !agent.batch.active { agent.batch.useSelection = state.selectedPhotos.count > 1 }
            if show { showSetup = false }
        }
        .onChange(of:showSetup) { _,show in if show { showBatch = false } }
        .onChange(of:ready) { _, value in if value { agent.bind(state) } }
        .onChange(of:state.current?.id) { _, _ in agent.bind(state) }
    }

    private func copyText(_ text: String, local: Bool = false) -> Bool {
        guard !text.isEmpty else { return false }
        let board = NSPasteboard.general
        board.prepareForNewContents(with:local ? .currentHostOnly : [])
        return board.setString(text,forType:.string)
    }

    private func copyHandoff(open application: URL? = nil) {
        guard agent.workBuddy == nil, let relay = agent.relay, let expires = agent.expires, expires > Date() else { return }
        guard copyText(relay.instruction, local:true) else {
            handoffChangeCount = nil
            agent.record("Phos",L10n.tr("无法复制接续指令，请重试。"))
            return
        }
        copied = false
        handoffChangeCount = NSPasteboard.general.changeCount
        if let application, !NSWorkspace.shared.open(application) {
            agent.record("Phos",L10n.tr("已复制接续指令，请手动打开 WorkBuddy。"))
        }
    }

    @ViewBuilder private var workBuddyLauncher: some View {
        if !workBuddyApps.isEmpty {
            Menu("WorkBuddy") {
                if !workBuddyClients.isEmpty {
                    Section(L10n.tr("直接处理 · 需要命令行登录")) {
                        ForEach(workBuddyClients,id:\.application) { client in
                            Button(String(format:L10n.tr("用 %@ 处理"),client.title)) { agent.runWorkBuddy(client) }
                                .disabled(!agent.canRunWorkBuddy)
                        }
                    }
                }
                Section(L10n.tr("复制接续指令并打开")) {
                    ForEach(workBuddyApps,id:\.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { copyHandoff(open:url) }
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize()
            .workspaceGlassMenuChrome(compact:true)
            .help(L10n.tr("提交问题后可选择命令行直接处理，或复制指令并打开客户端。"))
            .disabled(agent.workBuddy != nil)
        }
    }

    private var relayControls: some View {
        VStack(alignment:.leading,spacing:WorkspaceTokens.Space.sm) {
            if let relay = agent.relay {
                HStack(spacing:WorkspaceTokens.Space.sm) {
                    let didCopy = handoffChangeCount == NSPasteboard.general.changeCount
                    Button(L10n.tr(didCopy ? "已复制接续指令" : "复制接续指令")) { copyHandoff() }
                        .buttonStyle(WorkspaceButtonStyle(prominent:!relay.hasConnected && !didCopy))
                        .disabled(agent.workBuddy != nil)
                    workBuddyLauncher
                    Spacer(minLength:0)
                    if let expiry = agent.expires { AgentTimeRemaining(expiry:expiry) }
                }
                HStack(spacing:WorkspaceTokens.Space.xs) {
                    let read = relay.hasConnected && (relay.pending == nil || relay.received)
                    Image(systemName:read ? "checkmark.circle" : "clock")
                        .foregroundStyle(read ? WorkspaceTokens.success : WorkspaceTokens.secondaryText)
                        .workspaceSymbolEffect(WorkspaceMotion.stateAchieved(options: accessOptions), value: read)
                        .accessibilityHidden(true)
                    if agent.workBuddy != nil {
                        Text(L10n.tr("WorkBuddy 工作中"))
                    } else if relay.pending != nil {
                        Text(L10n.tr(relay.received ? "已读取，等待回复" : "等待读取问题"))
                        Button(L10n.tr("撤回")) { agent.cancelPending() }
                    } else {
                        Text(L10n.tr(relay.hasConnected && !relay.lastReadInPhos ? "已连接" : "临时共享中"))
                    }
                    Spacer(minLength:0)
                    Button(L10n.tr(agent.external ? "断开照片" : "连接当前照片")) {
                        if agent.external { agent.disconnectPhotos() } else { agent.connect(state) }
                    }.disabled(!agent.external && !ready)
                }.font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
            } else {
                HStack(spacing:WorkspaceTokens.Space.sm) {
                    if agent.resumableTurns > 0 {
                        Button(L10n.tr("重新共享问答")) { agent.startRelay(resume:true) }
                            .buttonStyle(WorkspaceButtonStyle(prominent:true))
                    }
                    Button { agent.startRelay() } label: {
                        Label(L10n.tr("新建临时共享"),systemImage:"arrow.left.arrow.right")
                    }
                    Spacer(minLength:0)
                    if agent.resumableTurns == 0 {
                        Text(L10n.tr("仅本次 · 15 分钟")).font(.caption).monospacedDigit()
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.8)
    }

    private var relaySetup: some View {
        DisclosureGroup(isExpanded:$showSetup) {
            VStack(alignment:.leading,spacing:WorkspaceTokens.Space.sm) {
                Text(L10n.tr("在客户端的 MCP 配置中添加 phos，保留已有条目。也可按接续指令批准单次本机调用。"))
                    .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal:false,vertical:true)
                Button(L10n.tr(copied ? "已复制" : "复制 MCP 配置")) {
                    copied = copyText(AgentRelay.config)
                    if copied { handoffChangeCount = nil }
                }
            }.padding(.top,WorkspaceTokens.Space.xs)
        } label: {
            Label(L10n.tr("接入 WorkBuddy 或其他 Agent"),systemImage:"link").lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private var codexSetup: some View {
        DisclosureGroup(isExpanded:$showSetup) {
                VStack(alignment:.leading,spacing:WorkspaceTokens.Space.sm) {
                    Text(L10n.tr("其他 Codex 对话可通过 MCP 操作已授权的照片。首次注册可复制命令到终端运行。共享聊天请用上方专用对话。切图或 15 分钟后断开照片访问。"))
                        .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal:false,vertical:true)
                    HStack {
                        Button(L10n.tr(copied ? "已复制" : "复制接入命令")) {
                            let exe = PhosCodex.executable?.path ?? "codex"
                            let phos = Bundle.main.executableURL?.path ?? "/Applications/Phos.app/Contents/MacOS/Phos"
                            func quoted(_ p: String) -> String { "'" + p.replacingOccurrences(of:"'",with:"'\\''") + "'" }
                            copied = copyText(quoted(exe) + " mcp add phos -- " + quoted(phos) + " --agent-mcp")
                        }
                        Spacer()
                        Button(L10n.tr(agent.external ? "断开" : "连接当前照片")) {
                            if agent.external { agent.disconnect() } else { agent.connect(state) }
                        }.disabled(!agent.external && (!ready || (agent.room != nil && agent.busy)))
                    }
                }.padding(.top,WorkspaceTokens.Space.xs)
            } label: {
                Label(L10n.tr(agent.external ? "MCP 已开启" : "从外部 Codex 控制 Phos"),systemImage:"link").lineLimit(1).minimumScaleFactor(0.8)
            }
    }

    @ViewBuilder private var roomControls: some View {
        HStack(spacing:WorkspaceTokens.Space.sm) {
            if let room = agent.room {
                Image(systemName:agent.roomOffline ? "exclamationmark.triangle" : agent.external ? "checkmark.circle" : "bubble.left")
                    .foregroundStyle(agent.roomOffline ? WorkspaceTokens.warning : agent.external ? WorkspaceTokens.success : WorkspaceTokens.secondaryText)
                    .workspaceSymbolEffect(WorkspaceMotion.inProgress(options: accessOptions), isActive: agent.roomOffline)
                    .accessibilityLabel(L10n.tr(agent.roomOffline ? "正在重连" : agent.external ? "已连接" : "仅聊天"))
                Text(String(room.id.uuidString.prefix(6))).workspaceNumericFont(monospaced:true).help(room.title)
                Button(L10n.tr("在 Codex 打开")) { agent.openRoom() }
                Spacer()
                Button(L10n.tr(agent.external ? "断开照片" : "重新授权")) {
                    if agent.external { agent.disconnect() } else { agent.connect(state) }
                }.disabled(!agent.external && (!ready || agent.busy))
            } else {
                Button { agent.pair(state) } label: {
                    Label(L10n.tr("新建共享对话"),systemImage:"arrow.left.arrow.right")
                }
                .disabled(!available || (!ready && state.current != nil) || agent.busy || agent.pairing || agent.batch.running)
                if let last = recentRooms.first {
                    Group {
                        if recentRooms.count > 1 {
                            Menu {
                                ForEach(recentRooms,id:\.id) { previous in
                                    Button(previous.menuTitle) { agent.pair(state,resume:true,recent:previous) }
                                }
                            } label: {
                                Text(L10n.tr("接续上次"))
                            } primaryAction: {
                                agent.pair(state,resume:true,recent:last)
                            }
                            .menuStyle(.borderlessButton).fixedSize()
                            .workspaceGlassMenuChrome(compact:true)
                        } else {
                            Button(L10n.tr("接续上次")) { agent.pair(state,resume:true,recent:last) }
                        }
                    }.disabled(!available || agent.busy || agent.pairing || agent.batch.running)
                        .help(L10n.tr("只接续聊天。若需修图，请在对话中重新授权照片。"))
                }
                Spacer()
                if recentRooms.isEmpty || expanded {
                    Text(L10n.tr("临时对话")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
        }.lineLimit(1).minimumScaleFactor(0.8)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:WorkspaceTokens.Space.sm) {
                    if agent.events.isEmpty {
                        Text(L10n.tr(!ready || agent.chatOnly ? "试试「帮我规划这组照片的选片与调色步骤」。" : "试试「看一下高光有没有过曝」或「只把曝光提高 0.3 EV」。"))
                            .foregroundStyle(WorkspaceTokens.secondaryText).font(.callout)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    ForEach(agent.events) { event in
                        VStack(alignment:.leading,spacing:WorkspaceTokens.Space.xs) {
                            Text(event.title).font(.caption.bold()).foregroundStyle(WorkspaceTokens.accent)
                            Text((try? AttributedString(markdown:event.body,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(event.body)).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        }.id(event.id)
                    }
                    if agent.busy { Text(L10n.tr(agent.queued ? "已排队，等待桌面端接收…" : "Codex 工作中")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText) }
                    Color.clear.frame(height:1).id("end")
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(WorkspaceTokens.Space.sm)
            }
            .frame(height:historyHeight)
            .background(WorkspaceTokens.subtleFill,in:RoundedRectangle(cornerRadius:WorkspaceTokens.cardRadius,style:.continuous))
            .onChange(of:agent.events.last?.id,initial:true) { _,_ in
                DispatchQueue.main.async { proxy.scrollTo("end",anchor:.bottom) }
            }
        }
    }
}

private struct AgentTimeRemaining: View {
    let expiry: Date

    var body: some View {
        TimelineView(.periodic(from:.now,by:1)) { timeline in
            let seconds = max(0,Int(ceil(expiry.timeIntervalSince(timeline.date))))
            Text(verbatim:String(format:"%02d:%02d",seconds / 60,seconds % 60))
                .workspaceNumericFont()
                .foregroundStyle(seconds < 60 ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                .accessibilityLabel(L10n.tr("共享剩余时间"))
                .accessibilityValue(String(format:L10n.tr("%d 分 %d 秒"),seconds / 60,seconds % 60))
                .help(L10n.tr("共享剩余时间"))
                .fixedSize()
        }
    }
}

private struct AgentBatchPanel: View {
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var agent: PhosAgent
    @ObservedObject var state: AppState
    @ObservedObject var batch: AgentBatch
    @Binding var show: Bool
    private var title: String {
        if batch.running { return batch.progress }
        if batch.active { return String(format:L10n.tr("批量 · 已选 %d / %d 张"),batch.selected.count,batch.count) }
        return L10n.tr("批量选片、修图与导出")
    }

    var body: some View {
        DisclosureGroup(isExpanded:$show) {
            VStack(alignment:.leading,spacing:WorkspaceTokens.Space.sm) {
                if !batch.active {
                    WorkspaceGlassSegmentedControl(selection:$batch.useSelection,options:[false,true]) { selectedOnly in
                        Text(L10n.tr(selectedOnly ? "仅多选" : "可见原片"))
                    }
                    .accessibilityElement(children:.contain).accessibilityLabel(L10n.tr("批量授权范围"))
                    .disabled(batch.running)
                    let n = batch.candidates(state).count
                    HStack {
                        Text(L10n.tr("跳过虚拟副本、淘汰和受保护照片。")).lineLimit(nil)
                            .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal:false,vertical:true)
                        Spacer()
                        if batch.running {
                            ProgressView().controlSize(.small)
                            Button(L10n.tr("停止")) { batch.cancel() }
                        } else {
                            Button(String(format:L10n.tr("授权 %d 张"),n)) { batch.grant(state,agent:agent) }
                                .buttonStyle(WorkspaceButtonStyle(prominent:true))
                                .monospacedDigit()
                                .disabled(n == 0 || agent.busy || state.folderLoading || state.jobRunning || state.source == nil)
                        }
                    }
                } else {
                    HStack {
                        Toggle(L10n.tr("允许导出"),isOn:$batch.exportAllowed)
                            .toggleStyle(.checkbox).disabled(batch.running)
                        Spacer()
                        if batch.running {
                            ProgressView().controlSize(.small)
                            Button(L10n.tr("停止")) { batch.cancel() }
                        } else {
                            if batch.canUndo {
                                Button(L10n.tr("撤销批调")) { batch.restoreLast() }
                                    .disabled(!agent.allowEdits || agent.busy)
                            }
                            Button(L10n.tr("收回授权")) { batch.revoke() }
                        }
                    }
                    if batch.exportAllowed {
                        HStack {
                            Label(batch.exportParent.lastPathComponent,systemImage:"folder").lineLimit(1)
                                .truncationMode(.middle).help(batch.exportParent.path)
                            Spacer()
                            Button(L10n.tr("更改目录…")) { chooseFolder() }.disabled(batch.running)
                        }.font(.caption)
                    }
                }
                if !batch.running && (batch.showResult || batch.destination != nil) {
                    HStack(spacing:WorkspaceTokens.Space.sm) {
                        if batch.showResult {
                            Text(verbatim:batch.progress).lineLimit(nil).font(.caption).monospacedDigit()
                                .foregroundStyle(batch.lastError == nil ? WorkspaceTokens.secondaryText : WorkspaceTokens.error)
                                .fixedSize(horizontal:false,vertical:true)
                        }
                        if let dir = batch.destination {
                            Spacer(minLength:0)
                            Button { NSWorkspace.shared.open(dir) } label: {
                                Label(L10n.tr("查看导出文件"),systemImage:"arrow.up.forward.square")
                            }
                        }
                    }
                }
            }.padding(.top,WorkspaceTokens.Space.xs)
                .lineLimit(1).minimumScaleFactor(0.8)
        } label: {
            Label(title,systemImage:"square.stack.3d.up").monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.allowsMultipleSelection = false
        picker.canCreateDirectories = true
        picker.prompt = L10n.tr("选择文件夹")
        if picker.runModal() == .OK, let url = picker.url, batch.active, !batch.running {
            batch.parent = url
        }
    }
}
