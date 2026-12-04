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
    func levelsBoard(_ state: HubState) -> HubState? {
        try? clientStateDB?.boardReading(state, including: state.caseOpeners).state
    }
    /// **The board's reading of this state, made once for each reading** (R24): the jobs' columns (`JobColumns.note`, at
    /// each reading), what he asked for (`asks`, `askedByMe`) and each task's subtask waits (`subtaskWaits`) all read
    /// it. Each of the four made its own, so each reading of the hub read the board up to four times over the whole
    /// history of the fleet. The state itself on a hub with no cache, or when the cache cannot read it.
    var boardState: HubState? {
        guard let state else { return nil }
        if let boardCache { return boardCache }
        let read = (try? clientStateDB?.boardReading(state).state) ?? state
        boardCache = read
        return read
    }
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
        let read = (boardState ?? state).asks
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
        let list = (boardState ?? state).askedByMe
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
        let read = (boardState ?? state).subtaskWaits
        subtaskWaitsCache = read
        workedOut.subtaskWaits += 1
        return read
    }
    struct WaitingKey: Hashable { let agent: String, sending: Bool, fresh: Bool, answers: Bool }
    /// **The card Work of each agent's panel, made once for each reading** (`WorkCard`; the owner, 26 November 2026, of
    /// typing while the fleet's readings come in): the panel drew it again at each key that he typed, and each one walks
    /// every task of the fleet. **From the board's reading** (R24b), with the agent's routine results of the card's 72
    /// hours (`ClientStateDB.recentResults`) and the tasks that opened a case, which are every task that the card reads:
    /// never the whole history, which the panel beside a chat read at each update of the hub.
    func workCard(of agent: String) -> WorkCard? {
        // The view that asks reads `state`, so a new reading draws it again.
        guard let state else { return nil }
        if let kept = workCards[agent] { return kept }
        let recent = try? clientStateDB?.recentResults(owner: agent, since: state.time - WorkCard.window)
        let reading = recent.flatMap { try? clientStateDB?.boardReading(state, including: state.caseOpeners.union($0)).state }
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
        // the reading's one board (`boardState`) when it is of this state (R24)
        let board = state.db == self.state?.db && state.seq == self.state?.seq ? boardState : nil
        let jobs = (board ?? (try? clientStateDB?.boardReading(state).state) ?? state).jobsByTask
        jobsKept = (readingCount, jobs)
        return jobs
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
