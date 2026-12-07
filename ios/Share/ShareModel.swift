import FleetCore
import Foundation
import CoreGraphics
import ImageIO
import Observation
import UniformTypeIdentifiers

/// **The share sheet's one state** (the owner's request of 11 November 2026: "when I am sharing a link, a post, an
/// image etc from any app, I can share it to Founderizer. Then, like in whatsapp, I choose which agent to share it to,
/// and also append a text message and send it").
///
/// It lists the agents that the app left for it (`SharedPlace`), so the list stands in the first frame with no read and
/// no Face ID. What was shared waits in the chosen agent's composer: a link or a text in the field, where the
/// owner writes his own line under it, and a picture or a file in the composer's row, as "+" stages one in a chat.
///
/// It sends as the chat sends: this phone's key from the keychain behind Face ID (only when the owner presses Send),
/// the hub's generation from `GET /ui/mobile`, each file up with its own number, then the message with its own
/// number. A send that the hub did not confirm keeps its numbers, so Send again never makes a second message; the sheet
/// closes when the hub confirms it. **Shared words that look like a key wait for his choice** (`KeyHold`), as in the
/// app's chat.
///
/// The app compiles this file too, only so that the iPhone's tests reach it (`@testable import FleetMobile`); the app
/// never makes one.
@MainActor @Observable
final class ShareModel {

    /// The agent the owner chose, as the navigation stack holds it.
    var path: [String] = []

    // MARK: Its state (#189)
    //
    // Each part of the sheet is one value: the agents (`Roster`), the reading of what was shared (`Intake`), the send
    // (`Stage`), a message that the hub did not confirm with its agent (`Unconfirmed`), the sheet's end (`Ending`) and
    // this phone's key (`PhoneKey`). They were sixteen fields that could disagree: a refusal for good ended the message
    // and kept its agent's name; two reads of the key at once asked for Face ID twice; a file read after his Close
    // stayed on the phone; and the line about too many files went by its English words.

    /// **What the sheet has of the hub's agents.**
    enum Roster: Equatable {
        /// The app left no agents for this hub, and the sheet has not read the hub yet.
        case unread
        /// The app left no agents for this hub and the sheet reads the hub itself.
        case reading
        /// Every agent of the read, in the hub's order (`team`: the marks take their looks from it, `MarkTeam`), and
        /// the ones that take a message, by name, in that order (`takers`).
        case listed(team: [String], takers: [String])
        /// The sheet's own read failed, with why, in the app's own words.
        case failed(String)
    }
    private(set) var roster = Roster.unread

    /// The agents that take a message, by name, in the hub's order.
    var agents: [String] { if case .listed(_, let takers) = roster { takers } else { [] } }
    /// Every agent of the read, in the hub's order: the marks take their looks from it (`MarkTeam`).
    var team: [String] { if case .listed(let team, _) = roster { team } else { [] } }
    /// The app left no agents for this hub and the sheet reads the hub itself.
    var readingHub: Bool { roster == .reading }
    /// Why the sheet has no agents to offer, in the app's own words.
    var listProblem: String? {
        switch roster {
        case .unread, .reading: nil
        case .listed(_, let takers): takers.isEmpty ? String(l10n: "No agents yet") : nil
        case .failed(let words): words
        }
    }

    /// The words of the message: what was shared as words, and the owner's own line under it.
    var text = ""
    /// The files that go with the message, at most four, in the order they were shared.
    private(set) var files: [ShareFile] = []

    /// **The reading of what was shared.**
    enum Intake: Equatable {
        /// The shared items are still being read.
        case reading
        /// They are read; `note`: a file that stayed out of what was shared.
        case taken(TakeNote?)

        var note: TakeNote? { if case .taken(let note) = self { note } else { nil } }
    }

    /// **Why a shared file stayed out.**
    enum TakeNote: Equatable {
        /// More files than a message carries: the rest stayed out. The line goes when he takes a file out (`remove`).
        case tooMany
        /// A file did not open, with why.
        case unread(String)

        var words: String {
            switch self {
            case .tooMany: String(l10n: "A message carries at most \(MessageAttachment.perMessage) files.")
            case .unread(let words): words
            }
        }
    }
    private(set) var intake = Intake.reading
    /// The shared items are still being read.
    var taking: Bool { intake == .reading }

