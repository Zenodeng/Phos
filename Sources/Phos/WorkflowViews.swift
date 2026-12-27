import SwiftUI

struct SyncSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss
    @State private var useCopied = false
    @State private var groups = EditGroup.defaults

    private var targets: [SyncTarget] { s.syncTargets(useCopied: useCopied) }
    private var canUseCurrent: Bool { s.source != nil && !s.sidecarReadFailed && !s.syncTargets(useCopied: false).isEmpty }
    private var canUseCopied: Bool { s.copiedParams != nil && !s.syncTargets(useCopied: true).isEmpty }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.tr("同步调整")).font(.headline)
            WorkspaceGlassSegmentedControl(selection: $useCopied, options: [false, true]) { isCopied in
                Text(L10n.tr(isCopied ? "已复制的调整" : "当前照片"))
            }
            .controlSize(.small)
            .disabled(!canUseCurrent || !canUseCopied)
            .accessibilityLabel(L10n.tr("来源"))
            if s.sidecarReadFailed { Text(L10n.tr("只读照片不能作为同步来源")).font(.caption).foregroundStyle(WorkspaceTokens.warning) }
            Text(useCopied ? s.copiedName : (s.current?.sourceDisplayName ?? ""))
                .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            WorkspaceHairlineDivider()
            HStack(spacing: 8) {
                Text(L10n.tr("同步分组")).font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                Button(L10n.tr("全选")) { groups = Set(EditGroup.allCases) }.controlSize(.mini)
                Button(L10n.tr("全不选")) { groups = [] }.controlSize(.mini)
            }
            ForEach(EditGroup.allCases) { group in
                Toggle(L10n.tr(group.label), isOn: Binding(
                    get: { groups.contains(group) },
                    set: { if $0 { groups.insert(group) } else { groups.remove(group) } }
                ))
            }
            WorkspaceHairlineDivider()
            HStack {
                Text(L10n.tr("\(targets.count) 张目标照片")).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("同步")) {
                    guard let params = useCopied ? s.copiedParams : (canUseCurrent ? s.params : nil) else { return }
                    let copied = useCopied
                    let urls = targets, selectedGroups = groups
                    s.syncGroups = selectedGroups
                    s.startSynchronize(params, targets: urls, groups: selectedGroups, usingCopied: copied)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).buttonStyle(WorkspaceButtonStyle(prominent:true))
                .disabled(targets.isEmpty || groups.isEmpty || s.jobRunning || (useCopied ? !canUseCopied : !canUseCurrent))
            }
        }.padding(20).frame(width: 420)
            .onAppear { groups = s.syncGroups; useCopied = !canUseCurrent && canUseCopied }
    }
}

