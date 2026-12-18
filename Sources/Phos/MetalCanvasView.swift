import SwiftUI
import MetalKit
import CoreImage
import QuartzCore

/// HDR / 广色域 (RGBA16Float + Extended Linear Display P3 + EDR) 视口级实时画布视图。
/// 始终按视口尺寸分配 Metal Drawable（1:1 放大也不爆显存），底层保留 `CGImage` 兜底渲染。
struct MetalCanvasView: View {
    let metalImage: CIImage?
    let fallbackCG: CGImage
    let viewportSize: CGSize
    let imageRect: CGRect
    let edrEnabled: Bool
    let clippingWarning: Bool
    var placeholderMonochrome: Bool = false
    var isActive: Bool = true

    @State private var hasPresentedFirstFrame = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            if MetalEngine.shared.isAvailable,
               viewportSize.width > 1, viewportSize.height > 1,
               imageRect.width > 1, imageRect.height > 1 {
                if !hasPresentedFirstFrame {
                    Image(decorative: fallbackCG, scale: 1)
                        .resizable()
                        .frame(width: imageRect.width, height: imageRect.height)
                        .position(x: imageRect.midX, y: imageRect.midY)
                        .allowsHitTesting(false)
                }
                MetalCanvasRepresentable(
                    ciImage: metalImage,
                    fallbackCG: fallbackCG,
                    viewportSize: viewportSize,
                    imageRect: imageRect,
                    edrEnabled: edrEnabled,
                    clippingWarning: clippingWarning,
                    placeholderMonochrome: placeholderMonochrome,
                    isActive: isActive,
                    onFirstFrame: {
                        if !hasPresentedFirstFrame {
                            hasPresentedFirstFrame = true
                        }
                    }
                )
                .frame(width: viewportSize.width, height: viewportSize.height)
                .allowsHitTesting(false)
            } else {
                Image(decorative: fallbackCG, scale: 1)
                    .resizable()
                    .frame(width: imageRect.width, height: imageRect.height)
                    .position(x: imageRect.midX, y: imageRect.midY)
            }
        }
        .frame(width: viewportSize.width, height: viewportSize.height, alignment: .topLeading)
        .clipped()
    }
}

private struct MetalCanvasRepresentable: NSViewRepresentable {
    let ciImage: CIImage?
    let fallbackCG: CGImage
    let viewportSize: CGSize
    let imageRect: CGRect
    let edrEnabled: Bool
    let clippingWarning: Bool
    let placeholderMonochrome: Bool
    let isActive: Bool
    let onFirstFrame: @MainActor () -> Void

    func makeNSView(context: Context) -> MetalCanvasMTKView {
        let view = MetalCanvasMTKView(frame: CGRect(origin: .zero, size: viewportSize), device: MetalEngine.shared.device)
        view.onFirstFrame = onFirstFrame
        view.configure(ciImage: ciImage, fallbackCG: fallbackCG, viewportSize: viewportSize, imageRect: imageRect,
                       edrEnabled: edrEnabled, clippingWarning: clippingWarning,
                       placeholderMonochrome: placeholderMonochrome, isActive: isActive)
        return view
    }

    func updateNSView(_ nsView: MetalCanvasMTKView, context: Context) {
        nsView.onFirstFrame = onFirstFrame
        nsView.configure(ciImage: ciImage, fallbackCG: fallbackCG, viewportSize: viewportSize, imageRect: imageRect,
                         edrEnabled: edrEnabled, clippingWarning: clippingWarning,
                         placeholderMonochrome: placeholderMonochrome, isActive: isActive)
    }
}

