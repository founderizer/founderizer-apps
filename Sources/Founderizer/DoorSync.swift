import FleetCore
import Foundation
import Observation
import os

/// **The door's access file, kept by this Mac by itself** (owner feature `server_access`, DevOps plan C5 and D8; the
/// owner, 2 November 2026: "Yes, by business"; 6 November 2026: "Door, through the app").
///
/// A round reads this Mac's own Tailscale, the door's file over this Mac's own SSH, each server's own parts and each
/// operator box's agents, writes the file again through the door's root command when it differs, and records each
/// holding with the hub (`POST /ui/servers/grant`): each agent's GitHub grants, its servers, and the credentials that
/// key cards asked for the door. It runs on an event of `OwnerSigningCoordinator`: a new `door_grant_waits` (a session's
/// start waits for that round, hub.py `door_round_wait`), a new mark of the door's policy or of the servers, a rename
/// or a new agent, the app's start, a Connect, a retry after a round that failed, and the hourly pass; and after an
/// install of a server. Never on the window's poll. Between two rounds the door itself limits its file each minute by
/// the hub's policy and the tailnet's tags (`door.peer_access`). What a round could not do goes to the log.
///
/// **An isolated build never reaches the door** (`AppFolders.build`, R22): a debug or an ad hoc build reads a test
/// hub on loopback, and this Mac's own Tailscale and SSH reach the live fleet's door, whose file a round would write
/// from the test hub's view. So it finds no door and runs no round; `--connect-live-fleet` makes such a build live.
@MainActor @Observable
final class DoorSyncModel {
    private let hub: URL
    /// **What the model does now, one thing at a time** (`Activity`): a round, or a write of the door's file outside a
    /// round (`addGitHubApp`). Each waits for the one before in `turns`, in the order that they came, so a round never
    /// reads the file while the Save of a GitHub App's key writes it, and neither changes `lastRound`, `held` or the
    /// door's answers (`probes`) under the other.
    enum Activity: Equatable { case idle, round, outsideWrite }
    private(set) var activity = Activity.idle
    var working: Bool { activity != .idle }
    @ObservationIgnored private let turns = ModelTurns()
    /// What the last round could not do, one line each, for the log.
    private(set) var problems: [String] = []
    /// The last round with no problem; `whole`: its plan held every agent's GitHub grants (`Plan.leftOut`, API 1.234).
    private var lastRound: (key: String, at: Date, whole: Bool)?
    /// **What one door's code said that it takes**, each asked until it says yes. They are that door's (`door`): a door
    /// that another took the place of, at another name or address, is asked each of them again.
    private struct DoorProbes {
        /// The door's name and address on this Mac's Tailscale.
        var door = ""
        /// The door said that it has its follow timer: it takes each release by itself, and this asks no more.
        var followReady = false
        /// The door's code takes an entry for an agent that only gets its GitHub tokens (plan 13, item 4).
        var tokensOnly = false
        /// The door's release installs a machine of the fleet (`install.sh --fleet`, API 1.210).
        var fleetInstall = false
        /// The door's check takes `--first` (API 1.241, `DoorAccess.firstProbe`).
        var probeFirst = false
        /// The door's `access` takes `--was` (`DoorAccess.wasProbe`): a write of this Mac is refused when another writer
        /// changed the file after the read that it was made from (`write`).
        var probeWas = false
    }
    private var probes = DoorProbes()
    /// The servers that did not answer this Mac's SSH or run a release that the door's install does not cover, with
    /// when: each is passed over for an hour (N8 (b)).
    private var skipped: [String: Date] = [:]
    /// The mark of the newest view of the hub whose plan the door's file holds (API 1.234): a round of this app wrote
    /// the file from that view, or found it so, with every agent's grants. Each read of the hub's view says it, and
    /// only that word ends the hub's wait for a new grant, so a read that wrote nothing ends none.
    private var held: String?
    private static let log = Logger(subsystem: "com.founderizer.app", category: "door")

    init(hub: URL) { self.hub = hub }

    static func forActions(in store: FleetStore) -> DoorSyncModel {
        store.pageModel("door.setup") { DoorSyncModel(hub: store.hub) }
    }

    /// The one turn of the model for `next`, after what runs now (`activity`); false when the task was cancelled while
    /// it waited, or `still` no longer holds (checked at least every 200 ms so a hub switch never waits behind an old
    /// turn). `end` gives it back.
    private func begin(_ next: Activity, while still: () -> Bool = { true }) async -> Bool {
        await turns.begin(whileBusy: { activity != .idle }, still: still, checkEvery: .milliseconds(200)) {
            activity = next
        }
    }

    private func end() {
        activity = .idle
        turns.wakeNext()
    }

    /// The answers of `door`'s code: the ones kept when they are this door's, else none yet (and no older door's mark).
    private func adoptProbes(_ door: DoorAccess.Device, address: String) {
        let name = door.name + "|" + address
        if probes.door != name {
            probes = DoorProbes(door: name)
            held = nil
            lastRound = nil
        }
    }

    /// One round with the owner's SSH trust and signing key, after a round that runs now. Returns whether it ran with
    /// no problem, or nil when it did not run: an isolated build, another hub, a reading that is not fresh, or a hub with
    /// no door.
    @discardableResult
    func provision(store: FleetStore) async -> Bool? {
        guard !AppFolders.build.isolated, await begin(.round, while: { store.hub == hub }) else { return nil }
        defer { end() }
        guard store.hub == hub, store.isFresh, let database = store.state?.db,
              store.state?.ui_features?.contains(ServerGrantCommand.feature) == true else { return nil }
        let before = held
        await round(store, database: database, now: Date())
        // A round that changed what the door's file holds says so at once, with one more read of the hub's view: a
        // restart that waits for a new grant then starts at the end of this round.
        if let held, held != before, store.hub == hub, store.state?.db == database {
            _ = try? await DoorSetupClient().view(hub: hub, database: database, held: held)
        }
        return problems.isEmpty
    }

