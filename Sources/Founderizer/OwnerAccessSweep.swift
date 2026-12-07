import FleetCore
import Foundation
import Observation
import os

/// **The owner's access key on the fleet's servers, put there by itself** (`OwnerAccessKey`; the owner's yes of 10
/// November 2026, for a Mac that is lost; no copy holds the key since Q-R01). The key's public half must be a line of
/// root's `authorized_keys` on each Linux server before the Mac is lost, so this Mac puts it there over the SSH
/// connection that it already has to each of them: on the server that it installs at once (`install`), and on each
/// other Linux server and the hub's own at a pass of `OwnerSigningCoordinator` (`sweep`): when the hub's list of servers
/// changes, at the app's start, on Connect and once an hour, never on the window's poll. Nothing of it is on a page. A
/// server that this Mac cannot reach as root is tried again after ten minutes, six times at most (`VaultTries`), and
/// then at the next start of the app. A Mac that joined as a server gets none: its agents run as a person's own user.
///
/// **Each key that a copy of an older app can hold is rotated once, by itself** (`OwnerAccessRenewal`, R01): a pass runs
/// the rotation first, over every server of the same list, and then puts the active key's line where it is not yet.
/// The install's program holds the lock of root's keys and puts no retired key back (`OwnerAccess.installGuarded`).
@MainActor
enum OwnerAccessModel {
    private static let keptKey = "ownerAccessInPlace"
    /// The name of the rotation's tries among the servers' (a server's name is `OwnerAccessMarks.name`, the hub's
    /// address first).
    static let renewalTries = "rotation of the owner access key"
    private static let log = Logger(subsystem: "com.founderizer.app", category: "owner-access")

    /// One pass over the hub's Linux servers and its own: the rotation of a key that an older copy can hold
    /// (`renew`), then each server that has not got this fleet's line yet, and whose try is due, gets it. Returns the
    /// tries after the pass, by `OwnerAccessMarks.name`, so a new server with the name of a removed one has tries of its
    /// own, and the rotation's by `renewalTries`; or nil when it did not run (the reading was not fresh, or a read of
    /// the hub failed, or the window went to another hub during the pass, whose tries these are not). It keeps the tries
    /// only of the servers of this pass's list that still lack their line: a try of a server that went, or whose line
    /// another pass put in place, sets no retry.
    static func sweep(store: FleetStore, hub: URL, tries: [String: VaultTries]) async -> [String: VaultTries]? {
        guard store.hub == hub, store.isFresh, let database = store.state?.db else { return nil }
        let reading: VaultReading?          // nil: a hub with no vault (404), which a read that failed is not
        do { reading = try await VaultClient().reading(hub: hub, database: database) } catch { return nil }
        guard let reading, let fleet = reading.fleetID,
              reading.trusted(pin: CentralVaultPins.recipient(hub: hub, fleet: fleet)) != nil else { return [:] }
        guard let list = try? await HubClient().servers(hub: hub, database: database) else { return nil }
        guard (try? kept(fleet: fleet)) != nil else { return [:] }
        var owed: [String: VaultTries] = [:]
        let now = Date().timeIntervalSince1970
        let records = records(hub: hub, database: database)
        let servers = list.servers.filter { $0.hub || $0.kind == "linux" }
        // The rotation first, so that a key that a copy can hold goes onto no server that lacks its line: once a
        // rotation started, the round below puts the new key's line.
        owed[renewalTries] = tries[renewalTries]
        if tries[renewalTries].map({ $0.isDue(at: now) }) ?? true, store.hub == hub, store.state?.db == database {
            owed[renewalTries] = await renew(fleet: fleet, servers: servers, hub: hub, records: records,
                                             tries: tries[renewalTries], now: now)
        }
        guard let key = try? kept(fleet: fleet) else { return store.hub == hub ? owed : nil }
        for server in servers {
            let mark = OwnerAccessMarks.name(server.name, address: server.address, hub: hub)
            let step = marks().step(server.name, address: server.address, hub: hub, fingerprint: key.fingerprint)
            guard step != .inPlace else { continue }
            owed[mark] = tries[mark]
            guard tries[mark].map({ $0.isDue(at: now) }) ?? true, store.hub == hub, store.state?.db == database else { continue }
            do {
                let target = try await connection(to: server, hub: hub, records: records)
                let answer = try await SSHRun.run(CentralVaultRemote.arguments(
                    target: target, program: OwnerAccess.installGuarded(key)), to: target, timeout: 60)
                guard OwnerAccess.isInPlace(answer.output) else { throw NotInPlace() }
                keep(key.fingerprint, for: server, hub: hub)
                owed[mark] = nil
            } catch {
                owed[mark] = step.failed(after: tries[mark], at: now, reason: String(describing: error))
            }
        }
        return store.hub == hub ? owed : nil
    }

