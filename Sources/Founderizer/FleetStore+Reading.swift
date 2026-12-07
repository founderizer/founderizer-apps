import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// What the Mac's store works out once for each reading of the hub: the card's levels, the asks, the answered marks.
extension FleetStore {
    /// The card as a reading kept it, with the job levels that it worked out for it (`detailLevels`).
    func keepDetail(_ kept: (card: DetailCard, levels: DetailLevels)?) {
        if let kept { levelsCache = (kept.card, readingCount, kept.levels) }
        if kept?.card != detail { detail = kept?.card }
    }
    /// **The job levels of the card that shows, worked out once for each reading and each change of the card**
    /// (`DetailLevels`), as `asks` is read once for each reading: a job of the board is found by working out that whole
    /// board, and the card's two builds (`fleetModal`'s card as high as its content) and its back link read it at each
    /// draw.
    var detailLevels: DetailLevels? {
        guard let detail, let state else { return nil }
        if let kept = levelsCache, kept.card == detail, kept.reading == readingCount { return kept.levels }
        let levels = state.levels(of: detail, board: levelsBoard(state))
        levelsCache = (detail, readingCount, levels)
        return levels
    }
    /// **The board's reading for a card's job levels** (`HubState.levels(of:board:)`, R24b): the tasks of every job and
    /// thing of more than one task, and the tasks that opened a case, never the whole history, which a job or a work
    /// level read at each update of the hub while it showed. nil with no cache of this reading: the levels then read the
    /// reading itself.
    func levelsBoard(_ state: HubState) -> HubState? { extraBoard(of: state, including: state.caseOpeners) }
    /// **The board's reading of this reading, worked out once for it** (`baseBoardCache`; R24b): every task of a job or
    /// a thing of more than one task, the open ones and the ones that a hold or an outcome names, never the whole
    /// history. The jobs, the asks, his list "Asked by me", the subtasks' waits and the job columns read it. The read of
    /// the state works it out away from the main thread (`ReadingPrep`). The reading itself with no cache, or when its
    /// read fails.
    func baseBoard(of state: HubState) -> HubState {
        if let kept = baseBoardCache, kept.reading == readingCount, kept.state.db == state.db, kept.state.seq == state.seq {
            return kept.state
        }
        guard let cache = clientStateDB else { return state }
        guard let board = try? cache.boardReading(state, includeFoldedCount: false).state else {
            baseBoardCache = (readingCount, state, [])
            return state
        }
        baseBoardCache = (readingCount, board, Set(board.tasks.map(\.id)))
        return board
    }
    /// **The board's reading with the tasks `extra` too** (`ClientStateDB.boardReading`'s `including:`): the board itself
    /// when it holds them all, which is the common case, with no read of the cache; else a read of its own, once for each
    /// reading and each set of tasks. nil with no cache, or when that read fails: the caller then reads the reading.
    func extraBoard(of state: HubState, including extra: Set<Int>) -> HubState? {
        guard let cache = clientStateDB else { return nil }
        let base = baseBoard(of: state)
        if let kept = baseBoardCache, kept.reading == readingCount, extra.isSubset(of: kept.ids) { return base }
        if extraBoardsCache.reading != readingCount { extraBoardsCache = (readingCount, [:]) }
        if let kept = extraBoardsCache.byExtra[extra] { return kept }
        guard let read = try? cache.boardReading(state, including: extra, includeFoldedCount: false).state else { return nil }
        extraBoardsCache.byExtra[extra] = read
        return read
    }
    /// **The board's reading of this state, made once for each reading** (R24): the jobs' columns (`JobColumns.note`, at
    /// each reading), what he asked for (`asks`, `askedByMe`) and each task's subtask waits (`subtaskWaits`) all read
    /// it. Each of the four made its own, so each reading of the hub read the board up to four times over the whole
    /// history of the fleet. It is `baseBoard(of:)` of this state, which the read makes away from the main thread
    /// (`ReadingPrep`). The state itself on a hub with no cache, or when the cache cannot read it; nil with no reading.
    var boardState: HubState? { state.map { baseBoard(of: $0) } }
    struct BoardSliceKey: Hashable {
        let period: ActivityPeriod, agent: String?, includeFolded: Bool, limits: [ActivityColumn: Int]
    }
    /// **The Tasks page's board for its period, agent and page, made once for each reading and each such choice** (R24):
    /// the page made it at each of its draws. nil on a hub with no cache, or when the cache cannot read it.
    func boardSlice(period: ActivityPeriod, agent: String?, includeFolded: Bool, limits: [ActivityColumn: Int])
        -> (state: HubState, folded: Int, deferred: [ActivityColumn: Int])? {
        guard let state, let cache = clientStateDB else { return nil }
        let key = BoardSliceKey(period: period, agent: agent, includeFolded: includeFolded, limits: limits)
        if let kept = boardSlices[key] { return kept }
        let slice = try? cache.boardReading(state, period: period, agent: agent, includeFolded: includeFolded, limits: limits)
        if let slice { boardSlices[key] = slice }      // a reading that failed is tried again at the next draw
        return slice
    }
    /// **What he asked for (`HubState.asks`), read once for each reading**: an agent's chat reads it at each of its
    /// frames, and it walks every task of the fleet.
    var asks: [Ask] {
        // The view that asks reads `state`, so a new reading draws it again.
        guard let state else { return [] }
        if let askCache { return askCache }
        let read = baseBoard(of: state).asks
        askCache = read
        return read
    }
    /// **Each request's answered mark and the task that his answer let go on, worked out once for each reading**
    /// (`NeedRequestCard`, `NeedsBoard`; the owner, 25 November 2026: "scrolling Fleet Manager chat is SO slow"): a card
    /// read them several times at each of its draws, and each read searched every task of the fleet (3,010 on his), so
    /// each reading of the hub drew the manager's 16 cards for about 15 % of the 90 to 113 ms that it held the main
    /// thread, and the reading came in between two flicks of a scroll.
    func answered(_ need: OwnerNeed) -> (mark: AnsweredMark, task: FleetTask?) {
        // A view that asks reads `state`, so a new reading draws it again.
        guard let state else { return (need.answeredMark(in: nil, names: nameBook), nil) }
        if answeredCache.reading != readingCount { answeredCache = (readingCount, [:], [:]) }
        let key = AnsweredKey(need)
        if let kept = answeredCache.byNeed[key] { return kept }
        // each task by its number, once for each reading: the window, then its one row of the cache, never every task
        // of the history (R24b)
        func task(_ id: Int) -> FleetTask? {
            if let kept = answeredCache.tasks[id] { return kept }
            let found = state.task(id: id)
            answeredCache.tasks[id] = .some(found)
            return found
        }
        let answered = (mark: need.answeredMark(in: state, names: nameBook, found: task), task: need.task.flatMap(task))
        answeredCache.byNeed[key] = answered
        return answered
    }
    /// What `OwnerNeed.answeredMark(in:names:)` reads of a request, so a card given a request that differs from the
    /// reading's own copy gets its own mark.
    struct AnsweredKey: Hashable {
        let id: Int, task: Int?, teamState: String?, teamReason: String?, given: Bool, chosen: Int?, by: String
        init(_ need: OwnerNeed) {
            (id, task, teamState, teamReason) = (need.id, need.task, need.team_state, need.team_reason)
            (given, chosen, by) = (need.give != nil, need.chosen, need.by)
        }
    }
    /// **His list "Asked by me" (`HubState.askedByMe`), read once for each reading**, as `asks` is: the Tasks page and
    /// an ask's card read it at each of their frames, and it walks every task of the fleet. nil on a hub that does not
    /// keep the list, where the Tasks page shows no switch.
    var askedByMe: AskedByMe? {
        guard let state else { return nil }
        if let kept = askedByMeCache { return kept }
        let list = baseBoard(of: state).askedByMe
        askedByMeCache = .some(list)
        return list
    }
    /// **The agents whose open subtasks each task waits for (`HubState.subtaskWaits`), worked out once for each
    /// reading**: the row of each thing that he asked for and that waits reads it, in the chat (`ChatAskRow`) and in the
    /// panel's card Asked (`AskedCard`), and each read walked every task of the fleet (3,010 on his) at each draw.
    var subtaskWaits: [Int: [String]] {
        // The view that asks reads `state`, so a new reading draws it again.
        guard let state else { return [:] }
        if let subtaskWaitsCache { return subtaskWaitsCache }
        let read = baseBoard(of: state).subtaskWaits
        subtaskWaitsCache = read
        workedOut.subtaskWaits += 1
        return read
    }
    struct WaitingKey: Hashable { let agent: String, sending: Bool, fresh: Bool, answers: Bool }
    /// **The card Work of each agent's panel, made once for each reading** (`WorkCard`; the owner, 26 November 2026, of
    /// typing while the fleet's readings come in): the panel drew it again at each key that he typed, and each one walks
    /// every task of the fleet. **From the board's reading** (R24b), with the agent's routine results of the card's 72
    /// hours (`ClientStateDB.recentResults`) and the tasks that opened a case, which are every task that the card reads:
    /// never the whole history, which the panel beside a chat read at each update of the hub. **The read makes it ahead**,
    /// away from the main thread, where the board's reading alone makes it (`ReadingPrep.workCards`).
    func workCard(of agent: String) -> WorkCard? {
        // The view that asks reads `state`, so a new reading draws it again.
        guard let state else { return nil }
        if let kept = workCards[agent] { return kept }
        // the board itself when it holds the agent's recent results and the case openers already (`extraBoard`)
        var reading: HubState?
        if let cache = clientStateDB, let recent = try? cache.recentResults(owner: agent, since: state.time - WorkCard.window) {
            reading = extraBoard(of: state, including: state.caseOpeners.union(recent))
        }
        let card = WorkCard(reading ?? state, agent: agent, asks: asks)
        workCards[agent] = card
        workedOut.workCards += 1
        return card
    }
    /// How many times each piece of the work of one reading was worked out: a test holds each to one for each reading.
    struct WorkedOut: Equatable { var subtaskWaits = 0, waiting = 0, workCards = 0 }
    func drewChat(_ agent: String, entries: Int) { chatDraws[agent] = (chatDraws[agent]?.first ?? entries, entries) }
    /// The open task's thread as it was read last (`TaskActivity`). Its panel draws from it the files the task
    /// changed, its child agents and the runtimes and models it used, so a task opened again has them in its first
    /// frame, and one of another task or generation is never drawn.
    var taskActivity: TaskActivity? { currentTask.flatMap { reading(TaskActivity.name($0.id)) } }
    var taskFiles: [FileChange] { taskActivity?.files ?? [] }
    var taskChildren: [TaskChild] { taskActivity?.children ?? [] }
    var taskRuntimes: [Int: Set<String>] { taskActivity?.timeline.runtimes ?? [:] }
    var taskModels: [RuntimeModelUse] { taskActivity?.timeline.models ?? [] }
    /// **The badge of what his message is about, in the agent's chat** (`HubState.badge(about:jobs:)`, `AboutBadgeView`).
    /// A badge reads the jobs of the board of every agent (a job's name and mark, and whether later work took a task
    /// over), which are worked out once for each reading, and only when a message names a task or a job that the reading
    /// has: each draw of a message would work out the whole board again. They come from the board's reading, as `asks`
    /// does, never from the whole history, which an open chat with a badge read at each update of the hub (R24b).
    func aboutBadge(_ about: MessageAbout) -> AboutBadge? {
        guard let state else { return nil }
        return state.badge(about: about, jobs: jobsByTask(of: state))
    }
    func jobsByTask(of state: HubState) -> [Int: Job] {
        if let kept = jobsKept, kept.reading == readingCount { return kept.jobs }
        let jobs = baseBoard(of: state).jobsByTask
        jobsKept = (readingCount, jobs)
        return jobs
    }

