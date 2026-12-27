import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 色彩管线（32-bit 场景参考 OpenDRT / 标准）、相机配置文件（.dcp）与可选 LibRaw 解码器控制面板（零命令行门槛）。
struct RAWProfilePane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @State private var profiles: [DCPProfileEngine.ProfileChoice] = DCPProfileEngine.builtinProfiles
    @State private var libRawReady: Bool = false
    @State private var libRawStatus: String = ""
    @State private var copiedInstallCmd = false
    @ObservedObject private var install = ExtensionInstallSession.shared
    @State private var installOwner = UUID()
    private var installingLibRaw: Bool { install.job == .libRaw }
    private var installProgressText: String { install.lastJob == .libRaw ? install.message : "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // 0. 32-bit 色彩科学管线（场景参考 OpenDRT vs 标准）
            HStack(spacing: 6) {
                Text(L10n.tr("色彩管线"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: 54, alignment: .leading)
                Picker("", selection: Binding(
                    get: { s.params.colorScience },
                    set: { s.set(\.colorScience, $0); s.endEdit() }
                )) {
                    ForEach(ColorScienceMode.allCases, id: \.self) { mode in
                        Text(L10n.tr(mode.label)).tag(mode)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                HelpTipButton(
                    title: "场景参考 OpenDRT",
                    bodyText: "启用后 RAW 在 32-bit 场景线性空间直接进入调色，并在最末端通过 Jed Smith OpenDRT 统一映射至 SDR/EDR/HDR 显示范围，大幅提升大光比高光过渡与色相稳定性。"
                )
            }

            if s.params.colorScience == .sceneOpenDRT {
                HStack(spacing: 6) {
                    Text(L10n.tr("渲染风格"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(minWidth: 54, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { s.params.drtLook },
                        set: { s.set(\.drtLook, $0); s.endEdit() }
                    )) {
                        ForEach(OpenDRTLook.allCases, id: \.self) { look in
                            Text(L10n.tr(look.label)).tag(look)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                }
                SliderRow(label: "DRT 对比", value: Binding(
                    get: { s.params.drtContrast },
                    set: { s.set(\.drtContrast, $0) }
                ), range: -50...50, defaultValue: 0) { s.endEdit() }
                SliderRow(label: "暗部眩光", value: Binding(
                    get: { s.params.drtFlare },
                    set: { s.set(\.drtFlare, $0) }
                ), range: 0...100, defaultValue: 0) { s.endEdit() }
                SliderRow(label: "高光收敛", value: Binding(
                    get: { s.params.drtHighlightDesat },
                    set: { s.set(\.drtHighlightDesat, $0) }
                ), range: 0...100, defaultValue: 50) { s.endEdit() }
                SliderRow(label: "HDR 峰值", value: Binding(
                    get: { s.params.drtPeakNits },
                    set: { s.set(\.drtPeakNits, $0) }
                ), range: 100...2000, defaultValue: 1000, unit: " nits", step: 50) { s.endEdit() }
            }

            Divider().padding(.vertical, 1)

            // 1. 相机配置文件（.dcp）
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(L10n.tr("配置文件"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(minWidth: 54, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { s.params.cameraProfileName },
                        set: { s.set(\.cameraProfileName, $0); s.endEdit() }
                    )) {
                        ForEach(profiles) { choice in
                            Text(choice.isDCP ? choice.name : L10n.tr(choice.name)).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                }
                HStack {
                    Spacer()
                    Button(L10n.tr("导入 .dcp…")) {
                        s.importDCPProfile {
                            Task { await refreshProfilesAndLibRawAsync() }
                        }
                    }
                    .lineLimit(1)
                    .controlSize(.mini)
                }
            }

            if !s.params.cameraProfileName.isEmpty {
                SliderRow(label: "配置强度", value: Binding(
                    get: { s.params.cameraProfileAmount },
                    set: { s.set(\.cameraProfileAmount, $0) }
                ), range: 0...2, defaultValue: 1.0, decimals: 2, step: 0.05) { s.endEdit() }
            }

            Divider().padding(.vertical, 1)

            // 2. 可选 RAW 解码后端（Apple RAW vs LibRaw）
            HStack(spacing: 6) {
                Text(L10n.tr("RAW 解码"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(minWidth: 54, alignment: .leading)
                Picker("", selection: Binding(
                    get: { s.params.rawDecoderMode },
                    set: { s.set(\.rawDecoderMode, $0); s.endEdit() }
                )) {
                    ForEach(RawDecoderMode.allCases, id: \.self) { m in
                        Text(L10n.tr(m.label)).tag(m)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }

            if s.params.rawDecoderMode == .libRaw || libRawReady || installingLibRaw {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(libRawReady ? Color.green : Color.orange)
                            .frame(width: 6, height: 6)
                        Text(L10n.tr(libRawStatus))
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 2)
                        if !libRawReady {
                            if installingLibRaw {
                                ProgressView().controlSize(.mini)
                                Button(L10n.tr("取消")) { install.cancel() }
                                    .controlSize(.mini)
                                    .disabled(!install.canCancel)
                            } else {
                                Button(L10n.tr("一键安装 LibRaw")) {
                                    install.start(.libRaw, owner: installOwner, state: s)
                                }
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .controlSize(.mini)
                                .disabled(install.busy)
                            }
                        }
                        Menu {
                            Button(L10n.tr(copiedInstallCmd ? "已复制命令" : "复制终端安装命令（高级）")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(LibRawEngine.installCommand, forType: .string)
                                copiedInstallCmd = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copiedInstallCmd = false }
                            }
                            Button(L10n.tr("查看支持的相机清单…")) {
                                s.showCameraSupport = true
                            }
                            Button(L10n.tr("重新检测")) {
                                Task {
                                    let snap = await Task.detached(priority: .userInitiated) {
                                        LibRawEngine.shared.rescan()
                                        return (LibRawEngine.shared.isAvailable, LibRawEngine.shared.statusSummary)
                                    }.value
                                    libRawReady = snap.0
                                    libRawStatus = snap.1
                                }
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 11))
                        }
                        .menuStyle(.borderlessButton)
                        .workspaceGlassMenuChrome(compact: true)
                        .fixedSize()
                        .help(L10n.tr("更多 LibRaw 选项"))
                    }

                    if !installProgressText.isEmpty {
                        Text(installProgressText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(WorkspaceTokens.accent)
                            .lineLimit(2)
                    }
                    if install.needsTools && !libRawReady {
                        Button(L10n.tr("安装 Apple 命令行工具（弹框点安装即可）")) {
                            install.requestCommandLineTools()
                        }
                        .controlSize(.mini)
                    }
                }
            } else {
                HStack {
                    Button(L10n.tr("查看支持的相机清单…")) {
                        s.showCameraSupport = true
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(WorkspaceTokens.accent)
                    .controlSize(.mini)
                    Spacer()
                }
            }

            if s.params.rawDecoderMode == .libRaw && libRawReady {
                HStack(spacing: 6) {
                    Text(L10n.tr("高光重建"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(minWidth: 54, alignment: .leading)
                    Picker("", selection: Binding(
                        get: { s.params.libRawHighlightMode },
                        set: { s.set(\.libRawHighlightMode, $0); s.endEdit() }
                    )) {
                        Text(L10n.tr("裁剪 (0)")).tag(0)
                        Text(L10n.tr("保留无裁 (1)")).tag(1)
                        Text(L10n.tr("混合 (2)")).tag(2)
                        Text(L10n.tr("色彩重建 (5)")).tag(5)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .task(id: installingLibRaw) {
            await refreshProfilesAndLibRawAsync()
        }
    }

    private func refreshProfilesAndLibRawAsync() async {
        let snap = await Task.detached(priority: .utility) {
            (
                DCPProfileEngine.availableProfiles(),
                LibRawEngine.shared.isAvailable,
                LibRawEngine.shared.statusSummary
            )
        }.value
        guard !Task.isCancelled else { return }
        profiles = snap.0
        libRawReady = snap.1
        libRawStatus = snap.2
    }

}
