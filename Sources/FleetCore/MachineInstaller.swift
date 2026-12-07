#if os(macOS)
import Foundation

/// Where one step of an install stands, as the owner watches it.
public struct InstallProgress: Equatable, Sendable, Identifiable {
    public enum State: String, Equatable, Sendable { case waiting, running, done, failed }
    public let step: String
    public let title: String
    public let says: String
    public let state: State
    /// The last lines the machine itself printed, with the owner's own secrets taken out.
    public let lines: [String]
    /// What went wrong, in one line, when this step failed.
    public let detail: String?
    /// **This Mac's last reads reached nothing** (F4 of 22 November 2026, piece 5: the owner's "Yes, as drawn" to the
    /// picture P4): the step goes on, and its page says that this Mac cannot reach the server now and tries again, with
    /// no minutes. The next read that reaches the machine reports the step again without it.
    public let unreachable: Bool
    public var id: String { step }

    public init(step: String, title: String, says: String, state: State, lines: [String] = [], detail: String? = nil,
                unreachable: Bool = false) {
        self.step = step; self.title = title; self.says = says; self.state = state
        self.lines = lines; self.detail = detail; self.unreachable = unreachable
    }
}

public enum InstallError: LocalizedError, Equatable, Sendable {
    case cannotStart(String)
    case step(String, String)
    case notRoot(String)
    case timedOut(String)
    case noClaimCode
    case noChecklist
    /// The check of the server stopped the install before anything changed on it, with its one line of cause and fix
    /// (`ServerCheck.Verdict.stop`).
    case checkStopped(String)
    /// The server asks for a password this install does not hold (`PasswordOnce`).
    case needsPassword(ServerCheck.PasswordNeed)

    public var errorDescription: String? {
        switch self {
        case .cannotStart(let says): return says
        case .step(let title, let says): return "\(title): \(says)"
        case .notRoot(let user): return ServerCheck.notRoot(user)
        case .timedOut(let title): return String(l10n: "\(title) took too long. The server is still working, or it cannot be reached.")
        case .noClaimCode: return String(l10n: "The installer did not print a link code for this Mac. Read its log on the server.")
        case .noChecklist: return String(l10n: "The server did not answer its checks. Nothing was installed twice.")
        case .checkStopped(let says): return says
        case .needsPassword(.sudo): return String(l10n: "sudo on that server asks for a password.")
        case .needsPassword(.ssh): return String(l10n: "That server takes none of this Mac's SSH keys, and asks for a password.")
        }
    }

    /// **What stopped the install, in a few plain words** (fix round 3, item 51): a step that failed carried the last
    /// line `ssh` or the machine printed ("ssh: connect to host 203.0.113.9 port 22: Connection refused"), which is not
    /// his. So it says why when this Mac can tell — the server could not be reached, or it did not take his key — or
    /// the installer's own reason, and else where it stopped. The line keeps the machine's words on its hover. Every
    /// other stop is in this app's own words already. `host` is the server's address as he typed it, or its address on
    /// the private network once the install reached it there. **A connection to that address on the private network
    /// that nothing answered** is what a policy does that does not let this Mac in, so the line names that connection
    /// and the policy (`FleetReach.dropped`; `place`: where his policy file is kept, as the key's step read it).
    public func plain(host: String, place: PolicyPlace? = PolicyPlace.kept()) -> String {
        guard case .step(let title, let says) = self else { return errorDescription ?? String(l10n: "The install stopped.") }
        let said = says.lowercased(), server = host.isEmpty ? String(l10n: "the server") : host
        if let mark = InstallPlan.stopMarks.first(where: says.contains),
           let reason = says.components(separatedBy: mark).last?.trimmingCharacters(in: .whitespaces), !reason.isEmpty {
            return reason.prefix(1).uppercased() + reason.dropFirst()
        }
        if InstallError.unreached(said) {
            return FleetReach.dropped(said, host: host, place: place) ?? ServerCheck.unreached(server, said: said)
        }
        if InstallError.keyRefused(said) { return ServerCheck.keyRefused(server) }
        if InstallError.ownWords.contains(says) { return says }
        return String(l10n: "It stopped at “\(title)”.")
    }

