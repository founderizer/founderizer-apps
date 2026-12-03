import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// Whether what shows is current, and the lists of the pages.
extension MobileStore {
    // MARK: Is what shows current?

    /// The state on screen is current: the last read worked, it is not older than the slowest read cadence plus the
    /// client's own timeout, and no read on its way has taken longer than its hold (`readHeld`). Without it, every page
    /// says so and no value reads as current.
    var isFresh: Bool { answersWrites && !readHeld }

    /// The hub answered the last read, and not longer ago than the slowest read cadence plus the client's own timeout.
    /// **A read that is slow leaves a write as it was** (fix round 3d, as the Mac's): the old look is the reading's,
    /// and a write has its own answer, so a slow read hides no button.
    var answersWrites: Bool {
        guard snapshot != nil, readError == nil, let lastRead else { return false }
        // Against the slowest cadence: a read that fails says so by itself (`readError`), and a chat or a task reads at
        // once when it opens. Against the open page's own cadence, a chat or a task opened 25 to 45 seconds after a
        // tab's read was "unavailable" in its first frame, before its own read had even started.
        return max(clock, Date()).timeIntervalSince(lastRead) < Double(Self.restingSeconds) + 15
    }

    /// What shows may be drawn as current: a current read, or — for the first second of a launch or a return, while
    /// its first read is on its way — the reading this phone holds. Its old-reading marks wait that second, as the
    /// Mac's do: the kept fleet is almost always still true, and marks that came for the 100 to 300 ms of a read and
    /// went were a flash at every start. After the second, an old reading says that it is old.
    var showsCurrent: Bool {
        // **The second's end draws the pages again** (D-1 rule 2; fix round 3d): both halves are read, so a page tracks
        // the hold. A page last drawn with a current reading had read `isFresh` alone, and after a return the old
        // reading stood unmarked until its read answered.
        let holds = firstReadWaits && snapshot != nil && readError == nil
        return isFresh || holds
    }

    /// A read is on its way to a reading that is there, and no read failed: the reading is being read again (D-1 rule
    /// 2), so what it holds stays in its place until the read answers.
    var readsAgain: Bool { refreshing && snapshot != nil && readError == nil }

    /// The hub's own clock now, as well as this phone can tell: the time of the last body plus the time since it
    /// came. A 304 brings no time, so the ages on screen still move while the fleet is unchanged.
    var hubNow: Double {
        guard let snapshot else { return Date().timeIntervalSince1970 }
        guard let snapshotAt else { return snapshot.time }
        return snapshot.time + max(0, max(clock, Date()).timeIntervalSince(snapshotAt))
    }

    /// What the owner must know about the connection, or nil while the read is current.
    var unavailableWords: String? {
        // A phone with no hub has no connection to speak of.
        guard !hasNoHub, !firstReadWaits else { return nil }
        // The key comes first: when this phone holds one that is not in hand, that is the whole reason, and the
        // hub's own refusal would send the owner to make a new code for something a Face ID prompt gives back. **Also
        // while the reading is current** (the review of 21 November 2026): every write waits for the key
        // (`canWrite`), and after a Face ID that he cancelled both Sends stood gray with no reason for 45 seconds. Not
        // while the Face ID sheet is up.
        if let words = keyWords, !isFresh || !unlocking { return words }
        guard !isFresh else { return nil }
        if let auth = authProblem { return MobileError.authWords(auth) }
        // The hub answered and said no: its own reason, not "unavailable".
        if readWasRefused, let readError { return readError }
        // Only a read that failed says so, in the Mac's words. The age of the last read is not a failure: a page
        // opened half a minute after a read said "Hub unavailable. Last read just now." over a hub that answered
        // every read within milliseconds, and its read was already on its way.
        if readError != nil { return MobileError.noAnswer.localizedDescription }
        // A read on its way is not a problem: a page with nothing read shows its loading line in its first slot.
        return nil
    }

    /// The line over the page sends him to Settings: this phone's key or its enrollment stands in the way, and only he
    /// can put that right, there. Any other failure is a read to try again.
    var outageNeedsSettings: Bool { keyWords != nil || authProblem != nil }

    /// Settings, from any page: the line over the page's way on when the key or the enrollment is the cause.
    func openSettings() {
        tab = .chats
        chatRoute = [.settings]
    }

    /// Nothing of this hub was ever read and its read is on its way: the pages show the one loading line. When no
    /// read can come, the line over the page is the one thing that says so (D-2).
    var readsTheHub: Bool { snapshot == nil && readCanCome && !hasNoHub }

