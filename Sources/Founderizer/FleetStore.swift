import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

@MainActor @Observable
final class FleetStore {
    /// The claim key of the website's Open Founderizer link, traded once a fleet answers (`ClaimFromLink`).
    @ObservationIgnored let claimFromLink = ClaimFromLink()

    let notifications = FleetNotifications()
    /// The copy of his fleet that this Mac keeps for him, on the schedule he set (`CopyKeeper.swift`).
    let copies = FleetCopyKeeper()
    /// **The way back** (`RestoreModel`, Settings › Backup), kept here and not in a page: the Settings shell builds its
    /// pages again at each change of tab and of hub, and a restore must outlive them, with its upload, its watch and
    /// its landing (the validator's P1, 22 November 2026). Each change of hub of this store tells it (`hubMoved`).
    let restore = RestoreModel()
    /// This app's own update, put in place without a press while he is away from it (`AppUpdateModel.swift`).
    let updates = AppAutoUpdate()
    /// What each page read last, so a page that opens again draws it at once (`PageReadings.swift`).
    let readings: PageReadings
    /// **Where this launch is, in one value** (`LaunchPhase`): `launched` and `firstReadEnded` read it, so no state can
    /// say that the first read ended while the window still draws its background only. It only moves forward
    /// (`launchQuietPassed`, `firstReadHasEnded`), and each step is written once, not at each read.
    var launchPhase = LaunchPhase.starting { didSet { syncFreshness() } }
    /// The second that the window waits for the first read before it draws (`start`), until that read ends.
    @ObservationIgnored var launchQuiet: Task<Void, Never>?
    /// **The first read of this launch has answered, or a second has gone by.** Until then the window draws its
    /// background only: the first-run wizard showed for the 75–86 ms of that read at every launch of an app that
    /// has a fleet (`FleetView.firstRun`).
    var launched: Bool { launchPhase >= .drawn }
    /// **The launch's first read of the fleet's state has ended**, with an answer or without one. Until then the
    /// reading that this Mac kept from its last launch is current (`isFresh`, `StateReading`).
    var firstReadEnded: Bool { launchPhase == .firstReadEnded }
    /// **This hub address has answered this Mac before**, at this launch or an earlier one. A Mac that has read its
    /// hub never shows the first-run wizard while it waits for it (`FleetView.firstRun`): "Set up your fleet" filled
    /// the window at 8 of 8 launches until the first read answered.
    var hubAnsweredBefore = false
    /// The provider setups of the agents, by hub address, hub generation and agent name. A setup stays with its agent
    /// while other pages of that hub generation show. An agent of the same name on another hub has its own setup.
    @ObservationIgnored var providerSetups: [AgentKey: ProviderSetup] = [:]
    /// The checks of one machine (PRODUCT.md 4.1), one model for each machine of this hub. A check that runs stays
    /// while another page shows.
    @ObservationIgnored var checksModels: [String: MachineChecksModel] = [:]
    /// The install of a machine of this fleet (PRODUCT.md P3), one for each hub address. It stays while other pages
    /// show, as a provider setup does, because an install takes minutes and a click must not lose it.
    @ObservationIgnored var installModels: [URL: MachineInstallModel] = [:]
    /// **The rules of Add server's press** (`AddServerEngine`), out of the page. One for the app's one store, made when
    /// the link attaches the store, so that the build's stage reaches `setup_diagnosis` from then on.
    @ObservationIgnored lazy var addServer = AddServerEngine(store: self)

    /// The vault reading and any setup or repair that the owner started for this hub.
    @ObservationIgnored var vaultModels: [URL: CentralVaultModel] = [:]
    /// Turn on and Turn off of the connected apps (`ConnectSwitchModel`), one for each hub address: its steps take
    /// minutes and go on whatever page shows, and a second Turn on cannot start beside the first.
    @ObservationIgnored var connectSwitches: [URL: ConnectSwitchModel] = [:]
    /// This Mac's step on the hub's own server for "1 server" (`HubShareModel`), one for each hub address and
    /// generation: it takes a minute or more and goes on whatever page shows, and a second step cannot start beside
    /// the first.
    @ObservationIgnored var hubShares: [String: HubShareModel] = [:]
    /// This Mac's key for this hub, registered by itself (`OwnerMacKey`): one model for each hub address.
    @ObservationIgnored var keyModels: [URL: OwnerKeyModel] = [:]
    /// Signs provisioning receipts with the device key when the owner connects or creates a server.
    let serverStatements = ServerMadeSubmissions()
    /// This Mac's work with the owner key, by itself on events and never on the poll (`OwnerSigningCoordinator`).
    let ownerSigning = OwnerSigningCoordinator()

    /// The Settings of each agent of this hub generation, with their saves. A save goes on, and its mark stays, while
    /// another page shows.
    @ObservationIgnored var settingsModels: [AgentKey: AgentSettingsModel] = [:]
    /// Shared by the chat rows and agent icons until the next fleet reading.
    var openTasksByAgent: [String: [FleetTask]] = [:]
    var newestReplies: [String: Int] = [:]