    /// **One send of the sheet** (`send(to:keeping:)`): its number, its work, which Close and Cancel stop while its
    /// files go up (`cancel`), the time to send that it holds (`SendTime`), and where it stands.
    struct Run {
        let number: Int
        let agent: String
        let work: Task<String?, Never>
        let time: SendTime
        var step = Step.files

        enum Step: Equatable {
            /// The hub's generation is read and the files go up: a Close stops it.
            case files
            /// The message's own request is on its way (`transmit`), 15 s at most: Close then waits for its answer,
            /// and the sheet holds a swipe (`ShareViewController` observes it). `closesAtAnswer`: he closed the sheet
            /// meanwhile, and the sheet ends with the hub's confirmation.
            case message(closesAtAnswer: Bool)
        }
    }

    /// **Where the message stands.**
    enum Stage {
        /// He composes. `keyHold`: the hold that the composer's line and its Keep it stand for; any edit of the field
        /// ends it (`edited`). `note`: what the last send came to, a refusal or a send that the hub did not confirm.
        case composing(keyHold: KeyHold?, note: String?)
        /// A send runs.
        case sending(Run)
    }
    private(set) var stage = Stage.composing(keyHold: nil, note: nil)
    /// The number of the last send.
    @ObservationIgnored private var sends = 0

    var sending: Bool { if case .sending = stage { true } else { false } }
    /// The message's own request is on its way (`Run.Step.message`).
    var messageGoes: Bool {
        if case .sending(let run) = stage, case .message = run.step { true } else { false }
    }
    /// The extension holds time to send now, for a check.
    var holdsSendTime: Bool { if case .sending(let run) = stage { run.time.holds } else { false } }

    /// **How the sheet's request ended**, once: by the hub's answer (`finish`) or by his Close (`leave`).
    enum Ending: Equatable { case open, confirmed, closed }
    private(set) var ending = Ending.open
    /// The hub confirmed the message and the sheet closes: nothing more goes from it.
    var finished: Bool { ending == .confirmed }

    /// **Shared words that look like a key, which wait for his choice** (`KeyInText`; the owner, 22 November 2026: "Keep
    /// it, as on the Mac"), as in the app's chat (`MobileStore.ChatKeyHold`): a key in a shared text would go into the
    /// agent's conversation and the hub's records, but a normal link can look like one too. The agent and the words,
    /// exactly as the field held them at his Send.
    struct KeyHold: Equatable, Sendable {
        let agent: String
        let words: String
    }
    /// The hold that the composer's line and its Keep it stand for, or nil. Any edit of the field ends it (`edited`).
    var keyHold: KeyHold? { if case .composing(let hold, _) = stage { hold } else { nil } }
    /// What the composer's one line says, or nil: a refusal or a send that the hub did not confirm, else a file that
    /// stayed out of what was shared.
    var note: (words: String, isWarning: Bool)? {
        if case .composing(_, let note?) = stage { return (note, true) }
        return intake.note.map { ($0.words, true) }
    }

    /// **The message that went to an agent and that the hub has not confirmed**, with that agent: Send sends it again,
    /// with its own number. Its words and its files stand still meanwhile. One value: the message and its agent end
    /// together.
    struct Unconfirmed: Equatable {
        let request: PendingRequest
        let agent: String
    }
    private(set) var unconfirmed: Unconfirmed?
    var pending: PendingRequest? { unconfirmed?.request }
    /// The hub generation that the files' numbers belong to.
    @ObservationIgnored private var filesDatabase: String?

    /// The hub that the app reads, or the built-in one before the app ever said.
    let hub: URL
    /// The app's own client label, so that the chat shows this message as this phone's; a share before the app ever
    /// ran gets one of its own.
    let installation: String
    private let client = MobileClient()
    /// **This phone's key for this sheet**: not asked for yet, being asked for behind Face ID, or in hand (nil on a
    /// phone that holds none); dropped with the sheet. One ask at a time: the sheet's read of the agents and his Send
    /// each asked, and two Face ID prompts stood one over the other.
    private enum PhoneKey {
        case untaken
        case asking(Task<String?, Error>)
        case taken(String?)
    }
    @ObservationIgnored private var phoneKeyState = PhoneKey.untaken
    @ObservationIgnored private let finish: @MainActor () -> Void
    @ObservationIgnored private let leave: @MainActor () -> Void

