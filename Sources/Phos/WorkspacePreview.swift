import AppKit
import CoreImage
import CryptoKit

/// Every displayed result carries its own geometry and all of its related pixels.
enum PreviewPurpose: String, Codable, Sendable { case edited, cropReference, beforeOriginal, beforeGeometry }
struct PreviewFrameKey: Equatable, Sendable {
    let photoID: UUID
    let revision: UInt64
    let purpose: PreviewPurpose
    let paramsFingerprint: String
}
struct PreviewFrame: @unchecked Sendable {
    typealias Histogram = (r: [Int], g: [Int], b: [Int], l: [Int])
    let key: PreviewFrameKey
    let image: CGImage
    let mask: CGImage?
    let maskID: UUID?
    let histogram: Histogram
    /// Core Image coordinates, including the actual origin after geometry/crop.
    let renderExtent: CGRect
    let editedExtent: CGRect
    let proxyScale: CGFloat
    let fullResolution: Bool
    let metalImage: CIImage?
    let isInteractiveDraft: Bool
    var bitmapSize: CGSize { CGSize(width: image.width, height: image.height) }

    init(key: PreviewFrameKey, image: CGImage, mask: CGImage?, maskID: UUID?,
         histogram: Histogram, renderExtent: CGRect, editedExtent: CGRect,
         proxyScale: CGFloat, fullResolution: Bool, metalImage: CIImage? = nil,
         isInteractiveDraft: Bool = false) {
        self.key = key
        self.image = image
        self.mask = mask
        self.maskID = maskID
        self.histogram = histogram
        self.renderExtent = renderExtent
        self.editedExtent = editedExtent
        self.proxyScale = proxyScale
        self.fullResolution = fullResolution
        self.metalImage = metalImage
        self.isInteractiveDraft = isInteractiveDraft
    }
    static func fingerprint(_ params: EditParams) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: (try? encoder.encode(params)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
}

/// A view transform maps only this output frame. It never pretends to invert perspective.
struct DisplayTransform {
    let outputExtent: CGRect
    let bitmapSize: CGSize
    let imageRect: CGRect
    let backingScale: CGFloat
    init(frame: PreviewFrame, imageRect: CGRect, backingScale: CGFloat = 1) {
        outputExtent = frame.editedExtent; bitmapSize = frame.bitmapSize
        self.imageRect = imageRect; self.backingScale = max(backingScale, 1)
    }
    init(outputExtent: CGRect, bitmapSize: CGSize, imageRect: CGRect, backingScale: CGFloat = 1) {
        self.outputExtent = outputExtent; self.bitmapSize = bitmapSize
        self.imageRect = imageRect; self.backingScale = max(backingScale, 1)
    }
    func normalizedPoint(_ point: CGPoint, requireInside: Bool = true) -> CGPoint? {
        guard imageRect.width > 0, imageRect.height > 0,
              !requireInside || imageRect.contains(point) else { return nil }
        return CGPoint(x: (point.x - imageRect.minX) / imageRect.width,
                       y: 1 - (point.y - imageRect.minY) / imageRect.height)
    }
    func outputPoint(_ point: CGPoint) -> CGPoint? {
        guard let n = normalizedPoint(point) else { return nil }
        return CGPoint(x: outputExtent.minX + n.x * outputExtent.width,
                       y: outputExtent.minY + n.y * outputExtent.height)
    }
    func viewPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + (point.x - outputExtent.minX) / outputExtent.width * imageRect.width,
                y: imageRect.maxY - (point.y - outputExtent.minY) / outputExtent.height * imageRect.height)
    }
    var screenPixelsPerEditedPixel: CGFloat { imageRect.width * backingScale / max(outputExtent.width, 1) }
    static func rect(bitmap: CGSize, in viewport: CGRect, fill: Bool) -> CGRect {
        guard bitmap.width > 0, bitmap.height > 0, viewport.width > 0, viewport.height > 0 else { return .zero }
        let x = viewport.width / bitmap.width, y = viewport.height / bitmap.height
        let factor = fill ? max(x, y) : min(x, y)
        let size = CGSize(width: bitmap.width * factor, height: bitmap.height * factor)
        return CGRect(x: viewport.midX - size.width / 2, y: viewport.midY - size.height / 2,
                      width: size.width, height: size.height)
    }
}

