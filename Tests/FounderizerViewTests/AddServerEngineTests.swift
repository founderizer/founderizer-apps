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

        func count(_ call: String) -> Int { lock.withLock { kept.filter { $0 == call }.count } }

        var exchange: ProviderExchange {
            { [self] request in
                let url = request.url!
                let call = "\(request.httpMethod ?? "GET") \(url.path)"
                lock.withLock { kept.append(call) }
                return (Data(Self.answer(call).utf8),
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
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
    }

    /// One press, with a hub that answers or one that nobody runs (port 9 of this Mac). `heard` runs as the hub's list
    /// comes, and `goesOn` is the page's answer.
    private static func press(hubAnswers: Bool, goesOn: Bool = true,
                              heard: @escaping @MainActor @Sendable (FleetCloudModel) -> Void = { _ in }) async throws -> Pressed {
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
            let calls = ProviderCalls()
            let model = FleetCloudModel(outside: .init(
                servers: { CloudServers(provider: $0, exchange: calls.exchange, shelf: TestToken(), pause: { _ in }) },
                publicKey: { "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAo/DN+NoNbdAzU3DYGLTD7ne5vXT9bm+oEyoiacxwWg founderizer-test" },
                joinKey: { _ in "tskey-auth-kAUTH1234CNTRL-notarealkey" },
                network: { "{}" }))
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
            if makes { ViewHost.turn(15) { model.stage == .joining } }
            return Pressed(posts: calls.count("POST /v4/linode/instances"), makes: makes, words: model.failure,
                           kept: MadeServers.kept(hub: store.hub))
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
                network: { "{}" }, listed: { _, _ in nil }))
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
}
