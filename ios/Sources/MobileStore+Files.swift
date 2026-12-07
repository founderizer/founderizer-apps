import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The files that the owner picks, their uploads, and the files and pictures that the hub holds.
extension MobileStore {
    /// A file as the reads and the marks name it: its number and its SHA-256, because the hub can give a number
    /// again after its file went, while this phone still shows a message that carried the file before.
    struct FileKey: Hashable {
        let id: Int
        let sha256: String
        init(_ file: MessageAttachment) { id = file.id; sha256 = file.sha256 }
    }
    /// This picture's bytes did not come: its tile says so, with its ↻.
    func didNotLoad(_ file: MessageAttachment) -> Bool { notLoaded.contains(FileKey(file)) }
    /// The words of a file that did not go or did not open, and the system's words for VoiceOver; nil clears them.
    func fileFailed(_ words: String?, detail: String? = nil) {
        fileError = words
        fileErrorDetail = detail
    }
    // MARK: The files that the owner picked

    /// One file that the owner picked for one composer: FleetCore's, which the Mac's store keeps too.
    typealias StagedFile = FleetCore.StagedFile

    /// **The numbers of a composer's files, each one still the file that the hub holds under it** (the Mac's
    /// `FleetStore.freshFiles`; the readers of 26 November 2026): a file that went up longer ago than `uploadStaysFor`
    /// goes up again first, under its own request number, so the hub makes a new row for it once its sweep took the
    /// old one. Without it, a file that a stop left could take a swept file's number again, and a message then carried
    /// one file twice and lost the other. nil while a file is not on the hub: its chip says why, and nothing goes.
    ///
    /// **By the hub's clock of now** (`hubNow`; the readers of 26 November 2026): a quiet fleet answers 304, which
    /// brings no time, so `snapshot.time` stayed hours old and no file went up again. **Each one under a new upload
    /// number** (`uploadID`): the hub answers a number that it knows with its row of before, which it sweeps at that
    /// row's hour all the same. **nil when the hub or its generation changed while a file went up again, or a file of
    /// the composer went meanwhile**: the caller then sends nothing, and reads his words after this, so a message of
    /// the old generation never goes into the new one with no file.
    func freshFiles(for composer: String) async -> [Int]? {
        guard snapshot != nil else { return nil }
        // (the sample's files are its voice notes' sounds, in this phone's memory under numbers of their own, with no
        // hub time (`stageInSample`): none went up, so none goes up again, and the sample refuses the message as it is)
        // (a file that a request of the Outbox carries is on its way with it: `filesOnTheirWay`)
        let away = filesOnTheirWay(in: composer)
        guard !sample else { return readyFiles(for: composer).filter { !away.contains($0) } }
        let place = composersPlace, started = hub, files = Set(stagedFiles(for: composer).map(\.requestID))
        func unchanged() -> Bool {
            composersPlace == place && hub == started
                && files.isSubset(of: Set(stagedFiles(for: composer).map(\.requestID)))
        }
        let now = hubNow
        for file in stagedFiles(for: composer) where file.isOnHub && now - (file.hubCreated ?? 0) > Self.uploadStaysFor
            && !away.contains(file.attachmentID ?? -1) {
            change(file, in: composer) { $0.attachmentID = nil; $0.hubCreated = nil; $0.uploadID = UUID() }
            if let again = stagedFiles(for: composer).first(where: { $0.requestID == file.requestID }) {
                await upload(again, for: composer)
            }
            guard unchanged() else { return nil }
        }
        guard unchanged(), !filesAreWaiting(for: composer) else { return nil }
        return readyFiles(for: composer).filter { !away.contains($0) }
    }

    /// **The files of a composer that a request of the Outbox carries** (R23): they are on their way with it, so a later
    /// message of the same chat never carries them a second time, and they leave the composer with that request's
    /// receipt (`finish`).
    func filesOnTheirWay(in composer: String) -> Set<Int> {
        Set(outboxQueue.allRequests.filter { request in
            request.command == nil
                && (request.needID.map(Self.stageKey(need:)) ?? Self.stageKey(agent: request.recipient ?? "manager")) == composer
        }.flatMap(\.attachments))
    }

    /// For a check: the reading came `seconds` earlier, as on a phone whose hub answered 304 for that long.
    func backdateReading(by seconds: TimeInterval) { snapshotAt = snapshotAt?.addingTimeInterval(-seconds) }

