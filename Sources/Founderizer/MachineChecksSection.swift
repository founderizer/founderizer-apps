import AppKit
import FleetCore
import Observation
import os
import SwiftUI

/// The last checklist this Mac read from one machine (PRODUCT.md 4.1), kept so that a machine's page shows its
/// checks again after the app is closed. It holds what `verify` answered and when — no credential, and nothing the
/// machine did not say itself.
struct MachineChecks {
    private static let key = "machineChecklists"

    private struct Kept: Codable {
        var checks: [VerifyCheck]
        var readAt: Double
    }

    static func remember(_ checklist: VerifyChecklist, machine: String, hub: URL) {
        var all = read()
        all[name(machine, hub: hub)] = Kept(checks: checklist.checks,
                                            readAt: checklist.readAt ?? Date().timeIntervalSince1970)
        if let data = try? JSONEncoder().encode(all) { AppDefaults.store.set(data, forKey: key) }
    }

    static func checklist(machine: String, hub: URL) -> VerifyChecklist? {
        guard let kept = read()[name(machine, hub: hub)] else { return nil }
        return VerifyChecklist(checks: kept.checks, readAt: kept.readAt)
    }

    /// A server renamed in Tailscale (`server_names`): its checks go with it, unless some are kept for the new name.
    static func move(_ machine: String, to new: String, hub: URL) {
        var all = read()
        guard let kept = all.removeValue(forKey: name(machine, hub: hub)), all[name(new, hub: hub)] == nil else { return }
        all[name(new, hub: hub)] = kept
        if let data = try? JSONEncoder().encode(all) { AppDefaults.store.set(data, forKey: key) }
    }

    private static func read() -> [String: Kept] {
        guard let data = AppDefaults.store.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Kept].self, from: data)) ?? [:]
    }

    private static func name(_ machine: String, hub: URL) -> String { "\(hub.absoluteString)|\(machine)" }
}

/// One machine's checks, on its own page: the state of each check, the one line it says, and the fix when there is
/// one. `READY` when nothing failed.
///
/// `verify` runs on the machine itself, so this Mac reads it over the owner's own SSH connection — the same
/// connection the install used, with the address, the user and the key it already remembers.
///
/// **It asks the owner for nothing the fleet already reports.** A machine this app has not installed takes its
/// address, its user and its port from the hub's own record of that machine (`MachineReach`), and the page shows
/// them as one line he can read and correct. The key his SSH agent should use is the only thing left that nothing
/// here can derive, and a machine with no `access` entry is said to have no connection on record — never a guess,
/// and never a password.
@MainActor @Observable
final class MachineChecksModel {
    let machine: String
    var host = ""
    var user = ""
    var port = "22"
    var identityFile: String?
    /// Which machine this is, which says where its checkout is and as whom `verify` runs there. The page derives
    /// it from the hub's own report — the hub's own machine, a Mac, or a Linux machine that joined — so nothing
    /// asks the owner a question about directory names.
    var kind: MachineCheckout
    /// The hub's report says that this server is a Linux machine (`ServerEntry.reportsLinux`), so a first host key at
    /// its port 22 may be kept. False for a Mac and while the report says nothing: then no first key at all.
    var linux: Bool
    private(set) var checklist: VerifyChecklist?
    /// **The one SSH step of this page that runs now** (`MachineOps`): a closer look, a restart or an update, never two.
    private(set) var ops = MachineOps()
    var reading: Bool { ops.current == .checking }
    private(set) var failure: String?
    /// The step of a restart this Mac is driving now, in the owner's words, or nil.
    var restarting: String? {
        switch ops.current {
        case .restarting(let says): says
        default: nil
        }
    }
    /// When a restart this Mac drove last went through, so that a reading from before it offers no second restart.
    var restartedAt: Double? { ops.restartedAt }
    /// The step of an update of one helper that this Mac is driving now, in the owner's words, or nil.
    var updating: String? {
        switch ops.current {
        case .updating(_, let says): says
        default: nil
        }
    }
    /// When an update this Mac drove last went through, so that a reading from before it offers no second update.
    var updatedAt: Double? { ops.updatedAt }
    /// What stopped the last update, in one line. It stays in the update's own row and out of the state row: the
    /// checks are still the last thing this Mac read of the machine, and the state row says those. A test sets it.
    var updateFailure: String?
    /// The owner is giving the connection himself, so the fields show in place of the line.
    var asksForTheMachine = false
    /// What the fleet last reported about reaching this machine, or nil while it has reported nothing.
    private(set) var fleetReach: MachineReach?
    /// The fleet reported this machine and had no SSH user for it. The page says that in those words instead of
    /// leaving the owner in front of empty boxes.
    private(set) var fleetHasNoConnection = false
    /// A closer look was asked for in this session, so what it found belongs on the face of the page. A look this
    /// app remembers from an earlier launch is a reading, and stays behind Details.
    private(set) var lookedNow = false
    /// A connection is settled: the owner gave it, a check already used it, or the fleet's own record was taken.
    /// A later reading never overwrites one of those.
    private var settled = false
    /// **The host for which the owner gave the port himself** (`InstallTarget.portGivenFor`): the kept connection's,
    /// nil for a port of the fleet's own record. A port of the record other than 22 never gets a host key at its first
    /// use (the hole of 22 November 2026: a hub that is broken into names a high port where a program of its own
    /// answers, and a closer look kept that program's host key).
    private var portGivenFor: String?
    /// The owner typed in the port's field since the fields opened, so that port is his for the address in them.
    private var typedPort = false
    /// **The value of the port's field that is not his**: the port of the fleet's record that `fleetSays` or
    /// `useTheFleetsConnection` put there, or a kept port that has no word of his for its host. The same value entered
    /// again is still not his (the Setup area's read of 22 November 2026: the refusal's words led him to open the
    /// fields, see the hub's 2222, enter it again, and give the hub's own port the first key that answers there). nil
    /// for an empty field (`askForTheConnection`) and for his own kept port.
    private var recordPort: String?
    /// **The user that the fleet's record put in the fields**, nil for a kept connection's. A closer look keeps no
    /// connection with that user when it is not root (`keeps`).
    private var recordUser: String?
    /// **The host that the fleet's record put in the fields**, or to which it moved a kept host (`fleetSays`), nil for
    /// a kept connection's and the owner's. A closer look keeps no connection with that host at a host that this Mac
    /// has not met, and one that it keeps is the record's (`writer`; the Door area's read of bind-tools round 14,
    /// MUST 1 (b) and (c)).
    private var recordHost: String?
    /// The kept connection that the page began with, and who wrote it (`InstallTargets.writer`).
    private var kept: (host: String, user: String, writer: OwnerMacKeyRegistration.Writer?)?

