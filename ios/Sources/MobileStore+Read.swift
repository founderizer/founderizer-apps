import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The read loop: the compact read, its cursor's cache, the chats and the tasks, and a change of hub or generation.
extension MobileStore {
    /// The chat he left: what came while it was open is drawn at once the next time.
    func settleArrivals(of agent: String) { arrivals[agent] = nil }
    /// The hub keeps a state cursor for this phone's reading (`ui_state_stream`): its reads and its watch follow it.
    var followsCursor: Bool { !sample && features.contains(HubClient.streamFeature) && snapshot?.seq != nil }
    /// How long the read on the clock waits now.
    var untilRead: TimeInterval {
        LiveChanges.untilRead(after: lastReadUptime, now: ProcessInfo.processInfo.systemUptime,
                              every: TimeInterval(readSeconds))
    }

    /// One pass of the loop: the heads of the fleet, then the page that is open, then the receipt of a request that
    /// waits. Each part is small, and an unchanged fleet answers 304 with no body at all. **A call while a pass is on
    /// its way is never dropped**: that pass runs once more when it ends, and the call comes back after that one, so
    /// what the owner just did, or what the hub just said changed, is in what the phone holds.
    func refresh() async {
        await reads.run { [self] in await readOnce() }
    }

    func readOnce() async {
        defer { lastReadUptime = ProcessInfo.processInfo.systemUptime; endFirstReadHold() }
        // a talk that was freed without its End keeps no key: its leave runs now
        talkLeaveIfDone()
        // A phone with no hub reads nothing: no hub can answer the built-in address, and no line may say one did not.
        guard !hasNoHub else { return }
        // The Mac's code link is joining this phone: its first read goes with the key that the enrolment gives.
        guard !joining else { return }
        // Nothing reads in the background, also while the key stays for the sends of his held answers.
        guard !keyKeptForSends else { return }
        if snapshot == nil, fleetSince == nil { fleetSince = .now }
        refreshing = true
        guard !keyIsHeldBack else { refreshing = false; readTimeMoves(); return }
        let requested = hub
        defer { refreshing = false; readTimeMoves() }
        readsBegun += 1
        let run = readsBegun
        // (the Outbox's fault that stood before this read: only that one may end with it, `recoverStorage`)
        let faultBefore = storageError
        // Each request of this read has its hold (`holding`); the slowest one sets the next read's.
        slowestRequest = .zero
        do {
            // **The page he opened reads first** (fix round 3, items 44 and 46): on a slow hub its read waited behind
            // the fleet's read and the other chats' (Remy's chat filled at +3.5 s on a 1.6-s hub). With a generation
            // read before, it goes now; the fleet's read follows, and the page reads again only if that changed.
            let early = snapshot?.db
            if let early {
                if let agent = openChat, !indexedChats.contains(agent) {
                    try await holding(requested) { try await readChat(agent, hub: requested, database: early) }
                }
                if let task = openTask {
                    try await holding(requested) { try await readTask(task, hub: requested, database: early) }
                }
            }
            try await holding(requested) { try await readSnapshot(requested) }
            guard requested == hub, let database = snapshot?.db else { return }
            showCountOnIcon()
            follow()
            if let agent = openChat, early != database || (followsCursor && !indexedChats.contains(agent)) {
                try await holding(requested) { try await readChat(agent, hub: requested, database: database) }
            }
            if early != database {
                if let task = openTask {
                    try await holding(requested) { try await readTask(task, hub: requested, database: database) }
                }
            }
            readChangedChats(hub: requested, database: database)
            try await holding(requested) { try await confirmPending(hub: requested, database: database) }
            await readEnded(hub: requested, database: database)
            lastRead = Date()
            decideTaken(before: run)
            // The read answered: the reading is current again, and the next read's hold follows this one's time.
            lastRequestTook = slowestRequest
            if readHeld { readHeld = false }
            readAnswered()
            writeOwedPressCopy()
            recoverStorage(blockedBy: faultBefore)
            replayTakenTalk()
            replayTakenPause()
            resendUnanswered()
            resumeStaged()
            await preparePush()
        } catch is CancellationError {
            return
        } catch {
            guard requested == hub else { return }
            // A generation change makes everything that the phone holds stale. Drop it and read the new one at once:
            // the clock's next read was up to 30 seconds away, with nothing on the pages until then.
            if case MobileError.refusal(let refusal, _) = error, refusal.status == 409 {
                forgetGeneration()
                Task { await self.refresh() }
                return
            }
            // (each takes its value only when it is another: a hub that stays away fails each read in the same words)
            let failure = ReadFailure(error), auth = (error as? MobileError)?.auth
            if readFailure != failure { readFailure = failure }
            if authProblem != auth { authProblem = auth }
            // The hub took this phone off, or its key is not taken: nothing of that hub is this phone's to count.
            if authProblem != nil { Self.setIconCount(0) }
        }
    }

    /// The hub answered a read: no line of a failure stays. Each value takes its new value only when it is another, so
    /// a page that reads one draws nothing again at each read of an unchanged fleet (slice 5).
    func readAnswered() {
        if readFailure != nil { readFailure = nil }
        if authProblem != nil { authProblem = nil }
    }

    /// The cursor's cache of `hub` goes, its folder with it (`ClientStateDB.file`): its connection first.
    func dropCursorCache(of hub: URL) {
        cursorCache.drop(hub)
        let engine = engine
        Task { await engine.dropFrames() }
    }