    /// A file of this composer did not go up, and its chip says why (not one that waits for its turn or for the
    /// unlock).
    func filesFailed(for composer: String) -> Bool { stagedFiles(for: composer).contains { $0.failure != nil } }

    /// The composer of one chat, or of one open item of Needs you.
    static func stageKey(agent: String) -> String { "agent:\(agent)" }
    static func stageKey(need: Int) -> String { "need:\(need)" }

    func stagedFiles(for composer: String) -> [StagedFile] { staged[composer] ?? [] }
    /// The numbers that a message from this composer carries, in the order the owner picked them.
    func readyFiles(for composer: String) -> [Int] { stagedFiles(for: composer).compactMap(\.attachmentID) }
    /// A file of this composer is still on its way, or did not go.
    func filesAreWaiting(for composer: String) -> Bool { stagedFiles(for: composer).contains { !$0.isOnHub } }

    /// The owner picked a file. The bytes are written beside the Outbox **before** anything is sent, then the file
    /// goes up with its own number; the message that carries it names only that number. **Several files that he picked
    /// at once are staged first, each shown at once, and then go up** (`sending: false`, then `sendStaged`; the readers
    /// of 26 November 2026): with minutes for each file on a slow link, the second and the third showed only after the
    /// first was up, and the app lost them when it stopped meanwhile.
    func stage(_ data: Data, name: String, mime: String, for composer: String, sending: Bool = true) async {
        guard storageError == nil else { return }
        // The sample fleet takes no file, as it takes no write: the hub's refusal, at once, where a file's words go. Only
        // the sound of a voice note that he records there stays, on this phone (`stageInSample`).
        guard !sample || (mime == VoiceNote.mime && supportsVoiceNotes) else {
            fileFailed(MobileError.refusal(HubRefusal(status: 409, hubWords: SampleHub.refusal), auth: nil).notSentWords)
            return
        }
        guard stagedFiles(for: composer).count < MessageAttachment.perMessage else {
            fileFailed(String(l10n: "A message carries at most \(MessageAttachment.perMessage) files."))
            return
        }
        // (a voice note's sound, from the composer's microphone, to a hub that takes it: `VoiceNotes`)
        guard MessageAttachment.sendable(mime, office: supportsOfficeFiles)
                || (mime == VoiceNote.mime && supportsVoiceNotes) else {
            fileFailed(MessageAttachment.typeWords(office: supportsOfficeFiles))
            return
        }
        guard !data.isEmpty, data.count <= MessageAttachment.sizeLimit else {
            fileFailed(AttachmentError.tooLarge.errorDescription)
            return
        }
        let file = StagedFile(requestID: UUID(), name: MessageAttachment.safeName(name, mime: mime), mime: mime,
                              size: data.count)
        guard !sample else { return stageInSample(data, as: file, for: composer) }
        do { try write(data, of: file) }
        catch {
            fileFailed(String(l10n: "Cannot keep this file on the phone. Nothing was sent."), detail: error.localizedDescription)
            return
        }
        fileFailed(nil)
        staged[composer, default: []].append(file)
        keepStaged()
        if sending { await sendStaged(in: composer) }
    }

    /// **Each file of this composer that waits goes up, one after the other**, in the order that he picked them: a
    /// file that is not on the hub, has no failure (his Try again sends that one) and does not go up now. One run for
    /// each composer at a time takes the files that he picks while it runs too.
    func sendStaged(in composer: String) async {
        guard stagedSenders.insert(composer).inserted else { return }
        defer { stagedSenders.remove(composer) }
        var tried: Set<UUID> = []
        while let next = stagedFiles(for: composer).first(where: { waitsToGoUp($0) && !tried.contains($0.requestID) }) {
            tried.insert(next.requestID)
            await upload(next, for: composer)
        }
    }

    /// The file is not on the hub, did not fail, and does not go up now (nor waits for the key to go up: `uploads`).
    func waitsToGoUp(_ file: StagedFile) -> Bool {
        !file.isOnHub && file.failure == nil && uploads[file.requestID] == nil
    }

