import Foundation
import Security
import Synchronization

/// **One transport for every request to a hub** (Wave C4, C-M13). A hub on the owner's private network is plain http,
/// and nothing here changes a request to it. A cloud hub (`<fleet>.<domain>`, port 443) takes TLS 1.3 with a client
/// certificate of its fleet's own Hub CA, and this app trusts it only by that CA's pin:
///
/// - **every hub session comes from `HubSessions.session`**, whose delegate (`HubSessionDelegate`) answers both TLS
///   challenges of a cloud hub's host and refuses a redirect, as `NoRedirects` did; a session with a delegate of its own
///   (`OwnerHub.Loader`, `CopyDownload`) hands its challenges to `HubSessions.handleChallenge`;
/// - **a request to a cloud hub goes on no other session** (N1): `hubData`, `hubBytes`, `hubRead` and
///   `OwnerMacKey.authorized` refuse a cloud hub's address on a session that does not pin it, such as
///   `URLSession.shared`, before the owner's key is read or a byte goes (`HubSessions.requirePinned`);
/// - **a host in the form of a cloud hub's name never gets the system's trust** (C4-M4): the server's chain must end
///   at its fleet's pinned Hub CA and nowhere else (`CloudTrustCheck`), and a host of no claimed fleet, or one whose
///   credential the store cannot read, is cancelled;
/// - **the client certificate is this device's identity of that fleet**, and a device that holds none is cancelled;
/// - **a cancel of this layer reaches the caller as the TLS failure that it is** (`HubSessions.surfaced`, C4-S1), never
///   as a cancel that a caller drops, with the system's own words for its code: this layer puts no words of its own on
///   a screen;
/// - **a certificate renews itself at two thirds of its life** over that same pinned channel (`CloudCertRenewer`),
///   started by the traffic to the hub itself.
///
/// A host that does not have a cloud hub's form gets the system's own handling, so every other request is as it was.

/// **The pin and the identity of one cloud hub.** Made only for a CA that is a CA and whose key is the pin.
public struct CloudHostCredential: Sendable {
    public let fleet: String
    public let hubHostname: String
    public let caDer: Data
    public let caSpkiSha256: String
    /// This device's identity of the fleet, read at each handshake; it throws when the store cannot say.
    let identity: @Sendable () throws -> SecIdentity?

    public init?(fleet: String, hubHostname: String, caDer: Data, caSpkiSha256: String,
                 identity: @escaping @Sendable () throws -> SecIdentity?) {
        guard let host = CloudHubName.normalized(hubHostname), CloudHubName.fleet(ofHost: host) == fleet,
              let ca = try? CloudCertificate(der: caDer), ca.isCA, ca.spkiSha256 == caSpkiSha256
        else { return nil }
        self.fleet = fleet
        self.hubHostname = host
        self.caDer = caDer
        self.caSpkiSha256 = caSpkiSha256
        self.identity = identity
    }
}

/// **What this process knows of cloud hubs, by their names** (`CloudHubName.normalized`). The shared registry reads this
/// device's claimed fleets (`CloudCredentials.system`) the first time a hub session meets a host in the form
/// `<fleet>.<domain>`, so the app, the program inside it and every client get the pin with no step of their own. Only a
/// found pin is kept; a removal of the fleet takes it out (`CloudCredentials.remove`).
public final class CloudTrustRegistry: Sendable {
    public static let shared = CloudTrustRegistry { CloudCredentials.system.lookup(host: $0) }

    /// **Why this layer cancelled a host's TLS** (C4-S1): the `URLError` code that a caller gets in place of the
    /// cancel (`HubSessions.surfaced`), and words for a log (`HubSessions.refusalKey`).
    public struct Refusal: Equatable, Sendable {
        public let code: URLError.Code
        public let why: String
    }

    private let hosts = Mutex<[String: CloudHostCredential]>([:])
    private let refusals = Mutex<[String: Refusal]>([:])
    private let source: (@Sendable (String) -> CloudCredentialLookup)?
    /// The time at which a server's chain is checked: a test's; nil is now.
    let verifyAt: Date?

    /// `source`: where a host that was not registered is looked up; none for a test's own registry, whose other cloud
    /// hosts are then `unclaimed`.
    public convenience init(source: (@Sendable (String) -> CloudCredentialLookup)? = nil) {
        self.init(source: source, verifyAt: nil)
    }

    init(source: (@Sendable (String) -> CloudCredentialLookup)?, verifyAt: Date?) {
        self.source = source
        self.verifyAt = verifyAt
    }

