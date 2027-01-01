import Foundation
import CoreGraphics
import CoreImage
import CoreML
import ImageIO
import UniformTypeIdentifiers
@testable import InteractionKit

@main
struct LightTierAITest {
    static var passed = 0
    static var failed = 0

    static func check(_ cond: Bool, _ msg: String) {
        if cond {
            passed += 1
            print("  [PASS] \(msg)")
        } else {
            failed += 1
            print("  [FAIL] \(msg)")
        }
        fflush(stdout)
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<n {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let d = sqrtf(na) * sqrtf(nb)
        return d > 1e-12 ? dot / d : 0
    }

    static func loadCG(_ url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 640
        ] as CFDictionary)
    }

    static func makeSynthPortraitLikeCI() -> CIImage {
        let w = 400, h = 300
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.78, green: 0.88, blue: 0.98, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 150, width: w, height: 150))
        ctx.setFillColor(red: 0.22, green: 0.26, blue: 0.22, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: 150))
        ctx.setFillColor(red: 0.88, green: 0.65, blue: 0.50, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: 150, y: 80, width: 100, height: 120))
        return CIImage(cgImage: ctx.makeImage()!)
    }

    static func collectSamplePhotoURLs() -> [URL] {
        let masters = URL(fileURLWithPath: "Resources/Models/PhotoMasters")
        guard let en = try? FileManager.default.contentsOfDirectory(at: masters, includingPropertiesForKeys: nil) else {
            return []
        }
        return en.filter { $0.pathExtension.lowercased() == "jpg" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    @MainActor static func main() throws {
        let args = CommandLine.arguments
        func arg(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        guard let modelsOut = arg("--parity-dir"), let v1ModelPath = arg("--v1-model") else {
            fputs("Usage: test_light_tier_ai.sh --parity-dir DIR --v1-model V1.mlmodelc [--v3-model V3.mlmodelc]\n", stderr)
            exit(2)
        }
        let v3ModelPath = arg("--v3-model") ?? "Resources/Models/AestheticBase.mlmodelc"
        guard FileManager.default.fileExists(atPath: v1ModelPath),
              FileManager.default.fileExists(atPath: v3ModelPath) else {
            fputs("Both baseline and new compiled models are required.\n", stderr)
            exit(2)
        }

        print("== Phos Light-Tier AI Verification ==")

        // 1. Chinese-CLIP WordPiece + Text/Image Core ML Parity
        print("\n[1] Chinese-CLIP WordPiece & Core ML Parity")
        check(SemanticSearchEngine.isCLIPInstalled, "CLIPImage / CLIPText / CLIPVocab 均已安装就绪")
        let clipParityURL = URL(fileURLWithPath: modelsOut).appendingPathComponent("clip_parity.json")
        if let raw = try? Data(contentsOf: clipParityURL),
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let texts = obj["texts"] as? [[String: Any]],
           let synthRef = (obj["synth_image_embedding"] as? [Double])?.map(Float.init) {
            var tokHits = 0
            var minTextCos: Float = 1.0
            for item in texts {
                guard let t = item["text"] as? String,
                      let refIDs = (item["input_ids"] as? [Int])?.map(Int32.init),
                      let refMask = (item["attention_mask"] as? [Int])?.map(Int32.init),
                      let refEmb = (item["embedding"] as? [Double])?.map(Float.init),
                      let (gotIDs, gotMask) = CoreMLSemanticSearchEngine.shared.tokenize(t) else {
                    continue
                }
                if gotIDs == refIDs && gotMask == refMask { tokHits += 1 }
                else {
                    print("    TOKEN MISMATCH for '\(t)': got=\(gotIDs.prefix(12)) ref=\(refIDs.prefix(12))")
                }
                if let gotEmb = CoreMLSemanticSearchEngine.shared.encodeText(t) {
                    let c = cosine(gotEmb, refEmb)
                    if c < minTextCos { minTextCos = c }
                } else {
                    minTextCos = -1
                }
            }
            check(tokHits == texts.count, "Swift WordPiece 分词器与 HuggingFace 逐位一致 (\(tokHits)/\(texts.count))")
            check(minTextCos > 0.98, String(format: "CLIPText INT8 Core ML 与 PyTorch 最小余弦=%.4f (> 0.98)", minTextCos))

            let imgSize = CoreMLSemanticSearchEngine.imageSize
            let plane = imgSize * imgSize
            var planar = [Float](repeating: 0, count: 3 * plane)
            let mean = CoreMLSemanticSearchEngine.imageMean
            let std = CoreMLSemanticSearchEngine.imageStd
            for y in 0..<imgSize {
                let yy = Float(y) / Float(imgSize - 1)
                for x in 0..<imgSize {
                    let xx = Float(x) / Float(imgSize - 1)
                    let r = min(1, max(0, xx))
                    let g = min(1, max(0, yy))
                    let b = min(1, max(0, 0.5 * (1 - xx + yy)))
                    let i = y * imgSize + x
                    planar[i] = (r - mean[0]) / std[0]
                    planar[plane + i] = (g - mean[1]) / std[1]
                    planar[2 * plane + i] = (b - mean[2]) / std[2]
                }
            }
            let imgCos = CoreMLSemanticSearchEngine.shared.encodeImagePlanar(planar).map { cosine($0, synthRef) } ?? -1
            check(imgCos > 0.98, String(format: "CLIPImage INT8 Core ML 与 PyTorch 合成图余弦=%.4f (> 0.98)", imgCos))

            // 跨模态区分度验证：使用馆藏 CC0 图片（若存在）与合成颜色图比较语义检索得分
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            func solidCG(r: CGFloat, g: CGFloat, b: CGFloat) -> CGImage {
                let ctx = CGContext(data: nil, width: 224, height: 224, bitsPerComponent: 8, bytesPerRow: 224 * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 224, height: 224))
                return ctx.makeImage()!
            }
            let redImg = solidCG(r: 0.92, g: 0.12, b: 0.10)
            let blueImg = solidCG(r: 0.10, g: 0.35, b: 0.92)
            if let vRed = CoreMLSemanticSearchEngine.shared.encodeImage(redImg),
               let vBlue = CoreMLSemanticSearchEngine.shared.encodeImage(blueImg),
               let qRed = CoreMLSemanticSearchEngine.shared.encodeText("红色"),
               let qBlue = CoreMLSemanticSearchEngine.shared.encodeText("蓝色") {
                let rr = cosine(vRed, qRed), br = cosine(vBlue, qRed)
                let bb = cosine(vBlue, qBlue), rb = cosine(vRed, qBlue)
                check(rr > br && bb > rb,
                      String(format: "Chinese-CLIP 跨模态区分度正确 (红色: 红=%.3f>蓝=%.3f | 蓝色: 蓝=%.3f>红=%.3f)", rr, br, bb, rb))
            } else {
                check(false, "Chinese-CLIP 图像/文本编码返回 nil")
            }

            // 端到端 Query 集成测试（clipVectorB64 命中）
            if let vRed = CoreMLSemanticSearchEngine.shared.encodeImage(redImg) {
                var m = PhotoCullMetrics()
                m.clipVectorB64 = CoreMLSemanticSearchEngine.encodeVectorB64(vRed)
                let q = SemanticSearchEngine.Query("red background")
                let ok = q.matches(metrics: m, fileName: "IMG_0001.JPG", keywords: [], camera: "", lens: "")
                print("    INFO Query('red background') matched red synth via CLIP = \(ok)")
                check(ok, "CLIP 查询命中无文件名关键词的红色合成图")
                check(m.clipVectorB64 != nil && CoreMLSemanticSearchEngine.decodeVectorB64(m.clipVectorB64!).count == 512,
                      "PhotoCullMetrics.clipVectorB64 FP16 Base64 往返 512 维正确")
            }
        } else {
            check(false, "未能读取 \(clipParityURL.path)")
        }

        // 2. FaceEmbedding Core ML Parity & Backend Cache Isolation
        print("\n[2] FaceEmbedding Core ML Parity & Cache Backend Switch")
        check(CoreMLFaceEmbeddingEngine.shared.isModelInstalled, "FaceEmbedding.mlmodelc 已安装就绪")
        let faceParityURL = URL(fileURLWithPath: modelsOut).appendingPathComponent("face_parity.json")
        if let raw = try? Data(contentsOf: faceParityURL),
           let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
           let inSize = obj["input_size"] as? Int,
           let synthRef = (obj["synth_embedding"] as? [Double])?.map(Float.init) {
            let plane = inSize * inSize
            var planar = [Float](repeating: 0, count: 3 * plane)
            for y in 0..<inSize {
                let yy = Float(y) / Float(inSize - 1) * 2 - 1
                for x in 0..<inSize {
                    let xx = Float(x) / Float(inSize - 1) * 2 - 1
                    let i = y * inSize + x
                    planar[i] = 0.5 * xx
                    planar[plane + i] = 0.5 * yy
                    planar[2 * plane + i] = 0
                }
            }
            if let got = CoreMLFaceEmbeddingEngine.shared.predictRawPlanar(planar, side: inSize) {
                let c = cosine(got, synthRef)
                check(got.count == 512 && c > 0.98,
                      String(format: "FaceEmbedding INT8 Core ML 与 PyTorch 合成张量余弦=%.4f (dim=%d, > 0.98)", c, got.count))
            } else {
                check(false, "FaceEmbedding 推理返回 nil")
            }
        } else {
            check(false, "未能读取 \(faceParityURL.path)")
        }

        // 3. ForegroundMatting IS-Net Soft Mask Verification
        print("\n[3] ForegroundMatting (IS-Net) Soft Mask")
        check(CoreMLForegroundEngine.shared.isModelInstalled, "ForegroundMatting.mlmodelc 已安装就绪")
        let synthScene = makeSynthPortraitLikeCI()
        if let synthCG = Engine.ctx.createCGImage(synthScene, from: synthScene.extent, format: .RGBA8, colorSpace: Engine.srgb),
           let fgMask = CoreMLForegroundEngine.shared.predict(cg: synthCG, targetExtent: synthScene.extent) {
            var rgba = [UInt8](repeating: 0, count: 400 * 300 * 4)
            Engine.ctx.render(fgMask, toBitmap: &rgba, rowBytes: 400 * 4, bounds: synthScene.extent, format: .RGBA8, colorSpace: Engine.srgb)
            var sum = 0.0, hi = 0
            for i in stride(from: 0, to: rgba.count, by: 4) {
                let v = Double(rgba[i]) / 255.0
                sum += v
                if rgba[i] > 180 { hi += 1 }
            }
            let mean = sum / Double(400 * 300)
            check(mean > 0.01 && mean < 0.99 && hi > 100,
                  String(format: "IS-Net 合成人像输出有效软蒙版 (mean=%.3f, highPx=%d)", mean, hi))
        } else {
            check(false, "IS-Net 推理返回 nil 或空蒙版")
        }

        // Also test on real CC0 photo master if available
        let samples = collectSamplePhotoURLs()
        if let firstURL = samples.first, let realCG = loadCG(firstURL) {
            let t0 = CFAbsoluteTimeGetCurrent()
            let rExtent = CGRect(x: 0, y: 0, width: realCG.width, height: realCG.height)
            let realMask = CoreMLForegroundEngine.shared.predict(cg: realCG, targetExtent: rExtent)
            let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            check(realMask != nil, String(format: "IS-Net 真实 CC0 样本 (%@) 推理成功 (%.1f ms)", firstURL.lastPathComponent, ms))
        }

        // 4. AestheticBase v1 vs v3 Burst Consistency & Local Scalars & PersonalStyle Anti-Collapse
        print("\n[4] AestheticBase 一致性 & PersonalStyle 3 偏暗样片防崩坏")
        func meanAbsOutputDiff(_ modelURL: URL, ci: CIImage) -> (evDiff: Double, labDiff: Double, embCos: Double, localActive: Bool)? {
            NeuralAestheticEngine.shared.setModelOverride(modelURL)
            defer { NeuralAestheticEngine.shared.setModelOverride(nil) }
            let darker = ci.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.35])
            let brighter = ci.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.35])
            guard let pa = NeuralAestheticEngine.shared.predict(for: darker, base: EditParams(), style: .auto),
                  let pb = NeuralAestheticEngine.shared.predict(for: brighter, base: EditParams(), style: .auto) else {
                return nil
            }
            let ra = Engine.render(darker, pa.params)
            let rb = Engine.render(brighter, pb.params)
            let ext = CGRect(x: 0, y: 0, width: 64, height: 64)
            func meanL(_ img: CIImage) -> [Double] {
                let s = img.cropped(to: img.extent)
                    .transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
                    .transformed(by: CGAffineTransform(scaleX: 64 / max(1, img.extent.width), y: 64 / max(1, img.extent.height)))
                var buf = [UInt8](repeating: 0, count: 64 * 64 * 4)
                Engine.ctx.render(s, toBitmap: &buf, rowBytes: 64 * 4, bounds: ext, format: .RGBA8, colorSpace: Engine.srgb)
                var out = [Double](repeating: 0, count: 64 * 64)
                for i in 0..<(64 * 64) {
                    out[i] = (0.2126 * Double(buf[i * 4]) + 0.7152 * Double(buf[i * 4 + 1]) + 0.0722 * Double(buf[i * 4 + 2])) / 255.0
                }
                return out
            }
            let la = meanL(ra), lb = meanL(rb)
            let lDiff = zip(la, lb).map { abs($0 - $1) }.reduce(0, +) / Double(la.count)
            let embCos = Double(cosine(pa.embedding256, pb.embedding256))
            let ls = pa.localScalars
            let finiteAll = [ls.skyExposure, ls.skyHighlights, ls.skySaturation, ls.skyDehaze,
                             ls.subjectExposure, ls.subjectShadows, ls.subjectContrast, ls.subjectClarity,
                             ls.faceExposure, ls.faceShadows, ls.faceHighlights, ls.faceSaturation].allSatisfy { $0.isFinite }
            let localActive = finiteAll && (ls != AestheticLocalScalars())
            return (abs(pa.params.exposure - pb.params.exposure), lDiff, embCos, localActive)
        }

        let probeImgs = samples.prefix(24).compactMap { loadCG($0).map(CIImage.init(cgImage:)) }
        let testCIs = probeImgs.isEmpty ? [synthScene] : probeImgs
        do {
            let v3Path = v3ModelPath
            let v1URL = URL(fileURLWithPath: v1ModelPath)
            let v3URL = URL(fileURLWithPath: v3Path)
            var v1Diffs: [Double] = [], v3Diffs: [Double] = []
            var v1EmbCos: [Double] = [], v3EmbCos: [Double] = []
            var v1LocalCnt = 0, v3LocalCnt = 0
            for ci in testCIs {
                if let d1 = meanAbsOutputDiff(v1URL, ci: ci) {
                    v1Diffs.append(d1.labDiff)
                    v1EmbCos.append(d1.embCos)
                    if d1.localActive { v1LocalCnt += 1 }
                }
                if let d3 = meanAbsOutputDiff(v3URL, ci: ci) {
                    v3Diffs.append(d3.labDiff)
                    v3EmbCos.append(d3.embCos)
                    if d3.localActive { v3LocalCnt += 1 }
                }
            }
            let m1 = v1Diffs.reduce(0, +) / Double(max(1, v1Diffs.count))
            let m3 = v3Diffs.reduce(0, +) / Double(max(1, v3Diffs.count))
            let c1 = v1EmbCos.reduce(0, +) / Double(max(1, v1EmbCos.count))
            let c3 = v3EmbCos.reduce(0, +) / Double(max(1, v3EmbCos.count))
            print(String(format: "    INFO ±0.35 EV 连拍对比 (n=%d): lumaDiff v1=%.4f vs v3=%.4f | embCos v1=%.4f vs v3=%.4f | localActive v1=%d vs v3=%d",
                         v3Diffs.count, m1, m3, c1, c3, v1LocalCnt, v3LocalCnt))
            check(v1Diffs.count == 24 && v3Diffs.count == 24, "两版模型均完成 24 张连拍扰动对照")
            check(!v3Diffs.isEmpty && m3 < 0.040,
                  String(format: "AestheticBase v3 ±0.35 EV 连拍亮度漂移 < 4%% (实测 %.4f vs v1 %.4f)", m3, m1))
            check(!v3EmbCos.isEmpty && c3 > 0.85 && c3 >= c1 - 0.02,
                  String(format: "AestheticBase v3 256 维嵌入扰动余弦不变性与基线持平 (实测 %.4f vs v1 %.4f)", c3, c1))
            check(v3LocalCnt > 0,
                  String(format: "AestheticBase v3 12 维 local_scalars 局部头有效激活 (%d/%d 张)", v3LocalCnt, v3Diffs.count))
        }

        // PersonalStyleEngine 3 偏暗样片防崩坏对照（有底座缓存 vs 无底座缓存）
        let anchorModelPath = v3ModelPath
        if FileManager.default.fileExists(atPath: anchorModelPath) {
            NeuralAestheticEngine.shared.setModelOverride(URL(fileURLWithPath: anchorModelPath))
        }
        let darkTargets: [Double] = [-1.4, -1.6, -1.2]
        var anchoredEx: [PersonalStyleExemplar] = []
        var legacyEx: [PersonalStyleExemplar] = []
        for (i, ev) in darkTargets.enumerated() {
            var p = EditParams()
            p.exposure = ev
            let featAnchor = PersonalStyleEngine.extractFeature(from: synthScene)
            var featLegacy = featAnchor
            featLegacy.baseAestheticParams = nil
            featLegacy.baseAestheticEmbedding = nil
            let sum = StyleTargetSummary(targetMedianLuma: 0.22, targetMeanA: 0, targetMeanB: 0, targetSkinLuma: nil)
            anchoredEx.append(PersonalStyleExemplar(fileName: "d\(i).jpg", sceneRaw: "other", feature: featAnchor, targetSummary: sum, params: p))
            legacyEx.append(PersonalStyleExemplar(fileName: "d\(i).jpg", sceneRaw: "other", feature: featLegacy, targetSummary: sum, params: p))
        }
        let qAnchor = PersonalStyleEngine.extractFeature(from: synthScene)
        NeuralAestheticEngine.shared.setModelOverride(nil)
        var qLegacy = qAnchor
        qLegacy.baseAestheticParams = nil
        qLegacy.baseAestheticEmbedding = nil
        let resAnchor = PersonalStyleEngine.predictAnchoredKNN(exemplars: anchoredEx, queryFeature: qAnchor, base: EditParams())
        let resLegacy = PersonalStyleEngine.predictAnchoredKNN(exemplars: legacyEx, queryFeature: qLegacy, base: EditParams())
        check(qAnchor.baseAestheticParams?.count == 52 && abs(resAnchor.params.exposure) < abs(resLegacy.params.exposure),
              String(format: "PersonalStyleEngine 3 偏暗样片防崩坏生效 (底座锚定 %.2f EV vs 旧版 %.2f EV)", resAnchor.params.exposure, resLegacy.params.exposure))

        // 5. FaceIndexStoreData 后端切换与 512/128 隔离验证
        print("\n[5] FaceClusterEngine 512/128 后端隔离与 mergeClusters 动态维度")
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-lt-face-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let idxURL = tmpDir.appendingPathComponent("face-index.json")
        let fakeImgURL = tmpDir.appendingPathComponent("blank.jpg")
        let cs5 = CGColorSpace(name: CGColorSpace.sRGB)!
        let c5 = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256, space: cs5, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c5.setFillColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1); c5.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let dst5 = CGImageDestinationCreateWithURL(fakeImgURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dst5, c5.makeImage()!, nil)
        CGImageDestinationFinalize(dst5)

        let fe = FaceClusterEngine()
        var oldStore = FaceIndexStoreData()
        oldStore.embeddingBackend = nil
        let v128 = [Float](repeating: 1.0 / sqrtf(128), count: 128)
        let fPath = fakeImgURL.standardizedFileURL.path
        oldStore.photos[fPath] = IndexedPhotoFaces(
            photoPath: fPath,
            fileIdentity: OrganizeDirectoryIdentity.fileID(fakeImgURL) ?? "x",
            faces: [DetectedFaceRecord(id: "\(fPath)#0", photoPath: fPath, box: FaceBox(x: 0.2, y: 0.2, w: 0.3, h: 0.3), vector: v128)],
            savedAt: 1_700_000_000
        )
        fe.saveStore(oldStore, to: idxURL)
        _ = fe.indexAndCluster(urls: [fakeImgURL], indexURL: idxURL)
        let migrated = fe.loadStore(from: idxURL)
        check(migrated.embeddingBackend == CoreMLFaceEmbeddingEngine.backendID && (migrated.photos[fPath]?.faces.isEmpty == true),
              "旧 128 维索引在启用 512 维人脸模型后自动标记后端并重提")

        let v512A = FaceClustering.normalize((0..<512).map { $0 < 256 ? 1.0 : 0.0 })
        let v512B = FaceClustering.normalize((0..<512).map { $0 >= 256 ? 1.0 : 0.0 })
        var s512 = FaceIndexStoreData()
        s512.embeddingBackend = CoreMLFaceEmbeddingEngine.backendID
        let id1 = UUID(), id2 = UUID()
        s512.photos["/a.jpg"] = IndexedPhotoFaces(photoPath: "/a.jpg", fileIdentity: "a", faces: [DetectedFaceRecord(id: "/a.jpg#0", photoPath: "/a.jpg", box: FaceBox(x: 0, y: 0, w: 0.5, h: 0.5), vector: v512A)], savedAt: 1)
        s512.photos["/b.jpg"] = IndexedPhotoFaces(photoPath: "/b.jpg", fileIdentity: "b", faces: [DetectedFaceRecord(id: "/b.jpg#0", photoPath: "/b.jpg", box: FaceBox(x: 0, y: 0, w: 0.5, h: 0.5), vector: v512B)], savedAt: 1)
        s512.clusters = [
            PersonCluster(id: id1, name: "A", representativeFaceID: "/a.jpg#0", representativePhotoPath: "/a.jpg", representativeBox: FaceBox(x: 0, y: 0, w: 0.5, h: 0.5), faceIDs: ["/a.jpg#0"], photoPaths: ["/a.jpg"], centroid: v512A),
            PersonCluster(id: id2, name: "B", representativeFaceID: "/b.jpg#0", representativePhotoPath: "/b.jpg", representativeBox: FaceBox(x: 0, y: 0, w: 0.5, h: 0.5), faceIDs: ["/b.jpg#0"], photoPaths: ["/b.jpg"], centroid: v512B),
        ]
        fe.saveStore(s512, to: idxURL)
        let merged512 = fe.mergeClusters(sourceID: id2, into: id1, indexURL: idxURL)
        check(merged512.count == 1 && merged512[0].centroid.count == 512,
              "mergeClusters 动态支持 512 维质心合并 (dim=\(merged512.first?.centroid.count ?? 0))")

        print("\n== Summary: \(passed) passed, \(failed) failed ==")
        if failed > 0 || passed < 19 { exit(1) }
    }
}
