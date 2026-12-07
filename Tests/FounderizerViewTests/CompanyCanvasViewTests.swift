import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **Visual & behavioral verification of the Living Company Onboarding & Canvas views** (Wave 2D + Wave 6B):
/// renders every new native macOS SwiftUI screen off-screen inside `ViewHost.onMainLoop`, asserts key visible
/// strings via macOS Vision (catching clipping, truncation, and zero-contrast regressions), and exports Retina PNGs
/// to `FOUNDERIZER_PICTURES` when set so every screen is visually inspected before shipping.
@Suite(.serialized, .timeLimit(.minutes(10))) struct CompanyCanvasViewTests {
    @Test func allCompanyOnboardingAndCanvasScreensRenderWholeWithoutClipping() async throws {
        let (missed, screen) = try await ViewHost.onMainLoop(limit: 240) { () throws -> [String] in
            var missed: [String] = []

            // 1. Day-0 Entry (zero API dropdown, living Signal wall, Open in Claude/Codex)
            let detected: [DetectedLocalAI] = [
                DetectedLocalAI(cli: .claude, executablePath: "/opt/homebrew/bin/claude", desktopAppInstalled: true),
                DetectedLocalAI(cli: .codex, executablePath: "/opt/homebrew/bin/codex", desktopAppInstalled: true),
            ]
            missed += try Self.check(
                view: DayZeroEntryView(
                    initialInput: "costastudio.com",
                    detectedAIs: detected,
                    onBuildTeam: { _, _ in },
                    onStartBlank: { _ in }
                ),
                size: NSSize(width: 1180, height: 760),
                picture: "01-dayzero-entry.png",
                words: ["Your own team", "agents.", "Build my team", "Start blank", "Open in Claude", "Open in Codex"]
            )

            // 2. Continuous Zero-Cut Morph (mid-transition)
            let starter = CompanyCanvasState(companyName: "Costa Studio", template: .agency)
            missed += try Self.check(
                view: CompanyMorphView(state: starter, initialProgress: 0.72, autoPlay: false),
                size: NSSize(width: 1240, height: 760),
                picture: "02-morph-mid.png",
                words: ["Costa Studio", "Juno", "Marco", "Iris"]
            )

            // 3. Living Company Canvas (Step 1: Team + Nameless Always-On Chat with Decision Card + Bottom Continue)
            var canvasWithCard = starter
            let card = CanvasDecisionCard(
                id: "card-mkt",
                prompt: "Add Marketing lead under Juno?",
                acceptLabel: "Apply",
                skipLabel: "Skip",
                operations: [
                    .addAgent(
                        id: "elena",
                        displayName: "Elena",
                        role: .lead,
                        title: "Marketing Lead",
                        instructions: "Plan campaigns and announcements.",
                        reportsTo: "manager",
                        capabilities: [.shell, .web]
                    )
                ]
            )
            canvasWithCard.cards = [card]
            let chat = [
                CompanyChatEntry(author: .assistant, text: "Here is a starter team for Costa Studio. Tell me what to add or adjust."),
                CompanyChatEntry(author: .owner, text: "Add a Marketing lead"),
                CompanyChatEntry(author: .assistant, text: "I can add Elena as Marketing Lead under Juno.", cardID: card.id),
            ]
            missed += try Self.check(
                view: CompanyCanvasView(state: .constant(canvasWithCard), initialChat: chat),
                size: NSSize(width: 1280, height: 780),
                picture: "03-company-canvas.png",
                words: ["Costa Studio", "Knowledge", "Juno", "Marco", "Continue", "Add Marketing lead under Juno?"]
            )

            // 4. Ultra-Minimal Agent Modal — Instructions tab (plain prompt ONLY)
            let sofia = starter.node(id: "sofia") ?? starter.nodes[0]
            missed += try Self.check(
                view: CompanyAgentModalView(
                    node: .constant(sofia),
                    companyName: "Costa Studio",
                    allNodes: starter.nodes,
                    initialTab: .instructions
                ),
                size: NSSize(width: 680, height: 520),
                picture: "04-agent-modal-instructions.png",
                words: ["Instructions", "Knowledge", "Apps & Email", "Model"]
            )

            // 5. Ultra-Minimal Agent Modal — Hierarchical Knowledge tab
            missed += try Self.check(
                view: CompanyAgentModalView(
                    node: .constant(sofia),
                    companyName: "Costa Studio",
                    allNodes: starter.nodes,
                    initialTab: .knowledge
                ),
                size: NSSize(width: 680, height: 560),
                picture: "05-agent-modal-knowledge.png",
                words: ["Inherited from Costa Studio", "Inherited from Marco", "Brand Voice & Tone Guide"]
            )

            // 6. Ultra-Minimal Agent Modal — Scalable Grouped AI Model Picker
            missed += try Self.check(
                view: CompanyAgentModalView(
                    node: .constant(sofia),
                    companyName: "Costa Studio",
                    allNodes: starter.nodes,
                    initialTab: .model,
                    initialModelPickerExpanded: true
                ),
                size: NSSize(width: 680, height: 640),
                picture: "06-agent-modal-model-picker.png",
                words: ["Claude Sonnet 4.6", "Gemini 2.5 Pro", "Grok 4", "Connect local model server"]
            )

            // 7a. Step 2, one decision per screen (the owner's v4 mock-up of 6 December 2026): Cloud or his own servers.
            // The prices are read without "€", which no other view test reads through Vision.
            missed += try Self.check(
                view: AutoServersLaunchView(companyName: "Costa Studio", nodes: starter.nodes),
                size: NSSize(width: 1180, height: 780),
                picture: "07a-servers-choose-hosting.png",
                words: ["Where should Costa Studio run?", "Founderizer Cloud", "From", "15/mo", "Your own servers"]
            )

            // 7b. Founderizer Cloud: the sized server cards, the fixed hub's price and the dock's Go live
            missed += try Self.check(
                view: AutoServersLaunchView(companyName: "Costa Studio", nodes: starter.nodes, initialStep: .cloudServers),
                size: NSSize(width: 1180, height: 780),
                picture: "07b-servers-cloud-summary.png",
                words: ["Your servers are ready to launch", "Hub Server", "15/mo", "Customize", "Go live"]
            )

            // 7c. Customize open: each team server's sizes, the hub fixed. Only the words in the text's own colour are
            // read: the muted 12 pt words (a size that the team cannot take, the hub's "Fixed small hub") are drawn too
            // faint for Vision.
            missed += try Self.check(
                view: AutoServersLaunchView(
                    companyName: "Costa Studio",
                    nodes: starter.nodes,
                    initialStep: .cloudServers,
                    initialCustomizing: true
                ),
                size: NSSize(width: 1180, height: 780),
                picture: "07c-servers-cloud-customize.png",
                words: ["Hub Server", "Team Server", "Done", "16 GB", "32 GB"]
            )

            // 7d. His own servers: choose a provider, with the developer clouds' real logos
            missed += try Self.check(
                view: AutoServersLaunchView(companyName: "Costa Studio", nodes: starter.nodes, initialStep: .chooseProvider),
                size: NSSize(width: 1180, height: 780),
                picture: "07d-servers-choose-provider.png",
                words: ["Choose a provider", "Amazon AWS", "Google Cloud", "Microsoft Azure", "Hetzner", "DigitalOcean",
                        "This Mac"]
            )

            // 8. The servers starting in parallel, as the caller's coordinator has them, and no "Keep editing team" (the
            // owner: "drop that keep editing, for now")
            let coord = ProvisioningCoordinator(slots: [
                .init(id: "hub", displayName: "Hub Server", providerID: "founderizer-cloud", ramGB: 4, isHubServer: true,
                      stage: .ready, firstReadingReceived: true, osUpdates: .done),
                .init(id: "team-1", displayName: "Team Server 1", providerID: "founderizer-cloud", ramGB: 16,
                      assignedAgents: ["manager", "marco"], stage: .securing, firstReadingReceived: true),
                .init(id: "team-2", displayName: "Team Server 2", providerID: "founderizer-cloud", ramGB: 8,
                      assignedAgents: ["sofia", "iris"], stage: .connecting),
            ])
            missed += try Self.check(
                view: AutoServersLaunchView(companyName: "Costa Studio", nodes: starter.nodes, liveCoordinator: coord),
                size: NSSize(width: 1180, height: 760),
                picture: "08-servers-parallel-launch.png",
                words: ["Starting your servers", "Hub Server", "Ready", "Setting up"],
                absent: ["Keep editing"]
            )

            return missed
        }

        #expect(missed.isEmpty, "Words not visible whole in Company Canvas views: \(missed)")
        #expect(screen.stayedHis)
    }

    /// **`Go live` calls the caller once for each press that the caller has not answered** (Fable's M4 of 6 December
    /// 2026): two presses with no turn of the app between them give one call while the caller holds the first; its
    /// `notStarted` (a failed create, a cancelled Checkout) gives `Go live` back; a refusal inside the call leaves it on
    /// for the very next press; and a late second `notStarted` of an earlier press frees no later one. Bugs: a double
    /// press that makes two fleets and two Checkouts, or a refused press that leaves `Go live` off for good.
    @Test func goLiveCallsOnceForEachPressThatTheCallerHasNotAnswered() async throws {
        let (calls, screen) = try await ViewHost.onMainLoop(limit: 90) { () throws -> [Int] in
            final class Presses {
                var count = 0
                var refuses = true
                var notStarted: [@MainActor () -> Void] = []
            }
            let presses = Presses()
            let view = AutoServersLaunchView(
                companyName: "Costa Studio",
                nodes: CompanyCanvasState(companyName: "Costa Studio", template: .agency).nodes,
                initialStep: .cloudServers,
                onGoLive: { _, notStarted in
                    presses.count += 1
                    if presses.refuses { notStarted() } else { presses.notStarted.append(notStarted) }
                }
            )
            let window = Self.window(showing: view, size: NSSize(width: 1180, height: 780))
            defer { ViewHost.close(window) }
            guard let goLive = try ViewHost.middle(of: "Go live", in: window) else {
                throw ViewHost.Missing(description: "the dock's Go live is not drawn")
            }
            let press = { ViewHost.click(goLive, in: window) }
            var calls: [Int] = []
            // a caller that refuses in the call: both presses of one turn reach it, so the next check reads a real press
            ViewHost.atOnce(press() + press())
            calls.append(presses.count)
            // a caller that holds the press while its create runs: the second press of the turn does nothing
            presses.refuses = false
            ViewHost.atOnce(press() + press())
            calls.append(presses.count)
            // its notStarted gives Go live back: a press takes once the view draws it on
            presses.notStarted.first?()
            ViewHost.turn(10) {
                if presses.count < 4 { ViewHost.atOnce(press()) }
                return presses.count >= 4
            }
            calls.append(presses.count)
            // the first press's notStarted, called again, does not free the press that the caller holds now
            presses.notStarted.first?()
            ViewHost.turn(2) {
                ViewHost.atOnce(press())
                return presses.count > 4
            }
            calls.append(presses.count)
            return calls
        }
        #expect(calls == [2, 3, 4, 4], "after a refused double press, a held one, notStarted, a late notStarted: \(calls)")
        #expect(screen.stayedHis)
    }

    /// The view in a window of the tests, as the app draws it: dark, with still avatars.
    @MainActor private static func window<V: View>(showing view: V, size: NSSize) -> NSWindow {
        let host = NSHostingView(
            rootView: view
                .environment(\.avatarsStill, true)
                .preferredColorScheme(.dark)
                .frame(width: size.width, height: size.height)
        )
        host.sizingOptions = []
        return ViewHost.window(showing: host, size: size)
    }

    @MainActor private static func check<V: View>(
        view: V,
        size: NSSize,
        picture: String,
        words: [String],
        absent: [String] = []
    ) throws -> [String] {
        let window = Self.window(showing: view, size: size)
        defer { ViewHost.close(window) }
        ViewHost.turn(0.25)
        var missed: [String] = []
        for phrase in words {
            if try ViewHost.middle(of: phrase, in: window, seconds: 4) == nil {
                missed.append("\(picture): \(phrase)")
            }
        }
        // read once, after the words above showed the screen whole
        for phrase in absent {
            if try ViewHost.middle(of: phrase, in: window, seconds: 0) != nil {
                missed.append("\(picture): shows \(phrase)")
            }
        }
        try ViewHost.picture(of: window, as: picture)
        return missed
    }
}

