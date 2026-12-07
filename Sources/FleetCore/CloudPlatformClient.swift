import Foundation

/// **The platform's API of a cloud fleet** (founderizer-web `src/lib/cloud-api.ts`, under `/api/cloud`), with the
/// owner's signed statements (`CloudStatement`). Every body holds exactly the keys that the platform reads, and every
/// answer is checked before it is used: the fleet is ours, the hub's name is the one that this app derives from the
/// fleet id (Q1), the page to pay on is Stripe's hosted Checkout, and the first boot's certificates chain to their Hub
/// CA and hold the key of our own request.
///
/// After the claim the platform is only a locator (Q1): the app pins the Hub CA from the claim's status read
/// (`CloudCredentials.claim`) and never takes a CA from the platform again.
public struct CloudPlatformClient: Sendable {
    public static let platform = URL(string: "https://platform.founderizer.com")!
    /// The region of a fleet's servers, which the app chooses and never shows (the owner's decision of 6 December 2026).
    public static let defaultRegion = "fsn1"

    /// The platform's address; a test's stand-in.
    public let base: URL
    /// The domain of the fleets' hub names, `<fleet>.<domain>` (the owner's decision 3 of the plan).
    public let hubDomain: String
    let session: URLSession

    /// `session`: a test's, whose `protocolClasses` answer with no network.
    public init(hubDomain: String, base: URL = CloudPlatformClient.platform, session: URLSession? = nil) throws {
        guard CloudHubName.isDomain(hubDomain) else { throw CloudFleetError(.hostname, "the hub domain is not a domain name") }
        guard base.scheme == "https", base.host?.isEmpty == false else {
            throw CloudFleetError(.platform, "the platform is reached over https only")
        }
        self.base = base
        self.hubDomain = hubDomain
        self.session = session ?? Self.shared
    }

    /// One session for every client: nothing kept, no redirect followed, so a statement goes to the address it was
    /// written for and to no other.
    private static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    // MARK: answers

    public struct Created: Equatable, Sendable {
        public let fleet: String
        public let hubHostname: String
        /// The bearer of `fleetStatus`, given once: keep it (`CloudCredentials.keepStatusToken`).
        public let statusToken: String
        /// One of `createStates`.
        public let state: String
        /// The page of Stripe's hosted Checkout where the owner pays for the fleet (`checkoutHost` only); there in
        /// `awaiting_payment`, nil once the payment moved the fleet on.
        public let checkoutURL: URL?
        /// The same create was taken before (an answer that was lost): this is a new status token for it.
        public let repeated: Bool
    }

    /// A region of the catalog: its id is the `region` of a create.
    public struct Region: Equatable, Sendable, Decodable {
        public let id: String, label: String, zone: String
    }

    /// A size of the catalog, with its price a month in the catalog's currency's cents.
    public struct Size: Equatable, Sendable, Decodable {
        public let size: String, vcpu: Int, ramGB: Int, monthlyCents: Int

        enum CodingKeys: String, CodingKey {
            case size, vcpu
            case ramGB = "ram_gb"
            case monthlyCents = "monthly_cents"
        }

        public init(size: String, vcpu: Int, ramGB: Int, monthlyCents: Int) {
            self.size = size; self.vcpu = vcpu; self.ramGB = ramGB; self.monthlyCents = monthlyCents
        }

        /// The sizes that the platform sells, at the owner's prices of 6 December 2026, in euro cents a month.
        public static let defaultTiers: [Size] = [
            Size(size: "cx23", vcpu: 2, ramGB: 4, monthlyCents: 1500),
            Size(size: "cx33", vcpu: 4, ramGB: 8, monthlyCents: 2500),
            Size(size: "cx43", vcpu: 8, ramGB: 16, monthlyCents: 4500),
            Size(size: "cx53", vcpu: 16, ramGB: 32, monthlyCents: 8500),
        ]

