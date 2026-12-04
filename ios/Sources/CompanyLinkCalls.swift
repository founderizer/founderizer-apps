import FleetCore
import Foundation
import Synchronization

/// **One company's calls to the mailbox, only while the app is in front** (B9 7, m4: "in front, one held call for each
/// company; in the background, none"). Each link has its own client of the mailbox, with its own system session
/// (`SharedLinkMailbox.network`), so no connection carries two companies' calls; this gate stands between that client
/// and its session. When the app leaves the front, each call in flight ends at once (the held wait too), and no call
/// starts; when it comes back, each call that the background ended goes again as it was, so the store sees one call
/// that took longer and counts no failure (5a's store waits longer after each failure). A wait and a put that go again
/// are safe: a wait reads, and the hub drops a second copy of a put's sealed bytes.
final class CompanyLinkCalls: Sendable {
    typealias Answer = (status: Int, retryAfter: String?, body: Data)

    private struct State {
        var front = false
        /// True once the link ended (`close`): each waiting call ends, and none starts.
        var closed = false
        /// Each call in flight, by its own id: the task of its one try.
        var running: [UUID: Task<Answer, any Error>] = [:]
        /// Each call that waits for the front.
        var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]
        /// Tries that the background ended, for a check.
        var ended = 0
        /// Tries that started, for a check.
        var started = 0
    }

    private let state = Mutex(State())
    private let base: SharedLinkMailbox.Transport

    /// `base`: the session's calls (a check gives its own).
    init(base: @escaping SharedLinkMailbox.Transport = SharedLinkMailbox.network()) {
        self.base = base
    }

    /// The transport that the company's mailbox client calls.
    var transport: SharedLinkMailbox.Transport {
        { [self] request, most in try await call(request, most) }
    }

    /// The app is in front, or not: in front each waiting call goes; out of it each call in flight ends.
    func setFront(_ front: Bool) {
        let (resume, cancel) = state.withLock { s -> ([CheckedContinuation<Void, Never>], [Task<Answer, any Error>]) in
            s.front = front
            if front {
                let waiting = Array(s.waiting.values)
                s.waiting = [:]
                return (waiting, [])
            }
            return ([], Array(s.running.values))
        }
        for task in cancel { task.cancel() }
        for one in resume { one.resume() }
    }

    /// **The link ended**: each call in flight ends, each call that waits for the front ends with no answer, and none
    /// starts again.
    func close() {
        let (resume, cancel) = state.withLock { s -> ([CheckedContinuation<Void, Never>], [Task<Answer, any Error>]) in
            s.closed = true
            s.front = false
            let waiting = Array(s.waiting.values)
            s.waiting = [:]
            return (waiting, Array(s.running.values))
        }
        for task in cancel { task.cancel() }
        for one in resume { one.resume() }
    }

    /// (tries that started, tries that the background ended), for a check.
    var counts: (started: Int, ended: Int) { state.withLock { ($0.started, $0.ended) } }

    private func call(_ request: URLRequest, _ most: Int) async throws -> Answer {
        let id = UUID()
        while true {
            await untilFront(id)
            if state.withLock({ $0.closed }) { throw URLError(.cancelled) }
            let task = state.withLock { s -> Task<Answer, any Error>? in
                guard s.front else { return nil }        // the app left the front again before the try began
                let task = Task { [base] in try await base(request, most) }
                s.running[id] = task
                s.started += 1
                return task
            }
            guard let task else { continue }
            do {
                let answer = try await task.value
                state.withLock { $0.running[id] = nil }
                return answer               // an answer that came is the call's, also as the background ended it: a put
                                            // that went is never put again
            } catch {
                let again = state.withLock { s -> Bool in
                    s.running[id] = nil
                    if task.isCancelled { s.ended += 1 }
                    return task.isCancelled && !s.closed
                }
                if again { continue }       // the background ended it: it goes again in front
                throw error
            }
        }
    }

    /// Returns at once in front; else when the app comes to the front.
    private func untilFront(_ id: UUID) async {
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            let now = state.withLock { s -> Bool in
                if s.front || s.closed { return true }
                s.waiting[id] = resume
                return false
            }
            if now { resume.resume() }
        }
    }
}