    /// This phone's key, which Face ID opens at his Send (a check gives a key of its own).
    @ObservationIgnored private let deviceKey: DeviceKey

    init(roster: SharedRoster? = SharedPlace.roster(), deviceKey: DeviceKey = DeviceKey(),
         finish: @escaping @MainActor () -> Void, cancel: @escaping @MainActor () -> Void) {
        self.finish = finish
        leave = cancel
        self.deviceKey = deviceKey
        hub = roster?.hubURL ?? (try! MobileClient.address(HubClient.defaultAddress))
        installation = roster?.installation ?? "founderizer-ios/1/\(UUID().uuidString.lowercased())"
        if let roster, !roster.team.isEmpty {
            show(roster.team.map { ($0.name, $0.title, $0.takesMessage) })
        }
    }

    /// **The owner closed the sheet.** While the files go up, the send stops at once and nothing more goes: Close and
    /// Cancel stood disabled while it went, and a file has minutes on a slow link (`MessageAttachment.fileWhole`).
    /// **While the message itself goes, the sheet waits for the hub's answer** (15 s at most, a write's limit) (the
    /// readers of 26 November 2026): a stop then said nothing while the hub could have the message already, so he
    /// shared it again and the agent got two. The hub's confirmation ends the sheet; with no confirmation the sheet
    /// stays, with its line "did not confirm", and his next Close ends it. A swipe is a Close
    /// (`ShareViewController`), and the sheet holds a swipe while the message goes, so it never goes with no line.
    func cancel() {
        if case .sending(var run) = stage {
            if case .message = run.step {
                run.step = .message(closesAtAnswer: true)
                stage = .sending(run)
                return
            }
            run.work.cancel()
        }
        for file in files { file.forget() }     // its copies in tmp/share: nothing else removes them
        end(.closed)
    }

    /// The sheet's request ends **once**: with the hub's answer (`finish`), or with his Close (`leave`). A Close after
    /// the hub's answer, or an answer after his Close, ends nothing more.
    private func end(_ how: Ending) {
        guard ending == .open, how != .open else { return }
        ending = how
        if how == .confirmed { finish() } else { leave() }
    }

    // MARK: The agents

    /// The agents in the hub's order, each with its role and whether it takes a message.
    private func show(_ members: [(name: String, title: String?, takesMessage: Bool)]) {
        // Each agent's role, for every line that names an agent, as the app reads it.
        AgentNames.shared.read(members.map { ($0.name, $0.title) })
        roster = .listed(team: members.map(\.name), takers: members.filter(\.takesMessage).map(\.name))
    }

    /// The app left no agents (it has not read its hub since this build): the sheet reads the hub itself, with this
    /// phone's key when it holds one.
    func readAgentsIfNeeded() async {
        switch roster {
        case .reading: return
        case .listed(let team, _) where !team.isEmpty: return
        case .unread, .failed, .listed: break
        }
        roster = .reading
        do {
            let key = try await phoneKey()
            guard let read = try await client.snapshot(at: hub, key: key, database: nil, etag: nil) else {
                throw MobileError.invalidResponse
            }
            let snapshot = read.snapshot, features = Set(snapshot.ui_features ?? [])
            show(snapshot.agents.map { ($0.name, $0.title, snapshot.canChat(with: $0.name, features: features)) })
        } catch {
            roster = .failed(Self.words(error))
        }
    }

    /// A tap on an agent opens its composer, once: a second tap while it slides in opens no second page.
    func choose(_ agent: String) {
        guard path.isEmpty else { return }
        path = [agent]
    }

    /// The composer of one agent opened. A message that went to another agent and that the hub never confirmed stays
    /// that agent's: this agent gets a new message, with numbers of its own.
    func open(_ agent: String) {
        guard unconfirmed?.agent != agent else { return }
        unconfirmed = nil
        if case .composing = stage { stage = .composing(keyHold: nil, note: nil) }
    }

