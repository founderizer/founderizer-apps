import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The phone's reading as FleetCore's rules read it (`MobileState`): the asks in a chat and the answered cards' marks.
extension MobileStore {
    /// **The ended heads of what he asked for in a chat** (`GET /ui/mobile/ended`), read while a chat is open, and again
    /// only when their mark changes: what he asked for in a chat stays there when its work ends, and the main read holds
    /// the last 20 that ended. Only the heads that carry an ask are kept, with the names of their asks. A hub with
    /// `ended_asks` (1.258) gives the heads of one chat's asks from a time on: the phone reads them for the chat that is
    /// open, from the oldest line that it holds of it, and keeps them by chat, so the read grows with what the phone
    /// holds and not with the fleet's history (on the first fleet, on 20 November 2026, every head was 840 KB, of which
    /// the phone kept 90 KB). A hub before that gives every head, kept under "".
    struct EndedAsks: Sendable {
        let mark: String
        /// The time from which the read covers the chat's messages; nil for a read of every head.
        let from: Double?
        let heads: [MobileTaskHead]
        let names: [String: String]
    }
    var endedHeads: [MobileTaskHead] { endedAsks.keys.sorted().flatMap { endedAsks[$0]!.heads } }
    var endedNames: [String: String] {
        endedAsks.values.reduce(into: [:]) { names, read in names.merge(read.names) { first, _ in first } }
    }
    /// The tasks of the asks, from the open heads, the recent ones and every ended one that the phone read.
    func readAskTasks() {
        let open = (snapshot?.tasks ?? []) + (snapshot?.recent ?? [])
        var seen = Set<Int>()
        let heads = (open + endedHeads).filter { seen.insert($0.id).inserted }
        askIDs = Set(heads.compactMap { $0.ask?.lowercased() }.filter { !$0.isEmpty })
        askTasks = askIDs.isEmpty ? [] : heads.filter { ($0.ask ?? "").isEmpty == false }.compactMap(\.fleetTask)
        askRowsKept = [:]
    }

    /// Reads the ended heads while a chat is open, on a hub that names asks, when their mark moved since the last read
    /// of them: only a chat draws them. **It is never the reading's fault**: a read that fails says nothing, keeps what
    /// the phone had, and is tried again a minute later, so a slow or large answer never makes the hub look away.
    func readEnded(hub requested: URL, database: String) async {
        guard let chat = openChat, features.contains("asks"), features.contains("mobile_ended"),
              let mark = snapshot?.ended_mark, endedFailed.map({ Date().timeIntervalSince($0) > 60 }) ?? true
        else { return }
        let scoped = features.contains("ended_asks")
        guard let read = Self.endedRead(endedAsks, chat: chat, lines: chatItems[chat], mark: mark, scoped: scoped)
        else { return }
        let (place, from) = read
        do {
            let page = try await client.ended(at: requested, key: key, database: database, chat: scoped ? chat : nil,
                                              from: from ?? 0)
            guard requested == hub, snapshot?.db == database else { return }
            if scoped { endedAsks[""] = nil }           // the read of every head of a hub before its update
            endedAsks[place] = EndedAsks(mark: page.mark, from: from,
                                         heads: page.tasks.filter { ($0.ask ?? "").isEmpty == false }, names: page.asked ?? [:])
            endedFailed = nil
            readAskTasks()
        } catch {
            endedFailed = Date()
        }
    }

    /// **Which read of the ended heads the open chat needs**, or nil for none. A hub with `ended_asks` (`scoped`): the
    /// heads of that chat's asks from the oldest line that the phone holds of it, read again when their mark moved or
    /// when the chat holds an older line than the read covered; with no line of the chat yet, none, because no row
    /// stands under a line. A hub before it: every head, once for each mark, under "".
    static func endedRead(_ held: [String: EndedAsks], chat: String, lines: [MobileChatItem]?, mark: String,
                          scoped: Bool) -> (place: String, from: Double?)? {
        let from = scoped ? lines?.map(\.ts).min() : nil
        if scoped && from == nil { return nil }
        let place = scoped ? chat : ""
        if let read = held[place], read.mark == mark, (read.from ?? -.infinity) <= (from ?? -.infinity) { return nil }
        return (place, from)
    }

    /// **Whether a message of these lines began an ask that the reading names**, or corrects one: a chat with none
    /// reads nothing more for its rows.
    func asksHere(_ lines: [MobileChatItem]) -> Bool {
        guard !askIDs.isEmpty else { return false }
        return lines.contains { line in
            line.kind == .message && (askIDs.contains(line.key.lowercased())
                                      || line.replaces.map { askIDs.contains($0.lowercased()) } == true)
        }
    }

    /// The rows of a chat's asks, made again only when the reading or what they are made of changes (`made`).
    func askRows(_ agent: String, made: String, make: () -> [String: [ChatAskRow]]) -> [String: [ChatAskRow]] {
        if let kept = askRowsKept[agent], kept.made == made { return kept.rows }
        let rows = make()
        askRowsKept[agent] = (made, rows)
        return rows
    }
    /// **The look of his answer to `need`**: the hand of the message that answered it in the agent's chat, as the chat
    /// draws it (`ChatPage.look`); his own look where this phone holds no such message.
    func answerLook(of need: OwnerNeed) -> OwnerHand.Look {
        items(for: need.by).last { $0.answer_to == need.id }.map { ChatPage.look(of: $0, features: features) } ?? .his
    }