        /// **The size of a plan of `ramGB` of memory**: the smallest of `sizes` that holds it (the cheaper one of two
        /// with the same memory), or the largest when none does; nil only when `sizes` is empty.
        public static func forTierGB(_ ramGB: Int, in sizes: [Size] = defaultTiers) -> Size? {
            let ordered = sizes.sorted { ($0.ramGB, $0.monthlyCents) < ($1.ramGB, $1.monthlyCents) }
            return ordered.first { $0.ramGB >= ramGB } ?? ordered.last
        }

        /// The price a month in whole euros, rounded down.
        public var monthlyEUR: Int { monthlyCents / 100 }
    }

    /// The fleets that the platform sells: `available` is false while it takes no create.
    public struct Catalog: Equatable, Sendable, Decodable {
        public let available: Bool, currency: String, regions: [Region], sizes: [Size]
    }

    public struct Server: Equatable, Sendable, Decodable {
        public let machine: String
        public let role: String
        public let size: String
        public let region: String
        public let privateIP: String
        public let state: String

        enum CodingKeys: String, CodingKey {
            case machine, role, size, region, state
            case privateIP = "private_ip"
        }
    }

    /// The first boot's two certificates, checked: the Hub CA, and the owner's certificate that it issued for the key of
    /// the owner's request. `ca.spkiSha256` is the pin.
    public struct Bootstrap: Equatable, Sendable {
        public let ca: CloudCertificate
        public let owner: CloudCertificate
    }

    public struct Status: Equatable, Sendable {
        public let fleet: String
        public let hubHostname: String
        public let state: String
        public let privateCIDR: String
        public let hubPrivateIP: String
        public let servers: [Server]
        /// Nil until the hub's first boot posted its certificates.
        public let bootstrap: Bootstrap?
    }

    public struct Step: Equatable, Sendable {
        public let fleet: String
        public let state: String
        /// The worker of a server step; nil for the fleet's own steps.
        public let machine: String?
        /// The time of an export's request, in the platform's ISO 8601.
        public let exportRequestedAt: String?
    }

    public enum PairSlot: String, Sendable { case csr, reply }

    public struct PairBox: Equatable, Sendable {
        public let csr: String?
        public let reply: String?
        public let expiresAt: String
    }

    /// **A refusal of the platform**: its status, its code (`error`), its words (`says`) and, for 429 and 503, the
    /// seconds to wait.
    public struct Refusal: Error, Equatable, Sendable {
        public let status: Int
        public let code: String
        public let says: String
        public let retryAfter: Int?

        /// Another change of this fleet runs now (`409 busy`, with `Retry-After`): the same step goes again after that
        /// wait. The adds of a fleet's planned workers, one after the other, can meet it.
        public var isBusy: Bool { status == 409 && code == "busy" }
    }

    // MARK: the forms of the wire

    /// The one host of Stripe's hosted Checkout.
    static let checkoutHost = "checkout.stripe.com"

    /// **A page of Stripe's hosted Checkout, and no other page**: https, the host `checkoutHost` with no port, no
    /// user and no escape in it, and a path. The app opens this address for the owner to pay, so an answer that names
    /// any other page (a look-alike, a redirect, a script) is refused. The text itself starts with that host and a
    /// slash, as the browser gets it: Foundation's reading of the host can decode an `xn--` label first (macOS 14).
    static func checkoutPage(_ text: String) -> URL? {
        guard let url = URL(string: text), url.scheme == "https",
              url.absoluteString.lowercased().hasPrefix("https://\(checkoutHost)/"),
              url.host(percentEncoded: true)?.lowercased() == checkoutHost, url.port == nil, url.user == nil,
              url.password == nil, url.path(percentEncoded: true).count > 1
        else { return nil }
        return url
    }

    /// The states of a create's answer: `awaiting_payment` with its page to pay on, and, for a repeat once the payment
    /// is in, `provisioning` or `active` with `checkout_url: null` (cloud-api.ts `answerCreateFleet`).
    static let createStates: Set<String> = ["awaiting_payment", "provisioning", "active"]

