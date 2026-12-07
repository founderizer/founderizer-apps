import AppKit
import FleetCore
import SwiftUI

// The steps of an agent's channel (CHAT-APPS.md 18; the owner's "Yes, build it" of 14 November 2026 to their clickable
// mock): each one centered step on a page, as an agent's setup is (`SetupPage`, `SetupStep`), in place of the agent's
// People page.
//
//   WhatsApp   1. Link <agent>'s WhatsApp number: the QR code of the bridge.
//   Discord    1. Add a Discord bot for <agent>, 2. Add it to your server (`DiscordBotPage`).
//   Telegram   1. Add a Telegram bot for <agent> (`TelegramBotPage`; CHAT-APPS.md 19, the owner's "Yes, build it" of
//              15 November 2026 to its seven pictures).
//   All three  then "Who can write to <agent>?", with You first: a click on You opens "Write to <agent> from your
//              phone" (or "from your Discord", "from your Telegram"), the owner's own link; and "<agent> is on
//              WhatsApp" (or Discord, Telegram), with Done. An agent that no person can write to (the fleet's
//              manager) has the owner's own link in place of the tiles.
//
// He named three faults of the cards before these steps: "it says remove number when I haven't entered or linked any,
// it shows Removed outside of the card all the time", and "I need an entire experience, including choosing who each
// can talk to". So nothing of a channel stays when he leaves before a phone linked, and a change that worked is the
// card's own new state. On 15 November 2026 he asked for himself among the people who can write: "there should be an
// option to add the owner himself! ... like the same person who created the hub and talks to the agents on the app".
// To the mock of the You tile he chose "Only the You tile": his own link opens from that tile, and no longer by itself
// before the tiles.

/// Which steps stand in place of an agent's People page.
enum ChannelSetup: Equatable {
    /// Connect and Link again of the WhatsApp card.
    case whatsApp
    /// Connect of the Discord card (`adding`), or Fix token and Change token.
    case discord(adding: Bool)
    /// Connect of the Telegram card (`adding`), or Fix token and Change token.
    case telegram(adding: Bool)
    /// The owner's own link alone, from a connected card's menu: Link my phone, Link my Discord, Link my Telegram.
    case me(app: String)
}

/// **WhatsApp, step one: the agent's own number.** The page asks the hub for the number's QR code when it opens, and
/// its title is moving words until the bridge gives one. The code changes by itself until the phone links; then the
/// steps that both apps share follow (`ChannelFollowSteps`). Back before the phone linked leaves nothing: the number
/// that this visit made, or found left over with no phone ever, is taken away again. A number that worked (Link again)
/// stays.
struct WhatsAppSetupPage: View {
    @Bindable var store: FleetStore
    let agent: String
    /// The hub serves the people: the steps after the number show.
    let follows: Bool
    /// The number's account, written now when the agent has none, and the hub asked for its QR code: the account's ID.
    /// Its argument says whether the step still wants it.
    let start: @MainActor (@MainActor () -> Bool) async throws -> String
    /// Takes away a number that no phone linked.
    let remove: (String) async -> Void
    let refresh: () async -> Void
    let close: () -> Void

    /// **The step's one state** (`WhatsAppPhase`): before the ask, the ask on its way, its refusal, the number that the
    /// bridge links with its code, the phone that linked, and Back. Each answer that comes after the state moved on
    /// (Back during a read of the link, a start that ended after Back) changes nothing.
    @State private var phase = WhatsAppPhase.idle
    /// The last link reading of the number that links now.
    @State private var link: ChatLinkReading?
    /// The ask on its way (`begin`): Back waits for it before it decides what to take away, with no loop of looks.
    @State private var asking: Task<Void, Never>?
    /// What the number was when these steps opened, which decides what Back does with it.
    private enum Found { case made, leftOver, worked }
    @State private var found: Found?
    /// The hub's time when Founderizer last asked for a code.
    @State private var askedAt: Double = 0
    /// Each Try again: the page's own task (`.task(id:)`) runs the ask again, so that it ends with the page too. As its
    /// own `Task`, an ask that ran when the page closed (a change of hub, generation or agent) could still make a
    /// number, with no page and no Back to take it away.
    @State private var tries = 0
    private let client = ChatAppsClient()

    private var name: String { ChatAppWords.agent(agent) }
    /// The accounts as the Channels page last read them: the store's reading, so a wait reads the newest one.
    private var accounts: ChatAppsSnapshot? { store.reading(AgentPage.channelsName) }
    private var number: ChatAppsSnapshot.Account? { accounts?.channel("whatsapp", of: agent) }
    private var account: String? { phase.account }
    private var problem: String? { phase.problem }
    private var code: String? {
        guard phase.answered, let link, link.state == "waiting", let qr = link.qr, !qr.isEmpty else { return nil }
        return qr
    }

