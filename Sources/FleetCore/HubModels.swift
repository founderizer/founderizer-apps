import Foundation

public struct HubState: Decodable, Sendable {
    public let schema_version: Int
    public let db: String
    public private(set) var seq: Int64?
    public let time: Double
    public let manager_flag: String?
    public let manager_warning: ManagerWarning?
    public let goals: [FleetGoal]?
    public let ui_features: [String]?
    /// The owner's knowledge files only. Internal files stay internal: no page and no picker shows them.
    public private(set) var knowledge: [KnowledgeEntry]?
    /// The agents' internal knowledge files, which only a badge in a request's words opens, read-only, on a hub that
    /// gives the app one (`readsInternalKnowledge`; the owner's "Yes, read-only" of 20 November 2026). No list shows them.
    public private(set) var internalKnowledge: [KnowledgeEntry]?
    /// The hub gives the app an internal knowledge file (feature `knowledge_internal_read`).
    public var readsInternalKnowledge: Bool { ui_features?.contains("knowledge_internal_read") == true }
    public let secrets: [SecretReference]?
    public let agents: [FleetAgent]
    /// The tasks, and with them their notes, permissions, guidance, holds and outcomes: the hub's own rows of one
    /// read, or those rows with the blocks of older tasks that this Mac holds (`OlderTasks.join`), which only
    /// FleetCore sets.
    @CursorList public internal(set) var tasks: [FleetTask] = []
    @CursorList public internal(set) var notes: [ProgressNote] = []
    /// The Needs-you items, the messages and the reports: the hub's own rows of one read, or those rows with the blocks
    /// of older rows that this Mac holds (`OlderRows.join`, owner API 1.258), which only FleetCore sets. An item that
    /// does not decode is left out with a log line, and the rest of the reading stays (`SoftList`, which says the risk).
    /// A decode still needs the key: the empty default is the wrapper's own.
    @SoftList public internal(set) var needs: [OwnerNeed] = []
    @CursorList public internal(set) var permissions: [FleetPermission] = []
    @CursorList public internal(set) var messages: [OwnerMessage] = [] {
        didSet { keptAskFirsts = Self.askFirsts(of: messages, asks: owner_asks) }    // a join of older rows, or a test's change
    }
    /// **`askFirsts`, worked out once for this reading** (Tasks and board, 25 November 2026: the board's views read
    /// `jobs(of:)` outside the store's kept values, so the map is kept on the reading): set by `decode` and at each
    /// change of `messages`; nil (a reading that an init made) works it out at each use.
    var keptAskFirsts: [String: String]?
    @CursorList public internal(set) var reports: [ManagerReport] = []
    public internal(set) var steers: [TaskSteer]?
    public internal(set) var holds: [TaskHold]?
    public internal(set) var outcomes: [TaskOutcome]?
    /// **Where the ended tasks are that this read leaves out** (owner API 1.254, `OlderTasksHead`), in a read that
    /// asked for the window of the tasks. nil: every task is in `tasks`: the hub is older, its marks are not in
    /// place, or this is a reading that `OlderTasks.join` made whole.
    public internal(set) var older_tasks: OlderTasksHead?
    /// **Where the items, reports and messages are that this read leaves out** (owner API 1.258, `OlderRowsHeads`), in a
    /// read that asked for that window. nil: every row is in the lists: the hub is older, its marks are not in place,
    /// or this is a reading that `OlderRows.join` made whole.
    public internal(set) var older_rows: OlderRowsHeads?
    /// Every task of the fleet, by this read: its own, and the ones that it leaves out.
    public var taskCount: Int { tasks.count + (older_tasks?.tasks ?? 0) }
    /// Every Needs-you item and every report of the fleet, by this read: its own, and the ones that it leaves out
    /// (owner API 1.258). An item that a new item replaced is one question with that item, as he sees it (`drawn`,
    /// owner API 1.274), so its own items count it once; the hub's count of the older rows is the hub's.
    public var needCount: Int { needs.drawn().count + (older_rows?.needs?.rows ?? 0) }
    /// **This reading left out a Needs-you item that does not decode** (`$needs`): an item that it does not show can then
    /// be that one, still open in the hub, so no place takes such an item as answered or gone (`SoftList`).
    public var leavesNeedsOut: Bool { $needs > 0 }
    public var reportCount: Int { reports.count + (older_rows?.reports?.rows ?? 0) }
    /// Owner feature `chat_apps`: Pause all, and the accounts that are not connected or not linked.
    public let chat_apps: ChatAppsSummary?
    /// The time of the newest repository grant that the door may not hold yet, or nil: the Mac's door round starts once
    /// for each new value (`DoorAccess.roundDue`). nil also from a hub before it.
    public private(set) var door_grant_waits: Double?
    /// Owner feature `live_changes`: the hub's change count at the moment of this snapshot, `<boot>.<state>.<activity>`,
    /// read under the same lock as the snapshot. The app's watcher of `/ui/wait` starts from it.
    public let token: String?
    /// **The cases of the duties** (UI-API.md, newest finished work): the open ones and the ones that closed in the
    /// last 72 hours, by which the card Work names an agent's work (`WorkItem`). nil on a hub that sends no duties.
    public private(set) var responsibilities: DutyCaseLists?
    /// **This fleet's licence of Founderizer for Teams** (teams-design-1-shop-and-licence.md, 3.12): there only while
    /// the hub holds a token that our key signed with plan `teams`, so nil on a fleet with no licence and from a hub
    /// before it. The key of the platform's link reads `on` (`ClaimKey.goesTo`).
    public private(set) var teams: TeamsLicence?
    /// **His list "Asked by me"** (owner feature `ask_follow_ups`, UI-API.md 1.360; the owner's "Yes, this" of 25
    /// November 2026 to round 2 of its pictures): the asks of his own hand that the hub keeps for it, the newest move
    /// first, because the Mac's window of messages holds about three days. nil from a hub before it, and then the Tasks
    /// page shows nothing new. A row that this app cannot read is no row (`OwnerAsk.isValid`), and the rest of the
    /// reading stays. The phone reads none (`MobileState`).
    public private(set) var owner_asks: [OwnerAsk]?
    /// **The marks of this Mac's own work with the owner key** (`OwnerWorkMarks`, R22): nil from a hub before them.
    public private(set) var owner_work: OwnerWorkMarks?

    /// The open tasks are always in the window. A sidebar summary can use them without reading ended history.
    public var windowTasks: [FleetTask] { _tasks.window }
    public var windowMessages: [OwnerMessage] { _messages.window }
    public var windowReports: [ManagerReport] { _reports.window }
    var windowNotes: [ProgressNote] { _notes.window }
    var windowPermissions: [FleetPermission] { _permissions.window }

    /// **The reads of a view and of each reading's work, which never load the whole history** (R24b): a view draws at
    /// each update of the hub, and each update is a new reading, so a read of `tasks` there decoded every task of the
    /// fleet each time. Each reads the window first (every open task is in it), then one narrow read of the cache.
    /// The task with this number, or nil.
    public func task(id: Int) -> FleetTask? { _tasks.row(id: id) }
    /// Whether this reading has a task, or a task of `owner`.
    public func hasTask(owner: String? = nil) -> Bool {
        guard let owner else { return _tasks.contains { _ in true } }
        return _tasks.contains("owner", .text(owner)) { $0.owner == owner }
    }
    /// The tasks that a task gave (`parent`), in their order.
    public func subtasks(of id: Int) -> [FleetTask] { _tasks.rows("parent", .integer(Int64(id))) { $0.parent == id } }
    /// One task's notes, and its permissions, in their order.
    public func notes(ofTask id: Int) -> [ProgressNote] { _notes.rows("task", .integer(Int64(id))) { $0.task == id } }
    public func permissions(ofTask id: Int) -> [FleetPermission] {
        _permissions.rows("task", .integer(Int64(id))) { $0.task == id }
    }
    /// His messages that answer the request `need`, oldest first.
    public func answers(to need: Int) -> [OwnerMessage] {
        _messages.rows("need_id", .integer(Int64(need))) { $0.need_id == need }
    }
    /// His messages about a task or a job (`MessageAbout`), in their order.
    func messages(about place: MessagePlace) -> [OwnerMessage] {
        let (field, id) = switch place { case .task(let task): ("about.task", task); case .job(let job): ("about.job", job) }
        return _messages.rows(field, .integer(Int64(id))) { $0.about?.place == place }
    }
    /// The reports whose `link` (`in_reply_to`, `turn`) is `id`, that `matches`.
    func reports(_ link: String, _ id: String, matches: (ManagerReport) -> Bool) -> [ManagerReport] {
        _reports.rows(link, .text(id), matches: matches)
    }
    /// His message whose request id is `id`, in any case: the hub keeps the id that this app sends in lower case.
    public func message(requestID id: String) -> OwnerMessage? {
        let matches = { (message: OwnerMessage) in message.request_id.caseInsensitiveCompare(id) == .orderedSame }
        return _messages.row(key: id.lowercased(), matches: matches) ?? _messages.row(key: id.uppercased(), matches: matches)
    }

    /// **The same rows, by id and in their order, in each list** (`FleetStore.showOlder`), with no load of a list whose
    /// history is in the cache: two readings of one reading of the cache hold the same rows, and a list of the cache
    /// and one in memory are taken as different, so the pages draw again.
    public func sameRows(as other: HubState) -> Bool {
        func same<Row: Identifiable>(_ a: [Row]?, _ b: [Row]?) -> Bool {
            (a ?? []).lazy.map(\.id).elementsEqual((b ?? []).lazy.map(\.id))
        }
        return _tasks.sameRows(as: other._tasks) && _notes.sameRows(as: other._notes)
            && _permissions.sameRows(as: other._permissions) && _reports.sameRows(as: other._reports)
            && _messages.sameRows(as: other._messages)
            && same(holds, other.holds) && same(outcomes, other.outcomes) && same(steers, other.steers) && same(needs, other.needs)
            && (holds == nil) == (other.holds == nil) && (outcomes == nil) == (other.outcomes == nil)
            && (steers == nil) == (other.steers == nil)
    }

