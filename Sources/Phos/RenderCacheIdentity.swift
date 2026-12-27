import Foundation
import CoreImage
import CryptoKit

/// Exact values for the operations above the tone stack. Keep brush arrays by value
/// (copy-on-write), with no re-encoding on every slider drag or stage lookup.
struct RenderGeometry: Equatable, Encodable, Sendable {
    let rotation: Int
    let flipped: Bool
    let lens: LensCorrection?
    let automatic: Bool
    let vertical: Double
    let horizontal: Double
    let guides: [UprightGuide]
    let constrained: Bool
    let resolved: [CGPoint]?
    let crop: [Double]

    init(_ p: EditParams, includeCrop: Bool = true, resolvedAuto: Engine.ResolvedPerspective? = nil) {
        rotation = p.rotation
        flipped = p.flipped
        lens = p.lensCorrection
        automatic = p.perspectiveAuto
        vertical = p.perspectiveV
        horizontal = p.perspectiveH
        guides = p.uprightGuides
        constrained = p.uprightConstrainCrop
        resolved = resolvedAuto?.normalized.map { [$0.tl, $0.tr, $0.br, $0.bl] }
        crop = includeCrop ? [p.straighten, p.cropX, p.cropY, p.cropW, p.cropH] : []
    }

    // Only string-keyed semantic masks and retouch prefixes need serialization.
    // A malformed geometry is never reusable.
    var signature: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let bytes = try? encoder.encode(self) else { return UUID().uuidString }
        return Data(SHA256.hash(data: bytes)).base64EncodedString()
    }

    func maskID(photoID: UUID, source: CIImage) -> String {
        "\(photoID.uuidString)|\(DecodedSourceTokens.shared.token(source))|\(signature)"
    }
}

/// The decoded source changes when a file or RAW recipe changes. Weak identity keys
/// avoid retaining large buffers, and a fresh token prevents address reuse collisions.
private final class DecodedSourceTokens: @unchecked Sendable {
    static let shared = DecodedSourceTokens()
    private let lock = NSLock()
    private let tokens = NSMapTable<CIImage, NSString>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )
    func token(_ image: CIImage) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let existing = tokens.object(forKey: image) { return existing as String }
        let new = UUID().uuidString
        tokens.setObject(new as NSString, forKey: image)
        return new
    }
}

struct RenderStageKey: Equatable, Sendable {
    let geometry: RenderGeometry
    let spots: [RetouchSpot]
    let model: Int
    init(_ p: EditParams, resolved: Engine.ResolvedPerspective?) {
        geometry = RenderGeometry(p, resolvedAuto: resolved)
        spots = p.retouchSpots
        model = CoreMLInpaintingEngine.shared.cacheToken
    }
}

/// Independent per-layer ceilings. Lazy CI graphs are charged conservatively at the
/// backing texture size. Shared textures can therefore be counted by more than one layer.
enum ImageCacheBudget {
    static func bytes(_ megabytes: Int) -> Int {
        let ram = ProcessInfo.processInfo.physicalMemory
        return (ram < 16 << 30 ? megabytes / 2 : ram >= 32 << 30 ? megabytes * 2 : megabytes) << 20
    }

    static func estimated(_ image: CIImage, bytesPerPixel: Int = 16) -> Int {
        let rect = image.extent.integral
        let pixels = rect.width * rect.height
        guard pixels.isFinite, pixels > 0, pixels < CGFloat(Int.max / bytesPerPixel) else { return .max }
        return Int(pixels) * bytesPerPixel
    }
}
