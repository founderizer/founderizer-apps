import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The files that the owner picks for a message, their uploads, and the bytes of the files of messages.
extension FleetStore {
    // MARK: The files that the owner picked (owner feature attachments)

    /// One file that the owner picked for one composer: FleetCore's, which the iPhone's store keeps too.
    typealias StagedFile = FleetCore.StagedFile

    var supportsAttachments: Bool { state?.ui_features?.contains("attachments") == true }
    /// The hub takes Word, Excel and PowerPoint files from the owner too (owner feature `office_files`, UI-API.md 1.251).
    var supportsOfficeFiles: Bool { state?.ui_features?.contains("office_files") == true }
    /// **The composer takes a skill that he gives** (owner feature `message_skills`): a chat's box, on a hub that lists
    /// the feature (the owner's "Yes, as drawn" of 22 November 2026 names the chat box). Elsewhere, and until the hub
    /// lists it, a skill's ZIP is a file and a folder is a type that the hub does not take, as before.
    func takesSkills(_ composer: String) -> Bool {
        state?.ui_features?.contains(SkillPackage.feature) == true && (composer.hasPrefix("agent:") || composer.hasPrefix("ask:"))
    }
    /// The skill's name of a staged file, while its composer takes skills: its chip shows the bolt and this name, and
    /// the message gives it. nil for a file that goes as a file.
    func skillName(of file: StagedFile, in composer: String) -> String? { takesSkills(composer) ? file.skill : nil }
    /// The composer of one chat, or of one open request of Needs you.
    static func stageKey(agent: String) -> String { "agent:\(agent)" }
    static func stageKey(need: Int) -> String { "need:\(need)" }
    /// The chat field of one ask's card (owner feature `ask_follow_ups`), by the request id of the ask's first message.
    static func stageKey(ask: String) -> String { "ask:\(ask.lowercased())" }
    /// The box of the open correction, for the guard of a key (`KeyHoldBanner`) only: a correction takes no file, and its
    /// request's files are the chat's (`stageKey(of:)`). It is the correction's own (`editID`), never its message's: a
    /// "Keep it" of an earlier correction of the same message does not let a key of a later one go with no question.
    var correctionKey: String { "correction:\(editID.uuidString)" }
    /// The composer of one task's guidance (owner API 1.223, feature `steer_files`), with its hub's database: a task
    /// of another database with the same number never shows these files.
    static func stageKey(task: Int, database: String) -> String { "task:\(database):\(task)" }
    /// The composer of the feedback on a card (owner feature `message_about`), by what it is about, with its hub's
    /// database.
    static func stageKey(about place: MessagePlace, database: String) -> String {
        switch place {
        case .task(let id): "about:\(database):task:\(id)"
        case .job(let id): "about:\(database):job:\(id)"
        }
    }
    /// The composer whose files a request carries: a guidance's, a request's answer's, a card's feedback's or a chat's.
    static func stageKey(of request: PendingRequest) -> String {
        if case .steer(let task, _) = request.command { return stageKey(task: task, database: request.database) }
        // a message from an ask's card is its field's (a correction carries no ask: it is the chat's)
        if let ask = request.ask, request.needID == nil { return stageKey(ask: ask) }
        // a correction of a feedback message is the chat's: it takes no file and no draft of the card's box
        if let about = request.about, request.needID == nil, request.replacesRequestID == nil {
            return stageKey(about: about, database: request.database)
        }
        return request.needID.map { stageKey(need: $0) } ?? stageKey(agent: request.recipient ?? "manager")
    }

    /// The composer of this task's guidance, or nil while it takes no file (`FleetTask.guidanceTakesFiles`).
    func guidanceComposer(for task: FleetTask) -> String? {
        guard let state, task.guidanceTakesFiles(in: state) else { return nil }
        return Self.stageKey(task: task.id, database: state.db)
    }

    /// The task of a guidance's composer in the current database, or nil for any other composer.
    func guidanceTask(_ composer: String) -> FleetTask? {
        guard let state, composer.hasPrefix("task:\(state.db):"),
              let id = Int(composer.dropFirst("task:\(state.db):".count)) else { return nil }
        return state.task(id: id)
    }

