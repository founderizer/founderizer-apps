import Foundation

/// Causal partition for client writes so independent chats, Needs-you items, task controls, and fleet settings
/// transmit in parallel without head-of-line blocking while preserving strict FIFO order within each scope.
public enum OutboxScope: Hashable, Codable, Sendable {
    case chat(String)
    case need(Int)
    case task(Int)
    case fleet

    /// **The lane of the fleet's settings** (the plan's name for it): the same lane as `.fleet`, which the file writes
    /// as "fleet" and reads also as "settings".
    public static let settings: OutboxScope = .fleet

    private enum CodingKeys: String, CodingKey { case kind, agent, id }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "chat":
            let agent = try container.decode(String.self, forKey: .agent)
            guard !agent.isEmpty else { throw OutboxError.invalidRecord }
            self = .chat(agent)
        case "need":
            self = .need(try container.decode(Int.self, forKey: .id))
        case "task":
            self = .task(try container.decode(Int.self, forKey: .id))
        case "fleet", "settings":
            self = .fleet
        default:
            throw OutboxError.invalidRecord
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .chat(let agent):
            try container.encode("chat", forKey: .kind)
            try container.encode(agent, forKey: .agent)
        case .need(let id):
            try container.encode("need", forKey: .kind)
            try container.encode(id, forKey: .id)
        case .task(let id):
            try container.encode("task", forKey: .kind)
            try container.encode(id, forKey: .id)
        case .fleet:
            try container.encode("fleet", forKey: .kind)
        }
    }
}

