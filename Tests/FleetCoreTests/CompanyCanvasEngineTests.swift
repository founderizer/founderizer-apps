import XCTest
@testable import FleetCore

final class CompanyCanvasEngineTests: XCTestCase {
    func testTemplateMorphCoordinatesAreDeterministicAndRespectManualPositions() throws {
        var state = CompanyCanvasState(companyName: "Costa Studio", websiteHost: "costastudio.com", template: .agency)
        let first = state.morphCoordinates(canvasWidth: 960, canvasHeight: 640)
        let second = state.morphCoordinates(canvasWidth: 960, canvasHeight: 640)
        XCTAssertEqual(first, second)
        XCTAssertEqual(first.count, 4)
        // Manager sits above its direct reports, which sit above level-2 workers.
        XCTAssertLessThan(first["manager"]!.y, first["marco"]!.y)
        XCTAssertLessThan(first["marco"]!.y, first["sofia"]!.y)

        // Manual drag updates persist cleanly and override auto-layout for that node only.
        try state.apply(.moveAgent(id: "marco", to: CanvasPoint(x: 412, y: 288)))
        let afterMove = state.morphCoordinates(canvasWidth: 960, canvasHeight: 640)
        XCTAssertEqual(afterMove["marco"], CanvasPoint(x: 412, y: 288))
        XCTAssertEqual(state.payloadPositions(), ["marco": CanvasPoint(x: 412, y: 288)])

        // Non-finite or out-of-bounds coordinates are rejected.
        XCTAssertThrowsError(try state.apply(.moveAgent(id: "marco", to: CanvasPoint(x: .nan, y: 10)))) { err in
            XCTAssertEqual(err as? CanvasOperationError, .invalidCoordinate)
        }
        XCTAssertThrowsError(try state.apply(.moveAgent(id: "marco", to: CanvasPoint(x: 250_000, y: 10)))) { err in
            XCTAssertEqual(err as? CanvasOperationError, .invalidCoordinate)
        }
    }

    func testReparentingDeleteInlineEditAndHumanInviteRules() throws {
        var state = CompanyCanvasState(companyName: "Costa Studio", template: .agency)
        // Inline hover-pencil update edits one field without disturbing others.
        try state.apply(.updateDetails(id: "marco", displayName: "Marco R.", title: nil, instructions: "Own outbound too."))
        XCTAssertEqual(state.node(id: "marco")?.displayName, "Marco R.")
        XCTAssertEqual(state.node(id: "marco")?.title, "Sales Lead")
        XCTAssertEqual(state.node(id: "marco")?.instructions, "Own outbound too.")

        // V5-M4: Manager never accepts human invites; workers and leads capture work email only.
        XCTAssertFalse(state.node(id: "manager")!.mayInviteHuman)
        XCTAssertNil(state.node(id: "manager")!.humanInvitePrompt)
        XCTAssertEqual(state.node(id: "marco")!.humanInvitePrompt, "Invite human to manage branch")
        XCTAssertEqual(state.node(id: "sofia")!.humanInvitePrompt, "Invite human to join this team")

        XCTAssertThrowsError(try state.apply(.inviteHuman(agentId: "manager", email: "ana@costastudio.com"))) { err in
            XCTAssertEqual(err as? CanvasOperationError, .managerCannotInviteHuman)
        }
        XCTAssertThrowsError(try state.apply(.inviteHuman(agentId: "marco", email: "not-an-email"))) { err in
            XCTAssertEqual(err as? CanvasOperationError, .invalidEmail)
        }
        try state.apply(.inviteHuman(agentId: "marco", email: "  Ana@CostaStudio.com "))
        XCTAssertEqual(state.node(id: "marco")?.invitedEmail, "ana@costastudio.com")
        try state.apply(.clearHumanInvite(agentId: "marco"))
        XCTAssertNil(state.node(id: "marco")?.invitedEmail)

        // Removing a lead reparents its children cleanly to the lead's parent (manager).
        try state.apply(.removeAgent(id: "marco"))
        XCTAssertNil(state.node(id: "marco"))
        XCTAssertEqual(state.node(id: "sofia")?.reportsTo, "manager")
        XCTAssertThrowsError(try state.apply(.removeAgent(id: "manager"))) { err in
            XCTAssertEqual(err as? CanvasOperationError, .cannotRemoveManager)
        }

        // Cycle protection when reparenting nested leads.
        try state.apply(.addAgent(id: "ops", displayName: "Ops Lead", role: .lead, title: "Ops", instructions: "", reportsTo: "manager", capabilities: [.shell]))
        try state.apply(.addAgent(id: "subops", displayName: "Sub Lead", role: .lead, title: "Sub", instructions: "", reportsTo: "ops", capabilities: [.shell]))
        XCTAssertThrowsError(try state.apply(.reparentAgent(id: "ops", reportsTo: "subops"))) { err in
            XCTAssertEqual(err as? CanvasOperationError, .reparentCycle)
        }
    }

