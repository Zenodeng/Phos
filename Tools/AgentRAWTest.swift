import AppKit
import CryptoKit
import Foundation
import CoreImage
import ImageIO

// Little-endian, uncompressed, single-IFD DNG. No embedded preview.
// RGGB sensors are simulated from a chart with two spatial frequencies.
struct AgentDNGFixture {
    private static func bytes<T: FixedWidthInteger>(_ n: T) -> Data {
        withUnsafeBytes(of:n.littleEndian) { Data($0) }
    }
    private static func u16(_ n: Int) -> Data { bytes(UInt16(n)) }
    private static func u32(_ n: Int) -> Data { bytes(UInt32(n)) }

    static func write(_ url: URL, pattern: Int, width w: Int, height h: Int) throws {
        typealias Field = (tag:Int, kind:Int, count:Int, data:Data)
        var tags = [Field]()
        func short(_ t:Int, _ values:Int...) { tags.append((t,3,values.count,values.reduce(into:Data()) { $0 += u16($1) })) }
        func long(_ t:Int, _ n:Int) { tags.append((t,4,1,u32(n))) }
        func ascii(_ t:Int, _ s:String) { tags.append((t,2,s.utf8.count+1,Data(s.utf8)+Data([0]))) }
        long(254,0); long(256,w); long(257,h); short(258,16)
        short(259,1); short(262,32803); ascii(271,"Phos"); ascii(272,"Phos chart")
        long(273,0); short(274,1); short(277,1); long(278,h); long(279,2*w*h)
        short(284,1); short(33421,2,2); tags.append((33422,1,4,Data([0,1,1,2])))
        tags.append((50706,1,4,Data([1,4,0,0])))
        tags.append((50707,1,4,Data([1,1,0,0])))
        ascii(50708,"Phos chart"); short(50714,0); long(50717,16383)
        short(50719,8,8); short(50720,w-16,h-16)
        let matrix:[Int32] = [32405,-15371,-4985,-9693,18760,415,556,-2040,10572]
        tags.append((50721,10,9,matrix.reduce(into:Data()) { $0 += bytes($1)+u32(10000) }))
        tags.append((50728,5,3,Data((0..<3).flatMap { _ in [UInt8](u32(1)+u32(1)) })))
        short(50778,21)
        tags.append((50829,4,4,u32(0)+u32(0)+u32(h)+u32(w)))
        tags.append((50710,1,3,Data([0,1,2])))
        short(50711,1); short(50713,1,1)
        tags.append((50718,5,2,u32(1)+u32(1)+u32(1)+u32(1)))
        tags.sort { $0.tag < $1.tag }
        let base = 8 + 2 + 12*tags.count + 4
        var extra = Data()
        for i in tags.indices where tags[i].data.count > 4 {
            let start = base+extra.count
            extra += tags[i].data
            if extra.count % 2 != 0 { extra.append(0) }
            tags[i].data = u32(start)
        }
        var data = Data([73,73,42,0,8,0,0,0])+u16(tags.count)
        for item in tags {
            data += u16(item.tag)+u16(item.kind)+u32(item.count)
            data += item.tag == 273 ? u32(base+extra.count) : item.data
            data += Data(repeating:0,count:4-item.data.count)
        }
        data += u32(0)+extra
        let tile = pattern*7 + 12
        let rows = (0..<4).map { row -> Data in
            var line = Data()
            for x in 0..<w {
                let isBright = ((x/tile) + row/2) % 2 == 0
                let channel = (row % 2) + (x % 2)
                let value = isBright ? [11200,9100,5900][channel] : [94,111,197][channel]
                line += u16(value + x*180/w)
            }
            return line
        }
        data.reserveCapacity(data.count+2*w*h)
        for y in 0..<h { data += rows[(y/tile % 2)*2+(y%2)] }
        try data.write(to:url,options:.withoutOverwriting)
    }
}