    public func register(_ credential: CloudHostCredential) {
        hosts.withLock { $0[credential.hubHostname] = credential }
    }

    /// Forgets the host's pin and its last refusal.
    public func remove(host: String) {
        let name = Self.key(host)
        hosts.withLock { $0[name] = nil }
        refusals.withLock { $0[name] = nil }
    }

    /// **The one answer for a host's TLS** (C4-M4): `notCloud` only for a host that does not have a cloud hub's form.
    public func lookup(host: String) -> CloudCredentialLookup {
        guard CloudHubName.isCloudForm(host) else { return .notCloud }
        guard let name = CloudHubName.normalized(host) else {
            return .error(CloudFleetError(.hostname, "the hub's name ends in more than one dot"))
        }
        if let known = hosts.withLock({ $0[name] }) { return .found(known) }
        guard let source else { return .unclaimed }
        let found = source(name)
        if case .found(let credential) = found {
            guard credential.hubHostname == name else {
                return .error(CloudFleetError(.hostname, "the store gave the pin of another hub"))
            }
            hosts.withLock { $0[name] = credential }
        }
        return found
    }

    /// The pin of a claimed cloud hub, or nil for any other host and for a store that cannot say.
    public func credential(forHost host: String) -> CloudHostCredential? {
        if case .found(let credential) = lookup(host: host) { return credential }
        return nil
    }

    /// Whether `url`'s host has a cloud hub's form, whose redirect every hub session refuses.
    public func isCloudHub(_ url: URL?) -> Bool { CloudHubName.isCloudForm(url?.host) }

    /// Why this layer last cancelled the host's TLS, until a handshake with it passes.
    public func refusal(host: String) -> Refusal? {
        let name = Self.key(host)
        return refusals.withLock { $0[name] }
    }

    /// The words of `refusal(host:)`, for a log and a reach line.
    public func lastRefusal(host: String) -> String? { refusal(host: host)?.why }

    func refused(_ host: String, _ code: URLError.Code, _ why: String) {
        let name = Self.key(host)
        refusals.withLock { $0[name] = Refusal(code: code, why: why) }
    }

    /// The host's server passed its pin: what was refused before says nothing now.
    func passed(_ host: String) {
        let name = Self.key(host)
        _ = refusals.withLock { $0.removeValue(forKey: name) }
    }

    /// The key of a host here: its normalized name, or the name as it came when it has none.
    private static func key(_ host: String) -> String { CloudHubName.normalized(host) ?? host.lowercased() }
}

/// **The check of a cloud hub's server certificate** (Q2): the SSL policy for that host name, the pinned Hub CA as the
/// one anchor, no fetch from the network, and a chain of exactly the server's certificate and that CA.
public enum CloudTrustCheck {
    /// `date`: a test's time; nil is now.
    public static func passes(_ trust: SecTrust, host: String, credential: CloudHostCredential, at date: Date? = nil)
        -> Bool {
        guard let ca = try? CloudCertificate(der: credential.caDer), ca.spkiSha256 == credential.caSpkiSha256,
              let anchor = SecCertificateCreateWithData(nil, credential.caDer as CFData),
              SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString)) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [anchor] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess
        else { return false }
        if let date, SecTrustSetVerifyDate(trust, date as CFDate) != errSecSuccess { return false }
        guard SecTrustEvaluateWithError(trust, nil),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], chain.count == 2
        else { return false }
        return SecCertificateCopyData(chain[1]) as Data == credential.caDer
    }
}

public enum HubSessions {
    /// What a hub session does with a redirect: `refuse` as `NoRedirects`; `follow` for the clients that followed one
    /// before, for a plain http hub only. A cloud hub's redirect is refused in both.
    public enum Redirects: Sendable { case refuse, follow }

    /// **The session of a hub client**: its own configuration, TLS 1.3 at least, and the hub delegate.
    public static func session(configuration: URLSessionConfiguration, redirects: Redirects = .refuse,
                               registry: CloudTrustRegistry = .shared) -> URLSession {
        harden(configuration)
        return URLSession(configuration: configuration, delegate: HubSessionDelegate(redirects: redirects, registry: registry),
                          delegateQueue: nil)
    }

    /// TLS 1.3 at least, the only version of the cloud gate (`cloud_gate.py`); a plain http hub has no TLS to change.
    public static func harden(_ configuration: URLSessionConfiguration) {
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv13
    }

