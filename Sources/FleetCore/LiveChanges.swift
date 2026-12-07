import Foundation

/// **The hub says when something the owner sees changed, and the app reads at that moment** (owner feature
/// `live_changes`). The owner wants every result on his screen at once, and every screen used to read the hub on a
/// clock of its own, from 2 to 120 seconds, with nothing to wake a loop that slept after he acted. The hub now counts
/// its changes, and `GET /ui/wait?db=&since=&wait=` answers as soon as the count moves past the token the app holds,
/// or after `wait` seconds with the same token. The app keeps one watcher on it (`FleetStore`), and a wake asks for
/// the fleet's own state and wakes the pages that read the hub. Without the feature the app reads on its clocks, as
/// before.
///
/// The pure parts live here, so that a test can hold them: the token and what makes a wake (`LiveToken`), the cap
/// on wakes (`WakeCap`), the backoff after a failed wait (`WakeBackoff`, `LiveWatch`), the nap of a page loop
/// (`PageWakes`), the read that runs once more when it is asked for during a read (`RunAgain`), and the signal that
/// a write got its answer (`HubWrites`).
public enum LiveChanges {
    public static let feature = "live_changes"
    /// The longest wait the hub takes, and the one the watcher asks for.
    public static let wait = 20
    /// At most one wake-driven read of the state, and one wake of the pages, in this many seconds.
    public static let cap: TimeInterval = 2
    /// The fleet's own read of `/ui/state`.
    public static let poll: TimeInterval = 3

    /// How long the fleet's own read of `/ui/state` waits now. **Its interval counts from the last read, whoever ran
    /// it**, so a read that a wake asked for takes the place of the next one on the clock instead of adding one.
    /// `last` and `now` are seconds of one clock that only goes forward.
    public static func untilRead(after last: TimeInterval?, now: TimeInterval, every: TimeInterval = poll) -> TimeInterval {
        guard let last else { return 0 }
        return min(every, max(0, every - (now - last)))
    }
}

/// One token of the hub's change count, `<boot>.<state>.<activity>`: the hub's start, the changes that the owner
/// sees, and the changes nobody shows (log rows, thread records, usage readings).
public struct LiveToken: Equatable, Sendable {
    /// The token as the hub wrote it: what the next wait asks from.
    public let text: String
    public let boot: String
    public let state: UInt64
    public let activity: UInt64

    /// nil for anything that is not a token. The two counts are the last two parts, so a boot with a dot in it still
    /// reads; the boot is kept to characters that travel in a query as they are.
    public init?(_ text: String?) {
        guard let text, text.utf8.count <= 200 else { return nil }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3, let state = Self.count(parts[parts.count - 2]),
              let activity = Self.count(parts[parts.count - 1]) else { return nil }
        let boot = parts.dropLast(2).joined(separator: ".")
        guard !boot.isEmpty, boot.unicodeScalars.allSatisfy({ Self.bootCharacters.contains($0) }) else { return nil }
        self.text = text
        self.boot = boot
        self.state = state
        self.activity = activity
    }

    /// **The wake**: another boot, or another state count. The activity count never wakes anything.
    public func wakes(since: LiveToken) -> Bool { boot != since.boot || state != since.state }

    /// A read of `/ui/state` with this token already shows what `other` says changed: the same boot, and a state count
    /// at least as high.
    public func covers(_ other: LiveToken) -> Bool { boot == other.boot && state >= other.state }

    private static let bootCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:-")

    private static func count(_ part: Substring) -> UInt64? {
        guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return UInt64(part)
    }
}

/// **At most one wake in `interval`, and the wakes inside it fold into one at its end.** A burst of changes — a task
/// that runs writes many — reads the state once and wakes the pages once, and the last change of the burst is still
/// read. Times are seconds of one clock that only goes forward.
///
/// **Its three states are one closed value** (`Phase`): no wake yet, a wake at a time, or a wake held for later after
/// a wake at a time. A held wake with no wake before it cannot be written.
public struct WakeCap: Sendable {
    public enum Answer: Equatable, Sendable {
        /// Wake now.
        case now
        /// Wake at this time, for this wake and every one that comes before it.
        case at(TimeInterval)
        /// A wake is already held for later, and it carries this one.
        case folded
    }

