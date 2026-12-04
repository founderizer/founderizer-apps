import Darwin
import Foundation
import FleetCore
import FleetSetupIPC
import Security

final class SetupService: NSObject, FleetSetupServiceProtocol, @unchecked Sendable {
    /// Each state below changes only on this queue.
    private let queue = DispatchQueue(label: "fleet.setup.executor")

    /// The executor's process, from its start to the status that the reader took (`launch`).
    private struct Child {
        let pid: pid_t
        let input: FileHandle
    }

    /// **The executor's life.** `running` takes answers; `stopping` got SIGTERM and holds the one timer of its SIGKILL,
    /// takes no answer, and gets no second signal or timer; `idle` has no process. The reader reaps the process on this
    /// queue and makes the run `idle` in the same step, so a pid that a signal names is always still the executor's.
    private enum Phase {
        case idle
        case running(Child)
        case stopping(Child, kill: DispatchWorkItem)
    }

    /// What one run said: its events, its timeline, its failure, and the part of a line that has not ended yet. A new
    /// run gets a new record only once its process started, so a start that fails leaves the last run's words.
    private struct Record {
        var events: [SetupEvent] = []
        var timeline = SetupTimeline()
        var failure = ""
        var lineBuffer = Data()
        var retainedBytes = 0
    }

    private var phase = Phase.idle
    private var record = Record()
    /// The app reads a run as running until its process ended, also while it stops.
    private var running: Bool { if case .idle = phase { false } else { true } }
    private let screenSharing = ScreenSharingTunnels()
    private let kit = Bundle.main.resourceURL!.appendingPathComponent("FleetKit")
    /// The Python of this Mac for the bundled installer. The system's counts only with the developer tools: without
    /// them it is Apple's placeholder, and a run of it opens macOS's dialog about the developer tools (`SetupPython`).
    /// It is looked for at each use, which is rare, so tools that the owner installs later count without a restart.
    private var python: String? { SetupPython.find() }

    func availability(reply: @escaping (Bool, String) -> Void) {
        let available = python != nil && FileManager.default.fileExists(atPath: kit.appendingPathComponent("onboard.py").path)
        reply(available, available ? "" : "The setup executor is not included in this build.")
    }

    // XPC reply blocks can be called from the worker queue below.
    private struct VersionReply: @unchecked Sendable { let call: (Data) -> Void }

    /// Runs `onboard.py version` with fixed arguments and returns its checked JSON line, or empty data.
    func executorVersion(reply: @escaping (Data) -> Void) {
        let reply = VersionReply(call: reply), kit = kit
        guard let python, FileManager.default.fileExists(atPath: kit.appendingPathComponent("onboard.py").path) else {
            reply.call(Data()); return
        }
        DispatchQueue.global(qos: .utility).async {
            let child = Process(), output = Pipe()
            child.executableURL = URL(fileURLWithPath: python)
            child.arguments = ["-B", kit.appendingPathComponent("onboard.py").path, "version"]
            child.currentDirectoryURL = kit
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
            environment["HOME"] = NSHomeDirectory()
            child.environment = environment
            child.standardInput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            child.standardOutput = output
            do { try child.run() } catch { reply.call(Data()); return }
            func wait(_ seconds: Double) {
                let deadline = Date().addingTimeInterval(seconds)
                while child.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            }
            wait(10)
            if child.isRunning {
                // A version answer takes well under a second. Stop the executor and give no answer.
                child.terminate(); wait(2)
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                reply.call(Data()); return
            }
            let data = (try? output.fileHandleForReading.read(upToCount: 4097)) ?? nil
            guard child.terminationReason == .exit, child.terminationStatus == 0, let data, data.count <= 4096,
                  let line = data.split(separator: 10).first,
                  let version = try? JSONDecoder().decode(SetupExecutor.self, from: Data(line)),
                  let checked = try? JSONEncoder().encode(version) else { reply.call(Data()); return }
            reply.call(checked)
        }
    }

    func start(configuration: Data, reply: @escaping (Bool, String) -> Void) {
        queue.sync {
            guard !running, configuration.count < 16_384 else { reply(false, "A setup run is already open."); return }
            do {
                let config = try JSONDecoder().decode(ServerConfiguration.self, from: configuration)
                try config.validate()
                guard let python, FileManager.default.fileExists(atPath: kit.appendingPathComponent("onboard.py").path) else {
                    reply(false, "The setup executor is not included in this build."); return
                }
                let (child, output) = try launch(python: python, arguments: config.arguments, isolated: config.isolatedClient == true)
                record = Record()
                phase = .running(child)
                read(output, of: child.pid)
                reply(true, "")
            } catch { reply(false, "Setup could not start. Check the server fields and local Python installation.") }
        }
    }