    /// **The answer to one challenge of a hub session**, for a delegate of its own to give in its two lines. A host that
    /// does not have a cloud hub's form gets the system's own handling. Every other host fails closed (C4-M4) unless it
    /// is a claimed fleet's hub: its server must pass `CloudTrustCheck` against the pin, and its request for a client
    /// certificate gets this device's identity. Each cancel says why in the registry (`surfaced`), by its code:
    /// `serverCertificateUntrusted` for a server that is not the pin's; `clientCertificateRequired` for a device that
    /// holds no certificate of the hub's fleet; `secureConnectionFailed` for a store that cannot say now (a locked
    /// Keychain, a file that cannot be read, N6), which is no fault of the certificate.
    public static func handleChallenge(_ challenge: URLAuthenticationChallenge, registry: CloudTrustRegistry = .shared)
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        let host = space.host
        func refuse(_ code: URLError.Code, _ why: String) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            registry.refused(host, code, why)
            return (.cancelAuthenticationChallenge, nil)
        }
        let credential: CloudHostCredential
        switch registry.lookup(host: host) {
        case .notCloud: return (.performDefaultHandling, nil)
        case .found(let found): credential = found
        case .unclaimed:
            return refuse(.clientCertificateRequired, "this device claimed no fleet of this cloud hub, so it pins no Hub CA for it")
        case .error(let error):
            return refuse(.secureConnectionFailed, "this device could not read its credential of this cloud hub: \(error.localizedDescription)")
        }
        switch space.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust:
            guard let trust = space.serverTrust,
                  CloudTrustCheck.passes(trust, host: credential.hubHostname, credential: credential,
                                         at: registry.verifyAt) else {
                return refuse(.serverCertificateUntrusted, "the hub's certificate does not chain to the fleet's pinned Hub CA")
            }
            registry.passed(host)
            return (.useCredential, URLCredential(trust: trust))
        case NSURLAuthenticationMethodClientCertificate:
            let identity: SecIdentity?
            do {
                identity = try credential.identity()
            } catch {
                return refuse(.secureConnectionFailed, "this device could not read its certificate of the fleet: \(error.localizedDescription)")
            }
            guard let identity else { return refuse(.clientCertificateRequired, "this device holds no certificate of the fleet") }
            return (.useCredential, URLCredential(identity: identity, certificates: nil, persistence: .none))
        default:
            // The gate asks for nothing else, and no password of this Mac goes to a cloud hub.
            return refuse(.userAuthenticationRequired, "the hub asked for \(space.authenticationMethod)")
        }
    }

    /// **The key of this layer's words in the `userInfo` of an error that it makes** (`surfaced`, `requirePinned`): why
    /// it refused, for a log. The error's description stays the system's own for its code, so no words of this layer
    /// reach a screen; and `HubReach.worthAgain` never tries an error that carries the key again.
    public static let refusalKey = "FounderizerHubRefusal"

    /// **A cancel that this layer made, as the TLS failure that it is** (C4-S1): a cancelled TLS challenge ends its
    /// request as `URLError.cancelled`, which the callers drop as the owner's own cancel, and which says nothing to
    /// `HubReach`. When the caller's task was not cancelled and the registry holds a refusal of the request's host, the
    /// error becomes `URLError` of the refusal's code, with its words under `refusalKey`. Any other error is as it came.
    public static func surfaced(_ error: Error, url: URL?, registry: CloudTrustRegistry = .shared) -> Error {
        guard let cancel = error as? URLError, cancel.code == .cancelled, !Task.isCancelled,
              let host = url?.host ?? cancel.failingURL?.host, let refusal = registry.refusal(host: host)
        else { return error }
        var info: [String: Any] = [refusalKey: refusal.why]
        if let failing = url ?? cancel.failingURL { info[NSURLErrorFailingURLErrorKey] = failing }
        return URLError(refusal.code, userInfo: info)
    }

    /// **The session of a hub client that took `URLSession.shared` before** (N1): the system's own times (60 seconds
    /// for the next byte, seven days in all), nothing kept, a redirect followed for a plain hub only, and a cloud hub's
    /// pin and this device's certificate. One for all of them, because a session with a delegate lives until it is
    /// invalidated.
    public static let common: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return session(configuration: configuration, redirects: .follow)
    }()

    /// Whether `session` answers a cloud hub's two TLS challenges: a hub session (`session(configuration:)`), or one
    /// whose own delegate hands them to `handleChallenge` (`HubChallengeForwarding`). `URLSession.shared` and a session
    /// with no delegate never do: they give a cloud hub's name the system's trust, with no pin, no certificate of this
    /// device, any TLS version and every redirect.
    public static func pins(_ session: URLSession) -> Bool {
        session.delegate is HubSessionDelegate || session.delegate is any HubChallengeForwarding
    }

    /// **A request to a cloud hub goes only on a session that pins it** (N1): for a host in the form of a cloud hub's
    /// name on any other session, this throws before anything is signed or sent, so no bearer key and no byte leave
    /// this device. Every other host is as it was. The error is `URLError.serverCertificateUntrusted` with its words
    /// under `refusalKey`: such a session would not check the hub's certificate against its pin.
    public static func requirePinned(_ session: URLSession, for url: URL?) throws {
        guard CloudHubName.isCloudForm(url?.host), !pins(session) else { return }
        var info: [String: Any] = [refusalKey: "the session of this request does not pin the cloud hub's Hub CA"]
        if let url { info[NSURLErrorFailingURLErrorKey] = url }
        throw URLError(.serverCertificateUntrusted, userInfo: info)
    }

    /// `body`, whose error comes out through `surfaced` for `url`: the one wrap of each send of a hub client.
    public static func surfacing<T>(_ url: URL?, registry: CloudTrustRegistry = .shared,
                                    _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            throw surfaced(error, url: url, registry: registry)
        }
    }
}

