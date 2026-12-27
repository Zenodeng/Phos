import Foundation
import Metal
import CoreImage
import CoreGraphics
import simd

/// 管理全局共享 MTLDevice、MTLCommandQueue、编译后的 MSL 管线和 GPU 算子。
final class MetalEngine: @unchecked Sendable {
    static let shared = MetalEngine()
    private static let warmUpLock = NSLock()
    private static var didWarmUp = false

    static func warmUpInBackground() {
        warmUpLock.lock()
        let shouldStart = !didWarmUp
        didWarmUp = true
        warmUpLock.unlock()
        guard shouldStart else { return }
        Task.detached(priority: .utility) {
            _ = MetalEngine.shared
        }
    }

    /// 根据物理内存估算交互预览阶段 Core Image 上下文缓存上限（MB）
    static func recommendedInteractiveMemoryTargetMB(
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Int {
        physicalMemoryBytes >= UInt64(16) * 1024 * 1024 * 1024 ? 384 : 256
    }

    /// 根据物理内存估算导出阶段 Core Image 上下文缓存上限（MB），避免过低阈值引发过度分块重解码
    static func recommendedExportMemoryTargetMB(
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> Int {
        if physicalMemoryBytes >= UInt64(24) * 1024 * 1024 * 1024 {
            return 768
        }
        if physicalMemoryBytes >= UInt64(16) * 1024 * 1024 * 1024 {
            return 512
        }
        return 384
    }

    private static let workingSRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        ?? CGColorSpaceCreateDeviceRGB()

    let device: MTLDevice?
    let commandQueue: MTLCommandQueue?
    let library: MTLLibrary?
    let compileError: String?
    private var _ciContext: CIContext

    var ciContext: CIContext {
        lock.lock()
        defer { lock.unlock() }
        return _ciContext
    }

    private struct TexturePoolKey: Hashable {
        let width: Int
        let height: Int
        let formatRaw: UInt
    }
    private struct UncheckedTextureBox: @unchecked Sendable {
        let texture: MTLTexture
    }

    private let lock = NSLock()
    private var pipelines: [String: MTLComputePipelineState] = [:]
    private var texturePool: [TexturePoolKey: [MTLTexture]] = [:]
    private var pooledTextureCount = 0
    private var pooledTextureBytes = 0
    private var texturePoolGeneration: UInt64 = 0
    private var scheduledPurge: UUID?

    var hasPendingSwitchPurge: Bool {
        lock.lock(); defer { lock.unlock() }
        return scheduledPurge != nil
    }

    var texturePoolStatistics: (count: Int, bytes: Int) {
        lock.lock(); defer { lock.unlock() }
        return (pooledTextureCount, pooledTextureBytes)
    }
    private static let maxPooledTextures = 16
    private static let maxPooledTextureBytes = 96 * 1024 * 1024
    private static let maxSinglePooledTextureBytes = 32 * 1024 * 1024

    private init() {
        let dev = MTLCreateSystemDefaultDevice()
        self.device = dev
        self.commandQueue = dev?.makeCommandQueue()
        if let dev {
            do {
                let opts = MTLCompileOptions()
                if #available(macOS 15.0, *) {
                    opts.mathMode = .safe
                } else {
                    opts.fastMathEnabled = false
                }
                self.library = try dev.makeLibrary(source: MetalShaders.source, options: opts)
                self.compileError = nil
            } catch {
                self.library = nil
                self.compileError = "\(error)"
                fputs("[Phos Metal] Shader compile failed: \(error)\n", stderr)
            }
        } else {
            self.library = nil
            self.compileError = "No Metal device"
        }

        self._ciContext = Self.makeCIContext(
            commandQueue: commandQueue,
            device: dev,
            memoryTargetMB: Self.recommendedInteractiveMemoryTargetMB()
        )
    }

    private static func makeCIContext(
        commandQueue: MTLCommandQueue?,
        device: MTLDevice?,
        memoryTargetMB: Int
    ) -> CIContext {
        var opts: [CIContextOption: Any] = [
            .workingColorSpace: workingSRGBColorSpace,
            .workingFormat: CIFormat.RGBAf,
            .cacheIntermediates: false,
            .allowLowPower: false
        ]
        if #available(macOS 14.0, *) {
            opts[.memoryTarget] = NSNumber(value: memoryTargetMB)
        }
        if let q = commandQueue {
            return CIContext(mtlCommandQueue: q, options: opts)
        } else if let device {
            return CIContext(mtlDevice: device, options: opts)
        } else {
            return CIContext(options: opts)
        }
    }

    func makeExportCIContext(memoryTargetMB: Int = MetalEngine.recommendedExportMemoryTargetMB()) -> CIContext {
        Self.makeCIContext(
            commandQueue: commandQueue,
            device: device,
            memoryTargetMB: memoryTargetMB
        )
    }

    var isAvailable: Bool { device != nil && library != nil }

    func pipeline(_ name: String) -> MTLComputePipelineState? {
        lock.lock()
        defer { lock.unlock() }
        if let p = pipelines[name] { return p }
        guard let dev = device, let fn = library?.makeFunction(name: name),
              let p = try? dev.makeComputePipelineState(function: fn) else { return nil }
        pipelines[name] = p
        return p
    }

    static func allKernelNames() -> [String] {
        ["contrast_agx", "gf_pack", "gf_pack_logluma", "gf_pack_darkchannel",
         "gf_box_h", "gf_box_v", "gf_coeff", "gf_apply_mask",
         "local_tone_apply", "dehaze_apply", "edge_detail_apply",
         "curves_grading_apply", "oklch_color_apply", "film_grain_apply",
         "mask_boolean_combine", "clipping_overlay",
         "bokeh_optical_apply", "depth_visualize_overlay", "raw_denoise_apply", "super_res_enhance",
         "film_print_expose_density", "film_print_blur_h", "film_print_blur_v", "film_print_develop_print",
         "pre_lut_shaper", "opendrt_display_transform"]
    }

    func selfTestAllPipelines() -> Bool {
        guard isAvailable else { return false }
        return Self.allKernelNames().allSatisfy { pipeline($0) != nil }
    }

    private static func bytesPerPixel(_ format: MTLPixelFormat) -> Int {
        switch format {
        case .rgba32Float: return 16
        case .rgba16Float: return 8
        case .rgba8Unorm, .bgra8Unorm: return 4
        default: return 8
        }
    }

    func makePrivateTexture(
        width: Int,
        height: Int,
        format: MTLPixelFormat = .rgba16Float,
        usage: MTLTextureUsage = [.shaderRead, .shaderWrite]
    ) -> MTLTexture? {
        guard let dev = device, width > 0, height > 0 else { return nil }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        desc.usage = usage
        desc.storageMode = .private
        return dev.makeTexture(descriptor: desc)
    }

    /// 从有界池借用一次性中间计算纹理，并在 commandBuffer 完成后自动归还，减少每帧 GPU 纹理分配开销。
    func borrowPrivateTexture(
        width: Int,
        height: Int,
        format: MTLPixelFormat = .rgba16Float,
        commandBuffer: MTLCommandBuffer
    ) -> MTLTexture? {
        guard width > 0, height > 0 else { return nil }
        let key = TexturePoolKey(width: width, height: height, formatRaw: format.rawValue)
        var borrowed: MTLTexture?
        lock.lock()
        let generation = texturePoolGeneration
        if var bucket = texturePool[key], !bucket.isEmpty {
            let cached = bucket.removeLast()
            borrowed = cached
            if bucket.isEmpty { texturePool.removeValue(forKey: key) } else { texturePool[key] = bucket }
            pooledTextureCount = max(0, pooledTextureCount - 1)
            pooledTextureBytes -= Self.residentBytes(cached)
        }
        lock.unlock()

        let tex = borrowed ?? makePrivateTexture(width: width, height: height, format: format)
        guard let tex else { return nil }
        if Self.residentBytes(tex) <= Self.maxSinglePooledTextureBytes {
            let box = UncheckedTextureBox(texture: tex)
            commandBuffer.addCompletedHandler { [weak self] buffer in
                guard buffer.status == .completed else { return }
                self?.recyclePrivateTexture(box.texture, generation: generation)
            }
        }
        return tex
    }

    // Odd dimensions can incur substantial row alignment and allocation overhead.
    private static func residentBytes(_ tex: MTLTexture) -> Int {
        max(tex.allocatedSize, tex.width * tex.height * bytesPerPixel(tex.pixelFormat))
    }

