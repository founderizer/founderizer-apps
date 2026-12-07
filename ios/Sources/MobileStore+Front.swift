import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The app in front and at the back: the key's hold, the background time and a read's hold.
extension MobileStore {
    // MARK: The read loop

    /// The app came to the front, or left it. It reads nothing in the background: a ping will bring it forward
    /// (MOBILE-APP.md 9). The key is taken once when it comes forward and dropped when it leaves.
    /// `talkEnded`: the leave that waited for a talk runs now (`talkLeaveIfDone`), and the talk hears nothing more.
    func setForeground(_ value: Bool, talkEnded: Bool = false) {
        // **His answers that wait with Undo go when the app leaves the front** (`releaseHeldAnswers`): it may end there,
        // and an answer that only waited in memory would be lost. Also in the app that hosts the unit tests, which
        // reads no hub for it.
        if !value { releaseHeldAnswers() }
        // a send that got no answer goes again by itself only while the app stays in front (F10, C1)
        if !value { forgetResends() }
        let reads = presence.reads
        // **A talk keeps the reads and this phone's key while the screen is locked** (`talkKeeps`), and the talk knows
        // when the leave came and when it ended (its bounds while locked, `TalkSession.lockedMost`)
        if !value, talkKeeps {
            if !leftWhileTalking { presence = .behindTalking(reads: reads); talking?.behind(true) }
            return
        }
        if leftWhileTalking, !talkEnded { talking?.behind(false) }
        // **The app that hosts the unit tests reads no hub** (fix round 2): it starts with no hub address of a check's
        // own, and the built-in one is the owner's real hub, which no test may reach.
        guard !Self.hostsTests else {
            presence = value ? .front(reads: false) : .behind
            return
        }
        presence = value ? .front(reads: true) : .behind
        guard value != reads else { return }
        if value {
            // a key that the leave kept for the sends of his held answers goes now: each return asks for him again
            if keyKeptForSends { lockKey() }
            endLeaveTime()
            guard reading == nil else { return }
            // **A return to the front holds the old reading's marks for its read's first second, as the launch does**
            // (fix round 2, item 86; D-1 rule 2): back after more than 45 s the marks went grey and Settings said
            // "Last read" for the whole read, which answers in a moment. A reading whose read failed is not held: its
            // line stays.
            if Self.holdsOnReturn(hasReading: snapshot != nil, readFailed: readError != nil) { firstReadWaits = true }
            if firstReadWaits { holdFirstRead() }
            reading = Task { [weak self] in
                // No Face ID for a phone with no hub, or in the sample fleet: there is no hub to reach with the key.
                if self?.hasNoHub == false, self?.sample == false { await self?.unlock() }
                await self?.refresh()
                while !Task.isCancelled {
                    // The read on the clock counts from the last read, whoever ran it: a read that a change of the
                    // hub asked for takes the place of this one instead of adding one.
                    let wait = self?.untilRead ?? 30
                    do { try await Task.sleep(for: .seconds(max(wait, 0.1))) } catch { return }
                    if self?.untilRead == 0 { await self?.refresh() }
                }
            }
        } else {
            reading?.cancel()
            reading = nil
            endFirstReadHold()
            chatsReading?.cancel()
            chatsReading = nil
            picturesReading?.cancel()
            picturesReading = nil
            stopWatching()
            // (also at the leave that a talk held back: what its reads kept goes to the disk now, `flushKept`)
            flushKept()
            lockKeyAtTheLeave()
        }
    }