    /// **A file that waits goes up after a read** (`sendStaged`): one that the app left when it stopped in the middle
    /// of its upload stood with no mark and no Try again, and never went (the readers of 26 November 2026).
    func resumeStaged() {
        guard !sample else { return }
        for composer in staged.keys where stagedFiles(for: composer).contains(where: waitsToGoUp) {
            Task { await sendStaged(in: composer) }
        }
    }

    /// **A voice note in the sample fleet**: he records it and hears it there, and its sound never leaves this phone.
    /// While it records, the recorder writes the sound to a temporary file, as on a hub (`VoiceNotes`), and deletes
    /// that file at the end. From then on the sound is in memory only, with a number of the sample's own, under zero,
    /// which no hub gives a file: nothing more is written, and nothing goes up. At his Send the words are refused as
    /// typed ones are ("This is a sample"), and their bubble plays the sound (`sampleSound`).
    func stageInSample(_ data: Data, as file: StagedFile, for composer: String) {
        lastSampleSound -= 1
        let sound = MessageAttachment(id: lastSampleSound, name: file.name, mime: file.mime,
                                      size: file.size, sha256: MessageAttachment.digest(data),
                                      created: Date().timeIntervalSince1970)
        sampleSounds[sound.id] = sound
        fileBytes.pin(data, of: sound)
        fileFailed(nil)
        stand(sound, in: composer)
    }

    /// A voice note of the sample stands in a composer, with its number, as a file that is up does.
    func stand(_ sound: MessageAttachment, in composer: String) {
        staged[composer, default: []].append(StagedFile(requestID: UUID(), name: sound.name, mime: sound.mime,
                                                        size: sound.size, attachmentID: sound.id))
    }

    /// The voice note of a message of the sample fleet, which its bubble plays from this phone; nil on a hub.
    func sampleSound(of request: PendingRequest) -> MessageAttachment? {
        request.attachments.lazy.compactMap { self.sampleSounds[$0] }.first
    }

    /// **The sample's sounds that nothing holds go from memory**: a chip of a composer or the request that waits holds
    /// each one. The next Send, a Discard with words in the field and a refused answer leave the others, which stayed
    /// until Leave with no bound.
    func dropLooseSampleSounds() {
        guard !sampleSounds.isEmpty else { return }
        let held = Set(staged.values.joined().compactMap(\.attachmentID) + outboxQueue.allRequests.flatMap(\.attachments))
        for id in Array(sampleSounds.keys) where !held.contains(id) {
            sampleSounds[id] = nil
            fileBytes.forget(id)
        }
    }

    /// Sends one staged file up, with its own number. A file that is already on the hub never goes again, and nothing
    /// goes up from the sample fleet.
    func upload(_ file: StagedFile, for composer: String) async {
        // (the sample fleet takes no file: a run of `sendStaged` that a move to the sample overtook sends it nothing)
        guard snapshot != nil, !sample, !file.isOnHub, uploads[file.requestID] == nil else { return }
        // **A locked phone reads no staged file** (complete protection; the readers of 26 November 2026): the file
        // waits with no failure, and goes at the unlock (`resumeStaged`). Its chip said that its bytes were gone.
        guard protectedData() else { return }
        guard let data = try? Data(contentsOf: stagedURL(file)) else {
            change(file, in: composer) { $0.failure = String(l10n: "The bytes of this file are gone from the phone. Pick it again.") }
            return
        }
        let id = file.requestID
        uploads[id] = .waitsForKey
        defer { uploads[id] = nil }
        change(file, in: composer) { $0.failure = nil }
        // **It waits for this phone's key**, as every write does (`canWrite`; the review of 21 November 2026): an upload
        // with none is refused for good, and the file's row said "Add this phone again with a new code". It goes once
        // the key is in hand, while the file is still in its composer, on the hub and generation of its pick. **No
        // poll** (#184): the key's change, the file's X and a move to another hub wake it (`wait(on:while:)`).
        let requested = hub, place = composersPlace
        func fileStillWaits() -> Bool {
            hub == requested && composersPlace == place && !Task.isCancelled
                && stagedFiles(for: composer).contains(where: { $0.requestID == id })
        }
        await wait(on: keySignal) { keyIsHeldBack && fileStillWaits() }
        guard fileStillWaits() else { return }
        guard let snapshot else { return }
        let uploader = client, label = installation, address = hub, phoneKey = key, database = snapshot.db
        let name = file.name, mime = file.mime, uploadID = file.uploadID ?? file.requestID
        let sending = Task {
            try await uploader.upload(data, name: name, mime: mime, requestID: uploadID, client: label, hub: address,
                                      key: phoneKey, database: database)
        }
        uploads[id] = .sending(sending)
        holdFileTime(id)
        defer { releaseFileTime(id) }
        do {
            let sent = try await withTaskCancellationHandler { try await sending.value } onCancel: { sending.cancel() }
            // **Its number is of the hub and generation that it went to** (#184): a move meanwhile keeps nothing of it
            guard hub == address, composersPlace == place else { return }
            change(file, in: composer) { $0.attachmentID = sent.id; $0.hubCreated = sent.created; $0.failure = nil }
        } catch {
            // He took the file out while it went up (`removeStaged`): its send stopped, and no row is left to mark. A
            // move to another hub or generation stopped it too: nothing of the old one is marked.
            guard hub == address, composersPlace == place,
                  stagedFiles(for: composer).contains(where: { $0.requestID == id }) else { return }
            learnAuth(from: error)
            change(file, in: composer) {
                $0.failure = (error as? LocalizedError)?.errorDescription ?? String(l10n: "The file did not go up.")
            }
        }
    }

