import FleetCore
import Foundation
import Observation
import os
import Testing
@testable import Founderizer

/// **A reading draws only the views whose data it changed** (the store's work of Slice 2 of the speed overhaul): the marks
/// of freshness, the chats' timeline, a picture's bytes, the card's levels and the sidebar's presences and Needs-you
/// items are each worked out once, and each view hears only the change of what it reads.
@Suite(.serialized, .timeLimit(.minutes(10))) struct StorePerfTests {
    static let now = OncePerReadingWorkTests.now

    /// A fleet of three agents seen just now: ops works on task 2 (`done` ends it), lead's task 1 waits for an input;
    /// lead raised items 5 and 3 (3 the older), ops item 4 (`answered` answers it). `seq` makes it a reading of a cache.
    static func readingData(db: String, done: Bool = false, answered: Bool = false, seq: Int? = nil) throws -> Data {
        let agents: [[String: Any]] = ["manager", "lead", "ops"].map {
            ["name": $0, "role": $0 == "manager" ? "manager" : "worker", "runtime": "claude", "can": [], "placed": true,
             "last_seen": now]
        }
        func need(_ id: Int, by: String, ago: Double, answer: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["id": id, "title": "Item \(id)", "why": "", "todo": "", "raised": now - ago, "by": by]
            if let answer { row["answer"] = answer; row["answered"] = now }
            return row
        }
        var reading: [String: Any] = [
            "schema_version": 1, "db": db, "time": now, "agents": agents, "holds": [], "outcomes": [], "notes": [],
            "permissions": [], "messages": [], "reports": [], "ui_features": [],
            "tasks": [OncePerReadingWorkTests.task(2, done ? "completed" : "working", owner: "ops", parent: 1, works: true),
                      OncePerReadingWorkTests.task(1, "input-required", owner: "lead")],
            "needs": [need(5, by: "lead", ago: 10), need(3, by: "lead", ago: 50),
                      need(4, by: "ops", ago: 30, answer: answered ? "Yes" : nil)]]
        reading["seq"] = seq
        return try JSONSerialization.data(withJSONObject: reading)
    }

    /// Each view that read a mark of freshness drew again at each read of the hub, every three seconds, with nothing
    /// changed. The bugs that this catches: a mark that reads the read's clock, its end or its answer again (each read
    /// draws every such view); a mark that misses the end of the 12 seconds of writes when no read comes, or a notice.
    @Test func aReadThatChangesNoMarkDrawsNoViewAndEachChangeOfAMarkDoes() async throws {
        struct Seen: Sendable, Equatable { var connected = false, quietRead = false, quietAt11 = false, endedAt12 = false, notice = false }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let store = ViewHost.store(try HubState.decode(Self.readingData(db: "fresh-\(UUID().uuidString)")))
            store.firstReadHasEnded()
            store.readAnswered(at: Date(), uptime: ProcessInfo.processInfo.systemUptime, instant: .now, began: .now)
            let drawn = OSAllocatedUnfairLock(initialState: [String]())
            @MainActor func watch(_ name: String) {
                withObservationTracking {
                    _ = (store.isFresh, store.marksMove, store.answersWrites, store.writesNow, store.connectionLabel)
                } onChange: { drawn.withLock { $0.append(name) } }
            }
            var seen = Seen()
            seen.connected = store.isFresh && store.answersWrites && store.connectionLabel == String(l10n: "Connected")
            watch("marks")
            // a read that answers and changes nothing: its start, its answer, its end
            store.refreshing = true
            store.readAnswered(at: Date(), uptime: ProcessInfo.processInfo.systemUptime, instant: .now, began: .now)
            store.clock = Date(); store.refreshing = false
            seen.quietRead = drawn.withLock { $0 }.isEmpty
            // the hub's last answer 11.7 s ago: the controls still write, and no read comes to end the 12 seconds
            store.answeredAt = ContinuousClock.now - .seconds(FleetStore.writesWithin - 0.3)
            seen.quietAt11 = drawn.withLock { $0 }.isEmpty && store.answersWrites
            ViewHost.turn(3) { !drawn.withLock { $0 }.isEmpty }
            seen.endedAt12 = drawn.withLock { $0 } == ["marks"] && !store.answersWrites && !store.writesNow && store.isFresh
            watch("notice")
            store.connectionError = "The hub did not answer."
            seen.notice = drawn.withLock { $0 }.last == "notice" && !store.isFresh
                && store.connectionLabel == String(l10n: "Disconnected · last state")
            return seen
        }
        #expect(seen == Seen(connected: true, quietRead: true, quietAt11: true, endedAt12: true, notice: true), "\(seen)")
    }

    /// The chat drew again at each update of the hub, a heartbeat's too, and read its rows again. The bugs that this
    /// catches: a change of tasks alone makes the chats' timeline again; a change of a reply keeps the old one.
    @Test func aChangeOfTasksKeepsTheChatsTimelineAndAChangeOfARepliesMakesItAgain() async throws {
        struct Seen: Sendable, Equatable { var ofTheCache = false, keptForTasks = false, madeForReplies = false }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("store-perf-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: folder) }
            let db = "timeline-\(UUID().uuidString)", data = try Self.readingData(db: db, seq: 1)
            let store = ViewHost.store(try HubState.decode(Self.readingData(db: db)))
            defer { store.forgetOlder() }
            store.cursorCache = CursorCache(folder: folder, view: .desktop)
            try store.cache(at: store.hub).applySnapshot(data)
            let window = try HubState.decode(data)
            store.lastWindow = window
            store.updateTimeline(window, window: window)
            var seen = Seen(ofTheCache: store.timelineMark != nil)
            let changed = OSAllocatedUnfairLock(initialState: false)
            withObservationTracking { _ = store.chatTimeline } onChange: { changed.withLock { $0 = true } }
            store.updateTimeline(window, window: window, changedKeys: ["tasks": ["1"]], whole: false)
            seen.keptForTasks = !changed.withLock { $0 }
            store.updateTimeline(window, window: window, changedKeys: ["reports": ["2"]], whole: false)
            seen.madeForReplies = changed.withLock { $0 }
            return seen
        }
        #expect(seen == Seen(ofTheCache: true, keptForTasks: true, madeForReplies: true), "\(seen)")
    }

    /// The card's levels were worked out at the press and again at the card's first draw. The bugs that this catches:
    /// a press that leaves the card's levels to its draw; a place that the reading does not list opens a card.
    @Test func aPressWorksOutTheCardsLevelsOnceAndAPlaceThatIsNotListedOpensNothing() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let store = ViewHost.store(try HubState.decode(Self.readingData(db: "card-\(UUID().uuidString)")))
            store.show(.task(2))
            let warm = store.levelsCache.map { $0.card == store.detail && $0.reading == store.readingCount } == true
            let listed = store.detailLevels?.listed == true
            store.show(.task(99))
            return [store.detail?.shown == .task(2), warm, listed]
        }
        #expect(seen == [true, true, true])
    }

    /// Each picture of the chat drew again when any one file of it came. The bugs that this catches: a picture that
    /// watches every file's bytes; a picture that misses its own file's bytes.
    @Test func theBytesOfOneFileDrawItsOwnPicturesAlone() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let store = ViewHost.store(try HubState.decode(Self.readingData(db: "files-\(UUID().uuidString)")))
            let bytes = Data("the first picture".utf8), other = Data("the second picture".utf8)
            let one = MessageAttachment(id: 1, name: "one.png", mime: "image/png", size: bytes.count,
                                        sha256: MessageAttachment.digest(bytes), created: 0)
            let two = MessageAttachment(id: 2, name: "two.png", mime: "image/png", size: other.count,
                                        sha256: MessageAttachment.digest(other), created: 0)
            let drawn = OSAllocatedUnfairLock(initialState: [Int]())
            for file in [one, two] {
                withObservationTracking { _ = store.heldBytes(of: file) } onChange: { drawn.withLock { $0.append(file.id) } }
            }
            store.keepBytes(bytes, of: one)
            return drawn.withLock { $0 }.map { "drawn \($0)" }
                + [store.heldBytes(of: one) == bytes ? "one held" : "one missing", store.heldBytes(of: two) == nil ? "two none" : "two held"]
        }
        #expect(seen == ["drawn 1", "one held", "two none"])
    }

    /// The window's body worked out each agent's presence seven times at each draw, and each sidebar row again. The bugs
    /// that this catches: a kept presence, thinking or list of items that differs from the rules (`FleetAgent.presence`,
    /// `isOpen`, the oldest item first), or one of the reading before.
    @Test func thePresencesAndItemsOfAReadingAreTheRulesOnesAndTheNextReadingsAtOnce() async throws {
        struct Seen: Sendable, Equatable { var first = false, next = false, opsChanged = false, opsItems: [Int] = [] }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let db = "presence-\(UUID().uuidString)"
            let store = ViewHost.store(try HubState.decode(Self.readingData(db: db)))
            @MainActor func direct(_ agent: FleetAgent, _ fresh: Bool, _ state: HubState) -> AgentPresence {
                let open = store.openTasksByAgent[agent.name] ?? []
                return agent.presence(isFresh: fresh, serverTime: state.time, openTasks: open, holds: state.holds ?? [],
                                      waits: state.ownerWaits(of: open), request: state.ownKeyRequest(of: agent.name),
                                      thinking: store.thinks(agent.name))
            }
            @MainActor func matches() -> Bool {
                guard let state = store.state, let book = store.presenceBook() else { return false }
                let open = state.needs.filter(\.isOpen)
                let items = ["manager", "lead", "ops"].allSatisfy { agent in
                    store.needs(by: agent).map(\.id) == state.needs.filter { $0.by == agent }.map(\.id)
                        && store.openNeeds(by: agent).map(\.id)
                            == open.filter { $0.by == agent }.sorted { ($0.raised, $0.id) < ($1.raised, $1.id) }.map(\.id)
                }
                return state.agents.allSatisfy {
                    book.glyphs[$0.name] == direct($0, store.marksMove, state)
                        && store.sidebarPresence(of: $0) == direct($0, store.isFresh, state)
                } && store.glyphThinks == Set(state.agents.map(\.name).filter { store.thinks($0) }) && items
                    && store.openNeedIDs == Set(open.map(\.id)) && store.openNeeds.map(\.id) == open.map(\.id)
            }
            @MainActor func ops() -> AgentPresence? { store.state?.agents.first { $0.name == "ops" }.map { store.sidebarPresence(of: $0) } }
            var seen = Seen(first: matches())
            let before = ops()
            store.state = try HubState.decode(Self.readingData(db: db, done: true, answered: true))
            seen.next = matches()
            seen.opsChanged = ops() != before
            seen.opsItems = store.openNeeds(by: "ops").map(\.id) + store.openNeeds(by: "lead").map(\.id)
            return seen
        }
        #expect(seen == Seen(first: true, next: true, opsChanged: true, opsItems: [3, 5]), "\(seen)")
    }
}
