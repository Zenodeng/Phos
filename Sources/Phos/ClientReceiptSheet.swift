import SwiftUI
import ImageIO

/// One review surface shared by culling, editing, and the import result.
struct ClientReceiptSheet: View {
    let router: WorkspaceSheetRouter
    @ObservedObject private var appTheme = AppTheme.shared
    @ObservedObject private var language = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var filter: Filter = .all
    @State private var focus: String?
    @State private var switching: UUID?
    @State private var emptyRound: UUID?

    private enum Filter: CaseIterable {
        case all, picked, notes, pending, changes
        var label: String {
            switch self {
            case .all: return L10n.tr("全部")
            case .picked: return L10n.tr("入选")
            case .notes: return L10n.tr("备注")
            case .pending: return L10n.tr("待确认")
            case .changes: return L10n.tr("变更")
            }
        }
    }

    private var round: ClientRound? { s.clientHistory.active }
    private var session: ClientDeliverySession? { s.clientDelivery }
    private var canDeliver: Bool {
        session != nil && session?.block == nil && !s.clientSelectionIDs.isEmpty && switching == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: "heart.text.square").foregroundStyle(WorkspaceTokens.accent)
                Text(L10n.tr("客户回执与备注")).font(.system(size: 17, weight: .semibold))
                Spacer()
                if switching != nil { ProgressView().controlSize(.small) }
                if s.pendingEmptyReceipt == nil, !s.clientHistory.rounds.isEmpty { selector }
            }
            if let receipt = s.pendingEmptyReceipt?.receipt {
                emptyConfirmation(receipt)
            } else {
                if let round {
                    review(round)
                } else {
                    welcome
                }
                Divider()
                actions
            }
        }
        .padding(20)
        .frame(width: 850, height: s.pendingEmptyReceipt == nil ? 604 : 290)
        .disabled(switching != nil)
        .task(id: round?.id) {
            if session?.rejected == false {
                await s.reviewClientDelivery()
                await s.refreshClientEdits()
            }
        }
        .alert(L10n.tr("启用 0 张入选的回执？"), isPresented: Binding(
            get: { emptyRound != nil }, set: { if !$0 { emptyRound = nil } }
        ), presenting: emptyRound) { id in
            Button(L10n.tr("启用本轮")) { activate(id) }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { _ in
            Text(L10n.tr("本轮没有入选照片。启用后会清空当前交付清单，保留历史回执、备注和已有色标。"))
        }
    }

    private func roundTitle(_ round: ClientRound) -> String {
        let gallery = round.receipt.galleryID
        let index = s.clientHistory.rounds.prefix { $0.id != round.id }
            .filter { $0.receipt.galleryID == gallery }.count + 1
        return round.receipt.title + " · " + String(gallery.suffix(6)) + " · " +
            String(format: L10n.tr("回执第 %d 轮"), index)
    }

    private var selector: some View {
        Menu {
            ForEach(s.clientHistory.rounds.reversed()) { item in
                let date = item.date.formatted(date: .abbreviated, time: .shortened)
                let count = String(format: L10n.tr("入选 %d"), item.receipt.choices.count)
                Button {
                    if item.receipt.choices.isEmpty { emptyRound = item.id }
                    else { activate(item.id) }
                } label: {
                    let label = roundTitle(item) + " · " + count + " · " + date
                    if round?.id == item.id { Label(label, systemImage: "checkmark") }
                    else { Text(label) }
                }
            }
        } label: {
            Text(round.map(roundTitle) ?? L10n.tr("选择历史回执"))
                .lineLimit(1).truncationMode(.middle).workspaceGlassMenuChrome()
        }
        .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 380, alignment: .trailing)
        .accessibilityLabel(L10n.tr("切换回执轮次"))
        .accessibilityValue(round.map(roundTitle) ?? L10n.tr("选择历史回执"))
        .help(round.map { $0.receipt.galleryID + " · " + ($0.receipt.roundID ?? $0.receipt.rule) } ?? "")
    }

    private func activate(_ id: UUID) {
        switching = id
        Task {
            await s.activateClientRound(id)
            focus = nil
            filter = .all
            switching = nil
        }
    }

    private func emptyConfirmation(_ receipt: ClientReceipt) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("启用 0 张入选的回执？")).font(.headline)
            Text(receipt.title + " · " + receipt.galleryID + " · " + receipt.rule).lineLimit(1)
            Text(L10n.tr("本轮没有入选照片。启用后会清空当前交付清单，保留历史回执、备注和已有色标。"))
                .foregroundStyle(WorkspaceTokens.secondaryText)
            Text(String(format: L10n.tr("本轮有 %d 条备注"), receipt.rows.filter(\.hasNote).count))
            Spacer()
            HStack {
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .buttonStyle(WorkspaceButtonStyle())
                Button(L10n.tr("启用本轮")) {
                    if !s.acceptEmptyReceipt(), s.pendingEmptyReceipt == nil { dismiss() }
                }
                .disabled(s.jobRunning || s.folderLoading || s.metadataWriting || s.syncRunning || s.cropSession != nil)
                .buttonStyle(WorkspaceButtonStyle(prominent: true))
            }
        }
    }

    private var welcome: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray.and.arrow.down").font(.largeTitle).foregroundStyle(WorkspaceTokens.secondaryText)
            Text(s.clientHistory.rounds.isEmpty ? L10n.tr("尚未导入客户回执") : L10n.tr("当前为普通导出模式"))
                .font(.headline)
            Text(session?.block ?? L10n.tr("从客户选片网页导入 CSV，或在上方切换本文件夹的历史轮次。"))
                .foregroundStyle(WorkspaceTokens.secondaryText)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button(L10n.tr("导入回执…")) {
                s.promptAndImportProofingCSV(router: router, after: .clientReceipts)
            }.disabled(!s.canImportClientReceipt).buttonStyle(WorkspaceButtonStyle())
            if let round, !round.marks.isEmpty {
                Button(String(format: L10n.tr("撤销本轮绿标 (%d)"), round.marks.count)) {
                    s.undoLastClientMarks()
                }.buttonStyle(WorkspaceButtonStyle())
            }
            Spacer()
            Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                .buttonStyle(WorkspaceButtonStyle())
            if round != nil {
                Button(L10n.tr("查看入选照片")) {
                    s.showClientSelection()
                    dismiss()
                }.disabled(s.clientSelectionIDs.isEmpty).buttonStyle(WorkspaceButtonStyle())
                Button(String(format: L10n.tr("交付 %d 张…"), s.clientSelectionIDs.count)) {
                    s.batchFromClientReceipt = true
                    s.showBatch = true
                    dismiss()
                }.disabled(!canDeliver).buttonStyle(WorkspaceButtonStyle(prominent: true))
            }
        }
    }

    private func review(_ round: ClientRound) -> some View {
        let doc = round.receipt
        let report = s.clientReport
        let change = s.clientHistory.changes(round)
        let previous = s.clientHistory.previous(round)
        let removed = previous?.receipt.rows.filter { change.removed.contains($0.id) } ?? []
        let feedback = doc.rows.filter { doc.selected($0) || $0.hasNote || $0.rating > 0 || $0.issue != nil }
        let pending = Set(feedback.filter { row in
            guard let proof = report?.feedback[row.id] else { return true }
            return doc.selected(row) && !s.clientSelectionIDs.contains(proof.delivery.itemID)
        }.map(\.id))
        let shown = feedback.filter { row in
            switch filter {
            case .all: return true
            case .picked: return doc.selected(row)
            case .notes: return row.hasNote
            case .pending: return pending.contains(row.id)
            case .changes:
                return (previous != nil && change.added.contains(row.id)) ||
                    (!change.removed.contains(row.id) && round.changed(row.id, report: report))
            }
        } + (filter == .changes ? removed : [])
        let row = shown.first(where: { $0.id == focus }) ?? shown.first
        let notes = feedback.filter(\.hasNote).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(session?.summary ?? "").fontWeight(.medium)
                Spacer()
                Text(doc.rule)
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }.font(.system(size: 12)).monospacedDigit()
            if let block = session?.block, session?.rejected == true {
                Text(block).foregroundStyle(WorkspaceTokens.warning)
            } else {
                HStack {
                    if previous != nil {
                        Text(String(format: L10n.tr("比上一轮新增 %d 张，取消 %d 张"), change.added.count, change.removed.count))
                    }
                    Text(String(format: L10n.tr("已处理备注 %d / %d"), round.handled.count, notes))
                    Spacer()
                    if let report, report.markedCount + report.alreadyMarkedCount + report.preservedLabelCount + report.failedCount > 0 {
                        Text(String(format: L10n.tr("新增绿标 %d · 原已绿标 %d · 保留原色 %d · 失败 %d"),
                                    report.markedCount, report.alreadyMarkedCount, report.preservedLabelCount, report.failedCount))
                    }
                }.foregroundStyle(WorkspaceTokens.secondaryText).monospacedDigit()
            }
            Divider()
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    WorkspaceGlassSegmentedControl(selection: $filter, options: Filter.allCases) { option in
                        Text(option.label)
                    }.controlSize(.small)
                    if shown.isEmpty {
                        Text(L10n.tr("此分类没有记录")).foregroundStyle(WorkspaceTokens.secondaryText)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 6) {
                                ForEach(shown, id: \.id) { item in
                                    rowButton(item, round: round, highlighted: item.id == row?.id,
                                              pending: pending.contains(item.id), added: previous != nil && change.added.contains(item.id),
                                              removed: filter == .changes && change.removed.contains(item.id))
                                }
                            }.padding(3)
                        }.id(filter)
                    }
                }.frame(width: 325)
                Divider()
                if let row {
                    ReceiptDetail(round: round, row: row, pending: pending.contains(row.id),
                                  removed: filter == .changes && change.removed.contains(row.id))
                        .id(round.id.uuidString + row.id + String(describing: filter))
                } else {
                    Text(L10n.tr("选择记录可查看小样与客户反馈。"))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .font(.system(size: 11.5))
        .frame(maxHeight: .infinity, alignment: .top)
        .onChange(of: filter) { _, _ in focus = nil }
    }

    private func rowButton(_ row: ProofingClientSelection, round: ClientRound, highlighted: Bool,
                           pending: Bool, added: Bool, removed: Bool) -> some View {
        let proof = s.clientReport?.feedback[row.id]
        let photo = proof.flatMap { s.libraryItem(id: $0.delivery.itemID) }
        let name = photo?.displayName ?? row.filename
        let selected = !removed && round.receipt.selected(row)
        let changed = round.changed(row.id, report: s.clientReport)
        let accessibility = [row.id, name, selected ? L10n.tr("本轮入选") : "",
                             pending ? L10n.tr("待确认") : "", added ? L10n.tr("新增") : "",
                             removed ? L10n.tr("已取消") : "", changed ? L10n.tr("发样后已调整") : "",
                             row.rating > 0 ? "★ " + String(row.rating) : "", row.note,
                             round.handled.contains(row.id) ? L10n.tr("已处理") : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        return Button { focus = row.id } label: {
            HStack(spacing: 9) {
                SentImage(gallery: round.receipt.galleryID, sequence: row.id, directory: s.clientMappingDirectory,
                          fallback: photo?.thumb).frame(width: 49, height: 43)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(row.id).fontWeight(.semibold).monospacedDigit()
                        if selected { Image(systemName: "heart.fill").foregroundStyle(WorkspaceTokens.accent) }
                        if row.rating > 0 { Text("★ \(row.rating)") }
                        if pending { Text(L10n.tr("待确认")).foregroundStyle(WorkspaceTokens.warning) }
                        if added { Text(L10n.tr("新增")) }
                        if removed { Text(L10n.tr("已取消")) }
                        if changed { Image(systemName: "slider.horizontal.3").help(L10n.tr("发样后已调整")) }
                        if row.hasNote {
                            Image(systemName: round.handled.contains(row.id) ? "checkmark.circle.fill" : "text.bubble")
                        }
                    }
                    Text(row.hasNote ? row.note : name).foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }.buttonStyle(WorkspaceButtonStyle(selected: highlighted))
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

private struct SentImage: View {
    let gallery: String
    let sequence: String
    let directory: URL
    var fallback: CGImage?
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image = image ?? fallback {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else {
                Image(systemName: "photo").foregroundStyle(WorkspaceTokens.secondaryText)
            }
        }
        .task(id: gallery + ":" + sequence) {
            image = nil
            guard let url = ProofingExporter.sampleURL(gallery: gallery, id: sequence, directory: directory) else { return }
            let result = await Task.detached(priority: .utility) { () -> CGImage? in
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
                return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            }.value
            if !Task.isCancelled { image = result }
        }
    }
}

private struct ReceiptDetail: View {
    @ObservedObject private var appTheme = AppTheme.shared
    @EnvironmentObject private var s: AppState
    let round: ClientRound
    let row: ProofingClientSelection
    let pending: Bool
    let removed: Bool
    @State private var latest: CGImage?
    @State private var loading = false

    private var report: ProofingImportReport? { s.clientReport }
    private var proof: ProofingVerifiedItem? { report?.feedback[row.id] }
    private var photo: PhotoItem? { proof.flatMap { s.libraryItem(id: $0.delivery.itemID) } }
    private var changed: Bool { round.changed(row.id, report: report) }
    private var sent: Bool { report?.sentEdits[row.id] != nil || removed }
    private var digest: Data? { report?.currentEdits[row.id] }
    private var label: String {
        if removed { return L10n.tr("上一轮入选，本轮已取消") }
        if pending { return row.issue?.explanation ?? L10n.tr("请核对图库编号、原片内容和副本身份。此行未加入交付。") }
        if round.receipt.selected(row) { return L10n.tr("本轮入选") }
        return L10n.tr("仅反馈，未入选")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(row.id + "  " + (photo?.displayName ?? row.filename))
                        .font(.headline).lineLimit(2).truncationMode(.middle)
                    Spacer()
                    Text(label).foregroundStyle(pending ? WorkspaceTokens.warning : WorkspaceTokens.secondaryText)
                }
                if let photo {
                    Text(photo.url.lastPathComponent + " · " + (photo.virtualCopyName ?? L10n.tr("原片")))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(WorkspaceTokens.secondaryText)
                }
                comparison
                if !removed && !pending {
                    if changed {
                        HStack {
                            Label(L10n.tr("发样后已调整"), systemImage: "slider.horizontal.3")
                                .foregroundStyle(WorkspaceTokens.warning)
                            Spacer()
                            if round.receipt.selected(row), let digest {
                                if round.needsApproval(row.id, report: report) {
                                    Button(L10n.tr("确认使用最新调整")) { s.approveReceiptEdit(row.id, digest: digest) }
                                        .disabled(latest == nil || s.clientDelivery?.rejected == true)
                                        .buttonStyle(WorkspaceButtonStyle(selected: true))
                                } else {
                                    Label(L10n.tr("已确认最新调整"), systemImage: "checkmark.circle")
                                        .foregroundStyle(WorkspaceTokens.accent)
                                }
                            }
                        }
                    } else if !sent {
                        Text(L10n.tr("旧图库没有留存发样版本。")).foregroundStyle(WorkspaceTokens.secondaryText)
                    } else if digest != nil {
                        Text(L10n.tr("调整与发样时一致")).foregroundStyle(WorkspaceTokens.secondaryText)
                    }
                }
                if row.hasNote {
                    Divider()
                    HStack {
                        Text(removed ? L10n.tr("上轮备注") : L10n.tr("客户备注")).fontWeight(.medium)
                        Spacer()
                        if !removed {
                            Toggle(L10n.tr("已处理"), isOn: Binding(
                                get: { round.handled.contains(row.id) },
                                set: { s.setReceiptNote(row.id, handled: $0) }))
                        }
                    }
                    Text(row.note).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.trailing, 5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: digest) { await loadLatest() }
    }

    private var comparison: some View {
        HStack(alignment: .top, spacing: 14) {
            if sent {
                VStack(spacing: 6) {
                    SentImage(gallery: round.receipt.galleryID, sequence: row.id, directory: s.clientMappingDirectory)
                        .frame(maxWidth: .infinity).frame(height: 182)
                    Text(L10n.tr("发给客户的小样"))
                }
            }
            if !removed && !pending {
                VStack(spacing: 6) {
                    Group {
                        if let latest {
                            Image(decorative: latest, scale: 1).resizable().scaledToFit()
                        } else if loading {
                            ProgressView().controlSize(.small)
                        } else { Text(L10n.tr("暂时无法预览")) }
                    }.frame(maxWidth: .infinity).frame(height: 182)
                    Text(L10n.tr("最新调整"))
                }
            }
        }
        .foregroundStyle(WorkspaceTokens.secondaryText)
    }

    private func loadLatest() async {
        latest = nil
        guard !removed, !pending, let photo, let proof else { return }
        loading = true
        let active = s.loadedPhotoID == photo.id && s.current?.id == photo.id ? s.params : nil
        let expected = digest
        let worker = Task.detached(priority: .userInitiated) { () -> CGImage? in
            try? autoreleasepool {
                guard !Task.isCancelled, proof.stillMatches(photo) else { return nil }
                let params = try active ?? ProofingExporter.resolvedParams(for: photo)
                guard expected == nil || (try? ProofingExporter.editDigest(params)) == expected else { return nil }
                let session = SequentialExportContext()
                let sample = try ProofingExporter.renderSample(item: photo, params: params, edge: 480,
                                                               session: session, shouldCancel: { Task.isCancelled })
                guard !Task.isCancelled, proof.stillMatches(photo) else { return nil }
                return session.context.createCGImage(sample, from: sample.extent, format: .RGBA8,
                                                      colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            }
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled { latest = result; loading = false }
    }
}
