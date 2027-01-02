import AppKit
import SwiftUI
import UniformTypeIdentifiers

#if !PHOS_TESTING || PHOS_APP_TESTING
enum StylePicker {
    case create, append(UUID), original, reference
    case prints(add: Bool), sources(add: Bool), rematch(UUID)

    var multiple: Bool {
        switch self {
        case .prints, .sources: return true
        default: return false
        }
    }

    var folder: Bool {
        switch self {
        case .create, .append: return true
        case .original, .reference, .prints, .sources, .rematch: return false
        }
    }

    var instructions: String {
        switch self {
        case .create:
            return L10n.tr("选择含照片及 Phos JSON 或 XMP 调色记录的文件夹。多张成片可直接学习，有原图时也可用「成片反解」。")
        case .append:
            return L10n.tr("选择照片和调色记录所在的文件夹。重复样片会跳过，已有版本会保留。")
        case .original: return L10n.tr("选择要调整的原图。将在工作区打开，可与成片位于不同文件夹。")
        case .reference: return L10n.tr("选择同一画面导出的 JPG、HEIC、TIFF 等成片。只读取画面。")
        case .prints: return L10n.tr("可多选 JPG、HEIC、TIFF 等成片或文件夹。只用成片也能学习，无需原图或调色记录。")
        case .sources: return L10n.tr("多选对应原图或文件夹。只读取照片，配对须逐一核对。")
        case .rematch: return L10n.tr("选择这张成片对应的原图。不会切换或修改当前照片。")
        }
    }

    @MainActor
    func present(_ state: AppState) {
        let router = WorkspaceSheetRouter.panelOwner(for: state)
        guard !state.nativeAIRefPicking, router?.nativePanelOpen != true else { return }
        let reopen = state.showNativeAI && !state.showNativeAISheet
        let before = state.current?.id
        let session = state.styleCollection?.id
        let revision = state.styleCollection?.revision
        state.nativeAIRefPicking = true
        router?.nativePanelOpen = true
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder || multiple
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = multiple
        panel.message = instructions
        if !folder { panel.allowedContentTypes = [.image, .rawImage] }
        if let source = state.folder { panel.directoryURL = source }
        panel.begin { [weak state, weak router] result in
            let urls = result == .OK ? panel.urls : []
            Task { @MainActor in
                router?.nativePanelOpen = false
                defer { router?.resumePending() }
                guard let state else { return }
                defer { state.nativeAIRefPicking = false }
                guard state.current?.id == before, state.styleCollection?.id == session,
                      state.styleCollection?.revision == revision else { return }
                if let url = urls.first {
                    switch self {
                    case .create: state.reviewStyleFolder(url)
                    case .append(let id): state.appendToStyleProfile(id, fromFolder: url)
                    case .original: state.chooseStyleOriginal(url)
                    case .reference: state.chooseStyleReference(url)
                    case .prints(let add): state.scanCollection(exports: urls, add: add)
                    case .sources(let add): state.scanCollection(originals: urls, mode: .pairs, add: add)
                    case .rematch(let id): state.runCollection(.rematch(id, url))
                    }
                }
                if reopen {
                    state.nativeAITab = .styleProfile
                    state.showNativeAI = true
                }
            }
        }
    }
}

