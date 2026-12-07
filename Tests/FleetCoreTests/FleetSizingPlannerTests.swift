import FleetCore
import Testing

/// **Fleet RAM sizing and server packing follow the measured user.slice budgets without swap stalls**
/// (`FleetSizingPlanner`, Fable 5.2 Extra audit of 5 December 2026). Each test guards a concrete bug:
/// buying 2 GB for Shell agents, putting 2 Shell agents on 4 GB, putting 2 Browser agents on 8 GB,
/// placing a Browser agent on the Hub server, or selecting an Arm server for a Browser workload.
@Suite struct FleetSizingPlannerTests {
    private func shell(_ id: String, browser: Bool = false) -> FleetSizingPlanner.AgentSpec {
        .init(id: id, isManager: false, shell: true, browser: browser)
    }

    private func closed(_ id: String) -> FleetSizingPlanner.AgentSpec {
        .init(id: id, isManager: false, shell: false, browser: false)
    }

    private func manager(_ id: String = "manager") -> FleetSizingPlanner.AgentSpec {
        .init(id: id, isManager: true, shell: true, browser: false)
    }

    /// **Every standard tier matches the exact zero-swap-stall table**, replacing the old 2 GB floor.
    @Test func standardTiersMatchMeasuredMemoryBudgets() {
        // Dedicated Hub alone stays 2 GB.
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: true, agents: []) == 2)
        // Hub + Manager requires 8 GB, never 4 GB.
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: true, agents: [manager()]) == 8)

        // 4 GB: 1 Shell agent (no Browser) or up to 4 Shell-off agents; 2 Shell agents must move up to 8 GB.
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [shell("a")]) == 4)
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [closed("a"), closed("b"), closed("c"), closed("d")]) == 4)
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [shell("a"), shell("b")]) == 8)

        // 8 GB: 2 Shell agents, or 1 Shell+Browser with up to 3 Shell-off; 2 Shell+Browser must move up to 16 GB.
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [shell("a", browser: true), closed("b"), closed("c"), closed("d")]) == 8)
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [shell("a", browser: true), shell("b", browser: true)]) == 16)

        // 16 GB: 4 Shell with 1 Browser, or 3 Shell each with Browser.
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [shell("a", browser: true), shell("b"), shell("c"), shell("d")]) == 16)
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: [shell("a", browser: true), shell("b", browser: true), shell("c", browser: true)]) == 16)

        // 32 GB: 9 Shell agents, or 6 Shell each with Browser.
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: (1...9).map { shell("s\($0)") }) == 32)
        #expect(FleetSizingPlanner.recommendedTierGB(hasHub: false, agents: (1...6).map { shell("b\($0)", browser: true) }) == 32)
    }

    /// **Hard invariants refuse Browser on the Hub and refuse Arm servers for Browser workloads.**
    @Test func invariantsRefuseBrowserOnHubAndArmForBrowser() throws {
        // Browser on the Hub server is forbidden (`hub.py` `browser_server`).
        #expect(FleetSizingPlanner.minimumSoldGB(hasHub: true, agents: [shell("scout", browser: true)]) == nil)
        #expect(FleetSizingPlanner.serverPlan(hasHub: true, agents: [manager(), shell("scout", browser: true)]) == nil)

        // A worker server with Browser requires x86 and rejects Arm offers even with ample RAM.
        let browserServer = try #require(FleetSizingPlanner.serverPlan(hasHub: false, agents: [shell("scout", browser: true)]))
        #expect(browserServer.requiresX86)
        #expect(browserServer.recommendedTierGB == 8)
        #expect(!browserServer.fits(soldGB: 16, architecture: .arm, diskGB: 40))
        #expect(browserServer.fits(soldGB: 8, architecture: .x86, diskGB: 40))
        #expect(!browserServer.fits(soldGB: 4, architecture: .x86, diskGB: 40))
        #expect(!browserServer.fits(soldGB: 8, architecture: .x86, diskGB: 10))

        // A server without Browser accepts both x86 and Arm offers.
        let plainServer = try #require(FleetSizingPlanner.serverPlan(hasHub: false, agents: [shell("coder")]))
        #expect(!plainServer.requiresX86)
        #expect(plainServer.fits(soldGB: 4, architecture: .arm, diskGB: 20))
        #expect(plainServer.fits(soldGB: 4, architecture: .x86, diskGB: 20))
    }

    /// **Automatic fleet packing separates Hub from Browser agents and respects the owner's co-hosting choice.**
    @Test func planFleetPacksAgentsWithoutViolatingHubOrMemoryBounds() {
        let team = [
            manager("juno"),
            shell("marco", browser: true),
            shell("sofia"),
            shell("leo"),
            closed("iris"),
            shell("clara"),
        ]

        // Default (allowManagerOnHub: false): dedicated 2 GB Hub + right-sized worker servers, zero browsers on Hub.
        let dedicated = FleetSizingPlanner.planFleet(agents: team, allowManagerOnHub: false, maxWorkerTierGB: 16)
        #expect(dedicated.first?.hasHub == true)
        #expect(dedicated.first?.recommendedTierGB == 2)
        #expect(dedicated.first?.agents.isEmpty == true)
        #expect(dedicated.flatMap(\.agents).map(\.id).sorted() == team.map(\.id).sorted())
        #expect(dedicated.allSatisfy { !$0.hasHub || !$0.agents.contains(where: \.browser) })

        // Co-hosted Hub+Manager (owner explicitly opted in): Hub holds Manager + Shell-off worker on 8 GB, never Browser.
        let cohosted = FleetSizingPlanner.planFleet(agents: team, allowManagerOnHub: true, maxWorkerTierGB: 16)
        #expect(cohosted.first?.hasHub == true)
        #expect(cohosted.first?.recommendedTierGB == 8)
        #expect(cohosted.first?.agents.map(\.id).contains("juno") == true)
        #expect(cohosted.first?.agents.map(\.id).contains("iris") == true)
        #expect(cohosted.first?.agents.contains(where: \.browser) == false)
        #expect(cohosted.flatMap(\.agents).map(\.id).sorted() == team.map(\.id).sorted())
    }
}