    /// The complete historical arrays remain available to existing consumers. A paged screen uses the
    /// WAL cursor directly. All scalar metadata and the bounded current reading stay ordinary values.
    public func withHistory(_ version: ClientStateDB.Version, previous: HubState?, changed: [String: Set<String>]?) -> HubState {
        var result = self
        if older_tasks != nil {
            result._tasks.withHistory(version, kind: "tasks")
            result._notes.withHistory(version, kind: "notes")
            result._permissions.withHistory(version, kind: "permissions")
            result.older_tasks = nil
        }
        if older_rows?.messages != nil {
            result._messages.withHistory(version, kind: "messages") { ($0.created, $0.id) < ($1.created, $1.id) }
        }
        if older_rows?.reports != nil { result._reports.withHistory(version, kind: "reports") }
        if older_rows != nil { result.older_rows = nil }
        // A row of older guidance and an answered card can still appear in legacy screens. Keep
        // their ordinary value representation and reuse it across frames that do not touch them.
        // A frame that changes some of them changes those rows alone: each from the window, else its copy in an older
        // block, by its key (R24b). The whole list is read again only with no list of before.
        func retained<R: Decodable & Identifiable>(_ name: String, _ old: [R]?, _ current: [R]) -> [R] where R.ID == Int {
            if let changed, let old {
                let ids = Set((changed[name] ?? []).compactMap(Int.init))
                return Self.replacing(old, with: current, ids: ids, by: \.id) { try? version.one(R.self, kind: name, key: String($0)) }
            }
            return (try? version.complete(R.self, kind: name)) ?? current
        }
        if older_tasks != nil {
            if let holds { result.holds = retained("holds", previous?.holds, holds) }
            if let steers { result.steers = retained("steers", previous?.steers, steers) }
            if let outcomes { result.outcomes = retained("outcomes", previous?.outcomes, outcomes) }
        }
        if older_rows?.needs != nil { result.needs = retained("needs", previous?.needs, needs) }
        return result
    }

    /// The token as one the watcher can wait from, or nil.
    public var liveToken: LiveToken? { LiveToken(token) }
    /// The hub says when something changed (`GET /ui/wait`).
    public var offersLiveChanges: Bool { ui_features?.contains(LiveChanges.feature) == true }

    /// The largest fleet window this client can decode, from the hub or the last launch.
    public static let maximumBytes = 16_000_000

    public static func decode(_ data: Data) throws -> HubState {
        guard data.count <= maximumBytes else { throw HubError.invalidResponse }
        var state = try JSONDecoder().decode(Self.self, from: data)
        state.internalKnowledge = state.knowledge?.filter { !$0.isOwner }
        state.knowledge = state.knowledge?.filter(\.isOwner)
        // A row of his list that this app cannot read is no row, and the first of two rows of one ask stands.
        var listed = Set<String>()
        state.owner_asks = state.owner_asks?.filter { $0.isValid && listed.insert($0.id.lowercased()).inserted }
        state.keptAskFirsts = Self.askFirsts(of: state.messages, asks: state.owner_asks)
        guard state.schema_version == 1, !state.db.isEmpty,
              state.time.isFinite,
              state.goals?.allSatisfy(\.isValid) != false,
              state.steers?.allSatisfy(\.isValid) != false,
              state.older_tasks?.isValid != false,
              state.older_rows?.isValid != false,
              Set(state.steers?.map(\.id) ?? []).count == (state.steers?.count ?? 0),
              Set(state.goals?.map(\.id) ?? []).count == (state.goals?.count ?? 0),
              Set(state.agents.map(\.id)).count == state.agents.count,
              Set(state.tasks.map(\.id)).count == state.tasks.count,
              Set(state.needs.map(\.id)).count == state.needs.count,
              Set(state.notes.map(\.id)).count == state.notes.count,
              Set(state.permissions.map(\.id)).count == state.permissions.count,
              Set(state.messages.map(\.id)).count == state.messages.count,
              Set(state.reports.map(\.id)).count == state.reports.count
        else { throw HubError.invalidResponse }
        return state
    }

    public func hasSteeringReceipt(for request: PendingRequest) -> Bool {
        db == request.database && steers?.contains(where: { $0.matches(request) }) == true
    }

    /// **The manager's name**: the agent with the role `manager`. A new hub's installer can give it a name of its
    /// owner's choice (`hub.sh --manager-name`), so no line finds the manager by the word `manager`; that word is the
    /// answer only for a reading with no manager in it.
    public var managerName: String { agents.first { $0.role == "manager" }?.name ?? "manager" }

    public func supportsChat(with agent: String) -> Bool {
        (agent == "manager" || ui_features?.contains("direct_chat") == true) &&
            agents.first(where: { $0.name == agent })?.direct_chat != false &&
            agents.first(where: { $0.name == agent })?.active != false
    }

    /// Owner feature `edit_in_place`: whether an edit of this message would change it where it stands, instead of
    /// going under it as a correction. The hub asks the same question again inside the write it makes, so a read
    /// of the same moment wins and what comes back is a correction after all.
    public func editsInPlace(_ message: OwnerMessage) -> Bool {
        ui_features?.contains("edit_in_place") == true && message.kind == "message"
            && message.read_at == nil && !wasAnswered(message)
    }

    /// Whether an agent answered this message of the owner.
    public func wasAnswered(_ message: OwnerMessage) -> Bool {
        _reports.contains("in_reply_to", .text(message.request_id)) { $0.in_reply_to == message.request_id }
    }

    /// What the edit button says it will do to this message, in plain terms: a message nothing has read changes
    /// where it stands, and one that was read or answered keeps its bubble and takes a correction under it.
    public func editHelp(_ message: OwnerMessage) -> String {
        let name = message.chatRecipient.agentLabel
        if editsInPlace(message) { return String(l10n: "\(name) has not read this yet: your words replace it.") }
        if wasAnswered(message) { return String(l10n: "\(name) already answered this: your words go under it as a correction.") }
        if message.read_at != nil { return String(l10n: "\(name) already read this: your words go under it as a correction.") }
        return String(l10n: "Your words go under it as a correction.")
    }

    public func receipt(for request: PendingRequest) -> OwnerMessage? {
        // one message by its id, never the whole history: this runs at each reading while a request waits (R24b)
        guard request.command == nil, db == request.database,
              let message = self.message(requestID: request.requestID.uuidString),
              message.kind == (request.needID == nil ? "message" : "answer")
                && message.need_id == request.needID && message.text == request.text && message.client == request.client
                && (request.needID != nil || message.chatRecipient == (request.recipient ?? "manager"))
                && message.replaces_request_id == request.replacesRequestID
                // The same files: the reading lists them by number, the request in the order of its chips.
                && message.attachmentIDs.sorted() == request.attachments.sorted()
        else { return nil }
        return message
    }
}

public struct FleetAgent: Decodable, Identifiable, Sendable {
    public let name: String
    public let role: String
    /// **Its role in the team, in the owner's words** (team.json `title`, hub 3 November 2026): the line under its name
    /// on Agents and in its chat's panel. nil: none set, or a hub older than this field.
    public let title: String?
    public let runtime: String
    public let active: Bool?
    public let direct_chat: Bool?
    public let local_model: Bool?
    public let reports_to: String?
    public let can: [String]
    public let last_seen: Double?
    public let alive_ts: Double?
    public let client_seen: Double?
    public let alive: String?
    public let client: String?
    public let usage: AgentUsage?
    public let limit: RuntimeLimit?
    public let usageError: String?
    /// What its machine last reported about its own provider: nil when the reading is old, the agent runs a local
    /// model, or the hub is older than this field.
    public let signed_in: Bool?
    /// Whether its owner chat runs and its session has its tools (hub 1.48, `chat_warm`): false while its helper
    /// starts it, nil for the manager, an agent in setup, a helper that starts its chat only at the first message, or
    /// a hub older than this field.
    public let chat_ready: Bool?
    /// **It has a server of its own** (hub 1.82, `manager_server`): false only for the manager of a new fleet, until
    /// its setup gives it one. Absent, from an older hub, means that it has one.
    public let placed: Bool
    /// **When he sent the newest chat message that it had read at its last turn end** (hub 1.110): its turn that took
    /// a message sent up to then is over, so the chat stops saying that it works on that message
    /// (`ChatWaiting.turnIsOver`). nil for an agent whose turns the hub does not know (one with no owner chat, or whose
    /// helper does not report its turns yet, helper feature `chat_turns`; on a hub before UI-API 1.309, every agent but
    /// the manager), before the first such message, while a usage limit holds it (a turn that the limit cut ends too,
    /// and the chat then says "Usage limit" as before), and from an older hub.
    public let turn_ended_after: Double?
    /// **His newest chat message to it is late** (hub 1.144): no session read it in two minutes, or a session read
    /// it and wrote no reply for as long. Its server can answer all that time, so nothing else says that the agent
    /// does not: the chat then says "Not answering" under his message, as it does for a server that is silent
    /// (`chatWaiting`). false or nil: it is not late, or the hub is older than this field.
    public let chat_undelivered: Bool?
    /// **Its account with a kind** (the AI providers build): the AI that the owner picked for it, by a key or on his own
    /// model server, and that server's address. nil for an agent on a plan, and from a hub before it. A field that will
    /// not read is none: it never hides the agent.
    public let model_account: AgentModelAccount?
    /// **Its account cannot work now** (owner API 1.186, item 7 of the AI providers' pictures): the key has no credit,
    /// or its model server does not answer. nil while it works, for an agent on a plan, and from a hub before it.
    public let account_problem: AccountProblem?
    /// Owner API 1.275: the number of its active KPIs (`GET /ui/kpis` has them), or nil from a hub before it.
    public let kpis: Int?
    /// **The avatar that the hub keeps for it** (UI-API 1.426, AV-S2): its shape, the index of its colour and its eyes'
    /// personality. nil while its row holds none, and from a hub before it: the app then draws it by its own rule over
    /// the order of the agents. A field that will not read is none.
    public let avatar: AgentAvatarParts?
    public var id: String { name }
    /// The AI that the owner picked for an agent on a key or a model server, which the app names in the place of its
    /// program (his answer 12 of 14 November 2026); nil for an agent on a plan.
    public var modelProvider: ModelProvider? { model_account.flatMap { ModelProvider(rawValue: $0.provider) } }
    public var accountLimits: AccountLimits? { local_model == true ? nil : usage?.limits }
    /// The email of the provider account of the agent's own (primary) route, from a current reading of its configured
    /// provider. nil: unknown, a local model, or an old reading. The screen route has its own account:
    /// `usage?.screen?.limits?.currentEmail(at:)`.
    public func accountEmail(at time: Double) -> String? { accountLimits?.currentEmail(at: time) }

