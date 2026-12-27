import Accelerate
import AppKit
import QuartzCore

/// 停靠切换前截取的浏览器内容快照及其极速模糊版本，用于在收圆阶段无缝虚化过渡。
@MainActor
final class WorkspaceDockSnapshot {
    let sharp: NSImage
    let blurred: NSImage
    let sourceSize: CGSize

    private init(sharp: NSImage, blurred: NSImage, sourceSize: CGSize) {
        self.sharp = sharp
        self.blurred = blurred
        self.sourceSize = sourceSize
    }

    static func capture(from view: NSView) -> WorkspaceDockSnapshot? {
        guard view.bounds.width >= 2, view.bounds.height >= 2,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let sharpCG = rep.cgImage else { return nil }
        let blurredCG = fastBlur(sharpCG) ?? sharpCG
        return WorkspaceDockSnapshot(
            sharp: NSImage(cgImage: sharpCG, size: view.bounds.size),
            blurred: NSImage(cgImage: blurredCG, size: view.bounds.size),
            sourceSize: view.bounds.size
        )
    }

    private static func fastBlur(_ src: CGImage) -> CGImage? {
        let dw = max(4, src.width / 4)
        let dh = max(4, src.height / 4)
        let bytesPerRow = dw * 4
        var bufA = [UInt8](repeating: 0, count: bytesPerRow * dh)
        var bufB = [UInt8](repeating: 0, count: bytesPerRow * dh)
        let cs = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        let drew = bufA.withUnsafeMutableBytes { ptrA -> Bool in
            guard let baseA = ptrA.baseAddress,
                  let ctx = CGContext(
                      data: baseA,
                      width: dw,
                      height: dh,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: cs,
                      bitmapInfo: bitmapInfo
                  ) else {
                return false
            }
            ctx.interpolationQuality = .medium
            ctx.draw(src, in: CGRect(x: 0, y: 0, width: dw, height: dh))
            return true
        }
        guard drew else { return nil }

        let kernel: UInt32 = 9
        bufA.withUnsafeMutableBytes { ptrA in
            bufB.withUnsafeMutableBytes { ptrB in
                guard let baseA = ptrA.baseAddress, let baseB = ptrB.baseAddress else { return }
                var vA = vImage_Buffer(data: baseA, height: vImagePixelCount(dh), width: vImagePixelCount(dw), rowBytes: bytesPerRow)
                var vB = vImage_Buffer(data: baseB, height: vImagePixelCount(dh), width: vImagePixelCount(dw), rowBytes: bytesPerRow)
                vImageTentConvolve_ARGB8888(&vA, &vB, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend))
                vImageTentConvolve_ARGB8888(&vB, &vA, nil, 0, 0, kernel, kernel, nil, vImage_Flags(kvImageEdgeExtend))
            }
        }

        return bufA.withUnsafeMutableBytes { ptrA -> CGImage? in
            guard let baseA = ptrA.baseAddress,
                  let outCtx = CGContext(
                      data: baseA,
                      width: dw,
                      height: dh,
                      bitsPerComponent: 8,
                      bytesPerRow: bytesPerRow,
                      space: cs,
                      bitmapInfo: bitmapInfo
                  ) else {
                return nil
            }
            return outCtx.makeImage()
        }
    }
}

/// 方案 A 横竖停靠切换（左下角虚化收圆 → 液态展开）关键帧采样状态（基于 isFlipped = true 坐标系）。
struct DockTransitionPose: Equatable {
    let frame: CGRect
    let cornerRadius: CGFloat
    let morphAlpha: CGFloat
    let realSlotAlpha: CGFloat
    let sharpSnapshotAlpha: CGFloat
    let blurredSnapshotAlpha: CGFloat
    let snapshotScale: CGFloat
    let hubIconAlpha: CGFloat
    let hubIconScale: CGFloat
}

