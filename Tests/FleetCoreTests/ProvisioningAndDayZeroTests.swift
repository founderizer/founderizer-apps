import Foundation
import Testing
@testable import FleetCore

struct ProvisioningCoordinatorTests {
    @Test func parallelBatchRespectsHubFirstAndConcurrencyCap() {
        var slots: [ProvisioningCoordinator.ServerSlot] = [
            .init(id: "hub", displayName: "Costa Studio Hub", providerID: "hetzner", ramGB: 2, isHubServer: true)
        ]
        for i in 1...10 {
            slots.append(.init(id: "app-\(i)", displayName: "Worker Server \(i)", providerID: "hetzner", ramGB: 8, assignedAgents: ["agent-\(i)"]))
        }
        var coord = ProvisioningCoordinator(slots: slots)
        // Hub must boot first before workers join
        let firstBatch = coord.claimNextBatch()
        #expect(firstBatch == ["hub"])
        let emptyWhileHubBoots = coord.claimNextBatch()
        #expect(emptyWhileHubBoots.isEmpty)

        // Hub receives first reading with background security updates -> immediately ready!
        coord.markConnecting(serverID: "hub")
        _ = coord.recordReading(serverID: "hub", osUpdates: .running)
        #expect(coord.slots[0].stage == .ready)
        #expect(coord.slots[0].updatesFinishingInBackground)

        // Now up to maxConcurrentJoins (8) workers start in parallel
        let batch = coord.claimNextBatch()
        #expect(batch.count == ProvisioningCoordinator.maxConcurrentJoins)
        #expect(coord.activeCount == 8)
        let overflowBatch = coord.claimNextBatch()
        #expect(overflowBatch.isEmpty)
    }

    @Test func browserAttachmentDefersUntilFirstReadingAndRejectsArmOrHub() {
        var coord = ProvisioningCoordinator(slots: [
            .init(id: "web-1", displayName: "Sales Server", providerID: "hetzner", ramGB: 8,
                  architecture: .x86_64, assignedAgents: ["marco"], pendingBrowserAgents: ["marco"]),
            .init(id: "arm-1", displayName: "ARM Server", providerID: "hetzner", ramGB: 8,
                  architecture: .arm64, assignedAgents: ["sofia"], pendingBrowserAgents: ["sofia"]),
        ])
        _ = coord.claimNextBatch()
        coord.markConnecting(serverID: "web-1")
        coord.markConnecting(serverID: "arm-1")

        // Before first reading, Browser cannot attach (prevents hub browser_room_unknown)
        #expect(!coord.slots[0].canAttachBrowserNow)

        // First reading arrives on x86_64 -> Browser attachment becomes ready while stage stays .securing
        let attachWeb = coord.recordReading(serverID: "web-1", osUpdates: .running)
        #expect(attachWeb)
        #expect(coord.slots[0].canAttachBrowserNow)
        #expect(coord.slots[0].stage == .securing)

        // Attaching Browser completes readiness even while os_updates runs in background
        coord.markBrowserAttached(serverID: "web-1")
        #expect(coord.slots[0].stage == .ready)
        #expect(coord.slots[0].updatesFinishingInBackground)

        // ARM64 server with Browser agent fails cleanly with calm explanation
        let attachArm = coord.recordReading(serverID: "arm-1", osUpdates: .done)
        #expect(!attachArm)
        if case .needsAttention(let msg) = coord.slots[1].stage {
            #expect(msg.contains("x86 Linux"))
        } else {
            Issue.record("Expected needsAttention for ARM Browser server")
        }
    }

    @Test func failureRetryIsolatesSingleServerWithoutDisturbingHealthyServers() {
        var coord = ProvisioningCoordinator(slots: [
            .init(id: "s1", displayName: "Server 1", providerID: "aws", ramGB: 8),
            .init(id: "s2", displayName: "Server 2", providerID: "aws", ramGB: 8),
        ])
        _ = coord.claimNextBatch()
        coord.markConnecting(serverID: "s1")
        coord.recordReading(serverID: "s1", osUpdates: .done)
        coord.markNeedsAttention(serverID: "s2", message: "Region temporarily out of capacity")

        #expect(coord.readyCount == 1)
        #expect(coord.failedCount == 1)
        let retried = coord.retry(serverID: "s2")
        #expect(retried)
        let retryBatch = coord.claimNextBatch()
        #expect(retryBatch == ["s2"])
        #expect(coord.slots[0].stage == .ready)
        #expect(coord.slots[1].attempts == 2)
    }
}