    /// **Whether a closer look keeps the connection that it used** (`InstallTargets`): not with a user of the fleet's
    /// record other than root, also when he enters it again unchanged (the validation of 23 November 2026, M1). That
    /// user owns its `~/.ssh/authorized_keys`, so a forced command there prints what it likes for the whole session, and
    /// every root step of this Mac takes a kept connection as it is: the vault's, the owner's access line, the door's.
    /// `hub.sh` records the hub's own user, `fleet`, for its server. Root, and a user that he gave, are kept.
    ///
    /// **Nor one whose host the record gave, at a host that this Mac had not met before** (`met`: this Mac's own
    /// `known_hosts` had a line for it before the look; the Door area's read of bind-tools round 14, MUST 1 (c)): at
    /// port 22 the look keeps a first host key (`accept-new`), so the record could name any machine there.
    func keeps(_ target: InstallTarget, met: Bool = true) -> Bool {
        (target.user == "root" || target.user != recordUser) && (met || !hostOfRecord(target))
    }

    /// **The host of `target` is one that the fleet's record gave**: in this page (`recordHost`), or the kept
    /// connection, unchanged, that was kept before the writers were recorded, which an older build's closer look can
    /// have kept from the record (the Door area's D16-S1 of bind-tools round 16). A kept connection whose writer is the
    /// record never reaches a page (`InstallTargets.target`), so the record's own writer needs no branch here.
    func hostOfRecord(_ target: InstallTarget) -> Bool {
        if recordHost.map({ $0 == target.host }) ?? false { return true }
        guard let kept, kept.host == target.host, kept.user == target.user else { return false }
        return kept.writer == nil
    }

