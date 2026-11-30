import FleetCore
import Foundation
import Speech

/// **A voice note** (owner feature `voice_notes`; the owner's yes of 25 November 2026 to elements 1 to 5 of the voice
/// study, `founderizer-plans/voice-2026-11-25`): he speaks, the phone makes the words itself, and the words stand in
/// the composer, where he can fix one, until his Send (his decision D1). The sound goes with them as a file of the
/// message, so that he can play it again, and the hub marks the words as spoken for the agent (D2, D3). Here are the
/// rules of where the microphone stands, the name and the type of the sound, and the mark of spoken words; the
/// recording is `VoiceNotes`, the words are `VoiceWords`, and the views are in `VoiceNoteViews.swift`.
enum VoiceNote {
    /// The hub's feature name: a hub that takes the sound and the mark.
    static let feature = "voice_notes"
    /// The sound's type and name, as the hub keeps them: AAC in an MPEG-4 file.
    static let mime = MobileClient.voiceMime
    static let name = "Voice note.m4a"
    /// **A recording stops by itself at 15 minutes**: about 3.6 MB of AAC at 32 kbit/s, which the hub's search of the
    /// owner's files for a login reads within its bounds.
    static let longest: TimeInterval = 15 * 60
    /// The bars of the sound on the recording line and on the play line.
    static let bars = 24

    /// **This phone makes the words itself**: iOS 26 or later, on a device whose transcriber runs. Below it no
    /// microphone shows (the app's floor stays iOS 18).
    static let phoneReady: Bool = {
        if #available(iOS 26.0, *) { return SpeechTranscriber.isAvailable }
        return false
    }()

    /// **The microphone stands in Send's place in a chat's composer** (element 1): on a hub that takes voice notes and
    /// files, on a phone that makes the words, in a chat that takes messages, while the field has no words, no
    /// correction is open and no file waits in it. With words, or with a file to send, it is Send, as before.
    static func showsInChat(features: Set<String>, phoneReady: Bool, words: String, correcting: Bool, canChat: Bool,
                            staged: Bool) -> Bool {
        features.contains(feature) && features.contains("attachments") && phoneReady && canChat && !correcting
            && !staged && words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// **A card that takes a voice note** (element 5): an open card that the hub says takes an answer by voice
    /// (`OwnerNeed.voice`: never a key, a sign-in, a key swap, access or money; nil from a hub before it), and that
    /// takes words and files. The phone keeps its own checks too: **never a request for a key, a password or a login**
    /// (`asksForSecret`), **a take-over** (`asksForTakeover`), **access** (Give, a team card's yes, the door card's Run
    /// it once and Full access, a person's join) **or a step that starts on the Mac** (a GitHub App, the Add device
    /// picture), nor a conversation's item, which takes no file (`takesFiles`).
    static func takesVoice(_ need: OwnerNeed) -> Bool { answersByVoice(need) && need.takesFiles }

    /// **A card that takes an answer by voice at all**, a voice note's or a talk's (`TalkSession`): the hub's word
    /// (`OwnerNeed.voice`) and the phone's own checks of `takesVoice`, which a talk keeps too: it sends no file.
    static func answersByVoice(_ need: OwnerNeed) -> Bool {
        need.voice == true && need.isOpen && !need.asksForSecret && !need.asksForTakeover
            && need.give == nil && need.team != true && need.door_call == nil && (need.door_host ?? "").isEmpty
            && (need.github_app ?? "").isEmpty && need.add_device != 1 && need.kind != "join"
    }

    /// The microphone stands in the place of the answer box's Send: on a card that takes a voice note, while the box
    /// has no words and no file, and no answer of his to it waits or goes.
    static func showsOnCard(_ need: OwnerNeed, features: Set<String>, phoneReady: Bool, words: String, staged: Bool,
                            answering: Bool) -> Bool {
        features.contains(feature) && features.contains("attachments") && phoneReady && takesVoice(need)
            && !answering && !staged && words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The voice note of a message: its first file of the sound's type, which his bubble plays (element 4).
    static func sound(in files: [MessageAttachment]) -> MessageAttachment? { files.first { $0.mime == mime } }

    /// **His message's files as his bubble draws them**: the voice note, which its play line plays, and the other
    /// files, whose rows stand under the bubble. The voice note's own row is not drawn as well. An agent's message has
    /// no play line: all its files are rows.
    static func split(_ files: [MessageAttachment], fromAgent: Bool) -> (sound: MessageAttachment?, rows: [MessageAttachment]) {
        let sound = fromAgent ? nil : self.sound(in: files)
        return (sound, files.filter { $0.id != sound?.id })
    }

    /// A length as the recording line and the play line write it: "0:07", "12:30".
    static func time(_ seconds: TimeInterval) -> String {
        let whole = max(0, Int(seconds.rounded(.down)))
        return "\(whole / 60):" + String(format: "%02d", whole % 60)
    }

    /// The length of a sound that the phone does not hold yet, from its size: AAC at 32 kbit/s is 4,000 bytes a second.
    static func seconds(ofSize size: Int) -> TimeInterval { TimeInterval(size) / 4_000 }
}

/// **The composer that a recording's words go into**: an agent's chat, or the answer box of an open card.
enum VoiceTarget: Equatable, Sendable {
    case chat(String)
    case answer(Int)

    /// The composer's key, which its drafts and its staged files carry too.
    @MainActor var composer: String {
        switch self {
        case .chat(let agent): MobileStore.stageKey(agent: agent)
        case .answer(let need): MobileStore.stageKey(need: need)
        }
    }

    /// **The words go into the field, after any words that stand there**, where he can fix a word before his Send.
    @MainActor func put(_ words: String, in store: MobileStore) {
        switch self {
        case .chat(let agent): store.setDraft(Self.joined(store.draft(for: agent), words), for: agent)
        case .answer(let need): store.setAnswerDraft(Self.joined(store.answerDraft(for: need), words), for: need)
        }
    }

    /// The composer still takes words: its chat takes messages, or its card is open. A store that has read nothing yet
    /// says nothing against it.
    @MainActor func isOpen(in store: MobileStore) -> Bool {
        guard store.snapshot != nil else { return true }
        return switch self {
        case .chat(let agent): store.canChat(with: agent)
        case .answer(let need): store.openNeeds.contains { $0.id == need }
        }
    }

    static func joined(_ before: String, _ words: String) -> String {
        if before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return words }
        return before + (before.last?.isWhitespace == true ? "" : " ") + words
    }
}

/// **The mark of spoken words** (`"spoken": true` on `POST /ui/messages` and `POST /ui/needs/<id>`): a composer whose
/// words came from a recording keeps the mark, also after he fixes a word, until its field is empty again; the request
/// that its Send saves takes it, and keeps it while it waits, so that Try again and a start of the app send the same
/// body. The mark is the app's claim and gives no right. Kept beside the drafts, in the app's settings: words never.
enum VoiceMarks {
    static let composersKey = "voiceComposers"
    static let requestsKey = "voiceRequests"
    /// The spoken requests that are kept: one waits at a time, and a few more cost nothing.
    static let kept = 8

