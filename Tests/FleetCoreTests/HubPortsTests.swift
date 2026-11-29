import Foundation
import Testing
@testable import FleetCore

/// The kernel rule of the hub's ports (`HubPorts`): the root run that this Mac makes once for each release of a hub on
/// the hub's machine. The run's shell text runs here, in `/bin/sh` and `/bin/bash`, on a folder that stands in for
/// root's clone. Its `hubsetup.py` writes down each call, and answers with the words of the real step (fleet-pilot
/// `hubsetup.py`, `ports_keep`), which reads the rule first and installs it only where it does not hold.
struct HubPortsTests {
    static let hub = URL(string: "http://100.80.1.2:8765")!
    static let fleet = "89abcdef01234567"
    static let db = "gen-1"
    static let now: Double = 1_762_800_000

    // The real step's words, and a line of the real kit-clone.
    static let already = "Founderizer: the hub's ports answer only as their own users (port 8765, 9418 and "
        + "127.0.0.1:8767; already)"
    static let made = "Founderizer: the hub's ports answer only as their own users (port 8765, 9418 and "
        + "127.0.0.1:8767; made now)"
    static let reading = "Founderizer:   the rule's unit is active"
    static let stopped = "Founderizer install stopped: the hub's ports are not kept for their own users: nft did not "
        + "load it. An agent's user on this server could answer as the hub, so this step stops here"
    static let cloned = "Founderizer: root's own clone is at release 2026.11.900 already (0123456789ab)"

