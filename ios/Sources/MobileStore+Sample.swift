import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The sample fleet.
extension MobileStore {
    // MARK: The sample fleet

    /// Opens the sample fleet (`SampleFleet.swift`) from a phone with no hub: the pages read it from now on, from its
    /// first frame, and every time in it counts back from this moment.
    func startSample() {
        guard !sample else { return }
        SampleHub.begin()
        // what only memory holds, and the composers' files, wait with the sample for its end (`FleetSource.sample`)
        source = .sample(FleetSource.BeforeSample(keyDrafts: drafts.filter { KeyInText.contains($0.value) },
                                                  keyAnswers: answers.filter { KeyInText.contains($0.value) },
                                                  staged: staged))
        staged = [:]
        use(SampleHub.address)
        tab = .chats
        Task { await refresh() }
    }

    /// Leaves the sample fleet: what it held goes, and the phone is as it was before it, with no hub.
    func leaveSample() {
        guard sample else { return }
        endSample()
        use(Self.savedHub())
        tab = .chats
        Task { await refresh() }
    }

    /// Takes the sample off this phone: a write of it that waits or that was refused, and the drafts written in it,
    /// which were never kept (`setDraft`), so the drafts of before it come back, those that look like a key too, of a
    /// chat and of an answer (`FleetSource.BeforeSample`): an answer's draft that looked like a key was lost at the
    /// sample's end. Its voice notes go too, also one that plays, so no hub's composer ever holds one.
    func endSample() {
        guard case .sample(let before) = source else { return }
        source = .own
        stagedQuotes = [:]
        dropRequests { $0.hub == SampleHub.address }
        sendError = nil
        fileFailed(nil)
        VoicePlayer.shared.stop()
        sampleSounds = [:]
        staged = before.staged
        drafts = (UserDefaults.standard.dictionary(forKey: "agentDrafts") as? [String: String] ?? [:])
            .merging(before.keyDrafts) { _, kept in kept }
        answers = (UserDefaults.standard.dictionary(forKey: "answerDrafts") as? [String: String] ?? [:])
            .merging(before.keyAnswers) { _, kept in kept }
        let seen = seenDefaults.dictionary(forKey: "mobileRepliesSeen")
        seenContext = seen?["context"] as? String ?? ""
        seenReplies = seen?["seen"] as? [String: Double] ?? [:]
    }
}
