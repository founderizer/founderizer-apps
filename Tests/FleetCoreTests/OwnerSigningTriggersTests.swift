import Foundation
import Testing
@testable import FleetCore

/// When this Mac's work with the owner key runs (R22): on a change of the hub's facts, never on a reading that changes
/// none of them. A bug here either starts SSH and signatures on each three-second read of the window, or leaves a new
/// grant, a rename, a new server or a pool statement that the owner key owes waiting for the next hour.
struct OwnerSigningTriggersTests {
    private let marks = OwnerWorkMarks(servers: "s1", door: "d1", vault: "v1")
    private let features = ["central_vault", "server_access", "pool_default", "kept_pins", "chat_apps"]
    private var base: OwnerSigningFacts {
        OwnerSigningFacts(database: "db", doorGrantWaits: nil, agents: ["vps", "manager"], marks: marks, features: features)
    }

    @Test func aReadingThatChangesNoFactStartsNothingHoweverOftenItComes() {
        #expect(OwnerSigningTriggers.jobs(from: nil, to: base) == Set(OwnerSigningJob.allCases), "the first reading")
        var facts = base
        for tick in 0..<1200 {          // an hour of the window's reads
            let next = OwnerSigningFacts(database: "db", agents: ["manager", "vps"], marks: marks,
                                         features: features.reversed() + ["tick-\(tick)"])
            #expect(OwnerSigningTriggers.jobs(from: facts, to: next).isEmpty)
            facts = next
        }
    }

    @Test func eachChangeStartsTheJobsThatReadItOnce() {
        func after(_ change: (inout OwnerSigningFacts) -> Void) -> (jobs: Set<OwnerSigningJob>, again: Set<OwnerSigningJob>) {
            var next = base
            change(&next)
            return (OwnerSigningTriggers.jobs(from: base, to: next), OwnerSigningTriggers.jobs(from: next, to: next))
        }
        let cases: [(String, (inout OwnerSigningFacts) -> Void, Set<OwnerSigningJob>)] = [
            ("a new grant that the door may lack", { $0.doorGrantWaits = 1_000 }, [.door]),
            ("a rename", { $0 = OwnerSigningFacts(database: "db", agents: ["vps-2", "manager"], marks: marks,
                                                  features: features) }, [.door]),
            ("a grant of a server or a key card", { $0.marks = OwnerWorkMarks(servers: "s1", door: "d2", vault: "v1") },
             [.door]),
            ("a pool statement that the owner key owes", { $0.marks = OwnerWorkMarks(servers: "s1", door: "d1", vault: "v2") },
             [.vault]),
            ("a new server", { $0.marks = OwnerWorkMarks(servers: "s2", door: "d1", vault: "v1") },
             [.access, .vault, .door, .records, .browser]),
            ("browser turned on for an agent with shell", { $0.browsers = ["vps"] }, [.browser]),
            ("another generation of the hub", { $0.database = "db-2" }, Set(OwnerSigningJob.allCases)),
            ("a hub with a new feature of this work", { $0.features.append("door_setup") }, Set(OwnerSigningJob.allCases))]
        for (what, change, jobs) in cases {
            let (first, again) = after(change)
            #expect(first == jobs, "\(what)")
            #expect(again.isEmpty, "\(what), read again")
        }
        var held = base
        held.doorGrantWaits = 1_000
        var none = held
        none.doorGrantWaits = nil
        #expect(OwnerSigningTriggers.jobs(from: held, to: none).isEmpty, "the door holds every grant now")
        var withBrowser = base
        withBrowser.browsers = ["vps"]
        #expect(OwnerSigningTriggers.jobs(from: withBrowser, to: base) == [.browser], "browser turned off")
    }