    /// Check the Door's SSH-authenticated recipient before an owner action gives it a new credential.
    func prepareGrant(store: FleetStore, database: String) async {
        guard store.hub == hub, store.state?.db == database,
              store.state?.ui_features?.contains(DoorSetupClient.feature) == true,
              let door = await Self.door(), let address = door.address,
              let view = try? await DoorSetupClient().view(hub: hub, database: database) else { return }
        var problems: [String] = []
        await pinDoor(store, view: view, door: door, doorAddress: address, database: database, said: &problems)
        for problem in problems { Self.log.notice("\(problem, privacy: .public)") }
    }

    /// One round: read, decide, write, record. Each failure is one line in `problems`, and the round stops there.
    private func round(_ store: FleetStore, database: String, now: Date) async {
        var said: [String] = []
        defer {
            problems = said
            for line in said { Self.log.notice("\(line, privacy: .public)") }
        }
        guard let devices = await Self.tailnet(), let door = DoorAccess.door(in: devices), let doorAddress = door.address else {
            return      // no door on this Mac's private network yet: nothing to keep
        }
        adoptProbes(door, address: doorAddress)
        // owner feature door_setup (plan 13, items 1 and 3): the hub's entry follows the door that this Mac's Tailscale
        // shows, and the hub's view of the door's keys decides the round as the devices do
        let setup = store.state?.ui_features?.contains(DoorSetupClient.feature) == true
        var hubDoor: DoorAccess.HubDoor?
        if setup {
            do {
                let view = try await DoorSetupClient().view(hub: hub, database: database, held: held ?? "")
                hubDoor = view
                if view.door?.address != doorAddress {
                    do {
                        try await DoorSetupClient().save(hub: hub, database: database, client: store.installation,
                                                         address: doorAddress, port: view.door?.port ?? DoorAccess.doorPort)
                    } catch {
                        said.append("The hub did not take the door's address: \(Self.words(error))")
                    }
                }
            } catch {
                said.append("The hub's view of the door could not be read: \(Self.words(error))")
                return
            }
        }
        let key = Self.fingerprint(devices, database: database) + (hubDoor.map { "\n" + $0.digest } ?? "")
        if let last = lastRound, last.key == key, now.timeIntervalSince(last.at) < 3600 {
            // the door's file holds what the last full round wrote, since no write came after it (a write clears
            // lastRound), and this view gives the same grants (API 1.234)
            if last.whole, let mark = hubDoor?.mark { held = mark }
            return
        }

        let read = await ssh(door, address: doorAddress, DoorAccess.readProgram)
        guard let output = read?.output, let current = DoorAccess.file(output) else {
            said.append("The door's access file could not be read over SSH.")
            return
        }
        // plan 13, item 2: a door installed before its follow timer takes the hub's release once over this SSH; that
        // release's own update writes the timer, so a later round finds it, and the door then follows by itself
        if setup, !probes.followReady, let entry = current["hub"] as? [String: Any], let hubAddress = entry["address"] as? String,
           let program = DoorAccess.followProgram(hub: hubAddress, port: entry["port"] as? Int ?? 8765) {
            if let answer = await ssh(door, address: doorAddress, program) {
                if answer.output.contains("follow=enabled") {
                    probes.followReady = true
                } else {
                    said.append("The door took the hub's release once: \(answer.output.suffix(200))")
                }
            } else {
                said.append("The door did not take the hub's release, or SSH did not answer.")
            }
        }
        var facts = DoorAccess.Facts(devices: devices, hub: hubDoor)
        let byName = Dictionary(devices.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // the fleet's own servers (API 1.210) are read as a business's servers are: each one's own parts
        let fleetServers = DoorAccess.fleetServers(access: current, devices: devices, hub: hubDoor)
        for name in DoorAccess.servers(access: current, devices: devices).keys.sorted() + fleetServers {
            guard let device = byName[name], let address = device.address else { continue }
            switch DoorAccess.hostRead(await ssh(device, address: address, DoorAccess.hostProgram)?.output) {
            case .reading(let reading)?:
                facts.hosts[name] = reading
            case .bare?:                        // no second sshd runs there: its install stopped, or it was taken away
                facts.bare.insert(name)
                said.append("\(name) gave no key of its second sshd: its parts are not in place.")
            case nil:                           // no answer, or a cut one: the file keeps the host
                said.append("\(name) gave no key of its second sshd: its parts are not in place, or SSH did not answer.")
            }
        }
        for (business, box) in DoorAccess.operatorBoxes(devices: devices).sorted(by: { $0.key < $1.key }) {
            guard let box, let address = box.address else { facts.operators[business] = .some(nil); continue }
            // A box that did not answer leaves its business as the file has it, until it does.
            guard let agent = DoorAccess.boxRead(await ssh(box, address: address, DoorAccess.boxProgram)?.output) else {
                said.append("The operator box \(box.name) did not answer over SSH.")
                continue
            }
            facts.operators[business] = .some(agent.map { DoorAccess.Operator(box: $0, address: address) })
            if agent == nil { said.append("\(box.name) holds no one agent's OS user alone: it operates nothing.") }
        }

        facts.fleetHolder = await fleetHolder(hubDoor, devices: devices, operators: facts.operators, said: &said)
        // owner feature door_calls: the door checks the owner's signed yes against this Mac's owner key and the fleet
        if store.state?.ui_features?.contains(DoorCallSigning.feature) == true,
           let fleet = try? await VaultClient().reading(hub: hub, database: database)?.fleetID,
           let owner = OwnerKeychain.key(fleet: fleet) {
            facts.owner = DoorAccess.OwnerPin(key: owner.publicKey, fleet: fleet)
        }
        // plan 13, item 4: the agents' GitHub grants, and the move of the hub's App key, wait for door code that takes
        // an entry for an agent that only gets its tokens
        if setup, !probes.tokensOnly {
            if let probe = await ssh(door, address: doorAddress, DoorAccess.tokensProbe) {
                probes.tokensOnly = probe.output.contains("tokens=yes")
            } else {        // a problem, so the next round runs in full and asks again (API 1.234)
                said.append("The door did not say whether it takes an entry for an agent that only gets its tokens: SSH did not answer.")
            }
        }
        facts.tokensOnly = probes.tokensOnly
        // R06: the central vault's signing key goes into the door's file only once the door's code takes that field.
        // Asked in each round that would write the key, of the code that runs now: an answer kept from an earlier
        // round could be of another release of the door's code, which a reinstall or a restore put back
        if setup, let signKey = hubDoor?.central_sign_public, DoorAccess.signingKey(signKey),
           !DoorAccess.signingKey(current["central_sign_public"]) {
            if let probe = await ssh(door, address: doorAddress, DoorAccess.centralSignProbe) {
                facts.centralSign = probe.output.contains("sign=yes")
            } else {        // a problem, so the next round runs in full and asks again
                said.append("The door did not say whether it takes the central vault's signing key: SSH did not "
                            + "answer.")
            }
        } else if let signKey = hubDoor?.central_sign_public, DoorAccess.signingKey(signKey),
                  DoorAccess.signingKey(current["central_sign_public"]),
                  !DoorAccess.sameSigningKey(current["central_sign_public"], signKey) {
            // the door keeps the key that it pinned first: the log only, no page (VAULT.md, the door's signing pin)
            Self.log.notice("The door holds another signing key of the central vault than the hub's: it opens no new sealed copy until root replaces its pin.")
        }
        // plan 13, items 3 and 4: the hub seals a key for the door only to the key pinned under door, so the door's own
        // is pinned first (6 November 2026: none was, and no key of the door's ever reached it)
        if setup, let view = hubDoor {
            await pinDoor(store, view: view, door: door, doorAddress: doorAddress, database: database, said: &said)
        }
        var base = current
        if setup, probes.tokensOnly, let view = hubDoor,
           let moved = await moveGitHub(store, view: view, current: current, devices: devices, door: door,
                                        doorAddress: doorAddress, database: database, said: &said) {
            base = moved
        }
        // new-projects plan N8 (b): the door's parts on one more server, the canary first (API 1.100). While a server
        // is between its install and its check, the next round runs in full, so each step follows in a round.
        var placing = false
        if setup, let view = hubDoor {
            placing = await placeParts(store, view: view, current: current, facts: facts, devices: devices, door: door,
                                       doorAddress: doorAddress, database: database, said: &said)
        }
        let plan = DoorAccess.plan(current: base, facts: facts)
        // an agent that this round found for the fleet's own servers, and that the plan gave none of them: its entry
        // in the door's file holds more than the fleet's servers at another address (the log only, no page)
        if case .agent(let found) = facts.fleetHolder, !fleetServers.isEmpty,
           !fleetServers.contains(where: { server in plan.holdings.values.contains { $0[server] != nil } }),
           fleetServers.contains(where: { facts.hosts[$0]?.fleet == true }) {
            Self.log.notice("\(found.agent, privacy: .public) holds none of the fleet's own servers: the door's file has it at another address with more than those servers, or at the hub's or the door's address.")
        }
        if plan.file != DoorAccess.canonical(current) {
            // (the Save of a GitHub App's key writes the door's file only between two rounds: `activity`)
            // the door's file changes now, and a write whose answer is lost may have landed: nothing vouches for a file
            // until this write answers, and no early return until a round with no problem
            lastRound = nil
            held = nil
            switch await write(plan.file, read: output, door: door, address: doorAddress) {
            case .written: break
            case .changed:
                said.append("The door's access file changed after this round read it: the next round reads it again.")
                return
            case .refused:
                said.append("The door refused the new access file, or SSH did not answer. Nothing was recorded.")
                return
            case .uncompared:
                said.append("The door's access file names two or more owner keys, and the door did not say that it compares a write with its read: nothing was written.")
                return
            }
        }
        // the door's file holds what this view gives (API 1.234), unless the plan left an agent's grants out
        if plan.leftOut.isEmpty, let mark = hubDoor?.mark { held = mark }
        var recorded = Self.recorded(hub: hub, database: database)
        for change in DoorAccess.changes(wanted: plan.holdings, recorded: recorded) {
            do {
                try await ServerGrantClient().grant(hub: hub, database: database, client: store.installation, agent: change.agent,
                                                    server: change.server, level: change.level)
                recorded[change.agent, default: [:]][change.server] = change.level
                if recorded[change.agent]?.isEmpty == true { recorded[change.agent] = nil }
            } catch {
                said.append("The hub did not record \(change.server) for \(change.agent): \(Self.words(error))")
            }
        }
        Self.keep(recorded, hub: hub, database: database)
        if said.isEmpty && !placing { lastRound = (key, now, plan.leftOut.isEmpty) }
    }

    /// **The agent that holds the fleet's own servers** (API 1.210; the owner, 17 November 2026): the hub's view and
    /// this round's Operators give a candidate (`DoorAccess.fleetCandidate`). One that is no Operator, the agent that
    /// the manager named or the manager itself, holds them only when the server at its address, a device of this Mac's
    /// own Tailscale, says that this one agent runs alone there, as an operator box says it. A server that did not
    /// answer leaves the holder as the door's file has it. Nothing of it shows on a page.
    private func fleetHolder(_ view: DoorAccess.HubDoor?, devices: [DoorAccess.Device],
                             operators: [String: DoorAccess.Operator?], said: inout [String]) async -> DoorAccess.FleetHolder {
        switch DoorAccess.fleetCandidate(hub: view, devices: devices, operators: operators) {
        case .keep: return .keep
        case .nobody: return .nobody
        case .agent(let found): return .agent(found)
        case .box(let agent, let address):
            guard let box = devices.first(where: { $0.address == address && !$0.tags.contains(DoorAccess.doorTag) }) else {
                return .nobody          // the hub names a server that this Mac's Tailscale does not show
            }
            guard let read = DoorAccess.boxRead(await ssh(box, address: address, DoorAccess.boxProgram)?.output) else {
                said.append("\(box.name), the server of the agent for the fleet's own servers, did not answer over SSH.")
                return .keep
            }
            let found = read.map { DoorAccess.Operator(box: $0, address: address) }
            guard let found, view?.name(of: found) == agent else {
                Self.log.notice("\(box.name, privacy: .public) does not hold the one agent \(agent, privacy: .public) alone: it holds none of the fleet's own servers.")
                return .nobody
            }
            // the OS user that the server answered, which the door's file pins on the agent's entry
            return .agent(DoorAccess.Operator(agent: agent, address: address, user: found.user))
        }
    }

    /// The door's parts on a business's servers, one step a round (`DoorHosts.next`): the door's check of a server
    /// that got them (test 1, as code), or the install of the next one, the canary first and the others after the
    /// manager's `door_rollout`. A failure stops it at that server until a new build of the app or a new release of the
    /// door, with no clock, and the hub hears of each outcome; then that server's check runs again. A check that makes
    /// no step (it stops at its first connection, gives no answer, or the door's file does not hold the server) sets no
    /// stop: from the third round in a row the hub hears why, as `unchecked`, once for each cause (API 1.241). A server
    /// that does not answer, or runs a release that the install does not cover, is passed over for an hour; the canary
    /// is waited for.
    /// True while a server is between its install and its check, so that the next round runs in full.
    @discardableResult
    private func placeParts(_ store: FleetStore, view: DoorAccess.HubDoor, current: [String: Any], facts: DoorAccess.Facts,
                            devices: [DoorAccess.Device], door: DoorAccess.Device, doorAddress: String, database: String,
                            said: inout [String]) async -> Bool {
        guard let rollout = view.rollout,
              let fleet = try? await HubClient().servers(hub: hub, database: database).servers.map(\.name) else { return false }
        var state = DoorHosts.State.read(hub: hub, database: database)
        defer { state.save(hub: hub, database: database) }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        // nil when the door's revision was not read: such a read ends no stop (DoorHosts.State.stopEnds)
        func revision() async -> String? {
            DoorHosts.revision(await ssh(door, address: doorAddress, DoorHosts.revisionProgram)?.output)
        }
        @discardableResult
        func report(_ host: String, _ outcome: String, _ words: String) async -> Bool {
            do {
                try await DoorSetupClient().hostReport(hub: hub, database: database, client: store.installation, host: host,
                                                       state: outcome, said: words)
                return true
            } catch {
                said.append("The hub did not take the word about \(host): \(Self.words(error))")
                return false
            }
        }
        let now = Date()
        skipped = skipped.filter { now.timeIntervalSince($0.value) < 3600 }
        // the fleet's own servers come after every business's server (API 1.210), with the mark of a machine of the
        // fleet; one whose parts lack that mark has not answered, so it gets its install again
        var fleetServers = DoorAccess.fleetServers(access: current, devices: devices, hub: view)
        // only when the door's own release knows the mark: an older install script would stop at the option
        if !fleetServers.isEmpty, !probes.fleetInstall {
            probes.fleetInstall = await ssh(door, address: doorAddress, DoorAccess.fleetProbe)?.output.contains("fleet=yes") == true
        }
        if !probes.fleetInstall { fleetServers = [] }
        let order = DoorHosts.order(access: current, devices: devices, fleet: Set(fleet), heldOut: view.heldOut,
                                    fleetServers: fleetServers)
        let unmarked = Set(fleetServers.filter { facts.hosts[$0]?.fleet == false })
        // such a server can have a state from an earlier install without the mark: it starts again
        for name in unmarked where state.hosts[name] != nil { state.hosts[name] = nil }
        // a host with no second sshd running leaves the door's file this round, so a canary whose install stopped
        // stays the canary (7 November 2026: the next host became one, because the stopped install had made its key)
        let inFile = Set((current["hosts"] as? [String: Any] ?? [:]).keys).subtracting(facts.bare).subtracting(unmarked)
        if let stop = state.stop {
            let running = await revision()
            guard state.stopEnds(build: build, door: running) else {
                said.append("The door's parts go on no further server: \(stop.host): \(stop.reason)")
                return false
            }
            // a new build of the app or release of the door: that server's check runs again while the door's file holds
            // it, else its install (API 1.241)
            state.clearStop(holds: inFile)
        }
        switch DoorHosts.next(order: order, state: state, inFile: inFile,
                              answered: Set(facts.hosts.keys).subtracting(unmarked), rollout: rollout,
                              skipped: Set(skipped.keys)) {
        case .wait:
            // an installed server that the door's file does not hold makes no step either (API 1.241): the round after
            // its install is the normal one, and from the third the hub hears why, once for each cause
            if let host = order.first(where: { state.hosts[$0] == "installed" }), !inFile.contains(host) {
                let cause = DoorHosts.waitCause(host: host, bare: facts.bare, answered: Set(facts.hosts.keys))
                if let word = DoorHosts.noStep(host: host, cause: cause, state: &state) {
                    said.append("The door has not checked \(host) yet: \(word).")
                    if await report(host, "unchecked", word) { DoorHosts.reported(word, host: host, state: &state) }
                }
            }
            // only a server of the order: one that door_hold took out stays installed, and would hold every round in full
            return order.contains { state.hosts[$0] == "installed" }
        case .probe(let host):
            // only a door whose code takes --first gets it, so a door from before gives no refusal (API 1.241)
            if !probes.probeFirst {
                probes.probeFirst = await ssh(door, address: doorAddress, DoorAccess.firstProbe)?.output.contains("first=yes") == true
            }
            guard let program = DoorHosts.probeProgram(host: host, first: probes.probeFirst) else { return false }
            let started = Date()
            let answer = await ssh(door, address: doorAddress, program, always: true)
            guard let answer, let result = DoorHosts.probe(answer.output, host: host), result.stopped == nil else {
                // no step (API 1.241): the check stopped at its first connection, or gave no answer. The server stays
                // installed and is checked again each round; from the third round in a row the hub hears why as
                // unchecked, once for each cause, and no stop is set
                let cause = DoorHosts.noStepCause(answer.flatMap { DoorHosts.probe($0.output, host: host) },
                                                  status: answer?.status,
                                                  timedOut: Date().timeIntervalSince(started) >= DoorHosts.probeWait - 5)
                said.append("The door's check of \(host) made no step: \(cause).")
                if let word = DoorHosts.noStep(host: host, cause: cause, state: &state),
                   await report(host, "unchecked", word) {
                    DoorHosts.reported(word, host: host, state: &state)
                }
                return false
            }
            DoorHosts.stepped(host: host, state: &state)
            if result.passed {
                state.hosts[host] = "passed"
                Self.log.notice("\(host, privacy: .public) has the door's parts, and the door's check of it passed.")
                await report(host, "passed", "")
            } else {
                let reason = "the door's check failed: " + result.failed.joined(separator: ", ")
                // a revision that was not read is kept as "": the stop takes the first one that is read (stopEnds)
                state.stop = .init(host: host, reason: reason, app: build, door: await revision() ?? "")
                await report(host, "failed", reason)
            }
            return true
        case .install(let host):
            guard let device = devices.first(where: { $0.name == host }), let address = device.address else { return false }
            guard let read = await ssh(device, address: address, DoorHosts.releaseProgram),
                  let release = DoorHosts.release(read.output) else {
                skipped[host] = now
                said.append("\(host) did not answer this Mac's SSH as root: it gets the door's parts when it does.")
                return false
            }
            guard DoorHosts.covered.contains(release) else {
                skipped[host] = now
                said.append("\(host) runs \(release), a release that the door's install does not cover.")
                return false
            }
            guard let given = await ssh(door, address: doorAddress, DoorHosts.bundleProgram),
                  let bundle = DoorHosts.Bundle(output: given.output) else {
                said.append("The door gave no bundle of its parts for \(host).")
                return false
            }
            // a machine of the fleet says so itself before it becomes a host: the hub only proposed it
            let ofFleet = fleetServers.contains(host)
            if ofFleet {
                guard let word = await ssh(device, address: address, DoorAccess.fleetProgram),
                      word.output.contains("fleet-machine=yes") else {
                    skipped[host] = now
                    said.append("\(host) does not say that it is a server of this fleet: it gets no door parts.")
                    return false
                }
            }
            let mode = ofFleet || (DoorAccess.servers(access: current, devices: devices)[host]?.count ?? 0) > 1
                ? "rule-only" : "fix"
            guard let program = DoorHosts.installProgram(mode: mode, doorKey: bundle.doorKey, fleet: ofFleet) else {
                return false
            }
            let started = Date()
            let answer = await ssh(device, address: address, program, stdin: Data(bundle.tar.utf8))
            if let answer, answer.ok, answer.output.contains("host-key: ssh-ed25519 ") {
                state.hosts[host] = "installed"
                Self.log.notice("\(host, privacy: .public) has the door's parts now; the door checks it next.")
                await report(host, "installed", "")
            } else {
                // fixed words only: the server prints all of the install's output, and the hub quotes this reason in
                // the manager's [hub] line (DoorHosts.installStop)
                let reason = DoorHosts.installStop(status: answer?.status, output: answer?.output ?? "",
                                                   timedOut: Date().timeIntervalSince(started) >= DoorHosts.probeWait - 5)
                state.stop = .init(host: host, reason: reason, app: build, door: bundle.revision)
                await report(host, "failed", reason)
            }
            return true
        }
    }

    /// The door's own vault key, read over this Mac's SSH to the door that its Tailscale shows, pinned in the central
    /// vault under the name door with the owner's signed statement, as a fleet machine's key is pinned
    /// (`CentralVaultSection.trust`), when the hub reads the central vault and it holds another key there or none.
    private func pinDoor(_ store: FleetStore, view: DoorAccess.HubDoor, door: DoorAccess.Device, doorAddress: String,
                         database: String, said: inout [String]) async {
        guard view.vault_read == true else { return }
        guard let answer = await ssh(door, address: doorAddress, DoorAccess.recipientProgram),
              let recipient = DoorAccess.recipient(answer.output) else {
            said.append("The door's vault key could not be read over SSH.")
            return
        }
        guard view.needsPin(of: recipient) else { return }
        do {
            guard let reading = try await VaultClient().reading(hub: hub, database: database), let fleet = reading.fleetID,
                  reading.trusted(pin: CentralVaultPins.recipient(hub: hub, fleet: fleet)) != nil,
                  store.hub == hub, store.state?.db == database, let key = OwnerKeychain.key(fleet: fleet) else {
                throw DoorKeys.Stop("Founderizer has no current status of the central vault, or no owner key for this fleet.")
            }
            let statement = OwnerStatement.pin(fleet: fleet, machine: DoorAccess.holder, recipient: recipient)
            _ = try await VaultClient().pin(hub: hub, database: database, client: store.installation, statement: statement,
                                            signature: key.sign(statement))
            Self.log.notice("The door's vault key is pinned in the central vault, so the door gets the keys it holds.")
        } catch {
            said.append("The door's vault key was not pinned: \(Self.words(error))")
        }
    }

    /// Plan 13, item 4 (the coordinator, 6 November 2026: move the key that the hub holds, with no new key and no file
    /// choice): the hub's own GitHub App key goes to the door, and then the hub gets every GitHub token from the door.
    /// One step a round. First the key: read over this Mac's own SSH to the hub machine, proved with GitHub, given to
    /// the door as the GitHub App rows' Save gives one (`DoorKeys.putGitHubApp`, with the owner's grant that this Mac signs), and
    /// named in the door's file for each account that the App is installed on. The key is in memory for this call only.
    /// Then, once the door holds its sealed copy, the hub's two secrets, which the door makes and the hub keeps only
    /// when the door mints for every owner: the hub then removes its own copy. Gives the door's file with the key in it,
    /// when this round put the key there. A round that failed after the hub step tries again under the same reference
    /// (`DoorKeyReference`) until the door's file names the App, so a failed round leaves no second catalog entry. A
    /// hub that holds no App key and is not linked, as a hub put back from a backup, is linked to the door's App again
    /// (`DoorAccess.gitHubStep`).
    private func moveGitHub(_ store: FleetStore, view: DoorAccess.HubDoor, current: [String: Any], devices: [DoorAccess.Device],
                            door: DoorAccess.Device, doorAddress: String, database: String,
                            said: inout [String]) async -> [String: Any]? {
        // the hub's address on the private network, also where this Mac reaches it by its name in Tailscale
        let hubAddress = hub.host.map { host in
            devices.first { device in
                device.address.map { DoorAccess.names(host, device: device.name, address: $0) } ?? false
            }?.address ?? host
        }
        guard let step = DoorAccess.gitHubStep(view, current: current, hub: hubAddress, port: hub.port) else {
            if view.linked == false, !DoorAccess.gitHubApps(current).isEmpty,
               !DoorAccess.namesHub(current, hub: hubAddress, port: hub.port) {
                Self.log.notice("The hub is not linked to the door, and the door's file names another address or port for the hub: it is linked once the door's file names this one.")
            }
            return nil
        }
        guard case .link(let login, let appID) = step else {
            guard case .move(let app) = step else { return nil }
            guard let host = hub.host, let readProgram = DoorAccess.gitHubAppProgram(path: app.path) else {
                return nil
            }
            let listed = devices.first { $0.address == host }
            let device = listed ?? DoorAccess.Device(name: "hub", address: host, tags: [])
            guard let read = await ssh(device, address: host, readProgram, byName: listed != nil) else {
                said.append("The hub's GitHub App key could not be read over SSH.")
                return nil
            }
            guard let pem = DoorAccess.gitHubAppKey(output: read.output, appID: app.app_id) else {
                said.append("The hub's GitHub App file is not the one that the hub names.")
                return nil
            }
            do {
                let found = try await GitHubAppKey.app(appID: app.app_id, pem: pem)
                let owners = try await GitHubAppKey.installations(appID: app.app_id, pem: pem)
                let login = try await DoorKeys.putGitHubApp(pem, owner: found.owner.login, store: store,
                                                            reference: DoorKeyReference.take(hub: hub, database: database,
                                                                                             app: app.app_id))
                var file = current
                for owner in owners.isEmpty ? [found.owner.login] : owners {
                    file = DoorAccess.withGitHubApp(file, owner: owner, login: login, appID: app.app_id)
                }
                return file
            } catch {
                said.append("The hub's GitHub App key did not go to the door: \(Self.words(error))")
                return nil
            }
        }
        DoorKeyReference.done(hub: hub, database: database, app: appID)
        guard let program = DoorAccess.heldProgram(login: login),
              let answer = await ssh(door, address: doorAddress, program), answer.output.contains("held=yes") else {
            said.append("The door does not hold the GitHub App key yet: the hub links after it does.")
            return nil
        }
        guard let made = await ssh(door, address: doorAddress, DoorAccess.hubSecretsProgram),
              let object = try? JSONSerialization.jsonObject(with: Data(made.output.utf8)) as? [String: Any],
              let token = object["token"] as? String, let record = object["record"] as? String else {
            said.append("The door did not make the hub's two secrets.")
            return nil
        }
        do {
            try await DoorSetupClient().link(hub: hub, database: database, client: store.installation, token: token,
                                             record: record)
            Self.log.notice("The hub gets every GitHub token from the door now, and it holds no App key of its own.")
        } catch {
            said.append("The hub did not take the door's two secrets: \(Self.words(error))")
        }
        return nil
    }

    /// The owner saved a GitHub App's key, which the door now holds: the door's file names it for that owner. The write
    /// takes the model's turn (`activity`) once the door holds its copy, so it never runs inside a round.
    func addGitHubApp(owner: String, login: String, appID: String) async -> String? {
        guard let devices = await Self.tailnet(), let door = DoorAccess.door(in: devices), let address = door.address else {
            return String(l10n: "This Mac's Tailscale shows no door.")
        }
        guard let read = await ssh(door, address: address, DoorAccess.readProgram), let current = DoorAccess.file(read.output) else {
            return String(l10n: "The door's access file could not be read over SSH.")
        }
        // The successor of a key that works: the file names it only once the door holds its copy, so that the door
        // makes tokens with the old key until then. The copy comes at the door's next minute, so this asks up to 36
        // times, 5 seconds apart; a door that does not answer ends it at once. A save after that goes to the same
        // entry again (`GitHubAppKey.place`).
        if DoorAccess.namesOtherKey(current, appID: appID, login: login) {
            let notYet = String(l10n: "The door did not get the App. Try again.")
            guard let program = DoorAccess.heldProgram(login: login) else { return notYet }
            var holds = false
            for attempt in 1...36 {
                guard let answer = await ssh(door, address: address, program) else { return notYet }
                holds = answer.output.contains("held=yes")
                if holds { break }
                if attempt < 36 {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return notYet }
                }
            }
            guard holds else { return notYet }
        }
        let refused = String(l10n: "The door did not take its new access file.")
        guard await begin(.outsideWrite) else { return refused }
        defer { end() }
        // A round can have written the file before this turn: the write starts from the file of now, not from the read
        // of before, which would put back what that round took out.
        guard let again = await ssh(door, address: address, DoorAccess.readProgram), DoorAccess.file(again.output) != nil else {
            return String(l10n: "The door's access file could not be read over SSH.")
        }
        // Only while the file is the one of the read that it was made from (E2): a round of another Mac of the owner
        // after that read is not lost, and this Save reads the file again and writes again, a few times, since no
        // round writes it for him. No round of this Mac runs meanwhile (`activity`), so none writes its plan over this
        // file, which would name the old key again while the owner read that the door had the new one.
        let written = await DoorAccess.pressedWrite(
            first: again.output,
            make: { DoorAccess.withGitHubApp($0, owner: owner, login: login, appID: appID) },
            again: { await self.ssh(door, address: address, DoorAccess.readProgram)?.output },
            write: { file, output in await self.write(file, read: output, door: door, address: address) })
        guard written == .written else { return refused }
        lastRound = nil
        held = nil      // the file changed after the round that vouched for it (API 1.234)
        return nil
    }

