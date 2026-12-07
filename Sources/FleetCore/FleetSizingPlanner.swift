import Foundation

/// **Memory sizing and server packing for a fleet** (Fable 5.2 Extra sizing audit, 5 December 2026).
///
/// Replaces the flat 2 GB floor for agent servers with the hub's measured per-agent memory budgets (`hub.py`
/// `BROWSER_NEED_SHELL`, `BROWSER_NEED_CLOSED`, `BROWSER_PLACE`, `BROWSER_MARGIN`), adjusted for Linux systemd
/// `user.slice`'s 85% `MemoryMax` (`hubsetup.py` / `ServerMemory.limitText`) and the ~95% RAM that cloud plans report
/// to the guest OS (`ServerCheck.hubMemory`). Counts no swap so servers never hit `user.slice` swap stalls:
///
///     sold_GB >= 0.62 + 3.41 * N_shell + 1.55 * N_browser + 0.74 * N_shell_off
///
/// Hard invariants enforced here:
/// - A dedicated hub server with no agents needs 2 GB (`ServerCheck.hubMemory`).
/// - A hub server that also runs the manager needs at least 8 GB (never 4 GB), and never hosts a browser agent
///   (`hub.py` `browser_server`).
/// - A single Shell-on agent without Browser fits on 4 GB (the one documented exception: ~20 MiB short of the raw
///   0.85 * 0.95 bound).
/// - Any server hosting a Browser agent requires `x86` (`x86_64`) Linux (`hub.py` browser architecture rule).
public enum FleetSizingPlanner {
    /// CPU architectures accepted when matching cloud server offers.
    public enum Architecture: String, Sendable, Equatable {
        case x86
        case arm
    }

    /// One agent to place onto a fleet server.
    public struct AgentSpec: Sendable, Equatable {
        public let id: String
        public let isManager: Bool
        public let shell: Bool
        public let browser: Bool

        public init(id: String, isManager: Bool = false, shell: Bool = true, browser: Bool = false) {
            self.id = id
            self.isManager = isManager
            // The manager always carries a shell budget (`hub.py` `BROWSER_NEED_SHELL`) and never a browser on the hub.
            self.shell = isManager ? true : shell
            self.browser = isManager ? false : browser
        }
    }

    /// One planned Linux server and its sizing requirements.
    public struct ServerPlan: Sendable, Equatable {
        public let hasHub: Bool
        public let agents: [AgentSpec]
        public let minimumSoldGB: Double
        public let recommendedTierGB: Int
        public let requiresX86: Bool
        public let minimumDiskGB: Int

        /// Whether a cloud offer with the given sold RAM (GB), architecture and disk (GB) fits this server plan.
        public func fits(soldGB: Double, architecture: Architecture, diskGB: Int) -> Bool {
            guard diskGB >= minimumDiskGB else { return false }
            if requiresX86 && architecture != .x86 { return false }
            // Accept offers whose sold RAM is at least the recommended tier (or exact minimum when custom-sized).
            return soldGB >= minimumSoldGB
        }
    }

    // Hub measured GiB budgets (`hub.py:7885-7893`), divided by user.slice (0.85) * reported ratio (0.95) = 0.8075.
    public static let userSliceFraction = 0.85
    public static let reportedMemoryFraction = 0.95
    public static let effectiveMemoryFraction = userSliceFraction * reportedMemoryFraction

    public static let marginSoldGB = 0.50 / effectiveMemoryFraction       // ~0.619 GB
    public static let shellAgentSoldGB = 2.75 / effectiveMemoryFraction   // ~3.406 GB
    public static let browserSoldGB = 1.25 / effectiveMemoryFraction      // ~1.548 GB
    public static let shellOffAgentSoldGB = 0.60 / effectiveMemoryFraction // ~0.743 GB
    public static let hubDedicatedSoldGB = 2.0
    public static let hubCoHostedOverheadGB = 2.0
    public static let minimumDiskGB = 20

    /// Standard sold RAM tiers (GB) offered by cloud providers.
    public static let standardTiersGB = [2, 4, 8, 16, 32, 64, 128]

    /// Raw minimum sold RAM (in GB) required for a server holding `agents`, optionally co-hosting the Hub.
    /// Returns `nil` if the placement violates a hard invariant (a Browser agent placed on the Hub server).
    public static func minimumSoldGB(hasHub: Bool, agents: [AgentSpec]) -> Double? {
        if hasHub && agents.contains(where: \.browser) { return nil }
        if hasHub && agents.isEmpty { return hubDedicatedSoldGB }
        guard !agents.isEmpty else { return hubDedicatedSoldGB }

        let shellCount = agents.filter(\.shell).count
        let shellOffCount = agents.count - shellCount
        let browserCount = agents.filter(\.browser).count

        // Documented single-agent exception: 1 Shell agent with no Browser and no Hub fits on a 4 GB plan
        // (raw bound is 4.025 GB, ~20 MiB over 4 GB).
        if !hasHub && shellCount == 1 && shellOffCount == 0 && browserCount == 0 {
            return 4.0
        }

        let hubExtra = hasHub ? hubCoHostedOverheadGB : 0.0
        let raw = hubExtra
            + marginSoldGB
            + Double(shellCount) * shellAgentSoldGB
            + Double(browserCount) * browserSoldGB
            + Double(shellOffCount) * shellOffAgentSoldGB
        return (raw * 100).rounded(.up) / 100
    }

