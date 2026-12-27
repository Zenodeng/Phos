import Foundation
import AppKit
import CryptoKit
import Vision
import CoreImage

/// A fixed, locally granted set of originals. The model sees ordinal numbers, never source paths.
@MainActor final class AgentBatch: ObservableObject {
    struct Entry: Sendable {
        let number: Int
        let id: UUID
        let url: URL
        let camera: String
        let date: Date?
        let identity: String
        var target: SyncTarget { SyncTarget(url,cameraModel:camera) }
        var valid: Bool { OrganizeDirectoryIdentity.fileID(url) == identity }
    }
    struct Change {
        let entry: Entry
        let before, after: EditParams
    }
    struct Rated {
        let entry: Entry
        var metric: PhotoCullMetrics
        let feature: VNFeaturePrintObservation?
        let fingerprint: Data
    }

    @Published private(set) var count = 0
    @Published private(set) var selected = [Int]()
    @Published private(set) var progress = ""
    @Published private(set) var running = false
    @Published private(set) var canUndo = false
    @Published private(set) var destination: URL?
    @Published var exportAllowed = false
    @Published var parent: URL?
    @Published var useSelection = false
    private var entries = [Entry]()
    private var expectedSelection = Set<UUID>()
    private var sidecars = [Int:String]()
    private var scores = [Int:PhotoCullMetrics]()
    private var undo = [Change]()
    private var undoOwner: PhosAgent.Origin?
    private weak var state: AppState?
    private weak var agent: PhosAgent?
    private var token = UUID()
    private var job: Task<Void,Never>?
    private var jobID = UUID()
    private var operation = ""
    private var outcome = "ready"
    private var details = AgentJSON()
    private var revision = UUID().uuidString
    private var cancelled = false
    private var exportCancellation: WorkspaceCancellation?
    private var writing = false
    private var issuingMarks = false
    private(set) var lastError: String?

    var active: Bool { count != 0 }
    var showResult: Bool {
        !progress.isEmpty && (!active || lastError != nil || (outcome != "ready" && operation != "phos_cull"))
    }
    var exportParent: URL {
        parent ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Phos 导出",isDirectory:true)
    }
    func candidates(_ s: AppState) -> [PhotoItem] {
        var seen = Set<URL>()
        return s.visiblePhotoIndices.compactMap { i in
            guard s.items.indices.contains(i) else { return nil }
            let item = s.items[i]
            guard !item.isVirtualCopy, !item.rejected, !item.cameraProtected,
                  !useSelection || s.selectedPhotos.contains(item.id), seen.insert(item.url).inserted else { return nil }
            return item
        }
    }
    private struct GrantInput: Sendable, Equatable {
        let id: UUID
        let url: URL
        let camera: String
        let date: Date?
        init(_ item: PhotoItem) {
            id = item.id
            url = item.url
            camera = item.cameraModel
            date = item.captureDate
        }
    }
    private struct GrantSnapshot: Sendable {
        var entries = [Entry]()
        var stamps = [Int: String]()
    }

    private nonisolated static func snapshot(_ input: [GrantInput]) -> GrantSnapshot? {
        var result = GrantSnapshot()
        result.entries.reserveCapacity(input.count)
        result.stamps.reserveCapacity(input.count)
        for (index, item) in input.enumerated() {
            guard !Task.isCancelled, let identity = OrganizeDirectoryIdentity.fileID(item.url) else { return nil }
            let e = Entry(number: index + 1, id: item.id, url: item.url, camera: item.camera, date: item.date, identity: identity)
            let version = stamp(e)
            guard !version.hasSuffix("-invalid") else { return nil }
            result.entries.append(e)
            result.stamps[e.number] = version
        }
        return result
    }