    // MARK: The Needs-you items and the agents' presences, once for each reading (the window's sidebar and glyphs)

    /// **The Needs-you items of this reading, sorted out once for it** (`needsBook`): the sidebar, the glyphs and each
    /// chat read them at each draw. nil with no reading.
    func needsBookNow() -> NeedsBook? {
        // The view that asks reads `state`, so a new reading draws it again.
        guard let state else { return nil }
        if let kept = needsBook, kept.reading == readingCount { return kept }
        let open = state.needs.filter(\.isOpen)
        let book = NeedsBook(reading: readingCount, open: open, openIDs: Set(open.map(\.id)),
                             byAgent: Dictionary(grouping: state.needs, by: \.by),
                             openByAgent: Dictionary(grouping: open, by: \.by)
                                 .mapValues { list in list.sorted { ($0.raised, $0.id) < ($1.raised, $1.id) } })
        needsBook = book
        return book
    }
    /// The open Needs-you items, in the reading's order.
    var openNeeds: [OwnerNeed] { needsBookNow()?.open ?? [] }
    /// The numbers of the open Needs-you items.
    var openNeedIDs: Set<Int> { needsBookNow()?.openIDs ?? [] }
    /// Every Needs-you item that `agent` raised, open or answered, in the reading's order.
    func needs(by agent: String) -> [OwnerNeed] { needsBookNow()?.byAgent[agent] ?? [] }
    /// The open Needs-you items that `agent` raised, the oldest first.
    func openNeeds(by agent: String) -> [OwnerNeed] { needsBookNow()?.openByAgent[agent] ?? [] }