    private enum CodingKeys: String, CodingKey {
        case name, role, title, runtime, active, direct_chat, local_model, reports_to, can, last_seen, alive_ts, client_seen, alive, client, usage, limit,
             signed_in, chat_ready, placed, turn_ended_after, chat_undelivered, model_account, account_problem, kpis, avatar
    }

    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        name = try data.decode(String.self, forKey: .name)
        role = try data.decode(String.self, forKey: .role)
        // A blank title is none.
        title = try data.decodeIfPresent(String.self, forKey: .title)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        runtime = try data.decode(String.self, forKey: .runtime)
        active = try data.decodeIfPresent(Bool.self, forKey: .active)
        direct_chat = try data.decodeIfPresent(Bool.self, forKey: .direct_chat)
        local_model = try data.decodeIfPresent(Bool.self, forKey: .local_model)
        reports_to = try data.decodeIfPresent(String.self, forKey: .reports_to)
        can = try data.decode([String].self, forKey: .can)
        last_seen = try data.decodeIfPresent(Double.self, forKey: .last_seen)
        alive_ts = try data.decodeIfPresent(Double.self, forKey: .alive_ts)
        client_seen = try data.decodeIfPresent(Double.self, forKey: .client_seen)
        alive = try data.decodeIfPresent(String.self, forKey: .alive)
        client = try data.decodeIfPresent(String.self, forKey: .client)
        limit = try data.decodeIfPresent(RuntimeLimit.self, forKey: .limit)
        signed_in = try data.decodeIfPresent(Bool.self, forKey: .signed_in)
        chat_ready = try data.decodeIfPresent(Bool.self, forKey: .chat_ready)
        placed = try data.decodeIfPresent(Bool.self, forKey: .placed) ?? true
        turn_ended_after = try data.decodeIfPresent(Double.self, forKey: .turn_ended_after)
        chat_undelivered = try data.decodeIfPresent(Bool.self, forKey: .chat_undelivered)
        model_account = (try? data.decodeIfPresent(AgentModelAccount.self, forKey: .model_account)) ?? nil
        account_problem = (try? data.decodeIfPresent(AccountProblem.self, forKey: .account_problem)) ?? nil
        kpis = (try? data.decodeIfPresent(Int.self, forKey: .kpis)) ?? nil
        avatar = (try? data.decodeIfPresent(AgentAvatarParts.self, forKey: .avatar)) ?? nil
        // Bad telemetry must not block chat or hide the rest of the fleet state.
        do {
            let reading = try data.decodeIfPresent(AgentUsage.self, forKey: .usage)
            guard reading?.isValid != false else { throw HubError.invalidResponse }
            usage = reading
            usageError = nil
        } catch {
            usage = nil
            usageError = String(l10n: "The usage reading is invalid. Waiting for a new reading.")
        }
    }

    public func helperIsRecent(serverTime: Double) -> Bool {
        guard let last_seen else { return false }
        return serverTime - last_seen >= -5 && serverTime - last_seen < 60
    }
}

/// An agent's avatar as the hub keeps it (UI-API 1.426): three indices, which FleetMark's `AvatarLook(stored:...)` reads.
public struct AgentAvatarParts: Decodable, Equatable, Sendable {
    public let shape: Int
    public let colour: Int
    public let personality: Int
}

public struct FleetTask: Decodable, Identifiable, Sendable {
    public let goal_id: Int?
    public let trigger_id: Int?
    public let trigger_run: Int?
    /// Owner API 1.10: the task's project, and why its requester chose this agent.
    public let project: String?
    public let why: String?
    public let parent: Int?
    public let id: Int
    public let title: String
    public let details: String
    public let done_when: String
    public let needs: String
    /// The goal in words, "" for none. **A null is none too**: the hub's own tasks for a duty's daily review carried
    /// `goal: null` on 27 October 2026, and the one strict field made every read of the state fail, so the owner saw
    /// "could not read your hub" while the hub answered.
    @TextOrNull public var goal: String
    public let owner: String
    public let requester: String
    /// Its state as the hub writes it. **A null is "" (a state that this app does not know)**: no writer of the hub makes
    /// one, but a block of older tasks can hold such a row (owner API 1.330), and the one strict field made the whole
    /// reading fail, as `goal` did.
    @TextOrNull public var state: String
    public let created: Double
    public let attempt: Int
    public let restarts: Int
    public let nudge_level: Int
    public let stop_sent: Int
    public let follows: Int?
    public let started: Double?
    public let last_activity: Double?
    public let delivered: Double?
    public let checked_at: Double?
    public let missing_since: Double?
    public let last_tool: String?
    public let outcome: String?
    public let what: String?
    public let where_: String?
    public let how: String?
    public let check_note: String?
    public let waiting_on: String?
    public let case_id: String?
    public let accepted: Int?
    public let live_path: String?
    /// The time until which its agent parked the task with a reminder, or nil: it does no work until then, so the
    /// board shows it in Waiting with "Resumes at 10:00". nil on a hub that does not send it, where a parked task still
    /// shows as work.
    public let parked_until: Double?
    /// **Since when an open task is in the state that its mark shows** (owner API 1.237), from the hub's own records: a
    /// hold, a usage limit of its agent, a stall or a lost session since it began, the start of what it waits on, its
    /// park, its creation while it is queued, else its return to work (`stateSince`). nil for a task that ended, and
    /// from an older hub.
    public let since: Double?
    /// **Whether its session works on it now** (hub 1.147): true while a turn of its session runs or a call that it
    /// started in the background is open, false when its last turn ended and nothing of it runs. nil: the hub knows no
    /// turn of its attempt yet, or it is an older hub; the task's state then says it, as before. On the first fleet, on
    /// 13 November 2026, 19 tasks were in state working, 12 of them parked on a reminder, and one had work that ran:
    /// each of their agents moved in the sidebar (the owner: "the agent replied but the sidebar is still animating!").
    public let works: Bool?
    /// **What its running turn does now, in plain words** (hub 1.148), or nil: no turn of it runs, its turn has made no
    /// call yet that says something, or an older hub. The words are the agent's own line of a command ("Read live API
    /// health and public status") or the hub's fixed words for a tool ("Reading its messages"); no model writes them
    /// for the app (the owner, 13 November 2026, to their picture in his sidebar: "Yes, build it").
    public let doing: String?
    public let stalled_since: Double?
    public let stalled_reason: String?
    /// **The owner's own message that this task comes from** (owner feature `asks`, hub 1.182), as that message's
    /// `request_id`, or nil: work that no message of his began (a wake-up, a duty's case, a review), or an older hub. A
    /// follow-up and a subtask have the ask of their task, so every task of one thing that he asked for carries one
    /// value (`HubState.asks`).
    public let ask: String?
    /// **The case of a duty that this task works**, by the case's id, or nil: work of no case, a subtask or a follow-up
    /// of a case's task (which belongs to that case all the same: `HubState.workKey`), or an older reading.
    public let duty_case: Int?
    /// **The task whose job this task joins** (owner feature `jobs`, hub 1.226), by that task's id, or nil: a task that
    /// begins a job, a task that only follows another, or an older hub. An agent names it for a further part of work
    /// that is there already, and the hub writes it for a later part of one step of a plan and for a lead's subtask
    /// (`HubState.jobs`).
    public let job: Int?
    /// On the task that begins a job: the name of the whole job, when its title names only the first step; else nil.
    public let job_name: String?
    /// **What came of the task, in plain words for the owner** (hub 1.226), on one line, or nil: the agent gave none,
    /// the task ended in another way, or an older hub. The hub writes it for a typed result of a session whose Shell
    /// box is off. The card of a job that ended shows it (`Job.result`), and so does the result in the task's card at
    /// rest (`FleetTask.resultAtRest`).
    public let plain: String?
    /// **A person's conversation drives this task's session** (owner feature `steer_files`, owner API 1.231): the
    /// conversation opened it, or a task that it is a part of, also the conversation window's own task. That person
    /// could get what a file of the owner's guidance says, so its guidance box takes no file (the owner's "Yes, build
    /// it" of 19 November 2026 to the pictures). nil from a hub without the feature.
    public let from_conversation: Bool?
    /// **The person of a narrowed pair whose work this task is** (`tasks.scope_person`), or nil: no agent outside that
    /// pair may read it, so no feedback of the owner's names it (`HubState.feedback(onTask:)`).
    public let scope_person: Int?
    /// **The usage-limit hold that keeps this task waiting now** (owner API 1.330, feature `task_limit`), in the shape
    /// of its agent's `limit`, or nil: no such hold keeps it, it ended, or the hub is older. A hold of an agent's screen
    /// route keeps only its screen tasks, and the agent's own `limit` is then nil. Read it through `HubState.limit(of:)`,
    /// which knows whether the hub sends it (`TaskLimit`).
    public let limit: RuntimeLimit?

    public var isTerminal: Bool { ["completed", "failed", "rejected", "canceled"].contains(state) }
    /// Who checks the result, by the name the app gives everywhere: an agent's capitalised ("Accepted by Manager"),
    /// and the owner as "you".
    public var checkStatus: String {
        let who = requester == "owner" ? "you" : requester.agentLabel
        if accepted == 1 { return requester == "owner" ? String(l10n: "Accepted by you") : String(l10n: "Accepted by \(who)") }
        if accepted == 0 { return requester == "owner" ? String(l10n: "Not accepted by you") : String(l10n: "Not accepted by \(who)") }
        return delivered == nil ? String(l10n: "No result yet") : requester == "owner" ? String(l10n: "Waiting for your check") : String(l10n: "Waiting for \(who)'s check")
    }
}

extension FleetTask {
    /// **The task's one state word** (`TaskWords.state`), from the fleet's own state: the owner's hold on it, and whether
    /// a usage limit holds it (`HubState.limit(of:)`).
    public func stateWord(holds: [TaskHold], limited: Bool) -> String {
        TaskWords.words(standing(holds: holds, limited: limited), requester: requester)
    }

