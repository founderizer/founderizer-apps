import Foundation
import Testing
@testable import FleetCore

/// The Server menu of an agent's Runs on (F1 of the owner's feedback of 22 November 2026, pieces P7 and P8, and his "Yes,
/// as drawn" to its pictures): the hub's read of where an agent can move, the menu's rows from it, the muted line of a
/// move that waits, and the move's command with and without the owner's confirmation for the hub's own server. P8 is
/// held (`MoveMenu.hubMoveHeld`): its tests read the rows with `held: false`. Example data only.
struct AgentMoveTests {
    /// A read as `GET /ui/team/agents/<agent>/move` gives it: nova on nova-box, a server with other agents, an empty one,
    /// a Mac with an agent and a door caller's server that cannot take it, and the hub's own server of a hub that takes
    /// no agents, with its confirmation and a wait for its service. `waiting`: the agent's move that waits, a field
    /// that no hub gives yet (F1 P3).
    private static func read(waiting: String? = nil) throws -> MoveTargets {
        func row(_ name: String, kind: String = "linux", hub: Bool = false, agents: Int = 0, to: Bool, why: [String] = [],
                 waits: [String] = [], share: Bool = false) -> String {
            #"{"name":"\#(name)","kind":"\#(kind)","hub":\#(hub),"agents":\#(agents),"to":\#(to),"#
                + #""why":\#(why),"waits":\#(waits),"share_hub":\#(share)}"#
        }
        let rows = [row("main-box", hub: true, to: true, waits: ["service"], share: true),
                    row("nova-box", agents: 1, to: false, why: ["runs_here"]),
                    row("lead-box", agents: 2, to: true, waits: ["turn"]),
                    row("studio-mac", kind: "mac", agents: 1, to: false, why: ["one_per_mac"]),
                    row("spare-1", to: true),
                    row("ops-box", agents: 1, to: false, why: ["door_caller"])]
        let more = waiting.map { #","waiting":\#($0)"# } ?? ""
        let json = #"{"db":"db","time":1000,"agent":"nova","server":"nova-box","servers":[\#(rows.joined(separator: ","))]\#(more)}"#
        return try JSONDecoder().decode(MoveTargets.self, from: Data(json.utf8))
    }

    /// **The menu holds exactly the servers that can take the agent** (picture 1): its own server first with the check
    /// mark, then each server with `to`, in the hub's order, the hub's own server last. A Mac with an agent and a door
    /// caller's server are not in it. With P8 on, the hub's own server of a hub that takes no agents asks for the
    /// confirmation, and the step there comes first. With no `waiting` no row has the clock.
    @Test func theMenuHoldsTheAgentsServerAndEachServerThatTakesIt() throws {
        let rows = MoveMenu.rows(try Self.read(), held: false)
        #expect(rows.map(\.server) == ["nova-box", "lead-box", "spare-1", "main-box"])
        #expect(rows.map(\.here) == [true, false, false, false])
        #expect(rows.map(\.hub) == [false, false, false, true])
        #expect(rows.map(\.confirms) == [false, false, false, true])
        #expect(rows.map(\.service) == [false, false, false, true])
        let clocks = rows.filter { $0.waitsHere }
        #expect(clocks.isEmpty)
        #expect(try Self.read().waiting == nil)
        // a Mac that can take it has a Mac's mark
        let mac = try JSONDecoder().decode(MoveTargets.self, from: Data(
            #"{"db":"db","time":1,"agent":"nova","server":"nova-box","servers":[{"name":"mini","kind":"mac","hub":false,"agents":0,"to":true,"why":[],"waits":[]}]}"#.utf8))
        #expect(MoveMenu.rows(mac).map { [$0.server: $0.mac] } == [["nova-box": false], ["mini": true]])
    }

    /// **One press on a row** (`MoveMenu.press`): nothing on the agent's own server; with P8 on, the confirmation of
    /// picture 3 for the hub's own server of a hub that takes no agents, and this Mac's root step first for the hub's
    /// own server that has no service yet; the move at once for every other server.
    @Test func aPressAsksTheConfirmationRunsTheStepOrMoves() throws {
        let rows = MoveMenu.rows(try Self.read(), held: false)
        func press(_ server: String) -> MoveMenu.Press { MoveMenu.press(rows.first { $0.server == server }) }
        #expect([press("nova-box"), press("lead-box"), press("spare-1"), press("main-box"), press("nowhere")]
                == [.nothing, .move, .move, .confirm, .nothing])
        let unserviced = MoveMenu.Row(server: "main-box", mac: false, hub: true, here: false, waitsHere: false,
                                      confirms: false, service: true)
        #expect(MoveMenu.press(unserviced) == .rootStepFirst)
    }

    /// **While F1 P8 is held, no row of the hub's own server asks the confirmation or runs root's step** (the reads of
    /// the areas "Vault, keys and access" and "Door and security", 23 November 2026), whatever a hub says: no press
    /// reaches the card of picture 3 or this Mac's root step there. The hub's own server of a hub that takes agents,
    /// with its service, is a server as any other.
    @Test func whileP8IsHeldNoRowOfTheHubsServerAsksOrRunsRootsStep() throws {
        #expect(MoveMenu.hubMoveHeld)
        func read(share: Bool, waits: [String]) throws -> MoveTargets {
            try JSONDecoder().decode(MoveTargets.self, from: Data(
                #"{"db":"db","time":1,"agent":"nova","server":"nova-box","servers":[{"name":"main-box","kind":"linux","hub":true,"agents":1,"to":true,"why":[],"waits":\#(waits),"share_hub":\#(share)}]}"#.utf8))
        }
        let asking: [(share: Bool, waits: [String])] = [(true, ["service"]), (true, []), (false, ["service"])]
        for (share, waits) in asking {
            let rows = MoveMenu.rows(try read(share: share, waits: waits))
            #expect(rows.map(\.server) == ["nova-box"])
            #expect(rows.allSatisfy { MoveMenu.press($0) == .nothing })
        }
        let plain = MoveMenu.rows(try read(share: false, waits: []))
        #expect(plain.map(\.server) == ["nova-box", "main-box"])
        #expect(plain.map { MoveMenu.press($0) } == [.nothing, .move])
    }

    /// **After the root step, the move goes when the server takes the agent, or when a reason stays that no reading
    /// ends** (its refusal then says why); it waits while the server's new service has sent no reading.
    @Test func afterTheRootStepTheMoveWaitsOnlyForTheNewServicesReading() throws {
        func row(to: Bool, why: [String] = [], waits: [String] = []) throws -> MoveTargets.Target {
            try JSONDecoder().decode(MoveTargets.Target.self, from: Data(
                #"{"name":"main-box","kind":"linux","hub":true,"agents":1,"to":\#(to),"why":\#(why),"waits":\#(waits)}"#.utf8))
        }
        #expect(MoveMenu.sendsAfterRootStep(try row(to: true)))
        #expect(MoveMenu.sendsAfterRootStep(try row(to: true, waits: ["turn"])))
        #expect(!MoveMenu.sendsAfterRootStep(try row(to: true, waits: ["service"])))
        #expect(!MoveMenu.sendsAfterRootStep(try row(to: false, why: ["no_reading"])))
        #expect(!MoveMenu.sendsAfterRootStep(try row(to: false, why: ["offline"])))
        #expect(MoveMenu.sendsAfterRootStep(try row(to: false, why: ["offline", "door_caller"])))
        #expect(MoveMenu.sendsAfterRootStep(nil))
    }

    /// **An agent that a move would leave without its logins gets no menu** (`stays`, the validator's M4: F1 P5 is not
    /// built): its signed logins or the Fleet Manager's vault. A hub before the field says nothing of it.
    @Test func anAgentWhoseLoginsAMoveWouldDropGetsNoMenu() throws {
        func read(_ stays: String) throws -> MoveTargets {
            try JSONDecoder().decode(MoveTargets.self, from: Data(
                #"{"db":"db","time":1,"agent":"nova","server":"nova-box","servers":[]\#(stays)}"#.utf8))
        }
        let before = try read(""), none = try read(#","stays":[]"#)
        let logins = try read(#","stays":["logins"]"#), vault = try read(#","stays":["manager_vault"]"#)
        #expect([before.offersMoves, none.offersMoves, logins.offersMoves, vault.offersMoves] == [true, true, false, false])
    }

    /// **The orange line of a refused move goes once its cause has passed** (UI-PATTERNS.md: only while it is wrong):
    /// the server takes the agent now with nothing to wait for, or the agent runs there. A turn that still runs, and a
    /// reason that stays, keep it.
    @Test func aRefusalEndsWhenTheServerTakesTheAgentNow() throws {
        let read = try Self.read()
        #expect(MoveMenu.refusalEnded(server: "spare-1", in: read))
        #expect(!MoveMenu.refusalEnded(server: "lead-box", in: read))      // its turn still runs
        #expect(!MoveMenu.refusalEnded(server: "ops-box", in: read))       // a door caller there
        #expect(!MoveMenu.refusalEnded(server: "nowhere", in: read))
        #expect(MoveMenu.refusalEnded(server: "nova-box", in: read))       // it runs there
    }

    /// **While a move waits** (pictures 2a and 2b, once the hub gives `waiting`): the clock on the server that it goes to,
    /// never on the agent's own, and the muted line by the first thing that it waits for. With no such field, no line.
    @Test func aMoveThatWaitsHasItsClockAndItsLine() throws {
        let waiting = try Self.read(waiting: #"{"server":"spare-1","waits":["turn","job"]}"#)
        #expect(MoveMenu.rows(waiting).filter(\.waitsHere).map(\.server) == ["spare-1"])
        #expect(MoveMenu.line(waiting) == "Moves to spare-1 when its turn ends")
        for (reason, words) in [("job", "Moves to spare-1 when spare-1 is free"),
                                ("reading", "Moves to spare-1 when spare-1 answers"),
                                ("service", "Moves to spare-1 when spare-1 is ready"),
                                ("cleanup", "Moves to spare-1 when spare-1 is ready")] {
            #expect(MoveMenu.line(try Self.read(waiting: #"{"server":"spare-1","waits":["\#(reason)"]}"#)) == words)
        }
        #expect(MoveMenu.line(try Self.read()) == nil)
        #expect(MoveMenu.line(nil) == nil)
    }

    /// The read goes to the agent's own address with the hub's generation, and a read of another agent or generation is
    /// not taken.
    @Test func theReadIsOfThisAgentOnThisHub() async throws {
        let hub = try OneAnswer(status: "200 OK") { _ in
            #"{"db":"db","time":1,"agent":"nova","server":"nova-box","servers":[]}"#
        }
        let read = try await HubClient().moveTargets(hub: URL(string: "http://127.0.0.1:\(hub.port)")!, database: "db",
                                                     agent: "nova")
        #expect(read.server == "nova-box" && read.servers.isEmpty)
        #expect(hub.received.starts(with: Data("GET /ui/team/agents/nova/move?db=db HTTP/1.1\r\n".utf8)))
        let other = try OneAnswer(status: "200 OK") { _ in
            #"{"db":"db","time":1,"agent":"juno","server":"nova-box","servers":[]}"#
        }
        await #expect(throws: HubError.self) {
            try await HubClient().moveTargets(hub: URL(string: "http://127.0.0.1:\(other.port)")!, database: "db",
                                              agent: "nova")
        }
    }

    /// **One press sends one move**, with no provider (the agent keeps its own), and `share_hub` only with the owner's
    /// confirmation (picture 3). The answer with no move and root's step to do is taken only after that confirmation.
    @Test func thePressSendsTheMoveAndTheConfirmationOnlyWhenHeGaveIt() async throws {
        let base = String(repeating: "a", count: 64), id = UUID()
        let moved = try OneAnswer(status: "200 OK") { _ in
            #"{"ok":true,"request_id":"\#(id.uuidString.lowercased())","agent":"nova","server":"spare-1","was":"nova-box","#
                + #""runtime":"claude","job":7,"revision":"r","sha256":"s"}"#
        }
        let plain = try await HubClient().moveAgent(hub: URL(string: "http://127.0.0.1:\(moved.port)")!, database: "db",
                                                    client: "test", requestID: id, agent: "nova", sha256: base,
                                                    server: "spare-1", shareHub: false)
        guard case .moved(let receipt) = plain else { Issue.record("no move: \(plain)"); return }
        #expect(receipt.job == 7)
        let body = try #require(try JSONSerialization.jsonObject(with: OneAnswer.body(of: moved.received)) as? [String: Any])
        #expect(Set(body.keys) == ["base_sha256", "server", "db", "request_id"])
        func word() throws -> OneAnswer {
            try OneAnswer(status: "200 OK") { _ in
                #"{"ok":true,"request_id":"\#(id.uuidString.lowercased())","agent":"nova","server":"main-box","#
                    + #""was":"nova-box","runtime":"claude","hub_shared":true,"root_step":true,"revision":"r","sha256":"s"}"#
            }
        }
        let shared = try word()
        let answer = try await HubClient().moveAgent(hub: URL(string: "http://127.0.0.1:\(shared.port)")!, database: "db",
                                                     client: "test", requestID: id, agent: "nova", sha256: base,
                                                     server: "main-box", shareHub: true)
        guard case .rootStep = answer else { Issue.record("no word: \(answer)"); return }
        let sent = try #require(try JSONSerialization.jsonObject(with: OneAnswer.body(of: shared.received)) as? [String: Any])
        #expect(sent["share_hub"] as? Bool == true)
        let unasked = try word()
        await #expect(throws: HubError.self) {
            try await HubClient().moveAgent(hub: URL(string: "http://127.0.0.1:\(unasked.port)")!, database: "db",
                                            client: "test", requestID: id, agent: "nova", sha256: base,
                                            server: "main-box", shareHub: false)
        }
    }
}
