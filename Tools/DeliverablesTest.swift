import Foundation
import AppKit
import CoreImage
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers
@testable import InteractionKit

@main
struct DeliverablesTest {
    private static func writeJPEGWithGPS(to url: URL, w: Int, h: Int,
                                         focal: Double = 35.0, fNumber: Double = 2.8,
                                         iso: Int = 400, shutter: Double = 1.0 / 250.0,
                                         draw: ((Int, Int) -> (UInt8, UInt8, UInt8))? = nil) throws {
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let (r, g, b) = draw?(x, y) ?? (
                    UInt8((x * 200) / max(w, 1) + 25),
                    UInt8((y * 180) / max(h, 1) + 35),
                    140
                )
                let o = (y * w + x) * 4
                bytes[o] = r; bytes[o + 1] = g; bytes[o + 2] = b; bytes[o + 3] = 255
            }
        }
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let cg = ctx.makeImage()!
        let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        let props: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifFocalLength: focal,
                kCGImagePropertyExifFNumber: fNumber,
                kCGImagePropertyExifExposureTime: shutter,
                kCGImagePropertyExifISOSpeedRatings: [iso]
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 31.2304,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.4737,
                kCGImagePropertyGPSLongitudeRef: "E"
            ]
        ]
        CGImageDestinationAddImage(dest, cg, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "DeliverablesTest", code: 1)
        }
    }

    private static func imageSizeAndCenterColor(at url: URL) -> (w: Int, h: Int, rgb: (UInt8, UInt8, UInt8))? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let o = ((h / 2) * w + (w / 2)) * 4
        return (w, h, (buf[o], buf[o + 1], buf[o + 2]))
    }

    @MainActor static func main() async throws {
        var passed = 0
        var failed = 0
        func check(_ cond: Bool, _ msg: String) {
            if cond { passed += 1; print("PASS: \(msg)") }
            else { failed += 1; print("FAIL: \(msg)") }
            fflush(stdout)
        }

        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("phos-deliverables-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let photosDir = tmp.appendingPathComponent("photos", isDirectory: true)
        let mapDir = tmp.appendingPathComponent("maps", isDirectory: true)
        let outDir = tmp.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: photosDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mapDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let f1 = photosDir.appendingPathComponent("fixture_alpha.jpg")
        let f2 = photosDir.appendingPathComponent("fixture_beta.jpg")
        let f3 = photosDir.appendingPathComponent("fixture_gamma.jpg")
        try writeJPEGWithGPS(to: f1, w: 600, h: 400)
        try writeJPEGWithGPS(to: f2, w: 400, h: 600)
        try writeJPEGWithGPS(to: f3, w: 600, h: 400)

        let items3: [PhotoItem] = [
            PhotoItem(id: PhotoItem.stableID(for: f1), url: f1, rating: 5, picked: true, focalLength: 35, aperture: 2.8, iso: 400),
            PhotoItem(id: PhotoItem.stableID(for: f2), url: f2, rating: 2, picked: false, focalLength: 50, aperture: 1.8, iso: 800),
            PhotoItem(id: PhotoItem.stableID(for: f3), url: f3, rating: 4, picked: true, focalLength: 85, aperture: 2.0, iso: 200)
        ]

        // D1, D2, D3: Proofing gallery structure, self-contained HTML, privacy
        let optsAnon = ProofingOptions(title: "客户样片", photographer: "Phos Studio", thumbLongEdge: 1200,
                                       jpegQuality: 0.82, showFilename: false, allowStar: true, allowNote: true,
                                       includeWatermark: false, theme: "auto")
        let resAnon = try ProofingExporter.export(items: items3, to: outDir, options: optsAnon, mappingDirectory: mapDir)
        let htmlAnon = try String(contentsOf: resAnon.indexHTMLURL, encoding: .utf8)
        let t1 = resAnon.thumbsDirectory.appendingPathComponent("001.jpg")
        let t2 = resAnon.thumbsDirectory.appendingPathComponent("002.jpg")
        let t3 = resAnon.thumbsDirectory.appendingPathComponent("003.jpg")
        check(FileManager.default.fileExists(atPath: resAnon.indexHTMLURL.path)
              && FileManager.default.fileExists(atPath: t1.path)
              && FileManager.default.fileExists(atPath: t2.path)
              && FileManager.default.fileExists(atPath: t3.path)
              && resAnon.exportedCount == 3,
              "D1 proofing gallery structure (index.html + thumbs/001..003.jpg)")

        let hasExternalLink = htmlAnon.contains("http://") || htmlAnon.contains("https://") || htmlAnon.contains("//cdn")
        check(!hasExternalLink
              && htmlAnon.contains("window.PHOS_DATA")
              && htmlAnon.contains("\\uFEFF")
              && htmlAnon.contains("localStorage"),
              "D2 self-contained HTML (no external links, inline PHOS_DATA, BOM CSV, localStorage)")

        let thumbProps = CGImageSourceCreateWithURL(t1 as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let hasGPS = thumbProps[kCGImagePropertyGPSDictionary] != nil
        let exifDict = thumbProps[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let sensitiveExifKeys: [CFString] = [
            kCGImagePropertyExifFocalLength,
            kCGImagePropertyExifFNumber,
            kCGImagePropertyExifExposureTime,
            kCGImagePropertyExifISOSpeedRatings,
            kCGImagePropertyExifDateTimeOriginal,
            kCGImagePropertyExifLensModel,
            kCGImagePropertyExifBodySerialNumber,
            kCGImagePropertyExifCameraOwnerName
        ]
        let hasSensitiveExif = sensitiveExifKeys.contains { exifDict[$0] != nil }
        var optsNamed = optsAnon; optsNamed.title = "客户样片含名"; optsNamed.showFilename = true
        let resNamed = try ProofingExporter.export(items: items3, to: outDir, options: optsNamed, mappingDirectory: mapDir)
        let htmlNamed = try String(contentsOf: resNamed.indexHTMLURL, encoding: .utf8)
        check(!hasGPS && !hasSensitiveExif
              && !htmlAnon.contains("fixture_alpha.jpg")
              && htmlNamed.contains("fixture_alpha.jpg"),
              "D3 privacy (GPS stripped=\(!hasGPS), sensitiveEXIF stripped=\(!hasSensitiveExif), anon hides filename, named shows filename)")

        // D4: CSV UTF-8 BOM + roundtrip import into AppState (sets green label, reports unmatched)
        let state = AppState()
        state.openFolder(photosDir)
        for _ in 0..<200 {
            if state.items.count == 3 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let sortedStateItems = state.items.sorted { $0.url.lastPathComponent < $1.url.lastPathComponent }
        let resState = try ProofingExporter.export(items: sortedStateItems, to: outDir,
                                                   options: ProofingOptions(title: "回读测试", showFilename: false, includeWatermark: false),
                                                   mappingDirectory: mapDir)
        let csvData = ProofingExporter.buildClientCSV(galleryID: resState.galleryID, selections: [
            ProofingClientSelection(id: "001", picked: true, rating: 5, note: "很喜欢", filename: ""),
            ProofingClientSelection(id: "003", picked: false, rating: 4, note: "修亮一点", filename: ""),
            ProofingClientSelection(id: "999", picked: true, rating: 5, note: "幽灵行", filename: "")
        ])
        let hasBOM = csvData.count >= 3 && csvData[0] == 0xEF && csvData[1] == 0xBB && csvData[2] == 0xBF
        let csvURL = tmp.appendingPathComponent("selection.csv")
        try csvData.write(to: csvURL)
        let importReport = state.importProofingSelection(from: csvURL, mappingDirectory: mapDir)
        let item1 = state.items.first { $0.url.lastPathComponent == "fixture_alpha.jpg" }
        let item2 = state.items.first { $0.url.lastPathComponent == "fixture_beta.jpg" }
        let item3 = state.items.first { $0.url.lastPathComponent == "fixture_gamma.jpg" }
        check(hasBOM
              && importReport?.matchedCount == 2
              && importReport?.unmatchedRows.count == 1
              && item1?.colorLabel == ColorLabel.green
              && item2?.colorLabel == ColorLabel.none
              && item3?.colorLabel == ColorLabel.green,
              "D4 CSV BOM & roundtrip (BOM=\(hasBOM), matched=\(importReport?.matchedCount ?? -1), unmatched=\(importReport?.unmatchedRows.count ?? -1))")

        // D5: Scope consistency (checked 2, filter hides 1 -> export 1)
        state.filterRating = 0; state.filterColorLabel = nil
        if let a = item1, let b = item2, let c = item3 {
            state.setRating(5, for: a.id)
            state.setRating(1, for: b.id)
            state.setRating(5, for: c.id)
            state.selectedPhotos = [a.id, b.id]
            state.filterRating = 5
            let scoped = state.deliverableTargetItems
            let resScoped = try ProofingExporter.export(items: scoped, to: outDir,
                                                        options: ProofingOptions(title: "作用域", includeWatermark: false),
                                                        mappingDirectory: mapDir)
            check(scoped.count == 1
                  && scoped.first?.id == a.id
                  && resScoped.exportedCount == 1
                  && FileManager.default.fileExists(atPath: resScoped.thumbsDirectory.appendingPathComponent("001.jpg").path)
                  && !FileManager.default.fileExists(atPath: resScoped.thumbsDirectory.appendingPathComponent("002.jpg").path),
                  "D5 checked-vs-visible scope consistency (scoped=\(scoped.count))")
            state.filterRating = 0; state.selectedPhotos = []
        } else {
            check(false, "D5 setup failed")
        }

        // D6 & D7: Contact sheet PDF pages, A4 mediaBox, text content, minRating, JPEG preview
        let many12 = (0..<12).map { i in
            PhotoItem(id: UUID(), url: [f1, f2, f3][i % 3], rating: i < 4 ? 5 : (i < 8 ? 3 : 2), focalLength: 35, aperture: 2.8, iso: 400)
        }
        let many16 = (0..<16).map { i in
            PhotoItem(id: UUID(), url: [f1, f2, f3][i % 3], rating: 4, focalLength: 50, aperture: 2.0, iso: 200)
        }
        var csOpts = ContactSheetOptions(paper: "A4", landscape: true, columns: 4, rows: 5, title: "外景联系表")
        let pdf12URL = outDir.appendingPathComponent("sheet12.pdf")
        let cs12 = try ContactSheetRenderer.renderPDF(items: many12, to: pdf12URL, options: csOpts)
        let doc12 = PDFDocument(url: pdf12URL)
        let box12 = doc12?.page(at: 0)?.bounds(for: .mediaBox) ?? .zero

        csOpts.columns = 4; csOpts.rows = 3
        let pdf16URL = outDir.appendingPathComponent("sheet16.pdf")
        let cs16 = try ContactSheetRenderer.renderPDF(items: many16, to: pdf16URL, options: csOpts)
        let doc16 = PDFDocument(url: pdf16URL)

        let previewJPG = outDir.appendingPathComponent("sheet12_p1.jpg")
        _ = try ContactSheetRenderer.renderFirstPagePreviewJPEG(items: many12, to: previewJPG, options: ContactSheetOptions(paper: "A4", landscape: true, columns: 4, rows: 5, title: "预览"))
        let previewOK = imageSizeAndCenterColor(at: previewJPG).map { $0.w > 800 && $0.h > 500 } ?? false

        check(cs12.pageCount == 1
              && doc12?.pageCount == 1
              && abs(box12.width - 841.89) < 0.1
              && abs(box12.height - 595.28) < 0.1
              && cs16.pageCount == 2
              && doc16?.pageCount == 2
              && previewOK,
              String(format: "D6 contact sheet pages & A4 landscape mediaBox (12->%dp, 16(4x3)->%dp, box=%.2fx%.2f, jpgPreview=%d)",
                     cs12.pageCount, cs16.pageCount, box12.width, box12.height, previewOK ? 1 : 0))

        let text12 = doc12?.string ?? ""
        var minOpts = ContactSheetOptions(paper: "A4", landscape: true, columns: 4, rows: 5, minRating: 4, title: "精选联系表")
        minOpts.sort = "rating"
        let pdfMinURL = outDir.appendingPathComponent("sheet_min4.pdf")
        let csMin = try ContactSheetRenderer.renderPDF(items: many12, to: pdfMinURL, options: minOpts)
        let textMin = PDFDocument(url: pdfMinURL)?.string ?? ""
        check(text12.contains("001")
              && text12.contains("fixture_alpha.jpg")
              && text12.contains("★★★")
              && (text12.contains("35mm") || text12.contains("ISO"))
              && text12.contains("1/1")
              && csMin.photoCount == 4
              && textMin.contains("★★★★★")
              && !textMin.contains("★★☆☆☆"),
              "D7 contact sheet text & minRating filter (min4Count=\(csMin.photoCount))")

        // D8: Social export presets exact dimensions & center-crop BEFORE downscale
        let src3x2URL = tmp.appendingPathComponent("src_3x2.jpg")
        try writeJPEGWithGPS(to: src3x2URL, w: 3000, h: 2000) { x, _ in
            // Outer x<500 / x>=2500 pure red (should be completely cropped away by 1:1 center-crop!); center x in [500,2500) green
            if x >= 500 && x < 2500 { return (20, 220, 40) }
            return (230, 20, 20)
        }
        let srcCI = Engine.decode(src3x2URL, rawEmbeddedLensCorrection: true)!
        let editP = EditParams()
        let origCrop = (editP.cropX, editP.cropY, editP.cropW, editP.cropH)
        let expectedSocial: [(String, Int, Int)] = [
            ("小红书 3:4", 1080, 1440),
            ("朋友圈 4:5", 1080, 1350),
            ("短视频竖屏 9:16", 1080, 1920),
            ("方图 1:1", 1080, 1080)
        ]
        var socialOK = true
        var socialLog: [String] = []
        for (name, ew, eh) in expectedSocial {
            guard let preset = ExportPreset.builtins.first(where: { $0.name == name }) else {
                socialOK = false; socialLog.append("\(name)=missing"); continue
            }
            let outFile = outDir.appendingPathComponent("social_\(ew)x\(eh).jpg")
            let rendered = Engine.render(srcCI, editP, forExport: true, targetPeakNits: 100.0, useStageCache: false,
                                         exportMaxLongEdge: preset.settings.maxLongEdge,
                                         exportCropAspect: preset.settings.cropAspect,
                                         exportPreferHalfFloat: true)
            try Engine.write(rendered, to: outFile, settings: preset.settings, sourceURL: src3x2URL)
            guard let info = imageSizeAndCenterColor(at: outFile) else {
                socialOK = false; socialLog.append("\(name)=unreadable"); continue
            }
            let props = CGImageSourceCreateWithURL(outFile as CFURL, nil)
                .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
            let gpsGone = props[kCGImagePropertyGPSDictionary] == nil
            let dimsMatch = info.w == ew && info.h == eh
            var cropCenterOK = true
            if name == "方图 1:1" {
                cropCenterOK = info.rgb.1 > 160 && info.rgb.0 < 80
                // Also verify left edge pixel is green (the red strips at x<800 were center-cropped away!)
                if let src = CGImageSourceCreateWithURL(outFile as CFURL, nil),
                   let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                    var px = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
                    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                    if let ctx = CGContext(data: &px, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
                        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
                        let lo = ((cg.height / 2) * cg.width + 10) * 4
                        cropCenterOK = cropCenterOK && px[lo + 1] > 160 && px[lo] < 80
                    }
                }
            }
            socialOK = socialOK && dimsMatch && gpsGone && cropCenterOK
            socialLog.append("\(name)=\(info.w)x\(info.h)(gpsGone=\(gpsGone),center=\(cropCenterOK))")
        }
        let cropUntouched = origCrop == (editP.cropX, editP.cropY, editP.cropW, editP.cropH)
        check(socialOK && cropUntouched, "D8 social presets exact dimensions & center-crop: \(socialLog.joined(separator: ", "))")

        // D9: Backward compatibility
        let legacyPresetJSON = Data(#"{"id":"A1000001-0000-0000-0000-000000000099","name":"OldPreset","settings":{"format":"jpg","quality":0.9,"maxLongEdge":2000},"builtin":false}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(ExportPreset.self, from: legacyPresetJSON)
        var modernSettings = ExportSettings(); modernSettings.cropAspect = "3:4"; modernSettings.maxLongEdge = 1440
        let modernPreset = ExportPreset(name: "Modern", settings: modernSettings)
        let roundtrip = try JSONDecoder().decode(ExportPreset.self, from: JSONEncoder().encode(modernPreset))
        check(decodedLegacy.settings.cropAspect == "none"
              && roundtrip.settings.cropAspect == "3:4"
              && ExportPreset.builtins.count == 8,
              "D9 ExportPreset backward compat & builtins count == 8")

        // D10: Proofing security (path traversal, safeJSON XSS escape, CSV formula neutralization, RFC-4180 multiline & trailing empty column, non-toggle re-import)
        let xssRes = try ProofingExporter.export(
            items: [items3[0]],
            to: outDir,
            options: ProofingOptions(title: "安全</script>&测试\u{2028}线", photographer: "a<b&c>d", showFilename: true, includeWatermark: false),
            mappingDirectory: mapDir
        )
        let xssHTML = try String(contentsOf: xssRes.indexHTMLURL, encoding: .utf8)
        let jsonMarkerRange = xssHTML.range(of: "window.PHOS_DATA = ").map { xssHTML[$0.upperBound...] }
        let jsonSnippet = jsonMarkerRange.flatMap { $0.split(separator: ";", maxSplits: 1).first.map(String.init) } ?? ""
        let xssSafe = !jsonSnippet.contains("</script>")
            && jsonSnippet.contains("\\u003c")
            && jsonSnippet.contains("\\u003e")
            && jsonSnippet.contains("\\u0026")
            && !jsonSnippet.contains("\u{2028}")

        let traversalCSV = Data("gallery_id,id,picked,rating,note,filename\r\n../escape,001,1,5,ok,\r\n".utf8)
        let traversalMap = tmp.appendingPathComponent("escape.json")
        let fakeMap = ProofingGalleryMap(galleryID: "escape", createdAt: Date(), title: "evil",
                                         entries: [ProofingMapEntry(id: "001", itemID: items3[0].id, filePath: f1.path, fileName: f1.lastPathComponent)])
        let mapEnc = JSONEncoder(); mapEnc.dateEncodingStrategy = .iso8601
        try mapEnc.encode(fakeMap).write(to: traversalMap)
        let traversalReport = ProofingExporter.matchClientCSV(traversalCSV, items: items3, mappingDirectory: mapDir)

        let formulaCSV = ProofingExporter.buildClientCSV(galleryID: resState.galleryID, selections: [
            ProofingClientSelection(id: "001", picked: true, rating: 5, note: "=SUM(A1)\n第二行", filename: "+cmd.jpg")
        ])
        let formulaText = String(decoding: formulaCSV, as: UTF8.self)
        let parsedFormula = ProofingExporter.parseClientCSV(formulaCSV)
        let brideNoHeaderCSV = Data("bride.jpg,1,5,great,bride.jpg\r\n".utf8)
        let parsedBride = ProofingExporter.parseClientCSV(brideNoHeaderCSV)
        let trimmed5ColCSV = Data("gallery_id,id,picked,rating,note\r\n\(resState.galleryID),001,1,5,ok\r\n".utf8)
        let parsedTrimmed = ProofingExporter.parseClientCSV(trimmed5ColCSV)

        // Repeat import must NOT toggle green label back to .none
        let reimportURL = tmp.appendingPathComponent("reimport.csv")
        try ProofingExporter.buildClientCSV(galleryID: resState.galleryID, selections: [
            ProofingClientSelection(id: "001", picked: true, rating: 5, note: "again", filename: "")
        ]).write(to: reimportURL)
        _ = state.importProofingSelection(from: reimportURL, mappingDirectory: mapDir)
        _ = state.importProofingSelection(from: reimportURL, mappingDirectory: mapDir)
        let greenItem = state.items.first { $0.url.lastPathComponent == "fixture_alpha.jpg" }

        check(xssSafe
              && traversalReport.matchedCount == 0
              && formulaText.contains("'=SUM(A1)")
              && parsedFormula.rows.count == 1
              && parsedFormula.rows[0].note == "=SUM(A1)\n第二行"
              && parsedFormula.rows[0].filename == "+cmd.jpg"
              && parsedBride.rows.count == 1
              && parsedTrimmed.rows.count == 1
              && greenItem?.colorLabel == .green,
              "D10 proofing security, RFC-4180 CSV parser & non-toggle re-import (xssSafe=\(xssSafe), travMatched=\(traversalReport.matchedCount), green=\(String(describing: greenItem?.colorLabel)))")

        // D11: ContactSheet atomic cancel preserves existing PDF, 10-row layout & extreme EXIF safety
        let existingPDF = outDir.appendingPathComponent("keep_me.pdf")
        let sentinelBytes = Data("ORIGINAL-PDF-SENTINEL".utf8)
        try sentinelBytes.write(to: existingPDF)
        var cancelledExisting = false
        do {
            _ = try ContactSheetRenderer.renderPDF(
                items: items3,
                to: existingPDF,
                options: ContactSheetOptions(columns: 4, rows: 10, title: "取消保留"),
                shouldCancel: { true }
            )
        } catch is CancellationError {
            cancelledExisting = true
        }
        let stillIntact = (try? Data(contentsOf: existingPDF)) == sentinelBytes
        let extremeItem = PhotoItem(id: UUID(), url: f1, rating: 3, focalLength: 1e20, aperture: 2.8, iso: 100)
        let extremeExif = ContactSheetRenderer.exifSummary(for: extremeItem)
        let tenRowURL = outDir.appendingPathComponent("grid10.pdf")
        let tenRowRes = try ContactSheetRenderer.renderPDF(
            items: Array(repeating: items3[0], count: 40),
            to: tenRowURL,
            options: ContactSheetOptions(columns: 4, rows: 10, showIndex: true, showFilename: true, showRating: true, showExif: true, title: "10行网格")
        )
        check(cancelledExisting && stillIntact && tenRowRes.pageCount == 1 && !extremeExif.contains("mm"),
              "D11 contact sheet atomic cancel preserves original file, 10-row grid renders & extreme EXIF safe (extreme=\(extremeExif))")

        print("DeliverablesTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