    /// **The cache's work and the decodes run off the main actor** (slice 5): `applyDelta`, `applySnapshot`,
    /// `projection` and `MobileSnapshot.decode` ran on it at every frame of the hub's changes, so a scroll or a touch
    /// waited for each. What the phone holds still changes on the main actor, frame after frame in their order, and only
    /// while the phone still reads the hub that it asked (`requested`): a hub that changed meanwhile keeps nothing.
    func mobileReading(_ requested: URL, database: String?) async throws
        -> (snapshot: MobileSnapshot, etag: String?, body: Data)? {
        guard !sample, features.contains(HubClient.streamFeature), snapshot?.seq != nil,
              let cache = try? cursorCache.open(requested) else {
            let result = try await client.snapshot(at: requested, key: key, database: database, etag: etag)
            if let result, requested == hub, result.snapshot.seq != nil, !sample,
               let cache = try? cursorCache.open(requested) {
                let body = result.body
                _ = await Task.detached(priority: .userInitiated) { try? cache.applySnapshot(body) }.value
            }
            return result
        }
        // The whole view at least once in ten minutes (`StateChanges.cursorWholeDue`), and otherwise the changes from
        // the cursor that the cache holds: the stream's frames, every one in its order, or a poll.
        let now = ProcessInfo.processInfo.systemUptime
        let resync = StateChanges.cursorWholeDue(lastWhole: cursorWhole, now: now)
        if cursorWhole == nil || resync { cursorWhole = now }
        let waiting = await engine.takeFrames(hub: requested, database: snapshot?.db)
        var answers = resync ? [] : waiting
        if answers.isEmpty {
            answers = [try await client.cursorData(at: requested, key: key, from: resync ? nil : (try? cache.cursor()) ?? nil)]
        }
        guard requested == hub else { throw CancellationError() }
        var changed = false, plain: (MobileSnapshot, Data)?
        func take(_ bytes: Data) async throws {
            // (the chats that follow the cursor as this frame comes: a frame before it in this read may have ended them)
            let indexed = indexedChats
            let frame = try await Task.detached(priority: .userInitiated) {
                try MobileStore.takenFrame(bytes, cache: cache, indexed: indexed)
            }.value
            guard requested == hub else { throw CancellationError() }
            switch frame {
            case .unchanged:
                return
            case .delta(let chats):
                if let chats { takeChatChanges(chats) }
                changed = true; plain = nil
            case .snapshot(let result, let failure):
                // A snapshot names none of the chats' changes since the cursor: each chat reads its page again.
                indexedChats = []; chatCursor = [:]
                if let failure { throw failure }
                changed = true; plain = (result, bytes)
            }
        }
        do { for bytes in answers { try await take(bytes) } }
        catch is CancellationError { throw CancellationError() }
        catch {
            // A gap, a newer field or a frame cut short: the changes from the cursor that the cache holds, and an
            // exact mobile snapshot when they cannot be applied either.
            do {
                let again = try await client.cursorData(at: requested, key: key, from: (try? cache.cursor()) ?? nil)
                guard requested == hub else { throw CancellationError() }
                try await take(again)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let result = try await client.snapshot(at: requested, key: key, database: nil, etag: nil)
                indexedChats = []; chatCursor = [:]
                if let result, requested == hub, result.snapshot.seq != nil {
                    let body = result.body
                    _ = await Task.detached(priority: .userInitiated) { try? cache.applySnapshot(body) }.value
                }
                return result
            }
        }
        guard changed else { return nil }
        if let plain { return (plain.0, nil, plain.1) }
        let projected = try await Task.detached(priority: .userInitiated) { () throws -> (MobileSnapshot, Data) in
            let body = try cache.projection()
            return (try MobileSnapshot.decode(body), body)
        }.value
        guard requested == hub else { throw CancellationError() }
        return (projected.0, nil, projected.1)
    }

    /// **One frame of the cursor, off the main actor** (`mobileReading`): into the cache, and decoded, with the chats'
    /// rows that it names for the chats in `indexed` (`chatChanges`). It reads and writes nothing of the store.
    nonisolated static func takenFrame(_ bytes: Data, cache: ClientStateDB, indexed: Set<String>) throws -> CursorFrame {
        let envelope = try JSONDecoder().decode(HubClient.CursorEnvelope.self, from: bytes)
        if envelope.since != nil, envelope.reset != true {
            guard try cache.applyDelta(bytes) else { return .unchanged }
            return .delta(try chatChanges(bytes, indexed: indexed))
        }
        let result = try MobileSnapshot.decode(bytes)
        do { if result.seq != nil { try cache.applySnapshot(bytes) } }
        catch { return .snapshot(result, failure: error) }
        return .snapshot(result, failure: nil)
    }