    // MARK: The lists of the pages

    var agents: [MobileAgent] { snapshot?.agents ?? [] }
    var openNeeds: [OwnerNeed] { Self.newestFirst(snapshot?.needs ?? []) }
    /// Active open Needs-you cards (excluding cards set aside for later).
    var activeOpenNeeds: [OwnerNeed] { openNeeds.filter { $0.isActiveOpen(at: snapshot?.time) } }
    /// Open Needs-you cards set aside for later (`later_until > now`), soonest wake time first.
    var laterNeeds: [OwnerNeed] {
        openNeeds.filter { $0.isLater(at: snapshot?.time) }
            .sorted { (($0.later_until ?? 0), -$0.id) < (($1.later_until ?? 0), -$1.id) }
    }
    /// Sets an open Needs-you card aside until `until`, or brings it back immediately when `until` is nil.
    func setNeedLater(_ needID: Int, until: Double?) async {
        guard let database = snapshot?.db else { return }
        _ = try? await client.setNeedLater(at: hub, key: key, database: database, client: installation,
                                           needID: needID, until: until)
        await refresh()
    }

    /// The order of Needs you: the newest request first. Siri reads them in the same order (`SiriHub`).
    nonisolated static func newestFirst(_ needs: [OwnerNeed]) -> [OwnerNeed] {
        needs.sorted { ($0.raised, $0.id) > ($1.raised, $1.id) }
    }
    /// The newest answered items, for the folded cards of the chats (fix round 2, item 103) and the line of a row on
    /// Chats (`ChatsPage.waitingRequest`), with none that a new item replaced (`answered(_:holding:)`).
    /// (each item whose request the Outbox holds, in any lane: R23)
    var answeredNeeds: [OwnerNeed] {
        let held = Set(outboxQueue.allRequests.compactMap(\.needID))
        return (snapshot?.answered_needs ?? []).filter { $0.replaced_by == nil || held.contains($0.id) }
    }
    /// **No card for a request that a new item replaced** (owner API 1.274, `replaced_by`; FleetCore's `drawn`, as the
    /// Mac's chat draws its requests; the owner, 20 November 2026, of a chat where a folded card said "Replaced by
    /// manager with a new item: …" over the card of the new item with the same title): the hub answers such an item
    /// with its own words, so a chat leaves it out before it places its cards in time, and the new item's card stands
    /// there alone. The one whose answer of his is on its way or was refused (`held`, the outbox's request) keeps its
    /// card until that answer is cleared. An open item never has the field, because the hub sets it with its own
    /// answer: Needs you and its count, which draw the open items, have none to leave out.
    nonisolated static func answered(_ read: MobileSnapshot?, holding held: Int?) -> [OwnerNeed] {
        (read?.answered_needs ?? []).drawn(holding: held)
    }
    /// The open tasks, newest activity first.
    var openTasks: [MobileTaskHead] { Self.sorted(snapshot?.tasks ?? []) }
    /// The last tasks that ended, newest first.
    var endedTasks: [MobileTaskHead] { Self.sorted(snapshot?.recent ?? []) }
    /// The holds that still hold a task, and the outcomes that the owner must record: not those that the task's agent
    /// checks first, while the task runs or waits for its next session (`TaskOutcome.waitsOnOwner`).
    var openHolds: [TaskHold] { snapshot?.holds ?? [] }
    var openOutcomes: [TaskOutcome] { Self.openOutcomes(in: snapshot) }
    /// The rule of `openOutcomes` for any reading: Siri reads the hub itself (`SiriHub`).
    nonisolated static func openOutcomes(in read: MobileSnapshot?) -> [TaskOutcome] {
        let routed = routesOutcomes(in: read), holds = read?.holds ?? []
        return (read?.outcomes ?? []).filter { outcome in
            let row = head(outcome.task, in: read)
            return outcome.waitsOnOwner(holds: holds, taskEnded: row?.isTerminal, shellOff: shellOff(row?.owner, in: read),
                                        routed: routed)
        }
    }
    /// Whether this hub gives each unknown outcome its `checker` (owner API 1.324; `TaskOutcome.waitsOnOwner`).
    var routesOutcomes: Bool { Self.routesOutcomes(in: snapshot) }
    nonisolated static func routesOutcomes(in read: MobileSnapshot?) -> Bool {
        read?.ui_features?.contains(TaskOutcome.routedFeature) == true
    }
    /// Whether the agent `name`'s sessions record no outcome (`TaskOutcome.shellOff`), with a `can` that the hub did not
    /// send read as `[]`, as `askSummary` reads it.
    func shellOff(_ name: String?) -> Bool { Self.shellOff(name, in: snapshot) }
    nonisolated static func shellOff(_ name: String?, in read: MobileSnapshot?) -> Bool {
        guard let name, let agent = read?.agents.first(where: { $0.name == name }) else { return false }
        return TaskOutcome.shellOff(role: agent.role, can: agent.can ?? [])
    }
    /// **The number on the Home Screen icon is the tab's count** (the owner's yes of 12 November 2026, "Yes, all
    /// four", point 1), and no number when nothing needs him. After each read of the hub that worked, also one that
    /// found the fleet unchanged; the hub's pings carry the same number while the app is closed. The sample fleet puts
    /// no number there. A phone that did not allow badges shows nothing, and the call does nothing.
    func showCountOnIcon() {
        Self.setIconCount(sample ? 0 : needsYouCount)
    }

