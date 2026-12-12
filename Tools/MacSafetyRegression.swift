import AppKit
import CoreImage
import CryptoKit

@testable import InteractionKit

@main struct MacSafetyRegression {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    var checks = 0
    func check(_ ok: Bool, _ message: String) {
      if !ok {
        print("FAIL", message)
        fflush(stdout)
        exit(1)
      }
      checks += 1
      print("PASS", message)
      fflush(stdout)
    }
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(
      "Phos-Safety-\(UUID())", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    func fixture(_ name: String, _ n: Int, jpg: Bool = false) throws -> URL {
      let dir = root.appendingPathComponent(name, isDirectory: true)
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      for i in 0..<n {
        let img = CIImage(color: CIColor(red: 0.2, green: 0.35, blue: CGFloat(i) / 3)).cropped(
          to: CGRect(x: 0, y: 0, width: 480, height: 320))
        let url = dir.appendingPathComponent("\(i)").appendingPathExtension(jpg ? "jpg" : "png")
        let dst = CGImageDestinationCreateWithURL(
          url as CFURL, (jpg ? "public.jpeg" : "public.png") as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, Engine.ctx.createCGImage(img, from: img.extent)!, nil)
        precondition(CGImageDestinationFinalize(dst))
      }
      return dir.resolvingSymlinksInPath()
    }
    func wait(_ s: AppState) async throws {
      for _ in 0..<800 {
        if let f = s.previewFrame, f.key.photoID == s.current?.id, !s.previewing, s.source != nil {
          return
        }
        try await Task.sleep(nanoseconds: 15_000_000)
      }
      throw NSError(domain: "fixture timeout", code: 1)
    }
    func size(_ url: URL) -> Int {
      CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithURL(url as CFURL, nil)!, 0, nil)!.width
    }
    func hash(_ url: URL) throws -> String {
      String(SHA256.hash(data: try Data(contentsOf: url)).description.suffix(16))
    }
    let dir = try fixture("export", 1)
    let a = AppState()
    a.openFolder(dir)
    try await wait(a)
    let url = a.current!.url
    let before = try hash(url)
    let w = size(url)
    var settings = ExportSettings()
    settings.format = "png"
    settings.maxLongEdge = 128
    let planned = AppState.resolveBatchExportDestinations(for: a.items, in: dir, format: "png")
      .first!
    print("PLAN", planned.path, "source", url.path, "root", root.path)
    fflush(stdout)
    precondition(
      planned.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/")
        && url.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"))
    await a.batchExport(items: a.items, to: dir, settings: settings)
    print(
      "EXPORT same folder:", a.status, "source width", w, "->", size(url), "hash", before, "->",
      try hash(url))
    fflush(stdout)
    let after = try hash(url)
    check(
      after == before && size(planned) == 128 && planned.lastPathComponent == "0-2.png",
      "PNG source is unchanged and a numbered export exists")
    await a.batchExport(items: a.items, to: dir, settings: settings)
    check(
      fm.fileExists(atPath: dir.appendingPathComponent("0-3.png").path),
      "repeat export preserves previous outputs")
    a.exportCurrent(to: url)
    check(
      !a.exportRunning && a.workflowError != nil, "single export cannot replace a library source")
    let alias = root.appendingPathComponent("alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: dir)
    a.workflowError = nil
    a.exportCurrent(to: alias.appendingPathComponent(url.lastPathComponent))
    check(!a.exportRunning && a.workflowError != nil, "single export catches a symlinked directory")
    let outputDir = try fixture("existing", 0)
    let existing = outputDir.appendingPathComponent("0.PNG")
    try Data("unrelated".utf8).write(to: existing)
    await a.batchExport(items: a.items, to: outputDir, settings: settings)
    let preserved = try Data(contentsOf: existing)
    check(
      preserved == Data("unrelated".utf8)
        && size(outputDir.appendingPathComponent("0-2.png")) == 128,
      "case-only conflicts keep existing unrelated files")
    let jd = try fixture("jpegExport", 1, jpg: true)
    let j = AppState()
    j.openFolder(jd)
    try await wait(j)
    let ju = j.current!.url
    let jw = size(ju)
    var js = ExportSettings()
    js.maxLongEdge = 256
    precondition(
      ju.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"))
    await j.batchExport(items: j.items, to: jd, settings: js)
    print("JPEG default format, source width", jw, "->", size(ju), j.status)
    check(
      size(ju) == jw && size(jd.appendingPathComponent("0-2.jpg")) == 256,
      "JPEG source is unchanged")
    let b = AppState()
    b.openFolder(try fixture("copies", 2))
    try await wait(b)
    let master = b.current!.url
    b.createVirtualCopy()
    try await wait(b)
    let vc = b.current!.id
    var p = b.params
    p.exposure = 1.25
    b.commit(p)
    b.setKeywords(["sample"])
    b.createSnapshot(name: "vc test")
    print(
      "COPY memory", b.currentKeywords, b.snapshots.map { $0.name }, "disk",
      SidecarStore.load(for: master)!.keywords,
      SidecarStore.load(for: master)!.snapshots.map { $0.name })
    _ = b.select(0)
    try await wait(b)
    print(
      "RETURN keywords", b.currentKeywords, "item", b.current!.keywords, "snapshots",
      b.snapshots.count)
    check(
      b.currentKeywords == ["sample"] && b.snapshots.isEmpty,
      "keywords shared while snapshots stay independent")
    _ = b.select(1)
    try await wait(b)
    check(b.snapshots.map { $0.name } == ["vc test"], "virtual copy snapshots survive reselect")
    _ = b.select(0)
    try await wait(b)
    b.setRating(5, for: vc)
    b.renameVirtualCopy(vc, name: "client")
    let rated = SidecarStore.load(for: master)!.virtualCopies[0]
    b.setRating(3)
    let saved = SidecarStore.load(for: master)!.virtualCopies[0]
    print(
      "COPY after master edit:", rated.rating, rated.name, "->", saved.rating, saved.name, "UI",
      b.items[1].rating, b.items[1].virtualCopyName ?? "")
    check(saved.name == "client" && saved.rating == 5, "master save preserves renamed, rated copy")
    let legacyDir = try fixture("legacy", 0)
    let legacy = b.runOrganizeFiles(
      urls: [master], to: legacyDir, operation: .copy, conflictPolicy: .skip)
    check(legacy?.succeeded == 1, "legacy organizer accepts shared paths")
    _ = b.select(2)
    try await wait(b)
    b.selectedPhotos = [vc]
    let targets = b.syncTargets(useCopied: false)
    var sync = b.params
    sync.exposure = -1.75
    b.commit(sync)
    await b.synchronize(b.params, targets: targets, groups: [.tone])
    let sc = SidecarStore.load(for: master)!
    print(
      "SYNC only VC targeted:", b.status, "master", sc.params.exposure, "copy",
      sc.virtualCopies[0].params.exposure)
    check(
      sc.params.exposure == 0 && sc.virtualCopies[0].params.exposure == -1.75,
      "sync targets copy only")
    check(
      sc.snapshots.isEmpty && sc.virtualCopies[0].snapshots.count == 2,
      "pre-sync snapshot belongs to the target copy")
    b.selectedPhotos = [b.items[0].id]
    sync.exposure = 0.4
    await b.synchronize(sync, targets: b.syncTargets(useCopied: false), groups: [.tone])
    let justMaster = SidecarStore.load(for: master)!
    check(
      justMaster.params.exposure == 0.4 && justMaster.virtualCopies[0].params.exposure == -1.75,
      "master-only sync preserves virtual copy")
    b.selectedPhotos.insert(vc)
    b.selectedPhotos.insert(b.items[0].id)
    sync.exposure = 0.75
    await b.synchronize(sync, targets: b.syncTargets(useCopied: false), groups: [.tone])
    let both = SidecarStore.load(for: master)!
    check(
      both.params.exposure == 0.75 && both.virtualCopies[0].params.exposure == 0.75,
      "sync master and copy in one selection")
    _ = b.select(1)
    try await wait(b)
    b.comparePrimaryID = vc
    b.selectedPhotos = [vc]
    b.deleteVirtualCopy()
    check(
      b.current?.id == b.items[0].id && b.selectedPhotos.isEmpty && b.comparePrimaryID == nil,
      "deletion clears selection and comparison")
    print(
      "DELETE selection", b.selectedPhotos.count, "available", b.exportItems(for: .selected).count)
    let c = AppState()
    c.openFolder(try fixture("move", 3))
    try await wait(c)
    _ = c.select(1)
    try await wait(c)
    var adjusted = c.params
    adjusted.exposure = 1.6
    c.commit(adjusted)
    try await wait(c)
    let cur = c.current!
    let neighbor = c.items[2]
    let first = c.items[0]
    let dest = try fixture("dest", 0)
    let moved = c.runOrganizeGrouped(
      items: [first], to: dest, grouping: .flat, operation: .move, conflictPolicy: .autoNumber)
    print(
      "MOVE before", cur.url.lastPathComponent, "moved", moved?.succeeded ?? -1, "after",
      c.current?.url.lastPathComponent ?? "nil", "preview matches?",
      c.previewFrame?.key.photoID == c.current?.id)
    try await Task.sleep(nanoseconds: 250_000_000)
    c.setRating(4)
    print(
      "MOVE after rating: neighbor exposure",
      SidecarStore.load(for: neighbor.url)?.params.exposure as Any, "rating",
      SidecarStore.load(for: neighbor.url)?.rating as Any)
    let fresh = AppState()
    fresh.openFolder(cur.url.deletingLastPathComponent())
    try await wait(fresh)
    _ = fresh.select(
      fresh.items.firstIndex { $0.url.lastPathComponent == neighbor.url.lastPathComponent }!)
    try await wait(fresh)
    print(
      "MOVE reopen neighbor", fresh.current!.url.lastPathComponent, "exposure",
      fresh.params.exposure, "rating", fresh.current!.rating)
    check(
      moved?.succeeded == 1 && c.current?.id == cur.id && c.previewFrame?.key.photoID == cur.id,
      "move preserves current photo identity")
    check(
      fresh.params.exposure == 0 && fresh.current?.rating == 0
        && SidecarStore.load(for: cur.url)?.rating == 4,
      "rating after move never contaminates neighbor")
    let d = AppState()
    let xd = try fixture("xmp", 2)
    let xu = xd.appendingPathComponent("1.png")
    var xp = EditParams()
    xp.exposure = 1.9
    try XMPSidecar.write(Sidecar(params: xp), for: xu)
    d.openFolder(xd)
    try await wait(d)
    let target = d.items.first { $0.url.lastPathComponent == "1.png" }!
    let oldX = XMPSidecar.read(for: xu)?.params.exposure
    d.setRating(4, for: target.id)
    _ = d.select(1)
    try await wait(d)
    print(
      "XMP-only inactive rating: original XMP", oldX as Any, "loaded exposure", d.params.exposure,
      "json", SidecarStore.load(for: xu)?.params.exposure as Any)
    check(d.params.exposure == 1.9 && d.current?.rating == 4, "rating imports existing XMP edits")
    let e = AppState()
    let ed = try fixture("folder-xmp", 2)
    for i in 0..<2 {
      try XMPSidecar.write(Sidecar(params: xp), for: ed.appendingPathComponent("\(i).png"))
    }
    e.openFolder(ed)
    try await wait(e)
    let eu = e.current!.url
    print(
      "XMP pre folder export", XMPSidecar.read(for: eu)?.params.exposure as Any, "UI",
      e.params.exposure, "hadJSON", SidecarStore.load(for: eu) != nil)
    let previousXMP = try hash(XMPSidecar.url(for: eu))
    e.exportFolderXMP()
    print(
      "XMP post folder export", e.status, XMPSidecar.read(for: eu)?.params.exposure as Any, "UI",
      e.params.exposure)
    _ = e.select(1)
    try await wait(e)
    _ = e.select(0)
    try await wait(e)
    print("XMP after reselect", e.params.exposure)
    let currentXMP = try hash(XMPSidecar.url(for: eu))
    check(
      e.params.exposure == 1.9 && previousXMP == currentXMP,
      "XMP-only folder export preserves exact bytes")
    let f = AppState()
    let fd = try fixture("rename", 2)
    f.openFolder(fd)
    try await wait(f)
    let orig = f.current!.url
    let renamed = orig.deletingLastPathComponent().appendingPathComponent("new.png")
    let row = BatchRenamePreviewRow(
      id: f.current!.id, sourceURL: orig, destinationURL: renamed,
      originalName: orig.lastPathComponent, newName: "new.png", conflictReason: nil)
    let rename = f.applyBatchRename(rows: [row])
    var edit = f.params
    edit.exposure = 1.3
    f.commit(edit)
    try await wait(f)
    let blocked = SidecarStore.url(for: orig)
    let marker = Data("external edits".utf8)
    try marker.write(to: blocked, options: .withoutOverwriting)
    let refused = f.undoLastBatchRename()
    let intact = try Data(contentsOf: blocked)
    check(
      !refused && intact == marker && fm.fileExists(atPath: renamed.path)
        && SidecarStore.load(for: renamed)?.params.exposure == 1.3,
      "undo refuses occupied sidecar and keeps both records")
    try fm.removeItem(at: blocked)
    f.workflowError = nil
    let undo = f.undoLastBatchRename()
    print(
      "RENAME undo", rename, undo, "original sidecar",
      SidecarStore.load(for: orig)?.params.exposure as Any, "orphan",
      SidecarStore.load(for: renamed)?.params.exposure as Any)
    _ = f.select(1)
    try await wait(f)
    _ = f.select(0)
    try await wait(f)
    print("RENAME after reselect", f.params.exposure)
    check(
      rename && undo && f.params.exposure == 1.3 && SidecarStore.load(for: renamed) == nil,
      "undo rename includes later edits")
    let ses = WorkspaceSessionState(persist: false)
    let model = WorkspaceWindowModel(state: f, session: ses)
    let win = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 1280, height: 800),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    let host = WorkspaceRootView(model: model)
    win.contentView = host
    win.orderFront(nil)
    func press(_ text: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
      let event = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
        context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
        keyCode: code)!
      let handled = host.handleKeyDown(event)
      try await Task.sleep(nanoseconds: 200_000_000)
      print(
        "KEY", code, flags.rawValue, "handled", handled, "session", ses.mode, ses.bridgeStageMode,
        "canvas", f.canvasDisplayMode, "crop", f.cropMode, "export", model.enabled(.export))
    }
    try await press("c", 8)
    try await press("R", 15, .shift)
    check(
      ses.mode == .edit && f.canvasDisplayMode == .reference,
      "reference command switches visible workspace")
    try await press("c", 8)
    try await press("r", 15)
    check(
      ses.mode == .edit && f.canvasDisplayMode == .single && f.cropMode,
      "crop is visible even from comparison")
    try await press("e", 14)
    try await press(String(UnicodeScalar(27)!), 53)
    try await press("e", 14)
    check(!f.cropMode && model.enabled(.export), "escape unlocks export")
    f.toggleReject(for: f.items[0].id)
    f.toggleReject(for: f.items[1].id)
    f.setRating(5, for: f.items[0].id)
    f.filterRating = 5
    check(f.visibleRejectedIDs == [f.items[0].id], "trash candidates limited to filtered originals")
    let originalURLs = f.items.map(\.url)
    let cancel = Timer(timeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated {
        if NSApp.modalWindow != nil { NSApp.stopModal(withCode: .alertFirstButtonReturn) }
      }
    }
    RunLoop.main.add(cancel, forMode: .modalPanel)
    check(model.enabled(.trashRejected), "trash command is enabled for matching items")
    model.perform(.trashRejected)
    cancel.invalidate()
    check(
      f.items.count == 2 && originalURLs.allSatisfy { fm.fileExists(atPath: $0.path) },
      "canceling trash leaves all originals")
    win.orderOut(nil)
    f.cancelCrop()
    let g = AppState()
    let gd = try fixture("shared", 1)
    let targetDir = try fixture("already-xmp", 1)
    let g0 = gd.appendingPathComponent("0.png")
    let other = targetDir.appendingPathComponent("0.png")
    let jpeg = targetDir.appendingPathComponent("0.jpg")
    let bitmap = CGImageSourceCreateImageAtIndex(
      CGImageSourceCreateWithURL(other as CFURL, nil)!, 0, nil)!
    let jdest = CGImageDestinationCreateWithURL(jpeg as CFURL, "public.jpeg" as CFString, 1, nil)!
    CGImageDestinationAddImage(jdest, bitmap, nil)
    precondition(CGImageDestinationFinalize(jdest))
    try fm.moveItem(at: other, to: targetDir.appendingPathComponent("temp.png"))
    try XMPSidecar.write(Sidecar(params: xp), for: jpeg)
    var otherParams = xp
    otherParams.exposure = -1.2
    try XMPSidecar.write(Sidecar(params: otherParams), for: g0)
    g.openFolder(gd)
    try await wait(g)
    let was = XMPSidecar.read(for: jpeg)?.params.exposure
    let result = g.runOrganizeGrouped(
      items: g.items, to: targetDir, grouping: .flat, operation: .copy, conflictPolicy: .skip)
    print(
      "COPY skip existing: success", result?.succeeded as Any, "sibling JPEG XMP", was as Any, "->",
      XMPSidecar.read(for: jpeg)?.params.exposure as Any)
    check(
      result?.skipped == 1 && XMPSidecar.read(for: jpeg)?.params.exposure == was,
      "skip protects another image's sidecar")
    let numbered = g.runOrganizeGrouped(
      items: g.items, to: targetDir, grouping: .flat, operation: .copy, conflictPolicy: .autoNumber)
    let numberedURL = targetDir.appendingPathComponent("0-1.png")
    check(
      numbered?.succeeded == 1 && XMPSidecar.read(for: numberedURL)?.params.exposure == -1.2
        && XMPSidecar.read(for: jpeg)?.params.exposure == was, "number photo and companion together"
    )
    let sharedXMP = XMPSidecar.url(for: jpeg)
    let sharedBefore = try hash(sharedXMP)
    let sibling = targetDir.appendingPathComponent("0.png")
    try fm.copyItem(at: g0, to: sibling)
    try XMPSidecar.write(Sidecar(params: otherParams), for: sibling)
    let sharedAfter = try hash(sharedXMP)
    check(
      sharedAfter == sharedBefore && XMPSidecar.read(for: jpeg)?.params.exposure == 1.9
        && XMPSidecar.read(for: sibling)?.params.exposure == -1.2,
      "shared stem uses a distinct qualified XMP")
    let qualified = XMPSidecar.url(for: sibling)
    let sidecarMap = [
      qualified.standardizedFileURL.path.lowercased(): qualified,
      sharedXMP.standardizedFileURL.path.lowercased(): sharedXMP,
    ]
    let indexed = CardDirectoryScanner.loadSidecarIfIndexed(
      for: sibling, sidecarMap: sidecarMap, cameraModel: "")
    check(
      indexed?.params.exposure == -1.2,
      "indexed thumbnails and editing prioritize the same qualified XMP")
    var index = XMPSidecar.SiblingIndex()
    check(
      index.hasSibling(jpeg) && index.hasSibling(sibling) && !index.hasSibling(numberedURL),
      "folder index distinguishes shared and unique stems")
    let unedited = targetDir.appendingPathComponent("temp.png")
    let orphan = targetDir.appendingPathComponent("orphan.png")
    try XMPSidecar.write(Sidecar(params: xp), for: orphan)
    let orphanRow = BatchRenamePreviewRow(
      id: UUID(), sourceURL: unedited, destinationURL: orphan, originalName: "temp.png",
      newName: "orphan.png", conflictReason: nil)
    let adopted = try? BatchRenameEngine.execute(rows: [orphanRow])
    check(
      adopted == nil && fm.fileExists(atPath: unedited.path)
        && XMPSidecar.read(for: orphan)?.params.exposure == 1.9,
      "rename never adopts an unrelated sidecar")
    let ambiguous = BatchRenamePreviewRow(
      id: UUID(), sourceURL: sibling,
      destinationURL: targetDir.appendingPathComponent("renamed.png"), originalName: "0.png",
      newName: "renamed.png", conflictReason: nil)
    let receipt = try? BatchRenameEngine.execute(rows: [ambiguous])
    check(
      receipt == nil && fm.fileExists(atPath: sibling.path)
        && fm.fileExists(atPath: sharedXMP.path), "shared legacy XMP blocks ambiguous rename")
    let h = AppState()
    let hd = try fixture("last", 3)
    h.openFolder(hd)
    try await wait(h)
    _ = h.select(2)
    try await wait(h)
    let firstID = h.items[0].id
    h.selectedPhotos = [firstID]
    _ = h.runOrganizeGrouped(
      items: [h.items[0]], to: try fixture("md", 0), grouping: .flat, operation: .move,
      conflictPolicy: .autoNumber)
    print(
      "MOVE last item active", "items", h.items.count, "index", h.currentIndex, "current?",
      h.current != nil, "source?", h.source != nil, "selection", h.selectedPhotos.count)
    check(
      h.currentIndex == 1 && h.current?.id == h.previewFrame?.key.photoID
        && h.selectedPhotos.isEmpty, "move keeps last item reachable")
    let corruptDir = try fixture("corrupt", 2)
    let corruptURL = corruptDir.appendingPathComponent("1.png")
    let corruptXMP = XMPSidecar.url(for: corruptURL)
    try Data("<broken".utf8).write(to: corruptXMP)
    let badHash = try hash(corruptXMP)
    let broken = AppState()
    broken.openFolder(corruptDir)
    try await wait(broken)
    let badID = broken.items.first { $0.url.lastPathComponent == "1.png" }!.id
    broken.setRating(4, for: badID)
    broken.batchAddKeyword("test", ids: [badID])
    let badAfter = try hash(corruptXMP)
    check(
      badAfter == badHash && SidecarStore.load(for: corruptURL) == nil
        && broken.items.first { $0.id == badID }?.keywords.isEmpty == true
        && broken.workflowError != nil,
      "unreadable XMP blocks metadata changes without phantom keywords")
    print("TOTAL", checks)
  }
}