    private func recyclePrivateTexture(_ tex: MTLTexture, generation: UInt64) {
        let bytes = Self.residentBytes(tex)
        guard bytes > 0, bytes <= Self.maxSinglePooledTextureBytes else { return }
        let key = TexturePoolKey(width: tex.width, height: tex.height, formatRaw: tex.pixelFormat.rawValue)
        lock.lock()
        // A completion from before a memory purge cannot refill the pool.
        if generation == texturePoolGeneration, pooledTextureCount < Self.maxPooledTextures,
           pooledTextureBytes + bytes <= Self.maxPooledTextureBytes {
            texturePool[key, default: []].append(tex)
            pooledTextureCount += 1
            pooledTextureBytes += bytes
        }
        lock.unlock()
    }

    func clearTexturePool() {
        lock.lock()
        texturePoolGeneration &+= 1
        texturePool.removeAll()
        pooledTextureCount = 0
        pooledTextureBytes = 0
        lock.unlock()
    }

    /// Refreshes for ordinary browsing may coalesce. Context creation and
    /// destruction can take a full display interval, so neither runs in select().
    func purgeAfterPhotoSwitch() {
        lock.lock()
        guard scheduledPurge == nil else { lock.unlock(); return }
        let ticket = UUID()
        scheduledPurge = ticket
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [self] in
            autoreleasepool { refreshContext(ticket: ticket) }
        }
    }

    /// Explicit purges (including memory pressure) supersede deferred ones.
    func purgeGPUCaches() { refreshContext(ticket: nil) }

    private func refreshContext(ticket: UUID?) {
        lock.lock()
        if let ticket, scheduledPurge != ticket { lock.unlock(); return }
        if ticket == nil { scheduledPurge = nil }
        lock.unlock()
        clearTexturePool()
        let freshCtx = Self.makeCIContext(
            commandQueue: commandQueue,
            device: device,
            memoryTargetMB: Self.recommendedInteractiveMemoryTargetMB()
        )
        lock.lock()
        if let ticket, scheduledPurge != ticket { lock.unlock(); return }
        let oldCtx = _ciContext
        _ciContext = freshCtx
        lock.unlock()
        oldCtx.clearCaches()
        if let ticket {
            lock.lock()
            if scheduledPurge == ticket { scheduledPurge = nil }
            lock.unlock()
        }
    }

    /// 将惰性 CIImage 图单次栅格化到私有浮点 GPU 纹理，避免画布重绘或重复上游图算子重跑。
    /// 常规/高清路径默认使用 `.rgba32Float` 保证零量化误差（超过 25MP 或交互草稿自动用 `.rgba16Float` 降带宽/显存）。
    func bakeToTextureCIImage(_ image: CIImage, extent: CGRect, waitUntilCompleted: Bool = false,
                              preferHalfFloat: Bool = false, context: CIContext? = nil) -> CIImage? {
        guard isAvailable, !extent.isEmpty, !extent.isInfinite,
              let cmd = commandQueue?.makeCommandBuffer() else { return nil }
        let ix = floor(extent.minX)
        let iy = floor(extent.minY)
        let iw = Int(ceil(extent.maxX) - ix)
        let ih = Int(ceil(extent.maxY) - iy)
        let maxPixels = (preferHalfFloat && ProcessInfo.processInfo.physicalMemory >= UInt64(16) * 1024 * 1024 * 1024)
            ? 68_000_000 : 50_000_000
        guard iw > 0, ih > 0, iw <= 16384, ih <= 16384, iw * ih <= maxPixels else {
            return nil
        }
        let fmt: MTLPixelFormat = (preferHalfFloat || iw * ih > 25_000_000) ? .rgba16Float : .rgba32Float
        guard let tex = makePrivateTexture(width: iw, height: ih, format: fmt,
                                           usage: [.shaderRead, .shaderWrite, .renderTarget]) else {
            return nil
        }
        let activeCtx = context ?? ciContext
        let renderBounds = CGRect(x: ix, y: iy, width: CGFloat(iw), height: CGFloat(ih))
        activeCtx.render(image.clampedToExtent(), to: tex, commandBuffer: cmd,
                         bounds: renderBounds, colorSpace: Engine.workingColorSpace)
        cmd.commit()
        if waitUntilCompleted || iw * ih > 12_000_000 {
            cmd.waitUntilCompleted()
        }
        guard var wrapped = CIImage(mtlTexture: tex, options: [.colorSpace: Engine.workingColorSpace]) else {
            return nil
        }
        if ix != 0 || iy != 0 {
            wrapped = wrapped.transformed(by: CGAffineTransform(translationX: ix, y: iy))
        }
        return wrapped.cropped(to: extent)
    }

    static func dispatch2D(_ encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let tw = max(1, min(16, pipeline.threadExecutionWidth))
        let th = max(1, min(16, pipeline.maxTotalThreadsPerThreadgroup / tw))
        let groupSize = MTLSize(width: tw, height: th, depth: 1)
        let gridSize = MTLSize(width: (width + tw - 1) / tw, height: (height + th - 1) / th, depth: 1)
        encoder.dispatchThreadgroups(gridSize, threadsPerThreadgroup: groupSize)
    }

    static func textureOffset(inputRegion: CGRect, outputRegion: CGRect) -> (Int32, Int32) {
        let ox = Int32((outputRegion.minX - inputRegion.minX).rounded())
        let oy = Int32((inputRegion.maxY - outputRegion.maxY).rounded())
        return (ox, oy)
    }

    static func extentArgs(_ e: CGRect) -> [Double] {
        [Double(e.minX), Double(e.minY), Double(e.width), Double(e.height)]
    }

    static func expandedROI(outputRect: CGRect, arguments: [String: Any]?, radiusKeys: [String]) -> CGRect {
        let maxR = radiusKeys.compactMap { (arguments?[$0] as? NSNumber)?.doubleValue }.max() ?? 0
        let pad = CGFloat(ceil(max(0, maxR) * 2.0))
        let grown = pad > 0 ? outputRect.insetBy(dx: -pad, dy: -pad) : outputRect
        if let arr = arguments?["extent"] as? [Double], arr.count == 4 {
            let ext = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
            let clamped = grown.intersection(ext)
            return clamped.isNull ? outputRect : clamped
        }
        return grown
    }
}

// MARK: - 1. 对数对比度 + AgX 高光滚降
final class MetalContrastAgXKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pso = MetalEngine.shared.pipeline("contrast_agx"),
              let encoder = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = MetalShaders.ContrastAgXUniforms(
            contrast: (arguments?["contrast"] as? NSNumber)?.floatValue ?? 0,
            pivotOffset: (arguments?["pivot"] as? NSNumber)?.floatValue ?? 0,
            rolloff: (arguments?["rolloff"] as? NSNumber)?.floatValue ?? 0,
            offsetX: ox, offsetY: oy
        )
        encoder.setComputePipelineState(pso)
        encoder.setTexture(inTex, index: 0)
        encoder.setTexture(outTex, index: 1)
        encoder.setBytes(&u, length: MemoryLayout<MetalShaders.ContrastAgXUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(encoder, pipeline: pso, width: outTex.width, height: outTex.height)
        encoder.endEncoding()
    }

    static func apply(_ image: CIImage, contrast: Double, pivot: Double, rolloff: Double) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite,
              abs(contrast) > 0.01 || rolloff > 0.01 else { return image }
        let args: [String: Any] = [
            "contrast": NSNumber(value: Float(contrast / 100.0)),
            "pivot": NSNumber(value: Float(pivot / 50.0)),
            "rolloff": NSNumber(value: Float(min(max(rolloff / 100.0, 0), 1)))
        ]
        return (try? apply(withExtent: e, inputs: [image], arguments: args)) ?? image
    }
}

