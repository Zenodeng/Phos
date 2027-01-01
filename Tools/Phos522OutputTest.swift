import AppKit
import CoreImage
import ImageIO
@testable import InteractionKit

extension Phos522Test {
    static func settings(_ edge: Int, _ style: PhotoFrameStyle, _ finished: Bool, _ hdr: Bool) -> ExportSettings {
        var s = ExportSettings()
        s.format = hdr ? "tiff" : "jpg"
        s.tiffBitDepth = 16
        s.exportHDR = hdr
        s.preserveMetadata = true
        s.stripGPS = true
        s.maxLongEdge = edge
        s.photoFrame.enabled = true
        s.photoFrame.style = style
        s.photoFrame.limitFinishedSize = finished
        return s
    }

    /// Compare the predicted dimensions against ImageIO after the complete
    /// render, watermark, frame, HDR and file-writing paths have run.
    @discardableResult
    static func measure(_ label: String, source: URL, params: EditParams = EditParams(),
                        settings s: ExportSettings, retain: Bool = false) throws -> Image {
        try autoreleasepool {
            let src = try need(ExportGeometry.batchSource(source, params: params, shouldCancel: { false }), label)
            let prepared = try need(ExportGeometry.Source(image: src, params: params, metadata: .extract(from: source)), label)
            let predicted = prepared.size(for: s)
            let out = try dir("sizes").appendingPathComponent(label + "." + s.canonicalFileExtension)
            let context = SequentialExportContext()
            let pair = Engine.renderForExport(source: src, params: params, settings: s, exportContext: context.context)
            try Engine.write(pair.primary, to: out, settings: s, sourceURL: source, sdrBaseImage: pair.sdrBase, exportContext: context.context)
            let read = try Image(out)
            let capped = s.photoFrame.enabled && s.photoFrame.limitFinishedSize && s.maxLongEdge > 0
            try check(read.width == predicted.width && read.height == predicted.height &&
                      (!capped || max(read.width, read.height) <= s.maxLongEdge) &&
                      (!s.exportHDR || s.format != "tiff" || read.depth == 16) &&
                      (!s.stripGPS && s.preserveMetadata || !read.hasGPS),
                      "\(label) preview \(predicted.text), file \(read.width) × \(read.height), GPS \(read.hasGPS), \(read.depth) bit")
            if !retain { try fm.removeItem(at: out) }
            return read
        }
    }

    static func outputTests() async throws {
        let folder = try dir("size-input")
        let plain = try dir("no-exif").appendingPathComponent("plain.jpg")
        let landscape = folder.appendingPathComponent("A.jpg")
        let portrait = folder.appendingPathComponent("B.jpg")
        try jpeg(landscape, w: 1920, h: 1280)
        try jpeg(portrait, w: 1280, h: 1920)
        try jpeg(plain, w: 1024, h: 768, meta: false)
        let old = settings(0, .exifBar, false, false)
        let full = try measure("E01-full", source: landscape, settings: old, retain: true)
        var manual = old
        manual.maxLongEdge = try need(WorkspaceExportValidation.parseLongEdge(" 800\n"), "manual input")
        let small = try measure("E01-manual", source: landscape, settings: manual, retain: true)
        try check(full.width == 2030 && full.height == 1462 && small.width == 846 && small.height == 609,
                  "E01 original and manually edited edge match the exact 1920×1280 fixture")
        try check(WorkspaceExportValidation.parseLongEdge("invalid") == nil &&
                  WorkspaceExportValidation.parseLongEdge("-1") == nil && WorkspaceExportValidation.parseLongEdge("") == nil,
                  "E01 invalid drafts never reuse a stale size")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(manual)) as! [String: Any]
        var frame = json["photoFrame"] as! [String: Any]
        frame["limitFinishedSize"] = nil
        json["photoFrame"] = frame
        let legacy = try JSONDecoder().decode(ExportSettings.self, from: JSONSerialization.data(withJSONObject: json))
        try check(legacy == manual && !legacy.photoFrame.limitFinishedSize, "E02 previous presets keep the photo long edge")
        manual.photoFrame.limitFinishedSize = true
        let preset = ExportPreset(name: "Framed", settings: manual)
        let copy = try JSONDecoder().decode(ExportPreset.self, from: JSONEncoder().encode(preset))
        let final = try measure("E02-preset", source: landscape, settings: copy.resolvedSettings(inheritingFrom: manual), retain: true)
        try check(copy.matches(manual) && !copy.matches(legacy) && final.width == 800 && final.height == 576,
                  "E02 preset round trip and exact capped 800 × 576 output")

