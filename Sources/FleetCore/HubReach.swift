import Foundation

/// What to tell the owner when this Mac cannot reach their hub, and what they can do about it.
///
/// A hub is their own machine on their own private network, so every failure here has an everyday cause: the
/// machine is asleep, this Mac is off the network, the address is wrong, or the hub serves somebody else's pages.
/// None of that is said by `URLError`'s own words, and a line like "the resource could not be loaded because the
/// App Transport Security policy requires the use of a secure connection" should never reach a person. A cloud hub is
/// reached over https, with its pin and this device's certificate (`HubSessions`), and its TLS has two short lines of
/// its own (the owner's yes of 6 December 2026).
public struct HubReach: Equatable, Sendable {
    /// The one line that says what happened.
    public let says: String
    /// The one thing to do about it, or nil when there is nothing to do but wait.
    public let next: String?

    public init(says: String, next: String? = nil) {
        self.says = says; self.next = next
    }

    /// The owner's words for one failed read of a hub.
    public static func words(_ error: Error, hub: URL?) -> HubReach {
        let at = hub.map { String(l10n: " at \(address(of: $0))") } ?? ""
        if let refusal = error as? HubError {
            switch refusal {
            case .invalidAddress:
                return HubReach(says: String(l10n: "That is not a hub address."),
                                next: String(l10n: "An address looks like http://100.84.1.2:8765 — the private address of your hub, and its port."))
            case .refusal(let refused) where refused.status == 403:
                // Never the hub's own words in brackets (fix round 3, item 50): "(owner only)" ended this line.
                return HubReach(says: String(l10n: "Your hub answered\(at), and it does not serve its pages to this Mac."),
                                next: String(l10n: "A hub serves the owner's own address only. Claim it from this Mac, or add this Mac to the same private network."))
            case .refusal(let refused) where refused.status == 404:
                return HubReach(says: String(l10n: "Something answered\(at), but it is not a Founderizer hub."),
                                next: String(l10n: "Check the address and the port."))
            case .refusal(let refused):
                // No status code in a line of his (review B8, fix round 2): "(503)" said nothing to him.
                return HubReach(says: String(l10n: "Your hub refused this read."), next: refused.words)
            case .invalidResponse:
                return HubReach(says: String(l10n: "Your hub answered something this app could not read."),
                                next: String(l10n: "It may run an older Founderizer. Update it from Updates on its own server."))
            case .unavailable:
                // The address is on System status, where he can change it: an error line says what failed, in a
                // few plain words, and no host or port (the owner's "avoid as much text as possible").
                return HubReach(says: String(l10n: "Your hub did not answer."), next: nil)
            }
        }
        let reason = error as? URLError
        // A cloud hub's name over https (`CloudHubName.isCloudForm`), by the hub's address or the one that failed: a hub
        // on the owner's own private network keeps its own lines, also when its address was typed with https.
        let read = hub ?? reason?.failingURL
        let cloud = read?.scheme?.lowercased() == "https" && CloudHubName.isCloudForm(read?.host)
        switch reason?.code {
        case .some(.appTransportSecurityRequiresSecureConnection):
            return HubReach(says: String(l10n: "This Mac refused to open a plain connection to your hub\(at)."),
                            next: String(l10n: "This is a setting of this app, not of your hub. Tell us, and we will put it right."))
        case .some(.cannotFindHost), .some(.dnsLookupFailed):
            return HubReach(says: String(l10n: "This Mac cannot find your hub\(at)."),
                            next: String(l10n: "Check the address, and that this Mac is on the same private network."))
        case .some(.cannotConnectToHost), .some(.networkConnectionLost):
            return HubReach(says: String(l10n: "Your hub did not answer."), next: String(l10n: "Check that its server is on."))
        case .some(.notConnectedToInternet):
            return HubReach(says: String(l10n: "This Mac has no network."), next: String(l10n: "Connect it, and this app reads again by itself."))
        case .some(.timedOut):
            return HubReach(says: String(l10n: "Your hub took too long to answer\(at)."),
                            next: String(l10n: "It may be busy or asleep. This app reads again by itself."))
        case .some(.secureConnectionFailed), .some(.serverCertificateUntrusted), .some(.serverCertificateHasBadDate),
             .some(.serverCertificateHasUnknownRoot), .some(.serverCertificateNotYetValid):
            if cloud {
                return HubReach(says: String(l10n: "Hub certificate mismatch."), next: String(l10n: "Try another network."))
            }
            return HubReach(says: String(l10n: "The connection to your hub could not be secured\(at)."),
                            next: String(l10n: "Check the address: a hub on your own private network is plain http."))
        case .some(.clientCertificateRejected), .some(.clientCertificateRequired):
            return HubReach(says: String(l10n: "Device not recognized."), next: String(l10n: "Link this device again."))
        default:
            return HubReach(says: String(l10n: "This Mac could not read your hub\(at)."),
                            next: String(l10n: "Check that the server is on, and that this Mac is on the same private network."))
        }
    }

