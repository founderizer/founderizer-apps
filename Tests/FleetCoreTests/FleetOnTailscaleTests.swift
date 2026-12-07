import Foundation
import Testing
@testable import FleetCore

/// What a first run reads off this Mac's own Tailscale: the network's devices, a free worker-N name, and the fleet
/// that already runs on it.
struct FleetOnTailscaleTests {
    static let status = """
    {"BackendState": "Running",
     "Self": {"DNSName": "sams-macbook.tail1234.ts.net.", "TailscaleIPs": ["100.101.100.180", "fd7a:115c:a1e0::1"]},
     "Peer": {
       "a": {"DNSName": "worker-1.tail1234.ts.net.", "TailscaleIPs": ["100.96.100.130"], "Online": false},
       "b": {"DNSName": "worker-2.tail1234.ts.net.", "HostName": "Worker-9", "TailscaleIPs": ["fd7a:115c:a1e0::2", "100.96.10.20"], "Online": true},
       "c": {"DNSName": "iphone.tail1234.ts.net.", "TailscaleIPs": ["100.101.100.90"], "Online": true},
       "d": {"DNSName": "", "TailscaleIPs": ["100.64.0.9"], "Online": true}
     }}
    """

    @Test func theDevicesAreReadByTheirNameInTailscale() {
        let devices = FleetOnTailscale.devices(in: Self.status)
        #expect(devices.map(\.name) == ["iphone", "worker-1", "worker-2"])
        #expect(devices.first { $0.name == "worker-2" }?.address == "100.96.10.20")
        // The name that a device gave Tailscale, in lower case, and none where the answer has none.
        #expect(devices.map(\.host) == ["", "", "worker-9"])
        #expect(FleetOnTailscale.ownName(in: Self.status) == "sams-macbook")
        #expect(FleetOnTailscale.devices(in: "not json").isEmpty)
        // A warning that Tailscale gives on the same output, before its answer, is no answer of its own
        // (`statusObject`): a client and a service of two versions say so at each command.
        #expect(FleetOnTailscale.devices(in: Self.warning + Self.status) == devices)
        #expect(FleetOnTailscale.statusObject(in: Self.warning + Self.status)?["BackendState"] as? String == "Running")
        #expect(FleetOnTailscale.statusObject(in: "a warning {with braces}\n{\"BackendState\": \"Running\"}")?.count == 1)
        #expect(FleetOnTailscale.statusObject(in: "no {json} here") == nil && FleetOnTailscale.statusObject(in: nil) == nil)
    }

    /// The line that a `tailscale` whose version is not its service's prints before each answer.
    static let warning = "Warning: client version \"1.90.1\" != tailscaled server version \"1.88.3\"\n"

    @Test func onlyAnAnswerThatSaysWhatTheNetworkIsNowGivesItsDevices() {
        func answer(state: String = "Running", online: String = "true") -> String {
            """
            {"BackendState": "\(state)", "Self": {"DNSName": "sams-macbook.tail1234.ts.net.", "Online": \(online)},
             "Peer": {"a": {"DNSName": "worker-1.tail1234.ts.net.", "HostName": "worker-1", "TailscaleIPs": ["100.64.0.9"], "Online": true}}}
            """
        }
        #expect(FleetOnTailscale.live(in: answer())?.map(\.name) == ["worker-1"])
        // A warning line can stand before the answer.
        #expect(FleetOnTailscale.live(in: "Warning: client version != tailscaled server version\n" + answer())?.count == 1)
        // A Tailscale that is stopped or signed out, and a Mac that is cut off: its devices are an old list.
        #expect(FleetOnTailscale.live(in: answer(state: "Stopped")) == nil)
        #expect(FleetOnTailscale.live(in: answer(state: "NeedsLogin")) == nil)
        #expect(FleetOnTailscale.live(in: answer(online: "false")) == nil)
        // No answer, and one that cannot be read. The fixture of this file says nothing of this Mac being online.
        #expect(FleetOnTailscale.live(in: nil) == nil)
        #expect(FleetOnTailscale.live(in: "not json") == nil)
        #expect(FleetOnTailscale.live(in: Self.status) == nil)
    }

    @Test func aNewServerGetsTheFirstWorkerNameThatNoDeviceHas() {
        #expect(FleetOnTailscale.freeName(in: Self.status) == "worker-3")
        #expect(FleetOnTailscale.freeName(in: Self.status, also: ["worker-3"]) == "worker-4")
        #expect(FleetOnTailscale.freeName(in: "{}") == "worker-1")
        // A device is called by the name that it gave Tailscale too: a second worker-3 is worker-3-1 in Tailscale, and
        // still worker-3 itself, so a new server of that name would be a third.
        let second = Self.status.replacingOccurrences(of: "\"HostName\": \"Worker-9\"", with: "\"HostName\": \"worker-3\"")
        #expect(FleetOnTailscale.freeName(in: second) == "worker-4")
        #expect(FleetOnTailscale.freeName(in: Self.warning + Self.status) == "worker-3")
        // **Only a reading of the network now names a server** (`live`), also after a warning line: "not known" is never
        // "free". No answer, an empty one, one that cannot be read and a Tailscale that is stopped name none.
        let live = #"{"BackendState": "Running", "Self": {"DNSName": "sams-macbook.tail1234.ts.net.", "Online": true}, "#
            + #""Peer": {"a": {"DNSName": "worker-1.tail1234.ts.net.", "TailscaleIPs": ["100.96.100.130"], "Online": false}}}"#
        let named = FleetOnTailscale.freeName(live: "Warning: client version != tailscaled server version\n" + live)
        #expect(named?.name == "worker-2" && named?.before == ["100.96.100.130"])
        // A device that Tailscale calls worker-1-1 and that gave worker-1 keeps worker-1 taken: Contabo's new key for a
        // late server takes a device of that host name as the server that joined, and the new one would never join.
        let renamed = #"{"Peer": {"a": {"DNSName": "worker-1-1.tail1234.ts.net.", "HostName": "Worker-1", "#
            + #""TailscaleIPs": ["100.96.100.131"], "Online": true}}}"#
        #expect(FleetOnTailscale.freeName(in: renamed) == "worker-2")
        for none: String? in [nil, "", "{}", live.replacingOccurrences(of: "Running", with: "Stopped")] {
            #expect(FleetOnTailscale.freeName(live: none) == nil, "\(String(describing: none))")
        }
    }

    @Test func onlineDevicesAreAskedFirst() {
        let asked = FleetOnTailscale.candidates(in: Self.status).map(\.absoluteString)
        #expect(asked.count == 3)
        #expect(asked.last == "http://100.96.100.130:8765")
    }

    #if os(macOS)
    @Test func theFleetThatAnswersIsFoundAndNoAnswerFindsNone() async {
        let found = await FleetOnTailscale.findHub(json: Self.status) { $0.host == "100.96.10.20" }
        #expect(found?.absoluteString == "http://100.96.10.20:8765")
        let none = await FleetOnTailscale.findHub(json: Self.status) { _ in false }
        #expect(none == nil)
        let offNetwork = await FleetOnTailscale.findHub(json: "{}") { _ in true }
        #expect(offNetwork == nil)
    }
    #endif
}