    /// **One write of the door's file, made from the read whose output was `read`** (the design of two equal Macs, E2):
    /// on a door whose `access` takes `--was` (`DoorAccess.wasProbe`, asked until one says so), the door writes it only
    /// while its file is the one of that read, so a write of another Mac of the owner after that read is not lost
    /// (`changed`). A door from before writes it as before, unless that read named two or more owner keys
    /// (`uncompared`: nothing is sent). An ask that got no answer sends nothing (`refused`). Any other refusal asks the
    /// door again at the next write: a door put back to an older release takes no `--was`.
    private func write(_ file: Data, read: String, door: DoorAccess.Device, address: String) async -> DoorAccess.Written {
        adoptProbes(door, address: address)
        if !probes.probeWas {
            // a cut or empty read is no answer, never "no --was" (DoorAccess.wasRead)
            guard let said = DoorAccess.wasRead(await ssh(door, address: address, DoorAccess.wasProbe)?.output) else {
                return .refused
            }
            probes.probeWas = said
        }
        let was = probes.probeWas
        guard let program = DoorAccess.writeProgram(read: read, was: was) else { return .uncompared }
        let answer = await ssh(door, address: address, program, stdin: file)
        if answer?.ok == true { return .written }
        if was, answer?.output.contains(DoorAccess.wasRefused) == true { return .changed }
        probes.probeWas = false
        return .refused
    }

