import Foundation

/// **Parallel Fleet Launch Coordinator** (Wave 3C / `DESIGN-v5.md §5`):
/// orchestrates parallel provisioning of a planned fleet across up to `maxConcurrentJoins` (`CODE_RUNS = 8`) servers
/// simultaneously while keeping every UI state serene and non-technical (zero raw IP addresses, zero bash logs).
///
/// Key invariants enforced by construction:
/// 1. **Two-state `os_updates` gate (`Wave 1D`):** a joining server whose first reading reports
///    `osUpdates == .running` becomes `.ready` immediately while unattended security upgrades finish in the background
///    (shaving 4–9 minutes off Linux server joins).
/// 2. **Browser first-reading deferral (`hub.py:91317-91318`, `FABLE-REVIEW-V4.md §A.1`):** a server hosting a Browser
///    agent must never attach Browser capability until its first `ServerReading` arrives, must be `x86_64` Linux, and
///    must never be the Hub server (`hub.py:8676-8677`).
/// 3. **Continuous team editing:** the owner may continue editing team instructions and knowledge while servers boot in
///    parallel; failures isolate cleanly per server with one-click retry without restarting healthy servers.
public struct ProvisioningCoordinator: Equatable, Sendable {
    public static let maxConcurrentJoins = 8

    public enum OSUpdatesState: String, Codable, Equatable, Sendable {
        case running
        case done
        case pending
    }

    public enum Architecture: String, Codable, Equatable, Sendable {
        case x86_64
        case arm64
    }

    public enum Stage: Equatable, Sendable {
        case queued
        case creating
        case connecting
        case securing
        case ready
        case needsAttention(String)

        /// Calm, non-technical user-facing label (zero IP addresses or shell commands).
        public var calmLabel: String {
            switch self {
            case .queued: "Waiting in line"
            case .creating: "Creating server"
            case .connecting: "Connecting securely"
            case .securing: "Finishing setup"
            case .ready: "Ready"
            case .needsAttention(let reason): reason
            }
        }

        public var isInFlight: Bool {
            switch self {
            case .creating, .connecting, .securing: true
            case .queued, .ready, .needsAttention: false
            }
        }
    }

    public struct ServerSlot: Identifiable, Equatable, Sendable {
        public let id: String
        public let displayName: String
        public let providerID: String
        public let ramGB: Int
        public let isHubServer: Bool
        public let architecture: Architecture
        public let assignedAgents: [String]
        public let pendingBrowserAgents: [String]
        public var stage: Stage
        public var firstReadingReceived: Bool
        public var browserAttached: Bool
        public var osUpdates: OSUpdatesState?
        public var attempts: Int

        public init(
            id: String,
            displayName: String,
            providerID: String,
            ramGB: Int,
            isHubServer: Bool = false,
            architecture: Architecture = .x86_64,
            assignedAgents: [String] = [],
            pendingBrowserAgents: [String] = [],
            stage: Stage = .queued,
            firstReadingReceived: Bool = false,
            browserAttached: Bool = false,
            osUpdates: OSUpdatesState? = nil,
            attempts: Int = 0
        ) {
            self.id = id
            self.displayName = displayName
            self.providerID = providerID
            self.ramGB = ramGB
            self.isHubServer = isHubServer
            self.architecture = architecture
            self.assignedAgents = assignedAgents
            self.pendingBrowserAgents = pendingBrowserAgents
            self.stage = stage
            self.firstReadingReceived = firstReadingReceived
            self.browserAttached = browserAttached
            self.osUpdates = osUpdates
            self.attempts = attempts
        }

        /// True only when Fable's parallel Browser attachment rule holds:
        /// first reading received, non-Hub x86_64 server, and at least one Browser agent awaits attachment.
        public var canAttachBrowserNow: Bool {
            !pendingBrowserAgents.isEmpty
                && !browserAttached
                && firstReadingReceived
                && !isHubServer
                && architecture == .x86_64
                && (stage == .securing || stage == .ready)
        }

        /// True when the server is ready to run agents while background unattended security updates finish.
        public var updatesFinishingInBackground: Bool {
            stage == .ready && osUpdates == .running
        }
    }

    public private(set) var slots: [ServerSlot]
    public let concurrencyLimit: Int

    public init(slots: [ServerSlot], concurrencyLimit: Int = ProvisioningCoordinator.maxConcurrentJoins) {
        self.slots = slots
        self.concurrencyLimit = max(1, min(concurrencyLimit, Self.maxConcurrentJoins))
    }

    /// Number of servers currently booting/joining in parallel.
    public var activeCount: Int { slots.filter { $0.stage.isInFlight }.count }
    public var readyCount: Int { slots.filter { $0.stage == .ready }.count }
    public var failedCount: Int {
        slots.filter {
            if case .needsAttention = $0.stage { return true }
            return false
        }.count
    }
    public var totalCount: Int { slots.count }
    public var isAllReady: Bool { !slots.isEmpty && readyCount == totalCount }

