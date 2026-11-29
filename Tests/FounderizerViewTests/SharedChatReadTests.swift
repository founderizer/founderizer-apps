import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// Each test makes its store and reads inside a body of its own (`ViewHost.onMainLoop`): a store made outside one
/// empties the test defaults (`ViewHost.store`) while another test's body waits in `turn`. The steps that wait for a
/// read run in a task of the main actor, which the body's wait (`turn`) runs; the test checks what they saw after.
@Suite(.serialized)
struct SharedChatReadTests {
    private actor Replies {
        var count = 0
        func next() -> Int {
            count += 1
            return count
        }
    }

    /// What the task of a body saw, or why it stopped: the body waits for it.
    @MainActor private final class Outcome<Value: Sendable> {
        var value: Value?
        var failure: String?
        func fail(_ words: String) { failure = words }

        func wait(_ seconds: Double = 20) throws -> Value {
            ViewHost.turn(seconds) { value != nil || failure != nil }
            if let value { return value }
            throw ViewHost.Missing(description: failure ?? "the reads did not end in \(Int(seconds)) s")
        }
    }

    @Test func chatSwitchReusesFleetDataUntilAWriteOrExpiry() async throws {
        struct Seen: Sendable {
            let prefetched: [Bool], replies: Int, reuseAt14: Bool, reuseAt15: Bool, keptAfterWrite: Bool, again: Bool
            let second: Int?
        }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let center = NotificationCenter()
            let state = try ViewHost.reading(needs: [], features: [])
            let store = ViewHost.store(state, pageWrites: center)
            let replies = Replies()
            let item = PagePrefetch("shared", sharedAcrossAgents: true) { _, _ in await replies.next() }
            let outcome = Outcome<Seen>()
            Task { @MainActor in
                var prefetched: [Bool] = []
                for agent in ["one", "two"] {
                    prefetched.append(await store.prefetch(item, agent: agent, hub: store.hub, database: state.db))
                }
                let count = await replies.count
                guard let received = store.readingKept("shared") else { return outcome.fail("no shared reading kept") }
                let reuseAt14 = store.canReuseFleetReading("shared", at: received + .seconds(14))
                let reuseAt15 = store.canReuseFleetReading("shared", at: received + .seconds(15))
                let beforeSave = store.pageReadStart()
                center.post(name: HubWrites.answered, object: nil)
                let keptAfterWrite = store.keep(0, as: "shared", from: beforeSave)
                let again = await store.prefetch(item, agent: "one", hub: store.hub, database: state.db)
                outcome.value = Seen(prefetched: prefetched, replies: count, reuseAt14: reuseAt14, reuseAt15: reuseAt15,
                                     keptAfterWrite: keptAfterWrite, again: again, second: store.reading("shared"))
            }
            return try outcome.wait()
        }
        #expect(seen.prefetched == [true, true])
        #expect(seen.replies == 1)
        #expect(seen.reuseAt14)
        #expect(!seen.reuseAt15)
        #expect(!seen.keptAfterWrite)
        #expect(seen.again)
        #expect(seen.second == 2)
    }

    @Test func joiningAnOlderRequestCannotReplaceANewerIndependentAnswer() async throws {
        struct Seen: Sendable { let keptNew: Bool, first: String, joined: String, keptJoined: Bool, people: String? }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []), pageWrites: NotificationCenter())
            let outcome = Outcome<Seen>()
            Task { @MainActor in
                do {
                    let began = AsyncStream<Void>.makeStream()
                    let gate = AsyncStream<String>.makeStream()
                    let firstStart = store.pageReadStart()
                    let first = Task {
                        try await store.read("people", from: firstStart) {
                            began.continuation.yield(())
                            for await value in gate.stream { return value }
                            throw CancellationError()
                        }
                    }
                    var signal = began.stream.makeAsyncIterator()
                    _ = await signal.next()
                    let independent = store.pageReadStart()
                    let keptNew = store.keep("new", as: "people", from: independent)
                    let late = store.pageReadStart()
                    let close = Task {
                        try await Task.sleep(for: .milliseconds(250))
                        gate.continuation.yield("old")
                        gate.continuation.finish()
                    }
                    let joined = try await store.read("people", from: late) { "separate request" }
                    try await close.value
                    let firstValue = try await first.value
                    outcome.value = Seen(keptNew: keptNew, first: firstValue, joined: joined,
                                         keptJoined: store.keep(joined, as: "people", from: late),
                                         people: store.reading("people"))
                } catch {
                    outcome.fail("a read threw: \(error)")
                }
            }
            return try outcome.wait()
        }
        #expect(seen.keptNew)
        #expect(seen.first == "old")
        #expect(seen.joined == "old")
        #expect(!seen.keptJoined)
        #expect(seen.people == "new")
    }

    @Test func canceledPageAndFormerFleetCannotPublishInTheCurrentFleet() async throws {
        struct Seen: Sendable { let published: Bool, resources: String?, thrown: String }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []), pageWrites: NotificationCenter())
            let start = store.pageReadStart()
            let outcome = Outcome<Seen>()
            Task { @MainActor in
                let published = await Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return store.keep("obsolete", as: "resources", from: start)
                }.value
                let resources: String? = store.reading("resources")
                let thrown: String
                do {
                    _ = try await AccessSettings.readResources(store, hub: store.hub, database: "former-database")
                    thrown = "nothing"
                } catch is CancellationError {
                    thrown = "CancellationError"
                } catch {
                    thrown = "\(type(of: error))"
                }
                outcome.value = Seen(published: published, resources: resources, thrown: thrown)
            }
            return try outcome.wait()
        }
        #expect(!seen.published)
        #expect(seen.resources == nil)
        #expect(seen.thrown == "CancellationError", "the former fleet's read must end as canceled")
    }

    @Test func lateReplyCannotReplaceANewerReplyOrCrossFleets() async throws {
        struct Seen: Sendable {
            let keptNewer: Bool, keptOlder: Bool, people: String?, keptAcross: Bool, peopleAfter: String?, reuse: Bool
        }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []), pageWrites: NotificationCenter())
            let older = store.pageReadStart()
            let newer = store.pageReadStart()
            let keptNewer = store.keep("after", as: "people", from: newer)
            let keptOlder = store.keep("before", as: "people", from: older)
            let people: String? = store.reading("people")
            store.state = try ViewHost.reading(needs: [], features: [])
            let keptAcross = store.keep("wrong fleet", as: "people", from: newer)
            return Seen(keptNewer: keptNewer, keptOlder: keptOlder, people: people, keptAcross: keptAcross,
                        peopleAfter: store.reading("people"), reuse: store.canReuseFleetReading("people"))
        }
        #expect(seen.keptNewer)
        #expect(!seen.keptOlder)
        #expect(seen.people == "after")
        #expect(!seen.keptAcross)
        #expect(seen.peopleAfter == nil)
        #expect(!seen.reuse)
    }
}