    /// The field's words changed: the line about a key and its Keep it go, and the next Send asks again.
    func edited(_ words: String) {
        if case .composing(let hold?, let note) = stage, hold.words != words {
            stage = .composing(keyHold: nil, note: note)
        }
    }

    // MARK: What was shared

    /// Reads what the app the owner shares from gave: links and words go into the field, pictures and files into the
    /// composer's row. The share sheet offers Founderizer only for what the hub takes (the activation rule in
    /// `Info.plist`), so a refusal here is a file that did not open or one more than a message carries.
    func take(_ items: [NSExtensionItem]) async {
        var words: [String] = []
        var refusal: TakeNote?
        defer { intake = .taken(refusal ?? intake.note) }
        for item in items {
            if let content = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !content.isEmpty {
                words.append(content)
            }
            for provider in item.attachments ?? [] {
                do {
                    let read = try await SharedItem.read(provider)
                    // **He closed the sheet while this item was read**: its copy goes as the others went (`cancel`), and
                    // nothing more is read. Its copy stayed in tmp/share, which nothing else empties.
                    guard ending == .open else {
                        if case .file(let file) = read { file.forget() }
                        return
                    }
                    switch read {
                    case .words(let shared): words.append(shared)
                    case .file(let file):
                        guard files.count < MessageAttachment.perMessage else {
                            file.forget()
                            refusal = .tooMany
                            continue
                        }
                        files.append(file)
                    case nil: break
                    }
                } catch {
                    refusal = refusal ?? .unread((error as? LocalizedError)?.errorDescription ?? String(l10n: "A file did not open."))
                }
            }
        }
        let shared = SharedItem.joined(words)
        // The owner writes his own line under what he shared, so the field ends with a new line for it; words that he
        // typed while the items were read stay under it.
        if !shared.isEmpty { text = shared + "\n" + text }
    }

    func remove(_ file: ShareFile) {
        guard unconfirmed == nil, !sending else { return }
        file.forget()
        files.removeAll { $0.id == file.id }
        if intake == .taken(.tooMany) { intake = .taken(nil) }
    }

    // MARK: Sending

    /// The text as it goes: without the empty line at its end.
    var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A message carries words, or files, or both, and at most the hub's limit of words.
    var canSend: Bool {
        !taking && !sending && ending == .open && (!trimmed.isEmpty || !files.isEmpty) && trimmed.count <= Self.textLimit
    }

    /// The hub takes 1 to 16,000 characters in a message, as the app's composer counts them.
    static let textLimit = 16_000

    /// **What the composer's one line says** for `agent`, or nil: "Sending…" while the message goes, then that the
    /// words look like a key (the app's own line, with Keep it), then what went wrong, then how near the hub's limit
    /// the words are.
    enum Line: Equatable {
        case sending
        case key(KeyHold)
        case note(String)
        case overLimit
        case nearLimit(Int)
    }

    func line(for agent: String) -> Line? {
        if sending { return .sending }
        if let hold = keyLine(for: agent) { return .key(hold) }
        if let note { return .note(note.words) }
        let count = trimmed.count
        if count > Self.textLimit { return .overLimit }
        if count > Self.textLimit - 500 { return .nearLimit(count) }
        return nil
    }

    /// The hold that the line about a key stands for: of this agent and of the field's words now.
    func keyLine(for agent: String) -> KeyHold? {
        guard let hold = keyHold, hold.agent == agent, hold.words == text else { return nil }
        return hold
    }