/// **Founderizer Cloud's sizes and prices on the server step** (the owner's tiers of 6 December 2026): what a server card
/// shows and what Go live sends to the one checkout.
struct CloudServerSizingTests {
    typealias Tier = AutoServersLaunchView.CloudTier

    /// A plan's memory takes the smallest tier that holds it. One tier off sells an 8 GB plan a 4 GB server, whose
    /// agents stall in swap, or a 4 GB plan an 8 GB server at €10 a month too much.
    @Test func aPlanTakesTheSmallestTierThatHoldsIt() {
        #expect(Tier.forTierGB(2) == Tier(id: "cx23", memoryGB: 4, monthlyEUR: 15))
        #expect(Tier.forTierGB(4) == Tier(id: "cx23", memoryGB: 4, monthlyEUR: 15))
        #expect(Tier.forTierGB(8) == Tier(id: "cx33", memoryGB: 8, monthlyEUR: 25))
        #expect(Tier.forTierGB(16) == Tier(id: "cx43", memoryGB: 16, monthlyEUR: 45))
        #expect(Tier.forTierGB(32) == Tier(id: "cx53", memoryGB: 32, monthlyEUR: 85))
        // a live catalog's sizes take the place of the four
        let live = [Tier(id: "cx63", memoryGB: 64, monthlyEUR: 160), Tier(id: "cx22", memoryGB: 4, monthlyEUR: 9)]
        #expect(Tier.forTierGB(2, in: live).id == "cx22")
        #expect(Tier.forTierGB(8, in: live).id == "cx63")
        // of two sizes of one memory the cheaper, as the checkout's client picks (`CloudPlatformClient.Size.forTierGB`):
        // the first of the catalog would show a price that the checkout does not bill
        let twins = [Tier(id: "cx43", memoryGB: 16, monthlyEUR: 45), Tier(id: "cpx41", memoryGB: 16, monthlyEUR: 39)]
        #expect(Tier.forTierGB(16, in: twins) == Tier(id: "cpx41", memoryGB: 16, monthlyEUR: 39))
    }

