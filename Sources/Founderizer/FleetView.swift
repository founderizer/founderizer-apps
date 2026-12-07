import AppKit
import FleetCore
import SwiftUI

struct FleetView: View {
    @Bindable var store: FleetStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openWindow) private var openWindow
    @State private var addAgent = AddAgentModel()
    @State private var team = TeamModel()
    /// The chat's box has the keyboard: the guard of a pasted key watches it then (`KeyPasteGuard`).
    @FocusState private var composerFocused: Bool
    /// The correction's field has the keyboard. **A value of its own**: with the box's, the correction that took the
    /// box's place while the box had the keyboard set a value that was true already, and so took no keyboard.
    @FocusState private var correctionFocused: Bool
    /// **The @ list of the chat's box** (owner feature `agent_tags`; `AgentTags`, `AgentTagList`): the box's selection,
    /// the lighter row, and the "@" whose list he closed with Esc or ended with a pick, which stays closed for it. In an
    /// object of its own (`ComposerTag`): the caret moves at each key, and a value of the window's own state that moves
    /// ran the window's whole body again, wherever it was read (`ComposerScope`).
    @State private var tag = ComposerTag()
    /// The composers whose key the owner chose to keep in the message: no second question while it is there.
    @State private var keyAllowed: Set<String> = []
    /// The look for a key in the words that he types, a moment after his last key (`heldKeyCheck`).
    @State private var keyCheck = KeyCheckBox()
    /// The agent whose chat just took the place of its setup: its box takes the keyboard as it shows (the owner, 26
    /// October 2026: "after activation, focus on the textbox so I can start typing"). In an object of its own
    /// (`BoxFocus`), as `tag`: each chat that opens sets it and its box takes it back, and as the window's own state
    /// each of the two ran the window's whole body again, with the sidebar's rows.
    @State private var boxFocus = BoxFocus()
    private var focusChat: String? {
        get { boxFocus.agent }
        nonmutating set { boxFocus.agent = newValue }
    }
    /// The widths of the two side menus, which the owner sets by dragging their edges (`SideEdge`), kept on this Mac.
    @AppStorage("sidebarWidth", store: AppDefaults.store) private var sidebarWidth = Double(FleetStyle.sidebarWidth)
    @AppStorage("panelWidth", store: AppDefaults.store) private var panelWidth = Double(FleetStyle.panelWidth)
    /// The search card over the window, while it shows (`SearchPalette`).
    @State private var searching: SearchRequest?
    /// The waits after which the chat's box takes the keyboard back (`BoxFocusWaits`): one for each cause, ended by the
    /// next one of its cause.
    @State private var boxWaits = BoxFocusWaits()
    /// The agents whose rows the sidebar drew last: a row that comes into a list that had rows fades in (`sidebar`).
    @State private var listedAgents: Set<String> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The zoom the window is drawn at (View › Bigger), for the band its buttons stand in.
    @Environment(\.viewZoom) private var zoom

    /// Before there is a hub, the window is the wizard and nothing else: no sidebar of pages that need a fleet, no
    /// banner about a hub the customer has not installed yet. One decision at a time means one thing on the screen.
    ///
    /// The wizard also keeps the window after the hub answers, while it holds it: its last screen — what this Mac
    /// proved — comes after the hub exists, and a window that went to the app the moment a hub answered would sweep
    /// it away as it became true.
    ///
    /// **A hub that answered this Mac before is never the wizard** (T-07): a launch draws the reading this Mac kept
    /// of it (`FleetStore`), and without one, after its first second, the window under the page's own title until
    /// the hub answers. "Set up your fleet" filled the window at every launch of a Mac with a fleet while that first
    /// read was on its way, and for good when it took more than a second.
    private var firstRun: Bool {
        ((store.state == nil && !store.hubAnsweredBefore) || store.firstRunHolds) && !isSettings
    }

    /// What the window draws now (`ShellMode`): `body` draws by it, and the chat's box has the keys by it (`lineAgent`).
    private var mode: ShellMode {
        .of(launched: store.launched, hasState: store.state != nil, firstRun: firstRun, welcome: store.welcomeCovers,
            fills: store.fillsWindow(store.destination))
    }

    var body: some View {
        let _ = store.windowDraws += 1
        // The glyphs' team, presences and thinking (`AgentGlyph`), worked out once for the window and each card over it.
        let teamNames = store.state?.agents.map(\.name) ?? []
        let presences = store.glyphPresences, thinks = store.glyphThinks
        VStack(spacing: 0) {
            switch mode {
            case .launching:
                // The first read of this launch is on its way: the background only, so a fleet's window is never
                // the wizard for the length of that read.
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .firstRun:
                // **The first run's pages reach the window's top edge**: each draws its own bar under the window's
                // buttons, or the welcome page its own top row (the Signal look, `SignalPage`), so no band over them.
                FirstRunView(store: store, window: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .welcome:
                // **An unfinished setup opens on the welcome page** (`FleetStore.welcomeCovers`; the owner's yes of 14
                // November 2026): the first run's welcome page and the page after its press, in front of the
                // manager's setup, which its first way and the guide's sign go on to. In each start of the app it
                // stands there until a way is taken or the owner leaves the manager's page, and then no more.
                FirstRunView(store: store, window: true, resumes: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .wizard:
                addingWizard
            case .main:
            // **No bar.** Every pane below runs to the top edge of the window and the traffic lights float over
            // its own background; `FleetSpace.lights` is the room each one leaves for them. Every screen names
            // itself: a page by its own title, an agent's chat by the pill over the conversation. A task's thread
            // stands in its card over the window, named by the head of its facts (`TaskDetail`).
            HStack(spacing: 0) {
                sidebar.sideMenu(.leading, width: $sidebarWidth, range: FleetStyle.sidebarWidths)
                Rule(vertical: true)
                VStack(spacing: 0) {
                    // The band over the main view. **A page with a sidebar of its own draws it over its own column**, and
                    // its sidebar and the line beside it run to the window's top edge, as every other pane does (the
                    // margins of 30 October 2026, row 2, with the owner's crop: they began 36 pt down).
                    if !store.destination.ownsSidebar { Color.clear.frame(height: FleetSpace.lights) }
                    content.frame(maxWidth: .infinity, maxHeight: .infinity)
                    // **Only a request that is not on its way.** This panel is for one the hub did not confirm:
                    // it carries Retry, Discard and the request's own id, which are of no use while the request
                    // is in flight — and showing it then made it appear and vanish above the text box on every
                    // message, which is exactly what the owner reported. What a send looks like while it is
                    // happening is the composer's own business, where he is looking.
                    if pendingBarShows { pendingBar }
                    // A correction of a sent message takes the composer's place, in the chat of that message only: on
                    // another page it does not show, so it cannot look like a message to another agent.
                    if let name = chatAgent, chatPlace == .chat {
                        if let editing = store.editingMessage, editing.chatRecipient == name { editMessagePanel(editing) }
                        else { ComposerScope { composer() } }
                    }
                }.frame(minWidth: FleetStyle.pageMinWidth, maxWidth: .infinity)
                // **A page and a chat that he opens stand in this column in the frame he opens them** (the owner's
                // decision A1, 6 December 2026: "instant cut everywhere"), and the panel beside a chat with them: no
                // fade, and no frame of a blank column. It faded in over 0.15 s from clear.
                // **The notice stands in the band over the main view and moves nothing** (`FleetNotices`): never over a
                // sidebar or the chat's panel (the owner, 21 October 2026: "warning should be aligned, so only do the
                // bar on the main view, not on the sidebars"; fix round 3c, where round 3 ran it over both). A page that
                // draws a sidebar of its own draws it itself, over its own column (`pageNotices`).
                .overlay(alignment: .top) { if !store.destination.ownsSidebar { FleetNotices(store: store) } }
                // The panel of an agent's chat. It is not hidden and does not wait to be asked for: the page that has a
                // panel shows it, every other page has none. A task's facts are the right column of its card over the
                // window (`TaskDetail`). **One panel for every chat**: from one agent's chat to another's it stays, with
                // its scroll and its cards, and draws the other agent in place (`AgentStatusPanel.shown`). Its own id
                // for each agent made a panel again at each switch, with its scroll view and every card in it.
                if let name = chatAgent, chatPlace == .chat, store.state != nil {
                    Rule(vertical: true)
                    AgentStatusPanel(store: store, agent: name) { openAgent(name, .settings) }
                        .sideMenu(.trailing, width: $panelWidth, range: FleetStyle.panelWidths)
                }
            }
            }
        }
        .font(FleetStyle.body)
        // Such an agent's chat place is its detail page: the window's place moves there, so no composer and no panel.
        // The move is no step of the history (`standIn`), so Back goes to the page before the chat place (review N1).
        .onChange(of: accountAgent, initial: true) { _, name in if let name { store.standIn(.agentDetail(name, .settings)) } }
        .foregroundStyle(FleetStyle.text)
        .background(FleetStyle.canvas)
        .tint(FleetStyle.accent)
        // The window's three buttons on the band's middle line, at the zoom the window is drawn at (margins rows 1, 8).
        .windowButtonsCentred(inBand: FleetSpace.lights * zoom)
        // The glyphs of the agents come from the hub's list of agents, in its order.
        .environment(\.glyphTeam, teamNames)
        .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
        .environment(\.glyphAdding, Set(teamNames.filter(store.isAdding)))
        // a task from one agent to another: their avatars look at each other (`AvatarGaze.see`); the reading's window
        // holds each new task, and `tasks` would load the whole history at each body evaluation (R24's cursor list)
        .onChange(of: store.state?.windowTasks.lazy.map(\.id).max()) { AvatarGaze.see(store.state) }
        .ignoresSafeArea(.container, edges: .top)
        .onAppear { store.notifications.showWindow = { openWindow(id: "fleet") } }
        .onAppear { store.openReportWindow = { openWindow(id: FounderizerApp.reportWindow) } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await store.refresh() } }
        }
        // A refused login text removes every draft, also the rule edits of the agent pages.
        .onChange(of: store.secretRefusals) { _, _ in team.clear() }
        // The profiles, read once for each hub generation before Behaviour or a rule first opens (`PagePrefetch`).
        .task(id: "\(store.hub)/\(store.state?.db ?? "")") { if store.state != nil { await team.read(store) } }
        .onChange(of: setupAgent ?? startingAgent) { before, after in
            if let before, after == nil, chatAgent == before { focusChat = before }
        }
        // **A chat that opens gives its box the keyboard** (the owner, 16 November 2026: "when I click on an agent on the
        // sidebar, focus should be on the text input directly!!"): from its row, ⌘1–9, ⌥⌘↑↓, Back and Forward, a search
        // result or a notification. One whose setup shows takes it when its chat comes (`focusChat`). **Also the chat
        // that the app starts on, and the chat that shows when he comes back to the window** (the owner's "Build ideas
        // 1–5" of 16 November 2026): by ⌘Tab, the Dock or a card that closed, while no field or control has the keys.
        // A click that brings the window decides by itself where the cursor goes.
        .onChange(of: chatAgent, initial: true) { _, name in if let name { focusChat = name } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window.identifier?.rawValue == SetupChannel.fleetWindow,
                  let name = boxAgent,
                  ![.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(NSApp.currentEvent?.type) else { return }
            // **A moment later**: a click that brought the window has put the cursor where it went, and the hold
            // of a front from outside, whose sign can come after the front, has begun (`AppFront`). Never while keys
            // wait for a field, or while a Needs clarification field that the owner has just opened in this chat waits
            // for its first cursor (`boxLeavesKeys`): the box would take the keyboard from that field as it comes.
            boxWaits.after(.milliseconds(250), .windowCame) {
                guard window.isKeyWindow, boxAgent == name, !AppFront.holdsKeys, NSEvent.pressedMouseButtons == 0,
                      !ComposerCaret.keysTaken(in: window), !boxLeavesKeys(name) else { return }
                focusChat = name
            }
        }
        // **A correction of the chat that shows ended** (sent, cancelled or refused): its box takes the keyboard back,
        // once the correction's line has gone, while no other field has it. One of another chat, which can end at a
        // later reading, moves no cursor.
        .onChange(of: store.editingMessage?.chatRecipient) { before, now in
            guard let before, now == nil, boxAgent == before else { return }
            boxWaits.after(.milliseconds(50), .correctionEnded) {
                guard boxAgent == before, let window = ComposerCaret.fleetWindow,
                      !ComposerCaret.keysTaken(in: window), !boxLeavesKeys(before) else { return }
                focusChat = before
            }
        }
        // **The search card stands alone, and with its fleet.** It is the window's own (`searching`), where every other
        // card over the window is the store's, which closes those with their fleet (`closeWorkOfAnotherFleet`) and
        // knows which of them stands on top (`chatCover`). A card of the store that comes takes the search card's
        // place: the two stood over each other, and the window was dimmed twice (a task that the search card opens
        // waits for the card to go for that reason, `SearchPalette.openTask`). And the search card of one hub or fleet
        // goes when the store reads another: its rows were the other fleet's agents and tasks.
        .onChange(of: store.chatCover) { before, now in
            if now != nil, now != before, searching != nil { searching = nil }
        }
        .onChange(of: FleetKey(hub: store.hub, database: store.state?.db)) { before, now in
            if now.isAnotherFleet(than: before), searching != nil { searching = nil }
        }
        // Add secret over the window: a chat's key button, or the guard of a key that the owner pasted.
        .fleetModal(item: $store.secretForm) { preset in SecretFormCard(store: store, preset: preset) }
        // Delete… from an agent's menu, over the window as the search card is, with the glyphs the window gives.
        .fleetModal(item: $store.deleting) { request in
            AgentDeleteCard(store: store, agent: request.agent) { store.deleting = nil }
                .environment(\.glyphTeam, teamNames)
                .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
        }
        // The search card, from the sidebar's magnifier and ⌘K. It stands in a window of its own, so the glyphs get
        // the team and the presences the window gives every other glyph. Its card has its own size, so it is built once
        // (`fleetModal`'s `sized`): a card as high as its content is built twice, for the form that fits.
        .fleetModal(item: $searching, sized: { _ in SearchPalette.size }, escape: nil) { _ in
            SearchPalette(store: store) { searching = nil }
                .environment(\.glyphTeam, teamNames)
                .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
        }
        // **Shared agent task-cost drilldown modal** (`FleetStore.agentTasks`, `AgentTasksModal`), opened by clicking
        // an agent row on `Agents` or `Settings › Stats`. Attached before `detail` so clicking a task row inside it
        // opens `DetailCardView` on top and closing that card returns to the modal.
        .fleetModal(item: $store.agentTasks, sized: { _ in AgentTasksModal.size },
                    escape: { store.agentTasks = nil }, name: SetupChannel.agentTasksWindow) { card in
            AgentTasksModal(store: store, agent: card.agent, initialPeriod: card.initialPeriod,
                            openChat: {
                                store.agentTasks = nil
                                openAgent(card.agent, .chat)
                            },
                            done: { store.agentTasks = nil })
                .id("\(store.hub)/\(card.agent)")
                .environment(\.glyphTeam, teamNames)
                .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
        }
        // **A task and a job open as one card over the window** (`FleetStore.detail`, `DetailCardView`): the job level
        // as high as its content, the task level and an ask's card at their own size, built once (`sized`). Esc goes one
        // level back; Done and a click on the dimmed window close it. The job level keeps its top as it gets shorter, a
        // press on the request's card in it too (`CardTop`).
        .fleetModal(item: $store.detail, sized: { DetailCardView.size(of: $0.shown) }, escape: { store.detailEscape() },
                    keepsTop: { String(describing: $0.shown) }, name: SetupChannel.detailWindow) { card in
            DetailCardView(store: store, card: card)
                .environment(\.glyphTeam, teamNames)
                .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
                // The card's window is in no scene of SwiftUI's: it takes the main window's phase, by which the live
                // view of a task's desktop runs (`DesktopView`).
                .environment(\.scenePhase, scenePhase)
        }
        // **A secret's own card over the page where he is** (`FleetStore.secretCard`): the key badge of a request's card
        // opens it in a chat, on Needs you, or over a job's card, whose window it then stands over. Done, Esc and a click
        // outside close it; nothing writes the page, so he is where he was.
        .fleetModal(item: $store.secretCard) { card in
            SecretsPage(store: store, card: card)
                .environment(\.glyphTeam, teamNames)
                .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
        }
        // **The take-over card** (`TakeOverCard`; the owner's "Yes, build it" of 21 November 2026): as large as the
        // window allows, so the agent's screen is as large as it can be. Esc and a click on the dimmed window close it
        // and answer nothing; ✓ Done answers.
        .fleetModal(item: $store.takeOverCard, sized: { _ in CGSize(width: 100_000, height: 100_000) }, escape: nil,
                    name: SetupChannel.takeOverWindow) { item in
            if let screen = store.takeOverScreen, screen.item.id == item.id {
                // one view for each card: a second card never keeps the first one's state
                TakeOverCard(store: store, screen: screen).id(item.id)
                    .environment(\.glyphTeam, teamNames)
                    .environment(\.glyphPresence, presences).environment(\.glyphThinks, thinks)
            }
        }
    }

    /// **Adding a server or an agent fills the window** (`FleetStore.fillsWindow`): the wizard alone, as the first run
    /// is, with no sidebar, no Settings column and no panel. The notices keep their band, clear of the window's buttons,
    /// and the request line its place under the page. × stands at the top right of the page's column, on Back's line,
    /// and closes the wizard from any page but "Adding <agent>", whose Back does it (`SetupCloseOverlay`). Esc is
    /// Back's where a Back stands, and ×'s on a first page (`SetupFirstPage`).
    private var addingWizard: some View {
        VStack(spacing: 0) {
            addingPage
                .environment(\.fillsWindow, true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, FleetSpace.lights)
                .modifier(SetupCloseOverlay { store.closeWizard() })
                .overlay(alignment: .top) {
                    FleetNotices(store: store).environment(\.noticeInset, Self.lightsEnd / zoom)
                }
            if pendingBarShows { pendingBar }
        }
    }

    /// The page of the wizard: Add server alone, without the Settings column it is a page of, Add agent, or the setup
    /// of the agent being added, which `content` draws in place of its chat.
    @ViewBuilder private var addingPage: some View {
        switch store.destination {
        case .addServer: AddServerView(store: store, addAgent: { openAddAgent($0) }, goOnToAddAgent: addAgentOnNewServer,
                                              newAgent: addAgent.newServerAgent)
        case .addAgent: addAgentPage
        default: content
        }
    }

    /// After an install: the agent's own page, which is its setup until it is active (`AgentSetupWizard`).
    private var configureAgent: ((String) -> Void)? {
        store.state?.ui_features?.contains("agent_setup") == true ? { name in
            // Its setup and its "Setting up" go on filling the window, as Add agent did (`FleetStore.fillsWindow`).
            store.noteAdding(name)
            openAgent(name, .chat)
            Task { await store.refresh() }
        } : nil
    }

    /// One agent at a section. Chat is the agent's own page: its conversation, with the composer under it and its
    /// status panel at the right. Every other section is in its details.
    private func openAgent(_ name: String, _ tab: AgentTab) {
        store.destination = tab == .chat ? .agent(name) : .agentDetail(name, tab)
        // A press on the chat that shows already gives its box the keyboard back too; a box that has it keeps its cursor.
        if tab == .chat && !composerFocused { focusChat = name }
    }

    /// The agent whose chat shows, or nil.
    private var chatAgent: String? { if case .agent(let name) = store.destination { name } else { nil } }

    /// The agent whose chat shows with its box or its correction's line under it, or nil: as `body` draws it, with no
    /// first run, welcome page, setup or wizard in its place.
    private var lineAgent: String? {
        guard let name = chatAgent, mode == .main, chatPlace == .chat else { return nil }
        return name
    }

    /// **The chat's box leaves the keyboard to a card's field**: keys that he typed wait for a field now
    /// (`ComposerCaret.waits`), or a card of this chat has a Needs clarification field that the owner has just opened
    /// and that has not had the cursor yet (`FleetStore.clarifyHoldsBox`). The box takes no keyboard by itself then.
    private func boxLeavesKeys(_ name: String) -> Bool {
        ComposerCaret.waits || store.clarifyHoldsBox(chat: name)
    }

    /// A card of this chat has its Needs clarification field open (`FleetStore.clarifying`, `NeedClarify.field`).
    private func cardTakesKeys(_ name: String) -> Bool {
        store.clarifying.map { NeedClarify.field(open: $0.need, chat: name, needs: store.state?.needs ?? []) != nil } ?? false
    }

    /// The agent whose chat's box shows, or nil: no correction stands in its place.
    private var boxAgent: String? { lineAgent.flatMap { store.editingMessage?.chatRecipient == $0 ? nil : $0 } }

    /// **A key typed in a chat while no field has the cursor goes into its box** (the owner's "Build ideas 1–5" of 16
    /// November 2026, of "Typing anywhere in a chat goes into the box"), or into the correction's line while that
    /// stands in the box's place: the field takes the keyboard, and the key and the ones after it go to it again once
    /// it has it, at the end of its words (`ComposerCaret`). False when neither shows.
    private func typeIntoBox(_ event: NSEvent) -> Bool {
        guard let name = lineAgent else { return false }
        // **A card of this chat has its Needs clarification field open: the key is the card's** (the owner, 21 November
        // 2026: "I clicked on discuss and typed, dont remember where"; on his busy Mac the keys came before the field took
        // them, and his words left as a chat message). The field takes the keyboard (`FleetStore.clarifyKeys`), and the
        // key and the ones after it go to it once it has it, at the end of its words. A card of another chat, an
        // answered one and one that left the reading leave the box as it was (`NeedClarify.field`).
        if let open = store.clarifying, cardTakesKeys(name) {
            store.clarifyKeys += 1
            // up to 2 s: the field comes with a draw of the card, which a busy Mac does late
            ComposerCaret.toEnd(of: open.words, in: .clarify(open.need), with: event, tries: 100)
            return true
        }
        if store.editingMessage?.chatRecipient == name {
            let lane = store.chatScope(for: name)
            guard !store.isSending(in: lane), store.pending(in: lane) == nil else { return false }
            correctionFocused = true
            ComposerCaret.toEnd(of: store.editText, in: .correction, with: event)
            return true
        }
        guard store.canChat(with: name) else { return false }
        composerFocused = true
        ComposerCaret.toEnd(of: store.composerText(for: name), in: .box(name), with: event)
        return true
    }

    /// **⌥⇧↓ opens the next chat with a new reply** (the owner's "Build ideas 1–5" of 16 November 2026), in the
    /// sidebar's order after the agent whose page shows, and round to the top; from another page the first one. On
    /// another page only while no field has the keys (`fieldHasKeys`): ⌥⇧↓ selects to a paragraph's end there. False
    /// when no other chat has one: the key is then the field's again.
    private func openNextReply(_ names: [String], fieldHasKeys: Bool) -> Bool {
        guard !names.isEmpty, chatAgent != nil || !fieldHasKeys else { return false }
        let at = store.destination.agentName.flatMap { names.firstIndex(of: $0) } ?? -1
        let next = (1...names.count).lazy.map { names[(at + $0) % names.count] }
            .first { $0 != chatAgent && store.hasNewReply(from: $0) }
        guard let next else { return false }
        openAgent(next, .chat)
        return true
    }

    /// **An agent on a key or a model server, whose chat's place shows** (pictures 6 and 8 of the AI providers build):
    /// it has no chat in version 1, so it opens on its detail page (the page that Settings opens), with no composer and
    /// no status panel (review M2). Nil while its setup shows, and for every other agent (`FleetStore.chatShowsDetail`).
    private var accountAgent: String? {
        guard let name = chatAgent, store.chatShowsDetail(name) else { return nil }
        return name
    }

    /// **What stands at the chat place of the agent whose page shows** (`ChatPlace`), or nil on every other page: its
    /// setup, its detail page (an agent with no chat), "Setting up", or its chat with the box and the panel. One value
    /// in one order: it was three questions that each place of the window asked again for itself.
    private var chatPlace: ChatPlace? {
        guard let name = chatAgent else { return nil }
        let setup = store.setupShows(name)
        return .of(setup: setup, account: accountAgent != nil, starting: !setup && chatStarts(name))
    }

    /// The agent whose setup shows in place of its chat (`AgentSetupWizard`): it is not active yet, it is signed out,
    /// or it gets its first server. Its page is the setup alone, with no composer and no panel, until the hub reports
    /// it active and signed in.
    private var setupAgent: String? { chatPlace == .setup ? chatAgent : nil }

    /// The agent whose chat cannot answer yet, with "Setting up" in place of its chat (`ChatSettingUp`): no composer
    /// and no panel either, until the hub reports its session ready.
    private var startingAgent: String? { chatPlace == .starting ? chatAgent : nil }

    /// The chat of `name` cannot answer yet (`startingAgent`).
    private func chatStarts(_ name: String) -> Bool {
        guard let state = store.state else { return false }
        // An agent being added keeps it while a reading is old, as it keeps the window (`AgentSetupFlow.fillsWindow`).
        if store.isAdding(name), !store.isFresh { return true }
        return AgentSetupFlow.chatStarts(state.agents.first { $0.name == name }, serverTime: state.time,
                                         fresh: store.isFresh)
    }

    /// Settings shows, also on a server's page and Add server, which are pages of its Servers.
    private var isSettings: Bool { store.destination.settingsTab != nil }

    /// Add agent: a new agent on a server. It opens on its first step, the name and the AI; from the plus its server
    /// step follows, and `server`, from a server's own page, is the server that it adds the agent on.
    private func openAddAgent(_ server: String? = nil) {
        addAgent.prepare(server: server, listed: store.state?.agents.map(\.name))
        store.destination = .addAgent
    }

    /// Add agent for a server that Add server just installed. It opens by itself where Add agent's New server made that
    /// server, and on Add server's own Add agent button. `chosen`: Add agent's New server opened that Add server, after
    /// his press on an AI, so the agent goes on the new server with the name and the AI that he chose
    /// (`AddAgentModel.goOn`); else its first step, the name and the AI, for that server, where nothing is added before
    /// his press on an AI. The servers are read first, so the step has the new server in its list, and it opens only
    /// while that Add server still shows (its task ends with it). An install of Add agent that stands (one that failed)
    /// keeps its page.
    private func addAgentOnNewServer(_ server: String, chosen: Bool) async {
        if chosen { addAgent.goOn(on: server, listed: store.state?.agents.map(\.name)) }
        else { addAgent.prepare(server: server, listed: store.state?.agents.map(\.name)) }
        if addAgent.receipt == nil { await addAgent.read(store: store) }
        guard !Task.isCancelled, store.destination == .addServer else { return }
        store.destination = .addAgent
    }

    /// Add agent, in the window: two steps, from the sidebar's plus. An install goes on while another page shows.
    private var addAgentPage: some View {
        AddAgentView(store: store, model: addAgent, configure: configureAgent) { store.destination = .addServer }
    }

    /// **The main sidebar, the owner's map of 28 October 2026** (D-4, "the whole map"): Needs you, only while something
    /// waits, Tasks and Agents at the top (the owner, 3 November 2026: "the usage section could be moved below tasks..
    /// and be renamed to Agents"); then the agents' chats, which are the app's one list of its agents, with no heading;
    /// at the bottom Settings, with Update over it only while an update waits: the white Update and Restart banner for a
    /// build of this app (the owner's yes of 14 November 2026), and the Update row for the fleet's. Back and Forward stand after the window's
    /// own buttons, Search and Add agent at its top right, all four level with them. Navigation rows of one style
    /// (`SidebarRow`), the chats as a chat app lists them (`ChatRow`); a mark only where something is not as usual. The
    /// servers, his devices and the updates are sections of Settings: they were rows here, settings he rarely opens.
    private var sidebar: some View {
        // The ones he pinned first, then the hub's own order.
        let listed = store.state?.agents ?? []
        let agents = ChatList.order(listed.map(\.name), pinned: store.pinned)
            .compactMap { name in listed.first { $0.name == name } }
        let names = Set(agents.map(\.name))
        let badgeShows = AnswerBadge.inSidebar(store) != nil
        return VStack(alignment: .leading, spacing: 2) {
            needsRow
            tasksRow
            agentsRow
            // The chats take the room that the window has, and scroll when it has too little.
            ScrollView {
                VStack(spacing: 2) { ForEach(agents) { agentRow($0) } }
                    // **A new agent's row fades in over 0.2 s, ease-out, and the rows under it move with it** (the polish
                    // of 30 October 2026, B-BRAND-22): it came in one frame. Only into a list that had rows: the rows of
                    // a launch's first reading, or of another hub, come at once; a pin moves no name in or out.
                    .animation(listedAgents.isEmpty || reduceMotion ? nil : .easeOut(duration: 0.2), value: names)
                    .onChange(of: names, initial: true) { _, now in listedAgents = now }
            }.scrollIndicators(.hidden)
                .background {
                    AgentKeys(names: agents.map(\.name)) { openAgent($0, .chat) } step: { stepAgent(agents.map(\.name), by: $0) }
                        nextReply: { openNextReply(agents.map(\.name), fieldHasKeys: $0) } typed: { typeIntoBox($0) }
                }
                .padding(.top, 10)
            // **From where the rows' marks begin to where their counts end** (the margins of 30 October 2026, row 30):
            // it began 4 pt before the one and ended 4 pt after the other.
            VStack(alignment: .leading, spacing: 0) {
                Rule().padding(.horizontal, 10).padding(.vertical, 8)
                // **The badge of his held answer**, on every page but the one where he gave it, under the line and over
                // the Update banner and Settings (`AnswerBadge`; the owner's F22-1 (a), 23 November 2026, as Apple Mail's
                // Undo Send; on its own page it stands at its card, his words of 26 November 2026). One element with the
                // line, so that the sidebar's rows do not move while no answer waits.
                AnswerBadge(store: store, width: CGFloat(sidebarWidth))
            }
            // **Update** while a release of the fleet or a build of this Mac waits for his press, and while his press goes
            // on (`UpdateBanner`, `FleetStore.updateShows`): a click opens the window that asks (`UpdateDialog`), and it
            // leaves when the update is taken.
            if store.updateShows {
                UpdateBanner(store: store) { UpdateDialog.shared.press(store: store) }
            }
            // Settings take the place of the connection popover. Its orange dot says what System status has to say, and
            // **while it shows, a press opens System status** (fix round 3c): it opened General, which says nothing of it.
            SidebarRow(String(l10n: "Settings"), selected: isSettings) {
                store.destination = .settings(settingsDot == nil ? .general : .status)
            } mark: {
                SidebarSymbol(name: "gearshape")
            } trailing: {
                if let dot = settingsDot {
                    Circle().fill(Color.orange).frame(width: 6, height: 6).help(dot).accessibilityHidden(true)
                }
            }.accessibilityIdentifier("hub-connection").accessibilityValue(store.connectionLabel)
        }
        // **Needs you comes and goes over 0.2 s, ease-out, and the rows under it move with it** (the second review of 30
        // October 2026: it came and went in one frame, and every row under it moved 34 pt), as a new agent's row does,
        // **under the same rule** (review B, round 3): the rows of a launch's first reading, or of another hub, come at
        // once, Needs you with them. With no kept reading, the agents' rows came at once and then slid down 34 pt while
        // Needs you faded in.
        .animation(listedAgents.isEmpty || reduceMotion ? nil : .easeOut(duration: 0.2),
                   value: needsWaiting > 0)
        // **The line over the badge of his held answer moves with the badge** (`AnswerBadge`): the agents' list gives
        // it its room as it comes up, over 0.18 s, ease-out, and takes the room back as it fades, over 0.12 s; the line
        // moved about 30 pt in one frame. Under Reduce Motion in one frame, as the badge itself.
        .animation(reduceMotion ? nil : badgeShows ? FleetMotion.sent : .easeOut(duration: FleetMotion.cardOut),
                   value: badgeShows)
        // **The selected row's fill stands on the row that he opens in the frame he opens it** (the owner's decision A2,
        // 6 December 2026): each row draws its own fill in place (`SidebarFill`), also when the badge's motion above
        // runs in the same update. It moved there over 0.18 s.
        .padding(.horizontal, 10).padding(.top, FleetSpace.underBand + FleetSpace.lights).padding(.bottom, FleetSpace.under)
            .overlay(alignment: .topLeading) { historyButtons }
            .overlay(alignment: .topTrailing) { sidebarButtons }
            .background(FleetStyle.rail)
    }

    /// **The Settings dot says what System status has to say** (fix round 3, item 18): the warnings of its last reading of
    /// the hub's health, and that the hub does not answer only while no notice says so. It stood beside the hub's own
    /// notice: two orange signs of one outage. **Until this launch reads the health, the reading kept with the fleet's**
    /// (`keptHealth`), so the dot draws in the launch's first frame (the polish of 30 October 2026), and not once a
    /// health read of this launch has failed (review B, round 4).
    private var settingsDot: String? {
        if !store.isFresh, store.connectionError == nil, !store.staleNoticeShows { return store.connectionLabel }
        let kept = store.keptHealth.reading(of: store.state?.db)
        guard let health = store.reading("servers.health") as FleetHealth? ?? kept, !health.warnings.isEmpty else { return nil }
        return FleetHealth.blocks(health.warnings).map(\.title).joined(separator: "\n")
    }

    /// **Search and the plus** at the sidebar's top right, level with the window's own buttons, in the band the traffic
    /// lights leave free. The magnifier and ⌘K open the search card (`SearchPalette`); **the plus offers Add agent and
    /// Add server** (the owner, 7 November 2026: "the + icon in the top bar should show Add Agent and Add Server to
    /// choose from").
    ///
    /// **No circle at rest, and room around them** (the owner, 3 November 2026, of the two 28-pt circles 4 pt under the
    /// window's top edge and 4 pt apart: "not enough margins!"): the four icons of the band are drawn as Codex draws its
    /// own, a muted symbol whose soft circle shows only under the pointer, 8 pt apart and 14 pt from the sidebar's edge.
    private var sidebarButtons: some View {
        HStack(spacing: 8) {
            bandButton("magnifyingglass", words: String(l10n: "Search")) { searching = SearchRequest() }
                .keyboardShortcut("k", modifiers: .command)
                .accessibilityIdentifier("sidebar-search")
            if store.state != nil {
                // **The plus keeps the selected row's fill while Add agent shows** (T-32, fix round 2): Add agent was the
                // one page of the window with no row of the sidebar selected.
                let selected = store.destination == .addAgent
                FleetSelect("Add", options: [FleetOption(AddChoice.agent, "Add agent", mark: .symbol("person.badge.plus")),
                                             FleetOption(AddChoice.server, "Add server", mark: .symbol("server.rack"))],
                            onSelect: { choice in
                    switch choice {
                    case .agent: openAddAgent()
                    case .server: store.destination = .addServer
                    }
                }) {
                    Image(systemName: "plus").font(IconMetrics.symbol(14))
                        .foregroundStyle(selected ? FleetStyle.text : FleetStyle.muted)
                }
                .buttonStyle(FleetIconButtonStyle(side: Self.bandSide))
                .background(selected ? FleetStyle.bubble : .clear, in: Circle())
                .help("Add").accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("add-agent")
            }
        }
        .frame(height: FleetSpace.lights).padding(.trailing, 14)
    }

    /// **Back and Forward, after the window's own buttons** (the owner, 3 November 2026: "there should be 2 buttons to
    /// go back and forth between pages while navigating the app, like in codex"): the pages he opened, as a browser keeps
    /// them (`PageHistory`), with ⌘[ and ⌘]. One that has nowhere to go is dimmed, as Codex dims it. The traffic lights
    /// keep their place in the window's own points at every zoom, so the pair starts that far in, divided by the zoom.
    private var historyButtons: some View {
        HStack(spacing: 8) {
            bandButton("arrow.left", words: String(l10n: "Back"), enabled: store.canGoBack) { store.goBack() }
                .keyboardShortcut("[", modifiers: .command)
                .accessibilityIdentifier("nav-back")
            bandButton("arrow.right", words: String(l10n: "Forward"), enabled: store.canGoForward) { store.goForward() }
                .keyboardShortcut("]", modifiers: .command)
                .accessibilityIdentifier("nav-forward")
        }
        .frame(height: FleetSpace.lights).padding(.leading, Self.lightsEnd / zoom)
    }

    /// Where the window's three buttons end, and a gap, in the window's own points: the zoom button ends 62 pt in.
    private static let lightsEnd: CGFloat = 72

    /// One icon of the band: a muted symbol whose soft circle shows only under the pointer, and while `selected` the
    /// selected row's fill. A button with nowhere to go keeps its place, dimmed by its style (`FleetIconButtonStyle`).
    private func bandButton(_ symbol: String, words: String, enabled: Bool = true, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(IconMetrics.symbol(14))
                .foregroundStyle(selected ? FleetStyle.text : FleetStyle.muted)
        }
        .buttonStyle(FleetIconButtonStyle(side: Self.bandSide))
        .background(selected ? FleetStyle.bubble : .clear, in: Circle())
        .disabled(!enabled)
        .help(words).accessibilityLabel(words)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The side of a band icon's circle: 26 pt, so the band's 36 keeps 5 pt over and under it.
    private static let bandSide: CGFloat = 26

    /// What the plus adds.
    private enum AddChoice: Hashable { case agent, server }

    private func stepAgent(_ names: [String], by step: Int) {
        guard !names.isEmpty else { return }
        // From the agent whose row is selected: its chat, or a page of its details.
        let at = store.destination.agentName.flatMap { names.firstIndex(of: $0) }
        openAgent(names[at.map { min(max($0 + step, 0), names.count - 1) } ?? (step > 0 ? 0 : names.count - 1)], .chat)
    }

    /// **Needs you, only while something waits** (D-4): the manager's open requests and the tasks only the owner can
    /// move, with their number, read as an unread count is. It was a page that no row opened ("It is in Needs you.",
    /// the manager writes), and its count stood on the Activity row.
    ///
    /// **It stays while its page is open**, selected and with no count, after his last answer, and goes when he opens
    /// another page (fix round 2): the row went while the page stayed, and no row said where he was.
    @ViewBuilder private var needsRow: some View {
        let waiting = needsWaiting
        let words = waiting == 0 ? String(l10n: "Nothing needs you") : waiting == 1 ? String(l10n: "1 item needs you") : String(l10n: "\(waiting) items need you")
        if waiting > 0 || store.destination == .needs {
            SidebarRow(String(l10n: "Needs you"), selected: store.destination == .needs) { store.destination = .needs } mark: {
                SidebarSymbol(name: "exclamationmark.bubble")
            } trailing: {
                SidebarBadge(count: waiting, words: words)
            }
            .accessibilityIdentifier("nav-needs")
            .accessibilityValue(words)
        }
    }

    /// **What needs him, less the requests whose answer he gave and the app holds or sends now** (`AnswerHolds`; F12, 22
    /// November 2026): the request left Needs you at his press, so the row's count is one less from then, and back after
    /// Undo. The hub's count goes down only once it has the answer.
    private var needsWaiting: Int {
        let holds = AnswerHolds.shared
        let now = store.state?.time
        let answering = store.openNeeds.filter { $0.isActiveOpen(at: now) && (holds.held($0, in: store) != nil || holds.leaving($0, in: store) != nil) }
        return max(0, (store.state?.needsYouCount ?? 0) - answering.count)
    }

    /// **Tasks**, the board that was Activity (the iPhone's word for it), selected on its board (T-32), so every page has
    /// one row that says where he is. A task's card stands over the page that shows, whose row stays selected.
    private var tasksRow: some View {
        let selected = switch store.destination { case .activity, .activityFrom: true; default: false }
        return SidebarRow(String(l10n: "Tasks"), symbol: "rectangle.split.3x1", selected: selected) { store.destination = .activity }
            .accessibilityIdentifier("nav-tasks")
    }

    /// **Agents, under Tasks** (the owner, 3 November 2026: "the usage section could be moved below tasks.. and be renamed
    /// to Agents"): every agent with its role, its server, its account and its usage on one page (`AgentsPage`).
    private var agentsRow: some View {
        SidebarRow(String(l10n: "Agents"), symbol: AgentsPage.symbol, selected: store.destination == .agents) { store.destination = .agents }
            .accessibilityIdentifier("nav-agents")
    }

    /// One agent's chat, as a chat app lists one: its glyph with its status dot on the glyph's corner, its name, under
    /// the name the newest thing it did — its last message, or what it is doing on an open task (`ChatList.preview`) —
    /// then at its right a provider setup that goes on and a new reply in its chat (and its name in semibold). A click
    /// opens its chat, also from its details; the right-click has the extras he chose (`agentMenu`).
    ///
    /// **An agent at work shows it by motion alone** (the owner, 13 November 2026): its glyph moves and its line moves
    /// as the chat's "Thinking" does, and it has no dot. A dot is a problem.
    private func agentRow(_ agent: FleetAgent) -> some View {
        let providerSetup = store.providerSetup(hub: store.hub, database: store.state?.db, agent: agent.name)
        let open = store.openTasksByAgent[agent.name] ?? []
        // worked out once for each reading and each value of what else it reads (`FleetStore.sidebarPresence`)
        let presence = store.sidebarPresence(of: agent)
        let reply = store.hasNewReply(from: agent.name)
        let selected = store.destination.agentName == agent.name
        // An old reading keeps the agent's look (fix round 2, item 2): VoiceOver hears that it is the last reading.
        let marks = [SetupMark.words(providerSetup, subject: String(l10n: "The provider setup")), reply ? String(l10n: "New reply") : nil,
                     presence.label, store.isFresh ? nil : String(l10n: "Last reading")].compactMap { $0 }
        let entries = store.chatTimeline.entries(for: agent.name, limit: ChatList.rowReads)
        let last = entries.last
        // **The line, in its one order** (`ChatList.line`): a request that waits for him and is the newest thing in its
        // chat, in orange; else his answer with a saved key, the check of its card with no words; else its words.
        // (its own requests: the line reads no other agent's, `ChatList.waitingRequest`, `savedKey`)
        let line = ChatList.line(agent.name, entries: entries, whole: entries.count >= store.chatTimeline.count(for: agent.name),
                                 needs: store.needs(by: agent.name), tasks: open, features: store.state?.ui_features)
        let request = line?.request, savedKey = line?.isSavedKey == true, preview = line?.words
        // **While the agent works, its line says what it does now** (`AgentActivity.actionNow`, hub 1.148; the owner, 13
        // November 2026, to the picture of this line: "Yes, build it"): the agent's own words for its command, or the
        // hub's plain words for a tool, in place of the task's title. It moves as every line of an agent at work.
        let action = presence == .working ? AgentActivity.actionNow(agent.name, tasks: open) : nil
        // When its chat's last message is from, or its waiting card, as a chat app writes it at the row's end (`ChatList.time`).
        let time = (request.map { ChatList.requestTime($0, last: last) } ?? ChatList.lastTime(last))
            .map { ChatList.time($0, now: store.state?.time ?? Date().timeIntervalSince1970) }
        return ChatRow(agent: agent.name, preview: action ?? preview, selected: selected, emphasized: reply,
                       // Its line and its glyph move only by an answer of this wake (`marksMove`).
                       working: presence == .working && store.marksMove, needsYou: action == nil && request != nil,
                       keyMark: action == nil && savedKey, time: time) {
            openAgent(agent.name, .chat)
        } mark: {
            // **Its status dot stands on its glyph's lower right corner, as everywhere else** (the owner's yes of 28
            // October 2026, D-8): none while it works or is simply online. The ring under the dot is the row's own
            // colour, so it parts the dot from the glyph on the selected row too.
            AgentAvatar(name: agent.name, presence: presence, size: ChatRow<EmptyView, EmptyView>.glyph,
                        surface: selected ? FleetStyle.bubble : FleetStyle.rail, moves: store.marksMove)
                // **The words of its dot show over the whole glyph** (the owner, 16 November 2026: "on hover on the
                // side"): the dot alone is 6 points.
                .help(StatusDot.shows(presence, reduceMotion: reduceMotion) ? presence.label : "")
        } trailing: {
            // The row stays one button for assistive apps: the marks' words are its value.
            // **A new reply is the violet 6-point dot at the row's end, with its name in semibold**: the unread dot, the
            // one dot of the row that is no state of the agent, and of the one size of every dot (the owner, 27 October
            // 2026, of a larger blue reply dot over the violet ones: "why are they different?!?! they should all be
            // like the smaller ones").
            HStack(spacing: 6) {
                SetupMark(setup: providerSetup, subject: String(l10n: "The provider setup"), place: String(l10n: "Open Agent details, then Change… under AI provider."))
                if reply { Circle().fill(FleetStyle.accent).frame(width: 6, height: 6).help("New reply in its chat") }
            }.accessibilityHidden(true)
        }
        .contextMenu { agentMenu(agent, reply: reply) }
        .accessibilityIdentifier("agent-row-\(agent.name)")
        .accessibilityValue(marks.joined(separator: ", "))
    }

    /// The right-click of an agent's row: **the agent's menu** (`AgentMenu`, the owner's yes of 28 October 2026 to D-5) —
    /// Pin to top, Mark as unread, Deactivate, Agent details and Server — in three groups, then Delete…; no Rename… (the
    /// owner, 25 November 2026: "remove it from the right click context menu only!"), as the name stands on its Runs
    /// on at all times, with its pencil. The "…" of its Runs on has only Rename…, Deactivate and Delete… (the owner's
    /// "Yes, build both" of 17 November 2026).
    @ViewBuilder private func agentMenu(_ agent: FleetAgent, reply: Bool) -> some View {
        let items = AgentMenu.items(agent.name, store: store)
        Group {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                if index > 0, items[index - 1].group != item.group { Divider() }
                Button(item.title, systemImage: item.symbol, role: item.action == .delete ? .destructive : nil) {
                    AgentMenu.perform(item.action, agent: agent.name, store: store)
                }
            }
        }.labelStyle(.titleAndIcon)
    }

    /// **The generation is a version, not an identity.** On 22 October 2026 every write of the owner's that touched
    /// the configuration — a secret, a grant, a profile — gave the fleet a new one, so a page keyed by it was built
    /// again at the moment of his own save. Today the hub gives a new one only at a restore and for new records
    /// (hub.py's start), and the copies of the fleet depend on that (`CopyKept`). Then: he saw the screen blink, come back and blink again, and the third one
    /// took the app down, because a field still held the keyboard and SwiftUI's responder chain reached the view
    /// that had just gone (`swift_abortRetainUnowned`, 22 October 2026). Every `task(id:)` below still carries the
    /// generation, so the readings follow it; the views do not.
    @ViewBuilder private var content: some View {
        if let tab = store.destination.settingsTab {
            // Also without a hub state, so that the hub address can change.
            SettingsPage(store: store, tab: tab, detail: settingsDetail) { store.destination = .settings($0) }
        } else if store.state == nil {
            // The window itself is the wizard before there is a hub; this is only the moment after Settings opened
            // without one. A hub that answered before waits under the page's own title (`firstRun`).
            if store.hubAnsweredBefore { waitingPage } else { FirstRunView(store: store) }
        } else {
            switch store.destination {
            case .needs: needsView
            // Tasks, from the sidebar or from an agent's chat panel with the back link to that chat: one case, so that the
            // board keeps its open rows when the sidebar's Tasks takes the link away.
            case .activity, .activityFrom: ActivityBoard(store: store, back: store.destination.tasksFrom)
            case .agents: AgentsPage(store: store) { store.showAgentTasks($0) }
            case .addAgent: addAgentPage
            case .settings, .server, .addServer, .app, .connectKey: EmptyView()
            // Signing a machine's runtime in: its own wizard, as adding a machine has one.
            case .signIn(let name, let runtime):
                SignInWizard(store: store, agent: name, asked: runtime).id("\(store.hub)/\(name)/\(runtime ?? "")")
            // The chat directly: the composer is under it and the agent's status panel at its right.
            // Not the generation: his own message is in that composer, and an owner write must not take the view
            // it is typed into (`SettingsPage`).
            case .agent(let name):
                // The setup, "Setting up" and the chat of one agent cross-fade in 200 ms as one takes the other's
                // place. **Another agent is another page, which stands in the frame he opens it** (the owner's decision
                // A1, 6 December 2026): its own id makes it new, and a new view has no value before for this motion.
                let place = chatPlace ?? .chat
                Group {
                    switch place {
                    case .setup:
                        AgentSetupWizard(store: store, agent: name).id("\(store.hub)/\(name)/setup")
                    case .account:
                        // **An agent on a key or a model server has no chat in version 1** (picture 8, his "Yes, as
                        // shown"): at the end of its setup, and each time it opens, its detail page shows, in the frame
                        // before the place moves there (`accountAgent`).
                        AgentPage(store: store, team: team, agent: name, destination: .agentDetail(name, .settings)) { store.destination = $0 }
                            .id("\(store.hub)/\(name)/runs-on")
                    case .starting:
                        ChatSettingUp(agent: name).id("\(store.hub)/\(name)/starting")
                    case .chat:
                        ManagerView(store: store, agent: name).id("\(store.hub)/\(name)")
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: place == .setup || place == .starting)
                .id("\(store.hub)/\(name)/page")
            // One case for every section and a rule's editor, so that the sidebar of the details stays.
            case .agentDetail(let name, _), .agentRule(let name, _):
                AgentPage(store: store, team: team, agent: name, destination: store.destination) { store.destination = $0 }
            }
        }
    }

    /// The page of Settings › Servers that takes the section's place: a server's page, or Add server. Settings keeps
    /// its sidebar beside them, with Servers selected, as a person's page keeps People's.
    private var settingsDetail: AnyView? {
        switch store.destination {
        case .server(let name):
            AnyView(ServerPage(store: store, name: name, addAgent: { openAddAgent($0) }) { server, job in
                openAddAgent(server.name)
                Task { await addAgent.retry(store: store, server: server, job: job) }
            }.id("\(store.hub)/\(name)"))
        case .addServer: AnyView(AddServerView(store: store, addAgent: { openAddAgent($0) }, goOnToAddAgent: addAgentOnNewServer,
                                               newAgent: addAgent.newServerAgent))
        case .app(let group): AnyView(AppsSettings(store: store, only: group).id("\(store.hub)/app/\(group.rawValue)"))
        case .connectKey: AnyView(ConnectAppKeyPage(store: store, model: store.connectSwitch()).id("\(store.hub)/connect-key"))
        default: nil
        }
    }

    /// The page he opens, under its own title and with nothing in it, while a hub that answered before has not
    /// answered this launch and this Mac kept no reading of it. What it holds comes with the hub's answer; a hub
    /// that does not answer says so over it (`FleetNotices`).
    @ViewBuilder private var waitingPage: some View {
        let title: String? = switch store.destination {
        case .activity, .activityFrom: String(l10n: "Tasks")
        case .needs: String(l10n: "Needs you")
        case .agents: String(l10n: "Agents")
        default: nil
        }
        if let title { FleetPage(title) { EmptyView() } } else { Color.clear }
    }

    /// The edit of one sent message, in the composer's place of its own chat. It stays open while another page
    /// shows, with its text and its pending receipt, and shows again in this chat. While nothing has read the
    /// message it changes it where it stands; after that it sends a correction under it (`edit_in_place`).
    ///
    /// **It is the chat's own composer with one line over it** (the owner's yes of 28 October 2026, D-6, the phone's
    /// look): "Correcting your last message" with Cancel at its right, the message's words in the capsule and the round
    /// Send, while the message itself stays whole where it stands in the conversation above. It was a 190-point panel
    /// with a title, a box of its own, a sentence and a "Send correction" capsule. What Send will do — change the
    /// message where it stands, or go under it as a correction — is its hover, as it is the Correct arrow's. A
    /// correction carries no file, so the plus is not on its line (as on the phone). **A key in it waits for his
    /// choice, as in the chat's box** (`KeyHoldBanner`): one that he pastes is not pasted, and one that he types holds
    /// Send, until he saves it as a secret (the message's agent gets the secret's name) or keeps it. Until 22 November
    /// 2026 it sent such words to the agent with no question.
    private func editMessagePanel(_ message: OwnerMessage) -> some View {
        // The phone's words (T-33). The phone corrects only his newest message; this Mac corrects any it sent, so an
        // older one is "your message".
        let newest = store.newestMessage(to: message.chatRecipient)
        let inPlace = store.editsInPlace(message)
        // (its chat's lane, R23: a send of another chat holds nothing here)
        let lane = store.chatScope(for: message.chatRecipient)
        let canSend = store.canWrite(in: lane) && !store.editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && store.editText.count <= 16_000
        // A correction on its way takes Send away, as a message does; one the hub did not confirm is the request
        // line's, with its words and Try again (`pendingBar`).
        let agent = message.chatRecipient.agentLabel
        let key = store.correctionKey
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "pencil").accessibilityHidden(true)
                Text(newest?.request_id == message.request_id ? "Correcting your last message" : "Correcting your message")
                Spacer(minLength: 8)
                Button { store.cancelEdit() } label: {
                    Text("Cancel").foregroundStyle(FleetStyle.text)
                        .padding(.vertical, IconMetrics.reach).contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.vertical, -IconMetrics.reach)
                    .keyboardShortcut(.cancelAction).disabled(store.isSending(in: lane))
                    .accessibilityIdentifier("edit-message-cancel")
            }
            .font(ChatStyle.detail).foregroundStyle(FleetStyle.muted)
            .padding(.horizontal, ComposerCapsule<EmptyView, EmptyView>.inset)
            ComposerCapsule(focus: $correctionFocused) {
                if let held = store.heldKey, held.composer == key {
                    KeyHoldBanner(hold: held.hold, agent: message.chatRecipient) {
                        saveHeldKey(held, text: $store.editText, tell: message.chatRecipient)
                    } goOn: { keepHeldKey(held, text: $store.editText) }
                }
            } line: {
                TextField("Correct your message", text: $store.editText, axis: .vertical)
                    .disabled(store.isSending(in: lane) || store.pending(in: lane) != nil)
                    .focused($correctionFocused)
                    // The correction has the keyboard: the chat's box, which comes after it, does not ask for it then.
                    .onAppear { focusChat = nil }
                    // **A turn after it shows**: the box that goes in the same change took the keyboard away with it.
                    .task {
                        guard !AppFront.holdsKeys else { return }
                        correctionFocused = true
                        // Its words stay whole, with the cursor at their end, as a kept draft's do.
                        ComposerCaret.toEnd(of: store.editText, in: .correction)
                    }
                    .accessibilityIdentifier("edit-message-text")
                    // The chat's keys: Return sends, Shift+Return makes a new line (`ComposerReturn`), Esc is Cancel.
                    .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                        if let kept = ComposerReturn.keeps(press) { return kept }
                        if canSend { sendCorrection(composer: key) }
                        return .handled
                    }
                    .composerField(alone: true)
                    .onChange(of: store.editText) { _, now in heldKeyCheck(now, composer: key) }
                SendSlot(shows: canSend) {
                    Button { sendCorrection(composer: key) } label: { SendMark(agent: message.chatRecipient) }
                        .buttonStyle(FleetIconButtonStyle(filled: true)).keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSend)
                        .help(inPlace ? "Change this message. \(agent) has not read it yet, so nothing is added under it."
                                      : "Send a correction under this message. The first one stays in the history.")
                        .accessibilityLabel(inPlace ? "Change message" : "Send correction")
                        .accessibilityIdentifier("send-correction")
                }
            }
            .keyPasteGuard(store: store, composer: correctionFocused && SecretEntryView.isOffered(by: store) ? key : nil)
            // The question of a key goes with the box, so no other box waits behind it; his "Keep it" goes with the
            // correction (`FleetStore.correctionKey`), and stays while only another page shows.
            .onDisappear {
                keyCheck.cancel()
                if store.heldKey?.composer == key { store.heldKey = nil }
                if store.editingMessage == nil || store.correctionKey != key { keyAllowed.remove(key) }
            }
            // Another correction, in the same place: the question and the choice of the first go.
            .onChange(of: key) { old, _ in
                keyCheck.cancel()
                if store.heldKey?.composer == old { store.heldKey = nil }
                keyAllowed.remove(old)
            }
        }
        .chatColumn().padding(.top, 10).padding(.bottom, FleetSpace.under)
    }

    /// **Needs you**: the requests that wait as one lane of cards, the tasks that only the owner can move in the same
    /// lane, and the request at hand beside it (`NeedsBoard`). The sidebar's row counts the lane's cards, so the page
    /// shows what its row says (D-4).
    private var needsView: some View { NeedsBoard(store: store) }

    /// The chat composer: the owner's message to the agent of this page. The answer of a Needs-you
    /// request has its own composer, `NeedAnswerBox`, on the request itself.
    ///
    /// **One capsule of one line at rest** (the owner's yes of 28 October 2026, D-6): 40 points, the plus at its left
    /// and Send at its right on the line he writes in, and it grows upward with his text to ten lines
    /// (`ComposerCapsule`). It was 120 points at rest — three lines of field, and the plus and Send on a row of their
    /// own — so 80 points of every chat come back to the conversation.
    private func composer() -> some View {
        // **Empty in the frame he sends**, with his bubble (fix round 3, item 11): while the draft is his message on its
        // way the field shows nothing, and what he writes meanwhile is his next draft.
        // **The words of the chat that this box draws**: a key that comes before the box draws another chat (a click on
        // another agent and a key with no draw between them, as a busy Mac gives them) never takes this chat's words
        // into the other chat's draft; it goes into this chat, or into neither, and his next key after the draw goes
        // into the chat that opened. Read at each key, the agent was the other chat's, and the field's words went into
        // its draft. A send waits for the same draw (`drawsOpenChat`).
        let agent = store.chatAgent
        let text: Binding<String> = Binding(get: { store.composerText(for: agent) }, set: { store.setDraft($0, for: agent) })
        // **A send checks the words that it sends**: the paste-a-key guard reads this box's words, and the store sends
        // the open chat's draft, so a Return or a Send that comes before the box draws the chat that a press opened
        // sends nothing (the next one, after the draw, checks and sends that chat's words).
        let drawsOpenChat = { agent == store.chatAgent }      // asked at the press, not at the draw
        let routeAvailable = store.canChat(with: store.chatAgent)
        // Owner feature attachments: the files that the owner picked for this composer.
        let composer = FleetStore.stageKey(agent: store.chatAgent)
        let quotes = store.quotes(for: composer)
        let composed = ChatQuote.compose(quotes, message: text.wrappedValue)
        // counted once: a count walks all of his words, at each key
        let composedCount = composed.count
        // (a file that a message of this box carries already is on its way with it: `filesOnTheirWay`)
        let away = store.filesOnTheirWay(in: composer)
        let files = store.readyFiles(for: composer).filter { !away.contains($0) }
        let filesWaiting = store.filesAreWaiting(for: composer)
        // Its chat's lane (R23): a send of another chat, a card or a task holds nothing here.
        let canSend = store.canWrite(in: store.chatScope(for: store.chatAgent)) && routeAvailable && !filesWaiting
            && composedCount <= 16_000 && (!composed.isEmpty || !files.isEmpty)
        // **The @ list** (owner feature `agent_tags`): open while the box has the keyboard and one caret, after an "@"
        // that he did not close, with rows for its letters (`AgentTags.query`, `rows(for:)`); its keys stand before
        // the box's own, and a Backspace that ends a tag takes it whole (`afterDelete`).
        let words = text.wrappedValue
        let tags = words.contains("@") ? store.agentTags(except: store.chatAgent) : nil
        let caret = Self.tagCaret(tag.caret, in: words)
        let asked = composerFocused && routeAvailable ? caret.flatMap { tags?.query(in: words, caret: $0) } : nil
        let tagged = asked.flatMap { $0.at == tag.closedAt ? nil : $0 }
        let rows = tagged.map { tags?.rows(for: $0.letters) ?? [] } ?? []
        // the one stop at the two ends: ↓ and ↑ move from it (`tag.row` may stand past an end)
        let lighter = min(max(tag.row, 0), max(rows.count - 1, 0))
        let pick: (AgentTags.Row) -> Void = { row in
            guard let tags, let tagged, let caret else { return }
            let edit = tags.pick(row, in: words, at: tagged.at, caret: caret)
            tag.close(at: tagged.at)
            text.wrappedValue = edit.text
            tag.caret = TextSelection(insertionPoint: Self.tagIndex(edit.caret, in: edit.text))
        }
        return ComposerCapsule(focus: $composerFocused) {
            if !rows.isEmpty { AgentTagList(rows: rows, lighter: lighter, hover: { tag.row = $0 }, pick: pick) }
            // Compact quoted reply chips (`ChatQuoteUI`, owner's approval of 2 December 2026).
            QuotedChipsStrip(store: store, composer: composer)
            // What the line needs said stands over it, inside the capsule, which grows upward for it: the files
            // that wait, why this chat takes no message, the guard of a pasted key, and what is wrong with the text.
            StagedFilesStrip(store: store, composer: composer)
            if !routeAvailable {
                Text(store.state?.agents.first(where: { $0.name == store.chatAgent })?.active == false ? "This agent is in setup. Activate it in Runs on before sending work." :
                     store.supportsDirectChat ? "Direct chat is unavailable for this agent. Send a task to Manager." : "This hub needs an update before direct chat is available.")
                    .font(ChatStyle.detail).foregroundStyle(FleetStyle.muted)
            }
            if let held = store.heldKey, held.composer == composer {
                KeyHoldBanner(hold: held.hold, agent: store.chatAgent) { saveHeldKey(held, text: text, tell: store.chatAgent) } goOn: { keepHeldKey(held, text: text) }
            }
            // The number in this Mac's own format, as the phone writes it (T-33, fix round 2).
            if composedCount > 16_000 { Text("Use no more than \(16_000.formatted()) characters.").font(ChatStyle.detail).foregroundStyle(.orange) }
            if let words = store.fileError(for: composer) {
                Text(words).font(ChatStyle.detail).foregroundStyle(.orange).help(store.fileCause(for: composer) ?? "")
            }
        } line: {
            // No key button here (the owner, 24 October 2026): a key goes into the vault from Settings › Secrets,
            // from a request card, or from the paste guard above when one is typed into this box.
            if store.supportsAttachments { AttachFilesButton(store: store, composer: composer) }
            // The placeholder names the agent it writes to, as the pill over the conversation does (D-6, his yes of
            // 28 October 2026 to keeping "Message Atlas").
            TextField("Message \(store.chatAgent.agentLabel)", text: text, selection: Bindable(tag).caret, axis: .vertical)
                .disabled(!routeAvailable)
                .focused($composerFocused)
                .task(id: focusChat) {
                    guard let name = focusChat, name == store.chatAgent else { return }
                    focusChat = nil
                    // Not after a front from outside, until the owner's click (`AppFront`): the page then takes no key.
                    guard !AppFront.holdsKeys else { return }
                    // Not while keys that he typed wait for the field of a card of this chat (`typeIntoBox`): the box
                    // took the keyboard, ended that wait, and his words for the card stood in the box.
                    guard !(ComposerCaret.waitsForCard && cardTakesKeys(name)) else { return }
                    composerFocused = true
                    ComposerCaret.toEnd(of: store.composerText(for: name), in: .box(name))
                }
                .accessibilityIdentifier("manager-message")
                // Return sends, as in every chat; Shift+Return makes a new line (`ComposerReturn`). Command+Return still
                // sends.
                .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                    // Return of a Japanese or Chinese input method's word in the making is the method's own; after a
                    // dead key or with a Korean or Vietnamese syllable it is the box's (`ComposerReturn.making(of:)`)
                    if let kept = ComposerReturn.keeps(press) { return kept }
                    // While the @ list is open (`rows` is empty while it is closed), its own Return (below, so asked
                    // first) picks a row. A Return that comes here then came after text in the making, which `keeps`
                    // wrote as he typed it: it sends none of the half-written words (`AgentTagListTests`).
                    guard rows.isEmpty else { return .handled }
                    guard canSend, drawsOpenChat() else { return .handled }
                    sendChat(text.wrappedValue, composer: composer)
                    return .handled
                }
                // **↑ in an empty box corrects his newest message of this chat**, as in a chat app (the owner's "Build
                // ideas 1–5" of 16 November 2026): the correction's line takes the box's place, as its Correct does.
                .onKeyPress(keys: [.upArrow], phases: .down) { press in
                    // Not while a message is on its way, which is not in the reading yet, nor over another correction.
                    guard press.modifiers.isDisjoint(with: [.shift, .control, .option, .command]), text.wrappedValue.isEmpty, quotes.isEmpty,
                          !store.isSending(in: store.chatScope(for: store.chatAgent)),
                          store.pending(in: store.chatScope(for: store.chatAgent)) == nil, store.editingMessage == nil,
                          let newest = store.newestMessage(to: store.chatAgent), store.canEdit(newest) else { return .ignored }
                    store.beginEdit(newest)
                    return .handled
                }
                // While the @ list is open, and no input method has text in the making: ↓ and ↑ move its lighter row
                // and stop at its ends, Return and Tab pick it, and Esc closes it and does nothing else; Shift+Return
                // still makes a new line. **After the box's own
                // keys in this chain, so before them in a press**: SwiftUI asks the last handler of a view first.
                .onKeyPress(keys: [.downArrow, .upArrow, .return, .tab, .escape], phases: .down) { press in
                    // the keys of an input method's text in the making are the method's: its candidates, its Esc
                    guard let tagged, !rows.isEmpty, !Self.composing else { return .ignored }
                    switch press.key {
                    case .downArrow, .upArrow:
                        guard press.modifiers.isDisjoint(with: [.shift, .control, .option, .command]) else { return .ignored }
                        tag.row = press.key == .downArrow ? lighter + 1 : lighter - 1
                    case .return, .tab:
                        guard !press.modifiers.contains(.shift) else { return .ignored }
                        pick(rows[lighter])
                    case .escape: tag.close(at: tagged.at)
                    default: return .ignored
                    }
                    return .handled
                }
                .composerField(alone: !store.supportsAttachments)
                .onChange(of: text.wrappedValue) { _, now in heldKeyCheck(ChatQuote.ownerTypedText(quotes, message: now), composer: composer) }
                .onChange(of: quotes) { _, now in heldKeyCheck(ChatQuote.ownerTypedText(now, message: text.wrappedValue), composer: composer) }
                .onChange(of: store.quoteFocusComposer) { _, target in
                    if target == composer { composerFocused = true; store.quoteFocusComposer = nil }
                }
                // One Backspace that takes a tag's last character, or the space after it, takes the whole tag
                // (`AgentTags.afterDelete`); a closed list's "@" that goes, or a new "@", opens the list again.
                .onChange(of: text.wrappedValue) { old, now in
                    // the caret after the delete says which of two spaces went (`afterDelete(caret:)`)
                    if composerFocused, now.utf8.count < old.utf8.count,
                       let edit = tags?.afterDelete(old: old, new: now, caret: Self.tagCaret(tag.caret, in: now)) {
                        text.wrappedValue = edit.text
                        tag.caret = TextSelection(insertionPoint: Self.tagIndex(edit.caret, in: edit.text))
                    }
                    tag.wrote(old, now)
                }
                // the row whose label his letters are, else the first (`AgentTags.start`)
                .onChange(of: rows.map(\.agent) + [tagged?.letters ?? ""]) {
                    tag.row = tagged.flatMap { tags?.start(for: $0.letters, in: rows) } ?? 0
                }
                // the look for a key in the other chat's words is of no use here (`heldKeyCheck`)
                .onChange(of: store.chatAgent) { tag.reset(); keyCheck.cancel() }
                .onDisappear { keyCheck.cancel() }
            // No "Connection required" here (D-2, 28 October 2026): the notice over the page is the one sign of an
            // outage, and Send shows only while it can send.
            SendSlot(shows: canSend) {
                Button { if drawsOpenChat() { sendChat(text.wrappedValue, composer: composer) } } label: {
                    // A message on its way takes Send away with the words he sent: "Thinking" under his message says
                    // that it went, and Send comes back with the next words.
                    SendMark(agent: store.chatAgent)
                }.buttonStyle(FleetIconButtonStyle(filled: true)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canSend)
                    .help("Send this message to \(store.chatAgent.agentLabel)")
                    .accessibilityLabel("Send message")
                    .accessibilityIdentifier("send-goal")
            }
            // **Another chat's Send stands in the frame he opens it** (the owner's decision A1, 6 December 2026): its fade
            // is for the words that he types, and a draft that the other chat kept showed it over 0.15 s.
            .transaction(value: store.chatAgent) { cut in
                cut.animation = nil
                cut.disablesAnimations = true
            }
        }
            // The clipboard reaches the composer that has the cursor: the chat can show a request's answer box too
            // (D-7), which takes a pasted picture while the owner writes in it, as on Needs you.
            .pasteAttachments(store: store, composer: composerFocused ? composer : nil)
            .keyPasteGuard(store: store, composer: composerFocused && SecretEntryView.isOffered(by: store) ? composer : nil)
            // while he writes, the agent's avatar watches the box (`AvatarGaze`)
            .background(AvatarGazeSpot(agent: store.chatAgent, watching: composerFocused))
            // A file dropped on the composer is picked, as one chosen with the plus.
            .stageDroppedFiles(store: store, composer: composer)
            .chatColumn().padding(.top, 10).padding(.bottom, FleetSpace.under)
    }

    /// The caret of the box's selection in Unicode scalars, as `AgentTags` counts: nil for a selection of words, where
    /// the @ list stays closed; the end of the words where the box gave none yet (a kept draft's caret is at its end).
    private static func tagCaret(_ selection: TextSelection?, in text: String) -> Int? {
        guard let selection else { return text.unicodeScalars.count }
        guard case .selection(let range) = selection.indices, range.isEmpty else { return nil }
        return text.unicodeScalars.distance(from: text.startIndex, to: min(range.lowerBound, text.endIndex))
    }

    /// **An input method has text in the making in the field that has the keys** (marked text: Pinyin, Korean, an
    /// accent's dead key): its Return, Esc and arrows are the method's, as on Needs you (`PageKeys.leavesField`).
    private static var composing: Bool {
        (NSApp.windows.first { $0.identifier?.rawValue == SetupChannel.fleetWindow }?.firstResponder as? NSTextView)?
            .hasMarkedText() == true
    }

    /// The place in `text` of a caret in Unicode scalars.
    private static func tagIndex(_ caret: Int, in text: String) -> String.Index {
        text.unicodeScalars.index(text.startIndex, offsetBy: min(max(caret, 0), text.unicodeScalars.count))
    }

    // MARK: the guard of a key in the chat's text

    /// Sends the chat's message, unless it holds what looks like a key that the owner did not choose to keep.
    private func sendChat(_ text: String, composer: String) {
        let typed = ChatQuote.ownerTypedText(store.quotes(for: composer), message: text)
        if SecretEntryView.isOffered(by: store) && !keyAllowed.contains(composer) && KeyInText.contains(typed) {
            store.heldKey = HeldKey(composer: composer, hold: .text)
            return
        }
        // its avatar reads his message, then thinks (`AvatarGaze`)
        AvatarGaze.sent(to: store.chatAgent)
        Task { await store.send() }
    }

    /// Sends the open correction, unless its words hold what looks like a key that the owner did not choose to keep.
    /// **The press decides, once**: the words that it checked are the words that go (`FleetStore.sendEdit`).
    private func sendCorrection(composer: String) {
        let words = store.editText
        if SecretEntryView.isOffered(by: store) && !keyAllowed.contains(composer) && KeyInText.contains(words) {
            store.heldKey = HeldKey(composer: composer, hold: .text)
            return
        }
        Task { await store.sendEdit(words) }
    }

    /// A text that holds a key, however it came in, gets the question once; a text without one ends it. **The look runs
    /// 150 ms after his last key, off the main thread** (`KeyCheckBox`): a key no longer waits for a search of his whole
    /// draft. A send still looks at the words that it sends at once (`sendChat`, `sendCorrection`), so no key goes before
    /// the question. Empty words, words with a key that he chose to keep, and words under the question are judged at
    /// once, as before: the key that he kept stops being his choice the moment it leaves them, and the question goes.
    private func heldKeyCheck(_ text: String, composer: String) {
        keyCheck.cancel()
        guard SecretEntryView.isOffered(by: store) else { return }
        if text.isEmpty || keyAllowed.contains(composer) || store.heldKey == HeldKey(composer: composer, hold: .text) {
            keyChecked(!text.isEmpty && KeyInText.contains(text), composer: composer)
            return
        }
        keyCheck.task = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let found = await Task.detached(priority: .userInitiated) { KeyInText.contains(text) }.value
            guard !Task.isCancelled, SecretEntryView.isOffered(by: store) else { return }
            keyChecked(found, composer: composer)
        }
    }

    /// The question of a key after a look at the words: asked once while they hold one, ended when they hold none.
    private func keyChecked(_ found: Bool, composer: String) {
        if !found {
            keyAllowed.remove(composer)
            if store.heldKey == HeldKey(composer: composer, hold: .text) { store.heldKey = nil }
        } else if !keyAllowed.contains(composer) && store.heldKey == nil {
            store.heldKey = HeldKey(composer: composer, hold: .text)
        }
    }

    /// "Save it as a secret": the key goes into the secure form and out of the message, and `tell` (the agent of the
    /// chat, or of the message that he corrects) gets the secret's name. A paste reads the clipboard again now; a text
    /// gives up the part that looks like a key.
    private func saveHeldKey(_ held: HeldKey, text: Binding<String>, tell: String) {
        store.heldKey = nil
        var key: String?
        if held.hold == .paste { key = KeyCut.onClipboard() }
        else if let cut = KeyCut.split(text.wrappedValue) { text.wrappedValue = cut.rest; key = cut.key }
        store.secretForm = SecretPreset(tell: tell, key: key, kept: SecretValueKept())
    }

    /// "Paste it anyway" or "Keep it": the owner's choice, and no second question while the key is in the message.
    private func keepHeldKey(_ held: HeldKey, text: Binding<String>) {
        store.heldKey = nil
        keyAllowed.insert(held.composer)
        if held.hold == .paste, let pasted = NSPasteboard.general.string(forType: .string) {
            text.wrappedValue += pasted
        }
    }

    /// The window's request line (`PendingBar`).
    private var pendingBar: some View { PendingBar(store: store) }

    /// The request line stands for a write that waits, **unless its own row on this page says it** (fix round 3c, the
    /// lead's call): an unanswered save of Runs on said so in its row with Try again, and here a second time with a
    /// second Try again.
    private var pendingBarShows: Bool {
        guard let pending = store.stalledRequest else { return false }
        guard let row = store.pendingInItsRow, row.id == pending.requestID else { return true }
        return store.destination.agentName != row.agent || store.destination.agentTab != row.tab
    }

}