    /// **The chats' rows that one delta names**, read off the main actor: the rows that leave or change, and the new
    /// rows of the chats in `indexed`, in the hub's own words as a chat's page gives them, **decoded in one pass for the
    /// frame** (each row went to JSON and through the decoder on its own, on the main actor). nil when no chat follows
    /// the cursor, or the frame names no row of a chat.
    nonisolated static func chatChanges(_ bytes: Data, indexed: Set<String>) throws -> ChatChanges? {
        guard !indexed.isEmpty,
              let frame = try JSONSerialization.jsonObject(with: bytes) as? [String: Any] else { return nil }
        var changes = ChatChanges()
        for item in frame["tombstones"] as? [[String: Any]] ?? [] {
            guard let kind = item["kind"] as? String, ["messages","reports"].contains(kind),
                  let key = item["key"] as? String else { continue }
            changes.deleted.insert((kind == "reports" ? "report-" : "message-") + key)
        }
        var rows: [[String: Any]] = [], owners: [String] = []
        for item in frame["changes"] as? [[String: Any]] ?? [] {
            guard let kind = item["kind"] as? String, ["messages","reports"].contains(kind),
                  let key = item["key"] as? String, var row = item["value"] as? [String: Any] else { continue }
            let message = kind == "messages"
            let agent = row[message ? "recipient" : "agent"] as? String ?? "manager"
            changes.deleted.insert((message ? "message-" : "report-") + key)
            guard indexed.contains(agent) else { continue }
            row["id"] = key
            row["ts"] = row["created"]
            if message {
                row["about"] = nil
                row["answer_to"] = row["kind"] as? String == "answer" ? row["need_id"] : nil
                row["replaces"] = row["replaces_request_id"]
            } else if let flag = row["pushed"] as? NSNumber { row["pushed"] = flag.boolValue }
            row["kind"] = message ? "message" : "report"
            rows.append(row)
            owners.append(agent)
        }
        guard !changes.deleted.isEmpty else { return nil }
        if !rows.isEmpty {
            let items = try JSONDecoder().decode([MobileChatItem].self, from: JSONSerialization.data(withJSONObject: rows))
            for (agent, entry) in zip(owners, items) { changes.rows[agent, default: []].append(entry) }
        }
        return changes
    }

    /// The cursor subscription owns changes to a chat after its first complete mobile page. A late
    /// edit is applied to the row in place, even when its timestamp is behind the mobile page cursor.
    /// Keep the original page boundary for a row the phone has never read.
    func takeChatChanges(_ changes: ChatChanges) {
        let deleted = changes.deleted
        var changed = false
        for agent in indexedChats {
            let held = chatItems[agent] ?? []
            let new = (changes.rows[agent] ?? []).filter { entry in
                entry.ts >= (held.first?.ts ?? 0) || held.contains(where: { $0.id == entry.id })
            }
            guard !new.isEmpty || held.contains(where: { deleted.contains($0.id) }) else { continue }
            let rows = (held.filter { !deleted.contains($0.id) } + new).sorted { ($0.ts,$0.id) < ($1.ts,$1.id) }
            guard rows != held else { continue }
            if agent == openChat {
                for row in new where row.kind == .report && !held.contains(where: { $0.id == row.id }) {
                    arrivals[agent, default: [:]][row.id] = Date()
                }
            }
            chatItems[agent] = rows
            chatCursor[agent] = max(rows.last?.ts ?? 0, chatCursor[agent] ?? 0)
            if let sent = delivered, (sent.recipient ?? "manager") == agent, Self.holds(sent, in: rows) { delivered = nil }
            deliveredAnswers.removeAll { Self.holds($0, in: rows) }
            changed = true
        }
        if changed { keepChats(); readPictures() }
    }