/// **A session delegate of its own that answers both TLS challenges of a hub with `HubSessions.handleChallenge`**, at
/// the session's level and, when it has that method, at the task's: a session with such a delegate pins a cloud hub
/// (`HubSessions.pins`). Only a delegate that does exactly that takes this name (`CloudClientTests` reads each one).
protocol HubChallengeForwarding: URLSessionDelegate {}

/// **The delegate of every hub session**: no redirect (as `NoRedirects`), and the two TLS challenges of a cloud hub.
/// It answers a challenge at the session's level and at the task's, so a task with a delegate of its own keeps them.
public final class HubSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let redirects: HubSessions.Redirects
    let registry: CloudTrustRegistry

    public init(redirects: HubSessions.Redirects = .refuse, registry: CloudTrustRegistry = .shared) {
        self.redirects = redirects
        self.registry = registry
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let cloud = registry.isCloudHub(response.url) || registry.isCloudHub(request.url)
        completionHandler(redirects == .follow && !cloud ? request : nil)
    }

    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = HubSessions.handleChallenge(challenge, registry: registry)
        completionHandler(disposition, credential)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (disposition, credential) = HubSessions.handleChallenge(challenge, registry: registry)
        completionHandler(disposition, credential)
    }
}

/// **A cloud fleet's device certificate renews itself** (C-M10, C4-S4): from two thirds of its life on, a new key and
/// its request go to the hub's `POST /ui/cloud/certs/renew` over the pinned channel, with the certificate that is still
/// valid; the answer must chain to the pinned Hub CA and hold the new key, and then the record swaps to it in one write
/// (`CloudCredentials.renew`). A certificate that ended cannot renew this way: the gate cuts it, so it is `expired`,
/// and the fleet's recovery path follows.
///
/// - **One renewal of a fleet at a time on this device** (N2): in this process whichever renewer starts it (`running`
///   is the type's), and across the processes that read one store, the app and `founderizer-cli`, by the store's hold
///   (`CloudCredentialStore.holdRenewal`). A renewal that finds the hold taken leaves every key and the record alone.
/// - **No key is lost to a crash**: the new key's tag is in the record before the key is made, and the next renewal
///   removes a key that a renewal left (`CloudCredentials.renewalKey`). The old key and its certificate stay until the
///   new certificate is checked against the pin and the record names it, and the swap happens only while the record
///   still names this renewal's key (`CloudCredentials.renew`).
/// - **The traffic to a cloud hub starts it** (`renewIfDue(for:)`, from `hubData` in the app and from `SessionTransport`
///   in `founderizer-cli`): at most once an hour for each fleet, in a task of its own, so no read waits for it.
///
/// The route's wire (for the hub's side, C2a): a body of exactly `{"csr_pem": <PEM>}`; the role and the device come
/// from the mTLS certificate that the gate verified, never from the body; the answer is `issue_device_cert`'s own
/// (`cert_pem`, `ca_pem`, `tbs_sha256`, `cn`, `not_after`), of which this app reads `cert_pem` only. **The hub must not
/// revoke the certificate that asked** when it issues the new one: an answer lost on the way leaves this device with the
/// old certificate only, which must still open the gate for the next try.
public final class CloudCertRenewer: Sendable {
    public enum Outcome: Equatable, Sendable {
        case notClaimed
        case fresh(due: Date)
        case renewing
        case renewed(until: Date)
        case expired
    }

