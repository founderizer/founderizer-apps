import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The chats: his corrections, the replies that he has seen and his pinned agents.
extension FleetStore {
    /// His newest message of one agent's chat: the one that "Correcting your last message" and ↑ in an empty box take.
    /// nil while the one that the hub just took is not in the reading yet (until the next read): the newest is then
    /// not known, and the one before it is not his last.
    func newestMessage(to agent: String) -> OwnerMessage? {
        guard let state else { return nil }
        let taken = sendReceiptsByScope[.chat(agent)] ?? lastReceipt
        if let taken, taken.replaces_request_id == nil, (taken.recipient ?? "manager") == agent,
           state.message(requestID: taken.request_id) == nil {
            return nil
        }
        // the newest one by the cache's index, never every message of the history (R24b), while the edit panel draws
        if let cache = clientStateDB, let newest = try? cache.waitingReading(state, agent: agent, answers: false) {
            return newest.messages.first
        }
        return state.messages.filter { $0.kind == "message" && $0.chatRecipient == agent }.max { $0.created < $1.created }
    }

    func chatScope(for agent: String) -> OutboxScope {
        .chat(supportsDirectChat ? agent : "manager")
    }

    func canEdit(_ message: OwnerMessage) -> Bool {
        supportsCorrections && message.kind == "message" && message.client == installation &&
            canWrite(in: chatScope(for: message.chatRecipient)) && canChat(with: message.chatRecipient)
    }
    /// Owner feature `edit_in_place`: the arrow changes this message where it stands, instead of sending a
    /// correction under it. The button is on for both, because the hub takes both.
    func editsInPlace(_ message: OwnerMessage) -> Bool { state?.editsInPlace(message) == true }
    /// What the arrow says it will do. A Needs-you answer keeps its own words: it is no chat message, and the
    /// button is off for it.
    func editHelp(_ message: OwnerMessage) -> String {
        message.kind == "answer" ? String(l10n: "This request was already answered") : state?.editHelp(message) ?? String(l10n: "Correct")
    }
    func beginEdit(_ message: OwnerMessage) {
        guard canEdit(message) else { return }
        editText = message.text
        editingMessage = message
        editID = UUID()
    }
    func cancelEdit() { editingMessage = nil; editText = "" }
    /// Sends the correction that is open, with `words`: the words of his press, which the press checked for a key
    /// (`FleetView.sendCorrection`); nil takes the box's words now. **The press decides once**: a write that is on its
    /// way when the press comes makes the correction wait, as a held answer waits (`writable`), and then it goes only
    /// while the same correction is open with the words of the press. When he changed the box meanwhile (a key that he
    /// kept and then took out, more words), pressed Cancel, or opened another correction, nothing goes, and the box
    /// keeps what he wrote for a new press, as a quick reply does not send words that he changed while it waited
    /// (`NeedRequestCard.sendQuickReply`). The hub's confirmation closes the correction (`finish`); a send that did not
    /// go leaves the box and its words as they are. Until 22 November 2026 a send refused by its own checks emptied the
    /// box, and nothing went.
    func sendEdit(_ words: String? = nil) async {
        guard let initial = editingMessage else { return }
        let edit = editID, words = words ?? editText, scope = chatScope(for: initial.chatRecipient)
        guard await writable(in: scope), editID == edit, let message = editingMessage, editText == words, canEdit(message)
        else { return }
        // a correction of this message that waits in its lane already is this press's: a second press sends none
        guard !outboxQueue.requests(in: scope).contains(where: { $0.replacesRequestID == message.id }) else { return }
        // a correction is about what its message is about (`HubState.correctionAbout`), and goes also where it is not
        await sendText(words, recipient: message.chatRecipient, replaces: message.id,
                       about: state?.correctionAbout(of: message))
    }
    var chatAgent: String {
        if case .agent(let name) = destination { return name }
        return "manager"
    }
    /// A reply came in this agent's chat after the owner last had that chat open: by the marks of this reading's hub
    /// generation, and none while that generation has no marks yet (`markRepliesSeen`).
    func hasNewReply(from agent: String) -> Bool {
        guard let state, seenContext == "\(hub.absoluteString)\n\(state.db)" else { return false }
        return newestReply(agent) > (seenReplies[agent] ?? 0)
    }