    private enum Phase: Equatable, Sendable {
        /// No wake since the start or the last `reset`: the next one goes at once.
        case idle
        /// The last wake went out at this time, and none is held.
        case woke(at: TimeInterval)
        /// The last wake went out at `last`, and one is held for `last + interval`.
        case held(last: TimeInterval)
    }

    public let interval: TimeInterval
    private var phase = Phase.idle

    public init(interval: TimeInterval = LiveChanges.cap) { self.interval = interval }

    /// The time of the last wake that went out, or nil.
    public var last: TimeInterval? {
        switch phase {
        case .idle: nil
        case .woke(let at), .held(let at): at
        }
    }

    /// A wake is held for the end of the interval.
    public var held: Bool {
        if case .held = phase { return true }
        return false
    }

    public mutating func wake(at now: TimeInterval) -> Answer {
        switch phase {
        case .held:
            return .folded
        case .woke(let last) where now - last < interval:
            phase = .held(last: last)
            return .at(last + interval)
        case .idle, .woke:
            phase = .woke(at: now)
            return .now
        }
    }

    /// The held wake went out.
    public mutating func fired(at now: TimeInterval) {
        phase = .woke(at: now)
    }

    /// Another hub or another generation: nothing is held, and the next wake goes at once.
    public mutating func reset() {
        phase = .idle
    }
}

/// How long the watcher waits after a wait that failed: 1, 2, 4, 8, 16 and then 30 seconds, each within a fifth of
/// its value either way so that two Macs of one owner do not ask together, and never under 1 or over 30.
public enum WakeBackoff {
    /// `jitter` is a draw between 0 and 1.
    public static func delay(failures: Int, jitter: Double) -> TimeInterval {
        guard failures > 0 else { return 0 }
        let base = min(30, pow(2, Double(min(failures, 6) - 1)))
        let spread = base * (0.8 + 0.4 * min(max(jitter, 0), 1))
        return min(30, max(1, spread))
    }
}

/// What the watcher holds between two waits: the token the next wait asks from, and the failures in a row.
public struct LiveWatch: Sendable {
    public private(set) var since: LiveToken
    public private(set) var failures = 0

    public init(from token: LiveToken) { since = token }

    /// What comes after one answer.
    public enum Step: Equatable, Sendable {
        /// Something changed: wake, and wait again at once.
        case wake
        /// Nothing changed in the whole wait: wait again at once.
        case wait
        /// Nothing changed, and the answer came back at once: wait this long before the next wait.
        case pause(TimeInterval)
    }

    /// **What one answer was**, in one closed list: the decision of `answered` is one switch over it.
    enum Answer: Equatable, Sendable {
        /// The boot or the state count moved.
        case changed
        /// Nothing moved, and the hub held the wait.
        case held
        /// Nothing moved, and the answer came back in under `held` seconds: the hub did not hold the wait.
        case instant
    }

    /// An answer with nothing new in fewer seconds than this is no wait.
    static let heldAtLeast: TimeInterval = 1

    static func answer(_ token: LiveToken, since: LiveToken, took seconds: TimeInterval) -> Answer {
        if token.wakes(since: since) { return .changed }
        return seconds >= heldAtLeast ? .held : .instant
    }

