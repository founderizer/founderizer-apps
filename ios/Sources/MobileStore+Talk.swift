import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// MARK: The talk (owner feature `voice_talk`; `TalkSession`)

extension MobileStore {
    /// **Words that a write of the talk or of Siri may carry**: some, and no more than the hub takes (`talkWrite`,
    /// `SiriHub`).
    nonisolated static func takesText(_ text: String) -> Bool { !text.isEmpty && text.count <= textLimit }

    /// **One write of a talk, after his words or his spoken yes** (`TalkSession`): his words to an agent's chat, his
    /// answer to an open card (an option, the ticked options or his words), or a task's Pause or Stop. It is saved in
    /// the Outbox and sent as every write is (`dispatch`), with its own number, once.
    func talkWrite(_ words: String, to recipient: String, needID: Int? = nil, choice: Int? = nil,
                   choices: [Int]? = nil, command: OwnerCommand? = nil, talk: Bool = false) async -> TalkSent {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if KeyInText.contains(text) { return .key }
        // **While the screen is locked, a talk answers no card and stops no task** (`leftWhileTalking`): words to a chat,
        // new work and a Pause go
        if leftWhileTalking, needID != nil { return .refused(TalkWords.never) }
        if leftWhileTalking, case .control(_, .stop)? = command { return .refused(TalkWords.stopLocked) }
        let scope: OutboxScope = command?.outboxScope ?? needID.map(OutboxScope.need) ?? chatScope(for: recipient)
        guard canWrite(in: scope), let snapshot, clearRefused(in: scope) else {
            return .refused(storageError ?? keyWords ?? unavailableWords ?? TalkWords.notSent)
        }
        if let needID {
            guard !outboxQueue.hasPendingAnswer(for: needID),
                  let need = openNeeds.first(where: { $0.id == needID }), VoiceNote.answersByVoice(need) else {
                return .refused(TalkWords.never)
            }
            if let choice, !need.choices.indices.contains(choice) || Self.startsOnTheMac(need, choice) {
                return .refused(TalkWords.notSent)
            }
            if let choices, !need.combines || choices.isEmpty || !choices.allSatisfy(need.choices.indices.contains) {
                return .refused(TalkWords.notSent)
            }
        } else if let command {
            guard features.contains(Self.taskControls) else { return .refused(TalkWords.notSent) }
            // the refusal of an earlier Pause or Stop of this task is no word about this one (as `pause(task:)`)
            if case .control(let task, _) = command { pauseRefusals[task] = nil }
        } else {
            guard canChat(with: recipient) else {
                return .refused(chatUnavailableWords(recipient) ?? TalkWords.notSent)
            }
        }
        guard command != nil || Self.takesText(text) else { return .refused(TalkWords.notSent) }
        let request = command.map {
            PendingRequest(hub: hub, database: snapshot.db, client: installation, command: $0, text: "")
        } ?? PendingRequest(hub: hub, database: snapshot.db, client: installation, needID: needID, choice: choice,
                            choices: choices, recipient: needID == nil && supportsDirectChat ? recipient : nil,
                            text: text)
        if command == nil, choice == nil, choices == nil {
            VoiceMarks.remember(request.requestID, talk: talk && needID == nil)
        }
        if let needID { answersTaken[needID] = nil; takenAtRead[needID] = nil }
        do {
            try outbox.enqueue(request)
            outboxQueue.append(request)
        } catch {
            enqueueFailed(error)
            return .refused(storageError ?? TalkWords.notSent)
        }
        // sent only on its own receipt, or a read that holds it (R23): a request that left with neither did not go
        if await dispatch(request) { return .sent(request.requestID) }
        if let waiting = outboxQueue.request(id: request.requestID) {
            if let line = waiting.notSentLine { return .refused(line) }
            // **a Pause or a Stop of a talk that got no answer leaves the Outbox at once**: the talk says "Not sent", he
            // can say it again, and no later write waits behind it unseen (the hub refuses a Stop of a stopped task)
            guard command != nil, !isSending(in: request.scope),
                  (try? outbox.clear(matching: request.requestID)) != nil else { return .lost }
            outboxQueue.remove(matching: request.requestID)
            if outboxQueue.stalledRequests.isEmpty { sendError = nil }
            return .refused(TalkWords.notSent)
        }
        // a refused Pause or Stop leaves the Outbox by itself, with its words on its task (`pauseState`)
        if case .control(let task, _)? = command, case .refused(let line)? = pauseState(of: task) { return .refused(line) }
        // it left with no receipt: behind a refusal of login text in its lane, or with its hub or generation
        return .refused(TalkWords.notSent)
    }
}
