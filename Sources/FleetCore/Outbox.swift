import Foundation

/// A request is written before transmission and keeps its identity across launches.
public struct PendingRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let hub: URL
    public let database: String
    public let needID: Int?
    /// A Needs-you item answered by pressing one of its own options: the 0-based index into them (API 1.18). The
    /// hub writes that option's own words as the answer, so `text` holds them for this app to show and is not
    /// sent: `choice` and `answer` are exclusive.
    public let choice: Int?
    /// Owner feature `need_talk` (API 1.106): the options he ticked on an item whose options combine, their indexes in
    /// order. The hub joins their words as the answer, so `text` holds them for this app to show and is not sent.
    public let choices: [Int]?
    /// **Owner feature `need_steps` (owner API 1.404): on a card with steps, the index of the option that he pressed at
    /// each question, in order.** Alone (`stepsThenWords` false) it is his whole press, an index for each question: the
    /// hub writes a line for each, and `text` holds those lines for this app to show and is not sent. With
    /// `stepsThenWords` his own words answer the question after them: `text` holds his words, which go as `answer`.
    /// nil on every other request, and on one that a version before it saved.
    public let steps: [Int]?
    public let stepsThenWords: Bool
    public let recipient: String?
    public let command: OwnerCommand?
    public let replacesRequestID: String?
    /// Owner feature `attachments`: the files that the hub already holds and that this message carries. They are
    /// sent up before the message, so only their numbers travel here.
    public let attachments: [Int]
    /// Owner feature `door_calls` (API 1.79): the owner's signed yes to the door call of the item it answers, sent
    /// beside the answer. nil on every other request.
    public let statement: String?
    public let signature: String?
    /// Owner feature `need_run` (API 1.197): his press of Run on the item's command, with what this Mac read of the run:
    /// its exit status and the end of its output. The hub writes the answer itself, so `text` holds its words
    /// (`NeedRun.answerWords`) and is not sent. nil on every other request.
    public let ran: NeedRunResult?
    /// **His words about a request for a key or a login** (Needs clarification, owner feature `secret_clarify`, API
    /// 1.252 from a phone): `text` goes as `clarify` to the request's own route, `ui/needs/<id>/secret`, in place of
    /// an answer in words, which the hub refuses for such a request. False on every other request, and on one that a
    /// version before it saved.
    public let clarifies: Bool
    /// **The task or the job that a message of his is about** (owner feature `message_about`, API 1.279): his feedback
    /// from a task's or a job's card names it, and the agent reads which page it was. nil on every other request, and on
    /// one that a version before it saved.
    public let about: MessagePlace?
    /// **The @ tags of a message's words** (owner feature `agent_tags`, API 1.288): read from the words that go
    /// (`AgentTags.mentions`), and sent with them, also again with a retry. [] says that the words have no tag, which
    /// stops the hub's own reading of them; nil, on a hub without the feature and on every other request, sends no
    /// field. A request that a version before it saved has none.
    public fileprivate(set) var mentions: [AgentTags.Mention]?
    /// **The skills of a message** (owner feature `message_skills`; `SkillPackage`): a skill that he gives the agent
    /// goes as `{"give": <its ZIP's number>}`, and that number is never also in `attachments`. nil, on a hub without
    /// the feature, on a message with no skill and on every other request, sends no field, so the hub reads his words
    /// itself. A request that a version before it saved has none.
    public let skills: [MessageSkill]?
    /// **The ask whose card he wrote this message on** (owner feature `ask_follow_ups`, UI-API.md 1.360): the request id
    /// of a message of that ask, so the message goes on with it for sure. nil on every other request, and on one that a
    /// version before it saved; only a message to a chat carries it.
    public let ask: String?
    public fileprivate(set) var text: String
    public let createdAt: Date
    public let client: String
    /// Set when the request was refused: **the mark that it waits for the owner's Discard or Try again**, and the words
    /// that an older version of the app kept for it, "Hub refused the request (409): ..." in English, which
    /// `HubError.refusalStatus(in:)` reads back. A version that has `hubRefusal` writes both (`refuse(_:)`), so that
    /// every reader of the mark, the iPhone's among them, stands as it did. Read the refusal through `refusedByHub`.
    public var refusal: String?
    /// **The hub's refusal of this request as fields** (the design `hub-refusal-words-design.md`): its status, its English
    /// line, its code and its names, as `HubRefusal` has them. The app's words for it are made when the owner reads
    /// them, in the language of that day, and never kept: a refusal that was written in Spanish could not be read
    /// back by its prefix, and a hub's English line must stay the hub's. nil for a request that was never refused and
    /// for one that an older version refused (its words are in `refusal`).
    public var hubRefusal: HubRefusal?

    public init(hub: URL, database: String, client: String, needID: Int? = nil, choice: Int? = nil, choices: [Int]? = nil, steps: [Int]? = nil, stepsThenWords: Bool = false, recipient: String? = nil, replacesRequestID: String? = nil, command: OwnerCommand? = nil, attachments: [Int] = [], approval: (statement: String, signature: String)? = nil, ran: NeedRunResult? = nil, clarifies: Bool = false, about: MessagePlace? = nil, mentions: [AgentTags.Mention]? = nil, skills: [MessageSkill]? = nil, ask: String? = nil, text: String) {
        requestID = UUID()
        // Only the words of a request's answer: no option, no ticked options, no run and no command are words about
        // it. Nor a request with files, a statement or a message that it replaces: the route of those words takes
        // none of them, so its receipt would name none, and the request would wait in the Outbox with no way out.
        self.clarifies = clarifies && needID != nil && choice == nil && choices == nil && ran == nil && command == nil
            && attachments.isEmpty && approval == nil && replacesRequestID == nil && (steps ?? []).isEmpty
        self.attachments = attachments
        statement = needID == nil ? nil : approval?.statement
        signature = needID == nil ? nil : approval?.signature
        self.ran = needID == nil || choice != nil || choices != nil ? nil : ran
        self.hub = hub
        self.database = database
        self.needID = needID
        self.choice = needID == nil ? nil : choice
        self.choices = needID == nil || choice != nil ? nil : choices.map { Array(Set($0)).sorted() }
        // Only an answer that presses no option, ticks none and runs nothing; none pressed is no list (his words at the
        // first question go as an answer of today).
        let stepped = needID == nil || choice != nil || choices != nil || ran != nil || command != nil ? nil
            : steps.flatMap { $0.isEmpty ? nil : $0 }
        self.steps = stepped
        self.stepsThenWords = stepped != nil && stepsThenWords
        self.recipient = recipient
        self.command = command
        self.replacesRequestID = replacesRequestID
        // Only a message to a chat says what it is about: the hub refuses it on an answer and on a command.
        self.about = needID == nil && command == nil ? about : nil
        // Only a message to a chat has tags: the hub refuses them on an answer.
        self.mentions = needID == nil && command == nil ? mentions : nil
        // Only a message to a chat has skills: the hub refuses them on an answer.
        self.skills = needID == nil && command == nil ? skills : nil
        // Only a new message to a chat goes on with an ask: the hub refuses it on an answer, and a correction keeps
        // the ask of the message that it corrects.
        self.ask = needID == nil && command == nil && replacesRequestID == nil ? ask.flatMap { $0.isEmpty ? nil : $0 } : nil
        self.text = text
        self.client = client
        createdAt = Date()
    }

    public init(from decoder: Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        requestID = try saved.decode(UUID.self, forKey: .requestID)
        hub = try saved.decode(URL.self, forKey: .hub)
        database = try saved.decode(String.self, forKey: .database)
        needID = try saved.decodeIfPresent(Int.self, forKey: .needID)
        choice = try saved.decodeIfPresent(Int.self, forKey: .choice)
        choices = try saved.decodeIfPresent([Int].self, forKey: .choices)
        // A request that a version before the steps saved has none.
        steps = (try? saved.decodeIfPresent([Int].self, forKey: .steps)) ?? nil
        stepsThenWords = steps != nil && ((try? saved.decodeIfPresent(Bool.self, forKey: .stepsThenWords)) ?? nil) == true
        recipient = try saved.decodeIfPresent(String.self, forKey: .recipient)
        command = try saved.decodeIfPresent(OwnerCommand.self, forKey: .command)
        replacesRequestID = try saved.decodeIfPresent(String.self, forKey: .replacesRequestID)
        // A request that an older version of the app saved carries no files.
        attachments = try saved.decodeIfPresent([Int].self, forKey: .attachments) ?? []
        statement = try saved.decodeIfPresent(String.self, forKey: .statement)
        signature = try saved.decodeIfPresent(String.self, forKey: .signature)
        // A request that a version before Run saved carries no run.
        ran = try saved.decodeIfPresent(NeedRunResult.self, forKey: .ran)
        // A request that a version before Needs clarification saved is none.
        clarifies = try saved.decodeIfPresent(Bool.self, forKey: .clarifies) ?? false
        // A request that a version before `about` saved names nothing.
        about = try? saved.decodeIfPresent(MessagePlace.self, forKey: .about)
        // A request that a version before the tags saved has none, and sends no field.
        mentions = (try? saved.decodeIfPresent([AgentTags.Mention].self, forKey: .mentions)) ?? nil
        // A request that a version before the given skills saved has none, and sends no field.
        skills = (try? saved.decodeIfPresent([MessageSkill].self, forKey: .skills)) ?? nil
        // A request that a version before the asks' cards saved goes on with no ask.
        ask = (try? saved.decodeIfPresent(String.self, forKey: .ask)) ?? nil
        text = try saved.decode(String.self, forKey: .text)
        createdAt = try saved.decode(Date.self, forKey: .createdAt)
        client = try saved.decode(String.self, forKey: .client)
        refusal = try saved.decodeIfPresent(String.self, forKey: .refusal)
        // A request that an older version of the app saved has its refusal in `refusal`, as text.
        hubRefusal = try saved.decodeIfPresent(HubRefusal.self, forKey: .hubRefusal)
    }

    /// The hub refused this request: its fields, and the English text that older readers and the mark `refusal` stand on.
    public mutating func refuse(_ refusal: HubRefusal) {
        hubRefusal = refusal
        self.refusal = HubError.refusalText(refusal)
    }

    /// **The hub's refusal of this request, as the apps read it**: the fields where this version wrote them, else the
    /// text that an older version kept, read back by its English prefix (`HubError.refusalStatus(in:)`); nil for a
    /// request that was never refused and for words that are the app's own (a door card's refusal, registered login
    /// text), which no status stands in front of.
    public var refusedByHub: HubRefusal? {
        if let hubRefusal { return hubRefusal }
        guard let refusal, let status = HubError.refusalStatus(in: refusal) else { return nil }
        return HubRefusal(status: status, hubWords: HubError.refusalWords(in: refusal) ?? refusal)
    }

    /// The refusal as one line for a screen, "Hub refused the request (409): ..." in the language of the device, with the
    /// app's words for the hub's code where it has them; for words that no status stands in front of, those words.
    public var refusalLine: String? {
        refusedByHub.map { HubError.refusal($0).localizedDescription } ?? refusal
    }

    /// The numbers of the ZIPs of the skills that this message gives (`skills`), which are files of its composer too.
    public var givenFiles: [Int] { skills?.compactMap(\.given) ?? [] }

    public var route: String {
        command?.route ?? needID.map { clarifies ? "ui/needs/\($0)/secret" : "ui/needs/\($0)" } ?? "ui/messages"
    }

    /// **Its name in the window's request line**: its item's own title (`OwnerCommand.label(in:schedules:)`) only from a
    /// reading of the hub and the generation it belongs to. A write left from another hub, or from this hub before it was
    /// installed again, has numbers that this reading gives to other items: the line named it "Pause “<this hub's task
    /// 7>”" (the review of 30 October 2026). Then it has its plain name, "Pause T-7", "Run schedule".
    public func name(hub current: URL, state: HubState?, schedules: [FleetTrigger]) -> String {
        guard let command else { return text }
        guard hub == current, let state, database == state.db else { return command.label }
        return command.label(in: state, schedules: schedules)
    }

    public func body() throws -> Data {
        if let command {
            var fields = try command.bodyFields(text: text).merging(["request_id": requestID.uuidString.lowercased(), "db": database]) { _, new in new }
            // A guidance's files (owner API 1.223): the only command that carries any.
            if !attachments.isEmpty {
                guard case .steer = command else { throw HubError.invalidResponse }
                fields["attachments"] = attachments
            }
            return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        }
        var fields: [String: Any] = ["request_id": requestID.uuidString.lowercased(), "db": database]
        if let choice, needID != nil { fields["choice"] = choice }
        else if let choices, needID != nil { fields["choices"] = choices }
        else if let ran, needID != nil { fields["ran"] = ["status": ran.status, "output": ran.output] }
        else if let steps, needID != nil {
            // owner feature need_steps: the indexes that he pressed, and his words at the question after them
            fields["steps"] = steps
            if stepsThenWords { fields["answer"] = text }
        }
        else if clarifies, needID != nil {
            // his words about a key request, alone: that route takes no file, no statement and no other field
            fields["clarify"] = text
            return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        }
        else { fields[needID == nil ? "text" : "answer"] = text }
        if let recipient { fields["recipient"] = recipient }
        if let replacesRequestID { fields["replaces_request_id"] = replacesRequestID }
        if let about, needID == nil { fields["about"] = about.fields }
        if let mentions, needID == nil {
            fields["mentions"] = mentions.map { ["agent": $0.agent, "start": $0.start, "length": $0.length] as [String: Any] }
        }
        if let skills, needID == nil { fields["skills"] = skills.map(\.fields) }
        if let ask, needID == nil { fields["ask"] = ask }
        if !attachments.isEmpty { fields["attachments"] = attachments }
        if let statement, let signature, needID != nil { fields["statement"] = statement; fields["signature"] = signature }
        return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    }
}

