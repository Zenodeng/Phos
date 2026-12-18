import CryptoKit
import Foundation

/// 版本比较、人机验证响应识别与多源回退更新引擎的离线回归测试。
@main
struct UpdateTest {
    static var failures = 0

    static func check(_ passed: Bool, _ message: String) {
        if passed {
            print("PASS: \(message)")
        } else {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    private static func makeMinimalSignedBundle(at bundleURL: URL, version: String) throws {
        let fm = FileManager.default
        let macOS = bundleURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let contents = bundleURL.appendingPathComponent("Contents", isDirectory: true)
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let exec = macOS.appendingPathComponent("Phos")
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: exec)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exec.path)
        let plist: [String: Any] = [
            "CFBundleIdentifier": "com.zeno.phos",
            "CFBundleExecutable": "Phos",
            "CFBundleName": "Phos",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": version,
            "LSMinimumSystemVersion": "26.0"
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contents.appendingPathComponent("Info.plist"))
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        proc.arguments = ["--force", "--deep", "--sign", "-", bundleURL.path]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            throw NSError(domain: "UpdateTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "codesign failed"])
        }
    }

    static func main() async {
        let c = UpdateChecker.compare

        check(c("3.2.0", "3.1.0") == 1, "3.2.0 > 3.1.0")
        check(c("3.1.0", "3.1.0") == 0, "3.1.0 == 3.1.0")
        check(c("3.0.1", "3.1.0") == -1, "3.0.1 < 3.1.0")
        check(c("3.10.0", "3.9.0") == 1, "3.10.0 > 3.9.0（字符串比较会判反）")
        check(c("3.9.0", "3.10.0") == -1, "3.9.0 < 3.10.0（字符串比较会判反）")
        check(c("4.0.0", "3.99.99") == 1, "4.0.0 > 3.99.99")
        check(c("10.0.0", "9.9.9") == 1, "10.0.0 > 9.9.9")
        check(c("3.1", "3.1.0") == 0, "3.1 == 3.1.0（缺段补 0）")
        check(c("3.1.1", "3.1") == 1, "3.1.1 > 3.1（缺段补 0）")
        check(c("3.1.0-beta", "3.1.0") == 0, "3.1.0-beta 与 3.1.0 同段（取数字前缀）")
        check(c("3.2.0-rc1", "3.1.9") == 1, "3.2.0-rc1 > 3.1.9")

        let online = "3.2.0", local = "3.1.0"
        check(c(online, local) > 0, "线上 \(online) 比本地 \(local) 新 → 提示更新")

        // 1. UpdateInfo 多源解码与顺序去重
        let legacyOnly = try? JSONDecoder().decode(UpdateInfo.self, from: Data("""
        {"version":"5.0.2","url":"https://zenodeng.com/download/Phos.dmg"}
        """.utf8))
        check(legacyOnly?.downloadURLs.map(\.absoluteString) == ["https://zenodeng.com/download/Phos.dmg"],
              "仅含 url 字段时向下兼容")

        let urlsOnly = try? JSONDecoder().decode(UpdateInfo.self, from: Data("""
        {"version":"5.0.2","urls":["https://a.example/1.dmg","https://b.example/2.dmg"]}
        """.utf8))
        check(urlsOnly?.downloadURLs.map(\.absoluteString) == ["https://a.example/1.dmg", "https://b.example/2.dmg"],
              "仅含 urls 数组时保留完整顺序")

        let merged = try? JSONDecoder().decode(UpdateInfo.self, from: Data("""
        {"version":"5.0.2","url":"https://zenodeng.com/Phos.dmg","urls":[" https://zenodeng.com/Phos.dmg ","ftp://bad.example/x.dmg","https://mirror.example/Phos.dmg"]}
        """.utf8))
        check(merged?.downloadURLs.map(\.absoluteString) == ["https://zenodeng.com/Phos.dmg", "https://mirror.example/Phos.dmg"],
              "urls 与 url 合并去重并过滤非法协议")

        let digest = String(repeating: "a", count: 64)
        let direct = "https://zenodeng.com/download/Phos.dmg"
        let older = UpdateInfo(version: "5.0.1", url: direct, sha256: digest)
        let newer = UpdateInfo(version: "5.0.2", url: direct, sha256: digest)
        let blocked = UpdateInfo(version: "5.0.3", url: direct, minOS: "999.0", sha256: digest)
        let conflict = UpdateInfo(version: "5.0.2", url: direct, sha256: String(repeating: "0", count: 64))
        let resolve = { (sources: [UpdateInfo]) in UpdateChecker.resolve(sources, installed: "5.0.1") }
        check(resolve([]) == .unavailable, "离线不会误报已是最新")
        check(resolve([older]) == .current, "有效同版本清单显示已是最新")
        check(resolve([older,newer]) == .available(newer) && resolve([newer,older]) == .available(newer),
              "不依赖清单返回顺序，首源过期时可发现新版")
        check(resolve([newer,conflict]) == .unavailable, "同版本不同摘要拒绝替换")
        check(resolve([blocked]) == .incompatible("999.0"), "明确区分操作系统版本限制")
        check(resolve([UpdateInfo(version: "5.0.2", url: direct)]) == .unavailable, "拒绝缺失 SHA 的清单")
        check(resolve([UpdateInfo(version: "5.0.x", url: direct, sha256: digest)]) == .unavailable, "拒绝错误版本")
        check(resolve([UpdateInfo(version: "5.0.2", url: "file:///tmp/bad.zip", sha256: digest)]) == .unavailable,
              "远端清单不允许指定本地文件")
        check(resolve([UpdateInfo(version: "5.0.2", url: "http://example.com/bad.zip", sha256: digest)]) == .unavailable,
              "拒绝 HTTP 明文下载")

        // 2. Cloudflare 人机验证与 HTML 响应识别
        let challengeResp = HTTPURLResponse(
            url: URL(string: "https://zenodeng.com/download/Phos.dmg")!,
            statusCode: 403,
            httpVersion: "HTTP/2",
            headerFields: ["CF-Mitigated": "challenge", "Content-Type": "text/html; charset=utf-8"]
        )!
        let okBinaryResp = HTTPURLResponse(
            url: URL(string: "https://zenodeng.com/download/Phos.dmg")!,
            statusCode: 200,
            httpVersion: "HTTP/2",
            headerFields: ["Content-Type": "application/octet-stream"]
        )!
        let htmlBytes = Data("  \u{FEFF}<!DOCTYPE html><html><title>Just a moment...</title></html>".utf8)
        let zipMagic = Data([0x50, 0x4B, 0x03, 0x04, 0x14, 0x00, 0x00, 0x00])
        check(UpdateChecker.isChallengeOrHTMLResponse(challengeResp), "拦截 cf-mitigated: challenge 与 text/html 响应")
        check(!UpdateChecker.isChallengeOrHTMLResponse(okBinaryResp, sampleData: zipMagic), "放行正常二进制安装包头字节")
        check(UpdateChecker.looksLikeHTMLPayload(htmlBytes) && !UpdateChecker.looksLikeHTMLPayload(zipMagic),
              "looksLikeHTMLPayload 准确识别验证页并放行 ZIP 头")

        // 3. 端到端多源自动回退：源1(HTML验证页) -> 源2(坏哈希) -> 源3(合法签名安装包)
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("phos-update-fallback-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpDir) }
        do {
            let srcDir = tmpDir.appendingPathComponent("src", isDirectory: true)
            let destApp = tmpDir.appendingPathComponent("Phos.app", isDirectory: true)
            let backupRoot = tmpDir.appendingPathComponent("backups", isDirectory: true)
            let candApp = srcDir.appendingPathComponent("Phos.app", isDirectory: true)
            let htmlFakeZip = tmpDir.appendingPathComponent("mirror1-challenge.zip")
            let corruptZip = tmpDir.appendingPathComponent("mirror2-corrupt.zip")
            let validZip = tmpDir.appendingPathComponent("mirror3-valid.zip")

            try makeMinimalSignedBundle(at: destApp, version: "1.0.0")
            try makeMinimalSignedBundle(at: candApp, version: "2.0.0")

            let dittoProc = Process()
            dittoProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            dittoProc.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", candApp.path, validZip.path]
            try dittoProc.run()
            dittoProc.waitUntilExit()
            check(dittoProc.terminationStatus == 0, "构建最小签名测试压缩包成功")

            try htmlBytes.write(to: htmlFakeZip)
            try Data("CORRUPT_ARCHIVE_BYTES".utf8).write(to: corruptZip)
            let validBytes = try Data(contentsOf: validZip)
            let realSHA = CryptoKit.SHA256.hash(data: validBytes).map { String(format: "%02x", $0) }.joined()

            let info = UpdateInfo(
                version: "2.0.0",
                page: "https://zenodeng.com/help",
                url: validZip.absoluteString,
                urls: [htmlFakeZip.absoluteString, corruptZip.absoluteString, validZip.absoluteString],
                minOS: "26.0",
                sha256: realSHA
            )
            do {
                try AppUpdateInstaller.verifyCandidateBundle(at: candApp, minOS: nil, version: "2.0.1")
                check(false, "拒绝和清单不符的包版本")
            } catch AppUpdateError.invalidBundle { check(true, "拒绝和清单不符的包版本") }
            do {
                try await AppUpdateInstaller.downloadAndReplace(info: info, destination: destApp,
                    backupRoot: backupRoot, beforeInstall: { throw AppUpdateError.blocked("save") }) { _ in }
                check(false, "保存失败取消安装")
            } catch AppUpdateError.blocked {
                check(!fm.fileExists(atPath: backupRoot.path), "保存失败取消安装")
            }
            do {
                try await AppUpdateInstaller.downloadAndReplace(info: info, destination: destApp,
                    backupRoot: backupRoot, beforeInstall: { throw CancellationError() }) { _ in }
                check(false, "取消请求不替换")
            } catch is CancellationError { check(!fm.fileExists(atPath: backupRoot.path), "取消请求不替换") }
            do {
                try AppUpdateInstaller.replaceInstalledBundle(candidate: candApp, destination: destApp, backupRoot: corruptZip)
                check(false, "备份不可用时保留旧版")
            } catch {
                try AppUpdateInstaller.verifyCandidateBundle(at: destApp, minOS: nil, version: "1.0.0")
                check(true, "备份不可用时保留旧版")
            }
            try await AppUpdateInstaller.downloadAndReplace(
                info: info,
                destination: destApp,
                backupRoot: backupRoot
            ) { _ in }

            do {
                try AppUpdateInstaller.replaceInstalledBundle(candidate: candApp, destination: destApp, backupRoot: backupRoot)
                check(false, "拒绝同版本重复替换")
            } catch AppUpdateError.invalidBundle { check(true, "拒绝同版本重复替换") }
            let updatedPlistData = try Data(contentsOf: destApp.appendingPathComponent("Contents/Info.plist"))
            let updatedPlist = try PropertyListSerialization.propertyList(from: updatedPlistData, options: [], format: nil) as? [String: Any]
            check((updatedPlist?["CFBundleShortVersionString"] as? String) == "2.0.0",
                  "命中 HTML 验证页与错误哈希后自动回退至第 3 源并原子升级到 2.0.0")
        } catch {
            check(false, "多源自动回退端到端测试异常：\(error.localizedDescription)")
        }

        // 4. AppUpdatePhase.blocksSheetDismissal 状态语义
        check(AppUpdatePhase.checking.blocksSheetDismissal, "checking 阶段阻止误关弹窗")
        check(AppUpdatePhase.downloading(progress: 0.5, receivedBytes: 50, expectedBytes: 100).blocksSheetDismissal,
              "downloading 阶段阻止误关弹窗")
        check(AppUpdatePhase.verifying.blocksSheetDismissal, "verifying 阶段阻止误关弹窗")
        check(AppUpdatePhase.installing.blocksSheetDismissal, "installing 阶段阻止误关弹窗")
        check(!AppUpdatePhase.relaunching.blocksSheetDismissal && AppUpdatePhase.relaunching.isBusy,
              "relaunching 阶段放行弹窗关闭且保持 isBusy=true")
        check(!AppUpdatePhase.idle.blocksSheetDismissal && !AppUpdatePhase.failed("err").blocksSheetDismissal,
              "idle 与 failed 阶段允许关闭弹窗")

        // 5. makeRelaunchShellArguments 位置参数隔离与防注入
        let trickyPath = "/Applications/Phos 'Beta'/Phos Copy.app"
        let shellArgs = AppUpdateInstaller.makeRelaunchShellArguments(
            pid: 98765,
            targetPath: trickyPath,
            maxWaitIterations: 120,
            action: .openApp
        )
        check(shellArgs.count >= 6 && shellArgs[0] == "-c" && shellArgs[2] == "_" &&
              shellArgs[3] == "98765" && shellArgs[4] == trickyPath && shellArgs[5] == "120",
              "重启参数使用位置参数精确传递 PID、带空格/单引号路径和等待上限")
        check(shellArgs[1].contains("trap \"\" HUP") && shellArgs[1].contains("! kill -0 \"$pid\"") &&
              !shellArgs[1].contains(trickyPath),
              "重启脚本包含 SIGHUP 忽略与进程存活退出检查，且不直接拼接目标路径")

        // 6. 真实分离重启守护进程端到端测试
        let watcherDir = fm.temporaryDirectory.appendingPathComponent("phos-relaunch-watcher-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: watcherDir) }
        do {
            try fm.createDirectory(at: watcherDir, withIntermediateDirectories: true)
            let markerURL = watcherDir.appendingPathComponent("relaunched 'marker' ok.txt")
            let sleepProc = Process()
            sleepProc.executableURL = URL(fileURLWithPath: "/bin/sleep")
            sleepProc.arguments = ["0.4"]
            try sleepProc.run()

            let t0 = Date()
            try AppUpdateInstaller.spawnRelaunchWatcher(
                pid: sleepProc.processIdentifier,
                targetURL: markerURL,
                maxWaitIterations: 80,
                action: .touchMarker
            )
            let spawnElapsed = Date().timeIntervalSince(t0)
            let createdTooEarly = fm.fileExists(atPath: markerURL.path)
            check(spawnElapsed < 1.0 && !createdTooEarly,
                  "spawnRelaunchWatcher 在目标进程退出前快速返回且不提前触发重启动作")

            sleepProc.waitUntilExit()
            var created = false
            for _ in 0..<50 {
                if fm.fileExists(atPath: markerURL.path) {
                    created = true
                    break
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            check(created, "目标进程退出后分离的守护进程在 2.5 秒内自动执行后续动作")
        } catch {
            check(false, "分离重启守护进程测试异常：\(error.localizedDescription)")
        }

        // 7. terminateApplicationCleanly 回调顺序与超时兜底验证
        do {
            var events: [String] = []
            await MainActor.run {
                AppUpdateInstaller.terminateApplicationCleanly(
                    dismissPresentation: { events.append("dismiss") },
                    beforeForceExit: { events.append("beforeForceExit") },
                    sheetWaitPollInterval: 0.01,
                    maxSheetWaitPolls: 2,
                    forceExitTimeout: 0.1,
                    terminateHandler: { events.append("terminate") },
                    exitHandler: { events.append("exit") }
                )
            }
            for _ in 0..<40 {
                let done = await MainActor.run { events.contains("exit") }
                if done { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            check(events == ["dismiss", "terminate", "beforeForceExit", "exit"],
                  "干净退出链路按 dismiss → terminate → beforeForceExit → exit 顺序执行")
        }

        print(failures == 0 ? "\n全部通过" : "\n\(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}
