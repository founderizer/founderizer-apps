import FleetCore
import SwiftUI

/// An agent's Settings as the hub has them (team.json and the machine reading), and the saves of its controls. Each
/// control saves itself. Saves go one at a time through the store; a newer value of a field that still waits replaces
/// the older one. Each save goes against the newest team.json. When the hub refuses it with 409 because team.json
/// changed elsewhere, the save reads team.json again and sends only this field's change again, with no question;
/// when that same field changed elsewhere, the control shows the new value instead.
@MainActor @Observable
final class AgentSettingsModel {
    typealias Field = AgentSettingEdit.Field
    let agent: String
    let hub: URL
    let database: String
    /// **What it reads is the store's** (`FleetStore.reading`), under the names that every page reading the same route
    /// shares: a page that opens draws team.json, the machines and the servers as any page read them last. The pages
    /// that take this model give it their store.
    @ObservationIgnored weak var store: FleetStore?
    private(set) var team: TeamSnapshot? {
        get { store?.reading("team.snapshot") } set { keep(newValue, as: "team.snapshot") }
    }
    private(set) var machines: MachineList? {
        get { store?.reading("machines") } set { keep(newValue, as: "machines") }
    }
    /// The servers, read while the hub can rename an agent (`agent_rename`): the newest job of the agent's server
    /// says whether its rename goes on or stopped.
    private(set) var servers: ServerList? {
        get { store?.reading("servers.list") } set { keep(newValue, as: "servers.list") }
    }
    private(set) var readError: String?
    /// When the first of the reads of team.json that failed in a row failed: one break of them says nothing
    /// (`FleetStore.pageReadingIsOld`).
    private(set) var readFailedSince: ContinuousClock.Instant?
    /// **One field's save, in one record**: the value that waits, is sent now or that the hub refused (the control shows
    /// it), its row's state, and the number of its newest value. A send compares that number before it writes anything,
    /// so a value that was dropped or replaced while its request went writes nothing into its row any more.
    struct Slot: Equatable {
        var edit: AgentSettingEdit?
        var state: SaveState?
        var version = 0
    }

    /// **The one sender of this model's saves**: none, the field that it sends, or that field's request that waits for
    /// the hub's answer, whose Retry sends the same request again. The saves go one at a time, in their order, as the
    /// store's lane takes them (R23): a request of the lane that waits for its answer holds the lane, so the fields after
    /// it wait for it here, and a newer value of its own field goes after its answer.
    enum Sender: Equatable {
        case idle
        case sending(Field)
        case unanswered(Field, UUID)
    }

    private var slots: [Field: Slot] = [:]
    /// The value of each field that waits or is sent now, or that the hub refused. The control shows it.
    var values: [Field: AgentSettingEdit] { slots.compactMapValues(\.edit) }
    var states: [Field: SaveState] { slots.compactMapValues(\.state) }
    /// The box of Capabilities that he switched last: its row has the save's mark and a refusal, also when he comes back
    /// to the page while the save waits (a view's own state would have forgotten it).
    var switchedBox: String?
    /// The fields that wait for their save, the one that is sent now first.
    private var order: [Field] = []
    private var sender = Sender.idle
    /// The wait for the answer of the request that has none yet: the drop of its field ends it (`drop`).
    private var answerWait: Task<SaveResult, Never>?

    init(agent: String, hub: URL, database: String) { self.agent = agent; self.hub = hub; self.database = database }

    var line: ReportingLine? { team?.lines.first { $0.agent == agent } }
    var machine: MachineStatus? { machines?.machines.first { $0.agent == agent } }
    /// A field waits for its save.
    var isSaving: Bool { !order.isEmpty }

    /// **A new visit counts its own break** (`readFailedSince`): reads that failed in an earlier visit say nothing to
    /// it at its first failed read.
    func visited() { if readFailedSince != nil { readFailedSince = .now } }

    /// Reads team.json. A first reading of a page that opened at `start` waits until a loading line that showed has
    /// stood half a second (`FleetStore.settle`).
    @discardableResult func readTeam(since start: ContinuousClock.Instant? = nil) async -> Bool {
        let first = team == nil
        do {
            let read = try await HubClient().team(hub: hub, database: database)
            if first, let start { await store?.settle(since: start) }
            team = read
            readError = nil; readFailedSince = nil
            return true
        } catch {
            if first, let start { await store?.settle(since: start) }
            if !Task.isCancelled {
                readError = String(l10n: "The settings could not be read. Check the connection.")
                readFailedSince = readFailedSince ?? .now
            }
            return false
        }
    }

    func readMachines() async {
        guard let list = try? await HubClient().machines(hub: hub, database: database) else { return }
        // **"Waiting for … to load the new settings." comes and goes with the motion of a save's line**
        // (`SaveState.lineMotion`; the reviews of 30 October 2026): after a save it came in one frame and moved the rows
        // under it.
        let pending = { (list: MachineList?) in list?.machines.first { $0.agent == self.agent }?.settings_pending == true }
        withAnimation(pending(machines) != pending(list) ? SaveState.lineMotion : nil) { machines = list }
    }

    func readServers() async {
        if let list = try? await HubClient().servers(hub: hub, database: database) { servers = list }
    }

    /// **Where the agent can move** (`MoveTargets`, owner feature `agent_move_targets`), for the menu of its Server row:
    /// read while the hub has the read. A read that fails keeps the one before.
    private(set) var targets: MoveTargets?

    func readTargets() async {
        if let read = try? await HubClient().moveTargets(hub: hub, database: database, agent: agent) { targets = read }
    }

    /// Keeps a reading for this model's hub generation only: a read that answers after the window moved to another
    /// keeps nothing there.
    private func keep(_ value: Any?, as name: String) {
        guard let store, store.hub == hub, store.state?.db == database else { return }
        store.keep(value, as: name)
    }

    /// Saves one field: at once when nothing else is sent, else after the requests before it.
    func save(_ edit: AgentSettingEdit, store: FleetStore) {
        let field = edit.field
        slots[field, default: Slot()].edit = edit
        slots[field, default: Slot()].version += 1
        set(.saving, for: field)
        if !order.contains(field) { order.append(field) }
        if sender == .idle { Task { await drain(store: store) } }
    }

    /// A field's save state, **with the motion of its line** (`SaveState.motion`): a failure's line and Try again come
    /// and go over 0.2 s, and the rows under them move with them.
    private func set(_ state: SaveState?, for field: Field) {
        withAnimation(SaveState.motion(from: slots[field]?.state, to: state)) { slots[field, default: Slot()].state = state }
    }

    /// The field's newest value is still `version`: its send may write into its row.
    private func current(_ field: Field, _ version: Int) -> Bool { slots[field]?.version == version }

    /// The same request again while it waits for its answer, in its own lane (R23: never another row's or chat's
    /// request that waits meanwhile); else the refused value as a new save.
    func retry(_ field: Field, store: FleetStore) {
        if case .unanswered(field, let id) = sender { Task { await store.retry(request: id) } }
        else if let edit = values[field] { save(edit, store: store) }
    }

    /// **What a toggle or a choice shows**: the value on its way, or the hub's value once a save of it failed (fix round
    /// 3, item 16), with the row's failure line and Try again, which sends the refused value again (`values`). Browser
    /// stayed checked for 3 s after the hub refused it. A text field keeps what he typed (`values`).
    func shown(_ field: Field) -> AgentSettingEdit? {
        guard let slot = slots[field], slot.state?.failure == nil else { return nil }
        return slot.edit
    }

    /// Forgets a field's value that has not gone yet: after a provider switch, the hub gives the model its defaults. A
    /// value that is on its way writes nothing into its row any more (`current`), and the wait for the answer of its
    /// request ends: that request is the window's request line's then. It wrote "Saving…" into the forgotten row before,
    /// which then stayed for good.
    func drop(_ field: Field) {
        slots[field, default: Slot()].edit = nil
        set(nil, for: field)
        slots[field, default: Slot()].version += 1
        // The field that is sent now stays first until its send ends, which takes it out (`drain`).
        if order.first != field { order.removeAll { $0 == field } }
        if case .unanswered(field, _) = sender { answerWait?.cancel() }
    }

    private func drain(store: FleetStore) async {
        guard sender == .idle else { return }
        defer { sender = .idle }
        while let field = order.first {
            guard let edit = slots[field]?.edit else { order.removeFirst(); continue }
            let version = slots[field]?.version ?? 0
            sender = .sending(field)
            set(.saving, for: field)
            let state = await send(edit, version: version, store: store)
            // A newer value of this field waits: it goes next. A dropped one is taken out at the loop's next turn.
            guard current(field, version) else { continue }
            order.removeFirst()
            set(state, for: field)
            // A saved value or the value of another save is in team.json now; a refused one stays for Retry.
            if !state.retries { slots[field]?.edit = nil }
            if state == .saved {
                Task {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    if slots[field]?.state == .saved, current(field, version) { slots[field]?.state = nil }
                }
            }
        }
    }