    var body: some View {
        Group {
            // Only what this page saw: an old report of the bridge about an account of this name is no link.
            if phase == .linked {
                if follows {
                    ChannelFollowSteps(store: store, app: "whatsapp", agent: agent, flow: true, refresh: refresh, close: close)
                } else {
                    // A hub without the people has no further step: the card says Connected.
                    Color.clear.task { close() }
                }
            } else {
                SetupPage {
                    SetupBack(action: leave).keyboardShortcut(.cancelAction).accessibilityIdentifier("whatsapp-back")
                } step: {
                    step.animation(.easeInOut(duration: 0.18), value: code)
                }
                .foregroundStyle(FleetStyle.text)
                .task(id: tries) { await begin() }
                .task(id: account) {
                    link = nil
                    while let id = account, !Task.isCancelled {
                        await readLink(id)
                        do { _ = try await store.nap(2) } catch { return }
                    }
                }
            }
        }
        .accessibilityIdentifier("whatsapp-setup")
    }

    private var mark: some View {
        BrandMark(app: "whatsapp", size: SetupMetrics.mark).foregroundStyle(BrandMark.color("whatsapp"))
    }

    @ViewBuilder private var step: some View {
        switch phase.step(code: code) {
        case .code(let code):
            SetupStep(title: String(l10n: "Link \(name)'s WhatsApp number")) { mark } content: {
                // A little wider than a field: WhatsApp's own path is one line.
                SetupSteps([String(l10n: "Take the phone with its own number, not yours"),
                            String(l10n: "WhatsApp › Settings › Linked devices › Link a device"),
                            String(l10n: "Scan this code")], width: SetupMetrics.field + 40)
                QRCodeView(text: code, size: 196).accessibilityIdentifier("whatsapp-qr")
            }
        case .problem(let problem, let again):
            // What stopped it, in one orange line over the one way on.
            SetupStep(title: String(l10n: "Link \(name)'s WhatsApp number")) { mark } content: {
                SetupWarning(problem).accessibilityIdentifier("whatsapp-problem")
                if again && store.writesNow {
                    Button("Try again") { if phase.tryAgain() { tries += 1 } }
                        .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("whatsapp-again")
                }
            }
        case .still:
            SetupStep(title: String(l10n: "Link \(name)'s WhatsApp number")) { mark }
        case .waiting:
            SetupStep(title: String(l10n: "Getting the code for \(name)"), waits: true) { mark }
                .accessibilityIdentifier("whatsapp-waiting")
        }
    }

    /// The number, and the hub asked for its code. A refusal is the step's orange line, with Try again. While the hub
    /// does not answer, the step waits under its moving title: the window's own notice says an outage. The ask runs in
    /// a task of its own (`asking`), which Back waits for, and which ends with the page.
    private func begin() async {
        guard phase.begins else { return }
        phase = .starting
        let work = Task { await ask() }
        asking = work
        await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if asking == work { asking = nil }
    }

    private func ask() async {
        do {
            // Back ends this wait too: nothing was made yet, so Back has nothing to take away.
            while (!store.writesNow || accounts == nil) && phase == .starting { _ = try await store.nap(1) }
            guard phase == .starting else { return }
            if found == nil { found = number.map { $0.neverLinked ? .leftOver : .worked } ?? .made }
            let id = try await start { phase == .starting }
            guard phase == .starting else { return }
            link = nil
            phase = .linking(account: id, asked: .now, answered: false, drew: false)
            // The hub's time now: its last state's time and the time since that reading.
            askedAt = (store.state?.time ?? 0) + Date().timeIntervalSince(store.lastSuccess ?? Date())
        } catch is CancellationError {
            if phase == .starting { phase = .idle }
        } catch HubError.invalidResponse {
            // The hub took the write and gave nothing that this page can go on with.
            if phase == .starting { phase = .failed(String(l10n: "The hub gave no code.")) }
        } catch {
            if phase == .starting { phase = .failed(ChatAppWords.reason(error)) }
        }
    }

