import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The Mac window's pages: the page and the card that show, Back and Forward, the home page and the kept page.
extension FleetStore {
    /// The page this app opens on when somebody asked for one with
    /// `-openPage settings.<tab> | agent.<name>.<section> | task.<id> | needs | tasks | …`, which is how one screen can
    /// be looked at without clicking to it; otherwise `home`. The argument domain is not written to the app's settings,
    /// so it leaves no trace. Every page that a sidebar row opens is here, because a screen that cannot be opened on its
    /// own is a screen that nobody checks. The names of the pages that became sections of Settings (servers, devices,
    /// updates, mcps, subscription) still open them there.
    static var asked: Destination? {
        // Only a word of this start's arguments, never a kept setting: a kept one (`defaults write`) opened each
        // start of the app on a chosen page, also on one that acts when it opens, and so went around the rules of
        // `setup_show`. The other lane did the same for `firstRunStep` on 15 November 2026. (The page he left, which
        // this Mac keeps, opens only as one of `setup_show`'s places: `keptPage`.)
        askedName.flatMap(page(named:))
    }
    /// The card that this start opens on over `asked` (`-openPage task.<id>`), or nil.
    static var askedDetail: DetailPlace? { askedName.flatMap(detail(named:)) }
    static var askedName: String? {
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["openPage"] as? String
    }

    /// A page by its name of `-openPage`, or nil for a name that names none.
    static func page(named name: String) -> Destination? {
        switch name {
        case "settings": return .settings(.general)
        // `app.<github|drive|gmail|mcp>`: one app's page of Settings › Apps; its MCP servers were once a section, `mcps`.
        case "settings.mcps", "mcps": return .app(.mcp)
        case let page where page.hasPrefix("app."): return AppsGroup(rawValue: String(page.dropFirst("app.".count))).map { .app($0) }
        case let page where page.hasPrefix("settings."):
            // `settings.<tab>`, by the tab's own name: servers, updates, secrets, knowledge, apps, people, team, status.
            return SettingsTab.named(String(page.dropFirst("settings.".count))).map { .settings($0) }
        case "needs": return .needs
        case "activity", "tasks": return .activity
        case "agents", "usage": return .agents
        case "servers", "devices": return .settings(.servers)
        // `server.<name>`: one server's page, which no sidebar row opens on its own.
        case let page where page.hasPrefix("server."): return .server(String(page.dropFirst("server.".count)))
        // Settings › Updates is gone (15 November 2026): its versions and its switch are in General.
        case "updates", "updates.subscription": return .settings(.general)
        // `task.<id>`: the thread of one task, as the detail card over Tasks (`detail(named:)`). It is no sidebar row,
        // so nothing else opens it on its own — and it was the one screen of the app nobody could look at without a
        // task to click to.
        case let page where page.hasPrefix("task."): return detail(named: page) == nil ? nil : .activity
        case let page where page.hasPrefix("agent."):
            // `agent.<name>` is the agent's chat, as its row in the sidebar is; `agent.<name>.<section>` is one
            // section of its details, so any one of them can be looked at on its own.
            let parts = page.dropFirst("agent.".count).split(separator: ".", maxSplits: 1)
            guard let name = parts.first, !name.isEmpty else { return nil }
            // The sections that are in one of the four parts now open that part (`AgentTab.named`).
            guard parts.count > 1, let tab = AgentTab.named(String(parts[1])) else { return .agent(String(name)) }
            return .agentDetail(String(name), tab)
        default: return nil
        }
    }

    /// The detail card that a name of `-openPage` and of the page he left opens over its page (`page(named:)`): the task
    /// level of `task.<id>`, or nil for every other name.
    static func detail(named name: String) -> DetailPlace? {
        guard name.hasPrefix("task.") else { return nil }
        return Int(name.dropFirst("task.".count)).map { .task($0) }
    }

