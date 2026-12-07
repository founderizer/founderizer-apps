import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The states of the app's updates, of its copies and of its page polls are each one value with its own steps**
/// (the implicit state machines of the app's updates and polls, 3 December 2026). Each test names the bug that it
/// catches.
@Suite(.timeLimit(.minutes(10)))
struct UpdatePollStateTests {
    /// **A page's failed reads keep the time of the first one, and a new visit counts its own break.** The bugs that it
    /// catches: a failure that moves its time on at each failed read, so the page never says that it cannot read; and a
    /// visit that keeps the old time, so its first failed read says the failure at once.
    @Test func failedReadsKeepTheirFirstTime() {
        let start = ContinuousClock.now
        var reads = PageReadStreak.reaching
        reads.fail("first", now: start)
        reads.fail("second", now: start + .seconds(30))
        #expect(reads == .failing(since: start, words: "second"))
        reads.revisit(now: start + .seconds(60))
        #expect(reads.failedSince == start + .seconds(60) && reads.words == "second")
        reads.reach()
        #expect(reads == .reaching && reads.failedSince == nil && reads.words == nil)
    }

    /// **The fleet's Updating… ends only by a reading whose read began after the hub took the press.** The bug that it
    /// catches: a read that was on its way as the hub took the press says no run goes on, and the row lost its
    /// Updating… while the run began (`UpdatesModel.read`).
    @Test func aReadOnItsWayAsThePressWasTakenKeepsUpdating() {
        let taken = ContinuousClock.now
        let press = UpdatesModel.Press.taken(at: taken)
        #expect(press.after(running: false, begun: taken - .seconds(1)) == press)
        #expect(press.after(running: true, begun: taken + .seconds(1)) == press)
        #expect(press.after(running: false, begun: taken + .seconds(1)) == .idle)
        #expect(UpdatesModel.Press.queued.after(running: false, begun: taken + .seconds(1)) == .queued)
    }

    /// **A read of another hub, or of a hub's rebuilt records, drops what the last one found and reads at once.** The bug
    /// that it catches: a build that one fleet's channel offered installed itself under another fleet, whose read waited
    /// its five minutes.
    @Test func anotherHubDropsTheLastReadsFindings() throws {
        let one = try #require(URL(string: "http://127.0.0.1:1")), two = try #require(URL(string: "http://127.0.0.1:2"))
        var schedule = AppAutoUpdate.Schedule()
        let beforeMoved = schedule.moved(to: .beforeHub)
        #expect(!beforeMoved)
        schedule.asked(.beforeHub, at: Date())
        let toA = schedule.moved(to: .hub(one, database: "a"))
        #expect(toA && schedule.askedAt == nil)
        schedule.asked(.hub(one, database: "a"), at: Date())
        let sameA = schedule.moved(to: .hub(one, database: "a"))
        #expect(!sameA && schedule.askedAt != nil)
        let toB = schedule.moved(to: .hub(one, database: "b"))
        #expect(toB && schedule.askedAt == nil)
        schedule.asked(.hub(one, database: "b"), at: Date())
        let toTwo = schedule.moved(to: .hub(two, database: "b"))
        #expect(toTwo && schedule.source == nil)
    }

    /// **His press of Update and Restart takes its turn after the read that runs, and never runs beside it.** The bugs
    /// that it catches: an install that begins while a read of the channel runs, and a wait that never ends.
    @MainActor @Test func aPressWaitsForTheReadThatRuns() async throws {
        // AppAutoUpdate initializes KeptReading<WaitingBuild>() which reads AppDefaults.store; wait for ViewHost.ready
        // to install test defaults first so parallel shards do not trip AppDefaults.use's precondition (SIGTRAP).
        try await ViewHost.keeperRuns(within: 50)
        let model = AppAutoUpdate()
        await model.take(.reading)
        let press = Task { @MainActor in await model.take(.installing) }
        for _ in 0..<50 { await Task.yield() }
        #expect(model.work == .reading)
        model.give()
        var turns = 0
        while model.work != .installing, turns < 1_000 { await Task.yield(); turns += 1 }
        #expect(model.work == .installing)
        // only once it has begun: a fault that never gives it the turn fails the test, it never holds it
        if model.work == .installing { await press.value }
        model.give()
        #expect(model.work == .idle)
    }

    /// **A copy put where a file of his stands replaces it only once whole, and a copy that cannot be put leaves his
    /// file as it was.** The bug that it catches: his file removed before the move, so a move that failed lost the copy
    /// that he had and kept none (`FleetCopy.put`, for Save copy).
    @Test func aCopyThatCannotBePutLeavesHisFile() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("put-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let his = folder.appendingPathComponent("founderizer-copy.zip")
        try Data("his".utf8).write(to: his)

        #expect(throws: (any Error).self) {
            try FleetCopy.put(folder.appendingPathComponent("gone.zip"), at: his)
        }
        #expect(try Data(contentsOf: his) == Data("his".utf8))

        let new = manager.temporaryDirectory.appendingPathComponent("new-\(UUID().uuidString).zip")
        try Data("new".utf8).write(to: new)
        try FleetCopy.put(new, at: his)
        #expect(try Data(contentsOf: his) == Data("new".utf8))
        #expect(!manager.fileExists(atPath: new.path))
        #expect(try manager.contentsOfDirectory(atPath: folder.path) == ["founderizer-copy.zip"])
    }
}