struct SnapshotSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var original: [EditSnapshot] = []
    @State private var drafts:[EditSnapshot] = []
    @State private var restoreTarget: EditSnapshot?
    private var pendingName: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)) }
    private var unsaved: Bool { drafts != original || !pendingName.isEmpty }
    @State private var name = ""
    @State private var photoID:UUID?
    @State private var error:String?
    @State private var editingSnapshotID: UUID? = nil
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L10n.tr("命名快照")).font(.system(size:17,weight:.semibold))
            Text(L10n.tr("保存调整的不同版本，原始照片始终保留")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText)
            HStack {
                TextField(L10n.tr("快照名称"),text:$name).textFieldStyle(WorkspaceTextFieldStyle()).onSubmit { add() }
                Button(L10n.tr("添加")) { add() }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || s.source == nil)
            }
            if !pendingName.isEmpty && EditSnapshot.uniqueName(pendingName, among: drafts) != pendingName {
                Text(L10n.tr("名称已存在，将保存为") + " " + EditSnapshot.uniqueName(pendingName, among: drafts))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing:8) {
                    ForEach($drafts) { $snapshot in
                        HStack {
                            VStack(alignment:.leading,spacing:4) {
                                if editingSnapshotID == snapshot.id {
                                    TextField(L10n.tr("名称"),text:$snapshot.name)
                                        .textFieldStyle(WorkspaceTextFieldStyle())
                                        .accessibilityLabel(L10n.tr("快照名称"))
                                        .onSubmit { editingSnapshotID = nil }
                                } else {
                                    Text(snapshot.name)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(WorkspaceTokens.primaryText)
                                        .onTapGesture(count: 2) { editingSnapshotID = snapshot.id }
                                }
                                Text(snapshot.created.formatted(date:.abbreviated,time:.shortened) + " · " + description(snapshot))
                                    .workspaceNumericFont(size: 10.5)
                                    .foregroundStyle(WorkspaceTokens.secondaryText)
                            }
                            Spacer(minLength: 6)
                            Button {
                                editingSnapshotID = (editingSnapshotID == snapshot.id ? nil : snapshot.id)
                            } label: {
                                Image(systemName: editingSnapshotID == snapshot.id ? "checkmark" : "pencil")
                                    .font(.system(size: 11))
                            }
                            .help(L10n.tr(editingSnapshotID == snapshot.id ? "完成" : "重命名"))
                            .accessibilityLabel(L10n.tr(editingSnapshotID == snapshot.id ? "完成" : "重命名"))
                            Button(L10n.tr("恢复")) {
                                if unsaved { restoreTarget = snapshot }
                                else { restore(snapshot) }
                            }
                                .disabled(snapshot.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                            Button { drafts.removeAll { $0.id == snapshot.id } } label: { Image(systemName:"trash").foregroundStyle(WorkspaceTokens.error) }.help(L10n.tr("移除快照")).accessibilityLabel(L10n.tr("移除快照"))
                        }.padding(8)
                            .background(Color.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius:8, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5).allowsHitTesting(false))
                    }
                    if drafts.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 24)).foregroundStyle(.secondary.opacity(0.6))
                            Text(L10n.tr("暂无快照")).foregroundStyle(WorkspaceTokens.secondaryText)
                        }
                        .padding(.vertical, 50)
                    }
                }
            }.frame(height:260)
            if let error { Text(L10n.tr(error)).font(.caption).foregroundStyle(WorkspaceTokens.error) }
            HStack {
                Button(L10n.tr("取消"),role:.cancel) { dismiss() }.keyboardShortcut(.cancelAction); Spacer()
                Button(L10n.tr(pendingName.isEmpty ? "保存" : "添加并保存")) { if persist() { dismiss() } }.keyboardShortcut(.defaultAction).buttonStyle(WorkspaceButtonStyle(prominent:true))
                    .disabled(drafts.contains { $0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty })
            }
        }.padding(20).frame(width:450)
            .onAppear { drafts = s.snapshots; original = drafts; photoID = s.current?.id }
            .confirmationDialog(L10n.tr("列表有未保存的改动"), isPresented: Binding(
                get: { restoreTarget != nil }, set: { if !$0 { restoreTarget = nil } }
            ), titleVisibility: .visible, presenting: restoreTarget) { target in
                Button(L10n.tr("保存列表并恢复")) { if persist() { restore(target) } }
                Button(L10n.tr("放弃列表改动并恢复"), role: .destructive) { restore(target) }
                Button(L10n.tr("取消"), role: .cancel) {}
            }
    }
    private func add() {
        let trimmed = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty, s.source != nil else { return }
        drafts.append(EditSnapshot(name:EditSnapshot.uniqueName(trimmed, among: drafts), params:s.params)); name = ""
    }
    private func description(_ snapshot: EditSnapshot) -> String {
        let p = snapshot.params
        return String(format: L10n.tr("曝光 %+.2f EV · %d 个蒙版"), p.exposure, p.masks.count)
    }
    private func restore(_ snapshot: EditSnapshot) {
        guard photoID == s.current?.id, !s.sidecarReadFailed, !s.syncRunning else {
            error = "照片已改变，请重新打开快照"; return
        }
        s.clearAutoTone()
        if s.commit(snapshot.params, label: L10n.tr("恢复快照")) {
            s.reconcileSelectionWithCurrentParams()
            dismiss()
        } else { error = "快照恢复失败，请重试" }
    }
    private func persist() -> Bool {
        guard photoID == s.current?.id else { error = "照片已改变，请重新打开快照"; return false }
        guard s.snapshots == original, !s.sidecarReadFailed, !s.syncRunning else {
            error = "快照列表已改变或照片只读，请重新打开快照"; return false
        }
        if !pendingName.isEmpty { add() }
        guard drafts.allSatisfy({ !$0.name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else {
            error = "快照名称不能为空"; return false
        }
        let previous = s.snapshots
        s.snapshots = drafts
        if !s.saveCurrent() { s.snapshots = previous; error = "快照保存失败，原记录已保留"; return false }
        original = s.snapshots
        drafts = original
        return true
    }
}

struct OutputPrecisionControls: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    @Binding var settings: ExportSettings
    var cutout: Bool = false
    @State private var iccChoices: [SoftProofEngine.ProfileChoice] = SoftProofEngine.availableProfiles()

    private var formatSupportsCMYK: Bool {
        let fmt = settings.format.lowercased()
        return !cutout && (fmt == "tiff" || fmt == "jpg")
    }

    private var iccResolution: SoftProofEngine.ExportICCResolution {
        SoftProofEngine.resolveExportColorSpace(for: settings)
    }

    private var iccStatusNotice: (text: String, isError: Bool)? {
        if settings.exportHDR && !settings.customICCProfilePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ("HDR 导出不可与印刷 ICC 同时启用，请关闭 HDR 或清除印刷 ICC", true)
        }
        switch iccResolution {
        case .missingOrInvalid(let path):
            let name = URL(fileURLWithPath: path).lastPathComponent
            return ("印刷 ICC「\(name)」已失效或无法读取，请重选或恢复默认", true)
        case .custom(_, let name, let cs):
            if cutout && cs.model == .cmyk {
                return ("透明背景抠图不支持 CMYK 印刷配置「\(name)」", true)
            }
            if cs.model == .cmyk && !formatSupportsCMYK {
                return ("\(settings.format.uppercased()) 不支持 CMYK 印刷配置「\(name)」，请改回默认色彩空间", true)
            }
            return nil
        case .standard:
            return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if settings.format == "tiff" {
                WorkspaceGlassSegmentedControl(selection: $settings.tiffBitDepth, options: [8, 16]) { depth in
                    Text(L10n.tr(depth == 8 ? "8 位" : "16 位"))
                }
                .controlSize(.small)
                .disabled(settings.exportHDR)
                .accessibilityLabel(L10n.tr("位深"))
                if settings.exportHDR {
                    Text(L10n.tr("HDR TIFF 已锁定 16 位深 · Display P3"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                }
            }
            Picker(L10n.tr("色彩空间"), selection: $settings.colorSpace) {
                ForEach(ExportColorSpace.allCases, id: \.self) { color in Text(L10n.tr(color.label)).tag(color) }
            }
            .disabled(settings.exportHDR || !settings.customICCProfilePath.isEmpty)
            if settings.exportHDR && settings.format != "tiff" {
                Text(L10n.tr("HDR 导出自动使用 Display P3 / 线性光色域"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            HStack(spacing: 6) {
                let currentReq = settings.customICCProfilePath.trimmingCharacters(in: .whitespacesAndNewlines)
                let customChoices = iccChoices.filter { $0.isCustom && (formatSupportsCMYK || !$0.isCMYK || $0.id == currentReq) }
                let missingCurrent = !currentReq.isEmpty
                    && currentReq != "genericCMYK"
                    && !customChoices.contains(where: { $0.id == currentReq })
                Picker(L10n.tr("印刷 ICC"), selection: $settings.customICCProfilePath) {
                    Text(L10n.tr("跟随上方色彩空间")).tag("")
                    if formatSupportsCMYK || currentReq == "genericCMYK" {
                        Text(L10n.tr("Generic CMYK（四色胶印）")).tag("genericCMYK")
                    }
                    ForEach(customChoices) { p in
                        Text(p.name).tag(p.id)
                    }
                    if missingCurrent {
                        Text("\(L10n.tr("已失效"))：\(URL(fileURLWithPath: currentReq).lastPathComponent)").tag(currentReq)
                    }
                }
                .disabled(settings.exportHDR)
                Button(L10n.tr("导入…")) {
                    s.importICCProfile {
                        iccChoices = SoftProofEngine.availableProfiles()
                    }
                }
                .controlSize(.small)
                .disabled(settings.exportHDR)
            }
            if let notice = iccStatusNotice {
                HStack(spacing: 6) {
                    Label(L10n.tr(notice.text), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(notice.isError ? WorkspaceTokens.error : WorkspaceTokens.accent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if !settings.customICCProfilePath.isEmpty {
                        Button(L10n.tr("清除")) {
                            settings.customICCProfilePath = ""
                        }
                        .controlSize(.mini)
                    }
                }
            }
        }
        .onAppear {
            iccChoices = SoftProofEngine.availableProfiles()
        }
    }
}

struct MaskEditingControls: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Toggle(L10n.tr("显示选区"), isOn: $s.showMaskOverlay)
                    .toggleStyle(.checkbox)
                    .lineLimit(1)
                Spacer(minLength: 4)
                WorkspaceGlassSegmentedControl(selection: $s.maskTool, options: MaskTool.allCases) { tool in
                    Image(systemName: tool.symbol)
                        .font(.system(size: 11))
                        .help(L10n.tr(tool.label))
                        .accessibilityLabel(L10n.tr(tool.label))
                }
                .controlSize(.mini)
                .frame(width: 96)
                .accessibilityLabel(L10n.tr("蒙版工具"))
            }
            if s.maskTool != .position {
                SliderRow(label: "笔刷", value: $s.brushRadius, range: 0.005...0.3, defaultValue:0.05, photoScoped:false, parameterID: "brushRadius")
                SliderRow(label: "软边", value: $s.brushFeather, range: 0...1, defaultValue:0.5, photoScoped:false, parameterID: "brushFeather")
                Toggle(L10n.tr("自动边缘吸附"), isOn: s.maskTool == .erase ? $s.eraseAutoMask : $s.brushAutoMask)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.system(size: 11))
    }
}