    /// A new folder of one look, mode 0700, with a name that no other run knows in advance (`mkdtemp`), or nil.
    nonisolated static func lookFolder() -> URL? {
        var template = Array((NSTemporaryDirectory() + "founderizer-look-XXXXXXXX").utf8CString)
        guard mkdtemp(&template) != nil else { return nil }
        return URL(fileURLWithPath: String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) },
                                           as: UTF8.self), isDirectory: true)
    }

    /// **Who wrote the connection that a closer look keeps** (`InstallTargets.remember`): the record (`record`) when
    /// its host or its user is the record's, also when he entered it again unchanged; the writer of the kept connection
    /// when it is that one unchanged; else the owner, who gave it in the fields.
    func writer(of target: InstallTarget) -> OwnerMacKeyRegistration.Writer? {
        if let kept, kept.host == target.host, kept.user == target.user { return kept.writer }
        if hostOfRecord(target) || recordUser.map({ $0 == target.user }) == true { return .record }
        return .owner
    }

    /// This Mac's own pins of the owner tools (`OwnerMacKeyRegistration.pins`): a test gives its own.
    private let pins: @Sendable () -> [OwnerMacKeyRegistration.Pin]

    init(machine: String, hub: URL, kind: MachineCheckout, linux: Bool = false,
         pins: @escaping @Sendable () -> [OwnerMacKeyRegistration.Pin] = { OwnerMacKeyRegistration.pins() }) {
        self.pins = pins
        met = { target in Self.metByOwnRecords(target, hub: hub, pins: pins()) }
        self.machine = machine
        self.kind = kind
        self.linux = linux
        checklist = MachineChecks.checklist(machine: machine, hub: hub)
        if let kept = InstallTargets.target(machine: machine, hub: hub) {
            host = kept.host; user = kept.user; port = String(kept.port); identityFile = kept.identityFile
            portGivenFor = kept.portGivenFor
            if !kept.portIsOwners { recordPort = port }
            settled = true
            self.kept = (kept.host, kept.user, InstallTargets.writer(machine: machine, hub: hub))
        }
    }

    /// **The port as the owner types it in the fields** (`MachineConnectionFields`): a value that he typed is his word
    /// for the address in the fields, except the value that is not his (`recordPort`) entered again unchanged.
    func typed(port value: String) {
        typedPort = true
        port = value
    }

    /// **Use a different connection**: the fields open. At a port that he did not give, other than 22, whose refused
    /// key asks him for the port ("Type the port that the SSH of … listens on", `InstallTarget.refusedHostKey`), the
    /// port's field opens empty, with 22 as its placeholder, so that any port in it is one that he typed, and never the
    /// hub's port entered again. That refusal can be an update's, or a vault step's that this page does not see, so the
    /// port decides and not this page's own stop (the Setup area's read of round 3).
    func askForTheConnection() {
        if target.asksForItsPort { port = ""; recordPort = nil; typedPort = false }
        asksForTheMachine = true
    }

    /// What the hub itself says about reaching this machine. It fills the connection this Mac will use, so the
    /// owner reads one line instead of filling four boxes, and it is taken once: a connection he gave himself, or
    /// one a check has already used, stands.
    /// `address` is the server's private address from the hub's list of servers, which also has a server that runs no
    /// agent yet and so has no reading. `reach` is nil while no page that the app holds names the server.
    func fleetSays(_ reach: MachineReach?, address: String? = nil) {
        // A connection kept from an install names the public address that was typed, where the machine lets no SSH
        // in once its installer has run: it goes to the private address the fleet reports (`MachineReach.reaching`).
        if !asksForTheMachine {
            let reached = MachineReach(address: reach?.address ?? address).reaching(target).host
            if reached != host { host = reached; recordHost = reached }
        }
        guard let reach else { return }
        fleetReach = reach
        fleetHasNoConnection = reach.onRecord == nil
        guard !settled, !asksForTheMachine, let known = reach.onRecord else { return }
        settled = true
        host = known.address; user = known.user; port = String(known.port)
        recordPort = port; recordUser = user; recordHost = host
    }

    /// Back to the fleet's own record, after the owner opened the fields and would rather not.
    func useTheFleetsConnection() {
        guard let known = fleetReach?.onRecord else { return }
        host = known.address; user = known.user; port = String(known.port)
        identityFile = nil
        portGivenFor = nil; typedPort = false; recordPort = port; recordUser = user; recordHost = host
        asksForTheMachine = false
    }

    /// The one line that says how this Mac will reach the machine, or, where it cannot, what is missing. None at a port
    /// that he did not give, other than 22 (`InstallTarget.asksForItsPort`): a line with that port would be the hub's
    /// value to copy beside the words that ask for the port that the server's SSH listens on, and a line with no port
    /// says port 22, where this Mac does not reach it (the Setup area's read of round 4).
    var connectionWords: String? {
        if target.asksForItsPort { return nil }
        if target.isValid {
            return MachineReach.sentence(machine: machine, user: target.user, address: target.host,
                                         port: target.port, identityFile: identityFile)
        }
        return fleetHasNoConnection ? MachineReach.nothingOnRecord(machine) : nil
    }

    /// The owner needs a way to give another connection: the one he has does not work, or there is none to use.
    var offersAnotherConnection: Bool { !asksForTheMachine && (failure != nil || !target.isValid) }

    /// **A refused key whose way out is the port is on record for this server**, at a port that he did not give, other
    /// than 22 (`InstallTarget.asksForItsPort`): this page's own stop, its update's, or one that the vault holds for it
    /// (`vault`: `CentralVaultModel.stops(of:isHub:)`). This page names the server by its address in those words, and
    /// the vault's steps by its name, so both count. A stop holds the words, also inside a sentence of its own (the key
    /// swap's "The key swap is not switched on: …"); the words end in "on its page in Servers", so the name of another
    /// server that begins with this one's does not match. Only then does the page offer the fields of another
    /// connection on a connected server, and its card in place of the tick (`MachineStandingSection.offers`,
    /// `isWell`): a port of the hub's record that works, an sshd on 2222 with the keys of port 22, keeps the tick (the
    /// Setup area's read of round 4: his rule, a well machine gets a tick and no card).
    func portStepIsDue(vault: [String]) -> Bool {
        guard target.asksForItsPort else { return false }
        let words = [InstallTarget.typeItsPort(target.host), InstallTarget.typeItsPort(machine)]
        return ([failure, updateFailure].compactMap { $0 } + vault).contains { stop in words.contains(where: stop.contains) }
    }

    /// The connection that a check, a restart or an update uses. Its port is the owner's for its host only where he
    /// gave it (`portGivenFor`, or a port that he typed in the open fields and that is not `recordPort`): a kept port
    /// moves with no word of his to the address that the fleet reports (`fleetSays`), and then it is a port of that
    /// address's record. An empty port's field is its placeholder, 22. A page of a server that the hub does not report
    /// as Linux keeps no new host key at all (`InstallTarget.macServer`): its first key is the owner's own step in
    /// Terminal.
    var target: InstallTarget {
        let host = host.trimmingCharacters(in: .whitespaces)
        let field = port.trimmingCharacters(in: .whitespaces)
        return InstallTarget(host: host, user: user.trimmingCharacters(in: .whitespaces),
                             port: field.isEmpty ? 22 : Int(field) ?? 0, identityFile: identityFile, becomeRoot: user != "root",
                             portGivenFor: asksForTheMachine && typedPort && field != recordPort ? host : portGivenFor,
                             macServer: !linux)
    }

    /// **Whether a step can start now**: none runs, and the connection is whole. A press while another step runs
    /// changes nothing, also not the line of what stopped before; only a connection that is not whole says why.
    private func canStart() -> Bool {
        guard ops.current == .idle else { return false }
        guard target.isValid else { failure = target.problem; return false }
        return true
    }

    /// Runs `python3 fleet.py verify --json` on that machine and keeps what it answered.
    func check(hub: URL) {
        guard canStart() else { return }
        failure = nil
        let kind = kind
        run({ InstallPlan.check(target: $0, machine: kind) }, as: .checking, hub: hub)
    }

    /// Restarts that machine over the same SSH connection, waits for it to come back, and reads its checks again.
    /// The owner sees each of those three steps while it goes on, and the fresh checklist when it is over. Only a
    /// restart that went through hides the restart's row (`restartedAt`): one that failed keeps it, with its stop.
    func restart(hub: URL) {
        guard canStart() else { return }
        failure = nil
        let kind = kind
        run({ InstallPlan.restart(target: $0, machine: kind) },
            as: .restarting(says: String(l10n: "Restarting \(machine)…")), hub: hub)
    }

    /// Updates one agent's helper on that machine over the same connection its checks come over: the checkout onto
    /// the configuration ref, that agent's own service, and the checks again. The hub refuses this for a helper it
    /// does not update itself — "the hub machine is maintained from the owner Mac" — and this Mac is what it names.
    ///
    /// It does not wait for the helper to be idle, because nothing outside that helper can hold its gate. So the
    /// row that calls this says what the restart of the service ends, and the owner decides.
    ///
    /// `user`: the OS user that the agent runs as, as the server's own reading names it (owner API 1.224). An agent
    /// renamed since its install keeps the user of its first name, so `fleet-<agent>`, its checkout and its unit would
    /// be another agent's or none (`InstallPlan.agentUser(_:kept:)`).
    func update(agent: String, hub: URL, user: String? = nil) {
        guard canStart() else { return }
        updateFailure = nil
        let kind = kind
        run({ InstallPlan.update(target: $0, machine: kind, agent: agent, user: user) },
            as: .updating(agent: agent, says: String(l10n: "Updating Founderizer on \(agent.agentLabel)'s server…")), hub: hub)
    }

    /// Where a plan's failure goes. An update's belongs in the update's own row, next to the button that tries it
    /// again: the state row must keep saying the checks, which are still the last thing this Mac read. Not private: a
    /// test gives the page a stop with it.
    func problem(_ says: String) {
        if updating != nil { updateFailure = says } else { failure = says }
    }

    /// The `ssh` of a look (`MachineInstaller`): a test gives a stand-in.
    var ssh = "/usr/bin/ssh"
    /// **Whether this Mac has met a host of the hub's record** (`metByOwnRecords`): a test gives its own.
    var met: @Sendable (InstallTarget) async -> Bool

    /// **This Mac has met a host only by its own records** (the coordinator's decision (a) of bind-tools round 17): a
    /// connection that it keeps at that host from one of its own writers (the install, the owner, the root route), or a
    /// pin of the owner tools that names it beside this Mac's own install at its origin (`InstallTargets.ownPins`;
    /// the Door area's D17-MUST, fix 2, of bind-tools round 17). A line of the owner's known_hosts files
    /// alone is not enough: one call of a tool in a steered session can write one (the coordinator's validator,
    /// BT16-M1).
    nonisolated static func metByOwnRecords(_ target: InstallTarget, hub: URL,
                                            pins: [OwnerMacKeyRegistration.Pin]) -> Bool {
        let host = target.host.lowercased(), own: [OwnerMacKeyRegistration.Writer] = [.install, .owner, .rootRoute]
        if InstallTargets.routes(hub: hub).contains(where: { route in
            route.writer.map(own.contains) == true && route.target.host.lowercased() == host
        }) { return true }
        return InstallTargets.ownPins(hub: hub, pins: pins).contains {
            $0.origin.lowercased() == host || $0.address.lowercased() == host
        }
    }

    /// **The target with which one look runs** (`run`). A host of the record that this Mac has met is read strictly
    /// and keeps no key: at the address of this Mac's own pin (`InstallTargets.ownPins`), against that pin alone, under
    /// its name and at its port (the Vault area's N3 of round 18); else against the owner's own files, under the name
    /// under which this Mac's own connection at that host knows its key (`hostKeyName`, such as the root route's
    /// MagicDNS name; the Vault area's N1), or under the host itself. A host of the record that it has not met is read
    /// with the throwaway file of `look`; nil when there is no such folder, and no look runs. Every other host runs as
    /// the page gives it.
    nonisolated static func lookTarget(_ target: InstallTarget, ofRecord: Bool, met: Bool, hub: URL,
                                       pins: [OwnerMacKeyRegistration.Pin], look: URL?) -> InstallTarget? {
        var used = target
        let host = target.host.lowercased()
        if ofRecord, met {
            let own = InstallTargets.ownPins(hub: hub, pins: pins)
            if let pin = own.first(where: { $0.address.lowercased() == host }) {
                used.hostKeyName = pin.name
                used.port = pin.port ?? 22
                used.ownHostKeys = .pinned(pin.file)
            } else {
                let writers: [OwnerMacKeyRegistration.Writer] = [.rootRoute, .install, .owner]
                let named = InstallTargets.routes(hub: hub).first { route in
                    route.writer.map(writers.contains) == true && route.target.host.lowercased() == host
                        && route.target.hostKeyName != nil
                }
                used.hostKeyName = named?.target.hostKeyName ?? target.hostKeyName
                used.ownHostKeys = .strict
            }
        } else if !met {
            guard let look else { return nil }
            used.ownHostKeys = .look(look.appendingPathComponent("known_hosts").path)
        }
        return used
    }

    /// **One plan over the owner's own connection, the one path of every look** (Check, Restart, Update): each step's
    /// line while it runs, then the checklist it ends with. A plan that failed leaves the last checklist alone, because
    /// what it said is still the last thing that was read; `failure` says what could not be done now. `make` gives the
    /// plan for the target that it runs with.
    ///
    /// **A host that the hub's record gave and that this Mac has met** is looked at against the owner's own files read
    /// strictly, or against this Mac's own pin of it, and its key goes into no file of his (`lookTarget`; the Door
    /// area's D17-MUST, fix 1, of bind-tools round 17).
    ///
    /// **A host that the hub's record gave and that this Mac has not met** (`met`, read before the first `ssh`)
    /// is looked at with a known_hosts file of that one look (`InstallTarget.OwnHostKeys.look`, in a new folder of mode
    /// 0700 whose name no other run knows in advance), which goes with the look, also when it fails: its first key goes
    /// into no file of the owner's, so no later step trusts it, and a second look finds the host unmet again; and the
    /// look keeps no connection (`keeps`; the coordinator's fix of the Door area's D15-MUST, with Door's conditions).
    private func run(_ make: @escaping @Sendable (InstallTarget) -> InstallPlan, as operation: MachineOps.Operation,
                     hub: URL) {
        guard let run = ops.begin(operation) else { return }
        let machine = self.machine, target = self.target, ssh = self.ssh, hasMet = self.met, pins = self.pins
        let writer = self.writer(of: target), ofRecord = self.hostOfRecord(target)
        let count = MachineStepCount()
        let step: @Sendable (String) -> Void = { [weak self] says in
            let order = count.next()
            Task { @MainActor in self?.ops.step(says, run: run, order: order) }
        }
        Task { [weak self] in
            var ok = false
            defer { self?.ops.end(run: run, ok: ok, at: Date().timeIntervalSince1970) }
            // Whether this Mac had met the host before the look, which then keeps its first key in the owner's files.
            let met = ofRecord ? await hasMet(target) : true
            let look = met ? nil : Self.lookFolder()
            let made = errno
            defer { if let look { try? FileManager.default.removeItem(at: look) } }
            guard let used = Self.lookTarget(target, ofRecord: ofRecord, met: met, hub: hub, pins: pins(), look: look)
            else {
                self?.problem(String(cString: strerror(made)))
                return
            }
            let plan = make(used)
            do {
                let answer = try await MachineInstaller(plan: plan, authKey: "", ssh: ssh).run { progress in
                    if progress.state == .running { step(progress.says) }
                }
                guard let self else { return }
                ok = true
                checklist = answer
                // A connection that really read this machine is settled, whoever gave it: no later reading of the
                // fleet's own record replaces a connection that works.
                asksForTheMachine = false
                settled = true
                lookedNow = true
                // the port that he typed stays his for that address, in the kept connection too
                portGivenFor = target.portGivenFor; typedPort = false
                if target.portGivenFor != nil { recordPort = nil }
                MachineChecks.remember(answer, machine: machine, hub: hub)
                if keeps(target, met: met) {
                    InstallTargets.remember(target, machine: machine, hub: hub, writer: writer)
                }
            } catch {
                guard let self else { return }
                problem((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }
}

/// The order of a plan's step lines, which reach the main actor each in a task of its own: a line that comes after a
/// later one, or after its plan ended, says nothing (`MachineOps.step`).
private final class MachineStepCount: Sendable {
    private let count = OSAllocatedUnfairLock(initialState: 0)
    func next() -> Int { count.withLock { $0 += 1; return $0 } }
}

/// **The SSH steps of a server's page, as one value** (`MachineChecksModel`): none, a closer look, a restart or an
/// update runs, never two, and each run has its number. A step's line counts only for the run that sent it and only
/// in its order; a restart or an update that went through sets its time, so that a reading from before it offers no
/// second one, and one that failed sets none (its row stays, with its stop).
struct MachineOps: Equatable {
    enum Operation: Equatable {
        case idle
        case checking
        case restarting(says: String)
        case updating(agent: String, says: String)
    }

    private(set) var current = Operation.idle
    private(set) var restartedAt: Double?
    private(set) var updatedAt: Double?
    /// The number of the run that goes on or ran last, and the order of its last line that counted.
    private(set) var run = 0
    private var order = 0

    /// A step starts, when none runs: its run's number, or nil.
    mutating func begin(_ operation: Operation) -> Int? {
        guard current == .idle, operation != .idle else { return nil }
        run += 1; order = 0
        current = operation
        return run
    }

    /// A line of the run `run`, the `order`-th that it sent.
    mutating func step(_ says: String, run: Int, order: Int) {
        guard run == self.run, order > self.order else { return }
        self.order = order
        switch current {
        case .restarting: current = .restarting(says: says)
        case .updating(let agent, _): current = .updating(agent: agent, says: says)
        case .idle, .checking: break
        }
    }

    /// The run `run` ended, and whether it went through.
    mutating func end(run: Int, ok: Bool, at time: Double) {
        guard run == self.run, current != .idle else { return }
        if ok {
            switch current {
            case .restarting: restartedAt = time
            case .updating: updatedAt = time
            case .idle, .checking: break
            }
        }
        current = .idle
    }
}

/// **The face of a server's page**: one word about the machine, and a button only where he has something to do.
///
/// The owner's words, 20 October 2026: "I only care about connected or not connected, and if I need to do
/// something!" So the first row is `MachineConnection` — the hub's own live answer, which costs no SSH, no command
/// on his machine and no waiting — and under it only the rows he can act on: the restart the machine is waiting
/// for, the helper the hub will not update, and, after he has asked for a closer look himself, what it found.
///
/// **Nothing here connects to his machine on its own.** The closer look over his own SSH connection runs when he
/// presses for it and at no other time: it is the answer to "why not", not the way to learn "whether".
struct MachineStandingSection: View {
    @Bindable var store: FleetStore
    @Bindable var model: MachineChecksModel
    let server: ServerEntry
    /// The reading of each agent's machine, for the helpers here that the hub will not update and for the fleet's
    /// own record of how this machine is reached.
    var readings: [MachineStatus] = []
    /// The hub's own live answer about this machine: whether its helpers are reporting, and its own line where
    /// something is wrong.
    var connected: MachineConnection = .waiting
    /// **The one confirmation that a row asks now**: the restart's, or the update of one agent's helper, never both.
    /// Each waits in its row, as Remove device does: no dialog, and the words say what it does to the agents there.
    private enum Confirming: Equatable {
        case none
        case restart
        case update(String)
    }
    @State private var confirming = Confirming.none

    /// The helpers here the hub will not update, which are the only ones this page offers an update for.
    private var behind: [MachineStatus] {
        Self.behind(store: store, model: model, server: server, readings: readings)
    }

    private var standing: ServerStanding {
        Self.standing(store: store, model: model, server: server, readings: readings, connected: connected)
    }

    private static func behind(store: FleetStore, model: MachineChecksModel, server: ServerEntry,
                               readings: [MachineStatus]) -> [MachineStatus] {
        server.behindHelpers(readings, leads: store.state?.ui_features?.contains("leads") == true,
                             updatedAt: model.updatedAt)
    }

    /// The standing this card draws, from the same readings, so that the page can ask it too.
    static func standing(store: FleetStore, model: MachineChecksModel, server: ServerEntry, readings: [MachineStatus],
                         connected: MachineConnection) -> ServerStanding {
        ServerStanding.of(server, connected: connected, now: store.state?.time ?? Date().timeIntervalSince1970,
                          checklist: model.checklist, lookedNow: model.lookedNow, looking: model.reading,
                          restarting: model.restarting, restartedAt: model.restartedAt, failure: model.failure,
                          behind: behind(store: store, model: model, server: server, readings: readings).map(\.agent),
                          updating: model.updating)
    }

    /// **A machine that is well needs no card**: its page puts a tick beside its name instead (the owner, 27 October
    /// 2026: "instead of "Connected" a check icon would be enough"). Well is connected, with nothing going on and
    /// nothing to do: no restart, no helper to update, nothing a closer look found, no connection being asked for.
    /// A connected server whose refused key asks for the port (`portStep`, `MachineChecksModel.portStepIsDue`) is not
    /// well in this sense: its card offers the fields of another connection (`offers`).
    static func isWell(_ standing: ServerStanding, model: MachineChecksModel, portStep: Bool) -> Bool {
        standing.settled && !standing.attention && !standing.working && !standing.needsRestart
            && !standing.needsUpdate && standing.failing.isEmpty && !model.asksForTheMachine && !portStep
    }

    /// Whether a refused key whose way out is the port is on record for this server, on this page or in the vault's
    /// steps (`MachineChecksModel.portStepIsDue`).
    static func portStep(store: FleetStore, model: MachineChecksModel, server: ServerEntry) -> Bool {
        model.portStepIsDue(vault: store.vaultModel().stops(of: server.name, isHub: server.hub))
    }

    var body: some View {
        let standing = self.standing, record = fleetRecord
        VStack(alignment: .leading, spacing: 14) {
            FormSection(footer: footer) {
                FormRow(standing.words, symbol: standing.symbol,
                        detail: standing.attention ? nil : standing.says,
                        warning: standing.attention ? [standing.says, standing.fix]
                            .compactMap { $0 }.joined(separator: "\n") : nil) {
                    buttons(standing)
                }.accessibilityIdentifier("machine-standing")
                if standing.needsRestart { restartRow }
                // The helper the hub will not take, with the one row that puts it right. It is on the face and not
                // behind Details because the state row names the problem, and the owner's rule for this page is
                // that a state which says something is wrong carries the way to put it right.
                ForEach(behind) { reading in updateRow(reading.agent) }
                // What the closer look he asked for found. Each one is a mark and not a sentence: the line that
                // look wrote, and the command it named, are behind the mark, where the app keeps them.
                ForEach(standing.failing) { check in
                    MachineLookRow(check: check, machine: model.machine)
                }
            }
            if model.asksForTheMachine { MachineConnectionFields(model: model) }
        }
        // What the hub itself reports about reaching this machine. It arrives after the page draws, and again
        // whenever the readings change, so the connection is filled from the fleet's own record and the owner is
        // asked for none of it.
        .task(id: "\(store.hub)/\(store.state?.db ?? "")") {
            if server.hub { await store.vaultModel().refreshReading(store) }
        }
        .task(id: record) {
            model.fleetSays(record, address: server.address)
        }
    }

    /// **The fleet's record of how this server is reached, out of the pages that the app holds already**
    /// (`ServerRecords.held`, with the rule of the steps that run by themselves): the list of machines, which names
    /// only a server that an agent runs on, then the server's own row, then, for the hub's own server, the hub's
    /// record of it in the vault's page, which the store's poll keeps. 15 November 2026: this card read the list
    /// alone, so for a hub's own server with no agent it asked the owner for a connection that the fleet had on record.
    private var fleetRecord: MachineReach? {
        ServerRecords.held(of: server, machines: readings, own: store.vaultModel().reading?.hub)
    }

    /// **A machine that is connected gets no button**, which is the whole of what the owner asked for. One that is
    /// not gets the one thing that answers "why not": a closer look over his own connection, which reaches the
    /// machine by a different road than its helper and so can tell a stopped helper from a machine that is down.
    @ViewBuilder private func buttons(_ standing: ServerStanding) -> some View {
        let offers = Self.offers(standing, model: model, connected: connected,
                                 portStep: Self.portStep(store: store, model: model, server: server))
        if standing.working {
            ProgressView().controlSize(.small)
        } else if offers.fields || offers.look {
            HStack(spacing: 8) {
                if offers.fields {
                    Button("Use a different connection") { model.askForTheConnection() }
                        .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("machine-check-connection")
                }
                if offers.look {
                    Button("Find out why") { model.check(hub: store.hub) }
                        .buttonStyle(FleetPrimaryButtonStyle()).disabled(!model.target.isValid)
                        .accessibilityIdentifier("machine-check-now")
                }
            }
        }
    }

    /// **The buttons of the state row**: the fields of another connection, and a closer look. A server that is not
    /// connected offers both, as before. Any server offers the fields while a refused key whose way out is the port is
    /// on record for it (`portStep`), and the closer look while he gives a connection in the open fields, which is how
    /// a port that he types is checked and kept (the Setup area's read of round 3: the hub's own server is always
    /// connected, and a refused key there said "on its page" of a page with no field), and while that stop is on
    /// record, because a stop of this page's own stays until a new look, also after the refusal went another way (the
    /// Setup area's read of round 5).
    static func offers(_ standing: ServerStanding, model: MachineChecksModel, connected: MachineConnection,
                       portStep: Bool) -> (fields: Bool, look: Bool) {
        let fields = (model.offersAnotherConnection && !standing.settled) || (portStep && !model.asksForTheMachine)
        let look = (!standing.settled && !connected.isConnected) || model.asksForTheMachine || portStep
        return (fields, look)
    }

    /// The restart, which the owner asked for and which no other screen offers: this Mac restarts the machine over
    /// its own connection, then waits for it and looks at it again.
    @ViewBuilder private var restartRow: some View {
        if confirming == .restart {
            FormRow("Restart \(model.machine)?", symbol: "exclamationmark.triangle",
                    warning: String(l10n: "Its agents stop while it is away, and any task running on it ends. Founderizer waits for the server and looks at it again.")) {
                HStack(spacing: 8) {
                    Button("Cancel") { confirming = .none }.buttonStyle(FleetOutlineButtonStyle())
                        .accessibilityIdentifier("machine-restart-cancel")
                    Button("Restart now") { confirming = .none; model.restart(hub: store.hub) }
                        .buttonStyle(FleetDangerButtonStyle()).disabled(!model.target.isValid)
                        .accessibilityIdentifier("machine-restart-confirm")
                }
            }
        } else {
            // What a restart costs is the confirmation's to say. This row says what it is and why.
            FormRow("Restart this server", symbol: "arrow.clockwise.circle",
                    detail: model.target.isValid ? ServerStanding.restartSays(server.reading?.security?.pending_security)
                        : String(l10n: "Founderizer has no connection to this server yet.")) {
                Button("Restart") { confirming = .restart }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(model.reading || model.restarting != nil || model.updating != nil || !model.target.isValid)
                    .accessibilityIdentifier("machine-restart")
            }
        }
    }

    /// The update of one helper, which no other screen offers for a machine the hub refuses: this Mac moves that
    /// agent's checkout onto the configuration ref, restarts its service and looks at the machine again.
    ///
    /// The hub's own update waits for a helper to be idle; this one cannot, because the gate that holds a session
    /// back lives inside that helper. So the confirmation says what the restart of the service ends, and names the
    /// work when the hub's own state says that agent is working now. The owner decides, which is the only honest
    /// answer a page driven from outside the machine has.
    @ViewBuilder private func updateRow(_ agent: String) -> some View {
        if confirming == .update(agent) {
            FormRow("Update Founderizer on \(agent.agentLabel)'s server?", symbol: "exclamationmark.triangle",
                    warning: updateCosts(agent)) {
                HStack(spacing: 8) {
                    Button("Cancel") { confirming = .none }.buttonStyle(FleetOutlineButtonStyle())
                        .accessibilityIdentifier("machine-update-cancel")
                    Button("Update now") {
                        confirming = .none
                        model.update(agent: agent, hub: store.hub, user: server.reading?.agents?.users[agent]?.user)
                    }
                        .buttonStyle(FleetDangerButtonStyle()).disabled(!model.target.isValid)
                        .accessibilityIdentifier("machine-update-confirm")
                }
            }
        } else {
            FormRow("Update Founderizer on \(agent.agentLabel)'s server", symbol: "arrow.down.circle",
                    detail: model.target.isValid ? ServerStanding.updateSays([agent])
                        : String(l10n: "Founderizer has no connection to this server yet."),
                    warning: model.updateFailure) {
                Button("Update") { confirming = .update(agent) }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(model.reading || model.restarting != nil || model.updating != nil || !model.target.isValid)
                    .accessibilityIdentifier("machine-update-\(agent)")
            }
        }
    }

    /// What this update ends, in the owner's own terms, and the work it ends by name when the hub says there is any.
    private func updateCosts(_ agent: String) -> String {
        let working = store.state?.working(agent) ?? []
        guard !working.isEmpty else {
            return String(l10n: "Its service restarts, so anything \(agent.agentLabel) starts meanwhile is lost. The hub's own update waits until \(agent.agentLabel) is idle; this one cannot. Founderizer looks at the server again afterwards.")
        }
        if working.count == 1 {
            return String(l10n: "Its service restarts, so “\(working[0].title)”, which \(agent.agentLabel) is working on now, ends. The hub's own update waits until \(agent.agentLabel) is idle; this one cannot. Founderizer looks at the server again afterwards.")
        }
        return String(l10n: "Its service restarts, so the \(working.count) tasks \(agent.agentLabel) is working on now end. The hub's own update waits until \(agent.agentLabel) is idle; this one cannot. Founderizer looks at the server again afterwards.")
    }

    /// The card says nothing under it while the machine is simply connected. Where this Mac could not reach it,
    /// the connection it tried is the next thing to know, and the fields are one button away.
    private var footer: String? {
        model.offersAnotherConnection ? model.connectionWords : nil
    }
}

extension String {
    var nilWhenEmpty: String? { isEmpty ? nil : self }
}

/// **One thing a closer look found, as a mark.** The sentence that look wrote and the command it named are
/// behind the mark, which is where the app keeps what it knows without spending his attention on it.
///
/// A cross carries what to do about it. The sign-in is his own step and its card is on this page, so that cross
/// says so. For everything else the command `verify` names is work on the machine and not his to type, and the
/// app already has the one route that does something with it: Report a problem carries every failed check, with
/// the line it wrote, to one of his own agents. **Founderizer does not offer to run that command itself**: it is
/// a string the machine sent, and a button that ran it would be this Mac doing whatever a machine asked for.
struct MachineLookRow: View {
    let check: VerifyCheck
    let machine: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        FormMarkRow(title: check.title, state: MarkState.of(check), words: words, detail: detail,
                    act: act, whoActs: whoActs, identifier: "look-\(check.check)")
    }

    private var words: String {
        check.passed ? String(l10n: "Fine") : check.warned ? String(l10n: "Worth knowing") : String(l10n: "Not fine")
    }

    private var detail: String {
        [check.says, check.passed ? nil : check.fix].compactMap { $0 }.joined(separator: "\n\n")
    }

    private var act: (words: String, run: () -> Void)? {
        guard check.failed, check.check != VerifyChecklist.signInCheck else { return nil }
        return (String(l10n: "Report a problem"), { openWindow(id: FounderizerApp.reportWindow) })
    }

    private var whoActs: String? {
        guard check.failed, check.check == VerifyChecklist.signInCheck else { return nil }
        return String(l10n: "Signing in is your own step, and its card is on this page.")
    }
}

/// **The connection the owner gives himself**, when the fleet's own record is wrong or there is none. It shows
/// only then: everything in it that the hub reports — the address, the user and the port — is already filled from
/// the hub's own record, and the card above says it in one line.
///
/// It asks for three things and no fourth. It does not ask **which machine** this is: the hub names each machine
/// and reports its system, so the page derives that (`ServersPage.checkout`). It asks for a key only because
/// nothing can derive which of the owner's keys opens a machine, and the one his SSH agent holds is the answer
/// until a connection fails.
struct MachineConnectionFields: View {
    @Bindable var model: MachineChecksModel

    var body: some View {
        FormSection("How this Mac reaches \(model.machine)",
                    footer: String(l10n: "The key is read by `ssh` on this Mac and never leaves it. Founderizer remembers the address, the user and the key — never a password.")) {
            FormRow("Address", symbol: "network") {
                TextField("", text: $model.host).fleetField().frame(width: 200)
                    .accessibilityIdentifier("machine-check-host")
            }
            FormRow("User", symbol: "person", detail: String(l10n: "The user you reach that server with over SSH.")) {
                HStack(spacing: 8) {
                    TextField("", text: $model.user).fleetField().frame(width: 110)
                        .accessibilityIdentifier("machine-check-user")
                    // what he types here is his port for that address (`MachineChecksModel.typed`)
                    TextField(text: Binding(get: { model.port }, set: { model.typed(port: $0) }),
                              prompt: Text(verbatim: "")) { Text("22") }
                        .fieldPlaceholder("22", shows: model.port.isEmpty).fleetField().frame(width: 60)
                        .accessibilityIdentifier("machine-check-port")
                }
            }
            FormRow("SSH key", symbol: "key", detail: model.identityFile ?? String(l10n: "The keys your SSH agent holds.")) {
                Button(model.identityFile == nil ? "Choose key" : "Change") { chooseKey() }
                    .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("machine-check-key")
            }
        } accessory: {
            // The way back out, so that opening these fields is never a dead end.
            if model.fleetReach?.onRecord != nil {
                Button("Use the fleet's connection") { model.useTheFleetsConnection() }
                    .buttonStyle(FleetOutlineButtonStyle())
                    .accessibilityIdentifier("machine-check-fleet-connection")
            }
        }
    }

    private func chooseKey() {
        let panel = NSOpenPanel()
        panel.title = String(l10n: "Choose the SSH private key for \(model.machine)")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = InstallTarget.keyFolder
        if panel.runModal() == .OK { model.identityFile = panel.url?.path }
    }
}
