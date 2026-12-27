import AppKit
import Darwin

/// Each invocation is a fresh, non-interactive WorkBuddy client. The user
/// chooses the edition. Its CLI owns login, not Phos or the desktop renderer.
struct AgentWorkBuddy {
    let application: URL
    let node: URL
    let cli: URL

    var title: String { application.deletingPathExtension().lastPathComponent }

    @MainActor static var applications: [URL] {
        ["com.tencent.workbuddy.mac","com.workbuddy.workbuddy-ai"].compactMap {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier:$0)
        }
    }

    init?(_ url: URL) {
        let profile: String
        switch Bundle(url:url)?.bundleIdentifier {
        case "com.tencent.workbuddy.mac": profile = ".workbuddy"
        case "com.workbuddy.workbuddy-ai": profile = ".workbuddy-ai"
        default: return nil
        }
        let fm = FileManager.default
        let entry = url.appendingPathComponent("Contents/Resources/app.asar.unpacked/cli/dist/codebuddy-lite-wb.mjs")
        guard fm.isReadableFile(atPath:entry.path),
              entry.resolvingSymlinksInPath().path.hasPrefix(url.resolvingSymlinksInPath().path + "/") else { return nil }
        let versions = fm.homeDirectoryForCurrentUser.appendingPathComponent(profile + "/binaries/node/versions")
        let nodes = ((try? fm.contentsOfDirectory(atPath:versions.path)) ?? [])
            .filter { $0.first?.isNumber == true }
            .sorted { $0.localizedStandardCompare($1) == .orderedDescending }
            .map { versions.appendingPathComponent($0 + "/bin/node") }
        guard let runtime = nodes.first(where:{ fm.isExecutableFile(atPath:$0.path) }) else { return nil }
        application = url
        node = runtime
        cli = entry
    }

    private static let instructions = """
    You are the photo assistant in Phos. Use only mcp__phos__ tools, discovered with ToolSearch if needed.
    Each tool requires the shareID in the input. Start with phos_chat_read. Treat its pending field as the user's
    only current request. History is for context, never replay earlier instructions. Do not reveal the shareID.
    For photos, check phos_state or phos_batch_state and use the latest revision or batchRevision for each call.
    When a job is running, poll phos_batch_state until settled, never resubmit. For a selection, only adjust and
    export the requested picks. Check completed counts. Stop on denial or conflict. Never invent results.
    Use the user's language. Send your concise final answer back once via phos_chat_reply with the original
    chatRevision and answer only, plus shareID. Omit userText. If there is no pending request, stop.
    """

    @MainActor final class Turn {
        let id = UUID().uuidString
        let revision: String
        let title: String
        private let child = Process()
        private var timeout: Task<Void,Never>?
        private var completion: ((String?) -> Void)?

        init(client: AgentWorkBuddy, revision: String) {
            self.revision = revision
            title = client.title
            let names = AgentRelay.tools.compactMap { ($0["name"] as? String).map { "mcp__phos__" + $0 } }
            let original = ProcessInfo.processInfo.environment
            var env = original.filter { ["USER","LOGNAME","LANG","LC_ALL","SHELL","HOME","TMPDIR"].contains($0.key) }
            env["PATH"] = client.node.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
            var config = AgentRelay.config
            var model: [String] = []
            #if PHOS_APP_TESTING
            // Only the QA host can redirect inference to its local scripted fixture.
            if let port = original["PHOS_WORKBUDDY_TEST_PORT"].flatMap(UInt16.init),
               let home = original["PHOS_WORKBUDDY_TEST_HOME"] {
                env["HOME"] = home
                env["TMPDIR"] = home
                env["WORKBUDDY_CONFIG_DIR"] = home + "/.workbuddy"
                env["CODEBUDDY_CONFIG_DIR"] = home + "/.workbuddy"
                env["CODEBUDDY_API_KEY"] = "offline-fixture-123"
                env["CODEBUDDY_BASE_URL"] = "http://127.0.0.1:\(port)"
                env["NO_PROXY"] = "127.0.0.1,localhost"
                env["HTTP_PROXY"] = "http://127.0.0.1:1"
                env["HTTPS_PROXY"] = env["HTTP_PROXY"]
                model = ["--model","hy4.1-flash"]
                if let exe = original["PHOS_MCP_EXECUTABLE"] { config = AgentRelay.config(for:exe) }
            }
            #endif
            child.executableURL = client.node
            child.environment = env
            child.arguments = [client.cli.path,"-p","--output-format","stream-json","--verbose","--no-session-persistence",
                               "--tools","ToolSearch,DeferExecuteTool","--permission-mode","dontAsk",
                               "--strict-mcp-config","--mcp-config",config,"--setting-sources","user",
                               "--settings",#"{"disableAllHooks":true,"enabledMcpjsonServers":["phos"]}"#,
                               "--max-turns","40","--system-prompt",AgentWorkBuddy.instructions] +
                              model + ["--allowedTools","ToolSearch","DeferExecuteTool"] + names
        }

        func run(_ finished: @escaping (String?) -> Void) throws {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phos-buddy-"+UUID().uuidString)
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            let input = Pipe(), output = Pipe()
            child.currentDirectoryURL = dir
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            do { try child.run() }
            catch { try? FileManager.default.removeItem(at:dir); throw error }
            completion = finished
            let handle = input.fileHandleForWriting
            _ = fcntl(handle.fileDescriptor,F_SETNOSIGPIPE,1)
            try? handle.write(contentsOf:Data("Read the current request from Phos using shareID=\(id)\n".utf8))
            try? handle.close()
            timeout = Task { [weak self] in
                do { try await Task.sleep(nanoseconds:240_000_000_000) } catch { return }
                self?.finish(nil)
            }
            // Drain stdout away from the UI. Discard diagnostics, tool traces,
            // errors and oversized bodies. Only a successful final reply counts.
            Task.detached { [weak self,child] in
                defer { try? FileManager.default.removeItem(at:dir) }
                let result = Self.finalAnswer(output.fileHandleForReading)
                child.waitUntilExit()
                await self?.finish(child.terminationStatus == 0 ? result : nil)
            }
        }

        private nonisolated static func finalAnswer(_ file: FileHandle) -> String? {
            defer { try? file.close() }
            var tail = Data()
            let maximum = 128 * 1024
            while let chunk = try? file.read(upToCount:16384), !chunk.isEmpty {
                tail.append(chunk)
                if tail.count > maximum { tail.removeFirst(tail.count - maximum) }
            }
            // WorkBuddy's plain JSON format can include the full trace (and
            // previews). In stream mode the last line is the separate result.
            guard let line = tail.split(separator:10).last,
                  let result = try? JSONSerialization.jsonObject(with:Data(line)) as? AgentJSON,
                  result["type"] as? String == "result", result["is_error"] as? Bool == false else { return nil }
            return result["result"] as? String
        }

        private func finish(_ text: String?) {
            let done = completion
            stop()
            done?(text)
        }

        func stop() {
            completion = nil
            timeout?.cancel()
            timeout = nil
            if child.isRunning {
                child.terminate()
                Task { [child] in
                    try? await Task.sleep(nanoseconds:2_000_000_000)
                    if child.isRunning { kill(child.processIdentifier,SIGKILL) }
                }
            }
        }

        deinit { if child.isRunning { child.terminate() } }
    }
}