extension AgentConnectTest {
    /// Exercise the installed executable from an isolated room. There is no
    /// camera preview or other RGB data available for the renderer to fall back to.
    @MainActor static func rawWorkflow(_ root: URL) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("synthetic",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        let width = 3024, height = 2016
        var originals = [URL:SHA256.Digest]()
        for n in 1...5 {
            let file = folder.appendingPathComponent("MOSAIC_\(n).dng")
            try AgentDNGFixture.write(file,pattern:n == 5 ? 1 : n,width:width+16,height:height+16)
            let stamp = Date(timeIntervalSince1970:1_710_000_000 + Double(n*60))
            try fm.setAttributes([.creationDate:stamp,.modificationDate:stamp],ofItemAtPath:file.path)
            originals[file] = SHA256.hash(data:try Data(contentsOf:file))
            let source = CGImageSourceCreateWithURL(file as CFURL,nil)!
            check(CGImageSourceGetCount(source) == 1 && CGImageSourceGetType(source) as String? == "com.adobe.raw-image" &&
                  CIRAWFilter(imageURL:file)?.outputImage?.extent.size == CGSize(width:width,height:height),
                  "uncompressed DNG \(n) has one RAW image, 3024 x 2016 active crop")
        }
        check(Set(originals.values).count == 4,"one duplicate among five RAW inputs")
        _ = NSApplication.shared
        let s = AppState()
        s.openFolder(folder)
        for _ in 0..<600 {
            if s.items.count == 5 && !s.folderLoading && s.source != nil && s.preview != nil { break }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        let agent = s.photoAgent, batch = agent.batch
        agent.chooseRelay(true)
        agent.startRelay()
        defer { agent.reset() }
        let id = agent.relay!.id
        agent.connect(s)
        batch.grant(s,agent:agent)
        check(batch.count == 5 && !agent.sharePreview && !agent.allowEdits && !batch.exportAllowed,
              "five DNG files authorized without previews, edits or export")
        func call(_ name:String,_ args:AgentJSON = [:]) async throws -> AgentJSON {
            var input = args
            input["shareID"] = id
            let response = try await relayRequest(name,input)
            check(!response.contains("MOSAIC_") && !response.contains(root.path) && !response.contains(id),
                  "response excludes path, original name and share ID")
            return try JSONSerialization.jsonObject(with:Data(response.utf8)) as! AgentJSON
        }
        @discardableResult func job(_ name:String,_ args:AgentJSON = [:]) async throws -> AgentJSON {
            var input = args
            let state = try await call("phos_batch_state")
            input["batchRevision"] = state["batchRevision"]
            var result = try await call(name,input)
            for _ in 0..<180 where result["running"] as? Bool == true {
                try await Task.sleep(nanoseconds:1_000_000_000)
                result = try await call("phos_batch_state")
            }
            print(name,String(decoding:try JSONSerialization.data(withJSONObject:result,options:.sortedKeys),as:UTF8.self))
            check(result["status"] as? String == "completed" && result["operation"] as? String == name &&
                  result["previewAllowed"] as? Bool == false,"completed \(name) without sharing image data")
            return result
        }
        agent.allowEdits = true
        let cull = try await job("phos_cull",["limit":3,"markPicked":true])
        let picks = s.items.filter { s.selectedPhotos.contains($0.id) }
        check(cull["analyzed"] as? Int == 5 && cull["unreadable"] as? Int == 0 && picks.count == 3 &&
              picks.allSatisfy(\.picked) && Set(picks.compactMap { originals[$0.url] }).count == 3,
              "all five mosaics analyzed, three distinct RAW selections persisted")
        let baseline = picks.map { SidecarStore.load(for:$0.url)!.params }
        let names = Set(picks.map { $0.url.deletingPathExtension().lastPathComponent })
        batch.parent = root.appendingPathComponent("deliveries",isDirectory:true)
        batch.exportAllowed = true
        func pixels() async throws -> [String:SHA256.Digest] {
            let export = try await job("phos_batch_export",["format":"png","longEdge":1200])
            let files = try fm.contentsOfDirectory(at:batch.destination!,includingPropertiesForKeys:nil).filter { $0.pathExtension == "png" }
            check(export["exported"] as? Int == 3 && export["failed"] as? Int == 0 && files.count == 3 &&
                  Set(files.map { $0.deletingPathExtension().lastPathComponent }) == names,"export includes only the three selected images")
            var digests = [String:SHA256.Digest]()
            for file in files {
                let source = CGImageSourceCreateWithURL(file as CFURL,nil)!
                let image = CGImageSourceCreateImageAtIndex(source,0,nil)!
                let meta = CGImageSourceCopyPropertiesAtIndex(source,0,nil) as? [CFString:Any]
                check(image.width == 1200 && image.height == 800 && meta?[kCGImagePropertyGPSDictionary] == nil,
                      "PNG decoded at 1200 x 800 without GPS")
                let ctx = CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:image.width*4,
                                    space:Engine.srgb,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.draw(image,in:CGRect(x:0,y:0,width:image.width,height:image.height))
                digests[file.lastPathComponent] = SHA256.hash(data:Data(bytes:ctx.data!,count:ctx.bytesPerRow*ctx.height))
            }
            check(Set(digests.values).count == 3,"three distinct pixel buffers")
            return digests
        }
        let before = try await pixels()
        try await job("phos_batch_adjust",["autoTone":true,"temperature":8])
        check(picks.allSatisfy { SidecarStore.load(for:$0.url)?.params.temperature == 8 },"per-image adjustment and common temperature applied")
        let after = try await pixels()
        check(before.allSatisfy { after[$0.key] != $0.value },"every adjusted RAW render differs from its baseline")
        try await job("phos_batch_export",["format":"tiff","longEdge":0,"indices":[batch.selected[0]]])
        let files = try fm.contentsOfDirectory(at:batch.destination!,includingPropertiesForKeys:nil).filter { $0.pathExtension == "tiff" }
        check(files.count == 1 && names.contains(files[0].deletingPathExtension().lastPathComponent),"one selected original exported without resizing")
        let tiff = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(files[0] as CFURL,nil)!,0,nil)!
        check(tiff.width == width && tiff.height == height,"full-resolution TIFF 3024 x 2016, \(tiff.bitsPerComponent) bits per component")
        try await job("phos_batch_undo")
        let restored = try await pixels()
        check(before == restored && picks.map { SidecarStore.load(for:$0.url)!.params } == baseline,
              "undo restored all RAW edit parameters and every rendered sRGB pixel")
        let others = s.items.filter { !s.selectedPhotos.contains($0.id) }
        check(others.count == 2 && others.allSatisfy { SidecarStore.load(for:$0.url) == nil },"no sidecar for unselected DNGs")
        let intact = try originals.allSatisfy { SHA256.hash(data:try Data(contentsOf:$0.key)) == $0.value }
        check(intact,"all five original DNGs byte-identical")
        agent.reset()
        _ = try await relayRequest("phos_batch_state",["shareID":id],fails:true)
    }
}
