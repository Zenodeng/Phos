import Foundation
import AppKit
import CoreImage
import Darwin

/// Watch the TIFF itself, not the entire shoot. During a backup/rename gap
/// watch its parent until the path is recreated, then follow the new inode.
/// All mutable state is confined to the serial queue. Handlers capture weakly
/// so that closing a window or evicting a watch releases its descriptor.
final class ExternalEditFileWatch: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "com.zeno.phos.external-edits", qos: .utility)
    private let url: URL
    private let changed: @MainActor @Sendable (PhotoSourceStamp) -> Void
    private var lastSeen: PhotoSourceStamp
    private var identity: BatchFileIdentity?
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(url: URL, stamp: PhotoSourceStamp, changed: @escaping @MainActor @Sendable (PhotoSourceStamp) -> Void) {
        self.url = url
        self.lastSeen = stamp
        self.changed = changed
        Self.queue.async { [weak self] in self?.subscribe() }
    }

    deinit {
        pending?.cancel()
        source?.cancel()
    }

    private func subscribe() {
        source?.cancel()
        source = nil
        let flags = O_EVTONLY | O_CLOEXEC | O_NOFOLLOW
        var fd = open(url.path, flags)
        if fd < 0 && errno == ENOENT {
            fd = open(url.deletingLastPathComponent().path, flags | O_DIRECTORY)
            identity = nil
        } else if fd >= 0 {
            var info = stat()
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                return
            }
            identity = BatchFileIdentity.fromStat(info)
        }
        // A volume may not support event descriptors. Activation still rescans.
        guard fd >= 0 else { return }
        let descriptor = fd
        let next = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke],
            queue: Self.queue
        )
        next.setCancelHandler { close(descriptor) }
        next.setEventHandler { [weak self] in self?.checkPath() }
        // Cover a replacement between open() and registration with the kernel.
        next.setRegistrationHandler { [weak self] in self?.checkPath() }
        source = next
        next.activate()
    }

    private func checkPath() {
        let stamp = PhotoSourceStamp.capture(url)
        if identity?.device != stamp?.identity.device || identity?.inode != stamp?.identity.inode {
            subscribe()
        }
        pending?.cancel()
        pending = nil
        guard let stamp, stamp != lastSeen else { return }
        // In-place saves can produce many writes. Accept only a stable version,
        // with a second check against this same stamp before publishing on main.
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard PhotoSourceStamp.capture(self.url) == stamp else { self.checkPath(); return }
            self.lastSeen = stamp
            DispatchQueue.main.async { [weak self] in self?.changed(stamp) }
        }
        pending = work
        Self.queue.asyncAfter(deadline: .now() + .milliseconds(250), execute: work)
    }
}

struct ExternalEditorApp: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let bundleIdentifier: String
    let appURL: URL
    let isCustom: Bool

    init(appURL: URL, isCustom: Bool = false) {
        let std = appURL.standardizedFileURL
        self.id = std.path
        self.appURL = std
        let bundle = Bundle(url: std)
        self.bundleIdentifier = bundle?.bundleIdentifier ?? ""
        let localizedName = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? std.deletingPathExtension().lastPathComponent
        self.name = localizedName.isEmpty ? std.deletingPathExtension().lastPathComponent : localizedName
        self.isCustom = isCustom
    }
}

/// 外部编辑器偏好存储（仅存 UserDefaults，绝不写入照片 sidecar）
enum ExternalEditorStore {
    static let preferredPathKey = "phos.externalEditor.preferredPath.v1"
    static let customPathsKey = "phos.externalEditor.customPaths.v1"
    static let colorSpaceKey = "phos.externalEditor.colorSpace.v1"