    /// The stand-in for root's clone's `hubsetup.py`. Flag files in its folder say what the hub is like: `holds`, the
    /// rule holds; `old`, a release whose `ports` has no `--keep`; `no-ports`, a release from before `ports`;
    /// `help-fails`, the program gives no help at all; `clone-fails`; `install-fails`, the rule does not load. As the
    /// real step, `ports --keep` reads first and installs only when the rule does not hold.
    static let standIn = #"""
        import os, sys
        here = os.path.dirname(os.path.abspath(__file__))
        args = sys.argv[1:]
        with open(os.path.join(here, "calls"), "a") as log:
            log.write(" ".join(args) + "\n")
        def flag(name):
            return os.path.exists(os.path.join(here, name))
        if args == ["kit-clone"]:
            if flag("clone-fails"):
                print("Founderizer install stopped: root's own clone could not fetch the published repository", file=sys.stderr)
                sys.exit(1)
            print("\#(cloned)")
            sys.exit(0)
        if args == ["--help"]:
            if flag("help-fails"):
                print("Traceback (most recent call last):", file=sys.stderr)
                sys.exit(1)
            print("usage: hubsetup.py [-h] {kit-clone,ports,tcp} ...")
            sys.exit(0)
        if args == ["ports", "--help"]:
            if flag("help-fails"):
                print("Traceback (most recent call last):", file=sys.stderr)
                sys.exit(1)
            if flag("no-ports"):
                print("hubsetup.py: error: argument command: invalid choice: 'ports'", file=sys.stderr)
                sys.exit(2)
            if flag("old"):
                print("usage: hubsetup.py ports [-h] [--hub-user HUB_USER] [--hub-port HUB_PORT] [--check]")
            else:
                print("usage: hubsetup.py ports [-h] [--hub-user HUB_USER] [--hub-port HUB_PORT] [--check] [--keep]")
            sys.exit(0)
        if args == ["ports", "--keep"]:
            print("\#(reading)")
            if flag("holds"):
                print("\#(already)")
                sys.exit(0)
            if flag("install-fails"):
                print("\#(stopped)", file=sys.stderr)
                sys.exit(1)
            open(os.path.join(here, "holds"), "w").close()
            print("\#(made)")
            sys.exit(0)
        sys.exit(3)
        """#

    private func clone(_ flags: [String] = []) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hub-ports-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for flag in flags { try Data().write(to: folder.appendingPathComponent(flag)) }
        try Data(Self.standIn.utf8).write(to: folder.appendingPathComponent("hubsetup.py"))
        return folder
    }

    /// One shell text in a shell of this Mac, to its end: what it printed, on standard output and standard error.
    private func printed(_ text: String, shell: String = "/bin/sh") throws -> String {
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: shell)
        child.arguments = ["-c", text]
        child.standardOutput = pipe
        child.standardError = pipe
        try child.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// The run (or another text) on that folder: what it printed, and the calls of the stand-in.
    private func run(_ folder: URL, _ text: String? = nil, shell: String = "/bin/sh") throws -> (output: String, calls: [String]) {
        let output = try printed(text ?? HubPorts.program(in: folder.path), shell: shell)
        let calls = ((try? String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
        return (output, calls)
    }

    /// What `sudo -i` gives root's login shell (sudo's manual, `-i`), as in the TCP step's tests.
    private func sudoLogin(_ arguments: [String]) -> String {
        arguments.map { argument in
            argument.map { character in
                character.isASCII && (character.isLetter || character.isNumber) || "_-$".contains(character)
                    ? String(character) : "\\" + String(character)
            }.joined()
        }.joined(separator: " ")
    }

    private func scratch() -> UserDefaults {
        TestDefaults("founderizer-test")
    }

    // MARK: the run

    /// The run starts as the TCP step does, from root's own clone at its one fixed place, with no "$" and no new line
    /// in it (sudo -i would give both to root's login shell), and with no word that comes from the hub or a page.
    @Test func theRunIsTheKeepStepFromRootsOwnCloneAfterKitClone() {
        let step = "python3 -u /usr/local/lib/founderizer-kit/hubsetup.py"
        #expect(HubPorts.program() == CentralVaultRemote.bridge() + "; \(step) kit-clone || exit 1; "
                + "\(step) ports --help 2>/dev/null | grep -q -e --keep || "
                + "{ \(step) --help >/dev/null 2>&1 || { echo \(HubPorts.noHelp); exit 1; }; "
                + "echo founderizer-hub-ports-no-step; exit 0; }; \(step) ports --keep")
        let text = HubPorts.program()
        let dollar = text.contains("$"), newLine = text.contains(where: \.isNewline), ascii = text.allSatisfy(\.isASCII)
        #expect(!dollar && !newLine && ascii)
        #expect(!HubTCP.program().contains("ports --keep"))
    }

    /// A hub with no rule (a hub from before ports.py) gets it from the run, and that release of the hub is then done:
    /// no second run at that release, one more at the hub's next release, which reads the rule and installs nothing.
    @Test func aHubWithoutTheRuleGetsItOnceForEachRelease() throws {
        let folder = try clone()
        defer { try? FileManager.default.removeItem(at: folder) }
        let defaults = scratch()
        #expect(HubPorts.isDue(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.900", tries: nil,
                               now: Self.now, in: defaults))

        let first = try run(folder)
        #expect(first.calls == ["kit-clone", "ports --help", "ports --keep"], "sh said: \(first.output)")
        #expect(HubPorts.outcome(first.output) == .done)
        #expect(first.output.contains("made now"))
        let tries = HubPorts.keep(HubPorts.outcome(first.output), hub: Self.hub, fleet: Self.fleet, db: Self.db,
                                  release: "2026.11.900", after: nil, at: Self.now, in: defaults)
        #expect(tries == nil)
        #expect(!HubPorts.isDue(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.900", tries: nil,
                                now: Self.now + 86_400, in: defaults))
        #expect(HubPorts.isDue(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.901", tries: nil,
                               now: Self.now + 86_400, in: defaults))
        let second = try run(folder)
        #expect(second.output.contains("; already)"), "sh said: \(second.output)")
        #expect(HubPorts.outcome(second.output) == .done)
    }

    /// A release whose `ports` has no `--keep`, or that has no `ports` at all (from before 23 November 2026), gets no
    /// step: only kit-clone and the helps run. That release is then kept as done, so it costs one root run and not six;
    /// the hub's next release gets its own run.
    @Test func aReleaseWithoutTheStepRunsNothingAndOnlyOnce() throws {
        for flags in [["old"], ["no-ports"]] {
            let folder = try clone(flags)
            defer { try? FileManager.default.removeItem(at: folder) }
            let ran = try run(folder)
            #expect(ran.calls == ["kit-clone", "ports --help", "--help"], "\(flags): \(ran.output)")
            #expect(HubPorts.outcome(ran.output) == .noStep, "\(flags): \(ran.output)")
        }
        let defaults = scratch()
        let tries = HubPorts.keep(.noStep, hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.800",
                                  after: nil, at: Self.now, in: defaults)
        #expect(tries == nil)
        #expect(!HubPorts.isDue(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.800", tries: nil,
                                now: Self.now + 86_400, in: defaults))
        #expect(HubPorts.isDue(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.801", tries: nil,
                               now: Self.now + 86_400, in: defaults))
    }

    /// A part of the run that fails stops it, and the hub is not done at that release: a clone that cannot be made
    /// runs no step at all, a help that fails itself is no release without the step (it would be kept as done), and an
    /// install that does not take ends with the step's own stop as the reason.
    @Test func aPartThatFailsIsNoDoneStep() throws {
        let cases: [(flags: [String], calls: [String], said: String)] = [
            (["clone-fails"], ["kit-clone"], "Founderizer install stopped: root's own clone could not fetch the published repository"),
            (["help-fails"], ["kit-clone", "ports --help", "--help"], HubPorts.noHelp),
            (["install-fails"], ["kit-clone", "ports --help", "ports --keep"], Self.stopped),
        ]
        for (flags, calls, said) in cases {
            let folder = try clone(flags)
            defer { try? FileManager.default.removeItem(at: folder) }
            let ran = try run(folder)
            #expect(ran.calls == calls, "\(flags): \(ran.output)")
            #expect(HubPorts.outcome(ran.output) == .failed(said), "\(flags): \(ran.output)")
        }
    }

    /// A user who is not root runs it through `sudo -n -i -- /bin/sh -c '…'`, and the run arrives whole in `/bin/sh`,
    /// the pipe and the braces included.
    @Test func theRunArrivesWholeThroughSudo() throws {
        let folder = try clone()
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = InstallTarget(host: "100.80.1.2", user: "me", becomeRoot: true)
        let remote = try #require(CentralVaultRemote.arguments(target: target, program: HubPorts.program(in: folder.path)).last)
        #expect(remote.hasPrefix("sudo -n -i -- /bin/sh -c '"))
        let words = try printed(#"sudo() { shift 3; printf '%s\0' "$@"; }; "# + remote)
        let arguments = words.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init)
        #expect(arguments == ["/bin/sh", "-c", HubPorts.program(in: folder.path)])
        for login in ["/bin/bash", "/bin/sh"] {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("calls"))
            try? FileManager.default.removeItem(at: folder.appendingPathComponent("holds"))
            let ran = try run(folder, sudoLogin(arguments), shell: login)
            #expect(ran.calls == ["kit-clone", "ports --help", "ports --keep"], "\(login) said: \(ran.output)")
            #expect(HubPorts.outcome(ran.output) == .done, "\(login) said: \(ran.output)")
        }
    }

    // MARK: what the app reads and keeps

    /// Only the step's own last line that says the rule holds is a done step: a reading's line, kit-clone's line, a
    /// held line that another line follows, the step's stop and no line at all are not. A stop is the reason even
    /// when a line of stdout comes after it (the stop is on stderr), and a stop with a held line after it is no done
    /// step.
    @Test func theOutcomeIsTheStepsOwnLastLine() {
        #expect(HubPorts.outcome(Self.cloned + "\n" + Self.stopped + "\n" + Self.reading + "\n") == .failed(Self.stopped))
        #expect(HubPorts.outcome(Self.stopped + "\n" + Self.made + "\n") == .failed(Self.stopped))
        #expect(HubPorts.outcome(Self.cloned + "\n" + Self.reading + "\n" + Self.already + "\n") == .done)
        #expect(HubPorts.outcome(Self.cloned + "\r\n  " + Self.made + "  \r\n") == .done)
        #expect(HubPorts.outcome(Self.cloned + "\n" + HubPorts.noStep + "\n") == .noStep)
        #expect(HubPorts.outcome(HubPorts.noStep + "\n" + Self.cloned + "\n") == .failed(Self.cloned))
        #expect(HubPorts.outcome(Self.cloned + "\n" + Self.reading + "\n") == .failed(Self.reading))
        #expect(HubPorts.outcome(Self.already + "\nTraceback (most recent call last):\n")
                == .failed("Traceback (most recent call last):"))
        #expect(HubPorts.outcome(Self.cloned + "\n" + Self.stopped + "\n") == .failed(Self.stopped))
        #expect(HubPorts.outcome("") == .failed("The run printed no line."))
    }

    /// A round makes the run, with the step's own program, only while it is due: a done run keeps that release, so the
    /// next round makes none; a run that throws is one more try, which waits its time from the run's end.
    @Test func aRoundRunsTheStepOnlyWhileItIsDue() async throws {
        let defaults = scratch()
        let reading = try JSONDecoder().decode(VaultReading.self, from: Data(
            #"{"db": "gen-1", "fleet": "89abcdef01234567", "machines": [], "held": {}}"#.utf8))
        let runs = Box()
        let first = await HubPorts.round(reading, hub: Self.hub, release: "2026.11.900", tries: nil, now: { Self.now },
                                         in: defaults) { program in
            runs.add(program)
            return Self.cloned + "\n" + Self.made + "\n"
        }
        #expect(first == nil)
        #expect(runs.all == [HubPorts.program()])
        let second = await HubPorts.round(reading, hub: Self.hub, release: "2026.11.900", tries: nil,
                                          now: { Self.now + 60 }, in: defaults) { program in
            runs.add(program)
            return ""
        }
        #expect(second == nil)
        #expect(runs.all.count == 1)

        struct Down: Error {}
        let failed = await HubPorts.round(reading, hub: Self.hub, release: "2026.11.901", tries: nil,
                                          now: { Self.now + 120 }, in: defaults) { _ in throw Down() }
        #expect(failed?.failures == 1)
        let early = await HubPorts.round(reading, hub: Self.hub, release: "2026.11.901", tries: failed,
                                         now: { Self.now + 180 }, in: defaults) { program in
            runs.add(program)
            return ""
        }
        #expect(early == failed)
        #expect(runs.all.count == 1)
        #expect(!HubPorts.isDone(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.901", in: defaults))
    }

    /// The programs that a round ran, from its run closure.
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var programs: [String] = []
        func add(_ program: String) { lock.lock(); programs.append(program); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return programs }
    }

    /// The words that this app reads as the step's end are the step's own (fleet-pilot `hubsetup.py`, `PORTS_KEPT`,
    /// which `say` prints after "Founderizer: "), where this repository has that file: the public copy of the apps does
    /// not. Words that differ would leave every hub with a failed try at each release.
    static let hubsetup = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("hubsetup.py")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: HubPortsTests.hubsetup.path)))
    func theDoneWordsAreTheStepsOwn() throws {
        let source = try String(contentsOf: Self.hubsetup, encoding: .utf8)
        let words = String(HubPorts.held.dropFirst("Founderizer: ".count))
        #expect(HubPorts.held.hasPrefix("Founderizer: "))
        #expect(source.contains("\nPORTS_KEPT = \"\(words)\"\n"))
        #expect(source.contains(#"say(f"{PORTS_KEPT} (port {port}"#))
    }

    /// A reading with no release, or no fleet, makes no run, and the record of done releases keeps the newest only.
    @Test func aRunNeedsAReleaseAndTheRecordStaysSmall() async throws {
        let defaults = scratch()
        let reading = try JSONDecoder().decode(VaultReading.self, from: Data(
            #"{"db": "gen-1", "fleet": "89abcdef01234567", "machines": [], "held": {}}"#.utf8))
        let none = await HubPorts.round(reading, hub: Self.hub, release: nil, tries: nil, now: { Self.now },
                                        in: defaults) { _ in Issue.record("a run with no release"); return "" }
        #expect(none == nil)
        #expect(!HubPorts.isDue(hub: Self.hub, fleet: nil, db: Self.db, release: "2026.11.900", tries: nil,
                                now: Self.now, in: defaults))
        for number in 0..<(HubPorts.keptMost + 10) {
            _ = HubPorts.keep(.done, hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.\(number)",
                              after: nil, at: Self.now + Double(number), in: defaults)
        }
        let all = defaults.dictionary(forKey: HubPorts.doneKey) as? [String: Double] ?? [:]
        #expect(all.count == HubPorts.keptMost)
        #expect(HubPorts.isDone(hub: Self.hub, fleet: Self.fleet, db: Self.db,
                                release: "2026.11.\(HubPorts.keptMost + 9)", in: defaults))
        #expect(!HubPorts.isDone(hub: Self.hub, fleet: Self.fleet, db: Self.db, release: "2026.11.0", in: defaults))
    }
}