// MARK: - 2. 内部 Fast Guided Filter 编码器
private enum GuidedFilterPass {
    /// 对单通道目标（或基于引导图的暗通道/对数亮度）运行 Fast Guided Filter，返回低频线性系数 (a, b) 纹理。
    static func encodeCoefficients(
        cmd: MTLCommandBuffer,
        guideTex: MTLTexture,
        targetTex: MTLTexture?,
        packKernel: String,
        fullWidth: Int,
        fullHeight: Int,
        radius: CGFloat,
        eps: Float,
        selfGuided: Bool
    ) -> MTLTexture? {
        let engine = MetalEngine.shared
        // Fast Guided Filter 降采样因子（半径越大降采样越多，保持计算在常数级别内）
        let sub: Int
        if radius > 28 { sub = 4 }
        else if radius > 10 { sub = 2 }
        else { sub = 1 }

        let sw = max(4, (fullWidth + sub - 1) / sub)
        let sh = max(4, (fullHeight + sub - 1) / sub)
        let subRadius = max(1, Int((radius / CGFloat(sub)).rounded()))

        guard let texA = engine.borrowPrivateTexture(width: sw, height: sh, format: .rgba32Float, commandBuffer: cmd),
              let texB = engine.borrowPrivateTexture(width: sw, height: sh, format: .rgba32Float, commandBuffer: cmd),
              let texCoeff = engine.borrowPrivateTexture(width: sw, height: sh, format: .rgba32Float, commandBuffer: cmd),
              let pPack = engine.pipeline(packKernel),
              let pBoxH = engine.pipeline("gf_box_h"),
              let pBoxV = engine.pipeline("gf_box_v"),
              let pCoeff = engine.pipeline("gf_coeff"),
              let enc = cmd.makeComputeCommandEncoder() else { return nil }

        // 1) Pack (I, p, I*I, I*p) at sub-resolution -> texA
        enc.setComputePipelineState(pPack)
        enc.setTexture(guideTex, index: 0)
        if packKernel == "gf_pack" {
            enc.setTexture(targetTex ?? guideTex, index: 1)
            enc.setTexture(texA, index: 2)
            var pu = MetalShaders.GuidedFilterPackUniforms(scaleX: 1, scaleY: 1, inOriginX: 0, inOriginY: 0, selfGuided: selfGuided ? 1 : 0)
            enc.setBytes(&pu, length: MemoryLayout<MetalShaders.GuidedFilterPackUniforms>.stride, index: 0)
        } else {
            enc.setTexture(texA, index: 1)
        }
        MetalEngine.dispatch2D(enc, pipeline: pPack, width: sw, height: sh)

        var bu = MetalShaders.BoxPassUniforms(radius: Int32(subRadius))
        // 2) Mean of (I, p, II, Ip): texA -> texB -> texA
        enc.setComputePipelineState(pBoxH)
        enc.setTexture(texA, index: 0); enc.setTexture(texB, index: 1)
        enc.setBytes(&bu, length: MemoryLayout<MetalShaders.BoxPassUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pBoxH, width: sw, height: sh)

        enc.setComputePipelineState(pBoxV)
        enc.setTexture(texB, index: 0); enc.setTexture(texA, index: 1)
        enc.setBytes(&bu, length: MemoryLayout<MetalShaders.BoxPassUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pBoxV, width: sw, height: sh)

        // 3) Compute (a, b): texA -> texCoeff
        var cu = MetalShaders.GuidedCoeffUniforms(eps: eps)
        enc.setComputePipelineState(pCoeff)
        enc.setTexture(texA, index: 0); enc.setTexture(texCoeff, index: 1)
        enc.setBytes(&cu, length: MemoryLayout<MetalShaders.GuidedCoeffUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pCoeff, width: sw, height: sh)

        // 4) Mean of (a, b): texCoeff -> texB -> texA
        enc.setComputePipelineState(pBoxH)
        enc.setTexture(texCoeff, index: 0); enc.setTexture(texB, index: 1)
        enc.setBytes(&bu, length: MemoryLayout<MetalShaders.BoxPassUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pBoxH, width: sw, height: sh)

        enc.setComputePipelineState(pBoxV)
        enc.setTexture(texB, index: 0); enc.setTexture(texA, index: 1)
        enc.setBytes(&bu, length: MemoryLayout<MetalShaders.BoxPassUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pBoxV, width: sw, height: sh)

        enc.endEncoding()
        return texA
    }
}

// MARK: - 3. 保边局部影调 (Highlights / Shadows + 双向 Whites / Blacks)
final class MetalLocalToneKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        MetalEngine.expandedROI(outputRect: outputRect, arguments: arguments, radiusKeys: ["radius"])
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("local_tone_apply") else { return }

        let hi = (arguments?["highlights"] as? NSNumber)?.floatValue ?? 0
        let sh = (arguments?["shadows"] as? NSNumber)?.floatValue ?? 0
        let wh = (arguments?["whites"] as? NSNumber)?.floatValue ?? 0
        let bl = (arguments?["blacks"] as? NSNumber)?.floatValue ?? 0
        let radius = CGFloat((arguments?["radius"] as? NSNumber)?.doubleValue ?? 24)

        let coeffTex: MTLTexture?
        if abs(hi) > 1e-4 || abs(sh) > 1e-4 {
            coeffTex = GuidedFilterPass.encodeCoefficients(
                cmd: cmd, guideTex: inTex, targetTex: nil, packKernel: "gf_pack_logluma",
                fullWidth: inTex.width, fullHeight: inTex.height, radius: radius, eps: 0.0025, selfGuided: true)
        } else {
            coeffTex = inTex
        }
        guard let coeffTex, let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = MetalShaders.LocalToneUniforms(highlights: hi, shadows: sh, whites: wh, blacks: bl, offsetX: ox, offsetY: oy)
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(coeffTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.LocalToneUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, highlights: Double, shadows: Double, whites: Double, blacks: Double, refScale: CGFloat) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite,
              abs(highlights) > 0.01 || abs(shadows) > 0.01 || abs(whites) > 0.01 || abs(blacks) > 0.01 else { return image }
        let args: [String: Any] = [
            "highlights": NSNumber(value: Float(highlights / 100.0)),
            "shadows": NSNumber(value: Float(shadows / 100.0)),
            "whites": NSNumber(value: Float(whites / 100.0)),
            "blacks": NSNumber(value: Float(blacks / 100.0)),
            "radius": NSNumber(value: Double(max(6, 26 * refScale))),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: args)) ?? image
    }
}

// MARK: - 4. 暗通道去朦胧
final class MetalDehazeKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        MetalEngine.expandedROI(outputRect: outputRect, arguments: arguments, radiusKeys: ["radius"])
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("dehaze_apply") else { return }

        let amt = (arguments?["amount"] as? NSNumber)?.floatValue ?? 0
        let radius = CGFloat((arguments?["radius"] as? NSNumber)?.doubleValue ?? 24)
        guard let coeffTex = GuidedFilterPass.encodeCoefficients(
            cmd: cmd, guideTex: inTex, targetTex: nil, packKernel: "gf_pack_darkchannel",
            fullWidth: inTex.width, fullHeight: inTex.height, radius: radius, eps: 0.004, selfGuided: true),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = MetalShaders.DehazeUniforms(amount: amt, offsetX: ox, offsetY: oy)
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(coeffTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.DehazeUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, amount: Double, refScale: CGFloat) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite, abs(amount) > 0.01 else { return image }
        let args: [String: Any] = [
            "amount": NSNumber(value: Float(amount / 100.0)),
            "radius": NSNumber(value: Double(max(8, 28 * refScale))),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: args)) ?? image
    }
}

// MARK: - 5. 保边清晰度与纹理
final class MetalEdgeDetailKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        MetalEngine.expandedROI(outputRect: outputRect, arguments: arguments, radiusKeys: ["clarityRadius", "textureRadius"])
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("edge_detail_apply") else { return }

        let clarity = (arguments?["clarity"] as? NSNumber)?.floatValue ?? 0
        let texture = (arguments?["texture"] as? NSNumber)?.floatValue ?? 0
        let clarityR = CGFloat((arguments?["clarityRadius"] as? NSNumber)?.doubleValue ?? 22)
        let textureR = CGFloat((arguments?["textureRadius"] as? NSNumber)?.doubleValue ?? 3.5)

        let cCoeff = abs(clarity) > 1e-4 ? GuidedFilterPass.encodeCoefficients(
            cmd: cmd, guideTex: inTex, targetTex: nil, packKernel: "gf_pack",
            fullWidth: inTex.width, fullHeight: inTex.height, radius: clarityR, eps: 0.018, selfGuided: true) : inTex
        let tCoeff = abs(texture) > 1e-4 ? GuidedFilterPass.encodeCoefficients(
            cmd: cmd, guideTex: inTex, targetTex: nil, packKernel: "gf_pack",
            fullWidth: inTex.width, fullHeight: inTex.height, radius: textureR, eps: 0.008, selfGuided: true) : inTex

        guard let cCoeff, let tCoeff, let enc = cmd.makeComputeCommandEncoder() else { return }
        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = MetalShaders.EdgeDetailUniforms(clarity: clarity, texture: texture, offsetX: ox, offsetY: oy)
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(cCoeff, index: 1)
        enc.setTexture(tCoeff, index: 2)
        enc.setTexture(outTex, index: 3)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.EdgeDetailUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, clarity: Double, texture: Double, refScale: CGFloat) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite,
              abs(clarity) > 0.01 || abs(texture) > 0.01 else { return image }
        let args: [String: Any] = [
            "clarity": NSNumber(value: Float(clarity / 100.0)),
            "texture": NSNumber(value: Float(texture / 100.0)),
            "clarityRadius": NSNumber(value: Double(max(6, 22.0 * refScale))),
            "textureRadius": NSNumber(value: Double(max(1.5, 3.5 * refScale))),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: args)) ?? image
    }
}