    func testDecisionCardAppliesAtomicallyAndRollsBackOnError() throws {
        var state = CompanyCanvasState(companyName: "Costa Studio", template: .blank)
        let goodCard = CanvasDecisionCard(
            id: "c1",
            prompt: "Add a Sales branch under Juno?",
            acceptLabel: "Add branch",
            skipLabel: "Skip",
            operations: [
                .addAgent(id: "marco", displayName: "Marco", role: .lead, title: "Sales Lead", instructions: "Lead sales", reportsTo: "manager", capabilities: [.shell, .web]),
                .addAgent(id: "sofia", displayName: "Sofía", role: .worker, title: "Proposals", instructions: "Draft quotes", reportsTo: "marco", capabilities: [.shell]),
            ]
        )
        let badCard = CanvasDecisionCard(
            id: "c2",
            prompt: "Broken batch",
            operations: [
                .addAgent(id: "leo", displayName: "Leo", role: .worker, title: "Analyst", instructions: "", reportsTo: "manager", capabilities: [.shell]),
                .inviteHuman(agentId: "manager", email: "boss@costastudio.com"),
            ]
        )
        state.cards = [goodCard, badCard]

        try state.acceptCard(id: "c1")
        XCTAssertEqual(state.cards[0].status, .accepted)
        XCTAssertNotNil(state.node(id: "marco"))
        XCTAssertEqual(state.node(id: "sofia")?.reportsTo, "marco")

        // Atomic rollback: Leo must NOT exist after c2 fails on step 2.
        XCTAssertThrowsError(try state.acceptCard(id: "c2"))
        XCTAssertNil(state.node(id: "leo"))
        XCTAssertEqual(state.cards[1].status, .pending)

        try state.skipCard(id: "c2")
        XCTAssertEqual(state.cards[1].status, .skipped)
    }

    func testSafeWebsiteURLBlocksLocalAndPrivateHosts() {
        XCTAssertEqual(SafeWebsiteURL.parse("costastudio.com")?.absoluteString, "https://costastudio.com")
        XCTAssertEqual(SafeWebsiteURL.parse("https://www.costastudio.com/about")?.host, "www.costastudio.com")
        for blocked in [
            "localhost", "http://localhost:8765", "my-mac.local", "printer.internal", "intranet",
            "127.0.0.1", "http://10.0.0.5", "http://172.16.0.1", "http://192.168.1.1",
            "http://169.254.169.254/latest/meta-data", "http://100.64.0.1:8000",
            "http://[::1]:8080", "http://[fd00::1]/", "not a url", "",
        ] {
            XCTAssertNil(SafeWebsiteURL.parse(blocked), "Should block \(blocked)")
        }
    }

    func testModelPickerSearchAndPerAgentEligibility() {
        let entries = [
            ModelPickerEntry(id: "claude-sonnet", group: .anthropic, displayName: "Claude Sonnet", runtime: "claude", modelID: "claude-sonnet"),
            ModelPickerEntry(id: "codex-gpt", group: .openai, displayName: "Codex Default", runtime: "codex", modelID: "gpt-6"),
            ModelPickerEntry(id: "gemini-pro", group: .google, displayName: "Gemini Pro", runtime: "opencode", accountID: "gem", accountTitle: "Gemini", modelID: "google/gemini-pro"),
            ModelPickerEntry(id: "grok-4", group: .xai, displayName: "Grok", runtime: "grok", accountID: "xai", accountTitle: "xAI", modelID: "grok-4"),
            ModelPickerEntry(id: "local-qwen", group: .localServer, displayName: "Qwen 32B (Spark)", runtime: "opencode", accountID: "spark", accountTitle: "Spark GPU", modelID: "own/qwen-32b", isLocalServer: true),
        ]

        // Manager view honestly marks ACP models with ACP Manager parity caption.
        let mgrSections = ModelPickerCatalog.sections(
            entries: entries,
            query: "",
            currentRuntime: "claude",
            currentAccountID: nil,
            currentModelID: "claude-sonnet",
            blockersByRuntime: ["grok": ["manager_not_supported"], "opencode": ["manager_not_supported"]]
        )
        XCTAssertEqual(mgrSections.map(\.group), [.anthropic, .openai, .google, .xai, .localServer])
        let grokRow = mgrSections.first(where: { $0.group == .xai })!.rows[0]
        XCTAssertFalse(grokRow.isAvailable)
        XCTAssertEqual(grokRow.unavailableReason, "Available after ACP Manager parity")

        // Multi-token search narrows cleanly to local server models.
        let filtered = ModelPickerCatalog.sections(
            entries: entries,
            query: "spark qwen",
            currentRuntime: "claude",
            currentAccountID: nil,
            currentModelID: "claude-sonnet",
            blockersByRuntime: [:]
        )
        XCTAssertEqual(filtered.count, 1)
        XCTAssertEqual(filtered[0].group, .localServer)
        XCTAssertTrue(filtered[0].rows[0].isAvailable)
    }
}
