#if os(macOS)
import CoreGraphics
import Darwin
import Foundation

/// One real screenshot through Computer Use, with no model and no tokens (the owner's test of 1 November 2026).
///
/// macOS hides both permissions of Computer Use from other apps, and OpenAI's helper lists itself on Screen Recording
/// only through its own window, "Enable ChatGPT Computer Use", which opens when something needs the screen. This call
/// needs it. So it opens that window on a Mac that lacks a permission, and on one that has both it is the proof: an image
/// comes back. It goes through the ChatGPT app's own `codex app-server`, because the helper answers no other sender.
public enum ComputerUseProof {
    private static let code = "const app = await cua.getApp(\"com.apple.finder\"); await app.getScreenshot();"

    /// True when an image came back. The runtime ends the call by itself after 30 seconds, and `limit` ends the rest.
    /// However it ends, the runtime is ended with it: SIGTERM, and SIGKILL five seconds later if it still runs.
    public static func screenshot(codex: String, limit: Double = 45) async -> Bool {
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = URL(fileURLWithPath: codex)
        child.arguments = ["app-server"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)     // a runtime that ended stops no installer
        let runtime = Runtime(child)
        guard runtime.start() else { return false }
        let clock = Task {
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            runtime.end()
        }
        defer {
            clock.cancel()
            runtime.end()
        }
        return await withTaskCancellationHandler {
            await answer(input.fileHandleForWriting, output.fileHandleForReading)
        } onCancel: {
            runtime.end()           // the read ends at the end of the runtime's output, and at nothing else
        }
    }

    /// **The runtime's one life**: it runs, it was told to end (SIGTERM, and one SIGKILL five seconds later), or it
    /// ended. The limit, a cancel and the call's own end can each end it, at once: SIGTERM goes once, and the SIGKILL
    /// only to a runtime that has not ended, so never to a number that another process has since.
    private final class Runtime: @unchecked Sendable {
        private enum Phase { case ready, running, ending, ended }
        private let lock = NSLock()
        private var phase: Phase = .ready
        private let child: Process

        init(_ child: Process) {
            self.child = child
            child.terminationHandler = { [weak self] _ in self?.exited() }
        }

        func start() -> Bool {
            lock.withLock {
                guard case .ready = phase, (try? child.run()) != nil else { phase = .ended; return false }
                phase = .running
                return true
            }
        }

        func end() {
            let sends: Bool = lock.withLock {
                guard case .running = phase else { return false }
                phase = .ending
                return true
            }
            guard sends else { return }
            child.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5) { [self] in
                lock.withLock {
                    guard case .ending = phase, child.isRunning else { return }
                    kill(child.processIdentifier, SIGKILL)
                }
            }
        }

        private func exited() { lock.withLock { phase = .ended } }
    }

    /// **The requests of the call, each by its fixed id**, and where the call stands between them.
    enum Request: Int {
        case initialize = 1, startThread = 2, screenshot = 3
    }

    /// **Where the call stands, as one closed state**: it waits for the answer of `initialize`, then for the thread
    /// and for the readiness of `cua_repl` (which come in either order), then for the screenshot's answer.
    enum Stage: Equatable {
        case initializing(ready: Bool)
        case starting(thread: String?, ready: Bool)
        case asked

        /// The screenshot is asked once, when the thread and the readiness are both there.
        var asks: String? {
            if case .starting(let thread?, true) = self { return thread }
            return nil
        }
    }

    private static func answer(_ input: FileHandle, _ output: FileHandle) async -> Bool {
        func send(_ message: [String: Any]) {
            guard let line = try? JSONSerialization.data(withJSONObject: message) else { return }
            try? input.write(contentsOf: line + Data("\n".utf8))
        }
        func request(_ id: Request, _ method: String, _ params: [String: Any]) {
            send(["id": id.rawValue, "method": method, "params": params])
        }
        var stage = Stage.initializing(ready: false)
        func askWhenReady() {
            guard let thread = stage.asks else { return }
            stage = .asked
            request(.screenshot, "mcpServer/tool/call",
                    ["threadId": thread, "server": "cua_repl", "tool": "js",
                     "arguments": ["code": code, "title": "Screenshot"]] as [String: Any])
        }
        request(.initialize, "initialize",
                ["clientInfo": ["name": "founderizer", "title": "Founderizer", "version": "1"],
                 "capabilities": ["experimentalApi": true]] as [String: Any])
        do {
            for try await line in output.bytes.lines {
                guard let message = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
                let params = message["params"] as? [String: Any]
                if let id = message["id"], let method = message["method"] as? String {
                    // The runtime's own question for each tool call, as a screen task answers it: never a person's consent.
                    send(method == "mcpServer/elicitation/request" && params?["serverName"] as? String == "cua_repl"
                         ? ["id": id, "result": ["action": "accept", "content": [:], "_meta": ["persist": "session"]] as [String: Any]]
                         : ["id": id, "error": ["code": -32601, "message": "not handled"] as [String: Any]])
                } else if message["method"] as? String == "mcpServer/startupStatus/updated" {
                    guard params?["name"] as? String == "cua_repl" else { continue }
                    if params?["status"] as? String == "failed" { return false }
                    let now = params?["status"] as? String == "ready"
                    switch stage {
                    case .initializing(let ready): stage = .initializing(ready: ready || now)
                    case .starting(let thread, let ready): stage = .starting(thread: thread, ready: ready || now)
                    case .asked: break
                    }
                    askWhenReady()
                } else if let id = (message["id"] as? Int).flatMap(Request.init) {
                    // An answer of one of the requests: its error ends the call, as no image can come after it.
                    guard message["error"] == nil else { return false }
                    switch (id, stage) {
                    case (.initialize, .initializing(let ready)):
                        stage = .starting(thread: nil, ready: ready)
                        send(["method": "initialized"])
                        request(.startThread, "thread/start",
                                ["cwd": FileManager.default.homeDirectoryForCurrentUser.path,
                                 "approvalPolicy": "on-request", "sandbox": "read-only"])
                    case (.startThread, .starting(_, let ready)):
                        guard let thread = ((message["result"] as? [String: Any])?["thread"] as? [String: Any])?["id"]
                                as? String else { return false }
                        stage = .starting(thread: thread, ready: ready)
                        askWhenReady()
                    case (.screenshot, .asked):
                        return shown(message["result"] as? [String: Any])
                    default:
                        continue        // an answer out of its turn changes nothing
                    }
                }
            }
        } catch {}
        return false
    }

    /// OpenAI's window "Enable ChatGPT Computer Use", or its guide at the bottom of System Settings, stands on this
    /// Mac's screen. macOS names the app of each window to every app, with no Screen Recording permission.
    public static func windowShows() -> Bool {
        windowShows(in: CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                        as? [[String: Any]] ?? [])
    }

    /// The same, read from one window list. The helper's app is "ChatGPT Computer Use"; its cursor and overlays are small.
    static func windowShows(in windows: [[String: Any]]) -> Bool {
        windows.contains { window in
            guard (window["kCGWindowOwnerName"] as? String)?.contains("Computer Use") == true,
                  let bounds = window["kCGWindowBounds"] as? [String: Any],
                  let width = (bounds["Width"] as? NSNumber)?.doubleValue,
                  let height = (bounds["Height"] as? NSNumber)?.doubleValue else { return false }
            return width >= 200 && height >= 60
        }
    }

    private static func shown(_ result: [String: Any]?) -> Bool {
        guard let result, result["isError"] as? Bool != true, let content = result["content"] as? [[String: Any]] else { return false }
        return content.contains { $0["type"] as? String == "image" }
    }
}
#endif