// MARK: - 6. 5 通道浮点曲线 + Refine Sat + 颜色分级
final class MetalCurvesGradingKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let dev = MetalEngine.shared.device,
              let pApply = MetalEngine.shared.pipeline("curves_grading_apply"),
              let uData = arguments?["uniforms"] as? Data,
              let lutData = arguments?["luts"] as? Data,
              let lutBuf = lutData.withUnsafeBytes({ raw in
                  raw.baseAddress.flatMap { dev.makeBuffer(bytes: $0, length: lutData.count, options: .storageModeShared) }
              }),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        var u = uData.withUnsafeBytes { $0.load(as: MetalShaders.CurvesGradingUniforms.self) }
        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        u.offsetX = ox; u.offsetY = oy
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.CurvesGradingUniforms>.stride, index: 0)
        enc.setBuffer(lutBuf, offset: 0, index: 1)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    private static func gradeColor(_ g: ColorGrade) -> SIMD4<Float> {
        guard g.sat > 0 else { return SIMD4<Float>(0.5, 0.5, 0.5, 0) }
        let h = ((g.hue.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360) / 360.0
        let s = min(max(g.sat / 100.0, 0), 1)
        let l = 0.5
        let q = l < 0.5 ? l * (1 + s) : l + s - l * s
        let pp = 2 * l - q
        func hue2(_ t: Double) -> Double {
            var tt = t
            if tt < 0 { tt += 1 }
            if tt > 1 { tt -= 1 }
            if tt < 1.0 / 6 { return pp + (q - pp) * 6 * tt }
            if tt < 1.0 / 2 { return q }
            if tt < 2.0 / 3 { return pp + (q - pp) * (2.0 / 3 - tt) * 6 }
            return pp
        }
        return SIMD4<Float>(Float(hue2(h + 1.0 / 3)), Float(hue2(h)), Float(hue2(h - 1.0 / 3)), Float(s))
    }

    static func apply(_ image: CIImage, params p: EditParams) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite, CurveCube.needs(p) else { return image }
        let toneActive = !p.curve.isIdentity || !p.parametricCurve.isIdentity
        let lumaActive = !p.lumaCurve.isIdentity
        let rgbActive = !p.curveR.isIdentity || !p.curveG.isIdentity || !p.curveB.isIdentity
        let gradingActive = !p.gradeShadow.isNeutral || !p.gradeMid.isNeutral
            || !p.gradeHigh.isNeutral || !p.gradeGlobal.isNeutral
            || p.calibShadowTint != 0 || p.gradeBlend != 50

        var luts = [Float](repeating: 0, count: 5 * 256)
        // Row 0: 先应用 LR 参数色调曲线，再叠合 RGB 点曲线
        for i in 0..<256 {
            let x = Double(i) / 255.0
            let xp = p.parametricCurve.isIdentity ? x : p.parametricCurve.value(at: x)
            luts[i] = Float(p.curve.value(at: xp))
        }
        let extraCurves = [p.lumaCurve, p.curveR, p.curveG, p.curveB]
        for (ci, cv) in extraCurves.enumerated() {
            let base = (ci + 1) * 256
            for i in 0..<256 {
                luts[base + i] = Float(cv.value(at: Double(i) / 255.0))
            }
        }
        let u = MetalShaders.CurvesGradingUniforms(
            toneActive: toneActive ? 1 : 0,
            lumaActive: lumaActive ? 1 : 0,
            rgbCurveActive: rgbActive ? 1 : 0,
            refineSat: Float(min(max(p.refineSat / 100.0, 0), 1)),
            shadowRGB: gradeColor(p.gradeShadow),
            midRGB: gradeColor(p.gradeMid),
            highRGB: gradeColor(p.gradeHigh),
            globalRGB: gradeColor(p.gradeGlobal),
            shadowLum: Float(p.gradeShadow.lum / 100.0),
            midLum: Float(p.gradeMid.lum / 100.0),
            highLum: Float(p.gradeHigh.lum / 100.0),
            globalLum: Float(p.gradeGlobal.lum / 100.0),
            blendK: Float(min(max(p.gradeBlend / 50.0, 0), 2)),
            balance: Float(p.gradeBalance / 100.0 * 0.18),
            shadowTint: Float(p.calibShadowTint / 100.0),
            gradingActive: gradingActive ? 1 : 0,
            offsetX: 0, offsetY: 0
        )
        let uData = withUnsafeBytes(of: u) { Data($0) }
        let lutData = luts.withUnsafeBytes { Data($0) }
        return (try? apply(withExtent: e, inputs: [image], arguments: ["uniforms": uData, "luts": lutData])) ?? image
    }
}

// MARK: - 7. OKLCH 空间 HSL + Point Color
final class MetalOKLCHColorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("oklch_color_apply"),
              let uData = arguments?["uniforms"] as? Data,
              let ptData = arguments?["points"] as? Data,
              let enc = cmd.makeComputeCommandEncoder() else { return }

        var u = uData.withUnsafeBytes { $0.load(as: MetalShaders.OKLCHColorUniforms.self) }
        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        u.offsetX = ox; u.offsetY = oy
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.OKLCHColorUniforms>.stride, index: 0)
        ptData.withUnsafeBytes { raw in
            if let base = raw.baseAddress, ptData.count > 0 {
                enc.setBytes(base, length: ptData.count, index: 1)
            } else {
                var dummy = MetalShaders.PointColorUniform(targetLCH: .zero, shiftLCH: .zero, rangeLCH: .zero)
                enc.setBytes(&dummy, length: MemoryLayout<MetalShaders.PointColorUniform>.stride, index: 1)
            }
        }
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func linearSRGBToOKLCH(_ rgb: [Double]) -> (L: Double, C: Double, h: Double) {
        func toLin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let r = toLin(rgb.count > 0 ? rgb[0] : 0.5)
        let g = toLin(rgb.count > 1 ? rgb[1] : 0.5)
        let b = toLin(rgb.count > 2 ? rgb[2] : 0.5)
        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b
        let l_ = cbrt(max(l, 0)), m_ = cbrt(max(m, 0)), s_ = cbrt(max(s, 0))
        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return (L, hypot(A, B), atan2(B, A))
    }

    static func apply(_ image: CIImage, hsl: HSLMix, pointColors: [PointColorSwatch], localHueShift: Double = 0) -> CIImage {
        let e = image.extent
        let activePts = Array(pointColors.filter { !$0.isNeutral }.prefix(16))
        let hslActive = !hsl.isNeutral
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite,
              hslActive || !activePts.isEmpty || abs(localHueShift) > 1e-4 else { return image }

        let bands = [hsl.red, hsl.orange, hsl.yellow, hsl.green, hsl.aqua, hsl.blue, hsl.purple, hsl.magenta]
        let u = MetalShaders.OKLCHColorUniforms(
            bandHue: SIMD4<Float>(Float(bands[0].hue), Float(bands[1].hue), Float(bands[2].hue), Float(bands[3].hue)),
            bandHue2: SIMD4<Float>(Float(bands[4].hue), Float(bands[5].hue), Float(bands[6].hue), Float(bands[7].hue)),
            bandSat: SIMD4<Float>(Float(bands[0].sat / 100), Float(bands[1].sat / 100), Float(bands[2].sat / 100), Float(bands[3].sat / 100)),
            bandSat2: SIMD4<Float>(Float(bands[4].sat / 100), Float(bands[5].sat / 100), Float(bands[6].sat / 100), Float(bands[7].sat / 100)),
            bandLum: SIMD4<Float>(Float(bands[0].lum / 100), Float(bands[1].lum / 100), Float(bands[2].lum / 100), Float(bands[3].lum / 100)),
            bandLum2: SIMD4<Float>(Float(bands[4].lum / 100), Float(bands[5].lum / 100), Float(bands[6].lum / 100), Float(bands[7].lum / 100)),
            hslActive: hslActive ? 1 : 0,
            pointCount: Int32(activePts.count),
            localHueShift: Float(localHueShift),
            offsetX: 0, offsetY: 0
        )
        let ptUniforms: [MetalShaders.PointColorUniform] = activePts.map { sw in
            let lch = linearSRGBToOKLCH(sw.sampleRGB)
            return MetalShaders.PointColorUniform(
                targetLCH: SIMD4<Float>(Float(lch.L), Float(lch.C), Float(lch.h), 1),
                shiftLCH: SIMD4<Float>(Float(sw.lumaShift / 100), Float(sw.chromaShift / 100), Float(sw.hueShift * .pi / 180), 0),
                rangeLCH: SIMD4<Float>(Float(sw.lumaRange), Float(sw.chromaRange), Float(sw.hueRange), Float(sw.range))
            )
        }
        let uData = withUnsafeBytes(of: u) { Data($0) }
        let ptData = ptUniforms.withUnsafeBytes { Data($0) }
        return (try? apply(withExtent: e, inputs: [image], arguments: ["uniforms": uData, "points": ptData])) ?? image
    }
}