/// **A write the hub did not confirm, in the phone's words** (review B7): "Not sent", and why — the hub's own words
/// after it, "Not sent: Atlas is in setup.", or "Your hub did not confirm it. Sending it again does not send it twice."
/// — with no request number (D-2 cut it on the phone). It said "Receipt not confirmed" or "Request refused" over a
/// longer sentence of the Mac's own, and the request's id under its buttons. The window draws it under its page, and
/// a task's card over its guidance box (`TaskDetail`), because the card's dim covers the window's.
struct PendingBar: View {
    @Bindable var store: FleetStore

    var body: some View {
        // the oldest request of a lane that no send holds, whatever another lane sends meanwhile (R23)
        if let pending = store.stalledRequest {
            VStack(alignment: .leading, spacing: 8) {
                Text(pending.refusal == nil ? String(l10n: "Not sent") : Self.notSent(pending))
                    .font(FormMetrics.detailTitle).foregroundStyle(.orange).textSelection(.enabled)
                if pending.refusal == nil {
                    Text("Your hub did not confirm it. Sending it again does not send it twice.").font(FormMetrics.detail)
                }
                if pending.hub != store.hub || pending.database != store.state?.db {
                    Text("It belongs to another hub, so it is not sent again.")
                        .font(FormMetrics.detail).foregroundStyle(.orange)
                }
                Text(pending.name(hub: store.hub, state: store.state, schedules: (store.reading("triggers.list") as TriggerList?)?.triggers ?? []))
                    .font(FormMetrics.detail).lineLimit(3).textSelection(.enabled)
                if !pending.attachments.isEmpty {
                    StagedFilesStrip(store: store, composer: FleetStore.stageKey(of: pending), sending: pending.attachments)
                }
                // **Each button only while it can act** (fix round 2, item 51), never grey: Refresh always can — a press
                // during a read loses nothing, the store reads once more after it (`refresh`) — and the bar stands only
                // while nothing of its lane is on its way, so Discard always can too; Try again needs a hub that answers
                // now. Both act on this request, the one that the bar shows.
                HStack(spacing: 8) {
                    Button("Refresh receipt") { Task { await store.refresh() } }
                    if pending.refusal != nil {
                        Button("Discard") { store.discard(pending) }
                    } else if store.canRetry(pending) {
                        Button("Try again") { Task { await store.retry(pending) } }
                    }
                }.buttonStyle(FleetOutlineButtonStyle())
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(FleetStyle.surface)
        }
    }

    /// "Not sent: Atlas is in setup." — the hub's own words of a refusal as a sentence after "Not sent:", without its
    /// status ("Hub refused the request (409): …"), as the phone says it.
    private static func notSent(_ pending: PendingRequest) -> String {
        let words = (pending.refusedByHub?.words ?? pending.refusal ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = words.last else { return String(l10n: "Not sent") }
        let sentence = words.prefix(1).uppercased() + words.dropFirst() + (".!?".contains(last) ? "" : ".")
        return String(l10n: "Not sent: \(sentence)")
    }
}

/// What the app says over the page, and what the owner can do about each of them. A message with nothing to press
/// was the owner's complaint of 19 October 2026, so every one of these carries its action: Try again and Settings
/// for a hub this Mac cannot reach, Refresh for a reading that has gone old, the manager's own page for what the
/// hub says about its session, and Report a problem for a write this Mac could not make. Everything else that is
/// not as usual has its own place — the Settings dot, the agent's row, the Activity count — and makes no strip
/// here.
struct FleetNotices: View {
    @Bindable var store: FleetStore
    @Environment(\.openWindow) private var openWindow

    var body: some View { notices.environment(\.noticeReading, reading) }

    /// The page under the notices stands in the column of prose: an agent's chat (not its setup, which is a page).
    private var reading: Bool {
        switch store.destination {
        case .agent(let name):
            // "Setting up" of an agent being added stands while a reading is old, as `startingAgent` keeps it.
            !store.setupShows(name) && !(store.isAdding(name) && !store.isFresh)
                && !AgentSetupFlow.chatStarts(store.state?.agents.first { $0.name == name },
                                              serverTime: store.state?.time ?? 0, fresh: store.isFresh)
        default: false
        }
    }

    /// The page under the notices is the manager's own setup (`AgentSetupWizard`, at its chat's place or in its
    /// Settings) or its sign-in (`SignInWizard`), which already say that it is not signed in (`ManagerSession.bandShows`).
    private var managerSetupUnder: Bool {
        guard let manager = store.state?.agents.first(where: { $0.role == "manager" })?.name else { return false }
        switch store.destination {
        case .signIn(let name, _): return name == manager
        case .agent(let name), .agentDetail(let name, .settings), .agentDetail(let name, .chat):
            return name == manager && store.setupShows(manager)
        default: return false
        }
    }

    /// **Try again and Refresh can always be pressed** (T-14): they went grey for each read of the fleet's own
    /// three-second clock, and a press during a read loses nothing — the store reads once more after it (`refresh`).
    ///
    /// **One notice at a time, in the band over the page** (fix round 2, item 2): it pushed the whole page 46 pt down
    /// when a slow read made the reading old at 1.0 s, and back up when the read answered at 1.7 s. It stands now in
    /// the empty band where the window's own buttons are, as tall as that band, so nothing under it moves when it comes
    /// or goes, and it covers no control and no word of the page. One cause, one notice: a hub that does not answer or
    /// refuses has its own notice, and "This reading of your fleet is old" is only for a read that is slow, never for
    /// reads that fail (they said one outage twice in six seconds).
    @ViewBuilder private var notices: some View {
        // **No notice about a hub that this Mac never had** (the onboarding test of 13 November 2026): Settings opens
        // before there is a fleet, and its window said "This Mac cannot find your hub at fleet.invalid:8765" to a new
        // customer, about the address that stands for no hub (`FleetStore.quietAboutNoHub`).
        if let error = store.connectionError, !store.quietAboutNoHub {
            // **One way on** (T-35): Try again. Settings › System status, where the hub's address opens by itself
            // while the hub does not answer, is in the sidebar as always; a second button beside it made two ways on.
            BandNotice(error, symbol: "antenna.radiowaves.left.and.right.slash") {
                Button("Try again") { Task { await store.refresh() } }
                    .buttonStyle(FleetOutlineButtonStyle())
            }.accessibilityIdentifier("notice-connection")
        } else if store.staleNoticeShows {
            BandNotice(String(l10n: "This reading of your fleet is old. Refresh it before you send."), symbol: "clock.arrow.circlepath") {
                Button("Refresh") { Task { await store.refresh() } }
                    .buttonStyle(FleetOutlineButtonStyle())
            }.accessibilityIdentifier("notice-stale")
            // Once it stood, it stays until a read answers or the hub's own notice takes its place: the store keeps that
            // (`staleNoticeStood`, `FleetStore.readFailed`), and nothing here writes it as it draws.
        } else if let error = store.storageError {
            // The system's own words are on hover (T-35), and in the problem report.
            BandNotice(error, symbol: "externaldrive.badge.exclamationmark", color: .red) {
                Button("Report a problem") { openWindow(id: FounderizerApp.reportWindow) }
                    .buttonStyle(FleetOutlineButtonStyle())
            }.help(store.storageCause ?? "").accessibilityIdentifier("notice-storage")
        } else if let warning = store.state?.manager_flag, !warning.isEmpty, store.isFresh,
                  ManagerSession.bandShows(kind: store.state?.manager_warning?.kind, overItsSetup: managerSetupUnder) {
            let manager = store.state?.agents.first { $0.role == "manager" }?.name
            let flag = store.state?.manager_warning
            BandNotice(ManagerSession.bandWords(warning)) {
                // A session that is not running has one button, Report a problem, with the problem already in the
                // report's box (the owner's choice of 16 November 2026, `ManagerSession`): its helper starts it
                // again by itself, so a start or its page could not help. Its other warnings — a usage limit, a
                // question on its screen, a silence, a switch that has not finished, a server that went silent —
                // keep the page, which is where its session is opened: the machine, the provider and Screen Sharing.
                if ManagerSession.reports(flag) {
                    Button("Report a problem") {
                        store.reportAsk = ReportAsk(text: ManagerSession.reportText(
                            since: flag?.since, now: store.state?.time ?? Date().timeIntervalSince1970), byAgent: false)
                        openWindow(id: FounderizerApp.reportWindow)
                    }.buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("notice-manager-report")
                } else if let manager {
                    Button("Open \(manager.agentLabel)") { store.destination = .agentDetail(manager, .settings) }
                        .buttonStyle(FleetOutlineButtonStyle())
                }
            }.accessibilityIdentifier("notice-manager")
        }
    }
}

/// **A notice in the band over the page**: the icon, its words on one line or two (all of them on hover) and its one
/// way on, on the notice's tint the whole width with a hairline under it, as tall as the band the window's buttons
/// stand in (`FleetSpace.lights`), so it covers nothing of the page and moves nothing when it comes or goes. Its words
/// and its action stand in the page's own column, and over a conversation or a task thread in the narrower one of prose
/// (`noticeReading`): the owner, 25 October 2026, on a strip over an agent's chat whose words and button stood wider
/// than the chat under them: "it is not aligned!"
private struct BandNotice<Actions: View>: View {
    private let text: String
    private let symbol: String
    private let color: Color
    private let actions: Actions
    @Environment(\.noticeReading) private var reading
    @Environment(\.noticeInset) private var inset
    /// The band's width, for its words' clearance of the window's buttons.
    @State private var width: CGFloat = 0

    init(_ text: String, symbol: String = "exclamationmark.triangle.fill", color: Color = .orange,
         @ViewBuilder actions: () -> Actions) {
        self.text = text; self.symbol = symbol; self.color = color; self.actions = actions()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(IconMetrics.symbol(12.5)).foregroundStyle(color).accessibilityHidden(true)
            // **Two lines in the band before any word is cut** (fix round 3, item 2): at 960 the chat's column cut it to
            // "Your hub did not answer. Che…"; where the main view is narrow its words go on to a second line.
            Text(text).font(FormMetrics.text).foregroundStyle(FleetStyle.text).lineLimit(2).truncationMode(.tail)
                .help(text)
            Spacer(minLength: 12)
            HStack(spacing: FleetSpace.actions) { actions }
        }
        .padding(.leading, clearance)
        .frame(height: FleetSpace.lights)
        .fleetColumn(reading: reading)
        .background(color.opacity(0.1))
        .overlay(alignment: .bottom) { Rule() }
        .accessibilityElement(children: .contain)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    /// How far the words move right to clear the window's buttons (`noticeInset`): what the column leaves at its left,
    /// short of the inset. Nothing on a window wide enough, where the words stand in the page's own column.
    private var clearance: CGFloat {
        guard inset > 0, width > 0 else { return 0 }
        let column = reading ? FleetStyle.readingWidth : FleetStyle.pageWidth
        let left = width >= column + 2 * FleetSpace.margin ? (width - column) / 2 : FleetSpace.margin
        return max(0, inset - left)
    }
}

extension EnvironmentValues {
    /// Where the window's buttons end, which the words of a notice clear while its tint runs the whole width: in a
    /// wizard that fills the window, where the band begins at the window's left edge.
    @Entry var noticeInset: CGFloat = 0
}

extension View {
    /// **The notices belong over the page, never over a column of rows.** The two pages that draw a sidebar of
    /// their own — an agent's details and Settings — put them at the top of the section that is open, so the
    /// strip begins where the page's own words begin (the owner, 21 October 2026: "warning should be aligned, so
    /// only do the bar on the main view, not on the sidebars"). Every other page gets them from the window.
    func pageNotices(_ store: FleetStore) -> some View {
        // In the band over the page's own column, where nothing of the page stands, so the page does not move.
        padding(.top, FleetSpace.lights).overlay(alignment: .top) { FleetNotices(store: store) }
    }
}

/// **The round Send of a composer shows only while it can send** (the owner, 26 October 2026: "dont show the send
/// button if it's not clickable"). It was a grey circle in every chat with an empty field, and then a grey "…" for the
/// moment a message was on its way, with the field already empty (53–153 ms, the panel of 28 October): from the press
/// the slot is empty until there are words to send again. It stands in a slot of its own size, so the field beside it
/// never moves when it comes and goes. **It fades in over 0.15 s, and goes in the frame the field empties** (fix round
/// 2): its fade out drew a dim, disabled disc beside the empty field for 0.1 s after every send. One size in every
/// composer — a chat, a Needs-you answer and a task's guidance — the 28 points of an icon button (`IconMetrics.side`).
struct SendSlot<Content: View>: View {
    let shows: Bool
    let content: Content

    init(shows: Bool, @ViewBuilder content: () -> Content) {
        self.shows = shows; self.content = content()
    }

    var body: some View {
        ZStack { if shows { content.transition(.asymmetric(insertion: .opacity, removal: .identity)) } }
            .frame(width: IconMetrics.side, height: IconMetrics.side)
            .animation(.easeOut(duration: 0.15), value: shows)
    }
}

/// The face of the round Send: an arrow on a filled circle.
///
/// **In a chat the circle wears the colour of the agent it writes to** (the owner's yes of 28 October 2026, D-6):
/// Manager's lime, Nova's blue, Mia's coral, in its glyph's own colour (`AgentTint`). It shows only while it can send
/// (`SendSlot`), so the colour is the sign that it is ready. **Every other Send — a Needs-you answer, a task's guidance
/// — is the violet of what he presses** (D-8 item 1, fix round 2): there the Send took the colour of the agent that
/// asked, so one control had two looks, and the phone's was violet.
struct SendMark: View {
    /// The agent a chat's message goes to; nil for every other composer.
    var agent: String?
    @Environment(\.glyphTeam) private var team

    var body: some View {
        let tint = agent.map { AgentTint(agent: $0, team: team) }
        Image(systemName: "arrow.up")
            .font(IconMetrics.symbol(13, weight: .semibold)).foregroundStyle(tint?.ink ?? Color.white)
            .frame(width: IconMetrics.side, height: IconMetrics.side)
            .background(tint?.fill ?? FleetStyle.accent, in: Circle())
    }
}

/// **The state of the chat's box's @ list** (`FleetView.composer()`): the box's selection, the lighter row and the "@"
/// whose list he closed. Only the composer reads it, so a caret that moves draws the composer and nothing else.
@Observable @MainActor final class ComposerTag {
    var caret: TextSelection?
    var row = 0
    private(set) var closedAt: Int?

    /// The list of the "@" at `at` closes, with Esc or with a pick: it stays closed for that "@".
    func close(at: Int) { closedAt = at }

    /// His words went from `old` to `now`: a closed list's "@" that went, or a new "@", opens the list again.
    func wrote(_ old: String, _ now: String) {
        guard let closed = closedAt else { return }
        if Self.reopens(closedAt: closed, old: old, now: now) { closedAt = nil }
    }

    /// **The list that he closed may open again**: its "@", the Unicode scalar at `closed`, is not in `now` any more, or
    /// `now` has more "@" than `old`. One walk of his words, with no copy of them, at each key.
    private static func reopens(closedAt closed: Int, old: String, now: String) -> Bool {
        var there: Unicode.Scalar? = nil, more = 0, index = 0
        for scalar in now.unicodeScalars {
            if index == closed { there = scalar }
            if scalar == "@" { more += 1 }
            index += 1
        }
        if there != "@" { return true }
        for scalar in old.unicodeScalars where scalar == "@" { more -= 1 }
        return more > 0
    }

    /// The box draws another chat: nothing of this chat's list stays.
    func reset() { caret = nil; closedAt = nil; row = 0 }
}

/// **What the window draws, in its one order** (`FleetView.body`): the background alone while the launch's first read is
/// on its way; the first run; the welcome page in front of an unfinished setup; a wizard that fills the window; else the
/// sidebar with a page. It was a chain of questions in `body`, and the same chain, written the other way round, where
/// the window asks whether a chat's box shows (`lineAgent`): the two could say different things.
enum ShellMode: Equatable {
    case launching, firstRun, welcome, wizard, main

    static func of(launched: Bool, hasState: Bool, firstRun: Bool, welcome: Bool, fills: Bool) -> ShellMode {
        if !launched && !hasState { return .launching }
        if firstRun { return .firstRun }
        if welcome { return .welcome }
        return fills ? .wizard : .main
    }
}

/// **What stands at an agent's chat place, in its one order** (`FleetView.chatPlace`): its setup while it is not active
/// or signed out; else its detail page, for an agent that has no chat; else "Setting up" while its session starts; else
/// its chat, the one place with the box under it and the panel beside it.
enum ChatPlace: Equatable {
    case setup, account, starting, chat

    static func of(setup: Bool, account: Bool, starting: Bool) -> ChatPlace {
        setup ? .setup : account ? .account : starting ? .starting : .chat
    }
}

/// Whose Esc is on the page of a wizard that fills the window: Back's where the page shows its Back, and ×'s on a
/// first page with none.
struct WizardEsc: Equatable {
    /// The page shows its Back (`SetupBackShows`).
    var back = false
    /// The page is its wizard's first (`SetupFirstPage`).
    var first = false
    /// Esc closes the wizard.
    var closes: Bool { first && !back }
}

/// The hub and the fleet that the store reads, for what goes with them.
struct FleetKey: Equatable {
    let hub: URL
    let database: String?

    /// Another hub, or another fleet on the same hub; a hub's first answer is the same fleet.
    func isAnotherFleet(than before: FleetKey) -> Bool {
        if hub != before.hub { return true }
        guard let was = before.database, let database else { return false }
        return was != database
    }
}

/// **The waits after which the chat's box takes the keyboard back** (`FleetView`): a moment after the window came to
/// the front, and a moment after a correction's line went. One wait for each cause: a second one of a cause ends the
/// first, where each was a task that nothing held and several ran to their ends side by side.
@MainActor final class BoxFocusWaits {
    enum Cause: Hashable { case windowCame, correctionEnded }
    private var waits: [Cause: Task<Void, Never>] = [:]

    /// `ask` runs after `time`, unless another wait of `cause` began meanwhile.
    func after(_ time: Duration, _ cause: Cause, _ ask: @escaping @MainActor () -> Void) {
        waits[cause]?.cancel()
        waits[cause] = Task { @MainActor in
            do { try await Task.sleep(for: time) } catch { return }
            ask()
        }
    }
}

/// **The agent whose chat's box takes the keyboard as it draws** (`FleetView.focusChat`). Only the composer reads it, so
/// a chat that opens, which sets it, and its box, which takes it back, draw the composer and not the window.
@Observable @MainActor final class BoxFocus {
    var agent: String?
}

/// **The look for a key in the words that he types, as it runs** (`FleetView.heldKeyCheck`): a box that SwiftUI does not
/// observe, so a new look draws nothing. Each key ends the look of the key before it.
@MainActor private final class KeyCheckBox {
    var task: Task<Void, Never>?

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// **A key draws the composer alone** (the owner, 26 November 2026, of typing and switching chats while the fleet's
/// readings come in): the composer's words and all that it works out from them are read in this view's body, so his
/// draft is no part of what the window's body reads, and a key no longer draws the sidebar's rows, the chat's panel
/// and the page beside it again. The composer is the window's own (`FleetView.composer()`), with its state and its focus.
private struct ComposerScope<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

/// **The chat's composer: one capsule of one line at rest** (the owner's yes of 28 October 2026, D-6, after Grok Bot's
/// 38-point capsule and the composer of his other product): 40 points high, the 28-point plus and Send at the two ends of the line
/// he writes in, 6 points inside its edge, and the field between them. It **grows upward** with his text to ten lines
/// and then scrolls (`.growingField`), the plus and Send staying on the last line; what the line needs said — the files
/// that wait, why the chat takes no message, a refusal — stands over it inside the capsule. Its corners are half its
/// height at rest, so one line is a capsule and more lines are a box with the same round ends.
struct ComposerCapsule<Above: View, Line: View>: View {
    /// Between the capsule's edge and the 28-point controls of its line.
    static var inset: CGFloat { 6 }
    /// Its height at rest: the line's controls and the inset over and under them.
    static var rest: CGFloat { IconMetrics.side + 2 * inset }
    private let above: Above
    private let line: Line
    /// The cursor of its field: **a click anywhere on the capsule puts the cursor in it** (T-21, fix round), as a one-line
    /// field's whole box does. Only the line of words took the click, 17 of a guidance box's 40 points.
    private let focus: FocusState<Bool>.Binding?
    @Environment(\.colorSchemeContrast) private var contrast

    init(focus: FocusState<Bool>.Binding? = nil, @ViewBuilder above: () -> Above, @ViewBuilder line: () -> Line) {
        self.focus = focus; self.above = above(); self.line = line()
    }

    var body: some View {
        // The circular style: a hairline on the continuous one draws short stray lines at a capsule's ends.
        let shape = RoundedRectangle(cornerRadius: Self.rest / 2, style: .circular)
        VStack(alignment: .leading, spacing: 8) {
            Group(subviews: above) { parts in
                if !parts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) { ForEach(parts) { $0 } }
                        .padding(.horizontal, 8).padding(.top, 6)
                }
            }
            HStack(alignment: .bottom, spacing: 8) { line }
        }
        .padding(Self.inset)
        .background(FleetStyle.composer, in: shape)
        // **The edge of a field, 3:1 on what it stands on** (fix round 2), as every field's (`fleetField`): it read 1.75:1.
        .overlay(shape.strokeBorder(FleetStyle.hairline(0.32), lineWidth: FleetStyle.edgeWidth(contrast)))
        // The plus, Send and the field itself take their own clicks first; the rest of the capsule gives the cursor.
        .contentShape(shape)
        .onTapGesture { focus?.wrappedValue = true }
    }
}

/// **A kept draft is not selected when the chat's box takes the keyboard**: AppKit selects all of a field's words as it
/// takes the keyboard from the code, so the next key would replace the draft. The cursor goes to the draft's end, as in
/// a chat app. The field editor of the app's main window is the box's when it holds the draft's words: up to 25 waits
/// of 20 ms for it, and nothing when no draft waits or the words changed first. **A wait is a task of its own**: the box
/// is drawn again as its page opens, and that ended a `.task` of the box.
///
/// **The keys typed during a wait wait with it** (`hold`, from `AgentKeys`): the key that gave the box the keyboard
/// when no field had it, and every key after it but ⌘1–9, ⌥⌘↑↓ and ⌥⇧↓. When the wait ends they go again, in their order and
/// before any later key, to what has the keys then (`send`): so an accent, an input method, Delete, Return, ⌘Return
/// and ⌘V act in the box as they would have, and none of them acts on a draft that is still selected. A wait that does
/// not find the box sends them on only to a field that has the cursor then; with no field they end with the wait, and
/// no key of his words presses anything on the page. A wait for another field (another chat opened during it) takes
/// them on. **Known limits, each in a wait of 20 ms to 500 ms**: keys that go again after the app left the front, or
/// while a hold of a front from outside began (`AppFront`), are lost.
///
/// The wait itself is one value (`CaretWait`), and this is its hand on AppKit: the poll for the field's editor, and
/// the keys that go again.
@MainActor
private enum ComposerCaret {
    typealias Field = CaretWait<NSEvent>.Field