@MainActor
final class MetalCanvasMTKView: MTKView, MTKViewDelegate {
    private var currentImage: CIImage?
    private var fallbackCG: CGImage?
    private var placeholderMonochrome = false
    private var cachedFallbackKey: (id: ObjectIdentifier, monochrome: Bool)?
    private var cachedFallbackCI: CIImage?
    private var viewportSize: CGSize = .zero
    private var imageRect: CGRect = .zero
    private var edrEnabled = true
    private var clippingWarning = false
    private var isActive = true
    private var lastSignature = ""
    private var lastConfiguredEDR: Bool?
    private var didConfigureLayerColorSpace = false
    private var notifiedFirstFrame = false
    var onFirstFrame: (@MainActor () -> Void)?

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device ?? MetalEngine.shared.device)
        commonInit()
    }

    required init(coder: NSCoder) {
        super.init(coder: coder)
        self.device = MetalEngine.shared.device
        commonInit()
    }

    private func commonInit() {
        delegate = self
        colorPixelFormat = .rgba16Float
        colorspace = Engine.displayColorSpace
        framebufferOnly = false
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        wantsLayer = true
        layer?.isOpaque = false
        if let ml = layer as? CAMetalLayer {
            ml.wantsExtendedDynamicRangeContent = edrEnabled
            ml.colorspace = Engine.displayColorSpace
            ml.pixelFormat = .rgba16Float
            lastConfiguredEDR = edrEnabled
            didConfigureLayerColorSpace = true
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    static func makeFallbackCIImage(from cg: CGImage, monochrome: Bool) -> CIImage {
        let base = CIImage(cgImage: cg)
        if monochrome {
            return base.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.0])
        }
        return base
    }

    private func resolvedFallbackCIImage(for cg: CGImage, monochrome: Bool) -> CIImage {
        let id = ObjectIdentifier(cg)
        if let key = cachedFallbackKey, key.id == id, key.monochrome == monochrome, let cached = cachedFallbackCI {
            return cached
        }
        let created = Self.makeFallbackCIImage(from: cg, monochrome: monochrome)
        cachedFallbackKey = (id, monochrome)
        cachedFallbackCI = created
        return created
    }

    func configure(ciImage: CIImage?, fallbackCG: CGImage, viewportSize: CGSize, imageRect: CGRect,
                   edrEnabled: Bool, clippingWarning: Bool, placeholderMonochrome: Bool, isActive: Bool = true) {
        let becameActive = (!self.isActive && isActive)
        self.isActive = isActive
        let mediaKey: String
        let extW: Int
        let extH: Int
        if let ciImage {
            mediaKey = "ci:\(ObjectIdentifier(ciImage).hashValue)"
            extW = Int(ciImage.extent.width)
            extH = Int(ciImage.extent.height)
        } else {
            mediaKey = "cg:\(ObjectIdentifier(fallbackCG).hashValue):m\(placeholderMonochrome ? 1 : 0)"
            extW = fallbackCG.width
            extH = fallbackCG.height
        }
        let sig = "\(mediaKey)-\(extW)x\(extH)-\(Int(viewportSize.width.rounded()))x\(Int(viewportSize.height.rounded()))-\(String(format: "%.2f,%.2f,%.2f,%.2f", imageRect.minX, imageRect.minY, imageRect.width, imageRect.height))-\(edrEnabled)-\(clippingWarning)"
        guard sig != lastSignature || becameActive else { return }
        lastSignature = sig
        self.currentImage = ciImage
        self.fallbackCG = fallbackCG
        self.placeholderMonochrome = placeholderMonochrome
        self.viewportSize = viewportSize
        self.imageRect = imageRect
        self.edrEnabled = edrEnabled
        self.clippingWarning = clippingWarning
        if let ml = layer as? CAMetalLayer {
            if lastConfiguredEDR != edrEnabled {
                ml.wantsExtendedDynamicRangeContent = edrEnabled
                lastConfiguredEDR = edrEnabled
            }
            if !didConfigureLayerColorSpace {
                ml.colorspace = Engine.displayColorSpace
                didConfigureLayerColorSpace = true
            }
        }
        if isActive {
            needsDisplay = true
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        if isActive { needsDisplay = true }
    }

    func draw(in view: MTKView) {
        guard isActive else { return }
        let baseImg: CIImage
        if let ci = currentImage {
            baseImg = ci
        } else if let cg = fallbackCG {
            baseImg = resolvedFallbackCIImage(for: cg, monochrome: placeholderMonochrome)
        } else {
            return
        }
        var img = baseImg
        guard viewportSize.width > 1, viewportSize.height > 1,
              drawableSize.width > 1, drawableSize.height > 1,
              imageRect.width > 1, imageRect.height > 1,
              let drawable = currentDrawable,
              let cmd = MetalEngine.shared.commandQueue?.makeCommandBuffer() else { return }

        if clippingWarning && currentImage != nil {
            img = MetalClippingOverlayKernel.apply(img)
        }

        let ext = img.extent
        guard ext.width > 0, ext.height > 0 else { return }

        let scaleX = drawableSize.width / max(viewportSize.width, 1)
        let scaleY = drawableSize.height / max(viewportSize.height, 1)
        let destX = imageRect.minX * scaleX
        let destY = (viewportSize.height - imageRect.maxY) * scaleY
        let destW = imageRect.width * scaleX
        let destH = imageRect.height * scaleY

        let toOrigin = CGAffineTransform(translationX: -ext.minX, y: -ext.minY)
        let toScaled = CGAffineTransform(scaleX: destW / ext.width, y: destH / ext.height)
        let toDest = CGAffineTransform(translationX: destX, y: destY)
        let transformed = img.transformed(by: toOrigin.concatenating(toScaled).concatenating(toDest))

        let targetRect = CGRect(origin: .zero, size: drawableSize)
        let composed = transformed.composited(over: CIImage.clear.cropped(to: targetRect)).cropped(to: targetRect)

        let dest = CIRenderDestination(
            width: Int(drawableSize.width),
            height: Int(drawableSize.height),
            pixelFormat: .rgba16Float,
            commandBuffer: cmd
        ) {
            drawable.texture
        }
        dest.colorSpace = Engine.displayColorSpace
        dest.isFlipped = true
        dest.alphaMode = .premultiplied

        do {
            _ = try MetalEngine.shared.ciContext.startTask(
                toRender: composed,
                from: targetRect,
                to: dest,
                at: .zero
            )
            if !notifiedFirstFrame {
                notifiedFirstFrame = true
                let notify = onFirstFrame
                cmd.addCompletedHandler { _ in
                    Task { @MainActor in
                        notify?()
                    }
                }
            }
            cmd.present(drawable)
            cmd.commit()
        } catch {
            cmd.commit()
        }
    }
}