    func newestReply(_ agent: String) -> Int {
        newestReplies[agent] ?? 0
    }

    /// The agent has written in its chat at least once, so Mark as unread has a reply to mark.
    func hasReply(from agent: String) -> Bool {
        newestReply(agent) > 0
    }

    /// Mark as read, from the right-click of the agent's row: its newest reply counts as seen, as if he had opened
    /// the chat.
    func markRead(_ agent: String) {
        guard let state else { return }
        markRepliesSeen()
        guard seenContext == "\(hub.absoluteString)\n\(state.db)" else { return }   // its marks wait (markRepliesSeen)
        if keptUnread == agent { keptUnread = nil }
        var seen = seenReplies
        seen[agent] = newestReply(agent)
        keep(seen, context: seenContext)
    }

    /// Mark as unread: the agent's newest reply is new again, so its dot comes back until he opens the chat.
    func markUnread(_ agent: String) {
        guard let state, newestReply(agent) > 0 else { return }
        markRepliesSeen()
        guard seenContext == "\(hub.absoluteString)\n\(state.db)" else { return }   // its marks wait (markRepliesSeen)
        if case .agent(let open) = destination, open == agent { keptUnread = agent }
        var seen = seenReplies
        seen[agent] = newestReply(agent) - 1
        keep(seen, context: seenContext)
    }

    /// The agents pinned to the top of the sidebar on this hub, newest pin first.
    var pinned: [String] { pins[hub.absoluteString] ?? [] }

    /// Pin to top, or Unpin, from the right-click of the agent's row.
    func togglePin(_ agent: String) {
        let list = (pinned.contains(agent) ? [] : [agent]) + pinned.filter { $0 != agent }
        pins[hub.absoluteString] = list.isEmpty ? nil : list
        AppDefaults.store.set(pins, forKey: "pinnedAgents")
    }

    /// The open chat's replies are seen. A new hub generation takes the replies that it has as seen, so that only later
    /// replies are new: **once its reading holds every report** (owner API 1.258). Before the blocks of older reports
    /// came, an agent whose newest reply is in one of them would take an older reply as seen, and its chat would show
    /// that reply as new when the block comes (a restore, a first connect). Until then no chat shows a new reply. A read
    /// of the lists of older rows that failed ends the wait: then the marks take the reading as it is.
    func markRepliesSeen() {
        guard let state else { return }
        let context = "\(hub.absoluteString)\n\(state.db)"
        if seenContext != context, let window = lastWindow, window.db == state.db, rowsReadFailed != state.db {
            if window.seq != nil, cursorCache.hub == hub {
                if let head = window.older_rows?.reports, indexedHeads["reports"] != head.mark { return }
            } else if olderRows.behind(window).contains(.reports) { return }
        }
        var seen = seenContext == context ? seenReplies : [:]
        if seenContext != context { for agent in state.agents { seen[agent.name] = newestReply(agent.name) } }
        // **Not while a card over the window covers the chat** (`chatCover`): its replies are read when it closes. A new
        // generation's marks above come whatever covers it: they say what was there, not what he read.
        if chatCover == nil, case .agent(let name) = destination, name != keptUnread, shown.countsAsRead(name) {
            seen[name] = newestReply(name)
        }
        keep(seen, context: context)
    }

    /// **What covers the open chat now, or nil** (`ChatCover`), in the order in which they stand over each other: the
    /// take-over card, the card over the window, a secret's card, Add secret, Delete…'s confirmation, and the task-cost
    /// drilldown. Each one's close reads the chat again (`markRepliesSeen`), so the gate has one place.
    var chatCover: ChatCover? {
        if takeOverCard != nil { return .takeOver }
        if detail != nil { return .detail }
        if secretCard != nil { return .secretCard }
        if secretForm != nil { return .secretForm }
        if deleting != nil { return .deleting }
        if agentTasks != nil { return .agentTasks }
        return nil
    }

    func keep(_ seen: [String: Int], context: String) {
        guard seen != seenReplies || seenContext != context else { return }
        seenContext = context; seenReplies = seen
        AppDefaults.store.set(["context": context, "seen": seen], forKey: "chatRepliesSeen")
    }
}
