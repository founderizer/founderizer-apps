@testable import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **The owner's word for a server's port, and the address checks of the root steps, in the app's own code** (the SSH
/// first-use fix of 22 November 2026, `InstallTarget.hostKeyOptions`): a port that he gave keeps a new host key once, a
/// port of the hub's record never does, and the steps that run by themselves as root run only at an address that this
/// Mac's own Tailscale names. FleetCore's tests hold the rule; these hold the places of the app that give it its input.
@Suite(.serialized, .timeLimit(.minutes(10))) struct ServerPortWordTests {
    /// A hub address of this test alone (the app keeps its records by the hub's address), at the address of the hub's
    /// machine in `status`.
    private static func hub() -> URL { URL(string: "http://100.80.1.2:8765/\(UUID().uuidString)")! }

    /// This Mac's `tailscale status --json`: the hub's machine and one other server.
    private static let status = #"""
    {"BackendState": "Running",
     "Self": {"DNSName": "owner-mac.tail1234.ts.net.", "TailscaleIPs": ["100.70.0.1"]},
     "Peer": {"a": {"DNSName": "hub-box.tail1234.ts.net.", "TailscaleIPs": ["100.80.1.2"], "OS": "linux"},
              "b": {"DNSName": "web-box.tail1234.ts.net.", "TailscaleIPs": ["100.80.1.3"], "OS": "linux"}}}
    """#

    /// One row of the hub's list of servers, with the fleet's record of its SSH (owner API 1.173).
    private static func server(_ name: String, address: String, port: Int) throws -> ServerEntry {
        let row: [String: Any] = ["name": name, "hub": false, "joined": true, "agents": [], "available": true, "why": [],
                                  "kind": "linux", "address": address, "access": ["ssh": ["user": "root", "port": port]]]
        return try JSONDecoder().decode(ServerEntry.self, from: JSONSerialization.data(withJSONObject: row))
    }

    /// **A kept connection keeps the owner's word for its port, and one kept before the fix has none**
    /// (`InstallTargets`). Bugs: the kept record drops the word, so a port that he typed is read as the hub's at each
    /// later round, and his own server on 2222 is refused for ever; or a record from before the fix reads as his word,
    /// so a `[host]:port` line that a first use kept at the hub's port still opens every strict step.
    @Test func aKeptConnectionKeepsTheOwnersWordForItsPort() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> (kept: String?, old: String?, alias: Bool) in
            let hub = Self.hub()
            InstallTargets.remember(InstallTarget(host: "100.80.1.3", port: 2222, portGivenFor: "100.80.1.3"),
                                    machine: "web-box", hub: hub, writer: .owner)
            let kept = InstallTargets.target(machine: "web-box", hub: hub)?.portGivenFor
            // the same record as a Mac kept it before 22 November 2026: no word at all
            let key = "machineInstallTargets", prefix = hub.absoluteString + "|"
            guard let data = AppDefaults.store.data(forKey: key),
                  var all = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else {
                return (kept, "no record", false)
            }
            for name in all.keys where name.hasPrefix(prefix) { all[name]?.removeValue(forKey: "portGivenFor") }
            AppDefaults.store.set(try JSONSerialization.data(withJSONObject: all), forKey: key)
            let old = InstallTargets.target(machine: "web-box", hub: hub)
            return (kept, old?.portGivenFor, old?.hostKeyOptions(strict: true).contains("HostKeyAlias=100.80.1.3") == true)
        }
        #expect(seen.kept == "100.80.1.3")
        #expect(seen.old == nil && seen.alias)
    }

    /// **A server's page takes a port as the owner's only when he typed it** (`MachineChecksModel`): the record's port
    /// in fields that open by any way is the hub's, also when he enters it again unchanged, and another value that he
    /// types is his; Use a different connection opens the port's field empty, so that the hub's port is not there to
    /// enter again. Bugs: the record's port gets `accept-new` (the hole itself); the hub's 2222 entered again becomes
    /// his word, so the first key at the hub's own port is kept (the Setup area's read of round 2); a value that he
    /// typed sets no word; the fields that open again after the fleet's connection give a word of before to the
    /// record's port.
    @Test func aServersPageTakesAPortAsTheOwnersOnlyWhenHeTypedIt() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let model = MachineChecksModel(machine: "web-box", hub: Self.hub(), kind: .linuxWorker, linux: true)
            model.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 2222))
            var seen = [model.target.portGivenFor ?? "none"]
            model.asksForTheMachine = true          // fields that hold the hub's 2222
            model.typed(port: "2222")
            seen.append(model.target.portGivenFor ?? "none")
            model.typed(port: "2200")
            seen.append(model.target.portGivenFor ?? "none")
            seen.append(model.target.hostKeyOptions(strict: false).joined(separator: " "))
            model.useTheFleetsConnection()
            seen.append(model.target.portGivenFor ?? "none")
            model.askForTheConnection()
            seen += [model.port, model.target.portGivenFor ?? "none"]
            return seen
        }
        #expect(seen == ["none", "none", "100.80.1.3", "-o StrictHostKeyChecking=accept-new", "none", "", "none"])
    }

    /// **The fleet's connection takes no word of his** (`MachineChecksModel.useTheFleetsConnection`): a kept connection
    /// whose port 2200 he gave, then the fleet's connection at the record's 2222 on the same address. Bug: the page
    /// keeps the word that he gave for 2200, so the hub's 2222 meets its first key with `accept-new`.
    @Test func theFleetsConnectionTakesNoWordOfHis() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let hub = Self.hub()
            InstallTargets.remember(InstallTarget(host: "100.80.1.3", port: 2200, portGivenFor: "100.80.1.3"),
                                    machine: "web-box", hub: hub, writer: .owner)
            let model = MachineChecksModel(machine: "web-box", hub: hub, kind: .linuxWorker, linux: true)
            model.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 2222))
            var seen = [String(model.target.port), model.target.portGivenFor ?? "none"]
            model.useTheFleetsConnection()
            seen += [String(model.target.port), model.target.portGivenFor ?? "none"]
            return seen
        }
        #expect(seen == ["2200", "100.80.1.3", "2222", "none"])
    }

    /// **The port's field opens empty at a port that he did not give, other than 22, and any port in it is his**
    /// (`MachineChecksModel.askForTheConnection`): a refused key there asks for the port that the server's SSH listens
    /// on, at a closer look, at an update, or at a vault step that this page never sees, and the empty field (its
    /// placeholder 22) holds no port of the hub's. A port of 22 stays in its field. Bugs: the field shows the hub's 2222
    /// again, so that his answer to the refusal is the hub's port; it empties only after this page's own stop, so the
    /// stop of an update or of a vault step leaves the hub's port there (the Setup area's read of round 3); an empty
    /// field is no port.
    @Test func thePortsFieldOpensEmptyAtAPortThatIsNotHisAndAnyPortInItIsHis() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let model = MachineChecksModel(machine: "web-box", hub: Self.hub(), kind: .linuxWorker, linux: true)
            model.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 2222))
            model.askForTheConnection()
            var seen = [model.port, String(model.target.port), model.target.portGivenFor ?? "none"]
            model.typed(port: "2222")
            seen.append(model.target.portGivenFor ?? "none")
            let plain = MachineChecksModel(machine: "web-box", hub: Self.hub(), kind: .linuxWorker, linux: true)
            plain.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 22))
            plain.askForTheConnection()
            seen.append(plain.port)
            return seen
        }
        #expect(seen == ["", "22", "none", "100.80.1.3", "22"])
    }

    /// The page of the server web-box at 100.80.1.3, connected, with the fleet's record at `port`.
    @MainActor private static func page(_ port: Int) -> MachineChecksModel {
        let model = MachineChecksModel(machine: "web-box", hub: Self.hub(), kind: .linuxWorker, linux: true)
        model.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: port))
        return model
    }

    /// **A connected server keeps its tick and offers no fields until a refused key asks for its port, and then offers
    /// the fields of another connection in a card** (`MachineStandingSection.offers`, `isWell`); the hub's own server is
    /// always connected. Bugs: a connected server shows no button after such a stop, so the stop's words lead to a page
    /// with no field (the Setup area's read of round 3); its tick hides the card that holds the button; a port of the
    /// hub's that works (an sshd on 2222 with the keys of port 22) loses its tick and keeps a card for good (round 4).
    @Test func aConnectedServerKeepsItsTickUntilARefusalAsksForThePort() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let connected = MachineConnection.connected(lastSeen: nil)
            let standing = ServerStanding.of(try Self.server("web-box", address: "100.80.1.3", port: 2222),
                                             connected: connected, now: 0)
            let record = Self.page(2222)
            let none = MachineStandingSection.offers(standing, model: record, connected: connected, portStep: false)
            let after = MachineStandingSection.offers(standing, model: record, connected: connected, portStep: true)
            return [standing.settled, MachineStandingSection.isWell(standing, model: record, portStep: false), none.fields,
                    after.fields, MachineStandingSection.isWell(standing, model: record, portStep: true)]
        }
        #expect(seen == [true, true, false, true, false])
    }

    /// **The stops that ask for the port** (`MachineChecksModel.portStepIsDue`): this page's own stop and its update's,
    /// in the words that name the server by its address, at a port that he did not give, other than 22. Bugs: the port
    /// alone asks (round 4's false alarm); the page's stop, or the update's, is not read; a server at port 22 asks for
    /// its port; another stop asks.
    @Test func thePagesStopsThatAskForThePort() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let words = InstallTarget.typeItsPort("100.80.1.3")
            let record = Self.page(2222)
            let quiet = record.portStepIsDue(vault: [])
            let other = record.portStepIsDue(vault: ["Founderizer could not read its vault key on web-box."])
            let page = Self.page(2222)
            page.problem(words)
            let update = Self.page(2222)
            update.updateFailure = words
            let plain = Self.page(22)
            plain.problem(words)
            return [quiet, other, page.portStepIsDue(vault: []), update.portStepIsDue(vault: []),
                    plain.portStepIsDue(vault: [])]
        }
        #expect(seen == [false, false, true, true, false])
    }

    /// **A vault step's stop asks for the port in the words that name the server by its name**
    /// (`MachineChecksModel.portStepIsDue`, `CentralVaultModel.stops(of:isHub:)`). Bug: only the page's form of the
    /// words, by the address, counts, so a vault step refused at the hub's 2222 leaves the page with its tick.
    @Test func aVaultStepNamesTheServerByItsName() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> Bool in
            Self.page(2222).portStepIsDue(vault: [InstallTarget.typeItsPort("web-box")])
        }
        #expect(seen)
    }

    /// **The vault's stops of one server, for its page** (`CentralVaultModel.stops(of:isHub:)`): the trust step's last
    /// try and the key swap step's last try of that server, and the install's and the update's only for the hub's own
    /// server. Bug: the page never learns of a vault step's refusal whose way out is the port on that page, so the
    /// central vault's update on a second Mac, for a hub whose SSH is on 2222, waits for ever with no field to give it.
    @Test func theVaultsStopsOfAServerReachItsPage() throws {
        let tries = { (says: String) in VaultTries.failed(after: nil, at: 0, reason: says) }
        let trust = ["web-box": tries("trust web-box"), "db-box": tries("trust db-box")]
        let swap = ["web-box": KeySwapPlan.record(stop: "swap web-box", after: nil, at: 0),
                    "db-box": KeySwapPlan.record(stop: "swap db-box", after: nil, at: 0)]
        let install = tries("install"), update = tries("update")
        #expect(CentralVaultModel.stops(of: "web-box", isHub: false, trust: trust, keySwap: swap, install: install,
                                        update: update) == ["trust web-box", KeySwapWords.notSwitchedOn("swap web-box")])
        #expect(CentralVaultModel.stops(of: "hub-box", isHub: true, trust: trust, keySwap: swap, install: install,
                                        update: update) == ["install", "update"])
        #expect(CentralVaultModel.stops(of: "hub-box", isHub: true, trust: [:], keySwap: [:], install: nil,
                                        update: update) == ["update"])
    }

    /// **A key swap step refused at the hub's port asks for the port on the server's page** (`CentralVaultModel.stops`,
    /// `MachineChecksModel.portStepIsDue`), with the key swap's real stop: its record keeps the words inside its own
    /// sentence ("The key swap is not switched on: …", `KeySwapWords.notSwitchedOn`). Bugs: a stop counts only when it
    /// equals the words, so this one never does, and the stop's words lead to a page that shows no button (the Setup
    /// area's read of round 5); the words of another server whose name begins with this one's count for it.
    @Test func aKeySwapRefusalAtTheHubsPortAsksForThePortOnThePage() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let refused = KeySwapPlan.record(stop: InstallTarget.typeItsPort("web-box"), after: nil, at: 0)
            let other = KeySwapPlan.record(stop: InstallTarget.typeItsPort("web-box-2"), after: nil, at: 0)
            func stops(_ records: [String: KeySwapRecord]) -> [String] {
                CentralVaultModel.stops(of: "web-box", isHub: false, trust: [:], keySwap: records, install: nil, update: nil)
            }
            let page = Self.page(2222)
            return [page.portStepIsDue(vault: stops(["web-box": refused])),
                    page.portStepIsDue(vault: stops(["web-box": other])),
                    page.portStepIsDue(vault: [InstallTarget.typeItsPort("web-box-2")])]
        }
        #expect(seen == [true, false, false])
    }

    /// **A connected server offers a closer look while he gives a connection in the open fields, and while a stop that
    /// asks for the port is on record** (`MachineStandingSection.offers`): the closer look is what checks and keeps the
    /// port that he typed, which the vault's next step then takes, and it is what clears a stop of this page's own,
    /// which stays until a new look also after the refusal went another way. Bugs: the open fields of a connected server
    /// have no button that uses them; a stale stop keeps the card and its fields until the app quits, with no look that
    /// can clear it (the Setup area's read of round 5); a connected server with no stop offers a look.
    @Test func aConnectedServerOffersACloserLookOfTheConnectionThatHeGives() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let connected = MachineConnection.connected(lastSeen: nil)
            let standing = ServerStanding.of(try Self.server("web-box", address: "100.80.1.3", port: 2222),
                                             connected: connected, now: 0)
            let model = Self.page(2222)
            let quiet = MachineStandingSection.offers(standing, model: model, connected: connected, portStep: false)
            let stopped = MachineStandingSection.offers(standing, model: model, connected: connected, portStep: true)
            model.askForTheConnection()
            let open = MachineStandingSection.offers(standing, model: model, connected: connected, portStep: false)
            return [quiet.look, stopped.fields, stopped.look, open.fields, open.look]
        }
        #expect(seen == [false, true, true, false, true])
    }

    /// **No line of how this Mac reaches a server at a port that he did not give, other than 22, and a line that names
    /// a port that he gave** (`MachineChecksModel.connectionWords`): beside the words that ask for the port that the
    /// server's SSH listens on, a line with the hub's port is the value to copy, and a line with no port says port 22.
    /// Bugs: the line says "on port 2222"; the line leaves the port out, which says port 22, where this Mac does not
    /// reach it (the Setup area's read of round 4); a port that he gave is not named.
    @Test func noLineOfTheConnectionAtAPortThatTheHubGave() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let record = MachineChecksModel(machine: "web-box", hub: Self.hub(), kind: .linuxWorker, linux: true)
            record.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 2222))
            let hub = Self.hub()
            InstallTargets.remember(InstallTarget(host: "100.80.1.3", port: 2200, portGivenFor: "100.80.1.3"),
                                    machine: "web-box", hub: hub, writer: .owner)
            let given = MachineChecksModel(machine: "web-box", hub: hub, kind: .linuxWorker, linux: true)
            return [record.connectionWords == nil, given.connectionWords?.contains("2200") == true]
        }
        #expect(seen == [true, true])
    }

    /// **The page of a server that the hub does not report as Linux keeps no first host key at all** (a Mac, or a new
    /// server of no kind and no reading), and a later report that says Linux reaches the page's kept model
    /// (`FleetStore.checksModel`). Bugs: a Mac's page, or the page of a new Mac with no agent, takes the Linux rule, so
    /// its first check keeps an agent's key at port 22; or the kept model never learns that the server is Linux, so a
    /// Linux server's first check can never keep its key.
    @Test func aPageOfAServerNotReportedAsLinuxKeepsNoFirstHostKey() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let store = ViewHost.store(try ViewHost.reading(needs: [], features: []))
            let name = "new-box-\(UUID().uuidString.prefix(8).lowercased())"
            let mac = MachineChecksModel(machine: name, hub: Self.hub(), kind: .macWorker, linux: false)
            let unknown = store.checksModel(machine: name, kind: .linuxWorker, linux: false)
            let first = [mac.target.macServer, unknown.target.macServer]
            let later = store.checksModel(machine: name, kind: .linuxWorker, linux: true)
            return first + [later === unknown, later.target.macServer]
        }
        #expect(seen == [true, true, true, false])
    }

    /// **The owner's access line and the hardening steps run only at an address that this Mac's own Tailscale names as
    /// that server** (`OwnerAccessModel.connection`). Bug: a record that names another machine's address puts the
    /// owner's line there as root, and the record of it, so the real server never gets it.
    @Test func theRootStepsOfAServerRunOnlyWhereThisMacsTailscaleNamesIt() async throws {
        _ = try await ViewHost.onMainLoop { 0 }          // the test's defaults, before anything reads them
        let hub = Self.hub(), status = Self.status
        let records = ServerRecords(machines: { [] }, own: { nil })
        let named = try Self.server("web-box", address: "100.80.1.3", port: 22)
        let target = try await OwnerAccessModel.connection(to: named, hub: hub, records: records,
                                                           device: { MacNetwork.device(of: $0, in: status) })
        #expect(target.host == "100.80.1.3")
        let elsewhere = try Self.server("web-box", address: "100.80.1.2", port: 22)
        await #expect(throws: (any Error).self) {
            try await OwnerAccessModel.connection(to: elsewhere, hub: hub, records: records,
                                                  device: { MacNetwork.device(of: $0, in: status) })
        }
    }

    /// What the root route's stand-ins were asked: each `ssh`, and each read of the owner access key.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var made: [[String]] = []
        private var reads = 0
        var ssh: [[String]] { lock.withLock { made } }
        var keyReads: Int { lock.withLock { reads } }
        /// Notes one `ssh`, and gives how many came before it.
        func note(_ arguments: [String]) -> Int { lock.withLock { made.append(arguments); return made.count - 1 } }
        func read() { lock.withLock { reads += 1 } }
    }

    private static let rootAnswer = LocalShell.Answer(status: 0, output: "founderizer-root=0\nfounderizer-app-key-in-place\n")
    private static let refusedAnswer = LocalShell.Answer(status: 255, output: "root@100.80.1.2: Permission denied (publickey).\r\n")

    /// The hub's root route with stand-ins (`RootRoute`): `ssh` answers `answers` in their order (the last one again),
    /// the owner access key is `key`, this Mac's own key file is a stand-in in `folder`, and the ledger of app mode and
    /// the key's folder are the test's own, in `folder` too.
    private static func route(_ calls: Calls, _ answers: [LocalShell.Answer], key: OwnerAccessKey? = nil,
                              folder: URL, run: ShellRunner? = nil, known: [String] = []) -> RootRoute {
        let appKey = folder.appendingPathComponent("founderizer_ed25519").path
        try? "stand-in\n".write(toFile: appKey, atomically: true, encoding: .utf8)
        return RootRoute(appKey: appKey, appLine: { "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExample founderizer@mac" },
                         ownerAccess: { _ in calls.read(); return key },
                         run: run ?? { _, arguments, _, _ in answers[min(calls.note(arguments), answers.count - 1)] },
                         ledger: SSHKeyLedger(folder: folder.appendingPathComponent("ssh")), folder: folder,
                         known: { known.contains($0) })
    }

    /// A stand-in `ssh` whose `known_hosts` holds the hub's key under `known` alone: root answers where the call reads
    /// the key under that name (its `HostKeyAlias`, else its host), and `ssh` refuses an unknown host key elsewhere.
    private static func knownHosts(_ calls: Calls, _ known: String) -> ShellRunner {
        { _, arguments, _, _ in
            _ = calls.note(arguments)
            let alias = arguments.first { $0.hasPrefix("HostKeyAlias=") }.map { String($0.dropFirst("HostKeyAlias=".count)) }
            let host = arguments.first { $0.hasPrefix("root@") }.map { String($0.dropFirst("root@".count)) }
            return (alias ?? host) == known ? Self.rootAnswer
                : LocalShell.Answer(status: 255, output: "No ED25519 host key is known for \(alias ?? host ?? "").\r\nHost key verification failed.\r\n")
        }
    }

    private static func folder() throws -> URL {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("root-route-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The words of the stop that `body` threw, or nil when it threw none.
    private static func stop(_ body: () async throws -> InstallTarget) async -> String? {
        do { _ = try await body(); return nil } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" }
    }

    /// **The root route runs only for the hub's own machine, and only where this Mac's Tailscale names its address and
    /// this Mac's hub address as one node and gives that node's system as Linux** (`CentralVaultModel.hubTarget`,
    /// `rootRoute`): before that no SSH session opens, no owner access key is read, and nothing is kept. A hub on a Mac
    /// keeps its root record as before, and its record of another user stops with the words of no record. Bugs: the
    /// update round runs at the address of the hub's record alone, and pins the key that the root there prints as the
    /// central vault's; the route probes root on a server that is not the hub, and offers it the fleet's owner access
    /// key; a record of `fleet` (`hub.sh` records the hub's own user) is taken as it is, whose own `authorized_keys` can
    /// hold a forced command that prints the hub's key in root's place (M1 of the validation of 23 November 2026); on a
    /// hub on a Mac the route logs in as root, which macOS refuses, every 10 minutes, and its words name /root.
    @Test func theCentralVaultsStepsTakeOnlyTheHubsMachine() async throws {
        _ = try await ViewHost.onMainLoop { 0 }          // the test's defaults, before anything reads them
        let status = Self.status, folder = try Self.folder(), calls = Calls(), hub = Self.hub()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try #require(OwnerAccessKey(seed: Data(repeating: 7, count: 32)))
        let route = Self.route(calls, [Self.rootAnswer], key: key, folder: folder)
        let model = await CentralVaultModel(hub: hub)
        for user in ["root", "fleet"] {
            #expect(await Self.stop { try await model.hubTarget("web-box", database: "view-test", record: MachineReach(
                address: "100.80.1.3", user: user, port: 22), status: { status }, route: route) } != nil)
        }
        let elsewhere = #"{"BackendState": "Running", "Peer": {"b": {"DNSName": "web-box.tail1234.ts.net.", "TailscaleIPs": ["100.80.1.3"]}}}"#
        #expect(await Self.stop { try await model.hubTarget("hub-box", database: "view-test", record: MachineReach(
            address: "100.80.1.2", user: "fleet", port: 22), status: { elsewhere }, route: route) } != nil)
        // a hub on a Mac: no route
        let mac = status.replacingOccurrences(of: #""TailscaleIPs": ["100.80.1.2"], "OS": "linux""#,
                                              with: #""TailscaleIPs": ["100.80.1.2"], "OS": "macOS""#)
        #expect(await Self.stop { try await model.hubTarget("hub-box", database: "view-test", record: MachineReach(
            address: "100.80.1.2", user: "owner-example", port: 22), status: { mac }, route: route) }
                == "The fleet has no SSH connection to hub-box on record. Record one on its page in Servers.")
        #expect(try await model.hubTarget("hub-box", database: "view-test", record: MachineReach(
            address: "100.80.1.2", user: "root", port: 22), status: { mac }, route: route) == InstallTarget(host: "100.80.1.2"))
        #expect(calls.ssh.isEmpty && calls.keyReads == 0)
        let kept = await MainActor.run { ["web-box", "hub-box"].map { InstallTargets.target(machine: $0, hub: hub) } }
        #expect(kept == [nil, nil])
    }

    /// **Every way that opens a machine's screen or shell with an address of the hub's reaches only the machine that
    /// this Mac's own Tailscale names at that address** (`ScreenSharingSession.openTunnel` and
    /// `MachineAccessButtons.press`, the buttons' own path, with stand-ins for Tailscale, the helper's tunnel and the
    /// opening of an address; the Door area's D18-MUST of bind-tools round 18 and its rule of round 20, the
    /// coordinator's validator's BT19-M1, S1 and N1 and N2): the take-over of a Mac agent's screen (the machine of
    /// its reading) and of a Linux agent's screen (its server in the hub's list of servers); a machine page's Screen
    /// Sharing through the tunnel, Screen Sharing straight (`vnc://`, a reading with no SSH) and Terminal (`ssh://`);
    /// and the tunnel asks the hub for a Linux screen's password only after the check. The case here is a hub that
    /// contradicts itself: its reading names one machine and gives an address that this Mac's Tailscale names as
    /// another. Bugs: a hub that is broken into gives, for the take-over of an agent on one Mac or for a machine page's
    /// buttons, the address of another machine, which need not even be in the tailnet; the owner's Screen Sharing or
    /// ssh opens there, and a program there asks for a name and a password. A hub that names another Mac of the fleet
    /// as the agent's machine passes this check (the limit that OWNER-MCP.md writes).
    @Test func everyScreenSharingWayReachesOnlyTheMachineThatTailscaleNames() async throws {
        let (made, _) = try await ViewHost.onMainLoop { () -> (mac: FleetStore, linux: FleetStore,
                                                                 screen: ScreenSharingSession) in
            // stores of the test's own defaults (a hub at 127.0.0.1:9), with no reading: no hub is asked to open a
            // Linux agent's screen
            let state = try ViewHost.reading(needs: [], features: [])
            let mac = ViewHost.store(state), linux = ViewHost.store(state)
            mac.state = nil
            linux.state = nil
            return (mac, linux, ScreenSharingSession())
        }
        let (seen, tunnels, secrets, opened) = try await Self.screenWays(made.mac, made.linux, made.screen)
        let refused = "Screen Sharing could not connect."
        #expect(seen == [refused, "port 5901", refused, "port 5901", refused, refused, "port 5901",
                         "mac-one cannot be reached now", "opened", refused, "opened"])
        #expect(tunnels == 3, "only the three ways to the machine that Tailscale names open a tunnel")
        #expect(secrets == 1, "the hub is asked for a Linux screen's password only after the check")
        #expect(opened == ["ssh://owner-example@100.80.1.4:22", "vnc://100.80.1.4"])
    }

    /// The ways of `everyScreenSharingWayReachesOnlyTheMachineThatTailscaleNames`, on the main actor: what each one
    /// ends with, how many tunnels the stand-in helper opened, how many passwords the stand-in hub gave, and the
    /// addresses that the stand-in opener opened.
    @MainActor private static func screenWays(_ mac: FleetStore, _ linux: FleetStore, _ screen: ScreenSharingSession)
        async throws -> ([String], Int, Int, [String]) {
        let tailscale = ["100.80.1.2": "hub-box", "100.80.1.3": "web-box", "100.80.1.4": "mac-one",
                         "100.64.0.10": "mac-two"]
        let tunnels = Calls(), secrets = Calls(), opened = Calls()
        screen.device = { tailscale[$0] }
        screen.helper = { _ in _ = tunnels.note([]); return (5901, "") }
        func reading(_ agent: String, at address: String, ssh: Bool = true) throws -> MachineStatus {
            var access: [String: Any] = ["screen_sharing": [:]]
            if ssh { access["ssh"] = ["user": "owner-example", "port": 22] }
            let fields: [String: Any] = ["agent": agent, "machine": "mac-one", "role": "worker", "address": address,
                                         "access": access, "update": [:], "runtime": [:], "security": [:],
                                         "os": ["name": "macOS"]]
            return try JSONDecoder().decode(MachineStatus.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        func item(_ id: Int, _ agent: String, _ way: ScreenSharingConnection, in store: FleetStore) -> TakeOverItem {
            TakeOverItem(id: id, hub: store.hub, database: nil, agent: agent, title: "Sign in", way: way, window: nil,
                         detailUnder: nil, page: .needs)
        }
        func ended(_ result: Result<(port: Int, password: String?), TakeOverRefusal>) -> String {
            switch result {
            case .success(let tunnel): return "port \(tunnel.port)"
            case .failure(let refusal): return refusal.text
            }
        }
        func press(_ way: MachineAccessButtons.Way, _ reading: MachineStatus) async -> String {
            await MachineAccessButtons.press(way, of: reading, screen: screen) { url in
                _ = opened.note([url.absoluteString])
                return true
            } ?? "opened"
        }
        var seen: [String] = []
        // a Mac agent on mac-one: the hub gives mac-two's address for one agent, and mac-one's own for the other
        let wrong = try reading("ada", at: "100.64.0.10"), right = try reading("bob", at: "100.80.1.4")
        mac.runMachines = [wrong, right]
        let wrongWay = try #require(wrong.screenSharingConnection)
        let rightWay = try #require(right.screenSharingConnection)
        seen.append(ended(await mac.openTakeOverScreen(item(1, "ada", wrongWay, in: mac), screen: screen)))
        let opening = item(2, "bob", rightWay, in: mac)
        mac.takeOverCard = opening
        seen.append(ended(await mac.openTakeOverScreen(opening, screen: screen)))
        // a Linux agent on web-box: the hub gives hub-box's address, then web-box's own
        let row: [String: Any] = ["name": "web-box", "hub": false, "joined": true, "agents": ["cy"], "available": true,
                                  "why": [], "kind": "linux", "address": "100.80.1.3",
                                  "access": ["ssh": ["user": "root", "port": 22]]]
        linux.takeOverServers = [try JSONDecoder().decode(ServerEntry.self,
                                                          from: JSONSerialization.data(withJSONObject: row))]
        let elsewhere = ScreenSharingConnection(address: "100.80.1.2", user: "root", port: 22, remotePort: 5901,
                                                agent: "cy")
        seen.append(ended(await linux.openTakeOverScreen(item(3, "cy", elsewhere, in: linux), screen: screen)))
        let there = item(4, "cy", ScreenSharingConnection(address: "100.80.1.3", user: "root", port: 22,
                                                          remotePort: 5901, agent: "cy"), in: linux)
        linux.takeOverCard = there
        seen.append(ended(await linux.openTakeOverScreen(there, screen: screen)))
        // the machine page's Screen Sharing of mac-one through the tunnel, by the button's path, at web-box's address:
        // a way that no step before used, so its error is the press's own (a press that does nothing leaves none)
        let button = try reading("dee", at: "100.80.1.3")
        let buttonWay = try #require(button.screenSharingConnection)
        #expect(screen.errors[buttonWay] == nil)
        seen.append(await press(.screenSharing, button) == "opened" ? screen.errors[buttonWay] ?? "no error" : "words")
        // the hub's password of a Linux screen: not asked where the check refuses, asked once where it passes
        let secret: @MainActor () async throws -> String = { _ = secrets.note([]); return "example-password" }
        let away = ScreenSharingConnection(address: "100.80.1.2", user: "root", port: 22, remotePort: 5902, agent: "cy")
        let home = ScreenSharingConnection(address: "100.80.1.3", user: "root", port: 22, remotePort: 5902, agent: "cy")
        let refusedTunnel = await screen.openTunnel(away, machine: "web-box", secret: secret)
        seen.append(refusedTunnel == nil ? screen.errors[away] ?? "no error" : "a tunnel")
        let tunnel = await screen.openTunnel(home, machine: "web-box", secret: secret)
        seen.append(tunnel.map { "port \($0.port)" } ?? screen.errors[home] ?? "no tunnel")
        // Terminal, and Screen Sharing straight for a reading with no SSH, by the buttons' own path
        let wrongStraight = try reading("ada", at: "100.64.0.10", ssh: false)
        let rightStraight = try reading("bob", at: "100.80.1.4", ssh: false)
        seen.append(await press(.terminal, wrong))
        seen.append(await press(.terminal, right))
        seen.append(await press(.screenSharing, wrongStraight))
        seen.append(await press(.screenSharing, rightStraight))
        return (seen, tunnels.ssh.count, secrets.ssh.count, opened.ssh.map { $0.joined() })
    }

    /// **The vault moves a kept public address of a server only to an address of this Mac's own records**
    /// (`CentralVaultModel.target`, through `hubTarget`, with stand-ins for the hub's list of servers, this Mac's
    /// Tailscale and its pins; the coordinator's decision (c) of bind-tools round 17, the Door area's D17-MUST and the
    /// Vault area's NIT 6 of round 17): the address of this Mac's own pin of that origin, only beside its own install
    /// there, its key read against the pin alone and the list not read; else the list's address, only when this Mac's
    /// own Tailscale names it as that machine. Bugs: the move takes the list's word alone (here the stand-in of
    /// Tailscale names no device at the list's address, and `hubMachineStop` alone lets the move pass), so a hub that
    /// is broken into sends the vault's root steps to another machine; a pin beside no install of this Mac's, as one
    /// call of a steered session writes, moves it.
    @Test func theVaultMovesAKeptPublicAddressOnlyToAnAddressOfThisMacsOwnRecords() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), calls = Calls(), hub = Self.hub()
        defer { try? FileManager.default.removeItem(at: folder) }
        let route = Self.route(calls, [Self.rootAnswer], folder: folder)
        let listed = [try Self.server("hub-box", address: "100.80.1.2", port: 22)]
        let pin = OwnerMacKeyRegistration.Pin(origin: "203.0.113.7", address: "100.80.1.2", port: 2222,
                                              file: "/pins/known_hosts")
        let model = await CentralVaultModel(hub: hub)
        func kept(_ writer: OwnerMacKeyRegistration.Writer) async throws {
            _ = try await ViewHost.onMainLoop {
                InstallTargets.remember(InstallTarget(host: "203.0.113.7"), machine: "hub-box", hub: hub,
                                        writer: writer)
            }
        }
        // the host of the step's connection, or the words of its stop
        func step() async -> String {
            do {
                return try await model.hubTarget("hub-box", database: "view-test", record: nil, status: { status },
                                                 route: route).host
            } catch { return (error as? LocalizedError)?.errorDescription ?? "\(error)" }
        }
        let stop = "This Mac's Tailscale does not say that 203.0.113.7 is hub-box. Founderizer pinned nothing."
        try await kept(.install)
        await MainActor.run {
            model.listedServers = { _, _ in listed }
            model.deviceName = { MacNetwork.device(of: $0, in: status) }
            model.ownerPins = { [] }
        }
        var seen = [await step()]
        await MainActor.run { model.deviceName = { _ in nil } }         // this Mac's Tailscale names no device there
        seen.append(await step())
        // this Mac's own pin, beside its own install at the pin's origin: the list is not read
        await MainActor.run {
            model.ownerPins = { [pin] }
            model.listedServers = { _, _ in throw HubError.invalidResponse }
        }
        let pinned = try await model.hubTarget("hub-box", database: "view-test", record: nil, status: { status },
                                               route: route)
        #expect(pinned.host == "100.80.1.2" && pinned.port == 2222 && pinned.hostKeyName == pin.name
                && pinned.ownHostKeys == .pinned(pin.file))
        // the same pin beside the owner's connection at its origin, not this Mac's install: no move
        try await kept(.owner)
        await MainActor.run { model.listedServers = { _, _ in listed } }
        seen.append(await step())
        #expect(seen == ["100.80.1.2", stop, stop])
        #expect(calls.ssh.isEmpty)
    }

    /// **A root record of the hub's machine, with no connection that this Mac keeps, gets this Mac's own key from the
    /// route, at the node's own address, and the connection is kept when root answers** (the tester's report of 25
    /// November 2026: root held the app's key, and the record's connection offered only the keys of the owner's agent and
    /// configuration, so root refused each try of the install). The install after it runs in app mode with that key,
    /// and a kept connection comes first after it. Bugs: the route runs only for a record of another user, so a root
    /// record offers only the owner's keys and root refuses this Mac (the tester's fault); the route connects to the
    /// record's first label, which `ssh` looks up through DNS; the route keeps nothing, so each step of each round
    /// probes again; the route runs again over a kept connection.
    @Test func aRootRecordOfTheHubOffersThisMacsKeyAndKeepsTheConnection() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), calls = Calls(), hub = Self.hub()
        defer { try? FileManager.default.removeItem(at: folder) }
        let route = Self.route(calls, [Self.rootAnswer], folder: folder)
        let model = await CentralVaultModel(hub: hub)
        let record = MachineReach(address: "hub-box", user: "root", port: 22)
        let target = try await model.hubTarget("hub-box", database: "view-test", record: record, status: { status }, route: route)
        let root = InstallTarget(host: "100.80.1.2", user: "root", port: 22, identityFile: route.appKey)
        #expect(target == root && calls.ssh.count == 1 && calls.keyReads == 0)
        let probe = try #require(calls.ssh.first)
        #expect(probe.contains("root@100.80.1.2") && probe.contains(route.appKey) && probe.contains("StrictHostKeyChecking=yes"))
        #expect(await MainActor.run { InstallTargets.target(machine: "hub-box", hub: hub) } == root)
        // the install's own run: app mode with this Mac's key alone, as the ledger now says (`SSHCall.key`, with the
        // route's key file, which is the stand-in here and `AppSSHKey.path()` in the app)
        #expect(SSHCall.key(for: target, ledger: route.ledger, appKey: route.appKey) == .file(route.appKey))
        // the kept connection comes first: no second probe
        #expect(try await model.hubTarget("hub-box", database: "view-test", record: record, status: { status },
                                          route: route) == root)
        #expect(calls.ssh.count == 1)
    }

    /// **A record of the hub's own user is no dead end any more: the route tries root at its address and port, and the
    /// fleet's owner access key after root refused this Mac's own key, and keeps the connection once this Mac's own key
    /// got in after it** (`rootRoute`; the Setup area's read of a hub that moved: `hub.sh` writes no key, and only the
    /// owner access key may be in root's file). Bugs: the record of `fleet` stops each root step for ever; the route
    /// ignores the record's port; it keeps a connection that names the owner access key's file, which is gone after the
    /// call, or one that root refuses.
    @Test func aFleetRecordOfTheHubTriesRootAtItsAddressAndPort() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), calls = Calls(), hub = Self.hub()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try #require(OwnerAccessKey(seed: Data(repeating: 7, count: 32)))
        let route = Self.route(calls, [Self.refusedAnswer, Self.rootAnswer, Self.rootAnswer], key: key, folder: folder)
        let model = await CentralVaultModel(hub: hub)
        let target = try await model.hubTarget("hub-box", database: "view-test", record: MachineReach(
            address: "100.80.1.2", user: "fleet", port: 2222), status: { status }, route: route)
        let root = InstallTarget(host: "100.80.1.2", user: "root", port: 2222, identityFile: route.appKey)
        #expect(target == root && calls.ssh.count == 3 && calls.keyReads == 1)
        #expect(calls.ssh.allSatisfy { $0.contains("root@100.80.1.2") && $0.contains("2222") && $0.contains("HostKeyAlias=100.80.1.2") })
        #expect(await MainActor.run { InstallTargets.target(machine: "hub-box", hub: hub) } == root)
        #expect(route.ledger.confined(SSHKeyLedger.Account(address: "100.80.1.2", user: "root", port: 2222)))
    }

    /// **Where the route does not reach root for a record of root, the step goes on with the owner's own keys, as before
    /// the route, and keeps nothing** (`rootRoute`; the Door area's read of 25 November 2026, MUST 2). Bugs: a hub whose
    /// root takes only the owner's agent key, which worked before the route, stops each root step at the route's
    /// refusal; a hub whose host key this Mac knows only under the record's name stops at the route's host key.
    @Test func aRootRecordGoesOnWithTheOwnersKeysWhereRootRefusesThisMacs() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), calls = Calls(), hub = Self.hub()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try #require(OwnerAccessKey(seed: Data(repeating: 7, count: 32)))
        let route = Self.route(calls, [Self.refusedAnswer], key: key, folder: folder)
        let model = await CentralVaultModel(hub: hub)
        let record = MachineReach(address: "100.80.1.2", user: "root", port: 22)
        for _ in 0..<2 {
            #expect(try await model.hubTarget("hub-box", database: "view-test", record: record, status: { status },
                                              route: route) == InstallTarget(host: "100.80.1.2"))
        }
        #expect(calls.ssh.count == 2, "the second step within the wait opens no session of the route")
        let unknown = Calls(), other = await CentralVaultModel(hub: hub)
        let hostKey = LocalShell.Answer(status: 255, output: "Host key verification failed.\r\n")
        #expect(try await other.hubTarget("hub-box", database: "view-test", record: record, status: { status },
                                          route: Self.route(unknown, [hostKey], key: key, folder: folder))
                == InstallTarget(host: "100.80.1.2"))
        #expect(unknown.ssh.count == 1 && unknown.keyReads == 0)
        #expect(await MainActor.run { InstallTargets.target(machine: "hub-box", hub: hub) } == nil)
    }

    /// **Where root refuses the keys of a record of another user, or this Mac does not know the host key, nothing is
    /// kept, the step stops with the owner's own step, the other steps of the round open no SSH session, and a press of
    /// the owner's tries again at once** (`rootRoute`, `rootRouteStops`, `pressed`). Bugs: the stop says "Record one on
    /// its page in Servers", a page that has no field for the hub's own server (the owner's fault of 23 and 25 November
    /// 2026); a connection is kept after a refusal; each root step of a round logs in again, and the server's fail2ban
    /// shuts this Mac out; Try again shows the old words for 10 minutes and tries nothing; the owner access key goes to
    /// a host whose key this Mac does not know, and the words give no command to meet that key.
    @Test func whenRootRefusesNothingIsKeptAndTheWordsSayTheStep() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), hub = Self.hub()
        defer { try? FileManager.default.removeItem(at: folder) }
        let key = try #require(OwnerAccessKey(seed: Data(repeating: 7, count: 32)))
        let record = MachineReach(address: "100.80.1.2", user: "fleet", port: 22)
        let refused = Calls()
        let route = Self.route(refused, [Self.refusedAnswer], key: key, folder: folder)
        let model = await CentralVaultModel(hub: hub)
        let step = HubRootRoute.refused("hub-box", target: InstallTarget(host: "100.80.1.2"))
        for _ in 0..<2 {
            #expect(await Self.stop { try await model.hubTarget("hub-box", database: "view-test", record: record,
                                                                status: { status }, route: route) } == step)
        }
        #expect(refused.ssh.count == 2 && refused.keyReads == 1, "the second step within the wait opens no session")
        await model.pressed()
        #expect(await Self.stop { try await model.hubTarget("hub-box", database: "view-test", record: record,
                                                            status: { status }, route: route) } == step)
        #expect(refused.ssh.count == 4, "a press of the owner's tries again at once")
        let unknown = Calls(), other = await CentralVaultModel(hub: Self.hub())
        let hostKey = LocalShell.Answer(status: 255, output: "No ED25519 host key is known for 100.80.1.2.\r\nHost key verification failed.\r\n")
        let words = await Self.stop { try await other.hubTarget("hub-box", database: "view-test", record: record,
                                                                status: { status },
                                                                route: Self.route(unknown, [hostKey], key: key, folder: folder)) }
        #expect(words?.contains("run ssh root@100.80.1.2 once") == true)
        #expect(unknown.ssh.count == 1 && unknown.keyReads == 0)
        #expect(await MainActor.run { InstallTargets.target(machine: "hub-box", hub: hub) } == nil)
    }

    /// **The route connects to the node's own address and reads the host key where this Mac's `known_hosts` has it for
    /// that node: the address's line, else the line of the node's whole name in this Mac's own Tailscale**
    /// (`HubRootRoute.hostKeyName`, `InstallTarget.hostKeyName`; the Vault area's read of 1f5e0c113 and the Door area's):
    /// a key that the owner's `ssh` met under the MagicDNS name opens the route and the install after it, and a key met
    /// under the node's address does too, also where the record is a name. Bugs: a Mac that knows the key only under the
    /// node's address (an earlier install, or the route's own `ssh root@<address>`) stops where the record is a name; the route reads the key under the node's address alone, which the
    /// owner's `known_hosts` does not hold, so the tester's hub falls back to the owner's keys and "Permission denied"
    /// again; the kept connection forgets the name, so the install right after the route stops at the host key.
    @Test func theRouteReadsTheHostKeyWhereThisMacKnowsIt() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), name = "hub-box.tail1234.ts.net"
        defer { try? FileManager.default.removeItem(at: folder) }
        let cases: [(record: String, line: String, alias: String?)] = [("hub-box", name, name), (name, "100.80.1.2", nil),
                                                                       ("100.80.1.2", "100.80.1.2", nil)]
        for (record, line, alias) in cases {
            let calls = Calls(), hub = Self.hub()
            let route = Self.route(calls, [], folder: folder, run: Self.knownHosts(calls, line), known: [line])
            let model = await CentralVaultModel(hub: hub)
            let target = try await model.hubTarget("hub-box", database: "view-test", record: MachineReach(
                address: record, user: "root", port: 22), status: { status }, route: route)
            let root = InstallTarget(host: "100.80.1.2", user: "root", port: 22, identityFile: route.appKey, hostKeyName: alias)
            #expect(target == root && calls.ssh.count == 1, "\(line)")
            #expect(await MainActor.run { InstallTargets.target(machine: "hub-box", hub: hub) } == root, "\(line)")
            // the install's own `ssh` reads the same line
            let install = CentralVaultRemote.arguments(target: target, program: "true", ledger: route.ledger)
            #expect(try await Self.knownHosts(Calls(), line)("/usr/bin/ssh", install, nil, 60) == Self.rootAnswer, "\(line)")
        }
    }

    /// **A first label is never the name under which the route reads the host key, and where this Mac knows neither the
    /// node's address nor its whole name the words give `ssh root@<the node's address>`** (`HubRootRoute.hostKeyName`;
    /// the Door area's read of 25 November 2026). Bug: the route reads the key of the record's string, a short label
    /// whose line in `known_hosts` can belong to another machine, and keeps root's connection on that word.
    @Test func aFirstLabelIsNeverTheHostKeyName() async throws {
        _ = try await ViewHost.onMainLoop { 0 }
        let status = Self.status, folder = try Self.folder(), hub = Self.hub(), calls = Calls()
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = await CentralVaultModel(hub: hub)
        let words = await Self.stop { try await model.hubTarget("hub-box", database: "view-test", record: MachineReach(
            address: "hub-box", user: "fleet", port: 22), status: { status },
            route: Self.route(calls, [], folder: folder, run: Self.knownHosts(calls, "hub-box"), known: ["hub-box"])) }
        #expect(words?.contains("run ssh root@100.80.1.2 once") == true && calls.ssh.count == 1)
        #expect(calls.ssh.first?.contains("HostKeyAlias=hub-box") == false)
        #expect(await MainActor.run { InstallTargets.target(machine: "hub-box", hub: hub) } == nil)
    }

    /// **The install has a way to the hub's machine with the record's address alone** (`CentralVaultModel.hubOnRecord`),
    /// where the root route tries root. Bug: a hub whose record names an address and no user plans no install, so the
    /// route never runs for it.
    @Test func theInstallHasAWayWithTheRecordsAddressAlone() {
        func own(_ address: String?, _ user: String?) -> VaultHub {
            VaultHub(machine: "hub-box", address: address, ssh: user.map { VaultHub.SSH(user: $0, port: 22) })
        }
        #expect(CentralVaultModel.hubOnRecord(own("100.80.1.2", nil), kept: false))
        #expect(CentralVaultModel.hubOnRecord(own("100.80.1.2", "fleet"), kept: false))
        #expect(CentralVaultModel.hubOnRecord(own(nil, nil), kept: true))
        #expect(!CentralVaultModel.hubOnRecord(own(nil, "root"), kept: false))
    }

    /// **The trust step reads a server as a Mac only when the hub's list and this Mac's own Tailscale both say so**
    /// (`CentralVaultModel.trustTarget`; R2-M1 of the validation of 23 November 2026). Bugs: the hub's word "mac" alone
    /// lets the record's user in, so on a Linux server that the hub calls a Mac the step logs in as an agent's OS user,
    /// whose forced command prints the agent's key, and the Mac pins it; the step reads the `OS` of another node than
    /// the one that it names; a Mac by both words loses the read as the agents' user; the Mac server pin's guard gets no
    /// `OS`, so a Mac that the hub calls Linux gets no record at its first pin.
    @Test func theTrustStepReadsAServerAsAMacOnlyByBothWords() async throws {
        _ = try await ViewHost.onMainLoop { 0 }          // the test's defaults, before anything reads them
        let status = #"""
        {"BackendState": "Running",
         "Self": {"DNSName": "owner-mac.tail1234.ts.net.", "TailscaleIPs": ["100.70.0.1"], "OS": "macOS"},
         "Peer": {"a": {"DNSName": "web-box.tail1234.ts.net.", "TailscaleIPs": ["100.80.1.3"], "OS": "linux"},
                  "b": {"DNSName": "studio-1.tail1234.ts.net.", "TailscaleIPs": ["100.80.1.4"], "OS": "macOS"}}}
        """#
        let model = await CentralVaultModel(hub: Self.hub())
        await #expect(throws: (any Error).self) {
            try await model.trustTarget("web-box", kind: "mac", database: "view-test", record: MachineReach(
                address: "100.80.1.3", user: "fleet-writer", port: 22), status: { status })
        }
        let linux = try await model.trustTarget("web-box", kind: "mac", database: "view-test", record: MachineReach(
            address: "100.80.1.3", user: "root", port: 22), status: { status })
        let mac = try await model.trustTarget("studio-1", kind: "mac", database: "view-test", record: MachineReach(
            address: "100.80.1.4", user: "owner-example", port: 22), status: { status })
        #expect(!linux.mac && !linux.target.macServer)
        #expect(mac.mac && mac.target.macServer && !mac.target.becomeRoot && mac.target.user == "owner-example")
        // a record of root of a server that is not the hub offers the owner's own keys, as before the hub's root route:
        // owner mode, with no key file alone (the Vault area's review of 25 November 2026: bug, each root record offers
        // this Mac's own key alone, and a server whose root holds only the owner's personal key refuses each step)
        let owners = CentralVaultRemote.arguments(target: linux.target, program: "true", ledger: SSHKeyLedger())
        #expect(linux.target.identityFile == nil && !owners.contains("-i") && !owners.contains("IdentitiesOnly=yes")
                && !owners.starts(with: ["-F", "/dev/null"]))
        // the Mac server pin's guard takes the node's own `OS` from this same read (`MacVaultPin`)
        #expect(linux.os == ["linux"] && mac.os == ["macOS"])
    }

    /// **A closer look keeps no connection with a user of the fleet's record that is not root**
    /// (`MachineChecksModel.keeps`; M1 of the validation of 23 November 2026), also when he enters it again unchanged;
    /// root, a user that he gave, and a connection kept before are kept. Bug: the page keeps the record's `fleet`, and
    /// every root step of this Mac then takes that kept connection as it is, in a session whose output that user's own
    /// `authorized_keys` decides.
    @Test func aCloserLookKeepsNoUserOfTheRecordThatIsNotRoot() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            @MainActor func page(_ user: String) -> MachineChecksModel {
                let model = MachineChecksModel(machine: "web-box", hub: Self.hub(), kind: .linuxWorker, linux: true)
                model.fleetSays(MachineReach(address: "100.80.1.3", user: user, port: 22))
                return model
            }
            let record = page("fleet"), root = page("root"), given = page("fleet")
            given.asksForTheMachine = true
            given.user = "admin"
            let hub = Self.hub()
            InstallTargets.remember(InstallTarget(host: "100.80.1.3", user: "fleet"), machine: "web-box", hub: hub,
                                    writer: .owner)
            let kept = MachineChecksModel(machine: "web-box", hub: hub, kind: .linuxWorker, linux: true)
            kept.fleetSays(MachineReach(address: "100.80.1.3", user: "fleet", port: 22))
            return [record.keeps(record.target), root.keeps(root.target), given.keeps(given.target), kept.keeps(kept.target)]
        }
        #expect(seen == [false, true, true, true])
    }

    /// **A connection that the hub's record gave is no route of a proof, and replaces no connection of another writer**
    /// (`MachineChecksModel.writer` and `keeps`, `InstallTargets.remember` and `routes`,
    /// `OwnerMacKeyRegistration.proofTarget`; the Door area's read of bind-tools round 14, MUST 1). Door's attack: the
    /// hub reports a server web-box at root@100.80.1.3:22, a closer look on it keeps that connection, the hub then
    /// names web-box as its own server, and the proof runs as root there. Now the look's connection is the record's: it
    /// is kept only at a host that this Mac had met, the route of a proof never takes it and goes to the install's
    /// connection at the hub's number 100.80.1.2, and a look that moves the install's public host to the record's
    /// address replaces no entry. Bugs: the proof takes the hub's word for which machine is its server; a closer look
    /// writes over the install's connection.
    @Test func aConnectionThatTheHubsRecordGaveIsNoRouteOfAProof() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let hub = Self.hub(), number = "100.80.1.2"
            InstallTargets.remember(InstallTarget(host: number), machine: "hub-box", hub: hub, writer: .install)
            let look = MachineChecksModel(machine: "web-box", hub: hub, kind: .linuxWorker, linux: true)
            look.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 22))
            var seen = [look.writer(of: look.target)?.rawValue ?? "none", "\(look.keeps(look.target, met: false))",
                        "\(look.keeps(look.target, met: true))"]
            InstallTargets.remember(look.target, machine: "web-box", hub: hub, writer: look.writer(of: look.target))
            seen.append(OwnerMacKeyRegistration.proofTarget(InstallTargets.routes(hub: hub), number: number)?.host
                        ?? "none")
            let alone = Self.hub()
            InstallTargets.remember(look.target, machine: "hub-box", hub: alone, writer: .record)
            seen.append(OwnerMacKeyRegistration.proofTarget(InstallTargets.routes(hub: alone), number: "100.80.1.3")?
                .host ?? "none")
            // the install's public host, which a closer look moves to the private address of the hub's record
            let other = Self.hub()
            InstallTargets.remember(InstallTarget(host: "203.0.113.9"), machine: "hub-box", hub: other,
                                    writer: .install)
            let moved = MachineChecksModel(machine: "hub-box", hub: other, kind: .linuxWorker, linux: true)
            moved.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 22))
            seen += [moved.target.host, moved.writer(of: moved.target)?.rawValue ?? "none"]
            InstallTargets.remember(moved.target, machine: "hub-box", hub: other,
                                    writer: moved.writer(of: moved.target))
            seen += [InstallTargets.target(machine: "hub-box", hub: other)?.host ?? "none",
                     InstallTargets.writer(machine: "hub-box", hub: other)?.rawValue ?? "none"]
            return seen
        }
        #expect(seen == ["record", "false", "true", "100.80.1.2", "none", "100.80.1.3", "record", "203.0.113.9",
                         "install"])
    }

    /// The pages of the look test, kept from one turn of the main loop to the next.
    @MainActor private static var looks: [MachineChecksModel] = []

    /// A line at the end of `file`, which is made when it is not there.
    private static func append(_ line: String, to file: String) {
        guard let handle = FileHandle(forWritingAtPath: file) else {
            FileManager.default.createFile(atPath: file, contents: Data((line + "\n").utf8))
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
    }

    /// **Every look at a host that the hub's record gave and that this Mac has not met keeps its first key in a
    /// throwaway file of its own, and nothing else** (`MachineChecksModel.run` for Check, Restart and Update; the
    /// coordinator's fix of the Door area's D15-MUST, with Door's conditions, D15-S2 and the NIT of round 16). Through
    /// `run()` with a stand-in `ssh` that writes its arguments and prints a whole answer (the restart's marks and an
    /// empty list of checks), so each look ends well: whether this Mac met the host is read before the first `ssh`;
    /// that `ssh` gets a known_hosts file in a new folder of mode 700 alone, with no `KnownHostsCommand`, `accept-new`
    /// there, no key update and no master connection, in that order and before its destination; the folder is gone
    /// after the look; nothing is kept. A page that opens on a connection kept with no writer looks the same way (the
    /// Door area's D16-S1). A look at a met host reads the owner's own files strictly, with no key update and no master
    /// connection, and at the address of this Mac's own pin it reads that pin alone, under its name; each keeps its
    /// connection, as the record's (the Door area's D17-MUST, fix 1). Bugs: the look's first key goes into the owner's
    /// `known_hosts`, so a second look finds the host met and keeps root there, and every strict root step trusts it
    /// (`let met = true`); the read comes after the first `ssh`; a look at a met host of the record keeps a first key
    /// in his files (`accept-new`).
    @Test func aLookAtAnUnmetHostOfTheRecordKeepsItsKeyInAThrowawayFileAlone() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("looks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let names = ["check", "restart", "update", "met", "kept", "pinned"]
        for name in names {
            let log = folder.appendingPathComponent(name + ".log").path
            let script = folder.appendingPathComponent(name + ".ssh")
            try Data(("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\" >> '\(log)'; case \"$a\" in "
                      + "UserKnownHostsFile=*) f=\"${a#UserKnownHostsFile=}\"; printf 'mode=%s\\n' "
                      + "\"$(stat -f %Lp \"$(dirname \"$f\")\")\" >> '\(log)';; esac; done\n"
                      + "printf 'end\\n' >> '\(log)'\nprintf 'marked\\nFLEET_BOOTED\\n[]\\n'\n").utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        }
        let hub = Self.hub(), paths = folder.path
        let pin = OwnerMacKeyRegistration.Pin(origin: "203.0.113.9", address: "100.80.1.3", port: nil,
                                              file: paths + "/pins/known_hosts")
        _ = try await ViewHost.onMainLoop { () -> Bool in
            // a connection kept with no writer, as an older build's closer look kept one from the record (D16-S1)
            InstallTargets.remember(InstallTarget(host: "100.80.1.3"), machine: "web-kept", hub: hub, writer: nil)
            // this Mac's own install at the pin's origin, so the pin is this Mac's own
            InstallTargets.remember(InstallTarget(host: "203.0.113.9"), machine: "web-origin", hub: hub,
                                    writer: .install)
            Self.looks = names.map { name in
                let look = MachineChecksModel(machine: "web-\(name)", hub: hub, kind: .linuxWorker, linux: true,
                                              pins: { name == "pinned" ? [pin] : [] })
                look.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 22))
                look.ssh = paths + "/" + name + ".ssh"
                let log = paths + "/" + name + ".log"
                look.met = { _ in
                    Self.append("known " + (FileManager.default.fileExists(atPath: log) ? "after" : "before"), to: log)
                    return name == "met" || name == "pinned"
                }
                return look
            }
            Self.looks[0].check(hub: hub)
            Self.looks[1].restart(hub: hub)
            Self.looks[2].update(agent: "ada", hub: hub)
            Self.looks[3].check(hub: hub)
            Self.looks[4].check(hub: hub)
            Self.looks[5].check(hub: hub)
            return true
        }
        for _ in 0..<400 {
            let busy = try await ViewHost.onMainLoop { () -> Bool in
                Self.looks.contains { $0.reading || $0.restarting != nil || $0.updating != nil }
            }.seen
            if !busy { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        // who wrote each kept entry: an entry of the record is in the list of routes alone (`InstallTargets.target`
        // gives none)
        let (kept, _) = try await ViewHost.onMainLoop { () -> [String] in
            names.map { InstallTargets.writer(machine: "web-\($0)", hub: hub)?.rawValue
                ?? (InstallTargets.target(machine: "web-\($0)", hub: hub) == nil ? "none" : "no writer") }
                + Self.looks.map { $0.failure ?? $0.updateFailure ?? "well" }
        }
        #expect(kept == ["none", "none", "none", "record", "no writer", "record"] + Array(repeating: "well", count: 6))
        for name in names {
            let lines = try String(contentsOfFile: folder.appendingPathComponent(name + ".log").path, encoding: .utf8)
                .split(separator: "\n").map(String.init)
            #expect(lines.first == "known before", "\(name)")
            let file = lines.first { $0.hasPrefix("UserKnownHostsFile=") }.map { String($0.dropFirst(19)) }
            // a met host: no first key anywhere, no key update and no master connection; the owner's own files read
            // strictly, or this Mac's own pin alone, under its name
            guard name != "met" && name != "pinned" else {
                #expect(!lines.contains("StrictHostKeyChecking=accept-new")
                        && lines.contains("StrictHostKeyChecking=yes")
                        && ["UpdateHostKeys=no", "ControlMaster=no", "ControlPath=none"].allSatisfy(lines.contains),
                        "\(name)")
                #expect(file == (name == "met" ? nil : pin.file), "\(name)")
                #expect(lines.contains("HostKeyAlias=203.0.113.9@100.80.1.3") == (name == "pinned"), "\(name)")
                continue
            }
            let used = try #require(file, "\(name)")
            #expect(used.hasSuffix("/known_hosts") && used.contains("founderizer-look-") && !used.contains("/.ssh/"))
            let lookFolder = URL(fileURLWithPath: used).deletingLastPathComponent().path
            #expect(!FileManager.default.fileExists(atPath: lookFolder))       // gone with the look
            #expect(lines.contains("mode=700"), "\(name)")
            // the first ssh's own options, in their order, and each before the destination
            let first = Array(lines.prefix { $0 != "end" })
            // (an app-mode call puts its own ControlMaster=no and ControlPath=none first: `SSHCall.rules`)
            let order = ["UserKnownHostsFile=\(used)", "GlobalKnownHostsFile=/dev/null", "KnownHostsCommand=none",
                         "StrictHostKeyChecking=accept-new", "UpdateHostKeys=no", "root@100.80.1.3"]
            let places = order.map { first.firstIndex(of: $0) ?? -1 }
            #expect(!places.contains(-1) && places == places.sorted(), "\(name): \(places)")
            for option in ["StrictHostKeyChecking=", "UserKnownHostsFile=", "ControlMaster=", "ControlPath="] {
                #expect(first.filter { $0.hasPrefix(option) }.count == 1, "\(name): \(option)")
            }
            for option in ["ControlMaster=no", "ControlPath=none"] {
                #expect((first.firstIndex(of: option) ?? Int.max) < places.last ?? -1, "\(name): \(option)")
            }
        }
        // the strict root steps of a met host read the owner's own files, strictly
        #expect(InstallTarget(host: "100.80.1.3").hostKeyOptions(strict: true) == ["-o", "StrictHostKeyChecking=yes"])
    }

    /// **A look at a met host of the record reads its key under the name and at the port of this Mac's own records**
    /// (`MachineChecksModel.lookTarget`; the Vault area's N1 and N3 of bind-tools round 18): under the name under
    /// which this Mac's root route knows the key (its MagicDNS name), and at the port of this Mac's own pin; a host
    /// that it has not met reads the look's throwaway file, and with no folder no look runs; a host that is not the
    /// record's runs as the page gives it. Bugs: a Check of the hub's own server, met only by the root route, reads the
    /// key under its address, which this Mac does not know there, and fails with "connect once from Terminal"; a look
    /// at a pin's address goes to the record's port, where the pin's key is not.
    @Test func aMetLookReadsTheKeyUnderThisMacsOwnNameAndPort() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [InstallTarget?] in
            let hub = Self.hub(), look = URL(fileURLWithPath: "/tmp/founderizer-look-AbCd", isDirectory: true)
            InstallTargets.remember(InstallTarget(host: "100.80.1.2", hostKeyName: "hub-box.tail1234.ts.net"),
                                    machine: "hub-box", hub: hub, writer: .rootRoute)
            InstallTargets.remember(InstallTarget(host: "203.0.113.9"), machine: "web-origin", hub: hub,
                                    writer: .install)
            let pins = [OwnerMacKeyRegistration.Pin(origin: "203.0.113.9", address: "100.80.1.3", port: 2222,
                                                    file: "/pins/known_hosts")]
            func used(_ host: String, record: Bool = true, met: Bool = true, look: URL? = nil) -> InstallTarget? {
                MachineChecksModel.lookTarget(InstallTarget(host: host), ofRecord: record, met: met, hub: hub,
                                              pins: pins, look: look)
            }
            return [used("100.80.1.2"), used("100.80.1.3"), used("100.80.1.4", met: false, look: look),
                    used("100.80.1.4", met: false), used("100.80.1.4", record: false)]
        }
        let routed = try #require(seen[0]), pinned = try #require(seen[1])
        #expect(routed.hostKeyName == "hub-box.tail1234.ts.net" && routed.ownHostKeys == .strict)
        #expect(routed.hostKeyOptions(strict: false) == [
            "-o", "StrictHostKeyChecking=yes", "-o", "HostKeyAlias=hub-box.tail1234.ts.net", "-o", "UpdateHostKeys=no",
            "-o", "ControlMaster=no", "-o", "ControlPath=none"])
        #expect(pinned.port == 2222 && pinned.hostKeyName == "203.0.113.9@100.80.1.3"
                && pinned.ownHostKeys == .pinned("/pins/known_hosts"))
        #expect(seen[2]?.ownHostKeys == .look("/tmp/founderizer-look-AbCd/known_hosts"))
        #expect(seen[3] == nil)
        #expect(seen[4] == InstallTarget(host: "100.80.1.4"))
    }

    /// **This Mac has met a host of the record only by its own records** (`MachineChecksModel.metByOwnRecords`; the
    /// coordinator's decision (a) of bind-tools round 17): a connection at that host that the install, the owner or the
    /// root route kept, or a pin of the owner tools that names it as its address, only beside this Mac's own install at
    /// the pin's origin (`InstallTargets.ownPins`; the Door area's D17-MUST, fix 2); never a connection of the record,
    /// nor a pin alone, nor a pin beside the owner's connection, nor anything else. Bugs: a line that one call of a
    /// steered session wrote into the owner's known_hosts makes the host met, and the next Check keeps root there; the
    /// pin that the same call writes (`add_machine` with a host that the session chose: "<host>@<the address that host
    /// prints>") makes its origin or that address met.
    @Test func aHostOfTheRecordIsMetOnlyByThisMacsOwnRecords() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [Bool] in
            let hub = Self.hub(), y = InstallTarget(host: "100.80.1.3"), origin = InstallTarget(host: "203.0.113.9")
            let pins = [OwnerMacKeyRegistration.Pin(origin: "203.0.113.9", address: "100.80.1.3", port: nil,
                                                    file: "/pins")]
            var seen = [MachineChecksModel.metByOwnRecords(y, hub: hub, pins: [])]
            InstallTargets.remember(y, machine: "web-box", hub: hub, writer: .record)
            seen.append(MachineChecksModel.metByOwnRecords(y, hub: hub, pins: []))
            // the pin of a session's call, with no install of this Mac's at its origin: neither its address nor its
            // origin is met
            seen.append(MachineChecksModel.metByOwnRecords(y, hub: hub, pins: pins))
            seen.append(MachineChecksModel.metByOwnRecords(origin, hub: hub, pins: pins))
            // beside the owner's connection at the origin: the origin is met, the pin's address is not
            InstallTargets.remember(origin, machine: "web-origin", hub: hub, writer: .owner)
            seen.append(MachineChecksModel.metByOwnRecords(y, hub: hub, pins: pins))
            // beside this Mac's own install at the origin: its address is met
            InstallTargets.remember(origin, machine: "web-origin", hub: hub, writer: .install)
            seen.append(MachineChecksModel.metByOwnRecords(y, hub: hub, pins: pins))
            for writer in [OwnerMacKeyRegistration.Writer.install, .owner, .rootRoute] {
                let other = Self.hub()
                InstallTargets.remember(y, machine: "first-box", hub: other, writer: writer)
                seen.append(MachineChecksModel.metByOwnRecords(y, hub: other, pins: []))
            }
            return seen
        }
        #expect(seen == [false, false, false, false, false, true, true, true, true])
    }

    /// **The page's own rule of a met host** (`MachineChecksModel.met`, as the page makes it, which every look test
    /// replaces): this Mac's own pins (`pins`), only beside its own install at their origin, and its own connections;
    /// never what the owner's known_hosts files say. Here a known_hosts file of the test knows both hosts, as a call
    /// of `HubRootRoute.knownHost` with no runner of its own reads it (`knownHostsKnowing`; the Door area's SHOULD of
    /// bind-tools rounds 18 and 19, the coordinator's validator's BT19-S2). Bug: the page's rule is not
    /// `metByOwnRecords` with this Mac's own pins (a pin alone, any known_hosts line, as round 16's rule read them, or
    /// every host counts), and the next Check of a host of the record keeps root there.
    @Test func thePagesOwnRuleOfAMetHostIsThisMacsOwnRecords() async throws {
        let hub = Self.hub(), y = InstallTarget(host: "100.80.1.3")
        let pin = OwnerMacKeyRegistration.Pin(origin: "203.0.113.9", address: "100.80.1.3", port: nil, file: "/pins")
        // before the page is made, so that a page that takes the reader at its start reads the file too
        let putBack = try Self.knownHostsKnowing(["100.80.1.3", "100.80.1.4"])
        defer { putBack() }
        // the file knows both hosts, as a call with no runner of its own reads it
        #expect(await HubRootRoute.knownHost("100.80.1.3", user: "root", port: 22))
        #expect(await HubRootRoute.knownHost("100.80.1.4", user: "root", port: 22))
        let (look, _) = try await ViewHost.onMainLoop {
            MachineChecksModel(machine: "web-box", hub: hub, kind: .linuxWorker, linux: true, pins: { [pin] })
        }
        let met = await MainActor.run { look.met }
        let bare = await met(y), other = await met(InstallTarget(host: "100.80.1.4"))
        _ = try await ViewHost.onMainLoop {
            InstallTargets.remember(InstallTarget(host: "203.0.113.9"), machine: "web-origin", hub: hub,
                                    writer: .install)
        }
        let after = await met(y), otherAfter = await met(InstallTarget(host: "100.80.1.4"))
        #expect([bare, after, other, otherAfter] == [false, true, false, false])
    }

    /// **A known_hosts file of the test that knows `hosts`, as a call of `HubRootRoute.knownHost` with no runner of
    /// its own reads it** (`knownHostsRunner`: `ssh -G` and `ssh-keygen -F` answer from that file for those hosts
    /// alone, and every other call goes on to the runner of before; the Door area's SHOULD of bind-tools rounds 18 and
    /// 19, the coordinator's validator's BT19-S2). It gives what puts the runner of before back and removes the file.
    /// A test calls it before it makes a page, so that a rule that reads the owner's known_hosts when `met` is called,
    /// in `run()`, or with a reader taken at the end of `init`, reads this file in each case.
    private static func knownHostsKnowing(_ hosts: Set<String>) throws -> @Sendable () -> Void {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("known-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("known_hosts").path
        try hosts.sorted().map { "\($0) ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleKnownHostKey\n" }.joined()
            .write(toFile: file, atomically: true, encoding: .utf8)
        let before = HubRootRoute.knownHostsRunner
        HubRootRoute.knownHostsRunner = { program, arguments, stdin, timeout in
            if program == "/usr/bin/ssh", arguments.first == "-G", let host = arguments.last, hosts.contains(host) {
                return LocalShell.Answer(status: 0, output: "userknownhostsfile \(file)\n")
            }
            if program == "/usr/bin/ssh-keygen", arguments.count == 4, arguments[0] == "-F",
               hosts.contains(arguments[1]), arguments[3] == file {
                let lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n")
                let holds = lines.contains { $0.hasPrefix(arguments[1] + " ") }
                return LocalShell.Answer(status: holds ? 0 : 1, output: "")
            }
            return try await before(program, arguments, stdin, timeout)
        }
        return {
            HubRootRoute.knownHostsRunner = before
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// **The whole chain of the coordinator's validator (BT16-M1 of bind-tools round 16) reaches no root step**: a
    /// steered session names a host Y in one call of a tool (whose first key the owner tools keep in their own file:
    /// `test_owner_mcp.py`), a hub that is broken into names Y for the server web-box, the owner presses Check on
    /// web-box, and a root step of web-box then takes no connection to Y (`MachineChecksModel.run` with the rule of
    /// `metByOwnRecords`, `InstallTargets.target`; the coordinator's decisions (a) and (b) of round 17). The same call
    /// left a pin "Y@Y's address" in the owner tools' file, which the page reads with its own rule (`pins`; the Door
    /// area's D17-MUST). The owner's known_hosts knows Y (`knownHostsKnowing`, as an old line of the owner tools can),
    /// which the page counts nowhere (the coordinator's validator's BT19-S2). The look ends well over a throwaway
    /// known_hosts and keeps nothing; and a connection of the record that a look kept before (writer `record`) is no
    /// connection of any step, nor a name, nor a root key. Bugs: the Check keeps root@Y, and the vault's steps and the
    /// owner's access line run as root on Y; a read of the owner's known_hosts in `run()` makes Y met, and the look
    /// then trusts the key that it holds.
    @Test func aSteeredHostOfTheRecordReachesNoRootStep() async throws {
        let putBack = try Self.knownHostsKnowing(["100.80.1.3"])
        defer { putBack() }
        #expect(await HubRootRoute.knownHost("100.80.1.3", user: "root", port: 22))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("chain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = folder.appendingPathComponent("ssh.log").path, script = folder.appendingPathComponent("ssh")
        try Data(("#!/bin/sh\nfor a in \"$@\"; do printf '%s\\n' \"$a\" >> '\(log)'; done\n"
                  + "printf 'end\\n' >> '\(log)'\nprintf '[]\\n'\n").utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let hub = Self.hub(), path = script.path
        _ = try await ViewHost.onMainLoop { () -> Bool in
            // the pin that the session's call wrote: Y, and the address that Y printed for itself
            let pin = OwnerMacKeyRegistration.Pin(origin: "100.80.1.3", address: "100.80.1.3", port: nil,
                                                  file: "/pins/known_hosts")
            let look = MachineChecksModel(machine: "web-box", hub: hub, kind: .linuxWorker, linux: true,
                                          pins: { [pin] })
            look.fleetSays(MachineReach(address: "100.80.1.3", user: "root", port: 22))
            look.ssh = path
            Self.looks = [look]
            look.check(hub: hub)
            return true
        }
        for _ in 0..<400 {
            if !(try await ViewHost.onMainLoop { Self.looks.contains { $0.reading } }.seen) { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            var seen = [Self.looks[0].failure ?? "well",
                        InstallTargets.target(machine: "web-box", hub: hub)?.host ?? "none"]
            // an entry of the record that a look kept before is no connection of any step
            InstallTargets.remember(InstallTarget(host: "100.80.1.3", identityFile: "/keys/id"), machine: "web-box",
                                    hub: hub, writer: .record)
            seen += [InstallTargets.target(machine: "web-box", hub: hub)?.host ?? "none",
                     InstallTargets.hosts(hub: hub)["web-box"] ?? "none", "\(InstallTargets.rootKeys(hub: hub))"]
            return seen
        }
        #expect(seen == ["well", "none", "none", "none", "[]"])
        let lines = try String(contentsOfFile: log, encoding: .utf8)
        #expect(lines.contains("founderizer-look-") && !lines.contains("/.ssh/known_hosts"))
    }

    /// **A kept connection keeps its writer when its server is renamed, and a look that leaves it unchanged keeps that
    /// writer** (`InstallTargets.move`, `MachineChecksModel.writer`; the Door area's NITs of round 15). Bugs: a renamed
    /// server's install becomes a connection of no writer; a closer look of the root route's connection marks it the
    /// owner's or the record's.
    @Test func aConnectionKeepsItsWriterThroughARenameAndAnUnchangedLook() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let hub = Self.hub()
            InstallTargets.remember(InstallTarget(host: "100.80.1.2"), machine: "hub-box", hub: hub, writer: .rootRoute)
            InstallTargets.move("hub-box", to: "hub-one", hub: hub)
            let look = MachineChecksModel(machine: "hub-one", hub: hub, kind: .linuxWorker, linux: true)
            look.fleetSays(MachineReach(address: "100.80.1.2", user: "root", port: 22))
            return [InstallTargets.writer(machine: "hub-one", hub: hub)?.rawValue ?? "none",
                    look.writer(of: look.target)?.rawValue ?? "none"]
        }
        #expect(seen == ["root-route", "root-route"])
    }

    /// **The sweep chooses a proof's route from every connection that this Mac keeps for the hub** (`OwnerKeyModel
    /// .routes`; the Door area's NIT of round 15): the install's connection at the hub's number under a name that the
    /// hub's list does not give counts, and the record's connection under the name of the hub's own server does not.
    /// Bug: the sweep filters the connections by the name in the hub's list again, so a hub that renames its server, or
    /// names another one, decides which connection proves its key.
    @Test func theSweepChoosesAProofsRouteFromEveryKeptConnection() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> [String] in
            let hub = Self.hub()
            InstallTargets.remember(InstallTarget(host: "100.80.1.3"), machine: "hub-box", hub: hub, writer: .record)
            InstallTargets.remember(InstallTarget(host: "100.80.1.2"), machine: "first-box", hub: hub, writer: .install)
            let routes = OwnerKeyModel.routes(hub: hub)
            return routes.map(\.target.host).sorted()
                + [OwnerMacKeyRegistration.proofTarget(routes, number: "100.80.1.2")?.host ?? "none"]
        }
        #expect(seen == ["100.80.1.2", "100.80.1.3", "100.80.1.2"])
    }
}