    /// The files that this composer takes (`FleetTask.guidanceFiles`): every kind, but in the guidance of a task whose
    /// session opens only some.
    func filesTaken(by composer: String) -> GuidanceFiles { guidanceTask(composer)?.guidanceFiles(in: state) ?? .any }

    /// Why this composer refuses a kind of file, or nil while it takes every kind.
    func refusedKindWords(_ composer: String) -> String? {
        switch filesTaken(by: composer) {
        case .any: nil
        case .shown: String(l10n: "This agent's Shell box is off: it opens only pictures and text files.")
        case .texts: String(l10n: "This agent opens only text files: its Shell box is off, and its AI program shows no pictures.")
        }
    }

    /// The words of a picture too large for a tool's answer, in a box whose session has no shell.
    var largePictureWords: String {
        String(l10n: "This picture is too large for this agent, whose Shell box is off: take it out and pick it again.")
    }

    /// **Why this composer holds a file that it takes no more**, or nil: the agent's Shell box went off after the owner
    /// picked it, and its kind, or a picture's size, is more than its session opens. Picked again, a picture is made
    /// small enough (`imageForSending`).
    func refusedFileWords(_ composer: String) -> String? {
        let taken = filesTaken(by: composer), files = stagedFiles(for: composer)
        // a Word, Excel or PowerPoint file that waits while its hub no longer takes them (`office_files` went away)
        if files.contains(where: { !MessageAttachment.sendable($0.mime, office: supportsOfficeFiles) }) {
            return MessageAttachment.typeWords(office: supportsOfficeFiles)
        }
        if files.contains(where: { !taken.takes($0.mime) }) { return refusedKindWords(composer) }
        if taken == .shown, files.contains(where: { $0.mime.hasPrefix("image/") && $0.size > MessageAttachment.shownPictureBytes }) {
            return largePictureWords
        }
        return nil
    }

    /// The words of the most files that one composer sends at once: a message's, or a guidance's.
    func atMostFiles(_ composer: String) -> String {
        composer.hasPrefix("task:") ? String(l10n: "Guidance carries at most \(MessageAttachment.perMessage) files.")
                                    : String(l10n: "A message carries at most \(MessageAttachment.perMessage) files.")
    }
    /// The files of this composer **on the hub and database that this store reads now**: the box shows them, and only
    /// they go up and go with a message. A file of another fleet waits for it, kept.
    func stagedFiles(for composer: String) -> [StagedFile] {
        (staged[composer] ?? []).filter { $0.fleet == nil || $0.fleet == filesFleet }
    }
    func readyFiles(for composer: String) -> [Int] { stagedFiles(for: composer).compactMap(\.attachmentID) }
    /// A file that is not on the hub, or a skill whose gift the hub refused (`skillRefused`): its chip says why, and
    /// Send waits until he takes it out.
    func filesAreWaiting(for composer: String) -> Bool {
        stagedFiles(for: composer).contains { phase(of: $0).holdsSend }
    }

    /// **Where one picked file is, in one value** (`StagedPhase`), from what `StagedFile` keeps and from the uploads
    /// that run now: `StagedFile` alone can hold a number and a failure at once (a skill whose gift the hub refused) and,
    /// after a quit in the middle of an upload, neither (a file that waits to go up again, `resumeStaged`).
    func phase(of file: StagedFile) -> StagedPhase {
        if let id = file.attachmentID { return file.failure.map { .refused(id, $0) } ?? .onHub(id) }
        if uploading.contains(file.requestID) { return .uploading }
        return file.failure.map(StagedPhase.failed) ?? .waiting
    }
    func composerOf(_ file: StagedFile) -> String? {
        staged.first { $0.value.contains(where: { $0.requestID == file.requestID }) }?.key
    }