/// Counters describe real work, rather than counting view updates as renders.
final class WorkspaceWorkMetrics: @unchecked Sendable {
    private let lock = NSLock()
    private var values = ["select": 0, "decode": 0, "render": 0, "before": 0, "thumbnail": 0, "sidecarWrite": 0, "staleFrameRejected": 0]
    func increment(_ key: String) { lock.lock(); values[key, default: 0] += 1; lock.unlock() }
    var snapshot: [String: Int] { lock.lock(); defer { lock.unlock() }; return values }
}

/// macOS 上 `CADisplayLink` 只接受 Objective-C 目标/选择器，需要一个代理对象转发回调。
private final class DisplayLinkProxy: NSObject {
    private let onFrame: () -> Void
    init(onFrame: @escaping () -> Void) { self.onFrame = onFrame }
    @objc func handle(_ link: CADisplayLink) { onFrame() }
}

/// 帧率采样器：把「顺滑」变成可测量的数字，而不是主观感受。
///
/// 用 `CADisplayLink` 统计真实显示刷新帧间隔，产出平均 FPS 与掉帧数。
/// 交互动画（悬停、选中、形变）是否达到 Apple 水准，最终要落到这个数字上。
///
/// 线程安全：`CADisplayLink` 回调在主线程，采样写入走锁，读取可从任意线程。
@MainActor
final class WorkspaceFrameMonitor {
    private var link: CADisplayLink?
    /// macOS 上 `CADisplayLink` 需要一个 Objective-C 代理对象来接收回调。
    private var proxy: DisplayLinkProxy?
    /// 逐帧间隔（秒），而不是时间戳 —— 平均 FPS = 帧数 / 总时长。
    private var deltas: [CFTimeInterval] = []
    private var lastTimestamp: CFTimeInterval?
    private var droppedFrames = 0
    private var totalFrames = 0

    /// 是否正在采样。
    private(set) var isRunning = false

    /// 开始采样。重复调用会先停止上一次。
    func start() {
        stop()
        deltas.removeAll(keepingCapacity: true)
        lastTimestamp = nil
        droppedFrames = 0
        totalFrames = 0
        let proxy = DisplayLinkProxy { [weak self] in self?.tick() }
        // macOS 的 CADisplayLink 只能从 NSView/NSWindow/NSScreen 取得。
        let link = NSScreen.main?.displayLink(target: proxy, selector: #selector(DisplayLinkProxy.handle(_:)))
        guard let link else { return }
        link.add(to: .main, forMode: .common)
        self.link = link
        self.proxy = proxy
        isRunning = true
    }

    /// 停止采样并返回结果。
    @discardableResult
    func stop() -> WorkspaceFrameSample {
        link?.invalidate()
        link = nil
        proxy = nil
        isRunning = false
        return sample()
    }

    /// 当前累计结果（可随时读取）。
    func sample() -> WorkspaceFrameSample {
        guard !deltas.isEmpty else { return WorkspaceFrameSample(averageFPS: 0, droppedFrames: droppedFrames, totalFrames: totalFrames) }
        let total = deltas.reduce(0, +)
        let average = total > 0 ? Double(deltas.count) / total : 0
        return WorkspaceFrameSample(averageFPS: average, droppedFrames: droppedFrames, totalFrames: totalFrames)
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        defer { lastTimestamp = now }
        guard let last = lastTimestamp else { return }
        let delta = now - last
        guard delta > 0 else { return }
        deltas.append(delta)
        totalFrames += 1
        if delta > WorkspaceMotion.droppedFrameThreshold { droppedFrames += 1 }
        // 只保留最近约 3 秒，避免长时间运行时内存增长。
        if deltas.count > 240 { deltas.removeFirst(deltas.count - 240) }
    }
}

/// 一段采样区间的帧率结果。
struct WorkspaceFrameSample: Equatable {
    /// 平均帧率（帧/秒）。无采样时为 0。
    var averageFPS: Double
    /// 掉帧数（帧间隔超过 50Hz 阈值）。
    var droppedFrames: Int
    /// 总帧数。
    var totalFrames: Int

    /// 掉帧率（0...1）。
    var droppedRatio: Double {
        guard totalFrames > 0 else { return 0 }
        return Double(droppedFrames) / Double(totalFrames)
    }

    /// 是否达到 60fps 体验（平均 ≥ 55fps 且掉帧率 < 2%）。
    var isSmooth: Bool { averageFPS >= 55 && droppedRatio < 0.02 }

    /// 人类可读的摘要。
    var summary: String {
        guard totalFrames > 0 else { return "FPS 无采样" }
        return String(format: "FPS %.1f，掉帧 %d/%d（%.1f%%）", averageFPS, droppedFrames, totalFrames, droppedRatio * 100)
    }
}