    func readSnapshot(_ requested: URL) async throws {
        let answer: (snapshot: MobileSnapshot, etag: String?, body: Data)?
        // The first read of a launch names no generation: the one kept from the last launch may be gone, and the hub
        // answers a read of a gone one with a refusal, where a read of none gets the new one at once. Its tag still
        // goes, so an unchanged fleet answers 304 and what was kept is current.
        let database = lastRead == nil ? nil : snapshot?.db
        do { answer = try await mobileReading(requested, database: database) }
        catch MobileError.refusal(let refusal, _) where refusal.status == 404 || refusal.status == 503 {
            if await client.isUnclaimed(at: requested) {
                if requested == hub {
                    hubUnclaimed = true
                    snapshot = nil
                    readFailure = nil
                    authProblem = nil
                }
                return
            }
            if refusal.status == 404 { throw MobileError.noPhoneRoutes }
            throw MobileError.refusal(refusal, auth: nil)
        }
        guard let answer else {
            // 304: the fleet did not change, so what the phone holds is current.
            if requested == hub { hubUnclaimed = false }
            lastRead = Date()
            readAnswered()
            // (a request of another hub or generation that is still here leaves now too, as at a read with a body:
            // an unchanged fleet answers 304 at every read after the change, R23)
            if requested == hub, let database = snapshot?.db { dropOtherFleets(database: database) }
            return
        }
        guard requested == hub else { return }
        hubUnclaimed = false
        // The pages' loading line, when it showed, stands half a second (item 84).
        if snapshot == nil, let since = fleetSince { await Self.settle(since: since, line: .fleet) }
        fleetSince = nil
        guard requested == hub else { return }
        // The chats kept from the last launch belong to the generation they were read in.
        if (snapshot?.db ?? keptDatabase) != answer.snapshot.db { forgetGeneration(keepSnapshot: true) }
        snapshot = answer.snapshot
        updateFriendlyHubName(for: requested, snapshot: answer.snapshot)
        // The words about a key request that is no longer open go: nothing shows them again. So do the words of his
        // message under a card that closed. While the reading left out an item that does not decode, a card that it shows
        // in neither list keeps them: it can be that card (`leavesNeedsOut`).
        let open = Set(answer.snapshot.needs.map(\.id)), leftOut = answer.snapshot.leavesNeedsOut
        let shown = open.union((answer.snapshot.answered_needs ?? []).map(\.id))
        func stays(_ id: Int) -> Bool { open.contains(id) || leftOut && !shown.contains(id) }
        if clarifyDrafts.keys.contains(where: { !stays($0) }) { clarifyDrafts = clarifyDrafts.filter { stays($0.key) } }
        if proposalDrafts.keys.contains(where: { !stays($0) }) { proposalDrafts = proposalDrafts.filter { stays($0.key) } }
        // **The drafts of an answer belong to their generation**: at the first read of another one they go, from memory
        // and from the disk, or item 7's words of the old generation stood in the new item 7's box, and a plain Send
        // sent them there. Not by `forgetGeneration`, which also runs when he leaves the sample fleet, whose end gives
        // him back the drafts of before. Not in the sample, whose reading is no hub's.
        let place = answer.snapshot.db
        if !sample, answersPlace != place {
            if answersPlace != nil, !answers.isEmpty {
                answers = [:]
                keepAnswerDrafts()
            }
            answersPlace = place
            UserDefaults.standard.set(place, forKey: "answerDraftsPlace")
        }
        // So do the drafts of an answer to a request that is no longer open, from memory and from the disk.
        if answers.keys.contains(where: { Int($0).map(stays) != true }) {
            answers = answers.filter { Int($0.key).map(stays) == true }
            keepAnswerDrafts()
        }
        // **A request of another hub or generation leaves at the first read of this one** (F10, A2): it can never go
        // (it goes only to its own, `canRetry`), Settings offered no control for it, and every later write of the
        // phone waited behind it, also after a start of the app. Its words go back to no field: an agent of that name
        // on another hub is another agent. Not in the sample fleet, whose reading is no hub's.
        // (An Outbox that cannot clear it keeps it, as before, and the next read tries again.) **Every one of them, in
        // every lane** (R23): the change of hub or generation ended every send (`forgetGeneration`), so none of them is
        // on its way any more.
        dropOtherFleets(database: answer.snapshot.db)
        // A refused answer, or a refused message under a card, whose item is no longer open leaves: no card shows its
        // line and its Discard any more (F10, A1). **Also in the read that the refused send makes as it ends**, while
        // `sending` still holds: no other send carries a request then. Later reads of an unchanged fleet answer 304
        // and come not here, so the request stood in Settings as "Refused" until the next write. Not for an item that
        // the reading left out (`stays`): its words would go with it, and the next write clears it all the same.
        for candidate in outboxQueue.allRequests where candidate.refusal != nil {
            if let item = candidate.needID ?? candidate.talkNeed,
               candidate.hub == hub, candidate.database == answer.snapshot.db, !stays(item) {
                clear(refused: candidate)
            }
        }
        // The receipt's talk of a card goes once the reading has as many lines, or the card is no longer open: an item
        // that another took the place of keeps no talk, which went to the new one (review B of 20 November 2026).
        if !talkTaken.isEmpty {
            let read = Dictionary(answer.snapshot.needs.map { ($0.id, $0) }) { first, _ in first }
            let still = talkTaken.filter { id, taken in read[id].map { ($0.talk ?? []).count < taken.count } ?? false }
            if still.count != talkTaken.count { talkTaken = still }
        }
        // **The chats' drafts and the files that he picked belong to their generation** (`composersPlace`): at the first
        // read of another one they go, from memory and from the disk, or the files of an old item 7 stood in the new
        // item 7's box and went with a Send, with the attachment numbers of the old generation. Not by
        // `forgetGeneration`, which also runs when he leaves the sample fleet, whose end gives him back what he had
        // before; not in the sample, whose reading is no hub's. A first read with no record keeps them. (`place`: the
        // generation that the answers' drafts follow too, above.)
        if !sample, composersPlace != place {
            if composersPlace != nil { forgetComposers() }
            composersPlace = place
            UserDefaults.standard.set(place, forKey: "composersPlace")
        }
        keptDatabase = answer.snapshot.db
        snapshotAt = Date()
        etag = answer.etag
        keepSnapshot(answer.body, etag: answer.etag)
        let names = Set(answer.snapshot.ui_features ?? [])
        if features != names { features = names }
        shareRoster()
        markRepliesSeen()
    }

    /// One agent's conversation: the last page when the phone has not read it in this launch, and the items after its
    /// cursor otherwise. A chat kept from the last launch is read from its last page too: when that page begins after
    /// the newest item kept, the messages between are not on this phone, so what was kept goes and the page stands
    /// alone, rather than a conversation with a hole in it.
    func readChat(_ agent: String, hub requested: URL, database: String) async throws {
        let since = chatCursor[agent]
        let page = try await client.chat(at: requested, key: key, database: database, agent: agent, since: since)
        guard requested == hub, snapshot?.db == database else { return }
        // A chat that opened with nothing read shows its loading line after a second; when it showed, it stands half a
        // second (item 104).
        if chatItems[agent] == nil, let start = chatSince[agent] { await Self.settle(since: start, line: .chat) }
        chatSince[agent] = nil
        guard requested == hub, snapshot?.db == database else { return }
        if followsCursor { indexedChats.insert(agent) }
        var held = chatItems[agent] ?? []
        if since == nil, let first = page.items.first, let newest = held.last, first.ts > newest.ts { held = [] }
        let merged = Self.merge(held, page.items)
        var items = merged.items
        let fresh = merged.fresh
        // The agent's words that come into the chat he has open, after it was drawn, fade in.
        if agent == openChat, !items.isEmpty {
            let now = Date()
            for id in fresh.filter({ $0.kind == .report }).map(\.id) where arrivals[agent]?[id] == nil {
                arrivals[agent, default: [:]][id] = now
            }
        }
        items += fresh
        let read = items.sorted { ($0.ts, $0.id) < ($1.ts, $1.id) }
        chatCursor[agent] = max(page.cursor, chatCursor[agent] ?? 0)
        if let sent = delivered, (sent.recipient ?? "manager") == agent, Self.holds(sent, in: read) { delivered = nil }
        // An answer names no agent: its message is known by its request number alone.
        deliveredAnswers.removeAll { Self.holds($0, in: read) }
        guard chatItems[agent] != read else { return }
        chatItems[agent] = read
        keepChats()
        readPictures()
    }