    public static let route = "ui/cloud/certs/renew"
    /// The renewer of this device's own fleets, which the hub traffic starts.
    public static let shared = CloudCertRenewer()
    /// How often the traffic to one fleet's hub looks at its certificate.
    public static let checkEvery: TimeInterval = 3600

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        return HubSessions.session(configuration: configuration)
    }()

    /// The fleets whose renewal runs now, in this process.
    private static let running = Mutex<Set<String>>([])

    let credentials: CloudCredentials
    let session: URLSession
    /// When the traffic last started a look at each fleet's certificate.
    private let looked = Mutex<[String: Date]>([:])

    /// `session`: a test's; the app's is a hub session of the shared registry. The request goes through `hubData`, so it
    /// carries the owner's bearer key of the hub on the Mac, filed by the hub's name (`OwnerMacKey.cloudName`).
    public init(credentials: CloudCredentials = .system, session: URLSession? = nil) {
        self.credentials = credentials
        self.session = session ?? Self.defaultSession
    }

    /// **The look that the hub traffic starts**: for a request to a cloud hub, at most once in `checkEvery` for its
    /// fleet, `renewIfDue(fleet:)` in a task of its own. It never waits and never throws; the task is given back for a
    /// test.
    @discardableResult
    public func renewIfDue(for url: URL?, now: Date = Date()) -> Task<Outcome?, Never>? {
        guard url?.scheme?.lowercased() == "https", let host = url?.host, let name = CloudHubName.normalized(host),
              let fleet = CloudHubName.fleet(ofHost: name)
        else { return nil }
        let due = looked.withLock { last -> Bool in
            if let at = last[fleet], at <= now, now.timeIntervalSince(at) < Self.checkEvery { return false }
            last[fleet] = now
            return true
        }
        guard due else { return nil }
        return Task.detached(priority: .utility) { [self] in try? await renewIfDue(fleet: fleet, now: now) }
    }

    public func renewIfDue(fleet: String, now: Date = Date()) async throws -> Outcome {
        if let outcome = try notDue(fleet: fleet, now: now) { return outcome }
        guard Self.running.withLock({ $0.insert(fleet).inserted }) else { return .renewing }
        defer { _ = Self.running.withLock { $0.remove(fleet) } }
        // Another process of this device renews the fleet now: its key and its record are its own (N2).
        guard let hold = try credentials.store.holdRenewal(fleet: fleet) else { return .renewing }
        defer { hold.release() }
        // A renewal of another process that ended before this hold left a certificate that is not due.
        if let outcome = try notDue(fleet: fleet, now: now) { return outcome }
        let (key, claimed) = try credentials.renewalKey(fleet: fleet)
        do {
            let csr = try CloudCSR.make(key: key, commonName: claimed.slot)
            guard let url = URL(string: "https://\(claimed.hubHostname)/\(Self.route)") else {
                throw CloudFleetError(.hostname, "the hub's name is not an address")
            }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONEncoder().encode(["csr_pem": csr.pem])
            let (data, response) = try await session.hubData(for: request)
            guard let http = response as? HTTPURLResponse else { throw CloudFleetError(.renewal, "the hub gave no HTTP answer") }
            guard http.statusCode == 200 else {
                throw CloudFleetError(.refused, "the hub refused the renewal (\(http.statusCode))")
            }
            struct Issued: Decodable { let cert_pem: String }
            guard let issued = try? JSONDecoder().decode(Issued.self, from: data) else {
                throw CloudFleetError(.renewal, "the hub's answer holds no certificate")
            }
            let certificate = try CloudCertificate(pem: issued.cert_pem)
            try credentials.renew(fleet: fleet, key: key, certificate: certificate, now: now)
            return .renewed(until: certificate.notAfter)
        } catch {
            try? credentials.abandonRenewal(fleet: fleet, keyTag: key.tag)
            throw error
        }
    }

    /// What a fleet whose certificate is not due now gives, or nil when it is due.
    private func notDue(fleet: String, now: Date) throws -> Outcome? {
        guard let record = try credentials.store.record(fleet: fleet), record.isClaimed, let der = record.certificateDer
        else { return .notClaimed }
        let current = try CloudCertificate(der: der)
        switch current.life(at: now) {
        case .notYetValid, .fresh: return .fresh(due: current.renewalDate)
        case .expired: return .expired
        case .renew: return nil
        }
    }
}