struct StyleReviewView: View {
    @ObservedObject var s: AppState
    @ObservedObject private var appTheme = AppTheme.shared
    let review: StyleLearningReview
    let onReference: (URL) -> Void
    let onMatch: (URL) -> Void
    let onMany: ([URL], [URL]) -> Void
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if review.samples.isEmpty && review.references.count >= 2 {
                let raw = review.photos.filter { Engine.rawSet.contains($0.pathExtension.lowercased()) }
                HStack(spacing: 6) {
                    Button(String(format: L10n.tr("用 %d 张成片学习"), review.references.count)) {
                        onMany(review.references, [])
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                    if !raw.isEmpty {
                        Button(L10n.tr("核对多对原图")) { onMany(review.references, raw) }
                            .buttonStyle(WorkspaceButtonStyle())
                    }
                }
            }
            if review.samples.isEmpty, let first = review.references.first {
                HStack(spacing: 6) {
                    if review.references.count == 1 {
                        Button(L10n.tr("用成片反解")) { onReference(first) }
                            .buttonStyle(WorkspaceButtonStyle(prominent: true)).help(first.path)
                        Button(L10n.tr("用成片对色")) { onMatch(first) }
                            .buttonStyle(WorkspaceButtonStyle()).help(first.path)
                    } else {
                        Menu(L10n.tr("选成片反解…")) {
                            ForEach(review.references, id: \.self) { url in
                                Button(review.relative(url)) { onReference(url) }
                            }
                        }
                        .workspaceGlassMenuChrome(compact: true)
                        Menu(L10n.tr("选成片对色…")) {
                            ForEach(review.references, id: \.self) { url in
                                Button(review.relative(url)) { onMatch(url) }
                            }
                        }
                        .workspaceGlassMenuChrome(compact: true)
                    }
                }
            }
            if review.awaitingSelection {
                if !review.request.appending {
                    HStack {
                        Text(L10n.tr("档案名称"))
                        TextField(L10n.tr("档案名称"), text: Binding(
                            get: { s.styleLearningReview?.request.name ?? "" },
                            set: { s.styleLearningReview?.request.name = $0 }
                        ))
                        .textFieldStyle(WorkspaceTextFieldStyle())
                    }
                }
                HStack(spacing: 6) {
                    Text(String(format: L10n.tr("已选 %d / %d"), review.selected.count, review.capacity))
                        .monospacedDigit()
                    Spacer(minLength: 0)
                    Button(L10n.tr("取消")) { s.cancelStyleProfileTraining() }
                        .buttonStyle(WorkspaceButtonStyle())
                    Button(L10n.tr("学习所选")) { s.learnSelectedStyleSamples() }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .disabled(review.selected.isEmpty || review.selected.count > review.capacity)
                }
                if review.capacity > 0 && review.selected.count == review.capacity && !review.omitted.isEmpty {
                    Text(L10n.tr("已达到档案容量。请先取消勾选部分版本，再选择其他样片。"))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(review.samples) { sample in
                        Toggle(isOn: Binding(get: { review.selected.contains(sample.id) },
                                             set: { _ in s.selectStyleSample(sample) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(review.relative(sample.url)).fontWeight(.medium)
                                Text(sample.label).foregroundStyle(WorkspaceTokens.secondaryText)
                                if !sample.checks.isEmpty {
                                    Text(sample.checks.map(\.text).joined(separator: " · "))
                                        .foregroundStyle(WorkspaceTokens.accent)
                                }
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .help(sample.record.path)
                        .toggleStyle(.checkbox)
                        .disabled(review.capacity == 0)
                    }
                }
            }
            if !review.displayedNotices.isEmpty || !review.omitted.isEmpty || review.added > 0 {
                DisclosureGroup(isExpanded: $details) {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(review.displayedNotices) { entry in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(review.relative(entry.url)).fontWeight(.medium)
                                Text(entry.reason.text + (entry.detail.isEmpty ? "" : " · " + entry.detail))
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                            .help(entry.url.path)
                        }
                        ForEach(review.omitted) { sample in
                            Text(L10n.tr("未选") + " · " + review.relative(sample.url) + " · " + sample.label)
                                .help(sample.record.path)
                        }
                        if review.added > 0 {
                            ForEach(review.chosen) { sample in
                                Text(L10n.tr("已加入") + " · " + review.relative(sample.url) + " · " + sample.label)
                                    .help(sample.record.path)
                            }
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text(review.breakdown).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 11))
        .controlSize(.small)
    }
}

struct StyleArchiveProblemView: View {
    @ObservedObject var s: AppState
    let issue: StyleProfileStore.Problem
    @State private var askToRestore = false

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceTokens.Space.xs) {
            Label(issue.backup?.name ?? issue.fileURL.lastPathComponent, systemImage: "exclamationmark.triangle")
                .lineLimit(1).truncationMode(.middle).foregroundStyle(WorkspaceTokens.warning)
                .help(issue.fileURL.path)
            Text(issue.message).fixedSize(horizontal: false, vertical: true)
            if let point = issue.backup {
                let date = point.date.formatted(date: .abbreviated, time: .shortened)
                let label = String(format: L10n.tr("最近可用备份 · %@ · %d 个样片"), date, point.count)
                Text(label).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                let missing = issue.missingNames ?? []
                let difference = String(format: L10n.tr("上次保存的清单中有 %d 个样片不在此备份中。"), missing.count)
                if !missing.isEmpty {
                    Text(difference).foregroundStyle(WorkspaceTokens.warning).fixedSize(horizontal: false, vertical: true)
                } else if issue.missingNames == nil {
                    Text(L10n.tr("无法确认损坏前的完整清单，请先核对备份中的样片。"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                DisclosureGroup(L10n.tr("查看备份样片")) {
                    if !missing.isEmpty {
                        Text(missing.joined(separator: "\n")).foregroundStyle(WorkspaceTokens.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(point.samples.map(\.name).joined(separator: "\n"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                Button(L10n.tr("从备份恢复…")) { askToRestore = true }
                    .buttonStyle(WorkspaceButtonStyle()).controlSize(.small)
                    .disabled(s.styleTrainingRunning)
                    .alert(L10n.tr("恢复这份风格档案？"), isPresented: $askToRestore) {
                        Button(L10n.tr("取消"), role: .cancel) {}
                        Button(L10n.tr("确认恢复")) { s.repairStyleProfile(issue) }
                    } message: {
                        Text([point.name, label, missing.isEmpty ? "" : difference,
                              L10n.tr("备份之后加入的样片可能缺失。会另存损坏文件，其他档案和照片保持不变。")]
                            .filter { !$0.isEmpty }.joined(separator: "\n"))
                    }
            } else if issue.message == StyleProfileStore.Failure.unreadable.localizedDescription {
                Text(L10n.tr("未找到可读取的备份。请保留原文件并检查其他备份。"))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(size: WorkspaceTokens.TypeSize.metadata))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct StylePairView: View {
    @ObservedObject var s: AppState
    @ObservedObject private var appTheme = AppTheme.shared
    let pair: StylePairSession
    @State private var confirmSample = false
    @State private var sampleName = ""

    private func sourceRow(_ label: String, file: URL?, picker: StylePicker, copy: String? = nil) -> some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: 11, weight: .semibold))
                if let file {
                    Text([file.lastPathComponent, copy].compactMap { $0 }.joined(separator: " · "))
                        .lineLimit(2).truncationMode(.middle)
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .help(file.path)
                }
            }
            Spacer(minLength: 0)
            Button(file == nil ? L10n.tr("选择…") : L10n.tr("更换…")) { picker.present(s) }
                .accessibilityLabel(label)
                .buttonStyle(WorkspaceButtonStyle())
                .disabled(s.folderLoading || s.nativeAIRefPicking || s.syncRunning)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if pair.estimate == nil {
                Text(L10n.tr("选择同一画面的原图和成片，估算全局调色。无法还原原始滑杆或局部修饰。"))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            if let url = pair.pendingMaster {
                Text(String(format: L10n.tr("当前是虚拟副本。要切换到原片「%@」吗？"), url.lastPathComponent))
                    .fixedSize(horizontal: false, vertical: true).foregroundStyle(WorkspaceTokens.warning)
                HStack {
                    Button(L10n.tr("保留当前副本")) { s.resolveStyleMasterSwitch(false) }
                        .buttonStyle(WorkspaceButtonStyle())
                    Button(L10n.tr("切换到原片")) { s.resolveStyleMasterSwitch(true) }
                        .buttonStyle(WorkspaceButtonStyle())
                }
            }
            if pair.estimate == nil && pair.pendingMaster == nil && !pair.isRunning {
                Button(L10n.tr("只有成片？转到多张学习")) {
                    s.beginStyleCollection(exports: pair.reference.map { [$0] } ?? [])
                }
                .buttonStyle(WorkspaceButtonStyle())
            }
            sourceRow(L10n.tr("原图 · 在此调整"), file: pair.original, picker: .original, copy: s.current?.virtualCopyName)
            sourceRow(L10n.tr("成片 · 仅作参考"), file: pair.reference, picker: .reference)
            HStack(spacing: 6) {
                Button(L10n.tr("交换方向")) { s.swapStylePair() }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(pair.reference == nil || pair.original == nil || s.folderLoading)
                Spacer(minLength: 2)
                if pair.isRunning {
                    ProgressView().controlSize(.small)
                    Button(L10n.tr("停止预览")) { s.invalidateStylePairPreview() }
                        .buttonStyle(WorkspaceButtonStyle())
                } else {
                    Button(L10n.tr("估算并预览")) { s.previewStylePair() }
                        .buttonStyle(WorkspaceButtonStyle(prominent: true))
                        .disabled(!pair.canPreview || s.source == nil || s.folderLoading || s.syncRunning)
                }
            }
            if pair.estimate != nil || pair.strength != 1 {
                SliderRow(label: L10n.tr("反解强度"),
                          value: Binding(get: { pair.strength }, set: { s.setStylePairStrength($0) }),
                          range: 0...1, defaultValue: 1.0, decimals: 2, step: 0.05, photoScoped: false) {}
            }
            if !pair.message.isEmpty {
                Text(pair.message).foregroundStyle(WorkspaceTokens.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if s.stagedStylePair != nil, let result = pair.estimate {
                HStack(spacing: WorkspaceTokens.Space.sm) {
                    Image(decorative: result.originalThumb, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 94)
                        .accessibilityLabel(L10n.tr("原图 · 在此调整"))
                    Image(systemName: "arrow.right").foregroundStyle(WorkspaceTokens.secondaryText)
                        .accessibilityHidden(true)
                    Image(decorative: result.referenceThumb, scale: 1).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 94)
                        .accessibilityLabel(L10n.tr("成片 · 仅作参考"))
                }
                Toggle(L10n.tr("已核对同一张照片，左侧原图，右侧成片"),
                       isOn: Binding(get: { pair.confirmed }, set: { s.confirmStylePair($0) }))
                    .toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
                    .disabled(s.styleTrainingRunning)
                if s.styleTrainingRunning { ProgressView(value: s.styleTrainingProgress) }
                else {
                    Button(L10n.tr("单独存为风格样片…")) {
                        sampleName = pair.reference?.deletingPathExtension().lastPathComponent ?? ""
                        confirmSample = true
                    }
                    .buttonStyle(WorkspaceButtonStyle())
                    .disabled(!pair.confirmed)
                }
            }
            Text(L10n.tr("应用只改当前版本。单独保存会新建档案，照片保持不变。"))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 11))
        .controlSize(.small)
        .alert(L10n.tr("用估算参数新建档案"), isPresented: $confirmSample) {
            TextField(L10n.tr("档案名称"), text: $sampleName)
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("保存样片")) { s.saveStylePairSample(name: sampleName) }
        } message: {
            Text(L10n.tr("单独保存估算参数。成片位置只保存在本机，用于复用时核对。不会修改照片、旁档或已有档案。"))
        }
    }
}
#endif