    var state: HubState? {
        // Each agent's role, for every line of the app that names an agent (`AgentNames`): its name, and its role
        // beside it where the agent is an entry of its own (the owner's answers of 22 November 2026).
        didSet {
            // One more first: every piece of this reading that the lines below work out is kept for this reading.
            readingCount += 1
            // **The work that the read did away from the main thread** (`ReadingPrep`): only the prep of this very state.
            let prep = pendingPrep.flatMap { $0.made(state) ? $0 : nil }
            pendingPrep = nil
            if oldValue?.db != state?.db {
                copies.show(hub: hub, database: state?.db)
                // the words of a fleet that he left, or of its database before, leave memory (`MessageText.clearCache`),
                // and the next reading's are of no mark yet (`settleWords`)
                if oldValue != nil { MessageText.clearCache() }
                appliedMask = nil
            }
            AgentNames.shared.read((state?.agents ?? []).map { ($0.name, $0.title) })
            AvatarTeams.read(state?.agents ?? [])     // the avatar that the hub keeps for each agent (UI-API 1.426)
            askedByMeCache = nil
            // what the read worked out away from the main thread for this reading, else made at the first draw that asks
            askCache = prep?.asks; subtaskWaitsCache = nil; waitingCache = [:]; workCards = prep?.workCards ?? [:]
            waitingReadings = prep?.waitingReadings ?? [:]
            boardSlices = [:]
            baseBoardCache = nil
            extraBoardsCache = (readingCount, [:])
            clientStateKept = nil; needsBook = nil; presenceKept = nil; usageBarsKept = nil
            if let board = prep?.board { baseBoardCache = (readingCount, board, prep?.boardIDs ?? []) }
            openTasksByAgent = prep?.openTasksByAgent
                ?? Dictionary(grouping: (state?.windowTasks ?? []).lazy.filter { !$0.isTerminal }, by: \.owner)
            if let latest = prep?.latestReports {
                newestReplies = latest
            } else if let state, let cache = clientStateDB,
               let latest = try? cache.latestReports(agents: state.agents.map(\.name)) {
                newestReplies = latest
            } else {
                newestReplies = (state?.reports ?? []).reduce(into: [:]) { newest, reply in
                    let agent = reply.chatAgent
                    newest[agent] = max(newest[agent] ?? reply.id, reply.id)
                }
            }
            closeAnsweredTakeOvers()        // owner feature need_takeover: the way in closes at his answer
            forgetFilesOfAnotherFleet()     // a new hub or database numbers its files from 1 again
            dropUnsendableGuidanceFiles()   // a task's box that can send no more keeps no file
            JobColumns.shared.note(boardState)      // the board that the prep made, or one read now and kept (R24)
            blocksDrawn = blocksTaken       // the blocks that this state was joined with (`showOlder`)
            syncFreshness()
            // **The card over the window shows only what this reading lists** (`DetailCard.kept`): a task or a job that
            // the hub lists no more, another hub or generation, or a moment with no reading closes it, and nothing opens
            // it again. `-openPage task.<id>` opens it at the first reading (`askedCard`).
            if let asked = askedCard, state != nil {
                askedCard = nil
                keepDetail(DetailCard(asked).kept(in: state, board: state.flatMap { levelsBoard($0) }, before: nil))
            } else if let card = detail {
                keepDetail(card.kept(in: state, board: state.flatMap { levelsBoard($0) }, before: oldValue))
            }
        }
    }
    /// One more at each reading of the hub: the job levels of the card are worked out once for each (`detailLevels`).
    @ObservationIgnored var readingCount = 0
    @ObservationIgnored var levelsCache: (card: DetailCard, reading: Int, levels: DetailLevels)?
    /// **The board's reading of this reading, worked out once for it** (`baseBoard(of:)`): the jobs, the asks, his list
    /// "Asked by me", the subtasks' waits and the job columns all read the same board, and each worked it out alone on
    /// the main thread (77 % of its time in a profile of a large fleet). `ids`: the tasks that it holds.
    @ObservationIgnored var baseBoardCache: (reading: Int, state: HubState, ids: Set<Int>)?
    /// The board's readings of this reading with more tasks than the board holds (`including:`), by those tasks.
    @ObservationIgnored var extraBoardsCache: (reading: Int, byExtra: [Set<Int>: HubState]) = (-1, [:])
    /// The work of a read away from the main thread, for the state that it sets next (`ReadingPrep`, `state`).
    @ObservationIgnored var pendingPrep: ReadingPrep?
    /// `clientStateDB` as it was found for this reading, these heads of the blocks and this open cache.
    @ObservationIgnored var clientStateKept: (reading: Int, heads: Int, store: ObjectIdentifier?, cache: ClientStateDB?)?
    /// One more at each change of `indexedHeads` (`clientStateKept`).
    @ObservationIgnored var indexedHeadsVersion = 0
    /// The Needs-you items of this reading, sorted out once for it (`openNeeds`, `needs(by:)`, `openNeeds(by:)`).
    @ObservationIgnored var needsBook: NeedsBook?
    /// Each agent's presence and thinking for this reading and each value of what else they read (`presenceBook()`).
    @ObservationIgnored var presenceKept: PresenceBook?
    /// Each agent's usage bar for this reading and its freshness (`usageBars()`).
    @ObservationIgnored var usageBarsKept: (reading: Int, isFresh: Bool, bars: [String: UsageBar])?
    /// The card that this start was asked to open on (`FleetStore.askedDetail`), until the first reading.
    @ObservationIgnored var askedCard = FleetStore.askedDetail
    @ObservationIgnored var askCache: [Ask]?
    /// The Tasks page's boards of this state, by period, agent and page (`boardSlice`).
    @ObservationIgnored var boardSlices: [BoardSliceKey: (state: HubState, folded: Int, deferred: [ActivityColumn: Int])] = [:]
    @ObservationIgnored var answeredCache: (reading: Int, tasks: [Int: FleetTask?],
                                                    byNeed: [AnsweredKey: (mark: AnsweredMark, task: FleetTask?)]) = (-1, [:], [:])
    /// **The book of roles that `answered(_:)` names agents by**: the app's one book. A check can give its store a book
    /// of its own before its first read, and fills it itself: the store's readings still fill the app's book
    /// (`state`), never this one.
    @ObservationIgnored var nameBook = AgentNames.shared
    /// The list of this reading once it was read (`.some(nil)`: this hub keeps none), else nil.
    @ObservationIgnored var askedByMeCache: AskedByMe??
    @ObservationIgnored var subtaskWaitsCache: [Int: [String]]?
    /// **What each agent's chat waits for, worked out once for each reading and each value of what else it reads**
    /// (`chatWaiting(for:onItsWay:answers:)`): the chat's line, the rows of his asks and each agent's row of the sidebar
    /// (`thinks`) read it at each draw, and each read filters every message and reply of the fleet.
    @ObservationIgnored var waitingCache: [WaitingKey: ChatWaiting?] = [:]
    /// Each agent's narrow reading of its chat's wait, read with this reading away from the main thread (`ReadingPrep`).
    @ObservationIgnored var waitingReadings: [ReadingPrep.Waiting: HubState] = [:]
    @ObservationIgnored var workCards: [String: WorkCard] = [:]
    @ObservationIgnored var workedOut = WorkedOut()
    /// How many times the window's body ran (`FleetView`): a key of his draws the composer alone (`ComposerScope`), and a
    /// test holds the window to no draw for his keys.
    @ObservationIgnored var windowDraws = 0
    /// How many entries each agent's chat held at its first draw and at its last (`ManagerView`): a test holds the first
    /// draw of a long chat to its newest rows (`ManagerView.firstRows`) and the later draws to all of them.
    @ObservationIgnored var chatDraws: [String: (first: Int, last: Int)] = [:]
    var chatTimeline = ChatTimeline()
    /// What the timeline of the cache was made for (`updateTimeline`): a change that touches no chat keeps it, with the
    /// pages and counts that it read.
    @ObservationIgnored var timelineMark: TimelineMark?
    /// **The database and the logins' mark whose words the cache of blocks holds** (`MessageText`, `settleWords`), or
    /// nil after another fleet or database, before the first reading: for every timeline, of the cache or of a reading's
    /// own rows, made at a launch, ahead or at a draw. A mark of nil is no mask, or none known.
    @ObservationIgnored var appliedMask: (db: String, mask: String?)?
    /// The first-run wizard holds the window, after the hub it installed has answered. It is set and cleared by
    /// the wizard itself, and never kept: a later start of the app begins with no hold.
    var firstRunHolds = false
    /// **What the first run shows, for the owner's own agent** (`setup_state` on the link, `SetupChannel.swift`): its
    /// page by a fixed name, its title, whether its work runs. The window's wizard keeps it current; `.none` when no
    /// first run shows. Typed values only, never a value of a field.
    var setupSnapshot = SetupFirstRun.none
    /// The mark of the wizard's view that wrote `setupSnapshot` last: a view that goes clears it only while it is its
    /// own, never after the next view of the wizard wrote its page.
    @ObservationIgnored var setupSnapshotMark: UUID?
    /// **The first run's build at a provider, and Add server's** (`setup_diagnosis`), kept by their writer, because both
    /// can be in work at one time: nil while that model told nothing (`SetupChannel.reports`).
    var firstRunBuild: ReachFacts.BuildFacts?
    var addServerBuild: ReachFacts.BuildFacts?
    /// **The page that each wizard shows now, by its fixed name** (`setup_state`'s `place`): Add server, Add agent, an
    /// agent's setup and a sign-in each write their own when their page changes and clear it when they go.
    var wizardPages = WizardPages()
    /// **A page of the first run that the owner's own agent asked to see** (`setup_show`): the window's wizard takes it
    /// and writes its outcome; the link then clears it.
    var setupAsk: SetupAsk?
    /// **A text of the owner's own agent for the report form** (`prepare_problem_report`, `LinkTools.showReport`): the
    /// form takes it and says how. `openReportWindow` opens that window from outside a view; the main window's view
    /// sets it, as it sets `notifications.showWindow`.
    var reportAsk: ReportAsk?
    @ObservationIgnored var openReportWindow: (() -> Void)?
    /// **The welcome page in front of an unfinished setup, in one value** (`WelcomeGate`): `.none` when this start
    /// opened on no hub that had answered this Mac before, `.stands` until it is passed, and `.passed` for the rest of
    /// the start. Only `.stands` moves to `.passed` (`passWelcome`), and only Start again (`forgetFleet`) ends it.
    var welcomeGate = WelcomeGate.none
    /// **The hub's address had answered this Mac in an earlier start of the app.** Only then can a setup be one that
    /// an earlier start left unfinished (`welcomeCovers`): a first run of this start went through the welcome page
    /// already.
    var startedWithFleet: Bool { welcomeGate != .none }
    /// A program for the welcome page's second way is on this Mac (`AgentPrograms`), read one time, when the page
    /// could first show: without one that page has only the way that leads to the page behind it.
    @ObservationIgnored lazy var offersAgent = !AgentPrograms.found().isEmpty
    /// **The welcome page of an unfinished setup was passed in this start of the app**: by the end of one of its two
    /// ways (`passWelcome`), when the owner left the manager's page (`WelcomeRules.leaves`), when an install or a
    /// build of a server ran (`watchWork`), when the manager got its server, or by another hub's address. It is only
    /// ever set, so the page never comes back in the same start,
    /// whatever comes after (a second sign of `founderizer-cli guide` too).
    var welcomePassed: Bool { welcomeGate == .passed }
    /// The first option of a Needs-you item for his phone (API 1.95) asked for the Add device picture: the Devices
    /// group of Settings › Servers makes its code at once, as its own Add device does, and clears this.
    var addDeviceAsked = false
    /// Owner feature `need_run`: each item's Run while it runs, and the line of a run that did not reach its Mac, by
    /// the item's id. A quit forgets them, and an item whose command ran is answered.
    var needRuns: [Int: NeedRunState] = [:]
    /// The machines' readings that Run takes a Mac of the fleet from (`NeedRun.place`): read while a card shows a
    /// command for one, and again at each press.
    var runMachines: [MachineStatus]?
    /// owner feature need_takeover: the Screen Sharing tunnel that a press of Take over opened, by its item, which
    /// `closeAnsweredTakeOvers` closes once a reading shows that item answered or gone.
    @ObservationIgnored var takeOvers: [Int: ScreenSharingConnection] = [:]
    /// **The take-over card over the window, or nil** (`TakeOverCard`; the owner's "Yes, build it" of 21 November 2026):
    /// Take over opens it (`takeOver`); Done, Esc, a click on the dimmed window and the request's answer anywhere close
    /// it, and its close ends its tunnel and brings back what it covered (`takeOverCardClosed`).
    var takeOverCard: TakeOverItem? {
        didSet {
            guard let old = oldValue else { return }
            let same = takeOverCard.map { $0.id == old.id && $0.hub == old.hub && $0.database == old.database } ?? false
            guard !same else { return }
            takeOverCardClosed(old)
            markRepliesSeen()           // the chat that the card covered shows again, unless another card covers it
        }
    }
    /// What the open take-over card does (`TakeOverScreen`): made and started with the card, stopped at its close.
    var takeOverScreen: TakeOverScreen?
    /// The lane "Give on a card": the names that requests' words link, with the key of what they were made of, by the
    /// repositories of a card's own Give, and by none for every other card (`cardNames(for:)`); the same names by a
    /// chat's rules (`chatNames`), and the servers' symbols for its badges. New names drop the books of every Give.
    @ObservationIgnored var cardBook: (key: Int, cards: [[String]: CardNames], chat: ChatNames,
                                       symbols: [String: String])?
    /// Badge names in display order for the last secrets catalog read by a card or chat.
    @ObservationIgnored var secretBadgeCache: (catalog: [String: TeamLogin], badges: [(name: String, key: Bool)])?
    /// build plan 04, S6: the hub's servers, read for a take-over's card, whose readings name a Linux agent's
    /// screen-sharing port (`readTakeOverServers`).
    var takeOverServers: [ServerEntry]?
    @ObservationIgnored var runJobs: [Int: NeedRunJob] = [:]
    @ObservationIgnored var runMachinesRead: ContinuousClock.Instant?
    @ObservationIgnored var runQuitWatch: NSObjectProtocol?
    var destination: Destination = FleetStore.asked ?? .agent("manager") {
        didSet {
            // The first page the app chose for itself is no step he can go back to; a step of Back or Forward is not
            // one he opened.
            if homeChosen, pageCause != .stepped { history.went(from: oldValue, to: destination) }
            // The owner left the manager's page: the welcome page in front of its setup is passed for this start
            // (`WelcomeRules.leaves`; before `homeChosen` is set, so the app's own first page passes nothing).
            if welcomeGate == .stands,
               WelcomeRules.leaves(chosen: homeChosen, fromManager: oldValue == managerPage,
                                   changed: destination != oldValue) { passWelcome() }
            homeChosen = true
            // The page he left opens at the next start (`keptPage`); every other page leaves none.
            let kept = Self.keptName(destination, detail: detail)
            if keptPages[hub.absoluteString] != kept { keptPages[hub.absoluteString] = kept }
            if destination != oldValue { childThreadRequest = nil; keptUnread = nil }
            // **A page that opens closes the card over the window** (`detail`), also the page that shows under it: a row
            // of the card that leads out of it (the agent's chat, the server's page, "Sign in again", a name or "Open"
            // in a request's words) opens its page, and the card would stand over it. Every writer of the page is a
            // press of the owner's, but these, which keep it: a page that only takes another name or shows as another
            // page (`PageCause.stepped`: Back, Forward, a server's or an agent's new name, `standIn`; `.renamed`: the
            // manager's new name).
            if pageCause == .opened, detail != nil { detail = nil }
            // A secret's card over the page goes with the page that it stood over (`secretCard`).
            if destination != oldValue, secretCard != nil { secretCard = nil }
            // The agent task-cost drilldown modal goes with the page that opened it (`agentTasks`).
            if destination != oldValue, agentTasks != nil { agentTasks = nil }
            // A chat that `setup_show` just opened keeps its mark; every other change of page ends it (`ShownPage`).
            if shown.chat != nil { shown.went(to: destination.agentTab == .chat ? destination.agentName : nil) }
            // The words that he typed on the page that he left are on the disk now, not half a second later (`noteDraft`).
            flushDrafts()
            markRepliesSeen()
            // The launch's first read reads the pages; a page chosen before it needs no read of its own.
            if launched {
                prefetch(fleet: PagePrefetch.fleet, agent: PagePrefetch.agent, changedAgent: destination.agentName != oldValue.agentName)
            }
        }
    }
    /// The app has its first page: the one asked for, the one `home` chose from a reading, or one he went to first.
    @ObservationIgnored var homeChosen = FleetStore.asked != nil