    /// One field's save against the newest team.json, again after each 409 that a change elsewhere caused. `version`:
    /// the field's value that it sends; once a newer one or a drop came, it writes nothing into the row.
    private func send(_ edit: AgentSettingEdit, version: Int, store: FleetStore) async -> SaveState {
        let can = store.state?.agents.first { $0.name == agent }?.can ?? []
        var sent: (sha256: String, line: ReportingLine)?
        var words = String(l10n: "Not saved.")
        for _ in 0..<3 {
            guard await readTeam(), let team, let line else { return .failed(readError ?? String(l10n: "Not saved.")) }
            // The same team.json after a 409: it was for another reason.
            if let sent, team.sha256 == sent.sha256 { return .failed(words) }
            if edit.isSaved(in: line, can: can) { return .saved }
            if let sent, AgentSettingEdit.changed(edit.field, from: sent.line, to: line) { return .changedElsewhere }
            let request: (command: OwnerCommand, payload: String)
            do { request = try edit.request(agent: agent, team: team, can: can) }
            catch { return .failed((error as? SettingProblem)?.words ?? String(l10n: "Not saved.")) }
            sent = (team.sha256, line)
            var result = await store.save(request.command, note: request.payload, queue: false)
            if case .unconfirmed(let id) = result {
                sender = .unanswered(edit.field, id)
                // Its row says it, so the window's request line leaves it out on this part (`pendingInItsRow`).
                // The boxes and the desktop model are rows of Capabilities, the rest of Runs on.
                store.pendingInItsRow = (id, agent, [.capabilities, .screen].contains(edit.field) ? .capabilities : .settings)
                if current(edit.field, version) {
                    set(.failed(String(l10n: "The hub has not answered. Try again sends the same request.")), for: edit.field)
                }
                let wait = Task { await store.answer(to: id) }
                answerWait = wait
                result = await wait.value
                if answerWait == wait { answerWait = nil }
                sender = .sending(edit.field)
                if store.pendingInItsRow?.id == id { store.pendingInItsRow = nil }
                if current(edit.field, version) { set(.saving, for: edit.field) }
            }
            switch result {
            case .saved:
                await readTeam()
                if case .capabilities(let desired) = edit,
                   let name = team.members.first(where: { $0.agent == agent })?.placement?.machine ?? machine?.machine {
                    let before = line.can ?? can
                    let enabled = desired.contains("browser") && desired.contains("shell")
                    if enabled != (before.contains("browser") && before.contains("shell")) {
                        BrowserProvisioning.apply(on: name, store: store, hub: hub, database: database,
                                                  intent: .init(agent: agent, enabled: enabled))
                    }
                }
                return .saved
            case .conflict(let reason): words = reason
            case .refused(let reason): return .failed(reason)
            case .unconfirmed: return .failed(String(l10n: "The hub has not answered."))
            case .behind: return .behind
            }
        }
        return .failed(words)
    }
}

/// **An agent's Runs on: its server, its AI provider with its model and its reasoning, its account and its usage, and
/// nothing else.** The owner, 25 October 2026: "The Settings page for an agent needs to be simpler! ... Make it simple:
/// Show Server, AI Provider, Account and Usage, that's it!! Everything else is not needed or is already somewhere
/// else", and the same day, from a mockup, yes to one Settings page in place of Overview and Settings. Then, 17 November
/// 2026, of its Change, which opened Codex's rows and the Tools boxes under a Claude agent's provider: "AI Provider is
/// just that: the provider", "If I have Claude, dont show anything about codex", and his "Yes, as shown" the same day to
/// its picture. So it is one card:
///
///   - **Server**: its name, which opens the server's page; a fault of that machine is the row's orange line. On a hub
///     that says where an agent can move, the name is a menu of the servers that take it (`serverMenu`; F1 of the
///     owner's feedback of 22 November 2026).
///   - **AI provider**: the provider's logo and its name as Add agent names it ("Claude", "ChatGPT"; `aiName`), and a
///     menu of the two only where the hub can switch the agent to the other one. A press on the other one opens its
///     setup and its switch under the row (`ProviderView`); the agent's own one closes them again.
///   - **Model** and **Reasoning**, under the provider's title: each saves itself, and the mark beside it says Saving…,
///     Saved or Retry. A full model name is the Model menu's last choice, Other….
///   - **Account** and **Usage** (`ProviderAccountSection`).
///
/// What the agent may use on its server is its Capabilities (`AgentCapabilitiesPart`), with the desktop model.
///
/// **Its name and its role are the card's first two rows at all times** where the hub renames agents (the owner, 25
/// November 2026: "why is changing name and role of an agent HIDDEN in the agent menu? it should be always available!"),
/// each a value with a pencil that opens its field in place; the agent it reports to is in Settings › Reporting lines;
/// Deactivate is behind the page's one "…"; an agent in setup is activated by its setup, which stands in place of its
/// chat. A select and a checkbox save at once, a text field when it loses focus or on Return; only the name waits for
/// Return (`nameRow`).
struct AgentSetupView: View {
    @Bindable var store: FleetStore
    let agent: String
    private let model: AgentSettingsModel
    @State private var busy = false
    @State private var error: String?
    @State private var modelName = ""
    /// The full model name he typed last and saved: after a refusal its field keeps it.
    @State private var typedName: String?
    /// **The provider that he picked in the AI provider menu, with the agent's own provider at that moment**: while it
    /// is not the agent's own, its setup and its switch stand under the row. A pick is about the agent's provider of its
    /// moment only: once that provider changed by another way, the pick says nothing (a pick of before opened the rows
    /// again by itself when the agent went back to that provider). nil: nothing picked, and a provider setup that is
    /// going on opens them by itself.
    private struct ProviderPick: Equatable {
        let picked: String
        let over: String
    }
    @State private var chosen: ProviderPick?
    /// **The Full model name row**: closed; open (Other… opened it, or its field has the keyboard); or the name that
    /// this opening sent, which neither Return nor the field's letting go sends a second time (both sent a name that the
    /// hub refused, once each).
    private enum NameEntry: Equatable {
        case closed
        case open
        case sent(String?)
    }
    @State private var nameEntry = NameEntry.closed
    /// He picked Other… in the Model menu: the Full model name row stands under it until its field lets go.
    private var typingName: Bool { nameEntry != .closed }
    @FocusState private var naming: Bool
    /// The Name or the Role row shows its field in place of its value: its pencil, or Rename… of the "…", opened it.
    @State private var editingName = false
    @State private var editingRole = false
    /// The rule's words for a name or a role that Return (or the role's let-go) tried: they stay until the next try or
    /// the field closes, so that no line comes or goes while he types; the field's orange edge follows each key.
    @State private var nameTried: String?
    @State private var roleTried: String?
    /// The name that he typed in the Name field, or nil while he typed nothing there: the field shows `savedName` then.
    @State private var newName: String?
    @State private var renameError: String?
    @FocusState private var renameFocus: Bool
    /// The role that he typed in the Role field (team.json `title`), or nil while he typed nothing there: the field
    /// shows the role it has then, also one that changed elsewhere.
    @State private var newRole: String?
    /// A rename or a retry of one that the hub has not answered yet.
    @State private var renaming = false
    @FocusState private var roleFocus: Bool
    /// The save of the role, for its mark on the Role row; a failed save's words are the row's line.
    @State private var roleSave: SaveState?
    /// Which save of the role the Saved mark belongs to: a later save's mark is not taken away by an earlier one's time.
    @State private var roleSaves = 0
    /// The name of a Return in the Name field while the role saved: the rename goes when that save ends, for this name
    /// only, so that more letters that he types meanwhile never go with no Return of their own.
    @State private var renameAfterRole: String?
    /// When this visit opened, and whether its first second has gone by. The orange "No current machine reading" stood
    /// 222 ms at every visit, and "Use another account" was disabled as long, while the read that cleared both was on
    /// its way (the loading contract, C4.4). A row's warning is words, not a view, so the page holds it for that
    /// second itself, as `Held` does.
    @State private var opened = ContinuousClock.now
    @State private var quietOver = false
    /// A move from the Server menu is on its way, and the hub's words when it refused one, with the server that it
    /// refused: the words go once the hub's read says that the server takes the agent now (`MoveMenu.refusalEnded`).
    @State private var moving = false
    @State private var moveError: String?
    @State private var refusedServer: String?
    /// The confirmation of a move onto the hub's own server of a hub that takes no agents (picture 3), while it shows.
    @State private var hubMove: HubMoveRequest?