    /// **What a chat's read brings, merged into what the phone holds** (review A2): an item it holds takes the hub's
    /// version — the words of a message he corrected where it stands, its read time — and a new one comes after it.
    /// The read kept the first version of every item, so a message corrected in place kept its old words, also after a
    /// relaunch.
    static func merge(_ held: [MobileChatItem], _ page: [MobileChatItem]) -> (items: [MobileChatItem], fresh: [MobileChatItem]) {
        let latest = Dictionary(page.map { ($0.id, $0) }) { _, last in last }
        let items = held.map { latest[$0.id] ?? $0 }
        let known = Set(items.map(\.id))
        return (items, page.filter { !known.contains($0.id) })
    }

    /// **A correction that changes his message where it stands** (owner feature `edit_in_place`), by the Mac's own
    /// question (`HubState.editsInPlace`): his message that the agent has not read and that no reply names. The hub asks
    /// again inside its write, and a read of the same moment wins: then the correction goes under it after all.
    static func editsInPlace(_ original: String, in items: [MobileChatItem]) -> Bool {
        guard let message = items.last(where: { $0.kind == .message && $0.answer_to == nil
            && $0.key.caseInsensitiveCompare(original) == .orderedSame }), message.read_at == nil else { return false }
        return !items.contains { $0.kind == .report && $0.in_reply_to?.caseInsensitiveCompare(original) == .orderedSame }
    }

    /// The items with the words of one message changed where it stands.
    static func edit(_ items: [MobileChatItem], message original: String, to text: String) -> [MobileChatItem] {
        items.map { item in
            guard item.kind == .message, item.key.caseInsensitiveCompare(original) == .orderedSame else { return item }
            var edited = item
            edited.text = text
            return edited
        }
    }

    /// The hub holds this request: its own message, or — a correction that changed its message where it stands, which
    /// leaves no message of its own — that message with the correction's words. The original's id then, else nil.
    static func held(_ request: PendingRequest, in items: [MobileChatItem]) -> (held: Bool, inPlace: String?) {
        if items.contains(where: { $0.kind == .message
            && $0.key.caseInsensitiveCompare(request.requestID.uuidString) == .orderedSame }) { return (true, nil) }
        guard let original = request.replacesRequestID, items.contains(where: { $0.kind == .message
            && $0.key.caseInsensitiveCompare(original) == .orderedSame && $0.text == request.text }) else { return (false, nil) }
        return (true, original)
    }

    /// The chats whose newest line changed since this phone read them, read in the background one after another, so
    /// that a chat opens drawn with its messages, at the newest one, and not as an empty page that fills a moment
    /// later. The open chat is the loop's own read. A read that fails ends the pass: the next read of the fleet tries
    /// again.
    func readChangedChats(hub requested: URL, database: String) {
        readPictures()
        guard chatsReading == nil else { return }
        let changed: [(name: String, ts: Double)] = agents.compactMap { agent in
            guard let last = agent.last, agent.name != openChat, chatsReadAt[agent.name] != last.ts,
                  last.ts > (chatItems[agent.name]?.last?.ts ?? 0) else { return nil }
            return (agent.name, last.ts)
        }
        guard !changed.isEmpty else { return }
        chatsReading = Task { [weak self] in
            // Who stopped a reader (a new generation, the move to the back) let it go already, and may have started
            // the next one: a stopped reader's end does not let that one go.
            defer { if !Task.isCancelled { self?.chatsReading = nil } }
            for chat in changed {
                guard let store = self, !Task.isCancelled, store.hub == requested, store.snapshot?.db == database
                else { return }
                do { try await store.readChat(chat.name, hub: requested, database: database) } catch { return }
                store.chatsReadAt[chat.name] = chat.ts
            }
        }
    }

    /// One task: the task itself every time, and the notes after the cursor.
    func readTask(_ id: Int, hub requested: URL, database: String) async throws {
        let page: MobileTaskPage
        do {
            page = try await client.task(at: requested, key: key, database: database, id: id,
                                         since: taskCursor[id] ?? 0)
        } catch MobileError.refusal(let refusal, nil) where refusal.status == 404 {
            // **The hub has no task of that number** (`TaskRead.missing`, #199): its page says so, and the read of the
            // fleet goes on. The refusal failed the whole read at each pass while that page was open.
            if requested == hub, snapshot?.db == database, taskPages[id] == nil { taskReads[id] = .missing }
            return
        }
        guard requested == hub, snapshot?.db == database else { return }
        // The task page's loading line, when it showed, stands half a second (item 84).
        if taskPages[id] == nil, let start = taskReads[id]?.since { await Self.settle(since: start, line: .task) }
        guard requested == hub, snapshot?.db == database else { return }
        taskReads[id] = nil
        var notes = taskPages[id]?.notes ?? []
        let known = Set(notes.map(\.id))
        notes += page.notes.filter { !known.contains($0.id) }
        taskPages[id] = MobileTaskPage(db: page.db, task: page.task, notes: notes.sorted { $0.id < $1.id },
                                       holds: page.holds, outcomes: page.outcomes, cursor: page.cursor)
        taskCursor[id] = max(page.cursor, taskCursor[id] ?? 0)
    }

