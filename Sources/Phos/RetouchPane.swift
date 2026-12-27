import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 污点修复（Heal）、仿制克隆（Clone）与内容感知消除（Remove + 可选 Core ML LaMa）面板。
struct RetouchPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @State private var modelStatusMessage = ""
    @State private var modelInstalled = false
    @State private var modelSummary = ""
    @State private var importingModel = false

    private var selectedIndex: Int? {
        guard let id = s.selectedRetouchSpotID else { return nil }
        return s.params.retouchSpots.firstIndex(where: { $0.id == id })
    }

    private func spotModeBinding(for spotID: UUID, fallback: RetouchMode) -> Binding<RetouchMode> {
        Binding(
            get: { s.params.retouchSpots.first(where: { $0.id == spotID })?.mode ?? fallback },
            set: { s.setRetouchSpotMode(spotID, mode: $0) }
        )
    }

    private func spotRadiusBinding(for spotID: UUID) -> Binding<Double> {
        Binding(
            get: { s.params.retouchSpots.first(where: { $0.id == spotID })?.radius ?? 0.035 },
            set: { val in
                guard var spot = s.params.retouchSpots.first(where: { $0.id == spotID }) else { return }
                spot.radius = val
                s.updateRetouchSpotLive(spot)
            }
        )
    }

    private func spotFeatherBinding(for spotID: UUID) -> Binding<Double> {
        Binding(
            get: { s.params.retouchSpots.first(where: { $0.id == spotID })?.feather ?? 0.45 },
            set: { val in
                guard var spot = s.params.retouchSpots.first(where: { $0.id == spotID }) else { return }
                spot.feather = val
                s.updateRetouchSpotLive(spot)
            }
        )
    }

    private func spotOpacityBinding(for spotID: UUID) -> Binding<Double> {
        Binding(
            get: { s.params.retouchSpots.first(where: { $0.id == spotID })?.opacity ?? 1.0 },
            set: { val in
                guard var spot = s.params.retouchSpots.first(where: { $0.id == spotID }) else { return }
                spot.opacity = val
                s.updateRetouchSpotLive(spot)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.tr("污点与消除"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.primaryText)
                Spacer()
                Button {
                    s.parameterEdits.finishCurrent()
                    s.retouchActive.toggle()
                } label: {
                    Label(L10n.tr(s.retouchActive ? "涂抹修复中" : "修复画笔"),
                          systemImage: "bandage")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: s.retouchActive))
                .controlSize(.small)
                .disabled(s.source == nil || s.cropMode)
            }

            Toggle(L10n.tr("显示修补标记"), isOn: $s.showRetouchOverlay)
                .toggleStyle(.checkbox)
                .font(.system(size: 10.5))

            WorkspaceGlassSegmentedControl(selection: $s.retouchMode, options: RetouchMode.allCases) { m in
                Text(L10n.tr(m.label))
            }
            .controlSize(.small)
            .accessibilityLabel(L10n.tr("修复模式"))

            SliderRow(label: "画笔大小", value: $s.retouchRadius, range: 0.005...0.15,
                      defaultValue: 0.035, decimals: 3, step: 0.005, photoScoped: false,
                      parameterID: "retouchRadius")
            SliderRow(label: "边缘羽化", value: $s.retouchFeather, range: 0.05...1.0,
                      defaultValue: 0.45, decimals: 2, step: 0.05, photoScoped: false,
                      parameterID: "retouchFeather")
            SliderRow(label: "不透明度", value: $s.retouchOpacity, range: 0.1...1.0,
                      defaultValue: 1.0, decimals: 2, step: 0.05, photoScoped: false)

            if let idx = selectedIndex {
                let spot = s.params.retouchSpots[idx]
                let spotID = spot.id
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Text(L10n.tr("正在编辑 #\(idx + 1)"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(WorkspaceTokens.accent)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 2)
                        if spot.mode != .remove {
                            Button(L10n.tr("重选源点")) {
                                s.resuggestRetouchSource(spotID)
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .controlSize(.mini)
                        }
                        Button(L10n.tr("完成")) {
                            s.selectedRetouchSpotID = nil
                        }
                        .lineLimit(1)
                        .controlSize(.mini)
                    }
                    WorkspaceGlassSegmentedControl(
                        selection: spotModeBinding(for: spotID, fallback: spot.mode),
                        options: RetouchMode.allCases
                    ) { m in
                        Text(L10n.tr(m.label))
                    }
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("修复模式"))

                    SliderRow(label: "画笔大小", value: spotRadiusBinding(for: spotID), range: 0.005...0.15,
                              defaultValue: 0.035, decimals: 3, step: 0.005, photoScoped: true) {
                        s.endEdit()
                    }
                    SliderRow(label: "边缘羽化", value: spotFeatherBinding(for: spotID), range: 0.05...1.0,
                              defaultValue: 0.45, decimals: 2, step: 0.05, photoScoped: true) {
                        s.endEdit()
                    }
                    SliderRow(label: "不透明度", value: spotOpacityBinding(for: spotID), range: 0.1...1.0,
                              defaultValue: 1.0, decimals: 2, step: 0.05, photoScoped: true) {
                        s.endEdit()
                    }
                }
                .padding(6)
                .background(WorkspaceTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(WorkspaceTokens.accent.opacity(0.32), lineWidth: 0.8))
            }

            Text(L10n.tr("在画布拖动涂抹可消除瑕疵；可直接拖动黄色采样源点或按 H 显隐标记、Delete 删除选中。"))
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !s.params.retouchSpots.isEmpty {
                Divider().padding(.vertical, 2)
                HStack {
                    Text(L10n.tr("已添加 \(s.params.retouchSpots.count) 处修复"))
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.tr("全部清除")) {
                        s.parameterEdits.invalidate()
                        s.selectedRetouchSpotID = nil
                        var p = s.params
                        p.retouchSpots = []
                        s.commit(p)
                    }
                    .controlSize(.mini)
                }

                ForEach(Array(s.params.retouchSpots.enumerated()), id: \.element.id) { idx, spot in
                    let isSel = s.selectedRetouchSpotID == spot.id
                    HStack(spacing: 5) {
                        Button {
                            s.selectedRetouchSpotID = isSel ? nil : spot.id
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: spot.mode == .heal ? "bandage" : spot.mode == .clone ? "doc.on.doc" : "wand.and.rays")
                                    .font(.system(size: 9))
                                Text("#\(idx + 1) \(L10n.tr(spot.mode.label))")
                                    .font(.system(size: 10.5))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .foregroundStyle(isSel ? WorkspaceTokens.accent : .primary)
                        Spacer()
                        Toggle("", isOn: Binding(
                            get: { spot.enabled },
                            set: { on in
                                var x = spot; x.enabled = on
                                var p = s.params
                                if let pos = p.retouchSpots.firstIndex(where: { $0.id == spot.id }) {
                                    p.retouchSpots[pos] = x
                                    s.commit(p)
                                }
                            }
                        ))
                        .labelsHidden().controlSize(.mini)
                        Button {
                            s.removeRetouchSpot(spot.id)
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 9))
                        }
                        .buttonStyle(WorkspaceButtonStyle()).controlSize(.mini)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 5).fill(isSel ? WorkspaceTokens.accent.opacity(0.1) : Color.clear))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: modelInstalled ? "cpu.fill" : "cpu")
                        .font(.system(size: 10.5))
                        .foregroundStyle(modelInstalled ? WorkspaceTokens.success : .secondary)
                    let baseStatus = L10n.tr(modelInstalled ? "Core ML LaMa 模型已就绪" : "内置离线 PatchMatch（可选导 Core ML 模型）")
                    Text(modelInstalled && !modelSummary.isEmpty ? "\(baseStatus)（\(modelSummary)）" : baseStatus)
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    if modelInstalled && !importingModel {
                        Button(L10n.tr("移除模型")) {
                            do {
                                try CoreMLInpaintingEngine.shared.removeModel()
                                modelInstalled = CoreMLInpaintingEngine.shared.isModelInstalled
                                modelSummary = ""
                                modelStatusMessage = L10n.tr("已移除 LaMa Core ML 模型")
                                s.render()
                            } catch {
                                modelStatusMessage = error.localizedDescription
                            }
                        }
                        .lineLimit(1)
                        .controlSize(.mini)
                    }
                    if importingModel {
                        ProgressView().controlSize(.mini)
                    } else {
                        Button(L10n.tr("导入模型…")) {
                            guard !importingModel else { return }
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = true
                            panel.allowedContentTypes = [.package, .directory]
                            panel.message = L10n.tr("选择 LaMa.mlpackage 或编译后的 LaMa.mlmodelc")
                            panel.begin { response in
                                let picked = (response == .OK) ? panel.url : nil
                                Task { @MainActor in
                                    guard let u = picked else { return }
                                    importingModel = true
                                    modelStatusMessage = L10n.tr("正在编译模型…")
                                    do {
                                        try await Task.detached(priority: .userInitiated) {
                                            try CoreMLInpaintingEngine.shared.installModel(from: u)
                                        }.value
                                        importingModel = false
                                        modelInstalled = CoreMLInpaintingEngine.shared.isModelInstalled
                                        modelSummary = CoreMLInpaintingEngine.shared.modelSummary ?? ""
                                        modelStatusMessage = L10n.tr("已安装 LaMa Core ML 模型")
                                        if modelInstalled {
                                            CoreMLInpaintingEngine.shared.preloadInBackground { summary in
                                                DispatchQueue.main.async {
                                                    modelSummary = summary ?? ""
                                                }
                                            }
                                        }
                                        s.render()
                                    } catch {
                                        importingModel = false
                                        modelStatusMessage = error.localizedDescription
                                    }
                                }
                            }
                        }
                        .lineLimit(1)
                        .controlSize(.mini)
                    }
                }
            }
            if !modelStatusMessage.isEmpty {
                Text(modelStatusMessage).font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task {
            let installed = await Task.detached(priority: .utility) { CoreMLInpaintingEngine.shared.isModelInstalled }.value
            guard !Task.isCancelled else { return }
            modelInstalled = installed
            if installed {
                if let cached = CoreMLInpaintingEngine.shared.modelSummary {
                    modelSummary = cached
                } else {
                    CoreMLInpaintingEngine.shared.preloadInBackground { summary in
                        DispatchQueue.main.async {
                            modelSummary = summary ?? ""
                        }
                    }
                }
            } else {
                modelSummary = ""
            }
        }
    }
}