struct DayZeroIntelligenceTests {
    @Test func finderSafeCLIDetectionFindsHomebrewAndDesktopApps() {
        let detected = LocalAICLIDetector.detect(
            homeDirectory: "/tmp/example-home",
            pathEnv: "/usr/bin:/bin",
            isExecutable: { $0 == "/opt/homebrew/bin/claude" || $0 == "/tmp/example-home/.local/bin/grok" },
            isBundleInstalled: { $0 == DoItApp.codex.bundleIdentifier }
        )
        let byCLI = Dictionary(uniqueKeysWithValues: detected.map { ($0.cli, $0) })
        #expect(byCLI[.claude]?.executablePath == "/opt/homebrew/bin/claude")
        #expect(byCLI[.claude]?.isAvailable == true)
        #expect(byCLI[.codex]?.executablePath == nil)
        #expect(byCLI[.codex]?.desktopAppInstalled == true)
        #expect(byCLI[.codex]?.isAvailable == true)
        #expect(byCLI[.grok]?.executablePath == "/tmp/example-home/.local/bin/grok")
        #expect(byCLI[.gemini]?.isAvailable == false)
    }

    @Test func deepLinkSanitizesWebsitePerV4M10AndBuildsDoItPress() {
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("costastudio.com") == "https://costastudio.com")
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("https://costastudio.com/about") == "https://costastudio.com/about")
        // Block loopback, private IPs, CGNAT, and .local per V4-M10
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("http://127.0.0.1:8080") == nil)
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("http://100.64.0.1") == nil)
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("http://192.168.1.5") == nil)
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("http://macbook.local") == nil)
        #expect(DayZeroDeepLink.sanitizedPublicWebsite("http://localhost:3000") == nil)

        let press = DayZeroDeepLink.press(.claude, companyName: "Costa Studio", website: "costastudio.com")
        if case .open(let url) = press {
            #expect(url.absoluteString.hasPrefix("claude://code/new?q="))
            #expect(url.absoluteString.contains("Costa%20Studio"))
            #expect(url.absoluteString.contains("costastudio.com"))
        } else {
            Issue.record("Expected direct claude:// open link")
        }
    }

    @Test func deterministicCommandEngineEmitsDecisionCardsAndGuardsSecretsAndManager() {
        let team: [DayZeroCommandEngine.AgentSummary] = [
            .init(id: "juno", name: "Juno", role: "Manager", isManager: true),
            .init(id: "marco", name: "Marco", role: "Sales Lead", isManager: false),
            .init(id: "leo", name: "Leo", role: "Outbound", isManager: false),
        ]

        // Secret leak refused
        let leak = DayZeroCommandEngine.propose(message: "Use sk-ant-api03-secretvalue12345", agents: team)
        #expect(leak.refusedForSecret)
        #expect(leak.operations.isEmpty)

        // Manager cannot be removed or given a human invite (V5-M4)
        let rmMgr = DayZeroCommandEngine.propose(message: "Remove Juno", agents: team)
        #expect(rmMgr.operations.isEmpty)
        let inviteMgr = DayZeroCommandEngine.propose(message: "Invite human to manager", agents: team)
        #expect(inviteMgr.operations.isEmpty)

        // Add Marketing lead emits Decision Card with Add operation
        let addMkt = DayZeroCommandEngine.propose(message: "Add a Marketing lead", agents: team)
        #expect(addMkt.cardTitle != nil)
        #expect(addMkt.operations.count == 1)
        if case .addAgent(let name, let role, let reportsTo, _) = addMkt.operations[0] {
            #expect(name == "Elena")
            #expect(role == "Marketing Lead")
            #expect(reportsTo == "juno")
        } else {
            Issue.record("Expected addAgent operation")
        }

        // Remove worker emits Decision Card
        let rmLeo = DayZeroCommandEngine.propose(message: "Remove Leo", agents: team)
        #expect(rmLeo.operations == [.removeAgent(id: "leo")])

        // Rename & switch provider emit clean operations
        let ren = DayZeroCommandEngine.propose(message: "Rename Leo to Mateo", agents: team)
        #expect(ren.operations == [.renameAgent(id: "leo", newName: "Mateo")])

        let sw = DayZeroCommandEngine.propose(message: "Switch Marco to Gemini", agents: team)
        #expect(sw.operations == [.switchModel(id: "marco", providerHint: "Gemini")])
    }
}