    /// **The task's one standing** (`TaskWords.Standing`), which its word and its mark both read.
    public func standing(holds: [TaskHold], limited: Bool) -> TaskWords.Standing {
        let hold = holds.first { $0.task == id && $0.state != "released" }
        return TaskWords.standing(state, accepted: accepted, waitingOn: waiting_on,
                                  stalled: stalled_since != nil || nudge_level > 0, reconnecting: missing_since != nil,
                                  hold: hold.map { TaskWords.Hold(kind: $0.kind, state: $0.state) }, limited: limited)
    }
}

extension FleetTask {
    /// **A task's mark: its symbol, its one state word, whether it needs attention and whether it is work now** — in the
    /// order of its state word (`TaskWords`; fix round 2, review B5), so the search card, the Tasks board, the Needs-you
    /// rows and the thread agree: the owner's hold first; for a task that is over, its result; then its agent's usage
    /// limit (the board's hourglass, never the green of work), a stall, a lost session, a question or a sign-in, what it
    /// waits on, and its own state. A limited task was drawn as green work in the search card while its thread said
    /// "Usage limit", and a result that was not accepted was a muted circle there and a red badge on the board.
    /// `inWork` is true only for a task in work now with nothing that holds it: **a task in state working that its
    /// agent parked until a time (`parked_until`), or whose session's last turn ended with nothing of it running
    /// (`works` false), is no work now** (13 November 2026). It keeps the mark and the word of its state, at rest and
    /// without the green of work, because motion and that green say that something happens now.
    ///
    /// **An outcome that is not known comes before all of it** (`outcomeUnknown`; fix round 3b, item 7): the orange "?"
    /// with "Outcome not known: check it", as the Tasks board and the lane of Needs you draw it, over the owner's hold and
    /// over a result. Those two drew it before they asked for the mark, so T-401 — paused, its outcome not known — was
    /// a grey pause in its agent's panel.
    public func mark(holds: [TaskHold], limited: Bool = false,
                     outcomeUnknown: Bool = false) -> (symbol: String, words: String, attention: Bool, inWork: Bool) {
        if outcomeUnknown { return ("questionmark.circle", String(l10n: "Outcome not known: check it"), true, false) }
        let standing = self.standing(holds: holds, limited: limited)
        let words = TaskWords.words(standing, requester: requester)
        switch standing {
        case .held(let hold):
            return hold.state == "not_confirmed" ? ("exclamationmark.circle", words, true, false) : ("pause.circle", words, false, false)
        case _ where isTerminal:
            // **A task that is over wears the board's result look** (fix round 3, item 21; `tint`): a checked result the
            // filled check, and a result that the board badges red (`failedResult`: Failed, Rejected, Canceled, Not
            // accepted) the filled exclamation, as the phone draws them; one that waits for its check muted. ⌘K drew a
            // muted outline check and an orange "!" beside the board's green check and red badge.
            if standing == .checked { return ("checkmark.circle.fill", words, false, false) }
            if failedResult != nil { return ("exclamationmark.circle.fill", words, state != "canceled", false) }
            return ("circle", words, false, false)
        case .limited: return ("hourglass", words, true, false)
        case .stalled: return ("exclamationmark.circle", words, true, false)
        case .reconnecting: return ("arrow.triangle.2.circlepath", words, true, false)
        case .question: return ("questionmark.circle", words, true, false)
        case .signIn: return ("key", words, true, false)
        // A working or queued task that waits on something is the board's hourglass: "Waiting for Manager", "Waiting on Juno".
        case .waitingOn: return ("hourglass", words, true, false)
        case .working: return ("circle.dotted", words, false, parked_until == nil && works != false)
        case .queued: return ("clock", words, false, false)
        case .checked, .notAccepted, .awaitingCheck, .canceled, .other: return ("circle", words, false, false)
        }
    }

    /// Its mark from the fleet's state: an outcome that is not known, the owner's holds, and whether a usage limit
    /// holds it (`HubState.limit(of:)`).
    public func mark(in state: (any FleetSummary)?) -> (symbol: String, words: String, attention: Bool, inWork: Bool) {
        mark(holds: state?.holds ?? [], limited: state?.limit(of: self) != nil,
             outcomeUnknown: state?.outcomeUnknown(id) == true)
    }

    /// **The colour of a task's mark**, in the mark's own order (fix round 3, item 21): the green of work while it is in
    /// work and nothing holds it; for a task that is over, the board's result look — green for a checked result, red
    /// for one that the board badges red — and nothing of the owner's hold over it; orange for a task that needs someone;
    /// muted for the rest. A state is never violet (D-8).
    public enum MarkTint: Sendable, Equatable { case work, attention, checked, failed, quiet }

    public func tint(holds: [TaskHold], limited: Bool = false, outcomeUnknown: Bool = false) -> MarkTint {
        if outcomeUnknown { return .attention }
        let mark = mark(holds: holds, limited: limited)
        if !holds.contains(where: { $0.task == id && $0.state != "released" }), isTerminal {
            return accepted == 1 && state == "completed" ? .checked : failedResult != nil ? .failed : .quiet
        }
        return mark.inWork ? .work : mark.attention ? .attention : .quiet
    }

    /// Its mark's colour from the fleet's state, as `mark(in:)`.
    public func tint(in state: (any FleetSummary)?) -> MarkTint {
        tint(holds: state?.holds ?? [], limited: state?.limit(of: self) != nil,
             outcomeUnknown: state?.outcomeUnknown(id) == true)
    }
}

extension FleetSummary {
    /// Whether the owner must check if an action of the task `task` took effect: its outcome is not known, and the
    /// task's agent does not check it first (`TaskOutcome.waitsOnOwner`).
    public func outcomeUnknown(_ task: Int) -> Bool {
        guard outcomes?.contains(where: { $0.task == task && $0.state == "unknown" }) == true else { return false }
        return ownerChecks(task, row: self.task(id: task))
    }

    /// The same for the task `row` of this reading, with no search of the tasks.
    public func outcomeUnknown(of row: FleetTask) -> Bool { ownerChecks(row.id, row: row) }

    /// The outcomes that the owner checks (`TaskOutcome.waitsOnOwner`), of every task, each row by its own rule: a hub
    /// that routes the checks (`routesOutcomes`) can give one row of a task to the owner and keep another with an
    /// agent (a pass up of one row), and the iPhone's list reads each row the same way.
    public var ownerOutcomes: [TaskOutcome] {
        let unknown = (outcomes ?? []).filter { $0.state == "unknown" }
        guard !unknown.isEmpty else { return [] }
        let ids = Set(unknown.map(\.task))
        let rows = Dictionary(ids.compactMap { task(id: $0) }.map { ($0.id, $0) }) { first, _ in first }
        let routed = routesOutcomes
        return unknown.filter { outcome in
            let row = rows[outcome.task]
            let shellOff = row.map { agentShellOff($0.owner) } ?? false
            return outcome.waitsOnOwner(holds: holds ?? [], taskEnded: row?.isTerminal, shellOff: shellOff,
                                        routed: routed)
        }
    }

    /// Whether an unknown outcome of the task `task` (its row `row`, nil when the reading has none) waits on the owner.
    private func ownerChecks(_ task: Int, row: FleetTask?) -> Bool {
        let shellOff = row.map { agentShellOff($0.owner) } ?? false
        let routed = routesOutcomes
        return (outcomes ?? []).contains {
            $0.task == task && $0.waitsOnOwner(holds: holds ?? [], taskEnded: row?.isTerminal, shellOff: shellOff,
                                               routed: routed)
        }
    }

    /// Whether this hub gives each unknown outcome its `checker` (owner API 1.324), which then decides alone.
    public var routesOutcomes: Bool { ui_features?.contains(TaskOutcome.routedFeature) == true }
}

/// **One task's state in a few words, the same on every screen of both apps** (T-12; fix round 2 of 29 October 2026). A
/// finished task read "Delivered" in an agent's panel where its thread and Goals said "Checked", and the phone said
/// "Working" for a paused, a limited and a stalled task that the Mac called "Paused", "Usage limit" and "Stalled".
/// One function now gives the word, from the fields both apps read; a name is written as the apps write it,
/// capitalised, and the owner is "you".
public enum TaskWords {
    /// The owner's hold on a task: its kind (`pause` or `stop`) and its state.
    public struct Hold: Equatable, Sendable {
        public let kind: String
        public let state: String
        public init(kind: String, state: String) { self.kind = kind; self.state = state }
    }

    /// The word of a task in work, which the Tasks board leaves out of its card (`ActivityBoard`).
    public static let working = String(l10n: "Working")

    /// **Where a task stands, as one closed value**: the word (`words`) and the mark (`FleetTask.mark`) are two
    /// readings of it, so they never take their facts in two orders. Until 3 December 2026 the mark put a question and
    /// a sign-in before what the task waits on, and the word put them after it: a task that needed a sign-in and waited
    /// on Juno wore the key with the words "Waiting on Juno".
    public enum Standing: Equatable, Sendable {
        /// The owner's hold, not released.
        case held(Hold)
        /// Not over, and its agent's usage limit holds it.
        case limited
        /// Not over, and stalled.
        case stalled
        /// Not over, and its session is lost.
        case reconnecting
        /// Completed, and its result accepted.
        case checked
        /// Completed, and its result not accepted.
        case notAccepted
        /// It asks its requester, or the one that it waits on (`waitingOn`, nil for none), a question.
        case question(waitingOn: String?)
        /// It needs a sign-in.
        case signIn
        /// Not over, and it waits on this (a name, or one of the hub's references).
        case waitingOn(String)
        case working
        case queued
        /// Completed, and its check not done.
        case awaitingCheck
        case canceled
        /// Any other state, as the hub writes it.
        case other(String)
    }

    /// **The one order of a task's facts**: the owner's hold first, then, for a task that is not over, its agent's
    /// usage limit, a stall and a lost session; then a checked result, a question or a sign-in, what the task waits
    /// on, and its own state.
    public static func standing(_ state: String, accepted: Int?, waitingOn: String? = nil, stalled: Bool = false,
                                reconnecting: Bool = false, hold: Hold? = nil, limited: Bool = false) -> Standing {
        if let hold, hold.state != "released" { return .held(hold) }
        let over = ["completed", "failed", "rejected", "canceled"].contains(state)
        let waits = waitingOn.flatMap { $0.isEmpty ? nil : $0 }
        if !over, limited { return .limited }
        if !over, stalled { return .stalled }
        if !over, reconnecting { return .reconnecting }
        if accepted == 1 && state == "completed" { return .checked }
        if accepted == 0 && state == "completed" { return .notAccepted }
        switch state {
        case "input-required": return .question(waitingOn: waits)
        case "auth-required": return .signIn
        default: break
        }
        if !over, let waits { return .waitingOn(waits) }
        switch state {
        case "working": return .working
        case "submitted": return .queued
        case "completed": return .awaitingCheck
        case "canceled": return .canceled
        default: return .other(state)
        }
    }