// MARK: - 8. 分辨率无关物理银盐颗粒
final class MetalFilmGrainKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("film_grain_apply"),
              let uData = arguments?["uniforms"] as? Data,
              let enc = cmd.makeComputeCommandEncoder() else { return }

        var u = uData.withUnsafeBytes { $0.load(as: MetalShaders.FilmGrainUniforms.self) }
        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        u.offsetX = ox; u.offsetY = oy
        u.outOriginX = Int32(output.region.minX.rounded())
        u.outOriginY = Int32(output.region.minY.rounded())
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.FilmGrainUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, amount: Double, size: Double, roughness: Double) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite, amount > 0.01 else { return image }
        let u = MetalShaders.FilmGrainUniforms(
            amount: Float(min(max(amount / 100, 0), 1)),
            size: Float(min(max(size, 0), 1)),
            roughness: Float(min(max(roughness, 0), 1)),
            aspect: Float(e.width / max(e.height, 1)),
            fullWidth: Float(e.width),
            fullHeight: Float(e.height),
            outOriginX: 0, outOriginY: 0, offsetX: 0, offsetY: 0
        )
        let uData = withUnsafeBytes(of: u) { Data($0) }
        return (try? apply(withExtent: e, inputs: [image], arguments: ["uniforms": uData])) ?? image
    }
}

// MARK: - 9. Guided Filter 边缘精修 / 布尔蒙版组合 / 溢出提示
final class MetalMaskRefineKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        MetalEngine.expandedROI(outputRect: outputRect, arguments: arguments, radiusKeys: ["radius"])
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2,
              let guideIn = inputs[0].metalTexture,
              let maskIn = inputs[1].metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("gf_apply_mask") else { return }

        let radius = CGFloat((arguments?["radius"] as? NSNumber)?.doubleValue ?? 8)
        let eps = (arguments?["eps"] as? NSNumber)?.floatValue ?? 0.002
        guard let coeffTex = GuidedFilterPass.encodeCoefficients(
            cmd: cmd, guideTex: guideIn, targetTex: maskIn, packKernel: "gf_pack",
            fullWidth: guideIn.width, fullHeight: guideIn.height, radius: radius, eps: eps, selfGuided: false),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: inputs[0].region, outputRegion: output.region)
        var offset = SIMD2<Int32>(ox, oy)
        enc.setComputePipelineState(pApply)
        enc.setTexture(guideIn, index: 0)
        enc.setTexture(coeffTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&offset, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func refine(mask: CIImage, guide: CIImage, radius: CGFloat, eps: Float = 0.0015) -> CIImage {
        let e = guide.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return mask }
        let args: [String: Any] = [
            "radius": NSNumber(value: Double(max(2, radius))),
            "eps": NSNumber(value: eps),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [guide.cropped(to: e), mask.cropped(to: e)], arguments: args)) ?? mask
    }
}

final class MetalMaskBooleanKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2,
              let baseTex = inputs[0].metalTexture,
              let subTex = inputs[1].metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("mask_boolean_combine"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let mode = (arguments?["mode"] as? NSNumber)?.int32Value ?? 0
        let (ox0, oy0) = MetalEngine.textureOffset(inputRegion: inputs[0].region, outputRegion: output.region)
        let (ox1, oy1) = MetalEngine.textureOffset(inputRegion: inputs[1].region, outputRegion: output.region)
        var u = MetalShaders.BoolMaskUniforms(mode: mode, offsetX: ox0, offsetY: oy0, subOffsetX: ox1, subOffsetY: oy1)
        enc.setComputePipelineState(pApply)
        enc.setTexture(baseTex, index: 0)
        enc.setTexture(subTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.BoolMaskUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func combine(base: CIImage, sub: CIImage, op: MaskBoolOp, extent: CGRect) -> CIImage {
        guard MetalEngine.shared.isAvailable, !extent.isEmpty, !extent.isInfinite else { return base }
        let mode: Int32 = op == .add ? 0 : op == .subtract ? 1 : 2
        return (try? apply(withExtent: extent, inputs: [base.cropped(to: extent), sub.cropped(to: extent)],
                           arguments: ["mode": NSNumber(value: mode)])) ?? base
    }
}

final class MetalClippingOverlayKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("clipping_overlay"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var offset = SIMD2<Int32>(ox, oy)
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&offset, length: MemoryLayout<SIMD2<Int32>>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        return (try? apply(withExtent: e, inputs: [image], arguments: nil)) ?? image
    }
}

final class MetalOpticalBokehKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let maxR = (arguments?["maxRadiusPx"] as? NSNumber)?.doubleValue ?? 0
        let pad = input == 0 || input == 1 ? CGFloat(ceil(min(max(maxR, 0), 120)) + 2) : 0
        let grown = pad > 0 ? outputRect.insetBy(dx: -pad, dy: -pad) : outputRect
        if let arr = arguments?["extent"] as? [Double], arr.count == 4 {
            let full = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
            let clamped = grown.intersection(full)
            return clamped.isEmpty ? outputRect.intersection(full) : clamped
        }
        return grown
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2,
              let srcTex = inputs[0].metalTexture,
              let depTex = inputs[1].metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("bokeh_optical_apply"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox0, oy0) = MetalEngine.textureOffset(inputRegion: inputs[0].region, outputRegion: output.region)
        let (dx0, dy0) = MetalEngine.textureOffset(inputRegion: inputs[1].region, outputRegion: output.region)
        let arr = (arguments?["extent"] as? [Double]) ?? [0, 0, Double(outTex.width), Double(outTex.height)]
        var u = MetalShaders.OpticalBokehUniforms(
            maxRadiusPx: Float((arguments?["maxRadiusPx"] as? NSNumber)?.doubleValue ?? 18),
            focusDepth: Float((arguments?["focusDepth"] as? NSNumber)?.doubleValue ?? 0.12),
            focusRange: Float((arguments?["focusRange"] as? NSNumber)?.doubleValue ?? 0.20),
            blades: Int32((arguments?["blades"] as? NSNumber)?.intValue ?? 0),
            highlightBoost: Float(((arguments?["highlightBoost"] as? NSNumber)?.doubleValue ?? 35) / 100.0),
            catEye: Float(((arguments?["catEye"] as? NSNumber)?.doubleValue ?? 20) / 100.0),
            fullWidth: Float(arr.count == 4 ? max(arr[2], 1) : Double(outTex.width)),
            fullHeight: Float(arr.count == 4 ? max(arr[3], 1) : Double(outTex.height)),
            outOriginX: Float(output.region.minX - (arr.count == 4 ? arr[0] : 0)),
            outOriginY: Float((arr.count == 4 ? (arr[1] + arr[3]) : Double(outTex.height)) - output.region.maxY),
            offsetX: ox0,
            offsetY: oy0,
            depthOffsetX: dx0,
            depthOffsetY: dy0
        )
        enc.setComputePipelineState(pApply)
        enc.setTexture(srcTex, index: 0)
        enc.setTexture(depTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.OpticalBokehUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, depthMask: CIImage, maxRadiusPx: Double,
                      focusDepth: Double, focusRange: Double, blades: Int,
                      highlightBoost: Double, catEye: Double) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        let args: [String: Any] = [
            "maxRadiusPx": NSNumber(value: min(max(maxRadiusPx, 0), 120)),
            "focusDepth": NSNumber(value: min(max(focusDepth, 0), 1)),
            "focusRange": NSNumber(value: min(max(focusRange, 0.02), 0.6)),
            "blades": NSNumber(value: blades),
            "highlightBoost": NSNumber(value: min(max(highlightBoost, 0), 100)),
            "catEye": NSNumber(value: min(max(catEye, 0), 100)),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e), depthMask.cropped(to: e)], arguments: args)) ?? image
    }
}

final class MetalDepthVisualizeKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2,
              let srcTex = inputs[0].metalTexture,
              let depTex = inputs[1].metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("depth_visualize_overlay"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox0, oy0) = MetalEngine.textureOffset(inputRegion: inputs[0].region, outputRegion: output.region)
        let (dx0, dy0) = MetalEngine.textureOffset(inputRegion: inputs[1].region, outputRegion: output.region)
        var u = MetalShaders.DepthVisUniforms(
            focusDepth: Float((arguments?["focusDepth"] as? NSNumber)?.doubleValue ?? 0.12),
            focusRange: Float((arguments?["focusRange"] as? NSNumber)?.doubleValue ?? 0.20),
            offsetX: ox0,
            offsetY: oy0,
            depthOffsetX: dx0,
            depthOffsetY: dy0
        )
        enc.setComputePipelineState(pApply)
        enc.setTexture(srcTex, index: 0)
        enc.setTexture(depTex, index: 1)
        enc.setTexture(outTex, index: 2)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.DepthVisUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, depthMask: CIImage, focusDepth: Double, focusRange: Double) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        let args: [String: Any] = [
            "focusDepth": NSNumber(value: min(max(focusDepth, 0), 1)),
            "focusRange": NSNumber(value: min(max(focusRange, 0.02), 0.6))
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e), depthMask.cropped(to: e)], arguments: args)) ?? image
    }
}

