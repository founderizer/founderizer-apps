import AppKit
import FleetCore
import FleetMark
import Observation
import SwiftUI

// The steps of a fleet's setup that the owner approved on 4 November 2026 ("Yes, build it", the page "Founderizer
// Onboarding", version 7): Connect Tailscale and its key, a VPS for the fleet at Hetzner, at DigitalOcean (and, since
// 9 November 2026, at Vultr or Akamai) or at any provider, and the check of a VPS with its one-time password. Each is a centered setup step (`SetupStep`).

/// **A field that a key or a token is pasted into, which sends it by itself** (`CodeField`'s rule, "Paste and it
/// sends"): a paste that `accepts` takes goes at once, and so does Return. A paste that it does not take shows in the
/// field's own border. **Its words are the step's own, never monospaced** (the owner, 10 November 2026: "when pasting
/// a key, I dont want to show the typical 'console' font"), as a two-factor code screen shows its code in its product's
/// own typeface.
struct PasteField: View {
    let placeholder: String
    @Binding var text: String
    let accepts: (String) -> Bool
    let send: () -> Void
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var wrong: Bool { !trimmed.isEmpty && !accepts(trimmed) }

    var body: some View {
        TextField(text: $text, prompt: Text(verbatim: "")) { Text(placeholder) }
            .fieldPlaceholder(placeholder, shows: text.isEmpty)
            .setupField(focus: $focused, wrong: wrong)
            .onSubmit { if accepts(trimmed) { send() } }
            .onChange(of: text) { before, after in
                if after.count - before.count >= 8, accepts(after.trimmingCharacters(in: .whitespacesAndNewlines)) { send() }
            }
            .task { focused = true }
    }
}

/// **The steps over a key's field, in each provider's own words** (`SetupSteps`): the page to open, the press that makes
/// the key with the access the app needs, and its copy. Checked against each provider's own help on 10 November 2026.
extension SetupSteps {
    /// Tailscale's Keys page makes the access token from which the app makes the fleet's own key.
    static var tailscaleKey: SetupSteps {
        SetupSteps([String(l10n: "Open [Keys](\(TailscaleFleetKey.keysPage.absoluteString)) in Tailscale"),
                    String(l10n: "Generate access token, then copy it")])
    }

    /// An AI provider's sign-in that gives a code to paste back (Claude Code's): its page, which the link opens (and
    /// which opened by itself after his press on the provider's card), and the code it shows after the sign-in.
    static func signIn(at page: URL, width: CGFloat? = SetupMetrics.field) -> SetupSteps {
        SetupSteps([String(l10n: "Open [the sign-in page](\(page.absoluteString))"), String(l10n: "Sign in, then copy the code it shows")], width: width)
    }

    /// An AI provider's sign-in that shows a code to enter on its page (Codex's device code): its page, which the link
    /// opens and copies the code for, and the code under the steps. The page goes on by itself once he signed in.
    static func deviceCode(at page: URL, width: CGFloat? = SetupMetrics.field) -> SetupSteps {
        SetupSteps([String(l10n: "Open [the sign-in page](\(page.absoluteString))"), String(l10n: "Sign in, then enter this code")], width: width)
    }

    /// A VPS provider's token: Read & Write at Hetzner, Full Access at DigitalOcean, the account's API key at Vultr
    /// (which takes calls from any address until its owner limits them), and Linodes and Firewalls at Akamai.
    static func token(_ provider: CloudProvider) -> SetupSteps {
        let page = FleetCloudModel.tokenPage(provider).absoluteString
        switch provider {
        case .hetzner:
            return SetupSteps([String(l10n: "Open your project in [Hetzner Console](\(page))"), String(l10n: "Security › API tokens › Generate API token"),
                               String(l10n: "Choose Read & Write, then copy the token")])
        case .digitalOcean:
            return SetupSteps([String(l10n: "Open [API](\(page)) in DigitalOcean"), String(l10n: "Generate New Token with Full Access"), String(l10n: "Copy the token")])
        case .vultr:
            return SetupSteps([String(l10n: "Open [API](\(page)) in Vultr"), String(l10n: "Enable API, then copy the key")])
        case .akamai:
            return SetupSteps([String(l10n: "Open [API Tokens](\(page)) in Akamai"), String(l10n: "Create a Personal Access Token"),
                               String(l10n: "Set Linodes and Firewalls to Read/Write"), String(l10n: "Create Token, then copy it")])
        case .hostinger:
            // The words of the mock-up of 25 November 2026, which wait for the owner's yes with Hostinger's card.
            return SetupSteps([String(l10n: "Open [API](\(page)) in Hostinger's hPanel"), String(l10n: "New token, with Never expires, then copy it")])
        case .contabo:
            // The words of the mock-up of 25 November 2026 (the owner's "Yes, as drawn: four fields and Connect").
            return SetupSteps([String(l10n: "Open [API](\(page)) in Contabo's Customer Control Panel"), String(l10n: "Set an API password"),
                               String(l10n: "Copy the four values below")])
        }
    }
}

/// **The mark of the private network's steps: Tailscale's real logo on its tile**, as a VPS provider's own page has its
/// logo (`CloudMark`; the owner, 10 November 2026: "still no logos?"). Nine dots in Tailscale's ink: the four of its T
/// full, the other five faint, as Tailscale draws it.
struct NetworkMark: View {
    var size: CGFloat = SetupMetrics.mark

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.26)
        // In Tailscale's own 24-point drawing, each dot is 6 across and the dots are 9 apart.
        let logo = size * 0.65, dot = logo / 4, step = logo * 3 / 8
        ZStack {
            tile.fill(Color.white)
            ForEach(0..<9, id: \.self) { index in
                Circle().fill(Self.ink.opacity(Self.full.contains(index) ? 1 : 0.2))
                    .frame(width: dot, height: dot)
                    .offset(x: CGFloat(index % 3 - 1) * step, y: CGFloat(index / 3 - 1) * step)
            }
        }
        .frame(width: size, height: size)
        .clipShape(tile)
        .accessibilityHidden(true)
    }

    /// The dots of the T, by row from the top: the whole middle row and the middle dot under it.
    static let full: Set<Int> = [3, 4, 5, 7]
    /// Tailscale's ink, #242424.
    static let ink = Color(red: 36 / 255, green: 36 / 255, blue: 36 / 255)
}

// MARK: - Tailscale on this Mac, and the fleet's own key

@MainActor @Observable
final class FleetNetworkModel {
    private(set) var mac: MacNetwork.Standing?

    /// **Connect Tailscale's one state, of the network's page alone** (the review of 3 December 2026: one failure and
    /// one busy for two pages let a stop of Connect show on the key's page, and a Connect whose installer failed
    /// said "Waiting for Tailscale" for good). `idle`: before the press. `opening`: Tailscale's installer, or Tailscale
    /// itself, is being opened. `waiting`: it opened, and the step waits for this Mac on the network. The title moves
    /// in `opening` and in `waiting` (`pressed`). `failed`: it could not open, with why; the press is his again.
    enum Connect: Equatable {
        case idle
        case opening
        case waiting
        case failed(String)
    }
    private(set) var connecting = Connect.idle

    /// **The fleet's key's one state, of the key's page alone.** `idle`: before a paste. `sending`: the pasted token
    /// makes the key. `policy`: the owner adds one line to a policy file which this app does not write: the words over
    /// it, which say what the file misses and where it is kept, the line, and whether he copied it
    /// (`FleetKeySetup.asks`). `failed`: the token made no key, with why.
    enum Key: Equatable {
        case idle
        case sending
        case policy(asks: String, lines: String, copied: Bool)
        case failed(String)
    }
    private(set) var key = Key.idle

    /// The access token as it is pasted: memory only, and emptied the moment it is sent.
    var keyText = ""

    /// A page starts `idle`; a test gives another state, to read `pressed` in it.
    init(connecting: Connect = .idle) { self.connecting = connecting }

