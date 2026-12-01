import Foundation
import Synchronization

/// **Contabo's four API values** (the owner's "Yes, as drawn: four fields and Connect" of 25 November 2026): Contabo's
/// API takes no token, but an OAuth password grant of the account's Client ID and Client Secret, its API user (the
/// email of the Customer Control Panel's sign-in) and its API password, all four on one page of that panel
/// (my.contabo.com › API). The Mac's keychain keeps all four as one item, as it keeps another provider's token.
public struct ContaboKeys: Codable, Equatable, Sendable {
    public let clientID: String
    public let clientSecret: String
    public let user: String
    public let password: String

    /// The four values as they were pasted, or nil when one is not of its form: the ID, the secret and the user are
    /// one word each, the user an email, and the password keeps its own spaces (only a line end that a copy added
    /// goes). Nothing goes to Contabo before this.
    public init?(clientID: String, clientSecret: String, user: String, password: String) {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let password = password.trimmingCharacters(in: .newlines)
        guard Self.word(id, 1...128), Self.word(secret, 8...256), Self.word(user, 3...254), user.contains("@"),
              (1...256).contains(password.count),
              !password.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        self.clientID = id; self.clientSecret = secret; self.user = user; self.password = password
    }

    /// One word of printable ASCII, of a length in `count`.
    static func word(_ value: String, _ count: ClosedRange<Int>) -> Bool {
        count.contains(value.utf8.count) && value.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    /// The keychain's form of the four, and back. A stored item that is not whole is no item.
    var stored: Data { (try? JSONEncoder.sorted.encode(self)) ?? Data() }

    init?(stored: Data) {
        guard let keys = try? JSONDecoder().decode(ContaboKeys.self, from: stored),
              let checked = ContaboKeys(clientID: keys.clientID, clientSecret: keys.clientSecret, user: keys.user,
                                        password: keys.password) else { return nil }
        self = checked
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

/// **One Contabo account's access while a call lasts**: Contabo's OAuth server gives an access token for the four
/// values, which lives some minutes, and a build waits at Contabo for hours. So each request asks this for the token,
/// which is fetched again shortly before it ends, and once more after Contabo refused one (`CloudCall.answer`).
final class ContaboSession: Sendable {
    static let tokenURL = URL(string: "https://auth.contabo.com/auth/realms/contabo/protocol/openid-connect/token")!

    let keys: ContaboKeys
    private let held = Mutex<(token: String, until: Date)?>(nil)

    init(_ keys: ContaboKeys) { self.keys = keys }

    /// What a refusal's words must never show: the secret, the password and the token of now.
    var hidden: [String] {
        [keys.clientSecret, keys.password] + (held.withLock { $0?.token }.map { [$0] } ?? [])
    }

    /// The access token, the held one while it has more than half a minute to live; `fresh` fetches a new one.
    func bearer(_ exchange: ProviderExchange, fresh: Bool = false) async throws -> String {
        if !fresh, let held = held.withLock({ $0 }), held.until > Date() { return held.token }
        var request = URLRequest(url: Self.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(Self.form([("client_id", keys.clientID), ("client_secret", keys.clientSecret),
                                           ("username", keys.user), ("password", keys.password),
                                           ("grant_type", "password")]).utf8)
        let data: Data, http: HTTPURLResponse
        do { (data, http) = try await exchange(request) } catch { throw CloudError.unreachable(.contabo) }
        let object = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
        switch http.statusCode {
        case 200...299:
            guard let token = object["access_token"] as? String, !token.isEmpty else { throw CloudError.notUnderstood(.contabo) }
            let life = (object["expires_in"] as? NSNumber)?.doubleValue ?? 300
            held.withLock { $0 = (token, Date().addingTimeInterval(max(life - 30, 10))) }
            return token
        case 429:
            throw CloudError.rateLimited(.contabo)
        default:
            // The OAuth server's own codes for values that it does not take (RFC 6749, 5.2): one of the four is wrong.
            let code = object["error"] as? String ?? ""
            if [400, 401].contains(http.statusCode),
               ["invalid_grant", "invalid_client", "unauthorized_client"].contains(code) || code.isEmpty {
                throw CloudError.tokenNotAccepted(.contabo)
            }
            var says = ((object["error_description"] as? String) ?? code)
            for secret in hidden where !secret.isEmpty {
                says = says.replacingOccurrences(of: secret, with: String(l10n: "(not shown)"))
            }
            says = says.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
            throw CloudError.refused(.contabo, says.isEmpty || says.hasPrefix("<")
                                     ? String(l10n: "it answered \(http.statusCode) and said nothing.") : String(says.prefix(300)))
        }
    }

    /// A form body, each value escaped but for the letters, digits and `-._~` (RFC 3986's unreserved).
    static func form(_ pairs: [(String, String)]) -> String {
        var plain = CharacterSet()
        plain.insert(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return pairs.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: plain) ?? "")"
        }.joined(separator: "&")
    }
}

/// **Contabo's products as this app sells them, with their prices**: Contabo's API gives no price (the owner's yes of
/// 25 November 2026 to "the price of each Contabo product from a table that this app keeps"). The Cloud VPS of
/// Contabo's own price list on 1 December 2026 (contabo.com/en/vps/, each product's page): its API id (the spec's
/// table of `productId`), what it is made of, what one month costs on a term of one month in euros without VAT, the
/// setup fee of that term, and what each region adds to a month. Asia (Singapore) and Australia (Sydney) had none free
/// that day for any of them, so no product is offered there. A change of Contabo's prices is a change of this table.
struct ContaboProduct: Sendable {
    let id: String
    let name: String
    let cores: Int
    let memoryGB: Int
    let diskGB: Int
    let price: Decimal
    let setup: Decimal
    /// What each region adds to a month; the European Union (Germany) adds nothing. A region that is not here has none.
    let regions: [String: Decimal]

    static let currency = "EUR"

    static let all: [ContaboProduct] = [
        ContaboProduct(id: "V153", name: "Cloud VPS 4", cores: 4, memoryGB: 8, diskGB: 100, price: 5.5, setup: 2,
                       regions: ["EU": 0, "UK": 1.05, "US-east": 1.55, "US-central": 1.05, "US-west": 1.3,
                                 "JPN": 2.55, "IND": 2.4]),
        ContaboProduct(id: "V154", name: "Cloud VPS 6", cores: 6, memoryGB: 12, diskGB: 200, price: 7.5, setup: 0,
                       regions: ["EU": 0, "UK": 1.6, "US-east": 2.4, "US-central": 1.6, "US-west": 2,
                                 "JPN": 4, "IND": 3.7]),
        ContaboProduct(id: "V155", name: "Cloud VPS 8", cores: 8, memoryGB: 24, diskGB: 300, price: 14, setup: 0,
                       regions: ["EU": 0, "UK": 3.25, "US-east": 4.75, "US-central": 3.25, "US-west": 4,
                                 "JPN": 8, "IND": 7.4]),
        ContaboProduct(id: "V156", name: "Cloud VPS 12", cores: 12, memoryGB: 48, diskGB: 400, price: 25, setup: 0,
                       regions: ["EU": 0, "UK": 5.8, "US-east": 8.55, "US-central": 5.8, "US-west": 7.15,
                                 "JPN": 14.3, "IND": 13.2]),
        ContaboProduct(id: "V157", name: "Cloud VPS 16", cores: 16, memoryGB: 64, diskGB: 500, price: 37, setup: 0,
                       regions: ["EU": 0, "UK": 8.55, "US-east": 12.6, "US-central": 8.55, "US-west": 10.6,
                                 "JPN": 21.15, "IND": 19.55]),
        ContaboProduct(id: "V158", name: "Cloud VPS 18", cores: 18, memoryGB: 96, diskGB: 600, price: 49, setup: 0,
                       regions: ["EU": 0, "UK": 11.3, "US-east": 16.7, "US-central": 11.3, "US-west": 14,
                                 "JPN": 28.05, "IND": 25.85]),
    ]
}

extension CloudServers {
    // MARK: - Contabo

    /// How often, and how many times, a Contabo server is read while Contabo makes it: from a few minutes to some
    /// hours, as Contabo checks an order (the owner's yes of 25 November 2026 to "Contabo can take from a few minutes
    /// to some hours to make a server"). Six hours; a server that comes later stays in the account, paid, and its
    /// record keeps its id (`paidNotReady`).
    static let contaboStep = Duration.seconds(30)
    static let contaboReads = 720
    /// **How long after the call a server's first boot may no longer count on its network key**, in seconds: the key
    /// lives `joinKeyLife`, and a first boot can wait up to `InstallPlan.aptLockWait` (20 minutes) for apt's lock
    /// before it joins (`userData`). A server that ran later gets its system again with a new key (`contabo`).
    static let contaboKeyMargin = joinKeyLife - 30 * 60

    /// **A server at Contabo, which bills by the month** (the owner's "Also buy from the app", 25 November 2026). The
    /// offer is a VPS that the account bought with no system on it (Contabo's state `uninstalled`), which costs nothing
    /// more, or a product of this app's table (`ContaboProduct`), which Contabo buys for one month with the account's
    /// own way to pay (`contaboBuy`, which buys once at most). Either gets Ubuntu 24.04, this app's key as a secret of
    /// the account, the first boot's script as its cloud-init, and the build's name as its display name, by which a
    /// press finds it again.
    ///
    /// **Nothing is taken back.** Contabo's API deletes no server, only cancels it to the end of its term, and a server
    /// that was bought is paid: a step that fails after the purchase or the setup leaves it in the account, and the
    /// error says so with its id (`paidNotReady`), which the build's record keeps, so that a remove and Start again can
    /// cancel it.
    ///
    /// **The network's key against a slow order**: the key in the first boot's script lives one hour
    /// (`joinKeyLife`), and Contabo can take longer to make the server. A server that ran only 30 minutes or more after
    /// the call (`contaboKeyMargin`), when its first boot may find the key dead, gets its system again at once, with a
    /// new key, before the join's own wait starts. `rekey` gives that key, or nil when the server joined the network
    /// already, or when the network's list cannot say (a reader of 1 December 2026: a Mac that slept through the wait
    /// sees `running` late, and a server that joined must never lose its system). One that ran sooner keeps its first
    /// boot.
    ///
    /// **The id of a paid server is told at once** (`bought`), before the wait of up to six hours: a quit, an update or
    /// a restart of the app in that time would else leave the build's record with no id, and so no remove that cancels
    /// it.
    ///
    /// **No provider firewall yet**, as at Hostinger: no proof says that Contabo's firewall with no rule lets a
    /// server's own outbound connections answer, and a server that cannot reach Tailscale never joins. The install's
    /// own firewall stands from the install on.
    func contabo(_ made: Made, use: CloudServerUse, key: SSHPublicKey, userData: String, offer: CloudOffer?,
                 rekey: (@Sendable () async throws -> String?)?, bought: (@Sendable (String) -> Void)?,
                 _ call: CloudCall) async throws -> CloudServer {
        let started = now()
        let image = try await contaboImage(call)
        guard let chosen = Self.only(offer, in: try await contaboOffers(use, call)).first else {
            throw Self.none(of: offer, at: provider)
        }
        let secret = try await contaboKey(key, call)
        let machine: Int
        if let bought = Self.contaboBought(chosen.type) {
            try await contaboSetUp(bought, image: image, key: secret, userData: userData, name: made.name, call)
            machine = bought
        } else {
            machine = try await contaboBuy(chosen, image: image, key: secret, userData: userData, name: made.name, call)
        }
        bought?(String(machine))
        do {
            let ipv4 = try await contaboWait(machine, name: made.name, call)
            // The key of the first boot is dead, or can die before the boot uses it: the system again, with a new key.
            if let rekey, now().timeIntervalSince(started) >= TimeInterval(Self.contaboKeyMargin),
               let key = try await rekey() {
                let fresh = Self.userData(authKey: key, hostname: made.name)
                let answer = try await contaboInstall(machine, image: image, key: secret, userData: fresh, call)
                guard answer.ok else { throw call.failure(answer) }
            }
            return CloudServer(provider: provider, id: String(machine), name: made.name, ipv4: ipv4, type: chosen.type,
                               location: chosen.location, monthlyPrice: chosen.price, currency: chosen.currency,
                               firewallID: "")
        } catch {
            if case .paidNotReady = error as? CloudError { throw error }
            throw CloudError.paidNotReady(provider, made.name, String(machine))
        }
    }

    /// **The system of a VPS, new**: Ubuntu 24.04 with this app's key and the first boot's script, as `root`. A VPS
    /// that ran before loses what it held: only a VPS with no system, or one that this build bought, gets it.
    private func contaboInstall(_ id: Int, image: String, key: Int, userData: String,
                                _ call: CloudCall) async throws -> CloudCall.Answer {
        try await call.answer("PUT", provider.serverPath(String(id)), body: [
            "imageId": image, "sshKeys": [key], "userData": userData, "defaultUser": "root"])
    }

    /// **The setup of a VPS that the account bought with no system**, which charges nothing: its system, then the
    /// build's name as its display name. An answer that does not say what happened (none, or Contabo's own fault) can
    /// follow a setup that Contabo took: the VPS is read again by its id, outside a cancel of the page, and one that
    /// left `uninstalled` is being set up. Else the end is not known (`unsure` with the VPS's id as its mark, which the
    /// build's record keeps as not known, so that its name stays taken).
    private func contaboSetUp(_ id: Int, image: String, key: Int, userData: String, name: String,
                              _ call: CloudCall) async throws {
        var says: String?, unclear = false
        do {
            let answer = try await contaboInstall(id, image: image, key: key, userData: userData, call)
            if !answer.ok {
                guard answer.status >= 500 else { throw call.failure(answer) }
                let fault = call.failure(answer)
                var words = if case .refused(_, let said) = fault { said } else { fault.errorDescription ?? "" }
                while words.hasSuffix(".") { words.removeLast() }       // the line's own brackets end it
                says = words
                unclear = true
            }
        } catch CloudError.unreachable {
            unclear = true
        }
        if unclear, await !contaboLeft(id, call) {
            throw CloudError.unsure(provider, says: says, server: name, mark: String(id))
        }
        // The name is what a later press finds the server by; a name that did not take changes nothing else.
        _ = try? await call.answer("PATCH", provider.serverPath(String(id)), body: ["displayName": name])
    }

    /// Whether a VPS with no system left that state, read a few times while Contabo starts its setup.
    private func contaboLeft(_ id: Int, _ call: CloudCall) async -> Bool {
        await Task(operation: {
            for read in 0..<Self.findReads {
                if read > 0 { try? await self.pause(Self.slowStep) }
                guard let instance = try? await self.contaboInstance(id, call),
                      let state = instance["status"] as? String else { continue }
                if state != "uninstalled" { return true }
            }
            return false
        }).value
    }

    /// **The purchase of a new VPS, once at most**: for one month (`period` 1), with the account's own way to pay. No
    /// purchase starts while the account waits for Contabo's check of it, or for a payment (`contaboWaiting`). An answer
    /// that does not say what happened (none, Contabo's own fault, or one with no id) can follow a purchase that went
    /// through: the account's VPS are read again, outside a cancel of the page, and a new one with this build's name is
    /// the server; with none, the end is not known (`unsure`, whose words say to wait for it), which keeps the name, and
    /// no second purchase starts.
    private func contaboBuy(_ chosen: Offer, image: String, key: Int, userData: String, name: String,
                            _ call: CloudCall) async throws -> Int {
        let machines = try await contaboList("compute/instances", call)
        try contaboWaiting(machines)
        let before = Set(machines.compactMap(Self.contaboID))
        var says: String?
        do {
            let answer = try await call.answer("POST", "compute/instances", body: [
                "imageId": image, "productId": chosen.type, "region": chosen.location, "sshKeys": [key],
                "userData": userData, "period": 1, "displayName": name, "defaultUser": "root"])
            if answer.ok, let id = Self.contaboID((answer.object["data"] as? [[String: Any]])?.first) { return id }
            if !answer.ok, answer.status < 500 { throw call.failure(answer) }
            if !answer.ok {
                let fault = call.failure(answer)
                var words = if case .refused(_, let said) = fault { said } else { fault.errorDescription ?? "" }
                while words.hasSuffix(".") { words.removeLast() }
                says = words
            }
        } catch CloudError.unreachable {
            says = nil
        }
        guard let found = await Task(operation: { await self.contaboFind(name, before: before, call) }).value else {
            throw CloudError.unsure(provider, says: says, server: name, mark: "")
        }
        return found
    }

    /// **An account that waits for Contabo** buys nothing more: one whose earlier order waits for Contabo's check of
    /// the account (`verification_required`), or for its payment (`pending_payment`). Contabo makes that server once
    /// it is done, and a second order would only wait behind it.
    private func contaboWaiting(_ machines: [[String: Any]]) throws {
        let states = Set(machines.filter { !Self.contaboCancelled($0) }.compactMap { $0["status"] as? String })
        if states.contains("verification_required") {
            throw CloudError.refused(provider, String(l10n: "your account waits for Contabo's check of it. Answer Contabo's email \"Mandatory verification\", then try again."))
        }
        if states.contains("pending_payment") { throw CloudError.paymentPending(provider) }
    }

    /// The VPS that is new since `before` and has this build's name: the purchase gives the name, and a VPS that the
    /// owner bought at the same time in Contabo's panel has another one. Read a few times; nil when none comes.
    private func contaboFind(_ name: String, before: Set<Int>, _ call: CloudCall) async -> Int? {
        for read in 0..<Self.findReads {
            if read > 0 { try? await pause(Self.slowStep) }
            guard let machines = try? await contaboList("compute/instances", call) else { continue }
            let named = machines.first {
                (Self.contaboID($0).map { !before.contains($0) } ?? false) && $0["displayName"] as? String == name
            }
            if let id = named.flatMap(Self.contaboID) { return id }
        }
        return nil
    }

    /// Reads the server until it runs with its public IPv4 address, for at most `contaboReads` reads: every state of
    /// an order that Contabo still checks, pays or makes is waited for. A server that Contabo says failed
    /// (`error`, `product_not_available`) stops the wait at once. Either stop leaves a paid server in the account. A
    /// read that fails for anything but the four values themselves (Contabo's own fault, which its documents say to
    /// try again; a 404 of a server that it only begins to make; no network) is a missed read, and the wait goes on.
    private func contaboWait(_ id: Int, name: String, _ call: CloudCall) async throws -> String {
        for _ in 0..<Self.contaboReads {
            var instance: [String: Any]?
            do { instance = try await contaboInstance(id, call) } catch {
                if CloudStop.refusesToken(error) { throw error }
            }
            switch instance?["status"] as? String {
            case "running": if let ipv4 = Self.contaboIPv4(instance) { return ipv4 }
            case "error", "product_not_available": throw CloudError.paidNotReady(provider, name, String(id))
            default: break
            }
            try await pause(Self.contaboStep)
        }
        throw CloudError.paidNotReady(provider, name, String(id))
    }

    /// **Contabo's offers**: first each VPS that the account bought with no system on it, which costs nothing more,
    /// then each product of this app's table that fits, cheapest first, in the region nearest the Mac that has it,
    /// by what each month costs there.
    func contaboOffers(_ use: CloudServerUse, _ call: CloudCall) async throws -> [Offer] {
        let need = use == .hub ? ServerCheck.hubMemory : ServerCheck.agentMemory
        var bought: [Offer] = []
        for machine in try await contaboList("compute/instances", call)
        where machine["status"] as? String == "uninstalled" && !Self.contaboCancelled(machine) {
            guard let id = Self.contaboID(machine), let memory = (machine["ramMb"] as? NSNumber)?.intValue,
                  memory >= need.megabytes else { continue }
            let region = (machine["region"] as? String) ?? ""
            bought.append(Offer(type: "instance-\(id)", location: region, price: 0, currency: "",
                                cores: (machine["cpuCores"] as? NSNumber)?.intValue, memoryGB: Double(memory) / 1024,
                                diskGB: (machine["diskMb"] as? NSNumber).map { $0.intValue / 1024 },
                                plan: machine["productName"] as? String,
                                city: provider.locations.contains { $0.name == region } ? provider.place(region)
                                    : machine["regionName"] as? String,
                                paid: true, label: machine["name"] as? String))
        }
        let plans = ContaboProduct.all.compactMap { product -> Offer? in
            guard product.memoryGB * 1024 >= need.megabytes,
                  let region = provider.near(zone).first(where: { product.regions[$0] != nil }),
                  let extra = product.regions[region] else { return nil }
            let price = product.price + extra
            return Offer(type: product.id, location: region, price: price, currency: ContaboProduct.currency,
                         cores: product.cores, memoryGB: Double(product.memoryGB), diskGB: product.diskGB,
                         plan: product.name, firstPrice: product.setup > 0 ? price + product.setup : nil,
                         city: provider.place(region))
        }
        return bought + plans.enumerated().sorted { ($0.element.price, $0.offset) < ($1.element.price, $1.offset) }.map(\.element)
    }

    /// The id of a VPS that the account bought with no system, from its offer's type (`instance-<id>`); nil for a
    /// product of the table.
    static func contaboBought(_ type: String) -> Int? {
        type.hasPrefix("instance-") ? Int(type.dropFirst("instance-".count)) : nil
    }

    /// Contabo's id of Ubuntu 24.04, from its own list of standard images.
    private func contaboImage(_ call: CloudCall) async throws -> String {
        let images = try await contaboList("compute/images", call, query: [URLQueryItem(name: "standardImage", value: "true")])
        let plain = images.first { ($0["name"] as? String)?.lowercased() == provider.image && $0["gpu"] as? Bool != true }
        guard let id = plain?["imageId"] as? String,
              !id.isEmpty else { throw CloudError.notUnderstood(provider) }
        return id
    }

    /// The secret of this app's SSH key at Contabo, found by its name, which carries the key's fingerprint
    /// (`SSHPublicKey.name`), or made once. A secret of that name that another window made meanwhile is the same key.
    private func contaboKey(_ key: SSHPublicKey, _ call: CloudCall) async throws -> Int {
        func found() async throws -> Int? {
            let named = try await contaboList("secrets", call, query: [URLQueryItem(name: "type", value: "ssh"),
                                                                       URLQueryItem(name: "name", value: key.name)])
            return named.first { $0["name"] as? String == key.name && $0["type"] as? String == "ssh" }
                .flatMap { ($0["secretId"] as? NSNumber)?.intValue }
        }
        if let id = try await found() { return id }
        let answer = try await call.answer("POST", "secrets", body: ["name": key.name, "value": key.line, "type": "ssh"])
        if answer.ok, let id = ((answer.object["data"] as? [[String: Any]])?.first?["secretId"] as? NSNumber)?.intValue {
            return id
        }
        if answer.status == 409, let id = try await found() { return id }
        throw answer.ok ? CloudError.notUnderstood(provider) : call.failure(answer)
    }

    /// **Contabo's servers that run or ran**: a VPS with no system is an offer, not a server (`contaboOffers`), and one
    /// that is cancelled is going: Contabo ends it at the end of its term, so no agent goes on it. Each by the name that
    /// a build gave it, else by Contabo's own (`vmi123456`), with its system by the name of its image.
    func contaboServers(_ call: CloudCall) async throws -> [CloudExisting] {
        let machines = try await contaboList("compute/instances", call)
        let images = Dictionary(((try? await contaboList("compute/images", call)) ?? []).compactMap { image -> (String, String)? in
            guard let id = image["imageId"] as? String, let name = image["name"] as? String else { return nil }
            return (id, name)
        }, uniquingKeysWith: { first, _ in first })
        return machines.compactMap { machine in
            guard let id = Self.contaboID(machine), machine["status"] as? String != "uninstalled",
                  !Self.contaboCancelled(machine) else { return nil }
            let shown = (machine["displayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            guard let name = shown ?? machine["name"] as? String else { return nil }
            // "ubuntu-24.04" and "debian-12": the system, then its version.
            let image = (machine["imageId"] as? String).flatMap { images[$0] }?.split(separator: "-", maxSplits: 1).map(String.init)
            return CloudExisting(
                id: String(id), name: name, ipv4: Self.contaboIPv4(machine), type: (machine["productName"] as? String) ?? "",
                memoryMB: (machine["ramMb"] as? NSNumber)?.intValue, system: image?.first?.lowercased(),
                version: (image?.count ?? 0) > 1 ? image?[1] : nil,
                place: (machine["region"] as? String).flatMap { region in
                    provider.locations.contains { $0.name == region } ? provider.place(region) : machine["regionName"] as? String
                },
                running: machine["status"] as? String == "running", project: nil, madeFor: nil)
        }
    }

    /// **A remove at Contabo cancels the server**: Contabo's API deletes no VPS, so the server runs to the end of its
    /// term, and Contabo charges nothing more. A server that Contabo does not know for these keys is not there, as a
    /// 404 is at the other providers; one that is cancelled already (an earlier remove that the hub then refused) is not
    /// asked again.
    func contaboEnd(_ id: String, accepted: (@Sendable () -> Void)?, _ call: CloudCall) async throws -> CloudDeletion {
        let found = try await call.answer("GET", provider.serverPath(id))
        if found.status == 404 { return .notThere(call.failure(found)) }
        guard found.ok, let machine = (found.object["data"] as? [[String: Any]])?.first else {
            throw found.ok ? CloudError.notUnderstood(provider) : call.failure(found)
        }
        if !Self.contaboCancelled(machine) {
            let answer = try await call.answer("POST", provider.serverPath(id) + "/cancel", body: [:])
            guard answer.ok else { throw call.failure(answer) }
        }
        accepted?()
        return .deleted
    }

    /// The day that Contabo ends a cancelled server, at noon UTC so that it is the same day in every time zone; nil
    /// for one that is not cancelled, whose end Contabo does not say before its cancel.
    func contaboPaidUntil(_ id: String, _ call: CloudCall) async throws -> Date? {
        guard let machine = try await contaboInstance(Int(id) ?? -1, call),
              let text = machine["cancelDate"] as? String, !text.isEmpty else { return nil }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.timeZone = TimeZone(identifier: "UTC")
        day.dateFormat = "yyyy-MM-dd"
        if let date = day.date(from: String(text.prefix(10))) { return date.addingTimeInterval(12 * 3600) }
        return nil
    }

    /// One VPS of the account by its id; nil when Contabo does not know it.
    func contaboInstance(_ id: Int, _ call: CloudCall) async throws -> [String: Any]? {
        let answer = try await call.answer("GET", provider.serverPath(String(id)))
        if answer.status == 404 { return nil }
        guard answer.ok else { throw call.failure(answer) }
        return (answer.object["data"] as? [[String: Any]])?.first
    }

    /// One of Contabo's lists, page by page (100 a page, at most 20 pages): its answers hold their items in `data`.
    func contaboList(_ path: String, _ call: CloudCall, query: [URLQueryItem] = []) async throws -> [[String: Any]] {
        var found: [[String: Any]] = []
        for page in 1...20 {
            let answer = try await call.answer("GET", path, query: query + [URLQueryItem(name: "page", value: String(page)),
                                                                           URLQueryItem(name: "size", value: "100")])
            guard answer.ok else { throw call.failure(answer) }
            found += (answer.object["data"] as? [[String: Any]]) ?? []
            let pages = ((answer.object["_pagination"] as? [String: Any])?["totalPages"] as? NSNumber)?.intValue ?? 1
            if page >= pages { break }
        }
        return found
    }

    /// The secret of this app's key at Contabo, by its name, for its deletion; nil when there is none.
    func contaboKeyID(_ key: SSHPublicKey, _ call: CloudCall) async throws -> Int? {
        try await contaboList("secrets", call, query: [URLQueryItem(name: "type", value: "ssh"),
                                                       URLQueryItem(name: "name", value: key.name)])
            .first { $0["name"] as? String == key.name }.flatMap { ($0["secretId"] as? NSNumber)?.intValue }
    }

    static func contaboID(_ machine: [String: Any]?) -> Int? { (machine?["instanceId"] as? NSNumber)?.intValue }

    /// A server that Contabo ends at a day: cancelled, by its owner or by a remove of this app.
    static func contaboCancelled(_ machine: [String: Any]) -> Bool {
        (machine["cancelDate"] as? String).map { !$0.isEmpty } ?? false
    }

    /// A server's public IPv4 address, from its `ipConfig`.
    static func contaboIPv4(_ machine: [String: Any]?) -> String? {
        let ipv4 = ((machine?["ipConfig"] as? [String: Any])?["v4"] as? [String: Any])?["ip"] as? String
        return ipv4.flatMap { isIPv4($0) ? $0 : nil }
    }
}
