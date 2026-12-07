import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The presses of the setup pages, as one state each** (the explicit state machines of the sign-in wizard, Add agent
/// and the pages after Other models). Each test names the fault of the loose fields that it catches. Example data only.
@MainActor struct SetupPressStateTests {
    private static func login(id: Int, state: String, updated: Double, wants: Bool = true,
                              runtime: String = "claude") throws -> MachineLogin {
        try JSONDecoder().decode(MachineLogin.self, from: Data("""
        {"id": \(id), "runtime": "\(runtime)", "state": "\(state)", "detail": null, "started_at": 1,
         "updated_at": \(updated),
         "url": "https://claude.ai/login", "shows_code": null, "wants_code": \(wants)}
        """.utf8))
    }

    /// **Try again after a failed sign-in follows the new one** (`SignInPress`). The bug that it catches: the page kept
    /// the failed sign-in as its own, so the new one was never taken and the page fell back to its first step.
    @Test func tryAgainFollowsTheNewSignInAndNeverTheFailedOne() throws {
        var press = SignInPress()
        press.read(try Self.login(id: 1, state: "needs_owner", updated: 2))
        #expect(press.mine == 1)
        // It failed; Try again.
        let first = press.pressStart(current: 1)
        let second = press.pressStart(current: 1)
        #expect(first)
        #expect(!second, "a second press while one is on its way starts nothing")
        press.started(refusal: nil)
        press.read(try Self.login(id: 1, state: "failed", updated: 3))
        #expect(press.mine == nil && press.starts, "the failed sign-in is not the new one")
        press.read(try Self.login(id: 2, state: "starting", updated: 4))
        #expect(press.mine == 2 && press.stage == .idle)
    }

    /// A start that the hub refused keeps the sign-in before, with the hub's words; one that the machine never answers
    /// stops waiting after a count of reads.
    @Test func aRefusedOrUnansweredStartGoesBackToTheSignInBefore() throws {
        var press = SignInPress()
        press.read(try Self.login(id: 1, state: "needs_owner", updated: 2))
        let refusedStart = press.pressStart(current: 1)
        #expect(refusedStart)
        press.started(refusal: "Refused.")
        #expect(press.mine == 1 && press.refusal == "Refused." && press.stage == .idle)
        let unanswered = press.pressStart(current: 1)
        #expect(unanswered)
        press.started(refusal: nil)
        for _ in 0..<SignInPress.awaitsMost { press.read(try Self.login(id: 1, state: "failed", updated: 3)) }
        #expect(press.mine == 1 && press.stage == .idle && press.refusal == nil)
    }

    /// **A page with no sign-in of its own goes back to none**, never to the machine's newest sign-in, which can be an
    /// old one that ended or one of another provider. The bug that it catches: Switch account refused by the hub (a
    /// task is open) left the page on the machine's old finished sign-in, which said "signed in" with no refusal; and
    /// a start that the machine never answered did the same.
    @Test func aPageWithNoSignInOfItsOwnGoesBackToNoneAndNotToTheMachinesNewest() throws {
        var press = SignInPress()
        let old = try Self.login(id: 7, state: "done", updated: 5)
        press.read(old)
        #expect(press.mine == nil, "an old finished sign-in is history and no page of this wizard")
        let refused = press.pressStart(current: old.id)
        #expect(refused)
        press.started(refusal: "A sign-out stops it, so finish or stop that first.")
        #expect(press.mine == nil && press.refusal != nil && press.stage == .idle)
        let unanswered = press.pressStart(current: old.id)
        #expect(unanswered)
        press.started(refusal: nil)
        for _ in 0..<SignInPress.awaitsMost { press.read(old) }
        #expect(press.mine == nil && press.stage == .idle)
        press.read(try Self.login(id: 8, state: "starting", updated: 6))
        #expect(press.mine == 8, "a sign-in that comes late is still the page's")
    }

    /// **A press takes the open sign-in that the hub gives it** (a provider starts no second sign-in while one is
    /// live, so the hub answers a start with the open one). The bug that it catches: the page's own sign-in had
    /// failed, another way (a tool, the PC, a server's job) had started one that waits for the owner, and each press
    /// waited 5 reads and fell back to the failed one, so the page never showed the open sign-in's link.
    /// On the agent's own page that is also an open sign-in of another provider: the one of a change of the agent's
    /// provider that is under way (Claude Code to Codex), which the page's own provider does not name yet.
    @Test func aPressTakesTheOpenSignInThatTheHubGivesIt() throws {
        var press = SignInPress()
        press.read(try Self.login(id: 5, state: "needs_owner", updated: 2))
        press.read(try Self.login(id: 5, state: "failed", updated: 3))
        #expect(press.mine == 5)
        let open = try Self.login(id: 6, state: "needs_owner", updated: 4, runtime: "codex")
        let pressed = press.pressStart(current: open.id)
        #expect(pressed)
        press.started(refusal: nil)
        press.read(open)
        #expect(press.mine == 6 && press.stage == .idle)
    }

    /// **On a page opened for a provider, a press never takes an open sign-in of another one** (the page of Codex for
    /// an agent on Claude Code, after its own Codex sign-in failed). The bug that it catches: a Codex press took the
    /// agent's open Claude sign-in as its own and showed its link.
    @Test func aPressNeverTakesAnOpenSignInOfAnotherProvider() throws {
        var press = SignInPress()
        press.read(try Self.login(id: 4, state: "needs_owner", updated: 2, runtime: "codex"))
        press.read(try Self.login(id: 4, state: "failed", updated: 3, runtime: "codex"))
        let claude = try Self.login(id: 6, state: "needs_owner", updated: 4)
        press.read(claude)
        #expect(press.mine == 4)
        let pressed = press.pressStart(current: claude.id, asked: "codex")
        #expect(pressed)
        press.started(refusal: nil)
        press.read(claude)
        #expect(press.mine == nil && press.starts, "the open sign-in is Claude's")
        press.read(try Self.login(id: 9, state: "starting", updated: 5, runtime: "codex"))
        #expect(press.mine == 9 && press.stage == .idle)
    }

    /// **An open sign-in of its provider that takes the place of the page's own is the page's** (`SignInPress.read`): a
    /// server's job or the agent's setup started it again. The bug that it catches: the page followed the sign-in that
    /// went, and fell back to its first step while the new one waited for the owner. An open sign-in of another
    /// provider is never taken so.
    @Test func anOpenSignInThatTakesThePlaceOfThePagesOwnIsThePages() throws {
        var press = SignInPress()
        let first = try Self.login(id: 3, state: "needs_owner", updated: 2)
        press.read(first)
        let sent = press.pressSend(first)
        #expect(sent)
        press.codeWent(refusal: nil)
        press.read(try Self.login(id: 4, state: "needs_owner", updated: 3, runtime: "codex"))
        #expect(press.mine == 3, "another provider's sign-in")
        press.read(try Self.login(id: 5, state: "needs_owner", updated: 2))
        #expect(press.mine == 5 && press.stage == .idle && press.sentFrom == nil)
    }

    /// **Choosing a way before this Mac's network is read still checks the network** (`FirstRunModel.choose`): a fast
    /// press while `macReady` is still nil must route through `.network` instead of skipping straight to the key or
    /// server page on a Mac that is not connected. Runs inside `ViewHost.onMainLoop` because `FirstRunModel` reads
    /// `AppDefaults.store` in its property initializers, which must happen after `ViewHost.ready` installs test defaults.
    @Test func choosingAWayBeforeMacNetworkIsReadRoutesThroughNetwork() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (macReadyNil: Bool, routed: Bool) in
            let model = FirstRunModel()
            let macReadyNil = model.macReady == nil
            model.choose(.cloud)
            return (macReadyNil, model.step == .network && model.after == .cloud)
        }
        #expect(seen.macReadyNil)
        #expect(seen.routed)
    }

    /// **A switch that the hub holds back for a reason that no setup fixes ends the wait** (`SetupSwitchAsk.heldBack`):
    /// the agent is busy, or the other provider cannot do all that it does. The bugs that it catches: the page said
    /// "Setting up" for good over a switch that never came; or it gave up while the provider's preparation still went
    /// on, while the hub named a step of that setup, or while the agent's settings loaded, and lost the switch.
    @Test func aSwitchThatTheHubHoldsBackForAReasonThatNoSetupFixesEndsTheWait() throws {
        func held(_ missing: [String], ready: Bool = false, job state: String? = "done", runtime: String = "codex") throws -> Bool {
            let readiness = try JSONDecoder().decode(RuntimeSwitch.self, from: JSONSerialization.data(
                withJSONObject: ["to": "claude", "ready": ready, "missing": missing] as [String: Any]))
            let job = try state.map { state in
                try JSONDecoder().decode(ServerJob.self, from: Data(#"""
                {"id": 1, "kind": "prepare", "runtime": "claude", "state": "\#(state)", "created": 1, "updated": 2}
                """#.utf8))
            }
            return SetupSwitchAsk.heldBack(to: "claude", runtime: runtime, job: job, machine: nil, readiness: readiness)
        }
        #expect(try held(["agent_busy"]))
        #expect(try held(["access_not_equivalent"], job: nil))
        // The preparation goes on, the hub names a step of the setup, or the settings load: the wait goes on.
        #expect(try !held(["agent_busy"], job: "running"))
        #expect(try !held(["runtime_not_signed_in", "agent_busy"]))
        #expect(try !held(["settings_pending", "agent_busy"]))
        // The hub gives no reason, the switch is ready, or it is over.
        #expect(try !held([]))
        #expect(try !held([], ready: true))
        #expect(try !held(["agent_busy"], runtime: "claude"))
    }

    /// **A code that the machine asks for again gives the field back** (`SignInPress.sentFrom`). The bug that it
    /// catches: the page said "Signing in" for good, and took no second code, because only a change of page cleared
    /// its mark of the code that went.
    @Test func aCodeThatTheMachineAsksForAgainGivesTheFieldBack() throws {
        var press = SignInPress()
        let waits = try Self.login(id: 4, state: "needs_owner", updated: 10)
        press.read(waits)
        let sent = press.pressSend(waits), twice = press.pressSend(waits)
        #expect(sent)
        #expect(!twice, "one code at a time")
        press.codeWent(refusal: nil)
        #expect(waits.codeOnItsWay(sentFrom: press.sentFrom), "the page waits while the sign-in has not moved")
        let again = try Self.login(id: 4, state: "needs_owner", updated: 20)
        press.read(again)
        #expect(!again.codeOnItsWay(sentFrom: press.sentFrom))
        let secondCode = press.pressSend(again)
        #expect(secondCode, "the second code goes")
        press.codeWent(refusal: "The code did not reach the hub. Paste it again.")
        #expect(press.sentFrom == nil && press.refusal != nil)
    }

    /// **An account's id goes only with its own provider** (`OtherModels.account(of:)`). The bug that it catches: after
    /// Gemini's press was refused, a press of Grok sent Gemini's account id with Grok's account.
    @Test func anAccountIdOfOneProviderNeverGoesWithAnother() {
        let other = OtherModels()
        other.keep(account: "nova-google", of: .gemini)
        #expect(other.account(of: .gemini) == "nova-google")
        #expect(other.account(of: .grok) == nil)
        other.startKey(.grok, variable: "XAI_API_KEY")
        other.saved("nova-xai-key", of: .gemini)
        #expect(other.secretOf == nil, "a key of another provider's page is not this page's")
        other.saved("nova-xai-key", of: .grok)
        #expect(other.secretOf == .grok && other.secret == "nova-xai-key")
        other.leave()
        #expect(other.account(of: .gemini) == nil && other.secret == nil)
    }

    /// **Back ends the check of a seller's list** (`OtherModels.beginCheck`). The bug that it catches: the list answered
    /// after he went back, and the agent was added all the same.
    @Test func backEndsTheCheckOfASellersList() throws {
        let other = OtherModels()
        other.open(.sellers)
        other.open(.model(.openRouter))
        let check = try #require(other.beginCheck())
        #expect(other.beginCheck() == nil, "one check at a time")
        other.back()
        #expect(!other.endCheck(check) && !other.checking)
        other.open(.model(.openRouter))
        let next = try #require(other.beginCheck())
        #expect(other.endCheck(next))
    }

    /// **Add agent's press is the model's, and one at a time** (`AddAgentModel.Press`). The bugs that it catches: a new
    /// opening of Add agent in the middle of a press emptied the form that the press was adding; two presses added
    /// twice; and a view made again in the middle of the hand-over lost "Adding <Name>" for the install's rows.
    @Test func addAgentsPressKeepsItsFormAndOutlivesTheView() {
        let model = AddAgentModel()
        model.name = "Juno"
        model.choose(.plan("codex"))
        let press = model.beginPress(handsOff: true), again = model.beginPress(handsOff: true)
        #expect(press)
        #expect(!again)
        model.prepare(server: nil, listed: [])
        #expect(model.choice == .plan("codex") && model.name == "Juno" && model.handingOff)
        model.endPress(handedOff: true)
        #expect(model.handingOff)
        model.pageWent()
        #expect(!model.handingOff && model.press == .none)
        model.prepare(server: nil, listed: [])
        #expect(model.choice == nil)
    }
}