    static let knownBundleIdentifiers: [String] = [
        "com.adobe.Photoshop",
        "com.seriflabs.affinityphoto2",
        "com.seriflabs.affinityphoto",
        "com.pixelmatorteam.pixelmator.x",
        "com.flyingmeat.Acorn8",
        "com.flyingmeat.Acorn7",
        "com.captureone.captureone16",
        "org.gimp.gimp-3.0",
        "org.gimp.gimp-2.10",
        "com.apple.Preview"
    ]

    static func discoverInstalledApps(defaults: UserDefaults = .standard) -> [ExternalEditorApp] {
        var byPath: [String: ExternalEditorApp] = [:]
        var orderedPaths: [String] = []

        func append(_ app: ExternalEditorApp) {
            let key = app.id
            guard FileManager.default.fileExists(atPath: app.appURL.path) else { return }
            if let existing = byPath[key] {
                if app.isCustom && !existing.isCustom {
                    byPath[key] = app
                }
                return
            }
            byPath[key] = app
            orderedPaths.append(key)
        }

        let preferredPath = defaults.string(forKey: preferredPathKey)
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }

        let customPaths = defaults.stringArray(forKey: customPathsKey) ?? []
        for rawPath in customPaths {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            guard url.pathExtension.lowercased() == "app" else { continue }
            append(ExternalEditorApp(appURL: url, isCustom: true))
        }

        for bundleID in knownBundleIdentifiers {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { continue }
            append(ExternalEditorApp(appURL: url, isCustom: false))
        }

        var list = orderedPaths.compactMap { byPath[$0] }
        list.sort { lhs, rhs in
            if lhs.id == preferredPath { return true }
            if rhs.id == preferredPath { return false }
            let lhsPreview = lhs.bundleIdentifier == "com.apple.Preview"
            let rhsPreview = rhs.bundleIdentifier == "com.apple.Preview"
            if lhsPreview != rhsPreview { return !lhsPreview }
            if lhs.isCustom != rhs.isCustom { return lhs.isCustom }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return list
    }

    static func preferredEditor(defaults: UserDefaults = .standard) -> ExternalEditorApp? {
        if let raw = defaults.string(forKey: preferredPathKey), !raw.isEmpty {
            let url = URL(fileURLWithPath: raw).standardizedFileURL
            if FileManager.default.fileExists(atPath: url.path) {
                let customs = Set((defaults.stringArray(forKey: customPathsKey) ?? []).map {
                    URL(fileURLWithPath: $0).standardizedFileURL.path
                })
                return ExternalEditorApp(appURL: url, isCustom: customs.contains(url.path))
            }
        }
        return discoverInstalledApps(defaults: defaults).first
    }

    static func setPreferredEditor(_ app: ExternalEditorApp, defaults: UserDefaults = .standard) {
        defaults.set(app.appURL.standardizedFileURL.path, forKey: preferredPathKey)
    }

    static func clearPreferredEditor(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: preferredPathKey)
    }

    @discardableResult
    static func registerCustomEditor(_ appURL: URL, defaults: UserDefaults = .standard) -> ExternalEditorApp {
        let std = appURL.standardizedFileURL
        var customs = defaults.stringArray(forKey: customPathsKey) ?? []
        let stdPath = std.path
        if !customs.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == stdPath }) {
            customs.append(stdPath)
            defaults.set(customs, forKey: customPathsKey)
        }
        let app = ExternalEditorApp(appURL: std, isCustom: true)
        setPreferredEditor(app, defaults: defaults)
        return app
    }

    static func colorSpace(defaults: UserDefaults = .standard) -> ExportColorSpace {
        guard let raw = defaults.string(forKey: colorSpaceKey),
              let cs = ExportColorSpace(rawValue: raw) else {
            return .displayP3
        }
        return cs
    }

    static func setColorSpace(_ cs: ExportColorSpace, defaults: UserDefaults = .standard) {
        defaults.set(cs.rawValue, forKey: colorSpaceKey)
    }
}