    /// The program ran on the server, and its output does not say that the line is in the file.
    private struct NotInPlace: Error {}

    /// The fleet's key (`OwnerAccessKeychain.kept`): a key that it makes now is one that no copy holds, so no rotation
    /// follows it (`OwnerAccessRenewal.keepClean`).
    static func kept(fleet: String) throws -> OwnerAccessKey {
        try OwnerAccessKeychain.kept(fleet: fleet, made: { OwnerAccessRenewal.keepClean($0.fingerprint, fleet: fleet) })
    }

    /// **One pass of the rotation for the fleet** (`OwnerAccessRenewal.pass`) over the servers of this round, each
    /// reached as the round reaches it (`connection`): nil when it had nothing to do or ended, else the tries after this
    /// one, so that the job comes back (`OwnerSigningTriggers.retry`): ten minutes later, six times in a row at most, and
    /// then at the next start of the app.
    private static func renew(fleet: String, servers: [ServerEntry], hub: URL, records: ServerRecords,
                              tries: VaultTries?, now: Double) async -> VaultTries? {
        let byName = Dictionary(servers.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let outcome = await OwnerAccessRenewal.pass(
            fleet: fleet, servers: servers.map(\.name), clean: OwnerAccessRenewal.clean(fleet: fleet),
            keepClean: { OwnerAccessRenewal.keepClean($0, fleet: fleet) },
            target: { name in try await OwnerAccessModel.connection(named: name, in: byName, hub: hub, records: records) },
            rotate: { hosts, unreached, next in
                try await OwnerAccess.rotateOwnerAccess(fleet: fleet, hosts: hosts, unreached: unreached, newKey: next)
            })
        let reason: String
        switch outcome {
        case .clean:
            return nil
        case .rotated(let rotation) where rotation.ok:
            log.notice("the access key \(rotation.retiredFingerprint, privacy: .public) went from each server")
            return nil
        case .rotated(let rotation):
            reason = "the rotation to \(rotation.activeFingerprint) is open on: "
                + rotation.failedHosts.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
        case .unreached(let missed):
            reason = "no server of the fleet was reached for the rotation: "
                + missed.sorted { $0.key < $1.key }.map { "\($0.key) (\($0.value))" }.joined(separator: ", ")
        case .notNow(let why), .stopped(let why):
            reason = why
        }
        log.notice("\(reason, privacy: .public)")
        return VaultTries.failed(after: tries, at: now, reason: reason)
    }

    static func install(on machine: String, hub: URL, store: FleetStore) async {
        guard store.hub == hub, store.isFresh, let database = store.state?.db,
              let reading = try? await VaultClient().reading(hub: hub, database: database),
              let fleet = reading.fleetID, reading.trusted(pin: CentralVaultPins.recipient(hub: hub, fleet: fleet)) != nil,
              let list = try? await HubClient().servers(hub: hub, database: database),
              let server = list.servers.first(where: { $0.name == machine && ($0.hub || $0.kind == "linux") }),
              let first = try? kept(fleet: fleet),
              marks().step(machine, address: server.address, hub: hub, fingerprint: first.fingerprint) != .inPlace,
              let target = try? await connection(to: server, hub: hub, records: records(hub: hub, database: database)),
              store.hub == hub, store.state?.db == database,
              // The active key again, after the wait for the connection and right before the SSH: a rotation that ended
              // in that wait, over a list from before this server joined, retired the key read above, and its line here
              // would be one that no later pass takes out (the second reader's L1 of round 3).
              let key = try? kept(fleet: fleet),
              marks().step(machine, address: server.address, hub: hub, fingerprint: key.fingerprint) != .inPlace
        else { return }
        let answer = try? await SSHRun.run(CentralVaultRemote.arguments(target: target, program: OwnerAccess.installGuarded(key)),
                                           to: target, timeout: 60)
        if let answer, OwnerAccess.isInPlace(answer.output), store.hub == hub, store.state?.db == database {
            keep(key.fingerprint, for: server, hub: hub)
        }
    }

    /// One round's reads of the fleet's records of its servers (`ServerRecords`): the list of machines, and the
    /// hub's record of its own server.
    static func records(hub: URL, database: String) -> ServerRecords {
        ServerRecords(machines: { try? await HubClient().machines(hub: hub, database: database).machines },
                      own: { try await HubClient().ownServer(hub: hub, database: database) })
    }

    /// **The connection to one server for a step of this file**, or why there is none (`ServerRecords.Unreached`):
    /// the one that this Mac keeps from an install, else the fleet's own record of the server. That record is in the
    /// list of machines for a server that an agent runs on, and in the hub's record of its own server for a hub's
    /// server with no agent (`ServerRecords`, with the rule of this Mac's key).
    ///
    /// **Only at an address that this Mac's own Tailscale names as that server** (`MacNetwork.device(of:)`), as the
    /// vault's trust step: the address can come from the hub's record, and each step here runs as root and reads its
    /// answer back (the owner's access line is "in place", a hardening step "holds"). Until 22 November 2026 a record
    /// that named another machine's address put the owner's line, and the record of it, there. A Linux server lets SSH
    /// in on its Tailscale address only (`hubsetup.py firewall`), so a server that answers anywhere else is not reached.
    /// `device`: the device of this Mac's Tailscale that a host is, which only a test gives.
    static func connection(to server: ServerEntry, hub: URL, records: ServerRecords,
                           device: (String) async -> String? = { await MacNetwork.device(of: $0) }) async throws -> InstallTarget {
        let target = try await records.connection(to: server, kept: InstallTargets.target(machine: server.name, hub: hub))
        guard await device(target.host) == server.name else { throw NotThatServer() }
        return target
    }

    /// The connection to the server of this name in a round's list (`connection(to:)`), for the rotation.
    private static func connection(named name: String, in servers: [String: ServerEntry], hub: URL,
                                   records: ServerRecords) async throws -> InstallTarget {
        guard let server = servers[name] else { throw NotThatServer() }
        return try await connection(to: server, hub: hub, records: records)
    }

    /// This Mac's Tailscale does not name the connection's address as the server: no step ran there.
    private struct NotThatServer: Error, CustomStringConvertible {
        var description: String { "this Mac's Tailscale does not name the connection's address as this server" }
    }

    /// **How this Mac reaches the hub's own server for its key registration** (`ServerRecords.target`, `OwnerKeyModel`):
    /// the connection that it keeps for it from its install, else the fleet's own record of the server, which the caller
    /// gives. The registration reads the proof file as the file's own user (`OwnerMacKeyRegistration`), so a record's
    /// user other than root is a connection here (`rootOnly` false), which no root step takes.
    static func target(_ server: ServerEntry, hub: URL, record: MachineReach?) -> InstallTarget? {
        ServerRecords.target(server, kept: InstallTargets.target(machine: server.name, hub: hub), record: record,
                             rootOnly: false)
    }

    /// The fingerprint of the key whose line this Mac put on each server, by the hub's address, the server's name and
    /// its private address (`OwnerAccessMarks`).
    static func marks(defaults: UserDefaults = AppDefaults.store) -> OwnerAccessMarks {
        OwnerAccessMarks((defaults.dictionary(forKey: keptKey) as? [String: String]) ?? [:])
    }

    static func keep(_ fingerprint: String, for server: ServerEntry, hub: URL, defaults: UserDefaults = AppDefaults.store) {
        var marks = Self.marks(defaults: defaults)
        marks.keep(fingerprint, for: server.name, address: server.address, hub: hub)
        defaults.set(marks.all, forKey: keptKey)
    }
}

/// A setup or capability save takes two eligible reports, at least five minutes apart, and can start one step.
@MainActor
final class BrowserProvisioning {
    private var pending: Task<Void, Never>?
    private var runID = 0
    private var activeDigest: String?
    private var unreached: VaultTries?
    private static let log = Logger(subsystem: "com.founderizer.app", category: "server-hardening")