    /// **The detail card over the window, or nil** (`DetailCard` in FleetCore, which has the rules and their tests; the
    /// owner, 20 November 2026, of the Tasks board: "we should probably consider showing the cards here as modals once
    /// clicked instead of moving pages", and 21 November 2026: "task details to open as a modal ... even for the tasks
    /// page!"): a task or a job over the page that shows, which stays as it is under it. Every place that opened the
    /// page of a task or of a job opens it (`show(_:)` of a `DetailPlace`); `FleetView` draws it (`DetailCardView`).
    /// A new reading closes it when the hub lists what it shows no more (`state`), and a page that opens closes it
    /// (`destination`).
    var detail: DetailCard? {
        didSet {
            guard detail != oldValue else { return }
            // Every change of the card ends every hover. A closed card keeps its rows in its panel off the screen
            // (ModalHolder.close): they get no exit, and they do not go away. In the hover tests such a hover also ended
            // without this call. But the tests' windows are off the screen, the real pointer is never on them, and the
            // card's panel is never key there, so they cannot show that the app's own close ends it. Keep this call: it
            // is the rule that ends it (`endTaskHovers`).
            endTaskHovers()
            childThreadRequest = nil
            detailHoldsEscape = false
            detailKeyForms = [:]
            // The task level is the place that he left, and opens at the next start (`keptName`).
            let kept = Self.keptName(destination, detail: detail)
            if keptPages[hub.absoluteString] != kept { keptPages[hub.absoluteString] = kept }
            // The chat under a card was not read while the card covered it (`markRepliesSeen`): it is now.
            if detail == nil { markRepliesSeen() }
        }
    }
    /// **The forms of key requests in the job level of the card**, outside its two builds (`keptKeyForm`): memory only,
    /// and they go with the card and with each change of its level.
    @ObservationIgnored var detailKeyForms: [Int: SecretValueKept] = [:]

