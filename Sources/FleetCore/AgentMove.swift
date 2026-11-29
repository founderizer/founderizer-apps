import Foundation

/// **Where an agent can move** (F1 of the owner's feedback of 22 November 2026, pieces P7 and P8; his words: "moving an
/// agent to an existing server should be a one-click action, regardless of whether the server is empty but on the fleet
/// already, or it hold any other agent or even the hub"): the hub's read `GET /ui/team/agents/<agent>/move` (owner
/// feature `agent_move_targets`), which the menu of the Server row of the agent's Runs on lists (his "The Server row
/// becomes a menu, as the AI provider row", and his "Yes, as drawn" to its picture).
public struct MoveTargets: Decodable, Sendable, Equatable {
    /// The hub has this read.
    public static let feature = "agent_move_targets"
    /// The move takes the owner's confirmation `share_hub` for the own server of a hub that takes no agents (his "Yes,
    /// with that one confirmation").
    public static let shareFeature = "agent_move_share_hub"

    public let db: String
    public let agent: String
    /// The server where the agent runs now; nil for an agent that has no server yet.
    public let server: String?
    public let servers: [Target]
    /// **Its move that waits** (F1 P3, a move that waits, which no hub has yet): nil from a hub without it, and then
    /// the Server row shows no line and the menu no clock.
    public let waiting: Waiting?
    /// **Why the menu offers no move of this agent yet** (`logins`, `manager_vault`): a move would drop its signed logins
    /// or the Fleet Manager's vault, which no piece carries to the new server yet (F1 P5). nil from a hub before it.
    public let stays: [String]?

    /// The Server row is a menu of moves for this agent: nothing that a move would drop with no word.
    public var offersMoves: Bool { (stays ?? []).isEmpty }

    /// One server of the fleet, and whether the agent can go there.
    public struct Target: Decodable, Sendable, Equatable {
        public let name: String
        /// "mac" or "linux"; nil while the hub does not know it.
        public let kind: String?
        /// The hub's own server.
        public let hub: Bool
        /// How many agents run there now.
        public let agents: Int
        /// A move there can run now or after a wait (`waits`). The hub runs the checks of the move itself.
        public let to: Bool
        /// The codes of what stops a move there.
        public let why: [String]
        /// What a move there waits for: "service", "job", "turn", "signin" (an open sign-in, which the move refuses
        /// until F1 P3).
        public let waits: [String]
        /// A move there needs the owner's confirmation first: the hub's own server of a hub that takes no agents.
        public let share_hub: Bool?

        public var isMac: Bool { kind == "mac" }
        /// The hub's own server has no server service yet: this Mac's root step there comes before the move.
        public var needsService: Bool { hub && waits.contains("service") }
    }

    /// The move of the agent that waits: the server it goes to, and what it waits for, the first first.
    public struct Waiting: Decodable, Sendable, Equatable {
        public let server: String
        public let waits: [String]
    }
}

/// **The menu of the Server row** (picture 1 of F1, "Yes, as drawn"): the servers that can take the agent, each with its
/// mark and its name, "Hub" beside the hub's own server, the check mark on the server where the agent runs; then New
/// server, and under a line, Open of the agent's server. A server that cannot take the agent is not in the menu.
public enum MoveMenu {
    public struct Row: Equatable, Sendable {
        public let server: String
        public let mac: Bool
        public let hub: Bool
        /// The agent runs there: the row's check mark.
        public let here: Bool
        /// Its move that waits goes there: the row's clock mark (picture 2b).
        public let waitsHere: Bool
        /// A press asks the owner's confirmation first (picture 3).
        public let confirms: Bool
        /// This Mac's root step on the hub's own server comes before the move.
        public let service: Bool

        public init(server: String, mac: Bool, hub: Bool, here: Bool, waitsHere: Bool, confirms: Bool, service: Bool) {
            self.server = server; self.mac = mac; self.hub = hub; self.here = here; self.waitsHere = waitsHere
            self.confirms = confirms; self.service = service
        }
    }

    /// **F1 P8 is held** (the reads of the areas "Vault, keys and access" and "Door and security" of 23 November 2026):
    /// no row of the hub's own server that asks the owner's confirmation (picture 3) or this Mac's root step there,
    /// whatever a hub says, so that no press reaches the card (`HubMoveCard`) or root's step (`HubShareModel.move`).
    /// The hub gives such a server as `hub_machine` while P8 is held there too. P8's piece sets this to false.
    public static let hubMoveHeld = true

    /// **The rows, in the picture's order**: the agent's own server first, then each server that can take it (`to`), in
    /// the hub's order, with the hub's own server last. `held`: P8 is held (`hubMoveHeld`).
    public static func rows(_ targets: MoveTargets, held: Bool = hubMoveHeld) -> [Row] {
        let waiting = targets.waiting?.server
        func row(_ target: MoveTargets.Target) -> Row {
            Row(server: target.name, mac: target.isMac, hub: target.hub, here: target.name == targets.server,
                waitsHere: target.name == waiting && target.name != targets.server,
                confirms: target.share_hub == true && target.name != targets.server,
                service: target.needsService && target.name != targets.server)
        }
        let own = targets.servers.first { $0.name == targets.server }.map(row)
            ?? targets.server.map { Row(server: $0, mac: false, hub: false, here: true, waitsHere: false, confirms: false,
                                        service: false) }
        let others = targets.servers.filter { $0.to && $0.name != targets.server }
            .filter { !held || !($0.hub && ($0.share_hub == true || $0.needsService)) }
        return (own.map { [$0] } ?? []) + (others.filter { !$0.hub } + others.filter(\.hub)).map(row)
    }