    /// A send whose answer never arrived may still have reached the hub. The hub's own event is the proof, so the
    /// phone looks for the request's number in that chat before it does anything else (RULES.md 9). An answer to a
    /// Needs-you item is confirmed by its own receipt or by Retry, which replays the same number, **or by a read that no
    /// longer lists its item as open** (`confirmAnswer`).
    ///
    /// **One connection for the whole check** (R23): its hub, its generation and this phone's key for them, taken
    /// together before its first read and checked again before each one, so no read goes to one hub with another's key;
    /// a change of any of them ends the check. **The lane goes on after a head that it confirmed** (`drainAllReadyLanes`): a
    /// request that waited behind it never went.
    func confirmPending(hub requested: URL, database: String) async throws {
        guard requested == hub, snapshot?.db == database else { return }
        let connection = key
        func same() -> Bool { requested == hub && snapshot?.db == database && key == connection }
        // (his message under a card is no message of a chat: its own receipt or Try again confirms it)
        // (not one whose send is on its way or makes its read as it ends: the next read decides it, `isSending(in:)`)
        let candidates = outboxQueue.stalledRequests.filter {
            $0.refusal == nil && $0.hub == requested && $0.database == database && $0.command == nil
                && !isSending(in: $0.scope)
        }
        for request in candidates {
            guard same() else { return }
            if let needID = request.needID {
                await confirmAnswer(request, to: needID, hub: requested, database: database, key: connection)
                continue
            }
            let agent = request.recipient ?? "manager"
            let page = try await client.chat(at: requested, key: connection, database: database, agent: agent,
                                             since: nil)
            let found = Self.held(request, in: page.items)
            guard same() else { return }
            guard !isSending(in: request.scope), outboxQueue.head(in: request.scope)?.requestID == request.requestID,
                  found.held else { continue }
            do { try finish(request, editedInPlace: found.inPlace) }
            catch {
                storageError = String(l10n: "Cannot clear the confirmed request. Sending is blocked.")
                storageErrorDetail = error.localizedDescription
                return
            }
            outboxQueue.markSuccessorReady(in: request.scope)
            drainAllReadyLanes()
        }
    }

    /// **The requests that waited behind a head that a read confirmed never went: their lane goes on** (R23, as the
    /// Mac's read), in a send of its own, which this read does not wait for; so do the lanes that wait for a slot
    /// (`OutboxQueue.claimReadyLanes`), in line, each only to the hub and generation that the phone reads. **Not while
    /// the key is locked or the Outbox cannot be used**: their heads keep their place, and the unlock sends them
    /// (`unlock`); each caller that waits in a lane that no send holds hears it then, as at a send's end.
    func drainAllReadyLanes() {
        if storageError != nil {
            outboxQueue.clearReadyHeads()
            for scope in laneWaiters.scopes where outboxQueue.claims[scope] == nil { wakeAllWaiters(in: scope) }
            return
        }
        guard !keyIsHeldBack else {
            for scope in laneWaiters.scopes where outboxQueue.claims[scope] == nil { wakeAllWaiters(in: scope) }
            return
        }
        let hub = hub, database = snapshot?.db
        for (scope, claim) in outboxQueue.claimReadyLanes(where: { $0.hub == hub && $0.database == database }) {
            Task { await self.drain(scope, claim: claim) }
        }
    }

    /// **An answer that waits unsent, whose item the reading no longer lists as open** (the owner, 22 November 2026:
    /// "cards on the phone are left with Sending... and never complete"): the hub took it and its receipt was lost, or
    /// another hand answered the item (the Mac, the owner tools, a notification's button, the manager), or the item
    /// went. The newest page of the chat of the agent that raised it tells which: the request's own number there is the
    /// hub's write of this answer, and it ends as its receipt would have ended it (`finish`); else the request leaves,
    /// and nothing of it goes. The phone confirmed only a chat message so, and every later write waited behind such an
    /// answer until his Try again, which met the hub's "already answered" and then waited for a Discard. An item that
    /// is still open keeps its "Not sent" with Try again. An answer of his older than the chat's page or than the
    /// reading's 50 answered items leaves as one that another hand gave: the hub has the item answered all the same.
    /// A chat that does not read leaves the request for the next read, and the read itself counts as one that worked.
    /// A reading that left out an item that does not decode, and that shows this item in neither list, decides nothing
    /// (`leavesNeedsOut`): the item can be the one left out, still open, and the request keeps its "Not sent" with Try
    /// again. An item that it shows answered is known, and its answer ends as before.
    /// `connection`: this phone's key for that hub and generation, which the check took with them (`confirmPending`).
    func confirmAnswer(_ request: PendingRequest, to needID: Int, hub requested: URL, database: String,
                               key connection: String?) async {
        guard let reading = snapshot, reading.db == database, !reading.needs.contains(where: { $0.id == needID })
        else { return }
        if reading.leavesNeedsOut, reading.answered_needs?.contains(where: { $0.id == needID }) != true { return }
        var found = false
        if let answered = reading.answered_needs?.first(where: { $0.id == needID }) {
            guard let page = try? await client.chat(at: requested, key: connection, database: database,
                                                    agent: answered.by, since: nil) else { return }
            found = Self.held(request, in: page.items).held
        }
        guard requested == hub, snapshot?.db == database, key == connection,
              outboxQueue.head(in: request.scope)?.requestID == request.requestID,
              !isSending(in: request.scope) else { return }
        if found {
            do { try finish(request) }
            catch {
                storageError = String(l10n: "Cannot clear the confirmed request. Sending is blocked.")
                storageErrorDetail = error.localizedDescription
                return
            }
            outboxQueue.markSuccessorReady(in: request.scope)
            drainAllReadyLanes()
        } else if (try? outbox.clear(matching: request.requestID)) != nil {
            // (an Outbox that cannot clear it keeps it, as before, and the next read tries again)
            outboxQueue.remove(matching: request.requestID)
            outboxQueue.markSuccessorReady(in: request.scope)
            drainAllReadyLanes()
            if outboxQueue.stalledRequests.isEmpty { sendError = nil }
        }
    }

