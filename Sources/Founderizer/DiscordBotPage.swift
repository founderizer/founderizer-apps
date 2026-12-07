import AppKit
import FleetCore
import SwiftUI

/// The Discord page of an agent's Channels (CHAT-APPS.md 17.3), in place of the cards, with a Channels back link.
/// **One centered step on a page, as the AI provider's sign-in** (`SetupPage`, `SetupStep`; the owner, 28 October 2026:
/// "use a better wizard for this, so when connected it properly shows it! and then it goes back to the Channels list
/// where it will also show as connected"):
///
///   1. **Add a Discord bot for Mia** ("Paste the bot's token" for Fix token and Change token): what he does in the
///      Developer Portal as short steps (`SetupSteps`), and under them the secure field, which sends a pasted token by
///      itself (Save shows for one typed by hand). While the bridge connects the bot, the title is its moving words.
///      The steps stand over the field because they come before the paste (the owner, 10 November 2026), so the page
///      of how that stood before it, with Open Developer Portal, is gone.
///   2. **Add Mia to your server**: Invite to server.
///   3. For a new bot, the steps that both apps share (`ChannelFollowSteps`; the owner's "Yes, build it" of 14 November
///      2026 to their mock, and his choice of 15 November 2026 of the You tile): "Who can write to Mia?", where You
///      opens "Write to Mia from your Discord", and "Mia is on Discord", with Done, back to the Channels list, whose
///      card says Connected. A hub that does not serve the people keeps the page before them: **Mia is connected**,
///      the steps done, and Done.
///
/// Opened from the card of a bot that is connected (Change token), the page is the bot's connected state, with
/// Change token and Invite to server under it; Fix token opens on the token step. Save adds the account
/// `discord-<agent>` when the agent has no bot yet, then sends the token to the hub once (`POST /ui/chat-apps/<id>/token`).
/// The token is only in this view's state: never in a draft, the pending outbox or a log; the field is empty before the
/// request goes, and when the page closes. A failed send asks for it again.
struct DiscordBotPage: View {
    @Bindable var store: FleetStore
    let agent: String
    /// Connect, for an agent with no bot (true), or Fix token and Change token of the agent's bot (false).
    let adding: Bool
    /// The agent's bot in the Channels page's last reading; nil until Save adds it.
    let bot: ChatAppsSnapshot.Account?
    /// The hub serves the people: a new bot's steps go on to the ones that both apps share.
    var follows = false
    /// Adds the bot to team.json, or gives the bot that the agent has: its account ID.
    let addBot: () async throws -> String
    let refresh: () async -> Void
    let close: () -> Void
    @State private var token = ""
    /// What this visit did with a token (`BotTokenStep`): its send, the bridge's answer, Change token and Invite.
    @State private var step = BotTokenStep.idle(changing: false)
    @FocusState private var focused: Bool
    private let client = ChatAppsClient()
    private static let portal = URL(string: "https://discord.com/developers/applications")!

    private typealias Page = BotTokenStep.Page

    private var name: String { ChatAppWords.agent(agent) }
    private var sentAt: Double? { step.sentAt }
    private var invited: Bool { step.invited }
    private var problem: String? { step.problem }
    private var progress: DiscordProgress { DiscordProgress(bot: bot, sentAt: sentAt) }
    /// The bot's own name on Discord, once the bridge has said it.
    private var botName: String {
        if case .connected(let said) = progress { return said }
        return bot?.name ?? name
    }
    private var canInvite: Bool { bot?.isConnected == true && bot?.inviteURL != nil }

    private var page: Page {
        step.page(progress, adding: adding, connected: bot?.isConnected == true, invites: canInvite)
    }

    var body: some View {
        Group {
            if step == .following || (adding && follows && page == .done) {
                // A new bot that is connected and on his server: who can write to the agent, You first, and the end.
                ChannelFollowSteps(store: store, app: "discord", agent: agent, flow: true, refresh: refresh, close: close)
            } else {
                // Back to the channels stands at the page's top left, where every setup page has it.
                SetupPage {
                    SetupBack(action: close).keyboardShortcut(.cancelAction).accessibilityIdentifier("discord-back")
                } step: {
                    Group {
                        switch page {
                        case .token: paste
                        case .connecting:
                            SetupStep(title: String(l10n: "Connecting \(name)'s bot"), waits: true) { mark }
                                .accessibilityIdentifier("discord-connecting")
                        case .invite: inviting
                        case .done: done
                        }
                    }.animation(.easeInOut(duration: 0.18), value: page)
                }
                .foregroundStyle(FleetStyle.text)
            }
        }
        .onChange(of: adding && follows && page == .done, initial: true) { _, now in if now { step = .following } }
        // The token never outlives the page.
        .onDisappear { token = "" }
    }