final class MetalRawDenoiseKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let step = (arguments?["stepPx"] as? NSNumber)?.doubleValue ?? 1.0
        let pad = CGFloat(ceil(max(1.0, step) * 2.5) + 1)
        let grown = outputRect.insetBy(dx: -pad, dy: -pad)
        if let arr = arguments?["extent"] as? [Double], arr.count == 4 {
            let full = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
            let clamped = grown.intersection(full)
            return clamped.isEmpty ? outputRect.intersection(full) : clamped
        }
        return grown
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("raw_denoise_apply"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        let amount = Float((arguments?["amount"] as? NSNumber)?.doubleValue ?? 0.5)
        let detail = Float((arguments?["detail"] as? NSNumber)?.doubleValue ?? 0.5)
        let chromaOnly = (arguments?["chromaOnly"] as? NSNumber)?.boolValue == true
        let stepPx = Float((arguments?["stepPx"] as? NSNumber)?.doubleValue ?? 1.0)
        var u = MetalShaders.RawDenoiseUniforms(
            amount: amount,
            detail: detail,
            lumaSigma: 0.04 + 0.16 * amount * (1.0 - detail * 0.55),
            chromaSigma: 0.04 + 0.24 * amount,
            chromaOnly: chromaOnly ? 1 : 0,
            stepPx: stepPx,
            offsetX: ox,
            offsetY: oy
        )
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.RawDenoiseUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, amount: Double, detail: Double,
                      chromaOnly: Bool = false, refScale: CGFloat = 1.0) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite, amount > 0 else { return image }
        let stepPx = min(max(Double(refScale), 1.0), 3.0)
        let args: [String: Any] = [
            "amount": NSNumber(value: min(max(amount / 100.0, 0), 1)),
            "detail": NSNumber(value: min(max(detail / 100.0, 0), 1)),
            "chromaOnly": NSNumber(value: chromaOnly),
            "stepPx": NSNumber(value: stepPx),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: args)) ?? image
    }
}

final class MetalSuperResKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let grown = outputRect.insetBy(dx: -2, dy: -2)
        if let arr = arguments?["extent"] as? [Double], arr.count == 4 {
            let full = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
            let clamped = grown.intersection(full)
            return clamped.isEmpty ? outputRect.intersection(full) : clamped
        }
        return grown
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pApply = MetalEngine.shared.pipeline("super_res_enhance"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = MetalShaders.SuperResUniforms(
            sharpen: Float((arguments?["sharpen"] as? NSNumber)?.doubleValue ?? 0.55),
            edgePreserve: Float((arguments?["edgePreserve"] as? NSNumber)?.doubleValue ?? 0.85),
            offsetX: ox,
            offsetY: oy
        )
        enc.setComputePipelineState(pApply)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.SuperResUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pApply, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage, sharpen: Double = 0.55, edgePreserve: Double = 0.85) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        let args: [String: Any] = [
            "sharpen": NSNumber(value: sharpen),
            "edgePreserve": NSNumber(value: edgePreserve),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: args)) ?? image
    }
}

// MARK: - 14. 净室物理胶片显影与印片原型引擎 (FilmPrint)
struct FilmPrintProfile: Sendable, Equatable {
    var name: String = "Neutral"
    var exposureEV: Double = 0
    var highlightHeadroomStops: Double = 4.5
    var shadowFloorStops: Double = -6.0
    var latitudeKnee: Double = 1.0

    var insetAmount: Double = 0       // 0...1，AgX 式入色域内缩
    var outsetRetention: Double = 0.75 // 0...1，印片后保留多少比例的 Outset 逆还原

    var filmGamma: SIMD3<Double> = SIMD3(1, 1, 1)
    var filmToe: SIMD3<Double> = SIMD3(0, 0, 0)
    var filmShoulder: SIMD3<Double> = SIMD3(0, 0, 0)

    var dirAmount: Double = 0         // 零灰偏交叉抑色强度
    var dirEdgeAmount: Double = 0     // 化学邻接微反差强度
    var dirSpatialMix: Double = 0.55  // 交叉抑色参考局部/扩散混合比例
    var dirSigmaPx: Double = 2.0      // 扩散基准像素半径 (随 refScale 缩放)
    // 每通道来自另外两通道的耦合权重（对角线为 0）
    var dirRedFromGB: SIMD2<Double> = SIMD2(0.24, 0.08)
    var dirGreenFromRB: SIMD2<Double> = SIMD2(0.18, 0.16)
    var dirBlueFromRG: SIMD2<Double> = SIMD2(0.08, 0.24)

    var printContrast: Double = 1.0
    var printExposure: Double = 0.0
    var printerOffsetEV: SIMD3<Double> = SIMD3(0, 0, 0)
    var preFlashLinear: SIMD3<Double> = SIMD3(0, 0, 0)
    var paperToe: SIMD3<Double> = SIMD3(0, 0, 0)
    var paperShoulder: SIMD3<Double> = SIMD3(0, 0, 0)

    var subtractiveSat: Double = 0    // Beer-Lambert 光学密度饱和度增益
    var gamutCompress: Double = 0     // OKLCH 保色相色域压缩强度 0...1
    var outputLumaKnee: Double = 0.90 // OKLCH 高光亮度肩部起始点

    static let neutral = FilmPrintProfile()

    /// 由预设与 UI 微调滑杆合成最终物理配方。
    static func resolved(preset: FilmPrintPreset, latitude: Double, dir: Double, preFlash: Double, warmth: Double) -> FilmPrintProfile? {
        let base: FilmPrintProfile
        switch preset {
        case .none:
            return nil
        case .naturalNegative:
            base = .naturalNegative
        case .cinePrint:
            base = .cinePrint
        case .slideVivid:
            base = .slideVivid
        case .pastelAiry:
            base = .pastelAiry
        }
        var p = base
        let lat = min(max(latitude / 100.0, -1.0), 1.0)
        if abs(lat) > 1e-4 {
            p.latitudeKnee = min(max(p.latitudeKnee - lat * 0.45, 0.85), 2.2)
            p.highlightHeadroomStops = min(max(p.highlightHeadroomStops + lat * 0.90, 3.0), 5.5)
            p.outputLumaKnee = min(max(p.outputLumaKnee - lat * 0.05, 0.80), 0.95)
        }
        let dirMul = min(max(1.0 + dir / 100.0, 0.0), 2.0)
        p.dirAmount *= dirMul
        p.dirEdgeAmount *= dirMul

        let pf = min(max(preFlash / 100.0, -1.0), 1.0)
        if pf < -1e-4 {
            p.preFlashLinear *= (1.0 + pf)
        } else if pf > 1e-4 {
            let maxC = max(p.preFlashLinear.x, max(p.preFlashLinear.y, p.preFlashLinear.z))
            let dirVec = maxC > 1e-6 ? (p.preFlashLinear / maxC) : SIMD3<Double>(0.65, 0.85, 1.0)
            p.preFlashLinear += dirVec * (pf * 0.0045)
        }

        let w = min(max(warmth / 100.0, -1.0), 1.0) * 0.06
        if abs(w) > 1e-5 {
            p.printerOffsetEV += SIMD3<Double>(w, w * 0.15, -w * 1.10)
        }
        return p
    }

    /// 日常人像负片：柔和暖肤高光肩部、适度 DIR 纯度、轻预闪保留暗部层次
    static let naturalNegative = FilmPrintProfile(
        name: "日常人像负片",
        exposureEV: 0.04,
        highlightHeadroomStops: 3.90,
        shadowFloorStops: -5.8,
        latitudeKnee: 1.50,
        insetAmount: 0.30,
        outsetRetention: 0.78,
        filmGamma: SIMD3(1.04, 1.03, 1.01),
        filmToe: SIMD3(0.04, 0.04, 0.05),
        filmShoulder: SIMD3(0.07, 0.08, 0.09),
        dirAmount: 0.32,
        dirEdgeAmount: 0.12,
        dirSpatialMix: 0.50,
        dirSigmaPx: 2.2,
        printContrast: 1.12,
        printExposure: 0.12,
        printerOffsetEV: SIMD3(0.012, 0.002, -0.012),
        preFlashLinear: SIMD3(0.0003, 0.0004, 0.0006),
        paperToe: SIMD3(0.03, 0.03, 0.04),
        paperShoulder: SIMD3(0.04, 0.04, 0.05),
        subtractiveSat: 0.16,
        gamutCompress: 0.90,
        outputLumaKnee: 0.89
    )