    /// One answer of `/ui/wait`, which took `seconds`. The next wait asks from this newest token whatever it says. A
    /// wake or a wait that was held ends the backoff. **An answer with nothing new that came back at once is no wait
    /// at all** — a hub that does not hold the wait — so it counts as a failure, and the watcher never asks such a hub
    /// in a tight loop.
    public mutating func answered(_ token: LiveToken, took seconds: TimeInterval, jitter: Double) -> Step {
        let answer = Self.answer(token, since: since, took: seconds)
        since = token
        switch answer {
        case .changed:
            failures = 0
            return .wake
        case .held:
            failures = 0
            return .wait
        case .instant:
            return .pause(failed(jitter: jitter))
        }
    }

    /// One wait that failed: how long to wait before the next one.
    public mutating func failed(jitter: Double) -> TimeInterval {
        failures += 1
        return WakeBackoff.delay(failures: failures, jitter: jitter)
    }
}

/// What one wait said.
public enum LiveAnswer: Equatable, Sendable {
    /// The hub's token now: past the one asked from, or the same one after the wait.
    case token(LiveToken)
    /// The hub has another generation now, which only a read of the state learns.
    case generationChanged
}

/// `GET /ui/wait` (owner feature `live_changes`), on a session of its own: a wait is held open by the hub for up to 20
/// seconds, longer than the shared session lets any request take.
public final class LiveChangesClient: Sendable {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 40
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    public init() {}

    /// One wait: it comes back when the hub's boot or state count is past `since`, or after `seconds`. A generation that
    /// changed answers as every other `/ui/*?db=` read does, with 409, and so does an answer for another generation.
    /// `key` is an owner device's own key, which the phone sends on every call; the Mac is known by its address and
    /// sends none.
    public func wait(hub: URL, database: String, since: LiveToken,
                     seconds: Int = LiveChanges.wait, key: String? = nil) async throws -> LiveAnswer {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/wait"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database), .init(name: "since", value: since.text),
                            .init(name: "wait", value: String(min(max(seconds, 0), LiveChanges.wait)))]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await Self.session.hubData(for: request)
        guard let response = response as? HTTPURLResponse else { throw HubError.invalidResponse }
        if response.statusCode == 409 { return .generationChanged }
        guard response.statusCode == 200 else { throw HubError.refusal(.read(status: response.statusCode, body: data)) }
        guard data.count <= 4096, let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw HubError.invalidResponse
        }
        guard answer.db == database else { return .generationChanged }
        guard let token = LiveToken(answer.token) else { throw HubError.invalidResponse }
        return .token(token)
    }

    private struct Answer: Decodable {
        let db: String
        let token: String
    }
}

/// **The page loops' one alarm clock.** A loop that reads the hub naps between two reads instead of sleeping: the nap
/// ends at its time, or at the first wake that comes after it began. A wake ends every nap that is on at that moment,
/// each one once; a nap that begins later waits for the next wake.
///
/// **Each nap is one value**: its continuation and its timer together (`Nap`), so a nap never has a timer without its
/// continuation or the other way round, and each ends once (`end`), which resumes it and cancels its timer. A timer
/// holds the clock weakly, and a clock that goes ends every nap that it still has.
@MainActor
public final class PageWakes {
    private struct Nap {
        let continuation: CheckedContinuation<Bool, Never>
        let timer: Task<Void, Never>
    }

    private var naps: [Int: Nap] = [:]
    private var last = 0
    /// The wakes so far.
    public private(set) var wakes = 0

    public init() {}

    isolated deinit {
        for nap in naps.values {
            nap.timer.cancel()
            nap.continuation.resume(returning: false)
        }
    }

    /// The naps that are on now.
    public var napping: Int { naps.count }

