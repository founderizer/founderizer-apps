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
        keyDraftsBeforeSample = drafts.filter { KeyInText.contains($0.value) }
        stagedBeforeSample = staged
        staged = [:]
        sample = true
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
    /// which were never kept (`setDraft`), so the drafts of before it come back, those that look like a key too
    /// (`keyDraftsBeforeSample`). Its voice notes go too, also one that plays, so no hub's composer ever holds one.
    func endSample() {
        sample = false
        stagedQuotes = [:]
        dropRequests { $0.hub == SampleHub.address }
        sendError = nil
        fileFailed(nil)
        VoicePlayer.shared.stop()
        sampleSounds = [:]
        staged = stagedBeforeSample
        stagedBeforeSample = [:]
        drafts = (UserDefaults.standard.dictionary(forKey: "agentDrafts") as? [String: String] ?? [:])
            .merging(keyDraftsBeforeSample) { _, kept in kept }
        keyDraftsBeforeSample = [:]
        answers = UserDefaults.standard.dictionary(forKey: "answerDrafts") as? [String: String] ?? [:]
        let seen = seenDefaults.dictionary(forKey: "mobileRepliesSeen")
        seenContext = seen?["context"] as? String ?? ""
        seenReplies = seen?["seen"] as? [String: Double] ?? [:]
    }
}