    /// The door's device on this Mac's own Tailscale, or nil.
    static func door() async -> DoorAccess.Device? {
        guard let devices = await tailnet() else { return nil }
        return DoorAccess.door(in: devices)
    }

    /// This Mac's own Tailscale: every device, or nil when it does not answer, and in an isolated build.
    private static func tailnet() async -> [DoorAccess.Device]? {
        guard !AppFolders.build.isolated, let status = await MacNetwork.status() else { return nil }
        let devices = DoorAccess.devices(status: status)
        return devices.isEmpty ? nil : devices
    }

    /// One program as root on a device, over this Mac's own SSH, at the address that this Mac's Tailscale gives it.
    /// A connection that the app keeps for that machine gives its user, port and key; else root with the key files of
    /// the owner's `~/.ssh/config` and one key of the app's kept root connections (`DoorAccess.LoginKeys`), at the port
    /// that the owner's `~/.ssh/config` names for that device, else 22 (`DoorAccess.configured`; `byName` is false for
    /// a device that this Mac's Tailscale did not name). A host key this Mac does not know stops it
    /// (StrictHostKeyChecking=yes). A device that refused the login gets no try for an hour, or until its line in the
    /// fingerprint changes (`DoorAccess.Refusals`). nil when SSH did not answer.
    private func ssh(_ device: DoorAccess.Device, address: String, _ program: String, stdin: Data? = nil,
                     always: Bool = false, byName: Bool = true) async -> LocalShell.Answer? {
        guard !DoorAccess.Refusals.read(hub: hub).waits(device, now: Date()) else { return nil }
        let kept = InstallTargets.target(machine: device.name, hub: hub)
        // a device with no kept connection: the port and root's key that ~/.ssh/config gives that device, and one key
        // a try: that key first, then the keys that this Mac already uses for root, besides ~/.ssh/config's own
        let configured = kept == nil ? await DoorAccess.configured(device, address: address, byName: byName) : nil
        let extra = kept == nil ? DoorAccess.LoginKeys.read(hub: hub).key(
            for: device, candidates: DoorAccess.LoginKeys.candidates(configured: configured?.key,
                                                                     kept: InstallTargets.rootKeys(hub: hub))) : nil
        // a kept connection with the app's own key gets the gate of its app mode first (`SSHRun`); a device with none
        // is the owner's own, with today's arguments
        let reached = kept.flatMap { DoorAccess.sshTarget(kept: $0, address: address) }
        guard let arguments = DoorAccess.sshArguments(kept: kept, address: address, program: program, key: extra,
                                                      port: configured?.port ?? 22),
              let answer = try? await SSHRun.run(arguments, to: reached, stdin: stdin, timeout: 120) else { return nil }
        let refused = DoorAccess.loginRefused(status: answer.status, output: answer.output)
        if refused, let extra {
            var keys = DoorAccess.LoginKeys.read(hub: hub)
            keys.refused(device, key: extra)
            keys.save(hub: hub)
        }
        var refusals = DoorAccess.Refusals.read(hub: hub)     // read again: another call may have noted one meanwhile
        if refused || refusals.at[DoorAccess.line(device)] != nil {
            refusals.note(device, refused: refused, now: Date())
            refusals.save(hub: hub)
        }
        if refused {
            Self.log.notice("\(device.name, privacy: .public) refused this Mac's SSH login: no try for an hour, or until it changes.")
        }
        return answer.ok || stdin != nil || always ? answer : nil
    }