enum DockTransitionMath {
    static let duration: CFTimeInterval = 0.34
    static let collapseEnd: CGFloat = 0.44
    static let holdEnd: CGFloat = 0.52
    static let revealStart: CGFloat = 0.72
    static let baseCornerRadius: CGFloat = 13
    static let targetOrbDiameter: CGFloat = 72

    static func sample(
        progress rawP: CGFloat,
        from: CGRect,
        to: CGRect
    ) -> DockTransitionPose {
        let p = min(max(rawP, 0), 1)
        let blX = to.minX
        let blY = to.maxY
        let orbSize = max(24, min(targetOrbDiameter, min(from.width, from.height, to.width, to.height)))
        let orbRadius = orbSize * 0.5

        let frame: CGRect
        let cornerRadius: CGFloat

        if p <= collapseEnd {
            let t = p / collapseEnd
            let u = easeInOut(t)
            let curW = lerp(from.width, orbSize, u)
            let curH = lerp(from.height, orbSize, u)
            frame = CGRect(x: blX, y: blY - curH, width: curW, height: curH)
            cornerRadius = min(min(curW, curH) * 0.5, lerp(baseCornerRadius, orbRadius, u))
        } else if p <= holdEnd {
            let t = (p - collapseEnd) / (holdEnd - collapseEnd)
            let pulse = 1 - 0.08 * sin(.pi * t)
            let d = orbSize * pulse
            let cx = blX + orbSize * 0.5
            let cy = blY - orbSize * 0.5
            frame = CGRect(x: cx - d * 0.5, y: cy - d * 0.5, width: d, height: d)
            cornerRadius = d * 0.5
        } else {
            let t = (p - holdEnd) / (1 - holdEnd)
            let u = easeOut(t)
            let curW = lerp(orbSize, to.width, u)
            let curH = lerp(orbSize, to.height, u)
            frame = CGRect(x: blX, y: blY - curH, width: curW, height: curH)
            cornerRadius = min(min(curW, curH) * 0.5, lerp(orbRadius, baseCornerRadius, u))
        }

        let sharpSnapshotAlpha: CGFloat = p < 0.22 ? 1 - easeInOut(p / 0.22) : 0
        let blurredSnapshotAlpha: CGFloat
        if p < 0.18 {
            blurredSnapshotAlpha = easeOut(p / 0.18) * 0.90
        } else if p < collapseEnd {
            blurredSnapshotAlpha = (1 - easeInOut((p - 0.18) / (collapseEnd - 0.18))) * 0.90
        } else {
            blurredSnapshotAlpha = 0
        }
        let snapshotScale = lerp(1.0, 0.78, easeInOut(min(1, p / collapseEnd)))

        let hubIconAlpha: CGFloat
        if p <= 0.24 || p >= 0.74 {
            hubIconAlpha = 0
        } else if p < collapseEnd {
            hubIconAlpha = easeInOut((p - 0.24) / (collapseEnd - 0.24)) * 0.80
        } else if p <= holdEnd {
            hubIconAlpha = 0.80
        } else {
            hubIconAlpha = (1 - easeInOut((p - holdEnd) / (0.74 - holdEnd))) * 0.80
        }
        let pulseFactor: CGFloat = (p > collapseEnd && p <= holdEnd)
            ? (1 - 0.08 * sin(.pi * ((p - collapseEnd) / (holdEnd - collapseEnd))))
            : 1
        let hubIconScale = (0.78 + 0.24 * (hubIconAlpha / 0.80)) * pulseFactor

        let morphAlpha: CGFloat
        let realSlotAlpha: CGFloat
        if p < revealStart {
            morphAlpha = 1
            realSlotAlpha = 0
        } else {
            let k = (p - revealStart) / (1 - revealStart)
            realSlotAlpha = easeOut(k)
            morphAlpha = 1 - easeInOut(k)
        }

        return DockTransitionPose(
            frame: frame,
            cornerRadius: cornerRadius,
            morphAlpha: morphAlpha,
            realSlotAlpha: realSlotAlpha,
            sharpSnapshotAlpha: sharpSnapshotAlpha,
            blurredSnapshotAlpha: blurredSnapshotAlpha,
            snapshotScale: snapshotScale,
            hubIconAlpha: hubIconAlpha,
            hubIconScale: hubIconScale
        )
    }