    /// 电影印片：较强 DIR 色彩分离、冷青阴影预闪 + 暖高光肩部 + 浓郁减色饱和度
    static let cinePrint = FilmPrintProfile(
        name: "电影印片",
        exposureEV: 0.00,
        highlightHeadroomStops: 3.70,
        shadowFloorStops: -5.6,
        latitudeKnee: 1.35,
        insetAmount: 0.38,
        outsetRetention: 0.72,
        filmGamma: SIMD3(1.08, 1.06, 1.03),
        filmToe: SIMD3(0.01, 0.01, 0.02),
        filmShoulder: SIMD3(0.08, 0.09, 0.11),
        dirAmount: 0.46,
        dirEdgeAmount: 0.16,
        dirSpatialMix: 0.55,
        dirSigmaPx: 2.4,
        dirRedFromGB: SIMD2(0.28, 0.10),
        dirGreenFromRB: SIMD2(0.20, 0.20),
        dirBlueFromRG: SIMD2(0.10, 0.28),
        printContrast: 1.22,
        printExposure: 0.10,
        printerOffsetEV: SIMD3(0.020, 0.000, -0.022),
        preFlashLinear: SIMD3(0.0002, 0.0009, 0.0014),
        paperToe: SIMD3(0.01, 0.01, 0.02),
        paperShoulder: SIMD3(0.04, 0.05, 0.06),
        subtractiveSat: 0.26,
        gamutCompress: 0.95,
        outputLumaKnee: 0.87
    )

    /// 反转正片：扎实黑场（零预闪）、高反差高密度、天空绿叶清澈通透
    static let slideVivid = FilmPrintProfile(
        name: "反转正片",
        exposureEV: -0.02,
        highlightHeadroomStops: 3.60,
        shadowFloorStops: -5.2,
        latitudeKnee: 1.55,
        insetAmount: 0.26,
        outsetRetention: 0.88,
        filmGamma: SIMD3(1.14, 1.14, 1.12),
        filmToe: SIMD3(0.0, 0.0, 0.0),
        filmShoulder: SIMD3(0.06, 0.06, 0.07),
        dirAmount: 0.38,
        dirEdgeAmount: 0.14,
        dirSpatialMix: 0.45,
        dirSigmaPx: 1.8,
        printContrast: 1.20,
        printExposure: 0.16,
        printerOffsetEV: SIMD3(0.005, 0.000, 0.006),
        preFlashLinear: SIMD3(0, 0, 0),
        paperToe: SIMD3(0.0, 0.0, 0.0),
        paperShoulder: SIMD3(0.03, 0.03, 0.04),
        subtractiveSat: 0.30,
        gamutCompress: 0.95,
        outputLumaKnee: 0.90
    )

    /// 柔调日系：微高调推入柔肩、温和印片反差、淡青微透暗部预闪
    static let pastelAiry = FilmPrintProfile(
        name: "柔调日系",
        exposureEV: 0.14,
        highlightHeadroomStops: 4.10,
        shadowFloorStops: -6.2,
        latitudeKnee: 1.45,
        insetAmount: 0.36,
        outsetRetention: 0.70,
        filmGamma: SIMD3(1.00, 1.00, 0.99),
        filmToe: SIMD3(0.05, 0.05, 0.06),
        filmShoulder: SIMD3(0.08, 0.08, 0.08),
        dirAmount: 0.24,
        dirEdgeAmount: 0.10,
        dirSpatialMix: 0.60,
        dirSigmaPx: 2.2,
        printContrast: 1.05,
        printExposure: 0.14,
        printerOffsetEV: SIMD3(-0.006, 0.008, 0.010),
        preFlashLinear: SIMD3(0.0004, 0.0008, 0.0010),
        paperToe: SIMD3(0.04, 0.04, 0.04),
        paperShoulder: SIMD3(0.04, 0.04, 0.04),
        subtractiveSat: 0.08,
        gamutCompress: 0.85,
        outputLumaKnee: 0.89
    )

    static func insetRows(alpha: Double) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let a = min(max(alpha, 0), 1)
        let w = Float(0.22 * a)
        let d = 1.0 - 2.0 * w
        return (
            SIMD4<Float>(d, w, w, 0),
            SIMD4<Float>(w, d, w, 0),
            SIMD4<Float>(w, w, d, 0)
        )
    }

    static func inverseInsetRows(alpha: Double) -> (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) {
        let (r0, r1, r2) = insetRows(alpha: alpha)
        let m = simd_float3x3(columns: (
            SIMD3<Float>(r0.x, r1.x, r2.x),
            SIMD3<Float>(r0.y, r1.y, r2.y),
            SIMD3<Float>(r0.z, r1.z, r2.z)
        ))
        let inv = m.inverse
        return (
            SIMD4<Float>(inv.columns.0.x, inv.columns.1.x, inv.columns.2.x, 0),
            SIMD4<Float>(inv.columns.0.y, inv.columns.1.y, inv.columns.2.y, 0),
            SIMD4<Float>(inv.columns.0.z, inv.columns.1.z, inv.columns.2.z, 0)
        )
    }
}