    /// What one press on a row of the menu does: nothing on the agent's own server (a press there ends a move that
    /// waits, once the hub keeps such moves: F1 P3), the confirmation of picture 3 first, this Mac's root step on the
    /// hub's own server first, or the move at once.
    public enum Press: Equatable, Sendable { case nothing, confirm, rootStepFirst, move }

    public static func press(_ row: Row?) -> Press {
        guard let row, !row.here else { return .nothing }
        if row.confirms { return .confirm }
        return row.service ? .rootStepFirst : .move
    }

    /// The codes of a row's `why` that the first reading of a server's new service ends.
    static let endedByAReading: Set<String> = ["no_reading", "offline"]

    /// **After this Mac's root step on the hub's own server, whether the move goes now**, by that server's row of the
    /// hub's read: yes when the server takes the agent and waits for no service; no while it waits for the new
    /// service's first reading; and yes when a reason stays that no reading ends, or the server is not in the read,
    /// so that the hub's refusal of the move says why in its own words.
    public static func sendsAfterRootStep(_ row: MoveTargets.Target?) -> Bool {
        guard let row else { return true }
        if row.to { return !row.needsService }
        return !Set(row.why).isSubset(of: endedByAReading)
    }

    /// **A refusal of a move to `server` has ended** (its orange line goes): the read says that the agent runs there now,
    /// or that the server takes it now with nothing to wait for. A refusal for a reason that stays keeps its line.
    public static func refusalEnded(server: String, in targets: MoveTargets) -> Bool {
        if targets.server == server { return true }
        guard let row = targets.servers.first(where: { $0.name == server }) else { return false }
        return row.to && row.waits.isEmpty
    }

    /// **The muted line of the Server row while a move waits** (picture 2a, "Yes, as drawn"), by the first thing that
    /// it waits for; nil while none waits, and from a hub that does not say it.
    public static func line(_ targets: MoveTargets?) -> String? {
        guard let waiting = targets?.waiting else { return nil }
        let server = waiting.server
        switch waiting.waits.first {
        case "turn": return String(l10n: "Moves to \(server) when its turn ends")
        case "job": return String(l10n: "Moves to \(server) when \(server) is free")
        case "reading": return String(l10n: "Moves to \(server) when \(server) answers")
        default: return String(l10n: "Moves to \(server) when \(server) is ready")
        }
    }
}

/// **The root route to the hub's server, tried before the word** (the validator's read of 23 November 2026): the
/// bridge across the key change and kit-clone, the first parts of root's step (`OneServerRemote.program`), which are
/// safe to run again and change nothing that the step does not change. A Mac that cannot run root's step there then
/// writes no word that only another Mac can follow.
public enum OneServerProbe {
    public static func program(in kit: String = CentralVaultRemote.rootKit) -> String {
        CentralVaultRemote.bridge(in: kit) + "; python3 \(kit)/hubsetup.py kit-clone"
    }
}

/// The answer of a move with the owner's confirmation `share_hub` onto the hub's own server that has no server service
/// yet (owner feature `agent_move_share_hub`): the hub wrote that its own server takes agents, and the agent did not
/// move. This Mac's root step on that server comes next, then the same move again.
public struct HubShareReceipt: Decodable, Sendable {
    public let ok: Bool
    public let request_id: String
    public let agent: String
    public let server: String
    public let hub_shared: Bool
    public let root_step: Bool
    public let revision: String
    public let sha256: String
}

/// What a move from the Server menu gave: the move, or, after the owner's confirmation for the hub's own server that
/// has no server service yet, only the word, with root's step still to do.
public enum MenuMove: Sendable {
    case moved(AgentMoveReceipt)
    case rootStep(HubShareReceipt)
}

extension HubClient {
    /// `POST /ui/team/agents/<agent>/move` from the Server menu of Runs on (F1 P7 and P8): the agent onto another server
    /// of the fleet, against the team.json that the app read. It keeps its AI provider, so the command names none.
    /// `shareHub`: the owner's confirmation for the own server of a hub that takes no agents (`share_hub`); the hub
    /// then writes that its own server takes agents, and moves the agent in the same commit when that server has its
    /// server service, else it gives the word alone, and root's step is this Mac's.
    public func moveAgent(hub: URL, database: String, client: String, requestID: UUID = UUID(), agent: String,
                          sha256: String, server: String, shareHub: Bool) async throws -> MenuMove {
        guard agent.range(of: AgentPlacement.namePattern, options: .regularExpression) != nil,
              server.range(of: Servers.machinePattern, options: .regularExpression) != nil,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { throw HubError.invalidResponse }
        var fields: [String: Any] = ["base_sha256": sha256, "server": server]
        if shareHub { fields["share_hub"] = true }
        let data = try await ownerCommand("ui/team/agents/\(agent)/move", hub: hub, database: database, client: client,
                                          requestID: requestID, fields: fields)
        let id = requestID.uuidString.lowercased()
        if let receipt = try? JSONDecoder().decode(AgentMoveReceipt.self, from: data) {
            guard receipt.ok, receipt.request_id.lowercased() == id, receipt.agent == agent, receipt.server == server,
                  receipt.job > 0 else { throw HubError.invalidResponse }
            return .moved(receipt)
        }
        let word = try JSONDecoder().decode(HubShareReceipt.self, from: data)
        guard shareHub, word.ok, word.request_id.lowercased() == id, word.agent == agent, word.server == server,
              word.hub_shared, word.root_step else { throw HubError.invalidResponse }
        return .rootStep(word)
    }
}
