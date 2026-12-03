import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// Pause at the end of an answered card's line.
extension MobileStore {
    /// **Pause at the end of an answered card's line while its task works** (his "Both (Recommended)"; the Mac's
    /// `NeedRequestCard.pausable`): the task, where what came of his answer is that task's work, the hub takes a task's
    /// controls, the task has no hold that is not released, and no Pause of it is on its way or taken with no read
    /// since. **His Pause of the task that waits unsent stands on the card, whatever its mark is now**, and its press
    /// sends that one again (`pause(task:)`): every later write of the phone waits behind it, and only Settings showed
    /// it (the review of 21 November 2026). nil otherwise.
    func pausable(_ need: OwnerNeed) -> Int? {
        guard features.contains(Self.taskControls), let snapshot, let task = need.task, !need.isOpen else { return nil }
        // his Pause (or a talk's Stop) of this task that goes, that did not go, or that the hub refused: it is on its way,
        // or its own line under the card stands for it (`pauseState`)
        if let taskPending = pending(in: .task(task)), case .control(let paused, _)? = taskPending.command,
           paused == task, taskPending.hub == hub, taskPending.database == snapshot.db {
            return nil
        }
        guard pauseState(of: task) == nil, case .working(_, let agent?, _) = answeredMark(of: need), !agent.isEmpty,
              let head = (snapshot.tasks + snapshot.recent + endedHeads).first(where: { $0.id == task }), !head.isTerminal,
              !snapshot.holds.contains(where: { $0.task == task && $0.state != "released" }),
              !pausesTaken.contains(task) else { return nil }
        return task
    }

    /// His Pause of `task` can go now.
    func canPause(_ task: Int) -> Bool { canWrite(in: .task(task)) && features.contains(Self.taskControls) }

    /// **What came of his Pause of a task, when it did not go**: it waits unsent ("Not sent", and its Try again sends
    /// the same request), or the hub refused it (its words; it left the Outbox by itself). nil otherwise.
    enum PauseState: Equatable { case notSent, refused(String) }

    /// The hub's refusal of his Pause of a task, by task, on its hub and generation, until his Discard.
    struct PauseRefusal { let hub: URL, database: String, words: String }
    /// **His Pause of `task` that did not go, as its card's line says it** (the review of 21 November 2026): a Pause
    /// that waits unsent and goes nowhere by itself, and one that the hub refused, which ended by itself with no words.
    /// **Also a talk's Stop or Pause** (`talkWrite`), which waits in the Outbox as a Pause does.
    func pauseState(of task: Int) -> PauseState? {
        let scope = OutboxScope.task(task)
        if let taskPending = pending(in: scope), case .control(let paused, _)? = taskPending.command,
           paused == task, taskPending.hub == hub, taskPending.database == snapshot?.db,
           taskPending.refusal == nil, !isSending(in: scope) {
            return .notSent
        }
        if let refused = pauseRefusals[task], refused.hub == hub, refused.database == snapshot?.db {
            return .refused(refused.words)
        }
        return nil
    }

    /// Discard of a refused Pause's line: the card offers its Pause again where its task works.
    func discardPauseRefusal(_ task: Int) { pauseRefusals[task] = nil }

    /// **The task's Pause, from an answered card**, as the task's panel on the Mac sends it: one owner command, `POST
    /// /ui/tasks/<id>/control`, which the hub takes from this phone's own key (UI-API.md, "What a device may use"). It is
    /// saved and sent as every write is, through the Outbox and once: a Pause of it that waits unsent goes again with
    /// its own number (`retry`), never as a second one.
    func pause(task: Int) async {
        let scope = OutboxScope.task(task)
        if let taskPending = pending(in: scope), case .control(let paused, _)? = taskPending.command,
           paused == task, taskPending.refusal == nil,
           taskPending.hub == hub, taskPending.database == snapshot?.db {
            guard answersWrites, !isSending(in: scope), outboxQueue.hasAvailableSlot,
                  storageError == nil, !keyIsHeldBack else { return }
            await drainScope(scope)
            return
        }
        guard canWrite(in: scope), let snapshot, features.contains(Self.taskControls), clearRefused(in: scope)
        else { return }
        pauseRefusals[task] = nil
        let request = PendingRequest(hub: hub, database: snapshot.db, client: installation,
                                     command: .control(task: task, action: .pause), text: "")
        do {
            try outbox.enqueue(request)
            outboxQueue.append(request)
        } catch {
            enqueueFailed(error)
            return
        }
        await dispatch(request)
    }

    /// **A Pause whose receipt was lost, while the reading has its task's hold**: the hub took it, so the same request
    /// goes again, once, and the hub answers with its first result (`command_run`), which confirms it. **Only then**: a
    /// Pause that the hub never took waits for his Try again under its card (`pauseState`), also after a start of the
    /// app, as every request that the app keeps does (the review of 21 November 2026: a Pause pressed with the hub away
    /// went by itself the next day). **Never without this phone's key**: then it stays for a later read, as his message
    /// under a card does (`replayTakenTalk`).
    func replayTakenPause() {
        guard let request = outboxQueue.stalledRequests.first(where: { candidate in
            guard case .control(let task, .pause)? = candidate.command, candidate.refusal == nil,
                  candidate.hub == hub, candidate.database == snapshot?.db, pauseReplayed != candidate.requestID else {
                return false
            }
            return snapshot?.holds.contains(where: { $0.task == task && $0.state != "released" }) == true
        }) else { return }
        pauseReplayed = request.requestID
        Task { [weak self] in
            while let self, self.isSending(in: request.scope) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard let self, self.outboxQueue.head(in: request.scope)?.requestID == request.requestID else { return }
            guard !self.keyIsHeldBack else { self.pauseReplayed = nil; return }
            await self.drainScope(request.scope)
        }
    }
}
