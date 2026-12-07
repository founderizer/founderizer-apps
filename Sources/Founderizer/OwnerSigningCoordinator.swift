import AppKit
import FleetCore
import Foundation
import os

/// **This Mac's work with the owner key, by itself and on events only** (R22).
///
/// The owner asked for this work to run under the hood (24 October 2026: "this should be automatically setup, even under
/// the hood if we dont need anything!"; 14 November 2026: "By itself, over SSH"; 10 November 2026: the owner's recovery
/// access key on each server). It needs the owner key and this Mac's SSH, which never leave the Mac, so the Mac does it:
/// the registration of this Mac's key (`OwnerKeyModel`), the central vault (`CentralVaultModel`), the door's access file
/// (`DoorSyncModel`), the recovery access key (`OwnerAccessModel`) and the records of the servers that this Mac made
/// (`ServerMadeModel`).
///
/// **The window's poll starts none of it.** A pass of a job starts on an event: the app's first fresh reading of a hub,
/// a Connect, a reading whose facts for that job changed (`OwnerSigningTriggers.jobs`: a new `door_grant_waits`, a new
/// mark of the hub's `owner_work`, a rename), a read that the hub refused for this Mac's key, the retry that a failed
/// try set, and the hourly pass that macOS schedules (`NSBackgroundActivityScheduler`). One job runs at a time, in the
/// order of `OwnerSigningJob`, and a job asked again while it runs runs once more after it. A job that could not run
/// runs again a minute later (`OwnerSigningTriggers.notRunWait`), and no retry comes sooner than ten minutes after a
/// pass that set it for a time that has passed (`OwnerSigningTriggers.wait`).
///
/// **An isolated build starts none of it** (`AppFolders.build`): a debug or an ad hoc build reads a test hub on
/// loopback, while this Mac's own Tailscale and SSH reach the live fleet's door and servers. `--connect-live-fleet`
/// makes such a build live, and it keeps all of this work.
@MainActor
final class OwnerSigningCoordinator {
    private static let log = Logger(subsystem: "com.founderizer.app", category: "owner-signing")
    /// The app started it: before that, a reading starts nothing (a test's store never starts it).
    private var started = false
    private var hourly: NSBackgroundActivityScheduler?
    /// The hub and the facts of its last fresh reading.
    private var facts: (hub: URL, facts: OwnerSigningFacts)?
    private var refused = false
    private var due = Set<OwnerSigningJob>()
    private var runner: Task<Void, Never>?
    private var retries: [OwnerSigningJob: Task<Void, Never>] = [:]
    /// The tries of the door's rounds and of the access key on each server, for the hub of `facts`.
    private var doorTries: VaultTries?
    private var accessTries: [String: VaultTries] = [:]

    /// The app's start: from now on, readings start work, and macOS schedules the hourly pass. Not in an isolated build.
    func start(store: FleetStore) {
        guard !started, !AppFolders.build.isolated else { return }
        started = true
        let activity = NSBackgroundActivityScheduler(identifier: "com.founderizer.app.owner-signing")
        activity.repeats = true
        activity.interval = OwnerSigningTriggers.every
        activity.schedule { [weak self, weak store] done in
            Task { @MainActor in
                if let self, let store { self.request(Set(OwnerSigningJob.allCases), store: store) }
                done(.finished)
            }
        }
        hourly = activity
        if store.isFresh { read(store) }
    }

    /// A fresh reading of the hub (`FleetStore.refresh`): the jobs that a change of its facts starts, and none for a
    /// reading that changes none of them.
    func read(_ store: FleetStore) {
        guard started, let state = store.state else { return }
        let now = OwnerSigningFacts(state), same = facts?.hub == store.hub
        let jobs = same ? OwnerSigningTriggers.jobs(from: facts?.facts, to: now) : Set(OwnerSigningJob.allCases)
        if !same { forgetTries() }
        facts = (store.hub, now.kept(after: same ? facts?.facts : nil))
        refused = false
        request(jobs, store: store)
    }