    /// The card's check of a result has its form open (`TaskDetail`, `OutcomeFormOpen`).
    @ObservationIgnored var detailHoldsEscape = false
    /// **What a `setup_show` that changed the page leaves open until the owner acts in the app's main window**
    /// (`ShownPage` in FleetOwnerAPI, which has the rules and their tests; the plan "The app's pages and actions for
    /// the owner's own agent", part 2): one change of page for each click of the owner that reached the app, and the
    /// chat that a show opened does not count as read until the owner acted with that chat still on the page. The
    /// link reads it for `setup_state`'s `show`, and the app's watch reads its number of the latest show.
    var shown = ShownPage()
    /// **The pages he opened, for Back and Forward** (the owner, 3 November 2026: "2 buttons to go back and forth between
    /// pages while navigating the app, like in codex"), as a browser keeps them (`PageHistory`).
    var history = PageHistory<Destination>()
    /// **Why the page changes now** (`PageCause`, `go(to:as:)`): a page he opened, a step that is not one (Back,
    /// Forward, a stand-in, a server's or an agent's new name), or the manager's new name. `.opened` outside a change.
    @ObservationIgnored var pageCause = PageCause.opened
    /// **The agents that Add agent added on this Mac, until their chat opens** (hub address, generation and name, as
    /// `unplaced`): their setup, then their "Setting up", fill the window, also after × and after the app starts again.
    /// A fresh reading ends them (`noteAdded`); a deactivated or signed-out agent that ran before is never on it.
    var adding = Set(AppDefaults.store.stringArray(forKey: "addingAgents") ?? []) {
        didSet { AppDefaults.store.set(adding.sorted(), forKey: "addingAgents") }
    }
    /// **The page he left, by hub address** (the owner's "Build ideas 1–5" of 16 November 2026, of "The app opens on
    /// the page you left when you quit"; it opened on `home` each time): its name of `-openPage` (`keptName`), kept on
    /// this Mac for the next start.
    var keptPages = AppDefaults.store.dictionary(forKey: "lastPages") as? [String: String] ?? [:] {
        didSet { AppDefaults.store.set(keptPages, forKey: "lastPages") }
    }

    /// The newest chat reply that the owner has seen from each agent, for one hub generation (`seenContext`).
    var seenReplies: [String: Int] = [:]
    @ObservationIgnored var seenContext = ""
    /// An agent whose chat he marked unread while that chat was open. An open chat counts as read, so without this
    /// the next reading would take his mark away again under his pointer; it stays until he goes to another page.
    @ObservationIgnored var keptUnread: String?
    /// The agents he pinned to the top of the sidebar, newest pin first, by hub address. This Mac keeps them.
    var pins = AppDefaults.store.dictionary(forKey: "pinnedAgents") as? [String: [String]] ?? [:]
    var childThreadRequest: RuntimeToolKey?
    var selectedNeed: Int?
    /// **The card of a chat whose Needs clarification field is open, with its words** (owner feature `need_clarify`;
    /// the owner, 21 November 2026, of his first message under a card: "I clicked on discuss and typed, dont remember
    /// where", and his words went to the chat's box): a key that the chat would send to its box goes to that field
    /// (`FleetView.typeIntoBox`), and `clarifyKeys` tells the field to take the keyboard. Memory only.
    var clarifying: (need: Int, words: String)?
    /// **The open Needs clarification field of a chat (`clarifying`) has not had the cursor yet**: the id of its need,
    /// set when the owner opens the field (`NeedAnswerBox.openClarify`), and cleared when the field first takes the
    /// cursor or its card closes the route (`leaveClarify`). Another end of the route (a 422, another fleet) can leave
    /// it set: the rule compares it with the route's need, so it then holds nothing. Memory only.
    var clarifyAwaitsCursor: Int?
    /// A count that the open Needs clarification field of a chat watches: at each change it takes the keyboard.
    var clarifyKeys = 0

    /// **A chat's box leaves the keyboard to a card's Needs clarification field only while that field waits for its
    /// first cursor** (`FleetView.boxLeavesKeys`, when the window comes back and when a correction ends): the owner's
    /// case of 21 November 2026 ("I clicked on discuss and typed"), where the keys came before the field was drawn. A
    /// field that had the cursor and lost it (the owner clicked or selected elsewhere) holds nothing there: the box
    /// takes the keyboard, as the owner's rule of 16 November says, so that words typed after ⌘Tab do not go to a card
    /// that can be out of view, whose Return sends them as a clarification. At other times, a key typed with no cursor
    /// still goes to the open field (`FleetView.typeIntoBox`). A card of another chat holds nothing
    /// (`NeedClarify.field`).
    func clarifyHoldsBox(chat name: String) -> Bool {
        guard let open = clarifying, clarifyAwaitsCursor == open.need else { return false }
        return NeedClarify.field(open: open.need, chat: name, needs: state?.needs ?? []) != nil
    }
    /// A message of one agent's chat that the chat scrolls to as it shows, then forgets: a match of the search card
    /// (`SearchPalette`, "In messages").
    var chatFocus: ChatFocus?
    var secretRefusals = 0
    /// Add secret over the window, from a chat's key button or from the guard of a pasted key: memory only, because a
    /// pasted key is in it until the form takes it.
    var secretForm: SecretPreset? {
        didSet { if oldValue != nil, secretForm == nil { markRepliesSeen() } }     // it covered the chat (`chatCover`)
    }
    /// **A secret's own card over the page where he is** (`showSecret(named:)`, `SecretsPage(card:)`): the key badge of
    /// a request's card opens it. Memory only. A change of page closes it (`destination`), and nothing else moves: Done,
    /// Esc and a click outside leave him on the page that he was on.
    var secretCard: SecretCard? {
        didSet { if oldValue != nil, secretCard == nil { markRepliesSeen() } }     // it covered the chat (`chatCover`)
    }
    /// The question of the guard of a pasted or typed key, for one composer.
    var heldKey: HeldKey?
    var editingMessage: OwnerMessage?
    var editText = ""
    /// **Each correction that opens is one of its own** (`beginEdit`): the guard of a key keeps his "Keep it" for it
    /// alone (`correctionKey`), and a press that waits goes only while it is still open (`sendEdit`). A new correction
    /// of the same message is another one.
    var editID = UUID()
    /// Deactivate from an agent's row (`AgentMenu`): its Runs on takes it when it opens, and clears it.
    var agentAction: AgentActionRequest?
    /// Delete… from an agent's menu: its confirmation stands over the window until he answers it (`AgentDeleteCard`).
    var deleting: AgentDeleteRequest? {
        didSet { if oldValue != nil, deleting == nil { markRepliesSeen() } }       // it covered the chat (`chatCover`)
    }
    /// **Shared agent task-cost drilldown modal** (`AgentTasksModal`): opened from `Agents` and `Settings › Stats`.
    var agentTasks: AgentTasksCard? {
        didSet { if oldValue != nil, agentTasks == nil { markRepliesSeen() } }     // it covered the chat (`chatCover`)
    }
    /// Opens the shared agent task-cost drilldown modal for `agent` without navigating away.
    func showAgentTasks(_ agent: String, period: Int = 30) {
        agentTasks = AgentTasksCard(agent: agent, initialPeriod: period)
    }
    /// The knowledge file whose text Settings › Knowledge opens, asked by the eye of a file's card on an agent's Can use
    /// or by a press of the file's badge in a request's words (`openCardLink`): the page takes it when it shows, and
    /// clears it.
    var knowledgeRead: String?
    var agentDrafts: [String: String] {
        didSet { noteDraft("agentDrafts") }
    }
    /// **The words of each task's guidance box** (`TaskSteering`), by its key (`stageKey(task:database:)`): the store's,
    /// as a chat's draft is, so a guidance that a later read confirms also empties its box (`finish`), and a second
    /// press cannot send it again.
    var guidanceDrafts: [String: String] = [:]
    /// **The words of each card's feedback box** (`FeedbackBox`), by its key (`stageKey(about:database:)`): what the
    /// message is about, so the draft of a task's or a job's card stays through a change of the card's level and a
    /// close of the card, as a guidance's draft stays with its task, and the hub's receipt empties it (`finish`).
    var feedbackDrafts: [String: String] = [:]
    /// **The words of each ask's chat field** (`AskComposer`; owner feature `ask_follow_ups`), by its key
    /// (`stageKey(ask:)`): its own, never the agent's chat draft, so a message from the card and the chat's words stay
    /// apart; the hub's receipt empties it (`finish`), and a refused login text empties them all, as a card's feedback.
    var askDrafts: [String: String] = [:]
    /// **Compact quoted reply chips staged in each composer**, keyed by its composer key (`stageKey(agent:)`,
    /// `stageKey(task:database:)`, `stageKey(about:database:)`, `stageKey(ask:)`): the owner's approval of 2 December
    /// 2026 (`chat-quote-reply-2026-12-02`). Sent as Markdown blockquotes with the composer's message, cleared on
    /// dispatch (`takeWords`) and restored if the hub refuses (`giveBackWords`).
    var stagedQuotes: [String: [ChatQuote]] = [:]
    /// Set to a composer's key when the owner adds a quote with an empty inline reply, so that composer focuses at once.
    var quoteFocusComposer: String?
    @ObservationIgnored var jobsKept: (reading: Int, jobs: [Int: Job])?
    /// The last table of `agentTags(except:)`, with the key of what it was made of.
    @ObservationIgnored var tagBook: (key: Int, tags: AgentTags)?
    /// How long an upload stays the file that its number names (`StagedFile.uploadStaysFor`).
    static let uploadStaysFor = StagedFile.uploadStaysFor

