import SwiftUI
import ImageIO
import CoreImage
import UniformTypeIdentifiers

struct WorkspaceInspector: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    @ObservedObject private var ui: WorkspaceInspectorState
    @State private var confirmReset = false
    init(state: AppState) { self.state = state; ui = state.inspectorUI }
    var body: some View {
        VStack(spacing:0) {
            VStack(spacing:5) {
                HStack {
                    Text(L10n.tr(state.showBefore ? "原图" : state.cropMode ? "裁剪参考" : "调整后"))
                    Spacer()
                    if state.previewing { ProgressView().controlSize(.mini) }
                    Text(L10n.tr("RGB")).monospaced()
                }.font(.system(size:10,weight:.medium)).foregroundStyle(WorkspaceTokens.secondaryText)
                HistogramView(bins:state.hist).frame(height:46)
                    .accessibilityLabel(L10n.tr("当前照片 RGB 直方图"))
            }.padding(.horizontal,12).padding(.top,12).padding(.bottom,10)
            HStack(spacing:4) {
                Button { state.parameterEdits.finishCurrent(); state.nativeAITab = .edit; state.showNativeAI = true } label: {
                    Label(L10n.tr("AI 修图"),systemImage:"sparkles").font(.system(size:11))
                }.buttonStyle(WorkspaceButtonStyle()).disabled(state.source == nil).help(L10n.tr("用本地模型调整照片"))
                Spacer()
                Button { state.parameterEdits.invalidate(); confirmReset = true } label: {
                    Image(systemName:"arrow.counterclockwise").font(.system(size:12)).frame(width:18,height:18)
                }.buttonStyle(WorkspaceButtonStyle()).disabled(state.source == nil).help(L10n.tr("恢复所有默认参数")).accessibilityLabel(L10n.tr("恢复所有默认参数"))
                Button { state.parameterEdits.finishCurrent(); ui.showPresets.toggle() } label: {
                    Label(L10n.tr("预设"),systemImage:"square.grid.2x2").font(.system(size:11)).frame(height:18)
                }.buttonStyle(WorkspaceButtonStyle(selected:ui.showPresets)).help(L10n.tr("浏览预设"))
                    .popover(isPresented:$ui.showPresets,arrowEdge:.leading) {
                        WorkspacePresetBrowser().environmentObject(state)
                    }
                Button { ui.showInformation.toggle() } label: {
                    Image(systemName:"info.circle").font(.system(size:13)).frame(width:18,height:18)
                }.buttonStyle(WorkspaceButtonStyle(selected:ui.showInformation)).help(L10n.tr("照片信息")).accessibilityLabel(L10n.tr("照片信息"))
                    .popover(isPresented:$ui.showInformation,arrowEdge:.leading) {
                        WorkspacePhotoInformation().environmentObject(state)
                    }
            }.padding(.horizontal,10).frame(height:36)
            Divider()
            InspectorPane(transparent:true,ui:ui).disabled(state.source == nil)
        }.environmentObject(ui)
            .alert(L10n.tr("恢复所有默认参数？"),isPresented:$confirmReset) {
                Button(L10n.tr("取消"),role:.cancel) {}
                Button(L10n.tr("恢复默认"),role:.destructive) { state.selectedMask = nil; state.commit(EditParams()) }
            } message: { Text(L10n.tr("此操作可撤销，原始照片不会改变。")) }
    }
}

@MainActor private final class PresetPreviewModel: ObservableObject {
    struct Request { let source: CIImage; let params: EditParams; let photoID: UUID?; let presetID: UUID }
    @Published var image: CGImage?
    @Published var busy = false
    @Published var failed = false
    private var expected: UUID?
    private lazy var queue = LatestWorkQueue<Request,CGImage?>(operation:{ request in
        let e = request.source.extent, scale = min(1,480/max(e.width,e.height))
        let small = request.source.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        let output = Engine.render(small,request.params)
        return Engine.ctx.createCGImage(output,from:output.extent,format:.RGBA8,colorSpace:Engine.srgb)
    },completion:{ [weak self] request, image in
        guard let self, expected == request.presetID else { return }
        self.image = image; busy = false; failed = image == nil
    })
    func show(_ preset: Preset?, source: CIImage?, photoID: UUID?) {
        queue.invalidate(); expected = preset?.id; image = nil; failed = false
        guard let preset, let source else { busy = false; return }
        busy = true; queue.submit(Request(source:source,params:preset.params,photoID:photoID,presetID:preset.id))
    }
}

