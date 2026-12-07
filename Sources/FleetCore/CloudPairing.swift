import CryptoKit
import Foundation

/// **A phone joins a cloud fleet from the owner's Mac** (Wave C4b, C-M5), with no Teams licence and no relay that can
/// read what it carries:
///
/// 1. The Mac, enrolled already, shows a QR of an `Invitation`: a new box id, a new 32-byte secret, the hub's name and
///    the SHA-256 of the pinned Hub CA's key.
/// 2. The phone makes its own key and request, and writes them to the box's `csr` slot with an HMAC under a key from
///    the secret (`csrSlot`).
/// 3. The Mac checks that HMAC in constant time and the request (`openCSRSlot`), has the hub enroll the phone (C2b), and
///    writes the hub's answer to the `reply` slot sealed with AES-GCM under a key from the secret, bound to the box, the
///    hub and the pin (`sealReply`).
/// 4. The phone opens it, and takes it only when the Hub CA's key is the QR's pin and the certificate holds its own key
///    (`openReply`).
///
/// The box is the platform's mailbox (`/api/cloud/pair/<box>`, `CloudPlatformClient`). It sees a box id, a request
/// (which is public) and a sealed reply. It cannot forge a request without the secret, read the reply, or put another
/// CA in front of the phone.
public enum CloudPairing {
    public static let scheme = "founderizer"
    public static let action = "cloud-pair"
    static let csrLabel = "founderizer-cloud-pair-csr-v1"
    static let replyInfo = "founderizer-cloud-pair-reply-v1"

    /// **What the Mac's QR says**: `founderizer://cloud-pair?box=<32 hex>&secret=<base64url of 32 bytes>&host=<hub
    /// name>&ca=<64 hex>`, each value in its one form, and nothing else.
    public struct Invitation: Equatable, Sendable {
        public let box: String
        public let secret: Data
        public let host: String
        public let caSpkiSha256: String

        /// A new invitation of the Mac for its fleet's hub and pin.
        public static func make(host: String, caSpkiSha256: String) throws -> Invitation {
            try Invitation(box: CloudBytes.hex(CloudBytes.random(16)), secret: CloudBytes.random(32), host: host,
                           caSpkiSha256: caSpkiSha256)
        }

        init(box: String, secret: Data, host: String, caSpkiSha256: String) throws {
            guard Self.valid(box: box, secret: secret, host: host, caSpkiSha256: caSpkiSha256) else {
                throw CloudFleetError(.pairing, "the invitation is not in its form")
            }
            self.box = box
            self.secret = secret
            self.host = host
            self.caSpkiSha256 = caSpkiSha256
        }

        static func valid(box: String, secret: Data, host: String, caSpkiSha256: String) -> Bool {
            CloudPlatformClient.isPairBox(box) && secret.count == 32 && CloudHubName.fleet(ofHost: host) != nil
                && CloudBytes.isSha256Hex(caSpkiSha256)
        }

        /// The invitation of a QR's text, read strictly: this scheme and action, no user, port, path or fragment, and
        /// exactly the four values, once each, each in its one form.
        public init(url text: String) throws {
            let refuse = CloudFleetError(.pairing, "this is not a Founderizer Cloud pairing code")
            guard text.utf8.count <= 512, let parts = URLComponents(string: text), parts.scheme == scheme,
                  parts.host == action, parts.user == nil, parts.password == nil, parts.port == nil,
                  parts.path.isEmpty, parts.fragment == nil, let items = parts.queryItems, items.count == 4,
                  Set(items.map(\.name)) == ["box", "secret", "host", "ca"]
            else { throw refuse }
            let values = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            guard let box = values["box"], let host = values["host"], let ca = values["ca"],
                  let secret = values["secret"].flatMap(CloudBytes.unBase64URL),
                  Self.valid(box: box, secret: secret, host: host, caSpkiSha256: ca)
            else { throw refuse }
            self.box = box
            self.secret = secret
            self.host = host
            self.caSpkiSha256 = ca
            guard url == text else { throw refuse }
        }

        public var url: String {
            "\(scheme)://\(action)?box=\(box)&secret=\(CloudBytes.base64URL(secret))&host=\(host)&ca=\(caSpkiSha256)"
        }