    /// The files whose keeping is being sent now, so a second press cannot send a second command.
    var keeping: Set<Int> = []

    var addressText: String
    var hub: URL {
        // another hub, also "Start again" (`forgetFleet`): no words of the hub before stay in memory, and no read of it
        // that is on its way comes in (`hubGeneration`)
        didSet {
            guard oldValue != hub else { return }
            copies.show(hub: hub, database: state?.db)
            hubGeneration &+= 1
            MessageText.clearCache(); appliedMask = nil
        }
    }
    /// **One more at each other hub, at each connect and at each "Start again"** (`connect`, `forgetFleet`): a read that
    /// began before one of them comes in no more (`readState`), also when the store is at the same hub's address again.
    @ObservationIgnored var hubGeneration: UInt64 = 0
    /// **The next cursor read takes a whole snapshot** (`connect`, `forgetFleet`): an abandoned read that moved the
    /// cache's cursor or mask before `hubGeneration` moved cannot leave the window behind on an empty delta.
    @ObservationIgnored var forceWholeRead = false
    var outboxQueue = OutboxQueue()
    var refreshing = false { didSet { syncFreshness() } }
    var connectionError: String? { didSet { syncFreshness() } }
    /// **What the marks of freshness read, worked out at each change of what they are made of** (`syncFreshness`):
    /// `isFresh`, `marksMove`, `answersWrites`, `writesNow` and `connectionLabel` read this alone, so a read of the hub
    /// that changes none of them draws no view again. Every view that read them drew again every three seconds.
    var freshness = FreshnessState(isFresh: false, marksMove: false, answersWrites: false, writesNow: false,
                                   hasAnswered: false, connecting: false)
    /// The task that ends the 12 seconds of writes after the hub's last answer at that moment (`watchWrites`).
    @ObservationIgnored var writesEnd: Task<Void, Never>?
    /// One more at each change of the kind of the last read's failure (`lastReadError`), which the link watches
    /// (`SetupChannel.watch`).
    var readErrorToken = 0
    @ObservationIgnored var lastErrorKind = ReachFacts.ReadKind.none
    /// The reads of `/ui/state` that failed in a row; the connection error waits for enough of them (`HubReach.tells`).
    @ObservationIgnored var failedReads = 0
    /// Why the last read of `/ui/state` failed, or nil after one that answered: the first run tries again only a hub
    /// that refused at once (`HubReach.worthAgain`).
    @ObservationIgnored var lastReadError: Error? {
        didSet {
            let kind = ReachFacts.readKind(lastReadError)
            if kind != lastErrorKind { lastErrorKind = kind; readErrorToken &+= 1 }
        }
    }
    /// **The last read of `/ui/state` failed**: the reading is old because the hub refused or did not answer, which is
    /// the connection's notice and never "This reading of your fleet is old" (one cause, one notice).
    var readsFail = false
    /// **The old-reading notice, once it stood, stays** until a read answers or the hub's own notice takes its place (fix
    /// round 3, item 17): a read that hangs fails only at its 10-s limit, and the notice went then, about 20 s before the
    /// hub's own came, so that nothing but the Settings dot said the reading was old.
    var staleNoticeStood = false
    /// The agent that Add agent has just added: its setup page says "Adding <Name>" until its first reading.
    var addedAgent: String?
    /// **The agents this Mac saw with no server of their own** (hub feature `manager_server`: the manager of a new
    /// fleet), as hub address, hub generation and name: their setup goes on after the press that gives them one, through
    /// the install and the sign-in, until they run (`AgentSetupFlow.places`). This Mac keeps them, so an app that starts
    /// again during an install of minutes opens on that install, and not on a chat that cannot answer yet.
    var unplaced = Set(AppDefaults.store.stringArray(forKey: "unplacedAgents") ?? []) {
        didSet { AppDefaults.store.set(unplaced.sorted(), forKey: "unplacedAgents") }
    }
    /// **He went on from "Name your manager" in the manager's own setup**, on this run of the app and for this hub
    /// generation: the page of the fleet's servers is next, until the hub keeps a step (`ManagerSetupStart`). Back on
    /// that page takes it away.
    var namedManagers: Set<String> = []
    /// **A manager that gets its name in its own setup** (`HubClient.nameManager`): the page that shows it goes to its
    /// new name in the same step as the reading that has that name (`notePlacing`), so that no chat of an agent that is
    /// not there shows between the two.
    @ObservationIgnored var renamedManager: ManagerRenameNote?
    /// **The server that joined for an agent with no server yet**, by the same key: the setup gives it that server with
    /// its provider. This Mac keeps it, so an app that starts again between the join and that command goes on with that
    /// server, and does not open on the server's page, where a press would make another server.
    var joinedFor = AppDefaults.store.dictionary(forKey: "serversJoinedFor") as? [String: String] ?? [:] {
        didSet { AppDefaults.store.set(joinedFor, forKey: "serversJoinedFor") }
    }
    /// **The AI provider that he chose for an agent with no server yet**, by the same key (the owner, 16 November 2026:
    /// "agent onboarding should ask first for the name and AI provider before the server page"): the setup gives it to
    /// the agent with its server, as soon as that server is there. This Mac keeps it, so an app that starts again
    /// between the press and the server goes on to the server, and does not ask for the provider again.
    var providerFor = AppDefaults.store.dictionary(forKey: "providersChosenFor") as? [String: String] ?? [:] {
        didSet { AppDefaults.store.set(providerFor, forKey: "providersChosenFor") }
    }
    /// Its own key: `MadeServers` keeps a list of another form under "serversMadeFor".
    var madeFor = AppDefaults.store.dictionary(forKey: "firstRunServerFor") as? [String: [String]] ?? [:] {
        didSet { AppDefaults.store.set(madeFor, forKey: "firstRunServerFor") }
    }
    /// **A write that its own row says it waits for** (fix round 3c, the lead's call): the request, and the agent's part
    /// whose row says "The hub has not answered." with its Try again. The window's request line leaves that write out on
    /// that part, so one unanswered save is said once; on any other page, and for every other write, the line says it.
    var pendingInItsRow: (id: UUID, agent: String, tab: AgentTab)?
    /// **A read has taken more than eight seconds, and none has answered since** (`readPatience`; fix round 3b, item
    /// 17). It outlives the read that failed: the notice never goes before an answer. Only the launch's first read
    /// makes the reading old with it: while the app runs, a slow read is part of one break of the hub
    /// (`StateReading.limit`), and the end of the break says it (`watchBreak`).
    var readHeld = false { didSet { syncFreshness() } }
    /// The reads of `/ui/state` so far, to tell the one on its way from the next.
    @ObservationIgnored var readCount = 0
    /// How long this hub's last answered read took. **A read is held after eight seconds, or after twice that time on
    /// a hub whose reads take longer**, so a slow hub's reading does not turn old for part of every read (fix round 3b).
    @ObservationIgnored var lastReadTook: Duration = .zero
    /// **How long a read of the fleet's state goes before its reading is old: eight seconds** (`StateReading.patience`;
    /// the owner, 27 October 2026: "never for one short break"; and 10 November 2026: "loading certain screens like
    /// Servers flicker before they are fully loaded"). It was one second, from when a read took 80 ms. A read of his
    /// fleet's state now takes 0.7 s, and under load on this Mac 2 to 7 s for some reads: each of those put the notice
    /// "This reading of your fleet is old" over the page and drew every mark of every page as its last reading, for the
    /// rest of that read, and then took both away (seen on his own app on 10 November 2026: once in 150 s, for 2 s). A
    /// reading that is 3 to 11 seconds old while its read goes on is no news. Since 17 November 2026 this holds the
    /// launch's first read only: a slow read of a running app is part of one break (`StateReading.limit`).
    static let readPatience: Duration = .seconds(StateReading.patience)
    var sendError: String?
    var storageError: String?
    /// **The system's own words behind a line of this Mac's** (T-35), for its hover and for a problem report: the line
    /// says what failed in a few plain words. Kept with the line it explains, so a later line never shows them.
    var storageCauses: (words: String, cause: String)?
    /// When the hub last answered. Observed for Settings › System status's "last refresh" alone (`HealthView`): the
    /// marks of freshness read `freshness`, which changes only when one of them changes.
    var lastSuccess: Date? { didSet { syncFreshness() } }
    /// The end of the last read, and of a break (`watchBreak`): the marks of freshness are worked out again then.
    @ObservationIgnored var clock = Date() { didSet { syncFreshness() } }
    var lastReceipt: SendReceipt?
    @ObservationIgnored var sendReceiptsByScope: [OutboxScope: SendReceipt] = [:]
    /// **What came of a request whose caller waits for it** (R23), by the request's first number (`awaited`): the hub's
    /// own receipt or a read that holds it confirmed it (`confirmedIDs`), with the receipt of a command (`controlReceipts`,
    /// by the number that went, also after a 409's new one, `rebasedIDs`). Its caller takes them once, and they go
    /// (`outcome(of:)`): no receipt of a command waits here for another caller, and a code that a receipt carries stays
    /// in memory only until its caller has it. A request that leaves without them (refused, dropped behind a refusal of
    /// login text, gone with its hub) was not sent.
    @ObservationIgnored var awaited: Set<UUID> = []
    @ObservationIgnored var confirmedIDs: Set<UUID> = []
    @ObservationIgnored var controlReceipts: [UUID: ControlReceipt] = [:]
    @ObservationIgnored var rebasedIDs: [UUID: UUID] = [:]
    /// The callers that wait for their request's outcome in a lane (`LaneWaiters`).
    @ObservationIgnored var laneWaiters = LaneWaiters()
    /// The writers that wait for their turn in a lane (`writable(in:)`), in the order in which they came. Observed: a
    /// writer that waits wakes when the one before it leaves the line (`turn(in:)`, `nextChange(of:)`).
    var admission: [OutboxScope: [UUID]] = [:]
    /// **The words that a request took out of its box when it was saved** (`takeWords`), by its number: they go back
    /// to the box when the hub refuses the request and the box is still empty (`giveBackWords`).
    @ObservationIgnored var takenWords: [UUID: TakenWords] = [:]
    var draft: String {
        didSet { noteDraft("managerDraft") }
    }
    var answers: [String: String] {
        didSet { noteDraft("answerDrafts") }
    }
    /// **The drafts go to the disk half a second after his last key, not at each key** (`noteDraft`, `flushDrafts`): the
    /// keys that wait, and the write that waits for them.
    @ObservationIgnored var dirtyDrafts: Set<String> = []
    @ObservationIgnored var draftSave: Task<Void, Never>?
    /// Owner feature `attachments`: the files that the owner picked for each composer, by its key. They are kept
    /// across a restart, as the drafts are; the bytes of a file that is not on the hub yet wait beside the Outbox,
    /// so nothing is lost and nothing is sent twice. The phone keeps them the same way (`MobileStore`).
    var staged: [String: [StagedFile]] = [:]
    var uploading: Set<UUID> = []
    /// The send of each upload that runs now, by the file's own number: the X of a file that goes up stops it
    /// (`removeStaged`).
    @ObservationIgnored var uploadSends: [UUID: Task<MessageAttachment, Error>] = [:]
    /// The composers whose files go up now, one after the other (`sendStaged`).
    @ObservationIgnored var stagedSenders: Set<String> = []
    /// **What went wrong with a file he picked, in the composer he picked it for and in no other** (T-14). One line
    /// for the whole app said "This file did not come." in every chat's composer, Atlas's too, when one picture of
    /// one message in Manager's chat did not load while the hub was away.
    var fileErrors: [String: String] = [:]
    var fileCauses: [String: (words: String, cause: String)] = [:]
    /// The files of messages whose read failed: each one's own tile says "Not loaded", and it is read again when the
    /// hub answers (`MessageFilesView`).
    var unloadedFiles: Set<Int> = []
    /// What went wrong when he opened or kept one file of a message, on that file's own tile.
    var fileProblems: [Int: String] = [:]
    /// The bytes of the files that the chat shows, by attachment number, oldest first.
    @ObservationIgnored var picturePreviews = PicturePreviews()
    /// The bytes of the 16 files that the chat read last, each checked against its size and SHA-256 (`AttachmentCache`).
    /// Not observed: a picture watches its own file's signal (`heldBytes`), so the bytes of one file draw no other.
    @ObservationIgnored var fileBytes = AttachmentCache(limit: 16)
    /// One signal for each file that a view drew, by attachment number: a change of that file's bytes moves it.
    @ObservationIgnored var fileSignals: [Int: FileLoadSignal] = [:]
    var fileReads: Set<Int> = []
    /// The read of each file on its way, which every caller of `load` awaits: the one way a file is read, so a second
    /// caller never starts a second read and never looks again on a clock (`bytes(of:)`).
    @ObservationIgnored var fileLoads: [Int: Task<Void, Never>] = [:]
    /// The hub and the database whose files this store holds, and one more at each change of them: a picture reads
    /// its file again at a change (`PictureTile`), also when the new database has the same file under the same number.
    @ObservationIgnored var filesFleet: String?
    var filesGeneration = 0