    /// **This phone's key changed, a staged file left, or the phone moved to another hub** (`keyState`, `removeStaged`,
    /// `forgetComposers`, `use`): each upload that waits for the key looks again (`wait(on:while:)`).
    func keyMoved() { keySignal.fireAll() }

    /// **Waits while `busy` holds, and looks again at each event of `signal`** (`WaitSignal`): the mark is taken here,
    /// on the main actor, before each look, so an event that comes between the look and the wait — also while the
    /// wait hops off the main actor — wakes it at once. It ends at once when this task is cancelled.
    func wait(on signal: WaitSignal<Int>, while busy: () -> Bool) async {
        while !Task.isCancelled {
            let mark = signal.mark()
            guard busy() else { return }
            await signal.wait(for: 0, since: mark)
        }
    }

    /// **iOS's time in the background while a file goes up**, as for the answers of a leave (`lockKeyAtTheLeave`): a
    /// phone that he locks does not stop a voice note's upload within seconds. iOS decides how long that time is; at
    /// its end the time goes, and the upload goes on only while iOS lets the app run.
    func holdFileTime(_ id: UUID) {
        let time = UIApplication.shared.beginBackgroundTask(withName: "Founderizer file") { [weak self] in
            MainActor.assumeIsolated { self?.releaseFileTime(id) }
        }
        if time != .invalid { fileTime[id] = time }
    }

    func releaseFileTime(_ id: UUID) {
        guard let time = fileTime.removeValue(forKey: id) else { return }
        UIApplication.shared.endBackgroundTask(time)
    }

    /// The app holds iOS's time in the background for an upload, for a check.
    var holdsFileTime: Bool { !fileTime.isEmpty }

    /// The owner takes a file out of a composer. Its bytes leave the phone; a file that is already on the hub stays
    /// there until the hub itself drops it, but no message of this phone names it. **A file that goes up leaves at
    /// once, and its upload stops**: the X did nothing while it went, which was 15 s at most and is minutes now on a
    /// slow link (`MessageAttachment.fileWhole`).
    func removeStaged(_ file: StagedFile, for composer: String) {
        uploadSends[file.requestID]?.cancel()
        try? FileManager.default.removeItem(at: stagedURL(file))
        if let sound = file.attachmentID.flatMap({ sampleSounds.removeValue(forKey: $0) }) {     // the sample's own
            fileBytes.forget(sound.id)
        }
        staged[composer] = stagedFiles(for: composer).filter { $0.requestID != file.requestID }
        if staged[composer]?.isEmpty == true { staged[composer] = nil }
        keepStaged()
        // an upload of it that waits for the key ends now, and its mark with it
        keyMoved()
    }

    /// Every file of this composer, after the hub took the message that carried them.
    /// The files that the hub took leave the composer; one that the owner picked while the message was on its way
    /// stays for the next message.
    func clearStaged(_ composer: String, sent: [Int]) {
        guard !sent.isEmpty else { return }
        for file in stagedFiles(for: composer) where file.attachmentID.map(sent.contains) == true {
            try? FileManager.default.removeItem(at: stagedURL(file))
        }
        staged[composer] = stagedFiles(for: composer).filter { file in
            file.attachmentID.map { !sent.contains($0) } ?? true
        }
        if staged[composer]?.isEmpty == true { staged[composer] = nil }
        keepStaged()
    }

