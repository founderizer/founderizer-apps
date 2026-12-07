import Foundation
import Testing
@testable import FleetCore

/// **The one sync engine and the one reading of the Mac's and the iPhone's stores** (R25): the follow of the hub's
/// changes (`StoreEngine`), the reading that FleetCore's rules read on both (`FleetSummary`), and the parts of the
/// stores that were two copies: the bytes of the files of messages, the cursor's cache and the callers that wait in a
/// lane of the Outbox. Every hub here is a loopback address where nothing answers: the engine reaches the hub only
/// through the links that a check gives it.
@MainActor
struct StoreEngineTests {
    private static let hub = URL(string: "http://127.0.0.1:9/")!
    private static let other = URL(string: "http://127.0.0.1:10/")!
    private static let first = LiveToken("boot.1.1")

    /// A store as the engine sees it: the frames that its stream gives, the answers that its waits give, whether it
    /// takes a frame now, and the wakes that it got.
    @MainActor private final class Feed {
        var frames: [Data] = []
        var answers: [LiveAnswer] = []
        var takes = true
        var streams = 0
        var wakes: [LiveToken?] = []

        func links() -> StoreEngine.Links {
            StoreEngine.Links(
                cursor: { watch in ClientStateDB.Cursor(db: watch.database, seq: 1) },
                stream: { [weak self] _, _, receive in
                    self?.streams += 1
                    for frame in self?.frames ?? [] { try await receive(frame) }
                    try await Task.sleep(for: .seconds(60))        // the hub holds the stream open
                },
                wait: { [weak self] _, _ in
                    guard let self, !self.answers.isEmpty else {
                        try await Task.sleep(for: .seconds(60))
                        throw CancellationError()
                    }
                    return self.answers.removeFirst()
                },
                takesFrames: { [weak self] in self?.takes == true },
                wake: { [weak self] token in self?.wakes.append(token) })
        }
    }

    /// Waits for `done`, at most `seconds`.
    private func until(_ seconds: Double = 5, _ done: () async -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while await !done(), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: The follow of the hub's changes

    /// **The stream's frames reach the store's next read in their order, each one once.** A bug here: a frame taken
    /// twice, or out of its order, applies a change of the hub twice, or before the change that it follows.
    @Test func theFramesOfTheStreamGoToTheNextReadInTheirOrderOnce() async throws {
        let engine = StoreEngine(), feed = Feed()
        feed.frames = ["1", "2", "3"].map { Data($0.utf8) }
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 1, links: feed.links())
        try await until { await engine.framesWaiting == 3 }
        #expect(await engine.takeFrames(hub: Self.hub, database: "db") == feed.frames)
        #expect(await engine.takeFrames(hub: Self.hub, database: "db").isEmpty)
        await engine.stop(order: 2)
        #expect(await engine.current == nil)
    }