    var busy: Bool { connecting == .opening || key == .sending }
    /// **The step waits for Tailscale from the press of Connect on**, and its title moves (setup_state's `works`):
    /// while Tailscale's installer comes and is checked (minutes on a Mac with no Tailscale) and while Tailscale opens,
    /// and then until this Mac is on the network; never before the press, and never after a Connect that failed, where
    /// the press is the owner's again. Before T13's closed state, `pressed` was set at the press; a `pressed` of
    /// `waiting` alone showed a still "Connect Tailscale" with no button for the whole download (T13's reads,
    /// 3 December 2026).
    var pressed: Bool {
        switch connecting {
        case .opening, .waiting: true
        case .idle, .failed: false
        }
    }
    var networkFailure: String? { if case .failed(let words) = connecting { words } else { nil } }
    var keyFailure: String? { if case .failed(let words) = key { words } else { nil } }
    /// The key page's line of why (Add server's key page reads it); the network's own is `networkFailure`.
    var failure: String? { keyFailure }
    var linesToAdd: String? { if case .policy(_, let lines, _) = key { lines } else { nil } }
    var asks: String? { if case .policy(let asks, _, _) = key { asks } else { nil } }
    var copied: Bool { if case .policy(_, _, let copied) = key { copied } else { false } }

    /// Whether this Mac holds the fleet's own Tailscale key, from which every server's join key is made.
    var holdsKey: Bool { TailscaleFleetKey().isHeld }

    func read() async { mac = await MacNetwork.read() }

    /// Connect: Tailscale's own installer when this Mac has none, else Tailscale itself, which shows its sign-in. The
    /// step then reads this Mac every two seconds and goes on by itself once it is on the network.
    func connect() async {
        guard !busy else { return }
        connecting = .opening
        if mac?.step == .notInstalled {
            do {
                _ = try await MacNetwork.install()
                connecting = .waiting
            } catch {
                connecting = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        } else {
            _ = await MacNetwork.openTailscale()
            connecting = .waiting
        }
        await read()
    }

    /// The pasted access token makes the fleet's own key, and goes. `true` once the key is held.
    func sendKey() async -> Bool {
        let token = keyText.trimmingCharacters(in: .whitespacesAndNewlines)
        keyText = ""
        guard !busy, !token.isEmpty else { return false }
        key = .sending
        do {
            let setup = try await TailscaleFleetKey().connect(accessToken: token)
            // Where the policy file of this Mac's fleet key is kept, for the line of an install that the policy stops
            // (`FleetReach`). A token that made no key says nothing of the tailnet that this Mac's key is of.
            if setup.keyMade { setup.place.keep() }
            if let lines = setup.linesToAdd, let asks = setup.asks {
                key = .policy(asks: asks, lines: lines, copied: false)
            } else {
                key = .idle
            }
            return setup.keyMade && setup.linesToAdd == nil
        } catch {
            key = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            return false
        }
    }

    func copyLines() {
        guard case .policy(let asks, let lines, _) = key else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines, forType: .string)
        key = .policy(asks: asks, lines: lines, copied: true)
    }
}

// MARK: - A VPS made at a provider

/// **Contabo's four API values as its key page holds them while they are typed** (`ContaboKeys`).
struct ContaboFields: Equatable {
    var id = ""
    var secret = ""
    var user = ""
    var password = ""
}

@MainActor @Observable
final class FleetCloudModel {
    /// `choosing`: the provider's own servers and the new one, of which the owner chooses one before anything is made
    /// (the owner's yes of 5 November 2026: "we need to ASK the user before these actions to confirm").
    enum Stage: Equatable { case token, choosing, making, joining }
    /// **The model's one state** (the review of 3 December 2026: four stages and sixteen fields beside them held eight
    /// states, and a press could act in a state whose stage looked like another). `idle`: the token's field, or a page
    /// at rest with the line of a stop. `checkingToken`: the provider checks the token that went. `reading`: the offer
    /// and the account's servers are read. `readsAgain`: that read failed, and the next of its rounds waits a minute
    /// (`readsAgain`); a press on the provider's card reads at once (`open`). `choosing`: the offer shows, and only here
    /// may the owner choose, a press make the server, or a caller put its line over the press. `making`: the provider
    /// makes the server. `joining`: it was made, and the build waits for it on the private network. The stage that
    /// `onState` and the pages read is one name for each of them (`stage`).
    enum Phase: Equatable {
        case idle
        case checkingToken
        case reading
        case readsAgain(round: Int)
        case choosing
        case making
        case joining
    }
    private(set) var phase = Phase.idle
    /// The page's stage: the token's field (`idle`), the choice with its wait (the token's check and each read show
    /// the choice's moving title), the build, the join.
    var stage: Stage {
        switch phase {
        case .idle: .token
        case .checkingToken, .reading, .readsAgain, .choosing: .choosing
        case .making: .making
        case .joining: .joining
        }
    }
    /// **The line of the last stop, with the stage that it stopped at**: one value, so a line never stands with no
    /// stage or a stage with no line. `mark`: the caller's own kind of a line that it put over the press (`stop`), so
    /// that the caller tells its own line from the provider's with no comparison of words, and NoNetworkReading for a
    /// build's line that had no reading of the network (`build`); nil for every other line.
    struct Stop: Equatable {
        let stage: Stage
        let words: String
        var mark: AnyHashable?
    }
    private(set) var stopLine: Stop?
    var failure: String? { stopLine?.words }
    /// The caller's own kind of the line over the press (`stop(_:as:)`), or NoNetworkReading for a build's line that
    /// had no reading of the network, while that line stands; nil for any other.
    var pressLine: AnyHashable? { stopLine?.mark }
    /// **The stage that the last try had reached when it stopped**, or nil: a fixed name beside `failure`, whose words
    /// are for the owner's eyes only, so that the app's own program can say where a setup stands without them
    /// (`setup_state`, the lane "Agent install"). `token`: the provider did not take the token. `choosing`: the offer
    /// could not be read, or the press made nothing (`stop`). `making`: the server was not made. `joining`: it was
    /// made, and this Mac never saw it on the private network. One value with `failure` (`stopLine`), set in the same
    /// change as the stage: each try that starts, and `cancel`, take both away.
    var stopped: Stage? { stopLine?.stage }
    /// The provider of the server being made, or of the last try: a page left while it is made opens on it again.
    private(set) var provider: CloudProvider?
    /// The token as it is pasted: memory only, and emptied the moment it is sent.
    var tokenText = ""
    /// **Contabo's four API values as they are typed** (`ContaboKeys`): memory only. The secret and the password are
    /// emptied the moment they are sent, the ID and the user once Contabo took them.
    var contabo = ContaboFields()
    /// While the owner chooses: the server this app would make, and the servers the account holds already. nil while
    /// they are read.
    private(set) var offer: CloudOffer?
    /// **Every type of the provider that fits, each once, the cheapest first** (`CloudServers.offers`; slice 2b of the
    /// one wizard, the list under a server of "Your fleet"): `offer` is the first until the owner chooses another one
    /// (`choose`), and a stop that reads them again gives the first again.
    private(set) var choices: [CloudOffer] = []
    /// **The build stopped because the provider's account has no room for another server** (`CloudError.full`; slice
    /// 3): no type of this provider helps, so the first run offers another provider whose token this Mac holds.
    private(set) var accountFull = false
    /// The row that the owner chose in that list (`CloudOffer.kind`: Hetzner's type, another provider's size): a read
    /// after a stop ("taken") gives its next free place, when it has one, in place of the cheapest.
    private var wanted: String?
    private(set) var existing: [CloudExisting] = []
    /// The chosen server of the account, by its id; nil for the new one.
    var chosen: String?