    /// Discord's own mark, over every step.
    private var mark: some View {
        BrandMark(app: "discord", size: SetupMetrics.mark).foregroundStyle(BrandMark.color("discord"))
    }

    // MARK: one — the bot and its token

    /// What he does in the Developer Portal, before the paste: a new bot of the agent's name, not public, and its token;
    /// for Fix token and Change token, a new token of the bot he has.
    private var steps: SetupSteps {
        let portal = String(l10n: "Open the [Developer Portal](\(Self.portal.absoluteString))")
        return adding
            ? SetupSteps([portal, String(l10n: "New Application › name it \(name) › Bot"), String(l10n: "Turn off Public Bot, then Reset Token"),
                          String(l10n: "Copy the token")])
            : SetupSteps([portal, String(l10n: "Open \(name)'s application › Bot › Reset Token"), String(l10n: "Copy the token")])
    }

    private var paste: some View {
        SetupStep(title: adding ? String(l10n: "Add a Discord bot for \(name)") : String(l10n: "Paste the bot's token")) { mark } content: {
            steps
            // Its placeholder in the muted words that read, with the cursor in it too (fix rounds 2 and 3, item 58 and 3).
            SecureField(text: $token, prompt: Text(verbatim: "")) { Text("Bot token") }
                .fieldPlaceholder(String(l10n: "Bot token"), shows: token.isEmpty)
                .setupField(focus: $focused)
                .onSubmit { Task { await save() } }
                // A paste arrives in one change of many characters, and a token is never typed by hand.
                .onChange(of: token) { before, after in
                    if after.count - before.count >= 20, BotToken(pasted: after) != nil { Task { await save() } }
                }
                .task { focused = true }
                .accessibilityIdentifier("discord-token")
            if let line = problem ?? refusal {
                SetupWarning(line).help(bot?.error ?? "").accessibilityIdentifier("discord-problem")
            }
            if !token.isEmpty, store.writesNow {
                Button("Save") { Task { await save() } }
                    .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("discord-save")
            }
        }
    }

    /// Why the bot did not connect: after this page's send, or before it when Fix token opened the page.
    private var refusal: String? {
        switch progress {
        case .refused(let reason): return String(l10n: "\(reason) · Paste it again")
        case .paste where !adding && bot?.isEnabled == true && ["error", "logged_out", "missing_token"].contains(bot?.state):
            return bot?.state == "missing_token" ? String(l10n: "No token") : ChatApps.shortReason(bot?.error)
        default: return nil
        }
    }

    // MARK: two — the server

    private var inviting: some View {
        SetupStep(title: String(l10n: "Add \(botName) to your server")) { mark } content: {
            Button("Invite to server") { invite() }
                .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("discord-invite")
        }
    }

    // MARK: three — connected

    /// **Connected, said so that it cannot be missed**: the bot's name in the title, and each step this page took
    /// ticked. Opened again on a bot that is connected, no step is this page's to tick: Change token and Invite to
    /// server are under Done, in the words of the card's own menu.
    private var done: some View {
        SetupStep(title: String(l10n: "\(botName) is connected")) { mark } content: {
            if sentAt != nil {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(stepsDone, id: \.self) { step in
                        Label {
                            Text(step).foregroundStyle(FleetStyle.text)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                    }
                }.accessibilityIdentifier("discord-steps-done")
                if invited { Text("Send it a direct message on Discord.").foregroundStyle(FleetStyle.muted) }
            }
            Button("Done", action: close)
                .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("discord-done")
            if sentAt == nil {
                SetupLink(String(l10n: "Change token")) { step = step.changeToken() }.accessibilityIdentifier("discord-change-token")
                if canInvite { SetupLink(String(l10n: "Invite to server")) { invite() }.accessibilityIdentifier("discord-invite-again") }
            }
        }
        .accessibilityIdentifier("discord-connected")
    }