    /// The words of a standing, for a task of `requester`.
    public static func words(_ standing: Standing, requester: String) -> String {
        switch standing {
        case .held(let hold):
            if hold.state == "requested" { return String(l10n: "Stopping…") }
            if hold.state == "not_confirmed" { return String(l10n: "Stop not confirmed") }
            return hold.kind == "pause" ? String(l10n: "Paused") : String(l10n: "Stopped")
        case .limited: return String(l10n: "Usage limit")
        case .stalled: return String(l10n: "Stalled")
        case .reconnecting: return String(l10n: "Reconnecting")
        case .checked: return String(l10n: "Checked")
        case .notAccepted: return String(l10n: "Not accepted")
        case .question(let waitingOn?): return waiting(on: waitingOn, requester: requester)
        case .question(nil): return waitingFor(requester)
        case .signIn: return String(l10n: "Sign-in needed")
        case .waitingOn(let waitingOn): return waiting(on: waitingOn, requester: requester)
        case .working: return working
        case .queued: return String(l10n: "Queued")
        case .awaitingCheck: return String(l10n: "Awaiting check")
        case .canceled: return String(l10n: "Canceled")
        case .other(let state): return state.prefix(1).uppercased() + state.dropFirst()
        }
    }

    /// The state word: the words of the task's standing (`standing`).
    public static func state(_ state: String, accepted: Int?, requester: String, waitingOn: String? = nil,
                             stalled: Bool = false, reconnecting: Bool = false, hold: Hold? = nil,
                             limited: Bool = false) -> String {
        words(standing(state, accepted: accepted, waitingOn: waitingOn, stalled: stalled, reconnecting: reconnecting,
                       hold: hold, limited: limited), requester: requester)
    }

    /// **Who a task waits for, in three words** (fix round 2): "Waiting for you" when its requester is the owner, else
    /// "Waiting for Manager". It said "Waiting for an answer", which named nobody in four words.
    public static func waitingFor(_ requester: String) -> String {
        requester == "owner" ? String(l10n: "Waiting for you") : String(l10n: "Waiting for \(requester.agentLabel)")
    }

    /// The one a task waits on when it is not its requester: a name ("Juno"). The hub's own reference to a question, a
    /// permission or a conversation ("Q-1", "P-3", "CM-7"), or to its screen, is its requester's to answer: nil.
    public static func waiter(of waitingOn: String) -> String? {
        isReference(waitingOn) ? nil : waitingOn.agentLabel
    }

    /// What a task waits on, in words: "Waiting on Juno", or its requester for one of the hub's references.
    static func waiting(on waitingOn: String, requester: String) -> String {
        waiter(of: waitingOn).map { String(l10n: "Waiting on \($0)") } ?? waitingFor(requester)
    }

    /// The hub's own references are bookkeeping, never words for the owner (B-COPY-21).
    static func isReference(_ waitingOn: String) -> Bool {
        waitingOn == "its screen" || waitingOn.range(of: #"^[A-Z]+-\d+$"#, options: .regularExpression) != nil
    }
}

/// A text field that the hub may also send as null: an empty text then.
@propertyWrapper
public struct TextOrNull: Codable, Equatable, Sendable {
    public var wrappedValue: String
    public init(wrappedValue: String) { self.wrappedValue = wrappedValue }
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        wrappedValue = value.decodeNil() ? "" : try value.decode(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(wrappedValue)
    }
}

public struct ProgressNote: Decodable, Identifiable, Sendable {
    public let id: Int
    public let task: Int
    public let agent: String
    public let ts: Double
    public let text: String
}

/// Owner feature `need_talk` (the owner, 9 November 2026: "Needs You items should be formatted MUCH better so they are
/// shorter and much easier to read"): a short card, Details and options that combine. Its Discuss left the apps on 13
/// November 2026 ("lets use the free-type text input as the general reply too, so we can remove the discuss option
/// completely"): Your answer is his one reply.
public struct NeedLaterReceipt: Decodable, Sendable {
    public let ok: Bool
    public let request_id: String
    public let client: String
    public let need: Int
    public let later_until: Double?
}

/// Owner feature `need_later` (API 1.428; the owner's "Yes, build Later and rename Not now to Skip", 2 December 2026):
/// setting an open Needs-you card aside until a chosen wall-clock time.
public enum NeedLater {
    public static let feature = "need_later"

    public struct Choice: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let until: Double
        public init(id: String, label: String, until: Double) { self.id = id; self.label = label; self.until = until }
    }

    /// The menu presets from `now` in the owner's local calendar: In 1 hour, This evening (18:00, when before 17:30),
    /// Tomorrow morning (09:00), and Monday morning (next Monday 09:00, omitted when tomorrow is already Monday).
    public static func choices(from now: Date = Date(), calendar: Calendar = .current) -> [Choice] {
        var result: [Choice] = []
        let inOneHour = now.addingTimeInterval(3600)
        result.append(Choice(id: "1h", label: String(l10n: "In 1 hour"), until: inOneHour.timeIntervalSince1970))
        if let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now),
           evening.timeIntervalSince(now) >= 30 * 60 {
            result.append(Choice(id: "evening", label: String(l10n: "This evening"), until: evening.timeIntervalSince1970))
        }
        let startToday = calendar.startOfDay(for: now)
        if let tomorrowDay = calendar.date(byAdding: .day, value: 1, to: startToday),
           let tomorrowMorning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrowDay) {
            result.append(Choice(id: "tomorrow", label: String(l10n: "Tomorrow morning"),
                                 until: tomorrowMorning.timeIntervalSince1970))
            // Next Monday at 09:00 (weekday 2 in Gregorian calendar); skip if tomorrow is already Monday
            let tomorrowWeekday = calendar.component(.weekday, from: tomorrowDay)
            if tomorrowWeekday != 2 {
                let daysToMonday = (9 - calendar.component(.weekday, from: startToday)) % 7
                let offset = daysToMonday == 0 ? 7 : daysToMonday
                if let mondayDay = calendar.date(byAdding: .day, value: offset, to: startToday),
                   let mondayMorning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: mondayDay) {
                    result.append(Choice(id: "monday", label: String(l10n: "Monday morning"),
                                         until: mondayMorning.timeIntervalSince1970))
                }
            }
        }
        return result
    }

    /// Short wake-time label for the `"N later"` list row (e.g. "18:00", "Tomorrow 09:00", "Mon 09:00").
    public static func shortTime(_ until: Double, now: Double, calendar: Calendar = .current,
                                 locale: Locale = .current) -> String {
        let target = Date(timeIntervalSince1970: until)
        let ref = Date(timeIntervalSince1970: now)
        let hm = DateFormatter()
        hm.calendar = calendar
        hm.locale = locale
        hm.dateFormat = "HH:mm"
        let clock = hm.string(from: target)
        if calendar.isDate(target, inSameDayAs: ref) { return clock }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: ref)),
           calendar.isDate(target, inSameDayAs: tomorrow) {
            return String(l10n: "Tomorrow \(clock)")
        }
        if until - now < 6 * 86400 {
            let day = DateFormatter()
            day.calendar = calendar
            day.locale = locale
            day.dateFormat = "EEE"
            return "\(day.string(from: target)) \(clock)"
        }
        let date = DateFormatter()
        date.calendar = calendar
        date.locale = locale
        date.setLocalizedDateFormatFromTemplate("dMMM")
        return date.string(from: target)
    }

    /// Badge label for the 5-second Undo capsule (e.g. "Back at 18:00", "Back Tomorrow 09:00").
    public static func backLabel(_ until: Double, now: Double, calendar: Calendar = .current,
                                 locale: Locale = .current) -> String {
        let target = Date(timeIntervalSince1970: until)
        let ref = Date(timeIntervalSince1970: now)
        let words = shortTime(until, now: now, calendar: calendar, locale: locale)
        return calendar.isDate(target, inSameDayAs: ref)
            ? String(l10n: "Back at \(words)")
            : String(l10n: "Back \(words)")
    }
}

public enum NeedTalk {
    public static let feature = "need_talk"
    /// The hub's most for one message of the discussion, for a request that an older app saved (`OwnerCommand.needTalk`).
    public static let most = 2000
    /// The hub's most for a card's why: an item written before the rule may be longer, and keeps its fold.
    public static let why = 240
}

/// One message in the discussion of a Needs-you item, in the answer to a request that an older app saved
/// (`OwnerCommand.needTalk`): `who` is `owner` or the agent that replied.
public struct NeedMessage: Decodable, Equatable, Sendable {
    public let who: String
    public let text: String
    public let ts: Double
    /// His line's hand and its AI's program, as on his messages (`OwnerMessage.hand`, `OwnerHand`); nil on an agent's.
    public var hand: String? = nil
    public var runtime: String? = nil
    public var fromOwner: Bool { who == "owner" }
}

/// One asking agent's own words behind Details (owner feature `need_question_fold`, API 1.427), shown inside a closed
/// fold (`<Agent>'s question`) so the manager's short Details stay readable while the original question stays one click
/// away.
public struct NeedAskedQuestion: Decodable, Equatable, Sendable {
    public let agent: String
    public let text: String
    public init(agent: String, text: String) { self.agent = agent; self.text = text }
}

/// A structured proposal shown above the options on a Needs-you card (owner feature `need_proposal`, API 1.429):
/// - `kind == "draft"` (`hub_exec == true`): hub-executed Gmail send; editable body, white primary option 0.
/// - `kind == "change"` (`hub_exec == false`): read-only diff; neutral grey option rows.
public struct NeedProposal: Decodable, Equatable, Sendable {
    public struct Change: Decodable, Equatable, Sendable {
        public let name: String
        public let old: String
        public let new: String
        public init(name: String, old: String, new: String) { self.name = name; self.old = old; self.new = new }
    }