    /// What decides whether a round must read the servers again: the devices of the private network with their
    /// addresses and tags, which give the servers and the operator boxes.
    private static func fingerprint(_ devices: [DoorAccess.Device], database: String) -> String {
        ([database] + devices.map(DoorAccess.line)).joined(separator: "\n")
    }

    // MARK: what the hub recorded

    private static func name(_ hub: URL, _ database: String) -> String { "doorHoldings|\(hub.absoluteString)|\(database)" }

    static func recorded(hub: URL, database: String, in defaults: UserDefaults = AppDefaults.store) -> [String: [String: String]] {
        defaults.dictionary(forKey: name(hub, database)) as? [String: [String: String]] ?? [:]
    }

    static func keep(_ holdings: [String: [String: String]], hub: URL, database: String, in defaults: UserDefaults = AppDefaults.store) {
        defaults.set(holdings, forKey: name(hub, database))
    }

    private static func words(_ error: Error) -> String {
        HubError.said(error) ?? (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}

/// **The line of the tasks that wait for a model's one turn** (`DoorSyncModel.activity`, `CentralVaultModel.activity`):
/// each waits here in the order that it came, until the model gives its turn back (`wakeNext`), its own task is
/// cancelled, or an optional poll interval elapses so a change in `still` (such as a hub switch) leaves the line
/// without waiting for the running turn to finish. The model keeps what runs; this keeps only who waits.
@MainActor final class ModelTurns {
    private var waiting: [(id: UInt64, wake: CheckedContinuation<Void, Never>)] = []
    private var count: UInt64 = 0

    /// Waits until `busy()` is false and then runs `take()`. Returns false if cancelled or `still()` becomes false,
    /// passing the wake to the next waiter when the turn was already free.
    func begin(whileBusy busy: () -> Bool, still: () -> Bool = { true },
               checkEvery: Duration? = nil, take: () -> Void) async -> Bool {
        while busy() {
            guard !Task.isCancelled, still() else { return false }
            await wait(timeout: checkEvery)
        }
        guard !Task.isCancelled, still() else { wakeNext(); return false }
        take()
        return true
    }

    /// Until `wakeNext` wakes this task, the task is cancelled, or `timeout` elapses. The caller looks at the model's
    /// turn again after it.
    func wait(timeout: Duration? = nil) async {
        count += 1
        let id = count
        let timer = timeout.map { limit in
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: limit)
                self?.wake(id)
            }
        }
        defer { timer?.cancel() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (wake: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { wake.resume() } else { waiting.append((id, wake)) }
            }
        } onCancel: {
            Task { @MainActor in self.wake(id) }
        }
    }

    /// The first task that waits goes on.
    func wakeNext() {
        if !waiting.isEmpty { waiting.removeFirst().wake.resume() }
    }

    /// How many tasks wait (a test reads it).
    var waiters: Int { waiting.count }

    private func wake(_ id: UInt64) {
        if let index = waiting.firstIndex(where: { $0.id == id }) { waiting.remove(at: index).wake.resume() }
    }
}