    /// One reading of the number's link. A reading that fails is read again in 2 seconds, and the window's own notice
    /// says an outage: the page says nothing of it. For a brand-new number, `wa-link` can report `logged_out` right
    /// after start before the QR code arrives, so `error` and `logged_out` are ignored for 30 seconds after the ask
    /// while no `waiting` / bridge answer has arrived (`WhatsAppPhase.grace`).
    private func readLink(_ id: String) async {
        guard let db = store.state?.db,
              let reading = try? await client.linkState(hub: store.hub, database: db, client: store.installation,
                                                        account: id),
              phase.account == id else { return }
        link = reading
        let next = phase.read(reading.state, qr: reading.qr, error: reading.error)
        guard next == .linked else { phase = next; return }
        // The phone linked: the Channels page's reading first, then the steps after it, unless Back came meanwhile.
        await refresh()
        if phase.account == id { phase = .linked }
    }

    /// Back: out of the steps. The number that this visit made, or found left over, goes with it, so its card says
    /// Connect again. It decides on a reading made now, after the ask that is on its way has ended (`asking`).
    private func leave() {
        guard !phase.leaving else { return }
        phase = .leaving(problem: phase.problem)
        let pending = asking, here = PageHub(store)
        Task {
            await pending?.value
            await refresh()
            // only on the hub that Back was pressed on: after a change of hub meanwhile, an account of the same id
            // there is another one
            if let here, here.isCurrent(in: store), let number, found == .made || found == .leftOver, !scanned(number) {
                await remove(number.id)
            }
            close()
        }
    }

    /// A phone took this number in this visit: after Founderizer asked for the code, the hub's link says so, or the
    /// bridge reported its number. Before the ask, what the hub holds of an account of this name is an older one's
    /// (the hub empties the link when it takes the ask).
    private func scanned(_ number: ChatAppsSnapshot.Account) -> Bool {
        guard askedAt > 0 else { return false }
        if number.link?.state == "linked" { return true }
        return (number.status_at ?? 0) > askedAt && (number.isConnected || number.user != nil)
    }
}

/// **The one state of the WhatsApp step** (`WhatsAppSetupPage`), with its moves: it replaced ten flags (`starting`,
/// `leaving`, `linked`, `asked`, `drew`, `account`, `problem` …) whose mixes could not happen, or should not: a read of
/// the link that set `linked` after Back, and Back that looked every 100 ms for the end of a start.
enum WhatsAppPhase: Equatable {
    /// Nothing asked yet (or an ask that ended with the page).
    case idle
    /// The ask on its way: the wait for the hub and its answer.
    case starting
    /// The ask was refused, or the link ended with no scan: the orange line, with Try again.
    case failed(String)
    /// The bridge links this number. `asked`: when the ask finished, for the 30-second grace on early `error`/
    /// `logged_out` before the first bridge answer; `answered`: the bridge has said something since the ask, so its
    /// code is this ask's; `drew`: this page showed a code for it.
    case linking(account: String, asked: ContinuousClock.Instant, answered: Bool, drew: Bool)
    /// This page saw the phone link: the steps after it.
    case linked
    /// Back: the number that this visit made goes, and the steps close. Nothing moves the state on from here.
    /// `problem`: the orange line that showed at Back, which stays until the steps close, as before this state.
    case leaving(problem: String?)

    /// How long `error` and `logged_out` are ignored after the ask while no bridge answer (`waiting` / `linked`) has
    /// arrived yet, so a brand-new `wa-link` process's initial `logged_out` does not fail the step before the QR code.
    static let grace: Duration = .seconds(30)

    var account: String? { if case .linking(let id, _, _, _) = self { id } else { nil } }
    var answered: Bool { if case .linking(_, _, let answered, _) = self { answered } else { false } }
    var problem: String? { switch self { case .failed(let why), .leaving(let why?): why; default: nil } }
    var leaving: Bool { if case .leaving = self { true } else { false } }
    /// An ask can start: before the first one, and from a refusal (Try again).
    var begins: Bool { switch self { case .idle, .failed: true; default: false } }

    /// Try again: a new ask, only from the orange line of a failed one. The step waits at once, so a second press that
    /// comes before the ask begins does nothing (two presses in one turn cancelled the ask that
    /// the first began, and the step waited under "Getting the code" with no ask).
    mutating func tryAgain() -> Bool {
        guard case .failed = self else { return false }
        self = .idle
        return true
    }

    /// **What the step shows** (`WhatsAppSetupPage.step`), with the code that the link drew (nil but while linking).
    /// After Back no code is got any more: the step keeps its own title, still and with no code, and the orange line
    /// that showed, with no Try again, until the steps close (Back showed "Getting the code"
    /// with its moving title while the number went).
    enum Step: Equatable { case code(String), problem(String, again: Bool), still, waiting }

    func step(code: String?) -> Step {
        if let code, !leaving { return .code(code) }
        if let problem { return .problem(problem, again: begins) }
        return leaving ? .still : .waiting
    }