    struct Intent {
        let agent: String
        let enabled: Bool

        func matches(_ server: ServerEntry, in state: HubState) -> Bool {
            guard server.agents.contains(agent), let row = state.agents.first(where: { $0.name == agent }) else { return false }
            return enabled == (row.can.contains("browser") && row.can.contains("shell"))
        }
    }

    /// One pass from `OwnerSigningCoordinator`: checks each joined Linux worker server and starts provisioning or
    /// removal where its browser state differs from `team.json` (for example after a `change_team` Browser toggle or
    /// the Linux default sweep). An in-flight wait for the same work digest stays undisturbed.
    static func sweep(store: FleetStore, hub: URL, database: String) async -> OwnerSigningPass {
        guard !AppFolders.build.isolated, store.hub == hub, store.isFresh, store.state?.db == database else { return .notRun }
        guard let list = try? await HubClient().servers(hub: hub, database: database),
              store.hub == hub, store.isFresh, let state = store.state, state.db == database else { return .notRun }
        for server in list.servers where server.kind == "linux" && server.joined && !server.hub {
            guard let digest = ServerBrowser.work(for: server, agents: state.agents, tasks: state.windowTasks,
                                                  join: list.join, at: list.time)?.digest else { continue }
            apply(on: server.name, store: store, hub: hub, database: database, digest: digest)
        }
        return .ran(retry: nil)
    }