    func change(_ file: StagedFile, in composer: String, _ edit: (inout StagedFile) -> Void) {
        guard var list = staged[composer],
              let at = list.firstIndex(where: { $0.requestID == file.requestID }) else { return }
        edit(&list[at])
        staged[composer] = list
        keepStaged()
    }

    /// The chats' drafts and every staged file, with its bytes, leave this phone: they were of another generation
    /// (`readSnapshot`). An upload on its way then finds no file to change.
    func forgetComposers() {
        stagedQuotes = [:]
        if !drafts.isEmpty {
            drafts = [:]
            keepChatDrafts()
        }
        // An upload of the old generation stops: its number would name a file of no hub that this phone reads now.
        for send in uploadSends.values { send.cancel() }
        guard !staged.isEmpty else { return }
        for file in staged.values.joined() { try? FileManager.default.removeItem(at: stagedURL(file)) }
        staged = [:]
        stagedThumbs = [:]
        keepStaged()
        keyMoved()
    }

    /// (The sample's files are never kept, as its drafts.)
    func keepStaged() {
        guard !sample, let data = try? JSONEncoder().encode(staged) else { return }
        UserDefaults.standard.set(data, forKey: "stagedFiles")
    }

    /// Which composer holds this file, for a view that has the file alone.
    func composerOf(_ file: StagedFile) -> String? {
        staged.first { $0.value.contains(where: { $0.requestID == file.requestID }) }?.key
    }

    /// A small picture of a staged file, drawn once and kept while the file waits.
    func stagedThumbnail(_ file: StagedFile) -> CGImage? {
        if let made = stagedThumbs[file.requestID] { return made }
        guard file.mime.hasPrefix("image/"), let data = try? Data(contentsOf: stagedURL(file)),
              let made = MessageAttachment.thumbnail(data, maxPixels: 160) else { return nil }
        stagedThumbs[file.requestID] = made
        return made
    }

    /// The bytes of a staged file on this phone, for a voice note's chip, which plays them.
    func stagedBytes(_ file: StagedFile) -> Data? {
        if let sound = file.attachmentID.flatMap({ sampleSounds[$0] }) { return heldBytes(of: sound) }
        return try? Data(contentsOf: stagedURL(file))
    }

    func stagedURL(_ file: StagedFile) -> URL {
        stagedDirectory.appendingPathComponent(file.requestID.uuidString.lowercased())
    }

    func write(_ data: Data, of file: StagedFile) throws {
        try FileManager.default.createDirectory(at: stagedDirectory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: stagedURL(file), options: [.atomic, .completeFileProtection])
    }

    // MARK: The files that the hub holds

    /// The bytes held for this file, for a page that shows them: only bytes whose read checked this file's size and
    /// SHA-256. A number can name another file: the hub can give a number again after its file went.
    func heldBytes(of file: MessageAttachment) -> Data? { fileBytes.held(file) }

