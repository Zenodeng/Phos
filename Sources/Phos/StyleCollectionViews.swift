import SwiftUI

#if !PHOS_TESTING || PHOS_APP_TESTING
/// This footer replaces the editor's Apply button during review. The only
/// possible write here is the distinct, explicitly named profile action.
struct StyleCollectionFooter: View {
    @ObservedObject var s: AppState
    @ObservedObject private var appTheme = AppTheme.shared
    let review: StyleCollection
    var body: some View {
        if s.styleTrainingRunning {
            Button(L10n.tr("停止学习")) { s.cancelCollectionWork() }
                .buttonStyle(WorkspaceButtonStyle()).controlSize(.small)
        } else if let draft = review.draft {
            Button(L10n.tr("重新选择")) { s.updateCollection { _ in } }
                .buttonStyle(WorkspaceButtonStyle()).controlSize(.small)
            Button(review.previous == nil ? L10n.tr("保存档案") : L10n.tr("更新档案")) { s.publishCollection() }
                .buttonStyle(WorkspaceButtonStyle(prominent: true)).controlSize(.small)
                .disabled(draft.count <= 0 || draft.revision != review.revision)
        } else if !review.rows.isEmpty || !review.removed.isEmpty {
            Button(L10n.tr("学习并预览")) { s.runCollection(.learn) }
                .buttonStyle(WorkspaceButtonStyle(prominent: true)).controlSize(.small)
                .disabled(!review.canPrepare || (review.input.destination != nil && review.previous == nil))
        }
    }
}

