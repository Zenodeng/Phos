import Foundation
import ImageIO
import CoreImage

// Immutable input and a single result. No selection, published fields or view references
// enter the worker. The owner can cancel enumeration, header reads, pairing and sorting.
extension AppState {
    struct FolderScanRequest: Sendable {
        let url: URL
        let recursive: Bool
        let cardDateDay: String?
        let preIndexedEntries: [ScannedPhotoFile]?
        let preIndexedSidecars: [String: URL]?
        var initialSelectURL: URL? = nil
        var initialSelectCopyID: UUID? = nil
        var preserveSelectionKeys: Set<String> = []
    }

    struct FolderScanResult: Sendable {
        let items: [PhotoItem]
        let metrics: [UUID: PhotoCullMetrics]
        let vcParams: [VirtualCopyKey: EditParams]
        let lookup: PhotoLibraryLookup
        let ordered: [Int]
        let preserved: Set<UUID>
    }

    struct LightweightPhotoHeader: Sendable {
        var camera: String = ""
        var cameraSerial: String = ""
        var lens: String = ""
        var pixelSize: CGSize? = nil
        var captureDate: Date? = nil
        var captureDay: String = ""
        var fileSize: Int64 = 0
        var fileFormat: String = ""
        var focalLength: Double? = nil
        var aperture: Double? = nil
        var iso: Int? = nil
        var embeddedRating: Int = 0
        var embeddedRejected: Bool = false
        var embeddedColorLabel: ColorLabel = .none
        var embeddedPicked: Bool = false
        var cameraProtected: Bool = false
    }

    nonisolated private static func categorizedFormat(for url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        if Engine.rawSet.contains(ext) { return "RAW" }
        if ["heic", "heif", "hif", "avif"].contains(ext) { return "HEIF" }
        if ["jpg", "jpeg", "jpe", "jfif"].contains(ext) { return "JPEG" }
        if ext == "png" { return "PNG" }
        if ["tif", "tiff"].contains(ext) { return "TIFF" }
        return ext.uppercased()
    }