    /// The bytes of one file of a message, for the page that shows it. Nothing is kept before its size and its
    /// SHA-256 match what the hub said.
    /// `quietly`: a read in the background, which says nothing when it fails; the page's own read says it.
    func load(_ file: MessageAttachment, quietly: Bool = false) async {
        if let data = heldBytes(of: file) {
            if file.isImage, picture(of: file) == nil { keepPicture(data, of: file) }
            return
        }
        // Bytes held under this number for another file do not stop this file's read: its bytes take their place.
        let read = FileKey(file)
        guard let snapshot, !fileReads.contains(read) else { return }
        let generation = filesGeneration
        fileReads.insert(read)
        // The end of a read that a new generation overtook does not take away the mark of that generation's read. Who
        // waits for this read hears its end either way (`untilReadEnds`).
        defer {
            if generation == filesGeneration {
                fileReads.remove(read)
                readEnded(read)
            }
        }
        do {
            let data = try await client.attachment(file, hub: hub, key: key, database: snapshot.db)
            // A read that a new hub or generation overtook keeps nothing: its number names another file now.
            guard generation == filesGeneration else { return }
            fileBytes.keep(data, of: file)
            if file.isImage { keepPicture(data, of: file) }
            notLoaded.remove(read)
        } catch {
            // Nor does it mark anything: its failure was the hub's or the generation's of before. A read that its page
            // stopped (the owner left the chat) or the app's move to the back stopped did not fail.
            guard generation == filesGeneration, !Task.isCancelled else { return }
            // The hub has a new generation that this phone does not know yet: the fleet's read learns it, and
            // empties the files (`forgetGeneration`), and the pictures' tiles read their files again then.
            if case MobileError.refusal(let refusal, _) = error, refusal.status == 409 {
                Task { await self.refresh() }
                return
            }
            // A picture that did not come says so on its own tile, with the ↻ that reads it again; the line under
            // the composer is for a file that is not a picture.
            // Each mark names this file, so a file that took its number after it is not marked with it.
            if file.isImage { notLoaded.insert(read) }
            if quietly { picturesFailed.insert(read); return }
            learnAuth(from: error)
            if !file.isImage { fileFailed((error as? LocalizedError)?.errorDescription ?? String(l10n: "This file did not come.")) }
        }
    }

    /// A read of this file runs now (`load`): a second `load` returns at once, before its bytes are here.
    func reads(_ file: MessageAttachment) -> Bool { fileReads.contains(FileKey(file)) }

    /// **Waits for the end of the read of this file that runs**, with its bytes or its failure, or returns at once when
    /// none runs or this task is cancelled (`AttachmentGallery.place`): no poll of `reads`.
    /// (The mark comes before each look at the read, so a read's end between the look and the wait wakes it at once,
    /// `WaitSignal`; the end of another file's read wakes it too, and it looks again.)
    func untilReadEnds(_ file: MessageAttachment) async {
        let read = FileKey(file)
        while !Task.isCancelled {
            let mark = fileReadSignal.mark()
            guard fileReads.contains(read) else { return }
            await fileReadSignal.wait(for: read, since: mark)
        }
    }

    func readEnded(_ read: FileKey) { fileReadSignal.fire(read) }

    /// The owner pressed ↻ on a picture that did not come: its tile reads it again at once.
    func readAgain(_ file: MessageAttachment) async {
        notLoaded.remove(FileKey(file))
        picturesFailed.remove(FileKey(file))
        await load(file)
    }

    /// The picture of an image file, once its bytes came: only one drawn from the bytes of this file.
    func picture(of file: MessageAttachment) -> CGImage? {
        guard let held = pictures[file.id], held.sha256 == file.sha256 else { return nil }
        return held.image
    }

    /// At most 60 pictures stay drawn, the newest last.
    func keepPicture(_ data: Data, of file: MessageAttachment) {
        guard let picture = MessageAttachment.thumbnail(data, maxPixels: 640) else { return }
        let id = file.id
        pictures[id] = (file.sha256, picture)
        pictureOrder.removeAll { $0 == id }
        pictureOrder.append(id)
        while pictureOrder.count > 60, let oldest = pictureOrder.first {
            pictures[oldest] = nil
            pictureOrder.removeFirst()
        }
    }

    /// The pictures of the newest 20 messages of each chat, read in the background one after another, so that a chat
    /// opens with its pictures drawn in their slots and nothing arrives under the owner's eyes.
    func readPictures() {
        guard pictures.count < 60 else { return }
        let queued = Set(picturesWaiting.map(FileKey.init))
        let missing = chatItems.values.flatMap { $0.suffix(20).flatMap(\.attachments) }.filter {
            $0.isImage && picture(of: $0) == nil && !queued.contains(FileKey($0)) && !picturesFailed.contains(FileKey($0))
        }
        picturesWaiting += missing
        guard picturesReading == nil, !picturesWaiting.isEmpty else { return }
        picturesReading = Task { [weak self] in
            // Who stopped a reader (a new generation, the move to the back) let it go already, and may have started
            // the next one: a stopped reader's end does not let that one go.
            defer { if !Task.isCancelled { self?.picturesReading = nil } }
            while let store = self, !Task.isCancelled, !store.picturesWaiting.isEmpty {
                let file = store.picturesWaiting.removeFirst()
                await store.load(file, quietly: true)
            }
        }
    }
}