    public struct Sent: Decodable, Equatable, Sendable {
        public let state: String
        public let gmail_id: String?
        public let thread: String?
        public let account: String?
        public let to: [String]?
        public let edited: Bool?
        public let text: String?
        public let error: String?
    }

    public let kind: String
    public let hub_exec: Bool?
    public let account: String?
    public let to: [String]?
    public let cc: [String]?
    public let bcc: [String]?
    public let reply_to: String?
    public let subject: String?
    public let text: String?
    public let attachments: [String]?
    public let `where`: String?
    public let changes: [Change]?
    public let sent: Sent?

    public var isDraft: Bool { kind == "draft" }
    public var isChange: Bool { kind == "change" }
    /// White primary button ONLY for hub-executed sends (the owner's "Yes, build it (white only for hub-executed sends)").
    public var hubExecSend: Bool { isDraft && hub_exec == true }
}

/// What the first option of an item for access gives at his press (API 1.235): the agent, the level, and each
/// repository as owner/name; or, in `resources`, the one other thing that it gives, as its resource id (`gmail:`,
/// `drive:`, `tool:`, and `secret:<reference>`, a key whose grant this Mac signs before the press:
/// `GrantSigning.cardGive`). Nil from a hub that sends none.
public struct NeedGive: Decodable, Equatable, Sendable {
    public let agent: String
    public let level: String
    public let repos: [String]
    public let resources: [String]?
}