    /// **The first read after a return holds the old reading's marks for one second at most** (`firstReadWaits`): one
    /// hold at a time, so a hold of an earlier return never ends the second of a later one, and the read that answers
    /// ends it at once (`endFirstReadHold`).
    func holdFirstRead() {
        ownTasks.replace(.firstRead, with: Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            // (a hold that the next return replaced after its sleep ended never ends the newer one's second)
            guard !Task.isCancelled else { return }
            self?.endFirstReadHold()
        })
    }

    func endFirstReadHold() {
        ownTasks.cancel(.firstRead)
        if firstReadWaits { firstReadWaits = false }
    }

    /// The key leaves memory, and the keychain must give it again: no write goes until it does (`canWrite`). A leave
    /// that kept the key for its sends keeps only iOS's time for their answers (`LeaveHold.awaitsReceipts`). **The
    /// hub's changes are followed no more** (`stopWatching`): a wait or a stream would go on with no key; the next read
    /// that works follows them again, with the key that it read with.
    func lockKey() {
        if case .keepsKey(let time, let mark, let watch) = leaveHold {
            leaveHold = .awaitsReceipts(time: time, mark: mark, watch: watch)
        }
        key = nil
        if keyState == .ready { keyState = .locked }
        stopWatching()
    }

    /// **A talk runs** (`TalkSession`; the owner's yes of 25 November 2026 to the talk, which goes on when the screen
    /// locks): the move to the back keeps this phone's key in memory and the reads on while it runs, so that his words
    /// still go and the agent's reply still comes. Its End, its minute of silence or a lost connection ends it, and
    /// then the leave that waited runs: the key goes and the reads stop.
    /// **Only a live talk keeps it** (the review of 25 November 2026): the store holds the talk weakly, so a talk that is
    /// freed without its End keeps nothing, and the next read runs the leave that waited (`talkLeaveIfDone`).
    var talkKeeps: Bool { talking.map { $0.state != .ended && $0.problem == nil } ?? false }
    /// The talk that keeps the key now, or nil at its end: with none, the leave that waited for it runs.
    func keepTalk(_ talk: TalkSession?) {
        talking = talk
        talkLeaveIfDone()
    }

    /// The leave that waited for a talk runs once no live talk keeps the key: the key goes and the reads stop.
    func talkLeaveIfDone() {
        guard !talkKeeps, leftWhileTalking else { return }
        setForeground(false, talkEnded: true)
    }

    /// **The key goes as the app leaves the front, once each answer that waits to go has started with it**
    /// (`releaseHeldAnswers`, `wait`): a send reads the key in the turn that its wait ends (`transmit`), so the key
    /// stays only until no answer waits that can go in this leave (the store writes, or a send is on its way), not
    /// until the sends end. **An answer that the Outbox holds and that a slot or its lane's send will carry waits to go
    /// too** (`answersWaitToGo`; R23's first reader of round 6): with every slot taken, a released answer is saved and
    /// waits in line, and a key that went then held it until the return. **iOS's time in the background lasts until the
    /// last of those sends has its answer** (`beginBackgroundTask`; the review of 21 November 2026): an app that iOS
    /// stops before the receipt finds its send failed at the return, and the request stays in the Outbox. Where iOS
    /// gives no time, the key goes at once, and **the first answer that waits is saved in the Outbox, not sent**
    /// (`keepFirstUnsent`); where the time ends, the key goes too. What still waits goes after the return and Face ID.
    /// The read that ends a send reads nothing meanwhile (`readOnce`).
    func lockKeyAtTheLeave() {
        guard !waitingPresses.isEmpty || answersWaitToGo else { return lockKey() }
        endLeaveTime()
        let mark = UUID()
        var time = UIBackgroundTaskIdentifier.invalid
        if !backgroundTimeRefused {
            time = UIApplication.shared.beginBackgroundTask(withName: "Founderizer answer") { [weak self] in
                MainActor.assumeIsolated {
                    // (only this leave's own hold: a later leave has its own time and its own end)
                    guard let self, self.leaveHold.mark == mark else { return }
                    if !self.isForeground, self.keyKeptForSends { self.lockKey() }
                    self.endLeaveTime(mark)
                }
            }
        }
        guard time != .invalid else {
            keepFirstUnsent()
            return lockKey()
        }
        let watch: Task<Void, Never> = Task { [weak self] in await self?.watchLeave(mark) }
        ownTasks.replace(.leave, with: watch)
        leaveHold = .keepsKey(time: time, mark: mark, watch: watch)
    }

    /// **The watch of one leave's hold** (`lockKeyAtTheLeave`): the key goes once no answer that waits can still start
    /// with it, and iOS's time once the last send has its answer. A return, the next leave or the time's end ends the
    /// hold and this watch with it, so it never ends another leave's hold.
    func watchLeave(_ mark: UUID) async {
        while leaveHold.mark == mark, keyKeptForSends, !waitingPresses.isEmpty || answersWaitToGo, sending || canWrite {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard leaveHold.mark == mark else { return }
        if !isForeground, keyKeptForSends { lockKey() }
        while leaveHold.mark == mark, sending {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        endLeaveTime(mark)
    }

    /// **An answer of this hub and generation in the Outbox that goes by itself and whose send has not begun**: its
    /// card's lane waits in line for a slot, or a claim took it from the line and its send has not started yet
    /// (`OutboxQueue.headWaitsInLine`), or it waits behind the request that its lane's send carries now. Its send reads
    /// the key as it begins (`transmitHead`), so the leave keeps the key for it as for a press that waits
    /// (`lockKeyAtTheLeave`). A lane that no send carries and that waits in no line goes only at his Try again.
    var answersWaitToGo: Bool {
        guard storageError == nil else { return false }
        let hub = hub, database = snapshot?.db
        return outboxQueue.scopeOrder.contains { scope in
            guard case .need = scope else { return false }
            let lane = outboxQueue.requests(in: scope)
            let waiting: ArraySlice<PendingRequest> = outboxQueue.headWaitsInLine(scope) ? lane[...]
                : outboxQueue.claims[scope] != nil ? lane.dropFirst() : []
            return waiting.contains {
                Self.goesAgain($0) && $0.refusal == nil && $0.hub == hub && $0.database == database
            }
        }
    }

    /// The app holds iOS's time in the background for the answers of a leave.
    var holdsBackgroundTime: Bool { leaveTime != .invalid }
    /// The leave's hold ends: its watch stops, and iOS's time goes back. `mark`: only the hold of that leave.
    func endLeaveTime(_ mark: UUID? = nil) {
        switch leaveHold {
        case .none: return
        case .keepsKey(let time, let held, let watch), .awaitsReceipts(let time, let held, let watch):
            guard mark == nil || mark == held else { return }
            leaveHold = .none
            ownTasks.forget(.leave)
            watch.cancel()
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    /// **With no time in the background, the first answer that waits goes into the Outbox and is not sent** (the
    /// review of 21 November 2026): an end of the app there does not lose it, and at the return its card says "Not
    /// sent" with Try again, as a request that the app found in the Outbox at its start. The Outbox keeps one request
    /// at a time, so the answers behind it wait in memory, as a press that waits for the hub does on the Mac
    /// (`AnswerWaits`): an end of the app loses them, and their requests stay open on the hub for his answer.
    func keepFirstUnsent() {
        guard let first = waitingPresses.keys.sorted().first, canWrite(in: .need(first)),
              let press = waitingPresses[first], stillMeant(press, for: first) else { return }
        endAnswerStage(first)
        _ = saved(needID: first, press)
    }

    /// This process runs the unit tests (Xcode's test host): it reads nothing from any hub.
    nonisolated static var hostsTests: Bool { MobileClient.hostsTests }

    /// Whether a return to the front holds the marks of the reading it has for the first second of its read: a reading
    /// that is there and whose last read did not fail.
    static func holdsOnReturn(hasReading: Bool, readFailed: Bool) -> Bool { hasReading && !readFailed }

    /// **How long a request of a read may take before the reading it reads again is old** (D-1 rule 2): a second, **or
    /// twice the slowest request of the last read on a hub whose reads take longer** (fix round 3d, as the Mac's
    /// 71f8236), so that a hub that answers every request in 1.6 s does not turn the reading old in every read.
    static func readHold(after slowest: Duration) -> Duration { max(.seconds(1), slowest * 2) }

    /// One request of a read, with its hold: past `readHold`, the reading is old until a read answers (`readHeld`).
    func holding<T>(_ requested: URL, _ request: () async throws -> T) async rethrows -> T {
        let began = ContinuousClock.now
        let hold = Task { [weak self, wait = Self.readHold(after: lastRequestTook)] in
            do { try await Task.sleep(for: wait) } catch { return }
            guard let self, self.hub == requested else { return }
            self.readHeld = true
        }
        defer { hold.cancel() }
        let value = try await request()
        slowestRequest = max(slowestRequest, ContinuousClock.now - began)
        return value
    }

    /// **A first reading that comes just after the loading line showed waits until the line has stood half a
    /// second** (the Mac's `settle`; fix round 2, items 84 and 104): shown at one second, the line stays until one and a
    /// half. A reading that comes inside the first second, when no line showed, goes at once.
    /// **Each page's own line** (`line`): the line of another page that drew meanwhile (the fleet's on Chats while a
    /// chat waits) never holds this page's reading.
    static func settle(since start: ContinuousClock.Instant, line: LoadingLine.Wait) async {
        // **From the frame the line's words first drew** (fix round 3, item 43, as the Mac's item 14): counted from the
        // read's start, a line that drew a few frames after its second stood 496 ms.
        guard ContinuousClock.now - start > .seconds(1) else { return }
        var until = start + .milliseconds(1500)
        while true {
            if let shown = LoadingLine.shown(line), shown >= start { until = max(until, shown + .milliseconds(500)) }
            guard ContinuousClock.now < until else { return }
            do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
        }
    }

    /// A chat or a task opened with nothing of it read: its loading line's second counts from now.
    func beginWait(chat agent: String) { if chatItems[agent] == nil, chatSince[agent] == nil { chatSince[agent] = .now } }
    func beginWait(task id: Int) {
        if taskPages[id] == nil, taskReads[id] == nil { taskReads[id] = .awaited(since: .now) }
    }
}