    func grant(_ s: AppState, agent owner: PhosAgent) {
        guard !running, !owner.chatOnly, owner.bind(s), !s.folderLoading, !s.jobRunning, !s.metadataWriting, !s.cullingRunning else { return }
        let input = candidates(s).map(GrantInput.init)
        guard !input.isEmpty else { progress = L10n.tr("没有符合条件的原片"); return }
        revoke()
        let selection = s.selectedPhotos, focus = s.current?.id, selectionOnly = useSelection
        let grantID = token, rev = revision
        func publish(_ snapshot: GrantSnapshot?) {
            guard token == grantID else { return }
            guard let snapshot, revision == rev, !owner.chatOnly, !s.folderLoading, !s.jobRunning, !s.metadataWriting,
                  !s.cullingRunning, selectionOnly == useSelection, selection == s.selectedPhotos, focus == s.current?.id,
                  owner.bind(s), candidates(s).map(GrantInput.init) == input else {
                progress = L10n.tr("照片已变化，请刷新后重试。")
                return
            }
            state = s
            agent = owner
            entries = snapshot.entries
            sidecars = snapshot.stamps
            expectedSelection = selection
            selected = entries.map(\.number)
            count = entries.count
            progress = String(format:L10n.tr("已授权 %d 张原片"), count)
            owner.record("Phos", progress)
        }
        // Small grants retain the synchronous command contract. Large selections
        // capture only immutable rows and must still match before any grant becomes visible.
        if input.count <= 64 {
            publish(Self.snapshot(input))
            return
        }
        running = true
        cancelled = false
        operation = "preparing"
        progress = String(format: L10n.tr("正在处理 %d 张"), input.count)
        job = Task {
            defer {
                if operation == "preparing" { operation = "" }
                running = false
                job = nil
            }
            let worker = Task.detached(priority: .userInitiated) { Self.snapshot(input) }
            let snapshot = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, token == grantID else {
                if token == grantID { progress = "" }
                return
            }
            operation = ""
            publish(snapshot)
        }
    }

    func changed() {
        if running && operation == "preparing" { cancel(); return }
        if !active { return }
        revision = UUID().uuidString
        if running && !writing && !issuingMarks && operation != "phos_batch_export" { cancel() }
    }

    func revokeEdits() {
        if operation == "phos_batch_adjust" || operation == "phos_batch_undo" || issuingMarks { cancel() }
    }

    func cancel() {
        guard running else { return }
        cancelled = true
        job?.cancel()
        exportCancellation?.cancel()
        if issuingMarks { state?.batchMetadataCancellation?.cancel() }
    }

    func restoreLast() {
        guard let owner = undoOwner, canUndo, !running, agent?.allowEdits == true else { return }
        let rev = revision
        Task { [weak self] in
            _ = await self?.call("phos_batch_undo",["batchRevision":rev],from:owner)
        }
    }

    func revoke() {
        cancel()
        token = UUID()
        entries.removeAll(); expectedSelection.removeAll(); scores.removeAll(); sidecars.removeAll()
        undo.removeAll(); undoOwner = nil; canUndo = false
        count = 0; selected = []; exportAllowed = false; destination = nil
        progress = ""; operation = ""; outcome = "ready"; details = [:]; lastError = nil
        revision = UUID().uuidString
    }

    private nonisolated static func stamp(_ e: Entry) -> String {
        let path = SidecarStore.existingURL(for:e.url)
        if FileManager.default.fileExists(atPath:path.path) {
            return "json-" + (OrganizeDirectoryIdentity.fileID(path) ?? "invalid")
        }
        let xmp = XMPSidecar.url(for:e.url)
        if FileManager.default.fileExists(atPath:xmp.path) { return "xmp-" + (OrganizeDirectoryIdentity.fileID(xmp) ?? "invalid") }
        return "new"
    }