    /// The steps of this page that were done, in their own titles.
    private var stepsDone: [String] {
        guard adding else { return [String(l10n: "Paste the token")] }
        return [String(l10n: "Make the bot"), String(l10n: "Paste the token")] + (invited ? [String(l10n: "Add it to your server")] : [])
    }

    private func invite() {
        guard let url = bot?.inviteURL else { return }
        NSWorkspace.shared.open(url)
        step = step.afterInvite()
    }

    /// The token, once: the field is empty before a request goes. Without a bot, Save adds it first. A send that
    /// failed, or whose answer did not come, asks for the token again.
    private func save() async {
        guard store.writesNow, step != .sending, let here = PageHub(store) else { return }
        let pasted = BotToken(pasted: token)
        token = ""
        guard let pasted else { step = .failed(String(l10n: "Not a bot token · Copy it again")); return }
        step = .sending
        do {
            let id = try await addBot()
            // The hub's time now: its last state's time and the time since that reading.
            let at = (store.state?.time ?? 0) + Date().timeIntervalSince(store.lastSuccess ?? Date())
            // owner API 1.395: the owner's own Save on this page, which alone confirms the bot's token
            _ = try await client.saveToken(hub: here.hub, database: here.db, client: store.installation, account: id,
                                           token: pasted, fromCard: true)
            guard step == .sending else { return }
            guard here.isCurrent(in: store) else { step = .idle(changing: false); return }
            step = .sent(at: at, invited: false)
            await refresh()
        } catch {
            guard step == .sending else { return }
            step = here.isCurrent(in: store) ? .failed(BotTokenStep.reason(error)) : .idle(changing: false)
        }
    }
}

/// **The one state of a bot page's token** (Discord and Telegram, `DiscordBotPage`, `TelegramBotPage`): what this visit
/// did with a token. It replaced `sending`, `sentAt`, `problem`, `changing`, `invited` and `following`, whose mixes
/// went wrong: a second Save that failed kept the first one's time, so the page followed the bridge's report of the
/// old token and hid the refusal; and Change token stayed on for the rest of the visit.
enum BotTokenStep: Equatable {
    /// No token sent from this visit. `changing`: on a connected bot, he asked to change its token.
    case idle(changing: Bool)
    /// The token is on its way to the hub.
    case sending
    /// The hub took this visit's token at this hub time: only a bridge report after it is about the new token.
    /// `invited`: Invite to server opened Discord's page (Discord only).
    case sent(at: Double, invited: Bool)
    /// The token did not go, or was not a bot token: why, and the field asks for it again.
    case failed(String)
    /// The steps that the apps share show, and stay, whatever the bridge says of the bot while it connects again.
    case following

    /// The page of a bot page.
    enum Page: Equatable { case token, connecting, invite, done }

    var sentAt: Double? { if case .sent(let at, _) = self { at } else { nil } }
    var invited: Bool { if case .sent(_, let invited) = self { invited } else { false } }
    var problem: String? { if case .failed(let why) = self { why } else { nil } }

    /// Change token, on a connected bot: the field shows.
    func changeToken() -> BotTokenStep { self == .sending || self == .following ? self : .idle(changing: true) }
    /// Invite to server: the end of this visit's steps says it.
    func afterInvite() -> BotTokenStep {
        if case .sent(let at, _) = self { return .sent(at: at, invited: true) }
        return self
    }

    /// **The page that shows**: the token's field, the bridge's moving words while it connects the new token, the
    /// invite of a new Discord bot (`invites`: it can be invited), and the end. A send that failed always shows the
    /// field with its line, also on a connected bot.
    func page(_ progress: DiscordProgress, adding: Bool, connected: Bool, invites: Bool = false) -> Page {
        switch self {
        case .sending: return .connecting
        case .failed: return .token
        case .following: return .done
        case .idle(let changing): return !adding && connected && !changing ? .done : .token
        case .sent(_, let invited):
            switch progress {
            case .connecting, .paste: return .connecting
            // A token changed on a bot that is on a server already needs no invite.
            case .connected: return invited || !invites || !adding ? .done : .invite
            case .refused: return .token
            }
        }
    }

    /// Why a send failed, in the page's words: no answer can still arrive.
    static func reason(_ error: Error) -> String {
        error is URLError ? String(l10n: "No answer from the hub · Paste it again if the bot does not connect")
            : String(l10n: "\(ChatAppWords.reason(error)) Paste it again.")
    }
}