    /// **The state after one reading of the link**: a code that waits, a phone that linked, or an end with no scan,
    /// with the bridge's reason when it gave one. A reading with no state yet is no answer. Before the first answer,
    /// `error` and `logged_out` are ignored for `grace` (30 s) after the ask. Only while linking.
    func read(_ state: String?, qr: String?, error: String? = nil,
              now: ContinuousClock.Instant = .now) -> WhatsAppPhase {
        guard case .linking(let id, let asked, let answered, var drew) = self else { return self }
        switch state {
        case "waiting":
            if qr?.isEmpty == false { drew = true }
            return .linking(account: id, asked: asked, answered: true, drew: drew)
        case "linked": return .linked
        case "error", "logged_out":
            if !answered, now - asked < Self.grace { return self }
            return .failed(ChatApps.clean(error)
                ?? (drew ? String(l10n: "The code was not scanned.") : String(l10n: "The hub gave no code.")))
        default: return self        // no state yet, or one that tells nothing of the code
        }
    }
}

/// **The steps that both apps share, after the channel is connected.**
///
///   1. **Who can write to <agent>?** (only for an agent that people can reach: not the fleet's manager, and not one
///      that cannot hold a conversation) **You** first, then each person of the fleet as a tile, and New person. You is
///      ticked while the owner has an ID of this app, and is then no button: the hub knows that ID on every account of
///      the app. Else a click on You opens step two, which comes back here with You ticked. A click on a person with a
///      number or an ID of this app gives the person this agent. A person with none is no button: no field here takes
///      one (the owner's answer of 26 November 2026 to question 3 of `channels-2026-11-26`: "A typed number is only a
///      claim"), so their ID comes from Wrote and was not answered, with Add, or from their own link. A person who
///      could write here already is ticked and is no button: their own page changes that. New person opens Add person,
///      with this agent.
///   2. **Write to <agent> from your phone** (or "from your Discord"): the owner's own link. The hub makes a one-time
///      code once it knows where the code goes (this agent's own number, or its bot); for WhatsApp a QR code opens the
///      chat with that number, with the message ready, and for Discord the message stands with Copy over Open Discord.
///      Until then the title is moving words. The page goes on by itself when the hub has bound the sender, and makes
///      a new code by itself when one ends. Back goes to the tiles. For an agent with no tiles this page is the first
///      step, with Skip as the one quiet link under it, and an owner who has an ID of this app already passes over it.
///   3. **<agent> is on WhatsApp**: what these steps did, and Done.
///
/// From a connected card's menu (Link my phone, Link my Discord) the page is step two alone (`flow` false).
/// The accounts and the people are the Channels page's own readings, which it reads again every 2 seconds while
/// these steps show.
struct ChannelFollowSteps: View {
    @Bindable var store: FleetStore
    let app: String
    let agent: String
    /// The steps of a channel that was just connected; false for the owner's link alone.
    let flow: Bool
    let refresh: () async -> Void
    let close: () -> Void

    private enum Page: Equatable { case me, who, newPerson, done }
    /// What a tick of the tiles wrote for one person: it is undone when the tick goes.
    private struct Tick: Equatable {
        var agent = false
    }

    /// **The page that shows, once it is known** (`opening`, then each move): nil only until the readings that decide
    /// the first page are in. The page that the steps open on is then pinned, so a later reading (a role, a person's
    /// ID) no longer moves him to another page by itself; only a press or a bound sender does.
    @State private var chosen: Page?
    @State private var code: LinkCode?
    /// The owner's IDs of this app when the code was made, and when it was made.
    @State private var before: Set<String> = []
    @State private var made = Date()
    @State private var problem: String?
    @State private var ticked: [Int: Tick] = [:]
    /// The people that New person made from these steps.
    @State private var newPeople: Set<Int> = []
    /// **The tiles' one write**: none, or the tick of one person on its way, to the hub and generation that it went
    /// to. A tile waits while it is on its way, and its answer changes nothing after the app moved to another hub.
    private enum TileWrite: Equatable {
        case idle
        case writing(person: Int, at: PageHub)
    }
    @State private var tileWrite = TileWrite.idle
    private let chat = ChatAppsClient()
    private let client = PeopleClient()