    nonisolated static func lightweightPhotoHeader(
        entry: ScannedPhotoFile,
        volumeReadOnly: Bool
    ) -> LightweightPhotoHeader {
        var out = LightweightPhotoHeader()
        out.fileFormat = categorizedFormat(for: entry.url)
        out.fileSize = entry.fileSize

        let fastMeta = CameraRatingReader.readFastMetadata(
            url: entry.url,
            knownFileSize: UInt64(max(0, entry.fileSize)),
            preFetchedImmutable: entry.isUserImmutable,
            preFetchedWritable: entry.isWritable,
            volumeReadOnly: volumeReadOnly,
            needDimensions: true
        )
        out.camera = fastMeta.cameraModel
        out.cameraSerial = fastMeta.cameraSerial
        out.lens = fastMeta.lensModel
        out.pixelSize = fastMeta.orientedPixelSize
        out.focalLength = fastMeta.focalLength
        out.aperture = fastMeta.aperture
        out.iso = fastMeta.iso
        out.embeddedRating = fastMeta.embedded.rating
        out.embeddedRejected = fastMeta.embedded.rejected
        out.embeddedColorLabel = fastMeta.embedded.colorLabel
        out.embeddedPicked = fastMeta.embedded.picked
        out.cameraProtected = fastMeta.embedded.isCameraProtected

        if let parsed = FastExifDateParser.parse(fastMeta.dateTimeOriginal) {
            out.captureDate = parsed.date
            out.captureDay = parsed.day
        } else if let parsedFallback = FastExifDateParser.parse(fastMeta.dateTimeFallback) {
            out.captureDate = parsedFallback.date
            out.captureDay = parsedFallback.day
        }

        let needImageIOProps = !fastMeta.binaryFormatSupported || out.pixelSize == nil
        if needImageIOProps,
           let imgSrc = CGImageSourceCreateWithURL(entry.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
           let meta = CGImageSourceCopyPropertiesAtIndex(imgSrc, 0, nil) as? [String: Any] {
            let exif = meta[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
            let tiff = meta[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
            if out.camera.isEmpty {
                out.camera = (tiff[kCGImagePropertyTIFFModel as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if out.cameraSerial.isEmpty {
                out.cameraSerial = CameraRatingReader.extractImageIOSerialNumber(from: meta)
            }
            if out.lens.isEmpty {
                out.lens = (exif[kCGImagePropertyExifLensModel as String] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if out.pixelSize == nil,
               let pw = (meta[kCGImagePropertyPixelWidth as String] as? NSNumber)?.doubleValue,
               let ph = (meta[kCGImagePropertyPixelHeight as String] as? NSNumber)?.doubleValue,
               pw > 0, ph > 0 {
                let ori = (meta[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
                    ?? (tiff[kCGImagePropertyTIFFOrientation as String] as? NSNumber)?.intValue ?? 1
                let swapped = (5...8).contains(ori)
                out.pixelSize = CGSize(width: swapped ? ph : pw, height: swapped ? pw : ph)
            }
            if out.captureDate == nil,
               let dtStr = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String,
               let parsed = FastExifDateParser.parse(dtStr) {
                out.captureDate = parsed.date
                out.captureDay = parsed.day
            }
            if out.focalLength == nil,
               let fl = (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber)?.doubleValue, fl > 0 {
                out.focalLength = fl
            }
            if out.aperture == nil,
               let fn = (exif[kCGImagePropertyExifFNumber as String] as? NSNumber)?.doubleValue, fn > 0 {
                out.aperture = fn
            }
            if out.iso == nil,
               let isoArr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber], let first = isoArr.first {
                out.iso = first.intValue
            }
            if !fastMeta.binaryFormatSupported
                && out.embeddedRating == 0 && !out.embeddedRejected && out.embeddedColorLabel == .none {
                let fallback = CameraRatingReader.readFastMetadata(
                    url: entry.url,
                    knownFileSize: UInt64(max(0, entry.fileSize)),
                    preFetchedImmutable: entry.isUserImmutable,
                    preFetchedWritable: entry.isWritable,
                    volumeReadOnly: volumeReadOnly,
                    needDimensions: true,
                    cgSource: imgSrc,
                    existingProperties: meta
                )
                out.embeddedRating = fallback.embedded.rating
                out.embeddedRejected = fallback.embedded.rejected
                out.embeddedColorLabel = fallback.embedded.colorLabel
                out.embeddedPicked = fallback.embedded.picked
            }
        }

        if out.captureDate == nil {
            out.captureDate = entry.creationDate ?? entry.modificationDate
        }
        if out.captureDay.isEmpty, let d = out.captureDate {
            out.captureDay = FastExifDateParser.dayString(from: d)
        }
        return out
    }

    nonisolated static func scanFolder(
        _ req: FolderScanRequest, sortKey: PhotoSortKey, ascending: Bool, metrics: WorkspaceWorkMetrics,
        progress: @Sendable (Int, Int) -> Void
    ) async -> FolderScanResult? {
        defer { metrics.increment("scanFinished") }
        if Task.isCancelled { return nil }
        let entries: [ScannedPhotoFile]
        let sidecarMap: [String: URL]
        if let preEntries = req.preIndexedEntries {
            entries = preEntries
            sidecarMap = req.preIndexedSidecars ?? [:]
        } else if let day = req.cardDateDay {
            guard let dateIndex = CardDirectoryScanner.scanDateIndex(rootURL: req.url, recursive: req.recursive) else {
                return nil
            }
            entries = dateIndex.dateFolders.first { $0.day == day }?.files ?? []
            sidecarMap = dateIndex.sidecarMap
        } else {
            guard let dirResult = CardDirectoryScanner.scan(rootURL: req.url, recursive: req.recursive) else {
                return nil
            }
            entries = dirResult.photos
            sidecarMap = dirResult.sidecarMap
        }
        if Task.isCancelled { return nil }

        let volReadOnly = CameraCardDetector.isReadOnlyVolume(for: req.url)

        var directories = PhotoFileKey.DirectoryCache()
        var scanned = [(url: URL, sidecar: Sidecar?, meta: LightweightPhotoHeader)?](repeating: nil, count: entries.count)

        if entries.count >= 8 {
            let workerCount = min(4, entries.count)
            var completed = 0
            var lastProgressTime = CFAbsoluteTimeGetCurrent()
            var pendingProgress = 0

            await withTaskGroup(of: (Int, URL, Sidecar?, LightweightPhotoHeader)?.self) { group in
                var nextIndex = 0
                func submitNext() {
                    if nextIndex < entries.count && !Task.isCancelled {
                        let idx = nextIndex
                        nextIndex += 1
                        let entry = entries[idx]
                        let sensitive = sidecarMap.isEmpty ? nil : directories.sensitive(for: entry.url)
                        _ = group.addTaskUnlessCancelled(priority: .userInitiated) {
                            if Task.isCancelled { return nil }
                            return autoreleasepool {
                                metrics.increment("scanHeader")
                                let meta = AppState.lightweightPhotoHeader(entry: entry, volumeReadOnly: volReadOnly)
                                if Task.isCancelled { return nil }
                                let sidecar = CardDirectoryScanner.loadSidecarIfIndexed(
                                    for: entry.url,
                                    sidecarMap: sidecarMap,
                                    cameraModel: meta.camera, caseSensitive: sensitive
                                )
                                return (idx, entry.url, sidecar, meta)
                            }
                        }
                    }
                }

                for _ in 0..<workerCount {
                    submitNext()
                }

                for await item in group {
                    if Task.isCancelled {
                        group.cancelAll()
                        break
                    }
                    if let (idx, url, sidecar, meta) = item {
                        scanned[idx] = (url: url, sidecar: sidecar, meta: meta)
                        completed += 1
                        pendingProgress += 1
                        if entries.count >= 30 {
                            let now = CFAbsoluteTimeGetCurrent()
                            if pendingProgress >= 64 || (now - lastProgressTime) >= 0.15 {
                                lastProgressTime = now
                                pendingProgress = 0
                                progress(completed, entries.count)
                            }
                        }
                    }
                    submitNext()
                }
            }
        } else {
            for idx in entries.indices {
                if Task.isCancelled { return nil }
                autoreleasepool {
                    let entry = entries[idx]
                    metrics.increment("scanHeader")
                    let meta = AppState.lightweightPhotoHeader(entry: entry, volumeReadOnly: volReadOnly)
                    let sidecar = CardDirectoryScanner.loadSidecarIfIndexed(
                        for: entry.url,
                        sidecarMap: sidecarMap,
                        cameraModel: meta.camera, caseSensitive: sidecarMap.isEmpty ? nil : directories.sensitive(for: entry.url)
                    )
                    scanned[idx] = (url: entry.url, sidecar: sidecar, meta: meta)
                }
            }
        }

        if Task.isCancelled { return nil }
        let compact = scanned.compactMap { $0 }

        // I10/I14：浏览区只做「星级展示联动」：同组唯一非零星级补到 0 星项，用于网格展示与筛选。
        // 保护锁、精选与色标不随配对扩散（不能把联动出来的状态误当成机内原始值）。
        // 导入确认页另走 openCardImportForCurrentBrowse：从磁盘原始元数据重建候选后，
        // 由与按日期扫描相同的配对策略从原值重算。这里只写展示用填充表，不改 meta 原值。
        var stemGroups: [String: [Int]] = [:]
        for idx in compact.indices {
            if Task.isCancelled { return nil }
            let u = compact[idx].url
            guard CardImportEngine.isRawPhotoURL(u) || CardImportEngine.isCameraCompanionPhotoURL(u) else { continue }
            let stem = PhotoFileKey.path(u.deletingPathExtension(), sensitive: directories.sensitive(for: u))
            stemGroups[stem, default: []].append(idx)
        }
        var displayRatingFill: [String: Int] = [:]
        for indices in stemGroups.values where indices.count > 1 {
            if Task.isCancelled { return nil }
            guard indices.contains(where: { CardImportEngine.isRawPhotoURL(compact[$0].url) }) else { continue }
            let states = indices.map {
                (rating: compact[$0].sidecar?.rating ?? compact[$0].meta.embeddedRating,
                 rejected: compact[$0].sidecar?.rejected ?? compact[$0].meta.embeddedRejected)
            }
            let nonzeroRatings = Set(states.filter { !$0.rejected && $0.rating > 0 }.map { $0.rating })
            guard nonzeroRatings.count == 1, let sharedRating = nonzeroRatings.first else { continue }
            for (idx, state) in zip(indices, states) where !state.rejected && state.rating == 0 {
                displayRatingFill[compact[idx].url.standardizedFileURL.path] = sharedRating
            }
        }

        var list: [PhotoItem] = []
        var vcParamsMap: [VirtualCopyKey: EditParams] = [:]
        list.reserveCapacity(compact.count)
        var paths: [String: [Int]] = [:]
        var preserved = Set<UUID>()
        for entry in compact {
            if Task.isCancelled { return nil }
            let resolved = entry.url.resolvingSymlinksInPath()
            let key = PhotoFileKey.path(resolved, sensitive: directories.sensitive(for: resolved))
            let firstIndex = list.count
            let meta = entry.meta
            let sidecar = entry.sidecar
            let kws = sidecar?.keywords ?? []
            var item = PhotoItem(
                id: PhotoItem.stableID(canonical: key),
                url: entry.url, keywords: kws, cameraModel: meta.camera, cameraSerial: meta.cameraSerial, lensModel: meta.lens,
                pixelSize: meta.pixelSize, captureDate: meta.captureDate, captureDay: meta.captureDay,
                fileSize: meta.fileSize, fileFormat: meta.fileFormat, focalLength: meta.focalLength,
                aperture: meta.aperture, iso: meta.iso, cameraProtected: meta.cameraProtected
            )
            if let sidecar {
                item.hasEdits = sidecar.params != EditParams()
                item.rating = sidecar.rating
                item.picked = sidecar.picked
                item.colorLabel = sidecar.colorLabel
                item.rejected = sidecar.rejected
            } else {
                item.rating = meta.embeddedRating
                item.picked = meta.embeddedPicked
                item.colorLabel = meta.embeddedColorLabel
                item.rejected = meta.embeddedRejected
            }
            if item.rating == 0, !item.rejected,
               let fill = displayRatingFill[entry.url.standardizedFileURL.path] {
                item.rating = fill
                // 仅展示：item.rating 供网格/筛选显示，ratingIsDisplayFill 让落盘走 persistedRating(=0)。
                item.ratingIsDisplayFill = true
            }
            list.append(item)
            if let copies = sidecar?.virtualCopies {
                for vc in copies {
                    if Task.isCancelled { return nil }
                    list.append(item.virtualItem(vc, canonical: key))
                    vcParamsMap[VirtualCopyKey(entry.url, vc.id)] = vc.params
                }
            }
            for index in firstIndex..<list.count {
                paths[key, default: []].append(index)
                if !req.preserveSelectionKeys.isEmpty,
                   req.preserveSelectionKeys.contains("\(key)|\(list[index].virtualCopyID?.uuidString ?? "")") {
                    preserved.insert(list[index].id)
                }
            }
        }
        if Task.isCancelled { return nil }
        let hydrated = SmartCullingEngine.cachedMetricsBatch(for: list.filter { !$0.isVirtualCopy }.map { ($0.id, $0.url) })
        if Task.isCancelled { return nil }
        var lookup = PhotoLibraryLookup(list)
        lookup.byCanonicalPath = paths
        let ordered = PhotoLibraryLookup.order(Array(list.indices), rows: list, sortKey: sortKey,
                                               sortAscending: ascending, cullMetrics: hydrated, cancellable: true)
        if Task.isCancelled { return nil }
        return FolderScanResult(items: list, metrics: hydrated, vcParams: vcParamsMap, lookup: lookup,
                                ordered: ordered, preserved: preserved)
    }
}