        /// The fleet of the hub's name.
        public var fleet: String { CloudHubName.fleet(ofHost: host) ?? "" }

        /// **Each use of the secret has a key of its own**, from HKDF-SHA256 of the secret with the box id as its
        /// salt: the request's HMAC (`founderizer-cloud-pair-csr-v1`) and the reply's seal
        /// (`founderizer-cloud-pair-reply-v1`). The secret itself keys nothing.
        func derived(_ info: String) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: Data(box.utf8),
                                   info: Data(info.utf8), outputByteCount: 32)
        }

        var macKey: SymmetricKey { derived(csrLabel) }

        func mac(csrPem: String) -> Data {
            Data(HMAC<SHA256>.authenticationCode(for: Data("\(csrLabel)|\(box)|\(csrPem)".utf8), using: macKey))
        }

        var sealKey: SymmetricKey { derived(replyInfo) }

        var sealed: Data { Data("\(box)|\(host)|\(caSpkiSha256)".utf8) }
    }

    /// The hub's enrollment of the phone, which the Mac seals for it.
    public struct Reply: Equatable, Sendable {
        public let deviceCertificatePem: String
        /// The phone's bearer key of the hub (its device key), which the hub made for it.
        public let deviceKey: String
        public let hubCAPem: String
        public let deviceName: String

        public init(deviceCertificatePem: String, deviceKey: String, hubCAPem: String, deviceName: String) {
            self.deviceCertificatePem = deviceCertificatePem
            self.deviceKey = deviceKey
            self.hubCAPem = hubCAPem
            self.deviceName = deviceName
        }
    }

    // MARK: the phone's request

    /// The `csr` slot's data: base64url of the canonical JSON `{csr_pem, mac}`, where `mac` is the lower-case hex of
    /// HMAC-SHA256 over `founderizer-cloud-pair-csr-v1|<box>|<csr_pem>`, under HKDF-SHA256 of the secret (salt: the box
    /// id; info: `founderizer-cloud-pair-csr-v1`).
    public static func csrSlot(csr: CloudCSR, invitation: Invitation) throws -> String {
        let text = OwnerStatement.canonical(["csr_pem": .text(csr.pem),
                                             "mac": .text(CloudBytes.hex(invitation.mac(csrPem: csr.pem)))])
        let data = CloudBytes.base64URL(Data(text.utf8))
        guard CloudPlatformClient.isPairData(data) else { throw CloudFleetError(.pairing, "the request is too long for the box") }
        return data
    }

    /// The Mac's read of the `csr` slot: the HMAC of its secret, compared in constant time, and the phone's request
    /// read strictly (a P-256 key that signed it).
    public static func openCSRSlot(_ data: String, invitation: Invitation) throws -> CloudCSR {
        let refuse = CloudFleetError(.pairing, "the phone's request is not one of this pairing")
        guard let raw = CloudBytes.unBase64URL(data) else { throw refuse }
        let fields = try flat(raw, keys: ["csr_pem", "mac"])
        guard let pem = fields["csr_pem"], let mac = fields["mac"].flatMap({ CloudBytes.unhex($0, count: 32) }),
              HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: Data("\(csrLabel)|\(invitation.box)|\(pem)".utf8),
                                                     using: invitation.macKey)
        else { throw refuse }
        return try CloudCSR(pem: pem)
    }

    // MARK: the Mac's reply

    /// The `reply` slot's data: the canonical JSON of the reply, sealed with AES-GCM under HKDF-SHA256 of the secret
    /// (salt: the box id; info: `founderizer-cloud-pair-reply-v1`), with `<box>|<host>|<ca>` as its associated data, in
    /// base64url of the nonce, the sealed text and the tag. The Mac seals only what the phone would take: the hub's CA
    /// is the pin, and the certificate is that CA's for the key of the phone's own request.
    public static func sealReply(_ reply: Reply, for csr: CloudCSR, invitation: Invitation, now: Date = Date()) throws
        -> String {
        _ = try check(reply, keySha256: csr.spkiSha256, invitation: invitation, now: now)
        let text = OwnerStatement.canonical(["device_cert_pem": .text(reply.deviceCertificatePem),
                                             "device_key": .text(reply.deviceKey), "hub_ca_pem": .text(reply.hubCAPem),
                                             "device_name": .text(reply.deviceName)])
        guard let box = try AES.GCM.seal(Data(text.utf8), using: invitation.sealKey, authenticating: invitation.sealed).combined
        else { throw CloudFleetError(.pairing, "the reply could not be sealed") }
        let data = CloudBytes.base64URL(box)
        guard CloudPlatformClient.isPairData(data) else { throw CloudFleetError(.pairing, "the reply is too long for the box") }
        return data
    }

    // MARK: the phone's join

    /// **The phone's read of the `reply` slot**: opened with the same key and associated data, and taken only when
    /// the Hub CA's key is the QR's pin (so no one between the two devices can put a CA of their own in front of the
    /// phone), and the certificate is that CA's, for `clientAuth`, for the phone's own key, and valid now.
    public static func openReply(_ data: String, invitation: Invitation, key: any CloudDeviceKey, now: Date = Date())
        throws -> CloudPairedBundle {
        let refuse = CloudFleetError(.pairing, "the reply is not one of this pairing")
        guard let combined = CloudBytes.unBase64URL(data), let box = try? AES.GCM.SealedBox(combined: combined),
              let text = try? AES.GCM.open(box, using: invitation.sealKey, authenticating: invitation.sealed)
        else { throw refuse }
        let fields = try flat(text, keys: ["device_cert_pem", "device_key", "hub_ca_pem", "device_name"])
        let reply = Reply(deviceCertificatePem: fields["device_cert_pem"] ?? "", deviceKey: fields["device_key"] ?? "",
                          hubCAPem: fields["hub_ca_pem"] ?? "", deviceName: fields["device_name"] ?? "")
        let (ca, certificate) = try check(reply, keySha256: key.spkiSha256, invitation: invitation, now: now)
        return CloudPairedBundle(fleet: invitation.fleet, hubHostname: invitation.host, ca: ca, certificate: certificate,
                                 deviceKey: reply.deviceKey, deviceName: reply.deviceName)
    }

    private static func check(_ reply: Reply, keySha256: String, invitation: Invitation, now: Date) throws
        -> (CloudCertificate, CloudCertificate) {
        let ca = try CloudCertificate(pem: reply.hubCAPem)
        guard ca.spkiSha256 == invitation.caSpkiSha256 else {
            throw CloudFleetError(.pinned, "the reply's Hub CA is not the one that the pairing code names")
        }
        let certificate = try CloudCertificate(pem: reply.deviceCertificatePem)
        try CloudChain.check(ca: ca, leaf: certificate, keySha256: keySha256, now: now)
        guard CloudCSR.isDeviceName(reply.deviceName), (1...512).contains(reply.deviceKey.utf8.count),
              reply.deviceKey.utf8.allSatisfy({ (0x21...0x7E).contains($0) })
        else { throw CloudFleetError(.pairing, "the reply's device name or key is not in its form") }
        return (ca, certificate)
    }

    /// The text values of a canonical JSON object with exactly `keys`.
    private static func flat(_ raw: Data, keys: Set<String>) throws -> [String: String] {
        let refuse = CloudFleetError(.pairing, "the box's data is not in its form")
        guard let object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any], Set(object.keys) == keys
        else { throw refuse }
        var fields: [String: String] = [:]
        for (name, value) in object {
            guard let text = value as? String else { throw refuse }
            fields[name] = text
        }
        guard OwnerStatement.canonical(fields.mapValues { .text($0) }) == String(decoding: raw, as: UTF8.self) else {
            throw refuse
        }
        return fields
    }
}

/// **What a paired phone holds for its fleet**: the hub, its CA (the pin) and the phone's certificate, checked, with the
/// hub's device key and name. `CloudCredentials.claim` takes `ca` and `certificate` with the key of the request.
public struct CloudPairedBundle: Equatable, Sendable {
    public let fleet: String
    public let hubHostname: String
    public let ca: CloudCertificate
    public let certificate: CloudCertificate
    public let deviceKey: String
    public let deviceName: String

    public var caSpkiSha256: String { ca.spkiSha256 }
}