    /// The running wait and its keys (`CaretWait`).
    private static var state = CaretWait<NSEvent>()
    /// The poll of the running wait: a new wait ends it.
    private static var poll: Task<Void, Never>?
    /// The held keys that a wait sent again: the watch passes each of them on, once (`ResentKeys`).
    private static var resent = ResentKeys()

    /// A wait runs: the next key joins its keys, wherever the cursor is.
    static var waits: Bool { state.field != nil }
    /// The running wait is for the Needs clarification field of a card (`FleetView.typeIntoBox`).
    static var waitsForCard: Bool { if case .clarify = state.field { true } else { false } }

    /// The app's main window, whose field editor a wait looks for.
    static var fleetWindow: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == SetupChannel.fleetWindow } }

    /// A field of the window has the cursor, or a control has the keys (Full Keyboard Access): typed keys are theirs.
    static func keysTaken(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if let text = responder as? NSTextView { return text.isEditable }
        return responder is NSControl
    }

    /// A key that comes while a wait runs waits with it. False while none runs: the key is the page's.
    static func hold(_ event: NSEvent) -> Bool { state.join(event) }

    /// A held key that a wait sent again: it goes on to what has the keys now.
    static func isResent(_ event: NSEvent) -> Bool { resent.take(event.timestamp) }

    /// The wait for `field`, whose words are `draft`, begins, with the key that began it (`key`), unless a wait for
    /// that field runs already, which the key then joins.
    static func toEnd(of draft: String, in field: Field, with key: NSEvent? = nil, tries: Int = 25) {
        // A wait for another field ends, and its keys wait on for this one: sent now, the field that takes the
        // keyboard has its words selected, and they would replace them. Not its Return: it would send them to
        // another chat.
        guard let wait = state.begin(field, draft: draft, with: key, isReturn: { [.carriageReturn, .enter].contains($0.specialKey) })
        else { return }
        poll?.cancel()
        poll = Task {
            for _ in 0..<tries {
                guard state.runs(wait) else { return }
                if let editor = fleetWindow?.firstResponder as? NSTextView, editor.isFieldEditor, editor.string == draft {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    send(state.end(wait))
                    return
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
            // **The field did not come: the keys go on only to a field that has the cursor**, his words to where he
            // writes. With no field they end here: sent on to the page, a Return, an Esc or ⌘Return of his words
            // pressed what the page gives those keys (on Needs you, an option's digit and its Return answer a request).
            let keys = state.end(wait)
            if let window = fleetWindow, keysTaken(in: window) { send(keys) }
        }
    }

    /// The keys of a wait that ended go again, first in the queue and in their order.
    private static func send(_ keys: [NSEvent]) {
        resent.sent(keys.map(\.timestamp), now: ProcessInfo.processInfo.systemUptime)
        for key in keys.reversed() { NSApp.postEvent(key, atStart: true) }
    }
}

/// **The wait of typed keys for the field that takes the keyboard, in one value** (`ComposerCaret`): none, or the wait
/// for one field with its number and the keys that wait with it. It was three values (the keys, the wait, the keys sent
/// again): keys could be held with no wait that would ever send them, and a wait was known by a name in words, so a
/// card's field and a chat's box of one name were one field.
struct CaretWait<Key> {
    /// The field that a wait is for: an agent's box, the correction's line, or the Needs clarification field of the
    /// card of one request.
    enum Field: Equatable {
        case box(String)
        case correction
        case clarify(Int)
    }

    private struct Wait {
        let field: Field
        let number: Int
        var keys: [Key]
    }

    private var wait: Wait?
    /// The waits that began, so that each one has a number of its own.
    private var begun = 0

    /// The field of the running wait, or nil.
    var field: Field? { wait?.field }
    /// The keys that wait now, in their order.
    var keys: [Key] { wait?.keys ?? [] }

    /// A key that comes while a wait runs joins it. False while none runs.
    mutating func join(_ key: Key) -> Bool {
        guard wait != nil else { return false }
        wait?.keys.append(key)
        return true
    }

    /// **A wait for `field` begins**, whose words are `draft`, with the key that began it: its number, for its end.
    /// Nil where none begins: a wait for this field runs, which `key` joins; or there is no draft whose cursor would
    /// move and no key to send. A wait for another field ends here, and its keys wait on for this one, but not its
    /// Returns (`isReturn`), which would send his words to another chat.
    mutating func begin(_ field: Field, draft: String, with key: Key? = nil, isReturn: (Key) -> Bool) -> Int? {
        var keys: [Key] = []
        if let running = wait {
            guard running.field != field else {
                if let key { wait?.keys.append(key) }
                return nil
            }
            keys = running.keys.filter { !isReturn($0) }
            wait = nil
        }
        if let key { keys.append(key) }
        guard !draft.isEmpty || !keys.isEmpty else { return nil }
        begun += 1
        wait = Wait(field: field, number: begun, keys: keys)
        return begun
    }

    /// The wait `number` still runs: no other wait took its place.
    func runs(_ number: Int) -> Bool { wait?.number == number }

    /// The wait `number` ends: its keys, in their order, for its caller to send again or to let go. Nothing for a wait
    /// that another one ended, whose keys went on to that one.
    mutating func end(_ number: Int) -> [Key] {
        guard let running = wait, running.number == number else { return [] }
        wait = nil
        return running.keys
    }
}

/// **The held keys that a wait sent again**, by their times: the watch of the window's keys passes each of them on,
/// once (`AgentKeys`). A key that never came back (the window lost the keys meanwhile) stayed in the list for good; it
/// goes at the next keys that are sent, once it is older than any key that can still come.
struct ResentKeys {
    /// A key sent again comes back in the same turn; this long after it was typed, it comes no more.
    static let life: TimeInterval = 10
    private(set) var times: [TimeInterval] = []

    /// Keys with these times go again now.
    mutating func sent(_ sent: [TimeInterval], now: TimeInterval) {
        times.removeAll { now - $0 > Self.life }
        times += sent
    }

    /// The key of this time is one that was sent again: true once for each.
    mutating func take(_ time: TimeInterval) -> Bool {
        guard let at = times.firstIndex(of: time) else { return false }
        times.remove(at: at)
        return true
    }
}

extension ComposerCapsule where Above == EmptyView {
    init(focus: FocusState<Bool>.Binding? = nil, @ViewBuilder line: () -> Line) {
        self.init(focus: focus, above: { EmptyView() }, line: line)
    }
}

extension View {
    /// The field of a `ComposerCapsule`: the chat's font, one line at rest that grows to ten and then scrolls (a task's
    /// guidance to five), and its line centred on the 28-point controls beside it. `alone`: no plus at its left, so its
    /// words keep the room from the capsule's round end that the plus would have given them. `font` and `line`: the
    /// words and their line's height where the field does not stand in a chat (the answer of a request at hand on
    /// Needs you, at a step's 15 points).
    func composerField(alone: Bool, lines: ClosedRange<Int> = 1...10, font: Font = ChatStyle.font,
                       line: CGFloat = ChatStyle.line) -> some View {
        textFieldStyle(.plain).font(font)
            .growingField(lines, line: line)
            .padding(.vertical, (IconMetrics.side - line) / 2)
            .padding(.leading, alone ? 8 : 0)
    }
}

/// **The agents by keys** (T-16): ⌘1 … ⌘9 open the first nine chats of the sidebar's list, ⌥⌘↓ and ⌥⌘↑ the next one and
/// the one before. They are a watch on this window's own keys, with no view he can reach and no menu item: the
/// approved T-16 says "nothing on screen", and the hidden buttons they were took a Tab stop with Full Keyboard Access
/// and a click in the empty sidebar. A key in another window — a card over the page, Report a problem — is not theirs.
///
/// **Two more** (the owner's "Build ideas 1–5" of 16 November 2026), with nothing on screen either: ⌥⇧↓ opens the next
/// chat with a new reply (`nextReply`, told whether a field has the keys; false when it opens none), and a key typed in
/// a chat while no field or control has the keys goes into its box (`typed`, false when no box shows). Neither while
/// the app's menu is open, whose keys are its own (`FleetMenu`).
private struct AgentKeys: NSViewRepresentable {
    let names: [String]
    let open: (String) -> Void
    let step: (Int) -> Void
    let nextReply: (Bool) -> Bool
    let typed: (NSEvent) -> Bool

    func makeNSView(context: Context) -> KeyWatch { KeyWatch() }

    func updateNSView(_ view: KeyWatch, context: Context) {
        view.names = names; view.open = open; view.step = step; view.nextReply = nextReply; view.typed = typed
    }

    static func dismantleNSView(_ view: KeyWatch, coordinator: ()) { view.stop() }

    final class KeyWatch: NSView {
        var names: [String] = []
        var open: (String) -> Void = { _ in }
        var step: (Int) -> Void = { _ in }
        var nextReply: (Bool) -> Bool = { _ in false }
        var typed: (NSEvent) -> Bool = { _ in false }
        private var monitor: Any?

        // Nothing here takes a click, the keyboard's focus or a Tab stop.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override var acceptsFirstResponder: Bool { false }
        override var canBecomeKeyView: Bool { false }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let watch = self else { return event }
                // The monitor runs on the main thread, before the window's own key equivalents.
                let taken = MainActor.assumeIsolated { () -> Bool in
                    guard let window = watch.window, event.window === window, window.isKeyWindow else { return false }
                    return watch.take(event)
                }
                return taken ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func take(_ event: NSEvent) -> Bool {
            guard !AppFront.holdsKeys else { return false }     // no key after a front from outside (`AppFront`)
            if ComposerCaret.isResent(event) { return false }    // a key that waited for the box, sent again
            let keys = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if keys == .command, let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }), (1...9).contains(digit) {
                guard digit <= names.count else { return false }
                open(names[digit - 1])
                return true
            }
            if keys == [.command, .option] {
                switch event.specialKey {
                case .downArrow?: step(1); return true
                case .upArrow?: step(-1); return true
                default: return false
                }
            }
            guard let window, !FleetMenu.isOpen else { return false }
            if keys == [.option, .shift], event.specialKey == .downArrow {
                return nextReply(ComposerCaret.keysTaken(in: window))
            }
            // While the box takes the keyboard, every key waits for it (`ComposerCaret`), ⌘Return and ⌘V too.
            if ComposerCaret.hold(event) { return true }
            guard keys.isDisjoint(with: [.command, .control]), Self.types(event), !ComposerCaret.keysTaken(in: window)
            else { return false }
            return typed(event)
        }

        /// **A key that types**: words with no control character, or an accent that waits for its letter; no arrow,
        /// function key, Return, Tab, Delete or Escape. A space alone does not begin it: a control that has the keys
        /// with Full Keyboard Access presses on it.
        private static func types(_ event: NSEvent) -> Bool {
            guard event.specialKey == nil, let characters = event.characters else { return false }
            if characters.isEmpty { return !(event.charactersIgnoringModifiers ?? "").isEmpty }
            return characters != " " && characters.unicodeScalars.allSatisfy { scalar in
                scalar.value >= 0x20 && scalar.value != 0x7F && !(0xF700...0xF8FF).contains(scalar.value)
            }
        }
    }
}