    /// `ssh`'s own words when it did not reach the server at all, or its status for that (255) with nothing printed.
    /// Only `ssh`'s: a package mirror that timed out on the server is not this Mac failing to reach it.
    static func unreached(_ said: String) -> Bool {
        said.hasPrefix("ssh: ") && ["connection refused", "timed out", "no route to host", "could not resolve hostname",
                                    "network is unreachable"].contains(where: said.contains)
            || ["kex_exchange_identification", "during banner exchange", "answered 255."].contains(where: said.contains)
            || said.hasPrefix("connection closed by ") && said.contains(" port ")
    }
    /// `ssh` or the server turning his key down. A Mac whose agent holds many keys offers them all, and the server then
    /// ends with too many failures and not with "Permission denied".
    static func keyRefused(_ line: String) -> Bool {
        let said = line.lowercased()
        return said.contains("permission denied (publickey") || said.contains("too many authentication failures")
    }
    /// The lines this app gives a step that failed: already his words.
    static let ownWords = [InstallPlan.hubSystems, InstallPlan.joinSystems,
                           String(l10n: "It did not answer which user this is."), MachineInstaller.notOnYourNetwork,
                           NetworkSignIn.notApproved, NetworkSignIn.notStarted, MachineInstaller.notThisMacs,
                           String(l10n: "The hub refused the link code."), String(l10n: "The join did not reach the checks of this server.")]
}