    /// **A frame of another hub, of another generation, or of an iPhone's app at the back reaches no read.** A bug here:
    /// a frame of the hub that the store left changes the cache of the one that it reads now.
    @Test func aFrameOfAnotherHubOrGenerationReachesNoRead() async throws {
        let engine = StoreEngine(), feed = Feed()
        feed.frames = [Data("1".utf8)]
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 1, links: feed.links())
        try await until { await engine.framesWaiting == 1 }
        #expect(await engine.takeFrames(hub: Self.other, database: "db").isEmpty)
        #expect(await engine.framesWaiting == 0)
        await engine.stop(order: 2)
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 3, links: feed.links())
        try await until { await engine.framesWaiting == 1 }
        #expect(await engine.takeFrames(hub: Self.hub, database: "db-2").isEmpty)
        await engine.stop(order: 4)
        // the app at the back: the stream runs, and its frame waits for no read
        feed.takes = false
        let streams = feed.streams
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 5, links: feed.links())
        try await until { feed.streams > streams }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await engine.framesWaiting == 0)
        await engine.stop(order: 6)
    }

    /// **The store's calls take effect in its own order** (`order`): a stop that it made before a follow, and that
    /// reaches the engine after it, ends nothing, and so does an old follow after a later stop. A bug here: a store
    /// that stops from code that does not wait (a change of hub) ends the follow of the hub that it reads next.
    @Test func aStopThatTheStoreMadeBeforeItsFollowEndsNothing() async throws {
        let engine = StoreEngine(), feed = Feed()
        feed.frames = [Data("1".utf8)]
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 2, links: feed.links())
        await engine.stop(order: 1)
        #expect(await engine.current?.hub == Self.hub)
        try await until { await engine.framesWaiting == 1 }
        await engine.stop(order: 3)
        #expect(await engine.current == nil)
        #expect(await engine.framesWaiting == 0)
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 2, links: feed.links())
        #expect(await engine.current == nil)
    }

    /// **Changes in a row wake the store once at once, and once more at the cap's end with the newest change**
    /// (`WakeCap`). A bug here: with no cap each change of a running task reads the whole state again; with the token
    /// of the second change, the read takes the third change for one that it shows already.
    @Test func changesInARowWakeTheStoreOnceAndThenWithTheNewestToken() async throws {
        let engine = StoreEngine(wakeEvery: 0.2), feed = Feed()
        let tokens = ["boot.2.1", "boot.3.1", "boot.4.1"].compactMap { LiveToken($0) }
        feed.answers = tokens.map { LiveAnswer.token($0) }
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: false, order: 1, links: feed.links())
        try await until { feed.wakes.count == 2 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(feed.wakes == [tokens[0], tokens[2]])
        await engine.stop(order: 2)
    }

    /// **A generation that the hub no longer has ends the follow and wakes the store**, whose read learns the new one.
    /// A bug here: the wait goes on against a generation that answers 409 each time, and the store never reads again.
    @Test func aChangedGenerationEndsTheFollowAndWakesTheStore() async throws {
        let engine = StoreEngine(), feed = Feed()
        feed.answers = [.generationChanged]
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: false, order: 1, links: feed.links())
        try await until { feed.wakes.count == 1 }
        #expect(feed.wakes == [nil])
        #expect(await engine.current == nil)
    }

    // MARK: One reading for both apps

    /// **The iPhone's reading and the Mac's say the same of one fleet** (`FleetSummary`; R25 ended the phone's copies of
    /// the Mac's reading, `askReading` and `markReading`): what waits for the owner, the tasks that only he can move,
    /// the usage limits, the asks with their columns, each task's mark and the mark of an answered card. A bug here: an
    /// agent's Tools boxes or its usage limit read another way on the phone, so a task that waits for his check is no
    /// task of his there, or a limited task turns as work.
    @Test func thePhonesReadingAndTheMacsSayTheSameOfOneFleet() throws {
        let now = 1_791_903_600.0
        func task(_ id: Int, _ state: String, owner: String, ask: String? = nil, works: Bool? = nil,
                  waitingOn: String? = nil) -> [String: Any] {
            var row: [String: Any] = ["id": id, "title": "Task \(id)", "details": "", "done_when": "Checked", "needs": "none",
                                      "goal": "", "owner": owner, "requester": "manager", "state": state,
                                      "created": now - 900, "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0,
                                      "started": now - 800, "last_activity": now - 60]
            row["ask"] = ask; row["works"] = works; row["waiting_on"] = waitingOn
            return row
        }
        func outcome(_ id: Int, task: Int) -> [String: Any] {
            ["id": id, "task": task, "attempt": 1, "title": "Send the note", "kind": "send", "state": "unknown"]
        }
        let limit: [String: Any] = ["since": now - 60, "until": now + 3600, "reset_known": true]
        let agents: [[String: Any]] = [
            ["name": "manager", "role": "manager", "runtime": "codex", "can": ["shell"]],
            ["name": "dev", "role": "worker", "runtime": "codex", "can": []],          // its Shell box is off
            ["name": "ops", "role": "worker", "runtime": "codex", "can": ["shell"], "limit": limit]]
        let needs: [[String: Any]] = [
            ["id": 7, "title": "Pick a region", "why": "", "todo": "", "raised": now - 300, "by": "manager"],
            ["id": 8, "title": "Add a developer", "why": "", "todo": "", "raised": now - 600, "by": "manager",
             "answer": "Yes: add dev", "answered": now - 500, "options": ["Yes: add dev", "No"], "task": 1]]
        let message: [String: Any] = ["request_id": "a", "recipient": "dev", "kind": "message", "text": "Move the images",
                                      "event_id": 1, "created": now - 1000, "client": "test", "asked": "Move the images"]
        let mac = try HubState.decode(JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "db", "time": now, "agents": agents, "notes": [], "permissions": [], "reports": [],
            "tasks": [task(1, "working", owner: "dev", ask: "a", works: true), task(2, "working", owner: "ops", ask: "a"),
                      task(3, "working", owner: "dev", waitingOn: "N-7"), task(4, "working", owner: "dev"),
                      task(5, "working", owner: "ops")],
            "needs": needs, "messages": [message], "holds": [], "outcomes": [outcome(1, task: 4), outcome(2, task: 5)],
            "ui_features": [AnsweredMark.feature]] as [String: Any]))
        let phone = MobileState(time: mac.time, db: mac.db, features: mac.ui_features, agents: mac.agents.map { SummaryAgent($0) },
                                tasks: mac.tasks, needs: mac.needs, messages: mac.messages, holds: mac.holds,
                                outcomes: mac.outcomes)
        // what the Mac says, which the phone says too
        #expect(mac.limitedTasks == [2, 5])
        #expect(mac.ownerWaits == [3: .request(id: 7, title: "Pick a region"), 4: .outcome])
        #expect(mac.ownerTasks.map(\.id) == [4] && mac.needsYouCount == 2)
        #expect(mac.asks.map(\.id) == ["a"])
        #expect(phone.limitedTasks == mac.limitedTasks)
        #expect(phone.ownerWaits == mac.ownerWaits)
        #expect(phone.ownerTasks.map(\.id) == mac.ownerTasks.map(\.id) && phone.needsYouCount == mac.needsYouCount)
        #expect(phone.asks.map(\.id) == mac.asks.map(\.id) && phone.asks.map(\.column) == mac.asks.map(\.column))
        for task in mac.tasks {
            #expect(task.mark(in: phone).symbol == task.mark(in: mac).symbol, "task \(task.id)")
            #expect(task.mark(in: phone).inWork == task.mark(in: mac).inWork, "task \(task.id)")
            #expect(task.tint(in: phone) == task.tint(in: mac), "task \(task.id)")
        }
        let names = AgentNames()
        names.read([(name: "manager", title: "Shop Manager"), (name: "dev", title: "Shop Dev")])
        let answered = try #require(mac.needs.first { $0.id == 8 })
        #expect(answered.answeredMark(in: mac, names: names)
                == .working(words: "Shop Dev · Task 1", agent: "dev", title: "Task 1"))
        #expect(answered.answeredMark(in: phone, names: names) == answered.answeredMark(in: mac, names: names))
    }

    // MARK: The parts that were two copies

    /// **Only bytes whose read checked the file are given out, and the oldest read goes first** (`AttachmentCache`). A
    /// bug here: the hub gives a number again to another file, and a chat draws, opens or saves the file of before; or
    /// a sound of the iPhone's sample fleet goes while its message still plays it.
    @Test func heldBytesAreOnlyTheFileThatTheirReadChecked() {
        func file(_ id: Int, _ words: String) -> (MessageAttachment, Data) {
            let data = Data(words.utf8)
            return (MessageAttachment(id: id, name: "\(words).txt", mime: "text/plain", size: data.count,
                                      sha256: MessageAttachment.digest(data), created: 1), data)
        }
        let (one, oneBytes) = file(1, "one"), (two, twoBytes) = file(2, "two"), (three, threeBytes) = file(3, "three")
        var cache = AttachmentCache(limit: 2)
        cache.keep(oneBytes, of: one)
        #expect(cache.held(one) == oneBytes)
        #expect(cache.held(file(1, "another").0) == nil && cache.holds(1))
        cache.keep(twoBytes, of: two)
        cache.keep(threeBytes, of: three)
        #expect(cache.held(one) == nil && cache.held(two) == twoBytes && cache.held(three) == threeBytes)
        let (sound, soundBytes) = file(-1, "sound")
        cache.pin(soundBytes, of: sound)
        cache.keep(oneBytes, of: one)
        cache.keep(twoBytes, of: two)
        #expect(cache.held(sound) == soundBytes && cache.held(three) == nil)
        cache.forget(-1)
        #expect(cache.held(sound) == nil)
        cache.forgetAll()
        #expect(cache.bytes.isEmpty)
    }

    /// **One cursor's cache is open, for the hub that the store reads, and a dropped one goes with its folder**
    /// (`CursorCache`). A bug here: a cache of the hub that the store left stays open and takes the next hub's changes,
    /// or a damaged cache comes back at the next read.
    @Test func aStoreKeepsOneCursorCacheOpenAndItsDropTakesItsFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("r25-cursor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var caches = CursorCache(folder: folder, view: .mobile)
        let first = try caches.open(Self.hub), again = try caches.open(Self.hub)
        #expect(again === first)
        _ = try caches.open(Self.other)
        #expect(caches.hub == Self.other && caches.store !== first)
        caches.drop(Self.other)
        #expect(caches.store == nil)
        let place = { (hub: URL) in ClientStateDB.file(for: hub, in: folder).deletingLastPathComponent().path }
        #expect(!FileManager.default.fileExists(atPath: place(Self.other)))
        #expect(FileManager.default.fileExists(atPath: place(Self.hub)))
    }

    /// The callers that wait in a lane, for `aCallerGoesOnOnlyWhenItsOwnRequestLeftItsLane`.
    @MainActor private final class Lanes {
        var waiters = LaneWaiters()
        var went: [String] = []
    }

    /// **A caller goes on when its own request left its lane, or when the lane's send gave its claim back**
    /// (`LaneWaiters`). A bug here: the end of one request's send tells the caller of the request behind it that it
    /// went, and the press that waits for it says sent for a message that never left the device.
    @Test func aCallerGoesOnOnlyWhenItsOwnRequestLeftItsLane() async throws {
        let lanes = Lanes(), a = UUID(), b = UUID()
        let first = Task { @MainActor in
            await withCheckedContinuation { lanes.waiters.add(a, in: .chat("nova"), $0) }
            lanes.went.append("a")
        }
        let second = Task { @MainActor in
            await withCheckedContinuation { lanes.waiters.add(b, in: .chat("nova"), $0) }
            lanes.went.append("b")
        }
        try await until { lanes.waiters.count == 2 }
        lanes.waiters.wakeSettled(in: .chat("nova")) { $0 == a }
        await first.value
        #expect(lanes.went == ["a"] && lanes.waiters.count == 1)
        lanes.waiters.wakeAll(in: .chat("nova"))
        await second.value
        #expect(lanes.went == ["a", "b"] && lanes.waiters.scopes.isEmpty)
    }

    /// CLI-06: Same-watch follow refreshes links, and overflowing framesHeld drops all frames cleanly instead of retaining a gapped tail.
    @Test func followRefreshesLinksOnSameWatchAndOverflowDropsGappedFrames() async throws {
        let engine = StoreEngine(), firstFeed = Feed(), secondFeed = Feed()
        let next = try #require(LiveToken("boot.2.1"))
        let gate = AsyncStream<Void>.makeStream()
        let links1 = StoreEngine.Links(
            cursor: { ClientStateDB.Cursor(db: $0.database, seq: 1) },
            stream: { _, _, _ in try await Task.sleep(for: .seconds(60)) },
            wait: { _, _ in
                for await _ in gate.stream { break }
                return .token(next)
            },
            takesFrames: { true },
            wake: { firstFeed.wakes.append($0) })
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: false, order: 1, links: links1)
        // Updating links on the same (hub, database, stream) watch replaces the wake callback.
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: false, order: 2, links: secondFeed.links())
        gate.continuation.yield()
        gate.continuation.finish()
        try await until { secondFeed.wakes.count == 1 }
        #expect(secondFeed.wakes == [next] && firstFeed.wakes.isEmpty)
        await engine.stop(order: 3)

        // Overflowing framesHeld (> 256 frames) must clear the queue to 0 rather than leaving frame #257 with a gap.
        let big = Feed()
        big.frames = (0...(StoreEngine.framesHeld + 2)).map { Data("\($0)".utf8) }
        await engine.follow(hub: Self.hub, database: "db", token: Self.first, stream: true, order: 4, links: big.links())
        try await until { big.streams == 1 && !big.wakes.isEmpty }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await engine.framesWaiting == 0)
        await engine.stop(order: 5)
    }
}