    /// Next standard cloud RAM tier (in GB) that satisfies `minimumSoldGB`, or nil if invalid.
    public static func recommendedTierGB(hasHub: Bool, agents: [AgentSpec]) -> Int? {
        guard let need = minimumSoldGB(hasHub: hasHub, agents: agents) else { return nil }
        return nextTierGB(for: need)
    }

    /// Smallest standard RAM tier >= `soldGB` (rounding up to the next power-of-two tier above 128 GB).
    public static func nextTierGB(for soldGB: Double) -> Int {
        if let tier = standardTiersGB.first(where: { Double($0) >= soldGB }) {
            return tier
        }
        var tier = 256
        while Double(tier) < soldGB { tier *= 2 }
        return tier
    }

    /// Builds a valid `ServerPlan` for one server, or returns `nil` if invariants are violated (e.g. Browser on Hub).
    public static func serverPlan(hasHub: Bool, agents: [AgentSpec]) -> ServerPlan? {
        guard let need = minimumSoldGB(hasHub: hasHub, agents: agents) else { return nil }
        return ServerPlan(
            hasHub: hasHub,
            agents: agents,
            minimumSoldGB: need,
            recommendedTierGB: nextTierGB(for: need),
            requiresX86: agents.contains(where: \.browser),
            minimumDiskGB: minimumDiskGB
        )
    }

    /// Automatically packs a fleet's agents into right-sized Linux servers without swap stalls.
    ///
    /// - Parameters:
    ///   - agents: All agents in the fleet (manager, leads, workers).
    ///   - allowManagerOnHub: Only when the owner explicitly chose to co-host the manager on the Hub server
    ///     (`hub.py` requires the owner's press); otherwise the Hub gets its own dedicated 2 GB server.
    ///   - maxWorkerTierGB: Soft ceiling per worker server (default 16 GB) so medium fleets scale cleanly across
    ///     parallel servers rather than piling everything onto one huge node.
    public static func planFleet(
        agents: [AgentSpec],
        allowManagerOnHub: Bool = false,
        maxWorkerTierGB: Int = 16
    ) -> [ServerPlan] {
        let cap = Double(max(4, maxWorkerTierGB))
        let manager = agents.first(where: \.isManager)
        var remaining = agents.filter { !$0.isManager }

        var plans: [ServerPlan] = []
        if allowManagerOnHub, let manager {
            // Co-host Hub + Manager (8 GB tier), optionally tucking non-browser Shell-off workers that still fit 8 GB.
            var hubAgents = [manager]
            var idx = 0
            while idx < remaining.count {
                let candidate = remaining[idx]
                if !candidate.shell && !candidate.browser,
                   let need = minimumSoldGB(hasHub: true, agents: hubAgents + [candidate]),
                   need <= 8.0 {
                    hubAgents.append(candidate)
                    remaining.remove(at: idx)
                } else {
                    idx += 1
                }
            }
            if let hubPlan = serverPlan(hasHub: true, agents: hubAgents) {
                plans.append(hubPlan)
            }
        } else {
            // Dedicated 2 GB Hub server; manager packs with regular servers.
            if let hubPlan = serverPlan(hasHub: true, agents: []) {
                plans.append(hubPlan)
            }
            if let manager {
                remaining.insert(manager, at: 0)
            }
        }

        // First-fit decreasing bin packing by per-agent RAM weight (Browser+Shell heaviest first) inside `cap`.
        let sorted = remaining.sorted { weight(of: $0) > weight(of: $1) }
        var buckets: [[AgentSpec]] = []
        for agent in sorted {
            var placed = false
            for i in buckets.indices {
                if let need = minimumSoldGB(hasHub: false, agents: buckets[i] + [agent]), need <= cap {
                    buckets[i].append(agent)
                    placed = true
                    break
                }
            }
            if !placed {
                buckets.append([agent])
            }
        }

        for bucket in buckets {
            if let plan = serverPlan(hasHub: false, agents: bucket) {
                plans.append(plan)
            }
        }
        return plans
    }

    private static func weight(of agent: AgentSpec) -> Double {
        (agent.shell ? shellAgentSoldGB : shellOffAgentSoldGB) + (agent.browser ? browserSoldGB : 0)
    }
}