    /// The owner picked a file. The bytes are written beside the Outbox **before** anything is sent, then the file
    /// goes up with its own number; the message that carries it names only that number. **Several files that he picked
    /// at once are staged first, each shown at once, and then go up** (`sending: false`, then `sendStaged`; the readers
    /// of 26 November 2026): with minutes for each file on a slow link, the second and the third showed only after the
    /// first was up, and the app lost them when it stopped meanwhile.
    func stage(_ data: Data, name: String, mime: String, for composer: String, skill: String? = nil,
               sending: Bool = true) async {
        guard storageError == nil else { return }
        guard stagedFiles(for: composer).count < MessageAttachment.perMessage else {
            fileErrors[composer] = atMostFiles(composer)
            return
        }
        guard MessageAttachment.sendable(mime, office: supportsOfficeFiles) else {
            fileErrors[composer] = MessageAttachment.typeWords(office: supportsOfficeFiles)
            return
        }
        // A dropped or pasted file takes the same rule as the plus's own list.
        guard filesTaken(by: composer).takes(mime) else {
            fileErrors[composer] = refusedKindWords(composer)
            return
        }
        guard filesTaken(by: composer) != .shown || !mime.hasPrefix("image/") || data.count <= MessageAttachment.shownPictureBytes
        else {
            fileErrors[composer] = largePictureWords
            return
        }
        guard !data.isEmpty, data.count <= MessageAttachment.sizeLimit else {
            fileErrors[composer] = AttachmentError.tooLarge.errorDescription
            return
        }
        var file = StagedFile(requestID: UUID(), name: MessageAttachment.safeName(name, mime: mime), mime: mime,
                              size: data.count, skill: skill)
        file.fleet = filesFleet
        do {
            try FileManager.default.createDirectory(at: stagedDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: stagedURL(file), options: [.atomic])
        } catch {
            fileFailed(String(l10n: "Cannot keep this file on this Mac. Nothing was sent."), cause: error, for: composer)
            return
        }
        staged[composer, default: []].append(file)
        keepStaged()
        if sending { await sendStaged(in: composer) }
    }

    /// **Each file of this composer that waits goes up, one after the other**, in the order that he picked them: a
    /// file that is not on the hub, has no failure (his Retry sends that one) and does not go up now. One run for each
    /// composer at a time takes the files that he picks while it runs too.
    func sendStaged(in composer: String) async {
        guard stagedSenders.insert(composer).inserted else { return }
        defer { stagedSenders.remove(composer) }
        // each file once for each hub and database: a change of them (`forgetFilesOfAnotherFleet`) sends it again
        var tried: Set<String> = []
        func key(_ file: StagedFile) -> String { "\(file.requestID) \(filesGeneration)" }
        while let next = stagedFiles(for: composer).first(where: { waitsToGoUp($0) && !tried.contains(key($0)) }) {
            tried.insert(key(next))
            await upload(next, for: composer)
        }
    }

    /// The file is not on the hub, did not fail, and does not go up now.
    func waitsToGoUp(_ file: StagedFile) -> Bool { phase(of: file) == .waiting }

    /// **A file that waits goes up at the first reading of a hub and database** (`sendStaged`): one that the app left
    /// when it stopped in the middle of its upload stood with no mark and no Retry, and never went (the readers of 26
    /// November 2026); one whose upload a change of hub or database stopped goes up to the new one.
    func resumeStaged() {
        for composer in staged.keys where stagedFiles(for: composer).contains(where: waitsToGoUp) {
            Task { await sendStaged(in: composer) }
        }
    }