    private var whatsApp: Bool { app == "whatsapp" }
    private var telegram: Bool { app == "telegram" }
    private var name: String { ChatAppWords.agent(agent) }
    private var people: PeopleSnapshot? { (store.reading(PeoplePage.peopleName) as PeopleReading<PeopleSnapshot>?)?.value }
    private var account: ChatAppsSnapshot.Account? {
        (store.reading(AgentPage.channelsName) as ChatAppsSnapshot?)?.channel(app, of: agent)
    }
    /// The owner can write from this app already, and on Telegram to this bot too (CHAT-APPS.md 19.4).
    private var ownerLinked: Bool {
        let handles = people.map { !$0.handles(of: app).isEmpty } == true
        return account?.ownerLinked(handles: handles) ?? handles
    }
    private var canWrite: Bool { store.writesNow && store.state?.db != nil && tileWrite == .idle }
    /// People can write to a worker and to a lead that can hold a conversation, never to the fleet's manager (the hub
    /// refuses it) and not to an agent that other people cannot reach yet (`People.cannotChat`): such an agent's steps
    /// have no tiles, and the owner's own link stands in their place.
    private var takesPeople: Bool {
        guard let one = store.state?.agents.first(where: { $0.name == agent }), ["worker", "lead"].contains(one.role) else { return false }
        return People.cannotChat(role: one.role, runtime: one.runtime, active: one.active) == nil
    }
    /// The step after the owner's own link: back to the tiles that opened it, or the end.
    private var next: Page { takesPeople ? .who : .done }
    /// The page that shows. **It is whole in its first frame**: the steps of a new channel open on the tiles; for an
    /// agent with no tiles they open on the owner's own link, or on the end when the owner can write from this app
    /// already.
    private var page: Page { chosen ?? opening ?? (flow ? (takesPeople ? .who : (ownerLinked ? .done : .me)) : .me) }
    /// The page that the steps open on, once the readings that decide it are in: the agents for the tiles, and for an
    /// agent with no tiles the people, which say whether the owner can write from this app already.
    private var opening: Page? {
        guard flow else { return .me }
        guard let agents = store.state?.agents, agents.contains(where: { $0.name == agent }) else { return nil }
        if takesPeople { return .who }
        guard people != nil else { return nil }
        return ownerLinked ? .done : .me
    }
    /// Skip stands under the owner's own link only where that link is a step of its own: in the steps of an agent with
    /// no tiles. Opened from You, the page's Back is the way out.
    private var skips: Bool { flow && !takesPeople }
    /// The hub knows where a code of this app goes: the agent's own number, or its bot's ID.
    private var hasAddress: Bool { account?.isConnected == true && (account?.user ?? account?.name) != nil }

    var body: some View {
        Group {
            if page == .newPerson {
                // Add person is a setup of its own, with its own Back: this agent is theirs from its first step.
                AddPersonView(store: store, roles: people?.roleList ?? [], existing: people?.ownCount ?? 0, handle: nil,
                              agent: agent, back: { chosen = .who },
                              added: { id in newPeople.insert(id); chosen = .who; Task { await refresh() } })
            } else {
                SetupPage {
                    SetupBack(action: back).keyboardShortcut(.cancelAction).accessibilityIdentifier("channel-steps-back")
                } step: {
                    Group {
                        switch page {
                        case .me: me
                        case .who: who
                        case .done: done
                        case .newPerson: EmptyView()
                        }
                    }.animation(.easeInOut(duration: 0.18), value: page)
                }
                .foregroundStyle(FleetStyle.text)
            }
        }
        .task { await watchLink() }
        .onChange(of: opening, initial: true) { _, first in if chosen == nil, let first { chosen = first } }
        .accessibilityIdentifier("channel-steps-\(app)")
    }

    private var mark: some View {
        BrandMark(app: app, size: SetupMetrics.mark).foregroundStyle(BrandMark.color(app))
    }

    /// One page back; out of the steps from the first one. A page that the steps passed over is passed over again.
    private func back() {
        problem = nil
        switch page {
        case .me: if flow && takesPeople { chosen = .who } else { close() }
        case .who: close()
        case .newPerson: chosen = .who
        case .done: if takesPeople { chosen = .who } else if ownerLinked { close() } else { chosen = .me }
        }
    }

    // MARK: the owner's own link

    /// Where the code goes: this agent's own number or bot, and no other agent's.
    private var target: URL? {
        guard let id = account?.id else { return nil }
        return code?.targets.first { $0.account == id }?.link
    }