/// What this Mac read of one press of Run (owner feature `need_run`): the command's exit status, 0 to 255, and the end
/// of its output, at most `NeedRun.outputCharacters`.
public struct NeedRunResult: Codable, Equatable, Sendable {
    public let status: Int
    public let output: String
    public init(status: Int, output: String) {
        self.status = min(max(status, 0), 255)
        self.output = NeedRun.tail(output)
    }
}

public struct Outbox: Sendable {
    public let file: URL

    public init(file: URL) { self.file = file }

    /// The request that waits, or nil when the system's own look finds no file of that name, as before: no file, a
    /// link that leads to none or to itself, a folder above it that this user may not search. A file that goes away
    /// between that look and the read is no request either; before, its read threw.
    ///
    /// **What the look finds and the read does not take is never "no request"**: it throws, as it did. A file that
    /// is larger than a saved request can be throws `invalidRecord`. A named pipe, a folder or a file that cannot be
    /// opened throws the system's kind of error (`KeptFile.systemError`). Sending is then blocked, and `save`,
    /// `clear` and `rejectSecret` read first: they write and remove nothing there.
    ///
    /// Only a regular file is read, with no wait, and never more than one byte over the limit (`KeptFile`). Before,
    /// the file was read whole by the system's own reader, whatever it was, and its size was checked only after it
    /// was whole in memory. The app reads it on its main thread at its start.
    public func load() throws -> PendingRequest? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        switch KeptFile.read(file, atMost: 262_144) {
        case .missing: return nil      // gone between the look and the read
        case .bytes(let data): return try JSONDecoder().decode(PendingRequest.self, from: data)
        case .refused(.tooLarge): throw OutboxError.invalidRecord
        case .refused(let refusal): throw KeptFile.systemError(refusal, file: file)
        }
    }

    public func save(_ request: PendingRequest) throws {
        let encoded = try JSONEncoder().encode(request)
        guard encoded.count <= 262_144, try request.body().count <= 65_536 else { throw OutboxError.invalidRecord }
        if let existing = try load(),
           existing.requestID != request.requestID || existing.hub != request.hub ||
            existing.database != request.database || existing.needID != request.needID ||
            existing.choice != request.choice || existing.steps != request.steps ||
            existing.stepsThenWords != request.stepsThenWords ||
            existing.command != request.command || existing.recipient != request.recipient || existing.replacesRequestID != request.replacesRequestID ||
            existing.attachments != request.attachments ||
            existing.statement != request.statement || existing.signature != request.signature ||
            existing.ran != request.ran || existing.mentions != request.mentions || existing.skills != request.skills ||
            existing.ask != request.ask ||
            existing.text != request.text || existing.client != request.client {
            throw OutboxError.pendingRequest
        }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try encoded.write(to: file, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    public func clear(matching id: UUID) throws {
        guard let request = try load() else { return }
        guard request.requestID == id else { throw OutboxError.pendingRequest }
        try FileManager.default.removeItem(at: file)
    }

    public func rejectSecret(matching id: UUID, drafts: UserDefaults) throws -> PendingRequest {
        // The hub does not identify which substring is secret. Clear all local drafts.
        drafts.removeObject(forKey: "managerDraft")
        drafts.removeObject(forKey: "answerDrafts")
        drafts.removeObject(forKey: "agentDrafts")
        drafts.synchronize()
        guard var request = try load(), request.requestID == id else { throw OutboxError.invalidRecord }
        request.text = ""
        request.mentions = nil          // their places were in the words that are gone
        request.refusal = "The hub refused registered login text (422). Saved text and drafts were removed."
        do {
            try JSONEncoder().encode(request).write(to: file, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            // The refusal is definitive: deleting this rejected record cannot replay work.
            try FileManager.default.removeItem(at: file)
        }
        return request
    }
}

public enum OutboxError: LocalizedError {
    case pendingRequest, invalidRecord
    public var errorDescription: String? {
        switch self {
        case .pendingRequest: String(l10n: "Another saved request is waiting for a receipt.")
        case .invalidRecord: String(l10n: "The saved request cannot be read. Sending is blocked to prevent a duplicate.")
        }
    }
}