extension OwnerCommand {
    /// The causal scope that serializes this command against related writes.
    public var outboxScope: OutboxScope {
        switch self {
        case .steer(let task, _), .control(let task, _):
            return .task(task)
        case .needTalk(let need):
            return .need(need)
        default:
            return .fleet
        }
    }
}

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
    /// Owner feature `need_proposal` (API 1.429): edited draft email body sent alongside `choice == 0` when the owner
    /// edited a hub-executed draft before pressing Send; nil when unedited or on every other request.
    public fileprivate(set) var proposalText: String?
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
    /// **The task whose lane a command goes in** (R23): a finding on a result of a task (`OwnerCommand.outcome`) names
    /// the result alone, and the hub reads that task's open results when its Resume comes, so the finding goes in the
    /// lane of the task, in front of a later Resume. Never sent. nil on every other request, and on one that a version
    /// before it saved.
    public let orderingTask: Int?
    public fileprivate(set) var text: String
    public let createdAt: Date
    public let client: String
    /// Set when the request was refused: **the mark that it waits for the owner's Discard or Try again**, and the words
    /// that an older version of the app kept for it, "Hub refused the request (409): ..." in English, which
    /// `HubError.refusalStatus(in:)` reads back. A version that has `hubRefusal` writes both (`refuse(_:)`), so that
    /// every reader of the mark, the iPhone's among them, stands as it did. Read the refusal through `refusedByHub`.
    /// **Words of the app's own here end the hub's fields** (`hubRefusal`): a 422's scrub over a request that a 409 had
    /// refused kept that 409's fields, and they stood in front of the 422's words (`refusedByHub`).
    public var refusal: String? {
        didSet {
            if let hubRefusal, refusal != HubError.refusalText(hubRefusal) { self.hubRefusal = nil }
        }
    }
    /// **The hub's refusal of this request as fields** (the design `hub-refusal-words-design.md`): its status, its English
    /// line, its code and its names, as `HubRefusal` has them. The app's words for it are made when the owner reads
    /// them, in the language of that day, and never kept: a refusal that was written in Spanish could not be read
    /// back by its prefix, and a hub's English line must stay the hub's. nil for a request that was never refused and
    /// for one that an older version refused (its words are in `refusal`). Set only with its words (`refuse(_:)`).
    public private(set) var hubRefusal: HubRefusal?

    public init(hub: URL, database: String, client: String, needID: Int? = nil, choice: Int? = nil, choices: [Int]? = nil, steps: [Int]? = nil, stepsThenWords: Bool = false, recipient: String? = nil, replacesRequestID: String? = nil, command: OwnerCommand? = nil, attachments: [Int] = [], approval: (statement: String, signature: String)? = nil, ran: NeedRunResult? = nil, clarifies: Bool = false, about: MessagePlace? = nil, mentions: [AgentTags.Mention]? = nil, skills: [MessageSkill]? = nil, ask: String? = nil, orderingTask: Int? = nil, proposalText: String? = nil, text: String) {
        requestID = UUID()
        // Only a command goes in the lane of a task that it does not name itself.
        self.orderingTask = command == nil ? nil : orderingTask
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
        self.proposalText = needID != nil && choice == 0 ? proposalText : nil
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
        proposalText = (try? saved.decodeIfPresent(String.self, forKey: .proposalText)) ?? nil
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
        // A request that a version before the lanes saved goes in the lane of its own command.
        orderingTask = command == nil ? nil : ((try? saved.decodeIfPresent(Int.self, forKey: .orderingTask)) ?? nil)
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

    /// **Where the request stands on its way**, as one closed value over `refusal` and `hubRefusal`.
    public enum Delivery: Equatable, Sendable {
        /// It waits to go, or goes: nothing refused it.
        case waiting
        /// The hub refused it, with these fields (also read back from an older version's words).
        case refusedByHub(HubRefusal)
        /// Words that no status stands in front of (the app's own refusal) hold it for the owner's Discard.
        case held(String)
    }

    public var delivery: Delivery {
        if let refused = refusedByHub { return .refusedByHub(refused) }
        return refusal.map(Delivery.held) ?? .waiting
    }

    /// **What the request is**, as one closed value over its fields: the init and the decoder keep at most one of them,
    /// and `body()` writes each case by one switch.
    public enum Kind: Equatable, Sendable {
        /// A command to a route of its own (`OwnerCommand.route`).
        case command(OwnerCommand)
        /// A message to a chat: `text` goes as `text`.
        case message
        /// An answer in words to a Needs-you item: `text` goes as `answer`.
        case answer
        /// The press of one option of an item.
        case choice(Int)
        /// The options that he ticked on an item whose options combine.
        case choices([Int])
        /// His press of Run, with what this Mac read of the run.
        case run(NeedRunResult)
        /// The option at each question of an item with steps, and whether his words answer the question after them.
        case steps([Int], thenWords: Bool)
        /// His words about a request for a key or a login (`clarifies`).
        case clarify
    }

    /// The request's kind, in the order in which `body()` always read its fields.
    public var kind: Kind {
        if let command { return .command(command) }
        guard needID != nil else { return .message }
        if let choice { return .choice(choice) }
        if let choices { return .choices(choices) }
        if let ran { return .run(ran) }
        if let steps { return .steps(steps, thenWords: stepsThenWords) }
        return clarifies ? .clarify : .answer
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

    /// The causal scope lane that serializes this request only against causally dependent writes.
    public var scope: OutboxScope {
        if let orderingTask { return .task(orderingTask) }
        if let command { return command.outboxScope }
        if let needID { return .need(needID) }
        let target = (recipient?.isEmpty == false) ? recipient! : "manager"
        return .chat(target)
    }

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
        var fields: [String: Any] = ["request_id": requestID.uuidString.lowercased(), "db": database]
        switch kind {
        case .command(let command):
            fields = try command.bodyFields(text: text).merging(fields) { _, new in new }
            // A guidance's files (owner API 1.223): the only command that carries any.
            if !attachments.isEmpty {
                guard case .steer = command else { throw HubError.invalidResponse }
                fields["attachments"] = attachments
            }
            return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        case .clarify:
            // his words about a key request, alone: that route takes no file, no statement and no other field
            fields["clarify"] = text
            return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
        case .choice(let choice):
            fields["choice"] = choice
            if choice == 0, let proposalText { fields["proposal_text"] = proposalText }
        case .choices(let choices):
            fields["choices"] = choices
        case .run(let ran):
            fields["ran"] = ["status": ran.status, "output": ran.output]
        case .steps(let steps, let thenWords):
            // owner feature need_steps: the indexes that he pressed, and his words at the question after them
            fields["steps"] = steps
            if thenWords { fields["answer"] = text }
        case .answer:
            fields["answer"] = text
        case .message:
            fields["text"] = text
        }
        if let recipient { fields["recipient"] = recipient }
        if let replacesRequestID { fields["replaces_request_id"] = replacesRequestID }
        if needID == nil {
            if let about { fields["about"] = about.fields }
            if let mentions {
                fields["mentions"] = mentions.map { ["agent": $0.agent, "start": $0.start, "length": $0.length] as [String: Any] }
            }
            if let skills { fields["skills"] = skills.map(\.fields) }
            if let ask { fields["ask"] = ask }
        }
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
    public static let maxConcurrentScopes = 4
    /// The most that the file may hold, read or written.
    public static let maxFileBytes = 262_144
    /// **The most that a new request may fill the file to** (`enqueue`): past it, only that request is refused
    /// (`OutboxError.queueFull`), and the requests that the file holds go on as they were. The rest up to
    /// `maxFileBytes` is room for what those requests still write: a refusal's fields, a 409's rebase.
    public static let maxQueuedBytes = 196_608
    public static let maxBodyBytes = 65_536

    private struct OutboxLaneRecord: Codable, Equatable, Sendable {
        let scope: OutboxScope
        let requests: [PendingRequest]
    }

    private struct OutboxEnvelope: Codable, Equatable, Sendable {
        let version: Int
        let lanes: [OutboxLaneRecord]
    }

    /// **What a 422 for registered login text left** (`rejectSecret`): the refused request with no words, what stays in
    /// the Outbox (the refused one and every request of the other lanes, as they were), and the requests that waited
    /// behind it in its own lane and never went, which leave unsent: each one's caller is told that it was not sent.
    /// `persisted` false: the remaining requests could not be saved. Sending stays blocked.
    public struct SecretRefusal: Sendable {
        public let rejected: PendingRequest
        public let remaining: [PendingRequest]
        public let dropped: [PendingRequest]
        public let persisted: Bool
    }

    public let file: URL

    public init(file: URL) { self.file = file }

    /// **The scrubbed queue that an R23 build before this one could leave beside the file** (a 422's scrub whose rename
    /// did not end). This version never writes it (`rejectSecret`), and joins one that it finds (`joining`).
    private var recoveryFile: URL { file.appendingPathExtension("scrubbed") }

    /// All saved requests in causal lane order (FIFO within each `OutboxScope`, oldest lane first).
    /// Reads both the single request that a version before the lanes wrote (and that this one writes while one request
    /// waits) and the v2 record of several lanes.
    ///
    /// **What the look finds and the read does not take is never "no request"**: it throws, as it did. A file that
    /// is larger than the outbox limit throws `invalidRecord`. A named pipe, a folder or a file that cannot be
    /// opened throws the system's kind of error (`KeptFile.systemError`). Sending is then blocked, and `save`,
    /// `enqueue`, `replace`, `clear` and `rejectSecret` read first: they write and remove nothing there.
    public func loadAll() throws -> [PendingRequest] {
        if FileManager.default.fileExists(atPath: recoveryFile.path) { return try joinRecovery() }
        return try read(file)
    }

    /// **A scrubbed queue beside the file joins it, and never takes its place** (the second reader of R23's round 4): the
    /// file holds either the queue of before the scrub, or requests that a version before the lanes saved after it,
    /// when it read no file and so an empty queue. Each request of the scrubbed queue stays as it was scrubbed, and each
    /// other request of the file stays too (`joining`). The joined queue is written before the scrubbed file goes; a
    /// write that fails leaves both, and the read throws.
    private func joinRecovery() throws -> [PendingRequest] {
        try writeAll(Self.joining(scrubbed: try read(recoveryFile), file: try read(file)))
        try FileManager.default.removeItem(at: recoveryFile)
        return try read(file)
    }

    /// The scrubbed queue, and after it each request of the file that it does not hold, **but one that waited behind a
    /// refused request of the scrubbed queue in that request's lane of the file**: the scrub took that one out, with its
    /// words, and it never comes back. A request that a version before the lanes saved after the scrub has no refused
    /// request in front of it in the file, and stays.
    static func joining(scrubbed: [PendingRequest], file: [PendingRequest]) -> [PendingRequest] {
        let kept = Set(scrubbed.map(\.requestID))
        let refused = Set(scrubbed.filter { $0.refusal != nil }.map(\.requestID))
        var scrubbedLanes = Set<OutboxScope>()
        var joined = scrubbed
        for item in file {
            if refused.contains(item.requestID) { scrubbedLanes.insert(item.scope) }
            if kept.contains(item.requestID) || scrubbedLanes.contains(item.scope) { continue }
            joined.append(item)
        }
        return joined
    }

    private func read(_ file: URL) throws -> [PendingRequest] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        switch KeptFile.read(file, atMost: Self.maxFileBytes) {
        case .missing:
            return []      // gone between the look and the read
        case .bytes(let data):
            if let top = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               top["lanes"] != nil || top["version"] != nil {
                guard let envelope = try? JSONDecoder().decode(OutboxEnvelope.self, from: data),
                      envelope.version == 2, !envelope.lanes.isEmpty else {
                    throw OutboxError.invalidRecord
                }
                var seenScopes = Set<OutboxScope>()
                var seenIDs = Set<UUID>()
                var flat: [PendingRequest] = []
                for lane in envelope.lanes {
                    guard !lane.requests.isEmpty, seenScopes.insert(lane.scope).inserted else {
                        throw OutboxError.invalidRecord
                    }
                    for item in lane.requests {
                        guard item.scope == lane.scope, seenIDs.insert(item.requestID).inserted else {
                            throw OutboxError.invalidRecord
                        }
                        flat.append(item)
                    }
                }
                return flat
            }
            return [try JSONDecoder().decode(PendingRequest.self, from: data)]
        case .refused(.tooLarge):
            throw OutboxError.invalidRecord
        case .refused(let refusal):
            throw KeptFile.systemError(refusal, file: file)
        }
    }

    /// Saved requests for one `OutboxScope` in strict FIFO order.
    public func load(in scope: OutboxScope) throws -> [PendingRequest] {
        try loadAll().filter { $0.scope == scope }
    }

    /// The oldest saved request across lanes, or nil when no file exists (`loadAll`).
    public func load() throws -> PendingRequest? {
        try loadAll().first
    }

    /// Appends `request` to the FIFO tail of its `OutboxScope` lane (or updates an existing record with the same
    /// `requestID` and immutable payload fields), persisting durably before network transmission. A new request that
    /// would fill the file past `maxQueuedBytes` throws `OutboxError.queueFull`, and the file stays as it was.
    public func enqueue(_ request: PendingRequest) throws {
        guard try request.body().count <= Self.maxBodyBytes else { throw OutboxError.invalidRecord }
        var all = try loadAll()
        if let index = all.firstIndex(where: { $0.requestID == request.requestID }) {
            guard Self.sameImmutableFields(all[index], request) else { throw OutboxError.pendingRequest }
            all[index] = request
            try writeAll(all)
        } else {
            all.append(request)
            try writeAll(all, admitting: true)
        }
    }

    /// Saves or updates a request in its `OutboxScope` lane; refuses overwriting an unconfirmed request with a
    /// different `requestID` in the same scope when called via single-item `save` rather than `enqueue`.
    public func save(_ request: PendingRequest) throws {
        guard try request.body().count <= Self.maxBodyBytes else { throw OutboxError.invalidRecord }
        var all = try loadAll()
        if let index = all.firstIndex(where: { $0.requestID == request.requestID }) {
            guard Self.sameImmutableFields(all[index], request) else { throw OutboxError.pendingRequest }
            all[index] = request
        } else if all.contains(where: { $0.scope == request.scope }) {
            throw OutboxError.pendingRequest
        } else {
            all.append(request)
        }
        try writeAll(all)
    }

    /// Atomically replaces `id` in place within its `OutboxScope` lane (used by 409 stale-base auto-rebase so the
    /// rebased command keeps its exact FIFO head position ahead of any queued follow-up).
    public func replace(matching id: UUID, with next: PendingRequest) throws {
        guard try next.body().count <= Self.maxBodyBytes else { throw OutboxError.invalidRecord }
        var all = try loadAll()
        guard let index = all.firstIndex(where: { $0.requestID == id }),
              all[index].scope == next.scope,
              !all.contains(where: { $0.requestID == next.requestID && $0.requestID != id }) else {
            throw OutboxError.pendingRequest
        }
        all[index] = next
        try writeAll(all)
    }

    public func clear(matching id: UUID) throws {
        var all = try loadAll()
        guard !all.isEmpty else { return }
        guard let index = all.firstIndex(where: { $0.requestID == id }) else { throw OutboxError.pendingRequest }
        all.remove(at: index)
        try writeAll(all)
    }

    /// Takes every request of `ids` that is in the file out of it, in one write, and leaves the rest as it was: the
    /// requests of another hub or of another generation of the hub, which no lane may send any more.
    public func clear(matching ids: Set<UUID>) throws {
        let all = try loadAll()
        let kept = all.filter { !ids.contains($0.requestID) }
        guard kept.count != all.count else { return }
        try writeAll(kept)
    }

    /// **The hub refused registered login text in `id` (422)**: every draft goes, the refused request stays with no
    /// words for its Discard, and the requests that wait behind it in its own lane, which never went, leave with it:
    /// their words were written in the same minutes, and none of them may go before the owner sees the refusal. The
    /// requests of the other lanes stay as they are, with their numbers: one of them may be on its way or have reached
    /// the hub, and the hub reads each one's words itself when it comes.
    ///
    /// **A new file that cannot be written (a full disk) never costs the file** (R23's readers of round 4): the scrubbed
    /// queue goes over the file's own bytes (`overwrite`), which needs no new block of the disk, and no word of the
    /// refused lane stays there. Where the refused request with its refusal is longer than the bytes that it and its
    /// lane had, it leaves the file, and memory with it, and the requests of the other lanes stay. The file is never
    /// removed while another lane's request is in it: it is that request's only copy. `persisted` false: not even that
    /// write went, the file is as it was, and sending stays blocked.
    @discardableResult
    public func rejectSecret(matching id: UUID, drafts: UserDefaults) throws -> SecretRefusal {
        try rejectSecret(matching: id, drafts: drafts, write: Self.atomicWrite)
    }

    func rejectSecret(matching id: UUID, drafts: UserDefaults,
                      write: (Data, URL) throws -> Void) throws -> SecretRefusal {
        // The hub does not identify which substring is secret. Clear all local drafts.
        drafts.removeObject(forKey: "managerDraft")
        drafts.removeObject(forKey: "answerDrafts")
        drafts.removeObject(forKey: "agentDrafts")
        drafts.synchronize()
        guard let refusal = Self.scrubbing(try loadAll(), rejecting: id) else { throw OutboxError.invalidRecord }
        var written = refusal.remaining
        do {
            try writeAll(written, write: write)
        } catch {
            do {
                if try !overwrite(with: written) {
                    written.removeAll { $0.requestID == id }
                    guard try overwrite(with: written) else { return refusal }
                }
            } catch {
                return refusal
            }
        }
        return SecretRefusal(rejected: refusal.rejected, remaining: written, dropped: refusal.dropped, persisted: true)
    }

    /// **`requests` written over the file's own bytes**, with spaces after them up to its length, which a reader of
    /// JSON takes as nothing: no new file and no new block, so it goes on a full disk, and no byte of before stays in
    /// the file. No request: the file goes. False when they do not fit in its length.
    private func overwrite(with requests: [PendingRequest]) throws -> Bool {
        guard !requests.isEmpty else {
            try FileManager.default.removeItem(at: file)
            return true
        }
        let encoded = try encode(requests)
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let length = Int(try handle.seekToEnd())
        guard encoded.count <= length else { return false }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: encoded + Data(repeating: 0x20, count: length - encoded.count))
        try handle.synchronize()
        return true
    }

    /// **The same refusal, of requests in memory** (`rejectSecret`), with `persisted` false: what a store keeps of its
    /// lanes when its file could not be read. nil when `id` is not among them.
    public static func scrubbing(_ all: [PendingRequest], rejecting id: UUID) -> SecretRefusal? {
        guard let index = all.firstIndex(where: { $0.requestID == id }) else { return nil }
        var rejected = all[index]
        rejected.text = ""
        rejected.proposalText = nil
        rejected.mentions = nil          // their places were in the words that are gone
        // The app's own words: they end the fields of a refusal before them (`refusal`), which would stand in front.
        rejected.refusal = "The hub refused registered login text (422). Saved text and drafts were removed."
        var remaining: [PendingRequest] = [], dropped: [PendingRequest] = []
        for (place, item) in all.enumerated() {
            if place == index { remaining.append(rejected) }
            else if place > index, item.scope == rejected.scope { dropped.append(item) }
            else { remaining.append(item) }
        }
        return SecretRefusal(rejected: rejected, remaining: remaining, dropped: dropped, persisted: false)
    }

    private static func sameImmutableFields(_ existing: PendingRequest, _ request: PendingRequest) -> Bool {
        existing.requestID == request.requestID && existing.hub == request.hub &&
            existing.database == request.database && existing.needID == request.needID &&
            existing.choice == request.choice && existing.choices == request.choices &&
            existing.proposalText == request.proposalText &&
            existing.steps == request.steps && existing.stepsThenWords == request.stepsThenWords &&
            existing.command == request.command && existing.recipient == request.recipient &&
            existing.replacesRequestID == request.replacesRequestID &&
            existing.attachments == request.attachments &&
            existing.statement == request.statement && existing.signature == request.signature &&
            existing.ran == request.ran && existing.clarifies == request.clarifies &&
            existing.about == request.about && existing.mentions == request.mentions &&
            existing.skills == request.skills && existing.ask == request.ask &&
            existing.orderingTask == request.orderingTask &&
            existing.text == request.text && existing.client == request.client
    }

    /// **One request waiting is written as a version before the lanes wrote it**, a single request, so that an app
    /// that goes back to that version reads it, sends it and clears it. Only two or more take the v2 record of lanes,
    /// which such a version cannot read: it blocks its sending until this version clears the lanes again.
    /// `admitting`: a new request enters (`enqueue`), and the file may hold at most `maxQueuedBytes` with it.
    private func writeAll(_ requests: [PendingRequest], admitting: Bool = false,
                          write: (Data, URL) throws -> Void = Self.atomicWrite) throws {
        if requests.isEmpty {
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            return
        }
        let encoded = try encode(requests)
        if admitting, encoded.count > Self.maxQueuedBytes { throw OutboxError.queueFull }
        guard encoded.count <= Self.maxFileBytes else { throw OutboxError.invalidRecord }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try write(encoded, file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// The bytes of one or more requests (`writeAll`).
    private func encode(_ requests: [PendingRequest]) throws -> Data {
        if requests.count == 1 { return try JSONEncoder().encode(requests[0]) }
        var order: [OutboxScope] = []
        var grouped: [OutboxScope: [PendingRequest]] = [:]
        for item in requests {
            let scope = item.scope
            if grouped[scope] == nil { order.append(scope) }
            grouped[scope, default: []].append(item)
        }
        let lanes = order.map { OutboxLaneRecord(scope: $0, requests: grouped[$0] ?? []) }
        return try JSONEncoder().encode(OutboxEnvelope(version: 2, lanes: lanes))
    }

    private static func atomicWrite(_ bytes: Data, to file: URL) throws {
        try bytes.write(to: file, options: .atomic)
    }
}

/// Partitioned in-memory outbox state machine shared by `FleetStore` and `MobileStore`.
/// Enforces per-scope FIFO ordering, up to `Outbox.maxConcurrentScopes` concurrent scope transmissions,
/// and legacy `pending` projection (oldest stalled request first, else oldest active request).
///
/// **Each send of a lane holds a claim of its own** (`beginSending`): a number that only the send that took it gives
/// back (`endSending`), once, when it stops. A request that leaves the lane gives back nothing, so a send that ends
/// late can never end the claim of a send that began after it, nor wake the callers that wait on that one.
///
/// **A lane whose head was never sent and goes by itself waits for a slot in line** (`readyHeads`, R23's readers of round
/// 4): the successor of a head that a read confirmed, a lane that gave its slot up for one that waited (`yieldSlot`),
/// and a new write to a lane that no send holds while every slot is taken (`beginSendingOrWait`; R23's first reader of
/// round 5). Its mark stays until its head really goes (`willTransmit`), so a claim whose send could not start (a
/// locked key) loses no lane, and it counts as on its way, never as stalled (`isSending(in:)`).
public struct OutboxQueue: Equatable, Sendable {
    public static let maxPerScopeDepth = 32

    public private(set) var scopeOrder: [OutboxScope] = []
    public private(set) var lanes: [OutboxScope: [PendingRequest]] = [:]
    public private(set) var claims: [OutboxScope: UUID] = [:]

    /// The heads that wait for a slot, in the order in which they began to wait.
    private var readyHeads: [UUID] = []

    public init(loaded requests: [PendingRequest] = []) {
        for request in requests {
            append(request)
        }
    }

    public var isEmpty: Bool { scopeOrder.isEmpty }
    public var sendingScopes: Set<OutboxScope> { Set(claims.keys) }
    public var sending: Bool { !claims.isEmpty }
    public var hasAvailableSlot: Bool { claims.count < Outbox.maxConcurrentScopes }

    /// A send holds the lane, or its head goes by itself at the next free slot (`waitsForSlot`).
    public func isSending(in scope: OutboxScope) -> Bool { claims[scope] != nil || waitsForSlot(scope) }
    /// No send holds the lane, and its head, which was never sent, waits in line for a slot (`readyHeads`).
    public func waitsForSlot(_ scope: OutboxScope) -> Bool { claims[scope] == nil && headWaitsInLine(scope) }
    /// The lane's head, which was never sent, waits in line: for a slot (`waitsForSlot`), or, once a claim took it from
    /// the line, for its send to begin (`willTransmit`).
    public func headWaitsInLine(_ scope: OutboxScope) -> Bool {
        lanes[scope]?.first.map { readyHeads.contains($0.requestID) } == true
    }
    public func head(in scope: OutboxScope) -> PendingRequest? { lanes[scope]?.first }
    public func requests(in scope: OutboxScope) -> [PendingRequest] { lanes[scope] ?? [] }

    public var allRequests: [PendingRequest] {
        scopeOrder.flatMap { lanes[$0] ?? [] }
    }

    public var stalledRequests: [PendingRequest] {
        scopeOrder.filter { !isSending(in: $0) }.compactMap { lanes[$0]?.first }
    }

    public var inFlightRequestIDs: Set<UUID> {
        Set(claims.keys.compactMap { lanes[$0]?.first?.requestID })
    }

    /// Returns the oldest stalled/waiting request so `PendingBar` and settings recovery rows show blocked work first,
    /// falling back to the oldest in-flight request while active writes transmit.
    public var pending: PendingRequest? {
        for scope in scopeOrder where !isSending(in: scope) {
            if let stalled = lanes[scope]?.first { return stalled }
        }
        for scope in scopeOrder {
            if let active = lanes[scope]?.first { return active }
        }
        return nil
    }

    public func request(id: UUID) -> PendingRequest? {
        for scope in scopeOrder {
            if let found = lanes[scope]?.first(where: { $0.requestID == id }) { return found }
        }
        return nil
    }

    public func isStalled(_ scope: OutboxScope) -> Bool {
        guard let list = lanes[scope], !list.isEmpty else { return false }
        return !isSending(in: scope)
    }

    /// An answer of this item waits in its lane and the hub did not refuse it: a second answer would be another
    /// answer to the same press. A refused one holds nothing, and the next answer takes its place.
    public func hasPendingAnswer(for needID: Int) -> Bool {
        lanes[.need(needID)]?.contains { $0.needID == needID && !$0.clarifies && $0.refusal == nil } == true
    }

    public func canWrite(in scope: OutboxScope, allowRefusedReplacement: Bool = false) -> Bool {
        let list = lanes[scope] ?? []
        if claims[scope] != nil || waitsForSlot(scope) {
            // the send of the lane carries a write queued behind its head, also one queued in the moment between its
            // head's receipt and its end; so does the send that takes a lane that waits in line for a slot
            if let head = list.first, head.refusal != nil { return false }
            if case .need(let id) = scope, hasPendingAnswer(for: id) { return false }
            return list.count < Self.maxPerScopeDepth
        }
        // **a lane that no send holds takes a new write also while every slot is taken** (R23's first reader of round
        // 5): its head waits in line for a slot (`beginSendingOrWait`), so a send that gives its slot up gives it there
        if list.isEmpty { return true }
        return allowRefusedReplacement && list.allSatisfy { $0.refusal != nil }
    }

    public mutating func append(_ request: PendingRequest) {
        let scope = request.scope
        var list = lanes[scope] ?? []
        if let index = list.firstIndex(where: { $0.requestID == request.requestID }) {
            list[index] = request
        } else {
            if list.isEmpty, !scopeOrder.contains(scope) { scopeOrder.append(scope) }
            list.append(request)
        }
        lanes[scope] = list
        if request.refusal != nil {
            readyHeads.removeAll { $0 == request.requestID }
        }
    }

    public mutating func update(_ request: PendingRequest) {
        let scope = request.scope
        guard var list = lanes[scope],
              let index = list.firstIndex(where: { $0.requestID == request.requestID }) else { return }
        list[index] = request
        lanes[scope] = list
        if request.refusal != nil {
            readyHeads.removeAll { $0 == request.requestID }
        }
    }

    @discardableResult
    public mutating func replace(matching id: UUID, with next: PendingRequest) -> Bool {
        let scope = next.scope
        guard var list = lanes[scope],
              let index = list.firstIndex(where: { $0.requestID == id }) else { return false }
        if id != next.requestID || next.refusal != nil {
            readyHeads.removeAll { $0 == id || $0 == next.requestID }
        }
        list[index] = next
        lanes[scope] = list
        return true
    }

    /// Takes a request out of its lane. Its lane's claim stays with the send that holds it (`endSending`).
    @discardableResult
    public mutating func remove(matching id: UUID) -> PendingRequest? {
        for scope in scopeOrder {
            guard var list = lanes[scope],
                  let index = list.firstIndex(where: { $0.requestID == id }) else { continue }
            let removed = list.remove(at: index)
            readyHeads.removeAll { $0 == id }
            if list.isEmpty {
                lanes.removeValue(forKey: scope)
                scopeOrder.removeAll { $0 == scope }
            } else {
                lanes[scope] = list
            }
            return removed
        }
        return nil
    }

    /// The lane's head, which was never sent, goes by itself (a read settled the request before it, or a lock stopped
    /// its send before it went): it waits in line for a slot, behind the heads that waited before it.
    public mutating func markSuccessorReady(in scope: OutboxScope) {
        if let next = head(in: scope), next.refusal == nil, !readyHeads.contains(next.requestID) {
            readyHeads.append(next.requestID)
        }
    }

    /// **Claim the heads that wait for a slot, in line, while slots are free** (`canSend`: the store's own look at a
    /// head, its hub and generation). A head that did not fit, or that cannot go now, keeps its place.
    public mutating func claimReadyLanes(where canSend: (PendingRequest) -> Bool = { _ in true }) -> [(OutboxScope, UUID)] {
        var started: [(OutboxScope, UUID)] = []
        for id in readyHeads {
            guard hasAvailableSlot else { break }
            if let scope = lane(headed: id), let next = head(in: scope), canSend(next), let claim = beginSending(scope) {
                started.append((scope, claim))
            }
        }
        return started
    }

    /// **The send that holds `claim` gives its slot up after a request that went, while another lane's head waits for
    /// a slot** (R23's readers of round 4: four lanes that never empty kept a fifth waiting for ever): its lane's next
    /// head goes behind the heads that wait, and the store claims them in line (`claimReadyLanes`). True when it gave
    /// the slot up; its callers keep waiting, and its lane's next send carries them.
    public mutating func yieldSlot(_ scope: OutboxScope, claim: UUID,
                                   where canSend: (PendingRequest) -> Bool = { _ in true }) -> Bool {
        let waits = readyHeads.contains { id in
            guard let other = lane(headed: id), other != scope, claims[other] == nil,
                  let first = head(in: other) else { return false }
            return canSend(first)
        }
        guard waits, claims[scope] == claim, let next = head(in: scope), next.refusal == nil else { return false }
        claims[scope] = nil
        readyHeads.removeAll { $0 == next.requestID }
        readyHeads.append(next.requestID)
        return true
    }

    /// Clears every ready-head mark without dropping claims (e.g. when local storage fails and no queued head can go).
    public mutating func clearReadyHeads() {
        readyHeads = []
    }

    /// Clears the ready-head mark of `scope`'s current head when a drain ends without transmitting it (CLI-05).
    public mutating func clearReadyHead(in scope: OutboxScope) {
        if let id = lanes[scope]?.first?.requestID {
            readyHeads.removeAll { $0 == id }
        }
    }

    /// The head `id` goes now: it waits in line no more.
    public mutating func willTransmit(_ id: UUID) {
        readyHeads.removeAll { $0 == id }
    }

    private func lane(headed id: UUID) -> OutboxScope? {
        scopeOrder.first { lanes[$0]?.first?.requestID == id }
    }

    /// The claim of a send of `scope`, or nil: another send holds it, every slot is taken, or its head waits refused.
    /// A head that waited in line keeps its mark until it goes (`willTransmit`).
    public mutating func beginSending(_ scope: OutboxScope) -> UUID? {
        guard claims[scope] == nil, claims.count < Outbox.maxConcurrentScopes,
              let head = lanes[scope]?.first, head.refusal == nil else { return nil }
        let claim = UUID()
        claims[scope] = claim
        return claim
    }

    /// **A new write's lane goes now, or waits in line for a slot** (R23's first reader of round 5): the claim of its send
    /// where no send holds the lane and a slot is free (`beginSending`); with every slot taken, the head of a lane that no
    /// send holds waits in line behind the heads that waited before it (`markSuccessorReady`), and the next send that
    /// gives its slot up gives it to that lane in turn (`yieldSlot`). nil where a send of the lane carries the write, or
    /// the lane waits in line.
    public mutating func beginSendingOrWait(_ scope: OutboxScope) -> UUID? {
        if let claim = beginSending(scope) { return claim }
        if claims[scope] == nil { markSuccessorReady(in: scope) }
        return nil
    }

    /// The send that holds `claim` still holds its lane.
    public func owns(_ scope: OutboxScope, claim: UUID) -> Bool { claims[scope] == claim }

    /// The send that holds `claim` gives its lane back; a claim that another send took since gives nothing back.
    @discardableResult
    public mutating func endSending(_ scope: OutboxScope, claim: UUID) -> Bool {
        guard claims[scope] == claim else { return false }
        claims[scope] = nil
        return true
    }

    /// Every claim ends, for a hub or a generation that changed: a send that still runs finds that it holds its lane
    /// no more, and changes nothing of the new one.
    public mutating func endAllSending() {
        claims = [:]
        readyHeads = []
    }

    /// The lanes as `persisted` holds them; the claims stay with the sends that hold them.
    public mutating func sync(with persisted: [PendingRequest]) {
        let kept = Set(persisted.map(\.requestID))
        readyHeads.removeAll { !kept.contains($0) }
        scopeOrder = []
        lanes = [:]
        for item in persisted {
            append(item)
        }
    }
}

public enum OutboxError: LocalizedError {
    /// `queueFull`: the requests that wait fill the Outbox (`Outbox.maxQueuedBytes`), so a new one is not saved; the
    /// ones that wait go on as they were.
    case pendingRequest, invalidRecord, queueFull
    public var errorDescription: String? {
        switch self {
        case .pendingRequest, .queueFull: String(l10n: "Another saved request is waiting for a receipt.")
        case .invalidRecord: String(l10n: "The saved request cannot be read. Sending is blocked to prevent a duplicate.")
        }
    }
}