    /// **The owner's type in the list under a server** (slice 2b): the press then makes it or nothing (`createServer`
    /// takes the offer that the owner said yes to, and only that one). Only one of `choices`, and only while the choice shows.
    func choose(_ chosen: CloudOffer) {
        guard phase == .choosing, choices.contains(chosen) else { return }
        offer = chosen
        wanted = chosen.kind
    }
    /// What the server is for, from the press that opened the choice.
    private(set) var use: CloudServerUse = .hub
    /// The page shows the account's servers, so each read of this choice reads them too (`open`); false for the
    /// manager's own server on "Your fleet", also in the read after a build's stop.
    private(set) var lists = true
    /// **Who hears of each change of `stage`, `stopped`, `use` and `provider`**: the owner of this model sets it once
    /// (the first run's page, or `AddServerEngine`), and the store keeps the facts for `setup_diagnosis`
    /// (`SetupChannel.reports`), also while the page is closed. **One change of the model calls it once, with its
    /// settled facts, and only when one of them changed** (`change`): it heard each field of one change, with the torn
    /// facts between them.
    @ObservationIgnored var onState: ((Stage, Stage?, CloudServerUse, CloudProvider?) -> Void)?
    /// **Who hears that a change of the model settled**: the first run's work (`FirstRunWork`), which opens the manager's
    /// own server's choice with the hub's and follows its stops in the same change, also while Settings has the window.
    @ObservationIgnored var onSettled: (() -> Void)?
    private struct Told: Equatable {
        let stage: Stage
        let stopped: Stage?
        let use: CloudServerUse
        let provider: CloudProvider?
    }
    @ObservationIgnored private var told: Told?
    @ObservationIgnored private var holding = 0
    @ObservationIgnored private var settling = false
    @ObservationIgnored private var settledAgain = false

    /// **Every write of the facts that the model tells** (`phase`, `stopLine`, `provider`, `use`, `tokenTaken`) is one
    /// change: its fields are set together, and who hears the model hears it once, at its end.
    private func change(_ body: () -> Void) {
        holding += 1
        body()
        holding -= 1
        settled()
    }

    /// The end of the outermost change: `onState` with its facts when they changed, then `onSettled`. A change that an
    /// `onSettled` makes is heard once that pass has ended, in a pass of its own, never inside it.
    private func settled() {
        guard holding == 0 else { return }
        let now = Told(stage: stage, stopped: stopped, use: use, provider: provider)
        if now != told {
            told = now
            onState?(now.stage, now.stopped, now.use, now.provider)
        }
        guard !settling else { settledAgain = true; return }
        settling = true
        defer { settling = false }
        repeat {
            settledAgain = false
            onSettled?()
        } while settledAgain
    }