    /// **Each agent's presence and whether it thinks, worked out once for each reading and each value of what else they
    /// read** (`presenceKept`): whether the reading is current, whether work moves, and the chats whose message is on its
    /// way. The window's body read them seven times at each draw, and each sidebar row again: each read walks the
    /// reading's holds and outcomes for each agent (`ownerWaits`) and its requests (`ownKeyRequest`).
    func presenceBook() -> PresenceBook? {
        // A view that asks reads `state`, `freshness` and `outboxQueue` here, so a change of any of them draws it again.
        guard let state else { return nil }
        let fresh = isFresh, moves = marksMove, sendingChats = chatsSending()
        if let kept = presenceKept, kept.reading == readingCount, kept.isFresh == fresh, kept.marksMove == moves,
           kept.sendingChats == sendingChats { return kept }
        // `thinks(_:)` of each agent: its chat's wait, with its message on its way or not
        var thinkers = Set<String>()
        for agent in state.agents where chatWaiting(for: agent.name, onItsWay: sendingChats.contains(agent.name))?.moving == true {
            thinkers.insert(agent.name)
        }
        var glyphs: [String: AgentPresence] = [:], sidebar: [String: AgentPresence] = [:]
        for agent in state.agents {
            let open = openTasksByAgent[agent.name] ?? []
            let waits = state.ownerWaits(of: open), request = state.ownKeyRequest(of: agent.name)
            let thinking = thinkers.contains(agent.name)
            // The glyphs that move and have no store (the pill over a chat): work moves only by an answer of this wake.
            glyphs[agent.name] = agent.presence(isFresh: moves, serverTime: state.time, openTasks: open,
                                                holds: state.holds ?? [], waits: waits, request: request, thinking: thinking)
            sidebar[agent.name] = agent.presence(isFresh: fresh, serverTime: state.time, openTasks: open,
                                                 holds: state.holds ?? [], waits: waits, request: request, thinking: thinking)
        }
        let book = PresenceBook(reading: readingCount, isFresh: fresh, marksMove: moves, sendingChats: sendingChats,
                                thinks: thinkers, glyphs: glyphs, sidebar: sidebar)
        presenceKept = book
        return book
    }
    /// **The agents whose chat has his message on its way now** (`thinks`'s `onItsWay`, for each chat): none, with no
    /// look at a chat, while nothing is sent.
    func chatsSending() -> Set<String> {
        guard sending, let agents = state?.agents else { return [] }
        return Set(agents.map(\.name).filter { isSending(in: chatScope(for: $0)) && messageOnItsWay(to: $0) != nil })
    }
    /// The agents that think on his newest chat message, for the avatars (`thinks`).
    var glyphThinks: Set<String> { presenceBook()?.thinks ?? [] }
    /// **Each agent's usage bar (`UsageBar.bars`), worked out once for each reading and each freshness**: the panel
    /// beside a chat worked out the bars of every agent of the fleet at each of its draws, to show one of them.
    func usageBars() -> [String: UsageBar] {
        // A view that asks reads `state` and `freshness` here, so a change of either draws it again.
        let fresh = isFresh
        guard let state else { return [:] }
        if let kept = usageBarsKept, kept.reading == readingCount, kept.isFresh == fresh { return kept.bars }
        let bars = UsageBar.bars(for: state.agents, time: state.time, isFresh: fresh)
        usageBarsKept = (readingCount, fresh, bars)
        return bars
    }
    /// **An agent's presence as its sidebar row reads it** (`FleetAgent.presence` with `isFresh`): from the book of this
    /// reading, or worked out for an agent that the reading does not list.
    func sidebarPresence(of agent: FleetAgent) -> AgentPresence {
        let open = openTasksByAgent[agent.name] ?? []
        guard let state else {
            return agent.presence(isFresh: isFresh, serverTime: 0, openTasks: open, holds: [], waits: [:], request: nil,
                                  thinking: false)
        }
        if let kept = presenceBook()?.sidebar[agent.name] { return kept }
        return agent.presence(isFresh: isFresh, serverTime: state.time, openTasks: open, holds: state.holds ?? [],
                              waits: state.ownerWaits(of: open), request: state.ownKeyRequest(of: agent.name),
                              thinking: thinks(agent.name))
    }

