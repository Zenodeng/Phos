import Foundation
import CoreImage
import CoreGraphics
import Darwin

/// 可选 LibRaw 动态解码引擎（零 App 体积膨胀）。
/// 通过 Darwin `dlopen` 按需加载本机安装的 `libraw.dylib`（或回退 `dcraw_emu` 命令行），
/// 提供 32-bit 浮点线性输出、场景线性广色域（ProPhoto → 扩展线性 sRGB）、富士 X-Trans Markesteijn 3-pass 去马赛克与多通道高光色彩重建（Highlight Mode 5）。
enum LibRawInstallError: LocalizedError, Equatable {
    case needsCommandLineTools
    case cancelled
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .needsCommandLineTools:
            return "本机尚未安装 Homebrew 或 Xcode 命令行工具，无法自动编译安装 LibRaw。"
        case .cancelled:
            return "已取消安装 LibRaw。"
        case .failed(let msg):
            return msg
        }
    }
}

final class LibRawEngine: @unchecked Sendable {
    static let shared = LibRawEngine()

    static var installCommand: String {
        if let bundled = Bundle.main.url(forResource: "install_libraw", withExtension: "sh", subdirectory: "Scripts") {
            let escaped = bundled.path.replacingOccurrences(of: "\"", with: "\\\"")
            return "sh \"\(escaped)\""
        }
        return "sh Scripts/install_libraw.sh"
    }