    /// Everything that belonged to one hub generation goes: its pages, its cursors and its tag. The waiting request
    /// stays, because it names its own hub and generation and Settings says so, until the first read of the new one
    /// (`readSnapshot`).
    func forgetGeneration(keepSnapshot: Bool = false) {
        // **Every send ends with its hub or generation** (R23): a send that still waits for its answer finds that it
        // holds its lane no more, and its late answer changes nothing of the new one (`transmitHead`); its caller hears
        // that it was not sent. Its request leaves at the first read of the new one (`dropOtherFleets`).
        outboxQueue.endAllSending()
        wakeEveryWaiter()
        lanesMoved()
        // **What follows a send of the old generation ends with it** (#182): its sends again by themselves, the sends
        // again of a message under a card or a Pause that its hub took, and its Pauses' marks and refusals, whose task
        // numbers name others' tasks now
        forgetResends()
        ownTasks.cancelAll { if case .replay = $0 { true } else { false } }
        talkReplayed = nil
        pauseReplayed = nil
        talkLinesAtSend = [:]
        pausesTakenAt = [:]
        pauseRefusals = [:]
        // **And each item's answer that has not reached the Outbox** (#183): its wait with Undo and its wait for the hub,
        // with their tasks; an item of that number in the new generation is another item
        endAllAnswerStages()
        ticksBack = [:]
        clarifyDrafts = [:]         // the words about a key request belong to the request of that generation
        proposalDrafts = [:]        // CLI-03: edited email proposals are keyed by need ID of this generation
        talkTaken = [:]             // and the talk under a card, which a new generation numbers anew
        talkReceipts = [:]
        // The ended heads belong to the generation they were read in.
        endedAsks = [:]
        endedFailed = nil
        if !keepSnapshot {
            snapshot = nil; snapshotAt = nil; fleetSince = nil; dropCursorCache(of: hub)
            // a reading of the generation that goes, which waits for its write, is never written (`KeptWrites`)
            keptWrites.cancel(snapshotFile)
        }
        // a page that waits for its first reading waits for the new generation's, from when it began to wait, or from now
        // (`settle`): a second change of generation in a row (a 409 after the first) keeps its loading line's time
        chatSince = openChat.map { [$0: chatSince[$0] ?? ContinuousClock.now] } ?? [:]
        // (a task that the old generation did not have is another task in the new one)
        taskReads = openTask.map { [$0: .awaited(since: taskReads[$0]?.since ?? ContinuousClock.now)] } ?? [:]
        // the words that came into a chat of the old generation name other lines in the new one (#196)
        arrivals = [:]
        // and a card's line about a key belongs to the item of that generation (#194)
        needKeyHolds = [:]
        stopWatching()
        cursorWhole = nil
        etag = nil
        features = []
        chatItems = [:]
        chatCursor = [:]
        indexedChats = []
        chatsReading?.cancel()
        chatsReading = nil
        chatsReadAt = [:]
        delivered = nil
        deliveredAnswers = []
        writtenAnswers = []
        answersTaken = [:]
        takenAtRead = [:]
        picturesReading?.cancel()
        picturesReading = nil
        picturesWaiting = []
        picturesFailed = []
        notLoaded = []
        // A new generation numbers its files from the start again: what this phone holds of the old one goes, and a
        // read on its way keeps nothing (`load`).
        filesGeneration += 1
        pictures = [:]
        pictureOrder = []
        fileBytes.forgetAll()
        fileReads = []
        // (who waited for a read of the old generation hears its end: its file is no file of the new one)
        fileReadSignal.fireAll()
        keptDatabase = nil
        // **After every write of them on its way, and with none that waits** (`KeptWrites.remove`): a write of the
        // chats that waits its turn would write them back after the file is gone.
        keptWrites.remove(chatsFile)
        taskPages = [:]
        taskCursor = [:]
        cancelCorrection()
    }

    /// The owner typed another hub address. A new address drops the old state at once: nothing of one hub shows under
    /// another.
    func connect() async {
        do {
            let next = try MobileClient.normalizedAddress(addressText)
            // The sample fleet's address is no hub: this app answers it itself.
            guard next.host?.lowercased() != SampleHub.host else { throw MobileError.invalidAddress }
            addressError = nil
            // A hub of his own ends the sample fleet: the camera's link of a code comes here too.
            if sample { endSample() }
            let switching = DeviceKey.normalizedHubKey(next) != DeviceKey.normalizedHubKey(hub) || hasNoHub
            addSavedHub(next)
            if switching {
                UserDefaults.standard.set(next.absoluteString, forKey: "hubAddress")
                use(next, keepSettings: true)
            }
            if !joining, key == nil, hasStoredKey { await unlock() }
            await refresh()
        } catch { addressError = error.localizedDescription }
    }