    /// A hub that starts again serves `central_vault` and its door and vault marks only after its first read of the
    /// vault, seconds later. A bug here (R22 round 2, second read N1): each start of the hub starts every job twice, and
    /// the vault job's read in that gap plans the install's root step from each open Mac.
    @Test func aHubThatStartsAgainStartsNoJob() {
        var kept = base.kept(after: nil)
        var started = base
        started.features.removeAll { $0 == "central_vault" }
        started.marks = OwnerWorkMarks(servers: "s1")
        #expect(OwnerSigningTriggers.jobs(from: kept, to: started).isEmpty, "the feature and the two marks go")
        kept = started.kept(after: kept)
        #expect(kept == base, "the facts compared next keep them")
        #expect(OwnerSigningTriggers.jobs(from: kept, to: base).isEmpty, "they come back as they were")
        var changed = base
        changed.marks = OwnerWorkMarks(servers: "s1", door: "d1", vault: "v2")
        #expect(OwnerSigningTriggers.jobs(from: base.kept(after: kept), to: changed) == [.vault])
        var other = started
        other.database = "db-2"
        #expect(other.kept(after: base) == other, "another generation keeps nothing of the one before")
    }

    @Test func theHubsMarksAndGrantWaitsComeFromTheReading() throws {
        let state = try HubState.decode(JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "db", "time": 1000.0, "ui_features": ["server_access", "chat_apps"],
            "agents": [["name": "vps", "role": "worker", "runtime": "claude", "can": ["shell", "web", "browser"]],
                       ["name": "closed", "role": "worker", "runtime": "claude", "can": ["web", "browser"]],
                       ["name": "manager", "role": "manager", "runtime": "claude", "can": []]],
            "tasks": [], "notes": [], "needs": [], "permissions": [], "messages": [], "reports": [],
            "door_grant_waits": 990.0, "owner_work": ["servers": "s1", "door": "d1"]]))
        #expect(OwnerSigningFacts(state) == OwnerSigningFacts(database: "db", doorGrantWaits: 990,
                                                              agents: ["closed", "manager", "vps"],
                                                              browsers: ["vps"],
                                                              marks: OwnerWorkMarks(servers: "s1", door: "d1"),
                                                              features: ["server_access"]))
    }

    /// A failed try comes again after ten minutes, six times at most; then the hourly pass takes it. The hourly pass
    /// re-signs a vault pin that turned seven days old (`VaultPlan.pinRefresh`, `CentralVaultPlanTests`) long before
    /// the hub's 90 days of a pin end.
    @Test func aFailedTrySetsOneRetryAndTheHourlyPassKeepsPinsFresh() {
        let one = VaultTries.failed(after: nil, at: 5_000, reason: "no answer")
        #expect(OwnerSigningTriggers.retry(after: one) == 5_000 + VaultTries.wait)
        var tries: VaultTries? = nil
        for at in 0..<VaultTries.most { tries = VaultTries.failed(after: tries, at: Double(at), reason: "no answer") }
        #expect(OwnerSigningTriggers.retry(after: tries) == nil)
        #expect(OwnerSigningTriggers.retry(after: nil) == nil)
        #expect(OwnerSigningTriggers.every <= VaultPlan.retryEvery)
        #expect(OwnerSigningTriggers.every * 24 < VaultPlan.pinRefresh)
    }

    /// After a pass, a try that is due already is of a step that the pass's plan did not take: it sets no retry, and a
    /// retry whose time has passed reruns its job ten minutes later, never sooner. A bug here (R22 round 2, second read
    /// B1): root's timer brings the vault's program up to date after this Mac's update stopped, and the vault job runs
    /// each second for as long as the app runs.
    @Test func aTryThatIsDueAlreadySetsNoRetryUnderTenMinutes() {
        let now = 100_000.0
        let past = VaultTries.failed(after: nil, at: now - 3 * VaultTries.wait, reason: "root's lock")
        let fresh = VaultTries.failed(after: nil, at: now - 60, reason: "no answer")
        #expect(OwnerSigningTriggers.retry(after: [past], now: now) == nil)
        #expect(OwnerSigningTriggers.retry(after: [past, nil, fresh], now: now) == now - 60 + VaultTries.wait)
        for late in [0.0, 1, 59, 599, 600, 86_400] {
            #expect(OwnerSigningTriggers.wait(until: now - late, now: now) >= VaultTries.wait, "a retry \(late) s late")
        }
        #expect(OwnerSigningTriggers.wait(until: now + 30, now: now) == 30)
        #expect(OwnerSigningTriggers.notRunWait >= 60)
    }
}