    /// Customize changes one team server's size and the month's total with it, and Go live sends the sizes in the
    /// servers' order with the hub's fixed. A total that kept the planner's sizes, a hub that took a pick, worker sizes
    /// out of order or a size too small for its agents would bill him for other servers than the cards show.
    @Test func customizingATeamServerChangesTheTotalAndTheCheckoutSizes() {
        // six Shell agents: four on a 16 GB server and two on an 8 GB one, beside the hub
        let plans = FleetSizingPlanner.planFleet(agents: (1...6).map { FleetSizingPlanner.AgentSpec(id: "agent-\($0)") })
        var selection = AutoServersLaunchView.LaunchSelection(provider: .founderizerCloud, plans: plans)
        #expect(selection.servers.map(\.name) == ["Hub Server", "Team Server 1", "Team Server 2"])
        #expect(selection.hubSize == "cx23")
        #expect(selection.workerSizes == ["cx43", "cx33"])
        #expect(selection.monthlyEUR == 85)
        #expect(Self.billed(selection, in: Tier.defaultTiers) == selection.monthlyEUR)

        let took = selection.choose(tierID: "cx53", for: "team-2")
        #expect(took)
        #expect(selection.workerSizes == ["cx43", "cx53"])
        #expect(selection.monthlyEUR == 145)
        #expect(Self.billed(selection, in: Tier.defaultTiers) == 145)

        let hubTook = selection.choose(tierID: "cx53", for: "hub")
        // four Shell agents need more than 8 GB
        let smallTook = selection.choose(tierID: "cx33", for: "team-1")
        #expect(!hubTook && !smallTook)
        #expect(selection.hubSize == "cx23")
        #expect(selection.workerSizes == ["cx43", "cx53"])
        #expect(selection.monthlyEUR == 145)

        // the view keeps only the picks, and the same picks give the same servers; the refused ones stay out
        let picked = AutoServersLaunchView.LaunchSelection(
            provider: .founderizerCloud, plans: plans, picks: ["team-2": "cx53", "hub": "cx53", "team-1": "cx33"]
        )
        #expect(picked == selection)
    }

