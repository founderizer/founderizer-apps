import Foundation

/// **A new reading of the fleet waits while a chat or a thread scrolls** (the Mac app; the owner, 17 November 2026:
/// "scrolling up and down the fleet manager conversation does not feel smooth"). A reading draws the window again, and
/// a scroll at 120 Hz lost two to four frames to it every three seconds. The read itself goes on; its reading comes in
/// when the views that scroll rest, and at the latest when `StateReading.waitWhileScrolling` says, so the page never
/// says that its reading is old while the hub answers.
///
/// **It comes in only once the scroll has rested for `settle`** (the owner, 25 November 2026: "scrolling Fleet Manager
/// chat is SO slow"): a scroll in flicks rests for a moment between two of them, and a reading that came in then stopped
/// the main thread for 90 to 113 ms (the manager's chat on his fleet's reading, measured in a hidden copy of the app),
/// at the start of the next flick.
///
/// **Where the hold stands is one closed value** (`Phase`): settled, moving, or resting with the countdown that settles
/// it. **Each reading that waits is one value too** (`Wait`): its continuation and its deadline together, which end
/// once — by the rest, by a deadline, or by its caller's cancel — and each end cancels its deadline.
@MainActor public final class ScrollHold {
    /// How long the scroll views must rest before a reading that waits comes in.
    public static let settle: TimeInterval = 1
    /// The scroll views that move now.
    public private(set) var moving: Set<ObjectIdentifier> = []

    private enum Phase {
        /// No view moves, and none moved in the last `settle` seconds (or a deadline ended the wait).
        case settled
        /// A view moves, or rested and a view that moves again keeps the countdown from starting.
        case moving
        /// Every view rests; the countdown settles the hold after `settle` seconds.
        case settling(Task<Void, Never>)
    }

    private struct Wait {
        let continuation: CheckedContinuation<Void, Never>
        let deadline: Task<Void, Never>
    }

    private var phase = Phase.settled
    private var waits: [Int: Wait] = [:]
    private var lastWait = 0
    private let sleep: @MainActor (TimeInterval) async -> Void

    /// `sleep` waits that many seconds; a test gives its own.
    public init(sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.sleep = sleep
    }

    isolated deinit {
        if case .settling(let countdown) = phase { countdown.cancel() }
        for wait in waits.values {
            wait.deadline.cancel()
            wait.continuation.resume()
        }
    }

    private var settled: Bool {
        if case .settled = phase { return true }
        return false
    }

    /// A scroll view began to move, or came to rest. When none has moved for `settle` seconds, every reading that waits
    /// comes in; a view that moves again in that time keeps them waiting.
    public func scroll(_ view: ObjectIdentifier, moving now: Bool) {
        if now { moving.insert(view) } else { moving.remove(view) }
        if now {
            enter(.moving)
            return
        }
        guard moving.isEmpty, !settled else { return }
        let sleep = self.sleep
        enter(.settling(Task { @MainActor [weak self] in
            await sleep(Self.settle)
            guard !Task.isCancelled, let self, self.moving.isEmpty else { return }
            self.enter(.settled)
        }))
    }

    /// Returns at once when no view scrolls or rests for less than `settle`; else when they have rested that long, and at
    /// the latest after
    /// `StateReading.waitWhileScrolling(sinceAnswer:)`. **A wait that its deadline ends forgets the views that it waited
    /// for**: a view that never told that it rests holds no later reading, and one that still moves says so again at
    /// its next phase. A caller whose task is cancelled comes back at once.
    public func rest(sinceAnswer: TimeInterval?) async {
        guard !settled else { return }
        let left = StateReading.waitWhileScrolling(sinceAnswer: sinceAnswer)
        guard left > 0 else { return }
        lastWait += 1
        let id = lastWait
        let sleep = self.sleep
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                guard !Task.isCancelled, !settled else { return continuation.resume() }
                let deadline = Task { @MainActor [weak self] in
                    await sleep(left)
                    guard !Task.isCancelled, let self, self.waits[id] != nil else { return }
                    self.moving.removeAll()
                    self.enter(.settled)
                }
                waits[id] = Wait(continuation: continuation, deadline: deadline)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.end(id) }
        }
    }

    /// The one change of `phase`: the countdown of the phase before is cancelled, and a hold that settles ends every
    /// reading that waits.
    private func enter(_ next: Phase) {
        if case .settling(let countdown) = phase { countdown.cancel() }
        phase = next
        guard case .settled = next else { return }
        for id in Array(waits.keys) { end(id) }
    }

    /// The one end of a reading that waits; one that ended already is not there.
    private func end(_ id: Int) {
        guard let wait = waits.removeValue(forKey: id) else { return }
        wait.deadline.cancel()
        wait.continuation.resume()
    }
}