    static func apply(on machine: String, store: FleetStore, hub: URL, database: String, intent: Intent? = nil,
                      digest: String? = nil) {
        guard !AppFolders.build.isolated, !Task.isCancelled, store.hub == hub, store.state?.db == database else { return }
        let model = store.pageModel("browserProvision " + machine) { BrowserProvisioning() }
        if intent == nil, let digest, model.pending != nil, model.activeDigest == digest { return }
        model.pending?.cancel()
        model.runID += 1
        let id = model.runID
        model.activeDigest = digest
        let task = Task {
            defer {
                if model.runID == id {
                    model.pending = nil
                    model.activeDigest = nil
                }
            }
            await model.check(machine: machine, store: store, hub: hub, database: database, intent: intent)
        }
        model.pending = task
        // This changes on every switch, including one away from this fleet and back during the wait.
        _ = withObservationTracking { store.filesGeneration } onChange: {
            Task { @MainActor in
                if model.runID == id {
                    model.pending = nil
                    model.activeDigest = nil
                }
                task.cancel()
            }
        }
    }

    private func check(machine: String, store: FleetStore, hub: URL, database: String, intent: Intent?) async {
        func sample() async -> (server: ServerEntry, list: ServerList)? {
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database,
                  let list = try? await HubClient().servers(hub: hub, database: database), !Task.isCancelled,
                  store.isFresh, store.hub == hub, let state = store.state, state.db == database,
                  let server = list.servers.first(where: { $0.name == machine }),
                  server.kind == "linux", server.joined, !server.hub else { return nil }
            return (server, list)
        }

        // A closure, not a local function: the SSH step's own check calls it from a @Sendable closure.
        let work: @MainActor @Sendable (ServerEntry, ServerList, HubState?) -> ServerBrowser.Work? = { server, list, state in
            guard !Task.isCancelled, store.hub == hub, store.isFresh, store.state?.db == database,
                  let state, state.db == database, intent?.matches(server, in: state) != false else { return nil }
            // its working tasks alone: every open task is in the window
            return ServerBrowser.work(for: server, agents: state.agents, tasks: state.windowTasks, join: list.join, at: list.time)
        }

        guard var first = await sample() else { return }
        let address = first.server.address
        // An install can finish inside the join grace. Wait until a report can count, then read the first one.
        if let join = first.list.join, join.server == machine {
            let remaining = join.created + ServerHardening.joinGrace - first.list.time
            if remaining > 0 {
                guard remaining <= ServerHardening.joinGrace else { return }
                do { try await Task.sleep(for: .seconds(remaining + 1)) } catch { return }
                guard let afterJoin = await sample(), afterJoin.server.address == address else { return }
                first = afterJoin
            }
        }
        // The save receipt can arrive before the window applies the new capabilities.
        var firstState = store.state
        if let intent, let shown = firstState, !intent.matches(first.server, in: shown) {
            firstState = try? await HubClient().state(at: hub)
        }
        let name = "\(hub.absoluteString) \(machine) \(address ?? "")"
        guard let initial = work(first.server, first.list, firstState) else { return }
        guard let digest = initial.digest, let reported = first.server.reading?.reported_at else {
            var all = AppDefaults.store.dictionary(forKey: "serverBrowser") as? [String: Data] ?? [:]
            if all.removeValue(forKey: name) != nil { AppDefaults.store.set(all, forKey: "serverBrowser") }
            unreached = nil
            return
        }
        activeDigest = digest
        do { try await Task.sleep(for: .seconds(300)) } catch { return }
        guard let next = await sample(), next.server.address == address,
              let nextReport = next.server.reading?.reported_at, nextReport > reported,
              let step = work(next.server, next.list, store.state), step.digest == digest else { return }
        let server = next.server
        let defaults = AppDefaults.store
        let kept = (defaults.dictionary(forKey: "serverBrowser") as? [String: Data])?[name]
        var memory = ServerBrowser.Memory.kept(kept), tries = unreached
        let records = OwnerAccessModel.records(hub: hub, database: database)
        let turn = await ServerBrowser.turn(step, memory: &memory, unreached: &tries, seenBefore: true,
            now: Date().timeIntervalSince1970, connection: {
                try await OwnerAccessModel.connection(to: server, hub: hub, records: records)
            }, run: { target, program in
                guard await MainActor.run(body: { work(next.server, next.list, store.state)?.digest == digest }) else {
                    throw CancellationError()
                }
                return try await SSHRun.run(CentralVaultRemote.arguments(target: target, program: program),
                                            to: target, timeout: 120).output
            })
        guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return }
        unreached = tries
        if memory != ServerBrowser.Memory.kept(kept) {
            var all = defaults.dictionary(forKey: "serverBrowser") as? [String: Data] ?? [:]
            all[name] = try? JSONEncoder().encode(memory)
            defaults.set(all, forKey: "serverBrowser")
        }
        for line in turn.lines { Self.log.notice("\(server.name, privacy: .public): browser: \(line, privacy: .public)") }
    }
}