    private static func words(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// What a list showed goes: its offer, its types, the account's servers and the choice among them.
    private func forgetList() {
        offer = nil; choices = []; existing = []; chosen = nil
    }

    /// **A new list begins** (a token sent, a list opened): every fact of the try before goes with it, in one change.
    private func beginList(_ provider: CloudProvider, use: CloudServerUse, lists: Bool, tokenTaken: Bool?, phase: Phase) {
        change {
            listing += 1
            stopLine = nil; self.provider = provider; self.use = use; anotherProject = false; self.lists = lists
            wanted = nil; accountFull = false; taken = []
            if let tokenTaken { self.tokenTaken = tokenTaken }
            forgetList()
            self.phase = phase
        }
    }

    /// **Whether a new list may begin now**: with nothing running, or over a read that waits for its next round, which
    /// it ends (a press on the provider's card, or another project, reads at once and is no longer lost in that
    /// wait). Never over a token's check or a build.
    private func takeOver() -> Bool {
        guard let work else { return true }
        guard case .readsAgain = phase else { return false }
        work.cancel()
        self.work = nil
        return true
    }
    /// "Servers in another project?": the next token replaces the one this Mac holds for Hetzner.
    private(set) var anotherProject = false
    /// **The provider took this Mac's token in this run of the page** (`sendToken`, or `open` with the token that this
    /// Mac holds): the page never asks for it again, whatever stops later, until the provider refuses the token itself,
    /// Back ends the page (`cancel`), or "Servers in another project?" asks for another one (the owner, 15 November
    /// 2026: "it goes back to the Hetzner Token page to show the error message, and asks for the token again!! when it
    /// is already there!").
    private(set) var tokenTaken = false
    /// The offers that the provider refused as taken in this run (`CloudError.taken`), by `CloudOffer.key`: the list
    /// that is read next offers the next free server, of any size that fits, also when it costs more.
    private var taken: Set<String> = []
    private var work: Task<Void, Never>?
    /// **What a list's read, and a build up to its wait for the new server, ask outside this app**: the provider, this
    /// Mac's own SSH key, the new server's join key, and the private network as this Mac sees it. A test gives stand-ins
    /// for these. Not behind it, so no test may come there: a pasted token and the look for a held one (`sendToken`,
    /// `holds`), and, from five minutes into that wait on and at its end, the private network's own list (this Mac's
    /// keychain and Tailscale's API) and the read of the network after it.
    struct Outside: Sendable {
        var servers: @Sendable (CloudProvider) -> CloudServers = { CloudServers(provider: $0) }
        var publicKey: @Sendable () async throws -> String = { try await AppSSHKey.make() }
        var joinKey: @Sendable (String) async throws -> String = { try await CloudServers.joinKey(for: $0) }
        var network: @Sendable () async -> String? = { await MacNetwork.status() }
        /// The pause between the reads of the network that name a new server (`CloudServers.newName`).
        var pause: CloudServers.Pause = { try await Task.sleep(for: $0) }
        /// The tailnet's own list of a device of this name that joined since that time, for a new key of a server that
        /// Contabo made late (`rekey`); the join's own wait reads the list itself.
        var listed: @Sendable (String, Date) async throws -> JoinedDevice? = {
            try await TailscaleFleetKey().joined(hostname: $0, since: $1)
        }
    }
    @ObservationIgnored private let outside: Outside

    init(outside: Outside = Outside()) { self.outside = outside }

    /// **A list that could not be read is read again by itself**, a minute apart, at most this many times: a
    /// provider's free servers come and go by the minute (Hetzner, 5 November 2026: none free at 15:52, free again at
    /// 16:00), and the page has no press for it (AGENTS.md: what can run by itself runs under the hood).
    static let readsAgain = 30, readAgainAfter = Duration.seconds(60)

    /// Where each provider makes the token, for the step's one link.
    static func tokenPage(_ provider: CloudProvider) -> URL {
        switch provider {
        case .hetzner: URL(string: "https://console.hetzner.cloud/projects")!
        case .digitalOcean: URL(string: "https://cloud.digitalocean.com/account/api/tokens")!
        case .vultr: URL(string: "https://my.vultr.com/settings/#settingsapi")!
        case .akamai: URL(string: "https://cloud.linode.com/profile/tokens")!
        case .hostinger: URL(string: "https://hpanel.hostinger.com/api")!
        case .contabo: URL(string: "https://my.contabo.com/api/details")!
        }
    }

    func holds(_ provider: CloudProvider) -> Bool { !anotherProject && CloudServers(provider: provider).isHeld }

    /// A token goes once, and once the provider took it the choice opens (`open`). The title moves from the press on:
    /// the field emptied and the page stood still while the token was checked.
    func sendToken(_ provider: CloudProvider, use: CloudServerUse, lists: Bool = true) {
        let token = tokenText.trimmingCharacters(in: .whitespacesAndNewlines)
        tokenText = ""
        guard !token.isEmpty, takeOver() else { return }
        send(provider, use: use, lists: lists) { try await CloudServers(provider: provider).connect(token: token) }
    }

    /// **Contabo's Connect**: its four values go once, as a token does, and once Contabo took them the choice opens.
    /// Values of the wrong form never leave this Mac: the line says so, and the fields keep what was typed.
    func sendContaboKeys(use: CloudServerUse, lists: Bool = true) {
        guard takeOver() else { return }
        guard let keys = ContaboKeys(clientID: contabo.id, clientSecret: contabo.secret, user: contabo.user,
                                     password: contabo.password) else {
            change { stopLine = CloudError.notAToken(.contabo).errorDescription.map { Stop(stage: .token, words: $0) } }
            return
        }
        contabo.secret = ""; contabo.password = ""
        send(.contabo, use: use, lists: lists) { try await CloudServers(provider: .contabo).connect(contabo: keys) }
    }

    /// A provider's token, or Contabo's values, go once (`connect`); once the provider took them the choice opens.
    /// **The token is checked before any choice**: the page's title moves from the press on (`checkingToken`, whose
    /// stage is the choice's), and no press of a choice acts until the provider took it and the offer came.
    private func send(_ provider: CloudProvider, use: CloudServerUse, lists: Bool,
                      connect: @escaping @Sendable () async throws -> Void) {
        beginList(provider, use: use, lists: lists, tokenTaken: nil, phase: .checkingToken)
        work = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { work = nil } }
            do { try await connect() } catch {
                guard !Task.isCancelled else { return }
                change { stopLine = Stop(stage: .token, words: Self.words(error)); phase = .idle }
                return
            }
            guard !Task.isCancelled else { return }
            change { tokenTaken = true; phase = .reading }
            if provider == .contabo { contabo = ContaboFields() }
            await read(provider, use: use, lists: lists)
        }
    }

    /// **Before anything is made: the servers of the account and the new one, with its price** (the owner's yes of 5
    /// November 2026). Nothing is made until the owner presses Make the server. A model whose page shows no list (the
    /// manager's own server on "Your fleet") reads none (`lists`), so no list's failure holds its press.
    func open(_ provider: CloudProvider, use: CloudServerUse, lists: Bool = true) {
        guard takeOver() else { return }
        beginList(provider, use: use, lists: lists, tokenTaken: true, phase: .reading)
        work = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { work = nil } }
            await read(provider, use: use, lists: lists)
        }
    }

    /// The new server's offer and the account's servers, read together. **A list that cannot be read fails the read**,
    /// as the offer does (the review of 17 November 2026): it left the new server alone, whose press made a second
    /// server beside the account's own.
    ///
    /// **A list that cannot be read keeps the page the server's**, with the line of why: the token's own refusal asks
    /// for a token again, and anything else (no server free now, no network, a provider that asks to wait) is read
    /// again by itself (`readsAgain`), while the title's words move. A line that a stopped build left stands until
    /// the next read gives another one or the next press.
    ///
    /// **A read that `cancel` ended writes nothing more** (Back while the token or the list is read): its page is
    /// gone, and the model is the next try's. It wrote the failure of a request that Back itself had ended, which
    /// the next page showed as its own line, and which `stopped` gave the app's own program as a stop.
    private func read(_ provider: CloudProvider, use: CloudServerUse, lists: Bool = true) async {
        let servers = outside.servers(provider)
        for round in 0...Self.readsAgain {
            if round > 0 {
                change { phase = .readsAgain(round: round) }
                try? await Task.sleep(for: Self.readAgainAfter)
            }
            guard !Task.isCancelled else { return }
            change { phase = .reading }
            async let listed = Self.list(servers, lists: lists)
            do {
                let offers = try await servers.offers(use: use, except: taken)
                guard !Task.isCancelled else { return }
                // **The offer and the account's servers come together**: an offer alone showed the new server's page
                // (the first run's "Your fleet", or `CloudChoice`'s new server alone) with its press for an account
                // whose list was still on its way. **A list that could not be read is no empty account** (the review of
                // 17 November 2026): those pages made a second server beside the account's own with one press. Its
                // failure is the read's, with its words and the next round, as the offer's is.
                let existing = try await listed.get()
                guard !Task.isCancelled else { return }
                change {
                    // A line of this read's own earlier round says nothing true any more.
                    if round > 0 { stopLine = nil }
                    let kept = offers.first { $0.kind == wanted }
                    // A type that is gone is no longer the owner's choice: a later read never brings it back by itself.
                    if kept == nil { wanted = nil }
                    self.offer = kept ?? offers[0]
                    self.choices = offers
                    self.existing = existing
                    phase = .choosing
                }
                return
            } catch {
                _ = await listed
                guard !Task.isCancelled else { return }
                // The token's own refusal is the stop of the token, as a refusal of the paste is.
                if CloudStop.refusesToken(error) {
                    change { stopLine = Stop(stage: .token, words: Self.words(error)); tokenTaken = false; phase = .idle }
                    return
                }
                change { stopLine = Stop(stage: .choosing, words: Self.words(error)) }
            }
        }
        // Read again as often as it may: the page stops looking, with its line and no moving title, until the next
        // press on the provider's card opens the list again.
        change { phase = .idle }
    }

    /// The account's servers, or why they could not be read (`read`); none for a page that shows no list.
    nonisolated private static func list(_ servers: CloudServers, lists: Bool) async -> Result<[CloudExisting], any Error> {
        guard lists else { return .success([]) }
        do { return .success(try await servers.servers()) } catch { return .failure(error) }
    }

    /// The account's server chosen in the list, or nil for the new one.
    var chosenServer: CloudExisting? { existing.first { $0.id == chosen } }

    /// **Make the server**: the new one, exactly as the step showed it, and nothing else (`createServer`'s `offer`).
    /// `made` gets the new server's name right before its provider is asked for it, and again with the provider's id
    /// once the provider answered: what Add server keeps of a server that it made for its hub (`MadeServers`).
    /// `hub`: the hub that the server is made for, by which its kept record is found (`BuildRecord`); none in a first
    /// run, which makes the server before any hub exists.
    func makeNew(for hub: URL? = nil, made: ((String, String?) -> Void)? = nil,
                 then install: @escaping (InstallTarget) -> Void) {
        guard work == nil, phase == .choosing, let provider, let offer else { return }
        change { stopLine = nil; phase = .making }
        work = Task { [weak self] in
            guard let self else { return }
            // A build that `cancel` ended leaves `work` to the next try, which can start before this one returns: a
            // stopped build reads the list again here (`read`).
            defer { if !Task.isCancelled { work = nil } }
            await build(provider, use: use, offer: offer, hub: hub, made: made, then: install)
        }
    }

    /// **Why the press made nothing**, over the press of the choice, which stays (Add server asks the hub before a
    /// server is made, and the first run reads this Mac's network before one); nil takes the line away. `mark`: the
    /// caller's own kind of that line, which `pressLine` gives back while the line stands. Only while the choice shows:
    /// a token's check, a read and a build have no press to say it over.
    func stop(_ why: String?, as mark: AnyHashable? = nil) {
        guard work == nil, phase == .choosing else { return }
        change { stopLine = why.map { Stop(stage: .choosing, words: $0, mark: mark) } }
    }

    /// **How many times a list began to open** (a token sent, a list opened, another project asked for, a choice
    /// ended): a press that waited for the hub makes its server only on the list that it was pressed on.
    private(set) var listing = 0

    /// "Servers in another project?": back to the token's field, for a token of that project, which then replaces the
    /// one this Mac holds (a Hetzner token sees its own project only).
    func askAnotherProject() {
        guard takeOver() else { return }
        change {
            listing += 1
            anotherProject = true; tokenTaken = false; taken = []; wanted = nil
            stopLine = nil; forgetList(); phase = .idle
        }
    }

    /// **The server, made with nothing typed**: a name no device of the network has, this Mac's own SSH key, a join key
    /// for that one server from the fleet's own Tailscale key, and the provider's firewall with no way in. Then the
    /// server joins the private network by itself, and the install goes on over it. The step waits for the server until
    /// its key ends, one hour (`CloudServers.joinKeyLife`): a first boot that meets the server's first updates waits for
    /// them, about nine minutes.
    ///
    /// **The build keeps its own record from the moment the provider is asked** (`BuildRecord`, written here at each
    /// of its moments and not read from this model later: `cancel` and the next try forget a stop): a server that was
    /// made and never joined stands at its provider, and the record is what still says so afterwards.
    private func build(_ provider: CloudProvider, use: CloudServerUse, offer: CloudOffer, hub: URL? = nil,
                       made: ((String, String?) -> Void)? = nil, then install: @escaping (InstallTarget) -> Void) async {
        let started = Date()
        // The stage that this build reached, for `stopped`: `stage` itself is `token` again once `cancel` ended its page.
        var reached = Stage.making
        var kept: BuildRecord?
        // What stopped the build, when a step of it failed (not a server that did not join), and its line.
        var stoppedBy: Error?
        var why: String?
        func keep() { if let kept { BuildRecords.shared.write(kept) } }
        do {
            // A name only from a reading of this Mac's network: with none, the build stops here, before any key or call.
            let (name, before) = try await CloudServers.newName(network: outside.network,
                                                                also: BuildRecord.namesInUse(BuildRecords.shared.all()),
                                                                pause: outside.pause)
            let publicKey = try await outside.publicKey()
            let authKey = try await outside.joinKey(name)
            // Before the call: a call that fails can leave the server at its provider (`CloudError.leftBehind`).
            made?(name, nil)
            kept = BuildRecord(provider: provider, use: use, hub: hub?.absoluteString, name: name)
            keep()
            // A server that was paid is in the build's record by its id at once: a quit in the long wait keeps it.
            var bought: (@Sendable (String) -> Void)?
            if provider.billsMonthly, let early = kept {
                let records = BuildRecords.shared
                bought = { @Sendable id in
                    var record = early
                    record.made(id: id)
                    records.write(record)
                }
            }
            let server = try await outside.servers(provider).createServer(
                name: name, use: use, publicKey: publicKey, authKey: authKey, offer: offer,
                rekey: Self.rekey(provider, name: name, since: started, outside: outside), bought: bought)
            kept?.made(id: server.id, type: server.type, monthlyPrice: server.monthlyPrice, currency: server.currency)
            keep()
            // F17's SP1: the hub's signed record of this server comes from this answer in memory, never from a file
            // (`ServerMade.Fresh`). A first run's server has no hub yet: the first round of its fleet signs it.
            if let hub, let record = ServerMade.Fields(machine: name.lowercased(), provider: provider, id: server.id, use: use) {
                ServerMade.Fresh.add(record, hub: hub)
            }
            made?(name, server.id)
            change { phase = .joining }
            reached = .joining
            let joinEnd = try await CloudServers.joined(name, since: Date(), status: outside.network, except: before,
                                                        listed: { try? await TailscaleFleetKey().joined(hostname: name,
                                                                                                        since: started) })
            try Task.checkCancellation()            // Back on the way back to this actor: no install, no line
            var online: String?
            if case .online(let address) = joinEnd { online = address }
            // The server is at its provider, and this Mac's Tailscale never showed it online by its name or by the
            // name that it gave. The tailnet's own list says whether it joined: the wait read it from five minutes on
            // (`listed`), and after a wait that ran to its end it is read once more here. Only when it did, and this
            // Mac's Tailscale runs in that tailnet and shows no such device, is it the policy that keeps the server
            // from this Mac (`FleetReach.keeps`), and the line names that. The list is read first, and this Mac's
            // Tailscale after it: a server that joined between the two reads is then in both.
            var listed: JoinedDevice?
            var status = ""
            if online == nil {
                if case .listed(let device) = joinEnd { listed = device } else {
                    listed = try? await TailscaleFleetKey().joined(hostname: name, since: started)
                    try Task.checkCancellation()
                }
                if let device = listed {
                    status = await MacNetwork.status() ?? ""
                    try Task.checkCancellation()
                    // This Mac sees it online by another name, at an address of the list's device: the install goes on.
                    online = Self.seen(device, in: status)
                }
            }
            if let address = online {
                // **A first run's own server is kept for the hub that it becomes** ("Start again" deletes a
                // server only by this Mac's own record of it for its hub): no hub exists yet, and its address
                // is known now, the server's own on the private network at the hub's port, which is what the
                // claim then gives the app (`StartAgain.hubAddress`).
                let future = hub == nil && use == .hub ? StartAgain.hubAddress(onNetwork: address) : nil
                if let future { MadeServers.note(name, id: server.id, hub: future) }
                kept?.joined(hub: future?.absoluteString)
                keep()
                install(InstallTarget(host: address, user: "root", port: 22, identityFile: AppSSHKey.path()))
                change { phase = .idle }
                return
            }
            if let device = listed {
                let words = FleetReach.keeps(device, from: status) ? FleetReach.hidden(name, hub: use == .hub)
                    : FleetReach.unseen(name)
                // The private network's own list has the server, and this Mac did not see it.
                kept?.end(cancelled: Task.isCancelled, onNetwork: true)
                keep()
                change { stopLine = Stop(stage: reached, words: words); phase = .idle }
                return
            }
            why = CloudServers.notJoined(name, at: provider)
        } catch {
            // Back ended the build (`cancel`), which set the step back already: what the end threw is no failure.
            if !Task.isCancelled { why = Self.words(error) }
            // What the call for the server left at the provider, when it is the call that failed.
            kept?.callEnded(with: error)
            // **A call that left nothing at the provider leaves no name with no id among the hub's kept servers**: such
            // an entry holds every server of the account with that name (`MadeServers.holds`), another fleet's too.
            if let hub, let record = kept, record.atProvider == .nothing, record.serverID == nil {
                MadeServers.forget(record.name, emptyOnly: true, hub: hub)
            }
            stoppedBy = error
            if !Task.isCancelled, case CloudError.full = error { accountFull = true }
        }
        // **Back ended this build** (`cancel`, which set the page back already): the record says so, and nothing of
        // the page changes, which can hold a new try by now (`stopped` stays nil, as its failure line does).
        if Task.isCancelled { kept?.end(cancelled: true); keep(); return }
        // No join that this Mac saw: the build stopped. Nothing is kept of a try that stopped before the call for its
        // server began.
        kept?.end(cancelled: Task.isCancelled)
        keep()
        // The line of a build that had no reading of the network keeps that as its kind, as a caller's own line does.
        let mark: AnyHashable? = stoppedBy is NoNetworkReading ? AnyHashable(NoNetworkReading()) : nil
        let line = why.map { Stop(stage: reached, words: $0, mark: mark) }
        // **A stop after the provider took the token never asks for it again** (the owner, 15 November 2026). When this
        // try left nothing at the provider, the page is the choice again, read anew, with this stop's line over its
        // press: the next free server, with its price, when the one shown was taken meanwhile. A server that was made,
        // a provider's refusal (which can be its own fault answer, with the server made all the same), a call whose end
        // is not known, and a thing that the app could not delete stay at `token`, where the page shows the line alone
        // (`CloudStop.readsListAgain`).
        if !Task.isCancelled, reached == .making, let error = stoppedBy, CloudStop.readsListAgain(after: error, called: kept != nil) {
            if case CloudError.taken = error { taken.insert(offer.key) }
            change { listing += 1; stopLine = line; forgetList(); phase = .reading }
            await read(provider, use: use, lists: lists)
            return
        }
        change {
            stopLine = line
            if let error = stoppedBy, CloudStop.refusesToken(error) { tokenTaken = false }
            phase = .idle
        }
    }

    /// **The address at which this Mac sees online a server that the tailnet's own list has**, by an address of the
    /// list's device and under any name: Tailscale calls it `<name>-1` beside an older device of its name, and the
    /// host name that it gave can be another one too. nil when this Mac sees it at none.
    nonisolated static func seen(_ device: JoinedDevice, in status: String) -> String? {
        FleetOnTailscale.devices(in: status).first { $0.online && device.addresses.contains($0.address) }?.address
    }

    /// **A new network key for a server that Contabo made late** (`CloudServers.contabo`), or nil: never for a server
    /// that joined already, by this Mac's network (its name in Tailscale, or the host name that it gave, when Tailscale
    /// named it `worker-5-1`) or by the tailnet's own list, and none when that list cannot be read twice, since a
    /// server that joined must never lose its system to a second install. Another provider makes its server within the
    /// key's hour, and gets none.
    nonisolated static func rekey(_ provider: CloudProvider, name: String, since: Date,
                                  outside: Outside) -> (@Sendable () async throws -> String?)? {
        guard provider == .contabo else { return nil }
        return {
            if let json = await outside.network(),
               FleetOnTailscale.devices(in: json).contains(where: { $0.name == name || $0.host == name }) { return nil }
            var read = false
            for _ in 0..<2 where !read {
                do {
                    if try await outside.listed(name, since) != nil { return nil }
                    read = true
                } catch {}
            }
            guard read else { return nil }
            return try await outside.joinKey(name)
        }
    }

    /// Ends a build or a choice, and forgets a paste that was never sent: every fact of the try goes, in one change
    /// (the review of 3 December 2026: the owner's type in the list, and a page's "no list", outlived it).
    func cancel() {
        work?.cancel(); work = nil
        change {
            listing += 1
            stopLine = nil; phase = .idle; provider = nil; accountFull = false
            forgetList(); anotherProject = false; tokenTaken = false; taken = []; wanted = nil; lists = true
        }
        tokenText = ""
        contabo = ContaboFields()
    }
}