    private static func lerp(_ a: CGFloat, _ b: CGFloat, _ t: CGFloat) -> CGFloat {
        a + (b - a) * t
    }

    private static func easeInOut(_ t: CGFloat) -> CGFloat {
        let x = min(max(t, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) * 0.5
    }

    private static func easeOut(_ t: CGFloat) -> CGFloat {
        let x = min(max(t, 0), 1)
        return 1 - pow(1 - x, 3)
    }
}

@MainActor
private final class FlippedOverlayContentView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 在停靠切换瞬间替代真实浏览器面板完成 120Hz 虚化收圆与液态展开形变，不触碰中央画布区域。
@MainActor
final class WorkspaceDockTransitionOverlay: NSView {
    private let fromRect: CGRect
    private let toRect: CGRect
    private let snapshot: WorkspaceDockSnapshot?
    private weak var targetSlot: WorkspaceSurfaceSlot?
    private let onFinished: () -> Void

    private let glassContainer = FlippedOverlayContentView()
    private let backingContent = FlippedOverlayContentView()
    private let glassSurface: NSView
    private let sharpSnapshotView: NSImageView?
    private let blurredSnapshotView: NSImageView?
    private let hubIconView = NSImageView()

    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval?
    private var finished = false
    /// 「减少动态效果」降级：跳过形变中间帧，直接落到终值。
    private var motionReduced = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init(
        rootBounds: CGRect,
        from: CGRect,
        to: CGRect,
        snapshot: WorkspaceDockSnapshot?,
        environment: WorkspaceEnvironment,
        targetSlot: WorkspaceSurfaceSlot,
        onFinished: @escaping () -> Void
    ) {
        self.fromRect = from
        self.toRect = to
        self.snapshot = snapshot
        self.targetSlot = targetSlot
        self.onFinished = onFinished
        self.motionReduced = environment.accessibility.reduceMotion

        backingContent.wantsLayer = true
        backingContent.layer?.cornerRadius = DockTransitionMath.baseCornerRadius
        backingContent.layer?.masksToBounds = true
        backingContent.frame = CGRect(origin: .zero, size: from.size)

        if let snapshot {
            let sharpView = NSImageView(frame: CGRect(origin: .zero, size: from.size))
            sharpView.image = snapshot.sharp
            sharpView.imageScaling = .scaleAxesIndependently
            sharpView.alphaValue = 1
            backingContent.addSubview(sharpView)

            let blurredView = NSImageView(frame: CGRect(origin: .zero, size: from.size))
            blurredView.image = snapshot.blurred
            blurredView.imageScaling = .scaleAxesIndependently
            blurredView.alphaValue = 0
            backingContent.addSubview(blurredView)

            self.sharpSnapshotView = sharpView
            self.blurredSnapshotView = blurredView
        } else {
            self.sharpSnapshotView = nil
            self.blurredSnapshotView = nil
        }

        hubIconView.image = NSImage(systemSymbolName: "rectangle.2.swap", accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        hubIconView.imageScaling = .scaleProportionallyUpOrDown
        hubIconView.contentTintColor = .secondaryLabelColor
        hubIconView.alphaValue = 0
        backingContent.addSubview(hubIconView)

        self.glassSurface = WorkspaceGlassSurface.make(
            content: backingContent,
            radius: DockTransitionMath.baseCornerRadius,
            mode: .native,
            accessibility: environment.accessibility,
            disableNativeGlass: environment.disableNativeGlass,
            tint: .rfDynamic(light: NSColor(white: 1, alpha: 0.26), dark: NSColor(white: 0.04, alpha: 0.28))
        )

        super.init(frame: rootBounds)
        wantsLayer = true
        autoresizingMask = [.width, .height]

        glassContainer.wantsLayer = true
        glassContainer.layer?.cornerRadius = DockTransitionMath.baseCornerRadius
        glassContainer.layer?.masksToBounds = true
        glassContainer.frame = from

        glassSurface.frame = CGRect(origin: .zero, size: from.size)
        glassContainer.addSubview(glassSurface)
        addSubview(glassContainer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func start() {
        guard !finished else { return }
        // 减少动态效果：跳过形变中间帧，直接落到终值（Apple 官方行为是关闭而非减弱）。
        if motionReduced {
            apply(pose: DockTransitionMath.sample(progress: 1, from: fromRect, to: toRect))
            finished = true
            if let slot = targetSlot {
                slot.alphaValue = slot.displayed ? 1 : 0
            }
            removeFromSuperview()
            onFinished()
            return
        }
        apply(pose: DockTransitionMath.sample(progress: 0, from: fromRect, to: toRect))
        let link = displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func cancel() {
        guard !finished else { return }
        finished = true
        displayLink?.invalidate()
        displayLink = nil
        if let slot = targetSlot {
            slot.alphaValue = slot.displayed ? 1 : 0
        }
        removeFromSuperview()
    }

    override func removeFromSuperview() {
        if !finished {
            finished = true
            displayLink?.invalidate()
            displayLink = nil
            if let slot = targetSlot {
                slot.alphaValue = slot.displayed ? 1 : 0
            }
        }
        super.removeFromSuperview()
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard !finished else { return }
        let now = link.timestamp
        if startTime == nil { startTime = now }
        let elapsed = max(0, now - (startTime ?? now))
        let progress = min(1, CGFloat(elapsed / DockTransitionMath.duration))
        let pose = DockTransitionMath.sample(progress: progress, from: fromRect, to: toRect)
        apply(pose: pose)

        if progress >= 1 {
            finished = true
            displayLink?.invalidate()
            displayLink = nil
            if let slot = targetSlot {
                slot.alphaValue = slot.displayed ? 1 : 0
            }
            removeFromSuperview()
            onFinished()
        }
    }

    private func apply(pose: DockTransitionPose) {
        let localBounds = CGRect(origin: .zero, size: pose.frame.size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        glassContainer.frame = pose.frame
        glassSurface.frame = localBounds
        backingContent.frame = localBounds

        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), let glass = glassSurface as? NSGlassEffectView {
            glass.cornerRadius = pose.cornerRadius
        } else {
            glassSurface.layer?.cornerRadius = pose.cornerRadius
        }
        #else
        glassSurface.layer?.cornerRadius = pose.cornerRadius
        #endif
        glassContainer.layer?.cornerRadius = pose.cornerRadius
        glassContainer.layer?.masksToBounds = true
        backingContent.layer?.cornerRadius = pose.cornerRadius
        backingContent.layer?.masksToBounds = true

        if snapshot != nil {
            let scaledW = fromRect.width * pose.snapshotScale
            let scaledH = fromRect.height * pose.snapshotScale
            let snapFrame = CGRect(x: 0, y: pose.frame.height - scaledH, width: scaledW, height: scaledH)
            sharpSnapshotView?.frame = snapFrame
            sharpSnapshotView?.alphaValue = pose.sharpSnapshotAlpha
            blurredSnapshotView?.frame = snapFrame
            blurredSnapshotView?.alphaValue = pose.blurredSnapshotAlpha
        }

        let iconSize = 24 * pose.hubIconScale
        hubIconView.frame = CGRect(
            x: (pose.frame.width - iconSize) * 0.5,
            y: (pose.frame.height - iconSize) * 0.5,
            width: iconSize,
            height: iconSize
        )
        hubIconView.alphaValue = pose.hubIconAlpha

        glassContainer.alphaValue = pose.morphAlpha
        glassSurface.layoutSubtreeIfNeeded()

        if let slot = targetSlot, slot.displayed {
            slot.alphaValue = pose.realSlotAlpha
        }

        CATransaction.commit()
    }
}