    @ViewBuilder private var me: some View {
        let title = whatsApp ? String(l10n: "Write to \(name) from your phone")
            : telegram ? String(l10n: "Write to \(name) from your Telegram") : String(l10n: "Write to \(name) from your Discord")
        if let code, let target {
            SetupStep(title: title) { mark } content: {
                if whatsApp {
                    SetupSteps([String(l10n: "Scan this code with your own phone"), String(l10n: "Send the message that is ready")])
                    QRCodeView(text: target.absoluteString, size: 196).accessibilityIdentifier("channel-me-qr")
                } else if telegram {
                    // The deep link of the agent's bot with the code in it: Telegram sends /start <code> (19.3).
                    SetupSteps([String(l10n: "Scan this code with your phone"), String(l10n: "Press Start")])
                    QRCodeView(text: target.absoluteString, size: 196).accessibilityIdentifier("channel-me-qr")
                } else {
                    SetupSteps([String(l10n: "Press Open Discord"), String(l10n: "Send the bot this message")])
                    message(code)
                }
                // While Receive messages is off in Settings, the hub takes no message: the page says why nothing comes.
                if store.state?.chat_apps?.paused == true {
                    SetupWarning(String(l10n: "Paused in Settings")).accessibilityIdentifier("channel-me-paused")
                }
                // The way on stays in view in a low window (`SetupAction`).
                SetupAction {
                    if whatsApp {
                        Link(destination: target) { Text("Open WhatsApp on this Mac") }
                            .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("channel-me-open")
                    } else if telegram {
                        Link(destination: target) { Text("Open Telegram") }
                            .buttonStyle(FleetPrimaryButtonStyle()).accessibilityIdentifier("channel-me-open")
                    } else {
                        Link(destination: target) { Text("Open Discord") }
                            .buttonStyle(FleetPrimaryButtonStyle()).accessibilityIdentifier("channel-me-open")
                    }
                    if skips { skip }
                }
            }
        } else if let problem {
            // What stopped it, in one orange line over the one way on.
            SetupStep(title: title) { mark } content: {
                SetupWarning(problem).accessibilityIdentifier("channel-me-problem")
                if store.isFresh {
                    Button("Try again") { self.problem = nil }
                        .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("channel-me-again")
                }
                if skips { skip }
            }
        } else {
            // No code yet. Where the link is a step of its own, Skip is there too: nothing holds him on a wait.
            SetupStep(title: String(l10n: "Getting your code"), waits: true) { mark } content: {
                if skips { skip }
            }
            .accessibilityIdentifier("channel-me-waiting")
        }
    }

    private var skip: some View {
        SetupLink(String(l10n: "Skip")) { problem = nil; chosen = next }.accessibilityIdentifier("channel-me-skip")
    }