// MARK: - Any VPS, by its address

@MainActor @Observable
final class FleetVPSModel {
    enum Phase: Equatable {
        case address, checking
        case password(ServerCheck.PasswordNeed)
        case waiting(String)
        case ready(summary: String, changes: String)
        case stopped(String)
    }

    var addressText = ""
    /// The password as it is typed: memory only, emptied the moment it is sent (`PasswordOnce`).
    var passwordText = ""
    private(set) var phase: Phase = .address
    private(set) var target: InstallTarget?
    /// The password of a `sudo` that asks for one, for the install that follows, which clears it when it ends.
    private(set) var sudoPassword: PasswordOnce.Password?
    /// The name of this Mac's own network, for the stop of a server that is on another one.
    var tailnet: String?
    private var work: Task<Void, Never>?
    /// **Each run of a check is counted** (the review of 3 December 2026): a run that `reset` ended, or that a newer
    /// one replaced, writes nothing after its next wait: no phase, no target, and never the `work` of the run after it.
    @ObservationIgnored private var runs = 0

    var host: String { target?.host ?? addressText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// One run at a time: `body` gets whether it is still the model's current run, to ask after each of its waits.
    private func start(_ body: @escaping @MainActor (FleetVPSModel, _ current: @escaping @MainActor () -> Bool) async -> Void) {
        runs += 1
        let mine = runs
        work = Task { [weak self] in
            guard let self else { return }
            let current: @MainActor () -> Bool = { [weak self] in self?.runs == mine && !Task.isCancelled }
            defer { if self.runs == mine { self.work = nil } }
            await body(self, current)
        }
    }

    func check(job: InstallJob) {
        let typed = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, work == nil else { return }
        target = nil
        phase = .checking
        start { model, current in
            let named = await InstallTarget.named(typed)
            guard current() else { return }
            if let problem = named.problem { model.phase = .stopped(problem); return }
            model.target = named
            await model.read(named, job: job, current: current)
        }
    }

    /// One check, and a busy server read again every fifteen seconds until it says something else. The key file that
    /// let the check in is the server's key from then on: for the password's step and for the install (`ServerCheck.run`).
    private func read(_ target: InstallTarget, job: InstallJob, current: @MainActor () -> Bool) async {
        var target = target
        while current() {
            let result = await ServerCheck.run(target, job: job, holdsSudoPassword: sudoPassword != nil, tailnet: tailnet)
            guard current() else { return }
            target = result.target
            self.target = target
            switch result.verdict {
            case .ready(let summary, let changes): phase = .ready(summary: summary, changes: changes); return
            case .needsPassword(let need): phase = .password(need); return
            case .stop(let why): phase = .stopped(why); return
            case .wait(let why):
                phase = .waiting(why)
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    func givePassword(job: InstallJob) {
        guard case .password(let need) = phase, let target, !passwordText.isEmpty, work == nil else { return }
        let password = PasswordOnce.Password(passwordText)
        passwordText = ""
        phase = .checking
        start { model, current in
            let answer = await PasswordOnce.run(target, need: need, password: password)
            guard current() else { password.clear(); return }
            switch answer {
            case .ready(let keyed, let keeps):
                model.target = keyed
                if keeps { model.sudoPassword = password } else { password.clear(); model.sudoPassword = nil }
                await model.read(keyed, job: job, current: current)
            case .refused(let why):
                password.clear()
                model.phase = .stopped(why)
            }
        }
    }

    func again(job: InstallJob) {
        guard let target, work == nil else { reset(); return }
        phase = .checking
        start { model, current in await model.read(target, job: job, current: current) }
    }

    /// Back to the address's field, with nothing of the server before: its run ends, and its target and its
    /// password go, so no later title names that server.
    func reset() {
        runs += 1
        work?.cancel(); work = nil
        phase = .address
        target = nil
        sudoPassword?.clear(); sudoPassword = nil
    }
}

// MARK: - The views of the steps

/// One choice of a step, as a card: a mark and a name of a few words, and nothing else (the owner, 3 November 2026:
/// "too much text").
/// **A choice of a setup step, as a card**: its mark, its name, and one short line under the name where it has one (the
/// owner's yes of 9 November 2026 to the VPS page: "each option with the proper logo and maybe a very short description
/// below"). The line is at the step's one size, muted.
struct SetupChoice<Mark: View>: View {
    let title: String
    var line: String?
    @ViewBuilder var mark: () -> Mark
    /// The card takes all the height that its row gives it, so the cards of one row stand at one height (the welcome
    /// page's two ways, whose second title can take two lines). False everywhere else: the card is as high as its words.
    var fillsRow = false
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 10) {
                mark()
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(SetupMetrics.choiceFont).foregroundStyle(FleetStyle.text)
                    if let line { Text(line).font(SetupMetrics.textFont).foregroundStyle(FleetStyle.muted) }
                }
                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
            }
            .padding(18).frame(maxWidth: .infinity, minHeight: 104, maxHeight: fillsRow ? .infinity : nil,
                               alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(FleetCardButtonStyle())
    }
}

/// **The VPS page's cards, three in a row** (the owner's yes of 9 November 2026 to the page that showed them, "Yes, build
/// it"): each provider that makes the server from one token, with its real logo and one short line under its name, and
/// Other VPS, any server by its address, last. The first run's VPS for the fleet and Add server's VPS for the agents
/// show the same cards; `id` starts the accessibility name of each.
struct CloudCards: View {
    let id: String
    /// The providers whose cards show, in their order (`CloudProvider.shown`, `addServer`).
    var providers: [CloudProvider] = CloudProvider.shown
    let choose: (CloudProvider) -> Void
    let other: () -> Void

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 3), spacing: 14) {
            ForEach(providers, id: \.self) { provider in
                SetupChoice(title: provider.name, line: Self.line(provider), mark: { CloudMark(provider: provider) },
                            choose: { choose(provider) })
                    .accessibilityIdentifier("\(id)-cloud-\(provider.rawValue)")
            }
            SetupChoice(title: String(l10n: "Other VPS"), line: String(l10n: "Any server by SSH"), mark: { IconTile(symbol: "server.rack") }, choose: other)
                .accessibilityIdentifier("\(id)-cloud-other")
        }
    }

    /// The short line under each provider's name, in the words the owner approved.
    static func line(_ provider: CloudProvider) -> String {
        switch provider {
        case .hetzner: String(l10n: "Best price")
        case .digitalOcean: String(l10n: "Simple to use")
        case .vultr: String(l10n: "Many regions")
        case .akamai: String(l10n: "Formerly Linode")
        // The mock-up's words of 25 November 2026 (the owner's "Yes, as drawn").
        case .contabo: String(l10n: "More memory for less")
        case .hostinger: String(l10n: "Monthly plans")
        }
    }
}