    // MARK: The drafts on the disk

    /// **A draft goes to the disk half a second after his last key** (`dirtyDrafts`, `draftSave`): each key wrote all of
    /// his drafts to the settings at once. A quit, a change of page and a send write it at once (`flushDrafts`).
    func noteDraft(_ key: String) {
        dirtyDrafts.insert(key)
        draftSave?.cancel()
        draftSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            self?.flushDrafts()
        }
    }
    /// Every draft that waits goes to the disk now, with its words of this moment.
    func flushDrafts() {
        draftSave?.cancel(); draftSave = nil
        let keys = dirtyDrafts
        dirtyDrafts = []
        for key in keys {
            switch key {
            case "managerDraft": AppDefaults.store.set(draft, forKey: key)
            case "agentDrafts": AppDefaults.store.set(agentDrafts, forKey: key)
            case "answerDrafts": AppDefaults.store.set(answers, forKey: key)
            default: break
            }
        }
    }
    /// **The drafts that wait go nowhere** (a refusal of login text, `transmitHead`): the refusal takes every draft off
    /// the disk itself, and no write that waited may put one back.
    func dropDraftSaves() {
        draftSave?.cancel(); draftSave = nil
        dirtyDrafts = []
    }
    var supportsDirectChat: Bool { state?.ui_features?.contains("direct_chat") == true }
    func canChat(with agent: String) -> Bool { state?.supportsChat(with: agent) == true }
    var supportsCorrections: Bool { state?.ui_features?.contains("corrections") == true }
    /// **The @ tags of a chat with `agent`** (owner feature `agent_tags`, API 1.288; `AgentTags`): every other agent of
    /// the team, in the sidebar's order (`ChatList.order`). Nil on a hub without the feature, where the box opens no
    /// list and a message sends no `mentions`. **Made again only when what it is made of changes** (`tagBook`): the box
    /// asks for it at each key of words with an "@".
    func agentTags(except agent: String) -> AgentTags? {
        guard state?.ui_features?.contains(AgentTags.feature) == true, let agents = state?.agents else { return nil }
        let order = ChatList.order(agents.map(\.name), pinned: pinned)
        let titles = Dictionary(agents.map { ($0.name, $0.title) }, uniquingKeysWith: { first, _ in first })
        var hasher = Hasher()
        hasher.combine(agent)
        for name in order { hasher.combine(name); hasher.combine(titles[name] ?? nil) }
        let key = hasher.finalize()
        if let kept = tagBook, kept.key == key { return kept.tags }
        let tags = AgentTags(agents: order.map { (name: $0, role: titles[$0] ?? nil) }, except: agent)
        tagBook = (key, tags)
        return tags
    }
    func draft(for agent: String) -> String { agent == "manager" ? draft : agentDrafts[agent] ?? "" }
    func setDraft(_ text: String, for agent: String) {
        if agent == "manager" { draft = text } else { agentDrafts[agent] = text }
    }

    func quotes(for composer: String) -> [ChatQuote] { stagedQuotes[composer] ?? [] }

    func addQuote(_ quote: ChatQuote, to composer: String) {
        var list = stagedQuotes[composer] ?? []
        list.append(quote)
        stagedQuotes[composer] = list
    }

    func updateQuote(_ id: UUID, reply: String, in composer: String) {
        guard var list = stagedQuotes[composer], let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        stagedQuotes[composer] = list
    }

    func removeQuote(_ id: UUID, in composer: String) {
        guard var list = stagedQuotes[composer] else { return }
        list.removeAll { $0.id == id }
        stagedQuotes[composer] = list.isEmpty ? nil : list
    }

    func clearQuotes(for composer: String) { stagedQuotes[composer] = nil }
}