public struct OwnerNeed: Decodable, Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let why: String
    public let todo: String
    public let raised: Double
    public let by: String
    public let answer: String?
    public let answered: Double?
    /// Owner feature `need_options` (API 1.18): the answers the agent offered with its question, in its own
    /// order. nil on a hub without the feature, and empty for a question that is not a choice. They are data and
    /// never markup: the app draws each as a plain label on a button.
    public let options: [String]?
    /// The index in `options` of the option the owner pressed; nil while the item is open, and nil for an answer
    /// the owner typed.
    public let chosen: Int?
    /// Owner feature `conversations` (API 1.17): `question` or `work` for an item that an agent raised inside a
    /// conversation with another person, and nil for every other item.
    public let kind: String?
    /// The conversation the item came from. The owner's answer goes back into that conversation and nowhere else.
    public let conversation: Int?
    /// The number of the agent's question that this item carries to the owner, or nil. A task that waits on that
    /// question ("Q-68" in its `waiting_on`) waits for his answer to this item (`HubState.ownerWaits`).
    public let question: Int?
    /// Owner feature `asks`: the `request_id` of his message whose work waits for his answer to this item, or nil.
    public let ask: String?
    /// Owner feature `secret_requests`: what a `request_secret` item asks for (its `kind` is `secret`), and nil on
    /// every other item. It names a secret and never holds a value.
    public let secret: NeedSecret?
    /// Owner feature `door_calls` (API 1.79): the hash of the door call that the owner's yes lets through once, and
    /// nil on every other item. Its first option is the yes, which the Mac signs (`OwnerStatement.doorCall`).
    public let door_call: String?
    /// The fleet id that a phone's door-call statement names (API 1.81), on an item with a `door_call` only.
    public let door_fleet: String?
    /// Owner feature `door_modes` (API 1.121): the server of a run that the door refused, on the door's card only. Its
    /// second option, Full access on that server, is the server's mode, which the Mac signs (`OwnerStatement.doorMode`).
    public let door_host: String?
    /// API 1.125 (review point 5.6): the script of that run, byte for byte, on a door card that carries it, and nil on
    /// every other item. The card shows it under Script, and the Mac computes the call's hash from it before it signs
    /// Run it once (`DoorCall.checked`).
    public let door_script: String?
    /// API 1.160: the title of the task that asked for the run, on the door's card only, and nil on a card whose
    /// task the hub does not know. The apps show it after the title (`shownTitle`). No signature covers it and
    /// nothing decides by it, because an agent names its task itself; before the Mac signs, it holds these words
    /// to the rule of the card's other words (`DoorCall.checked`: no backtick).
    public let door_task: String?
    /// The item's title as the owner reads it. On the door's card it is `title`, which the Mac signs under, then
    /// the task that asked ("Run one root script on web-1? · Read the logs"): two cards on one server read as two
    /// things (the owner's "Yes, as shown" of 14 November 2026).
    public var shownTitle: String {
        guard let task = door_task, !task.isEmpty else { return title }
        return title + " · " + task
    }
    /// Owner feature `door_setup` (API 1.94): the GitHub account that the item's first option makes a private App in,
    /// with GitHub's manifest flow (`GitHubManifestFlow`), and nil on every other item. The option's words are the
    /// answer, as for any other item.
    public let github_app: String?
    /// Owner feature `recovery_copy` (API 1.95): 1 on an item whose first option, pressed on this Mac, opens the Add
    /// device picture, which his phone scans; nil on every other item.
    public let add_device: Int?
    /// Owner feature `need_talk` (API 1.106): the long part of the item, which the card shows behind Details, or nil.
    public let details: String?
    /// Owner feature `need_question_fold` (API 1.427): each asking agent's own words, shown inside a closed fold inside
    /// Details; nil when none or from a hub before that version. Not in `signsTheSame`, as `recommended`.
    public var asked_questions: [NeedAskedQuestion]? = nil
    /// The asking agents' own words behind Details, empty when none.
    public var askedQuestions: [NeedAskedQuestion] { asked_questions ?? [] }
    /// True when the owner may tick several of the options and send them together; nil or false: he presses one.
    public let multi: Bool?
    /// The indexes of the options he ticked, once he answered an item whose options combine.
    public let chose: [Int]?
    /// Owner feature `need_run` (API 1.197): the one command of a hand step that this Mac runs at his press of Run,
    /// and where it runs (`NeedRun.ownMac`, or a machine of the fleet); nil on every other item. Run stands only where
    /// `NeedRun.command(of:)` says.
    public let run_command: String?
    public let run_on: String?
    /// The lane "Give on a card" (owner feature `need_give`, API 1.235): the grant that the item's first option makes at
    /// his press, and nil on every other item. The hub writes that option's words ("Give <role> <level>"), so the card
    /// draws it as its one main action (`NeedAnswerBox`), and the press is the item's whole step.
    public let give: NeedGive?
    /// API 1.244: true on a team card of the manager (`change_team`, API 1.214), whose options are its yes options and
    /// then No; false on every other item, and nil from a hub before that version.
    public let team: Bool?
    /// Owner feature `need_recommended` (API 1.269): the answer that the agent that raised the item recommends, one of
    /// `options` word for word or, on an item with no options, a line of the agent's own words; nil on an item with
    /// none and from a hub before that version. The card marks its row with a badge (`recommendedRow`). Not in
    /// `signsTheSame`: a new field is nil before the hub's update and a value after it, and a press that waited across
    /// the update would be dropped with no word.
    public let recommended: String?
    /// Owner feature `need_clarify` (API 1.272): true when the card takes his message under it (Needs clarification:
    /// an open item of the manager's that is no conversation's question and no key request), as the hub decides it;
    /// nil from a hub before that version. The card draws its link only then (`clarifies`).
    public let clarify: Bool?
    /// Owner feature `voice_notes`: true when the card takes an answer by voice, as the hub decides it (never a key, a
    /// sign-in, access or money); nil from a hub before it. Not in `signsTheSame`, as `recommended`.
    public let voice: Bool?
    /// His talk with the manager under the card, oldest first: his messages and its replies (`NeedMessage`); nil or
    /// empty for an item with none.
    public let talk: [NeedMessage]?
    /// Owner API 1.274: the id of the item that took this one's place (the manager raised it again with `replaces`, or
    /// a new plan of team changes replaced it), whose answer is the hub's own words; nil on every other item and from a
    /// hub before that version. No page draws a card for it (`drawn`). Not in `signsTheSame`, as `recommended`.
    public let replaced_by: Int?
    /// Who ended the item (`needs.answered_by`, in `/ui/state` since the hub sent it): nil for the owner's own answer,
    /// and a name for an end that the owner did not write, as the hub's close ("Fleet": "Closed by the hub: …"), an
    /// agent's ("Withdrawn by …", "Replaced by …") or a conversation's deputy ("P-<id> <name>"). nil from a hub before
    /// it, as for his own answer. Not in `signsTheSame`, as `recommended`.
    public var answered_by: String? = nil
    /// Teams design 4, D12: on an item of kind `join`, the person whose device asks (`{"person": name}`), from which the
    /// app writes the item's words in the device's language (`NeedJoinWords`), or a-join-wire.md v19's form of it; nil
    /// on every other item and from a hub before it. Each of its fields is read softly (`NeedJoin`), so a `join` of
    /// another shape never stops the read of the state. Not in `signsTheSame`, as `recommended`.
    public var join: NeedJoin? = nil
    /// Owner feature `need_marks` (API 1.280): where a team card's plan stands after his yes ("making", "made" or
    /// "not_made"), and with "not_made" the hub's one or two sentences for him; nil on every other item and from a hub
    /// before that version. The card's mark reads them (`answeredMark`). Not in `signsTheSame`, as `recommended`: they
    /// are no words of the card.
    public let team_state: String?
    public let team_reason: String?
    /// Owner feature `need_marks`: the task that his answer lets go on (a question's, a door card's or a take-over's),
    /// or nil; the hub writes it with the item, and it never changes. Not in `signsTheSame`.
    public let task: Int?
    /// Owner feature `need_pictures` (API 1.285): one picture for each option, in the order of `options`, or nil for an
    /// item with none and from a hub before that version. All or none: the hub gives nil when the bytes of one picture
    /// are gone. An app draws them only on a hub that names the feature, and only when there are as many as `options`.
    /// The answer does not change: a press of an option's words sends its index. Not in `signsTheSame`, as
    /// `recommended`.
    public var pictures: [MessageAttachment]? = nil
    /// Owner feature `need_steps` (owner API 1.404; the owner's "B: steps" of 28 November 2026): the two or three
    /// questions of one job that the card asks one after the other (`NeedQuestion`), the first one's question its title
    /// and its options and recommended the item's own; nil for an item with none and from a hub before that version.
    /// The card draws them from these two alone (`questions`). Not in `signsTheSame`, as `recommended`.
    public var steps: [NeedQuestion]? = nil
    /// The index of the option that he pressed at each question, one for each question pressed, once he answered an
    /// item with steps; nil while it is open, for his words at the first question and for an item with none. `chosen`
    /// is the first of them.
    public var steps_chosen: [Int]? = nil
    /// Owner feature `need_proposal` (API 1.429): draft email (hub-executed) or read-only change diff shown above the
    /// options; nil when none or from a hub before that version. Not in `signsTheSame`.
    public var proposal: NeedProposal? = nil
    /// **The options that only Founderizer on a Mac or a PC can press, by their index in `choices`** (the lane "Give on
    /// the iPhone": the owner's "Line to the Mac" of 19 November 2026 to the phone's picture, and his "Yes, add it" of
    /// the same day for the door's card). The hub refuses them from a phone: Give, the first option of an item that
    /// carries its grant, and each yes of a team card, every option but its last, because there the card shows what
    /// they change; and Full access, the second of the door card's three fixed answers ("Run it once", "Full access on
    /// <server>", "No"), because only the owner key on the Mac signs a server's mode. Empty on every other item.
    public var optionsOnlyOnAComputer: [Int] {
        switch onlyOnAComputer {
        case .give, .giveKey: return [0]
        case .teamYes: return Array(0..<(choices.count - 1))
        case .fullAccess: return [1]
        case nil: return []
        }
    }

    /// Which options of the item only a Mac or a PC presses (`optionsOnlyOnAComputer`), so that the phone's line names
    /// them by the first word of the hub's own answers.
    public enum OnlyOnAComputer: Sendable, Equatable {
        /// Give, which a Mac or a PC presses.
        case give
        /// Give of a key that stays the owner's, whose grant only the owner key on the Mac signs at the press
        /// (`GrantSigning.cardGive`): the hub takes no other press of it.
        case giveKey
        /// The yes options of a team card, each starting with "Yes:", which a Mac or a PC presses.
        case teamYes
        /// Full access on the door card's server, which only the owner key on the Mac signs.
        case fullAccess
    }

    /// What only a Mac or a PC presses on this item, or nil for an item whose every option a phone presses.
    public var onlyOnAComputer: OnlyOnAComputer? {
        guard choices.count >= 2 else { return nil }
        if team == true { return .teamYes }
        if let host = door_host, !host.isEmpty { return .fullAccess }
        guard let give else { return nil }
        return give.resources?.first?.hasPrefix("secret:") == true ? .giveKey : .give
    }

    /// **The first option starts a step that only the Mac starts** (rows 19 and 21 of the owner's list of 22 November
    /// 2026): it makes a GitHub App (`github_app`), whose two pages of GitHub the Mac opens, or it opens the Add device
    /// picture (`add_device`). The hub takes it from a phone too, so a phone's press answered the item, closed it and
    /// started nothing. Until the phone starts these steps itself (the owner, 22 November 2026: "we need to enable it
    /// so everything can be done on the phone!"), the phone draws that row and takes no press of it.
    /// An option that only a Mac or a PC presses is drawn as the line to the computer already, so the first option
    /// counts here only when it is not one of them (`optionsOnlyOnAComputer`): a door card's Full access, its second
    /// option, used to hide that its first option opens a GitHub App on the Mac.
    public var firstOptionStartsOnTheMac: Bool {
        choices.count >= 2 && !optionsOnlyOnAComputer.contains(0) && (!(github_app ?? "").isEmpty || add_device == 1)
    }

    /// One row of the options that the iPhone draws (`NeedOptions`).
    public enum PhoneRow: Hashable, Sendable {
        /// An option to press, by its index in `choices`, which its press sends: the hub reads a press by it.
        case option(Int)
        /// The one line to the Mac, in the place of options that only a Mac or a PC presses, by the index of the first
        /// of them, so that each row stays one of its own.
        case onTheComputer(Int)
        /// An option that the phone draws and takes no press of (`firstOptionStartsOnTheMac`), by its index.
        case unavailable(Int)
    }

    /// The iPhone's rows of the item's options, in their order: each option that a phone presses, and one line in the
    /// place of each run of options that only a Mac or a PC presses (`optionsOnlyOnAComputer`).
    public var phoneRows: [PhoneRow] {
        let computer = Set(optionsOnlyOnAComputer)
        var rows: [PhoneRow] = []
        for index in choices.indices {
            if index == 0, firstOptionStartsOnTheMac {
                rows.append(.unavailable(index))
            } else if !computer.contains(index) {
                rows.append(.option(index))
            } else if !computer.contains(index - 1) {
                rows.append(.onTheComputer(index))
            }
        }
        return rows
    }
    /// Owner feature `need_later` (API 1.428): future Unix time until which the owner set this open card aside; nil
    /// while active or answered, and from hubs before that version. Not in `signsTheSame`.
    public var later_until: Double? = nil
    /// Once he pressed Run: the command's exit status and the end of its output, which the hub masked; nil after an
    /// answer in words.
    public let run_status: Int?
    public let run_output: String?
    /// **Where the item stands, as one closed value**: open, answered in words or by a press (`answer`), or ended with
    /// a time and no answer that this reading carries. `isOpen` reads it, so an item that has either half of an end is
    /// never open.
    public enum Standing: Equatable, Sendable {
        case open
        case answered(String)
        case ended
    }

    public var standing: Standing {
        if let answer { return .answered(answer) }
        return answered == nil ? .open : .ended
    }

    public var isOpen: Bool { standing == .open }
    /// True while this open card is set aside for later (`later_until` is set and in the future relative to `now`, or
    /// non-nil when `now` is omitted because the hub already clears expired `later_until` values in `need_view`).
    public func isLater(at now: Double? = nil) -> Bool {
        guard isOpen, let until = later_until else { return false }
        return now.map { until > $0 } ?? true
    }
    /// Open and active now (not set aside for later).
    public func isActiveOpen(at now: Double? = nil) -> Bool { isOpen && !isLater(at: now) }
    /// The same card to sign, byte for byte: its words, its answers, its door call, server and script, and what its
    /// first option starts on this Mac (a GitHub App, the Add device picture). A press
    /// that waited for the store is dropped when the item changed under it (review of 12 November 2026: the Mac
    /// signed the script that a later read brought, not the one that he pressed on). **And what a press of it means**:
    /// its kind and the key it asks for (a key's form in place of words), the conversation that its answer goes back
    /// to, whether it is a team card (whose yes options only a computer presses) and whether its options combine. A
    /// team card and options that combine are read as `true` or not, so a hub's update that writes `false` where an
    /// older one wrote nothing drops no press.
    public func signsTheSame(as other: OwnerNeed) -> Bool {
        func same(_ a: String?, _ b: String?) -> Bool { (a == nil) == (b == nil) && (a ?? "").utf8.elementsEqual((b ?? "").utf8) }
        return id == other.id && same(title, other.title) && same(why, other.why) && same(todo, other.todo)
            && same(details, other.details) && same(door_call, other.door_call) && same(door_host, other.door_host)
            && same(door_script, other.door_script) && same(door_task, other.door_task)
            && same(github_app, other.github_app) && same(run_command, other.run_command) && same(run_on, other.run_on)
            && add_device == other.add_device && give == other.give && (options ?? []).count == (other.options ?? []).count
            && zip(options ?? [], other.options ?? []).allSatisfy { same($0, $1) }
            && same(kind, other.kind) && secret == other.secret && conversation == other.conversation
            && (team == true) == (other.team == true) && (multi == true) == (other.multi == true)
    }
    /// The options combine: he ticks any of them and sends them together (`NeedRequestCard`).
    public var combines: Bool { multi == true && choices.count >= 2 }

    /// An item that asks for a key or a login. It takes no answer in words: the hub refuses one, because a key typed
    /// into an answer is in the agent's conversation before anything can mask it. Its secure form answers it.
    public var asksForSecret: Bool { kind == "secret" }

    /// Owner feature `need_takeover` (API 1.217): an item whose agent asks for one step on its own screen that only a
    /// person can do. Its title is that step, and its card has Take over, which opens the agent's screen in Screen
    /// Sharing. He answers it in words or with a quick reply, as any item.
    public var asksForTakeover: Bool { kind == "takeover" }

    /// **The task of the item stands on the front of its card, under the reason** (the owner, 15 November 2026:
    /// "manager tasks need to be super specific ... the task itself need to be very clear"): the words that an agent
    /// wrote as what he does (`todo`), which stood behind Details. Not the hub's own sentence of a secret request or
    /// of a conversation's item, which says where the answer goes. **And not an item with a door call**, the door's
    /// card of a run among them: his yes there signs a call by its hash, and he runs nothing, so no command of the
    /// agent's own words stands on the front of that card with a copy icon, as if it were the call.
    /// **Nor an item that carries its grant** (`give`): Give is its step, and the hub's sentence about that press says
    /// nothing that the button does not.
    public var taskInFront: Bool { kind == nil && door_call == nil && give == nil }

    /// An answer that goes into a conversation carries no file: the window a person talks to can open none, so the
    /// hub refuses one. Such a request therefore offers no file at all, rather than taking one and being refused. A
    /// secret request takes no answer of words or files.
    public var takesFiles: Bool { conversation == nil && !asksForSecret }

    /// The options this item offers, as they came. How many there may be and how long each one may be are the
    /// hub's to decide: it refuses a list or a label that is too long, and the app draws each on its own row, which
    /// wraps. So there is no second limit here and no truncation — a limit of the app's own would quietly drop an
    /// answer that the hub accepted. What the app still refuses is what is not one answer to press: fewer than two
    /// (one option is not a choice), a label that is empty, one with a control character in it, and two that say
    /// the same thing. An item that offers none leaves the app's own quick replies in their place. **One option is a
    /// choice on an item with one picture for it** (owner feature `need_pictures`, API 1.285): one design to approve,
    /// whose no is his own words.
    public var choices: [String] {
        let given = (options ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard given.count >= (pictures?.count == given.count ? 1 : 2),
              given.allSatisfy({ !$0.isEmpty && $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 } }),
              Set(given.map { $0.lowercased() }).count == given.count else { return [] }
        return given
    }
}

public struct FleetPermission: Decodable, Identifiable, Sendable {
    public let id: Int
    public let task: Int
    public let agent: String
    public let tool: String
    public let input: String
    public let key: String
    public let created: Double
    public let decision: String?
    public let reason: String?
    public let decided: Double?
    public let by: String?
}