    /// Saves and activates `next` without starting a read yet (used by `AddHubSheet` before claiming, enrolling, or
    /// refreshing).
    func prepareHub(_ next: URL) async {
        guard next.host?.lowercased() != SampleHub.host else { return }
        addressError = nil
        addressText = next.absoluteString
        if sample { endSample() }
        let switching = DeviceKey.normalizedHubKey(next) != DeviceKey.normalizedHubKey(hub) || hasNoHub
        addSavedHub(next)
        if switching {
            UserDefaults.standard.set(next.absoluteString, forKey: "hubAddress")
            use(next, keepSettings: true)
        }
        if !joining, key == nil, hasStoredKey { await unlock() }
    }

    /// Switches to a saved hub address, loading its per-hub key from Keychain and refreshing.
    func switchHub(_ address: String) async {
        guard let next = try? MobileClient.address(address),
              next.host?.lowercased() != SampleHub.host else { return }
        let targetKey = DeviceKey.normalizedHubKey(next)
        guard targetKey != DeviceKey.normalizedHubKey(hub) || sample || hasNoHub else { return }
        addressError = nil
        addressText = next.absoluteString
        if sample { endSample() }
        addSavedHub(next)
        UserDefaults.standard.set(next.absoluteString, forKey: "hubAddress")
        use(next, keepSettings: true)
        if !joining, key == nil, hasStoredKey { await unlock() }
        await refresh()
    }

    /// Removes a saved hub and deletes its Keychain key (without touching other hubs' keys).
    /// If it was the active hub, switches to the first remaining saved hub.
    func removeHub(_ address: String) async {
        let removedURL = try? MobileClient.address(address)
        let removedKey = removedURL.map(DeviceKey.normalizedHubKey) ?? address
        let wasActive = !hasNoHub && !sample && removedKey == DeviceKey.normalizedHubKey(hub)

        savedHubs.removeAll { entry in
            let entryKey = (try? MobileClient.address(entry)).map(DeviceKey.normalizedHubKey) ?? entry
            return entryKey == removedKey
        }
        persistSavedHubs()
        if savedHubNames.removeValue(forKey: removedKey) != nil {
            persistSavedHubNames()
        }

        if let removedURL {
            try? baseDeviceKey.forHub(removedURL).remove()
            if Self.legacyKeyMatches(removedURL) {
                try? baseDeviceKey.legacy.remove()
                Self.clearLegacyKeyHub()
            }
            dropCursorCache(of: removedURL)
        }

        guard wasActive else { return }
        if let first = savedHubs.first, let nextURL = try? MobileClient.address(first) {
            addressError = nil
            addressText = nextURL.absoluteString
            UserDefaults.standard.set(nextURL.absoluteString, forKey: "hubAddress")
            use(nextURL, keepSettings: true)
            if !joining, key == nil, hasStoredKey { await unlock() }
            await refresh()
        } else {
            addressError = nil
            addressText = ""
            UserDefaults.standard.removeObject(forKey: "hubAddress")
            use(Self.noHub, keepSettings: true)
        }
    }

    /// The phone moves to another hub, or to or from the sample fleet: nothing of one shows under another.
    func use(_ next: URL, keepSettings: Bool = false) {
        claimRefreshTask?.cancel()
        claimRefreshTask = nil
        // an upload to the hub of before stops, as on the Mac (`FleetStore.connect`): its file is of that hub's
        // generation, which the next read of the new one drops (`forgetComposers`)
        for send in uploadSends.values { send.cancel() }
        let left = hub
        // the key of before leaves memory: a leave's hold keeps iOS's time for its sends, and no key (`lockKey`)
        lockKey()
        hub = next
        // what waited for the key of the hub of before stops waiting (`wait(on:while:)`)
        keyMoved()
        pressCopyOwed = false
        hubUnclaimed = false
        hubStarting = false
        keyState = hasStoredKey ? .locked : .none
        Self.setIconCount(0)        // the next read of that hub sets its own count (showCountOnIcon)
        forgetGeneration()
        dropCursorCache(of: left)   // as the Mac's `forgetFleet`: nothing of a hub that the phone left stays on it
        shareRoster()
        device = nil
        pushGiven = nil
        recoveryLooked = 0
        recoveryTaken = false       // the box of this phone at the new hub is that hub's (`takeRecoveryCopy`)
        lastRead = nil
        readFailure = nil
        readHeld = false
        lastRequestTook = .zero
        authProblem = nil
        if !(keepSettings && chatRoute == [.settings]) { chatRoute = [] }
        taskRoute = []
    }

    /// Reads this phone as the hub names it. Settings asks for it; no page needs it to work.
    func readDevice() async {
        guard let database = snapshot?.db else { return }
        let requested = hub
        do {
            let list = try await client.devices(at: requested, key: key, database: database)
            guard requested == hub else { return }
            device = list.thisDevice
        } catch { device = nil }
    }
}

/// What one frame of the cursor changed, as the work off the main actor gives it back (`MobileStore.takenFrame`).
enum CursorFrame: Sendable {
    /// A delta whose rows the cache holds already: a poll overtook a stream frame, and nothing changed.
    case unchanged
    /// A delta that the cache took, with the chats' rows that it names (`ChatChanges`), or nil for none.
    case delta(ChatChanges?)
    /// A whole reading, decoded, and why the cache could not take it, if it could not.
    case snapshot(MobileSnapshot, failure: (any Error)?)
}

/// The chats' rows that one delta of the cursor names (`MobileStore.chatChanges`).
struct ChatChanges: Sendable {
    /// The ids of the rows that leave a chat or change (`MobileChatItem.id`).
    var deleted = Set<String>()
    /// The new rows of each chat that follows the cursor, by agent, in the frame's order.
    var rows: [String: [MobileChatItem]] = [:]
}
