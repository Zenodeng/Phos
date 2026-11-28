import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

@main
struct PerformanceTest {
    static func brandCompatibilityTests() throws {
        precondition(ExportSettings().watermarkText == "Phos")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phos-compatibility-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let photo = root.appendingPathComponent("photo.HIF")
        let legacyURL = photo.deletingPathExtension().appendingPathExtension("rawforge.json")
        let legacy = Data(#"{"version":1,"app":"RawForge","params":{"exposure":0.4},"rating":4,"picked":true}"#.utf8)
        try legacy.write(to: legacyURL)
        let decoded = try SidecarStore.read(for: photo)!
        precondition(decoded.app == "RawForge" && decoded.params.exposure == 0.4
                     && decoded.rating == 4 && decoded.picked)
        let renamed = Sidecar(params: decoded.params, rating: decoded.rating, picked: decoded.picked)
        try SidecarStore.write(renamed, for: photo)
        precondition(SidecarStore.url(for: photo).lastPathComponent == "photo.HIF.rawforge.json")
        let saved = try SidecarStore.read(for: photo)!
        precondition(saved.app == "Phos" && saved.params == decoded.params
                     && saved.rating == 4 && saved.picked)
        let untouched = try Data(contentsOf: legacyURL)
        precondition(untouched == legacy)
        let encoded = try JSONEncoder().encode(saved)
        let roundTrip = try JSONDecoder().decode(Sidecar.self, from: encoded)
        precondition(roundTrip.app == "Phos")
        print("PASS: Phos branding, RawForge sidecars, unchanged legacy files and edit metadata.")
    }

    @MainActor
    static func waitUntil(_ label: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(60)
        while !condition() {
            precondition(Date() < deadline, "Timeout: \(label)")
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    static func cacheTests() {
        let cache = BoundedCache<Int, Int>(capacity: 3)
        cache[1] = 1; cache[2] = 2; cache[3] = 3
        _ = cache[1]
        cache[4] = 4
        precondition(cache[2] == nil && cache[1] == 1 && cache.count == 3)
        cache.removeAll { $0 == 1 }
        precondition(cache[1] == nil && cache.count == 2)
        DispatchQueue.concurrentPerform(iterations: 10_000) { i in
            cache[i % 100] = i
            _ = cache[(i + 1) % 100]
            if i % 37 == 0 { cache.removeAll { $0 % 2 == 0 } }
        }
        precondition(cache.count <= 3)
        cache.removeAll()
        precondition(cache.count == 0)
        print("PASS: LRU eviction, invalidation and 10,000 concurrent cache operations.")
    }

    @MainActor
    static func queueTests() async {
        let gate = DispatchSemaphore(value: 0)
        let started = BoundedCache<Int, Bool>(capacity: 10)
        var completed: [Int] = []
        let queue = LatestWorkQueue<Int, Int>(operation: { input in
            started[input] = true
            if input == 0 || input == 2000 { gate.wait() }
            return input
        }, completion: { _, output in completed.append(output) })
        queue.submit(0)
        await waitUntil("worker start") { started[0] == true }
        for i in 1...1000 { queue.submit(i) }
        gate.signal()
        await waitUntil("coalescing") { !queue.isRunning }
        precondition(completed == [0, 1000], "Must render only the running and latest requests")

        queue.submit(2000)
        await waitUntil("old photo start") { started[2000] == true }
        queue.submit(2001)
        queue.invalidate()
        queue.submit(2002)
        gate.signal()
        await waitUntil("invalidation") { !queue.isRunning }
        precondition(completed == [0, 1000, 2002], "Old photo or pending work leaked")
        print("PASS: 1,001 queued updates become 2 operations; invalidated photos never publish.")
    }

    static func pixels(_ image: CIImage) -> Data {
        let bounds = image.extent.integral
        let width = Int(bounds.width), height = Int(bounds.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        Engine.ctx.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: bounds,
                          format: .RGBA8, colorSpace: Engine.srgb)
        return Data(bytes)
    }

    @MainActor
    static func appTests() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rawforge-tests-\(UUID())")
        let photos = root.appendingPathComponent("photos")
        let empty = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        var settings = ExportSettings()
        settings.format = "png"
        settings.maxLongEdge = 0
        for i in 0..<3 {
            let image = CIImage(color: CIColor(red: CGFloat(i + 1) * 0.2, green: 0.25, blue: 0.6))
                .cropped(to: CGRect(x: 0, y: 0, width: 2400, height: 1600))
            let url = photos.appendingPathComponent("\(i).png")
            try Engine.write(image, to: url, settings: settings)
            var params = EditParams()
            params.exposure = Double(i) * 0.1
            SidecarStore.save(Sidecar(params: params, rating: i, picked: i == 2), for: url)
        }

        let oriented = root.appendingPathComponent("oriented.jpg")
        let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400))
        let cg = Engine.ctx.createCGImage(image, from: image.extent)!
        let destination = CGImageDestinationCreateWithURL(oriented as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, cg, [kCGImagePropertyOrientation: 6] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        let thumb = AppState.thumb(for: oriented)!
        precondition(thumb.height > thumb.width && max(thumb.width, thumb.height) <= 260)
        print("PASS: thumbnail sizing and EXIF orientation.")

        let state = AppState()
        state.openFolder(photos)
        await waitUntil("initial preview") { state.current != nil && state.preview != nil && !state.previewing }
        precondition(state.items.count == 3 && state.items[2].rating == 2 && state.items[2].picked)
        await waitUntil("thumbnails") { state.items.allSatisfy { $0.thumb != nil } }
        for i in 0..<30 { state.select(i % 3) }
        await waitUntil("rapid selection") { state.preview != nil && !state.previewing }
        precondition(state.currentIndex == 2 && state.params.exposure == 0.2)
        precondition(state.preview!.width == 2200 && state.sourceSize.width == 2400)

        for i in 0..<100 { state.set(\.exposure, Double(i) / 100) }
        state.endEdit()
        await waitUntil("final parameter preview") { !state.previewing }
        let scale = 2200 / state.source!.extent.width
        let base = state.source!.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let expected = Engine.render(base, state.params)
        let expectedCG = Engine.ctx.createCGImage(expected, from: expected.extent, format: .RGBA8, colorSpace: Engine.srgb)!
        precondition(pixels(CIImage(cgImage: state.preview!)) == pixels(CIImage(cgImage: expectedCG)))
        precondition(SidecarStore.load(for: state.current!.url)!.params == state.params)
        state.undo()
        precondition(state.params.exposure == 0.2)
        state.redo()
        precondition(state.params.exposure == 0.99)
        await waitUntil("redo render") { !state.previewing }
        print("PASS: rapid selection, latest preview pixels, sidecar persistence and undo/redo.")

        state.addMask(.radial)
        let steps = state.history.stack.count
        var legacyMask = state.params.masks[0]
        legacyMask.adjust.exposure = 0.4
        let legacyJSON = try JSONEncoder().encode(legacyMask)
        let decodedLegacy = try JSONDecoder().decode(Mask.self, from: legacyJSON)
        precondition(decodedLegacy.gradientVersion == nil && decodedLegacy.radiusX == nil && decodedLegacy.adjust.exposure == 0.4)
        var ellipse = Mask(); ellipse.kind = .radial; ellipse.gradientVersion = 1
        ellipse.radiusX = 0.42; ellipse.radiusY = 0.18; ellipse.radialAngle = 30
        ellipse.adjust.highlights = -20; ellipse.adjust.shadows = 25
        let ellipseJSON = try JSONEncoder().encode(ellipse)
        let ellipseRoundTrip = try JSONDecoder().decode(Mask.self, from: ellipseJSON)
        precondition(ellipseRoundTrip.gradientVersion == 1 && ellipseRoundTrip.radiusX == 0.42
                     && ellipseRoundTrip.radiusY == 0.18 && ellipseRoundTrip.radialAngle == 30
                     && ellipseRoundTrip.adjust.highlights == -20)
        print("PASS: legacy mask decoding and ellipse mask round trip.")
        var mask = state.params.masks[0]
        for i in 0..<100 {
            mask.adjust.exposure = Double(i) / 100
            state.updateMaskLive(mask)
        }
        precondition(state.history.stack.count == steps)
        state.endEdit()
        precondition(state.history.stack.count == steps + 1)
        precondition(SidecarStore.load(for: state.current!.url)!.params == state.params)
        state.undo()
        precondition(state.params.masks[0].adjust.exposure == 0)
        state.redo()
        precondition(state.params.masks[0].adjust.exposure == 0.99)
        state.removeMask(mask.id)
        await waitUntil("mask drag") { !state.previewing }
        print("PASS: mask drags save once and remain a single undo/redo step.")

        state.fullResPreview = true
        await waitUntil("full resolution") { !state.previewing }
        precondition(state.preview!.width == 2400)
        state.fullResPreview = false
        state.oneToOne = true
        await waitUntil("one-to-one") { !state.previewing }
        precondition(state.preview!.width == 2400)
        state.oneToOne = false
        await waitUntil("proxy") { !state.previewing }
        precondition(state.preview!.width == 2200)
        state.showBefore = true
        await waitUntil("before") { state.beforeImage != nil }
        state.select(0)
        precondition(state.beforeImage == nil)
        await waitUntil("before after selection") { state.beforeImage != nil && !state.previewing }
        print("PASS: full-resolution, 1:1 and before-image refresh after switching photos.")

        let output = root.appendingPathComponent("export.png")
        state.exportSettings = settings
        let exportSource = state.source!, exportParams = state.params
        state.exportCurrent(to: output)
        precondition(state.exportRunning)
        state.select(1)
        await waitUntil("export") { !state.exportRunning }
        let exported = Engine.decode(output)!
        precondition(exported.extent.width == 2400)
        let expectedURL = root.appendingPathComponent("expected.png")
        try Engine.write(Engine.render(exportSource, exportParams), to: expectedURL, settings: settings)
        precondition(pixels(exported) == pixels(Engine.decode(expectedURL)!))
        print("PASS: asynchronous export retains the source and settings captured at submission.")

        await waitUntil("workflow preview") { state.source != nil && !state.previewing }
        state.filterRating = 2
        state.filterPicked = true
        precondition(state.visiblePhotoIndices == [2] && state.nextVisiblePhotoIndex == 2)
        state.select(state.nextVisiblePhotoIndex!)
        await waitUntil("filtered navigation") { state.source != nil && !state.previewing }
        precondition(state.currentIndex == 2 && state.visiblePhotoPosition == 1 && state.nextVisiblePhotoIndex == nil)
        state.filterRating = 0
        state.filterPicked = false
        print("PASS: filtered navigation selects only visible photos.")

        let savedParams = state.params
        state.createSnapshot(name: "Studio regression")
        let snapshot = state.snapshots.last!
        state.set(\.exposure, -0.7); state.endEdit()
        state.restoreSnapshot(snapshot.id)
        precondition(state.params == savedParams)
        state.undo()
        precondition(state.params.exposure == -0.7)
        state.redo()
        precondition(state.params == savedParams)
        state.renameSnapshot(snapshot.id, name: "Studio renamed")
        precondition(SidecarStore.load(for: state.current!.url)!.snapshots.last!.name == "Studio renamed")
        var syncParams = savedParams
        syncParams.exposure = 0.6
        let targetURL = state.items[1].url
        let targetBefore = SidecarStore.load(for: targetURL)!
        await state.synchronize(syncParams, to: [targetURL], groups: [.tone])
        let targetAfter = SidecarStore.load(for: targetURL)!
        precondition(targetAfter.params.exposure == 0.6 && targetAfter.rating == targetBefore.rating)
        precondition(targetAfter.params.cropW == targetBefore.params.cropW && targetAfter.params.masks == targetBefore.params.masks)
        precondition(targetAfter.snapshots.last?.params == targetBefore.params)
        print("PASS: snapshots restore, undo/redo and rename; sync preserves untouched groups and creates a recovery snapshot.")

        let batchDir = root.appendingPathComponent("batch")
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        state.set(\.exposure, 0.45)
        await state.batchExport(to: batchDir, onlyPicked: true)
        precondition(!state.batchRunning && state.batchProgress == 1)
        let batchFiles = try FileManager.default.contentsOfDirectory(atPath: batchDir.path)
        precondition(batchFiles == ["2.png"])
        precondition(SidecarStore.load(for: state.current!.url)!.params.exposure == 0.45)
        let batchImage = Engine.decode(batchDir.appendingPathComponent("2.png"))!
        let batchExpected = root.appendingPathComponent("batch-expected.png")
        try Engine.write(Engine.render(state.source!, state.params), to: batchExpected, settings: settings)
        precondition(pixels(batchImage) == pixels(Engine.decode(batchExpected)!))
        print("PASS: batch export saves pending current edits and exports only marked photos with matching pixels.")

        state.openFolder(photos)
        state.openFolder(empty)
        await waitUntil("empty folder") { state.status == "文件夹里没有支持的图像" }
        state.setRating(4)
        state.togglePick()
        try? await Task.sleep(nanoseconds: 100_000_000)
        precondition(state.items.isEmpty && state.current == nil && state.source == nil
                     && state.preview == nil && state.beforeImage == nil)
        print("PASS: changing folders rejects previous jobs and empty-folder actions are safe.")
        print("Fixtures: \(root.path)")
    }

    @MainActor
    static func renderOptimizationTests() async throws {
        // 1. 验证 GPU 纹理烘焙的上下方向、非零原点、小数缩放及与未烘焙通道的像素一致性
        let extent = CGRect(x: 13, y: 17, width: 201, height: 151)
        let bottomBlue = CIImage(color: CIColor(red: 0.05, green: 0.15, blue: 0.92))
            .cropped(to: CGRect(x: 13, y: 17, width: 201, height: 75))
        let topRed = CIImage(color: CIColor(red: 0.92, green: 0.12, blue: 0.08))
            .cropped(to: CGRect(x: 13, y: 17 + 75, width: 201, height: 76))
        let composite = topRed.composited(over: bottomBlue).cropped(to: extent)
        if MetalEngine.shared.isAvailable {
            let baked = MetalEngine.shared.bakeToTextureCIImage(composite, extent: extent, waitUntilCompleted: true)!
            precondition(baked.extent == composite.extent, "Baked extent must match source extent")
            let bakedBytes = pixels(baked)
            let refBytes = pixels(composite)
            precondition(bakedBytes == refBytes, "Baked GPU texture must match unbaked pixels without flip or crop drift")
            // 校验顶部行依然是红色、底部行依然是蓝色（Core Image y 向上，RGBA8 顶行在最前）
            precondition(bakedBytes[0] > 200 && bakedBytes[2] < 60, "Top row must stay red (not flipped)")
            let lastRowStart = (Int(extent.height) - 1) * Int(extent.width) * 4
            precondition(bakedBytes[lastRowStart + 2] > 200 && bakedBytes[lastRowStart] < 60, "Bottom row must stay blue (not flipped)")

            let scale = 2200.0 / 2400.0
            let fullRect = CGRect(x: 0, y: 0, width: 2400, height: 1600)
            let srcCG = Engine.ctx.createCGImage(
                CIImage(color: CIColor(red: 0.6, green: 0.25, blue: 0.6)).cropped(to: fullRect),
                from: fullRect, format: .RGBA8, colorSpace: Engine.srgb
            )!
            let scaled = CIImage(cgImage: srcCG).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let scaledBaked = MetalEngine.shared.bakeToTextureCIImage(scaled, extent: scaled.extent, waitUntilCompleted: true)!
            var testParams = EditParams(); testParams.exposure = 0.35
            let outScaledBaked = Engine.render(scaledBaked, testParams)
            let outScaledRef = Engine.render(scaled, testParams)
            let cgScaledBaked = Engine.ctx.createCGImage(outScaledBaked, from: scaled.extent, format: .RGBA8, colorSpace: Engine.srgb)!
            let cgScaledRef = Engine.ctx.createCGImage(outScaledRef, from: scaled.extent, format: .RGBA8, colorSpace: Engine.srgb)!
            precondition(pixels(CIImage(cgImage: cgScaledBaked)) == pixels(CIImage(cgImage: cgScaledRef)),
                         "Fractional scaled GPU bake must match unbaked pixels via createCGImage")
            print("PASS: GPU texture bake orientation, non-zero origin, fractional scale and exact pixel fidelity.")
            fflush(stdout)
        }

        // 2. 验证 CLUT 100% 立方体 + GPU 线性混合与 CPU 烘入 strength=0.35 的视觉等价性
        let prevCLUTDir = UserDefaults.standard.object(forKey: "clutDirectory")
        let tmpLUT = FileManager.default.temporaryDirectory.appendingPathComponent("phos-clut-opt-\(UUID())")
        try FileManager.default.createDirectory(at: tmpLUT, withIntermediateDirectories: true)
        defer {
            if let prevCLUTDir { UserDefaults.standard.set(prevCLUTDir, forKey: "clutDirectory") }
            else { UserDefaults.standard.removeObject(forKey: "clutDirectory") }
            CLUTLibrary.shared.invalidate()
            try? FileManager.default.removeItem(at: tmpLUT)
        }
        var cubeText = "TITLE \"warm\"\nLUT_3D_SIZE 17\n\n"
        for b in 0..<17 {
            for g in 0..<17 {
                for r in 0..<17 {
                    let fr = Double(r) / 16.0, fg = Double(g) / 16.0, fb = Double(b) / 16.0
                    let or = min(fr * 1.12 + 0.03, 1.0)
                    let og = fg * 0.96 + 0.01
                    let ob = max(fb * 0.85 - 0.02, 0.0)
                    cubeText += String(format: "%.6f %.6f %.6f\n", or, og, ob)
                }
            }
        }
        try cubeText.data(using: .utf8)!.write(to: tmpLUT.appendingPathComponent("warm.cube"))
        UserDefaults.standard.set(tmpLUT.path, forKey: "clutDirectory")
        CLUTLibrary.shared.invalidate()
        let patchExtent = CGRect(x: 0, y: 0, width: 64, height: 64)
        let patch = CIImage(color: CIColor(red: 0.35, green: 0.42, blue: 0.50)).cropped(to: patchExtent)
        let cpuFilter = CLUTLibrary.shared.cubeFilter(name: "warm.cube", strength: 0.35)!
        cpuFilter.setValue(patch.applyingFilter("CILinearToSRGBToneCurve"), forKey: kCIInputImageKey)
        let cpuOut = cpuFilter.outputImage!.applyingFilter("CISRGBToneCurveToLinear").cropped(to: patchExtent)
        let gpuOut = CLUTLibrary.shared.apply(to: patch, name: "warm.cube", strength: 0.35,
                                            highlightProtect: false, useMetal: MetalEngine.shared.isAvailable).cropped(to: patchExtent)
        let cpuPx = [UInt8](pixels(cpuOut))
        let gpuPx = [UInt8](pixels(gpuOut))
        let maxDiff = zip(cpuPx, gpuPx).map { abs(Int($0) - Int($1)) }.max() ?? 0
        precondition(maxDiff <= 2, "GPU CLUT blend drifted by \(maxDiff) levels")
        print("PASS: GPU CLUT strength blend matches CPU 3D LUT bake (maxDiff=\(maxDiff)/255).")
        fflush(stdout)

        // 3. 验证连续交互拖动实时上屏中间帧（不丢光），停手后自动回补精确帧与全像素帧
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-interactive-\(UUID())")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        var pngSettings = ExportSettings(); pngSettings.format = "png"; pngSettings.maxLongEdge = 0
        let sampleImg = CIImage(color: CIColor(red: 0.35, green: 0.45, blue: 0.55))
            .cropped(to: CGRect(x: 0, y: 0, width: 2400, height: 1600))
        try Engine.write(sampleImg, to: tmpDir.appendingPathComponent("sample.png"), settings: pngSettings)

        let state = AppState()
        state.openFolder(tmpDir)
        await waitUntil("interactive test initial preview") { state.preview != nil && !state.previewing }
        precondition(state.preview!.width == 2200)

        var observedRevs: Set<UInt64> = []
        var sawInteractiveDraft = false
        state.beginInteractiveEdit()
        for i in 1...12 {
            state.set(\.exposure, Double(i) * 0.05)
            try? await Task.sleep(nanoseconds: 25_000_000)
            if let f = state.previewFrame {
                observedRevs.insert(f.key.revision)
                if f.isInteractiveDraft { sawInteractiveDraft = true }
            }
        }
        precondition(sawInteractiveDraft && observedRevs.count >= 2,
                     "Continuous drag must publish interactive intermediate frames (revs=\(observedRevs.count))")
        state.endInteractiveEdit()
        await waitUntil("settle after drag") { !state.previewing && state.previewFrame?.isInteractiveDraft == false }
        precondition(state.preview!.width == 2200 && abs(state.params.exposure - 0.60) < 1e-6)
        let settleScale = 2200 / state.source!.extent.width
        let settleBase = state.source!.transformed(by: CGAffineTransform(scaleX: settleScale, y: settleScale))
        let settleExpected = Engine.ctx.createCGImage(Engine.render(settleBase, state.params),
                                                      from: settleBase.extent, format: .RGBA8, colorSpace: Engine.srgb)!
        precondition(pixels(CIImage(cgImage: state.preview!)) == pixels(CIImage(cgImage: settleExpected)))

        state.fullResPreview = true
        await waitUntil("fullRes toggle") { !state.previewing && state.preview!.width == 2400 }
        state.beginInteractiveEdit()
        for i in 1...8 {
            state.set(\.contrast, Double(i) * 5)
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        state.endInteractiveEdit()
        await waitUntil("fullRes settle after drag") { !state.previewing && state.previewFrame?.isInteractiveDraft == false }
        precondition(state.preview!.width == 2400 && state.previewFrame?.fullResolution == true)
        print("PASS: interactive drag publishes intermediate frames (\(observedRevs.count) revs) and settles to proxy/full-res.")
        fflush(stdout)

        // 4. 4000x3000 端到端基准测速
        let benchSrc = CIImage(color: CIColor(red: 0.42, green: 0.36, blue: 0.31))
            .cropped(to: CGRect(x: 0, y: 0, width: 4000, height: 3000))
        var heavy = EditParams()
        heavy.exposure = 0.35; heavy.contrast = 18; heavy.highlights = -25; heavy.shadows = 30
        heavy.curve = ToneCurve(points: [[0, 0], [0.25, 0.21], [0.75, 0.79], [1, 1]])
        heavy.filmPrintPreset = .cinePrint; heavy.filmPrintStrength = 0.85; heavy.grain = 15

        func bench(longEdge: CGFloat, fullRes: Bool, interactive: Bool) -> Double {
            _ = Engine.materializedSource(benchSrc, longEdge: longEdge, fullResolution: fullRes)
            for _ in 0..<2 {
                let (b, _) = Engine.materializedSource(benchSrc, longEdge: longEdge, fullResolution: fullRes)
                let out = Engine.render(b, heavy)
                _ = MetalEngine.shared.bakeToTextureCIImage(out, extent: out.extent, waitUntilCompleted: true)
            }
            let t0 = ProcessInfo.processInfo.systemUptime
            let rounds = 8
            for i in 0..<rounds {
                var p = heavy; p.exposure = 0.2 + Double(i) * 0.03
                let (b, _) = Engine.materializedSource(benchSrc, longEdge: longEdge, fullResolution: fullRes)
                let out = Engine.render(b, p)
                let baked = MetalEngine.shared.bakeToTextureCIImage(out, extent: out.extent, waitUntilCompleted: true,
                                                                      preferHalfFloat: interactive) ?? out
                if interactive {
                    _ = Engine.fastInteractiveHistogram(baked)
                } else {
                    if let cg = Engine.ctx.createCGImage(baked, from: out.extent, format: .RGBA8, colorSpace: Engine.srgb) {
                        _ = Engine.histogram(CIImage(cgImage: cg))
                    }
                }
            }
            return (ProcessInfo.processInfo.systemUptime - t0) * 1000.0 / Double(rounds)
        }
        let interactiveMs = bench(longEdge: 1280, fullRes: false, interactive: true)
        let proxyMs = bench(longEdge: 2200, fullRes: false, interactive: false)
        let fullMs = bench(longEdge: 2200, fullRes: true, interactive: false)
        print(String(format: "BENCH: 1280px interactive = %.2f ms, 2200px proxy = %.2f ms, 4000x3000 full = %.2f ms",
                     interactiveMs, proxyMs, fullMs))
        fflush(stdout)
    }

    @MainActor
    static func main() async throws {
        try brandCompatibilityTests(); fflush(stdout)
        cacheTests(); fflush(stdout)
        await queueTests(); fflush(stdout)
        try await appTests(); fflush(stdout)
        try await renderOptimizationTests(); fflush(stdout)
        print("All performance regression tests passed."); fflush(stdout)
    }
}