    static var supportDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Phos/LibRaw", isDirectory: true)
    }

    private struct ProcessedMemImage {
        var type: Int32      // LIBRAW_IMAGE_BITMAP = 2
        var height: UInt16
        var width: UInt16
        var colors: UInt16
        var bits: UInt16
        var dataSize: UInt32
        // followed immediately by flexible array `unsigned char data[1]`
    }

    private typealias FnInit = @convention(c) (UInt32) -> UnsafeMutableRawPointer?
    private typealias FnClose = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias FnOpenFile = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Int32
    private typealias FnUnpack = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias FnDcrawProcess = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    private typealias FnMakeMemImage = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutablePointer<Int32>?) -> UnsafeMutableRawPointer?
    private typealias FnClearMem = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias FnVersion = @convention(c) () -> UnsafePointer<CChar>?
    private typealias FnCameraList = @convention(c) () -> UnsafePointer<UnsafePointer<CChar>?>?
    private typealias FnCameraCount = @convention(c) () -> Int32
    private typealias FnSetInt = @convention(c) (UnsafeMutableRawPointer?, Int32) -> Void
    private typealias FnSetFloat = @convention(c) (UnsafeMutableRawPointer?, Float) -> Void
    private typealias FnSetGamma = @convention(c) (UnsafeMutableRawPointer?, Int32, Float) -> Void

    private struct Symbols {
        let handle: UnsafeMutableRawPointer
        let path: String
        let version: String
        let librawInit: FnInit
        let librawClose: FnClose
        let librawOpenFile: FnOpenFile
        let librawUnpack: FnUnpack
        let librawDcrawProcess: FnDcrawProcess
        let librawMakeMemImage: FnMakeMemImage
        let librawClearMem: FnClearMem
        let cameraList: FnCameraList?
        let cameraCount: FnCameraCount?
        let setOutputBps: FnSetInt?
        let setOutputColor: FnSetInt?
        let setHighlight: FnSetInt?
        let setDemosaic: FnSetInt?
        let setNoAutoBright: FnSetInt?
        let setUseCameraWB: FnSetInt?
        let setBright: FnSetFloat?
        let setGamma: FnSetGamma?
    }

    private let lock = NSLock()
    private var cachedSymbols: Symbols?
    private var probed = false

    private static var candidateLibraryPaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/Library/Application Support/Phos/LibRaw/libraw.dylib",
            "\(home)/Library/Application Support/Phos/LibRaw/libraw_r.dylib",
            "/opt/homebrew/opt/libraw/lib/libraw.dylib",
            "/opt/homebrew/lib/libraw.dylib",
            "/usr/local/opt/libraw/lib/libraw.dylib",
            "/usr/local/lib/libraw.dylib"
        ]
    }

    private static var candidateCLIBinaries: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/Library/Application Support/Phos/LibRaw/dcraw_emu",
            "/opt/homebrew/bin/dcraw_emu",
            "/usr/local/bin/dcraw_emu"
        ]
    }

    /// 供设置与检查器查询当前可用状态
    var isAvailable: Bool {
        resolveSymbols() != nil || resolveCLIBinary() != nil
    }

    var statusSummary: String {
        if let sym = resolveSymbols() {
            return "LibRaw \(sym.version)（动态库已就绪）"
        }
        if let cli = resolveCLIBinary() {
            return "LibRaw dcraw_emu（\(URL(fileURLWithPath: cli).lastPathComponent) 已就绪）"
        }
        return "未安装可选 LibRaw（保持零体积）"
    }

    var libraryPath: String? {
        resolveSymbols()?.path ?? resolveCLIBinary()
    }

    func rescan() {
        lock.lock()
        probed = false
        lock.unlock()
        _ = resolveSymbols()
    }

    private func resolveCLIBinary() -> String? {
        Self.candidateCLIBinaries.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func resolveSymbols() -> Symbols? {
        lock.lock()
        defer { lock.unlock() }
        if let s = cachedSymbols { return s }
        if probed { return nil }
        probed = true

        for path in Self.candidateLibraryPaths {
            guard FileManager.default.fileExists(atPath: path) else { continue }
            guard let h = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { continue }

            func sym<T>(_ name: String) -> T? {
                guard let p = dlsym(h, name) else { return nil }
                return unsafeBitCast(p, to: T.self)
            }

            guard let fInit: FnInit = sym("libraw_init"),
                  let fClose: FnClose = sym("libraw_close"),
                  let fOpen: FnOpenFile = sym("libraw_open_file"),
                  let fUnpack: FnUnpack = sym("libraw_unpack"),
                  let fProcess: FnDcrawProcess = sym("libraw_dcraw_process"),
                  let fMakeMem: FnMakeMemImage = sym("libraw_dcraw_make_mem_image"),
                  let fClearMem: FnClearMem = sym("libraw_dcraw_clear_mem") else {
                dlclose(h)
                continue
            }
            let fVer: FnVersion? = sym("libraw_version")
            let verStr = fVer?().map { String(cString: $0) } ?? "unknown"
            let loaded = Symbols(
                handle: h,
                path: path,
                version: verStr,
                librawInit: fInit,
                librawClose: fClose,
                librawOpenFile: fOpen,
                librawUnpack: fUnpack,
                librawDcrawProcess: fProcess,
                librawMakeMemImage: fMakeMem,
                librawClearMem: fClearMem,
                cameraList: sym("libraw_cameraList"),
                cameraCount: sym("libraw_cameraCount"),
                setOutputBps: sym("libraw_set_output_bps"),
                setOutputColor: sym("libraw_set_output_color"),
                setHighlight: sym("libraw_set_highlight"),
                setDemosaic: sym("libraw_set_demosaic"),
                setNoAutoBright: sym("libraw_set_no_auto_bright"),
                // 标准 C API 通常不导出 libraw_set_use_camera_wb（多通过结构体 params.use_camera_wb 控制），此处保留可选查找以兼容带扩展封装符号的发行库。
                setUseCameraWB: sym("libraw_set_use_camera_wb"),
                setBright: sym("libraw_set_bright"),
                setGamma: sym("libraw_set_gamma")
            )
            cachedSymbols = loaded
            return loaded
        }
        return nil
    }

    /// 使用 LibRaw 解码 RAW 文件至 32-bit 线性浮点 Core Image（进入 Phos 32-bit 扩展线性 Metal 管线）。
    /// - Parameters:
    ///   - url: RAW 文件路径
    ///   - highlightMode: 0=裁剪, 1=保留无裁, 2=混合, 5=多通道色彩重建（默认 5）
    ///   - linearCameraSpace: 为 true 且配合完整 DCP ColorMatrix 时输出未映射相机线性 RGB（output_color = 0），否则输出线性 sRGB / ProPhoto
    ///   - sceneLinear: 为 true 时采用广色域 ProPhoto 线性（output_color = 4）再精确映射至扩展线性 sRGB，保留广色域高光色度
    func decode(_ url: URL, highlightMode: Int = 5, linearCameraSpace: Bool = false, sceneLinear: Bool = false,
                shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        if let sym = resolveSymbols() {
            if let ci = decodeViaDylib(sym, url: url, highlightMode: highlightMode,
                                       linearCameraSpace: linearCameraSpace, sceneLinear: sceneLinear,
                                       shouldCancel: shouldCancel) {
                return ci
            }
        }
        if shouldCancel?() == true { return nil }
        if let cli = resolveCLIBinary() {
            return decodeViaCLI(cli, url: url, highlightMode: highlightMode,
                                linearCameraSpace: linearCameraSpace, sceneLinear: sceneLinear,
                                shouldCancel: shouldCancel)
        }
        return nil
    }

    /// 读取已加载 LibRaw 动态库支持的全部相机型号列表（未安装时返回空数组）。
    func libRawSupportedCameras() -> [String] {
        guard let sym = resolveSymbols(),
              let listFn = sym.cameraList,
              let countFn = sym.cameraCount,
              let ptr = listFn() else { return [] }
        let count = Int(max(0, countFn()))
        var out: [String] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            if let cStr = ptr[i] {
                let s = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty { out.append(s) }
            }
        }
        return out
    }

    struct CameraCatalogSummary {
        let appleRAW: [String]
        let libRaw: [String]
        let libRawVersion: String?
        let rawExtensions: [String]
    }

    static func supportedCameraCatalog() -> CameraCatalogSummary {
        let apple = CIRAWFilter.supportedCameraModels.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        let libRaw = shared.libRawSupportedCameras().sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
        let ver = shared.resolveSymbols()?.version
        let exts = Engine.rawSet.sorted().map { ".\($0.uppercased())" }
        return CameraCatalogSummary(appleRAW: apple, libRaw: libRaw, libRawVersion: ver, rawExtensions: exts)
    }

    /// 应用内一键安装可选 LibRaw 动态库（优先秒级复用本机 Homebrew 预编译库，无 Homebrew 时自动用 Xcode CLT 编译；零命令行）。
    func installOneClick(progress: @escaping @Sendable (String) -> Void) async throws {
        try Task.checkCancellation()
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let fm = FileManager.default
            let destDir = Self.supportDirectory
            let destLib = destDir.appendingPathComponent("libraw.dylib")
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

            let brewCandidates = [
                "/opt/homebrew/opt/libraw/lib/libraw.dylib",
                "/opt/homebrew/lib/libraw.dylib",
                "/usr/local/opt/libraw/lib/libraw.dylib",
                "/usr/local/lib/libraw.dylib"
            ]
            if let brewLib = brewCandidates.first(where: { fm.fileExists(atPath: $0) }) {
                progress("检测到本机已安装 Homebrew LibRaw，正在配置…")
                let tmpLib = destDir.appendingPathComponent("libraw.\(UUID().uuidString).tmp")
                defer { try? fm.removeItem(at: tmpLib) }
                try Task.checkCancellation()
                let resolved = URL(fileURLWithPath: brewLib).resolvingSymlinksInPath()
                try fm.copyItem(at: resolved, to: tmpLib)
                let idProc = Process()
                idProc.executableURL = URL(fileURLWithPath: "/usr/bin/install_name_tool")
                idProc.arguments = ["-id", destLib.path, tmpLib.path]
                idProc.standardOutput = FileHandle.nullDevice
                idProc.standardError = FileHandle.nullDevice
                try idProc.run()
                idProc.waitUntilExit()
                try Task.checkCancellation()

                let signProc = Process()
                signProc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                signProc.arguments = ["--force", "--sign", "-", tmpLib.path]
                signProc.standardOutput = FileHandle.nullDevice
                signProc.standardError = FileHandle.nullDevice
                try signProc.run()
                signProc.waitUntilExit()
                try Task.checkCancellation()

                if fm.fileExists(atPath: destLib.path) { _ = try fm.replaceItemAt(destLib, withItemAt: tmpLib) }
                else { try fm.moveItem(at: tmpLib, to: destLib) }
                self.rescan()
                guard self.isAvailable else {
                    throw LibRawInstallError.failed("已复制 LibRaw 动态库，但符号验证未通过。")
                }
                progress("LibRaw 动态库已就绪！")
                return
            }

            let hasBrew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].contains { fm.isExecutableFile(atPath: $0) }
            let hasClang = fm.isExecutableFile(atPath: "/usr/bin/clang++") && Self.hasCommandLineSDK()
            guard hasBrew || hasClang else {
                throw LibRawInstallError.needsCommandLineTools
            }

            guard let scriptURL = Self.resolveInstallScriptURL() else {
                throw LibRawInstallError.failed("找不到随附的 install_libraw.sh 脚本。")
            }

            progress(hasBrew ? "正在通过 Homebrew 安装 LibRaw…" : "正在下载并编译官方 LibRaw 源码（约需 30 秒）…")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/bash")
            proc.arguments = [scriptURL.path]
            var env = ProcessInfo.processInfo.environment
            let oldPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(oldPath)"
            proc.environment = env

            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe

            let handle = pipe.fileHandleForReading
            final class TailCollector: @unchecked Sendable {
                private let lock = NSLock()
                private var lines: [String] = []
                func append(_ more: [String]) {
                    lock.withLock {
                        lines.append(contentsOf: more)
                        if lines.count > 12 { lines.removeFirst(lines.count - 12) }
                    }
                }
                func joined() -> String {
                    lock.withLock { lines.joined(separator: "\n") }
                }
            }
            let collector = TailCollector()
            handle.readabilityHandler = { fh in
                let chunk = fh.availableData
                guard !chunk.isEmpty, let txt = String(data: chunk, encoding: .utf8) else { return }
                let lines = txt.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if let last = lines.last {
                    progress(last)
                }
                collector.append(lines)
            }

            defer { handle.readabilityHandler = nil }
            try Task.checkCancellation()
            try proc.run()
            try await withTaskCancellationHandler {
                while proc.isRunning {
                    try Task.checkCancellation()
                    try await Task.sleep(nanoseconds: 100_000_000)
                }
            } onCancel: {
                if proc.isRunning { proc.terminate() }
            }
            try Task.checkCancellation()
            guard proc.terminationStatus == 0 else {
                let msg = collector.joined()
                if msg.contains("xcode-select --install") || msg.contains("Command Line Tools") {
                    throw LibRawInstallError.needsCommandLineTools
                }
                throw LibRawInstallError.failed(msg.isEmpty ? "安装脚本退出码：\(proc.terminationStatus)" : msg)
            }

            self.rescan()
            guard self.isAvailable else {
                throw LibRawInstallError.failed("脚本执行成功，但未能加载 LibRaw 动态库。")
            }
            progress("LibRaw 已安装并验证通过！")
        }
        try await withTaskCancellationHandler {
            try await worker.value
            try Task.checkCancellation()
        } onCancel: {
            worker.cancel()
        }
    }

    private static func hasCommandLineSDK() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["--show-sdk-path"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func resolveInstallScriptURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "install_libraw", withExtension: "sh", subdirectory: "Scripts") {
            return bundled
        }
        let local = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Scripts/install_libraw.sh")
        if FileManager.default.fileExists(atPath: local.path) { return local }
        return nil
    }

    private func decodeViaDylib(_ sym: Symbols, url: URL, highlightMode: Int,
                                linearCameraSpace: Bool, sceneLinear: Bool,
                                shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        guard let handle = sym.librawInit(0) else { return nil }
        defer { sym.librawClose(handle) }

        // 16-bit 线性输出（gamma = 1, 1），关闭自动提亮以保真曝光宽容度，AHD/X-Trans Markesteijn 自动切换
        sym.setOutputBps?(handle, 16)
        let outColorCode: Int32 = linearCameraSpace ? 0 : (sceneLinear ? 4 : 1) // 0=Camera, 1=sRGB, 4=ProPhoto
        sym.setOutputColor?(handle, outColorCode)
        sym.setGamma?(handle, 0, 1.0)
        sym.setGamma?(handle, 1, 1.0)
        sym.setNoAutoBright?(handle, 1)
        sym.setUseCameraWB?(handle, 1)
        sym.setBright?(handle, 1.0)
        sym.setDemosaic?(handle, 3) // 3=AHD (Bayer) / Markesteijn 3-pass (X-Trans)
        let clampedHL = Int32(min(max(highlightMode, 0), 9))
        sym.setHighlight?(handle, clampedHL)

        let rcOpen = url.path.withCString { sym.librawOpenFile(handle, $0) }
        guard rcOpen == 0 else { return nil }
        if shouldCancel?() == true { return nil }
        guard sym.librawUnpack(handle) == 0 else { return nil }
        if shouldCancel?() == true { return nil }
        guard sym.librawDcrawProcess(handle) == 0 else { return nil }
        if shouldCancel?() == true { return nil }

        var errc: Int32 = 0
        guard let memPtr = sym.librawMakeMemImage(handle, &errc), errc == 0 else { return nil }
        defer { sym.librawClearMem(memPtr) }

        let header = memPtr.load(as: ProcessedMemImage.self)
        // type == 2 为 LIBRAW_IMAGE_BITMAP
        guard header.type == 2, header.width > 1, header.height > 1,
              header.colors == 3, header.bits == 16 else { return nil }

        let w = Int(header.width), h = Int(header.height)
        let expectedBytes = w * h * 3 * 2
        guard Int(header.dataSize) >= expectedBytes else { return nil }

        // struct libraw_processed_image_t 在 C 中前部 16 字节固定：
        // enum(4) + ushort height(2) + ushort width(2) + ushort colors(2) + ushort bits(2) + uint data_size(4) = 16 bytes
        let pixelBase = memPtr.advanced(by: 16).bindMemory(to: UInt16.self, capacity: w * h * 3)
        // 转为 RGBAf 扩展线性空间（保留无损精度并直接适配 MetalEngine 32-bit 浮点工作域）
        let pxCount = w * h
        if shouldCancel?() == true { return nil }
        // Fill the final buffer directly. CIImage keeps Data alive after librawClearMem.
        var data = Data(count: pxCount * 4 * MemoryLayout<Float>.stride)
        let complete = data.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) -> Bool in
            let rgba = raw.bindMemory(to: Float.self)
            let inv65535: Float = 1.0 / 65535.0
            for row in 0..<h {
                if row & 31 == 0 && shouldCancel?() == true { return false }
                for i in (row * w)..<((row + 1) * w) {
                    let s = i * 3, d = i * 4
                    rgba[d]     = Float(pixelBase[s])     * inv65535
                    rgba[d + 1] = Float(pixelBase[s + 1]) * inv65535
                    rgba[d + 2] = Float(pixelBase[s + 2]) * inv65535
                    rgba[d + 3] = 1.0
                }
            }
            return true
        }
        guard complete else { return nil }
        let linearCS = CGColorSpace(name: CGColorSpace.linearSRGB) ?? Engine.workingColorSpace
        var ci = CIImage(bitmapData: data, bytesPerRow: w * 16,
                         size: CGSize(width: w, height: h),
                         format: .RGBAf, colorSpace: linearCS)
        if outColorCode == 4 {
            // ProPhoto Linear (D50) → Extended Linear sRGB (D65, Bradford adapted)
            ci = ci.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 2.034190, y: -0.727422, z: -0.306768, w: 0),
                "inputGVector": CIVector(x: -0.228810, y: 1.231731, z: -0.002921, w: 0),
                "inputBVector": CIVector(x: -0.008566, y: -0.153273, z: 1.161839, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
            ])
        }
        return ci
    }

    private func decodeViaCLI(_ cliPath: String, url: URL, highlightMode: Int,
                              linearCameraSpace: Bool, sceneLinear: Bool,
                              shouldCancel: (@Sendable () -> Bool)? = nil) -> CIImage? {
        if shouldCancel?() == true { return nil }
        let tmpOut = FileManager.default.temporaryDirectory
            .appendingPathComponent("phos-libraw-\(UUID().uuidString).tiff")
        defer { try? FileManager.default.removeItem(at: tmpOut) }

        let outColorArg = linearCameraSpace ? "0" : (sceneLinear ? "4" : "1")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: cliPath)
        proc.arguments = [
            "-T", "-6", "-W", "-w",
            "-g", "1", "1",
            "-q", "3",
            "-H", "\(min(max(highlightMode, 0), 9))",
            "-o", outColorArg,
            "-Z", tmpOut.path,
            url.path
        ]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            while proc.isRunning {
                if shouldCancel?() == true {
                    proc.terminate()
                    return nil
                }
                usleep(50_000)
            }
            if shouldCancel?() == true { return nil }
            guard proc.terminationStatus == 0,
                  FileManager.default.fileExists(atPath: tmpOut.path) else { return nil }
            let tiffData = try Data(contentsOf: tmpOut)
            let linearCS = CGColorSpace(name: CGColorSpace.linearSRGB) ?? Engine.workingColorSpace
            // 从内存 Data 构造 CIImage，确保 defer 清理 tmpOut 后图像仍可安全求值
            var ci: CIImage? = CIImage(data: tiffData, options: [.colorSpace: linearCS])
            if ci == nil,
               let src = CGImageSourceCreateWithData(tiffData as CFData, nil),
               let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                ci = CIImage(cgImage: cg, options: [.colorSpace: linearCS])
            }
            if outColorArg == "4", let ciImg = ci {
                ci = ciImg.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: 2.034190, y: -0.727422, z: -0.306768, w: 0),
                    "inputGVector": CIVector(x: -0.228810, y: 1.231731, z: -0.002921, w: 0),
                    "inputBVector": CIVector(x: -0.008566, y: -0.153273, z: 1.161839, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
            }
            return ci
        } catch {
            return nil
        }
    }
}