    /// The agent's machine, read before its Settings first open (`PagePrefetch`).
    static let prefetch = PagePrefetch("machines", feature: "machines") { try await HubClient().machines(hub: $0, database: $1) }

    init(store: FleetStore, agent: String) {
        self.store = store; self.agent = agent
        model = store.settingsModel(agent: agent)
        model.store = store
    }

    private var time: Double { store.state?.time ?? 0 }
    private var features: [String] { store.state?.ui_features ?? [] }
    /// The agent's provider in team.json, or nil when it is unknown.
    private var configuredRuntime: String? { store.state?.agents.first { $0.name == agent }?.runtime }
    /// **The plain hold** (D-1, the owner's yes of 28 October 2026: "a reading that Founderizer is reading again is not
    /// old until that read fails or takes more than one second"): the machine reading shown is the one kept from before
    /// this visit, which the page reads again, and that read has had less than a second (`FleetStore.readingWaits`), so
    /// it is not old yet — also when it was old as it was kept. A machine that was silent at the last visit and reports
    /// now drew the orange "No current server reading" for the 34–166 ms of that read.
    private var machineHeld: Bool { !quietOver && store.readingWaits("machines", since: opened) }

    /// The agent in the reading of the fleet. While this page renames it, the reading can have its new name before the page
    /// goes there: the rows stay.
    private var listed: FleetAgent? {
        let agents = store.state?.agents ?? []
        return agents.first { $0.name == agent } ?? (renaming ? agents.first { $0.name == newName } : nil)
    }