final class MetalFilmPrintKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        MetalEngine.expandedROI(outputRect: outputRect, arguments: arguments, radiusKeys: ["dirRadius"])
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let expData = arguments?["exposeUniforms"] as? Data,
              let devData = arguments?["developUniforms"] as? Data,
              let pExpose = MetalEngine.shared.pipeline("film_print_expose_density"),
              let pDevelop = MetalEngine.shared.pipeline("film_print_develop_print") else { return }

        let engine = MetalEngine.shared
        let w = inTex.width
        let h = inTex.height
        let scratchFmt: MTLPixelFormat = (w * h > 4_000_000) ? .rgba16Float : .rgba32Float
        guard let texLog = engine.borrowPrivateTexture(width: w, height: h, format: scratchFmt, commandBuffer: cmd),
              let texDensity = engine.borrowPrivateTexture(width: w, height: h, format: scratchFmt, commandBuffer: cmd) else { return }

        // Pass 1: Inset + 场景宽容度映射 + 对数特征密度
        if let enc = cmd.makeComputeCommandEncoder() {
            var eu = expData.withUnsafeBytes { $0.load(as: MetalShaders.FilmPrintExposeUniforms.self) }
            enc.setComputePipelineState(pExpose)
            enc.setTexture(inTex, index: 0)
            enc.setTexture(texLog, index: 1)
            enc.setTexture(texDensity, index: 2)
            enc.setBytes(&eu, length: MemoryLayout<MetalShaders.FilmPrintExposeUniforms>.stride, index: 0)
            MetalEngine.dispatch2D(enc, pipeline: pExpose, width: w, height: h)
            enc.endEncoding()
        }

        // Pass 2: 仅当 DIR 或邻接反差启用时执行 1D 可分离高斯扩散
        var du = devData.withUnsafeBytes { $0.load(as: MetalShaders.FilmPrintDevelopUniforms.self) }
        var texDiffused: MTLTexture = texDensity
        if abs(du.dirParams.x) > 1e-4 || abs(du.dirParams.y) > 1e-4 {
            let sigma = (arguments?["dirSigma"] as? NSNumber)?.floatValue ?? 2.0
            let radius = Int32(min(max((arguments?["dirRadius"] as? NSNumber)?.intValue ?? 5, 1), 14))
            if let texBlurTmp = engine.borrowPrivateTexture(width: w, height: h, format: .rgba16Float, commandBuffer: cmd),
               let texBlurOut = engine.borrowPrivateTexture(width: w, height: h, format: .rgba16Float, commandBuffer: cmd),
               let pBlurH = engine.pipeline("film_print_blur_h"),
               let pBlurV = engine.pipeline("film_print_blur_v"),
               let enc = cmd.makeComputeCommandEncoder() {
                var bu = MetalShaders.FilmPrintBlurUniforms(sigma: sigma, radius: radius)
                enc.setComputePipelineState(pBlurH)
                enc.setTexture(texDensity, index: 0)
                enc.setTexture(texBlurTmp, index: 1)
                enc.setBytes(&bu, length: MemoryLayout<MetalShaders.FilmPrintBlurUniforms>.stride, index: 0)
                MetalEngine.dispatch2D(enc, pipeline: pBlurH, width: w, height: h)

                enc.setComputePipelineState(pBlurV)
                enc.setTexture(texBlurTmp, index: 0)
                enc.setTexture(texBlurOut, index: 1)
                enc.setBytes(&bu, length: MemoryLayout<MetalShaders.FilmPrintBlurUniforms>.stride, index: 0)
                MetalEngine.dispatch2D(enc, pipeline: pBlurV, width: w, height: h)
                enc.endEncoding()
                texDiffused = texBlurOut
            }
        }

        // Pass 3: DIR 抑制 + 放大机滤色/预闪 + 相纸显影 + Beer-Lambert + Outset + OKLCH 色域压缩
        if let enc = cmd.makeComputeCommandEncoder() {
            let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
            du.offsetX = ox
            du.offsetY = oy
            enc.setComputePipelineState(pDevelop)
            enc.setTexture(inTex, index: 0)
            enc.setTexture(texLog, index: 1)
            enc.setTexture(texDensity, index: 2)
            enc.setTexture(texDiffused, index: 3)
            enc.setTexture(outTex, index: 4)
            enc.setBytes(&du, length: MemoryLayout<MetalShaders.FilmPrintDevelopUniforms>.stride, index: 0)
            MetalEngine.dispatch2D(enc, pipeline: pDevelop, width: outTex.width, height: outTex.height)
            enc.endEncoding()
        }
    }

    static func apply(_ image: CIImage, profile: FilmPrintProfile, strength: Double = 1.0, refScale: CGFloat = 1.0) -> CIImage {
        let e = image.extent
        let s = min(max(strength, 0), 1)
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite, s > 0.001 else { return image }

        let (inR0, inR1, inR2) = FilmPrintProfile.insetRows(alpha: profile.insetAmount)
        let (outR0, outR1, outR2) = FilmPrintProfile.inverseInsetRows(alpha: profile.insetAmount * profile.outsetRetention)

        let gamma4 = SIMD4<Float>(Float(profile.filmGamma.x), Float(profile.filmGamma.y), Float(profile.filmGamma.z), 0)
        let toe4 = SIMD4<Float>(Float(profile.filmToe.x), Float(profile.filmToe.y), Float(profile.filmToe.z), 0)
        let shoulder4 = SIMD4<Float>(Float(profile.filmShoulder.x), Float(profile.filmShoulder.y), Float(profile.filmShoulder.z), 0)

        let expU = MetalShaders.FilmPrintExposeUniforms(
            insetRow0: inR0, insetRow1: inR1, insetRow2: inR2,
            exposureAndLatitude: SIMD4<Float>(
                Float(profile.exposureEV),
                Float(profile.highlightHeadroomStops),
                Float(profile.shadowFloorStops),
                Float(profile.latitudeKnee)
            ),
            filmGamma: gamma4,
            filmToe: toe4,
            filmShoulder: shoulder4
        )

        let rRG = Float(max(profile.dirRedFromGB.x, 0)), rRB = Float(max(profile.dirRedFromGB.y, 0))
        let gGR = Float(max(profile.dirGreenFromRB.x, 0)), gGB = Float(max(profile.dirGreenFromRB.y, 0))
        let bBR = Float(max(profile.dirBlueFromRG.x, 0)), bBG = Float(max(profile.dirBlueFromRG.y, 0))

        let devU = MetalShaders.FilmPrintDevelopUniforms(
            filmGamma: gamma4,
            filmToe: toe4,
            filmShoulder: shoulder4,
            dirParams: SIMD4<Float>(
                Float(profile.dirAmount),
                Float(profile.dirEdgeAmount),
                Float(min(max(profile.dirSpatialMix, 0), 1)),
                0
            ),
            dirRow0: SIMD4<Float>(0, rRG, rRB, rRG + rRB),
            dirRow1: SIMD4<Float>(gGR, 0, gGB, gGR + gGB),
            dirRow2: SIMD4<Float>(bBR, bBG, 0, bBR + bBG),
            printTone: SIMD4<Float>(
                Float(profile.printContrast),
                Float(profile.printExposure),
                Float(profile.subtractiveSat),
                Float(min(max(profile.gamutCompress, 0), 1))
            ),
            printerOffset: SIMD4<Float>(
                Float(profile.printerOffsetEV.x),
                Float(profile.printerOffsetEV.y),
                Float(profile.printerOffsetEV.z),
                Float(s)
            ),
            preFlash: SIMD4<Float>(
                Float(max(profile.preFlashLinear.x, 0)),
                Float(max(profile.preFlashLinear.y, 0)),
                Float(max(profile.preFlashLinear.z, 0)),
                Float(min(max(profile.outputLumaKnee, 0.5), 0.999))
            ),
            paperToe: SIMD4<Float>(Float(profile.paperToe.x), Float(profile.paperToe.y), Float(profile.paperToe.z), 0),
            paperShoulder: SIMD4<Float>(Float(profile.paperShoulder.x), Float(profile.paperShoulder.y), Float(profile.paperShoulder.z), 0),
            outsetRow0: outR0, outsetRow1: outR1, outsetRow2: outR2,
            offsetX: 0, offsetY: 0, pad0: 0, pad1: 0
        )

        let dirActive = abs(profile.dirAmount) > 1e-4 || abs(profile.dirEdgeAmount) > 1e-4
        let sigma = dirActive ? max(0.8, profile.dirSigmaPx * Double(max(refScale, 0.5))) : 0
        let radius = dirActive ? min(14, max(2, Int(ceil(sigma * 2.5)))) : 0

        let expData = withUnsafeBytes(of: expU) { Data($0) }
        let devData = withUnsafeBytes(of: devU) { Data($0) }
        let args: [String: Any] = [
            "exposeUniforms": expData,
            "developUniforms": devData,
            "dirSigma": NSNumber(value: sigma),
            "dirRadius": NSNumber(value: radius),
            "extent": MetalEngine.extentArgs(e)
        ]
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: args)) ?? image
    }
}

final class MetalPreLUTShaperKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let pso = MetalEngine.shared.pipeline("pre_lut_shaper"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = MetalShaders.PreLUTShaperUniforms(offsetX: ox, offsetY: oy)
        enc.setComputePipelineState(pso)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.PreLUTShaperUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pso, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(_ image: CIImage) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        return (try? apply(withExtent: e, inputs: [image], arguments: nil)) ?? image
    }
}

// MARK: - 16. 场景参考 OpenDRT 显示渲染变换
final class MetalOpenDRTKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAf }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAf }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect { outputRect }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let input = inputs?.first,
              let inTex = input.metalTexture,
              let outTex = output.metalTexture,
              let cmd = output.metalCommandBuffer,
              let uData = arguments?["uniforms"] as? Data,
              let pso = MetalEngine.shared.pipeline("opendrt_display_transform"),
              let enc = cmd.makeComputeCommandEncoder() else { return }

        let (ox, oy) = MetalEngine.textureOffset(inputRegion: input.region, outputRegion: output.region)
        var u = uData.withUnsafeBytes { $0.load(as: MetalShaders.OpenDRTUniforms.self) }
        u.offsetX = ox
        u.offsetY = oy
        enc.setComputePipelineState(pso)
        enc.setTexture(inTex, index: 0)
        enc.setTexture(outTex, index: 1)
        enc.setBytes(&u, length: MemoryLayout<MetalShaders.OpenDRTUniforms>.stride, index: 0)
        MetalEngine.dispatch2D(enc, pipeline: pso, width: outTex.width, height: outTex.height)
        enc.endEncoding()
    }

    static func apply(
        _ image: CIImage,
        params p: EditParams,
        targetPeakNits: Double = 100.0,
        inputSpace: Int32 = 0,
        allowEDR: Bool? = nil
    ) -> CIImage {
        let e = image.extent
        guard MetalEngine.shared.isAvailable, !e.isEmpty, !e.isInfinite else { return image }
        let peak = Float(min(max(targetPeakNits, 100.0), 4000.0))
        let edrMode: Int32 = (allowEDR ?? (peak > 105.0)) ? 1 : 0
        let u = MetalShaders.OpenDRTUniforms(
            targetPeakNits: peak,
            contrast: Float(min(max(p.drtContrast, -50.0), 50.0)),
            flare: Float(min(max(p.drtFlare, 0.0), 100.0)),
            highlightDesat: Float(min(max(p.drtHighlightDesat, 0.0), 100.0)),
            lookMode: p.drtLook.shaderIndex,
            inputSpace: inputSpace,
            outputMode: edrMode,
            offsetX: 0,
            offsetY: 0
        )
        let data = withUnsafeBytes(of: u) { Data($0) }
        return (try? apply(withExtent: e, inputs: [image.cropped(to: e)], arguments: ["uniforms": data])) ?? image
    }
}