/// **The work of one reading with the cache, away from the main thread** (`FleetStore.readState`, `indexBlocks`): the
/// reading's version and its history, each agent's newest reply, the board's reading, what he asked for, each agent's
/// open tasks, card Work and the narrow reading of its chat's wait, which the main thread worked out at each update of
/// the hub, and the chats' timeline when the reading makes it again. The store takes it in the `didSet` of the state
/// that it made (`made`), and of no other.
struct ReadingPrep: Sendable {
    let fresh: HubState
    let latestReports: [String: Int]?
    /// The board's reading (`FleetStore.baseBoard(of:)`), and the tasks that it holds; nil when its read failed.
    let board: HubState?
    let boardIDs: Set<Int>
    let openTasksByAgent: [String: [FleetTask]]
    /// **The chats' timeline of this reading and the blocks of their newest words, read ahead** (`chats(of:model:previous:)`),
    /// or nil where the read asked for none: the reading keeps the timeline of before (`FleetStore.timelineStands`).
    let chats: ChatsAhead?
    /// What he asked for (`FleetStore.asks`), from the board's reading; nil when its read failed.
    let asks: [Ask]?
    /// Each agent's card Work that the board's reading makes alone (`workCards(of:board:ids:asks:model:)`).
    let workCards: [String: WorkCard]
    /// Each agent's narrow reading of its chat's wait (`waitingReadings(of:model:)`).
    let waitingReadings: [Waiting: HubState]

