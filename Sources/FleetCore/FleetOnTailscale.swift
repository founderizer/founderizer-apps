import Foundation

/// **What a first run reads off this Mac's own Tailscale** (the onboarding the owner approved on 4 November 2026): the
/// devices of the network, so that a fleet that already runs on it is found with no address typed ("I already have
/// one" goes), and so that a server the app makes gets a name that no device has yet, in the owner's own form,
/// worker-1, worker-2 (the owner, 30 October 2026: "rename them to worker-1, worker-2 and so on, except mac
/// studios/minis").
public enum FleetOnTailscale {
    /// One other device of the network: its name in Tailscale (the first label of its MagicDNS name), its first
    /// private IPv4 address, and whether Tailscale sees it online.
    public struct Device: Equatable, Sendable {
        public let name: String
        public let address: String
        public let online: Bool
        /// The name that the device itself gave Tailscale (`HostName`), in lower case, or empty when the answer has
        /// none. A server that the app made gave the name that it has at its provider, and it keeps that one while
        /// its name in Tailscale is another: Tailscale calls a second worker-1 "worker-1-1".
        public let host: String

        init(name: String, address: String, online: Bool, host: String = "") {
            self.name = name; self.address = address; self.online = online; self.host = host
        }
    }

    /// **The object of an answer of `tailscale status --json`**, or nil. The answer is read whole, else from a line that
    /// starts with `{`, else from its first `{`: this Mac's shell gives a command's warnings on the same output
    /// (`LocalShell`), and a line such as "Warning: client version ... != tailscaled server version ..." can stand
    /// before the JSON.
    public static func statusObject(in output: String?) -> [String: Any]? {
        guard let output else { return nil }
        func object(_ text: Substring) -> [String: Any]? {
            (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
        if let whole = object(output[...]) { return whole }
        var starts = output.indices.filter { output[$0] == "{" && ($0 == output.startIndex || output[output.index(before: $0)].isNewline) }
        if let first = output.firstIndex(of: "{"), !starts.contains(first) { starts.append(first) }
        return starts.lazy.compactMap { object(output[$0...]) }.first
    }

    /// The other devices in `tailscale status --json`, by name. A device with no private IPv4 address is left out.
    public static func devices(in json: String) -> [Device] {
        guard let object = statusObject(in: json) else { return [] }
        let peers = (object["Peer"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
        return peers.compactMap { node -> Device? in
            let full = ((node["DNSName"] as? String) ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard let name = full.split(separator: ".").first.map(String.init), !name.isEmpty,
                  let address = ((node["TailscaleIPs"] as? [String]) ?? []).first(where: ClaimCode.isPrivateAddress)
            else { return nil }
            return Device(name: name, address: address, online: node["Online"] as? Bool ?? false,
                          host: ((node["HostName"] as? String) ?? "").lowercased())
        }
        .sorted { $0.name < $1.name }
    }

    /// **The devices of an answer that says what the network is now**, or nil. The answer is read from its first `{`,
    /// because a warning line can stand before it; Tailscale runs; and this Mac is online in its network. A Tailscale
    /// that is stopped, signed out or cut off gives an old list of devices, and an answer that cannot be read gives
    /// none: neither says where a server stands (`FleetKnown`).
    public static func live(in output: String?) -> [Device]? {
        guard let output, let brace = output.firstIndex(of: "{") else { return nil }
        let json = String(output[brace...])
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["BackendState"] as? String == "Running",
              (object["Self"] as? [String: Any])?["Online"] as? Bool == true else { return nil }
        return devices(in: json)
    }

    /// The name of this Mac itself in the same answer, so it is never a server's name. It reads the answer whole, as
    /// `tailscale-requests.json` says for the PC too: a warning before it reads as no name here.
    public static func ownName(in json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let own = object["Self"] as? [String: Any] else { return nil }
        return name(of: own)
    }

    /// A node's name in Tailscale: the first label of its MagicDNS name, in lower case.
    static func name(of node: [String: Any]) -> String? {
        let full = ((node["DNSName"] as? String) ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return full.split(separator: ".").first.map(String.init)
    }

    /// The first worker-N that no device of the network is called or gave as its own host name, and that `also` does
    /// not hold: Tailscale would give a second worker-1 the name worker-1-1, and the fleet takes its servers' names
    /// from Tailscale. A device is called by its name in Tailscale and by the name that it gave Tailscale itself
    /// (`Device.host`, its first label): the second worker-1 is worker-1-1 in Tailscale and still worker-1 itself, and
    /// a new worker-1 would be a third. So a device that Tailscale calls worker-1-1 and that gave worker-1 keeps
    /// worker-1 taken: Contabo's new key (`FleetCloudModel.rekey`) takes a device of that host name as the server that
    /// joined, and the join wait (`CloudServers.joined`) takes a new device of that host name too.
    public static func freeName(in json: String, also taken: [String] = []) -> String {
        let found = devices(in: json)
        let own = statusObject(in: json).flatMap { ($0["Self"] as? [String: Any]).flatMap(name(of:)) }
        let hosts = found.compactMap { $0.host.split(separator: ".").first.map(String.init) }
        let names = Set(found.map(\.name) + hosts + [own].compactMap { $0 } + taken.map { $0.lowercased() })
        return (1...(names.count + 1)).lazy.map { "worker-\($0)" }.first { !names.contains($0) } ?? "worker-\(names.count + 1)"
    }

    /// **A new server's name from a reading of the network now** (`live`), with the address of each device of that
    /// reading, or nil when there is no such reading. A Tailscale that does not answer, whose read was cut off, that is
    /// stopped or that is still starting shows no device, and "not known" is never "free": the new server would get the
    /// name of a device that is there, Tailscale would call it worker-1-1, and the wait for worker-1 would find the other.
    public static func freeName(live output: String?, also taken: [String] = []) -> (name: String, before: Set<String>)? {
        guard let output, let brace = output.firstIndex(of: "{"), live(in: output) != nil else { return nil }
        let json = String(output[brace...])
        return (freeName(in: json, also: taken), Set(devices(in: json).map(\.address)))
    }

    /// The line over the press when this Mac's network gave no reading: the first run's (the owner's yes of 18 November
    /// 2026), and a build's that had no reading to name its server by (`CloudServers.newName`).
    public static var offNetwork: String {
        String(l10n: "This Mac is not on your private network. Open Tailscale, then press again.")
    }

    /// The hub's own port on every server of a fleet.
    public static let hubPort = 8765

    /// The addresses to ask for a hub, online devices first: every device of the network may be a fleet's VPS.
    public static func candidates(in json: String) -> [URL] {
        devices(in: json).sorted { $0.online && !$1.online }.compactMap { URL(string: "http://\($0.address):\(hubPort)") }
    }
}

#if os(macOS)
extension FleetOnTailscale {
    /// **A fleet that already runs on this Mac's network**: each device is asked once, at the same time, for the hub's
    /// `/health`, two seconds at most each, and the first that answers is the address to connect to. The app's own
    /// reading of it then says whether that fleet serves this Mac. nil when no device answers, or this Mac is on no
    /// network.
    public static func findHub(json: String? = nil, ask: @escaping @Sendable (URL) async -> Bool = answersHealth) async -> URL? {
        guard !AppFolders.build.isolated else { return nil }
        let status: String?
        if let json { status = json } else { status = await MacNetwork.status() }
        guard let status else { return nil }
        let addresses = candidates(in: status)
        guard !addresses.isEmpty else { return nil }
        return await withTaskGroup(of: URL?.self) { group in
            for address in addresses { group.addTask { await ask(address) ? address : nil } }
            for await found in group { if let found { group.cancelAll(); return found } }
            return nil
        }
    }

    /// Whether a hub answers its `/health` at `hub`, in two seconds.
    @Sendable public static func answersHealth(_ hub: URL) async -> Bool {
        guard AppFolders.build.permitsHub(hub) else { return false }
        var request = URLRequest(url: hub.appendingPathComponent("health"), timeoutInterval: 2)
        request.httpMethod = "GET"
        let session = HubSessions.session(configuration: .ephemeral, redirects: .follow)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request, delegate: AppFolders.build.isolated ? NoRedirects() : nil) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
#endif