    /// Sends the message to one agent and closes the sheet when the hub confirms it.
    ///
    /// **Decided once, at the press, on the words that go** (`KeyHold`): words that look like a key wait, with nothing
    /// sent, unless `kept`, his Keep it, names these words of this agent; a Keep it of other words (he changed the
    /// field since) sends nothing, and a key in these words waits again. The words that go are the ones read here: no
    /// later read of the field decides again. A message that waits for the hub's receipt goes again as it is: its words
    /// were decided at its first press.
    func send(to agent: String, keeping kept: KeyHold? = nil) async {
        guard canSend else { return }
        open(agent)
        let words = text
        if unconfirmed == nil {
            let hold = KeyHold(agent: agent, words: words)
            let looksLikeKey = KeyInText.contains(words)
            if let kept, kept != hold { stage = .composing(keyHold: looksLikeKey ? hold : nil, note: nil); return }
            if kept == nil, looksLikeKey { stage = .composing(keyHold: hold, note: nil); return }
        }
        sends += 1
        let number = sends
        let time = SendTime(reason: "Founderizer sends a message")
        defer { time.end() }
        let work = Task { await transmit(to: agent, words: words, run: number) }
        stage = .sending(Run(number: number, agent: agent, work: work, time: time))
        let note = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        // The send ended: he composes again, with what it came to. He closed the sheet while the message went, and the
        // hub did not confirm it: the sheet stays with its line "did not confirm", and his next Close ends it.
        if case .sending(let run) = stage, run.number == number { stage = .composing(keyHold: nil, note: note) }
    }

    /// The message's own request of send `number` goes now.
    private func messageGoes(in number: Int) {
        guard case .sending(var run) = stage, run.number == number else { return }
        run.step = .message(closesAtAnswer: false)
        stage = .sending(run)
    }

    /// The send itself (`send(to:keeping:)`): the hub's generation, each file up, then the message. It gives the line
    /// that it leaves under the field, or nil.
    private func transmit(to agent: String, words: String, run number: Int) async -> String? {
        var messageWent = false
        do {
            let key = try await phoneKey()
            guard let read = try await client.snapshot(at: hub, key: key, database: nil, etag: nil) else {
                throw MobileError.invalidResponse
            }
            let snapshot = read.snapshot, features = Set(snapshot.ui_features ?? [])
            if let words = snapshot.chatUnavailableWords(agent, features: features) { return words }
            if !files.isEmpty, !features.contains("attachments") {
                return String(l10n: "This hub needs an update before it takes files.")
            }
            // A hub installed again since the files went up numbers everything from the start: nothing of the old
            // generation goes with a message of the new one.
            if filesDatabase != snapshot.db {
                for index in files.indices { files[index].attachmentID = nil }
                filesDatabase = snapshot.db
            }
            if unconfirmed?.request.database != snapshot.db { unconfirmed = nil }
            if unconfirmed == nil {
                for file in files where file.attachmentID == nil {
                    let sent = try await client.upload(try file.bytes(), name: file.name, mime: file.mime,
                                                       requestID: file.id, client: installation, hub: hub, key: key,
                                                       database: snapshot.db)
                    // (by the file's own number, not by its place in the row as it stood before the upload)
                    if let index = files.firstIndex(where: { $0.id == file.id }) { files[index].attachmentID = sent.id }
                }
                let request = PendingRequest(hub: hub, database: snapshot.db, client: installation,
                                             recipient: features.contains("direct_chat") ? agent : nil,
                                             attachments: files.compactMap(\.attachmentID),
                                             text: words.trimmingCharacters(in: .whitespacesAndNewlines))
                unconfirmed = Unconfirmed(request: request, agent: agent)
            }
            guard let request = unconfirmed?.request else { return nil }
            // a Close that came while the last file went up stops the send here: the message never goes
            try Task.checkCancellation()
            messageWent = true
            messageGoes(in: number)
            _ = try await client.send(request, key: key)
            unconfirmed = nil
            for file in files { file.forget() }
            end(.confirmed)
            return nil
        } catch {
            if case MobileError.refusal(let refusal, _) = error, refusal.status == 422 {
                // The hub does not say which words are a login: the words go from this phone, as the app's do.
                unconfirmed = nil
                text = ""
                return String(l10n: "The hub refused registered login text. The text is gone from this phone.")
            } else if let error = error as? MobileError, error.isDefinitive {
                unconfirmed = nil
                return error.notSentWords
            } else if messageWent {
                // One failure, one way on: Send again keeps the number, so it never sends twice.
                return String(l10n: "Your hub did not confirm it. Sending it again does not send it twice.")
            } else {
                return Self.words(error)
            }
        }
    }