struct WorkspacePresetCatalog {
    let presets:[Preset]
    let error:String?
    static func load(_ url:URL, fallback:[Preset]) -> Self {
        guard FileManager.default.fileExists(atPath:url.path) else { return Self(presets:fallback,error:nil) }
        do { return Self(presets:try JSONDecoder().decode([Preset].self,from:Data(contentsOf:url)),error:nil) }
        catch { return Self(presets:fallback,error:"预设文件无法读取，已保留原文件。可使用内置预设。") }
    }
}

enum PresetCollection: String, CaseIterable { case all = "全部", builtin = "内置", personal = "我的预设" }
enum WorkspacePresetPolicy {
    static func groups(in presets: [Preset]) -> [String] {
        let seen = Set(presets.map(\.group).filter { !$0.isEmpty })
        return seen.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func filtered(_ presets:[Preset], query:String, collection:PresetCollection, group: String = "") -> [Preset] {
        let q = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return presets.filter { preset in
            let colOK = (collection == .all || (preset.builtin ? collection == .builtin : collection == .personal))
            let grpOK = group.isEmpty || preset.group == group
            let qOK = q.isEmpty
                || preset.name.localizedStandardContains(q)
                || preset.group.localizedStandardContains(q)
                || (preset.builtin && L10n.tr(preset.name).localizedStandardContains(q))
            return colOK && grpOK && qOK
        }
    }
}

struct WorkspacePresetBrowser: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = PresetPreviewModel()
    @State private var query = ""
    @State private var name = ""
    @State private var catalogError: String?
    @State private var importNote: String?
    @State private var collection: PresetCollection = .all
    @State private var selectedGroup: String = ""
    @State private var presets: [Preset] = []
    @State private var selection: UUID?
    @State private var hoveredID: UUID?
    @State private var amount: Double = 1.0
    @State private var preserveWBAndExposure: Bool = false
    @State private var isDropTargeted: Bool = false
    @State private var renamingPreset: Preset? = nil
    @State private var renameDraft: String = ""
    private var selected: Preset? { presets.first { $0.id == selection } }
    private var activePreviewTarget: Preset? { presets.first { $0.id == (hoveredID ?? selection) } }
    private var availableGroups: [String] { WorkspacePresetPolicy.groups(in: presets) }
    private var shown: [Preset] { WorkspacePresetPolicy.filtered(presets, query:query, collection:collection, group:selectedGroup) }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(L10n.tr("预设")).font(.system(size:16,weight:.semibold))
                Spacer()
                Button(L10n.tr("导入 LR .xmp / 文件夹…")) { importLRPresets() }
                    .controlSize(.small)
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker(L10n.tr("集合"),selection:$collection) { ForEach(PresetCollection.allCases,id:\.self) { Text(L10n.tr($0.rawValue)).tag($0) } }.pickerStyle(.segmented)
            if !availableGroups.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        Button(L10n.tr("全部分组")) { selectedGroup = "" }
                            .buttonStyle(WorkspaceButtonStyle(selected: selectedGroup.isEmpty))
                            .controlSize(.mini)
                        ForEach(availableGroups, id: \.self) { grp in
                            Button(grp) { selectedGroup = (selectedGroup == grp) ? "" : grp }
                                .buttonStyle(WorkspaceButtonStyle(selected: selectedGroup == grp))
                                .controlSize(.mini)
                        }
                    }
                }
            }
            TextField(L10n.tr("搜索预设或分组（支持拖入 .xmp 文件/文件夹）"),text:$query).textFieldStyle(.roundedBorder)
            if let catalogError { Label(L10n.tr(catalogError),systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
            if let importNote { Text(importNote).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).fixedSize(horizontal:false,vertical:true) }
            if let target = activePreviewTarget, !target.importWarnings.isEmpty {
                Label(target.importWarnings.joined(separator: "；"), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment:.top,spacing:12) {
                ScrollView {
                    LazyVStack(spacing:3) {
                        ForEach(shown) { preset in
                            Button {
                                if selection == preset.id {
                                    applyPreset(preset)
                                } else {
                                    selection = preset.id
                                    refreshPreview()
                                }
                            } label: {
                                HStack(spacing:7) {
                                    Image(systemName:preset.builtin ? "sparkles" : (preset.isLRPreset ? "slider.horizontal.3" : "person.crop.square"))
                                        .frame(width:16)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(preset.builtin ? L10n.tr(preset.name) : preset.name)
                                            .lineLimit(2)
                                        if !preset.group.isEmpty {
                                            Text(preset.group)
                                                .font(.system(size: 9.5))
                                                .foregroundStyle(WorkspaceTokens.secondaryText)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth:.infinity,alignment:.leading)
                                    if !preset.importWarnings.isEmpty {
                                        Image(systemName: "exclamationmark.triangle")
                                            .font(.system(size: 10))
                                            .foregroundStyle(.orange)
                                    }
                                    if selection == preset.id { Image(systemName:"checkmark").font(.caption) }
                                }.font(.system(size:12)).padding(.horizontal,8).padding(.vertical,6).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .background((selection == preset.id || hoveredID == preset.id) ? WorkspaceTokens.accent.opacity(selection == preset.id ? 0.14 : 0.06) : .clear,in:RoundedRectangle(cornerRadius:6))
                                .accessibilityAddTraits(selection == preset.id ? .isSelected : [])
                                .onHover { inside in
                                    if inside {
                                        hoveredID = preset.id
                                        refreshPreview()
                                    } else if hoveredID == preset.id {
                                        hoveredID = nil
                                        refreshPreview()
                                    }
                                }
                                .contextMenu {
                                    Button(L10n.tr("应用预设")) { applyPreset(preset) }
                                    if !preset.builtin {
                                        Button(L10n.tr("重命名…")) {
                                            renameDraft = preset.name
                                            renamingPreset = preset
                                        }
                                        Divider()
                                        Button(L10n.tr("删除"), role: .destructive) { deletePreset(preset) }
                                    }
                                }
                        }
                        if shown.isEmpty { Text(L10n.tr("没有匹配的预设")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).padding(.vertical,30) }
                    }
                }.frame(width:176,height:208)
                VStack(spacing:8) {
                    ZStack {
                        RoundedRectangle(cornerRadius:8).fill(WorkspaceTokens.chartColor)
                        if let image = preview.image { Image(decorative:image,scale:1).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius:8)) }
                        else if preview.busy { ProgressView() }
                        else { Text(L10n.tr(preview.failed ? "无法生成预览" : "选择预设以预览")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText) }
                    }.frame(width:244,height:180)
                    Text(activePreviewTarget.map { $0.builtin ? L10n.tr($0.name) : $0.name } ?? L10n.tr("当前照片预览"))
                        .font(.caption).foregroundStyle(WorkspaceTokens.secondaryText).lineLimit(1)
                }
            }
            HStack(spacing: 8) {
                Text(L10n.tr("预设强度"))
                    .font(.system(size: 11)).foregroundStyle(WorkspaceTokens.secondaryText)
                Slider(value: $amount, in: 0...2.0, step: 0.05) { _ in }
                    .controlSize(.small)
                    .onChange(of: amount) { _, _ in refreshPreview() }
                Text("\(Int((amount * 100).rounded()))%")
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 42, alignment: .trailing)
            }
            Toggle(L10n.tr("保留当前白平衡与曝光"), isOn: $preserveWBAndExposure)
                .font(.system(size: 11))
                .toggleStyle(.checkbox)
                .onChange(of: preserveWBAndExposure) { _, _ in refreshPreview() }
            HStack {
                TextField(L10n.tr("保存当前调整为新预设"),text:$name).textFieldStyle(.roundedBorder)
                Button(L10n.tr("保存")) {
                    let preset = Preset(name:String(name.trimmingCharacters(in:.whitespacesAndNewlines).prefix(120)),params:s.params,group:L10n.tr("我的预设"))
                    if s.savePresets(presets+[preset]) { presets.append(preset); name = ""; catalogError = nil }
                }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || s.source == nil || catalogError != nil)
            }
            HStack { Text(L10n.tr("预览按当前照片实况合成，双击预设可直接套用")).font(.caption).foregroundStyle(WorkspaceTokens.secondaryText); Spacer()
                Button(L10n.tr("取消"),role:.cancel) { dismiss() }
                Button(L10n.tr("应用预设")) {
                    if let selected { applyPreset(selected) }
                }
                    .buttonStyle(WorkspaceButtonStyle(prominent:true)).keyboardShortcut(.defaultAction).disabled(selected == nil || s.source == nil || s.syncRunning)
            }
        }.padding(16).frame(width:468).workspaceGlassPanel()
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(isDropTargeted ? WorkspaceTokens.accent : .clear, lineWidth: 2)
                    .padding(2)
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDroppedProviders(providers)
                return true
            }
            .onAppear { load() }
            .onChange(of:s.current?.id) { _, _ in refreshPreview() }
            .sheet(item: $renamingPreset) { target in
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.tr("重命名预设")).font(.headline)
                    TextField(L10n.tr("预设名称"), text: $renameDraft).textFieldStyle(.roundedBorder)
                    HStack {
                        Spacer()
                        Button(L10n.tr("取消"), role: .cancel) { renamingPreset = nil }
                        Button(L10n.tr("保存")) {
                            let clean = String(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
                            if !clean.isEmpty, let idx = presets.firstIndex(where: { $0.id == target.id }) {
                                presets[idx].name = clean
                                _ = s.savePresets(presets)
                            }
                            renamingPreset = nil
                        }.buttonStyle(WorkspaceButtonStyle(prominent: true))
                            .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .padding(16)
                .frame(width: 280)
            }
    }
    private func load() {
        let catalog = WorkspacePresetCatalog.load(s.presetsURL,fallback:s.loadPresets())
        presets = catalog.presets; catalogError = catalog.error
    }
    private func refreshPreview() {
        if let target = activePreviewTarget {
            let effective = s.resolvedPresetParams(target, amount: amount, preserveWBAndExposure: preserveWBAndExposure)
            let wrapped = Preset(id: target.id, name: target.name, params: effective, builtin: target.builtin)
            preview.show(wrapped, source: s.source, photoID: s.current?.id)
        } else {
            preview.show(nil, source: s.source, photoID: s.current?.id)
        }
    }
    private func applyPreset(_ preset: Preset) {
        let next = s.resolvedPresetParams(preset, amount: amount, preserveWBAndExposure: preserveWBAndExposure)
        s.commit(next)
        dismiss()
    }
    private func deletePreset(_ target: Preset) {
        guard !target.builtin else { return }
        let next = presets.filter { $0.id != target.id }
        if s.savePresets(next) {
            presets = next
            if selection == target.id { selection = nil; refreshPreview() }
        }
    }
    private func handleDroppedProviders(_ providers: [NSItemProvider]) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in
                    importXMPURLs([url])
                }
            }
        }
    }
    private func collectXMPURLs(from roots: [URL]) -> [(url: URL, folderGroup: String)] {
        let fm = FileManager.default
        var collected: [(URL, String)] = []
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let rootName = root.lastPathComponent
                if let en = fm.enumerator(at: root, includingPropertiesForKeys: nil) {
                    for case let fileURL as URL in en where fileURL.pathExtension.lowercased() == "xmp" {
                        let parentName = fileURL.deletingLastPathComponent().lastPathComponent
                        let grp = parentName == rootName ? rootName : parentName
                        collected.append((fileURL, grp))
                    }
                }
            } else if root.pathExtension.lowercased() == "xmp" {
                collected.append((root, ""))
            }
        }
        return collected
    }
    private func importLRPresets() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        if let xmpType = UTType(filenameExtension: "xmp") {
            p.allowedContentTypes = [xmpType, .folder]
        }
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        importXMPURLs(p.urls)
    }
    private func importXMPURLs(_ roots: [URL]) {
        let pairs = collectXMPURLs(from: roots)
        guard !pairs.isEmpty else {
            importNote = L10n.tr("未找到任何 .xmp 文件")
            return
        }
        var next = presets
        var added = 0, updated = 0, warnCount = 0
        var lastID: UUID? = nil
        for item in pairs {
            guard let parsed = XMPSidecar.parsePreset(from: item.url, defaultGroup: item.folderGroup) else { continue }
            if !parsed.importWarnings.isEmpty { warnCount += 1 }
            if let existingIdx = next.firstIndex(where: { !$0.builtin && $0.name == parsed.name && $0.group == parsed.group }) {
                var replacement = parsed
                replacement.id = next[existingIdx].id
                next[existingIdx] = replacement
                updated += 1
                lastID = replacement.id
            } else {
                next.append(parsed)
                added += 1
                lastID = parsed.id
            }
        }
        guard added + updated > 0 else {
            importNote = L10n.tr("未从所选 XMP 中解析出有效调色预设")
            return
        }
        if s.savePresets(next) {
            presets = next
            selection = lastID
            catalogError = nil
            if warnCount > 0 {
                importNote = String(format: L10n.tr("已导入 %d 个，更新 %d 个（%d 个含外部 Look/配置文件提醒）"), added, updated, warnCount)
            } else {
                importNote = String(format: L10n.tr("已导入 %d 个，更新 %d 个 XMP 预设"), added, updated)
            }
            refreshPreview()
        }
    }
}