/// **The link to a provider's step-by-step guide on founderizer.com**: one muted line under the field of its key (the
/// owner's "Yes, as drawn" of 25 November 2026), in the language of the app's words. None for a provider whose guide is
/// not on the site (`CloudProvider.guide`).
struct GuideLink: View {
    let provider: CloudProvider

    var body: some View {
        if let url = provider.guidePage {
            SetupLink(String(l10n: "Step-by-step guide ↗")) { NSWorkspace.shared.open(url) }
                .accessibilityIdentifier("cloud-token-guide")
        }
    }
}

/// **Contabo's four API values and Connect** (the owner's "Yes, as drawn: four fields and Connect" of 25 November
/// 2026, in place of the one token field): each value with its label over its field, the ID and the user in words
/// with the drawing's examples, the secret and the password as dots, and Connect, which Return presses too once all
/// four are there. The cursor starts in the first field, as a token's field has it.
struct ContaboKeyFields: View {
    @Binding var fields: ContaboFields
    let connect: () -> Void
    @FocusState private var id: Bool
    @FocusState private var secret: Bool
    @FocusState private var user: Bool
    @FocusState private var password: Bool

    /// All four hold something; their form is checked by Connect (`ContaboKeys`), which says what is wrong.
    private var complete: Bool {
        [fields.id, fields.secret, fields.user, fields.password].allSatisfy {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            label(String(l10n: "Client ID"))
            plain("INT-1234567", text: $fields.id, focus: $id).accessibilityIdentifier("add-server-contabo-id")
            label(String(l10n: "Client secret"))
            hidden($fields.secret, focus: $secret).accessibilityIdentifier("add-server-contabo-secret")
            label(String(l10n: "API user (your login email)"))
            plain("you@example.com", text: $fields.user, focus: $user)
                .accessibilityIdentifier("add-server-contabo-user")
            label(String(l10n: "API password"))
            hidden($fields.password, focus: $password).accessibilityIdentifier("add-server-contabo-password")
            Button(String(l10n: "Connect"), action: connect)
                .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(!complete)
                .padding(.top, SetupMetrics.gap / 2)
                .accessibilityIdentifier("add-server-contabo-connect")
        }
        // Not after a front from outside, until the owner's click (`AppFront`): the page then takes no key.
        .task { if !AppFront.holdsKeys { id = true } }
    }