    /// This phone's key, behind Face ID, once for this sheet; nil on a phone that holds none (the owner's own Mac
    /// address, as the simulator reads it, needs none). **One ask at a time** (`PhoneKey`): a call while Face ID is up
    /// waits for that ask's answer, and an ask that failed is asked again at the next call.
    private func phoneKey() async throws -> String? {
        switch phoneKeyState {
        case .taken(let key): return key
        case .asking(let ask): return try await ask.value
        case .untaken:
            let ask = Task { [weak self, deviceKey, hub] () throws -> String? in
                do {
                    let perHub = deviceKey.hubKey == nil ? deviceKey.forHub(hub) : deviceKey
                    let holder = perHub.has ? perHub : deviceKey
                    var key: String?
                    if holder.has {
                        key = try await holder.key(reason: String(l10n: "Founderizer uses this phone's own key to reach the hub."))
                    }
                    self?.phoneKeyState = .taken(key)
                    return key
                } catch {
                    self?.phoneKeyState = .untaken
                    throw error
                }
            }
            phoneKeyState = .asking(ask)
            return try await ask.value
        }
    }

    /// An error in the app's own words.
    static func words(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(l10n: "Your hub did not answer. Check that its server is on.")
    }
}

/// One file that the owner shared: its bytes wait in this sheet's own folder until they go up, with their own number.
struct ShareFile: Identifiable, Sendable {
    /// The number of its upload, so a send again is one file on the hub and never a second one.
    let id: UUID
    let name: String
    let mime: String
    let size: Int
    /// A small picture of it, for the composer's row.
    let thumbnail: CGImage?
    /// Where its bytes wait.
    let place: URL
    /// What the hub called it, once it went up.
    var attachmentID: Int?

    /// Read whole, never mapped (the readers of 26 November 2026): a mapped file of a phone that locks during the send
    /// ended the extension at its next page (a file has at most 25 MiB, which the extension holds).
    func bytes() throws -> Data { try Data(contentsOf: place) }

    func forget() { try? FileManager.default.removeItem(at: place) }

    var isPicture: Bool { mime.hasPrefix("image/") }
}

/// What one shared item is, read from its provider. A provider is not safe to send across threads, so it stays on the
/// main actor: each read starts there and its handler gives back only plain values (words, bytes).
@MainActor
enum SharedItem {
    case words(String)
    case file(ShareFile)

    /// The types that the hub takes as files, as the share sheet names them, each with the type the hub knows it by.
    /// A picture goes as the app's "+" sends one (`imageForSending`): a PNG as it is, every other picture as a JPEG of
    /// a size that travels well.
    static let fileTypes: [(type: UTType, mime: String)] = [
        (.pdf, "application/pdf"), (.zip, "application/zip"), (.commaSeparatedText, "text/csv"),
        (.json, "application/json"), (UTType("net.daringfireball.markdown") ?? .plainText, "text/markdown"),
    ]

