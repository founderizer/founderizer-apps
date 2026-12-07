import FleetCore
import Foundation
import os

/// Keep in-flight submissions per hub so that Start again can cancel them.
@MainActor
final class ServerMadeSubmissions {
    private var models: [URL: ServerMadeModel] = [:]

    func forHub(_ hub: URL) -> ServerMadeModel {
        if let model = models[hub] { return model }
        let model = ServerMadeModel(hub: hub)
        models[hub] = model
        return model
    }

    func forget(_ hub: URL) {
        models.removeValue(forKey: hub)?.stop()
    }
}

/// A provisioning action signs its receipt on the device that owns the key. The hub stores the signed receipt.
/// Connecting or completing an install also submits outstanding receipts from this device, and so do a change of the
/// hub's servers and the hourly pass (`OwnerSigningCoordinator`): a round that waits is tried again ten minutes later.
@MainActor
final class ServerMadeModel {
    /// What the hub says of its fleet (`VaultReading`): the fleet's id, and the machine of the hub.
    struct Said {
        var fleet: String?
        var machine: String?
    }

    let hub: URL
    private let key: @Sendable (String) -> (any OwnerKey)?
    private let said: @MainActor (FleetStore) async -> Said
    private var completed: Set<String> = []
    /// The last round waits for something of the moment (`ServerMade.Outcome.waits`).
    private var waits = false
    private var requestedAgain = false
    private var work: Task<Void, Never>?
    /// Servers of this run were signed and kept on this Mac since the last round began (`keepFresh`): the next round
    /// sends them, also after a round that did all that it had.
    private var keptFresh = false
    private var logged: String?
    /// The app forgot this fleet: no round runs, and one that ran writes nothing more.
    private(set) var stopped = false

    private static let log = Logger(subsystem: "com.founderizer.app", category: "server-made")

    /// `key`, `said`: for a test.
    init(hub: URL, key: @escaping @Sendable (String) -> (any OwnerKey)? = { OwnerKeychain.key(fleet: $0) },
         said: @escaping @MainActor (FleetStore) async -> Said = { store in
             guard let database = store.state?.db else { return Said() }
             let reading = try? await VaultClient().reading(hub: store.hub, database: database)
             return Said(fleet: reading?.fleetID, machine: reading?.hub?.machine)
         }) {
        self.hub = hub; self.key = key; self.said = said
    }

    /// A round runs now.
    var working: Bool { work != nil }

    func stop() {
        stopped = true
        work?.cancel()
        work = nil
    }

    /// **The servers that this run made for this hub, signed and kept on this Mac now** (`ServerMade.keepFresh`), with
    /// no hub: a hub that does not answer, and a quit of the app before the next round, then lose none of them. A round
    /// follows, which sends them while the hub answers. The signing here is not in an isolated build, which starts no
    /// work with the owner key by itself.
    func keepFresh(store: FleetStore) {
        guard !stopped else { return }
        if !AppFolders.build.isolated {
            let clock = store.hub == hub
                ? VaultPlan.clockProblem(hubTime: store.state?.time, readAt: store.lastSuccess?.timeIntervalSince1970) : nil
            if ServerMade.keepFresh(hub: hub, clock: clock, key: key) > 0 { keptFresh = true }
        }
        submit(store: store)
    }

    func submit(store: FleetStore) {
        guard !stopped, store.hub == hub, store.isFresh,
              store.state?.ui_features?.contains(ServerMade.feature) == true else { return }
        if work != nil {
            requestedAgain = true
            return
        }
        work = Task {
            repeat {
                requestedAgain = false
                await submitOnce(store)
            } while requestedAgain && !Task.isCancelled
            work = nil
        }
    }