/// Installs one Linux machine of a fleet from this Mac, over the owner's own SSH connection (PRODUCT.md P3).
///
/// It runs the plan's steps in order and reports each one. Three things it never does: read the owner's SSH key
/// (`ssh` reads it), put the Tailscale auth key in an argument (it goes on standard input), or keep a line that
/// holds the key or the one-time join code (every line goes through `plan.redact`).
///
/// **A sudo password, where the server's `sudo` asks for one** (`PasswordOnce`): the install holds it in memory for
/// its own length and no longer. Each root step gets it on the first line of its standard input, for `sudo -S`, and
/// only once the check read a `sudo` that asks for it, so a `sudo` that asks nothing is never handed it to pass on to
/// the program. It is in no argument and no kept line, and it is cleared when the install ends, however it ends.
///
/// A step that fails stops the install. Nothing here is undone: each installer step checks first, so the owner
/// fixes what the line says and starts the same install again.
public actor MachineInstaller {
    private let plan: InstallPlan
    private let authKey: String
    private let ssh: String
    private let sudoPassword: PasswordOnce.Password?
    /// **Where the one run of this installer stands** (`Phase`): an installer runs one time. A second `run` would go
    /// on with a password that the first one let go of, and with the first run's address and hand-overs.
    private var phase: Phase = .ready
    private let claim: @Sendable (String, URL) async throws -> Void
    private let readHub: @Sendable (URL) async -> HubRead
    /// How many times an install asks for the server's checks while `ssh` does not reach the server at all, and the
    /// seconds between two.
    static let verifyTries = 3
    private let verifyPause: Double
    /// The words of the hub installer's own line for a hub that has its owner and gets no new code (`hubsetup.py`
    /// `cmd_claim`). Only a second sign beside the hub's own refusal: alone it decides nothing, and an installer that
    /// says it in other words leaves the wait as it was.
    static let noCodeMade = "no code was made"
    /// **The machine's last answer** (its redacted text), only for the lines of a step that fails and for `ssh`'s
    /// refusal of a host key: no step reads another step's output from here. The claim reads what the wait for its
    /// code handed over (`ClaimHandOver`), and a wait reads the status of its own read.
    private var lastOutput = ""
    /// Where the install reaches the machine: the address the owner gave, until the network step puts the machine on
    /// the private network, and from then on its address there. Both installers let SSH in over that network only
    /// (`hubsetup.py firewall`), so a step after them that went to a public address would not arrive, and this is the
    /// connection that is kept for the machine.
    public private(set) var reached: InstallTarget

    /// The one run's phases. `feedsSudo`: whether the root steps feed `sudo -S` the password, which only the check
    /// decides, once it read a `sudo` that asks for one. `claim`: what the wait for the link code handed to the claim.
    private enum Phase {
        case ready
        case running(feedsSudo: Bool, claim: ClaimHandOver)
        case finished
    }

    /// **What the wait for the link code hands to the claim step**, and nothing else does: the code in the log that it
    /// read last, or the hub that already serves this Mac (from an earlier run of this install), which has no code.
    enum ClaimHandOver: Equatable {
        case none
        case log(String)
        case owned(URL)
    }

    /// The two signs of a hub that refuses this Mac, of one wait for the link code alone.
    struct ClaimWait {
        /// The reads of the hub in a row that it refused.
        var refusals = 0
        /// The installer's log said that it made no link code, at a read of this wait: the hub has its owner.
        var noCodeMade = false
    }

    /// One answer of the machine: its text with the owner's secrets out, the status of the program, and whether this
    /// Mac cut its output (`LocalShell.Answer.cut`: past the limit, or a read that did not reach the end).
    struct Answer {
        let text: String
        let status: Int32
        let cut: Bool
    }

    private var feedsSudo: Bool {
        if case .running(let feeds, _) = phase { return feeds }
        return false
    }

    private func set(feedsSudo feeds: Bool) {
        if case .running(_, let claim) = phase { phase = .running(feedsSudo: feeds, claim: claim) }
    }

    private func handOver(_ claim: ClaimHandOver) {
        if case .running(let feeds, _) = phase { phase = .running(feedsSudo: feeds, claim: claim) }
    }

    private var handedOver: ClaimHandOver {
        if case .running(_, let claim) = phase { return claim }
        return .none
    }

    /// What a read of the hub from this Mac said, while the install waits for the hub installer's link code.
    public enum HubRead: Equatable, Sendable {
        /// The hub served this Mac its state: this Mac is its owner.
        case serves
        /// Something answered this read with 403. A hub says so to a computer that is not its owner's, and also to
        /// its owner's Mac while that Mac's read carries a key that the hub does not take (a key from before, for
        /// one read: the next read carries the key that waits). So one refusal alone decides nothing.
        case refuses
        /// Nothing that says either: no answer, the claim's own listener (404, or 503 while a hub is away for a
        /// claim), a hub that starts.
        case silent
    }

    /// `ssh`, `claim` and `readHub` are given in the tests, so the whole path is proved without a machine.
    /// `sudoPassword` is the password `PasswordOnce` kept for a `sudo` that asks for one. `claim` stays the first of
    /// the two closures: a closure after the call's bracket is the claim, as before `readHub`.
    public init(plan: InstallPlan, authKey: String, ssh: String = "/usr/bin/ssh", sudoPassword: PasswordOnce.Password? = nil,
                claim: (@Sendable (String, URL) async throws -> Void)? = nil,
                readHub: (@Sendable (URL) async -> HubRead)? = nil, verifyPause: Double = 10) {
        self.verifyPause = verifyPause
        self.plan = plan
        self.authKey = authKey
        self.ssh = ssh
        self.sudoPassword = sudoPassword
        self.reached = plan.target
        self.readHub = readHub ?? { hub in await MachineInstaller.readHub(at: hub) }
        self.claim = claim ?? { code, url in try await MachineInstaller.sendClaim(code: code, to: url) }
    }

    /// **One read of the hub's state from this Mac**, as the app reads its fleet (with this Mac's key for that hub,
    /// `OwnerMacKey`). The claim's listener serves only the claim and counts no try for another path, so this read
    /// harms no claim that waits.
    public static func readHub(at hub: URL) async -> HubRead {
        do {
            _ = try await HubClient().stateReading(at: hub)
            return .serves
        } catch let HubError.refusal(refused) where refused.status == 403 {
            return .refuses
        } catch {
            return .silent
        }
    }

    /// **The connection of an install at the machine's own private address**, which the machine printed in the
    /// network step over this very connection (`InstallPlan.privateAddress`), not the hub. A port that the owner gave
    /// for the address that he typed is his for that machine's private address too, so it goes with it
    /// (`InstallTarget.portGivenFor`); a port that he did not give stays one that he did not give.
    static func moved(_ target: InstallTarget, to address: String) -> InstallTarget {
        target.moved(to: address, keepingOwnersPort: true)
    }

    /// The stop of an install whose hub has its owner and does not serve this Mac: the app's own sentence for a hub
    /// that refuses this Mac's read.
    static let notThisMacs = String(l10n: "Your hub answered, and it does not serve its pages to this Mac.")

    /// Runs the whole install and answers with the machine's own checklist. `report` is called for each step as it
    /// starts and as it ends, so the screen follows the install without asking.
    ///
    /// **An installer runs one time**: a second call stops at once and runs nothing.
    public func run(report: @Sendable @escaping (InstallProgress) -> Void) async throws -> VerifyChecklist {
        guard case .ready = phase else { throw InstallError.cannotStart(String(l10n: "The install stopped.")) }
        phase = .running(feedsSudo: false, claim: .none)
        defer { phase = .finished; sudoPassword?.clear() }
        for step in plan.steps {
            // A cancel of the run's task starts no further step (no page cancels a running install today: a guard).
            // The step that runs ends as it would, and the run throws `CancellationError`, which the page takes as no
            // stop (`tries`).
            try Task.checkCancellation()
            report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .running))
            do {
                let lines = try await perform(step, report: report)
                if InstallRecord.StepID(named: step.id) == .network, let address = InstallPlan.privateAddress(in: lines) {
                    reached = Self.moved(reached, to: address)
                }
                if case .verify = step.action {
                    let output = lines.joined(separator: "\n")
                    guard let checklist = VerifyChecklist.read(output: output, readAt: Date().timeIntervalSince1970) else {
                        // In an install, text that holds no list of checks is the server's own error (a program that
                        // stopped with its words, a shell that found no folder): the stop names this step and keeps
                        // that line behind it, as each other step does, so that the cause can be read. No output, and
                        // a list that this app cannot read, are `noChecklist`. A machine's own check says what it said.
                        if plan.installs, let last = lines.last, !VerifyChecklist.holdsList(output) {
                            throw InstallError.step(step.title, last)
                        }
                        throw InstallError.noChecklist
                    }
                    report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .done,
                                           lines: [checklist.line]))
                    return checklist
                }
                report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .done,
                                       lines: lines.suffix(12)))
            } catch {
                let error = refused(error)
                let says = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .failed,
                                       lines: lastLines(), detail: says))
                throw error
            }
        }
        throw InstallError.noChecklist
    }

    private func lastLines() -> [String] { Array(lines(of: lastOutput).suffix(12)) }

    /// **A step of a server page's plan (a check, a restart, an update) whose `ssh` refused the host key** stops with
    /// the owner's step (`InstallTarget.refusedHostKey`, from `ssh`'s own last lines), and not with "the server did not
    /// answer its checks" or a step's title before ssh's line: since 22 November 2026 such a plan keeps no new key of a
    /// Mac, nor of a port that he did not give, so that step is his. An install keeps its own words.
    private func refused(_ error: Error) -> Error {
        guard !plan.installs, let step = reached.refusedHostKey(in: lines(of: lastOutput), server: reached.host) else {
            return error
        }
        return InstallError.checkStopped(step)
    }

    /// **Whether this Mac owns the hub already**, read from the hub itself at the address that the network step gave
    /// it on the private network, at the hub's own port. True: the claim step sends nothing. Before the network step
    /// gave an address there, nothing is asked.
    ///
    /// **A refusal stops the install only with two signs together**: the installer's own line that it made no code
    /// (`log`, the lines of this read of its log; the sign stays once it was read), and the hub's refusal at two
    /// reads in a row. One refusal can be this Mac's own hub (`HubRead.refuses`), and a 403 with no word of the
    /// installer can be another program on that port of a new server: both leave the wait as it was before.
    /// nil: no hub serves this Mac yet. The hub's address: it serves this Mac, which owns it already.
    private func ownsTheHub(_ step: InstallStep, log: [String], wait: inout ClaimWait) async throws -> URL? {
        if log.contains(where: { $0.contains(Self.noCodeMade) }) { wait.noCodeMade = true }
        guard ClaimCode.isPrivateAddress(reached.host),
              let hub = URL(string: "http://\(reached.host):\(FleetOnTailscale.hubPort)") else { return nil }
        switch await readHub(hub) {
        case .serves:
            return hub
        case .refuses:
            wait.refusals += 1
            if wait.noCodeMade, wait.refusals >= 2 { throw InstallError.step(step.title, MachineInstaller.notThisMacs) }
            return nil
        case .silent:
            wait.refusals = 0
            return nil
        }
    }

    private func perform(_ step: InstallStep, report: @Sendable (InstallProgress) -> Void) async throws -> [String] {
        switch step.action {
        case .check(let every, let within):
            return try await check(step, every: every, within: within, report: report)
        case .run(let program):
            return try await ssh(program, title: step.title, timeout: 1800)
        case .join(let line):
            // The line leaves its own checks to the plan's next step (`InstallPlan.verifyLater`). A join.sh from before
            // that runs them, and its non-zero status is then the line's own answer about `verify`, not about the join:
            // it is tolerated only when the machine printed `verify`'s last word, and the checks that follow say what is
            // true.
            let answer = try await remote(InstallPlan.verifyLater + line, stdin: nil, timeout: 3600, runs: .root)
            let lines = self.lines(of: redact(answer.output))
            lastOutput = redact(answer.output)
            // A line that this Mac ended at the step's limit took too long, whatever its status (as `read`).
            let ready = lines.contains(where: { $0.contains(VerifyChecklist.readyLine) })
            if answer.killed, !ready { throw InstallError.timedOut(step.title) }
            guard answer.status == 0 || ready else {
                throw InstallError.step(step.title, lines.last ?? String(l10n: "The join did not reach the checks of this server."))
            }
            return lines
        case .sendAuthKey(let program):
            // Tailscale's install may wait for apt's lock while a new server runs its first updates.
            return try await ssh(program, title: step.title, stdin: Data(authKey.utf8),
                                 timeout: Double(2 * InstallPlan.aptLockWait + 600))
        case .detach(let program):
            return try await ssh(program, title: step.title, timeout: 120)
        case .waitFor(let program, let mark, let every, let within):
            return try await wait(program, mark: mark, every: every, within: within, step: step, report: report)
        case .waitForClaim(let program, let every, let within):
            return try await wait(program, mark: ClaimCode.logMark, every: every, within: within, step: step,
                                  forClaim: true, report: report)
        case .signIn(let start, let check, let every, let within):
            return try await signIn(start, check: check, every: every, within: within, step: step, report: report)
        case .claim:
            // This Mac owns the hub already (the wait for its code read it so): no code was made, and none is sent
            // in this run. The line names the hub's address as the line of a claim does, because the app reads the
            // address there for its connection; no page shows it.
            let log: String
            switch handedOver {
            case .owned(let ownedHub): return [String(l10n: "This Mac claimed the hub at \(ownedHub.host ?? "").")]
            case .log(let text): log = text
            case .none: log = ""
            }
            guard let found = ClaimCode.found(in: log) else { throw InstallError.noClaimCode }
            try await claim(found.code, found.claim)
            return [String(l10n: "This Mac claimed the hub at \(found.claim.host ?? "").")]
        case .verify(let program):
            return try await verify(program, step: step)
        }
    }

    /// **The server's checks, the last step.** `fleet.py verify` ends with 1 when a check failed, which is an answer:
    /// its status is not read (`run` reads the checks out of what it printed). **`ssh`'s own end (255) with no checks
    /// is no answer of the server.** It was read as "the server did not answer its checks", with `ssh`'s own words
    /// lost (a user's report of 15 November 2026: an install that stopped at this step with no cause to read). So in
    /// an install (`InstallPlan.installs`) such an end stops the step with `ssh`'s own line, as each other step does.
    ///
    /// **Only a connection that never began is tried again** (`InstallError.unreached`: `ssh` did not reach the
    /// server, so the checks did not start): `verifyTries` times in all. A connection that broke after it began, a
    /// key that the server did not take, and a step that this Mac ended after its whole time are not: the checks may
    /// still run on the server, and a second run beside them proves nothing. `ssh` that ended with no line at all is
    /// no checks, as before. The check of a machine's own page asks one time and says what it said before.
    private func verify(_ program: String, step: InstallStep) async throws -> [String] {
        var left = Self.verifyTries
        while true {
            let answer = try await remote(program, stdin: nil, timeout: 1800, runs: .root)
            let text = redact(answer.output)
            lastOutput = text
            let said = lines(of: text)
            // `ssh` that ended with no line says nothing of a connection (a connection that fails prints why): that
            // is no checks, as before.
            guard plan.installs, answer.status == 255, let last = said.last,
                  VerifyChecklist.read(output: said.joined(separator: "\n")) == nil else { return said }
            let line = said.last(where: InstallError.keyRefused) ?? last
            left -= 1
            guard left > 0, !InstallError.keyRefused(line), InstallError.unreached(line.lowercased()) else {
                throw InstallError.step(step.title, line)
            }
            try await Task.sleep(nanoseconds: UInt64(verifyPause * 1_000_000_000))
        }
    }

    /// **The check of the server, as the install's first step** (`ServerCheck`): the user, whether it is root, the
    /// system, and the rest of what the screen checked before the owner pressed Install. A machine that cannot take
    /// the install is said so here, before anything on it changes, and not after ten minutes. A machine that is
    /// still busy with its first start is read again until it is not, and its reason is the step's line meanwhile.
    private func check(_ step: InstallStep, every: Double, within: Double,
                       report: @Sendable (InstallProgress) -> Void) async throws -> [String] {
        let deadline = ContinuousClock.now + .seconds(within)
        while true {
            let answer = try await read("/bin/sh -s", title: step.title, stdin: Data(ServerCheck.script.utf8),
                                        timeout: 120, runs: .login)
            // A cut answer has `user=` and `end=yes`, but a part of the `listen=` lines: the step's line would name
            // fewer of the ports that stay open than the server has (as `ServerCheck.run`, which shows no verdict).
            guard !answer.cut, let reading = ServerCheck.read(lines(of: answer.text).joined(separator: "\n")) else {
                throw InstallError.step(step.title, String(l10n: "It did not answer which user this is."))
            }
            if reading.uid != 0 && !plan.target.becomeRoot { throw InstallError.notRoot(plan.target.user) }
            let holds = sudoPassword.map { !$0.isEmpty } ?? false
            switch ServerCheck.verdict(reading, job: plan.job, sshPort: reached.port, holdsSudoPassword: holds) {
            case .ready(let summary, let changes):
                // A password is fed only to a `sudo` that asks for one; one that asks nothing never sees it.
                let feeds = holds && reading.sudo == .password && plan.target.becomeRoot
                set(feedsSudo: feeds)
                if !feeds { sudoPassword?.clear() }
                return [summary, changes]
            case .stop(let says): throw InstallError.checkStopped(says)
            case .needsPassword(let need): throw InstallError.needsPassword(need)
            case .wait(let reason):
                guard ContinuousClock.now < deadline else { throw InstallError.timedOut(step.title) }
                report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .running, lines: [reason]))
                try await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
            }
        }
    }

    /// Reads the installer's log until it prints `mark`. Each read that finds the installer at a new step of its own
    /// ("Founderizer step 14: security updates") says so as this step's line, which the first run's status line reads
    /// (`InstallPhases.status`).
    ///
    /// `forClaim`: the wait for the link code (`InstallStep.Action.waitForClaim`). A read with no code asks the hub
    /// itself whether this Mac owns it already, and the wait then ends with no code.
    ///
    /// **Reads that reach nothing are counted** (F4 piece 5, the picture P4): at the third in a row the step is reported
    /// again as `unreachable`, with the installer's step that it said last, and the next read that reaches the machine
    /// reports it without. A count of reads and not a time decides, and it ends nothing: the wait ends as before.
    private func wait(_ program: String, mark: String, every: Double, within: Double, step: InstallStep,
                      forClaim: Bool = false, report: @Sendable (InstallProgress) -> Void) async throws -> [String] {
        let deadline = ContinuousClock.now + .seconds(within)
        var said: String?
        var failed = 0, saidUnreachable = false
        // The two signs of a hub that refuses this Mac are of this wait alone.
        var claimWait = ClaimWait()
        while ContinuousClock.now < deadline {
            let answer = try await read(program, title: step.title, timeout: 120, allowFailure: true)
            let lines = self.lines(of: answer.text)
            let reached = !Self.unreached(answer.status)
            failed = reached ? 0 : failed + 1
            if failed == Self.unreachedReads {
                saidUnreachable = true
                report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .running,
                                       lines: said.map { [$0] } ?? [], unreachable: true))
            }
            let text = lines.joined(separator: "\n")
            if let stop = InstallPlan.stopLine(in: lines) {
                throw InstallError.step(step.title, stop)
            }
            if text.contains(mark) {
                if forClaim { handOver(.log(answer.text)) }
                return lines
            }
            if forClaim, let owned = try await ownsTheHub(step, log: lines, wait: &claimWait) {
                handOver(.owned(owned))
                return lines
            }
            if let now = lines.last(where: { InstallPhases.installerStep($0) != nil }), now != said || (reached && saidUnreachable) {
                said = now; saidUnreachable = false
                report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .running, lines: [now]))
            } else if reached, saidUnreachable {
                saidUnreachable = false
                report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .running,
                                       lines: said.map { [$0] } ?? []))
            }
            try await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
        }
        throw InstallError.timedOut(step.title)
    }

    /// The reads in a row that reach nothing before the page says so.
    static let unreachedReads = 3

    /// **A read that did not reach the machine**: `ssh` itself ended it (255: no connection, a refusal, its own limit of
    /// 20 seconds to connect), or this Mac's limit for the read ended it with a signal.
    static func unreached(_ status: Int32) -> Bool { status == 255 || status == SIGTERM || status == SIGKILL }

    /// Tailscale's sign-in: started on the machine, then read until the machine is on the network. The link goes to the
    /// screen as this step's lines, and the owner's approval ends the wait (`NetworkSignIn`).
    private func signIn(_ start: String, check: String, every: Double, within: Double, step: InstallStep,
                        report: @Sendable (InstallProgress) -> Void) async throws -> [String] {
        _ = try await ssh(start, title: step.title, timeout: 900)
        let deadline = ContinuousClock.now + .seconds(within)
        var shown = false               // a link he never saw was not his to approve
        var answered = false            // the last read reached the machine: one that fails is not the end of the wait
        while ContinuousClock.now < deadline {
            let lines = try await ssh(check, title: step.title, timeout: 60, allowFailure: true)
            let reading = NetworkSignIn.read(lines)
            answered = lines.contains { $0.hasPrefix(NetworkSignIn.nameMark) }
            switch reading {
            case .on: return lines
            case .ended(let says):
                throw InstallError.step(step.title, says == NetworkSignIn.notApproved && !shown
                                        ? NetworkSignIn.notStarted : says)
            case .waiting(let link):
                if link != nil {
                    shown = true
                    report(InstallProgress(step: step.id, title: step.title, says: step.says, state: .running, lines: lines))
                }
            }
            try await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
        }
        guard answered else { throw InstallError.timedOut(step.title) }
        throw InstallError.step(step.title, shown ? NetworkSignIn.notApproved : NetworkSignIn.notStarted)
    }

    private func ssh(_ program: String, title: String, stdin: Data? = nil, timeout: Double,
                     allowFailure: Bool = false, runs: InstallPlan.Runs = .root) async throws -> [String] {
        lines(of: try await read(program, title: title, stdin: stdin, timeout: timeout, allowFailure: allowFailure,
                                 runs: runs).text)
    }

    /// One step's program and its answer (internal for its test). A program that this Mac ended at the step's limit
    /// (`killed`) took too long, whatever its status: `ssh` then ends with 255 or by the signal, or 0 where the program
    /// answers SIGTERM so. Read by its status, a killed step that printed nothing said "The server answered 255.",
    /// which reads as a server out of reach, and InstallRetry ran a hub's `code` or `plan` again.
    func read(_ program: String, title: String, stdin: Data? = nil, timeout: Double,
              allowFailure: Bool = false, runs: InstallPlan.Runs = .root) async throws -> Answer {
        let answer = try await remote(program, stdin: stdin, timeout: timeout, runs: runs)
        let text = redact(answer.output)
        lastOutput = text
        if answer.killed, !allowFailure { throw InstallError.timedOut(title) }
        guard answer.status == 0 || allowFailure else {
            // 255 is `ssh` itself, which can end with "Disconnected from …" after the line that says why. Any other
            // status is the program's: a `git` on the server that was refused its own key is not his SSH key.
            let said = lines(of: text)
            throw InstallError.step(title, (answer.status == 255 ? said.last(where: InstallError.keyRefused) : nil)
                                    ?? said.last ?? "The server answered \(answer.status).")
        }
        return Answer(text: text, status: answer.status, cut: answer.cut)
    }

    /// One program on the machine. A root step of an install that feeds `sudo -S` carries the password on the first
    /// line of its standard input, and the step's own input after it; the copy made for that is cleared after the run.
    private func remote(_ program: String, stdin: Data?, timeout: Double,
                        runs: InstallPlan.Runs) async throws -> LocalShell.Answer {
        guard runs == .root, feedsSudo, var line = sudoPassword?.lineIfKept() else {
            return try await LocalShell.run(ssh, plan.arguments(for: program, reaching: reached, runs: runs), stdin: stdin,
                                            timeout: timeout)
        }
        var input = Data(capacity: line.count + (stdin?.count ?? 0))
        input.append(contentsOf: line)
        if let stdin { input.append(stdin) }
        defer { PasswordOnce.wipe(&line); PasswordOnce.wipe(&input) }
        return try await LocalShell.run(ssh, plan.arguments(for: program, reaching: reached, runs: .rootWithPassword),
                                        stdin: input, timeout: timeout)
    }

    /// A line with the owner's secrets taken out of it: the plan's, and the sudo password this install holds.
    private func redact(_ text: String) -> String {
        let line = plan.redact(text)
        return sudoPassword?.redact(line) ?? line
    }

    private func lines(of text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The claim of a new hub, from this Mac and from nowhere else: the code on the request body, to the address the
    /// installer printed. The hub takes the address this call comes from as the owner's own (`hubsetup.py`).
    /// The claim's one refusal of this Mac's own: the address is not on the owner's private network, so nothing is sent.
    public static let notOnYourNetwork = String(l10n: "The installer printed an address that is not on your own network.")

    ///
    /// **The same call carries the SHA-256 of this Mac's key for that hub** (`OwnerMacKey`), in a header beside the
    /// code: the key is made here and never sent. The installer keeps the SHA-256 with the owner's address, so the
    /// hub that starts next asks each call from this Mac's address for the key, and a VM or a container on this Mac is
    /// not the owner.
    ///
    /// The key waits in its own file from before the call (`OwnerMacKey.keepWaiting`), so an answer that is lost
    /// loses no key: the listener can hold its SHA-256 already, and this Mac's next read of the hub carries the key
    /// that waits. A claim that is made again sends the key that waits, and a claim that the listener refused takes
    /// none away. The key becomes this Mac's when the installer says that it kept the SHA-256; an installer from
    /// before the key says nothing, and the key that waited then goes. A Mac that cannot write the file claims with
    /// no key: its hub then knows it by its address until the app registers one. A folder where the keys of before go
    /// stops the claim before anything is sent (`OwnerMacKey.NotKept.folder`). `home`, `session`: for a test.
    public static func sendClaim(code: String, to url: URL, home: URL? = OwnerMacKey.home,
                                 session: URLSession? = nil) async throws {
        guard AppFolders.build.permitsHub(url), url.scheme == "http", let host = url.host, ClaimCode.isPrivateAddress(host),
              url.path == "/claim" else {
            throw InstallError.step(String(l10n: "Claim the hub"), notOnYourNetwork)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(code.utf8)
        // The hub is the claim's address without its path.
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.path = ""
        var key: String?
        // The claim's address is a number of the private network (the check above), so nothing is looked up here.
        if let hub = parts?.url, let made = OwnerMacKey.waiting(hub: hub, home: home) ?? (try? OwnerMacKey.make()) {
            do {
                try OwnerMacKey.keepWaiting(made, hub: hub, home: home)
                key = made
                request.setValue(OwnerMacKey.digest(made), forHTTPHeaderField: OwnerMacKey.claimHeader)
            } catch let refusal as OwnerMacKey.NotKept where refusal.folder {
                // A folder where the keys of before go: the new key could not become this Mac's key, and a claim with
                // no key would make the hub drop the key that it holds. So nothing is sent, as `owner_mcp.py`
                // `claim_hub` refuses it (the Door area's D15-S1 of bind-tools round 15).
                throw InstallError.step(String(l10n: "Claim the hub"), refusal.errorDescription ?? refusal.reason)
            } catch {
                // as before: a key that cannot be written goes with no key, and the hub keeps its address rule
            }
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let transport = session ?? HubSessions.session(configuration: configuration, redirects: .follow)
        defer { if session == nil { transport.finishTasksAndInvalidate() } }
        let (data, answer) = try await transport.data(for: request, delegate: AppFolders.build.isolated ? NoRedirects() : nil)
        let said = String(decoding: data.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let http = answer as? HTTPURLResponse, http.statusCode == 200 else {
            throw InstallError.step(String(l10n: "Claim the hub"), said.isEmpty ? String(l10n: "The hub refused the link code.") : said)
        }
        guard let key, let hub = parts?.url else { return }
        if http.value(forHTTPHeaderField: OwnerMacKey.claimKept)?.trimmingCharacters(in: .whitespaces) == "kept" {
            OwnerMacKey.promote(key, hub: hub, home: home)
        } else {
            OwnerMacKey.forgetWaiting(key, hub: hub, home: home)
        }
    }
}

extension InstallTarget {
    /// **The server an address names, read through this Mac's own `ssh -G`** (`named(_:options:general:...)`): a
    /// `Host` alias of `~/.ssh/config` gives its hostname, user, port and key, and an address that names no alias stays
    /// as it was typed. `ssh -G` reads the configuration only; it connects to nothing.
    ///
    /// **An address that no `Host` block names, typed with no user, takes the alias that gives it as its `HostName`**
    /// (the report of 13 November 2026: a server chosen from the provider's list was checked as root on port 22, while
    /// the person reached that same address as `deploy` through an alias of theirs). Its user, port and key are then
    /// the alias's, as if its name had been typed: an alias with user root first, else the first that the files give.
    /// An alias that goes through another host (`SSHOptions.proxied`) is not one, because the install's `ssh` goes
    /// straight to the address. `home` is the folder whose `.ssh/config` is read.
    public static func named(_ address: String, ssh: String = "/usr/bin/ssh", home: String = NSHomeDirectory(),
                             run: ShellRunner = Shell.local) async -> InstallTarget {
        let typed = address.trimmingCharacters(in: .whitespaces)
        let host = typed.lastIndex(of: "@").map { String(typed[typed.index(after: $0)...]) } ?? typed
        guard let read = await SSHOptions.configured(for: host, aliases: !typed.contains("@"), ssh: ssh, home: home,
                                                     run: run) else {
            return named(typed, options: nil, localUser: NSUserName(), home: home) { _ in false }
        }
        return named(typed, options: read.mine, general: read.general, localUser: NSUserName(), home: home) {
            FileManager.default.fileExists(atPath: $0)
        }
    }
}

extension SSHOptions {
    /// **What this Mac's SSH configuration gives for one host, read through its own `ssh -G`**, which connects to
    /// nothing. It is the one read under `InstallTarget.named(_:ssh:home:run:)` and under the door's round
    /// (`DoorAccess.configured`), so the two have one rule.
    ///
    /// `mine`: the options for the host. With `aliases`, a host that no `Host` block names takes the alias that gives it
    /// as its `HostName`: an alias with user root first, else the first that the files give, and never an alias
    /// through another host (`proxied`). `alias` then says so: `ssh` itself does not use an alias's options for a
    /// connection to the host. `general`: the options for a name that no block names, which are the ones that the
    /// configuration gives every host. nil for a name that `ssh` would read as one of its own options: it never
    /// reaches `ssh`. `home` is the folder whose `.ssh/config` is read.
    public static func configured(for host: String, aliases: Bool, ssh: String = "/usr/bin/ssh",
                                  home: String = NSHomeDirectory(), run: ShellRunner = Shell.local) async
        -> (mine: SSHOptions?, general: SSHOptions?, alias: Bool)? {
        func options(_ name: String) async -> SSHOptions? {
            guard let answer = try? await run(ssh, ["-G", "--", name], nil, 20), answer.ok else { return nil }
            return SSHOptions.read(answer.output)
        }
        // A name `ssh` would read as one of its own options never reaches it.
        guard host.range(of: "^[A-Za-z0-9][A-Za-z0-9._:-]{0,252}$", options: .regularExpression) != nil else { return nil }
        let mine = await options(host)
        let general = await options("founderizer-\(UUID().uuidString.lowercased()).invalid")
        guard aliases, let found = mine, let general, found.hostname.lowercased() == host.lowercased(),
              found.user == general.user, found.port == general.port, found.identityFiles == general.identityFiles,
              !found.proxied else { return (mine, general, false) }
        var given: [SSHOptions] = []
        for name in SSHConfig.aliases(of: host, config: URL(fileURLWithPath: home + "/.ssh/config"), home: home) {
            if let alias = await options(name), alias.hostname.lowercased() == host.lowercased(), !alias.proxied {
                given.append(alias)
            }
        }
        guard let alias = given.first(where: { $0.user == "root" }) ?? given.first else { return (mine, general, false) }
        return (alias, general, true)
    }
}
#endif