    let client = HubClient()
    /// The cursor's cache of the hub that this Mac reads (`CursorCache`), in the folder of its kept readings.
    @ObservationIgnored lazy var cursorCache = CursorCache(folder: readingsFolder, view: .desktop)
    var indexedHeads: [String: String] = [:] { didSet { indexedHeadsVersion &+= 1 } }
    let knowledge = KnowledgeClient()
    let outbox: Outbox
    /// Where the bytes of a file that is not on the hub yet wait, beside the Outbox.
    let stagedDirectory: URL
    let installation: String
    var polling: Task<Void, Never>?

    // MARK: Live changes (owner feature `live_changes`)

    /// The page loops' one alarm clock: a wake ends every nap that is on (`nap`).
    let wakes = PageWakes()
    /// The reads of `/ui/state`: one that is asked for while one is on its way runs once more, and none is dropped.
    let reads = RunAgain()
    /// When the last read of `/ui/state` ended, on a clock that only goes forward. The read on the clock counts from it.
    @ObservationIgnored var lastRead: TimeInterval?
    /// The hub's token in the newest read of `/ui/state`.
    @ObservationIgnored var stateToken: LiveToken?
    /// **The engine that follows the hub's changes** (`StoreEngine`, the iPhone's too): the stream or the wait, its
    /// frames for the next read, and at most one wake in two seconds.
    let engine = StoreEngine()
    /// This store's count of its calls to the engine, which only grows (`StoreEngine.follow`, `stop`).
    @ObservationIgnored var engineOrder = 0
    /// The observer of `HubWrites`: a write of this Mac got its answer.
    @ObservationIgnored var writes: NSObjectProtocol?

    // MARK: The ended tasks that a read of the state leaves out (`OlderTasks`; owner API 1.254)

