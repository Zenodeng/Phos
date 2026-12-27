import SwiftUI

/// 人像精修面板（磨皮 / 去瑕疵 / 亮眼 / 白牙 / 肤色统一）。
struct PortraitPane: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState

    private var noFace: Bool { s.portraitFaceStatus == .notDetected }
    private var controlsDisabled: Bool { s.source == nil || s.cropMode || s.syncRunning || s.editingLocked || noFace }
    private var geometryKey: String {
        let g = s.params.uprightGuides.map { "\($0.x0),\($0.y0)-\($0.x1),\($0.y1)" }.joined(separator: ";")
        let l: String
        if let lc = s.params.lensCorrection {
            l = "\(lc.enabled):\(lc.correctDistortion):\(lc.autoCrop):\(lc.profileID ?? lc.name)"
        } else {
            l = "n"
        }
        return "\(s.params.rotation)|\(s.params.flipped)|\(s.params.straighten)|\(s.params.cropX),\(s.params.cropY),\(s.params.cropW),\(s.params.cropH)|\(s.params.perspectiveAuto)|\(s.params.perspectiveV)|\(s.params.perspectiveH)|\(s.params.uprightConstrainCrop)|\(g)|\(l)"
    }

    private func portraitBinding(_ kp: WritableKeyPath<PortraitRetouch, Double>) -> Binding<Double> {
        Binding(
            get: { s.params.portrait[keyPath: kp] },
            set: { newValue in
                if newValue > 0.001 && !s.params.portrait.enabled {
                    s.set(\.portrait.enabled, true)
                }
                var next = s.params.portrait
                next[keyPath: kp] = newValue
                s.set(\.portrait, next)
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle(L10n.tr("启用人像精修"), isOn: Binding(
                    get: { s.params.portrait.enabled },
                    set: { s.set(\.portrait.enabled, $0); s.endEdit() }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11, weight: .medium))
                .disabled(s.source == nil || s.cropMode || (noFace && !s.params.portrait.enabled))
                Spacer(minLength: 0)
            }

            if s.portraitFaceStatus == .checking {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.small).scaleEffect(0.6).frame(width: 12, height: 12)
                    Text(L10n.tr("正在检测人脸…"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            } else if noFace {
                HStack {
                    Label(L10n.tr("未检测到人脸"), systemImage: "person.crop.circle.badge.exclamationmark")
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.warning)
                    Button(L10n.tr("重新检测")) { s.retryPortraitDetection() }
                        .controlSize(.mini)
                }
            }

            SliderRow(label: "磨皮", value: portraitBinding(\.smooth), range: 0...100, defaultValue: 0, parameterID: "portraitSmooth") {
                s.endEdit()
            }
            .disabled(controlsDisabled)

            SliderRow(label: "去瑕疵", value: portraitBinding(\.blemish), range: 0...100, defaultValue: 0, parameterID: "portraitBlemish") {
                s.endEdit()
            }
            .disabled(controlsDisabled)

            SliderRow(label: "亮眼", value: portraitBinding(\.eyeBrighten), range: 0...100, defaultValue: 0, parameterID: "portraitEyeBrighten") {
                s.endEdit()
            }
            .disabled(controlsDisabled)

            SliderRow(label: "白牙", value: portraitBinding(\.teethWhiten), range: 0...100, defaultValue: 0) {
                s.endEdit()
            }
            .disabled(controlsDisabled)

            SliderRow(label: "肤色统一", value: portraitBinding(\.skinTone), range: 0...100, defaultValue: 0) {
                s.endEdit()
            }
            .disabled(controlsDisabled)

            HStack(spacing: 6) {
                Button {
                    s.parameterEdits.finishCurrent()
                    s.detectPortraitBlemishes()
                } label: {
                    HStack(spacing: 4) {
                        if s.portraitBlemishRunning {
                            ProgressView().controlSize(.small).scaleEffect(0.55).frame(width: 11, height: 11)
                        } else {
                            Image(systemName: "sparkles").font(.system(size: 10.5))
                        }
                        Text(L10n.tr(s.portraitBlemishRunning ? "检测中…" : "检测瑕疵"))
                            .font(.system(size: 10.5, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.mini)
                .disabled(controlsDisabled || s.portraitBlemishRunning)

                Button {
                    s.showPortraitMaskOverlay.toggle()
                } label: {
                    Label(L10n.tr(s.showPortraitMaskOverlay ? "隐藏蒙版" : "查看蒙版"),
                          systemImage: s.showPortraitMaskOverlay ? "eye.slash" : "eye")
                        .font(.system(size: 10.5, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: s.showPortraitMaskOverlay))
                .controlSize(.mini)
                .disabled(controlsDisabled && !s.showPortraitMaskOverlay)
            }

            if let added = s.portraitLastBlemishAddedCount {
                Text(added > 0 ? L10n.tr("已添加 \(added) 个修复点，可撤销") : L10n.tr("未发现新增瑕疵"))
                    .font(.system(size: 10))
                    .foregroundStyle(added > 0 ? StudioStyle.accent : .secondary)
            }

            Text(L10n.tr("精修不改变原始文件，可随时调回 0%"))
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear {
            s.checkPortraitFacePresence()
        }
        .onChange(of: s.current?.id) { _, _ in
            s.checkPortraitFacePresence()
        }
        .onChange(of: s.source != nil) { _, hasSource in
            if hasSource { s.checkPortraitFacePresence() }
        }
        .onChange(of: geometryKey) { _, _ in
            if s.source != nil { s.checkPortraitFacePresence() }
        }
    }
}