    /// Returns after `seconds`, or as soon as a wake comes after this call: true for a wake. It throws when its task
    /// is cancelled, as `Task.sleep` does, so a loop that slept keeps its shape.
    @discardableResult
    public func nap(_ seconds: Double) async throws -> Bool {
        try Task.checkCancellation()
        last += 1
        let id = last
        let wakesBefore = wakes
        let woken = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                guard !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                if wakes != wakesBefore {
                    continuation.resume(returning: true)
                    return
                }
                let timer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(max(0, seconds)))
                    guard !Task.isCancelled else { return }
                    self?.end(id, woken: false)
                }
                naps[id] = Nap(continuation: continuation, timer: timer)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.end(id, woken: false) }
        }
        try Task.checkCancellation()
        return woken
    }

    /// Ends every nap that is on now.
    public func wake() {
        wakes += 1
        for id in Array(naps.keys) { end(id, woken: true) }
    }

    /// The one end of a nap: by its time, a wake or its task's cancel. A nap that ended already is not there.
    private func end(_ id: Int, woken: Bool) {
        guard let nap = naps.removeValue(forKey: id) else { return }
        nap.timer.cancel()
        nap.continuation.resume(returning: woken)
    }
}

/// **A read that is asked for while it runs runs once more, and is never dropped.** The fleet's state used to be read
/// only when no read was on its way: a read asked for after a write, while the clock's read of the moment before was
/// still out, came back at once with nothing, and the write's result waited for the next clock. Now a call during a
/// run marks that the run goes once more when it ends, and waits for that one; the calls during one run share the one
/// more, **which does the work of the newest of them**: Report a problem's press of its check again (`again: true`)
/// during the first check was dropped when the run once more did the first caller's work.
///
/// **A caller whose task is cancelled stops waiting** at once; the run once more still goes. **A call from inside the
/// run's own work does not wait**: the run that it would wait for begins only when that work ends, so it marks the
/// run once more and comes back.
@MainActor
public final class RunAgain {
    /// Where the runs stand: none on its way, or one on its way with the work of the run once more, if one is asked.
    private enum Phase {
        case idle
        case running(next: (@MainActor () async -> Void)?)
    }

    private var phase = Phase.idle
    private var started = 0
    private var finished = 0
    private var waiters: [Int: (run: Int, continuation: CheckedContinuation<Void, Never>)] = [:]
    private var lastWaiter = 0

    /// The run number whose work the current task does now (per instance), so that a call from inside that run does
    /// not wait for itself, while an unstructured `Task {}` started by that run still waits during later runs.
    @TaskLocal private static var inside: [ObjectIdentifier: Int] = [:]

    public init() {}

    public var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// Runs `body`, or, while a run is on its way, waits for a run that begins after this call and does this `body`.
    public func run(_ body: @escaping @MainActor () async -> Void) async {
        if case .running = phase {
            phase = .running(next: body)
            if let callerRun = Self.inside[ObjectIdentifier(self)], finished < callerRun { return }
            await wait(for: started + 1)
            return
        }
        var work = body
        while true {
            phase = .running(next: nil)
            started += 1
            let run = started
            var nested = Self.inside
            nested[ObjectIdentifier(self)] = run
            await Self.$inside.withValue(nested) { await work() }
            finished = run
            resume(through: run)
            guard case .running(let next?) = phase else { break }
            work = next
        }
        phase = .idle
    }

    /// Waits until run `run` ended, or this task is cancelled.
    private func wait(for run: Int) async {
        lastWaiter += 1
        let id = lastWaiter
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled, finished < run else { return continuation.resume() }
                waiters[id] = (run, continuation)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.waiters.removeValue(forKey: id)?.continuation.resume() }
        }
    }

    private func resume(through run: Int) {
        let done = waiters.filter { $0.value.run <= run }
        for (id, waiter) in done {
            waiters[id] = nil
            waiter.continuation.resume()
        }
    }
}

/// **A write of this app got its answer.** Every client of the hub notes it when a POST comes back with an answer of
/// any kind, so the screens read at once what the owner's own action did — one place for every write, and not a line
/// in each view. It is the owner's own action, so nothing holds it back.
public enum HubWrites {
    public static let answered = Notification.Name("FleetCore.HubWrites.answered")

    static func note(_ request: URLRequest, center: NotificationCenter = .default) {
        guard request.httpMethod == "POST" else { return }
        center.post(name: answered, object: nil)
    }
}
