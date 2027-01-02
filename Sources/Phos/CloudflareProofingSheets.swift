import SwiftUI
import AppKit

/// 3 步一条龙 Cloudflare 免费账号接入与管理向导。
struct CloudflareOnboardingSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    private let client = CloudflareProofingClient()
    var credentials: CloudflareSecretStore = KeychainCloudflareSecretStore.shared

    @State private var tokenInput: String = ""
    @State private var includeDNSPermission: Bool = false
    @State private var isWorking: Bool = false
    @State private var errorMessage: String? = nil
    @State private var accounts: [CloudflareAccount] = []
    @State private var selectedAccountID: String = ""
    @State private var stepStates: [CloudflareBootstrapStepID: CloudflareBootstrapStep] = [:]
    @State private var zones: [CloudflareZone] = []
    @State private var selectedZoneID: String = ""
    @State private var subdomainInput: String = "pick"
    @State private var healthSummary: String? = nil
    @State private var showDisconnectConfirm: Bool = false
    @State private var defaultExpireDays: Int = 30
    @State private var completedConfig: CloudflareProofingConfig? = nil

    private var activeConfig: CloudflareProofingConfig? {
        completedConfig ?? s.cloudProofingConfig
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(activeConfig?.isConfigured == true ? L10n.tr("Cloudflare 云端选片设置") : L10n.tr("连接 Cloudflare"))
                        .font(.system(size: 16, weight: .semibold))
                    Text(L10n.tr("使用自己的 Cloudflare 账号。令牌仅保存在本机钥匙串中。"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                Spacer()
                if activeConfig?.isConfigured == true {
                    Text(L10n.tr("已连接"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.success)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .workspaceGlassChip(compact: true)
                }
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let cfg = activeConfig, cfg.isConfigured {
                        connectedOverviewSection(cfg)
                    }

                    step1Section
                    step2Section
                    step3Section

                    if activeConfig?.isConfigured == true || !zones.isEmpty {
                        customDomainSection
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceTokens.error)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(1)
            }
            .frame(maxHeight: 460)

            WorkspaceHairlineDivider()

            HStack {
                if activeConfig?.isConfigured == true {
                    Button(L10n.tr("断开并清除凭证"), role: .destructive) {
                        showDisconnectConfirm = true
                    }
                    .disabled(isWorking)
                }
                Spacer()
                Button(L10n.tr("完成")) {
                    if var cfg = s.cloudProofingConfig, cfg.defaultExpireDays != defaultExpireDays {
                        cfg.defaultExpireDays = defaultExpireDays
                        s.updateCloudProofingConfig(cfg)
                    }
                    dismiss()
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: activeConfig?.isConfigured == true))
                .keyboardShortcut(.cancelAction)
                .disabled(isWorking)
            }
        }
        .padding(20)
        .frame(width: 560)
        .buttonStyle(WorkspaceButtonStyle())
        .interactiveDismissDisabled(isWorking)
        .onAppear {
            defaultExpireDays = s.cloudProofingConfig?.defaultExpireDays ?? 30
            if let existingToken = credentials.load(account: CloudflareSecretAccount.apiToken),
               !existingToken.isEmpty {
                tokenInput = existingToken
            }
            if let cfg = s.cloudProofingConfig, cfg.isConfigured {
                Task { await loadZonesIfPossible(config: cfg) }
            }
        }
        .alert(L10n.tr("断开 Cloudflare 连接？"), isPresented: $showDisconnectConfirm) {
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("清除本机凭证"), role: .destructive) {
                s.updateCloudProofingConfig(nil)
                completedConfig = nil
                tokenInput = ""
                zones = []
                accounts = []
                stepStates = [:]
                healthSummary = nil
            }
        } message: {
            Text(L10n.tr("仅清除本机保存的配置与钥匙串令牌，不会删除您在 Cloudflare 后台已创建的数据库与网站。"))
        }
    }

    private func connectedOverviewSection(_ cfg: CloudflareProofingConfig) -> some View {
        WorkspaceFormSection(title: "当前站点") {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(cfg.baseURLString)
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button(L10n.tr("打开")) {
                        if let url = URL(string: cfg.baseURLString) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                    Button(L10n.tr("健康检查")) {
                        Task { await runHealthCheck(cfg) }
                    }
                    .controlSize(.small)
                    .disabled(isWorking)
                }
                HStack(spacing: 12) {
                    Text(L10n.tr("项目：\(cfg.projectName)"))
                    Text(L10n.tr("数据库：\(cfg.d1DatabaseName)"))
                    Text(L10n.tr("文件：\(cfg.lastPublishedFileCount) / 19800"))
                        .monospacedDigit()
                }
                .font(.system(size: 11))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .lineLimit(1)

                HStack {
                    Text(L10n.tr("默认有效期"))
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    WorkspaceGlassSegmentedControl(selection: $defaultExpireDays, options: [7, 14, 30]) { d in
                        Text(L10n.tr("\(d) 天"))
                    }
                    .controlSize(.small)
                }

                if let healthSummary {
                    Text(healthSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(healthSummary.contains("失败") || healthSummary.contains("failed") ? WorkspaceTokens.error : WorkspaceTokens.success)
                }
            }
        }
    }

    private var step1Section: some View {
        WorkspaceFormSection(title: "第 1 步 · 登录或注册 Cloudflare 账号") {
            HStack {
                Text(L10n.tr("已有账号可跳过。注册后请打开邮箱完成验证。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr("前往注册…")) {
                    NSWorkspace.shared.open(CloudflareProofingClient.signupURL)
                }
                .controlSize(.small)
            }
        }
    }

    private var step2Section: some View {
        WorkspaceFormSection(title: "第 2 步 · 一键领取 API 授权令牌") {
            Toggle(L10n.tr("附加 DNS 权限（仅绑定自定义域名时需要）"), isOn: $includeDNSPermission)
                .font(.system(size: 12))
            HStack(spacing: 8) {
                Button(L10n.tr("打开预填授权页…")) {
                    let url = CloudflareProofingClient.prefilledTokenURL(includeDNS: includeDNSPermission)
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.small)
                Text(L10n.tr("核对 Pages 和 D1 编辑权限、账号设置读取权限后创建令牌。"))
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            HStack(spacing: 6) {
                SecureField(L10n.tr("粘贴 Cloudflare API 令牌"), text: $tokenInput)
                    .textFieldStyle(WorkspaceTextFieldStyle())
                    .font(.system(size: 12, design: .monospaced))
                Button(L10n.tr("粘贴")) {
                    if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        tokenInput = clip
                        errorMessage = nil
                    }
                }
                .controlSize(.small)
            }
        }
    }

    private var step3Section: some View {
        WorkspaceFormSection(title: "第 3 步 · 全自动创建数据库与选片站") {
            VStack(alignment: .leading, spacing: 8) {
                if accounts.count > 1 {
                    HStack {
                        Text(L10n.tr("选择账号"))
                            .font(.system(size: 12))
                        Picker("", selection: $selectedAccountID) {
                            ForEach(accounts) { acc in
                                Text(acc.name).tag(acc.id)
                            }
                        }
                        .labelsHidden()
                    }
                }

                HStack {
                    Text(L10n.tr("自动创建 D1 数据库、表结构、Pages 项目与安全密钥，并完成健康验证。"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Spacer()
                    Button(activeConfig?.isConfigured == true ? L10n.tr("重新检查并修复") : L10n.tr("一键自动配置")) {
                        Task { await runAutoBootstrap() }
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: activeConfig?.isConfigured != true))
                    .disabled(isWorking || tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if !stepStates.isEmpty || isWorking {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(CloudflareBootstrapStepID.allCases) { id in
                            if let st = stepStates[id] {
                                HStack(spacing: 6) {
                                    Image(systemName: st.completed ? "checkmark.circle.fill" : "clock")
                                        .font(.system(size: 11))
                                        .foregroundStyle(st.completed ? WorkspaceTokens.success : WorkspaceTokens.accent)
                                    Text(id.title)
                                        .font(.system(size: 11.5))
                                    Spacer()
                                    if !st.detail.isEmpty {
                                        Text(st.detail)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(WorkspaceTokens.secondaryText)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
    }

    private var customDomainSection: some View {
        WorkspaceFormSection(title: "自定义域名（可选）") {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("默认使用 pages.dev 地址。可为已托管在 Cloudflare 的域名添加专用子域名。"))
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)

                if zones.isEmpty {
                    HStack {
                        Text(L10n.tr("未检测到已托管域名，或令牌未勾选 Zone/DNS 权限。"))
                            .font(.system(size: 11))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        Spacer()
                        Button(L10n.tr("刷新域名列表")) {
                            if let cfg = activeConfig {
                                Task { await loadZonesIfPossible(config: cfg) }
                            }
                        }
                        .controlSize(.small)
                        .disabled(isWorking)
                    }
                } else {
                    HStack(spacing: 8) {
                        TextField(L10n.tr("子域前缀"), text: $subdomainInput)
                            .textFieldStyle(WorkspaceTextFieldStyle())
                            .frame(width: 110)
                        Text(".")
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        Picker("", selection: $selectedZoneID) {
                            ForEach(zones) { z in
                                Text(z.name).tag(z.id)
                            }
                        }
                        .labelsHidden()
                        Button(L10n.tr("一键绑定并解析")) {
                            Task { await runBindDomain() }
                        }
                        .buttonStyle(WorkspaceButtonStyle())
                        .controlSize(.small)
                        .disabled(isWorking || selectedZoneID.isEmpty)
                    }
                }
            }
        }
    }

    private func runAutoBootstrap() async {
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        isWorking = true
        errorMessage = nil
        healthSummary = nil
        defer { isWorking = false }

        do {
            stepStates = [
                .verifyToken: CloudflareBootstrapStep(step: .verifyToken, completed: false, detail: L10n.tr("连接中…"))
            ]
            let discovered = try await client.verifyTokenAndListAccounts(token: token)
            accounts = discovered
            let chosen: CloudflareAccount
            if discovered.count == 1 {
                chosen = discovered[0]
                selectedAccountID = chosen.id
            } else if let matched = discovered.first(where: { $0.id == selectedAccountID }) {
                chosen = matched
            } else {
                selectedAccountID = discovered[0].id
                errorMessage = L10n.tr("检测到多个 Cloudflare 账号，请先在下方下拉框选择目标账号后再次点击「一键自动配置」。")
                return
            }

            let config = try await client.bootstrap(
                token: token,
                account: chosen,
                existingConfig: activeConfig,
                secretStore: credentials,
                onStep: { step in
                    Task { @MainActor in
                        stepStates[step.step] = step
                    }
                }
            )
            var updated = config
            updated.defaultExpireDays = defaultExpireDays
            completedConfig = updated
            s.updateCloudProofingConfig(updated)
            healthSummary = L10n.tr("接口健康检查通过")
            await loadZonesIfPossible(config: updated)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runHealthCheck(_ cfg: CloudflareProofingConfig) async {
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            _ = try await client.checkHealth(config: cfg)
            var next = cfg
            next.lastHealthCheckAt = Date()
            completedConfig = next
            s.updateCloudProofingConfig(next)
            healthSummary = L10n.tr("接口健康检查通过")
        } catch {
            healthSummary = L10n.tr("健康检查失败：\(error.localizedDescription)")
        }
    }

    private func loadZonesIfPossible(config: CloudflareProofingConfig) async {
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        if let list = try? await client.listZones(token: token, accountID: config.accountID) {
            zones = list
            if selectedZoneID.isEmpty, let first = list.first {
                selectedZoneID = first.id
            }
        }
    }

    private func runBindDomain() async {
        guard let cfg = activeConfig,
              let zone = zones.first(where: { $0.id == selectedZoneID }) else { return }
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            errorMessage = L10n.tr("请先输入包含 DNS 编辑权限的 API 令牌。")
            return
        }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            let next = try await client.bindCustomDomain(token: token, config: cfg, zone: zone, subdomain: subdomainInput)
            completedConfig = next
            s.updateCloudProofingConfig(next)
            healthSummary = L10n.tr("已添加域名 \(next.customDomain)。证书生效后即可访问。")
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 在线相册列表、配额管理与反馈一键回导面板。
struct CloudflareGalleriesSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    private let client = CloudflareProofingClient()

    @State private var galleries: [CloudGallerySummary] = []
    @State private var loading: Bool = false
    @State private var busyID: String? = nil
    @State private var errorMessage: String? = nil
    @State private var statusMessage: String? = nil
    @State private var pendingDelete: CloudGallerySummary? = nil
    @State private var showPruneExpiredConfirm: Bool = false
    @State private var qrTarget: (title: String, url: String)? = nil

    private var totalFiles: Int {
        galleries.filter { !$0.isExpired }.reduce(3) { $0 + $1.fileCount }
    }

    private var expiredCount: Int {
        galleries.filter(\.isExpired).count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("在线选片相册管理"))
                        .font(.system(size: 16, weight: .semibold))
                    if let cfg = s.cloudProofingConfig {
                        Text(cfg.baseURLString)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer()
                if s.clientFeedbackReview != nil {
                    Button(L10n.tr("反馈明细…")) {
                        s.showClientFeedbackWindow()
                    }
                    .controlSize(.small)
                }
                Button(L10n.tr("清理过期 (\(expiredCount))")) {
                    showPruneExpiredConfirm = true
                }
                .controlSize(.small)
                .disabled(loading || busyID != nil || expiredCount == 0)

                Button(L10n.tr("刷新")) {
                    Task { await reload() }
                }
                .controlSize(.small)
                .disabled(loading || busyID != nil)
            }

            // 文件配额条
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L10n.tr("Cloudflare Pages 文件配额"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Spacer()
                    Text("\(totalFiles) / 19,800")
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(totalFiles > 18_000 ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                }
                ProgressView(value: Double(min(totalFiles, 19_800)), total: 19_800)
                    .tint(totalFiles > 18_000 ? WorkspaceTokens.warning : WorkspaceTokens.accent)
            }

            if loading && galleries.isEmpty {
                HStack {
                    Spacer()
                    ProgressView(L10n.tr("正在拉取在线相册列表…"))
                    Spacer()
                }
                .frame(height: 220)
            } else if galleries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 28))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Text(L10n.tr("暂无已发布的云端相册"))
                        .font(.system(size: 13))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(galleries) { g in
                            galleryRow(g)
                        }
                    }
                    .padding(1)
                }
                .frame(maxHeight: 330)
            }

            if let errorMessage, !errorMessage.isEmpty {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let statusMessage, !statusMessage.isEmpty {
                Text(statusMessage)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.success)
            }

            if let qrTarget, let image = ProofingQRCode.generate(from: qrTarget.url, size: 150) {
                WorkspaceFormSection(title: qrTarget.title) {
                    HStack(spacing: 12) {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.none)
                            .frame(width: 110, height: 110)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(qrTarget.url)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(2)
                                .truncationMode(.middle)
                            HStack(spacing: 6) {
                                Button(L10n.tr("复制链接")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(qrTarget.url, forType: .string)
                                    statusMessage = L10n.tr("已复制链接到剪贴板")
                                }
                                .controlSize(.small)
                                Button(L10n.tr("关闭二维码")) { self.qrTarget = nil }
                                    .controlSize(.small)
                            }
                        }
                    }
                }
            }

            WorkspaceHairlineDivider()
            HStack {
                Spacer()
                Button(L10n.tr("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(busyID != nil)
            }
        }
        .padding(20)
        .frame(width: 650)
        .buttonStyle(WorkspaceButtonStyle())
        .interactiveDismissDisabled(busyID != nil)
        .onAppear {
            Task { await reload() }
        }
        .alert(L10n.tr("确认下架该相册？"), isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { target in
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("下架并删除"), role: .destructive) {
                Task { await remove([target.galleryId]) }
            }
        } message: { target in
            Text(L10n.tr("「\(target.title)」的线上链接将立即失效，反馈记录也会从 D1 删除并释放 \(target.fileCount) 个文件配额。"))
        }
        .alert(L10n.tr("确认清理全部过期相册？"), isPresented: $showPruneExpiredConfirm) {
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("立即清理"), role: .destructive) {
                let ids = galleries.filter(\.isExpired).map(\.galleryId)
                Task { await remove(ids) }
            }
        } message: {
            Text(L10n.tr("将移除 \(expiredCount) 个已过期相册的文件与记录，释放 Cloudflare Pages 文件配额。"))
        }
    }

    private func galleryRow(_ g: CloudGallerySummary) -> some View {
        let base = s.cloudProofingConfig?.baseURLString ?? ""
        let fullURL = "\(base)/g/\(g.slug)/"
        let expDate = Date(timeIntervalSince1970: g.expiresAt)
        let expText = Self.dateFormatter.string(from: expDate)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(g.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                if g.isExpired {
                    badge(L10n.tr("已过期"), color: WorkspaceTokens.error)
                } else if g.isLocked {
                    badge(L10n.tr("已锁定"), color: WorkspaceTokens.warning)
                } else {
                    badge(L10n.tr("在线"), color: WorkspaceTokens.success)
                }
                if g.passcodeRequired {
                    badge(L10n.tr("口令"), color: WorkspaceTokens.secondaryText)
                }
                Spacer()
                Text(L10n.tr("已选 \(g.pickedCount) / \(g.photoCount) · 备注 \(g.noteCount)"))
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            HStack(spacing: 10) {
                Text(L10n.tr("到期：\(expText) · 占用 \(g.fileCount) 文件"))
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr("拉取并导入")) {
                    Task { await pullAndImport(g) }
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: false))
                .controlSize(.small)
                .disabled(busyID != nil || !s.canImportClientReceipt)

                Button(L10n.tr("二维码")) {
                    qrTarget = (g.title, fullURL)
                }
                .controlSize(.small)

                Button(L10n.tr("复制链接")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(fullURL, forType: .string)
                    statusMessage = L10n.tr("已复制「\(g.title)」的选片链接")
                }
                .controlSize(.small)

                Button(g.isLocked ? L10n.tr("解锁") : L10n.tr("锁定")) {
                    Task { await toggleLock(g) }
                }
                .controlSize(.small)
                .disabled(busyID != nil || g.isExpired)

                Button(L10n.tr("下架"), role: .destructive) {
                    pendingDelete = g
                }
                .controlSize(.small)
                .disabled(busyID != nil)
            }
        }
        .padding(10)
        .background(WorkspaceTokens.subtleFill, in: RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius, style: .continuous)
                .stroke(WorkspaceTokens.hairline, lineWidth: 0.5)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .workspaceGlassChip(compact: true)
    }

    private func reload() async {
        guard let cfg = s.cloudProofingConfig,
              let adminToken = KeychainCloudflareSecretStore.shared.load(account: CloudflareSecretAccount.adminToken) else {
            errorMessage = L10n.tr("尚未完成 Cloudflare 云端配置。")
            return
        }
        loading = true
        errorMessage = nil
        defer { loading = false }
        do {
            let list = try await client.listGalleries(adminToken: adminToken, config: cfg)
            galleries = list
            var nextCfg = cfg
            nextCfg.lastPublishedFileCount = list.filter { !$0.isExpired }.reduce(3) { $0 + $1.fileCount }
            s.updateCloudProofingConfig(nextCfg)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func pullAndImport(_ g: CloudGallerySummary) async {
        busyID = g.galleryId
        errorMessage = nil
        defer { busyID = nil }
        do {
            if let report = try await s.importCloudFeedback(galleryID: g.galleryId, client: client, galleryTitle: g.title) {
                if report.block == nil { s.presentProofingImportSummary(report); s.showClientFeedbackWindow() }
                else { errorMessage = report.warning ?? report.summaryText }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleLock(_ g: CloudGallerySummary) async {
        guard let cfg = s.cloudProofingConfig,
              let adminToken = KeychainCloudflareSecretStore.shared.load(account: CloudflareSecretAccount.adminToken) else { return }
        busyID = g.galleryId
        errorMessage = nil
        defer { busyID = nil }
        do {
            let nextStatus = g.isLocked ? "active" : "locked"
            try await client.updateGalleryStatus(adminToken: adminToken, config: cfg, galleryID: g.galleryId, status: nextStatus)
            await reload()
            statusMessage = nextStatus == "locked" ? L10n.tr("已锁定相册，客户变为只读") : L10n.tr("已解锁相册，客户可继续修改")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func remove(_ ids: [String]) async {
        guard let cfg = s.cloudProofingConfig,
              let apiToken = KeychainCloudflareSecretStore.shared.load(account: CloudflareSecretAccount.apiToken),
              let adminToken = KeychainCloudflareSecretStore.shared.load(account: CloudflareSecretAccount.adminToken) else { return }
        busyID = ids.first ?? "batch"
        errorMessage = nil
        defer { busyID = nil }
        do {
            let remainingFiles = try await client.removeGalleries(token: apiToken, adminToken: adminToken, config: cfg, galleryIDs: ids)
            var nextCfg = cfg
            nextCfg.lastPublishedFileCount = remainingFiles
            s.updateCloudProofingConfig(nextCfg)
            await reload()
            statusMessage = L10n.tr("已下架并释放配额，当前站内文件数：\(remainingFiles)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df
    }()
}

/// 交付结果与局域网实时扫码窗口。
struct ProofingDeliveryResultSheet: View {
    enum Mode {
        case cloud(PublishedCloudGallery)
        case lan
    }

    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss

    let mode: Mode
    @State private var tipText: String? = nil
    @State private var importProblem: String?
    @State private var busy: Bool = false

    private let client = CloudflareProofingClient()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch mode {
            case .cloud(let published):
                cloudContent(published)
            case .lan:
                lanContent
            }
            if let importProblem {
                Text(importProblem).font(.system(size: 11.5)).foregroundStyle(WorkspaceTokens.error)
            } else if let tipText {
                Text(tipText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.success)
            }
            WorkspaceHairlineDivider()
            HStack {
                if case .lan = mode {
                    Button(L10n.tr("停止局域网服务"), role: .destructive) {
                        s.stopLANProofingSession()
                        dismiss()
                    }
                }
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 540)
        .buttonStyle(WorkspaceButtonStyle())
        .disabled(busy)
        .interactiveDismissDisabled(busy)
    }

    private func cloudContent(_ pub: PublishedCloudGallery) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("云端选片已发布"))
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Text(L10n.tr("\(pub.photoCount) 张 · 站内 \(pub.totalSiteFileCount) 文件"))
                    .font(.system(size: 11, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            qrBlock(urlString: pub.urlString, passcode: pub.passcode)

            if !pub.prunedExpiredGalleryIDs.isEmpty {
                Text(L10n.tr("本次发布已自动清理 \(pub.prunedExpiredGalleryIDs.count) 个过期相册以释放配额。"))
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }

            HStack(spacing: 8) {
                Button(L10n.tr("复制链接")) {
                    copy(pub.urlString, label: L10n.tr("已复制选片链接"))
                }
                .controlSize(.small)

                Button(L10n.tr("复制客户文案")) {
                    var msg = L10n.tr("「\(pub.title)」选片链接已准备好：\(pub.urlString)")
                    msg += "\n" + L10n.tr("点爱心才算入选，打星表示偏好。等到显示已同步后再关闭。")
                    copy(msg, label: L10n.tr("已复制发给客户的文案"))
                }
                .controlSize(.small)

                Button(L10n.tr("在浏览器打开")) {
                    if let url = URL(string: pub.urlString) { NSWorkspace.shared.open(url) }
                }
                .controlSize(.small)

                Spacer()

                Button(L10n.tr("拉取反馈")) {
                    Task { await pullCloudFeedback(pub.galleryID) }
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.small)
                .disabled(busy || s.jobRunning)
            }
        }
    }

    private var lanContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let session = s.activeLANProofingSession {
                HStack {
                    Text(L10n.tr("局域网扫码选片运行中"))
                        .font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text(L10n.tr("已收到 \(session.chosenCount) / \(session.photoCount) 张选择"))
                        .font(.system(size: 11, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(WorkspaceTokens.success)
                }

                if session.addresses.count > 1 {
                    HStack {
                        Text(L10n.tr("本机网卡"))
                            .font(.system(size: 11.5))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        Picker("", selection: Binding(
                            get: { session.selectedAddressIndex },
                            set: { s.selectLANAddressIndex($0) }
                        )) {
                            ForEach(Array(session.addresses.enumerated()), id: \.offset) { idx, addr in
                                Text("\(addr.interface) · \(addr.ip)").tag(idx)
                            }
                        }
                        .labelsHidden()
                    }
                }

                qrBlock(urlString: session.activeURLString, passcode: session.passcode)

                Text(L10n.tr("请让客户手机连接同一 Wi-Fi 后扫码。若酒店或公共 Wi-Fi 开启 AP 隔离导致无法访问，请改用「云端发布」。"))
                    .font(.system(size: 11))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button(L10n.tr("复制地址")) {
                        copy(session.activeURLString, label: L10n.tr("已复制局域网地址"))
                    }
                    .controlSize(.small)

                    Button(L10n.tr("在浏览器打开")) {
                        if let url = URL(string: session.activeURLString) { NSWorkspace.shared.open(url) }
                    }
                    .controlSize(.small)

                    Spacer()

                    Button(L10n.tr("导入当前客户选择")) {
                        Task {
                            busy = true
                            defer { busy = false }
                            if let report = await s.importCurrentLANSelections() {
                                if report.block == nil { s.presentProofingImportSummary(report); s.showClientFeedbackWindow() }
                                else { importProblem = report.warning ?? report.summaryText }
                            }
                        }
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .controlSize(.small)
                    .disabled(busy || s.jobRunning || session.receivedSelections.isEmpty)
                }
            } else {
                Text(L10n.tr("当前没有运行中的局域网选片服务。"))
                    .font(.system(size: 13))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
        }
    }

    private func qrBlock(urlString: String, passcode: String) -> some View {
        WorkspaceFormSection(title: "扫码或复制链接") {
            HStack(spacing: 14) {
                if let img = ProofingQRCode.generate(from: urlString, size: 160) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: 132, height: 132)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(urlString)
                        .font(.system(size: 11.5, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    if !passcode.isEmpty {
                        Text(L10n.tr("访问口令：\(passcode)"))
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .textSelection(.enabled)
                            .foregroundStyle(WorkspaceTokens.accent)
                    }
                }
            }
        }
    }

    private func copy(_ text: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        tipText = label
    }

    private func pullCloudFeedback(_ galleryID: String) async {
        busy = true
        importProblem = nil
        defer { busy = false }
        do {
            if let report = try await s.importCloudFeedback(galleryID: galleryID, client: client) {
                if report.block == nil { s.presentProofingImportSummary(report); s.showClientFeedbackWindow() }
                else { importProblem = report.warning ?? report.summaryText }
            }
        } catch {
            importProblem = error.localizedDescription
        }
    }
}

/// 非模态客户反馈明细浮窗控制器，方便摄影师对照备注与星级逐张精修。
@MainActor
final class ClientFeedbackWindowController {
    static let shared = ClientFeedbackWindowController()

    private var panel: NSPanel?
    private weak var hostingState: AppState?

    private init() {}

    func show(state: AppState) {
        let content = ClientFeedbackReviewView()
            .environmentObject(state)

        if let existing = panel, hostingState === state {
            if let hosting = existing.contentView as? NSHostingView<AnyView> {
                hosting.rootView = AnyView(content)
            } else {
                existing.contentView = NSHostingView(rootView: AnyView(content))
            }
            existing.title = L10n.tr("客户反馈明细")
            existing.makeKeyAndOrderFront(nil)
            return
        }

        hostingState = state
        let newPanel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        newPanel.title = L10n.tr("客户反馈明细")
        newPanel.isReleasedWhenClosed = false
        newPanel.isFloatingPanel = true
        newPanel.hidesOnDeactivate = false
        newPanel.level = .floating
        newPanel.minSize = NSSize(width: 380, height: 380)
        newPanel.contentView = NSHostingView(rootView: AnyView(content))
        newPanel.center()
        newPanel.makeKeyAndOrderFront(nil)
        self.panel = newPanel
    }

    func setPinned(_ pinned: Bool) {
        panel?.level = pinned ? .floating : .normal
    }
}

struct ClientFeedbackReviewView: View {
    private enum FeedbackFilter: String, CaseIterable {
        case all
        case picked
        case noted
    }

    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState

    @State private var filter: FeedbackFilter = .all
    @State private var isPinned: Bool = true
    @State private var copiedTip: Bool = false

    private var review: ClientFeedbackReview? { s.clientFeedbackReview }

    private var filteredItems: [ClientFeedbackItem] {
        guard let review else { return [] }
        switch filter {
        case .all: return review.items
        case .picked: return review.items.filter(\.picked)
        case .noted: return review.items.filter(\.hasNote)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let review {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(review.title)
                                .font(.system(size: 15, weight: .semibold))
                                .lineLimit(1)
                            Text(review.sourceLabel)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(WorkspaceTokens.subtleFill, in: Capsule())
                        }
                        Text(L10n.tr("共 \(review.items.count) 条 · ♥ \(review.pickedCount) · ★ \(review.ratedCount) · 备注 \(review.notedCount)"))
                            .font(.system(size: 11, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                    Spacer()
                    Button(L10n.tr("置顶")) {
                        isPinned.toggle()
                        ClientFeedbackWindowController.shared.setPinned(isPinned)
                    }
                    .buttonStyle(WorkspaceButtonStyle(selected: isPinned))
                    .controlSize(.small)
                    .help(L10n.tr("将反馈明细浮窗置顶在修图画布上方"))
                    .accessibilityLabel(L10n.tr("置顶"))
                }

                VStack(alignment: .leading, spacing: 8) {
                    WorkspaceGlassSegmentedControl(selection: $filter, options: FeedbackFilter.allCases) { f in
                        switch f {
                        case .all: Text(L10n.tr("全部"))
                        case .picked: Text(L10n.tr("红心"))
                        case .noted: Text(L10n.tr("有备注"))
                        }
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("反馈筛选"))

                    HStack(spacing: 8) {
                        Button(L10n.tr("仅显示本次客户选择")) {
                            s.filterClientSelection.toggle()
                        }
                        .buttonStyle(WorkspaceButtonStyle(selected: s.filterClientSelection))
                        .controlSize(.small)
                        .disabled(s.clientSelectionIDs.isEmpty)

                        Spacer()

                        Button(copiedTip ? L10n.tr("已复制") : L10n.tr("复制备注清单")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(review.formattedNotesText(), forType: .string)
                            copiedTip = true
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 1_500_000_000)
                                copiedTip = false
                            }
                        }
                        .controlSize(.small)
                    }
                }

                WorkspaceHairlineDivider()

                if filteredItems.isEmpty {
                    VStack(spacing: 6) {
                        Image(systemName: "tray")
                            .font(.system(size: 24))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                        Text(L10n.tr("当前筛选下没有反馈记录"))
                            .font(.system(size: 12))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(filteredItems) { item in
                                feedbackRow(item)
                            }
                        }
                        .padding(1)
                    }
                }

                WorkspaceHairlineDivider()

                Text(review.summaryText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .lineLimit(2)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "text.bubble")
                        .font(.system(size: 28))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    Text(L10n.tr("暂无已导入的客户反馈"))
                        .font(.system(size: 13))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(16)
        .frame(minWidth: 380, minHeight: 380)
    }

    private func feedbackRow(_ item: ClientFeedbackItem) -> some View {
        let isCurrent = item.photoItemID != nil && item.photoItemID == s.current?.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(item.id)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .monospacedDigit()

                if !item.fileName.isEmpty {
                    Text(item.fileName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 4)

                if isCurrent {
                    statusPill(L10n.tr("当前照片"), color: WorkspaceTokens.accent)
                } else {
                    switch item.matchStatus {
                    case .matched:
                        statusPill(L10n.tr("已匹配"), color: WorkspaceTokens.success)
                    case .noteOnly:
                        statusPill(L10n.tr("仅备注"), color: WorkspaceTokens.secondaryText)
                    case .needsConfirmation:
                        statusPill(L10n.tr("待确认"), color: WorkspaceTokens.warning)
                    case .unmatched:
                        statusPill(L10n.tr("未匹配"), color: WorkspaceTokens.error)
                    }
                }

                if let targetID = item.photoItemID {
                    Button(L10n.tr("定位")) {
                        _ = s.selectPhotoForClientFeedback(targetID)
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                if item.picked {
                    Label(L10n.tr("客户选中"), systemImage: "heart.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.error)
                }
                if item.rating > 0 {
                    HStack(spacing: 1) {
                        ForEach(1...5, id: \.self) { star in
                            Image(systemName: star <= item.rating ? "star.fill" : "star")
                                .font(.system(size: 10))
                                .foregroundStyle(star <= item.rating ? WorkspaceTokens.rating : WorkspaceTokens.secondaryText.opacity(0.45))
                        }
                    }
                    .accessibilityLabel(L10n.tr("\(item.rating) 星"))
                }
                if !item.clientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(item.clientName)
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }

            if item.hasNote {
                Text(item.note)
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WorkspaceTokens.subtleFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(10)
        .background(
            isCurrent ? WorkspaceTokens.accent.opacity(0.08) : WorkspaceTokens.subtleFill,
            in: RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius, style: .continuous)
                .stroke(isCurrent ? WorkspaceTokens.accent : WorkspaceTokens.hairline, lineWidth: isCurrent ? 1.2 : 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            if let targetID = item.photoItemID {
                _ = s.selectPhotoForClientFeedback(targetID)
            }
        }
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

/// 可复用的内联客户反馈卡片（浏览右侧检视器与编辑右侧检视器共用）。
struct ClientFeedbackInlineCard: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared

    let item: ClientFeedbackItem
    var compact: Bool = false
    let onShowAll: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 6) {
            HStack(spacing: 5) {
                Image(systemName: "heart.text.square")
                    .font(.system(size: compact ? 10.5 : 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("客户反馈"))
                    .font(.system(size: compact ? 10.5 : 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                Text("#\(item.id)")
                    .font(.system(size: compact ? 10 : 10.5, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer(minLength: 4)
                Button(L10n.tr("全部明细…"), action: onShowAll)
                    .font(.system(size: compact ? 10 : 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .buttonStyle(WorkspacePlainButtonStyle())
            }

            if item.picked || item.rating > 0 || !item.clientName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(spacing: 8) {
                    if item.picked {
                        Label(L10n.tr("客户选中"), systemImage: "heart.fill")
                            .font(.system(size: compact ? 10 : 10.5, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.error)
                    }
                    if item.rating > 0 {
                        HStack(spacing: 1) {
                            ForEach(1...5, id: \.self) { star in
                                Image(systemName: star <= item.rating ? "star.fill" : "star")
                                    .font(.system(size: compact ? 9 : 9.5))
                                    .foregroundStyle(star <= item.rating ? WorkspaceTokens.rating : WorkspaceTokens.secondaryText.opacity(0.45))
                            }
                        }
                        .accessibilityLabel(L10n.tr("\(item.rating) 星"))
                    }
                    let trimmedClient = item.clientName.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedClient.isEmpty {
                        Text(trimmedClient)
                            .font(.system(size: compact ? 10 : 10.5))
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                            .lineLimit(1)
                    }
                }
            }

            if item.hasNote {
                Text(item.note)
                    .font(.system(size: compact ? 11.5 : 12))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, compact ? 7 : 8)
                    .padding(.vertical, compact ? 5 : 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WorkspaceTokens.subtleFill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .padding(compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WorkspaceTokens.subtleFill, in: RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: WorkspaceTokens.cardRadius, style: .continuous)
                .stroke(WorkspaceTokens.hairline, lineWidth: 0.5)
        )
    }
}