    /// The name of each thing that he asked for that the reading's heads name, by his message's request_id.
    var askNames: [String: String] { endedNames.merging(snapshot?.asked ?? [:]) { _, current in current } }

    /// **What he asked for in the chat of `entries`** (owner feature asks; the owner, 16 November 2026: "this tasks
    /// should also show inside the conversation!!", and "the Mac and the iPhone"): FleetCore's asks
    /// (`FleetSummary.asks`) of the tasks that the phone holds — the open ones, the 20 that ended last and every ended
    /// one that it read (`readEnded`) — whose message stands in these entries, read with the requests, holds, outcomes
    /// and usage limits of the reading, as the Mac reads them (`MobileState`). nil while none is held.
    func askSummary(in entries: [ChatEntry]) -> MobileState? {
        guard let snapshot, !askTasks.isEmpty else { return nil }
        var here = Set<String>()
        var messages: [OwnerMessage] = []
        for entry in entries {
            if case .message(let message) = entry {
                here.insert(message.request_id.lowercased())
                messages.append(message)
            }
        }
        // A correction stands for the message that it replaced (`ChatAskPlaces`).
        for message in messages { if let replaced = message.replaces_request_id { here.insert(replaced.lowercased()) } }
        guard askTasks.contains(where: { $0.ask.map { here.contains($0.lowercased()) } == true }) else { return nil }
        return Self.askSummary(snapshot, tasks: askTasks, messages: messages)
    }

    /// `askSummary`'s reading of these tasks and messages: with the reading's features, so that a check of an unknown
    /// outcome that the hub gave an agent (`outcome_checks`) asks the owner nothing in the chat either.
    nonisolated static func askSummary(_ snapshot: MobileSnapshot, tasks: [FleetTask],
                                       messages: [OwnerMessage]) -> MobileState {
        snapshot.summary(tasks: tasks, needs: snapshot.needs + (snapshot.answered_needs ?? []), messages: messages)
    }

    /// **What came of his answer to `need`, in the place of its check** (owner feature `need_marks`; the owner's "Yes,
    /// as drawn" of 21 November 2026): FleetCore's own rule (`OwnerNeed.answeredMark`), as the Mac's folded card reads
    /// it, from the reading that the phone holds (`markSummary`). Before the first reading: the check.
    func answeredMark(of need: OwnerNeed) -> AnsweredMark {
        need.answeredMark(in: snapshot.map { Self.markSummary($0, ended: endedHeads, of: need) },
                          names: AgentNames.shared)
    }

    /// **The task that a press of an answered card's mark opens** (his "Both (Recommended)", "Yes, open task" and "Gray
    /// pause, as the row" of 21 November 2026; the Mac's `NeedRequestCard.markOpensTask`): the task that his answer let
    /// go on, where the card draws that task's work mark, the orange mark of a task that needs him, or the gray mark of
    /// his pause. Each of them comes only from a task that the reading holds. The check and the red mark open nothing,
    /// and neither does the work of a team plan, which no task holds.
    nonisolated static func taskOpened(by mark: AnsweredMark?, of need: OwnerNeed) -> Int? {
        guard let task = need.task, let mark else { return nil }
        switch mark {
        case .working(_, let agent?, _): return agent.isEmpty ? nil : task
        case .attention, .paused: return task
        case .working, .done, .failed: return nil
        }
    }

    /// **The reading of an answered card's mark, made of the parts that the phone holds** (`MobileState`): the hub's
    /// features, the task that his answer lets go on — from the open heads, the 20 that ended last and every ended one
    /// that the phone read — and the holds, the outcomes and the agents' usage limits and Tools boxes, which that task's
    /// mark reads, as on the Mac. A task that none of them holds is none, and the rule then says that the agent has his
    /// answer.
    nonisolated static func markSummary(_ snapshot: MobileSnapshot, ended: [MobileTaskHead],
                                        of need: OwnerNeed) -> MobileState {
        let head = need.task.flatMap { id in (snapshot.tasks + snapshot.recent + ended).first { $0.id == id } }
        return snapshot.summary(tasks: head?.fleetTask.map { [$0] } ?? [], needs: [need], messages: [])
    }
}

extension MobileSnapshot {
    /// **This reading as FleetCore's rules read it** (`MobileState`, the Mac's `HubState` alike): its time, generation,
    /// features, holds, outcomes and agents, with these tasks, requests and messages. An agent's Tools boxes that the
    /// hub did not send read as `[]`, as the hub reads them (`TaskOutcome.shellOff`).
    func summary(tasks: [FleetTask], needs: [OwnerNeed], messages: [OwnerMessage]) -> MobileState {
        MobileState(time: time, db: db, features: ui_features,
                    agents: agents.map { SummaryAgent(name: $0.name, role: $0.role, can: $0.can ?? [], limit: $0.limit) },
                    tasks: tasks, needs: needs, messages: messages, holds: holds, outcomes: outcomes)
    }
}