    /// A live catalog's sizes and prices take the place of the four, also for picks made before it came, and each
    /// server's size is one of its own. Two sizes of one memory stay two choices. Sizes kept from the four, a
    /// pick found by its memory, or a server with no size of the catalog would send a checkout for other sizes or
    /// fewer servers than the cards and the total show.
    @Test func aLiveCatalogSetsEachServersSizeAndPrice() {
        let plans = FleetSizingPlanner.planFleet(agents: (1...6).map { FleetSizingPlanner.AgentSpec(id: "agent-\($0)") })
        let live = [Tier(id: "cpx31", memoryGB: 8, monthlyEUR: 20), Tier(id: "cpx41", memoryGB: 16, monthlyEUR: 38),
                    Tier(id: "ccx23", memoryGB: 16, monthlyEUR: 60), Tier(id: "cpx11", memoryGB: 2, monthlyEUR: 6)]
        let first = AutoServersLaunchView.LaunchSelection(provider: .founderizerCloud, plans: plans,
                                                          picks: ["team-2": "ccx23"])
        #expect(first.workerSizes == ["cx43", "cx33"])                // no such size in the four

        var selection = AutoServersLaunchView.LaunchSelection(provider: .founderizerCloud, plans: plans, tiers: live,
                                                              picks: ["team-2": "ccx23"])
        #expect(selection.hubSize == "cpx11")                         // the planner's hub needs 2 GB
        #expect(selection.workerSizes == ["cpx41", "ccx23"])
        #expect(selection.monthlyEUR == 6 + 38 + 60)
        #expect(Self.billed(selection, in: live) == selection.monthlyEUR)

        let took = selection.choose(tierID: "ccx23", for: "team-1")
        #expect(took)
        #expect(selection.workerSizes == ["ccx23", "ccx23"])
        #expect(selection.monthlyEUR == 6 + 60 + 60)

        // a catalog with no size of a team server's least still sends a size for each server, at the total's prices
        let small = [Tier(id: "cpx11", memoryGB: 2, monthlyEUR: 6)]
        let one = AutoServersLaunchView.LaunchSelection(provider: .founderizerCloud, plans: plans, tiers: small)
        #expect(one.workerSizes.count == 2)
        #expect(one.monthlyEUR != nil && Self.billed(one, in: small) == one.monthlyEUR)
    }

    /// The month's price of the sizes that the checkout sends, at `tiers`' prices.
    private static func billed(_ selection: AutoServersLaunchView.LaunchSelection, in tiers: [Tier]) -> Int? {
        let prices = ([selection.hubSize].compactMap { $0 } + selection.workerSizes).map { id in
            tiers.first { $0.id == id }?.monthlyEUR
        }
        return prices.contains(nil) ? nil : prices.compactMap { $0 }.reduce(0, +)
    }
}