    /// **Which failed reach of a hub the first run tries again by itself** (review A4, fix round 2): one the hub or the
    /// connection refused at once, three times more, two seconds apart. One that timed out already waited — 30 seconds
    /// for a claim, 10 for a read — and is not tried again: four of them kept "Checking your fleet" up for 2 min 16 s.
    public static let triesAgain = 3
    public static let pause: Duration = .seconds(2)

    /// True for a failure worth another try two seconds later: a connection refused, lost or not made, or a hub that is
    /// starting (5xx). Not a time-out, a cancel, or an answer that says what it will say again: a server certificate
    /// that is not trusted, out of its dates or of an unknown root, a client certificate that is missing or refused, and
    /// every refusal of a cloud hub's TLS by this app (`HubSessions.refusalKey`: its pin, this device's certificate, a
    /// store that cannot say, a session with no pin), which is refused again. A secure connection that failed on the
    /// way, which this app did not refuse, is tried again.
    public static func worthAgain(_ error: Error) -> Bool {
        switch error {
        case let reason as URLError:
            guard reason.userInfo[HubSessions.refusalKey] == nil else { return false }
            return ![.timedOut, .cancelled, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                     .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .clientCertificateRejected,
                     .clientCertificateRequired].contains(reason.code)
        case HubError.refusal(let refused): return refused.status >= 500
        case HubError.unavailable: return true
        default: return false
        }
    }

    /// The two lines as one, for a place that has room for one.
    public var line: String { [says, next].compactMap { $0 }.joined(separator: " ") }

    /// How the words name a hub: its host and its port.
    static func address(of hub: URL) -> String {
        hub.host.map { host in hub.port.map { "\(host):\($0)" } ?? host } ?? hub.absoluteString
    }

    /// **The same line without " at host:port"** (T-18, fix round 2): on the first run's claim and address steps the
    /// address is the one he just pasted, and saying it again only made the line longer.
    public static func withoutAddress(_ line: String, hub: URL) -> String {
        line.replacingOccurrences(of: String(l10n: " at \(address(of: hub))"), with: "")
    }

    /// **One short break says nothing** (the owner, 27 October 2026: "show the connection notice only after several
    /// failed reads in a row, and never for one short break"). A hub that never answered is said at once.
    public static let failedReadsBeforeNotice = 3

    /// The failed reads in a row so far say it to the owner now. **After an answer of this launch, only once the hub
    /// has left the app one whole break with no answer** (`StateReading.limit`; the owner, 17 November 2026: "either
    /// fix the underlaying issue OR not show the wanring at all"): a restart of his hub for a release refused two reads
    /// and left a third with no answer in 15 s, so three in a row put "Your hub took too long to answer" over a hub that
    /// was back seven seconds later, at each release. Before this launch's first answer, three failed reads in a row.
    /// - Parameters:
    ///   - answeredBefore: the screen has a reading of this hub, this launch's or the one this Mac kept.
    ///   - sinceAnswer: the seconds since the hub's last answer of this launch (`StateReading.isCurrent`), or nil
    ///     before the first one.
    public static func tells(failedReads: Int, answeredBefore: Bool, sinceAnswer: TimeInterval?) -> Bool {
        guard failedReads > 0 else { return false }
        guard answeredBefore else { return true }
        guard let sinceAnswer else { return failedReads >= failedReadsBeforeNotice }
        return sinceAnswer >= StateReading.limit
    }
}
