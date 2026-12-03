import Foundation

/// **What FleetCore's rules of tasks, requests and asks read of a fleet, on the Mac and on the iPhone alike** (R25).
/// The Mac reads the whole window of `GET /ui/state` (`HubState`); the phone reads `GET /ui/mobile` and each chat on
/// its own page (`MobileState`). Each one gives these parts, and the rules read nothing else: the mark of a task and
/// its colour (`FleetTask.mark(in:)`, `tint(in:)`), the mark of an answered card (`OwnerNeed.answeredMark`), what waits
/// for the owner (`ownerWaits`, `ownerTasks`, `needsYouCount`, `outcomeUnknown`), the columns of the board and what he
/// asked for (`asks`, `ChatAskRow`). So both apps say the same of one task, one card and one ask, from one rule, and
/// the phone makes no copy of the Mac's reading to ask it (the iPhone's `askReading` and `markReading` of before).
public protocol FleetSummary {
    /// The hub's time of this reading.
    var time: Double { get }
    /// The hub's generation.
    var db: String { get }
    /// The hub's feature names, which a rule reads where the hub's answer depends on them; nil: a rule reads none.
    var ui_features: [String]? { get }
    var tasks: [FleetTask] { get }
    /// The task with this number, or nil: the Mac's reading finds it without its whole history (`HubState.task(id:)`).
    func task(id: Int) -> FleetTask?
    var needs: [OwnerNeed] { get }
    var messages: [OwnerMessage] { get }
    var holds: [TaskHold]? { get }
    var outcomes: [TaskOutcome]? { get }
    /// His list "Asked by me" (owner feature `ask_follow_ups`); nil where the reading has none.
    var owner_asks: [OwnerAsk]? { get }
    /// The first message of the ask that each message goes on with (`askFirsts(of:asks:)`), by request id.
    var askFirsts: [String: String] { get }
    /// The usage limit of the agent `name`'s own route, or nil (`TaskLimit`).
    func agentLimit(_ name: String) -> RuntimeLimit?
    /// The usage limit of each agent that one holds, by name.
    var agentLimits: [String: RuntimeLimit] { get }
    /// The Tools boxes of the agent `name` leave its Shell box off, so it checks no unknown outcome itself
    /// (`TaskOutcome.shellOff`); false for an agent that the reading does not hold.
    func agentShellOff(_ name: String) -> Bool
}

extension FleetSummary {
    public func task(id: Int) -> FleetTask? { tasks.first { $0.id == id } }
    /// Worked out at each use; the Mac's reading keeps its own once for each reading (`HubState.askFirsts`).
    public var askFirsts: [String: String] { Self.askFirsts(of: messages, asks: owner_asks) }
}

extension HubState: FleetSummary {
    public func agentLimit(_ name: String) -> RuntimeLimit? { agents.first { $0.name == name }?.limit }

    public var agentLimits: [String: RuntimeLimit] {
        Dictionary(agents.compactMap { agent in agent.limit.map { (agent.name, $0) } }) { first, _ in first }
    }

    public func agentShellOff(_ name: String) -> Bool {
        agents.first { $0.name == name }.map { TaskOutcome.shellOff(role: $0.role, can: $0.can) } ?? false
    }
}

/// One agent as the rules read it: its name, its role, its Tools boxes (`can`, which decides who checks an unknown
/// outcome) and the usage limit of its own route.
public struct SummaryAgent: Sendable {
    public let name: String
    public let role: String
    public let can: [String]?
    public let limit: RuntimeLimit?

    public init(name: String, role: String, can: [String]?, limit: RuntimeLimit?) {
        self.name = name
        self.role = role
        self.can = can
        self.limit = limit
    }

    public init(_ agent: FleetAgent) { self.init(name: agent.name, role: agent.role, can: agent.can, limit: agent.limit) }
}

/// **The iPhone's reading, as the rules read it** (`FleetSummary`): the task heads, the requests, the holds, the
/// outcomes and the agents of `GET /ui/mobile`, and the messages of the chats that the phone read. What the phone does
/// not read is empty: his list "Asked by me" is the Mac's alone.
public struct MobileState: FleetSummary, Sendable {
    public let time: Double
    public let db: String
    public let ui_features: [String]?
    public let agents: [SummaryAgent]
    public let tasks: [FleetTask]
    public let needs: [OwnerNeed]
    public let messages: [OwnerMessage]
    public let holds: [TaskHold]?
    public let outcomes: [TaskOutcome]?

    public init(time: Double, db: String, features: [String]?, agents: [SummaryAgent], tasks: [FleetTask],
                needs: [OwnerNeed], messages: [OwnerMessage], holds: [TaskHold]?, outcomes: [TaskOutcome]?) {
        self.time = time
        self.db = db
        ui_features = features
        self.agents = agents
        self.tasks = tasks
        self.needs = needs
        self.messages = messages
        self.holds = holds
        self.outcomes = outcomes
    }

    public var owner_asks: [OwnerAsk]? { nil }

    public func agentLimit(_ name: String) -> RuntimeLimit? { agents.first { $0.name == name }?.limit }

    public var agentLimits: [String: RuntimeLimit] {
        Dictionary(agents.compactMap { agent in agent.limit.map { (agent.name, $0) } }) { first, _ in first }
    }

    public func agentShellOff(_ name: String) -> Bool {
        agents.first { $0.name == name }.map { TaskOutcome.shellOff(role: $0.role, can: $0.can) } ?? false
    }
}
