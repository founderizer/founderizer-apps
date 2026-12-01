import Foundation
import Testing
@testable import FleetCore

/// A server at Contabo from this Mac, which bills by the month: four API values give an access that each request
/// carries, a VPS that the account bought with no system is set up and charges nothing more, a new one is bought for
/// one month at most once per press at the price of this app's table, a step after the purchase never cancels what was
/// paid and keeps its id, a server that came after the network key's hour gets a new key, and a remove cancels it.
/// Every request is proved against a stand-in for Contabo's API and its OAuth server, with made-up data only: no
/// network, no account, no real value, and nothing is bought anywhere.
struct ContaboTests {
    private static let keys = ContaboKeys(clientID: "INT-1234567", clientSecret: "notarealsecret0123456789",
                                          user: "you@example.com", password: "not a real password+&=")!
    /// A key made for this test with `ssh-keygen -t ed25519`, whose private half was thrown away.
    private static let publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAo/DN+NoNbdAzU3DYGLTD7ne5vXT9bm+oEyoiacxwWg founderizer-test"
    private static let authKey = "tskey-auth-kAUTH1234CNTRL-notarealkey"
    private static let berlin = TimeZone(identifier: "Europe/Berlin")!
    private static let oauth = "/auth/realms/contabo/protocol/openid-connect/token"
    private static let api = "/v1/compute/instances"
    /// Contabo's lists hold their items in `data`, with the pages beside them.
    private static func page(_ items: String) -> String {
        #"{"_pagination":{"size":100,"totalElements":1,"totalPages":1,"page":1},"data":\#(items)}"#
    }
    private static let machines = page("""
        [{"instanceId":201,"name":"vmi201","displayName":"","status":"uninstalled","productName":"Cloud VPS 8","ramMb":24576,
          "cpuCores":8,"diskMb":307200,"region":"EU","regionName":"European Union","cancelDate":""},
         {"instanceId":202,"name":"vmi202","displayName":"","status":"uninstalled","ramMb":1024,"region":"EU"},
         {"instanceId":203,"name":"vmi203","displayName":"web-1","status":"running","productName":"Cloud VPS 4","ramMb":8192,
          "imageId":"img-2404","region":"US-east","regionName":"United States (East)",
          "ipConfig":{"v4":{"ip":"203.0.113.203"}},"cancelDate":""},
         {"instanceId":204,"name":"vmi204","displayName":"old-1","status":"running","ramMb":8192,"imageId":"img-2404",
          "region":"EU","ipConfig":{"v4":{"ip":"203.0.113.204"}},"cancelDate":"2026-12-31"},
         {"instanceId":205,"name":"vmi205","displayName":"","status":"running","ramMb":12288,"imageId":"img-d12",
          "region":"XX","regionName":"Somewhere","ipConfig":{"v4":{"ip":"203.0.113.205"}}}]
        """)

    private static func servers(_ stand: ProviderStandIn, zone: TimeZone = berlin, shelf: MemoryShelf? = nil,
                                clock: MovingClock = MovingClock()) -> CloudServers {
        CloudServers(provider: .contabo, exchange: stand.exchange, shelf: shelf ?? MemoryShelf(keys.stored), zone: zone,
                     pause: { clock.pass($0) }, now: { clock.now })
    }

