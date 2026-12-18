import Foundation
import CoreImage
import CoreGraphics
import Vision
import CoreML

/// 通用线程安全 Core ML 图像到图像分块引擎（支持 512×512 重叠 Hann 窗无缝推理）。
final class CoreMLImageModelManager: @unchecked Sendable {
    let modelFileName: String
    private static let tileInferenceLock = NSLock()
    private let lock = NSLock()
    private var cachedModel: MLModel?
    private var loadAttempted = false
    private var resetEpoch: UInt64 = 0

    init(modelFileName: String) {
        self.modelFileName = modelFileName
    }

    var modelURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/Models")
            .appendingPathComponent(modelFileName)
    }

    var isModelInstalled: Bool {
        FileManager.default.fileExists(atPath: modelURL.path)
    }

    var modelSizeDescription: String? {
        guard isModelInstalled,
              let en = FileManager.default.enumerator(at: modelURL, includingPropertiesForKeys: [.fileSizeKey]) else {
            return nil
        }
        var total: Int64 = 0
        for case let file as URL in en {
            if let sz = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(sz)
            }
        }
        let mb = Double(total) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", max(0.1, mb))
    }

    func installModel(from sourceURL: URL) throws {
        let dir = modelURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ext = sourceURL.pathExtension.lowercased()
        let staging = dir.appendingPathComponent(".\(UUID().uuidString).mlmodelc")
        if FileManager.default.fileExists(atPath: staging.path) {
            try? FileManager.default.removeItem(at: staging)
        }
        defer { try? FileManager.default.removeItem(at: staging) }
        if ext == "mlmodelc" {
            try FileManager.default.copyItem(at: sourceURL, to: staging)
        } else {
            let compiled = try MLModel.compileModel(at: sourceURL)
            try FileManager.default.moveItem(at: compiled, to: staging)
        }
        if FileManager.default.fileExists(atPath: modelURL.path) {
            _ = try FileManager.default.replaceItemAt(modelURL, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: modelURL)
        }
        resetCache()
    }

    func removeModel() throws {
        if FileManager.default.fileExists(atPath: modelURL.path) {
            try FileManager.default.removeItem(at: modelURL)
        }
        resetCache()
    }

    func resetCache() {
        lock.lock()
        resetEpoch &+= 1
        cachedModel = nil
        loadAttempted = false
        lock.unlock()
        if self === CoreMLDenoiseEngine.shared {
            NeuralDenoiseEngine.clearCache()
        }
    }

    func loadModel() -> MLModel? {
        let installed = isModelInstalled
        lock.lock()
        if let cachedModel {
            lock.unlock()
            return cachedModel
        }
        if loadAttempted && !installed {
            lock.unlock()
            return nil
        }
        guard installed else {
            loadAttempted = true
            lock.unlock()
            return nil
        }
        let capturedEpoch = resetEpoch
        let targetURL = modelURL
        lock.unlock()

        let cfg = MLModelConfiguration()
        // 使用 CPU+GPU，避开部分机型/大图下 ANE 编译与切图调度卡死
        cfg.computeUnits = .cpuAndGPU
        let compiled = try? MLModel(contentsOf: targetURL, configuration: cfg)

        lock.lock()
        defer { lock.unlock() }
        if resetEpoch != capturedEpoch {
            return nil
        }
        loadAttempted = true
        if let compiled {
            cachedModel = compiled
            return compiled
        }
        return nil
    }

    /// 读取模型声明的输入图块边长（同时兼容 ImageType 与 MLMultiArray 模型，如 SCUNet 512 / RealESRGAN x2 256）。
    private func preferredTileSize(for model: MLModel) -> (w: Int, h: Int) {
        if let imgDesc = model.modelDescription.inputDescriptionsByName.values.first(where: { $0.imageConstraint != nil }),
           let c = imgDesc.imageConstraint, c.pixelsWide >= 64, c.pixelsHigh >= 64 {
            return (min(1024, c.pixelsWide), min(1024, c.pixelsHigh))
        }
        if let arrDesc = model.modelDescription.inputDescriptionsByName.values.first(where: { $0.multiArrayConstraint != nil }),
           let shape = arrDesc.multiArrayConstraint?.shape.map(\.intValue), shape.count == 4 {
            let h = shape[1] == 3 ? shape[2] : shape[1]
            let w = shape[1] == 3 ? shape[3] : shape[2]
            if w >= 64, h >= 64 { return (min(1024, w), min(1024, h)) }
        }
        return (512, 512)
    }

    /// 在图块上运行 Core ML 图像模型，大图使用重叠 Hann 窗融合消除拼缝。
    /// 同时兼容 Image 输入（VNCoreMLRequest）与 MLMultiArray NCHW/NHWC 输入（如 SCUNet / Real-ESRGAN x2plus）。
    func inferTiled(_ source: CIImage, scaleFactor: CGFloat = 1.0,
                    yieldBetweenTiles: Bool = true,
                    shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        guard let model = loadModel() else { return nil }
        let vnModel = model.modelDescription.inputDescriptionsByName.values.contains(where: { $0.imageConstraint != nil })
            ? (try? VNCoreMLModel(for: model))
            : nil
        let ext = source.extent
        let w = Int(ext.width.rounded())
        let h = Int(ext.height.rounded())
        guard w >= 8, h >= 8 else { return nil }

        let tileDims = preferredTileSize(for: model)
        let tileW = tileDims.w
        let tileH = tileDims.h
        let overlapX = max(24, tileW / 8)
        let overlapY = max(24, tileH / 8)
        let clampedSource = source.clampedToExtent()

        if w <= tileW && h <= tileH {
            if shouldCancel?() == true { return nil }
            let padRect = CGRect(x: ext.minX, y: ext.minY, width: CGFloat(tileW), height: CGFloat(tileH))
            Self.tileInferenceLock.lock()
            let singleOut = runSingleTile(clampedSource.cropped(to: padRect), extent: padRect,
                                          model: model, vnModel: vnModel, context: Engine.ctx)
            Self.tileInferenceLock.unlock()
            if shouldCancel?() == true { return nil }
            guard let outTile = singleOut else {
                return nil
            }
            let cropW = CGFloat(w) * scaleFactor
            let cropH = CGFloat(h) * scaleFactor
            let sx = (CGFloat(tileW) * scaleFactor) / max(1, outTile.extent.width)
            let sy = (CGFloat(tileH) * scaleFactor) / max(1, outTile.extent.height)
            let scaled = outTile.transformed(by: CGAffineTransform(translationX: -outTile.extent.minX, y: -outTile.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            let cropped = scaled.cropped(to: CGRect(x: 0, y: 0, width: cropW, height: cropH))
            return cropped.transformed(by: CGAffineTransform(translationX: ext.minX * scaleFactor,
                                                             y: ext.minY * scaleFactor))
        }

        // 多块推理前将上游图一次性光栅化，避免每个 tile 重复重跑 RAW 解码与镜头/Metal 滤镜链
        let flatCtx = MetalEngine.shared.makeExportCIContext()
        defer { flatCtx.clearCaches() }
        let tiledSource: CIImage
        let renderRect = CGRect(x: ext.minX, y: ext.minY, width: CGFloat(w), height: CGFloat(h))
        if let flatCG = flatCtx.createCGImage(source, from: renderRect, format: .RGBAh, colorSpace: Engine.workingColorSpace) {
            var flatCI = CIImage(cgImage: flatCG)
            if ext.minX != 0 || ext.minY != 0 {
                flatCI = flatCI.transformed(by: CGAffineTransform(translationX: ext.minX, y: ext.minY))
            }
            tiledSource = flatCI.clampedToExtent()
        } else {
            tiledSource = clampedSource
        }
        if shouldCancel?() == true { return nil }

        let stepX = max(32, tileW - overlapX)
        let stepY = max(32, tileH - overlapY)
        let outW = Int((Double(w) * Double(scaleFactor)).rounded())
        let outH = Int((Double(h) * Double(scaleFactor)).rounded())
        var accum = [Float](repeating: 0, count: outW * outH * 4)
        var weights = [Float](repeating: 0, count: outW * outH)

        var ys = [0]
        while ys.last! + tileH < h { ys.append(min(max(0, h - tileH), ys.last! + stepY)) }
        var xs = [0]
        while xs.last! + tileW < w { xs.append(min(max(0, w - tileW), xs.last! + stepX)) }

        // 预计算一维 Hann 窗查找表，避免在像素内循环中重复调用 cos()
        var wxCache: [Int: [Float]] = [:]
        var wyCache: [Int: [Float]] = [:]
        func hannTable(length: Int) -> [Float] {
            var tab = [Float](repeating: 0, count: length)
            let denom = Double(length + 1)
            for i in 0..<length {
                tab[i] = Float(0.5 - 0.5 * cos(2.0 * Double.pi * Double(i + 1) / denom))
            }
            return tab
        }

        let isMultiTile = (xs.count * ys.count) > 1
        for ty in ys {
            for tx in xs {
                if shouldCancel?() == true { return nil }
                let tw = min(tileW, w - tx)
                let th = min(tileH, h - ty)
                let padRect = CGRect(x: ext.minX + CGFloat(tx), y: ext.minY + CGFloat(ty),
                                     width: CGFloat(tileW), height: CGFloat(tileH))
                Self.tileInferenceLock.lock()
                let tileRes = runSingleTile(tiledSource.cropped(to: padRect), extent: padRect,
                                            model: model, vnModel: vnModel, context: flatCtx)
                Self.tileInferenceLock.unlock()
                if shouldCancel?() == true { return nil }
                guard let tileOut = tileRes else {
                    return nil
                }
                if isMultiTile && yieldBetweenTiles {
                    usleep(15_000)
                    if shouldCancel?() == true { return nil }
                }
                let ow = max(1, Int((CGFloat(tw) * scaleFactor).rounded()))
                let oh = max(1, Int((CGFloat(th) * scaleFactor).rounded()))
                let fullOutW = CGFloat(tileW) * scaleFactor
                let fullOutH = CGFloat(tileH) * scaleFactor
                let resized = tileOut.transformed(by: CGAffineTransform(
                    translationX: -tileOut.extent.minX,
                    y: -tileOut.extent.minY
                )).transformed(by: CGAffineTransform(
                    scaleX: fullOutW / max(1, tileOut.extent.width),
                    y: fullOutH / max(1, tileOut.extent.height)
                )).cropped(to: CGRect(x: 0, y: 0, width: CGFloat(ow), height: CGFloat(oh)))
                var tileBuf = [Float](repeating: 0, count: ow * oh * 4)
                flatCtx.render(resized, toBitmap: &tileBuf, rowBytes: ow * 16,
                               bounds: CGRect(x: 0, y: 0, width: ow, height: oh),
                               format: .RGBAf, colorSpace: Engine.workingColorSpace)
                if shouldCancel?() == true { return nil }
                let wxTab = wxCache[ow] ?? {
                    let t = hannTable(length: ow); wxCache[ow] = t; return t
                }()
                let wyTab = wyCache[oh] ?? {
                    let t = hannTable(length: oh); wyCache[oh] = t; return t
                }()
                let dstX0 = Int((CGFloat(tx) * scaleFactor).rounded())
                let dstY0 = Int((CGFloat(ty) * scaleFactor).rounded())
                tileBuf.withUnsafeBufferPointer { tilePtr in
                    wxTab.withUnsafeBufferPointer { wxPtr in
                        wyTab.withUnsafeBufferPointer { wyPtr in
                            accum.withUnsafeMutableBufferPointer { accPtr in
                                weights.withUnsafeMutableBufferPointer { wPtr in
                                    for py in 0..<oh {
                                        let wy = wyPtr[py]
                                        // tileBuf 与 CIImage(bitmapData:) 均为顶行优先（row 0 = 顶边），dstY0 为 CI 坐标（y 向上）。
                                        let outRow = min(outH - 1, max(0, outH - dstY0 - oh + py))
                                        let srcRowBase = py * ow * 4
                                        let dstRowBase = outRow * outW
                                        for px in 0..<ow {
                                            let win = max(0.05, wxPtr[px] * wy)
                                            let ox = min(outW - 1, dstX0 + px)
                                            let sIdx = srcRowBase + px * 4
                                            let dIdx = dstRowBase + ox
                                            let dBase = dIdx * 4
                                            accPtr[dBase] += tilePtr[sIdx] * win
                                            accPtr[dBase + 1] += tilePtr[sIdx + 1] * win
                                            accPtr[dBase + 2] += tilePtr[sIdx + 2] * win
                                            accPtr[dBase + 3] += win
                                            wPtr[dIdx] += win
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if shouldCancel?() == true { return nil }
        accum.withUnsafeMutableBufferPointer { accPtr in
            weights.withUnsafeBufferPointer { wPtr in
                for i in 0..<(outW * outH) {
                    let wSum = max(wPtr[i], 1e-5)
                    let base = i * 4
                    accPtr[base] /= wSum
                    accPtr[base + 1] /= wSum
                    accPtr[base + 2] /= wSum
                    accPtr[base + 3] = 1.0
                }
            }
        }
        let data = accum.withUnsafeBytes { Data($0) }
        let merged = CIImage(bitmapData: data, bytesPerRow: outW * 16,
                             size: CGSize(width: outW, height: outH),
                             format: .RGBAf, colorSpace: Engine.workingColorSpace)
        return merged.transformed(by: CGAffineTransform(translationX: ext.minX * scaleFactor,
                                                        y: ext.minY * scaleFactor))
    }

    private func runSingleTile(_ tile: CIImage, extent: CGRect, model: MLModel, vnModel: VNCoreMLModel?,
                               context: CIContext = Engine.ctx) -> CIImage? {
        guard let cg = context.createCGImage(tile, from: extent, format: .RGBA8, colorSpace: Engine.srgb) else {
            return nil
        }
        if let vnModel {
            let req = VNCoreMLRequest(model: vnModel)
            req.imageCropAndScaleOption = .scaleFill
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([req])
            if let obs = req.results?.first as? VNPixelBufferObservation {
                return CIImage(cvPixelBuffer: obs.pixelBuffer)
            }
        }
        guard let inEntry = model.modelDescription.inputDescriptionsByName.first(where: { $0.value.multiArrayConstraint != nil }),
              let constraint = inEntry.value.multiArrayConstraint else { return nil }
        let shape = constraint.shape.map(\.intValue)
        let isNCHW: Bool
        let inH: Int, inW: Int
        if shape.count == 4 && shape[1] == 3 {
            isNCHW = true; inH = shape[2]; inW = shape[3]
        } else if shape.count == 4 && shape[3] == 3 {
            isNCHW = false; inH = shape[1]; inW = shape[2]
        } else {
            return nil
        }
        var px = [UInt8](repeating: 0, count: inW * inH * 4)
        guard let gctx = CGContext(data: &px, width: inW, height: inH, bitsPerComponent: 8,
                                   bytesPerRow: inW * 4, space: Engine.srgb,
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        gctx.interpolationQuality = .high
        gctx.draw(cg, in: CGRect(x: 0, y: 0, width: inW, height: inH))

        let dt: MLMultiArrayDataType = constraint.dataType == .float16 ? .float16 : .float32
        guard let inArr = try? MLMultiArray(shape: constraint.shape, dataType: dt) else { return nil }
        let st = inArr.strides.map(\.intValue)
        let inPtr = inArr.dataPointer
        let inF16 = dt == .float16
        let inv255: Float = 1.0 / 255.0
        px.withUnsafeBufferPointer { pxPtr in
            if inF16 {
                let dstPtr = inPtr.assumingMemoryBound(to: UInt16.self)
                if isNCHW {
                    let s1 = st[1], s2 = st[2], s3 = st[3]
                    for y in 0..<inH {
                        let rowP = y * inW * 4
                        let rowO = y * s2
                        for x in 0..<inW {
                            let p = rowP + x * 4
                            let oBase = rowO + x * s3
                            dstPtr[oBase] = Float16(Float(pxPtr[p]) * inv255).bitPattern
                            dstPtr[s1 + oBase] = Float16(Float(pxPtr[p + 1]) * inv255).bitPattern
                            dstPtr[2 * s1 + oBase] = Float16(Float(pxPtr[p + 2]) * inv255).bitPattern
                        }
                    }
                } else {
                    let s1 = st[1], s2 = st[2], s3 = st[3]
                    for y in 0..<inH {
                        let rowP = y * inW * 4
                        let rowO = y * s1
                        for x in 0..<inW {
                            let p = rowP + x * 4
                            let oBase = rowO + x * s2
                            dstPtr[oBase] = Float16(Float(pxPtr[p]) * inv255).bitPattern
                            dstPtr[oBase + s3] = Float16(Float(pxPtr[p + 1]) * inv255).bitPattern
                            dstPtr[oBase + 2 * s3] = Float16(Float(pxPtr[p + 2]) * inv255).bitPattern
                        }
                    }
                }
            } else {
                let dstPtr = inPtr.assumingMemoryBound(to: Float.self)
                if isNCHW {
                    let s1 = st[1], s2 = st[2], s3 = st[3]
                    for y in 0..<inH {
                        let rowP = y * inW * 4
                        let rowO = y * s2
                        for x in 0..<inW {
                            let p = rowP + x * 4
                            let oBase = rowO + x * s3
                            dstPtr[oBase] = Float(pxPtr[p]) * inv255
                            dstPtr[s1 + oBase] = Float(pxPtr[p + 1]) * inv255
                            dstPtr[2 * s1 + oBase] = Float(pxPtr[p + 2]) * inv255
                        }
                    }
                } else {
                    let s1 = st[1], s2 = st[2], s3 = st[3]
                    for y in 0..<inH {
                        let rowP = y * inW * 4
                        let rowO = y * s1
                        for x in 0..<inW {
                            let p = rowP + x * 4
                            let oBase = rowO + x * s2
                            dstPtr[oBase] = Float(pxPtr[p]) * inv255
                            dstPtr[oBase + s3] = Float(pxPtr[p + 1]) * inv255
                            dstPtr[oBase + 2 * s3] = Float(pxPtr[p + 2]) * inv255
                        }
                    }
                }
            }
        }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: [inEntry.key: MLFeatureValue(multiArray: inArr)]),
              let pred = try? model.prediction(from: provider),
              let outName = model.modelDescription.outputDescriptionsByName.first(where: { $0.value.multiArrayConstraint != nil })?.key
                ?? model.modelDescription.outputDescriptionsByName.keys.first,
              let outArr = pred.featureValue(for: outName)?.multiArrayValue else { return nil }
        let oDims = outArr.shape.map(\.intValue)
        let oSt = outArr.strides.map(\.intValue)
        let oNCHW: Bool, oh: Int, ow: Int
        if oDims.count == 4 && oDims[1] == 3 {
            oNCHW = true; oh = oDims[2]; ow = oDims[3]
        } else if oDims.count == 4 && oDims[3] == 3 {
            oNCHW = false; oh = oDims[1]; ow = oDims[2]
        } else {
            return nil
        }
        let oPtr = outArr.dataPointer
        let oF16 = outArr.dataType == .float16
        @inline(__always) func readO(_ off: Int) -> Float {
            if oF16 { return Float(Float16(bitPattern: oPtr.assumingMemoryBound(to: UInt16.self)[off])) }
            return oPtr.assumingMemoryBound(to: Float.self)[off]
        }
        var maxSample: Float = 0
        for y in stride(from: 0, to: oh, by: max(1, oh / 16)) {
            for x in stride(from: 0, to: ow, by: max(1, ow / 16)) {
                let off = oNCHW ? (y * oSt[2] + x * oSt[3]) : (y * oSt[1] + x * oSt[2])
                let v = readO(off)
                if v.isFinite && v > maxSample { maxSample = v }
            }
        }
        let scale: Float = maxSample > 2.0 ? (1.0 / 255.0) : 1.0
        var outRGBA = [UInt8](repeating: 255, count: ow * oh * 4)
        let os1 = oSt[1], os2 = oSt[2], os3 = oSt[3]
        outRGBA.withUnsafeMutableBufferPointer { dstPtr in
            if oNCHW {
                for y in 0..<oh {
                    let rowO = y * os2
                    let rowDst = y * ow * 4
                    for x in 0..<ow {
                        let dst = rowDst + x * 4
                        let oBase = rowO + x * os3
                        let r0 = readO(oBase)
                        let r1 = readO(os1 + oBase)
                        let r2 = readO(2 * os1 + oBase)
                        dstPtr[dst] = UInt8(((r0.isFinite ? max(0.0, min(1.0, r0 * scale)) : 0.0) * 255.0).rounded())
                        dstPtr[dst + 1] = UInt8(((r1.isFinite ? max(0.0, min(1.0, r1 * scale)) : 0.0) * 255.0).rounded())
                        dstPtr[dst + 2] = UInt8(((r2.isFinite ? max(0.0, min(1.0, r2 * scale)) : 0.0) * 255.0).rounded())
                    }
                }
            } else {
                for y in 0..<oh {
                    let rowO = y * os1
                    let rowDst = y * ow * 4
                    for x in 0..<ow {
                        let dst = rowDst + x * 4
                        let oBase = rowO + x * os2
                        let r0 = readO(oBase)
                        let r1 = readO(oBase + os3)
                        let r2 = readO(oBase + 2 * os3)
                        dstPtr[dst] = UInt8(((r0.isFinite ? max(0.0, min(1.0, r0 * scale)) : 0.0) * 255.0).rounded())
                        dstPtr[dst + 1] = UInt8(((r1.isFinite ? max(0.0, min(1.0, r1 * scale)) : 0.0) * 255.0).rounded())
                        dstPtr[dst + 2] = UInt8(((r2.isFinite ? max(0.0, min(1.0, r2 * scale)) : 0.0) * 255.0).rounded())
                    }
                }
            }
        }
        return CIImage(bitmapData: Data(outRGBA), bytesPerRow: ow * 4,
                       size: CGSize(width: ow, height: oh),
                       format: .RGBA8, colorSpace: Engine.srgb)
    }
}

enum CoreMLDenoiseEngine {
    static let shared = CoreMLImageModelManager(modelFileName: "Denoise.mlmodelc")
}

enum CoreMLSuperResEngine {
    static let shared = CoreMLImageModelManager(modelFileName: "SuperRes.mlmodelc")
}

/// P3 非破坏性 RAW 域降噪与 2x 超分引擎（支持 Core ML 模型，未安装时自动走 Metal 线性 RAW 算子）。
enum NeuralDenoiseEngine {
    private struct DenoiseCacheEntry: @unchecked Sendable {
        weak var sourceRef: CIImage?
        let key: String
        let image: CIImage
    }
    private static let cacheLock = NSLock()
    private static var denoiseCache: [DenoiseCacheEntry] = []

    static func clearCache() {
        cacheLock.lock()
        denoiseCache.removeAll()
        cacheLock.unlock()
    }

    private static func denoiseCacheKey(extent e: CGRect, cacheSalt: String) -> String {
        "\(Int(e.minX))x\(Int(e.minY))x\(Int(e.width))x\(Int(e.height))|\(cacheSalt)"
    }

    static func hasCachedDenoise(for image: CIImage, cacheSource: CIImage? = nil, cacheSalt: String = "") -> Bool {
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite else { return false }
        let srcKeyObj = cacheSource ?? image
        let key = denoiseCacheKey(extent: e, cacheSalt: cacheSalt)
        cacheLock.lock()
        denoiseCache.removeAll { $0.sourceRef == nil }
        let hit = denoiseCache.contains(where: { $0.sourceRef === srcKeyObj && $0.key == key })
        cacheLock.unlock()
        return hit
    }

    static func applyDenoise(_ image: CIImage, amount: Double, detail: Double, refScale: CGFloat,
                             cacheSource: CIImage? = nil, cacheSalt: String = "",
                             allowHeavyCoreML: Bool = true,
                             yieldBetweenTiles: Bool = true,
                             shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage {
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite, amount > 0 else { return image }
        let strength = min(max(amount / 100.0, 0), 1)
        let det = min(max(detail / 100.0, 0), 1)

        if CoreMLDenoiseEngine.shared.isModelInstalled {
            let srcKeyObj = cacheSource ?? image
            let key = denoiseCacheKey(extent: e, cacheSalt: cacheSalt)
            cacheLock.lock()
            denoiseCache.removeAll { $0.sourceRef == nil }
            let hit = denoiseCache.first(where: { $0.sourceRef === srcKeyObj && $0.key == key })?.image
            cacheLock.unlock()

            let denoised: CIImage?
            if let hit {
                denoised = hit
            } else if allowHeavyCoreML {
                if shouldCancel?() == true { return image }
                if let rawNeural = CoreMLDenoiseEngine.shared.inferTiled(image, scaleFactor: 1.0,
                                                                        yieldBetweenTiles: yieldBetweenTiles,
                                                                        shouldCancel: shouldCancel) {
                    if shouldCancel?() == true { return image }
                    let croppedNeural = rawNeural.cropped(to: e)
                    let bakedNeural = MetalEngine.shared.bakeToTextureCIImage(croppedNeural, extent: e) ?? croppedNeural
                    cacheLock.lock()
                    denoiseCache.removeAll { $0.sourceRef == nil || ($0.sourceRef === srcKeyObj && $0.key == key) }
                    denoiseCache.append(DenoiseCacheEntry(sourceRef: srcKeyObj, key: key, image: bakedNeural))
                    if denoiseCache.count > 6 { denoiseCache.removeFirst() }
                    cacheLock.unlock()
                    denoised = bakedNeural
                } else {
                    if shouldCancel?() == true { return image }
                    denoised = nil
                }
            } else {
                denoised = nil
            }

            if let neural = denoised {
                let blendAmt = strength * (1.0 - det * 0.25)
                let linearMask = CIColor(red: blendAmt, green: blendAmt, blue: blendAmt, alpha: 1,
                                         colorSpace: Engine.workingColorSpace)
                    ?? CIColor(red: blendAmt, green: blendAmt, blue: blendAmt, alpha: 1)
                let maskColor = CIImage(color: linearMask).cropped(to: e)
                return neural.applyingFilter("CIBlendWithMask", parameters: [
                    kCIInputBackgroundImageKey: image,
                    kCIInputMaskImageKey: maskColor
                ]).cropped(to: e)
            }
        }

        if MetalEngine.shared.isAvailable {
            return MetalRawDenoiseKernel.apply(image, amount: amount, detail: detail, chromaOnly: false, refScale: refScale)
        }

        return image.applyingFilter("CINoiseReduction", parameters: [
            "inputNoiseLevel": NSNumber(value: strength * 0.08),
            "inputSharpness": NSNumber(value: 0.35 + det * 0.45)
        ]).cropped(to: e)
    }

    static func applySuperResolution(_ image: CIImage,
                                     yieldBetweenTiles: Bool = true,
                                     shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage {
        if shouldCancel?() == true { return image }
        let e = image.extent
        guard !e.isEmpty, !e.isInfinite, e.width >= 2, e.height >= 2 else { return image }

        if CoreMLSuperResEngine.shared.isModelInstalled,
           let neural2x = CoreMLSuperResEngine.shared.inferTiled(image, scaleFactor: 2.0,
                                                                 yieldBetweenTiles: yieldBetweenTiles,
                                                                 shouldCancel: shouldCancel) {
            return neural2x
        }
        if shouldCancel?() == true { return image }

        let zeroed = e.minX != 0 || e.minY != 0
            ? image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            : image
        var up = zeroed.applyingFilter("CILanczosScaleTransform", parameters: [
            "inputScale": NSNumber(value: 2.0),
            "inputAspectRatio": NSNumber(value: 1.0)
        ])
        let targetRect = CGRect(x: 0, y: 0,
                                width: (e.width * 2.0).rounded(),
                                height: (e.height * 2.0).rounded())
        up = up.cropped(to: targetRect)
        if MetalEngine.shared.isAvailable {
            up = MetalSuperResKernel.apply(up, sharpen: 0.58, edgePreserve: 0.85)
        } else {
            up = up.applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: NSNumber(value: 1.0),
                kCIInputIntensityKey: NSNumber(value: 0.45)
            ]).cropped(to: targetRect)
        }
        return e.minX != 0 || e.minY != 0
            ? up.transformed(by: CGAffineTransform(translationX: e.minX * 2.0, y: e.minY * 2.0))
            : up
    }
}