    private func status(_ s: AppState, reportError: Bool = false) -> AgentReply {
        var json = details
        json["batchRevision"] = revision
        json["scopeCount"] = count
        json["selectedCount"] = selected.count
        json["selected"] = Array(selected.prefix(200))
        json["truncated"] = selected.count > 200
        json["status"] = outcome
        json["operation"] = operation
        json["canUndo"] = canUndo
        json["selectionChanged"] = s.selectedPhotos != expectedSelection
        json["editsAllowed"] = agent?.allowEdits == true && !s.editingLocked
        json["previewAllowed"] = agent?.sharePreview == true
        json["exportAllowed"] = exportAllowed
        json["running"] = running
        if running { json["progress"] = progress }
        if let lastError { json["error"] = lastError }
        if !scores.isEmpty {
            json["top"] = selected.prefix(30).compactMap { n -> AgentJSON? in
                guard let m = scores[n] else { return nil }
                return ["index":n,"score":Int(m.overallScore.rounded()),"faces":m.faceCount,
                        "sharpness":Int(m.sharpnessScore.rounded()),"exposure":Int(m.exposureScore.rounded())]
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject:json,options:.sortedKeys) else { return .error("Invalid batch state.") }
        return AgentReply(text:String(decoding:data,as:UTF8.self),failed:reportError && (outcome == "failed" || outcome == "cancelled"))
    }

    private func selectionIsCurrent(_ s: AppState, _ targets: [Entry]) -> Bool {
        guard active, !targets.isEmpty, !s.folderLoading, !s.metadataWriting, !s.jobRunning, !s.cullingRunning,
              s.selectedPhotos == expectedSelection, s.pendingPhotoEditID == nil, !s.parameterNudge.hasPendingCommit,
              s.presetPreviewParams == nil, s.cropSession == nil, s.maskDrawingKind == nil else { return false }
        return targets.allSatisfy { e in
            guard let item = s.libraryItem(id: e.id) else { return false }
            return item.url == e.url && !item.isVirtualCopy && !item.rejected
                && !item.cameraProtected && !PhotoDropRegistry.isMoving(e.url)
        }
    }

    private func validate(_ s: AppState, _ targets: [Entry]) async -> Bool {
        guard selectionIsCurrent(s, targets), !Task.isCancelled else { return false }
        let grant = token, rev = revision, versions = sidecars, wasRunning = running
        let worker = Task.detached(priority: .userInitiated) {
            targets.allSatisfy { entry in
                guard !Task.isCancelled, entry.valid, let expected = versions[entry.number] else { return false }
                return !expected.hasSuffix("-invalid") && Self.stamp(entry) == expected
            }
        }
        let matches = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        return matches && !Task.isCancelled && token == grant && rev == revision && running == wasRunning
            && state === s && selectionIsCurrent(s, targets)
    }

    private struct Request: Decodable {
        var batchRevision: String
        var limit: Int?
        var strict: Bool?
        var markPicked: Bool?
        var index: Int?
        var indices: [Int]?
        var autoTone: Bool?
        var relative: Bool?
        var longEdge: Int?
        var quality: Double?
        var format: String?
    }

    func call(_ name: String, _ args: AgentJSON, from origin: PhosAgent.Origin) async -> AgentReply {
        guard let s = state, active, let owner = agent else { return .error("Enable Batch for selected or visible originals in Phos first.") }
        if name == "phos_batch_state" {
            guard args.isEmpty else { return .error("No arguments expected.") }
            return status(s)
        }
        guard !running else { return .error("Batch in progress. Check phos_batch_state.") }
        // Decoding an Optional treats JSON null like an absent key. A missing
        // subset means all selections, so an invalid subset must never fall back.
        guard !args.values.contains(where:{ $0 is NSNull }) else {
            return .error("Null is not a batch argument. Check the intended scope. Supply explicit selected indices for a subset.")
        }
        guard let data = try? JSONSerialization.data(withJSONObject:args), let req = try? JSONDecoder().decode(Request.self,from:data),
              req.batchRevision == revision else { return .error("Stale or malformed batch request. Check phos_batch_state.") }
        guard let spec = Self.tools.first(where:{ $0["name"] as? String == name }),
              let schema = spec["inputSchema"] as? AgentJSON, let props = schema["properties"] as? AgentJSON,
              Set(args.keys).isSubset(of:Set(props.keys)) else { return .error("Unknown batch tool or arguments.") }
        let numbers = Set(selected)
        var targets = entries.filter { numbers.contains($0.number) }
        if name == "phos_cull" { targets = entries }
        if name == "phos_batch_undo" {
            guard !undo.isEmpty && undoOwner == origin else { return .error("No matching batch adjustment to undo.") }
            targets = undo.map(\.entry)
        }
        if let subset = req.indices {
            let ids = Set(subset)
            guard !ids.isEmpty, ids.count == subset.count, ids.isSubset(of:numbers) else { return .error("Use only selected indices.") }
            targets = targets.filter { ids.contains($0.number) }
        }
        if name == "phos_batch_preview" {
            guard let index = req.index, let e = entries.first(where:{ $0.number == index }), await validate(s,[e]),
                  owner.sharePreview else { return .error("Preview denied or photo changed.") }
            let grant = token, rev = revision
            let preview = await Task.detached(priority:.userInitiated) { () -> Data? in
                guard let p = try? SidecarStore.editingRecord(for:e.url,cameraModel:e.camera).params,
                      let source = AppState.loadFastCIForAI(e.url,maxPixelSize:1280),
                      let image = try? PhotoAIEditor.preview(source:source,params:p) else { return nil }
                return try? AgentTools.strippedJPEG(image.1)
            }.value
            guard let preview, token == grant, rev == revision, owner.sharePreview, await validate(s,[e]),
                  owner.sharePreview, owner.authorized(origin) else { return .error("Preview request expired.") }
            owner.record(origin.rawValue,String(format:L10n.tr("已共享第 %d 张预览"),index))
            return AgentReply(text:"index=\(index)",image:preview)
        }
        guard await validate(s,targets), req.batchRevision == revision, !running else { return .error("Selection, files or edits changed. Reauthorize the batch in Phos.") }
        if name == "phos_batch_export" {
            guard exportAllowed, ["jpg","png","tiff"].contains(req.format ?? "jpg"),
                  (0.1...1.0).contains(req.quality ?? 0.95), (req.longEdge ?? 0) == 0 || (64...65535).contains(req.longEdge ?? 0)
            else { return .error("Enable export or check settings.") }
        } else if name != "phos_cull" || req.markPicked == true {
            guard owner.allowEdits, !s.editingLocked, s.requireWritablePhotos(targets.map(\.url)) else { return .error("Editing is disabled or protected.") }
        }
        let patch = args.filter { !["batchRevision","indices","autoTone","relative"].contains($0.key) }
        if name == "phos_batch_adjust" {
            guard req.autoTone == true || !patch.isEmpty else { return .error("Provide adjustments or autoTone.") }
            do { _ = try Self.adjust(patch,relative:req.relative == true,base:EditParams()) }
            catch { return .error("Invalid adjustment or range.") }
        }
        if name == "phos_cull", let n = req.limit, n < 1 { return .error("limit must be positive.") }
        let grant = token
        let id = UUID()
        running = true; cancelled = false; lastError = nil; details = [:]
        jobID = id; operation = name; outcome = "running"; revision = UUID().uuidString
        progress = String(format:L10n.tr("正在处理 %d 张"),targets.count)
        owner.record(origin.rawValue,progress)
        job = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.jobID == id {
                    self.running = false; self.job = nil; self.exportCancellation = nil
                    self.writing = false; self.issuingMarks = false
                }
            }
            do {
                try self.check(grant)
                switch name {
                case "phos_cull":
                    try await self.cull(s,targets,req,grant)
                case "phos_batch_export":
                    try await self.export(s,targets,req,grant)
                case "phos_batch_adjust","phos_batch_undo":
                    try await self.edit(s,targets,req,patch,origin,grant,restoring:name == "phos_batch_undo")
                default: throw PhotoAIError(message:"Unsupported operation")
                }
                try self.check(grant)
                self.outcome = "completed"
            } catch {
                guard grant == self.token else { return }
                self.outcome = self.cancelled ? "cancelled" : "failed"
                self.lastError = self.cancelled ? "Cancelled. Check completed count." : "Stopped. Check changes and permissions in Phos before retrying."
                self.progress = L10n.tr(self.cancelled ? "批量任务已停止" : "批量处理未全部完成，请检查照片与授权。")
            }
            guard self.token == grant else { return }
            self.revision = UUID().uuidString
            owner.record(origin.rawValue,self.progress)
        }
        // MCP clients have different request deadlines. Keep long runs observable and cancellable.
        for _ in 0..<100 where running && token == grant {
            try? await Task.sleep(nanoseconds:80_000_000)
        }
        guard grant == token, id == jobID else { return .error("Batch authorization expired.") }
        return status(s,reportError:true)
    }

    private func check(_ grant: UUID) throws {
        guard !cancelled, !Task.isCancelled, token == grant else { throw CancellationError() }
    }

    private struct CullSelection: Sendable {
        let scores: [Int: PhotoCullMetrics]
        let chosen: [Entry]
        let counts: [String: Int]
    }

    // Keep Vision observations inside this worker. Only scores, counts and
    // the selected original IDs cross back to the application actor.
    private nonisolated static func rank(_ targets: [Entry], strict: Bool, limit: Int?,
                                        progress: @Sendable (Int) async -> Void) async throws -> CullSelection {
        var results = [Rated]()
        var last = ProcessInfo.processInfo.systemUptime
        let parallelism = min(3,max(1,ProcessInfo.processInfo.activeProcessorCount / 3))
        await withTaskGroup(of:Rated?.self) { group in
            var next = 0, completed = 0
            func enqueue() {
                guard next < targets.count, !Task.isCancelled else { return }
                let e = targets[next]
                next += 1
                group.addTask(priority:.userInitiated) {
                    autoreleasepool {
                        guard !Task.isCancelled, e.valid, let cg = AppState.loadCGForCulling(e.url) else { return nil }
                        let date = SmartCullingEngine.readCaptureDate(for:e.url) ?? e.date
                        let feature: VNFeaturePrintObservation?
                        var metric: PhotoCullMetrics
                        if let cached = SmartCullingEngine.cachedResult(for:e.url), let fp = cached.feature {
                            metric = cached.metrics
                            feature = fp
                        } else {
                            let analyzed = SmartCullingEngine.analyzeImage(cg,captureDate:date)
                            metric = analyzed.metrics
                            feature = analyzed.feature
                        }
                        guard !Task.isCancelled, e.valid else { return nil }
                        metric.captureTimestamp = date?.timeIntervalSince1970
                        metric.sourceIdentity = e.identity
                        guard let context = CGContext(data:nil,width:64,height:64,bitsPerComponent:8,bytesPerRow:256,
                                                      space:Engine.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
                        else { return nil }
                        context.draw(cg,in:CGRect(x:0,y:0,width:64,height:64))
                        guard let bytes = context.data else { return nil }
                        let pixels = Data(bytes:bytes,count:context.bytesPerRow*context.height)
                        return Rated(entry:e,metric:metric,feature:feature,fingerprint:Data(SHA256.hash(data:pixels)))
                    }
                }
            }
            for _ in 0..<min(parallelism,targets.count) { enqueue() }
            while let result = await group.next() {
                guard !Task.isCancelled else { group.cancelAll(); return }
                if let result { results.append(result) }
                completed += 1
                let now = ProcessInfo.processInfo.systemUptime
                if now - last >= 0.08 || completed == targets.count {
                    await progress(completed)
                    last = now
                }
                enqueue()
            }
        }
        guard !Task.isCancelled, !results.isEmpty else { throw CancellationError() }
        results.sort { $0.entry.number < $1.entry.number }
        let grouped = SmartCullingEngine.assignBurstGroups(entries:results.map {
            ($0.entry.id,$0.metric.captureTimestamp.map(Date.init(timeIntervalSince1970:)) ?? $0.entry.date,$0.feature,$0.metric)
        })
        try Task.checkCancellation()
        var scores = [Int: PhotoCullMetrics]()
        var eligible = [Rated]()
        for var r in results {
            r.metric = grouped[r.entry.id] ?? r.metric
            scores[r.entry.number] = r.metric
            let m = r.metric
            if !m.isBlurry && !m.eyesClosed && (m.burstGroupID == nil || m.isBurstBest) &&
                (!strict || m.isAutoPickCandidate) { eligible.append(r) }
        }
        var seen = Set<Data>()
        let ranked = eligible.sorted { x,y in
            if x.metric.overallScore == y.metric.overallScore { return x.entry.number < y.entry.number }
            return x.metric.overallScore > y.metric.overallScore
        }.filter { seen.insert($0.fingerprint).inserted }
        let chosen = ranked.prefix(min(limit ?? ranked.count,ranked.count)).map(\.entry)
        return CullSelection(scores: scores, chosen: chosen, counts: ["analyzed":results.count,"unreadable":targets.count-results.count,
                   "duplicateCount":eligible.count-ranked.count,
                   "blurry":results.filter { $0.metric.isBlurry }.count,
                   "closedEyes":results.filter { $0.metric.eyesClosed }.count,
                   "burstAlternates":scores.values.filter { $0.burstGroupID != nil && !$0.isBurstBest }.count])
    }

    private func cull(_ s: AppState, _ targets: [Entry], _ req: Request, _ grant: UUID) async throws {
        let strict = req.strict == true, limit = req.limit
        let report: @Sendable (Int) async -> Void = { @MainActor [weak self] completed in
            guard let self, self.token == grant, !Task.isCancelled else { return }
            self.progress = String(format: L10n.tr("选片 %d / %d"), completed, targets.count)
        }
        let worker = Task.detached(priority: .userInitiated) {
            try await Self.rank(targets, strict: strict, limit: limit, progress: report)
        }
        let selection = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try check(grant)
        guard await validate(s, targets), req.markPicked != true || agent?.allowEdits == true else { throw CancellationError() }
        let chosen = selection.chosen
        scores = selection.scores
        selected = chosen.map(\.number)
        details = selection.counts
        expectedSelection = Set(chosen.map(\.id))
        s.selectedPhotos = expectedSelection
        if req.markPicked == true && !chosen.isEmpty {
            guard agent?.allowEdits == true else { throw CancellationError() }
            issuingMarks = true
            guard s.submitMetadata(.pick(true),ids:chosen.map(\.id),title:"批量设置精选") else { throw CancellationError() }
            while s.metadataWriting { try await Task.sleep(nanoseconds:80_000_000); try check(grant) }
            issuingMarks = false
            let stamps = await Task.detached(priority: .userInitiated) {
                chosen.map { ($0.number, Self.stamp($0)) }
            }.value
            try check(grant)
            for (number, value) in stamps { sidecars[number] = value }
            let picked = chosen.filter { s.libraryItem(id: $0.id)?.picked == true }.count
            details["picked"] = picked
            guard picked == chosen.count else { throw CancellationError() }
        }
        self.progress = String(format:L10n.tr("已选 %d / %d 张"),chosen.count,targets.count)
    }

    nonisolated private static func adjust(_ patch: AgentJSON, relative: Bool, base: EditParams) throws -> EditParams {
        var values = patch
        if relative {
            for key in AgentTools.keys {
                if let number = patch[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                   let path = PhotoAIPlan.keys[key] {
                    let r = PhotoAIPlan.range(key,local:false)
                    guard number.doubleValue.isFinite, abs(number.doubleValue) <= r.upperBound-r.lowerBound else {
                        throw PhotoAIError(message:"Invalid delta")
                    }
                    values[key] = min(r.upperBound,max(r.lowerBound,base[keyPath:path]+number.doubleValue))
                }
            }
        }
        return try AgentTools.proposed(values,base:base)
    }

    private func edit(_ s: AppState, _ targets: [Entry], _ req: Request, _ patch: AgentJSON,
                      _ origin: PhosAgent.Origin, _ grant: UUID, restoring: Bool) async throws {
        guard s.saveCurrent() else { throw CancellationError() }
        var pending = [Change]()
        let previous = undo
        let restoreByID = Dictionary(uniqueKeysWithValues:previous.map { ($0.entry.id,$0) })
        for (idx,e) in targets.enumerated() {
            try check(grant)
            guard agent?.allowEdits == true, let expected = sidecars[e.number] else { throw CancellationError() }
            progress = String(format:L10n.tr("准备调整 %d / %d"),idx+1,targets.count)
            let existing = restoreByID[e.id]
            let change = try await Task.detached(priority:.userInitiated) { () throws -> Change in
                guard e.valid, Self.stamp(e) == expected else { throw CancellationError() }
                let before = try SidecarStore.editingRecord(for:e.url,cameraModel:e.camera).params
                if restoring {
                    guard let existing, existing.after == before else { throw CancellationError() }
                    return Change(entry:e,before:before,after:existing.before)
                }
                var base = before
                if req.autoTone == true {
                    guard let image = AppState.loadFastCIForAI(e.url) else { throw CancellationError() }
                    let solution = AutoTone.analyze(image,params:AutoTone.resetAutoManagedFields(in:before),
                        scene:SceneClassifier.classify(image),exif:PhotoEXIFHints.read(from:e.url),adaptiveMasks:false)
                    base = AutoTone.applyFresh(solution,to:before,strength:1)
                }
                let adjusted = try Self.adjust(patch,relative:req.relative == true,base:base)
                return Change(entry:e,before:before,after:adjusted)
            }.value
            if change.before != change.after { pending.append(change) }
        }
        try check(grant)
        guard await validate(s,targets), agent?.allowEdits == true else { throw CancellationError() }
        let cancellation = WorkspaceCancellation()
        exportCancellation = cancellation
        s.syncRunning = true; s.jobCancellation = cancellation; s.syncProgress = 0
        writing = true
        var saved = [Change](), xmpOK = Set<URL>(), xmpBad = Set<URL>()
        defer {
            s.syncRunning = false; s.jobCancellation = nil
            let message = String(format:L10n.tr(restoring ? "已恢复 %d 张照片" : "已调整 %d 张照片"),saved.count)
            var badges = [SyncTarget.Identity: Bool]()
            for change in saved { badges[change.entry.target.identity] = change.after != EditParams() }
            s.finishBatchAIWrite(changed:badges,failures:[],
                                 xmpFailedURLs:xmpBad,xmpSucceededURLs:xmpOK,summary:message)
            if token == grant {
                details = ["changed":saved.count,"unchanged":targets.count-pending.count,"xmpWarnings":xmpBad.count]
                if restoring {
                    let restored = Set(saved.map { $0.entry.id })
                    undo = previous.filter { !restored.contains($0.entry.id) }
                }
                else if !saved.isEmpty { undo = saved; undoOwner = origin }
                canUndo = !undo.isEmpty
                progress = message
            }
            writing = false
        }
        for (idx,change) in pending.enumerated() {
            try check(grant)
            let e = change.entry
            guard !cancellation.cancelled, agent?.allowEdits == true,
                  s.selectedPhotos == expectedSelection, let expected = sidecars[e.number],
                  s.requireWritablePhotos([e.url]), s.current?.id != e.id || s.params == change.before else { throw CancellationError() }
            let sync = s.autoSyncXMP
            let (warning, version) = try await Task.detached(priority:.userInitiated) {
                guard !cancellation.cancelled, e.valid, Self.stamp(e) == expected else { throw CancellationError() }
                let warning = try AppState.commitBatchSidecarParams(change.after,for:e.target,snapshotName:restoring ? "恢复 Agent 调整前" : "Agent 批量调整前",
                    autoSyncXMP:sync,expectedParams:change.before,sourceIdentity:e.identity)
                return (warning, Self.stamp(e))
            }.value
            if token == grant { sidecars[e.number] = version }
            saved.append(change)
            if warning != nil { xmpBad.insert(e.url) } else if sync { xmpOK.insert(e.url) }
            s.syncProgress = Double(idx+1)/Double(pending.count)
            progress = String(format:L10n.tr("正在写入 %d / %d"),idx+1,pending.count)
        }
    }

    private func export(_ s: AppState, _ targets: [Entry], _ req: Request, _ grant: UUID) async throws {
        try check(grant)
        guard await validate(s,targets), exportAllowed, s.requireWritableDestination(exportParent) else { throw CancellationError() }
        let fm = FileManager.default
        try fm.createDirectory(at:exportParent,withIntermediateDirectories:true)
        let dir = exportParent.appendingPathComponent("Phos-"+UUID().uuidString.prefix(10),isDirectory:true)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        var settings = ExportSettings()
        settings.format = req.format ?? "jpg"; settings.maxLongEdge = req.longEdge ?? 0
        settings.quality = req.quality ?? 0.95; settings.preserveMetadata = false; settings.stripGPS = true
        let list = targets.compactMap { s.libraryItem(id: $0.id) }
        guard list.count == targets.count else { throw CancellationError() }
        destination = dir
        let cancellation = WorkspaceCancellation()
        exportCancellation = cancellation
        await s.batchExport(items:list,to:dir,settings:settings,labelPrefix:L10n.tr("Agent 批量导出"),
                            rememberSettings:false,agentCancellation:cancellation)
        guard token == grant, let report = s.lastBatchExportReport, report.directory == dir else { throw CancellationError() }
        let files = report.succeededItems.map(\.destinationURL)
        let written = await Task.detached(priority: .userInitiated) {
            files.filter { $0.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL &&
                OrganizeDirectoryIdentity.fileID($0) != nil }.count
        }.value
        try check(grant)
        details = ["exported":written,"failed":report.failedItems.count,"cancelled":report.cancelledItems.count,
                   "format":settings.format,"longEdge":settings.maxLongEdge,"receipt":dir.lastPathComponent]
        progress = String(format:L10n.tr("已导出 %d / %d 张"),written,targets.count)
        if report.wasCancelled { cancelled = true }
        guard written == targets.count else { throw CancellationError() }
    }

    nonisolated static var tools: [AgentJSON] {
        let integer: AgentJSON = ["type":"integer","minimum":1]
        let flag: AgentJSON = ["type":"boolean"]
        let subset: AgentJSON = ["type":"array","items":integer,"minItems":1,"uniqueItems":true,
                                 "description":"Nonempty unique selected indices. Omit only to process the entire selection."]
        func tool(_ name: String,_ desc: String,_ args: AgentJSON = [:],_ required: [String] = []) -> AgentJSON {
            let read = name == "phos_batch_state"
            var props = args
            if !read { props["batchRevision"] = ["type":"string"] }
            let schema: AgentJSON = ["type":"object","properties":props,"required":read ? [] : ["batchRevision"]+required,"additionalProperties":false]
            return ["name":name,"description":desc,"inputSchema":schema]
        }
        var adjustments: AgentJSON = ["autoTone":flag,"relative":flag,"indices":subset]
        if let edit = AgentTools.single.first(where:{ $0["name"] as? String == "phos_adjust" }),
           let schema = edit["inputSchema"] as? AgentJSON, let props = schema["properties"] as? AgentJSON {
            for (k,v) in props where k != "revision" { adjustments[k] = v }
        }
        return [
            tool("phos_batch_state","Read locally authorized batch scope, selected ordinal indices, permissions and progress. If running poll until complete. Always use the latest batchRevision."),
            tool("phos_cull","Locally rank authorized originals, skip blurred photos, closed eyes and duplicates. Select up to limit, or all eligible. strict requires best-shot criteria. markPicked persists new pick flags ONLY if requested. Does not delete, reject or change ratings.",["limit":integer,"strict":flag,"markPicked":flag]),
            tool("phos_batch_preview","Render one authorized index as a small JPEG if permitted.",["index":integer],["index"]),
            tool("phos_batch_adjust","Adjust selected photos, optionally a subset of indices. autoTone analyzes each photo. Sliders absolute unless relative=true. Preserve unrelated parameters. Wait for completion.",adjustments),
            tool("phos_batch_undo","Restore only the most recent batch adjustment from this entry. Leaves flags and exported files intact."),
            tool("phos_batch_export","Export the selected photos or a subset to a fresh folder in the destination chosen in Phos. jpg default, quality 0.1 to 1. longEdge=0 full size. Never overwrite.",["indices":subset,"format":["type":"string","enum":["jpg","png","tiff"]] as AgentJSON,"longEdge":["type":"integer"],"quality":["type":"number"]])
        ]
    }
}