    /// The owner connected: every job once.
    func connected(store: FleetStore) {
        request(Set(OwnerSigningJob.allCases), store: store)
    }

    /// A read of the state failed: when the hub refused this Mac's key, the registration runs once, and its own tries
    /// after that. The next failures of the same refusal start nothing.
    func readFailed(store: FleetStore) {
        guard started else { return }
        let now = OwnerMacKey.refused(hub: store.hub) != nil
        defer { refused = now }
        if now && !refused { request([.key], store: store) }
    }

    /// The owner removed this hub from this Mac: nothing more runs for it.
    func forget(_ hub: URL) {
        guard facts?.hub == hub else { return }
        facts = nil
        due = []
        forgetTries()
    }

    private func forgetTries() {
        for retry in retries.values { retry.cancel() }
        retries = [:]
        doorTries = nil
        accessTries = [:]
    }

    private func request(_ jobs: Set<OwnerSigningJob>, store: FleetStore) {
        guard started, !jobs.isEmpty else { return }
        due.formUnion(jobs)
        guard runner == nil else { return }
        runner = Task { [weak self, weak store] in
            while let self, let store, let job = OwnerSigningJob.allCases.first(where: { self.due.contains($0) }) {
                self.due.remove(job)
                await self.run(job, store: store)
            }
            self?.runner = nil
        }
    }

    private func run(_ job: OwnerSigningJob, store: FleetStore) async {
        let hub = store.hub
        let pass: OwnerSigningPass
        switch job {
        case .key:
            pass = .ran(retry: await store.keyModel().pass(store: store))
        case .vault:
            pass = await store.vaultModel().background(store: store)
        case .door:
            if let clean = await DoorSyncModel.forActions(in: store).provision(store: store) {
                let now = Date().timeIntervalSince1970
                doorTries = clean ? nil : VaultTries.failed(after: doorTries, at: now, reason: "the door's round had a problem")
                pass = .ran(retry: OwnerSigningTriggers.retry(after: [doorTries], now: now))
            } else {
                pass = store.isFresh ? .ran(retry: nil) : .notRun        // a hub with no door has no round to run
            }
        case .access:
            if let tries = await OwnerAccessModel.sweep(store: store, hub: hub, tries: accessTries) {
                accessTries = tries
                pass = .ran(retry: OwnerSigningTriggers.retry(after: tries.values.map(Optional.some),
                                                              now: Date().timeIntervalSince1970))
            } else {
                pass = .notRun
            }
        case .records:
            pass = await store.serverStatements.forHub(hub).pass(store: store)
        case .browser:
            if let database = store.state?.db {
                pass = await BrowserProvisioning.sweep(store: store, hub: hub, database: database)
            } else {
                pass = .notRun
            }
        }
        let retry: Double
        switch pass {
        case .notRun: retry = Date().timeIntervalSince1970 + OwnerSigningTriggers.notRunWait
        case .ran(let at?): retry = at
        case .ran(nil): return
        }
        guard store.hub == hub else { return }
        retries[job]?.cancel()
        let wait = OwnerSigningTriggers.wait(until: retry, now: Date().timeIntervalSince1970)
        Self.log.notice("\(job.rawValue, privacy: .public): tried again in \(Int(wait), privacy: .public) s")
        retries[job] = Task { [weak self, weak store] in
            do { try await Task.sleep(for: .seconds(wait)) } catch { return }
            guard let self, let store, store.hub == hub else { return }
            self.retries[job] = nil
            self.request([job], store: store)
        }
    }
}

/// How one pass of a job of `OwnerSigningCoordinator` ended.
enum OwnerSigningPass: Equatable {
    /// It did not run: the hub's reading was not fresh, or a read of the hub that it needs failed.
    case notRun
    /// It ran: when a failed try of a step that its plan takes is due again, or nil.
    case ran(retry: Double?)
}