    /// One file from a place on this Mac: a picture becomes the bytes that travel well, another file goes as it is. **A
    /// skill's folder or ZIP, in a box that takes skills, is a skill** (`takesSkills`, `SkillPackage`): the folder
    /// becomes one ZIP first; any other folder gets the words of a type that the hub does not take, as before.
    func stage(contentsOf url: URL, for composer: String, sending: Bool = true) async {
        if takesSkills(composer) {
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            if SkillPackage.isSkillFolder(url) {
                await stageSkill(folder: url, for: composer, sending: sending)
                return
            }
        }
        guard let mime = MessageAttachment.mime(forName: url.lastPathComponent, office: supportsOfficeFiles) else {
            fileErrors[composer] = MessageAttachment.typeWords(office: supportsOfficeFiles)
            return
        }
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
            fileErrors[composer] = String(l10n: "That file did not open.")
            return
        }
        let shown = filesTaken(by: composer) == .shown
        if mime.hasPrefix("image/"), let picture = try? MessageAttachment.imageForSending(data, shown: shown) {
            await stage(picture.data, name: url.lastPathComponent, mime: picture.mime, for: composer, sending: sending)
        } else if mime.hasPrefix("image/"), shown {
            // A picture that could not be made small enough would not reach a session with no shell as it is.
            fileErrors[composer] = String(l10n: "That file did not open.")
        } else {
            // a ZIP whose SKILL.md stands at its root or under its one top folder is a skill (`SkillPackage.isSkill`)
            let skill = mime == "application/zip" && takesSkills(composer)
                ? SkillPackage.name(inZip: data, fileName: url.lastPathComponent) : nil
            await stage(data, name: url.lastPathComponent, mime: mime, for: composer, skill: skill, sending: sending)
        }
    }

    /// **A skill's folder becomes one ZIP, staged as a skill** (`SkillPackage.zip`), off the main thread: its copy and
    /// the Mac's ZIP of it read the disk. Its name is its `SKILL.md`'s, else the folder's. Plain files of more than a
    /// file's limit get the words of a file too large, and a folder that the Mac does not read or zip the words of a
    /// file that did not open.
    func stageSkill(folder: URL, for composer: String, sending: Bool = true) async {
        guard storageError == nil else { return }
        guard stagedFiles(for: composer).count < MessageAttachment.perMessage else {
            fileErrors[composer] = atMostFiles(composer)
            return
        }
        let made = await Task.detached(priority: .userInitiated) { () -> Result<(Data, String), SkillPackage.FolderRefusal> in
            do { return .success((try SkillPackage.zip(folder: folder, atMost: MessageAttachment.sizeLimit),
                                  SkillPackage.name(ofFolder: folder))) }
            catch { return .failure(error as? SkillPackage.FolderRefusal ?? .unreadable) }
        }.value
        switch made {
        case .success(let (data, name)):
            await stage(data, name: folder.resolvingSymlinksInPath().lastPathComponent + ".zip", mime: "application/zip",
                        for: composer, skill: name, sending: sending)
        case .failure(.tooLarge): fileErrors[composer] = AttachmentError.tooLarge.errorDescription
        case .failure(.unreadable): fileErrors[composer] = String(l10n: "That file did not open.")
        }
    }

    /// Sends one staged file up, with its own number. A file that is already on the hub never goes again.
    func upload(_ file: StagedFile, for composer: String) async {
        guard let state, !file.isOnHub, !uploading.contains(file.requestID) else { return }
        // only to the hub and database where he picked it (`StagedFile.fleet`)
        guard file.fleet == nil || file.fleet == filesFleet else { return }
        // Only a regular file of a staged file's size is read, with no wait (`KeptFile`). A larger file there is not
        // one that this app staged: it gets the words that the upload gave it before, with no read of it.
        func readForUpload(_ failure: String?) {
            change(file, in: composer) {
                $0.failure = failure
                if $0.mime.hasPrefix("image/") { $0.previewRead = UUID() }
            }
        }
        let found = KeptFile.read(stagedURL(file), atMost: MessageAttachment.sizeLimit)
        if found == .refused(.tooLarge) {
            readForUpload(AttachmentError.tooLarge.errorDescription)
            return
        }
        guard case .bytes(let data) = found else {
            readForUpload(String(l10n: "The bytes of this file are gone. Pick it again."))
            return
        }
        uploading.insert(file.requestID)
        defer { uploading.remove(file.requestID) }
        readForUpload(nil)
        let uploader = client, label = installation, address = hub, database = state.db
        let name = file.name, mime = file.mime, id = file.uploadID ?? file.requestID
        let sending = Task {
            try await uploader.upload(data, name: name, mime: mime, requestID: id, client: label, hub: address,
                                      database: database)
        }
        uploadSends[file.requestID] = sending
        defer { uploadSends[file.requestID] = nil }
        // He took the file out while it went up (`removeStaged`): its send stopped, and no row is left to mark. A
        // change of hub or database stopped it too (`forgetFilesOfAnotherFleet`): it goes up to the new one, and its
        // answer of before marks nothing.
        let generation = filesGeneration
        func stillStaged() -> Bool {
            generation == filesGeneration && stagedFiles(for: composer).contains { $0.requestID == file.requestID }
        }
        // after this run ends (`uploading`), the files of the new hub or database go up (`sendStaged`)
        func again() { if generation != filesGeneration { Task { await self.sendStaged(in: composer) } } }
        do {
            let sent = try await withTaskCancellationHandler { try await sending.value } onCancel: { sending.cancel() }
            guard stillStaged() else { return again() }
            change(file, in: composer) { $0.attachmentID = sent.id; $0.hubCreated = sent.created; $0.failure = nil }
        } catch {
            guard stillStaged() else { return again() }
            change(file, in: composer) {
                $0.failure = (error as? LocalizedError)?.errorDescription ?? String(l10n: "The file did not go up.")
            }
        }
    }

    /// **A file that goes up leaves at once, and its upload stops**: the X did nothing while it went, which was 15 s
    /// at most and is minutes now on a slow link (`MessageAttachment.fileWhole`). The hub keeps a file that it took
    /// before the stop, but no message of this Mac names it.
    func removeStaged(_ file: StagedFile, for composer: String) {
        uploadSends[file.requestID]?.cancel()
        try? FileManager.default.removeItem(at: stagedURL(file))
        staged[composer] = (staged[composer] ?? []).filter { $0.requestID != file.requestID }
        if staged[composer]?.isEmpty == true { staged[composer] = nil }
        keepStaged()
    }

    /// **The numbers of a composer's files, each one still the file that the hub holds under it**: a file that went
    /// up longer ago than `uploadStaysFor` goes up again first, under its own request number, so the hub makes a new
    /// row for it once its sweep took the old one. nil while a file is not on the hub, or did not go up again: its
    /// chip says why, and Send stays.
    ///
    /// **Each one under a new upload number** (`uploadID`): the hub answers a number that it knows with its row of
    /// before, which it sweeps at that row's hour all the same. **nil when the hub or its database changed while a file
    /// went up again, or a file of the composer went meanwhile** (the readers of 26 November 2026): the caller then
    /// sends nothing, and reads his words after this, so the words of an old item 7 never answer the new item 7.
    ///
    /// **Not the files that a request of the Outbox carries** (`filesOnTheirWay`): they are on their way with it.
    func freshFiles(for composer: String) async -> [Int]? {
        guard let state else { return nil }
        let generation = filesGeneration, files = Set(stagedFiles(for: composer).map(\.requestID))
        func unchanged() -> Bool {
            generation == filesGeneration && files.isSubset(of: Set(stagedFiles(for: composer).map(\.requestID)))
        }
        let now = state.time
        // (only a file that is on the hub as it is: a skill whose gift the hub refused keeps its chip's words and holds
        // Send, and an upload again would take them away and give the same skill once more)
        for file in stagedFiles(for: composer) where phase(of: file).isOnHub && now - (file.hubCreated ?? 0) > Self.uploadStaysFor
            && !filesOnTheirWay(in: composer).contains(file.attachmentID ?? -1) {
            change(file, in: composer) { $0.attachmentID = nil; $0.hubCreated = nil; $0.uploadID = UUID() }
            if let again = stagedFiles(for: composer).first(where: { $0.requestID == file.requestID }) {
                await upload(again, for: composer)
            }
            guard unchanged() else { return nil }
        }
        guard unchanged(), !filesAreWaiting(for: composer) else { return nil }
        let away = filesOnTheirWay(in: composer)
        return readyFiles(for: composer).filter { !away.contains($0) }
    }

    /// **The files of a composer that a request of the Outbox carries** (R23): they are on their way with it, so a later
    /// message of the same box never carries them a second time, and they leave the box with that request's receipt
    /// (`finish`). Their chips say so.
    func filesOnTheirWay(in composer: String) -> Set<Int> {
        Set(outboxQueue.allRequests.filter { Self.stageKey(of: $0) == composer }.flatMap { $0.attachments + $0.givenFiles })
    }

    /// **A task's box that can send no more keeps no file**: its task ended or is now a person's, or it belongs to
    /// another database, whose numbers name other files. Their bytes would stay on this Mac with nothing to send them.
    /// A task that the reading does not list keeps its box: a reading need not list every task.
    func dropUnsendableGuidanceFiles() {
        guard let state else { return }
        let here = "task:\(state.db):"
        for composer in Array(staged.keys) where composer.hasPrefix("task:") {
            if composer.hasPrefix(here), let id = Int(composer.dropFirst(here.count)) {
                let task = state.task(id: id)
                guard task?.isTerminal == true || task?.from_conversation == true else { continue }
            }
            for file in staged[composer] ?? [] { removeStaged(file, for: composer) }
            fileErrors[composer] = nil
        }
    }

    /// The files that the hub took leave the composer; one that the owner picked while the message was on its way
    /// stays for the next message.
    func clearStaged(_ composer: String, sent: [Int]) {
        guard !sent.isEmpty else { return }
        // (the files of this fleet: another database numbers its own files with the same numbers)
        let gone = Set(stagedFiles(for: composer).filter { $0.attachmentID.map(sent.contains) == true }.map(\.requestID))
        for file in staged[composer] ?? [] where gone.contains(file.requestID) {
            try? FileManager.default.removeItem(at: stagedURL(file))
        }
        staged[composer] = (staged[composer] ?? []).filter { !gone.contains($0.requestID) }
        if staged[composer]?.isEmpty == true { staged[composer] = nil }
        keepStaged()
    }

    /// **The hub refused the gift of a skill** (`refused_gift`, owner API 1.304: the number of its ZIP; what the skill
    /// holds, such as a link, no SKILL.md or a login, or what its agent cannot take): that skill's chip says so, as a
    /// failed file's chip does, and Send waits until he takes it out (`filesAreWaiting`). The request is refused as any
    /// message is, with the hub's words. **A 409 or a 5xx leaves the chip as it is**: it can follow a gift that landed,
    /// or a hub that was busy, and the same skill sent again is given from its same bytes.
    func skillRefused(_ request: PendingRequest, _ refusal: HubRefusal) {
        guard let gift = refusal.refusedGift, request.givenFiles.contains(gift), refusal.status < 500,
              refusal.status != 409 else { return }
        let box = Self.stageKey(of: request)
        for file in stagedFiles(for: box) where file.attachmentID == gift {
            change(file, in: box) { $0.failure = refusal.words }
        }
    }

    func change(_ file: StagedFile, in composer: String, _ edit: (inout StagedFile) -> Void) {
        guard var list = staged[composer],
              let at = list.firstIndex(where: { $0.requestID == file.requestID }) else { return }
        edit(&list[at])
        staged[composer] = list
        keepStaged()
    }

    func keepStaged() {
        guard let data = try? JSONEncoder().encode(staged) else { return }
        AppDefaults.store.set(data, forKey: "stagedFiles")
    }

    func stagedURL(_ file: StagedFile) -> URL {
        stagedDirectory.appendingPathComponent(file.requestID.uuidString.lowercased())
    }

    /// The bytes held for this file, for a view that draws them (`PictureTile`): only bytes whose read checked this
    /// file's size and SHA-256. A number can name another file: the hub can give a number again after its file went.
    /// **A view that asks watches this file alone** (`fileSignal`) and a change of hub or database
    /// (`filesGeneration`): the bytes of another file draw no picture again.
    func heldBytes(of file: MessageAttachment) -> Data? {
        _ = filesGeneration
        _ = fileSignal(file.id).version
        return fileBytes.held(file)
    }

    /// The signal of one file's bytes, made at the first view that draws it.
    private func fileSignal(_ id: Int) -> FileLoadSignal {
        if let signal = fileSignals[id] { return signal }
        let signal = FileLoadSignal()
        fileSignals[id] = signal
        return signal
    }

    /// The bytes held under these numbers changed: the views that draw them draw again (`heldBytes`).
    private func filesChanged(_ ids: some Sequence<Int>) {
        for id in ids { if let signal = fileSignals[id] { signal.version &+= 1 } }
    }

    /// What is held under this number goes (`AttachmentCache.forget`), and its pictures hear it.
    private func forgetBytes(_ id: Int) {
        fileBytes.forget(id)
        filesChanged([id])
    }

    /// The bytes of a read that checked them are kept (`AttachmentCache.keep`), and the pictures of this file hear it,
    /// with those of the oldest file that they pushed out of the 16.
    func keepBytes(_ data: Data, of file: MessageAttachment) {
        let before = Set(fileBytes.bytes.keys)
        fileBytes.keep(data, of: file)
        filesChanged(before.subtracting(fileBytes.bytes.keys).union([file.id]))
    }

    /// The bytes of one file of a message, for the chat that shows it. Nothing is kept before its size and its
    /// SHA-256 match what the hub said.
    ///
    /// **One read of a file at a time, which every caller awaits** (`fileLoads`): a second caller, such as a press on a
    /// tile whose row started the read, waits for that read's end and no longer looks again every 50 ms.
    func load(_ file: MessageAttachment) async {
        // Bytes held under this number for another file go, so that this file is read.
        if fileBytes.holds(file.id), fileBytes.held(file) == nil { forgetBytes(file.id) }
        guard let state, !fileBytes.holds(file.id) else { return }
        if let flight = fileLoads[file.id] { return await flight.value }
        let generation = filesGeneration, client = client, hub = hub, database = state.db
        fileReads.insert(file.id)
        let flight = Task { [weak self] in
            let read: Result<Data, Error>
            do { read = .success(try await client.attachment(file, hub: hub, database: database)) }
            catch { read = .failure(error) }
            guard let self, generation == self.filesGeneration else { return }
            // (only its own flight: a change of hub or database ended it, and a later one may read the same number)
            self.fileReads.remove(file.id); self.fileLoads[file.id] = nil
            switch read {
            case .success(let data):
                self.keepBytes(data, of: file)
                // (only a change of the set: each file's tile reads it, and a write that changes nothing draws them all)
                if self.unloadedFiles.contains(file.id) { self.unloadedFiles.remove(file.id) }
            case .failure:
                if !self.unloadedFiles.contains(file.id) { self.unloadedFiles.insert(file.id) }
            }
        }
        fileLoads[file.id] = flight
        await flight.value
    }

    /// The bytes of one file of a message for a press on it (open, save): read now, or by the read that is already on
    /// its way, such as the one that its row started when it came on the screen. nil when the read failed. **The bytes
    /// held are given as their read checked them** (`AttachmentCache.held`: their size, and the SHA-256 that the read
    /// checked), with no second hash of a file of megabytes on the main thread.
    func bytes(of file: MessageAttachment) async -> Data? {
        // Bytes held under this number that are not this file's go, and the file is read: a new fleet numbers its
        // files from 1 again, and open, save and a drag would give out the other file.
        if fileBytes.holds(file.id) {
            if let held = fileBytes.held(file) { return held }
            forgetBytes(file.id)
        }
        await load(file)
        guard !Task.isCancelled else { return nil }
        return fileBytes.held(file)
    }

    // MARK: Keeping a file he attached (owner feature attachment_knowledge)

    /// Whether this hub takes either way of keeping a file (`attachment_knowledge`, UI-API.md 1.30 and 1.31). One
    /// name gates both controls, because the two are one promise to him -- this file stays -- and a hub that serves
    /// one serves the other.
    var supportsKeptFiles: Bool { state?.ui_features?.contains("attachment_knowledge") == true }

    /// The hub keeps this file past the ninety days, or stops keeping it (`POST /ui/attachments/<id>/keep`). It is
    /// the way to keep what cannot become a knowledge file -- a picture, a mockup, a zip, a PDF -- and, pressed
    /// again, the way back: a kept file otherwise stays in that folder for ever, and that folder is in no copy.
    func keep(_ file: MessageAttachment, _ on: Bool) async {
        await keepingWork(file) { [self] state in
            _ = try await client.keep(file, on, client: installation, hub: hub, database: state.db)
        }
    }

    /// The words of this text file become one of his own knowledge files, and the original is kept with it (`POST
    /// /ui/knowledge` `{attachment}`). The hub takes the title from the file's own first heading, or from its name. A
    /// hub that checks a file for a key (`knowledge_key`) is told that he kept no part, and refuses a file that holds
    /// one: the file's line says so in the knowledge box's words.
    func keepAsKnowledge(_ file: MessageAttachment) async {
        await keepingWork(file) { [self] state in
            _ = try await knowledge.add(attachment: file.id, hub: hub, database: state.db, client: installation,
                                        keyCheck: state.checksKnowledgeKeys)
        }
    }

    /// One press of either control: once at a time for one file, the hub's own words where it refused, and the
    /// state read again, because the mark the chat draws is `kept` on the attachment of that message.
    func keepingWork(_ file: MessageAttachment, _ send: (HubState) async throws -> Void) async {
        guard let state, supportsKeptFiles, !keeping.contains(file.id) else { return }
        keeping.insert(file.id)
        defer { keeping.remove(file.id) }
        // After a change of hub or database the number is another file's: its line is not this press's.
        let generation = filesGeneration
        do {
            try await send(state)
            if generation == filesGeneration { fileProblems[file.id] = nil }
            await refresh()
        } catch {
            guard generation == filesGeneration else { return }
            if case HubError.refusal(let refused) = error, refused.code == KnowledgeClient.keyRefusal {
                fileProblems[file.id] = String(l10n: "This file holds what looks like a key.")
                return
            }
            fileProblems[file.id] = HubError.said(error) ?? String(l10n: "This file could not be kept. Try again.")
        }
    }

    func fileError(for composer: String) -> String? { fileErrors[composer] }
    func setFileError(_ words: String?, for composer: String) { fileErrors[composer] = words }
    /// The system's own words behind a composer's file line (`storageCause`).
    func fileCause(for composer: String) -> String? {
        fileCauses[composer].flatMap { $0.words == fileErrors[composer] ? $0.cause : nil }
    }

    /// **This Mac cannot keep a request, and sending is blocked** (`storageError`): the one way into that state, so
    /// its line and the system's words behind it (`storageCauses`) are always of the same failure. nil: no words of
    /// the system's, and none of an earlier failure.
    func storageFailed(_ words: String, cause error: Error?) {
        storageError = words
        storageCauses = error.map { (words, $0.localizedDescription) }
    }

    func fileFailed(_ words: String, cause error: Error, for composer: String) {
        fileErrors[composer] = words
        fileCauses[composer] = (words, error.localizedDescription)
    }
    func setFileProblem(_ words: String?, for file: Int) { fileProblems[file] = words }
    var fileData: [Int: Data] { fileBytes.bytes }
    /// After a change of hub or database (`connect()`, "Start again", a new database) the same number names another
    /// file, so what this store holds of the files before goes, and a read on its way keeps nothing (`load`).
    func forgetFilesOfAnotherFleet() {
        let fleet = state.map { "\(hub.absoluteString)\n\($0.db)" }
        guard fleet != filesFleet else { return }
        filesFleet = fleet
        filesGeneration += 1
        // An upload to the hub or database of before stops: its number would name a file of no fleet that this Mac
        // reads now. The files of another hub wait for it, kept (`stagedFiles`); those of another database of this
        // hub go, with their bytes, as that database went. A file that a version before kept takes this fleet.
        for send in uploadSends.values { send.cancel() }
        if let fleet {
            let here = hub.absoluteString + "\n"
            for composer in Array(staged.keys) {
                var files: [StagedFile] = []
                for var file in staged[composer] ?? [] {
                    if let own = file.fleet, own.hasPrefix(here), own != fleet {
                        try? FileManager.default.removeItem(at: stagedURL(file))
                        continue
                    }
                    // a file that a version before kept: it takes this fleet, and goes up again before its send
                    if file.fleet == nil { file.fleet = fleet; file.hubCreated = nil }
                    files.append(file)
                }
                staged[composer] = files.isEmpty ? nil : files
            }
        }
        picturePreviews = PicturePreviews()
        // (a file keeps the hub's time of its upload: it is of its own fleet, `StagedFile.fleet`, and `freshFiles`
        // reads it there; at each start it went, and each file went up again before its next send)
        keepStaged()
        // the reads on their way end: their numbers name files of another fleet (`load`); each picture watches
        // `filesGeneration` too, which this change moved: it draws again, with a new signal
        for flight in fileLoads.values { flight.cancel() }
        fileBytes.forgetAll(); fileSignals = [:]; fileReads = []; fileLoads = [:]
        unloadedFiles = []; fileProblems = [:]
        if state != nil { resumeStaged() }
    }
}

/// **The signal of one file's bytes** (`FleetStore.heldBytes`): it moves when the bytes held under its number come or go,
/// so that only the pictures of that file draw again.
@MainActor @Observable final class FileLoadSignal {
    var version = 0
}
