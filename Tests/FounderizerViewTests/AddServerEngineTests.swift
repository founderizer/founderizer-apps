import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **One press of Add server's "Make the server"** (F3 of the owner's feedback of 22 November 2026, piece 2), through the
/// engine that the page calls: a stand-in hub, and a provider's stand-in that counts the calls. The app's real build runs
/// up to its wait for the new server, with no keychain, no key file, no network of this Mac and no real provider.
@Suite(.serialized, .timeLimit(.minutes(10))) struct AddServerEngineTests {
    /// **Akamai's API as one server needs it**: two plans that fit, free in each region, a firewall and one Linode. It
    /// keeps each call. Synthetic data only.
    private final class ProviderCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        /// Akamai refuses the Linode itself, in its own words, after the firewall was made.
        let refuses: Bool

        init(refuses: Bool = false) { self.refuses = refuses }

        func count(_ call: String) -> Int { lock.withLock { kept.filter { $0 == call }.count } }

        var exchange: ProviderExchange {
            { [self] request in
                let url = request.url!
                let call = "\(request.httpMethod ?? "GET") \(url.path)"
                lock.withLock { kept.append(call) }
                let refused = refuses && call == "POST /v4/linode/instances"
                return (Data((refused ? #"{"errors":[{"reason":"The region has no room."}]}"# : Self.answer(call)).utf8),
                        HTTPURLResponse(url: url, statusCode: refused ? 400 : 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        private static func answer(_ call: String) -> String {
            if call.hasSuffix("/availability") {
                return #"[{"region":"x","plan":"g6-standard-1","available":true},"#
                    + #"{"region":"x","plan":"g6-standard-2","available":true}]"#
            }
            switch call {
            case "GET /v4/linode/types":
                return #"{"data":[{"id":"g6-standard-1","label":"x","class":"standard","vcpus":1,"memory":2048,"disk":51200,"#
                    + #""price":{"hourly":0.0075,"monthly":12.0},"region_prices":[],"successor":null},"#
                    + #"{"id":"g6-standard-2","label":"x","class":"standard","vcpus":2,"memory":4096,"disk":81920,"#
                    + #""price":{"hourly":0.036,"monthly":24.0},"region_prices":[],"successor":null}],"page":1,"pages":1}"#
            case "POST /v4/networking/firewalls": return #"{"id":88712,"label":"x","status":"enabled"}"#
            case "POST /v4/linode/instances":
                return #"{"id":4711,"label":"x","status":"provisioning","ipv4":["198.51.100.88"]}"#
            case "GET /v4/linode/instances/4711": return #"{"id":4711,"status":"running","ipv4":["198.51.100.88"]}"#
            default: return "{}"
            }
        }
    }

    /// A provider's token of a test: no keychain.
    private struct TestToken: CredentialShelf {
        func read() -> Data? { Data("NOTAREALTOKEN0123456789".utf8) }
        func keep(_ data: Data) throws {}
    }

    @MainActor private final class Ended { var press = false }

    /// The names that a test's join key was minted for.
    private final class Mints: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    /// What one press came to: the servers that the provider was asked for, the build's stage, the line over the press,
    /// and the servers that this Mac then kept as made for its hub.
    private struct Pressed: Sendable {
        let posts: Int
        let makes: Bool
        let words: String?
        let kept: [String: String]
        /// The line over the press has the kind of a build with no reading of the network (`NoNetworkReading`).
        var noReading = false
    }

    /// This Mac's network as a reading of it now gives it: Tailscale runs, this Mac is online, and no other device is
    /// there (`FleetOnTailscale.live`). Synthetic data only.
    private static let live = #"{"BackendState":"Running","Self":{"DNSName":"macbook.tail1234.ts.net.","Online":true},"Peer":{}}"#

    /// One press, with a hub that answers or one that nobody runs (port 9 of this Mac). `heard` runs as the hub's list
    /// comes, `goesOn` is the page's answer, `refuses` makes the provider refuse the server, and `network` is this
    /// Mac's network at each read.
    private static func press(hubAnswers: Bool, goesOn: Bool = true, refuses: Bool = false,
                              heard: @escaping @MainActor @Sendable (FleetCloudModel) -> Void = { _ in },
                              network: @escaping @Sendable () async -> String? = { AddServerEngineTests.live },
                              joinKey: @escaping @Sendable (String) async throws -> String = { _ in
                                  "tskey-auth-kAUTH1234CNTRL-notarealkey" })
        async throws -> Pressed {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> Pressed in
            let state = try ViewHost.reading(needs: [], features: [])
            var store = ViewHost.store(state)
            let hub = try LoopbackHub(state: Data("{}".utf8))
            hub.give(Data(#"{"db":"\#(state.db)","time":0,"servers":[]}"#.utf8), at: "/ui/servers")
            defer { hub.stop() }
            if hubAnswers {
                AppDefaults.store.set(hub.address, forKey: "hubAddress")
                store = FleetStore()
                store.state = state
            }
            let calls = ProviderCalls(refuses: refuses)
            let model = FleetCloudModel(outside: .init(
                servers: { CloudServers(provider: $0, exchange: calls.exchange, shelf: TestToken(), pause: { _ in }) },
                publicKey: { "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAo/DN+NoNbdAzU3DYGLTD7ne5vXT9bm+oEyoiacxwWg founderizer-test" },
                joinKey: joinKey, network: network, pause: { _ in }))
            let engine = AddServerEngine(store: store, model: model)
            defer { model.cancel() }                                // the build's wait for the server ends with the test
            model.open(.akamai, use: .agent, lists: false)
            guard ViewHost.turn(15, until: { model.offer != nil }) else {
                throw ViewHost.Missing(description: "the provider's offer did not come")
            }
            let ended = Ended()
            Task {
                await engine.press(heard: { _ in heard(model) }, goesOn: { goesOn }, then: { _ in })
                ended.press = true
            }
            guard ViewHost.turn(15, until: { ended.press }) else {
                throw ViewHost.Missing(description: "the press did not end")
            }
            // A press that makes a server began its build before it ended: the build goes on to the provider's answer.
            let makes = model.stage != .choosing
            if makes { ViewHost.turn(15) { model.stage == .joining || model.stopped != nil } }
            return Pressed(posts: calls.count("POST /v4/linode/instances"), makes: makes, words: model.failure,
                           kept: MadeServers.kept(hub: store.hub), noReading: model.pressLine?.base is NoNetworkReading)
        }
        #expect(screen.stayedHis)
        return seen
    }

    /// **A new network key only for a Contabo server that has not joined** (`FleetCloudModel.rekey`, which the build
    /// hands to `createServer`): Contabo can make a server after the first key's hour, and its system then goes again
    /// with a new key. A server that this Mac's network or the tailnet's own list has under its name joined already
    /// and keeps its system; a list that cannot be read gives no key either; another provider gets none. A build that
    /// lost the key (a server that never joins) or that installs a joined server again (its node gone, a second name)
    /// fails here.
    @Test func aNewKeyOnlyForAContaboServerThatHasNotJoined() async throws {
        let mints = Mints()
        func outside(_ network: String, listed: @escaping @Sendable (String, Date) async throws -> JoinedDevice?)
            -> FleetCloudModel.Outside {
            FleetCloudModel.Outside(servers: { CloudServers(provider: $0, shelf: TestToken()) }, publicKey: { "" },
                                    joinKey: { mints.add($0); return "tskey-auth-kNEW1234CNTRL-notarealkey" },
                                    network: { network }, listed: listed)
        }
        let empty = #"{"Peer":{}}"#
        let joined = #"{"Peer":{"a":{"DNSName":"worker-5.tail1234.ts.net.","TailscaleIPs":["100.64.0.5"],"Online":false,"HostName":"worker-5"}}}"#
        // Tailscale names a second device of one host name worker-5-1: the host name that it gave is the server's.
        let second = #"{"Peer":{"a":{"DNSName":"worker-5-1.tail1234.ts.net.","TailscaleIPs":["100.64.0.6"],"Online":true,"HostName":"worker-5"}}}"#
        let since = Date()
        let none: @Sendable (String, Date) async throws -> JoinedDevice? = { _, _ in nil }
        #expect(FleetCloudModel.rekey(.hetzner, name: "worker-5", since: since, outside: outside(empty, listed: none)) == nil)
        #expect(FleetCloudModel.rekey(.hostinger, name: "worker-5", since: since, outside: outside(empty, listed: none)) == nil)
        let seen = try #require(FleetCloudModel.rekey(.contabo, name: "worker-5", since: since, outside: outside(joined, listed: none)))
        #expect(try await seen() == nil)
        let renamed = try #require(FleetCloudModel.rekey(.contabo, name: "worker-5", since: since, outside: outside(second, listed: none)))
        #expect(try await renamed() == nil)
        let listed = try #require(FleetCloudModel.rekey(.contabo, name: "worker-5", since: since, outside: outside(empty) { name, _ in
            JoinedDevice(name: name, addresses: ["100.64.0.5"])
        }))
        #expect(try await listed() == nil)
        let reads = Mints()
        let unread = try #require(FleetCloudModel.rekey(.contabo, name: "worker-5", since: since, outside: outside(empty) { name, _ in
            reads.add(name)
            throw URLError(.notConnectedToInternet)
        }))
        #expect(try await unread() == nil && reads.all.count == 2)
        #expect(mints.all.isEmpty)
        let fresh = try #require(FleetCloudModel.rekey(.contabo, name: "worker-5", since: since, outside: outside(empty, listed: none)))
        #expect(try await fresh() == "tskey-auth-kNEW1234CNTRL-notarealkey" && mints.all == ["worker-5"])
    }

    /// **Contabo's API and its OAuth server as one purchase needs them**: an empty account, Ubuntu 24.04, this app's key
    /// as a secret, and a server that stays in Contabo's making until the test lets it run. It keeps each call.
    /// Synthetic data only.
    private final class ContaboCalls: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: [String] = []
        private var up = false
        /// The test's clock, which each pause of the wait moves.
        private var time = Date(timeIntervalSince1970: 1_790_000_000)
        let start = Date(timeIntervalSince1970: 1_790_000_000)

        func count(_ call: String) -> Int { lock.withLock { kept.filter { $0 == call }.count } }
        func run() { lock.withLock { up = true } }
        var now: Date { lock.withLock { time } }
        func pass(_ duration: Duration) { lock.withLock { time += TimeInterval(duration.components.seconds) } }

        var exchange: ProviderExchange {
            { [self] request in
                let url = request.url!
                let call = "\(request.httpMethod ?? "GET") \(url.path)"
                let running = lock.withLock { kept.append(call); return up }
                return (Data(Self.answer(call, running: running).utf8),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }

        private static func page(_ items: String) -> String { #"{"_pagination":{"totalPages":1},"data":\#(items)}"# }

        private static func answer(_ call: String, running: Bool) -> String {
            switch call {
            case "POST /auth/realms/contabo/protocol/openid-connect/token": #"{"access_token":"access-1","expires_in":300}"#
            case "GET /v1/compute/images": page(#"[{"imageId":"img-2404","name":"ubuntu-24.04"}]"#)
            case "POST /v1/secrets": page(#"[{"secretId":61}]"#)
            case "POST /v1/compute/instances": page(#"[{"instanceId":9300303}]"#)
            case "GET /v1/compute/instances/9300303":
                page(running ? #"[{"instanceId":9300303,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.33"}}}]"#
                     : #"[{"instanceId":9300303,"status":"provisioning"}]"#)
            case "PUT /v1/compute/instances/9300303": page(#"[{"instanceId":9300303}]"#)
            default: page("[]")             // the account's instances, and its secrets of this key's name
            }
        }
    }

    /// Contabo's four values of a test: no keychain.
    private struct ContaboValues: CredentialShelf {
        func read() -> Data? {
            Data(#"{"clientID":"INT-1234567","clientSecret":"notarealsecret0123456789","password":"notarealpassword","user":"you@example.com"}"#.utf8)
        }
        func keep(_ data: Data) throws {}
    }

    /// **A Contabo build keeps the paid server's id before its long wait, and a server that ran late gets a new key**
    /// (`FleetCloudModel.build`, which hands `bought` and `rekey` to `createServer`): the build's record holds the id
    /// while Contabo still makes the server, so a quit in the wait of up to six hours keeps a server that Remove can
    /// cancel; and a server that ran 30 minutes after the call gets its system again with a second key. A build that
    /// hands neither (the id lost to a quit, a dead key in a paid server) fails here.
    @Test func aContaboBuildKeepsThePaidServersIdBeforeItsWaitAndGivesALateServerANewKey() async throws {
        /// What the build came to: the record's id during the wait, the keys minted, and the calls.
        struct Seen: Sendable { let idInWait: Bool; let making: Bool; let joining: Bool; let mints: Int; let puts: Int; let buys: Int }
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> Seen in
            let calls = ContaboCalls()
            let mints = Mints()
            let model = FleetCloudModel(outside: .init(
                servers: { CloudServers(provider: $0, exchange: calls.exchange, shelf: ContaboValues(),
                                        zone: TimeZone(identifier: "Europe/Berlin")!,
                                        pause: { calls.pass($0); try await Task.sleep(for: .milliseconds(5)) },
                                        now: { calls.now }) },
                publicKey: { "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAo/DN+NoNbdAzU3DYGLTD7ne5vXT9bm+oEyoiacxwWg founderizer-test" },
                joinKey: { mints.add($0); return "tskey-auth-kAUTH1234CNTRL-notarealkey" },
                network: { Self.live }, listed: { _, _ in nil }))
            defer { model.cancel() }                                // the build's wait for the server ends with the test
            model.open(.contabo, use: .agent, lists: false)
            guard ViewHost.turn(15, until: { model.offer != nil }) else {
                throw ViewHost.Missing(description: "Contabo's offer did not come")
            }
            let pressed = Date().addingTimeInterval(-1)
            model.makeNew { _ in }
            // While Contabo still makes the server, the build's record holds its id already.
            let kept = {
                BuildRecords.shared.all().first { $0.provider == .contabo && $0.serverID == "9300303" && $0.began >= pressed }
            }
            let idInWait = ViewHost.turn(15) { kept() != nil } && kept()?.atProvider == .server
            let making = model.stage == .making
            // Past the margin, the server runs: a second key, and its system again.
            _ = ViewHost.turn(15) { calls.now.timeIntervalSince(calls.start) >= 1800 }
            calls.run()
            let joining = ViewHost.turn(15) { model.stage == .joining }
            return Seen(idInWait: idInWait, making: making, joining: joining, mints: mints.all.count,
                        puts: calls.count("PUT /v1/compute/instances/9300303"), buys: calls.count("POST /v1/compute/instances"))
        }
        #expect(screen.stayedHis)
        #expect(seen.idInWait && seen.making, "the record has no id while Contabo makes the server")
        #expect(seen.joining && seen.mints == 2 && seen.puts == 1 && seen.buys == 1)
    }

    /// **One press makes one server, once the hub answered**, and this Mac keeps it as made for that hub. A move that lost
    /// the build, made it twice or forgot the record ("Use this server" would not know the server again) fails here.
    @Test func onePressAsksTheProviderForOneServer() async throws {
        let pressed = try await Self.press(hubAnswers: true)
        #expect(pressed.posts == 1 && pressed.makes)
        #expect(Array(pressed.kept.values) == ["4711"], "\(pressed.kept)")
        #expect(pressed.words == nil)
        // **With no reading of this Mac's network the press names no server and asks the provider for none**: "not
        // known" is never "free", and a worker-1 that is there would take the new server's install while it costs money.
        let blind = try await Self.press(hubAnswers: true, network: { nil })
        #expect(blind.posts == 0 && blind.words == FleetOnTailscale.offNetwork, "\(String(describing: blind.words))")
        // Its line has that kind, by which the first run's page takes it away at a reading and at the next choice. A
        // build that stopped for another cause has a line of no kind: the page keeps that one until the next press.
        struct NoKey: Error {}
        let keyless = try await Self.press(hubAnswers: true, joinKey: { _ in throw NoKey() })
        #expect(blind.noReading && keyless.posts == 0 && keyless.words != nil && !keyless.noReading)
        // A Tailscale that is still starting: its third read names the server.
        let reads = Mints()
        let late = try await Self.press(hubAnswers: true, network: { reads.add("read"); return reads.all.count < 3 ? nil : Self.live })
        #expect(late.posts == 1 && late.words == nil)
    }

    /// **A server that its provider refused leaves no name with no id among the servers that this Mac made**
    /// (`MadeServers`): the press keeps the name before the call, and an entry with no id holds every server of that
    /// name in the account (`MadeServers.holds`), another fleet's too, which "Use this server" would then install as
    /// this fleet's. A build that keeps the entry after a call that left nothing at the provider fails here.
    @Test func aServerThatItsProviderRefusedLeavesNoNameBehind() async throws {
        let refused = try await Self.press(hubAnswers: true, refuses: true)
        #expect(refused.posts == 1 && refused.makes)
        #expect(refused.kept.isEmpty, "\(refused.kept)")
    }

    /// **"Use this server" takes a server that this Mac made by its id, never another of its name**
    /// (`AddServerEngine.madeIDs`, `CloudExisting.reuse`): DigitalOcean, Vultr and Akamai let two servers of an account
    /// have one name, and the other one can be another fleet's, online on the same network. A bug here: the press
    /// installs this fleet's join on the other fleet's server.
    @Test func aServerOfTheSameNameThatThisMacDidNotMakeIsNotTakenAgain() async throws {
        struct Seen: Sendable { let ids: Set<String>; let names: Set<String>; let ours: CloudReuse?; let theirs: CloudReuse? }
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            let hub = try #require(URL(string: "http://100.64.0.99:8765/"))
            func listed(_ id: String) -> CloudExisting {
                CloudExisting(id: id, name: "worker-3", ipv4: "203.0.113.7", type: "g6-standard-2", memoryMB: 4096,
                              system: "ubuntu", version: "24.04", place: "x", running: true, project: nil,
                              madeFor: CloudServerUse.agent.rawValue)
            }
            let existing = [listed("4711"), listed("4712")], kept = ["worker-3": "4711"]
            let ids = AddServerEngine.madeIDs(existing, kept: kept, hub: hub)
            let names = AddServerEngine.made(existing, kept: kept, hub: hub)
            let devices = FleetOnTailscale.devices(in: #"{"Peer":{"a":{"DNSName":"worker-3.example.ts.net.","#
                + #""TailscaleIPs":["100.64.0.31"],"Online":true,"HostName":"worker-3"}}}"#)
            let list = try JSONDecoder().decode(ServerList.self, from: Data(#"{"db":"x","time":0,"servers":[]}"#.utf8))
            func reuse(_ server: CloudExisting) -> CloudReuse? {
                server.reuse(for: .join, servers: list.servers, devices: devices, finished: [], made: names, placing: false,
                             madeIDs: ids)
            }
            return Seen(ids: ids, names: names, ours: reuse(existing[0]), theirs: reuse(existing[1]))
        }
        #expect(seen.ids == ["4711"] && seen.names == ["worker-3"])
        #expect(seen.ours == .install(address: "100.64.0.31") && seen.theirs == nil)
    }

    /// **A server that the tailnet's own list has, and that this Mac sees online under another name, is installed**
    /// (`FleetCloudModel.seen`): Tailscale calls it `worker-3-1` beside an older device of its name, the host name that
    /// it gave can be another one too, and the build stopped with the line of a server that the policy keeps from this
    /// Mac. Only at an address of the list's device, and only online. A bug here: a match by a name.
    @Test func aJoinedServerThatThisMacSeesUnderAnotherNameIsInstalled() {
        let device = JoinedDevice(name: "worker-3-1.example.ts.net", addresses: ["100.64.0.31", "fd7a:115c:a1e0::31"])
        func status(_ address: String, online: Bool) -> String {
            #"{"Peer":{"a":{"DNSName":"worker-3-1.example.ts.net.","TailscaleIPs":["\#(address)"],"Online":\#(online),"#
                + #""HostName":"localhost"}}}"#
        }
        #expect(FleetCloudModel.seen(device, in: status("100.64.0.31", online: true)) == "100.64.0.31")
        #expect(FleetCloudModel.seen(device, in: status("100.64.0.31", online: false)) == nil)
        #expect(FleetCloudModel.seen(device, in: status("100.64.0.32", online: true)) == nil)
    }

    /// **A hub that does not answer makes none**, and its words stand over the press (the owner's report of 14 November
    /// 2026: a server was made and paid for, and its install could not start). A bug that drops the question, that takes a
    /// failed read as an answer, or that goes on after the words fails here.
    @Test func aHubThatDoesNotAnswerMakesNone() async throws {
        let pressed = try await Self.press(hubAnswers: false)
        #expect(pressed.posts == 0 && !pressed.makes)
        #expect(pressed.words?.isEmpty == false)
    }

    /// **A press that was cancelled while the hub was asked makes none**: the press is the page's own task, which ends when
    /// the page closes, and nothing else says so (the model still shows the choice, and the page's answer is yes). A bug
    /// that drops that look rents a server for a page that closed.
    @Test func aPressThatWasCancelledMeanwhileMakesNone() async throws {
        let closed = try await Self.press(hubAnswers: true) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        #expect(closed.posts == 0 && !closed.makes)
        #expect(closed.words == nil)                    // the hub answered: a silent one leaves its words
    }

    /// **A press that its page or its choice took back while the hub was asked makes none**: the page does not show the
    /// choice any more or chose a server of the list, a server of the account was chosen in place of the new one, and a
    /// dearer offer was chosen: exactly the offer that was pressed is made, or none. A bug that drops one of these looks
    /// rents a server that nobody pressed for.
    @Test func aPressThatWasTakenBackMeanwhileMakesNone() async throws {
        let page = try await Self.press(hubAnswers: true, goesOn: false)
        #expect(page.posts == 0 && !page.makes)
        let choice = try await Self.press(hubAnswers: true) { $0.chosen = "4712" }
        #expect(choice.posts == 0 && !choice.makes)
        let other = try await Self.press(hubAnswers: true) { model in
            if model.choices.count > 1 { model.choose(model.choices[1]) }
        }
        #expect(other.posts == 0 && !other.makes)
    }

    /// **The network's page waits for Tailscale from the press of Connect on** (the title "Waiting for Tailscale"
    /// moves, and `setup_state` says `works`): while Tailscale's installer comes and is checked, which takes minutes on
    /// a Mac with no Tailscale, and while Tailscale opens; never before the press, and never after a failed Connect.
    /// The page reads `pressed`, so the test reads it in each state. Bug: a still "Connect Tailscale" with no button
    /// for the whole download (T13's first copy, `pressed` in `waiting` alone), or "Waiting for Tailscale" for good
    /// after a failed installer (`pressed` for each state but `idle`).
    @Test @MainActor func theNetworksPageWaitsForTailscaleFromThePressOnAndNotAfterAFailure() {
        let states: [(FleetNetworkModel.Connect, Bool)] = [
            (.idle, false), (.opening, true), (.waiting, true),
            (.failed("Tailscale's installer could not be checked."), false),
        ]
        for (state, waits) in states {
            #expect(FleetNetworkModel(connecting: state).pressed == waits, "\(state)")
        }
        #expect(!FleetNetworkModel().pressed, "a new page waits for no press")
    }

    /// A build model on Akamai's stand-in, with its provider down while `down` holds (503 to each call).
    @MainActor private static func model(down: (@Sendable () -> Bool)? = nil) -> FleetCloudModel {
        let calls = ProviderCalls()
        let exchange: ProviderExchange = { request in
            if down?() == true {
                return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!)
            }
            return try await calls.exchange(request)
        }
        return FleetCloudModel(outside: .init(
            servers: { CloudServers(provider: $0, exchange: exchange, shelf: TestToken(), pause: { _ in }) },
            publicKey: { "" }, joinKey: { _ in "" }, network: { Self.live }, pause: { _ in }))
    }

    /// **One change of the build model is one settled report** (`FleetCloudModel.change`): who hears the model
    /// (`onState`, which `setup_diagnosis` keeps) hears an open as the choice at its provider, once, and Back as the
    /// token's stage, once, never the torn facts between their fields (the token's stage with the new provider); and a
    /// caller's own line over the press comes back by its kind (`pressLine`), which the first run's page reads in place
    /// of its words. A model that tells each field as it is set, or whose lines are known only by their words, fails here.
    @Test func oneChangeOfTheBuildModelIsOneSettledReport() async throws {
        struct Seen: Sendable { var open: [String] = []; var line: [String] = []; var back: [String] = []; var mark: String?; var gone = false }
        let (seen, _) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            var seen = Seen()
            let model = Self.model()
            defer { model.cancel() }
            var told: [String] = []
            model.onState = { stage, stopped, _, provider in
                told.append("\(stage) \(stopped.map { "\($0)" } ?? "-") \(provider?.rawValue ?? "-")")
            }
            model.open(.akamai, use: .agent, lists: false)
            seen.open = told
            guard ViewHost.turn(15, until: { model.offer != nil }) else {
                throw ViewHost.Missing(description: "the provider's offer did not come")
            }
            told = []
            model.stop("Nothing new was made.", as: AnyHashable("the page's own line"))
            seen.line = told
            seen.mark = model.pressLine?.base as? String
            model.stop(nil)
            seen.gone = model.pressLine == nil && model.failure == nil
            told = []
            model.cancel()
            seen.back = told
            return seen
        }
        #expect(seen.open == ["choosing - akamai"], "\(seen.open)")
        #expect(seen.line == ["choosing choosing akamai"] && seen.mark == "the page's own line" && seen.gone)
        #expect(seen.back == ["token - -"], "\(seen.back)")
    }

    /// **A press on the provider's card reads at once while a failed read waits for its next round**
    /// (`FleetCloudModel.Phase.readsAgain`): the read again a minute later is the model's own, and a press is never lost
    /// in that wait. A model that drops the press while its wait runs shows the old line for up to a minute, and fails here.
    @Test func aPressOnTheCardReadsAtOnceDuringTheWaitForTheNextRound() async throws {
        final class Down: @unchecked Sendable {
            private let lock = NSLock()
            private var value = true
            var now: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
        }
        struct Seen: Sendable { var waits = false; var offered = false; var lineGone = false }
        let (seen, _) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            var seen = Seen()
            let down = Down()
            let model = Self.model(down: { down.now })
            defer { model.cancel() }
            model.open(.akamai, use: .agent, lists: false)
            seen.waits = ViewHost.turn(10) { model.phase == .readsAgain(round: 1) } && model.failure != nil
            down.now = false
            model.open(.akamai, use: .agent, lists: false)
            seen.offered = ViewHost.turn(10) { model.offer != nil }
            seen.lineGone = model.failure == nil && model.stage == .choosing
            return seen
        }
        #expect(seen.waits, "the read that failed did not wait for its next round")
        #expect(seen.offered && seen.lineGone, "the press on the card was lost in the wait")
    }

    /// **Back from a VPS's check leaves nothing of that server** (`FleetVPSModel.reset`): the check that Back ended writes
    /// no target after its read of the address (`ssh -G`, no connection), so the next check's title never names the
    /// server before it. A run that writes after Back fails here.
    @Test func backFromAVPSCheckLeavesNothingOfThatServer() async throws {
        let (clean, _) = try await ViewHost.onMainLoop(limit: 30) { () -> Bool in
            let vps = FleetVPSModel()
            vps.addressText = "203.0.113.9"
            vps.check(job: .join)
            vps.reset()
            _ = ViewHost.turn(5) { vps.target != nil }
            return vps.target == nil && vps.phase == .address
        }
        #expect(clean, "the check that Back ended wrote its server after Back")
    }
}
