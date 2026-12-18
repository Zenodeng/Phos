import AppKit
import CoreImage
import CryptoKit

@testable import InteractionKit

@main struct MacLibraryRegression {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let defaults = UserDefaults.standard
    let oldSync = defaults.object(forKey: "phos.autoSyncXMP")
    defer { defaults.set(oldSync, forKey: "phos.autoSyncXMP") }
    defaults.set(false, forKey: "phos.autoSyncXMP")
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
      "Phos-Audit3-\(UUID())", isDirectory: true)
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
    func hash(_ url: URL) throws -> String {
      String(SHA256.hash(data: try Data(contentsOf: url)).description.suffix(16))
    }

    let d = try fixture("nav", 4)
    let a = AppState()
    a.openFolder(d)
    try await wait(a)
    let nav = PhotoSelectionController(state: a)
    a.sortAscending = false
    nav.activate(3)
    try await wait(a)
    let order = a.visiblePhotoIndices
    nav.navigate(1)
    check(
      order == [3, 2, 1, 0] && a.currentIndex == 2 && a.previousVisiblePhotoIndex == 3,
      "navigation follows descending order")
    nav.activate(2)
    try await wait(a)
    nav.navigate(1, extending: true)
    check(
      a.currentIndex == 1 && a.selectedPhotos == Set([a.items[1].id, a.items[2].id]),
      "shift range follows sorted list")
    a.sortKey = .rating
    a.setRating(5, for: a.items[2].id)
    check(a.visiblePhotoIndices.first == 2, "rating sort invalidates the list")
    a.filterRating = 5
    check(a.visiblePhotoIndices == [2], "rating filter narrows results")
    a.setRating(5, for: a.items[3].id)
    check(a.visiblePhotoIndices == [3, 2], "metadata edits refresh membership")
    a.sortKey = .fileName
    a.sortAscending = true
    a.filterRating = 5
    a.searchText = "never-matches"
    a.filterPicked = true
    a.hideRejected = true
    a.openFolder(try fixture("new", 2))
    for _ in 0..<600 where a.folderLoading { try await Task.sleep(nanoseconds: 10_000_000) }
    check(
      !a.hasActivePhotoFilter && a.visiblePhotoIndices == [0, 1] && a.searchText.isEmpty,
      "new folder clears all filters")

    let v = AppState()
    let vd = try fixture("copies", 1)
    v.openFolder(vd)
    try await wait(v)
    let master = v.current!
    v.filterFormat = master.fileFormat
    v.createVirtualCopy()
    try await wait(v)
    let cid = v.current!.id
    check(
      v.current!.fileFormat == master.fileFormat && v.current!.fileSize == master.fileSize
        && v.visiblePhotoIndices == [0, 1], "new copy metadata matches source")
    var p = v.params
    p.exposure = 1.75
    v.commit(p)
    try await wait(v)
    v.setReferencePhoto(v.current!.url)
    for _ in 0..<600 where v.referenceFrame == nil && !v.referenceLoadFailed {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    let stored = SidecarStore.load(for: master.url)!
    let rf = v.referenceFrame?.key.paramsFingerprint
    check(
      rf == PreviewFrame.fingerprint(stored.virtualCopies[0].params)
        && rf != PreviewFrame.fingerprint(stored.params), "reference renders selected virtual copy")
    v.setReferencePhoto(master.url, copyID: nil)
    for _ in 0..<600 where v.referenceFrame == nil && !v.referenceLoadFailed {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    check(
      v.referenceFrame?.key.paramsFingerprint == PreviewFrame.fingerprint(stored.params),
      "explicit master reference overrides current copy")
    let reopened = AppState()
    reopened.openFolder(vd)
    try await wait(reopened)
    reopened.filterFormat = master.fileFormat
    check(
      reopened.items.last?.id == cid && reopened.visiblePhotoIndices == [0, 1],
      "copy metadata and identity survive reopen")
    let dest = try fixture("duplicate", 0)
    for _ in 0..<2 {
      let res = v.runOrganizeGrouped(
        items: [master], to: dest, grouping: .flat, operation: .copy, conflictPolicy: .autoNumber,
        includeSidecars: true)
      check(res?.succeeded == 1, "copied photo and sidecars")
    }
    let dup = AppState()
    dup.openFolder(dest)
    try await wait(dup)
    let vc = dup.items.filter { $0.isVirtualCopy }
    check(
      vc.count == 2 && Set(dup.items.map(\.id)).count == 4,
      "independent IDs after duplicating a folder entry")
    if vc.count == 2 {
      dup.selectedPhotos = [vc[1].id]
      let export = dup.exportItems(for: .selected)
      let actualDir = try fixture("realBatch", 0)
      var settings = ExportSettings()
      settings.format = "png"
      settings.maxLongEdge = 160
      await dup.batchExport(items: export, to: actualDir, settings: settings)
      let results = try fm.contentsOfDirectory(atPath: actualDir.path).filter {
        $0.hasSuffix(".png")
      }.sorted()
      check(
        results.count == 1 && export.count == 1 && export.first?.url == vc[1].url,
        "export only the targeted duplicate")
      dup.setRating(5, for: vc[1].id)
      check(
        SidecarStore.load(for: vc[0].url)?.virtualCopies[0].rating == 0
          && SidecarStore.load(for: vc[1].url)?.virtualCopies[0].rating == 5,
        "rate only the targeted duplicate")
      var adjust = EditParams()
      adjust.exposure = 2
      await dup.synchronize(adjust, targets: dup.syncTargets(useCopied: true), groups: [.tone])
      check(
        SidecarStore.load(for: vc[0].url)?.virtualCopies[0].params.exposure == 1.75
          && SidecarStore.load(for: vc[1].url)?.virtualCopies[0].params.exposure == 2,
        "sync only the targeted duplicate")
    }
    var xmpParams = EditParams()
    xmpParams.exposure = -0.5
    try XMPSidecar.write(Sidecar(params: xmpParams), for: master.url)
    v.exportCurrentXMP()
    let copyFile = master.url.appendingPathExtension(
      "copy-" + v.current!.virtualCopyID!.uuidString + ".xmp")
    let copyData = try Data(contentsOf: copyFile)
    check(
      XMPSidecar.read(for: master.url)?.params.exposure == -0.5
        && XMPSidecar.parse(data: copyData)?.params.exposure == 1.75,
      "copy XMP never overwrites shared XMP")
    v.exportCurrentXMP()
    check(
      fm.fileExists(atPath: copyFile.deletingPathExtension().appendingPathExtension("2.xmp").path),
      "repeat copy XMP exports never overwrite")
    let x = AppState()
    let xd = try fixture("badjson", 2)
    let xfile = xd.appendingPathComponent("1.png")
    try XMPSidecar.write(Sidecar(params: p), for: xfile)
    try Data("{invalid".utf8).write(to: SidecarStore.url(for: xfile))
    x.openFolder(xd)
    try await wait(x)
    let protectedURLs = [xfile, SidecarStore.url(for: xfile), XMPSidecar.url(for: xfile)]
    let originalHashes = try protectedURLs.map(hash)
    let ok = x.select(1)
    try await wait(x)
    let xm = WorkspaceWindowModel(state: x, session: WorkspaceSessionState(persist: false))
    let before = XMPSidecar.read(for: xfile)?.params.exposure
    let can = xm.enabled(.exportXMP)
    xm.perform(.exportXMP)
    x.exportCurrentXMP()
    check(
      ok && x.current?.url.resolvingSymlinksInPath() == xfile.resolvingSymlinksInPath() && x.sidecarReadFailed && x.source != nil &&
        xm.enabled(.export) && !xm.enabled(.exportLastSettings) && !xm.enabled(.crop) && !xm.enabled(.createVirtualCopy),
      "unreadable JSON permits preview and the explicit export sheet only")
    x.setRating(3)
    var proposed = x.params; proposed.exposure = 2
    x.commit(proposed)
    let afterHashes = try protectedURLs.map(hash)
    check(!can && before == 1.75 && XMPSidecar.read(for: xfile)?.params.exposure == before
        && originalHashes == afterHashes && x.params.exposure == 0,
      "unreadable JSON blocks menu and direct writes to photo, JSON and XMP")
    let y = AppState()
    let yd = try fixture("badxmp", 2)
    let yfile = yd.appendingPathComponent("0.png")
    let badXMP = XMPSidecar.url(for: yfile)
    try Data("<broken".utf8).write(to: badXMP)
    let old = try hash(badXMP)
    y.autoSyncXMP = true
    y.openFolder(yd)
    try await wait(y)
    y.setRating(4)
    let new = try hash(badXMP)
    check(
      old == new && y.workflowError != nil && SidecarStore.load(for: yfile) == nil
        && !y.canExportCurrentXMP, "corrupt XMP blocks automatic writes on current photo")
    let ad = try fixture("foreign", 1)
    let af = ad.appendingPathComponent("0.png")
    let ax = XMPSidecar.url(for: af)
    let xml = XMPSidecar.serialize(Sidecar(params: p)).replacingOccurrences(
      of: "<rdf:Description",
      with: "<rdf:Description xmlns:extTest=\"urn:phos:test\" extTest:ClientID=\"test-00001\"")
    let packet = xml.replacingOccurrences(
      of: "</rdf:Description>", with: "<extTest:Note>keep-me</extTest:Note></rdf:Description>")
    try Data(packet.utf8).write(to: ax)
    let q = AppState()
    q.autoSyncXMP = true
    q.openFolder(ad)
    try await wait(q)
    let fieldBefore = try String(contentsOf: ax, encoding: .utf8).contains("test-00001")
    q.setRating(3)
    let fieldAfter = try String(contentsOf: ax, encoding: .utf8).contains("test-00001")
    let out = try String(contentsOf: ax, encoding: .utf8)
    check(
      fieldBefore && fieldAfter && out.contains("keep-me") && XMPSidecar.read(for: af)?.rating == 3,
      "preserve external XMP fields and child nodes")
    q.setKeywords(["stage", "live"])
    check(XMPSidecar.read(for: af)?.keywords == ["stage", "live"], "merged XMP gets new keywords")
    q.setKeywords([])
    check(XMPSidecar.read(for: af)?.keywords == [], "merged XMP supports clearing keywords")
    let z = AppState()
    let zd = try fixture("failed-autosync", 1)
    let zfile = zd.appendingPathComponent("0.png")
    z.openFolder(zd)
    try await wait(z)
    z.autoSyncXMP = true
    let zmp = XMPSidecar.url(for: zfile)
    try fm.createDirectory(at: zmp, withIntermediateDirectories: true)
    z.setRating(5)
    let failedAlert = z.workflowError != nil
    try fm.removeItem(at: zmp)
    let retry = z.saveCurrent()
    check(
      failedAlert && retry && XMPSidecar.read(for: zfile)?.rating == 5,
      "failed auto sync is reported and retried even when JSON unchanged")
    // Rebuild the same list after query, keyword, facet and similar-order changes.
    let list = AppState()
    list.items = [
      PhotoItem(url: root.appendingPathComponent("a.png"), keywords: ["sky", "kitten"]),
      PhotoItem(url: root.appendingPathComponent("b.png"), keywords: ["演出"]),
      PhotoItem(url: root.appendingPathComponent("c.png"), keywords: ["人像"]),
    ]
    list.searchText = "夕阳下的猫"
    check(list.visiblePhotoIndices == [0], "semantic terms remain conjunctive")
    list.searchText = "演出"
    check(list.visiblePhotoIndices == [1], "query change invalidates membership")
    list.items[2].keywords.append("演出")
    check(list.visiblePhotoIndices == [1, 2], "in-place keyword edits invalidate membership")
    list.searchText = ""
    list.similarPhotoTargetID = list.items[1].id
    list.similarPhotoOrder = [list.items[1].id, list.items[2].id, list.items[0].id]
    list.currentIndex = 2
    check(
      list.previousVisiblePhotoIndex == 1 && list.nextVisiblePhotoIndex == 0,
      "similarity neighbors follow ranked order")
    list.clearAllPhotoFilters()
    list.filterExactRatings.insert(4)
    check(list.visiblePhotoIndices.isEmpty, "in-place facet changes invalidate membership")
    list.clearAllPhotoFilters()
    check(list.visiblePhotoIndices == [0, 1, 2], "clearing filters restores membership")
    let ambig = try fixture("ambiguous", 1).appendingPathComponent("0.png")
    let side = XMPSidecar.url(for: ambig)
    let multi = xml.replacingOccurrences(
      of: "</rdf:RDF>", with: "<rdf:Description rdf:about=\"second\"/></rdf:RDF>")
    try Data(multi.utf8).write(to: side)
    var refused = false
    do { try XMPSidecar.write(Sidecar(params: p), for: ambig) } catch { refused = true }
    let unchanged = try Data(contentsOf: side)
    check(
      refused && unchanged == Data(multi.utf8), "ambiguous RDF descriptions are never overwritten")
    let sourceDir = try fixture("card", 1)
    let pairedURL = sourceDir.appendingPathComponent("0.png")
    try XMPSidecar.write(Sidecar(params: p, rating: 4), for: pairedURL)
    let jpgDir = try fixture("jpeg", 1, jpg: true)
    let jpg = sourceDir.appendingPathComponent("0.jpg")
    try fm.copyItem(at: jpgDir.appendingPathComponent("0.jpg"), to: jpg)
    let candidates = CardImportEngine.scan(rootURL: sourceDir)
    let cardOutput = try fixture("card-output", 0)
    let opts = CardImportOptions(destinationRoot: cardOutput, subfolderPolicy: .flat)
    let imported = try CardImportEngine.execute(
      candidates: candidates, options: opts, autoSyncXMP: true)
    check(
      imported.importedURLs.count == 2 && imported.failed.isEmpty
        && Set(imported.importedURLs.map { $0.lastPathComponent }) == ["0.jpg", "0.png"],
      "card import keeps paired filenames")
    check(
      imported.importedURLs.allSatisfy {
        XMPSidecar.read(for: $0)?.params.exposure == 1.75
          && SidecarStore.load(for: $0)?.params.exposure == 1.75
      }, "paired sidecars retain existing edits during rating transfer")
    let collisionDir = try fixture("card-collision", 0)
    let preexisting = collisionDir.appendingPathComponent("0.xmp")
    try Data(packet.utf8).write(to: preexisting)
    let collision = try CardImportEngine.execute(
      candidates: candidates,
      options: CardImportOptions(destinationRoot: collisionDir, subfolderPolicy: .flat),
      autoSyncXMP: true)
    let sameFile = try Data(contentsOf: preexisting)
    check(
      collision.failed.isEmpty && collision.importedURLs.count == 2
        && sameFile == Data(packet.utf8), "import never replaces a destination sidecar")
    print("TOTAL", checks)
  }
}
