import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 色彩分类下的「参考图智能对色」轻量控制卡（可直接在侧栏匹配参考图，或打开完整 AI 对色工作台）。
struct ColorMatchMiniSection: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @State private var options = ColorMatchOptions()
    @State private var lastResult: ColorMatchResult?
    @State private var externalRefURL: URL?
    @State private var runningMatch = false

    private var activeRefURL: URL? {
        externalRefURL ?? s.referencePhotoURL
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 2)
            HStack {
                Text(L10n.tr("参考图智能对色"))
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Button(L10n.tr("工作台…")) {
                    s.nativeAITab = .colorMatch
                    s.showNativeAI = true
                }
                .controlSize(.mini)
            }

            HStack(spacing: 6) {
                Text(activeRefURL?.lastPathComponent ?? L10n.tr("未选参考图（默认用参考视图锁定图）"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button(L10n.tr("选图…")) { pickReferenceFile() }
                    .controlSize(.mini)
            }

            Toggle(L10n.tr("保护肤色自然感"), isOn: $options.protectSkinTones)
                .toggleStyle(.checkbox)
                .font(.system(size: 10.5))

            SliderRow(label: "对色强度", value: $options.strength, range: 0...1.5,
                      defaultValue: 1.0, decimals: 2, step: 0.05, photoScoped: false) {}

            if let res = lastResult {
                HStack(spacing: 4) {
                    ForEach(Array(res.referencePalette.enumerated()), id: \.offset) { _, rgb in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(red: rgb[0], green: rgb[1], blue: rgb[2]))
                            .frame(height: 11)
                    }
                }
                Text(L10n.tr("ΔE \(String(format: "%.1f", res.initialDeltaE)) → \(String(format: "%.1f", res.finalDeltaE))（\(Int(res.elapsedMs.rounded())) ms）"))
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Button {
                guard !runningMatch else { return }
                let targetRef = activeRefURL
                let refCID = targetRef == s.referencePhotoURL ? s.referenceCopyID : nil
                let opts = options
                runningMatch = true
                Task { @MainActor in
                    defer { runningMatch = false }
                    lastResult = await s.runColorMatchAsync(referenceURL: targetRef, referenceCopyID: refCID,
                                                            useLockedReference: targetRef == s.referencePhotoURL, options: opts)
                }
            } label: {
                HStack(spacing: 6) {
                    if runningMatch {
                        ProgressView().controlSize(.mini)
                    }
                    Text(L10n.tr(runningMatch ? "正在匹配色调…" : "匹配参考色调（全可微调）"))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(WorkspaceButtonStyle(prominent: activeRefURL != nil))
            .controlSize(.small)
            .disabled(runningMatch || s.source == nil || activeRefURL == nil || s.cropMode || s.syncRunning || s.editingLocked)

            let batchTargets = s.aiBatchTargets(
                excludingReferenceURL: activeRefURL,
                excludingReferenceCopyID: activeRefURL == s.referencePhotoURL ? s.referenceCopyID : nil
            )
            if s.selectedPhotos.count > 1, let refU = activeRefURL, !batchTargets.isEmpty {
                Button {
                    let opts = options
                    let refCID = refU == s.referencePhotoURL ? s.referenceCopyID : nil
                    s.startBatchAIMatch(referenceURL: refU, referenceCopyID: refCID, targets: batchTargets, options: opts)
                } label: {
                    Text(L10n.tr("AI 统色所选 (\(batchTargets.count) 张)"))
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.small)
                .disabled(!options.strength.isFinite || options.strength <= 1e-6 || s.jobRunning || s.cropSession != nil)
            }
        }
        .onChange(of: s.current?.id) { _, _ in
            lastResult = nil
        }
    }

    private func pickReferenceFile() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image, .rawImage]
        p.message = L10n.tr("选择参考电影截图或大师样片")
        p.begin { response in
            let picked = (response == .OK) ? p.url : nil
            Task { @MainActor in
                if let u = picked {
                    externalRefURL = u
                }
            }
        }
    }
}
