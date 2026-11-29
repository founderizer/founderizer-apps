import FleetCore
import Testing
@testable import Founderizer

/// **The Server menu of Runs on, as drawn** (F1 of the owner's feedback of 22 November 2026, his "Yes, as drawn" to
/// pictures 1 and 2b): the servers with their marks, "Hub" beside the hub's own server, the clock on the server where a
/// move waits to go, then New server, then, under a line, Open of the agent's own server. A list of options and no
/// window. Example data only.
@MainActor struct ServerMenuOptionsTests {
    private static func row(_ server: String, mac: Bool = false, hub: Bool = false, here: Bool = false,
                            waits: Bool = false) -> MoveMenu.Row {
        MoveMenu.Row(server: server, mac: mac, hub: hub, here: here, waitsHere: waits, confirms: false, service: false)
    }

    @Test func theMenuIsTheServersThenNewServerThenOpenUnderALine() {
        let rows = [Self.row("nova-box", here: true), Self.row("lead-box"), Self.row("spare-1", waits: true),
                    Self.row("mini", mac: true), Self.row("main-box", hub: true)]
        let options = AgentSetupView.serverOptions(rows, own: "nova-box")
        #expect(options.map(\.title) == ["nova-box", "lead-box", "spare-1", "mini", "main-box", "New server",
                                         "Open nova-box"])
        #expect(options.map(\.value) == [.server("nova-box"), .server("lead-box"), .server("spare-1"), .server("mini"),
                                         .server("main-box"), .newServer, .open("nova-box")])
        #expect(options.map(\.detail) == [nil, nil, nil, nil, "Hub", nil, nil])
        #expect(options.map(\.trailing) == [nil, nil, "clock", nil, nil, nil, nil])
        #expect(options.map(\.section) == [nil, nil, nil, nil, nil, nil, " "])
        let marks = options.map { option -> String? in if case .symbol(let name) = option.mark { name } else { nil } }
        #expect(marks == ["server.rack", "server.rack", "server.rack", "desktopcomputer", "server.rack", "plus",
                          "arrow.up.forward.square"])
    }
}
