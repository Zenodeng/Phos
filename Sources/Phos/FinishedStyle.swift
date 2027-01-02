import Foundation
import CoreImage
import CryptoKit

/// A print describes an appearance. It contains neither the capture nor a
/// before→after transform. Keep these observations out of the parameter model.
struct FinishedStyle: Codable, Equatable, Sendable {
    struct Sample: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        let name: String
        let digest: Data
        let imageDigest: Data
        let look: Look

        static func measure(_ image: CIImage, name: String, digest: Data) -> Self? {
            guard let (look, pixels) = Look.measure(image), look.valid else { return nil }
            return Self(name: name, digest: digest, imageDigest: pixels, look: look)
        }
    }

    /// OKLab percentiles, chroma, low-chroma casts in the shadows, middle
    /// and highlights. No full image, thumbnail, EXIF or path is persisted.
    struct Look: Codable, Equatable, Sendable {
        let light: [Double]
        let chroma: Double
        let vivid: Double
        let casts: [Double]
        var monochrome: Bool { chroma < 0.003 && vivid < 0.006 }
        var valid: Bool {
            light.count == 5 && light.allSatisfy { (0...1.001).contains($0) }
            && light.sorted() == light && light[4] - light[0] > 0.015
            && (0...0.5).contains(chroma) && (0...0.5).contains(vivid)
            && casts.count == 6 && casts.allSatisfy { (-0.5...0.5).contains($0) }
        }

        private static let linear = (0...255).map { value -> Double in
            let x = Double(value) / 255
            return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
        }

        static func measure(_ image: CIImage) -> (Self, Data)? {
            let e = image.extent
            guard !e.isEmpty, !e.isInfinite, e.width >= 8, e.height >= 8,
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let side = 80
            let grid = image.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
                .transformed(by: CGAffineTransform(scaleX: CGFloat(side) / e.width, y: CGFloat(side) / e.height))
            var rgba = [UInt8](repeating: 0, count: side * side * 4)
            Engine.ctx.render(grid, toBitmap: &rgba, rowBytes: side * 4,
                              bounds: CGRect(x: 0, y: 0, width: side, height: side),
                              format: .RGBA8, colorSpace: space)
            var lights = [Double](), colors = [Double]()
            lights.reserveCapacity(side * side)
            colors.reserveCapacity(side * side)
            var axes = Array(repeating: 0.0, count: 6), weights = Array(repeating: 0.0, count: 3)
            for i in stride(from: 0, to: rgba.count, by: 4) where rgba[i + 3] >= 250 {
                let (l, a, b) = ColorMatchEngine.linearRGBToOKLab(
                    linear[Int(rgba[i])], linear[Int(rgba[i + 1])], linear[Int(rgba[i + 2])])
                let c = hypot(a, b)
                lights.append(l)
                colors.append(c)
                // Avoid learning skin, a blue sky or green foliage as the
                // photographer's global white balance. Ignore clipped pixels.
                guard l > 0.09, l < 0.975 else { continue }
                let band = l < 0.39 ? 0 : l < 0.7 ? 1 : 2
                let t = c / (0.022 + l * 0.035)
                let w = 1 / (1 + t * t * t * t)
                axes[2 * band] += w * a
                axes[2 * band + 1] += w * b
                weights[band] += w
            }
            guard lights.count >= side * side / 2 else { return nil }
            lights.sort()
            colors.sort()
            for i in axes.indices { axes[i] /= max(100, weights[i / 2]) }
            let q = [4, 20, 50, 80, 96].map { lights[$0 * lights.count / 100] }
            let stats = Self(light: q, chroma: colors.reduce(0, +) / Double(colors.count),
                             vivid: colors[colors.count * 9 / 10], casts: axes)
            return (stats, Data(SHA256.hash(data: Data(rgba))))
        }

        private var scale: [Double] { [0.13, 0.16, 0.2, 0.16, 0.13] }

        func distance(_ other: Self) -> Double {
            var d = 0.0
            for i in light.indices { d += pow((light[i] - other.light[i]) / scale[i], 2) / 5 }
            for i in casts.indices { d += pow((casts[i] - other.casts[i]) / 0.025, 2) / 6 }
            d += pow((chroma - other.chroma) / 0.042, 2)
            d += pow((vivid - other.vivid) / 0.10, 2)
            return d.squareRoot()
        }
    }

    var version = 1
    let samples: [Sample]
    var autoFirst = false

    var valid: Bool {
        guard version == 1, (2...StyleProfileStore.limit).contains(samples.count),
              let first = samples.first else { return false }
        var ids = Set<UUID>(), digests = Set<Data>(), pixels = Set<Data>()
        return samples.allSatisfy {
            $0.look.valid && $0.look.monochrome == first.look.monochrome
            && !$0.name.isEmpty && !$0.name.contains("/") && $0.digest.count == 32 && $0.imageDigest.count == 32
            && ids.insert($0.id).inserted && digests.insert($0.digest).inserted && pixels.insert($0.imageDigest).inserted
        }
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) * 0.5
    }

    struct Summary: Sendable {
        let center: Look
        let representative: Sample
        let outliers: Set<UUID>
        let dispersion: Double
    }

    /// A robust center, followed by a bounded contribution from every chosen
    /// photograph. A medoid is for display only, never the sole color target.
    static func summarize(_ observations: [Sample]) -> Summary? {
        let rows = observations.sorted { $0.digest.lexicographicallyPrecedes($1.digest) }
        guard let first = rows.first, rows.allSatisfy({ $0.look.valid }) else { return nil }
        func center(_ field: (Look) -> Double, radius: Double) -> Double {
            let values = rows.map { field($0.look) }
            let mid = median(values)
            return mid + values.reduce(0.0) { $0 + min(radius, max(-radius, $1 - mid)) } / Double(rows.count)
        }
        let q = (0..<5).map { i in center({ $0.light[i] }, radius: 0.12) }
        let ab = (0..<6).map { i in center({ $0.casts[i] }, radius: 0.016) }
        let look = Look(light: q, chroma: center({ $0.chroma }, radius: 0.028),
                        vivid: center({ $0.vivid }, radius: 0.07), casts: ab)
        var nearest = first
        var best = Double.infinity
        let distances = rows.map { row -> Double in
            let d = row.look.distance(look)
            if d < best { nearest = row; best = d }
            return d
        }
        let mid = median(distances)
        let mad = median(distances.map { abs($0 - mid) })
        let cutoff = max(1.65, mid + max(0.62, 3.5 * mad))
        let atypical = rows.indices.filter { rows.count >= 3 && distances[$0] > cutoff }
        return Summary(center: look, representative: nearest, outliers: Set(atypical.map { rows[$0].id }),
                       dispersion: mid)
    }

    static func automatic(_ source: CIImage, base: EditParams, exif: PhotoEXIFHints?, strength: Double) -> EditParams? {
        let clean = NeuralAestheticEngine.resetNeuralManagedFields(in: base)
        guard let guess = NeuralAestheticEngine.shared.predict(for: source, base: clean, exif: exif,
                                                              style: .auto, strength: min(1, strength),
                                                              includeLocalMasks: false) else { return nil }
        var out = NeuralAestheticEngine.mergePrediction(guess.params, cleanStart: clean, captured: base,
                                                        current: base, restoring: base).applied
        out.masks = base.masks
        return out
    }

    /// Estimate small, relative changes on the *existing* grade. Unpaired
    /// image statistics cannot identify the original camera exposure, curves,
    /// local masks or a unique set of sliders. Do not transfer any of them.
    func match(_ source: CIImage, base: EditParams, strength: Double) -> (EditParams, Sample)? {
        guard strength.isFinite, valid, let summary = Self.summarize(samples) else { return nil }
        guard strength > 0 else { return (base, summary.representative) }
        let preview = Engine.render(source, ColorMatchEngine.colorProbeParams(base), useStageCache: false)
        guard let (current, _) = Look.measure(preview), current.valid else { return nil }
        var p = base
        let target = summary.center
        let amount = min(1.5, strength)
        let consistency = max(0.5, min(1, 1.2 - 0.42 * summary.dispersion))
        let gain = amount * consistency
        func bound(_ v: Double, _ limit: Double = 100) -> Double { min(limit, max(-limit, v)) }
        func add(_ value: Double, _ delta: Double, _ limit: Double) -> Double {
            bound(value + gain * bound(delta, limit))
        }
        let q = target.light
        let x = current.light
        let mid = q[2] - x[2]
        // Tone distribution conveys the black point and preferred contrast
        // better than absolute exposure. Keep intentional extremes intact.
        let daylight = min(1, max(0.25, 4 * min(x[2], 1 - x[2])))
        let ev = bound(mid * 1.55, 0.33) * daylight * gain
        p.exposure = bound(base.exposure + ev, 5)
        let span = (q[3] - q[1]) - (x[3] - x[1])
        p.contrast = add(base.contrast, span * 46, 12)
        p.shadows = add(base.shadows, (q[1] - x[1] - 0.45 * mid) * 58, 14)
        p.highlights = add(base.highlights, (q[3] - x[3] - 0.45 * mid) * 52, 12)
        p.blacks = add(base.blacks, (q[0] - x[0] - 0.2 * mid) * 60, 10)
        p.whites = add(base.whites, (q[4] - x[4] - 0.2 * mid) * 56, 9)
        if samples[0].look.monochrome {
            p.saturation = bound(base.saturation - (base.saturation + 100) * min(1, amount))
            if amount >= 1 { p.mono = true }
        } else if !base.mono && !current.monochrome {
            let c = (target.chroma - current.chroma) / max(current.chroma, 0.035)
            let v = (target.vivid - current.vivid) / max(current.vivid, 0.06)
            p.saturation = add(base.saturation, v * 19, 11)
            p.vibrance = add(base.vibrance, c * 31, 16)
            let diff = zip(target.casts, current.casts).map { $0 - $1 }
            let a = 0.22 * diff[0] + 0.48 * diff[2] + 0.3 * diff[4]
            let b = 0.22 * diff[1] + 0.48 * diff[3] + 0.3 * diff[5]
            p.temperature = add(base.temperature, b * 750, 18)
            p.tint = add(base.tint, -a * 630, 14)
            // An existing color wheel is an explicit edit. Leave it alone.
            func wheel(_ original: ColorGrade, _ i: Int) -> ColorGrade {
                guard original.isNeutral else { return original }
                var grade = ColorMatchEngine.okLabVecToGrade(da: (diff[i] - a) * gain, db: (diff[i + 1] - b) * gain)
                grade.sat = min(12 * amount, grade.sat)
                return grade
            }
            p.gradeShadow = wheel(base.gradeShadow, 0)
            p.gradeHigh = wheel(base.gradeHigh, 4)
        }
        return (p, summary.representative)
    }
}