    /// The recording's words stand in this composer now.
    static func mark(_ composer: String, in defaults: UserDefaults = .standard) {
        var marked = Set(defaults.stringArray(forKey: composersKey) ?? [])
        guard marked.insert(composer).inserted else { return }
        defaults.set(marked.sorted(), forKey: composersKey)
    }

    /// The composer's field is empty: its next words are typed ones.
    static func clear(_ composer: String, in defaults: UserDefaults = .standard) {
        var marked = Set(defaults.stringArray(forKey: composersKey) ?? [])
        guard marked.remove(composer) != nil else { return }
        defaults.set(marked.sorted(), forKey: composersKey)
    }

    static func isMarked(_ composer: String, in defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: composersKey) ?? []).contains(composer)
    }

    /// **The request that a composer's Send saved takes its mark**, before it goes: only words that he sends from that
    /// composer, a message or an answer in words. An option, the ticked options, the words that the card's agent
    /// recommends, a correction, his words about a key or a command take nothing, and the dictated words that stand in
    /// the field keep their mark.
    static func take(for request: PendingRequest, composer: String, recommended: String?,
                     in defaults: UserDefaults = .standard) {
        let words = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isMarked(composer, in: defaults), !words.isEmpty, request.choice == nil, request.choices == nil,
              !request.clarifies, request.replacesRequestID == nil, request.command == nil, request.ran == nil,
              words != recommended?.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        clear(composer, in: defaults)
        let id = request.requestID.uuidString.lowercased()
        let spoken = (defaults.stringArray(forKey: requestsKey) ?? []).filter { $0 != id } + [id]
        defaults.set(Array(spoken.suffix(kept)), forKey: requestsKey)
    }

    /// **What a request's body says of its words**: true for spoken words; false for a correction, whose words he
    /// typed, so that the hub drops the note of the message that it replaces; nothing for any other request.
    static func flag(of request: PendingRequest, in defaults: UserDefaults = .standard) -> Bool? {
        if request.replacesRequestID != nil { return false }
        return spoken(request.requestID, in: defaults) ? true : nil
    }

    /// The request carries spoken words: its body says so, at each send.
    static func spoken(_ request: UUID, in defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: requestsKey) ?? []).contains(request.uuidString.lowercased())
    }

    /// Where the requests of a live talk are kept (`TalkSession`): their body says `"talk": true` too.
    static let talksKey = "voiceTalks"

    /// **A request that a talk saved carries spoken words**, and with `talk` the words of a live talk, whose reply
    /// the phone reads aloud: marked by its number before it goes, so that Try again and a start of the app send the
    /// same body. No composer's mark changes: a talk's words never stand in a field.
    static func remember(_ request: UUID, talk: Bool, in defaults: UserDefaults = .standard) {
        let id = request.uuidString.lowercased()
        for key in talk ? [requestsKey, talksKey] : [requestsKey] {
            let marked = (defaults.stringArray(forKey: key) ?? []).filter { $0 != id } + [id]
            defaults.set(Array(marked.suffix(Self.kept)), forKey: key)
        }
    }

    /// The request carries words of a live talk: its body says `"talk": true` beside `"spoken": true`.
    static func talks(_ request: UUID, in defaults: UserDefaults = .standard) -> Bool {
        (defaults.stringArray(forKey: talksKey) ?? []).contains(request.uuidString.lowercased())
    }
}

extension MobileStore: VoiceComposer {
    /// This hub takes a voice note: the sound as a file, and the mark of spoken words.
    var supportsVoiceNotes: Bool { features.contains(VoiceNote.feature) }

    /// (Nothing of the sample fleet is kept on the phone, so its words take no mark: "agent:manager" is every fleet's.)
    func put(_ words: String, into target: VoiceTarget) {
        target.put(words, in: self)
        if !sample { VoiceMarks.mark(target.composer) }
    }

    func stage(_ sound: Data, into target: VoiceTarget) async {
        await stage(sound, name: VoiceNote.name, mime: VoiceNote.mime, for: target.composer)
    }

    func takes(_ target: VoiceTarget) -> Bool { target.isOpen(in: self) }

    func mayBeLeftOut(_ target: VoiceTarget) -> Bool {
        guard case .answer(let need) = target, let read = snapshot, read.leavesNeedsOut else { return false }
        return !read.needs.contains { $0.id == need } && read.answered_needs?.contains { $0.id == need } != true
    }
}