    func readEvents(after: Int, reply: @escaping (Data, Bool, String) -> Void) {
        queue.sync {
            let batch = record.events.filter { $0.seq > after }.prefix(100)
            reply((try? JSONEncoder().encode(Array(batch))) ?? Data("[]".utf8), running, record.failure)
        }
    }

    func answer(prompt: String, value: Data, reply: @escaping (Bool) -> Void) {
        queue.sync {
            // Only a run that is not stopping takes an answer.
            guard case .running(let child) = phase, let pending = record.timeline.prompt, pending.id == prompt, value.count < 4096,
                  let answer = try? JSONSerialization.jsonObject(with: value, options: .fragmentsAllowed) else { reply(false); return }
            guard pending.accepts(answer) else { reply(false); return }
            do {
                var line = try JSONSerialization.data(withJSONObject: ["prompt": prompt, "answer": answer])
                line.append(10)
                try child.input.write(contentsOf: line)
                record.timeline.answered(prompt)
                reply(true)
            } catch { reply(false) }
        }
    }

    func cancel(reply: @escaping () -> Void) { queue.sync { stop() }; reply() }
    func openScreenSharing(configuration: Data, reply: @escaping (Int, String) -> Void) {
        screenSharing.open(configuration, reply: reply)
    }
    func closeScreenSharing(configuration: Data, reply: @escaping () -> Void) {
        screenSharing.close(configuration, reply: reply)
    }
    func disconnected() { screenSharing.closeAll(); queue.async { self.stop() } }
    /// SIGTERM to the executor's process group ends a normal executor at once. The SIGKILL after 5 seconds is only for
    /// a child that ignores SIGTERM itself. A run that stops already gets nothing more: one signal, one timer. On the
    /// queue.
    private func stop() {
        guard case .running(let child) = phase else { return }
        kill(-child.pid, SIGTERM)
        let pid = child.pid
        let killer = DispatchWorkItem { [weak self] in
            // The reader's end cancels this; a timer that ran already finds the run idle, or another run.
            guard let self, case .stopping(let stopping, _) = self.phase, stopping.pid == pid else { return }
            Darwin.kill(-pid, SIGKILL)
        }
        phase = .stopping(child, kill: killer)
        queue.asyncAfter(deadline: .now() + 5, execute: killer)
    }

    /// The end of the run of `pid`, after the reader took its status. On the queue.
    private func ended(_ pid: pid_t, status: Int32) {
        let child: Child
        switch phase {
        case .running(let running) where running.pid == pid: child = running
        case .stopping(let stopping, let kill) where stopping.pid == pid: kill.cancel(); child = stopping
        default: return
        }
        try? child.input.close()
        phase = .idle
        if record.timeline.result == nil && record.failure.isEmpty {
            record.failure = "Setup ended before verification (status \(status >> 8), signal \(status & 127)). Resume to check the server before continuing."
        }
    }

    /// Reads the executor's lines until its end, then takes its status: off the queue, with each step on it.
    private func read(_ output: FileHandle, of pid: pid_t) {
        DispatchQueue.global(qos: .utility).async {
            while true {
                let data = output.availableData
                if data.isEmpty { break }
                self.queue.sync { self.consume(data, of: pid) }
            }
            // The wait leaves the status with the system, and the reap is on the queue: a signal of `stop` (also the
            // timer's), which is on the queue too, thus never names a pid that was reaped and can be another process's.
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
            self.queue.sync {
                var status: Int32 = 0
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                self.ended(pid, status: status)
            }
        }
    }