    /// An account with its access, five VPS (one bought with no system, one too small, one that runs, one cancelled,
    /// and one of the owner's own that runs Debian somewhere this app does not know), Contabo's standard images, and
    /// no secret of this app's key yet.
    private static func account() -> ProviderStandIn {
        let stand = ProviderStandIn()
        stand.answer("POST", oauth, 200, #"{"access_token":"access-1","expires_in":300}"#)
        stand.answer("GET", api, 200, machines)
        stand.answer("GET", "/v1/compute/images", 200, page("""
            [{"imageId":"img-2204","name":"ubuntu-22.04","standardImage":true},
             {"imageId":"img-2404","name":"ubuntu-24.04","standardImage":true},
             {"imageId":"img-d12","name":"debian-12","standardImage":true}]
            """))
        stand.answer("GET", "/v1/secrets", 200, page("[]"))
        stand.answer("POST", "/v1/secrets", 201, page(#"[{"secretId":61,"name":"key","type":"ssh"}]"#))
        return stand
    }

    private static func make(_ servers: CloudServers, _ name: String, _ offer: CloudOffer,
                             rekey: (@Sendable () async throws -> String?)? = nil,
                             bought: (@Sendable (String) -> Void)? = nil) async throws -> CloudServer {
        try await servers.createServer(name: name, use: .agent, publicKey: publicKey, authKey: authKey, offer: offer,
                                       rekey: rekey, bought: bought)
    }

    // MARK: - The four values

    @Test func contabosFourValuesAreCheckedForAnAccessAReadAndAWriteAndKeptAsOne() async throws {
        let stand = ProviderStandIn()
        stand.answer("POST", Self.oauth, 401, #"{"error":"invalid_grant","error_description":"Invalid user credentials"}"#)
        stand.answer("POST", Self.oauth, 200, #"{"access_token":"access-1","expires_in":300}"#)
        stand.answer("GET", Self.api, 200, Self.page("[]"))
        stand.answer("POST", "/v1/secrets", 400, #"{"statusCode":400,"message":["name must be a string"]}"#)
        let shelf = MemoryShelf()
        let servers = Self.servers(stand, shelf: shelf)
        await #expect(throws: CloudError.tokenNotAccepted(.contabo)) { try await servers.connect(contabo: Self.keys) }
        #expect(shelf.held == nil && stand.calls("GET", Self.api).isEmpty)
        try await servers.connect(contabo: Self.keys)
        #expect(ContaboKeys(stored: try #require(shelf.held)) == Self.keys && servers.isHeld)
        // The OAuth password grant, each value escaped: the password's spaces and signs reach Contabo as they are.
        let grant = try #require(stand.call("POST", Self.oauth))
        #expect(grant.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(grant.body == "client_id=INT-1234567&client_secret=notarealsecret0123456789&username=you%40example.com"
                + "&password=not%20a%20real%20password%2B%26%3D&grant_type=password")
        // Each request of the API carries the access and an id of its own, as Contabo asks.
        for call in stand.calls.filter({ $0.url.host == "api.contabo.com" }) {
            #expect(call.headers["Authorization"] == "Bearer access-1")
            let id = try #require(call.headers["x-request-id"])
            #expect(id.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$",
                             options: .regularExpression) != nil)
        }
        // A user whose role may only read cannot make a server's secret: refused, and nothing kept.
        let reader = ProviderStandIn()
        reader.answer("POST", Self.oauth, 200, #"{"access_token":"access-2","expires_in":300}"#)
        reader.answer("GET", Self.api, 200, Self.page("[]"))
        reader.answer("POST", "/v1/secrets", 403, #"{"statusCode":403,"message":"Forbidden"}"#)
        let none = MemoryShelf()
        await #expect(throws: CloudError.readOnlyToken(.contabo)) {
            try await Self.servers(reader, shelf: none).connect(contabo: Self.keys)
        }
        #expect(none.held == nil)
        // Values of the wrong form never leave this Mac, and no token is ever taken in their place.
        #expect(ContaboKeys(clientID: "INT 1", clientSecret: "notarealsecret", user: "you@example.com", password: "x") == nil)
        #expect(ContaboKeys(clientID: "INT-1", clientSecret: "short", user: "you@example.com", password: "x") == nil)
        #expect(ContaboKeys(clientID: "INT-1", clientSecret: "notarealsecret", user: "not an email", password: "x") == nil)
        #expect(ContaboKeys(clientID: " INT-1 ", clientSecret: "notarealsecret\n", user: "you@example.com",
                            password: " spaced \n")?.password == " spaced ")
        await #expect(throws: CloudError.notAToken(.contabo)) { try await servers.connect(token: "a" + String(repeating: "b", count: 40)) }
    }

    @Test func anAccessThatEndsIsFetchedAgainAndNoRefusalShowsASecret() async throws {
        let stand = Self.account()
        stand.clear("POST", Self.oauth)
        stand.answer("POST", Self.oauth, 200, #"{"access_token":"access-1","expires_in":300}"#)
        stand.answer("POST", Self.oauth, 200, #"{"access_token":"access-2","expires_in":300}"#)
        stand.clear("GET", Self.api)
        stand.answer("GET", Self.api, 401, #"{"statusCode":401,"message":"Unauthorized"}"#)
        stand.answer("GET", Self.api, 200, Self.machines)
        #expect(try await Self.servers(stand).servers().count == 2)
        #expect(stand.calls("GET", Self.api).map { $0.headers["Authorization"] } == ["Bearer access-1", "Bearer access-2"])
        // Words that echo a value the owner typed show it as not shown.
        let echo = Self.account()
        echo.answer("GET", "\(Self.api)/203", 200, Self.page(#"[{"instanceId":203,"status":"running","cancelDate":""}]"#))
        echo.answer("POST", "\(Self.api)/203/cancel", 400,
                    #"{"statusCode":400,"message":"bad notarealsecret0123456789 and not a real password+&="}"#)
        let error = try #require(await #expect(throws: CloudError.self) { try await Self.servers(echo).deleteServer(id: "203") })
        let words = try #require(error.errorDescription)
        #expect(!words.contains("notarealsecret") && !words.contains("real password"))
    }

    // MARK: - What the owner is shown

    @Test func aBoughtVPSComesFirstThenEachProductOfTheTableCheapestFirstInTheNearestRegion() async throws {
        let offers = try await Self.servers(Self.account()).offers(use: .agent)
        // The VPS of 1 GB is too small; the table's six Cloud VPS follow, by what a month costs in the European Union.
        #expect(offers.map(\.type) == ["instance-201", "V153", "V154", "V155", "V156", "V157", "V158"])
        let bought = offers[0]
        #expect(bought.paid && bought.monthlyPrice == 0 && bought.plan == "Cloud VPS 8" && bought.memoryGB == 24)
        #expect(bought.label == "vmi201" && bought.boughtRow == "Cloud VPS 8 · 24 GB · Bought, not set up · Paid")
        #expect(offers.dropFirst().allSatisfy { $0.location == "EU" && $0.place == "Germany" && $0.currency == "EUR" })
        // Cloud VPS 8, the new agent's server of 1 December 2026: €14.00 a month, with no setup fee.
        let eight = offers[3]
        #expect(eight.monthlyPrice == 14 && eight.firstPrice == nil && eight.cores == 8 && eight.diskGB == 300)
        // Cloud VPS 4's one-month term has a setup fee of €2.00, which the first month carries.
        #expect(offers[1].monthlyPrice == Decimal(string: "5.5") && offers[1].firstPrice == Decimal(string: "7.5"))
        // A Mac in New York gets Contabo's region there, with what that region adds to each month.
        let york = try await Self.servers(Self.account(), zone: TimeZone(identifier: "America/New_York")!).offers(use: .agent)
        #expect(york[1].location == "US-east" && york[1].monthlyPrice == Decimal(string: "7.05"))
        #expect(york[3].monthlyPrice == Decimal(string: "18.75") && york[3].place == "New York, USA")
        // A Mac in Sydney: Contabo had none free in Australia or Singapore, so the nearest region that sells them.
        let sydney = try await Self.servers(Self.account(), zone: TimeZone(identifier: "Australia/Sydney")!).offers(use: .agent)
        #expect(sydney.dropFirst().allSatisfy { $0.location == "JPN" })
    }

    // MARK: - Making the server

    @Test func aNewServerIsBoughtForOneMonthOnceAndWaitedForWhileContaboChecksIt() async throws {
        let stand = Self.account()
        let servers = Self.servers(stand)
        let offer = try #require(try await servers.offers(use: .agent).first { $0.type == "V155" })
        stand.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":301,"status":"provisioning","productId":"V155"}]"#))
        for state in ["provisioning", "verification_required", "pending_payment", "installing"] {
            stand.answer("GET", "\(Self.api)/301", 200, Self.page(#"[{"instanceId":301,"status":"\#(state)"}]"#))
        }
        stand.answer("GET", "\(Self.api)/301", 200,
                     Self.page(#"[{"instanceId":301,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.31"}}}]"#))
        let server = try await Self.make(servers, "worker-3", offer)
        #expect(server.id == "301" && server.ipv4 == "203.0.113.31" && server.monthlyPrice == 14 && server.currency == "EUR")
        let bought = try #require(stand.call("POST", Self.api)?.object)
        // Ubuntu 24.04, not Contabo's default; the table's product in the nearest region; one month; this app's key as
        // the secret of its name; the first boot; the build's name, by which a later press finds it.
        #expect(bought["imageId"] as? String == "img-2404" && bought["productId"] as? String == "V155")
        #expect(bought["region"] as? String == "EU" && bought["period"] as? Int == 1 && bought["defaultUser"] as? String == "root")
        #expect(bought["sshKeys"] as? [Int] == [61] && bought["displayName"] as? String == "worker-3")
        #expect(bought["userData"] as? String == CloudServers.userData(authKey: Self.authKey, hostname: "worker-3"))
        let secret = try #require(stand.call("POST", "/v1/secrets")?.object)
        #expect(secret["type"] as? String == "ssh" && secret["value"] as? String == Self.publicKey)
        #expect(secret["name"] as? String == SSHPublicKey(Self.publicKey)?.name)
        #expect(stand.calls("POST", Self.api).count == 1 && stand.calls("PUT", "\(Self.api)/301").isEmpty)
        // A secret of that name is found again, never made twice.
        let known = Self.account()
        known.clear("GET", "/v1/secrets")
        known.answer("GET", "/v1/secrets", 200, Self.page(#"[{"secretId":62,"name":"\#(SSHPublicKey(Self.publicKey)!.name)","type":"ssh"}]"#))
        known.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":302}]"#))
        known.answer("GET", "\(Self.api)/302", 200, Self.page(#"[{"instanceId":302,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.32"}}}]"#))
        _ = try await Self.make(Self.servers(known), "worker-4", offer)
        #expect(known.calls("POST", "/v1/secrets").isEmpty && known.call("POST", Self.api)?.object?["sshKeys"] as? [Int] == [62])
    }

    /// A server that ran 30 minutes or more after the call, when its first boot may find the one-hour key dead, gets
    /// its system again with a new key at once; one that ran sooner keeps its first boot; and one whose `rekey` says
    /// that it joined already (or that the network's list cannot say) is never installed again. The id of the paid
    /// server is told before the wait, so a quit in it keeps the server's id.
    @Test func aServerThatRanLateGetsANewKeyUnlessItJoinedAndItsIdIsToldBeforeTheWait() async throws {
        let newKey = "tskey-auth-kNEW1234CNTRL-notarealkey"
        // Reads, 30 seconds apart, before the server runs: 60 reads are the margin's 30 minutes.
        for (reads, again) in [(240, true), (60, true), (59, false), (0, false)] {
            let stand = Self.account()
            let clock = MovingClock()
            let servers = Self.servers(stand, clock: clock)
            let offer = try #require(try await servers.offers(use: .agent).first { $0.type == "V155" })
            stand.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":303}]"#))
            for _ in 0..<reads { stand.answer("GET", "\(Self.api)/303", 200, Self.page(#"[{"instanceId":303,"status":"provisioning"}]"#)) }
            stand.answer("GET", "\(Self.api)/303", 200, Self.page(#"[{"instanceId":303,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.33"}}}]"#))
            stand.answer("PUT", "\(Self.api)/303", 200, Self.page(#"[{"instanceId":303}]"#))
            let told = Told()
            let server = try await Self.make(servers, "worker-5", offer, rekey: { newKey },
                                             bought: { told.add($0, reads: stand.calls("GET", "\(Self.api)/303").count) })
            #expect(server.id == "303" && server.ipv4 == "203.0.113.33")
            #expect(told.all == [Told.Entry(id: "303", reads: 0)], "the id comes before the first read of the wait")
            #expect(stand.calls("PUT", "\(Self.api)/303").count == (again ? 1 : 0), "after \(reads) reads")
            if again {
                let put = try #require(stand.call("PUT", "\(Self.api)/303")?.object)
                #expect(put["userData"] as? String == CloudServers.userData(authKey: newKey, hostname: "worker-5"))
                #expect(put["imageId"] as? String == "img-2404" && put["sshKeys"] as? [Int] == [61])
            }
        }
        // A server that joined with its first key (a Mac that slept through the wait reads `running` late): no new key,
        // no second install.
        let joined = Self.account()
        let clock = MovingClock()
        let servers = Self.servers(joined, clock: clock)
        let offer = try #require(try await servers.offers(use: .agent).first { $0.type == "V155" })
        joined.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":304}]"#))
        for _ in 0..<240 { joined.answer("GET", "\(Self.api)/304", 200, Self.page(#"[{"instanceId":304,"status":"provisioning"}]"#)) }
        joined.answer("GET", "\(Self.api)/304", 200, Self.page(#"[{"instanceId":304,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.34"}}}]"#))
        _ = try await Self.make(servers, "worker-6", offer, rekey: { nil })
        #expect(joined.calls("PUT", "\(Self.api)/304").isEmpty)
    }

    /// A read of the long wait that fails for a fault of the moment (Contabo's own 5xx, a 404 of a server that it only
    /// begins to make) is a missed read, and the wait goes on; values that Contabo refuses stop it, with the paid
    /// server's id.
    @Test func aFaultOfTheMomentInTheWaitIsAMissedReadAndARefusedAccessStopsIt() async throws {
        let stand = Self.account()
        let servers = Self.servers(stand)
        let offer = try #require(try await servers.offers(use: .agent).first { $0.type == "V155" })
        stand.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":310}]"#))
        stand.answer("GET", "\(Self.api)/310", 404, #"{"statusCode":404,"message":"Not found"}"#)
        stand.answer("GET", "\(Self.api)/310", 503, "<html>Service Unavailable</html>")
        stand.answer("GET", "\(Self.api)/310", 200, Self.page(#"[{"instanceId":310,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.40"}}}]"#))
        #expect(try await Self.make(servers, "worker-15", offer).id == "310")
        let refused = Self.account()
        refused.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":311}]"#))
        refused.answer("GET", "\(Self.api)/311", 401, #"{"statusCode":401,"message":"Unauthorized"}"#)
        await #expect(throws: CloudError.paidNotReady(.contabo, "worker-16", "311")) {
            try await Self.make(Self.servers(refused), "worker-16", offer)
        }
        #expect(refused.calls("GET", "\(Self.api)/311").count == 2)        // the read, and once with a new access
    }

    @Test func aServerThatFailsAfterItsPurchaseStaysPaidAndItsRecordKeepsItsId() async throws {
        let stand = Self.account()
        let servers = Self.servers(stand)
        let offer = try #require(try await servers.offers(use: .agent).first { !$0.paid })
        stand.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":305}]"#))
        stand.answer("GET", "\(Self.api)/305", 200, Self.page(#"[{"instanceId":305,"status":"error"}]"#))
        let error = try #require(await #expect(throws: CloudError.paidNotReady(.contabo, "worker-7", "305")) {
            try await Self.make(servers, "worker-7", offer)
        })
        var record = BuildRecord(provider: .contabo, use: .agent, hub: "https://hub.example:8765", name: "worker-7")
        record.callEnded(with: error)
        #expect(record.atProvider == .server && record.serverID == "305" && record.keepsAlways)
        // Nothing is cancelled or deleted: the server is paid.
        #expect(stand.calls.allSatisfy { $0.method != "DELETE" && !$0.path.hasSuffix("/cancel") })
        #expect(stand.calls("POST", Self.api).count == 1)
        // One that is still not up after the six hours is the same: paid, by its id.
        let slow = Self.account()
        slow.answer("POST", Self.api, 201, Self.page(#"[{"instanceId":306}]"#))
        slow.answer("GET", "\(Self.api)/306", 200, Self.page(#"[{"instanceId":306,"status":"provisioning"}]"#))
        await #expect(throws: CloudError.paidNotReady(.contabo, "worker-8", "306")) { try await Self.make(Self.servers(slow), "worker-8", offer) }
        #expect(slow.calls("GET", "\(Self.api)/306").count == CloudServers.contaboReads)
    }

    @Test func aPurchaseWhoseAnswerSaysNothingIsFoundByItsNameAndNeverBoughtTwice() async throws {
        let stand = Self.account()
        let servers = Self.servers(stand)
        let offer = try #require(try await servers.offers(use: .agent).first { !$0.paid })
        // Contabo's own fault after it took the order: the account's list then holds the new server, by its name.
        stand.answer("POST", Self.api, 500, #"{"statusCode":500,"message":"Internal server error"}"#)
        let more = Self.machines.replacingOccurrences(of: "}]}", with: #"}, {"instanceId":307,"displayName":"worker-9","status":"provisioning"}]}"#)
        stand.clear("GET", Self.api)
        stand.answer("GET", Self.api, 200, Self.machines)           // the offers
        stand.answer("GET", Self.api, 200, Self.machines)           // before the purchase
        stand.answer("GET", Self.api, 200, more)
        stand.answer("GET", "\(Self.api)/307", 200, Self.page(#"[{"instanceId":307,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.37"}}}]"#))
        let server = try await Self.make(servers, "worker-9", offer)
        #expect(server.id == "307" && stand.calls("POST", Self.api).count == 1)

        // No answer at all, and no new server comes: not known, which keeps the name, and the press bought once.
        let lost = Self.account()
        lost.answer("POST", Self.api, ProviderStandIn.dropped)
        let unsure = try #require(await #expect(throws: CloudError.unsure(.contabo, says: nil, server: "worker-10", mark: "")) {
            try await Self.make(Self.servers(lost), "worker-10", offer)
        })
        #expect(BuildRecord.AtProvider.after(unsure) == .notKnown && lost.calls("POST", Self.api).count == 1)
        #expect(unsure.errorDescription?.hasPrefix("Contabo did not answer the call that buys worker-10") == true)
        // A refusal in Contabo's own words bought nothing.
        let refused = Self.account()
        refused.answer("POST", Self.api, 402, #"{"statusCode":402,"message":"Payment method required"}"#)
        let refusal = try #require(await #expect(throws: CloudError.self) { try await Self.make(Self.servers(refused), "worker-11", offer) })
        #expect(refusal == .refused(.contabo, "Payment method required") && BuildRecord.AtProvider.after(refusal) == .nothing)
    }

    @Test func anAccountThatWaitsForContabosCheckOrAPaymentBuysNothing() async throws {
        for (state, expected) in [("verification_required", CloudError.refused(.contabo, String(l10n: "your account waits for Contabo's check of it. Answer Contabo's email \"Mandatory verification\", then try again."))),
                                  ("pending_payment", CloudError.paymentPending(.contabo))] {
            let stand = Self.account()
            let waiting = Self.machines.replacingOccurrences(of: "}]}", with: #"}, {"instanceId":308,"status":"\#(state)"}]}"#)
            stand.clear("GET", Self.api)
            stand.answer("GET", Self.api, 200, waiting)
            let servers = Self.servers(stand)
            let offer = try #require(try await servers.offers(use: .agent).first { !$0.paid })
            let error = try #require(await #expect(throws: expected) { try await Self.make(servers, "worker-12", offer) })
            #expect(stand.calls("POST", Self.api).isEmpty)
            // Nothing was bought: the build's record leaves nothing at Contabo, and its name is free again.
            #expect(BuildRecord.AtProvider.after(error) == .nothing)
        }
    }

    @Test func aBoughtVPSWithNoSystemIsSetUpAndNamedAndNothingIsBought() async throws {
        let stand = Self.account()
        let servers = Self.servers(stand)
        let offer = try #require(try await servers.offers(use: .agent).first)
        stand.answer("PUT", "\(Self.api)/201", 200, Self.page(#"[{"instanceId":201}]"#))
        stand.answer("PATCH", "\(Self.api)/201", 200, Self.page(#"[{"instanceId":201}]"#))
        stand.answer("GET", "\(Self.api)/201", 200, Self.page(#"[{"instanceId":201,"status":"uninstalled"}]"#))
        stand.answer("GET", "\(Self.api)/201", 200, Self.page(#"[{"instanceId":201,"status":"running","ipConfig":{"v4":{"ip":"203.0.113.21"}}}]"#))
        let server = try await Self.make(servers, "worker-13", offer)
        #expect(server.id == "201" && server.ipv4 == "203.0.113.21" && server.monthlyPrice == 0)
        let setup = try #require(stand.call("PUT", "\(Self.api)/201")?.object)
        #expect(setup["imageId"] as? String == "img-2404" && setup["sshKeys"] as? [Int] == [61] && setup["defaultUser"] as? String == "root")
        #expect(setup["userData"] as? String == CloudServers.userData(authKey: Self.authKey, hostname: "worker-13"))
        #expect(stand.call("PATCH", "\(Self.api)/201")?.object?["displayName"] as? String == "worker-13")
        #expect(stand.calls("POST", Self.api).isEmpty)

        // A setup whose answer says nothing, after which the VPS still has no system: not known, never set up twice.
        let fault = Self.account()
        fault.answer("PUT", "\(Self.api)/201", 502, "<html><body>Bad Gateway</body></html>")
        fault.answer("GET", "\(Self.api)/201", 200, Self.page(#"[{"instanceId":201,"status":"uninstalled"}]"#))
        let again = try #require(try await Self.servers(fault).offers(use: .agent).first)
        let unsure = try #require(await #expect(throws: CloudError.unsure(.contabo, says: "it answered 502 and said nothing",
                                                                          server: "worker-14", mark: "201")) {
            try await Self.make(Self.servers(fault), "worker-14", again)
        })
        // The words of a setup, not of a purchase: nothing more was bought.
        #expect(unsure.errorDescription?.hasPrefix("Contabo answered with a fault of its own (it answered 502 and said nothing), so it may still set up worker-14 on your VPS.") == true)
        #expect(fault.calls("PUT", "\(Self.api)/201").count == 1 && fault.calls("GET", "\(Self.api)/201").count == CloudServers.findReads)
    }

    // MARK: - The account's servers, and a remove

    @Test func theServersOfAContaboAccountAreListedByTheirBuildsNameWithoutTheOnesWithNoSystemOrCancelled() async throws {
        let listed = try await Self.servers(Self.account()).servers()
        #expect(listed == [
            CloudExisting(id: "203", name: "web-1", ipv4: "203.0.113.203", type: "Cloud VPS 4", memoryMB: 8192,
                          system: "ubuntu", version: "24.04", place: "New York, USA", running: true, project: nil, madeFor: nil),
            CloudExisting(id: "205", name: "vmi205", ipv4: "203.0.113.205", type: "", memoryMB: 12288,
                          system: "debian", version: "12", place: "Somewhere", running: true, project: nil, madeFor: nil)])
    }

    @Test func aRemoveCancelsOnceAndTheQuestionNamesTheDayThatContaboEndsIt() async throws {
        let stand = Self.account()
        stand.answer("GET", "\(Self.api)/203", 200, Self.page(#"[{"instanceId":203,"status":"running","cancelDate":""}]"#))
        stand.answer("POST", "\(Self.api)/203/cancel", 201, Self.page(#"[{"instanceId":203,"cancelDate":"2026-12-31"}]"#))
        let servers = Self.servers(stand)
        let taken = Accepted()
        #expect(try await servers.deleteServer(id: "203", accepted: { taken.mark() }) == .deleted)
        #expect(taken.isSet && stand.calls("POST", "\(Self.api)/203/cancel").count == 1)
        #expect(stand.calls.allSatisfy { $0.method != "DELETE" })
        // One that is cancelled already (an earlier remove that the hub refused) is not asked again.
        stand.answer("GET", "\(Self.api)/204", 200, Self.page(#"[{"instanceId":204,"status":"running","cancelDate":"2026-12-31"}]"#))
        #expect(try await servers.deleteServer(id: "204") == .deleted)
        #expect(stand.calls("POST", "\(Self.api)/204/cancel").isEmpty)
        // The day that Contabo ends a cancelled server, the same in every time zone; none before its cancel.
        let until = try #require(try await servers.paidUntil(id: "204"))
        #expect(until == ISO8601DateFormatter().date(from: "2026-12-31T12:00:00Z"))
        #expect(try await servers.paidUntil(id: "203") == nil)
        stand.answer("GET", "\(Self.api)/209", 404, #"{"statusCode":404,"message":"Not found"}"#)
        guard case .notThere = try await servers.deleteServer(id: "209") else { Issue.record("a 404 is no removal"); return }
        #expect(StartAgain.Words.deletedAt(.contabo) == "Renewal off at Contabo")
    }

    // MARK: - The owner's screens

    @Test func contabosChargeLineSaysWhatItChargesNowAndThatContaboEndsIt() {
        var eight = CloudOffer(provider: .contabo, type: "V155", location: "EU", cores: 8, memoryGB: 24, diskGB: 300,
                               monthlyPrice: 14, currency: "EUR")
        eight.plan = "Cloud VPS 8"; eight.city = "Germany"
        let each = CloudOffer.money(14, "EUR")
        #expect(eight.row == "Cloud VPS 8 · 24 GB · Germany · \(eight.monthly)")
        #expect(eight.chargeLine == "Contabo charges the card on your account \(each) now and each month after that. To stop it, remove the server in Founderizer: Contabo ends it at the end of its paid month.")
        var four = CloudOffer(provider: .contabo, type: "V153", location: "EU", cores: 4, memoryGB: 8, diskGB: 100,
                              monthlyPrice: Decimal(string: "5.5")!, currency: "EUR")
        four.firstPrice = Decimal(string: "7.5")
        #expect(four.chargeLine?.hasPrefix("Contabo charges the card on your account \(CloudOffer.money(Decimal(string: "7.5")!, "EUR")) now and \(four.amount) each month after that.") == true)
        // The cards of Add server in the mock-up's order; the first run keeps the four that bill by the hour; the guide
        // link waits for its page on founderizer.com.
        #expect(CloudProvider.addServer == [.hetzner, .digitalOcean, .vultr, .akamai, .contabo, .hostinger])
        #expect(!CloudProvider.shown.contains(.contabo) && CloudProvider.contabo.billsMonthly)
        #expect(CloudProvider.contabo.guide(language: "en") == nil)
    }
}

/// A clock that a test's pause moves, for the network key's hour.
private final class MovingClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_790_000_000)
    var now: Date { lock.withLock { time } }
    func pass(_ duration: Duration) { lock.withLock { time += TimeInterval(duration.components.seconds) } }
}

/// The ids that a purchase told (`bought`), each with how many reads of the wait had come before it.
private final class Told: @unchecked Sendable {
    struct Entry: Equatable { let id: String; let reads: Int }
    private let lock = NSLock()
    private var entries: [Entry] = []
    func add(_ id: String, reads: Int) { lock.withLock { entries.append(Entry(id: id, reads: reads)) } }
    var all: [Entry] { lock.withLock { entries } }
}

/// Whether the provider took a removal, as the caller's `accepted` hears it.
private final class Accepted: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    func mark() { lock.withLock { set = true } }
    var isSet: Bool { lock.withLock { set } }
}