    /// Smooth aggregate progress in `0.0...1.0` for the Step 2 launch summary.
    public var fractionComplete: Double {
        guard !slots.isEmpty else { return 0 }
        let weight: Double = slots.reduce(0.0) { acc, slot in
            switch slot.stage {
            case .queued: acc + 0.0
            case .creating: acc + 0.25
            case .connecting: acc + 0.55
            case .securing: acc + 0.80
            case .ready: acc + 1.0
            case .needsAttention: acc + 0.0
            }
        }
        return weight / Double(slots.count)
    }

    /// Claims up to `concurrencyLimit - activeCount` queued servers to start in parallel.
    /// Hub servers are prioritized first if queued so workers have a Hub ready to join.
    @discardableResult
    public mutating func claimNextBatch() -> [String] {
        let room = max(0, concurrencyLimit - activeCount)
        guard room > 0 else { return [] }
        let hubBlocked = slots.contains { $0.isHubServer && $0.stage != .ready }
        var claimed: [String] = []
        for idx in slots.indices {
            guard claimed.count < room else { break }
            guard slots[idx].stage == .queued else { continue }
            if hubBlocked && !slots[idx].isHubServer { continue }
            slots[idx].stage = .creating
            slots[idx].attempts += 1
            claimed.append(slots[idx].id)
        }
        return claimed
    }

    /// Advances a server to `.connecting` (VM created, awaiting private-network join).
    public mutating func markConnecting(serverID: String) {
        guard let idx = index(of: serverID), slots[idx].stage == .creating else { return }
        slots[idx].stage = .connecting
    }

    /// Advances a server to `.securing` (joined fleet, applying runtime & vault pin).
    public mutating func markSecuring(serverID: String) {
        guard let idx = index(of: serverID),
              slots[idx].stage == .creating || slots[idx].stage == .connecting else { return }
        slots[idx].stage = .securing
    }

    /// Records a `ServerReading` from the Hub (including the Wave 1D two-state `os_updates` gate).
    /// Returns whether Browser capability should now be attached for this server.
    @discardableResult
    public mutating func recordReading(serverID: String, osUpdates: OSUpdatesState) -> Bool {
        guard let idx = index(of: serverID) else { return false }
        slots[idx].firstReadingReceived = true
        slots[idx].osUpdates = osUpdates
        let needsBrowser = !slots[idx].pendingBrowserAgents.isEmpty && !slots[idx].browserAttached
        if slots[idx].stage == .connecting || slots[idx].stage == .securing {
            if needsBrowser {
                if slots[idx].isHubServer || slots[idx].architecture != .x86_64 {
                    slots[idx].stage = .needsAttention("Browser agents require a separate x86 Linux server")
                    return false
                }
                slots[idx].stage = .securing
                return true
            }
            // Non-blocking security updates: `.running` or `.done` immediately transitions to `.ready`.
            if osUpdates == .running || osUpdates == .done {
                slots[idx].stage = .ready
            }
        }
        return slots[idx].canAttachBrowserNow
    }

    /// Marks Browser capability attached after the first `ServerReading` succeeded.
    public mutating func markBrowserAttached(serverID: String) {
        guard let idx = index(of: serverID), slots[idx].canAttachBrowserNow else { return }
        slots[idx].browserAttached = true
        if slots[idx].osUpdates == .running || slots[idx].osUpdates == .done || slots[idx].osUpdates == nil {
            slots[idx].stage = .ready
        }
    }

    /// Marks a server as needing owner attention with a calm, non-technical summary.
    public mutating func markNeedsAttention(serverID: String, message: String) {
        guard let idx = index(of: serverID) else { return }
        let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
        slots[idx].stage = .needsAttention(cleaned.isEmpty ? "Could not finish setup" : cleaned)
    }

    /// Re-queues a failed server for retry without affecting already-ready or in-flight servers.
    @discardableResult
    public mutating func retry(serverID: String) -> Bool {
        guard let idx = index(of: serverID) else { return false }
        guard case .needsAttention = slots[idx].stage else { return false }
        slots[idx].stage = .queued
        slots[idx].firstReadingReceived = false
        slots[idx].browserAttached = false
        return true
    }

    /// Cancels all queued (not yet started) servers while keeping already-ready servers intact.
    public mutating func cancelQueued() {
        for idx in slots.indices where slots[idx].stage == .queued {
            slots[idx].stage = .needsAttention("Cancelled before launch")
        }
    }

    private func index(of serverID: String) -> Int? {
        slots.firstIndex { $0.id == serverID }
    }
}
