import Foundation

/// **The hub's marks of this Mac's own work with the owner key** (`GET /ui/state` `owner_work`, R22): a short hash of
/// each set of facts that the work reads, which names none of them. `servers`: the servers, their addresses and kinds.
/// `door`: what the door's round compares (`DoorAccess.HubDoor.digest`), while the fleet has a door. `vault`: the central
/// vault's owed work as the hub's timers read it last, the pool statements that the owner key owes (`standing.due`)
/// among it. The hub serves `door` and `vault` once it has read its vault since its start.
public struct OwnerWorkMarks: Decodable, Equatable, Sendable {
    public let servers: String?
    public let door: String?
    public let vault: String?

    public init(servers: String? = nil, door: String? = nil, vault: String? = nil) {
        self.servers = servers; self.door = door; self.vault = vault
    }
}

/// One kind of this Mac's work with the owner key, which never leaves the Mac.
public enum OwnerSigningJob: String, CaseIterable, Sendable {
    /// This Mac's key for its hub, registered over SSH (`OwnerKeyModel`).
    case key
    /// The door's access file, written over SSH with the owner key's grants (`DoorSyncModel`).
    case door
    /// The central vault: its install and update, its pins and their re-signing, the pool statements (`CentralVaultModel`).
    case vault
    /// The owner's recovery access key on each Linux server (`OwnerAccessModel`).
    case access
    /// The records of the servers that this Mac made, signed with the owner key and sent to the hub (`ServerMadeModel`).
    case records
    /// The Linux agents' browser parts on their servers (`BrowserProvisioning`).
    case browser
}

/// **The facts of one reading of the hub that this Mac's owner-key work depends on** (R22). The store makes one at each
/// reading, and only a change of them starts work (`OwnerSigningTriggers.jobs`): a reading every three seconds that
/// changes none starts none.
public struct OwnerSigningFacts: Equatable, Sendable {
    public var database: String
    public var doorGrantWaits: Double?
    /// The agents' names, sorted: a new agent, a removed one and a rename change the door's file.
    public var agents: [String]
    /// The agents that hold both `browser` and `shell`, sorted: a change starts Linux browser provisioning/removal.
    public var browsers: [String]
    public var marks: OwnerWorkMarks?
    /// The hub's features that this work needs, sorted: a hub that takes a release with one of them starts it.
    public var features: [String]

    static let featuresRead: Set<String> = ["server_access", "door_setup", "central_vault", "pool_default", "kept_pins",
                                            OwnerMacKey.feature]

    public init(database: String, doorGrantWaits: Double? = nil, agents: [String] = [], browsers: [String] = [],
                marks: OwnerWorkMarks? = nil, features: [String] = []) {
        self.database = database; self.doorGrantWaits = doorGrantWaits; self.agents = agents.sorted()
        self.browsers = browsers.sorted()
        self.marks = marks; self.features = features.filter(Self.featuresRead.contains).sorted()
    }

    public init(_ state: HubState) {
        self.init(database: state.db, doorGrantWaits: state.door_grant_waits, agents: state.agents.map(\.name),
                  browsers: state.agents.filter { $0.can.contains("browser") && $0.can.contains("shell") }.map(\.name),
                  marks: state.owner_work, features: state.ui_features ?? [])
    }

    /// **The facts that the next reading is compared with** (`OwnerSigningTriggers.jobs`): these, but a feature of this
    /// work and the door's and the vault's marks that the same generation of the hub showed before stay. A hub that
    /// starts again serves `central_vault` and those two marks only after its first read of the vault, seconds later:
    /// neither that gap nor their return starts a job.
    public func kept(after old: OwnerSigningFacts?) -> OwnerSigningFacts {
        guard let old, old.database == database else { return self }
        var kept = self
        kept.features = Set(features).union(old.features).sorted()
        if let before = old.marks, marks?.door == nil || marks?.vault == nil {
            kept.marks = OwnerWorkMarks(servers: marks?.servers, door: marks?.door ?? before.door,
                                        vault: marks?.vault ?? before.vault)
        }
        return kept
    }
}

/// **When this Mac's owner-key work runs** (R22): never on the window's poll. A pass starts on an event: the app's
/// first reading of a hub, a Connect, a change of the hub's facts (`jobs`), a retry that a failed try set, and the
/// hourly pass that macOS schedules (`every`), which also signs a vault pin again before it grows old.
public enum OwnerSigningTriggers {
    /// The hourly pass. A pin of a server lasts 90 days on the hub and is signed again after 7 (`VaultPlan.pinRefresh`).
    public static let every: TimeInterval = 3600
    /// A job that did not run (another round of it ran, or the hub's reading was not fresh) runs again after this, as the
    /// window's poll once ran it: the event that asked for it is not lost until the hourly pass.
    public static let notRunWait: TimeInterval = 60

    /// The jobs that the change from `old` (the facts that `kept(after:)` keeps) to `new` starts: each job for a first
    /// reading or another generation of the hub, or a hub with a feature of this work that it did not have; else each
    /// job one of whose facts changed. A feature that goes, and a door or vault mark that goes, start nothing.
    public static func jobs(from old: OwnerSigningFacts?, to new: OwnerSigningFacts) -> Set<OwnerSigningJob> {
        guard let old, old.database == new.database, Set(new.features).isSubset(of: old.features) else {
            return Set(OwnerSigningJob.allCases)
        }
        var jobs = Set<OwnerSigningJob>()
        // nil after a value: the door holds every grant, and no round is owed for that
        if let waits = new.doorGrantWaits, waits != old.doorGrantWaits { jobs.insert(.door) }
        if old.agents != new.agents { jobs.insert(.door) }
        if old.browsers != new.browsers { jobs.insert(.browser) }
        if let door = new.marks?.door, door != old.marks?.door { jobs.insert(.door) }
        if old.marks?.servers != new.marks?.servers { jobs.formUnion([.access, .vault, .door, .records, .browser]) }
        if let vault = new.marks?.vault, vault != old.marks?.vault { jobs.insert(.vault) }
        return jobs
    }

    /// When a failed try of `tries` is due again, or nil when it gave up or there is none: the retry that it sets.
    public static func retry(after tries: VaultTries?) -> Double? {
        guard let tries, !tries.givenUp else { return nil }
        return tries.last + VaultTries.wait
    }

    /// **The retry of a job's pass**: the first time at which one of `tries` is due again, of those that are not due
    /// at `now`. A step that a pass's plan takes and that fails has a try of this pass, which is due ten minutes later;
    /// a try that is due already after the pass is of a step that its plan did not take (another device did it, the
    /// server went, the hub reads its vault now), and it sets no retry.
    public static func retry(after tries: [VaultTries?], now: Double) -> Double? {
        tries.compactMap { retry(after: $0) }.filter { $0 > now }.min()
    }

    /// **The seconds until a job's rerun at `retry`**: the time left, and `VaultTries.wait` for a time that is not ahead
    /// of `now`. So a job never runs again within seconds of its own pass, whatever its retry says: a try that no plan
    /// step takes and that stays due once made it run each second.
    public static func wait(until retry: Double, now: Double) -> Double {
        retry > now ? retry - now : VaultTries.wait
    }
}