    /// The message that binds its sender, in the step's own words, with Copy.
    private func message(_ code: LinkCode) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "link \(code.display)").textSelection(.enabled).accessibilityIdentifier("channel-me-code")
            Spacer(minLength: 8)
            MessageAction(symbol: "square.on.square", label: String(l10n: "Copy the message")) { copyMessage("link \(code.display)") }
                .foregroundStyle(FleetStyle.muted)
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(width: 260, height: SetupMetrics.fieldHeight)
        .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
        .overlay(RoundedRectangle(cornerRadius: FormMetrics.inner).strokeBorder(FleetStyle.line, lineWidth: 0.5))
    }

    /// While the owner's own link shows: a code once the hub knows where it goes, a new one when the one there ended,
    /// and the way on when the hub bound the sender. It looks once a second, at the readings that the Channels page
    /// keeps. After a refusal it waits for Try again.
    private func watchLink() async {
        while !Task.isCancelled {
            if page == .me, problem == nil, store.isFresh {
                let now = Date()
                if let open = code {
                    let left = ChatApps.remaining(expires: open.expires, serverTime: store.state?.time ?? 0,
                                                  readAt: store.lastSuccess ?? now, now: now)
                    if let people, people.bound(app, before: before, codeOpen: now > made.addingTimeInterval(1) && left > 0) {
                        code = nil
                        if flow { chosen = next } else { close(); return }
                    } else if left <= 0 {
                        await makeCode()
                    }
                } else if people != nil, hasAddress {
                    await makeCode()
                }
            }
            do { _ = try await store.nap(1) } catch { return }
        }
    }

    private func makeCode() async {
        guard store.writesNow, let db = store.state?.db, let people, let id = account?.id else { return }
        let hub = store.hub
        do {
            let new = try await chat.makeCode(hub: hub, database: db, client: store.installation, app: app)
            guard !Task.isCancelled, store.hub == hub, store.state?.db == db else { return }
            // A code is of use only with where it goes: this agent's own number or bot.
            // A refusal is said only on the link page: one that comes after he went back to the tiles is not a line
            // under them, and the link's next visit asks again.
            guard new.targets.contains(where: { $0.account == id && $0.link != nil }) else {
                code = nil
                if page == .me { problem = String(l10n: "The hub gave no code.") }
                return
            }
            before = Set(people.handles(of: app).map(\.key)); made = Date(); code = new
        } catch {
            guard !Task.isCancelled, store.hub == hub, store.state?.db == db else { return }
            code = nil
            if page == .me { problem = ChatAppWords.reason(error) }
        }
    }

    // MARK: the tiles

    /// The person can write to this agent from this app: the agent is theirs, the hub lets them talk to it, and they
    /// have a number or an ID of the app.
    private func reaches(_ person: PeopleSnapshot.Person) -> Bool {
        person.agents.contains { $0.agent == agent && $0.can_chat } && person.handles.contains { $0.app == app }
    }

    private var who: some View {
        SetupStep(title: String(l10n: "Who can write to \(name)?")) { mark } content: {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12)], spacing: 12) {
                // You first, once the hub's people are read: the owner's own IDs come in that reading.
                if people != nil { you }
                ForEach(people?.peopleList ?? []) { tile($0) }
                // Add person chooses between the hub's roles: its tile is there once they are read.
                if people?.roleList.isEmpty == false { newPerson }
            }
            // A fleet of many people scrolls: Continue stays in view (`SetupAction`).
            SetupAction {
                if let problem { SetupWarning(problem).accessibilityIdentifier("channel-who-problem") }
                Button("Continue") { problem = nil; chosen = .done }
                    .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("channel-who-on")
            }
        }
    }

    /// **You**: the owner, on the same tile as a person, with no second line. Ticked while the owner has an ID of this
    /// app, and then no button, as a person who could write here before is: the hub knows that ID on every account of
    /// the app. Else a click opens the owner's own link, which comes back here once the hub has bound the sender.
    private var you: some View {
        Button {
            guard canWrite else { return }
            problem = nil; chosen = .me
        } label: {
            face(Text("You"), Text(verbatim: " "), on: ownerLinked)
        }
        .buttonStyle(FleetCardButtonStyle())
        .disabled(ownerLinked || !canWrite)
        .accessibilityLabel(Text("You"))
        .accessibilityValue(ownerLinked ? Text("Chosen") : Text("Not chosen"))
        .accessibilityIdentifier("channel-who-you")
    }

    /// One person: their name and what they are to him, and a check mark while they can write to this agent here.
    private func tile(_ person: PeopleSnapshot.Person) -> some View {
        let on = reaches(person), mine = ticked[person.id] != nil
        return Button {
            // Who could write here before these steps is theirs to change on their own page.
            guard Self.ticks(person, app: app, on: on, mine: mine) else { return }
            Task { if on { await untick(person) } else { await tick(person) } }
        } label: {
            face(Text(person.name), Text(person.roleWord), on: on)
        }
        .buttonStyle(FleetCardButtonStyle())
        // No button for who could write here before, for who has no ID of this app, or while a write is on its way: a
        // card of this look does not fade.
        .disabled(!Self.ticks(person, app: app, on: on, mine: mine) || !canWrite)
        .accessibilityLabel(person.name)
        .accessibilityValue(on ? Text("Chosen") : Text("Not chosen"))
        .accessibilityIdentifier("channel-who-\(person.id)")
    }

    /// The face of a tile of somebody who can write here: the person mark, the name and a second line, and while they
    /// can write here a check mark and the accent edge.
    private func face(_ name: Text, _ detail: Text, on: Bool) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "person.crop.circle").font(IconMetrics.symbol(34, weight: .light)).foregroundStyle(FleetStyle.muted)
                .frame(height: GlyphSize.hero).accessibilityHidden(true)
            name.fontWeight(.medium).foregroundStyle(FleetStyle.text).lineLimit(1).truncationMode(.middle)
            detail.foregroundStyle(FleetStyle.muted).lineLimit(1)
        }
        .padding(.vertical, 18).padding(.horizontal, 12).frame(maxWidth: .infinity).contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
            if on {
                Image(systemName: "checkmark").font(IconMetrics.symbol(12, weight: .semibold))
                    .foregroundStyle(FleetStyle.text).padding(12)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: FormMetrics.radius).strokeBorder(on ? FleetStyle.accent : .clear, lineWidth: 1.5))
    }

    private var newPerson: some View {
        Button { if canWrite { problem = nil; chosen = .newPerson } } label: {
            VStack(spacing: 8) {
                Image(systemName: "plus").font(IconMetrics.symbol(28, weight: .light)).foregroundStyle(FleetStyle.muted)
                    .frame(height: GlyphSize.hero).accessibilityHidden(true)
                Text("New person").fontWeight(.medium).foregroundStyle(FleetStyle.text).lineLimit(1)
                Text(verbatim: " ").accessibilityHidden(true)
            }
            .padding(.vertical, 18).padding(.horizontal, 12).frame(maxWidth: .infinity).contentShape(Rectangle())
        }
        .buttonStyle(FleetCardButtonStyle())
        .accessibilityIdentifier("channel-who-new")
    }

    /// **A tile is a button**: a tile that this visit ticked, to untick it, or a person who cannot write here yet and
    /// has a number or an ID of this app, to give them this agent. A person with no ID of this app is no button: no
    /// field of these steps takes one (`ChannelFollowSteps`), and a tick that gave only the agent would show no tick.
    static func ticks(_ person: PeopleSnapshot.Person, app: String, on: Bool, mine: Bool) -> Bool {
        on ? mine : person.handles.contains { $0.app == app }
    }

    /// A tick: the person, who has a number or an ID of this app, gets this agent.
    private func tick(_ person: PeopleSnapshot.Person) async {
        problem = nil
        guard person.handles.contains(where: { $0.app == app }) else { return }
        _ = await write(person)
    }

    /// What a tick writes: this agent on their list. True when the hub took it. **Its line lands only on the tiles**:
    /// one that comes after he went on or back stands under no other page, and none comes after a move to another hub.
    private func write(_ person: PeopleSnapshot.Person) async -> Bool {
        guard canWrite, let here = PageHub(store) else { return false }
        let mine = TileWrite.writing(person: person.id, at: here)
        tileWrite = mine
        defer { if tileWrite == mine { tileWrite = .idle } }
        var wrote = ticked[person.id] ?? Tick()
        var done = false
        do {
            if !person.agentNames.contains(agent) {
                var input = PersonInput(person)
                input.agents = (person.agentNames + [agent]).sorted()
                _ = try await client.change(hub: here.hub, database: here.db, client: store.installation, person: person, to: input)
                wrote.agent = true
            }
            guard here.isCurrent(in: store) else { return false }
            ticked[person.id] = wrote
            done = true
        } catch {
            guard here.isCurrent(in: store) else { return false }
            if page == .who { problem = People.reason(error) }
        }
        await refresh()
        guard here.isCurrent(in: store) else { return done }
        // The hub says when this person cannot talk to this agent after all (their role, the agent's Shell box).
        if done, page == .who, let entry = people?.person(person.id)?.agents.first(where: { $0.agent == agent }),
           !entry.can_chat, let says = entry.says {
            problem = says
        }
        return done
    }

    /// The tick goes: exactly what it wrote goes with it.
    private func untick(_ person: PeopleSnapshot.Person) async {
        guard canWrite, let here = PageHub(store), let wrote = ticked[person.id] else { return }
        problem = nil
        let mine = TileWrite.writing(person: person.id, at: here)
        tileWrite = mine
        defer { if tileWrite == mine { tileWrite = .idle } }
        do {
            if wrote.agent, person.agentNames.contains(agent) {
                var input = PersonInput(person)
                input.agents = person.agentNames.filter { $0 != agent }
                _ = try await client.change(hub: here.hub, database: here.db, client: store.installation, person: person, to: input)
            }
            guard here.isCurrent(in: store) else { return }
            ticked[person.id] = nil
        } catch {
            guard here.isCurrent(in: store) else { return }
            if page == .who { problem = People.reason(error) }
        }
        await refresh()
    }

    // MARK: the end

    /// What these steps did, each line ticked: the channel, the owner's own link, and each person they gave it to
    /// (a tick, or New person) who can write here now.
    private var doneLines: [String] {
        var lines: [String] = []
        if let account {
            let shown = whatsApp ? (account.name ?? account.user).map { ChatApps.masked($0, app: app) }
                : telegram ? account.name.map { "@" + $0 } : account.name
            lines.append(shown ?? ChatApps.title(app))
        }
        if ownerLinked {
            lines.append(whatsApp ? String(l10n: "Your phone") : telegram ? String(l10n: "Your Telegram") : String(l10n: "Your Discord"))
        }
        lines += (people?.peopleList ?? []).filter { (ticked[$0.id] != nil || newPeople.contains($0.id)) && reaches($0) }.map(\.name)
        return lines
    }

    private var done: some View {
        SetupStep(title: String(l10n: "\(name) is on \(ChatApps.title(app))")) { mark } content: {
            VStack(alignment: .leading, spacing: 10) {
                // By their place: two people can have one name.
                ForEach(Array(doneLines.enumerated()), id: \.offset) { _, line in
                    Label {
                        Text(line).foregroundStyle(FleetStyle.text).lineLimit(1).truncationMode(.middle)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            }.accessibilityIdentifier("channel-steps-done")
            // A long list scrolls: Done stays in view (`SetupAction`).
            SetupAction {
                Button("Done", action: close)
                    .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("channel-done")
            }
        }
    }
}
