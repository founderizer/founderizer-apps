import Foundation

/// **The callers that wait for their request's outcome in a lane of the Outbox** (R23's lanes; R25: the Mac's and the
/// iPhone's stores kept the same rule twice). A caller whose request waits behind another send of its lane waits here,
/// and a send wakes the ones whose request left the lane after each of its requests (`wakeSettled`), every one of its
/// lane when it gives its claim back (`wakeAll`), and every one at all when the lanes end with their hub or generation
/// (`wakeEvery`). Each continuation resumes once, after the record no longer holds it.
public struct LaneWaiters: Sendable {
    private var waiting: [OutboxScope: [UUID: CheckedContinuation<Void, Never>]] = [:]

    public init() {}

    /// The lanes where a caller waits.
    public var scopes: [OutboxScope] { Array(waiting.keys) }
    /// The callers that wait, in every lane.
    public var count: Int { waiting.values.reduce(0) { $0 + $1.count } }

    /// The caller of request `id` waits in `scope`.
    public mutating func add(_ id: UUID, in scope: OutboxScope, _ continuation: CheckedContinuation<Void, Never>) {
        waiting[scope, default: [:]][id] = continuation
    }

    /// The callers of `scope` whose request left the lane (`gone`, by the id that each caller waits with) go on.
    public mutating func wakeSettled(in scope: OutboxScope, gone: (UUID) -> Bool) {
        guard var map = waiting[scope], !map.isEmpty else { return }
        var finished: [CheckedContinuation<Void, Never>] = []
        for (id, continuation) in Array(map) where gone(id) {
            map.removeValue(forKey: id)
            finished.append(continuation)
        }
        waiting[scope] = map.isEmpty ? nil : map
        for continuation in finished { continuation.resume() }
    }

    /// Every caller of `scope` goes on: its send gave its claim back.
    public mutating func wakeAll(in scope: OutboxScope) {
        guard let map = waiting.removeValue(forKey: scope) else { return }
        for continuation in map.values { continuation.resume() }
    }

    /// Every caller of every lane goes on: the lanes' claims ended with their hub or generation.
    public mutating func wakeEvery() {
        let all = waiting
        waiting = [:]
        for map in all.values { for continuation in map.values { continuation.resume() } }
    }
}

extension OutboxQueue {
    /// **A refusal of login text (422) leaves none of those words on this device** (R23, both apps): the refused
    /// request stays with no words, the requests behind it in its lane leave unsent, and the other lanes stay as they
    /// are. The queue takes what the Outbox wrote, never a new read of a file that may still hold the words; when the
    /// Outbox cannot write, it takes the same scrub in memory. Gives the requests that left, and whether the Outbox's
    /// file holds the scrub: false, and sending must stop (the store's `storageError`).
    public mutating func rejectSecret(_ id: UUID, in outbox: Outbox,
                                      drafts: UserDefaults) -> (dropped: [PendingRequest], persisted: Bool) {
        do {
            let refusal = try outbox.rejectSecret(matching: id, drafts: drafts)
            sync(with: refusal.remaining)
            return (refusal.dropped, refusal.persisted)
        } catch {
            guard let refusal = Outbox.scrubbing(allRequests, rejecting: id) else { return ([], false) }
            sync(with: refusal.remaining)
            return (refusal.dropped, false)
        }
    }
}