    /// "Set it up yourself" on that welcome page, and the sign that the owner's own agent started the guide: the
    /// window goes on to the manager's setup, where the setup stands.
    func passWelcome() { welcomeGate.pass() }
    /// **An install or a build of a server that runs passes the welcome page for this start of the app**, at the
    /// moment it starts, with the window open or closed: the page never stands in front of work (`coversSetup`), and
    /// it must not come in front of the manager's setup when that work ends, or when the owner opens the manager
    /// after work that they did in this start. It watches the install of this hub and Add server's build until one of
    /// them runs; another hub's address passes the page by itself (`connect`).
    func watchWork() {
        guard welcomeGate == .stands else { return }
        withObservationTracking {
            _ = (installModel().running, AddServerView.builds)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.welcomeGate == .stands else { return }
                if self.installModel().running || AddServerView.builds { self.passWelcome() } else { self.watchWork() }
            }
        }
    }
    /// The manager's own page, where its setup shows in place of its chat; nil while no reading names a manager.
    var managerPage: Destination? {
        state?.agents.first { $0.role == "manager" }.map { .agent($0.name) }
    }
    /// **An unfinished setup opens on the welcome page** (the owner, 14 November 2026, of a new user whose manager's
    /// server did not install and whom an updated app showed "Manager's server" with no way to the prompt for their
    /// own agent: "yes there should be always a way to see it"). In each start of the app, the first time that the
    /// window would show the setup of a manager that has no server yet, it shows the welcome page in front of it
    /// (`WelcomeRules.coversSetup`, which decides). It reads the reading that the window draws, also the one that this
    /// Mac kept: a hub that does not answer at the start is the case that the page's second way helps with. A page
    /// asked for with a launch argument (`-openPage`, `-firstRunStep`) shows as asked.
    var welcomeCovers: Bool {
        // The common cases first, with no other read: a start with no fleet, a page that was passed, and a manager
        // that has its server.
        guard welcomeGate == .stands, let state,
              let manager = state.agents.first(where: { $0.role == "manager" }), !manager.placed else { return false }
        let asked = FleetStore.asked != nil || FirstRunModel.asked != nil
        func covers(runs: Bool) -> Bool {
            WelcomeRules.coversSetup(hadFleet: startedWithFleet, passed: welcomePassed || asked, offersAgent: offersAgent,
                                     unplaced: !manager.placed,
                                     setupFills: destination == .agent(manager.name) && fillsWindow(destination),
                                     runs: runs)
        }
        // The models of the work are read only for a page that would show: a read of the install's model makes it.
        return covers(runs: false) && covers(runs: installModel().running || AddServerView.builds)
    }
    /// **Opens the detail card at `place`** (`DetailCard.showing`). `inCard`: the press is a row of the card itself (a
    /// task's row of the job level, Follow-up to, Parent task, a subtask), so a task from the job level stands over that
    /// job, and a task from the task level takes its place with the same job under it; every other opener opens the
    /// card fresh. A place that the reading does not list opens nothing: the card would have nothing to show. **The
    /// card's levels are worked out once, here** (`keepDetail`), so the card's first draw finds them (`detailLevels`): a
    /// level lists what it shows by the level that shows alone, whatever stands under it (`HubState.levels`), as
    /// `HubState.has` reads it.
    func show(_ place: DetailPlace, inCard: Bool = false) {
        guard let state else { return }
        let card = DetailCard.showing(place, over: detail, inCard: inCard)
        let levels = state.levels(of: card, board: levelsBoard(state))
        guard levels.listed else { return }
        keepDetail((card, levels))
    }
    /// The back link of the task level, and Esc: the job level it came from, else the card closes.
    func detailBack() { detail = detail?.back }
    /// **Esc that reaches the card's own window** (`fleetModal`'s `escape`: a field passes it up when no button of
    /// the card took it): one level back, but never while the check of a result has its form open, whose Cancel is
    /// Esc's (`TaskDetail`): one Esc would drop the check with the level.
    func detailEscape() { if !detailHoldsEscape { detailBack() } }
    /// Done, and a click on the dimmed window.
    func closeDetail() { detail = nil }
    /// **`setup_show`'s `task.<number>`**: the task level over the page that shows, noted as a show before the card
    /// changes, as a change of page is (`show(_:)` of a `Destination`), so no second show comes before the owner acts
    /// in the app's main window or in this card. Its name has no word of Swift's concurrency in it: the rule that
    /// `showPlace` checks and changes in one turn reads its body for none (`OwnerShowRulesTests`).
    func showLinked(_ place: DetailPlace) {
        shown.shows(nil)
        show(place)
    }

    /// `setup_show`'s change of page (`SetupChannel.showPlace`, after its rules): through `destination`, so that Back
    /// returns to the page before and the sidebar's row follows. It marks no chat as read.
    func show(_ page: Destination) {
        guard page != destination else { return }
        shown.shows(page.agentTab == .chat ? page.agentName : nil)
        destination = page
    }
    /// The app handled a click or a key of the owner in its main window (`AppFront.ownerHandled`). `ShownPage.handled`
    /// has the rule: a click that reached the app frees the next show; a click or a key that reached it marks the
    /// chat that a show opened as read, when it still shows; a click that the app dropped, and an event that began
    /// before the latest show, do nothing.
    func ownerHandled(_ act: ShownPage.Act) {
        guard shown.waitsForOwner || shown.chat != nil else { return }
        // A chat under the card over the window does not show (`detail`): an act in the card marks it not read.
        let chat = detail == nil && destination.agentTab == .chat ? destination.agentName : nil
        if shown.handled(act, showing: chat) { markRepliesSeen() }
    }

    var canGoBack: Bool { !history.back.isEmpty }
    var canGoForward: Bool { !history.forward.isEmpty }

    /// One page back, ⌘[: the newest page he left that can still open. **With the card over the window, Back closes
    /// it**: the page under it is the page that he opened it from, where Back from a task's page went.
    func goBack() {
        if detail != nil { closeDetail(); return }
        guard let page = history.goBack(from: destination, canOpen: canOpen) else { return }
        go(to: page, as: .stepped)
    }

    /// **A place that shows as another page**: the window goes to `page`, and the history takes no step for it. An agent
    /// on a key or a model server has no chat in version 1, so its chat place shows as its detail page (review M2): an
    /// ordinary write there put the chat place on the Back list, so Back opened it, the move ran again, and Back did
    /// nothing (review N1). With this, Back goes to the page before the chat place.
    func standIn(_ page: Destination) {
        guard page != destination else { return }
        go(to: page, as: .stepped)
    }

    /// One page forward, ⌘], after a step back. The card over the window closes with it, as it does for every page
    /// that opens.
    func goForward() {
        guard let page = history.goForward(from: destination, canOpen: canOpen) else { return }
        closeDetail()
        go(to: page, as: .stepped)
    }

    /// **The one way a page changes for another cause than his own open** (`PageCause`): the cause holds for this one
    /// write of `destination` and its side effects, and the cause before it comes back after it, also when a side
    /// effect writes the page again.
    func go(to page: Destination, as change: PageCause) {
        let before = pageCause
        pageCause = change
        defer { pageCause = before }
        destination = page
    }

    /// **Adding a server or an agent fills the window** (the owner, 12 November 2026: "while we're adding a server or an
    /// agent, it should be like a full screen modal for the wizard? instead of showing the agents, the settings etc?",
    /// and the owner's yes to its two pictures): Add server, Add agent, the setup and "Setting up" of an agent that Add
    /// agent added on this Mac (`isAdding`) until its chat opens, and the setup of the manager of a new fleet, drawn
    /// alone, as the first run is (`AgentSetupFlow.fillsWindow`). An agent that ran before keeps its setup in its page.
    func fillsWindow(_ page: Destination) -> Bool {
        guard let state else { return false }
        switch page {
        case .addServer, .addAgent: return true
        case .agent(let name):
            return AgentSetupFlow.fillsWindow(state.agents.first { $0.name == name }, adding: isAdding(name),
                                              features: state.ui_features ?? [], placing: placing(name),
                                              serverTime: state.time, fresh: isFresh)
        default: return false
        }
    }

    func isAdding(_ agent: String) -> Bool { state.map { adding.contains(placingKey(agent, database: $0.db)) } ?? false }
    /// Add agent handed this agent to its setup.
    func noteAdding(_ agent: String) {
        guard let database = state?.db else { return }
        adding.insert(placingKey(agent, database: database))
    }
    /// An agent whose setup ended and whose chat can answer, or that the hub no longer lists, leaves the list, and so
    /// does this hub's other generations'. Only on a reading that answered: an old one proves nothing.
    func noteAdded(_ fresh: HubState) {
        let prefix = "\(hub.absoluteString)|"
        let here = "\(prefix)\(fresh.db)|"
        let ended = adding.filter { key in
            guard key.hasPrefix(prefix) else { return false }
            guard key.hasPrefix(here) else { return true }
            return AgentSetupFlow.addingEnds(fresh.agents.first { $0.name == String(key.dropFirst(here.count)) },
                                             features: fresh.ui_features ?? [], placing: unplaced.contains(key))
        }
        if !ended.isEmpty { adding.subtract(ended) }
    }

    /// **The × of a wizard that fills the window**: back to the newest page left before it that does not fill the
    /// window, and the wizard goes on no list (`PageHistory.leave`); Settings › Servers from Add server, or the home
    /// page, when there is none. What runs goes on: a server being made or installed (Add server opens on it again), and
    /// the install of an agent being added, whose row opens its setup again.
    func closeWizard() {
        let wizard = destination
        let page = history.leave(from: wizard) { self.canOpen($0) && !self.fillsWindow($0) }
        let home = FleetStore.home(state)
        go(to: page ?? (wizard == .addServer ? .settings(.servers) : fillsWindow(home) ? .agents : home), as: .stepped)
    }

    /// A page of an agent the hub no longer lists cannot open again: Back passes over it.
    func canOpen(_ page: Destination) -> Bool {
        guard let state else { return true }
        if let agent = page.agentName { return state.agents.contains { $0.name == agent } }
        // His Tailscale key page of Turn on is a page only while that turn waits for the key: Back and Forward pass
        // over it afterwards, so that no token is pasted into a page that would drop it.
        if page == .connectKey { return connectSwitch().run == .keyPage }
        return true
    }

    /// **Where the app opens** (the owner's yes of 28 October 2026 to D-4): Needs you while a request of the manager is
    /// open, else the manager's chat. The Dashboard it opened on is gone; the sidebar is the one list of the agents.
    static func home(_ state: HubState?) -> Destination {
        if state?.needs.contains(where: \.isOpen) == true { return .needs }
        return .agent(state?.agents.first { $0.role == "manager" }?.name ?? "manager")
    }

    /// Opens the first page once there is a reading to choose it from: the one this Mac kept, in the first frame, or the
    /// launch's first answer. A page he opened before it stays. The page he left at his last quit comes first, when
    /// this start may open it (`keptPage`).
    func chooseHome() {
        guard !homeChosen, state != nil else { return }
        // The card of the page he left, read before the page itself writes the name of the page that it opens.
        let card = keptDetail()
        destination = keptPage() ?? Self.home(state)
        if let card { detail = DetailCard(card) }
    }

    /// The name of a page that the next start may open (`page(named:)` reads it back), or nil: only the places that
    /// `setup_show` opens (`SetupShow.targetForms`), whose pages do nothing by themselves when they show. **A task's card
    /// is the place that he left**, as its page was: `task.<id>`, which opens that task's card over Tasks
    /// (`detail(named:)`); a job's card is not, and the page under it is.
    static func keptName(_ page: Destination, detail: DetailCard?) -> String? {
        if let task = detail?.shown.task { return "task.\(task)" }
        switch page {
        case .needs: return "needs"
        // Tasks that an agent's panel opened opens at the next start as Tasks, with no back link.
        case .activity, .activityFrom: return "tasks"
        case .agents: return "agents"
        case .agent(let name): return "agent.\(name)"
        case .agentDetail(let name, let tab) where [.behaviour, .tasks, .people, .canUse].contains(tab):
            return "agent.\(name).\(tab.rawValue)"
        case .settings(let tab) where ![.servers, .backup].contains(tab): return "settings.\(tab.rawValue)"
        default: return nil
        }
    }

    /// **The page he left, when this start may open it**: a page that a kept setting names opens only as a place of
    /// `setup_show` would, as it shows now and with its checks (`SetupChannel.opensAtStart`), so never a setup, a wizard
    /// or a page that acts by itself when it shows (`asked` says why). Not the chat of an agent whose chat place shows
    /// its Runs on (`chatShowsDetail`), not while the manager's setup fills the window, which its welcome page may
    /// cover (`welcomeCovers`), and not Needs you with nothing in it: then `home` decides.
    func keptPage() -> Destination? {
        guard let name = keptPages[hub.absoluteString], let page = Self.page(named: name),
              managerPage.map({ !fillsWindow($0) }) ?? true, canOpen(page), !fillsWindow(page),
              SetupChannel.opensAtStart(page, in: self) else { return nil }
        if case .agent(let agent) = page, chatShowsDetail(agent) { return nil }
        if page == .needs, state?.needs.contains(where: \.isOpen) != true { return nil }
        return page
    }

    /// **The task's card of the page he left** (`task.<id>`), when this start may open it: over Tasks, which `keptPage`
    /// opens for that name by its own checks, and only for a task that the reading has.
    func keptDetail() -> DetailPlace? {
        guard let name = keptPages[hub.absoluteString], let place = Self.detail(named: name),
              keptPage() == .activity, let state, state.has(place, board: levelsBoard(state)) else { return nil }
        return place
    }
}