struct WorkspacePhotoInformation: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject private var s: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var metadata: [String:String] = [:]
    @State private var newKeyword: String = ""
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(L10n.tr("照片信息")).font(.system(size:16,weight:.semibold)); Spacer(); Button(L10n.tr("完成")) { dismiss() } }
            Text(s.current?.url.lastPathComponent ?? "未选择照片").font(.system(size:13,weight:.medium)).textSelection(.enabled)
            information("原图尺寸",value:s.sourceSize.width > 0 ? "\(Int(s.sourceSize.width)) × \(Int(s.sourceSize.height))" : "—")
            information("当前输出",value:s.displayFrame.map { "\(Int($0.editedExtent.width)) × \(Int($0.editedExtent.height))" } ?? "—")
            information("预览",value:s.displayFrame.map { "\($0.image.width) × \($0.image.height) · \($0.fullResolution ? "完整" : "代理")" } ?? "—")
            ForEach(["相机","镜头","ISO","快门","光圈","拍摄时间"],id:\.self) { key in information(key,value:metadata[key] ?? "—") }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("关键词")).font(.system(size: 11, weight: .semibold)).foregroundStyle(WorkspaceTokens.secondaryText)
                if !s.currentKeywords.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(s.currentKeywords, id: \.self) { kw in
                                HStack(spacing: 3) {
                                    Text(kw).font(.system(size: 10.5))
                                    Button {
                                        s.setKeywords(s.currentKeywords.filter { $0 != kw })
                                    } label: {
                                        Image(systemName: "xmark").font(.system(size: 8))
                                    }.buttonStyle(.plain)
                                }
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(WorkspaceTokens.accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField(L10n.tr("添加关键词（回车保存）"), text: $newKeyword)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11))
                        .onSubmit { addKeyword() }
                        .disabled(s.current == nil)
                    Button(L10n.tr("添加")) { addKeyword() }
                        .controlSize(.small)
                        .disabled(s.current == nil || newKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Divider()
            Text(s.current?.url.path ?? "—").font(.system(size:11)).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            Button(L10n.tr("在访达中显示")) { if let url = s.current?.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }.disabled(s.current == nil)
            if let error = s.workflowError { Label(error,systemImage:"exclamationmark.triangle").font(.caption).foregroundStyle(WorkspaceTokens.error).fixedSize(horizontal:false,vertical:true) }
        }.padding(16).frame(width:330).workspaceGlassPanel()
            .task(id:s.current?.url) { metadata = WorkspacePhotoMetadata.read(s.current?.url) }
    }
    private func addKeyword() {
        let trimmed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        s.setKeywords(s.currentKeywords + [trimmed])
        newKeyword = ""
    }
    private func information(_ name:String,value:String) -> some View {
        HStack(alignment:.firstTextBaseline) { Text(L10n.tr(name)).foregroundStyle(WorkspaceTokens.secondaryText); Spacer(); Text(value).textSelection(.enabled) }.font(.system(size:12))
    }
}

enum WorkspacePhotoMetadata {
    static func read(_ url:URL?) -> [String:String] {
        guard let url, let src = CGImageSourceCreateWithURL(url as CFURL,nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [String:Any] else { return [:] }
        let exif = p[kCGImagePropertyExifDictionary as String] as? [String:Any] ?? [:]
        let tiff = p[kCGImagePropertyTIFFDictionary as String] as? [String:Any] ?? [:]
        var result:[String:String] = [:]
        result["相机"] = tiff[kCGImagePropertyTIFFModel as String] as? String
        result["镜头"] = exif[kCGImagePropertyExifLensModel as String] as? String
        result["拍摄时间"] = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String
        if let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = iso.first { result["ISO"] = first.stringValue }
        if let f = exif[kCGImagePropertyExifFNumber as String] as? NSNumber { result["光圈"] = "ƒ/"+f.stringValue }
        if let t = exif[kCGImagePropertyExifExposureTime as String] as? Double, t > 0 { result["快门"] = t < 1 ? "1/\(Int((1/t).rounded())) s" : String(format:"%.2f s",t) }
        return result
    }
}