    /// The blocks of older tasks that this Mac holds for this hub: each reading is its window read joined with them
    /// (`OlderTasks.join`), so the pages draw every task, as they did when the hub sent every task in each read.
    @ObservationIgnored var older = OlderTasks()
    /// The newest window read as the hub gave it, which a block that comes later is joined to.
    @ObservationIgnored var lastWindow: HubState?
    /// The window from which the next read asks only the changes (owner API 1.370, `StateChanges.ask`), or nil.
    @ObservationIgnored var stateWindow: StateChanges.Window?
    /// The Mac's uptime at the last whole window (`StateChanges.wholeDue`), at the last changes answer that did not
    /// apply or decode (`StateChanges.paused`), and at the last fault of the cursor's cache (`dropCache`). Not private:
    /// a test moves them back in time.
    @ObservationIgnored var lastWholeRead: TimeInterval?
    @ObservationIgnored var changesFailedAt: TimeInterval?
    @ObservationIgnored var cacheFailedAt: TimeInterval?
    /// The one read of the blocks that runs now, with its number (`BlockFlight`): a read that `forgetOlder` ended takes
    /// no block and clears no handle of a later read. And when a block that a read took last came to the pages.
    @ObservationIgnored var olderFlight = BlockFlight()
    @ObservationIgnored var olderShown = ContinuousClock.now
    /// One more at each block that a read takes, of older tasks or of older rows; and its value at the last state that
    /// the pages drew (`state`). Equal, the blocks are the ones that the state was joined with (`showOlder`).
    @ObservationIgnored var blocksTaken = 0
    @ObservationIgnored var blocksDrawn = 0
    /// The newest write or removal of a block's file, each after the one before it: a later answer of a block is
    /// never under an earlier one on the disk, and `forgetFleet` removes the folder again after the last of them.
    @ObservationIgnored var olderWrite: Task<Void, Never>?
    static let olderLog = Logger(subsystem: "com.founderizer.app", category: "older-tasks")

    // MARK: The items, reports and messages that a read of the state leaves out (`OlderRows`; owner API 1.258)

    /// The blocks of older Needs-you items, reports and messages that this Mac holds for this hub, which each reading
    /// joins after the blocks of older tasks (`joined`), so the pages draw every row, as they did. Their read runs as
    /// the tasks' does, and their files go after the same writes (`afterOlderWrites`).
    @ObservationIgnored var olderRows = OlderRows()
    @ObservationIgnored var olderRowsFlight = BlockFlight()
    /// The hub generation whose read of the lists of older rows failed (not one block's answer): a new generation's
    /// marks of seen replies then wait no longer for every report (`markRepliesSeen`).
    @ObservationIgnored var rowsReadFailed: String?

    // MARK: The last reading, kept between launches

    /// Where the last reading of each hub address waits for the next launch.
    let readingsFolder: URL
    /// The newest reading that is not on disk yet, with its file, and when a reading was last written.
    @ObservationIgnored var unwrittenReading: (data: Data, file: URL)?
    @ObservationIgnored var readingWritten: Date?
    /// The newest readings kept for the next launch that are not on disk yet, by their kind, with their files: they are
    /// written with the fleet's (`keepForNextLaunch`).
    @ObservationIgnored var unwrittenKept: [String: (data: Data, file: URL)] = [:]
    /// **The health reading this Mac kept from its last launch** (`FleetHealth.kept`), for the hub generation of the
    /// reading kept with it: the Settings dot draws from it until this launch reads the health (`settingsDot`). **A
    /// health read of this launch that fails takes it away** (`KeptReading`; review B, round 4): the dot showed the last
    /// launch's warnings until System status or Servers read the health again.
    var keptHealth = KeptReading<FleetHealth>()
    /// **The releases reading this Mac kept from its last launch** (`ReleaseState.kept`), for the hub generation of the
    /// reading kept with it: the sidebar's Update row draws from it until this launch reads the releases (`updateWaits`).
    /// **A releases read of this launch that fails takes it away** (`KeptReading`; review A, rounds 4 and 5): the row
    /// stood 300 s more, until the next read, for a release that may have been taken meanwhile. The hub's revision does
    /// not take it away: it is the head of the fleet's configuration branch, which every setting and every delivered
    /// task output moves, and a waiting release's row went at the health read and came back at the releases read.
    var keptReleases = KeptReading<ReleaseState>()

    /// A final save on quit and a removal by Start again must follow each earlier save.
    let readingWrites = DispatchQueue(label: "com.founderizer.app.kept-readings", qos: .utility)
    /// The observer of the app's quit, which writes the newest reading.
    @ObservationIgnored var quitting: NSObjectProtocol?
    /// **When the Mac last woke from sleep**, and its observer: a page's reads that failed before it count from then
    /// (`pageReadingIsOld`), as the break of the hub does (`sinceAnswer`), so a Mac that wakes starts no break; and
    /// an agent's work moves again only by an answer after it (`marksMove`).
    var wokeAt: ContinuousClock.Instant? { didSet { syncFreshness() } }
    @ObservationIgnored var waking: NSObjectProtocol?

    /// The complete disk cache for this launch, ready before the first live window can need a later block.
    @ObservationIgnored var launchHistory: Task<(OlderTasks, OlderRows), Never>?