    /// A region's `label` or `zone`, which the app may show: 1 to 80 characters and no control character.
    static func isShown(_ text: String) -> Bool {
        (1...80).contains(text.unicodeScalars.count)
            && !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    /// A status token: 32 random bytes in base64url (`TOKEN`).
    static func isToken(_ text: String) -> Bool { text.utf8.count == 43 && CloudBytes.unBase64URL(text)?.count == 32 }

    /// `^[A-Za-z0-9_-]{lengths}$`: the URL-safe text of the platform's join codes and pairing slots.
    static func isURLSafe(_ text: String, _ lengths: ClosedRange<Int>) -> Bool {
        lengths.contains(text.utf8.count) && text.utf8.allSatisfy {
            CloudBytes.isBase64($0) && $0 != UInt8(ascii: "+") && $0 != UInt8(ascii: "/")
                || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
        }
    }

    /// A join code of the hub's cloud join route (`JOIN_CODE`, C4-M1): 12 to 128 characters, from the 12 symbols of
    /// the hub's codes (`hub.py`, shown as `XXXX-XXXX-XXXX`) up.
    static func isJoinCode(_ text: String) -> Bool { isURLSafe(text, 12...128) }

    /// A pairing box's id: 128 random bits in lower-case hex (`PAIR_BOX`).
    public static func isPairBox(_ text: String) -> Bool { CloudBytes.unhex(text, count: 16) != nil }

    /// One slot's data: base64url of at most 15000 characters (`PAIR_DATA`).
    public static func isPairData(_ text: String) -> Bool { isURLSafe(text, 1...15_000) }

    // MARK: the catalog

    /// **`GET /api/cloud/catalog`: the regions and sizes of a fleet, and their prices.** Each region and size is one
    /// that a create can name (`CloudStatement`'s form), once; each region's label and zone can be shown (`isShown`);
    /// each size has its processors, its memory and its price; and a platform that takes creates sells at least one of
    /// each.
    public func catalog() async throws -> Catalog {
        let catalog: Catalog = try await call("GET", "api/cloud/catalog", taking: [200])
        let regions = catalog.regions.map(\.id), sizes = catalog.sizes.map(\.size)
        let letters = UInt8(ascii: "a")...UInt8(ascii: "z")
        guard catalog.currency.utf8.count == 3, catalog.currency.utf8.allSatisfy({ letters.contains($0) }),
              regions.allSatisfy({ CloudStatement.isName($0, most: 16) }), Set(regions).count == regions.count,
              catalog.regions.allSatisfy({ Self.isShown($0.label) && Self.isShown($0.zone) }),
              sizes.allSatisfy({ CloudStatement.isName($0, most: 16) }), Set(sizes).count == sizes.count,
              catalog.sizes.allSatisfy({ $0.vcpu > 0 && $0.ramGB > 0 && $0.monthlyCents > 0 }),
              !catalog.available || (!regions.isEmpty && !sizes.isEmpty)
        else { throw CloudFleetError(.platform, "the platform's catalog is not in its form") }
        return catalog
    }

    // MARK: the fleet

    /// The fields that every create's body holds, and no other but `workers` when the owner planned workers (`readBody`
    /// of the platform's create).
    static let createFields: Set<String> = ["statement", "signature", "owner_p256_pub", "csr_pem"]

    /// A create's body: `workers` only when the owner planned workers, else no such key.
    struct CreateBody: Codable {
        let statement: String, signature: String, owner_p256_pub: String, csr_pem: String
        let workers: [String]?
    }

    /// **`POST /api/cloud/fleets`: a new fleet**, by the owner's signed `cloud-create` statement, which names the key of
    /// the first device's request (`csr_sha256`) and the SHA-256 of the owner's bearer key (`owner_key_sha256`,
    /// `OwnerMacKey.digest`). The fleet's start must be in `credentials` (`CloudCredentials.begin`). The platform
    /// answers `awaiting_payment` with the page of Stripe's hosted Checkout where the owner pays (`checkoutURL`); its
    /// webhook moves the fleet to `provisioning` once the payment is in, and the same status token reads it on.
    /// `workers`: the sizes of the workers that the owner planned, which the same Checkout bills with the hub (none: the
    /// hub alone). They are not in the signed statement, and each worker is still made only by its own signed add
    /// (`addServer`), which takes one of them.
    ///
    /// **A create can be sent again** (C4-M2). Its body is signed once and kept in the fleet's record before it first
    /// goes (`CloudCredentials.createBody`); each call until the claim sends those bytes, so a send after a lost answer
    /// is the same statement with the same signature, which the platform answers with `repeat` and a new status token
    /// (and the same checkout while it waits for the payment) and never with `409 exists`. So the region, the size, the
    /// workers and `at` of a later call are those of the kept create. The status token is kept before this gives it
    /// back. **Only a refusal in the platform's own form that no send of the same bytes can pass drops the kept
    /// create** (`deadCreate`, N4), and the next call signs anew. Every other answer keeps it: a time-out, a wait, a
    /// limit of calls, a page of a proxy or a firewall that never read the body, and `409 exists`, which says that the
    /// platform holds a fleet of this id already: then only the kept bytes can still get its `repeat`, and a new
    /// signing never can. **After `410 payment_expired`** the platform holds the expired checkout of this id and
    /// answers a new signing of it with `409 exists`: the caller removes the expired start
    /// (`CloudCredentials.remove(fleet:)`) and begins again with a new fleet id (`CloudHubName.newFleet()`).
    public func createFleet(fleet: String, region: String, size: String, workers: [String] = [], csr: CloudCSR,
                            ownerKeySha256: String, ownerKey: any OwnerKey, credentials: CloudCredentials,
                            at: Int? = nil) async throws -> Created {
        let host = try CloudHubName.hostname(fleet: fleet, domain: hubDomain)
        guard workers.allSatisfy({ CloudStatement.isName($0, most: 16) }) else {
            throw CloudFleetError(.platform, "a planned worker's size is not in its form")
        }
        let body = try credentials.createBody(fleet: fleet, csrSha256: csr.spkiSha256) {
            let signed = try ownerKey.sign(CloudStatement.create(
                fleet: fleet, csrSha256: csr.spkiSha256, ownerKeySha256: ownerKeySha256, region: region, size: size,
                at: at ?? CloudStatementClock.next(fleet: fleet)))
            return try Self.encoded(CreateBody(statement: signed.statement.text, signature: signed.signature,
                                               owner_p256_pub: signed.ownerKey, csr_pem: csr.pem,
                                               workers: workers.isEmpty ? nil : workers))
        }
        try Self.checkCreate(body, fleet: fleet, csrSha256: csr.spkiSha256)
        struct Answer: Decodable {
            let fleet_id: String, hub_hostname: String, status_token: String, state: String
            let checkout_url: String?
            let `repeat`: Bool?
        }
        let answer: Answer
        do {
            answer = try await call("POST", "api/cloud/fleets", raw: body, taking: [200, 201])
        } catch let refusal as Refusal where Self.deadCreate[refusal.status]?.contains(refusal.code) == true {
            try? credentials.dropCreate(fleet: fleet, body: body)
            throw refusal
        }
        guard answer.fleet_id == fleet, answer.hub_hostname == host, Self.isToken(answer.status_token) else {
            throw CloudFleetError(.platform, "the platform's answer names another fleet or hub, or no status token")
        }
        let checkout = answer.checkout_url.flatMap(Self.checkoutPage)
        guard Self.createStates.contains(answer.state),
              answer.state == "awaiting_payment" ? checkout != nil : answer.checkout_url == nil else {
            throw CloudFleetError(.platform,
                                  "the platform's answer is in no create's state, or its page to pay on is not Stripe's")
        }
        try credentials.keepStatusToken(answer.status_token, fleet: fleet)
        return Created(fleet: fleet, hubHostname: host, statusToken: answer.status_token, state: answer.state,
                       checkoutURL: checkout, repeated: answer.`repeat` ?? false)
    }

    /// **The platform's refusals of a create that the same bytes can never pass** (cloud-api.ts `answerCreateFleet`,
    /// `readBody`, `authRefusal`), by status and by the `error` of its `{"error", "says"}`: a body, a key, a request or a
    /// statement out of its form or its time, or a worker that is no size of the platform (400), a signature that is
    /// not the key's, or a hub and its planned workers above the platform's limits of servers or of memory of a fleet
    /// (403: a smaller size or fewer workers is a new signing), a checkout that ended with no payment
    /// (410: the platform answers a new signing of this fleet id with `409 exists`, so the caller removes the start and
    /// makes a new fleet id, as `createFleet` says), a body too large (413). A status with no such `error` is no
    /// platform's refusal of the body.
    static let deadCreate: [Int: Set<String>] = [
        400: ["invalid", "der", "pem", "csr", "owner_key", "region", "size", "statement_form", "statement_fleet",
              "statement_time"],
        403: ["signature", "limit"],
        410: ["payment_expired"],
        413: ["too_large"],
    ]

    /// A kept create is this fleet's, of this request's key, and of exactly the create's fields: the four texts, and
    /// `workers` only as a list of one size or more.
    static func checkCreate(_ body: Data, fleet: String, csrSha256: String) throws {
        let refuse = CloudFleetError(.platform, "the kept create is not this fleet's create")
        guard let keys = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]).map({ Set($0.keys) }),
              keys == createFields || keys == createFields.union(["workers"]),
              let fields = try? JSONDecoder().decode(CreateBody.self, from: body),
              keys.contains("workers") == (fields.workers != nil),
              fields.workers.map({ !$0.isEmpty && $0.allSatisfy { CloudStatement.isName($0, most: 16) } }) ?? true,
              let said = try? CloudStatement.read(.create, text: fields.statement),
              said.fields["fleet"] == .text(fleet), said.fields["csr_sha256"] == .text(csrSha256),
              (try? CloudCSR(pem: fields.csr_pem))?.spkiSha256 == csrSha256
        else { throw refuse }
    }

    /// A body in the one form of this client: its keys sorted, no slash escaped.
    static func encoded(_ body: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(body)
    }

    /// `GET /api/cloud/fleets/<fleet>/status`, with the create's status token: `awaiting_payment` or `payment_expired`
    /// (no server, no bootstrap) until the payment is in, then the fleet's own states. Once the hub's first boot posted
    /// its certificates, they are checked here: the Hub CA signed itself, it issued the owner's certificate for
    /// `clientAuth`, that certificate holds the key whose SHA-256 is `csrSha256`, and both are valid at `now`. Only
    /// then is the bootstrap given back, for the claim to pin.
    public func fleetStatus(fleetId: String, statusToken: String, csrSha256: String, now: Date = Date()) async throws
        -> Status {
        let host = try CloudHubName.hostname(fleet: fleetId, domain: hubDomain)
        guard Self.isToken(statusToken) else { throw CloudFleetError(.platform, "the status token is not in its form") }
        struct Boot: Decodable { let ready: Bool, hub_ca_pem: String, owner_cert_pem: String }
        struct Answer: Decodable {
            let fleet_id: String, hub_hostname: String, state: String, private_cidr: String, hub_private_ip: String
            let servers: [Server]
            let bootstrap: Boot?
        }
        let answer: Answer = try await call("GET", "api/cloud/fleets/\(fleetId)/status", bearer: statusToken, taking: [200])
        guard answer.fleet_id == fleetId, answer.hub_hostname == host else {
            throw CloudFleetError(.platform, "the platform's answer names another fleet or hub")
        }
        var bootstrap: Bootstrap?
        if let boot = answer.bootstrap {
            guard boot.ready else { throw CloudFleetError(.platform, "the platform's bootstrap is not ready") }
            let ca = try CloudCertificate(pem: boot.hub_ca_pem), owner = try CloudCertificate(pem: boot.owner_cert_pem)
            try CloudChain.check(ca: ca, leaf: owner, keySha256: csrSha256, now: now)
            bootstrap = Bootstrap(ca: ca, owner: owner)
        }
        return Status(fleet: fleetId, hubHostname: host, state: answer.state, privateCIDR: answer.private_cidr,
                      hubPrivateIP: answer.hub_private_ip, servers: answer.servers, bootstrap: bootstrap)
    }

    /// `POST /api/cloud/fleets/<fleet>/servers`: a worker, by the owner's signed `cloud-server-add` statement, with the
    /// hub's join code for it (C-M3).
    public func addServer(fleet: String, machine: String, size: String, region: String, privateIP: String,
                          joinCode: String, ownerKey: any OwnerKey, at: Int? = nil) async throws -> Step {
        guard machine != "hub" else { throw CloudFleetError(.platform, "the hub is no worker") }
        guard Self.isJoinCode(joinCode) else { throw CloudFleetError(.platform, "the join code is not in its form") }
        let signed = try ownerKey.sign(CloudStatement.serverAdd(
            fleet: fleet, machine: machine, size: size, region: region, privateIP: privateIP,
            at: at ?? CloudStatementClock.next(fleet: fleet)))
        return try await serverStep("POST", "api/cloud/fleets/\(fleet)/servers", fleet: fleet, machine: machine,
                                    body: ["statement": signed.statement.text, "signature": signed.signature,
                                           "join_code": joinCode])
    }

    /// `DELETE /api/cloud/fleets/<fleet>/servers/<machine>`, by the owner's signed `cloud-server-remove` statement. The
    /// hub goes only with its fleet.
    public func removeServer(fleet: String, machine: String, ownerKey: any OwnerKey, at: Int? = nil) async throws -> Step {
        guard machine != "hub" else { throw CloudFleetError(.platform, "the hub is removed only with its fleet") }
        let signed = try ownerKey.sign(CloudStatement.serverRemove(
            fleet: fleet, machine: machine, at: at ?? CloudStatementClock.next(fleet: fleet)))
        return try await serverStep("DELETE", "api/cloud/fleets/\(fleet)/servers/\(machine)", fleet: fleet,
                                    machine: machine,
                                    body: ["statement": signed.statement.text, "signature": signed.signature])
    }

    private func serverStep(_ method: String, _ path: String, fleet: String, machine: String,
                            body: [String: String]) async throws -> Step {
        struct Answer: Decodable { let fleet_id: String, machine: String, state: String }
        let answer: Answer = try await call(method, path, body: body, taking: [202])
        guard answer.fleet_id == fleet, answer.machine == machine else {
            throw CloudFleetError(.platform, "the platform's answer names another fleet or server")
        }
        return Step(fleet: fleet, state: answer.state, machine: machine, exportRequestedAt: nil)
    }

    /// `POST /api/cloud/fleets/<fleet>/export`, by the owner's signed `cloud-export` statement.
    public func requestExport(fleet: String, ownerKey: any OwnerKey, at: Int? = nil) async throws -> Step {
        let signed = try ownerKey.sign(CloudStatement.export(fleet: fleet, at: at ?? CloudStatementClock.next(fleet: fleet)))
        struct Answer: Decodable { let fleet_id: String, state: String, export_requested_at: String }
        let answer: Answer = try await call("POST", "api/cloud/fleets/\(fleet)/export",
                                            body: ["statement": signed.statement.text, "signature": signed.signature],
                                            taking: [200])
        guard answer.fleet_id == fleet else { throw CloudFleetError(.platform, "the platform's answer names another fleet") }
        return Step(fleet: fleet, state: answer.state, machine: nil, exportRequestedAt: answer.export_requested_at)
    }

    /// `POST /api/cloud/fleets/<fleet>/delete`, by the owner's signed `cloud-delete` statement, which names the SHA-256
    /// of the export that they took (the hub's `X-Fleet-Backup-SHA256`, Q5).
    public func requestDelete(fleet: String, exportBundleSha256: String, ownerKey: any OwnerKey, at: Int? = nil)
        async throws -> Step {
        let signed = try ownerKey.sign(CloudStatement.delete(
            fleet: fleet, exportBundleSha256: exportBundleSha256, at: at ?? CloudStatementClock.next(fleet: fleet)))
        struct Answer: Decodable { let fleet_id: String, state: String }
        let answer: Answer = try await call("POST", "api/cloud/fleets/\(fleet)/delete",
                                            body: ["statement": signed.statement.text, "signature": signed.signature],
                                            taking: [202])
        guard answer.fleet_id == fleet else { throw CloudFleetError(.platform, "the platform's answer names another fleet") }
        return Step(fleet: fleet, state: answer.state, machine: nil, exportRequestedAt: nil)
    }

    // MARK: the pairing mailbox (C-M5)

    /// `POST /api/cloud/pair/<box>`: one write into one slot; the first write makes the box, which ends 10 minutes
    /// later. Gives the box's end, in the platform's ISO 8601.
    @discardableResult
    public func putPairSlot(boxId: String, slot: PairSlot, data: String) async throws -> String {
        guard Self.isPairBox(boxId), Self.isPairData(data) else {
            throw CloudFleetError(.pairing, "the box id or the slot's data is not in its form")
        }
        struct Answer: Decodable { let ok: Bool, expires_at: String }
        let answer: Answer = try await call("POST", "api/cloud/pair/\(boxId)", body: ["slot": slot.rawValue, "data": data],
                                            taking: [201])
        guard answer.ok else { throw CloudFleetError(.platform, "the platform did not write the slot") }
        return answer.expires_at
    }

    /// `GET /api/cloud/pair/<box>`: both slots of an open box, each nil until it is written.
    public func getPairBox(boxId: String) async throws -> PairBox {
        guard Self.isPairBox(boxId) else { throw CloudFleetError(.pairing, "the box id is not in its form") }
        struct Answer: Decodable { let csr: String?, reply: String?, expires_at: String }
        let answer: Answer = try await call("GET", "api/cloud/pair/\(boxId)", taking: [200])
        for slot in [answer.csr, answer.reply].compactMap({ $0 }) where !Self.isPairData(slot) {
            throw CloudFleetError(.platform, "a slot of the box is not in its form")
        }
        return PairBox(csr: answer.csr, reply: answer.reply, expiresAt: answer.expires_at)
    }

    // MARK: the call

    /// The most of an answer that is read: the largest, a status with both PEMs, is some kilobytes.
    static let answerMost = 256 * 1024

    /// **The answer, read only up to `answerMost`** while it arrives: a length above it ends the request at its
    /// headers, and a body that passes it ends there, so no answer is whole in memory before its size is checked.
    private func answer(to request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (bytes, response) = try await session.bytes(for: request)
        let tooLong = CloudFleetError(.platform, "the platform's answer is longer than this app reads")
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw CloudFleetError(.platform, "the platform gave no answer that this app reads")
        }
        guard http.expectedContentLength <= Int64(Self.answerMost) else {
            bytes.task.cancel()
            throw tooLong
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.answerMost {
                bytes.task.cancel()
                throw tooLong
            }
        }
        return (data, http)
    }

    /// The body of a refusal (`cloud-api.ts` `refused`).
    private struct RefusalWords: Decodable {
        let error: String
        let says: String
    }

    /// `body`: the keys of a JSON body; `raw`: a body's bytes as they go (a kept create).
    private func call<Answer: Decodable>(_ method: String, _ path: String, body: [String: String]? = nil, raw: Data? = nil,
                                         bearer: String? = nil, taking expected: Set<Int>) async throws -> Answer {
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let sent = try raw ?? body.map(Self.encoded) {
            request.httpBody = sent
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, http) = try await answer(to: request)
        guard expected.contains(http.statusCode) else {
            let words = try? JSONDecoder().decode(RefusalWords.self, from: data)
            throw Refusal(status: http.statusCode, code: words?.error ?? "", says: words?.says ?? "",
                          retryAfter: http.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) })
        }
        do {
            return try JSONDecoder().decode(Answer.self, from: data)
        } catch {
            throw CloudFleetError(.platform, "the platform's answer is not in its form")
        }
    }
}