    /// What a read asks of the chats: to read them ahead, with the timeline of before that may give its decoded rows of a
    /// chat that did not change (`FleetStore.timelineCarries`), or none.
    struct Chats: Sendable { let previous: ChatTimeline? }
    /// **What a read made of the chats ahead** (`chats(of:model:previous:)`): their timeline, and the blocks of their
    /// newest words, which only the main thread puts in the cache of blocks (`FleetStore.settleWords`).
    struct ChatsAhead: Sendable {
        let timeline: ChatTimeline
        let text: MessageText.Prewarmed
    }
    /// The narrow reading of one agent's chat wait, with his answers to requests or without (`FleetStore.chatWaiting`).
    struct Waiting: Hashable, Sendable { let agent: String, answers: Bool }

    /// nil when the cache holds no version of the window (its cursor moved on): the main thread then reads as before.
    static func make(window: HubState, model: ClientStateDB, previous: HubState?,
                     changed: [String: Set<String>]?, chats: Chats? = nil) -> ReadingPrep? {
        guard let seq = window.seq, let version = try? model.version(.init(db: window.db, seq: seq)) else { return nil }
        let made = window.withHistory(version, previous: previous, changed: changed)
        let board = try? model.boardReading(made, includeFoldedCount: false).state
        let ids = board.map { Set($0.tasks.map(\.id)) } ?? [], asks = board?.asks
        return ReadingPrep(fresh: made, latestReports: try? model.latestReports(agents: made.agents.map(\.name)),
                           board: board, boardIDs: ids,
                           openTasksByAgent: Dictionary(grouping: made.windowTasks.lazy.filter { !$0.isTerminal }, by: \.owner),
                           chats: chats.map { Self.chats(of: made, model: model, previous: $0.previous) },
                           asks: asks,
                           workCards: board.map { Self.workCards(of: made, board: $0, ids: ids, asks: asks ?? [], model: model) } ?? [:],
                           waitingReadings: Self.waitingReadings(of: made, model: model))
    }

    /// **Every agent's chat as its first frame draws it, read before he opens it** (the cold switch of 6 December 2026: a
    /// message to any agent made the timeline again with nothing in it, and the next chat that he opened read its page
    /// and its count from SQLite, decoded 60 rows and read their Markdown on the main thread): each chat's page of
    /// `ManagerView.pageRows` and its count (`ChatTimeline.warmed`), which each row of the sidebar reads too, and the
    /// blocks of its newest `aheadRows` entries (`MessageText.prewarm`). Bounded by the agents of the reading: one page
    /// each, and the cache of blocks keeps its own limits.
    ///
    /// **Nothing here writes in the cache of blocks or empties it** (the reviews of 6 December 2026): the store does both
    /// on the main thread, once the reading and this timeline stand, in that order (`FleetStore.settleWords`), so no
    /// draw finds words that other logins mask, and no clear takes the blocks read here. A snapshot of other logins
    /// that came in while it read gives a timeline that reads each chat at its draw, and no blocks.
    static func chats(of reading: HubState, model: ClientStateDB, previous: ChatTimeline?) -> ChatsAhead {
        let agents = reading.agents.map(\.name)
        let timeline = ChatTimeline.warmed(database: model, agents: agents, limit: ManagerView.pageRows, previous: previous)
        let entries = timeline.readAhead ? agents.flatMap { timeline.entries(for: $0, limit: aheadRows) } : []
        return ChatsAhead(timeline: timeline, text: MessageText.prewarm(entries))
    }
    /// **The newest entries of each chat whose blocks a reading reads ahead**: the rows of a chat's first frame
    /// (`ManagerView.firstRows`), and as many as a tall window of short messages and folded logs draws in it
    /// (`ManagerView.rowsToFill`), so its first frame reads no Markdown either.
    static let aheadRows = max(ManagerView.firstRows, 25)