    /// Starts the executor: its process and its two pipes, or a throw with nothing left running.
    private func launch(python: String, arguments: [String], isolated: Bool) throws -> (Child, FileHandle) {
        // Move pipe descriptors above stdio before spawn actions; this avoids dup2 collisions.
        func channel() throws -> [Int32] {
            var raw: [Int32] = [0, 0]
            guard pipe(&raw) == 0 else { throw SetupError.invalidConfiguration }
            let descriptors = raw.map { fcntl($0, F_DUPFD_CLOEXEC, 10) }
            raw.forEach { close($0) }
            guard descriptors.allSatisfy({ $0 >= 10 }) else {
                descriptors.filter { $0 >= 0 }.forEach { close($0) }; throw SetupError.invalidConfiguration
            }
            return descriptors
        }
        var opened: [Int32] = []
        defer { opened.forEach { close($0) } }
        let stdin = try channel(); opened += stdin
        let stdout = try channel(); opened += stdout
        let null = open("/dev/null", O_WRONLY | O_CLOEXEC)
        guard null >= 0 else { throw SetupError.invalidConfiguration }
        opened.append(null)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions); posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_adddup2(&actions, stdin[0], STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, stdout[1], STDOUT_FILENO)
        posix_spawn_file_actions_adddup2(&actions, null, STDERR_FILENO)
        for fd in opened where fd > STDERR_FILENO { posix_spawn_file_actions_addclose(&actions, fd) }
        guard posix_spawn_file_actions_addchdir_np(&actions, kit.path) == 0 else { throw SetupError.invalidConfiguration }
        // A child keeps every signal that its parent ignores, and the XPC runtime ignores SIGTERM in this service. The
        // executor gets the default action for every signal and an empty mask, so that Stop's SIGTERM ends it at once.
        var defaults = sigset_t(), unblocked = sigset_t()
        sigfillset(&defaults); sigemptyset(&unblocked)
        guard posix_spawnattr_setsigdefault(&attributes, &defaults) == 0, posix_spawnattr_setsigmask(&attributes, &unblocked) == 0 else {
            throw SetupError.invalidConfiguration
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        posix_spawnattr_setpgroup(&attributes, 0)
        let args = [python, "-B", "-u", kit.appendingPathComponent("onboard.py").path] + arguments
        var argv = args.map { strdup($0) } + [nil]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        environment["HOME"] = NSHomeDirectory()
        if isolated {
            let client = AppFolders.Build.development.clientDirectory(in: URL(fileURLWithPath: NSHomeDirectory()))
            environment["FOUNDERIZER_DEV_CLIENT"] = "1"
            environment["FLEET_HOME"] = client.appendingPathComponent("setup").path
        } else {
            environment.removeValue(forKey: "FOUNDERIZER_DEV_CLIENT")
        }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, python, &actions, &attributes, &argv, &envp) == 0 else { throw SetupError.invalidConfiguration }
        let input = FileHandle(fileDescriptor: stdin[1], closeOnDealloc: true)
        let output = FileHandle(fileDescriptor: stdout[0], closeOnDealloc: true)
        opened.removeAll { [stdin[1], stdout[0]].contains($0) }
        return (Child(pid: pid, input: input), output)
    }

    /// The executor's output, for the run of `pid` only. On the queue.
    private func consume(_ data: Data, of pid: pid_t) {
        switch phase {
        case .running(let child) where child.pid == pid: break
        case .stopping(let child, _) where child.pid == pid: break
        default: return
        }
        guard record.failure.isEmpty else { return }
        record.lineBuffer.append(data)
        guard record.lineBuffer.count <= 1_048_576 else { record.failure = "Setup status exceeded its size limit."; stop(); return }
        while let end = record.lineBuffer.firstIndex(of: 10) {
            let line = Data(record.lineBuffer[..<end]); record.lineBuffer.removeSubrange(...end)
            if line.isEmpty { continue }
            do {
                let event = try JSONDecoder().decode(SetupEvent.self, from: line)
                try record.timeline.append(event)
                record.retainedBytes += line.count
                guard record.retainedBytes <= 4_194_304 else { throw SetupError.invalidEvent }
                record.events.append(event)
            } catch { record.failure = "Setup returned an invalid status. Resume to check the server."; stop(); return }
        }
    }
}

final class Listener: NSObject, NSXPCListenerDelegate {
    let requirement: String
    init(requirement: String) { self.requirement = requirement }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        // A development app opened with --connect-live-fleet reads the live state, and so does this service from its
        // first read of its state (its SSH ledger): launchd gave it none of the app's arguments or environment.
        if AppFolders.Build.liveOptIn(pid: connection.processIdentifier) {
            setenv(AppFolders.Build.liveVariable, "1", 1)
        }
        connection.setCodeSigningRequirement(requirement)
        let service = SetupService()
        connection.exportedInterface = NSXPCInterface(with: FleetSetupServiceProtocol.self)
        connection.exportedObject = service
        connection.invalidationHandler = { service.disconnected() }
        connection.interruptionHandler = { service.disconnected() }
        connection.resume()
        return true
    }
}

// Bind the service to this exact containing app's designated signing requirement.
let appURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
var appCode: SecStaticCode?
var requirement: SecRequirement?
var requirementText: CFString?
guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &appCode) == errSecSuccess,
      let appCode, SecCodeCopyDesignatedRequirement(appCode, [], &requirement) == errSecSuccess,
      let requirement, SecRequirementCopyString(requirement, [], &requirementText) == errSecSuccess,
      let requirementText else { NSLog("Founderizer setup could not read the containing app signature"); exit(1) }
signal(SIGPIPE, SIG_IGN)
let delegate = Listener(requirement: requirementText as String)
let listener = NSXPCListener.service()
listener.delegate = delegate
listener.resume()
