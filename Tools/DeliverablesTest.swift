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
            if state.items.count == 3 && !state.folderLoading { break }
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
        let importReport = await state.importProofingSelection(from: csvURL, mappingDirectory: mapDir)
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
        _ = await state.importProofingSelection(from: reimportURL, mappingDirectory: mapDir)
        _ = await state.importProofingSelection(from: reimportURL, mappingDirectory: mapDir)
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

        // D12: Proofing identity safety. A stale map or missing virtual copy must stay pending,
        // and an invalid enabled watermark must fail before creating a deliverable gallery.
        let sameNameDir = tmp.appendingPathComponent("same-name", isDirectory: true)
        try FileManager.default.createDirectory(at: sameNameDir, withIntermediateDirectories: true)
        let sameName = sameNameDir.appendingPathComponent("fixture_alpha.jpg")
        try writeJPEGWithGPS(to: sameName, w: 300, h: 300)
        let sameNameItem = PhotoItem(id: PhotoItem.stableID(for: sameName), url: sameName)
        let staleMap = ProofingGalleryMap(
            galleryID: "abcdef123456",
            createdAt: Date(),
            title: "身份安全",
            entries: [ProofingMapEntry(
                id: "001",
                itemID: items3[0].id,
                filePath: f1.path,
                fileName: f1.lastPathComponent
            )]
        )
        let staleCSV = ProofingExporter.buildClientCSV(
            galleryID: staleMap.galleryID,
            selections: [ProofingClientSelection(id: "001", picked: true, rating: 0, note: "", filename: "")]
        )
        let staleReport = ProofingExporter.matchClientCSV(
            staleCSV,
            items: [sameNameItem],
            explicitMap: staleMap
        )
        var copy = VirtualCopy(name: "第二版")
        copy.params.exposure = 1
        let master = items3[0]
        let copyItem = master.virtualItem(copy)
        try SidecarStore.write(
            Sidecar(params: EditParams(), virtualCopies: [copy]),
            for: master.url
        )
        let copyGallery = try ProofingExporter.export(
            items: [master, copyItem],
            to: outDir,
            options: ProofingOptions(title: "副本身份", includeWatermark: false),
            mappingDirectory: mapDir
        )
        let copyCSV = ProofingExporter.buildClientCSV(
            galleryID: copyGallery.galleryID,
            selections: [ProofingClientSelection(id: "002", picked: true, rating: 0, note: "", filename: "")]
        )
        let missingCopyReport = ProofingExporter.matchClientCSV(copyCSV, items: [master], mappingDirectory: mapDir)
        var invalidWatermark = ExportSettings()
        invalidWatermark.watermarkEnabled = true
        invalidWatermark.watermarkKind = "image"
        invalidWatermark.watermarkImagePath = tmp.appendingPathComponent("missing-logo.jpg").path
        let invalidOutput = outDir.appendingPathComponent("invalid-watermark", isDirectory: true)
        var invalidWatermarkFailed = false
        do {
            _ = try ProofingExporter.export(
                items: [master],
                to: invalidOutput,
                options: ProofingOptions(title: "失效水印", includeWatermark: true),
                watermarkTemplate: invalidWatermark,
                mappingDirectory: mapDir
            )
        } catch ProofingExportError.invalidWatermark {
            invalidWatermarkFailed = true
        }
        check(staleReport.matchedCount == 0
              && staleReport.needsConfirmationRows.count == 1
              && missingCopyReport.matchedCount == 0
              && missingCopyReport.needsConfirmationRows.count == 1
              && invalidWatermarkFailed
              && !FileManager.default.fileExists(atPath: invalidOutput.path),
              "D12 proofing identity safety & watermark preflight (stale=\(staleReport.summaryText), missingCopy=\(missingCopyReport.summaryText), invalidWatermark=\(invalidWatermarkFailed))")

        // Exercise the real import path, with a pre-existing photographer label on disk.
        let auditDir = tmp.appendingPathComponent("receipt-audit")
        try FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)
        let shot = auditDir.appendingPathComponent("001.jpg")
        let otherShot = auditDir.appendingPathComponent("002.jpg")
        try writeJPEGWithGPS(to: shot, w: 180, h: 120)
        try writeJPEGWithGPS(to: otherShot, w: 120, h: 180)
        var aBytes = try Data(contentsOf: shot)
        var bBytes = try Data(contentsOf: otherShot)
        // Equal lengths and identical mtime defeat size/date-only tests.
        let length = max(aBytes.count, bBytes.count)
        aBytes.append(Data(count: length - aBytes.count))
        bBytes.append(Data(count: length - bBytes.count))
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        func overwrite(_ bytes: Data) throws {
            let handle = try FileHandle(forWritingTo: shot)
            try handle.write(contentsOf: bytes)
            try handle.close()
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: shot.path)
        }
        try overwrite(aBytes)
        var red = Sidecar(params: EditParams())
        red.colorLabel = .red
        try SidecarStore.write(red, for: shot)
        let audit = AppState()
        audit.openFolder(auditDir)
        for _ in 0..<300 {
            if audit.items.count == 2 && !audit.folderLoading { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let ordered = audit.items.sorted { $0.url.path < $1.url.path }
        guard ordered.count == 2, ordered[0].colorLabel == .red else { throw CocoaError(.fileReadCorruptFile) }
        let gallery = try ProofingExporter.export(items: ordered, to: outDir, options: optsAnon, mappingDirectory: mapDir)
        let gid = gallery.galleryID
        let auditCSV = tmp.appendingPathComponent("audit.csv")
        let sideURL = SidecarStore.existingURL(for: shot)
        let originalSide = try Data(contentsOf: sideURL)
        func verifyBlocked(_ csv: String, _ count: Int, _ message: String) async throws {
            let data = Data(csv.utf8)
            try data.write(to: auditCSV)
            let photoBefore = try Data(contentsOf: shot)
            let otherBefore = try Data(contentsOf: otherShot)
            let report = await audit.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
            let safe = try Data(contentsOf: sideURL) == originalSide
                && Data(contentsOf: shot) == photoBefore && Data(contentsOf: otherShot) == otherBefore
                && !FileManager.default.fileExists(atPath: SidecarStore.existingURL(for: otherShot).path)
            let reverse = ProofingExporter.matchClientCSV(data, items: Array(ordered.reversed()), mappingDirectory: mapDir)
            check(report?.matchedCount == 0 && report?.markedCount == 0
                  && report?.needsConfirmationRows.count == count && reverse.matchedCount == 0
                  && reverse.needsConfirmationRows.count == count && safe
                  && audit.items.allSatisfy { $0.colorLabel != .green },
                  "\(message) (matched=\(report?.matchedCount ?? -1), pending=\(report?.needsConfirmationRows.count ?? -1), diskSafe=\(safe))")
        }
        let header = "gallery_id,id,picked,rating\r\n"
        let receipt = header + "\(gid),001,1,0\r\n"
        let initialIdentity = BatchFileIdentity.capture(shot)
        try overwrite(bBytes)
        guard aBytes != bBytes, initialIdentity != nil, initialIdentity == BatchFileIdentity.capture(shot) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try await verifyBlocked(receipt, 1, "D13 replaced same path, length, inode and modification time")
        try overwrite(aBytes)
        try await verifyBlocked("id,picked,rating\n001,1,0\n", 1, "D14 missing gallery never uses row order")
        try await verifyBlocked("001,1,0\n", 1, "D15 headerless number never uses row order")
        try await verifyBlocked(header + "\(gid),001,0,0\n\(resState.galleryID),002,1,0\n", 1,
                          "D16 different gallery on unselected first row")
        try await verifyBlocked(receipt + "\(resState.galleryID),002,0,5\n", 2, "D17 mixed gallery blocks all selected rows")
        try await verifyBlocked(receipt + ",002,0,0\n", 1, "D18 empty gallery ID blocks even on an unselected row")
        try await verifyBlocked("gallery_id,id,picked,rating,gallery_id\n\(gid),001,1,0,\(resState.galleryID)\n", 1,
                          "D19 duplicate gallery header")
        let mapFile = mapDir.appendingPathComponent("\(gid).json")
        let savedMap = try Data(contentsOf: mapFile)
        var altered = try JSONSerialization.jsonObject(with: savedMap) as! [String: Any]
        altered["galleryID"] = resState.galleryID
        try JSONSerialization.data(withJSONObject: altered).write(to: mapFile)
        try await verifyBlocked(receipt, 1, "D20 mapping content disagrees with filename")
        altered["galleryID"] = gid
        let rows = altered["entries"] as! [[String: Any]]
        altered["entries"] = rows + [rows[0]]
        try JSONSerialization.data(withJSONObject: altered).write(to: mapFile)
        try await verifyBlocked(receipt, 1, "D21 duplicate sequence in mapping")
        altered["entries"] = rows.map { $0.filter { ["id","itemID","filePath","fileName","virtualCopyID"].contains($0.key) } }
        try JSONSerialization.data(withJSONObject: altered).write(to: mapFile)
        try await verifyBlocked(receipt, 1, "D22 legacy map lacks source digest")
        try savedMap.write(to: mapFile)
        let loadedDecoder = JSONDecoder()
        loadedDecoder.dateDecodingStrategy = .iso8601
        let loadedGallery = try loadedDecoder.decode(ProofingGalleryMap.self, from: savedMap)
        let loadedHTML = try String(contentsOf: gallery.indexHTMLURL, encoding: .utf8)
        let localDigest = loadedGallery.entries.first?.sourceSHA256
        let externalCSV = String(decoding: ProofingExporter.buildClientCSV(galleryID: gid, selections: [
            ProofingClientSelection(id: "001", picked: true, rating: 0, note: "", filename: "")
        ]), as: UTF8.self)
        check(localDigest?.count == 32 && !loadedHTML.contains("sourceSHA256")
              && !loadedHTML.contains(localDigest?.base64EncodedString() ?? "")
              && !externalCSV.contains(localDigest?.base64EncodedString() ?? ""),
              "D23 digest remains in local mapping only")
        let noGallery = ProofingExporter.matchClientCSV(Data("id,picked,rating\n001,1,0\n".utf8),
                                                        items: ordered, explicitMap: loadedGallery)
        let wrongGallery = ProofingExporter.matchClientCSV(Data((header + "\(resState.galleryID),001,1,0\n").utf8),
                                                           items: ordered, explicitMap: loadedGallery)
        check(noGallery.matchedCount == 0 && wrongGallery.matchedCount == 0
              && noGallery.block == .invalidReceipt && wrongGallery.block == .invalidMap,
              "D24 explicit map cannot bypass receipt identity")
        let cancelled = ProofingExporter.matchClientCSV(Data(receipt.utf8), items: ordered, mappingDirectory: mapDir,
                                                        shouldCancel: { true })
        check(cancelled.matchedCount == 0 && cancelled.block == .cancelled, "D25 cancelled verification yields no writes")
        let planned = ProofingExporter.matchClientCSV(Data(receipt.utf8), items: ordered, mappingDirectory: mapDir)
        try overwrite(bBytes)
        let stale = audit.applyProofingSelection(planned)
        let unchanged = try Data(contentsOf: sideURL) == originalSide
        check(planned.matchedCount == 1 && stale.matchedCount == 0 && stale.needsConfirmationRows.count == 1
              && stale.markedCount == 0 && unchanged && audit.items.allSatisfy { $0.colorLabel != .green },
              "D26 replaced after verification and before commit")
        try overwrite(aBytes)
        let repeatedCopy = ProofingExporter.matchClientCSV(copyCSV, items: [master,copyItem], mappingDirectory: mapDir)
        let wrongMasterCopy = sameNameItem.virtualItem(copy)
        let reusedCopy = ProofingExporter.matchClientCSV(copyCSV, items: [wrongMasterCopy], mappingDirectory: mapDir)
        check(repeatedCopy.matchedItemIDs == [copyItem.id] && reusedCopy.matchedCount == 0
              && reusedCopy.needsConfirmationRows.count == 1, "D27 copy ID alone cannot identify its original")
        try await verifyBlocked("\(gid),001,1,0,ok,\r\n\(resState.galleryID),002,0,0,ok,\r\n", 1,
                                "D28 mixed headerless receipt")
        try await verifyBlocked(receipt + "bad,002,0,0\n", 1, "D29 invalid gallery ID on unselected row")
        try await verifyBlocked(receipt + "\"unterminated", 0, "D30 broken CSV quote rejects entire receipt")
        let reorderedCSV = "rating,id,gallery_id,picked,note\n5,001,\(gid),0,\"first\nsecond\"\n"
        let reordered = ProofingExporter.matchClientCSV(Data(reorderedCSV.utf8), items: ordered, mappingDirectory: mapDir)
        check(reordered.matchedItemIDs == [ordered[0].id], "D31 reordered columns, rating only, multiline note")
        let goodCSV = Data((receipt + "\(gid),001,0,4\r\n").utf8)
        try goodCSV.write(to: auditCSV)
        // The photographer owns an existing color. The client's choice must be
        // visible even when no green label may be written.
        let protected = await audit.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        let redUnchanged = try Data(contentsOf: sideURL) == originalSide
        audit.filterClientSelection = true
        check(protected?.matchedItemIDs == [ordered[0].id] && protected?.markedCount == 0
              && protected?.failedCount == 0 && protected?.preservedLabelCount == 1
              && redUnchanged && audit.visiblePhotos.map(\.id) == [ordered[0].id]
              && audit.visiblePhotos.first?.colorLabel == .red && !audit.canUndoClientMarks,
              "D34 valid receipt preserves photographer red on disk and filters independently")
        audit.clearAllPhotoFilters()
        check(!audit.filterClientSelection && audit.visiblePhotos.count == 2, "D35 clearing filters restores all photos")
        // D32 still requires a genuine green sidecar write after a restored
        // original. Only the photographer may explicitly remove the red label.
        let cleared = audit.setColorLabelExact(.none, for: ordered[0].id)
        let clearedOnDisk = try SidecarStore.read(for: shot)
        check(cleared && clearedOnDisk?.colorLabel == ColorLabel.none, "D36 photographer clears red before marking")
        let valid = await audit.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        let after = try SidecarStore.read(for: shot)
        check(valid?.matchedItemIDs == [ordered[0].id] && valid?.markedCount == 1 && after?.colorLabel == .green,
              "D32 restored original matches once, label persisted")

        let duplicate = await audit.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        let didUndo = audit.undoLastClientMarks()
        let undone = try SidecarStore.read(for: shot)
        check(duplicate?.markedCount == 0 && duplicate?.alreadyMarkedCount == 1
              && didUndo == 1 && undone?.colorLabel == ColorLabel.none && audit.undoLastClientMarks() == 0
              && audit.items.first(where: { $0.id == ordered[0].id })?.colorLabel == ColorLabel.none,
              "D37 duplicate import retains one-step undo without changing the client's selection")
        _ = await audit.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        let changedByPhotographer = audit.setColorLabelExact(.blue, for: ordered[0].id)
        let undoAfterChange = audit.undoLastClientMarks()
        let blueAfter = try SidecarStore.read(for: shot)
        check(changedByPhotographer && undoAfterChange == 0 && blueAfter?.colorLabel == .blue,
              "D38 undo cannot overwrite later photographer label")

        // Confirm both metadata write paths reject stale proof inside the sidecar
        // transaction, even when the caller's earlier verification succeeded.
        let bothRows = Data((receipt + "\(gid),002,1,0\n").utf8)
        let bothPlan = ProofingExporter.matchClientCSV(bothRows, items: ordered, mappingDirectory: mapDir)
        guard let current = audit.current, let other = ordered.first(where: { $0.id != current.id }),
              let currentProof = bothPlan.verified[current.id], let otherProof = bothPlan.verified[other.id] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func touchOriginal(_ url: URL) throws {
            var bytes = try Data(contentsOf: url)
            bytes.append(0)
            try bytes.write(to: url, options: .atomic)
        }
        try touchOriginal(current.url)
        try touchOriginal(other.url)
        let beforeWrite = try Data(contentsOf: sideURL)
        let currentLabel = current.colorLabel
        let currentOK = audit.setColorLabelExact(.blue, for: current.id, proof: currentProof)
        let otherOK = audit.setColorLabelExact(.blue, for: other.id, proof: otherProof)
        let sameSide = try Data(contentsOf: sideURL) == beforeWrite
        check(!currentOK && !otherOK && sameSide && audit.current?.colorLabel == currentLabel
              && !FileManager.default.fileExists(atPath: SidecarStore.url(for: otherShot).path),
              "D33 both current and background sidecar transactions reject changed sources")

        let alsoRejected = !audit.setColorLabelExact(.yellow, for: current.id, proof: currentProof)
        let afterStaleCheck = try Data(contentsOf: sideURL)
        check(alsoRejected && afterStaleCheck == beforeWrite && audit.current?.colorLabel == currentLabel,
              "D43 both no-op and changed labels reject stale current proof")

        let clients = AppState()
        let reviewDir = tmp.appendingPathComponent("mixed-labels", isDirectory: true)
        try FileManager.default.createDirectory(at: reviewDir, withIntermediateDirectories: true)
        let labels: [ColorLabel] = [.none, .green, .red, .yellow, .blue, .purple, .none, .none]
        for (index, label) in labels.enumerated() {
            let photo = reviewDir.appendingPathComponent("mixed\(index).jpg")
            try writeJPEGWithGPS(to: photo, w: 150 + index, h: 120)
            var sc = Sidecar(params: EditParams(), rating: 4, picked: true, colorLabel: label)
            sc.keywords = ["旧标签", "preserve"]
            sc.params.exposure = Double(index) * 0.1
            try SidecarStore.write(sc, for: photo)
        }
        clients.openFolder(reviewDir)
        for _ in 0..<400 {
            if clients.items.count == labels.count && !clients.folderLoading && clients.source != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let mixPhotos = clients.items.sorted { $0.url.path < $1.url.path }
        guard mixPhotos.count == labels.count else { throw CocoaError(.fileReadCorruptFile) }
        let mix = try ProofingExporter.export(items: mixPhotos, to: outDir, options: optsAnon, mappingDirectory: mapDir)
        let selected = mixPhotos.indices.map { i in
            ProofingClientSelection(id: String(format: "%03d", i + 1), picked: i != 7, rating: 0, note: "", filename: "")
        }
        let mixedCSV = ProofingExporter.buildClientCSV(galleryID: mix.galleryID, selections: selected)
        try mixedCSV.write(to: auditCSV)
        let beforeLabels = try mixPhotos.map { try Data(contentsOf: SidecarStore.url(for: $0.url)) }
        let mixed = await clients.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        clients.filterClientSelection = true
        let unchangedMarked = try [1,2,3,4,5,7].allSatisfy { i in
            try Data(contentsOf: SidecarStore.url(for: mixPhotos[i].url)) == beforeLabels[i]
        }
        check(mixed?.matchedCount == 7 && mixed?.markedCount == 2 && mixed?.alreadyMarkedCount == 1
              && mixed?.preservedLabelCount == 4 && mixed?.failedCount == 0 && unchangedMarked
              && Set(clients.visiblePhotos.map(\.id)) == Set(mixPhotos.prefix(7).map(\.id)),
              "D39 mixed colors filter independently, preexisting and unselected sidecars byte-identical")
        try touchOriginal(mixPhotos[6].url)
        let restored = clients.undoLastClientMarks()
        let finalLabels = try mixPhotos.map { try SidecarStore.read(for: $0.url)! }
        check(restored == 1 && finalLabels[0].colorLabel == .none && finalLabels[6].colorLabel == .green
              && finalLabels[1].colorLabel == .green && finalLabels[2].colorLabel == .red
              && finalLabels.enumerated().allSatisfy { i, sc in
                  sc.rating == 4 && sc.picked && sc.keywords == ["旧标签","preserve"] && abs(sc.params.exposure - Double(i) * 0.1) < 0.00001
              }, "D40 undo skips replaced originals, preserves earlier green, rating, pick, keywords and edits")
        let fromDisk = ProofingExporter.matchClientCSV(mixedCSV, items: mixPhotos, mappingDirectory: mapDir)
        var external = finalLabels[0]
        external.colorLabel = .purple
        try SidecarStore.write(external, for: mixPhotos[0].url)
        let externalBytes = try Data(contentsOf: SidecarStore.url(for: mixPhotos[0].url))
        let checked = clients.applyProofingSelection(fromDisk)
        let protectedExternal = try Data(contentsOf: SidecarStore.url(for: mixPhotos[0].url)) == externalBytes
        check(checked.markedCount == 0 && checked.preservedLabelCount == 5 && protectedExternal,
              "D41 external edit made after matching is not overwritten")
        // A later manual green is no longer owned by the client's undo batch.
        let clear1 = clients.setColorLabelExact(.none, for: mixPhotos[2].id)
        let two = try ProofingExporter.export(items: [mixPhotos[2], mixPhotos[3]], to: outDir, options: optsAnon, mappingDirectory: mapDir)
        let manualSelection = ProofingClientSelection(id: "001", picked: true, rating: 0, note: "", filename: "")
        try ProofingExporter.buildClientCSV(galleryID: two.galleryID, selections: [manualSelection]).write(to: auditCSV)
        let reMarked = await clients.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        let newRed = clients.setColorLabelExact(.red, for: mixPhotos[2].id)
        let newGreen = clients.setColorLabelExact(.green, for: mixPhotos[2].id)
        let notOwned = clients.undoLastClientMarks()
        let manuallyMarked = try SidecarStore.read(for: mixPhotos[2].url)
        check(clear1 && reMarked?.markedCount == 1 && newRed && newGreen && notOwned == 0
              && manuallyMarked?.colorLabel == .green, "D44 manual green after recoloring belongs to the photographer")
        let empty = ProofingClientSelection(id: "001", picked: false, rating: 0, note: "", filename: "")
        try ProofingExporter.buildClientCSV(galleryID: two.galleryID, selections: [empty]).write(to: auditCSV)
        clients.filterClientSelection = true
        let blank = await clients.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        check(blank != nil && blank?.block == nil && blank?.matchedCount == 0
              && clients.clientSelectionIDs.isEmpty && !clients.filterClientSelection,
              "D45 valid empty receipt clears the preceding client filter")
        try ProofingExporter.buildClientCSV(galleryID: two.galleryID, selections: [manualSelection]).write(to: auditCSV)
        _ = await clients.importProofingSelection(from: auditCSV, mappingDirectory: mapDir)
        clients.filterClientSelection = true
        clients.openFolder(auditDir)
        check(clients.clientSelectionIDs.isEmpty && !clients.filterClientSelection && !clients.canUndoClientMarks,
              "D42 receipt selection and undo do not leak to the next folder")

        print("DeliverablesTest complete: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }
}