    static func setIconCount(_ count: Int) {
        guard !hostsTests else { return }
        Task { try? await UNUserNotificationCenter.current().setBadgeCount(count) }
    }

    /// A task that only the owner can move, as the Mac's Needs you page lists it.
    struct OwnerTask: Identifiable {
        let id: Int
        let title: String
        let owner: String?
        /// What waits, in the Mac's words, and its mark.
        let words: String
        let symbol: String
    }

    /// **The tasks that only he can move**, the newest first: an action whose outcome nobody knows ("Outcome not known:
    /// check it") and a stop the helper did not confirm ("Stop not confirmed"), each once.
    var ownerTasks: [OwnerTask] { Self.ownerTasks(in: snapshot) }

    /// The rule of `ownerTasks` for any reading: Siri reads and counts them as the tab does (`SiriHub`).
    nonisolated static func ownerTasks(in read: MobileSnapshot?) -> [OwnerTask] {
        let outcomes = openOutcomes(in: read)
        let unconfirmed = (read?.holds ?? []).filter { $0.state == "not_confirmed" }
        let ids = Set(outcomes.map(\.task) + unconfirmed.map(\.task))
        return ids.sorted(by: >).map { id in
            let head = head(id, in: read)
            if let outcome = outcomes.first(where: { $0.task == id }) {
                return OwnerTask(id: id, title: head?.title ?? outcome.title, owner: head?.owner,
                                 words: String(l10n: "Outcome not known: check it"), symbol: "questionmark.circle")
            }
            return OwnerTask(id: id, title: head?.title ?? String(l10n: "Task"), owner: head?.owner,
                             words: String(l10n: "Stop not confirmed"), symbol: "exclamationmark.circle")
        }
    }

    /// The order of the tasks: the newest activity first. Siri reads the open ones in the same order (`SiriHub`).
    nonisolated static func sorted(_ tasks: [MobileTaskHead]) -> [MobileTaskHead] {
        tasks.sorted { ($0.activityTime, $0.id) > ($1.activityTime, $1.id) }
    }

    /// One task's head, from the open tasks or the ones that ended.
    func head(_ id: Int) -> MobileTaskHead? { Self.head(id, in: snapshot) }
    nonisolated static func head(_ id: Int, in read: MobileSnapshot?) -> MobileTaskHead? {
        read?.tasks.first { $0.id == id } ?? read?.recent.first { $0.id == id }
    }
    func taskPage(_ id: Int) -> MobileTaskPage? { taskPages[id] }
    func agent(_ name: String) -> MobileAgent? { snapshot?.agents.first { $0.name == name } }
    /// The conversation with one agent, oldest last, as far as the phone has read it.
    func items(for agent: String) -> [MobileChatItem] { chatItems[agent] ?? [] }

    /// This chat was read at least once on this hub generation: before that, it is not empty, it is not read yet.
    func hasRead(chat agent: String) -> Bool { chatItems[agent] != nil }