    /// **Each agent's card Work, made before he opens its chat** (`FleetStore.workCard(of:)`): from the board's reading
    /// alone, for an agent whose recent results and the case openers it holds already, the common case, so that this
    /// reads the board no second time; another agent's card is made at its draw, as before.
    static func workCards(of reading: HubState, board: HubState, ids: Set<Int>, asks: [Ask],
                          model: ClientStateDB) -> [String: WorkCard] {
        let openers = reading.caseOpeners, since = reading.time - WorkCard.window
        var cards: [String: WorkCard] = [:]
        for agent in Set(reading.agents.map(\.name)) {
            guard let recent = try? model.recentResults(owner: agent, since: since), openers.union(recent).isSubset(of: ids)
            else { continue }
            cards[agent] = WorkCard(board, agent: agent, asks: asks)
        }
        return cards
    }

    /// **Each agent's narrow reading of its chat's wait** (`ClientStateDB.waitingReading`): its row of the sidebar, its
    /// chat's line and the rows of his asks read it at each reading (`FleetStore.chatWaiting`), and each was a read of
    /// SQLite on the main thread. With his answers to requests too where its wait takes them (`ChatWaiting.waitsOnAnswers`).
    static func waitingReadings(of reading: HubState, model: ClientStateDB) -> [Waiting: HubState] {
        let hubSays = reading.ui_features?.contains(ChatWaiting.answersFeature) == true
        var readings: [Waiting: HubState] = [:]
        for agent in reading.agents {
            for answers in ChatWaiting.waitsOnAnswers(role: agent.role, hubSays: hubSays) ? [false, true] : [false] {
                readings[Waiting(agent: agent.name, answers: answers)]
                    = try? model.waitingReading(reading, agent: agent.name, answers: answers)
            }
        }
        return readings
    }

    /// The prep of this very state: its database, its cursor and its hub time.
    func made(_ state: HubState?) -> Bool {
        guard let state else { return false }
        return state.db == fresh.db && state.seq == fresh.seq && state.time == fresh.time
    }
}

/// **What the chats' timeline of the cache was made for** (`FleetStore.updateTimeline`): the database, the cache and
/// the heads of the older messages and replies.
struct TimelineMark: Equatable {
    let db: String
    let cache: ObjectIdentifier
    let messages: String?
    let reports: String?

    init(_ window: HubState, cache: ClientStateDB) {
        db = window.db
        self.cache = ObjectIdentifier(cache)
        messages = window.older_rows?[.messages]?.mark
        reports = window.older_rows?[.reports]?.mark
    }
}

/// The Needs-you items of one reading (`FleetStore.needsBookNow`): the open ones in the reading's order, their numbers,
/// every item by the agent that raised it in the reading's order, and the open ones by agent, the oldest first.
struct NeedsBook {
    let reading: Int
    let open: [OwnerNeed]
    let openIDs: Set<Int>
    let byAgent: [String: [OwnerNeed]]
    let openByAgent: [String: [OwnerNeed]]
}

/// Each agent's presence and thinking for one reading and one value of what else they read (`FleetStore.presenceBook`):
/// `glyphs` as the glyphs read it (work moves, `marksMove`), `sidebar` as a sidebar row reads it (`isFresh`).
struct PresenceBook {
    let reading: Int
    let isFresh: Bool
    let marksMove: Bool
    let sendingChats: Set<String>
    let thinks: Set<String>
    let glyphs: [String: AgentPresence]
    let sidebar: [String: AgentPresence]
}