    private func label(_ words: String) -> some View {
        Text(words).font(SetupMetrics.textFont).foregroundStyle(FleetStyle.muted)
            .frame(width: SetupMetrics.field, alignment: .leading)
    }

    private func plain(_ example: String, text: Binding<String>, focus: FocusState<Bool>.Binding) -> some View {
        TextField(text: text, prompt: Text(verbatim: "")) { Text(example) }
            .fieldPlaceholder(example, shows: text.wrappedValue.isEmpty)
            .setupField(focus: focus)
            .onSubmit { if complete { connect() } }
    }

    private func hidden(_ text: Binding<String>, focus: FocusState<Bool>.Binding) -> some View {
        SecureField(text: text, prompt: Text(verbatim: "")) { Text(verbatim: "") }
            .setupField(focus: focus)
            .onSubmit { if complete { connect() } }
    }
}

/// **A cloud provider's real logo on its tile** (`CloudLogo`), at the size of a card's mark, and at the step's mark over
/// the provider's own pages (its token, its choice and its build): a white tile with the provider's mark in its middle,
/// and Hetzner's red square as the whole tile.
struct CloudMark: View {
    let provider: CloudProvider
    var size: CGFloat = 34

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.26)
        let logo = CloudLogo.fillsTile(provider.rawValue) ? size : size * 0.65
        ZStack {
            tile.fill(Color.white)
            CloudLogo.image(provider.rawValue)?.resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: logo, height: logo)
        }
        .frame(width: size, height: size)
        .clipShape(tile)
        .accessibilityHidden(true)
    }
}

/// **The lines that a policy file must get from the owner's own hand, with their one Copy**: the words over them say
/// what the file misses and where it is kept (`says`), and the lines stand whole in their box. A line that is wider
/// than the box goes on in the next line, and the box is as high as its lines: until 13 November 2026 a long line ran
/// out of the box's right edge (the owner, of this page: "what is this?? not good!"). Copy takes the lines as they are.
struct PolicyLines: View {
    /// The words over the lines. The default is true of every file that this app does not write: one that another
    /// tool keeps, and one in which it cannot see where the lines belong.
    var says = String(l10n: "Add these lines to your Tailscale policy file, then paste a key again.")
    let lines: String
    let copied: Bool
    let copy: () -> Void

    var body: some View {
        VStack(spacing: SetupMetrics.gap) {
            SetupWarning(says)
            Text(lines).font(FormMetrics.code).textSelection(.enabled).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(FleetStyle.canvas, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
                .overlay(RoundedRectangle(cornerRadius: FormMetrics.inner).strokeBorder(FleetStyle.line, lineWidth: 0.5))
                .accessibilityIdentifier("policy-lines")
            Button(copied ? "Copied" : "Copy") { copy() }.buttonStyle(FleetPrimaryButtonStyle())
        }
    }
}

/// **The servers of the account and a new one, before anything is made** (the owner's yes of 5 November 2026 to the
/// list of existing servers, "they should be able to choose them instead of adding new ones", and to the step that
/// asks before a server is made, "they need to know!"). Each server of the account is a row, and the new server is the
/// last one, with what it costs; a server that cannot be used is grey with its short reason. An account with no
/// server shows the new server alone: its size, where, and what it costs. The one press says what it does. A Hetzner
/// token sees its own project only, so its list offers another project's token.
struct CloudChoice: View {
    @Bindable var cloud: FleetCloudModel
    let job: InstallJob
    /// The names of the fleet's own servers, in lower case.
    let fleet: Set<String>
    /// What the hub and this Mac say now of the fleet's servers, for the words of a server that Founderizer made
    /// (`CloudExisting.unfit`). The first run's list has no fleet yet, and none.
    var known: FleetKnown?
    /// **A server that the fleet holds already and can take again** (`CloudExisting.reuse`): its row keeps its words and
    /// can be chosen. In the first run's list of the fleet's own VPS it is the hub's server that this Mac made, whose
    /// install can run again (`CloudExisting.hubAgain`).
    var reuse: (CloudExisting) -> CloudReuse? = { _ in nil }
    /// **The words of a row that `reuse` makes usable, in place of the row's own**, or nil to keep them. The first
    /// run's list says "Made for your hub" there (the owner's yes of 18 November 2026 to those words on that row): the
    /// row can be chosen, and "Used by Founderizer" stays the words of a grey row.
    var reuseWords: String?
    let makeNew: () -> Void
    let use: (CloudExisting) -> Void

    var body: some View {
        if let offer = cloud.offer {
            VStack(spacing: SetupMetrics.gap) {
                if cloud.existing.isEmpty && bought.isEmpty { alone(offer) } else { list(offer) }
                // An account of many servers scrolls: the press stays in view (`SetupAction`).
                SetupAction {
                    // Why the press made nothing (`FleetCloudModel.stop`), over the press: under the choice, a list
                    // that scrolls keeps the press at the window's bottom and would cover the line.
                    if cloud.stage == .choosing, let failure = cloud.failure { SetupWarning(failure) }
                    Button(press(offer)) {
                        if let server = cloud.chosenServer { use(server) } else { makeNew() }
                    }
                    .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("cloud-choice-press")
                    // What a press that buys a server at a provider that bills by the month charges, and how it stops.
                    if cloud.chosenServer == nil, let line = offer.chargeLine {
                        Text(line).font(SetupMetrics.textFont).foregroundStyle(FleetStyle.muted)
                            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cloud-choice-charge")
                    }
                    if cloud.provider == .hetzner {
                        SetupLink(String(l10n: "Servers in another project?")) { cloud.askAnotherProject() }
                            .accessibilityIdentifier("cloud-choice-project")
                    }
                }
            }
        }
    }

    /// **The servers that the account bought and did not set up** (Hostinger's `initial`): each is a row of its own, and
    /// its press sets it up and charges nothing.
    private var bought: [CloudOffer] { cloud.choices.filter(\.paid) }

    /// The press's words: the account's server, a bought one, a new one that a provider that bills by the month sells,
    /// or a new one.
    private func press(_ offer: CloudOffer) -> String {
        if cloud.chosenServer != nil { return String(l10n: "Use this server") }
        if offer.paid { return String(l10n: "Set up this server") }
        return offer.provider.billsMonthly ? String(l10n: "Buy the server") : String(l10n: "Make the server")
    }

    /// The new server alone: what it is, where, and what it costs.
    private func alone(_ offer: CloudOffer) -> some View {
        FormSection {
            FormRow("Size") { value(offer.size) }
            FormRow("Location") { value(offer.place) }
            FormRow("Price") { value(String(l10n: "\(offer.priceWords), billed by \(offer.provider.name)")) }
        }
        .accessibilityIdentifier("cloud-choice-new")
    }

    private func value(_ words: String) -> some View {
        Text(words).font(SetupMetrics.textFont).foregroundStyle(FleetStyle.muted).lineLimit(1).minimumScaleFactor(0.8)
    }