    /// **Whether an agent works on his newest chat message now**, as the "Thinking" of its chat says it: its mark then
    /// moves and the line of its row on Chats moves, as for a task in work (`MobileAgent.mobileState`). Not while its
    /// usage limit holds it or its server does not answer, and not from a reading that is not current.
    ///
    /// **The hub says since when each chat waits** (owner feature `chat_waits`, hub 1.142; the owner, 13 November
    /// 2026: "Yes, fix it"), so every row of Chats knows it, also for a message that he wrote on his Mac. With a hub
    /// from before that, only a conversation that this phone has read up to its newest line says it: the compact read
    /// gives a conversation's last line and not what it answers, so the rule reads the chat's own items
    /// (`ChatPage.pending`), and a line that came since (a reply) is not in them.
    func thinks(_ name: String) -> Bool {
        guard showsCurrent, let entry = agent(name), let snapshot else { return false }
        return Self.thinks(entry, items: items(for: name), time: snapshot.time, hubSays: features.contains("chat_waits"),
                           answers: ChatPage.answersWait(entry, features: features))
    }

    /// `answers`: the chat's line waits on his answer to a request too (`ChatPage.answersWait`).
    static func thinks(_ entry: MobileAgent, items: [MobileChatItem], time: Double, hubSays: Bool,
                       answers: Bool = false) -> Bool {
        // nor while his message does not arrive, which the hub says of a server that answers (`chat_undelivered`)
        guard entry.active != false, entry.limit == nil, entry.helperIsRecent(serverTime: time),
              entry.chat_undelivered != true else { return false }
        if hubSays {
            guard let sent = entry.waits_since else { return false }
            return !ChatWaiting.turnIsOver(sent: sent, turnEndedAfter: entry.turn_ended_after)
        }
        guard let last = entry.last, let newest = items.map(\.ts).max(), newest >= last.ts - 0.001 else { return false }
        return ChatPage.pending(in: items, turnEndedAfter: entry.turn_ended_after, answers: answers) == .waiting
    }

    /// A reply came in this agent's chat after the owner last had that chat open.
    func hasNewReply(from name: String) -> Bool { agent(name).map(isNewReply) ?? false }

    /// The rule of `hasNewReply` for an agent of any reading of this hub: Siri reads the hub itself, while the app may
    /// hold no reading (`SiriHub`).
    func isNewReply(_ agent: MobileAgent) -> Bool {
        guard let last = agent.last, last.isFromAgent else { return false }
        return last.ts > (seenReplies[agent.name] ?? 0)
    }

    /// **The same rule for a reading of `hub` and generation `db`**: in another place than the one of the record of what
    /// he saw, nothing is new, as `markRepliesSeen` takes every reply of a new hub or generation as seen.
    func isNewReply(_ agent: MobileAgent, hub: URL, db: String) -> Bool {
        seenContext == Self.seenPlace(hub, db) && isNewReply(agent)
    }

    /// **The replies that Siri read to him are seen** (`SiriTurn.replies`): each agent's, up to the time of the reply
    /// that it read, in the record's own place only, so that a second "Read Founderizer" does not read them again and
    /// Chats does not mark them new. What he heard in the sample fleet is not kept, as what he saw there.
    func markRead(_ replies: [(agent: String, ts: Double)], hub: URL, db: String) {
        guard seenContext == Self.seenPlace(hub, db), !replies.isEmpty else { return }
        var seen = seenReplies
        for reply in replies { seen[reply.agent] = max(seen[reply.agent] ?? 0, reply.ts) }
        guard seen != seenReplies else { return }
        seenReplies = seen
        guard !sample else { return }
        seenDefaults.set(["context": seenContext, "seen": seen], forKey: "mobileRepliesSeen")
    }

    /// The place of the record of what he saw: the hub and its generation.
    nonisolated static func seenPlace(_ hub: URL, _ db: String) -> String { "\(hub.absoluteString)\n\(db)" }

    /// The open chat's replies are seen. A new hub or hub generation takes the replies that it has as seen, so that
    /// only later replies are new.
    func markRepliesSeen() {
        guard let snapshot else { return }
        let context = Self.seenPlace(hub, snapshot.db)
        var seen = seenContext == context ? seenReplies : [:]
        if seenContext != context {
            for agent in snapshot.agents where agent.last?.isFromAgent == true { seen[agent.name] = agent.last?.ts }
        }
        if let open = openChat, let last = agent(open)?.last, last.isFromAgent { seen[open] = last.ts }
        guard seen != seenReplies || seenContext != context else { return }
        seenContext = context
        seenReplies = seen
        // What he saw in the sample fleet is not kept: it ends with the sample (`endSample`).
        guard !sample else { return }
        seenDefaults.set(["context": context, "seen": seen], forKey: "mobileRepliesSeen")
    }
}