    /// Reads one provider. A link to a web page and words become words; a picture and a file of a type the hub takes
    /// become a file; anything else is nil, and the share sheet never offers Founderizer for it.
    static func read(_ provider: NSItemProvider) async throws -> SharedItem? {
        for (type, mime) in fileTypes where provider.hasItemConformingToTypeIdentifier(type.identifier) {
            return .file(try await file(provider, type: type, mime: mime))
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            return .file(try await picture(provider))
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           case .link(let link)? = try await loaded(provider, .url) {
            return .words(link)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            // A text that an app shares is words; a text file from Files is a file.
            switch try await loaded(provider, .plainText) {
            case .words(let words)?: return .words(words)
            case .link(let link)?: return .words(link)
            case .fileURL?: return .file(try await file(provider, type: .plainText, mime: "text/plain"))
            case nil: break
            }
        }
        return nil
    }

    /// The words that were shared, each once: an app that shares a post's text and its link gives the link twice.
    static func joined(_ words: [String]) -> String {
        var kept: [String] = []
        for word in words.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !word.isEmpty {
            if kept.contains(where: { $0.contains(word) }) { continue }
            kept.removeAll { word.contains($0) }
            kept.append(word)
        }
        return kept.joined(separator: "\n")
    }

    /// What `loadItem` gave, as a value that may cross threads.
    private enum Loaded: Sendable { case link(String), words(String), fileURL }

    private static func loaded(_ provider: NSItemProvider, _ type: UTType) async throws -> Loaded? {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Loaded?, Error>) in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, error in
                if let error { return done.resume(throwing: error) }
                switch item {
                case let url as URL: done.resume(returning: url.isFileURL ? .fileURL : .link(url.absoluteString))
                case let words as String: done.resume(returning: .words(words))
                case let data as Data:
                    if type == .url, let url = URL(dataRepresentation: data, relativeTo: nil), url.scheme != nil {
                        done.resume(returning: url.isFileURL ? .fileURL : .link(url.absoluteString))
                    } else {
                        done.resume(returning: String(data: data, encoding: .utf8).map { .words($0) })
                    }
                default: done.resume(returning: nil)
                }
            }
        }
    }

    private static func picture(_ provider: NSItemProvider) async throws -> ShareFile {
        let stem = provider.suggestedName.map { ($0 as NSString).deletingPathExtension }
        let data = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? AttachmentError.bytes) }
            }
        }
        return try await prepared(picture: data, stem: stem)
    }

    /// A picture made ready off the main thread: a photo of an iPhone is HEIC and large, and it becomes a JPEG.
    nonisolated private static func prepared(picture data: Data, stem: String?) async throws -> ShareFile {
        let picture = try MessageAttachment.imageForSending(data)
        let ext = picture.mime == "image/png" ? "png" : "jpg"
        let name = (stem?.isEmpty == false ? stem! : "photo") + "." + ext
        return try keep(picture.data, name: name, mime: picture.mime)
    }

    private static func file(_ provider: NSItemProvider, type: UTType, mime: String) async throws -> ShareFile {
        let suggested = provider.suggestedName
        // The provider's file is gone when its handler returns, so its bytes are read inside it.
        let (data, fileName) = try await withCheckedThrowingContinuation {
            (done: CheckedContinuation<(Data, String), Error>) in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                guard let url, let data = try? Data(contentsOf: url) else {
                    return done.resume(throwing: error ?? AttachmentError.bytes)
                }
                done.resume(returning: (data, url.lastPathComponent))
            }
        }
        return try await kept(data, name: suggested ?? fileName, mime: mime)
    }

    nonisolated private static func kept(_ data: Data, name: String, mime: String) async throws -> ShareFile {
        try keep(data, name: name, mime: mime)
    }

    /// Writes the bytes into this sheet's own folder and gives the file that waits there.
    nonisolated private static func keep(_ data: Data, name: String, mime: String) throws -> ShareFile {
        guard !data.isEmpty, data.count <= MessageAttachment.sizeLimit else { throw AttachmentError.tooLarge }
        let id = UUID()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("share", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let place = folder.appendingPathComponent(id.uuidString.lowercased())
        // readable while the phone is locked after its first unlock: a send that goes on behind the lock reads its next
        // file (the copy goes when the send ends, `forget`)
        try data.write(to: place, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        let thumbnail = mime.hasPrefix("image/") ? MessageAttachment.thumbnail(data, maxPixels: 160) : nil
        return ShareFile(id: id, name: MessageAttachment.safeName(name, mime: mime), mime: mime, size: data.count,
                         thumbnail: thumbnail, place: place)
    }
}

/// **Time to send while the share sheet is behind another app** (`ProcessInfo.performExpiringActivity`; the readers of
/// 26 November 2026): the extension asks iOS for it at each send and gives it back when the send ends, or when iOS
/// takes it back. Without it, iOS could stop the extension in the middle of a file's upload as soon as he left it.
final class SendTime: @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var held = false
    private var given = false

    init(reason: String) {
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { [self] expired in
            // iOS takes the time back (or gives none): the wait below ends, and the send goes on while iOS lets it
            if expired { return end() }
            lock.withLock { held = true }
            done.wait()
            lock.withLock { held = false }
        }
    }

    /// iOS gives time to send now.
    var holds: Bool { lock.withLock { held } }

    /// The send ended: the time goes back to iOS. A second call does nothing.
    func end() {
        let first = lock.withLock { () -> Bool in
            defer { given = true }
            return !given
        }
        if first { done.signal() }
    }
}