/// 外部编辑器往返引擎（生成无覆盖 16-bit TIFF 副本并唤起目标应用）
enum ExternalEditorEngine {
    static func makeRoundTripExportSettings(colorSpace: ExportColorSpace = .displayP3) -> ExportSettings {
        var s = ExportSettings()
        s.format = "tiff"
        s.tiffBitDepth = 16
        s.maxLongEdge = 0
        s.cropAspect = "none"
        s.limitFileSize = false
        s.sharpenForOutput = false
        s.colorSpace = colorSpace
        s.customICCProfilePath = ""
        s.preserveMetadata = true
        s.stripGPS = false
        s.exportHDR = false
        s.watermarkEnabled = false
        s.photoFrame.enabled = false
        return s
    }

    static func sanitizeComponent(_ text: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let parts = text.components(separatedBy: invalid)
        return parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func resolveSiblingTIFFURL(for sourceURL: URL, virtualCopyName: String?, in directory: URL) -> URL {
        let rawStem = sourceURL.deletingPathExtension().lastPathComponent
        let cleanCopy = virtualCopyName.map(sanitizeComponent).flatMap { $0.isEmpty ? nil : "_\($0)" } ?? ""
        let base = "\(rawStem)\(cleanCopy)-Edit"
        let fm = FileManager.default
        let first = directory.appendingPathComponent("\(base).tif")
        if !fm.fileExists(atPath: first.path) {
            return first
        }
        var n = 2
        while true {
            let candidate = directory.appendingPathComponent("\(base)-\(n).tif")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            n += 1
        }
    }

    static func exportRoundTripTIFF(
        source: CIImage,
        params: EditParams,
        sourceURL: URL,
        virtualCopyName: String?,
        targetDirectory: URL,
        colorSpace: ExportColorSpace = .displayP3,
        expectedSource: PhotoSourceStamp? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) throws -> URL {
        guard let version = expectedSource ?? PhotoSourceStamp.capture(sourceURL),
              PhotoSourceStamp.capture(sourceURL) == version else {
            throw Engine.ExportError.writeFailed(L10n.tr("照片已变化，请刷新后重试。"))
        }
        let fm = FileManager.default
        try fm.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
        let settings = makeRoundTripExportSettings(colorSpace: colorSpace)
        let exportContext = MetalEngine.shared.makeExportCIContext()
        let rendered = Engine.render(
            source,
            params,
            forExport: true,
            targetPeakNits: 100.0,
            useStageCache: false,
            exportMaxLongEdge: 0,
            exportCropAspect: "none",
            exportPreferHalfFloat: false,
            exportContext: exportContext,
            shouldCancel: shouldCancel
        )
        if shouldCancel?() == true { throw CancellationError() }

        let staging = targetDirectory.appendingPathComponent(".phos-extedit-\(UUID().uuidString).tif")
        defer { try? fm.removeItem(at: staging) }
        try Engine.write(
            rendered,
            to: staging,
            settings: settings,
            sourceURL: sourceURL,
            exportContext: exportContext,
            shouldCancel: shouldCancel
        )
        if shouldCancel?() == true { throw CancellationError() }

        var attempts = 0
        while attempts < 16 {
            let dest = resolveSiblingTIFFURL(for: sourceURL, virtualCopyName: virtualCopyName, in: targetDirectory)
            do {
                if shouldCancel?() == true { throw CancellationError() }
                guard PhotoSourceStamp.capture(sourceURL) == version else {
                    throw Engine.ExportError.writeFailed(L10n.tr("照片已变化，请刷新后重试。"))
                }
                try ExportCommit.create(staging, at: dest)
                return dest
            } catch POSIXError.EEXIST {
                attempts += 1
                continue
            }
        }
        throw Engine.ExportError.writeFailed("无法分配不冲突的外部编辑 TIFF 文件名")
    }

    static func openFile(_ fileURL: URL, in appURL: URL, completion: @escaping @Sendable (Error?) -> Void) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open([fileURL], withApplicationAt: appURL, configuration: config) { _, error in
            completion(error)
        }
    }
}