        for style in PhotoFrameStyle.allCases {
            for edge in [0, 800, 1280] {
                for (position, file) in [("horizontal", landscape), ("vertical", portrait)] {
                    for finished in [false, true] {
                        for hdr in [false, true] {
                            var s = settings(edge, style, finished, hdr)
                            var p = EditParams()
                            if edge == 1280 {
                                p.rotation = 90
                                p.cropX = 0.084
                                p.cropY = 0.12
                                p.cropW = 0.801
                                p.cropH = 0.703
                                s.cropAspect = position == "horizontal" ? "3:4" : "16:9"
                                s.sharpenForOutput = true
                            }
                            let label = "E02-\(style.rawValue)-\(position)-\(edge)-\(finished ? "cap" : "photo")-\(hdr ? "HDR" : "SDR")"
                            try measure(label, source: file, params: p, settings: s)
                        }
                    }
                }
            }
        }
        var p = EditParams()
        p.rotation = 270
        p.straighten = 4.7
        p.cropX = 0.12
        p.cropY = 0.17
        p.cropW = 0.63
        p.cropH = 0.58
        var s = settings(800, .blurredMatte, true, false)
        s.cropAspect = "4:5"
        s.watermarkEnabled = true
        s.watermarkText = "522"
        try measure("E02-straighten", source: portrait, params: p, settings: s)
        var noFrame = settings(0, .whiteGallery, false, false)
        noFrame.photoFrame.enabled = false
        var straighten = EditParams()
        straighten.straighten = -3.3
        try measure("E02-uncropped-straighten", source: plain, params: straighten, settings: noFrame)
        noFrame.photoFrame.enabled = true
        try measure("E02-framed-straighten", source: plain, params: straighten, settings: noFrame)
        p.superResolution = true
        try measure("E02-super-resolution", source: plain, params: p, settings: s)
        s = settings(0, .blurredMatte, false, false)
        let noText = try measure("E02-no-metadata", source: plain, settings: s)
        s.photoFrame.customSignature = "Print"
        let withText = try measure("E02-signature", source: plain, settings: s)
        try check(noText.height < withText.height, "E02 blurred matte sizes use real text, not just enabled fields")
        s = settings(16, .filmSprocket, true, false)
        try measure("E02-tiny", source: landscape, settings: s)
        for hdr in [false, true] {
            for framed in [false, true] {
                for preserve in [false, true] {
                    for strip in [false, true] {
                        var options = settings(800, .exifBar, true, hdr)
                        options.photoFrame.enabled = framed
                        options.stripGPS = strip
                        options.preserveMetadata = preserve
                        let tag = "E03-HDR\(hdr)-frame\(framed)-metadata\(preserve)-strip\(strip)"
                        let read = try measure(tag, source: landscape, settings: options)
                        try check(read.hasGPS == (preserve && !strip), tag + " location privacy matches the file")
                    }
                }
            }
        }
        for format in ["jpg", "heic"] {
            var gainMap = settings(800, .polaroid, true, true)
            gainMap.format = format
            gainMap.stripGPS = true
            try measure("E02-HDR-\(format)", source: portrait, settings: gainMap, retain: true)
        }
        var cropped = EditParams()
        cropped.rotation = 90
        cropped.cropX = 0.03
        cropped.cropW = 0.62
        try SidecarStore.write(Sidecar(params: cropped), for: portrait)
        let state = try await open(folder, 2)
        defer { state.suspendPreviewWork() }
        let out = try dir("batch-sizes")
        state.exportSettings = manual
        await state.batchExport(to: out, scope: .all)
        let files = try need(state.lastExportReceipt?.files, "batch output")
        try check(files.count == 2, "E02 real batch produced two files")
        for item in state.items {
            let params = try ProofingExporter.resolvedParams(for: item)
            let src = try need(ExportGeometry.batchSource(item.url, params: params, shouldCancel: { false }), "batch decode")
            let source = try need(ExportGeometry.Source(image: src, params: params, metadata: .extract(from: item.url)), "batch size")
            let size = source.size(for: manual)
            let read = try Image(need(files.first(where: { $0.lastPathComponent == item.url.lastPathComponent }), "batch file"))
            try check(size.width == read.width && size.height == read.height && max(read.width, read.height) <= 800,
                      "E02 batch \(item.displayName) preview \(size.text), file \(read.width) × \(read.height)")
        }
    }
}