    init(pageWrites: NotificationCenter = .default) {
        readings = PageReadings(center: pageWrites)
        // **A launch's `-hubAddress` that is no hub address stops the app** (review B9, fix round 2): it fell back to his
        // own hub without a word, so a test copy with a typo in it read his real fleet, and could write to it.
        if let asked = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["hubAddress"] as? String,
           (try? HubClient.address(asked)) == nil {
            fatalError("-hubAddress \(asked) is not a hub address. Founderizer stops here rather than read another hub.")
        }
        // AppFolders selects the live domain only for the installed app or --connect-live-fleet.
        let kept = AppDefaults.store.string(forKey: "hubAddress").flatMap { address -> String? in
            guard let url = try? HubClient.address(address), AppFolders.build.permitsHub(url) else { return nil }
            return address
        }
        let address = kept ?? HubClient.defaultAddress
        // The field of the hub's address is empty on a Mac that was never given one: the address of no hub is not a
        // thing to show or to correct (the onboarding test of 13 November 2026, Settings › System status).
        addressText = kept ?? ""
        let installationID = AppDefaults.store.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        AppDefaults.store.set(installationID, forKey: "installationID")
        installation = "founderizer-swift/1/\(installationID)"
        hub = (try? HubClient.address(address)) ?? (try! HubClient.address(HubClient.defaultAddress))
        draft = AppDefaults.store.string(forKey: "managerDraft") ?? ""
        agentDrafts = AppDefaults.store.dictionary(forKey: "agentDrafts") as? [String: String] ?? [:]
        answers = AppDefaults.store.dictionary(forKey: "answerDrafts") as? [String: String] ?? [:]
        // Settings and rules save themselves now: no profile draft is kept, and the drafts of earlier versions go.
        AppDefaults.store.removeObject(forKey: "profileDrafts")
        if let seen = AppDefaults.store.dictionary(forKey: "chatRepliesSeen"), let context = seen["context"] as? String,
           let replies = seen["seen"] as? [String: Int] {
            seenContext = context; seenReplies = replies
        }
        let folder = AppFolders.app
        outbox = Outbox(file: folder.appendingPathComponent("pending.json"))
        stagedDirectory = folder.appendingPathComponent("staged")
        readingsFolder = folder
        hubAnsweredBefore = Self.answeredHubs.contains(hub.absoluteString)
        welcomeGate = hubAnsweredBefore ? .stands : .none
        if let kept = AppDefaults.store.data(forKey: "stagedFiles"),
           let files = try? JSONDecoder().decode([String: [StagedFile]].self, from: kept) {
            staged = files
        }
        do { outboxQueue = OutboxQueue(loaded: try outbox.loadAll()) }
        catch { storageFailed(String(l10n: "Cannot read the saved request. Sending is blocked."), cause: error) }
        notifications.openRequest = { [weak self] context, id in
            guard let self, let state = self.state,
                  context == FleetNotifications.context(hub: self.hub, database: state.db) else { return }
            // The page that it opens is the one in front: no card stands over it.
            if let id {
                guard state.needs.contains(where: { $0.id == id }) else { return }
                self.closeDetail(); self.destination = .needs; self.selectedNeed = id
            } else { self.closeDetail(); self.destination = Self.home(state) }
        }
        // **Every write wakes the page loops as soon as its answer comes**: the outbox's sends, the saves, and every
        // POST a page makes itself, through any client of the hub. It is the owner's own action, so no cap holds it
        // back.
        writes = NotificationCenter.default.addObserver(forName: HubWrites.answered, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in self?.wakes.wake() }
        }
        // **The window as he left it, in its first frame** (T-07): the last reading of this hub that this Mac kept.
        // The launch's first read replaces it; until that read answers, fails or has taken eight seconds it is not old
        // (`isFresh`), so nothing on the page marks it for the moment it stands.
        // Each kept file is read only when it is a regular file of a reading's size, with no wait (`KeptFile`):
        // these reads hold the window's first frame. What is not read is no kept reading: the window waits for the
        // hub's first answer, as on a Mac that kept none.
        if let bytes = KeptFile.bytes(of: lastReadingFile, atMost: HubState.maximumBytes),
           let data = KeptWindow.restored(bytes), let kept = try? HubState.decode(data) {
            let published: HubState?
            if kept.seq != nil, let model = try? cache(at: hub),
               let live = try? HubState.decode(model.projection()), live.db == kept.db,
               let seq = live.seq, let heads = try? model.indexedHeads() {
                indexedHeads = heads
                if indexedCache(for: live) != nil, let snapshot = try? model.version(.init(db: live.db, seq: seq)) {
                    lastWindow = live
                    published = live.withHistory(snapshot, previous: nil, changed: nil)
                    chatTimeline = ChatTimeline(database: model)
                    timelineMark = TimelineMark(live, cache: model)
                } else { published = nil }
            } else { published = nil }
            if let published { state = published }
            else {
                let files = KeptHistory(window: kept, hub: hub, folder: readingsFolder, tasks: true, rows: true)
                let first = KeptHistory.read(files.needed)
                if kept.older_tasks?.isValid == true { older = OlderTasks(kept: first.tasks, db: kept.db) }
                if kept.older_rows?.isValid == true { olderRows = OlderRows(kept: first.rows, db: kept.db) }
                if !files.later.isEmpty {
                    let db = kept.db, hasTasks = older.db == kept.db, hasRows = olderRows.db == kept.db
                    launchHistory = Task.detached(priority: .utility) {
                        let rest = KeptHistory.read(files.later, priority: .utility)
                        return (hasTasks ? OlderTasks(kept: first.tasks + rest.tasks, db: db) : OlderTasks(),
                                hasRows ? OlderRows(kept: first.rows + rest.rows, db: db) : OlderRows())
                    }
                }
                lastWindow = kept
                let shown = joined(kept, shown: nil)
                state = shown
                var timeline = ChatTimeline()
                // The joined reading's lines: the window's and those of the blocks of older rows that this Mac kept.
                if timeline.update(messages: shown.messages, reports: shown.reports) { chatTimeline = timeline }
            }
            // the mark of its words, of its cache or none known (`settleWords`)
            if let db = state?.db { settleWords(db: db, whole: false) }
            keptHealth = KeptReading(KeptFile.bytes(of: keptFile("health"), atMost: KeptFile.largestReading)
                .flatMap { FleetHealth.kept($0, database: kept.db) })
            keptReleases = KeptReading(KeptFile.bytes(of: keptFile("releases"), atMost: KeptFile.largestReading)
                .flatMap { ReleaseState.kept($0, database: kept.db) })
            updates.start(kept: KeptFile.bytes(of: keptFile("app-update"), atMost: KeptFile.largestReading).flatMap(WaitingBuild.kept))
        }
        chooseHome()
        quitting = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                                          queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeReading(now: true) }
        }
        waking = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wokeAt = .now }
        }
        // The link's answers come from this store (`SetupChannel`, which listens from the app's start).
        SetupChannel.shared.attach(self)
        // Work that runs in this start passes the welcome page of an unfinished setup (`welcomeCovers`).
        watchWork()
        syncFreshness()
    }

    /// The Mac's uptime at the hub's last answer of this launch (`sinceAnswer`).
    @ObservationIgnored var answeredUptime: TimeInterval? { didSet { syncFreshness() } }
    /// When the read that brought the hub's last answer of this launch began, on the clock that counts the Mac's sleep
    /// (`marksMove`): an answer to a read sent before the sleep is from before the wake.
    @ObservationIgnored var lastAnswer: ContinuousClock.Instant? { didSet { syncFreshness() } }
    /// **When the hub's last answer of this launch came, on the clock that counts the Mac's sleep and never goes back**
    /// (`answersWrites`, `writesNow`): a write never goes on a reading from before the Mac slept, and a wall clock that
    /// is set back does not let one go on an old reading. `lastSuccess` stays the wall clock's time for the pages.
    /// Not observed: the marks read it through `freshness` (`syncFreshness`, and `watchWrites` at the end of its 12
    /// seconds), which a writer that waits for an answer observes (`nextChange(of:)`).
    @ObservationIgnored var answeredAt: ContinuousClock.Instant? { didSet { syncFreshness(); watchWrites() } }
    /// The task that says the hub at the end of a break with no answer (`watchBreak`).
    @ObservationIgnored var breakEnds: Task<Void, Never>?
    /// How long after the hub's last answer the app still writes (`answersWrites`, `writesNow`), on the continuous clock (`answeredAt`).
    static let writesWithin: TimeInterval = 12
    func start() {
        guard polling == nil else { return }
        launchQuiet = Task { [weak self] in
            do { try await Task.sleep(for: LoadingLine.quiet) } catch { return }
            self?.launchQuietPassed()
        }
        // The app owns polling; closing its window must not stop owner notifications. A store that went ends it: its
        // loop read nothing more and slept on for ever.
        polling = Task { [weak self] in
            while !Task.isCancelled {
                var wait = LiveChanges.poll
                do {
                    guard let self else { return }
                    // The readings that a page judges against the hub's clock, every 15 seconds, beside the state's
                    // own read and on every page (`keepLive`).
                    self.keepLive(PagePrefetch.live)
                    // The fleet's own read every three seconds, **counted from the last read, whoever ran it**: a
                    // read that a change of the hub asked for takes the place of this one instead of adding one.
                    if self.untilRead == 0 { await self.refresh() }
                    // A new build of this app, read every 5 minutes and when he comes back, in place while he is away.
                    self.updates.tick(store: self)
                    // This app's crashes, to our own site while his Error reports switch is on, with nothing on a page.
                    ErrorReportsSender.shared.tick(store: self)
                    // The answer of the first run's page "Help improve Founderizer", to the hub, with nothing on a page.
                    FirstRunReportsSender.tick(store: self)
                    self.releasesTick()
                    // The Mac's language and name for the agents, once for each hub generation, with nothing on a page.
                    self.ownerProfileTick()
                    wait = self.untilRead
                }
                do { try await Task.sleep(for: .seconds(max(wait, 0.1))) } catch { return }
            }
        }
    }

    /// The launch's quiet second went by with no answer: the window draws (`launched`).
    func launchQuietPassed() {
        if launchPhase < .drawn { launchPhase = .drawn }
    }

    /// The launch's first read ended, with an answer or without one: the window draws, and the kept reading is current
    /// no more (`firstReadEnded`). Written once.
    func firstReadHasEnded() {
        guard launchPhase != .firstReadEnded else { return }
        launchPhase = .firstReadEnded
        launchQuiet?.cancel(); launchQuiet = nil
    }

    /// When the fleet's release was last read for the Update row.
    @ObservationIgnored var releasesRead: Date?

    /// The hub and generation whose name and language this launch has looked at (`ownerProfileTick`).
    @ObservationIgnored var profileLooked: String?

    // MARK: A reading waits while he scrolls

    /// The scroll views of chats, threads and knowledge files that move now, and the readings that wait for them
    /// (`ScrollHold`).
    @ObservationIgnored let scrollHold = ScrollHold()

    /// **How long a request's own files stay the files that it names**: each went up at most `uploadStaysFor` before
    /// its send (`freshFiles`), and the hub lets an uncarried upload go an hour after it went up, after which a later
    /// file can take its number. So a Try again later than this could carry another file.
    static let retryKeepsFilesFor: Double = 10 * 60

    /// **How often a message sends its gift again, and after how long**: a 409, 500, 502 or 503 of a gift
    /// (`refused_gift`, owner API 1.304) can follow a commit that landed, or a hub that was busy checking another file,
    /// and the same request again (its id, its words, its skills) is given from the same bytes and written once. After
    /// the last try the request stands as any message does: refused, with Discard and the hub's words, or with Try
    /// again; its skill stays in the box. A count, so a refusal that lasts (the agent's Shell box is off) ends.
    static let giftTries = 3
    static var giftPause: Duration = .seconds(2)
}