    /// The account's servers, then the new one, chosen by default.
    private func list(_ offer: CloudOffer) -> some View {
        FormSection {
            ForEach(cloud.existing) { server in
                let why = server.unfit(for: job, fleet: fleet, known: known)
                let again = reuse(server) != nil
                let words = again ? reuseWords ?? why : why
                row(server.name, detail: [server.summary, words].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                    chosen: cloud.chosen == server.id, usable: why == nil || again) { cloud.chosen = server.id }
            }
            ForEach(bought, id: \.key) { server in
                row(server.label ?? server.plan ?? "VPS", detail: server.boughtRow, chosen: cloud.chosen == nil && cloud.offer == server,
                    usable: true) { cloud.chosen = nil; cloud.choose(server) }
            }
            // The new server: the one that the press makes, or with a bought server chosen, the first one for sale.
            if let fresh = offer.paid ? cloud.choices.first(where: { !$0.paid }) : offer {
                row(String(l10n: "New server"), detail: fresh.row, chosen: cloud.chosen == nil && !offer.paid, usable: true) {
                    cloud.chosen = nil
                    cloud.choose(fresh)
                }
            }
        }
        .accessibilityIdentifier("cloud-choice-list")
    }

    private func row(_ title: String, detail: String, chosen: Bool, usable: Bool,
                     choose: @escaping () -> Void) -> some View {
        Button(action: choose) {
            FormRow(title, symbol: chosen ? "largecircle.fill.circle" : "circle", detail: detail) { EmptyView() }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!usable).opacity(usable ? 1 : 0.45)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// **The first run's page "Your fleet"** (slice 2 of the one wizard; the owner's "that is brilliant!" of 16 November
/// 2026 to the build page's picture): the fleet as the slider's page drew it, each server that the press makes with its
/// size and its price under it (`CloudOffer.brief`), and one press for all of them, "Make the server" on 1 server and
/// "Make 2 servers" with the manager's own server (`ServersStep.firstPress`). It takes the place of the new server
/// alone (`CloudChoice`'s rows of size, place and price), and shows once each offer is read; the line over the press
/// and the link to another project stay as there.
struct FirstFleetChoice: View {
    @Bindable var cloud: FleetCloudModel
    /// The model of the manager's own server, on 2 servers and 1 per agent; nil on 1 server.
    var managers: FleetCloudModel?
    let plan: FleetPlan
    let step: ServersStep
    /// **Another provider for the hub's server, and for the manager's own** (slice 2b; each capsule's "Another
    /// provider"): the first run takes each one there (`FirstRunView.hubAt`, `managersAt`).
    var hubAt: (CloudProvider) -> Void = { _ in }
    var managersAt: (CloudProvider) -> Void = { _ in }
    let make: () -> Void
    /// The providers whose token this Mac holds, read as the page shows: each other one "asks for its token".
    @State private var held: Set<CloudProvider> = []

    var body: some View {
        if cloud.offer != nil, managers == nil || managers?.offer != nil {
            VStack(spacing: SetupMetrics.gap) {
                ServerBoxes(plan: plan, step: step, choices: [
                    choice(cloud, title: String(l10n: "Your hub"), elsewhere: hubAt),
                    managers.flatMap { choice($0, title: String(l10n: "\(plan.names[0])'s server"), elsewhere: managersAt) },
                ])
                .accessibilityIdentifier("first-run-fleet")
                SetupAction {
                    // Why the press made nothing (`FleetCloudModel.stop`), over the press, as in `CloudChoice`.
                    if cloud.stage == .choosing, let failure = cloud.failure { SetupWarning(failure) }
                    Button(step.firstPress) { make() }
                        .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("cloud-choice-press")
                    if cloud.provider == .hetzner {
                        SetupLink(String(l10n: "Servers in another project?")) { cloud.askAnotherProject() }
                            .accessibilityIdentifier("cloud-choice-project")
                    }
                }
            }
            .onAppear { held = Set(CloudProvider.allCases.filter { CloudServers(provider: $0).isHeld }) }
        }
    }

    private func choice(_ model: FleetCloudModel, title: String,
                        elsewhere: @escaping (CloudProvider) -> Void) -> ServerBoxChoice? {
        ServerBoxChoice.of(model, title: title, held: held, elsewhere: elsewhere)
    }
}

extension ServerBoxChoice {
    /// One server's capsule: its provider's five cheapest types that fit, the cheapest first, with the one that the
    /// press makes checked, then each other provider (`held`: the providers whose token this Mac holds). nil while its
    /// offer is read.
    @MainActor static func of(_ model: FleetCloudModel, title: String, held: Set<CloudProvider>,
                              elsewhere: @escaping (CloudProvider) -> Void) -> ServerBoxChoice? {
        guard let offer = model.offer, let provider = model.provider else { return nil }
        // The type that the press makes is always a row: one dearer than the fifth takes the fifth's place.
        var shown = Array(model.choices.prefix(ServerBoxChoice.types))
        if !shown.contains(offer), !shown.isEmpty { shown[shown.count - 1] = offer }
        let types = shown.map {
            FleetOption(ServerBoxChoice.Pick.offer($0.key), $0.choice, detail: $0.amount, section: provider.name)
        }
        let others = CloudProvider.shown.filter { $0 != provider }.map { other in
            FleetOption(ServerBoxChoice.Pick.provider(other), other.name,
                        detail: held.contains(other) ? nil : String(l10n: "asks for its token"),
                        section: String(l10n: "Another provider"))
        }
        let choices = model.choices
        return ServerBoxChoice(title: title, label: offer.pick, options: types + others,
                               selected: .offer(offer.key)) { pick in
            switch pick {
            case .offer(let key): if let chosen = choices.first(where: { $0.key == key }) { model.choose(chosen) }
            case .provider(let other): elsewhere(other)
            }
        }
    }
}

/// While a server is made at a provider and joins the private network: the moving title of the whole build, the line
/// of what runs and the bar of its four steps (`SetupPhases`; F4's look (a), the owner's choice of 22 November 2026).
/// The first step runs for the whole build: the install that follows starts at it too ("Starting your server"), so the
/// bar never goes back between the two pages.
struct CloudBuilding: View {
    let stage: FleetCloudModel.Stage
    /// The install that follows the build: the fleet's own VPS, or a server that joins it.
    var job: InstallJob = .hub
    /// The provider that makes the server, for the line of what runs now.
    var provider: CloudProvider?

    var body: some View {
        SetupPhases(names: InstallPhases.names, current: 0, minutesLeft: minutesLeft, status: status)
            .accessibilityIdentifier("cloud-phases")
    }

    private var status: String? {
        switch stage {
        // Contabo checks an order before it makes the server (the owner's yes of 25 November 2026 to "the build page
        // says so while it waits").
        case .making where provider == .contabo:
            String(l10n: "Making your server at Contabo. It can take from a few minutes to some hours, and Contabo can ask a new account to verify itself first.")
        case .making: provider.map { String(l10n: "Making your server at \($0.name)") } ?? String(l10n: "Making your server")
        case .joining: String(l10n: "Starting your server")
        case .token, .choosing: nil
        }
    }

    /// The build's own time while the server is made (about 75 seconds on the proof run of 5 November 2026, from the
    /// press to the server on the private network), and the steps of the install that follows, as its plan names them,
    /// rounded up as the install's page rounds them.
    private var minutesLeft: Int {
        let target = InstallTarget(host: "server")
        let plan = job == .hub ? InstallPlan.hub(target: target, source: "", authKey: nil)
            : InstallPlan.join(target: target, line: "", code: "", authKey: nil)
        let seconds = plan.steps.reduce(stage == .joining ? 0 : 75) {
            $0 + (InstallPhases.seconds[$1.id] ?? InstallPhases.otherStep)
        }
        return Int((Double(seconds) / 60).rounded(.up))
    }
}

/// **The one-time password's field**: the app's one field in the step's size, with its dots, its cursor when the step
/// opens, and Return to send it (`PasswordOnce`).
struct SetupSecureField: View {
    let placeholder: String
    @Binding var text: String
    let submit: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        SecureField(text: $text, prompt: Text(verbatim: "")) { Text(placeholder) }
            .fieldPlaceholder(placeholder, shows: text.isEmpty)
            .setupField(focus: $focused)
            .onSubmit(submit)
            .task { focused = true }
    }
}