public struct OwnerMessage: Decodable, Identifiable, Sendable, Equatable {
    public let request_id: String
    public let recipient: String?
    public let replaces_request_id: String?
    public var chatRecipient: String { recipient ?? "manager" }
    public let kind: String
    public let need_id: Int?
    public let text: String
    public let event_id: Int
    public let created: Double
    public let read_at: Double?
    /// Owner feature `edit_in_place`: when the owner last changed these words where they stand, or nil. The chat
    /// shows one bubble either way; what he first said is in the hub's own record.
    public let edited: Double?
    public let client: String
    /// Owner feature `chat_apps`: the chat app that the owner sent this message from; nil from this app.
    public let origin: MessageOrigin?
    /// Owner feature `attachments`: the files that went with this message, in the order the owner picked them.
    public let attachments: [MessageAttachment]?
    public var attachmentIDs: [Int] { (attachments ?? []).map(\.id) }
    /// Owner feature `asks`: the name of what he asked for in this message, as his list shows it, or nil for a message
    /// that no task names. The first task of the message writes it, once.
    public let asked: String?
    /// Owner feature `ask_follow_ups` (UI-API.md 1.360): the request id of the first message of the earlier ask that
    /// this message goes on with, or nil. The message and its tasks are on that ask's card (`HubState.askFirsts`).
    public let ask: String?
    /// **What the message is about** (owner feature `message_about`, API 1.279): the task or the job of the card that he
    /// wrote it on, with its title as the hub gives it; nil for a message about nothing. Never strict: a shape that
    /// this app does not read is none, and nothing else of the reading is lost.
    public let about: MessageAbout?
    /// **His @ tags in these words** (owner feature `agent_tags`, API 1.288): the list that the hub stored, from the
    /// app's own reading or from the hub's; nil from a hub before it.
    public let mentions: MessageMentions?
    /// **The skills of this message** (owner feature `message_skills`; `MessageSkills`): a skill that he gave the
    /// agent with it, with the name that the hub stored, and a skill that he asked it to use; nil from a hub before it
    /// and for his message on its way, whose gift comes with the hub's copy, as its files do.
    public var skills: MessageSkills? = nil
    /// **The hand that sent it** (owner feature `message_hands`, `OwnerHand`): `app`, `device`, `chat`, `connected`,
    /// `tool` (an AI session through the owner tools) or `other`; nil on a row from before owner API 1.289, from a hub
    /// before the feature, and for his message on its way from this Mac.
    public var hand: String? = nil
    /// The program of the AI session that sent it (`OwnerHand.Runtime`), when the hand is `tool` and the hub knows it.
    public var runtime: String? = nil
    public var id: String { request_id }
}

/// **The tags of one message of his, as the hub gives them** (`messages[].mentions`): each entry with its agent, its
/// start and its length in Unicode scalars. Never strict: an entry of another shape is none, a value that is no list is
/// an empty list, and the message and the rest of the reading stay. An entry whose agent left the team stays: the chat
/// draws plain words for an agent that it does not know.
public struct MessageMentions: Decodable, Equatable, Sendable {
    public let tags: [AgentTags.Mention]

    public init(_ tags: [AgentTags.Mention]) { self.tags = tags }

    public init(from decoder: Decoder) throws {
        tags = ((try? decoder.singleValueContainer().decode([Entry].self)) ?? []).compactMap(\.mention)
    }

    private struct Entry: Decodable {
        let mention: AgentTags.Mention?
        init(from decoder: Decoder) throws { mention = try? AgentTags.Mention(from: decoder) }
    }
}

/// **One ask of his list "Asked by me"** (`HubState.owner_asks`, owner feature `ask_follow_ups`, UI-API.md 1.360), as
/// the hub builds it: his first message of it, the request ids of its messages in the order he wrote them (the first
/// one, then each follow-up: `tasks[].ask` names one of them), the newest answer to one of them, whether a task of it
/// is open, and when it moved last. **Never strict**: a row of another shape decodes as one that is not valid
/// (`isValid`), which the reading leaves out, and the rest of the reading stays.
public struct OwnerAsk: Decodable, Identifiable, Sendable, Equatable {
    /// The newest answer to a message of it: the start of the agent's report, on one line, when, and from which agent.
    public struct Answer: Decodable, Sendable, Equatable {
        public let text: String
        public let at: Double
        public let agent: String?

        public init(text: String, at: Double, agent: String?) { self.text = text; self.at = at; self.agent = agent }
    }

    /// The request id of its first message.
    public let id: String
    public let event_id: Int
    /// The agent that he asked: the first message's recipient.
    public let agent: String
    /// Its name, which an agent gave it.
    public let name: String
    /// When he wrote its first message.
    public let created: Double
    /// The request ids of its messages, its first one first.
    public let messages: [String]
    public let answer: Answer?
    /// A task of it is open.
    public let open: Bool
    /// When it moved last: a message of it, its newest answer, or (for one with an open task) its first message.
    public let moved: Double
    /// The row had the shape that this app reads.
    public let isValid: Bool

    private enum CodingKeys: String, CodingKey { case id, event_id, agent, name, created, messages, answer, open, moved }

    public init(from decoder: Decoder) throws {
        let row = try? decoder.container(keyedBy: CodingKeys.self)
        let id = (try? row?.decode(String.self, forKey: .id)) ?? ""
        self.id = id
        event_id = (try? row?.decode(Int.self, forKey: .event_id)) ?? 0
        agent = (try? row?.decode(String.self, forKey: .agent)) ?? ""
        name = ((try? row?.decode(String.self, forKey: .name)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let created = (try? row?.decode(Double.self, forKey: .created)) ?? .nan
        self.created = created
        // Its first message stands first, whatever the list says, and once.
        let listed = (try? row?.decode([String].self, forKey: .messages)) ?? []
        messages = [id] + listed.filter { $0.caseInsensitiveCompare(id) != .orderedSame }
        answer = (try? row?.decodeIfPresent(Answer.self, forKey: .answer)) ?? nil
        open = (try? row?.decode(Bool.self, forKey: .open)) ?? false
        moved = (try? row?.decode(Double.self, forKey: .moved)) ?? created
        isValid = row != nil && !id.isEmpty && !agent.isEmpty && !name.isEmpty && created.isFinite && moved.isFinite
            && answer?.at.isFinite != false
    }

    /// A row of the list, for a test of the rules that read it.
    public init(id: String, agent: String, name: String, created: Double, messages: [String] = [], answer: Answer? = nil,
                open: Bool = false, moved: Double? = nil, event_id: Int = 0) {
        self.id = id
        self.event_id = event_id
        self.agent = agent
        self.name = name
        self.created = created
        self.messages = [id] + messages.filter { $0.caseInsensitiveCompare(id) != .orderedSame }
        self.answer = answer
        self.open = open
        self.moved = moved ?? max(created, answer?.at ?? 0)
        isValid = !id.isEmpty && !agent.isEmpty && !name.isEmpty
    }
}

public struct ManagerReport: Decodable, Identifiable, Sendable, Equatable {
    public let agent: String?
    public let in_reply_to: String?
    public var chatAgent: String { agent ?? "manager" }
    public let id: Int
    public let text: String
    public let about: String
    public let created: Double
    /// Owner feature `chat_apps`: the newest outbound message of a reply to a chat-app message.
    public let delivery: ReportDelivery?
    /// Chat apps round 2: the agent wrote this to the owner first (`message_owner`); it answers no message.
    public let pushed: HubFlag?
    public var isPushed: Bool { pushed?.value == true }
    /// CHAT-APPS.md 20: the files that the agent sent with these words. A hub from before that round sends none.
    public let attachments: [MessageAttachment]?
    /// **The owner's message whose turn this report took** (owner API 1.190), when it names none: the Fleet Manager's
    /// reply to a message written in the app, a worker's sentence before its task. It is no link (never `in_reply_to`),
    /// and only the row of what he asked for stands under it (`ChatAskPlaces`). A hub from before it sends none.
    public let turn: String?
    /// **The parts of a line that says a grant** (owner API 1.236): the Mac's chat shows a run of such lines as one
    /// card (`ChatGrantPlaces`). Nil for every other report, for a grant line whose agent was removed since (the hub
    /// has no record of that grant any more), and from a hub before it: such a line stays a line.
    public let grant: ReportGrant?
}

/// What one line of a grant says, in parts (`ManagerReport.grant`; owner API 1.236): the agent that got it, by the name
/// that it has now; the resource, by its id and in the owner's words; and the level, with the line's own words for it
/// ("write and deploy"). The hub gives them from its own record of the grant, so each one is there; the level and its
/// words are optional here only so that a hub that sent none would not stop the reading.
public struct ReportGrant: Decodable, Equatable, Sendable {
    public let agent: String
    public let resource: String
    public let kind: String?
    /// What kind of thing the resource is, in the line's own words ("Gmail", "MCP server"), or nil.
    public let word: String?
    public let title: String
    public let level: String?
    public let words: String?
}

public struct SendReceipt: Decodable, Sendable {
    public let recipient: String?
    public let replaces_request_id: String?
    /// Owner feature `attachments`: the files that this message carries. A hub without the feature names none, so a
    /// request with files is never taken as confirmed by it.
    public let attachments: [Int]?
    public let ok: Bool
    public let request_id: String
    public let event_id: Int
    public let created: Double
    public let read_at: Double?
    public let replayed: Bool
    public let client: String
    /// Owner feature `edit_in_place`: true when the hub changed the message itself instead of writing a correction
    /// under it. Then `event_id` and `created` are that message's, and `message_request_id` is its own id; for
    /// every other message they are this request's. A hub without the feature says neither.
    public let edited: Bool?
    public let message_request_id: String?

    public func matches(_ request: PendingRequest) -> Bool {
        ok && request_id.caseInsensitiveCompare(request.requestID.uuidString) == .orderedSame && client == request.client
            && (request.needID != nil || (recipient ?? "manager") == (request.recipient ?? "manager"))
            && replaces_request_id == request.replacesRequestID
            // The same files: the hub's replay of a request lists them by number, the request in its chips' order.
            && (attachments ?? []).sorted() == request.attachments.sorted()
    }
}

public struct SecretReference: Decodable, Identifiable, Sendable {
    public let id: Int
    public let label: String
}