    var body: some View {
        FleetPage(AgentTab.settings.heading) {
            if let state = listed {
                FormSection {
                    if renames {
                        nameRow()
                        roleRow()
                    }
                    serverRow(state)
                    providerRow(state)
                    if providerOpen(state) { providerForm(state) }
                    aiRows(state)
                    ProviderAccountSection(store: store, agent: agent, machine: model.machine, card: false)
                }
                // **"Switching to …" under the AI provider comes and goes with the motion of a save's line**
                // (`SaveState.lineMotion`, as the Name row's line; the reviews of 30 October 2026): it came in one frame
                // and moved the rows under it. It follows the readings, so the card animates when it changes.
                .animation(SaveState.lineMotion, value: providerSwitching(state))
                if let error {
                    Text(error).font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if !renaming {
                EmptyState(symbol: "person.slash", title: String(l10n: "No agent \(agent.agentLabel)"), detail: String(l10n: "This hub does not list the agent."))
            }
        } actions: {
            more
        }
        .task(id: "\(model.hub)/\(model.database)/\(agent)") {
            model.visited()
            let start = ContinuousClock.now
            while !Task.isCancelled {
                async let team = model.readTeam(since: start)
                async let machines: Void = model.readMachines()
                _ = await (team, machines)
                if features.contains(AgentRename.feature) { await model.readServers() }
                if features.contains(MoveTargets.feature) {
                    await model.readTargets()
                    // the orange line of a refusal shows only while it is true (UI-PATTERNS.md): a turn that ended.
                    // The stop of a move onto the hub's own server is the model's, so it goes on any later visit too.
                    if let targets = model.targets {
                        if let refused = refusedServer, MoveMenu.refusalEnded(server: refused, in: targets) {
                            moveError = nil; refusedServer = nil
                        }
                        let share = store.hubShare()
                        if share.mover == agent, let server = share.moveServer,
                           MoveMenu.refusalEnded(server: server, in: targets) { share.forgetMove(of: agent) }
                    }
                }
                // A sign-in, a machine check or a rename that he waits for is answered in seconds.
                let quick = model.machine?.check?.isPending == true || model.machine?.login?.isOpen == true ||
                    AgentRename.job(of: agent, in: model.servers)?.isOpen == true
                // Again in 3 s after a read of team.json that failed, as the lists do: its row goes as soon as the hub
                // is back.
                do { try await store.nap(quick ? 2 : model.readFailedSince == nil ? 15 : 3) } catch { return }
            }
        }
        .task {
            do { try await Task.sleep(until: opened + LoadingLine.quiet, clock: .continuous) } catch { return }
            quietOver = true
        }
        // A press on the hub's own server of a hub that takes no agents: its confirmation over the window (picture 3).
        .fleetModal(item: $hubMove) { request in
            HubMoveCard(store: store, request: request) { hubMove = nil }
                .environment(\.glyphTeam, store.state?.agents.map(\.name) ?? [])
                .environment(\.glyphPresence, FleetSelectMark.agent(agent, state: store.state, isFresh: store.isFresh)
                                .presence.map { [agent: $0] } ?? [:])
        }
        // Deactivate from the agent's row in the sidebar: this page opened for it, and does it here.
        .onChange(of: store.agentAction, initial: true) { _, request in
            guard let request, request.agent == agent else { return }
            store.agentAction = nil
            act(request.action)
        }
        // A role that he typed saves when the page goes too: its field's let-go does not come then.
        .onDisappear { if editingRole { commitRole() } }
    }

    // MARK: Server

    /// The server it runs on, which opens that server's page. What is wrong with the machine is said in orange, only
    /// while it is wrong — **on the row's own line, beside the server's name**, so the row keeps its one height and
    /// nothing under it moves when the words come or go (the rows moved 12 pt). A provider that is signed out is the
    /// Account row's to say.
    ///
    /// **On a hub that says where an agent can move, the capsule is a menu** (`serverMenu`; F1 of the owner's feedback
    /// of 22 November 2026: "moving an agent to an existing server should be a one-click action", his "The Server row
    /// becomes a menu, as the AI provider row", and his "Yes, as drawn" to its pictures). A refusal of a move is the
    /// row's orange line, in the hub's words. While a move waits (F1 P3: the hub's `waiting`, which no hub gives yet) the
    /// same place has the muted line of picture 2a.
    @ViewBuilder private func serverRow(_ state: FleetAgent) -> some View {
        if features.contains("machines") {
            let machine = model.machine
            let own = model.targets?.server ?? machine?.machine
            FormRow("Server", symbol: (machine?.os.name ?? "").hasPrefix("macOS") ? "desktopcomputer" : "server.rack") {
                HStack(spacing: FleetSpace.inside) {
                    if let warning = moveStop ?? serverWarning(state) {
                        Text(warning).font(FormMetrics.detail).foregroundStyle(.orange).lineLimit(1)
                            .textSelection(.enabled).accessibilityIdentifier("settings-server-warning")
                    } else if let line = MoveMenu.line(model.targets) {
                        Text(line).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
                            .accessibilityIdentifier("settings-server-move")
                    }
                    // A menu once the hub's read says that this agent moves with nothing to drop (`offersMoves`: its
                    // signed logins and the Fleet Manager's vault stay behind until F1 P5); else today's button.
                    if let own, features.contains(MoveTargets.feature), state.placed, model.targets?.offersMoves == true {
                        serverMenu(own: own)
                    } else {
                        Button(machine?.machine ?? String(l10n: "Open")) { store.destination = .server(machine?.machine ?? agent) }
                            .buttonStyle(FleetOutlineButtonStyle())
                            .help("Its server: system, Founderizer, security, CPU, memory, disk and agents")
                            .accessibilityIdentifier("settings-server")
                    }
                }
            }
        }
    }

    /// What a press in the Server menu chose: a server of the fleet, New server, or Open of the agent's own server.
    enum ServerChoice: Hashable {
        case server(String)
        case newServer
        case open(String)
    }

    /// **The Server menu** (picture 1): the servers that can take the agent (`MoveMenu.rows`), each with its mark and
    /// its name, "Hub" beside the hub's own server, the check mark on the agent's own server and the clock on the server
    /// where its move waits to go (picture 2b); then New server; then, under a line, Open of its own server, which is the
    /// capsule's press of before.
    private func serverMenu(own: String) -> some View {
        let rows = model.targets.map { MoveMenu.rows($0) } ?? []
        let mac = rows.first { $0.here }?.mac ?? (model.machine?.os.name ?? "").hasPrefix("macOS")
        return FleetSelect("Server", options: Self.serverOptions(rows, own: own), selection: ServerChoice.server(own),
                           onSelect: { pick($0, rows: rows) }) {
            FleetSelectLabel(title: own, mark: .symbol(mac ? "desktopcomputer" : "server.rack"))
        }
        .disabled(moving || store.hubShare().moving)
        .accessibilityIdentifier("settings-server")
    }

    /// The menu's options in the picture's order. "New server" is the last choice of the servers (F2's seam: there it
    /// opens Add server for this agent).
    static func serverOptions(_ rows: [MoveMenu.Row], own: String) -> [FleetOption<ServerChoice>] {
        rows.map { row in
            FleetOption(ServerChoice.server(row.server), row.server, detail: row.hub ? String(l10n: "Hub") : nil,
                        mark: .symbol(row.mac ? "desktopcomputer" : "server.rack"), trailing: row.waitsHere ? "clock" : nil)
        } + [FleetOption(ServerChoice.newServer, String(l10n: "New server"), mark: .symbol("plus")),
             FleetOption(ServerChoice.open(own), String(l10n: "Open \(own)"), mark: .symbol("arrow.up.forward.square"),
                         section: " ")]
    }

    /// **One press in the Server menu.** A server that can take the agent: the move goes at once, against the newest
    /// team.json, and nothing asks first (picture 1), except the hub's own server of a hub that takes no agents, whose
    /// confirmation shows (picture 3). The hub's own server that has no server service yet: this Mac's step there
    /// first, then the move (`HubShareModel.move`). Those two are F1 P8's, which is held: no row gives them now
    /// (`MoveMenu.hubMoveHeld`). The agent's own server changes nothing here: a press there ends a
    /// move that waits, once the hub keeps such moves (F1 P3), and today no move waits.
    private func pick(_ choice: ServerChoice, rows: [MoveMenu.Row]) {
        switch choice {
        case .open(let name): store.destination = .server(name)
        case .newServer: newServer()
        case .server(let name):
            let press = MoveMenu.press(rows.first { $0.server == name })
            guard press != .nothing, !moving else { return }
            moveError = nil; refusedServer = name
            store.hubShare().forgetMove(of: agent)
            switch press {
            case .confirm:
                hubMove = HubMoveRequest(agent: agent, server: name, step: rows.first { $0.server == name }?.service ?? true)
            case .rootStepFirst:
                let share = store.hubShare()
                Task {
                    guard await store.writable() else { return }
                    moveError = await share.move(agent: agent, server: name, share: false, store: store)
                }
            case .move: Task { await move(to: name) }
            case .nothing: break
            }
        }
    }

    /// New server, the menu's last choice of the servers: Add server, as its button on the Servers page opens it. F2 of
    /// the owner's feedback (piece P1) makes it Add server for this agent, which then goes onto the new server.
    private func newServer() {
        store.destination = .addServer
    }

    /// The move of the agent onto a server that takes it, against the newest team.json, once more after another write
    /// changed it. A refusal is the Server row's orange line, in the hub's words.
    private func move(to server: String) async {
        guard !moving, let database = store.state?.db else { return }
        moving = true
        defer { moving = false }
        guard await store.writable() else { return }
        for attempt in 0..<2 {
            do {
                let team = try await HubClient().team(hub: store.hub, database: database)
                _ = try await HubClient().moveAgent(hub: store.hub, database: database, client: store.installation,
                                                    agent: agent, sha256: team.sha256, server: server, shareHub: false)
                await store.refresh()
                async let machines: Void = model.readMachines()
                async let targets: Void = model.readTargets()
                _ = await (machines, targets)
                return
            } catch let HubError.refusal(refused) {
                if refused.status == 409, attempt == 0, refused.means(.teamChanged) { continue }
                moveError = refused.words; return
            } catch {
                moveError = String(l10n: "The hub has not answered. Try again."); return
            }
        }
    }

    /// What stopped the newest move from the menu: the hub's refusal, or the words of a move onto the hub's own server
    /// whose confirmation's card is closed. It stands before a fault of the machine, as the answer to his own press.
    private var moveStop: String? {
        let share = store.hubShare()
        return Self.moveStop(error: moveError, agent: agent, mover: share.mover, moving: share.moving,
                             words: share.moveWords)
    }

    /// The words of `moveStop`: the refusal of this page's own move, else the stop of a move onto the hub's own server
    /// of this agent, once that move does not run any more.
    static func moveStop(error: String?, agent: String, mover: String?, moving: Bool, words: String?) -> String? {
        if let error { return error }
        return mover == agent && !moving ? words : nil
    }

    private func serverWarning(_ state: FleetAgent) -> String? {
        let words = AgentAttention.items(for: state, serverTime: time, isFresh: store.isFresh, machine: model.machine)
            .compactMap { item -> String? in
                switch item {
                case .signIn: nil
                // A kept reading that this visit reads again is not old yet.
                case .staleReading: machineHeld ? nil : String(l10n: "No current server reading")
                case .updateFailed: String(l10n: "Founderizer update failed")
                case .checkFailed: String(l10n: "Server check failed")
                case .restart: String(l10n: "Restart needed")
                }
            }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    // MARK: AI provider

    /// **The AI that runs it, as he picked it, and a menu only where it can switch.** Which provider an agent runs on is
    /// a different question from which account it runs on, so it is a row of its own over the account's.
    private func providerRow(_ state: FleetAgent) -> some View {
        let setup = store.providerSetup(hub: store.hub, database: store.state?.db, agent: agent)
        let open = providerOpen(state)
        let switching = providerSwitching(state)
        return FormRow("AI provider", mark: ProviderIcon(runtime: state.runtime, provider: state.modelProvider, size: 18),
                       warning: switching ? String(l10n: "Switching to \(aiName(state.runtime))…") : nil) {
            HStack(spacing: FleetSpace.actions) {
                if !open, features.contains("agent_setup"), state.modelProvider == nil {
                    SetupMark(setup: setup, subject: String(l10n: "The provider setup"),
                              place: String(l10n: "Select the other provider in the AI provider menu to see it."))
                }
                if let other = switchable(state) {
                    let own = state.runtime
                    FleetSelect("AI provider", selection: Binding(get: { open ? other : own }, set: { picked in
                        chosen = ProviderPick(picked: picked, over: own)
                    }), options: [own, other].map { FleetOption($0, aiName($0), mark: .provider($0)) })
                    .accessibilityIdentifier("change-provider")
                } else {
                    Text(providerWords(state)).foregroundStyle(FleetStyle.muted).lineLimit(1)
                }
            }
        }
    }

    /// The agent's provider switches now: the AI provider row says "Switching to …" under its title.
    private func providerSwitching(_ state: FleetAgent) -> Bool {
        state.modelProvider == nil && ProviderState(configured: state.runtime, machine: model.machine, at: time).switchingFrom != nil
    }

    /// The provider as Add agent names it. An agent on a key or a model server: the AI that he picked and its model
    /// (picture 6 of the AI providers build: "Gemini · gemini-4-carbon · High", "Model server · qwen3-coder-30b"; never
    /// its program, his answer 12), as it has no Model and Reasoning rows. A hub with no agent settings: the model and the
    /// reasoning too, the only place that says them there.
    private func providerWords(_ state: FleetAgent) -> String {
        if features.contains("agent_setup"), state.modelProvider == nil { return aiName(state.runtime) }
        let line = model.line
        let (own, level) = if case .model(let value, let level)? = model.shown(.model) { (value, level) } else { (line?.model, line?.effort) }
        let runs = followed(own, level)
        let shown = runs.model.map { chosen in model.machine?.models?.options.first { $0.model == chosen }?.display_name ?? chosen }
        if let provider = state.modelProvider {
            let named = runs.model.flatMap { ModelAccount.shownModel($0, provider: provider) }
            return ([provider.label] + [named, runs.effort.map(reasoningName)].compactMap { $0 }).joined(separator: " · ")
        }
        return ([aiName(state.runtime)] + [shown, runs.effort.map(reasoningName)].compactMap { $0 }).joined(separator: " · ")
    }

    /// The model and the reasoning that this agent's next session gets with these of its own, on its server, the
    /// owner's default included (`DefaultModels.session`, as its helper picks them).
    private func followed(_ own: String?, _ effort: String?) -> ModelDefault {
        guard let runtime = configuredRuntime else { return ModelDefault(model: own, effort: effort) }
        return DefaultModels.session(model.team?.default_models[runtime], model: own, effort: effort,
                                     machine: model.machine?.models, runtime: runtime,
                                     takes: model.machine?.features?.contains(DefaultModels.feature) == true)
    }

    /// **What keeps an agent on its provider for good**, until he changes the agent itself: its capabilities (a Shell
    /// box that is off, a browser), its access, or a role or a runtime that never switches. The hub refuses the switch
    /// then, so the row offers no menu and says nothing of the other provider (the Runs on of a support agent with its
    /// Shell box off offered Codex's setup for a switch that the hub refused; the owner, 17 November 2026: "If I have
    /// Claude, dont show anything about codex").
    static let lasting: Set<String> = ["capability_not_supported", "access_not_equivalent", "manager_not_supported",
                                       "runtime_not_supported"]

    /// The provider that the menu offers beside the agent's own, or nil for no menu.
    private func switchable(_ state: FleetAgent) -> String? {
        guard features.contains("agent_setup"), features.contains("profiles"), features.contains(RuntimeSwitch.feature),
              state.modelProvider == nil, state.active != false,
              let readiness = model.line?.runtime_switch, let other = readiness.to,
              !readiness.missing.contains(where: Self.lasting.contains) else { return nil }
        return other
    }

    /// The other provider's setup and switch stand under the row: he picked it, or a setup of it goes on or waits for
    /// his sign-in, until he picks the agent's own one again. **Not by themselves for a setup that stopped or ended
    /// without a switch** (`ProviderSetup.reopens` opened them for that): a Claude agent's Runs on then read "ChatGPT"
    /// on every visit, and one that had lost its switch (its Shell box went off) had nothing to close them (reviews of
    /// 17 November 2026). The menu opens them again with their Try again or Switch.
    private func providerOpen(_ state: FleetAgent) -> Bool {
        guard features.contains("agent_setup"), features.contains("profiles"), state.modelProvider == nil,
              state.active != false else { return false }
        let setup = store.providerSetup(hub: store.hub, database: store.state?.db, agent: agent)
        // A setup that runs or waits for his sign-in keeps its rows: its Stop and its code are there.
        let busy = setup.running || setup.waits
        guard switchable(state) != nil || busy else { return false }
        if let chosen, chosen.over == state.runtime, switchable(state) != nil { return chosen.picked != state.runtime }
        return busy
    }

    /// **The other provider's setup and switch, under the row's title**: they are the AI provider's, opened. After a
    /// switch the hub gives the model its defaults: a model of the old provider that waits to be saved is forgotten,
    /// and the page reads the new values.
    private func providerForm(_ state: FleetAgent) -> some View {
        ProviderView(store: store, agent: agent) { _, _ in
            model.drop(.model)
            chosen = nil
            Task { await model.readTeam() }
        }
        .padding(.leading, FormMetrics.markColumn + FormMetrics.markGap)
    }

    /// **Model and Reasoning, rows of their own** under the provider's title (his picture of 17 November 2026), and the
    /// line that the agent is loading new settings. An agent on a key or a model server has none: its model is its
    /// account's.
    @ViewBuilder private func aiRows(_ state: FleetAgent) -> some View {
        if features.contains("agent_setup"), state.modelProvider == nil {
            Group {
                if let line = model.line {
                    modelRows(line, model.machine)
                    if model.machine?.settings_pending == true {
                        FormRow("Waiting for \(agent.agentLabel) to load the new settings.", symbol: "clock")
                    }
                } else if model.readError != nil && store.pageReadingIsOld(failedSince: model.readFailedSince)
                            || store.connectionError != nil {
                    // While the hub does not answer nothing is read: the failed row, never "Reading the settings…". **Not
                    // while the window's notice says the outage** (`FleetStore.hubNoticeShows`; fix round 3, item 33).
                    // **One break of the hub says nothing** (17 November 2026): "Reading the settings…" stays until then.
                    if !store.hubNoticeShows { FormRow("Settings not read", warning: model.readError) }
                } else {
                    LoadingLine(String(l10n: "Reading the settings…"))
                }
            }.padding(.leading, FormMetrics.markColumn + FormMetrics.markGap)
        }
    }

    // MARK: "…"

    /// **The page's "…" has what acts on the agent itself** (`AgentMenu.pageItems`; the owner's "Yes, build both" of 17
    /// November 2026): Rename…, which opens the Name field as its pencil does, and Deactivate, then Delete…; the
    /// right-click of its row has Deactivate and Delete… too, with the items that act on that row, and no Rename… (the
    /// owner, 25 November 2026: "remove it from the right click context menu only!"). Deactivate, which he uses about once
    /// a year, is not a row of the card; an agent in setup has no Deactivate, as its setup is what makes it active. **An
    /// agent that has none of them has no "…"**: the Fleet Manager, which keeps its name and its activity and is never
    /// deleted. The menu shows only the items that can act now (T-05); while none can (the hub cannot take a write now, as
    /// during a save), the "…" stays, dimmed, as it is while this page renames or deactivates the agent: it does not come
    /// and go with each save.
    @ViewBuilder private var more: some View {
        let items = AgentMenu.pageItems(agent, store: store)
        if !items.isEmpty {
            let acting = items.filter(\.enabled)
            let title = String(l10n: "More \(agent.agentLabel) actions")
            FleetSelect(title, options: acting.map { item in
                // A line between two groups: a section with no words (`FleetSelect`); the first group has none over it.
                FleetOption(item.action, item.title, mark: .symbol(item.symbol),
                            section: item.group == 0 ? nil : String(repeating: " ", count: item.group),
                            destructive: item.action == .delete)
            }, onSelect: { action in act(action) }) {
                // **A 28-pt circle, as every icon button** (T-21; the sidebar's search and +): it was a 40.5 × 28 capsule.
                Image(systemName: "ellipsis").font(IconMetrics.symbol(13)).foregroundStyle(FleetStyle.muted)
            }
            .buttonStyle(FleetIconButtonStyle()).disabled(busy || renamingNow || acting.isEmpty).help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier("settings-more")
        }
    }

    /// One item of the agent's menu, done on this page: Rename… opens the Name field with the keys in it, as the
    /// pencil of the Name row does; Deactivate stops new work here, where its words are; Delete… does what it does from
    /// the row.
    private func act(_ action: AgentMenu.Action) {
        switch action {
        case .rename: editName()
        case .deactivate: Task { await setActive(false) }
        default: AgentMenu.perform(action, agent: agent, store: store)
        }
    }

    // MARK: Name

    private var renameJob: ServerJob? { AgentRename.job(of: agent, in: model.servers) }

    /// **The Name and Role rows stand where the page's "…" has Rename…**: the hub renames agents (`agent_rename`), and
    /// this agent is not the manager, which keeps its name.
    private var renames: Bool { AgentMenu.pageItems(agent, store: store).contains { $0.action == .rename } }

    /// The agent's server renames it now: Renaming… stands in the name's place, and the pencils wait.
    private var renamingNow: Bool { renaming || renameJob?.isOpen == true }

    /// **The agent's name as its Name row shows it**, and the one name that a typed name is compared with
    /// (`nameChanged`). With `nameProblem`, the one check of what he types, and `sentName`, what Rename sends, it is the
    /// one place of the name's words: a later shown spelling of the name changes these three only.
    private var savedName: String { agent }

    /// What is wrong with a name he types, or nil: the Name row's line.
    private func nameProblem(_ typed: String?) -> String? {
        typed.flatMap { AgentRename.problem($0, agent: agent, existing: (model.team?.lines ?? []).map(\.agent)) }
    }

    /// The name that Return sends: what he typed, where it is another name and the rule takes it; else nil.
    private var sentName: String? { nameChanged && nameProblem(newName) == nil ? newName : nil }

    private var nameChanged: Bool { (newName ?? savedName) != savedName }

    /// The size of the place of a value of these rows: its words, its field, or Renaming… stand in it. It gives up to
    /// `narrowValue` of it in a narrow window to a Try again or a Saved before it, so that the row keeps its one line
    /// and the card its width; the words stay at its right end.
    private static let valueWidth: CGFloat = 220
    private static let narrowValue: CGFloat = 120

    /// **The agent's name: a row as every row of the card, with a pencil beside its value** (hub feature
    /// `agent_rename`; the owner, 25 November 2026: "dont show textboxes directly fro name and role!! show them as a
    /// label like other fields, and a pencil next to them to edit..."). The pencil, or Rename… of the page's "…", turns
    /// the value into its field in the same place and of the same size, with the keys in it (UI-PATTERNS.md, "Saving").
    /// **Return renames**; Esc, or leaving the field with the name as it was, gives the value back; a name that he
    /// typed stays in the field until Return or Esc, because a rename moves the agent on its server and changes the name
    /// that people and records know it by. The rule's words are the row's line. Renaming… stands in the value's place
    /// while the agent's server moves the agent; then the page is the agent's under its new name. A rename that the
    /// server could not finish says why in the line, with Try again before the value. Nobody signs in again: the agent
    /// keeps the OS user it has.
    private func nameRow() -> some View {
        let job = renameJob
        let underWay = renamingNow
        let typed = newName ?? savedName
        let stopped = !underWay && !editingName && job?.state == "failed"
        return identityRow("Name", warning: renameError ?? (editingName ? nameTried : nil)
                                ?? (job?.state == "failed" ? job?.detail ?? String(l10n: "The rename stopped.") : nil)) {
            if stopped, let job {
                Button("Try again") { retryRename(job) }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(roleSave == .saving)
                    .accessibilityIdentifier("settings-rename-retry")
            }
        } value: {
            if underWay {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Renaming…").foregroundStyle(FleetStyle.muted)
                }.accessibilityIdentifier("settings-renaming")
            } else if editingName {
                // Only words that differ from the field's are his: the field writes its own words again as it takes the
                // keyboard, and that is no change.
                TextField(text: Binding(get: { typed }, set: { if $0 != typed { setNewName($0) } }),
                          prompt: Text(verbatim: "")) {
                    Text("Agent name")
                }
                    .fieldPlaceholder(String(l10n: "Agent name"), shows: typed.isEmpty)
                    .multilineTextAlignment(.trailing)
                    .fleetField(focus: $renameFocus, wrong: nameProblem(newName) != nil).frame(maxWidth: Self.valueWidth)
                    .onSubmit { submitName() }
                    .onExitCommand { closeName() }
                    .onChange(of: renameFocus) { _, focused in if !focused && !nameChanged && !renamingNow { closeName() } }
                    .accessibilityIdentifier("settings-name")
            } else {
                valueWords(savedName.agentLabel).accessibilityIdentifier("settings-name-value")
            }
        } pencil: {
            // While the field is open its pencil is Done, as a file's pencil on the Knowledge page is
            if editingName && !underWay {
                IconButton(symbol: "checkmark", words: String(l10n: "Done")) { submitName() }
                    .disabled(underWay || roleSave == .saving || !store.canWrite)
                    .accessibilityIdentifier("settings-name-done")
            } else {
                IconButton(symbol: "pencil", words: String(l10n: "Edit name")) { editName() }
                    .disabled(underWay || roleSave == .saving || !store.canWrite)
                    .accessibilityIdentifier("settings-name-edit")
            }
        }
    }

    /// **Its role, under its name, in the same kind of row** (team.json `title`, the line under its name on Agents and
    /// in its chat's panel; the owner's yes of 3 November 2026 to Name and Role on Runs on, and his words of 25 November
    /// 2026 above). Its pencil turns it into its field in the same place. **It saves itself as every text field of the
    /// page does**: on Return, and when the field lets go with a change; Esc, or leaving it with no change, gives the
    /// value back. The role that it saves stands as its value while the hub takes it; a refusal opens the field again
    /// with his words and the hub's in the line. A role that changed elsewhere shows at once while its field is closed.
    private func roleRow() -> some View {
        let typed = newRole ?? currentRole ?? ""
        return identityRow("Role", warning: roleSaveWords ?? (editingRole ? roleTried : nil)) {
            SaveMark(state: roleSave) { commitRole() }
        } value: {
            if roleSave == .saving {
                valueWords(typedRole ?? "")
            } else if editingRole {
                TextField(text: Binding(get: { typed }, set: { if $0 != typed { setNewRole($0) } }),
                          prompt: Text(verbatim: "")) {
                    Text("Role")
                }
                    .fieldPlaceholder(String(l10n: "Role"), shows: typed.isEmpty)
                    .multilineTextAlignment(.trailing)
                    .fleetField(focus: $roleFocus, wrong: roleProblem != nil).frame(maxWidth: Self.valueWidth)
                    .onSubmit { commitRole() }
                    .onExitCommand { closeRole() }
                    .onChange(of: roleFocus) { _, focused in if !focused { commitRole() } }
                    .disabled(renamingNow)
                    .accessibilityIdentifier("settings-role")
            } else {
                valueWords(currentRole ?? "").accessibilityIdentifier("settings-role-value")
            }
        } pencil: {
            if editingRole {
                IconButton(symbol: "checkmark", words: String(l10n: "Done")) { commitRole() }
                    .disabled(renamingNow || roleSave == .saving || !store.canWrite)
                    .accessibilityIdentifier("settings-role-done")
            } else {
                IconButton(symbol: "pencil", words: String(l10n: "Edit role")) { editRole() }
                    .disabled(renamingNow || roleSave == .saving || !store.canWrite)
                    .accessibilityIdentifier("settings-role-edit")
            }
        }
    }

    /// A value of these rows, as every row's value: muted, at the right end of its place; a long one takes another line
    /// and is never cut.
    private func valueWords(_ words: String) -> some View {
        Text(words).foregroundStyle(FleetStyle.muted).multilineTextAlignment(.trailing)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }

    /// **A row of the agent's name or role, of every row's height at rest, that does not move while he types**
    /// (UI-PATTERNS.md, "Saving"; the owner, 25 November 2026: "check input sizes when chanign the name etc, they move
    /// and the experience is very bad!"). The title at the left, the value's place of one size (`valueWidth`) and the
    /// pencil (Done while the field is open) at the right end, as every row's control ends; the value, its field and
    /// Renaming… take turns in that place. A SaveMark or the Try again of a rename that stopped stands before the value.
    /// Where the title and the value do not fit on one line, the value and its pencil go under the title, at the right
    /// end too: the width alone decides. Under them is the row's line (`warningLine`), only as the answer to a press. The
    /// title, its line and its controls are one row for VoiceOver.
    private func identityRow(_ title: String.LocalizationValue, warning: String?, @ViewBuilder before: () -> some View,
                             @ViewBuilder value: () -> some View, @ViewBuilder pencil: () -> some View) -> some View {
        let controls = HStack(spacing: 4) {
            HStack(spacing: 10) {
                before()
                ZStack(alignment: .trailing) { value() }
                    // its narrow width is its ideal one, so that ViewThatFits keeps the one line where that fits; the
                    // controls' priority gives it its whole width wherever there is room
                    .frame(minWidth: Self.narrowValue, idealWidth: Self.narrowValue, maxWidth: Self.valueWidth,
                           alignment: .trailing)
                    .frame(minHeight: FormMetrics.control)
            }
            pencil()
        }
        let heading = Text(String(l10n: title)).font(FormMetrics.title).foregroundStyle(FleetStyle.text)
            .fixedSize()                        // the title whole: the value's place gives room first
        return VStack(alignment: .leading, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    heading
                    Spacer(minLength: 16)
                    controls.layoutPriority(1)
                }
                .frame(minHeight: FormMetrics.row)
                VStack(alignment: .leading, spacing: 6) {
                    heading
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        controls
                    }
                }
                .padding(.vertical, 8)
            }
            if let warning {
                warningLine(warning).padding(.top, -4).padding(.bottom, 8)
            }
        }
        .font(FormMetrics.text)
        .padding(.horizontal, FormMetrics.rowInset)
        .accessibilityElement(children: .contain)
    }

    /// **The line under the Name or the Role row**: its warning in orange. It comes only as the answer to a press (Return,
    /// Done, the role's let-go, or the hub's refusal), and stays until the next one or until the field closes, so no line
    /// comes or goes while he types (the field's orange edge follows each key) and the rows have every row's height at
    /// rest. Every word of it shows, on more lines where it needs them.
    private func warningLine(_ words: String) -> some View {
        Text(words).foregroundStyle(.orange).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .transition(.opacity)
            .font(FormMetrics.detail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The pencil of the name, and Rename… of the page's "…": the field in the value's place, with the keys in it.
    private func editName() {
        guard !renamingNow else { return }
        roleFocus = false                       // one field of the two holds the keys
        editingName = true
        renameFocus = true
        // Again once the field stands in the window: it comes in this same turn.
        Task { @MainActor in renameFocus = true }
    }

    /// Return in the Name field: the rename of a name that the rule takes; the value again for the name as it was.
    private func submitName() {
        // the role in its open field goes first (it saves, shows its line, or closes), as the page that the rename opens
        // has none of his words; the rename follows the end of that save (saveRole), and Return is not lost
        if editingRole { commitRole() }
        guard roleSave != .saving else { renameAfterRole = newName ?? savedName; return }
        guard !editingRole else { return }
        withAnimation(SaveState.lineMotion) { nameTried = nameProblem(newName); renameError = nil }
        if sentName != nil { rename() } else if !nameChanged { closeName() }
    }

    /// The Name row's value again, with no words in its line.
    private func closeName() {
        renameFocus = false
        renameAfterRole = nil
        withAnimation(SaveState.lineMotion) { editingName = false; newName = nil; renameError = nil; nameTried = nil }
    }

    /// The pencil of the role: its field in the value's place, with the keys in it.
    private func editRole() {
        guard !renamingNow, roleSave != .saving else { return }
        renameFocus = false
        editingRole = true
        roleFocus = true
        Task { @MainActor in roleFocus = true }
    }

    /// The Role row's value again: the role it has, also one that changed elsewhere, with no words in its line.
    private func closeRole() {
        withAnimation(SaveState.lineMotion) {
            editingRole = false; newRole = nil; roleTried = nil
            if roleSave != .saved { roleSave = nil }
        }
    }

    /// The role it has now: its team line's, else the fleet state's.
    private var currentRole: String? {
        model.team?.members.first { $0.agent == agent }?.title ?? store.state?.agents.first { $0.name == agent }?.title
    }

    /// The role as the hub keeps it: one line, trimmed, and nil for none.
    private var typedRole: String? { AgentIdentityInput(title: newRole).normalized.title }
    private var roleChanged: Bool { newRole != nil && typedRole != currentRole }
    private var roleProblem: String? { Self.problem(ofRole: newRole) }
    /// What is wrong with a role he types, or nil: the Role row's line.
    private static func problem(ofRole typed: String?) -> String? {
        guard let role = AgentIdentityInput(title: typed).normalized.title else { return nil }
        return role.count > 60 || role.contains("\n") ? String(l10n: "Use one line of up to 60 characters.") : nil
    }
    /// The words of a save of the role that the hub refused. A save that waits behind another request says why on its
    /// Try again's hover only (`SaveMark`, the owner's rule of 26 October 2026: no line).
    private var roleSaveWords: String? { roleSave?.failure }

    /// **The role, on Return and when its field lets go**: a role that he did not change gives the value back; one that
    /// the rule refuses waits in its field with its line; another one saves.
    private func commitRole() {
        guard roleSave != .saving else { return }
        guard roleChanged else { closeRole(); return }
        if roleProblem != nil { setRoleSave(nil) }          // the words of an earlier refusal give their line to the rule's
        withAnimation(SaveState.lineMotion) { roleTried = roleProblem }
        guard roleProblem == nil, !renamingNow, store.state?.db != nil else { return }
        // The saved role stands as the value at once: a second let-go in the same turn sends nothing more.
        let role = typedRole                    // read now: the page can go while the hub takes it
        setRoleSave(.saving)
        Task { await saveRole(role) }
    }

    /// The role, against a team.json read just before, with the agent's other identity fields as they are. A save waits
    /// behind no request of the window's request line (`queue: false`, as every save of the page). A saved role closes
    /// the field; a refusal opens it again, with the hub's own words in the line.
    private func saveRole(_ role: String?) async {
        guard let database = store.state?.db else { setRoleSave(nil); return }
        let state: SaveState
        do {
            let team = try await HubClient().team(hub: store.hub, database: database)
            var input = team.members.first { $0.agent == agent }?.identity ?? AgentIdentityInput()
            input.title = role
            switch await store.save(.agentIdentity(agent: agent, sha256: team.sha256), note: try input.payload(), queue: false) {
            case .saved:
                await model.readTeam()
                state = .saved
            case .refused(let words), .conflict(let words): state = .failed(words)
            case .unconfirmed: state = .failed(String(l10n: "The hub has not answered yet. Look at the role before you try again."))
            case .behind: state = .behind
            }
        } catch { state = .failed(String(l10n: "The hub has not answered. Look at the role before you try again.")) }
        roleSaves += 1
        let save = roleSaves
        if state == .saved {
            closeRole()
            setRoleSave(.saved)
            Task { try? await Task.sleep(for: .seconds(3)); if roleSave == .saved, roleSaves == save { roleSave = nil } }
        } else { setRoleSave(state) }
        // the rename that waited goes only after a role that saved: a refusal keeps the page, its words and Try again
        if let name = renameAfterRole {
            renameAfterRole = nil
            if state == .saved, (newName ?? savedName) == name { submitName() }
        }
    }

    /// The new name, against a team.json read just before. A team.json that changed in between is read once more;
    /// any other refusal is the hub's own words in the row.
    private func rename() {
        // a role that saves now goes to the name it read: the rename waits for it (the pencil and Done wait too)
        guard let typed = sentName, !renamingNow, roleSave != .saving, let database = store.state?.db,
              store.hub == model.hub, database == model.database else { return }        // never the next fleet's agent
        setRenaming(true); setRenameError(nil)
        Task {
            defer { setRenaming(false) }
            for attempt in 0..<2 {
                do {
                    let team = try await HubClient().team(hub: store.hub, database: database)
                    let receipt = try await HubClient().renameAgent(hub: store.hub, database: database, client: store.installation,
                                                                    agent: agent, sha256: team.sha256, name: typed)
                    // An install of this agent's server that runs now still gives it the server (`forAgent`).
                    if store.installModel().forAgent == agent { store.installModel().forAgent = receipt.agent }
                    await model.readServers()       // the agent's page under its new name shows its rename at once
                    await store.refresh()
                    // The row keeps Renaming… until the page is the agent's under its new name: never its old name while
                    // the fleet is read.
                    editingName = false; newName = nil
                    if store.hub == model.hub, store.state?.db == model.database {
                        store.followRename(of: agent, to: receipt.agent)
                    }
                    return
                } catch let HubError.refusal(refused) {
                    if refused.status == 409, attempt == 0, refused.means(.teamChanged) { continue }
                    setRenameError(refused.words); return
                } catch { setRenameError(String(l10n: "The hub has not answered. Look at the agent's name before you try again.")); return }
            }
        }
    }

    /// The Name row's line of a refusal or of a rename that stopped, **with the motion of a save's line**
    /// (`SaveState.lineMotion`; the second review of 30 October 2026: it came in one frame and moved Server, AI provider
    /// and the account's rows down).
    private func setRenameError(_ words: String?) {
        withAnimation(words != renameError ? SaveState.lineMotion : nil) { renameError = words }
    }

    /// The role's save, and its line, with the motion of a save's line (`SaveState.motion`).
    private func setRoleSave(_ state: SaveState?) {
        withAnimation(SaveState.motion(from: roleSave, to: state)) { roleSave = state }
    }

    /// The name he types: the field's orange edge comes and goes with the same motion.
    private func setNewName(_ text: String) {
        withAnimation(nameProblem(text) != nameProblem(newName) ? SaveState.lineMotion : nil) { newName = text }
    }

    /// The role he types, as the name.
    private func setNewRole(_ text: String) {
        withAnimation(Self.problem(ofRole: text) != roleProblem ? SaveState.lineMotion : nil) { newRole = text }
    }

    /// Renaming… in the name's place, **with the same motion**: the field and Renaming… fade into one another in the
    /// value's place, and nothing moves.
    private func setRenaming(_ on: Bool) {
        withAnimation(on != renaming ? SaveState.lineMotion : nil) { renaming = on }
    }

    /// The rename job again, after the server could not finish it: the hub gives the same job once more, and the server
    /// repeats only what is missing.
    private func retryRename(_ job: ServerJob) {
        guard !renamingNow, roleSave != .saving, let database = store.state?.db, let server = model.servers?.server(of: agent)?.name,
              let line = model.line, let runtime = job.runtime else { return }
        setRenaming(true); setRenameError(nil)
        Task {
            defer { setRenaming(false) }
            do {
                let team = try await HubClient().team(hub: store.hub, database: database)
                _ = try await HubClient().addServerAgent(hub: store.hub, database: database, client: store.installation,
                                                         server: server, sha256: team.sha256, agent: agent, runtime: runtime,
                                                         role: line.role, reportsTo: nil)
                await model.readServers()
            } catch let HubError.refusal(refused) { setRenameError(refused.words) }
            catch { setRenameError(String(l10n: "The hub has not answered. Try again.")) }
        }
    }

    // MARK: Model

    /// The model, the full model name where the provider takes other names, and the reasoning. A new model takes the
    /// current reasoning when it offers it, else its default; the two are saved together. **A full model name is the
    /// Model menu's last choice, Other…** (his picture of 17 November 2026): its row stands under Model from that choice
    /// until its field lets go, and while the hub refuses what he typed. "Last used" is on the menu's hover.
    @ViewBuilder private func modelRows(_ line: ReportingLine, _ machine: MachineStatus?) -> some View {
        let (current, effort) = if case .model(let name, let level)? = model.shown(.model) { (name, level) } else { (line.model, line.effort) }
        // The full model name he typed stays in its field after a refusal; the selects show the hub's value.
        let typed: String? = if model.states[.model]?.failure != nil, case .model(let name, _)? = model.values[.model],
                                name == typedName { name } else { nil }
        let failure = model.states[.model]?.failure
        if let models = machine?.models, models.isFor(configuredRuntime) {
            let supported = current == nil && effort == nil ||
                models.supports(AgentSettingsInput(model: current ?? followed(nil, nil).model, effort: effort, can: []), at: time)
            let reported = line.reported_model.map { String(l10n: "Last used: \($0.model ?? String(l10n: "not reported")) · \($0.effort.map(reasoningName) ?? String(l10n: "default reasoning")), \(fleetDate($0.at))") }
            FormRow("Model", warning: failure) {
                HStack(spacing: 10) {
                    mark(.model)
                    FleetSelect("Model", selection: Binding(get: { current ?? "" }, set: { name in
                        if name == Self.otherChoice { nameEntry = .open; return }
                        let next = name.isEmpty ? nil : name
                        if next != current { model.save(.model(next, effort: models.effort(effort, with: next)), store: store) }
                    }), options: Self.modelOptions(models, current: current, default: followed(nil, effort).model)
                        + (models.other_names ? [FleetOption(Self.otherChoice, String(l10n: "Other…"))] : []))
                        .accessibilityIdentifier("setup-model")
                        .help(([String(l10n: "New sessions use this. A desktop task uses the desktop model."), reported,
                                String(l10n: "Options read \(fleetDate(models.read_at)).")] as [String?]).compactMap { $0 }
                            .joined(separator: "\n"))
                }
            }
            if models.other_names, typingName || typed != nil {
                FormRow("Full model name") {
                    TextField(text: Binding(get: { naming ? modelName : typed ?? current ?? "" }, set: { modelName = $0 }),
                              prompt: Text(verbatim: "")) { Text("Leave empty for the default") }
                        .fieldPlaceholder(String(l10n: "Leave empty for the default"), shows: (naming ? modelName : typed ?? current ?? "").isEmpty)
                        .fleetField(focus: $naming).frame(width: 240).accessibilityIdentifier("setup-model-name")
                        .onChange(of: naming) { _, focused in
                            // A new focus may send again what this field sent before: a Return of his is a new press.
                            if focused { modelName = current ?? ""; nameEntry = .open }
                            else { saveName(models, current: current, effort: effort); nameEntry = .closed }
                        }
                        .onSubmit { saveName(models, current: current, effort: effort) }
                        // The field takes the keyboard when Other… opens it.
                        .task { if typingName { naming = true } }
                }
            }
            FormRow("Reasoning", warning: supported ? nil : String(l10n: "Check this server, or select an available model and reasoning.")) {
                FleetSelect("Reasoning", selection: Binding(get: { effort ?? "" }, set: { level in
                    let next = level.isEmpty ? nil : level
                    if next != effort { model.save(.model(current, effort: next), store: store) }
                }), options: Self.effortOptions(models, model: current ?? followed(nil, nil).model, current: effort,
                                                default: followed(current, nil).effort)).accessibilityIdentifier("setup-effort")
            }
        } else {
            // Without a machine reading yet, the saved values only.
            FormRow("Model", warning: machine.map { $0.models?.ok == true ?
                        configuredRuntime.map { String(l10n: "No model list for \(aiName($0)) yet.") } ?? String(l10n: "No model list for its provider yet.") :
                        $0.models?.error ?? String(l10n: "Model options are not reported. Check this server.") }) {
                value(current ?? automaticChoice)
            }
            FormRow("Reasoning") { value(effort.map(reasoningName) ?? automaticChoice) }
        }
    }

    /// The rows of a model select: the owner's default where his Settings give one that this server takes ("Default
    /// (Opus)"), else the runtime's own; the offered models; and a saved model that is not offered.
    static func modelOptions(_ models: RuntimeModels, current: String?, default chosen: String? = nil) -> [FleetOption<String>] {
        [first(chosen.map { name in models.options.first { $0.model == name }?.display_name ?? name })] +
            models.options.map { FleetOption($0.model, $0.display_name, subtitle: $0.default ? String(l10n: "The provider's default") : nil) } +
            (current.map { name in models.options.contains { $0.model == name } ? [] : [FleetOption(name, name, subtitle: String(l10n: "Not offered now"))] } ?? [])
    }

    /// The rows of a reasoning select: the owner's default ("Default (High)") or the runtime's own, the levels that
    /// the model offers, and a saved level that it does not offer.
    static func effortOptions(_ models: RuntimeModels, model: String?, current: String?, default chosen: String? = nil) -> [FleetOption<String>] {
        let levels = models.efforts(for: model)
        return [first(chosen.map(reasoningName))] + levels.map { FleetOption($0, reasoningName($0)) } +
            (current.map { levels.contains($0) ? [] : [FleetOption($0, reasoningName($0), subtitle: String(l10n: "Not offered for this model"))] } ?? [])
    }

    /// The first row of a model or reasoning select, which follows the owner's Settings: "Default (Opus)" with his
    /// default's value, with no mark (his yes of 9 November 2026 was to these words), else "Automatic", as Settings ›
    /// General says it (his yes of 10 November 2026; it said "Provider's own", with the mark of none).
    static func first(_ chosen: String?) -> FleetOption<String> {
        chosen.map { FleetOption("", "Default (\($0))") } ?? FleetOption("", automaticChoice)
    }

    /// The Model menu's choice that opens the Full model name row: no model name has this character (`MODEL_NAME`).
    static let otherChoice = "\u{1}other"

    /// The full model name, when its field loses focus or on Return.
    private func saveName(_ models: RuntimeModels, current: String?, effort: String?) {
        let name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = name.isEmpty ? nil : name
        guard next != current, nameEntry != .sent(next) else { return }
        nameEntry = .sent(next)
        typedName = next
        model.save(.model(next, effort: models.effort(effort, with: next)), store: store)
    }

    // MARK: Deactivate

    private func setActive(_ active: Bool) async {
        busy = true; defer { busy = false }
        error = nil
        guard await model.readTeam(), let team = model.team else { error = model.readError; return }
        switch await store.save(.agentActivation(agent: agent, sha256: team.sha256, active: active)) {
        case .saved, .behind: break       // .behind: only with queue false
        case .conflict(let words), .refused(let words): error = words
        case .unconfirmed: error = String(l10n: "The hub has not answered. The request line at the bottom of the window can try again.")
        }
        await model.readTeam()
        await model.readMachines()
        await store.refresh()
    }

    // MARK: Parts

    private func mark(_ field: AgentSettingEdit.Field) -> some View {
        SaveMark(state: model.states[field]) { model.retry(field, store: store) }
    }

    private func value(_ text: String) -> some View {
        Text(text).foregroundStyle(FleetStyle.muted).multilineTextAlignment(.trailing).textSelection(.enabled)
    }
}

/// The small mark beside a control that saves itself: nothing for a second, then Saving… moving, Saved for a moment, Retry after a failed save (its
/// reason is the row's warning), Retry alone when another request waits in the window's request line (its reason on
/// hover only), or a note that another save changed the value meanwhile.
struct SaveMark: View {
    let state: SaveState?
    let retry: () -> Void
    /// The owner's words for `.behind`, 26 October 2026: on hover, and nowhere else.
    static let behind = String(l10n: "A saved request waits. Check it below.")

    var body: some View {
        Group {
            switch state {
            case .saving?:
                // **Nothing for a save that answers inside a second, then the moving words** (B-MOT-19, the one loading
                // look): a spinner and "Saving…" came at once for every save, and most answer in milliseconds.
                Held { ShimmeringWords(text: String(l10n: "Saving…")) }
            case .saved?:
                Label("Saved", systemImage: "checkmark").foregroundStyle(FleetStyle.muted)
            case .failed(let reason)?:
                Button("Try again", action: retry).buttonStyle(FleetOutlineButtonStyle()).help(reason).accessibilityHint(reason)
            case .changedElsewhere?:
                Text("Changed elsewhere").foregroundStyle(FleetStyle.muted)
                    .help("Another save changed this value meanwhile. The value shown is the saved one.")
            case .behind?:
                Button("Try again", action: retry).buttonStyle(FleetOutlineButtonStyle())
                    .help(Self.behind).accessibilityHint(Self.behind)
            case nil: EmptyView()
            }
        }.font(FormMetrics.detail)
    }
}

extension SaveState {
    /// **A save's line and its Try again come and go over 0.2 s, ease-out** (the round-3 panel, MOT): the line fades in or
    /// out, and the rows under it move with it. A refused save moved Account and Usage 34 pt in one frame, and an unanswered
    /// one moved the rows 16–50 pt. Nil for a change that adds or takes away neither — so a click shows its new value in its
    /// own frame — and with Reduce Motion.
    static func motion(from old: SaveState?, to new: SaveState?) -> Animation? {
        guard old?.failure != new?.failure || (old?.retries ?? false) != (new?.retries ?? false) else { return nil }
        return lineMotion
    }

    /// The one motion of a row's line that comes or goes: 0.2 s, ease-out; none with Reduce Motion.
    static var lineMotion: Animation? {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : .easeOut(duration: 0.2)
    }
}