    /// One round from `OwnerSigningCoordinator`, waited for: it did not run while the hub's reading was not fresh, and
    /// a round that waits is due again ten minutes later.
    func pass(store: FleetStore) async -> OwnerSigningPass {
        guard store.isFresh else { return .notRun }
        waits = false
        submit(store: store)
        await work?.value
        return .ran(retry: waits && !stopped ? Date().timeIntervalSince1970 + VaultTries.wait : nil)
    }

    private func submitOnce(_ store: FleetStore) async {
        waits = false
        guard !Task.isCancelled, store.hub == hub, let database = store.state?.db else { return }
        let named = await said(store)
        guard !Task.isCancelled, store.hub == hub, store.state?.db == database, let fleet = named.fleet else { return }
        let name = "\(database)|\(fleet)"
        guard !completed.contains(name) || ServerMade.Fresh.holds(hub: hub) || keptFresh else { return }
        keptFresh = false
        let clock = VaultPlan.clockProblem(hubTime: store.state?.time, readAt: store.lastSuccess?.timeIntervalSince1970)
        let outcome = await Self.round(hub: hub, database: database, client: store.installation, said: named,
                                       clock: clock, files: completed.contains(name) ? .closed : .read, key: key)
        guard !Task.isCancelled else { return }
        if outcome.done { completed.insert(name) } else { completed.remove(name) }
        waits = !outcome.done && outcome.waits != nil
        note(outcome)
    }

    private func note(_ outcome: ServerMade.Outcome) {
        let line = "server records: \(outcome.signed) signed, \(outcome.sent) sent, \(outcome.refused) refused"
            + (outcome.waits.map { "; waits: \($0)" } ?? "")
        guard line != logged, outcome.signed + outcome.sent + outcome.refused > 0 || outcome.waits != nil else { return }
        logged = line
        Self.log.notice("\(line, privacy: .public)")
    }

    nonisolated private static func round(hub: URL, database: String, client: String, said: Said, clock: String?,
                                          files: ServerMade.FileRead,
                                          key: @escaping @Sendable (String) -> (any OwnerKey)?) async -> ServerMade.Outcome {
        await ServerMade.sweep(ServerMade.Sweep(
            hub: hub, named: said.fleet, hubMachine: said.machine, clock: clock, fileRead: files, key: key,
            listing: { try await HubClient().madeServers(hub: hub, database: database) },
            send: { try await HubClient().keepMadeServer(hub: hub, database: database, client: client, signed: $0) },
            swept: { try await HubClient().keepMadeSwept(hub: hub, database: database, client: client, by: $0) },
            files: {
                ServerMade.Files(builds: BuildRecords.shared.all(), unswept: BuildRecords.shared.unswept(),
                                 made: MadeServers.unswept(hub: hub))
            },
            lists: { await Self.lists() },
            move: { old in
                BuildRecords.shared.sweep(old.builds)
                MadeServers.sweep(old.entries, hub: hub)
            }))
    }

    /// Each provider's list whose token this Mac holds, read at once, as "Start again" reads them
    /// (`StartAgainView.read`); `waits` when a list did not come for a fault of the moment (`ServerMade.listWaits`). A
    /// provider whose token this Mac does not hold, or whose token it refuses, is in no list and is not waited for.
    nonisolated static func lists() async -> (listed: [CloudProvider: [CloudExisting]], waits: Bool) {
        let providers = CloudProvider.allCases.filter { CloudServers(provider: $0).isHeld }
        var listed: [CloudProvider: [CloudExisting]] = [:], waits = false
        // Each read gives its list, or whether its fault is of the moment: an error itself does not cross tasks.
        await withTaskGroup(of: (CloudProvider, [CloudExisting]?, Bool).self) { group in
            for provider in providers {
                group.addTask {
                    do { return (provider, try await CloudServers(provider: provider).servers(), false) } catch {
                        return (provider, nil, ServerMade.listWaits(error))
                    }
                }
            }
            for await (provider, servers, waiting) in group {
                if let servers { listed[provider] = servers }
                if waiting { waits = true }
            }
        }
        return (listed, waits)
    }
}