struct StyleCollectionView: View {
    typealias Choice = StyleCollectionPreview.Choice
    typealias Filter = StyleCollection.Filter
    @ObservedObject var s: AppState
    @ObservedObject private var appTheme = AppTheme.shared
    let review: StyleCollection
    let expanded: Bool
    @State private var filter = Filter.all
    @State private var manage = false
    @State private var details = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if s.styleTrainingRunning {
                ProgressView(value: s.styleTrainingProgress) {
                    Text(s.styleTrainingNote).monospacedDigit()
                }
                Text(L10n.tr("可随时停止，保存前不会改动照片或档案。"))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            } else {
                if !review.message.isEmpty {
                    Text(review.message).foregroundStyle(WorkspaceTokens.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let draft = review.draft { preview(draft) }
                else {
                    if review.input.destination == nil && review.rows.isEmpty && review.sources.isEmpty && review.mode == .references {
                        start
                    } else {
                        selection
                    }
                    if review.previous != nil { existing }
                }
                if !review.rejected.isEmpty || (review.mode == .pairs && !review.unclaimed.isEmpty) { skipped }
                if !review.rows.isEmpty { samples }
            }
        }
        .font(.system(size: 11))
        .controlSize(.small)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var start: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(L10n.tr("只用成片就能学习"), systemImage: "photo.stack")
                .font(.system(size: 12, weight: .semibold))
            Text(L10n.tr("选两张以上的成片，学习共同的色彩、明暗和对比度。建议从三张风格相近的照片开始。"))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button(L10n.tr("选择多张成片…")) { StylePicker.prints(add: false).present(s) }
                    .buttonStyle(WorkspaceButtonStyle(prominent: true))
                if let folder = s.folder {
                    Button(L10n.tr("用当前目录")) { s.scanCollection(exports: [folder]) }
                        .buttonStyle(WorkspaceButtonStyle())
                }
            }
            let selected = s.selectedStyleExports
            if selected.count >= 2 {
                Button(String(format: L10n.tr("用已勾选的 %d 张成片学习"), selected.count)) {
                    s.scanCollection(exports: s.selectedStyleExports)
                }
                .buttonStyle(WorkspaceButtonStyle())
                Text(L10n.tr("只读取可见的成片文件，跳过 RAW、虚拟副本和旁档调整。"))
                    .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WorkspaceHairlineDivider().padding(.vertical, 3)
            Label(L10n.tr("有原图时，可逐对反解"), systemImage: "photo.on.rectangle")
                .font(.system(size: 12, weight: .semibold))
            Text(L10n.tr("对比同一画面的原图与成片，估算后期调整。原图可稍后添加，文件名不必相同。"))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.tr("选择多张原图…")) { StylePicker.sources(add: false).present(s) }
                .buttonStyle(WorkspaceButtonStyle())
        }
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let old = review.previous?.profile {
                Text(String(format: L10n.tr("管理「%@」· 已有 %d 张"), old.name, old.sampleCount))
                    .fontWeight(.semibold).lineLimit(2)
            } else if review.input.destination == nil && !review.rows.isEmpty {
                HStack(spacing: 7) {
                    Text(L10n.tr("档案名称"))
                    TextField(L10n.tr("档案名称"), text: Binding(
                        get: { s.styleCollection?.input.name ?? "" },
                        set: { name in s.updateCollection { $0.input.name = String(name.prefix(100)) } }
                    )).textFieldStyle(WorkspaceTextFieldStyle())
                }
            }
            HStack(spacing: 6) {
                Button(review.rows.isEmpty ? L10n.tr("选择成片…") : L10n.tr("添加成片…")) {
                    StylePicker.prints(add: !review.rows.isEmpty).present(s)
                }
                .buttonStyle(WorkspaceButtonStyle(prominent: review.rows.isEmpty))
                if review.previous == nil || review.mode == .pairs {
                    Button(review.mode == .pairs ? L10n.tr("添加原图…") : L10n.tr("添加原图（可选）…")) {
                        StylePicker.sources(add: !review.sources.isEmpty).present(s)
                    }
                    .buttonStyle(WorkspaceButtonStyle(prominent: review.mode == .pairs && review.sources.isEmpty))
                }
                Spacer(minLength: 0)
                Menu {
                    if review.input.destination == nil {
                        if review.mode == .pairs {
                            Button(L10n.tr("仅用成片学习")) { s.scanCollection(mode: .references) }
                        } else if !review.input.originals.isEmpty {
                            Button(L10n.tr("按原图配对")) { s.scanCollection(mode: .pairs) }
                        }
                    }
                    if !review.input.exports.isEmpty {
                        Button(L10n.tr("重选全部成片…")) { StylePicker.prints(add: false).present(s) }
                    }
                    if !review.input.originals.isEmpty && review.mode == .pairs {
                        Button(L10n.tr("重选全部原图…")) { StylePicker.sources(add: false).present(s) }
                    }
                    Button(L10n.tr("重新扫描")) { s.scanCollection() }
                    if review.mode == .references && !review.rows.isEmpty {
                        Divider()
                        Button(L10n.tr("选择建议的彩色成片")) { s.updateCollection { $0.selectGroup(false) } }
                        Button(L10n.tr("选择建议的黑白成片")) { s.updateCollection { $0.selectGroup(true) } }
                        Button(L10n.tr("全部取消选择")) { s.updateCollection { $0.selectGroup(nil) } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel(L10n.tr("样片选项"))
                }.workspaceGlassMenuChrome(compact: true)
            }
            if review.mode == .pairs {
                Text(String(format: L10n.tr("原图 %d · 成片 %d · 已确认 %d"), review.sources.count,
                            review.rows.count, review.selectedCount))
                    .fontWeight(.medium).monospacedDigit()
                Text(L10n.tr("请逐对核对左侧原图和右侧成片。仅学习已确认的配对，重新扫描需再次确认。"))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !review.rows.isEmpty {
                referenceOptions
            }
            if review.selectedCount > review.remaining {
                Text(String(format: L10n.tr("仅余 %d 个位置，请减少选择。旧样片不会被替换。"), review.remaining))
                    .foregroundStyle(WorkspaceTokens.warning)
                    .fixedSize(horizontal: false, vertical: true)
            } else if review.mode == .references && !review.rows.isEmpty && review.kept + review.selectedCount < 2 {
                Text(StyleCollection.Issue.notEnough.localizedDescription)
                    .foregroundStyle(WorkspaceTokens.warning).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var referenceOptions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: L10n.tr("已选 %d 张成片 · 未选 %d 张"), review.selectedCount,
                        review.rows.count - review.selectedCount))
                .fontWeight(.medium).monospacedDigit()
            if Set(review.rows.map(\.isMono)).count > 1 {
                Text(L10n.tr("黑白和彩色分开学习。可在样片选项中切换。"))
                    .foregroundStyle(WorkspaceTokens.warning).fixedSize(horizontal: false, vertical: true)
            }
            if review.previous == nil && review.included.first?.isMono != true {
                Toggle(L10n.tr("未调色照片先自动，再叠加一半风格"), isOn: Binding(
                    get: { review.input.autoFirst },
                    set: { value in s.updateCollection { $0.input.autoFirst = value } }
                ))
                .toggleStyle(.checkbox)
                .disabled(!NeuralAestheticEngine.shared.isModelInstalled)
                .fixedSize(horizontal: false, vertical: true)
            }
            Text(L10n.tr("按成片观感对色，无法确定拍摄时的光线或原始滑杆值。"))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func preview(_ draft: StyleCollection.Draft) -> some View {
        let choices: [Choice] = review.previous == nil ? [.original, .auto, .new] : [.original, .auto, .previous, .new]
        let current = s.collectionPreview?.choice ?? .original
        return VStack(alignment: .leading, spacing: 8) {
            Text(String(format: L10n.tr("「%@」· 共 %d 张"), draft.prepared.profile.name, draft.count))
                .font(.system(size: 12, weight: .semibold)).lineLimit(2)
            if review.previous != nil || draft.failures > 0 {
                Text(String(format: L10n.tr("新增 %d · 移除 %d · 失败 %d"), draft.added, draft.removed, draft.failures))
                    .monospacedDigit().foregroundStyle(draft.failures > 0 ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                if draft.failures > 0 {
                    HStack {
                        Text(L10n.tr("保存时只加入成功项。"))
                        Button(L10n.tr("重试失败项")) { s.runCollection(.learn) }
                            .buttonStyle(WorkspaceButtonStyle())
                    }
                }
            }
            if let style = draft.prepared.profile.finishedStyle, let example = FinishedStyle.summarize(style.samples)?.representative {
                HStack(spacing: 8) {
                    if let photo = review.rows.first(where: { $0.file.sample?.id == example.id })?.file {
                        Image(decorative: photo.thumbnail, scale: 1).resizable().scaledToFit()
                            .frame(maxWidth: 66, maxHeight: 50).accessibilityLabel(photo.name)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("代表成片")).fontWeight(.medium)
                        Text(example.name).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                }
            }
            if s.current != nil && s.source != nil {
                WorkspaceGlassSegmentedControl(selection: Binding(
                    get: { current }, set: { s.previewCollection($0) }
                ), options: choices) { choice in
                    Text(choiceTitle(choice))
                }
                .controlSize(.small)
                if current == .new || current == .previous {
                    SliderRow(label: L10n.tr("风格强度"), value: Binding(get: { review.strength }, set: { amount in
                        s.styleCollection?.strength = amount
                        s.previewCollection(current)
                    }), range: 0...1.5, defaultValue: 1, decimals: 2, step: 0.05, photoScoped: false) {}
                }
                if s.collectionPreview?.loading == true { ProgressView().controlSize(.small) }
            }
            Text(L10n.tr("保存只更新风格档案。要修改照片，请在档案中预览后点「应用」。"))
                .foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choiceTitle(_ choice: Choice) -> String {
        switch choice {
        case .original: return L10n.tr("调整前")
        case .auto: return L10n.tr("自动")
        case .previous: return L10n.tr("旧档案")
        case .new: return L10n.tr("新档案")
        }
    }

    private var existing: some View {
        DisclosureGroup(isExpanded: $manage) {
            if let profile = review.previous?.profile {
                LazyVStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("取消勾选后，重新学习并保存即可移除。原照片不受影响。"))
                        .fixedSize(horizontal: false, vertical: true).foregroundStyle(WorkspaceTokens.secondaryText)
                    ForEach(profile.exemplars) { sample in
                        let origin = sample.origin
                        let title = origin?.referenceName.map { sample.fileName + " → " + $0 } ?? sample.fileName
                        let source = origin == nil ? L10n.tr("来源未知") :
                            (origin?.estimated == true ? L10n.tr("成片估算") : L10n.tr("调色记录"))
                        retained(sample.id, title: title, detail: [source, origin?.versionName].compactMap { $0 }.joined(separator: " · "))
                    }
                    ForEach(profile.finishedStyle?.samples ?? []) { sample in
                        retained(sample.id, title: sample.name, detail: L10n.tr("成片参考"))
                    }
                }
            }
        } label: {
            Text(String(format: L10n.tr("已有样片 · 保留 %d · 移除 %d"), review.kept, review.removed.count))
                .monospacedDigit()
        }
    }

    private func retained(_ id: UUID, title: String, detail: String) -> some View {
        Toggle(isOn: Binding(get: { !review.removed.contains(id) }, set: { _ in
            s.updateCollection { $0.removeSample(id) }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2).truncationMode(.middle)
                Text(detail).foregroundStyle(WorkspaceTokens.secondaryText)
            }
        }.toggleStyle(.checkbox)
    }

    private var skipped: some View {
        let unused = review.mode == .pairs ? review.unclaimed : []
        return DisclosureGroup(isExpanded: $details) {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(review.rejected) { item in
                    let kind = item.isOriginal ? L10n.tr("原图") : L10n.tr("成片")
                    Text([kind, item.url.lastPathComponent, item.issue.localizedDescription].joined(separator: " · "))
                        .fixedSize(horizontal: false, vertical: true).help(item.url.path)
                }
                ForEach(unused) { item in
                    Text(item.asset.name + " · " + L10n.tr("未配对原图")).help(item.asset.url.path)
                }
            }
        } label: {
            Text(String(format: L10n.tr("跳过 %d 项 · 未配对原图 %d 张"), review.rejected.count, unused.count))
                .foregroundStyle(WorkspaceTokens.warning).monospacedDigit()
        }
    }

    private var samples: some View {
        let rows = review.rows.filter { row in
            switch filter {
            case .all: return true
            case .included: return row.included
            case .review: return !row.included || row.failure != nil
            }
        }
        let cols = [GridItem](repeating: GridItem(.flexible(), spacing: 14, alignment: .topLeading), count: expanded ? 2 : 1)
        return VStack(alignment: .leading, spacing: 8) {
            WorkspaceHairlineDivider()
            HStack(spacing: 6) {
                Text(review.mode == .pairs ? L10n.tr("原图 → 成片") : L10n.tr("学习样片"))
                    .fontWeight(.medium)
                Spacer(minLength: 0)
                Menu {
                    ForEach([Filter.all, .included, .review], id: \.self) { option in
                        Button(filterTitle(option)) { filter = option }
                    }
                } label: {
                    Label(filterTitle(filter), systemImage: "line.3.horizontal.decrease")
                }
                .workspaceGlassMenuChrome(compact: true)
            }
            LazyVGrid(columns: cols, alignment: .leading, spacing: 9) {
                ForEach(rows) { row in
                    StyleCollectionRow(s: s, review: review, row: row)
                }
            }
        }
    }

    private func filterTitle(_ value: Filter) -> String {
        switch value {
        case .all: return L10n.tr("全部")
        case .included: return L10n.tr("已选")
        case .review: return L10n.tr("未选或失败")
        }
    }
}

private struct StyleCollectionRow: View {
    @ObservedObject var s: AppState
    @ObservedObject private var appTheme = AppTheme.shared
    let review: StyleCollection
    let row: StyleCollection.Row

    private var included: Binding<Bool> {
        Binding(get: { row.included }, set: { value in
            s.updateCollection { try $0.include(row.id, value) }
        })
    }

    @ViewBuilder var body: some View {
        if review.mode == .references {
            Toggle(isOn: included) {
                HStack(spacing: 8) {
                    Image(decorative: row.file.thumbnail, scale: 1).resizable().scaledToFit()
                        .frame(width: 58, height: 42).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.file.name).lineLimit(1).truncationMode(.middle)
                        if let failure = row.failure {
                            Text(failure).foregroundStyle(WorkspaceTokens.warning)
                        } else if let issue = review.blockingIssue(row) {
                            Text(issue.localizedDescription).foregroundStyle(WorkspaceTokens.secondaryText)
                        } else if row.outlier || row.nearDuplicate {
                            Text(row.outlier ? L10n.tr("风格偏离本组，建议排除") : L10n.tr("画面近似，建议只选一张"))
                                .foregroundStyle(WorkspaceTokens.warning)
                        } else {
                            Text(row.isMono ? L10n.tr("黑白") : L10n.tr("彩色"))
                                .foregroundStyle(WorkspaceTokens.secondaryText)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
            .toggleStyle(.checkbox).help(row.file.url.path)
            .disabled(review.blockingIssue(row) != nil || review.draft != nil)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if let original = row.original {
                        thumbnail(original.asset, role: L10n.tr("原图"))
                    } else {
                        Button(L10n.tr("指定原图…")) { StylePicker.rematch(row.id).present(s) }
                            .buttonStyle(WorkspaceButtonStyle())
                            .frame(maxWidth: .infinity)
                            .disabled(review.draft != nil)
                    }
                    Image(systemName: "arrow.right").accessibilityHidden(true)
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                    thumbnail(row.file, role: L10n.tr("成片"))
                }
                if review.draft == nil { pairingOptions }
                if let failure = row.failure {
                    Text(failure).foregroundStyle(WorkspaceTokens.warning).fixedSize(horizontal: false, vertical: true)
                } else if let solved = row.solved, row.included {
                    Text(String(format: L10n.tr("估算色差 %.2f → %.2f"), solved.before, solved.after))
                        .foregroundStyle(WorkspaceTokens.success).monospacedDigit()
                } else if let issue = review.blockingIssue(row), issue != .unconfirmed {
                    Text(issue.localizedDescription).foregroundStyle(WorkspaceTokens.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if row.ambiguous {
                    Text(L10n.tr("有相近候选。请先确认使用左图，或另选原图。"))
                        .foregroundStyle(WorkspaceTokens.warning).fixedSize(horizontal: false, vertical: true)
                } else if row.original == nil {
                    Text(L10n.tr("未找到明确对应的原图")).foregroundStyle(WorkspaceTokens.secondaryText)
                } else if row.suggested != nil && !row.handPicked {
                    Text(L10n.tr("明暗和边缘相近 · 请核对方向")).foregroundStyle(WorkspaceTokens.secondaryText)
                }
                if review.draft == nil {
                    let revision = !review.compatiblePrior(row).isEmpty
                    Toggle(revision ? L10n.tr("确认同一画面，保留旧样片并另加估算版本")
                           : L10n.tr("已核对左侧原图与右侧成片"), isOn: included)
                        .toggleStyle(.checkbox).fixedSize(horizontal: false, vertical: true)
                        .disabled(!row.included && review.blockingIssue(row) != nil)
                }
                WorkspaceHairlineDivider()
            }
        }
    }

    private func thumbnail(_ photo: StyleCollection.Asset, role: String) -> some View {
        VStack(spacing: 4) {
            Image(decorative: photo.thumbnail, scale: 1).resizable().scaledToFit()
                .frame(maxWidth: .infinity).frame(height: 83).accessibilityLabel(role)
            Text(photo.name).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(WorkspaceTokens.secondaryText)
        }
        .frame(maxWidth: .infinity).help(photo.url.path)
    }

    private var pairingOptions: some View {
        HStack(spacing: 6) {
            if let src = row.original {
                if src.choices.count > 1 {
                    Menu {
                        ForEach(src.choices) { choice in
                            Button(choice.name) { s.updateCollection { $0.chooseVersion(choice.id, for: row.id) } }
                        }
                    } label: {
                        Text(row.choice?.name ?? L10n.tr("未调整原图")).lineLimit(1)
                    }.workspaceGlassMenuChrome(compact: true)
                } else {
                    Text(L10n.tr("未调整原图")).foregroundStyle(WorkspaceTokens.secondaryText)
                }
                if row.ambiguous {
                    Button(L10n.tr("使用左图")) { s.updateCollection { $0.chooseSource(src, for: row.id) } }
                        .buttonStyle(WorkspaceButtonStyle())
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button(L10n.tr("指定原图…")) { StylePicker.rematch(row.id).present(s) }
                if let source = row.original {
                    Button(L10n.tr("交换方向")) { s.runCollection(.swap(row.id)) }.disabled(source.asset.isRaw)
                    Button(L10n.tr("移除配对")) { s.updateCollection { $0.chooseSource(nil, for: row.id) } }
                }
                if !review.sources.isEmpty && review.sources.count <= 60 {
                    Divider()
                    ForEach(review.sources) { source in
                        Button(source.asset.name) { s.updateCollection { $0.chooseSource(source, for: row.id) } }
                    }
                }
            } label: { Text(L10n.tr("重配")) }
            .workspaceGlassMenuChrome(compact: true)
        }
    }
}
#endif
