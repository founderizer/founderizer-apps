import CryptoKit
import Foundation
import Security
import Synchronization

/// **Founderizer Cloud: this device's identity for a cloud fleet** (Wave C4; the plan of 6 December 2026, C-M2, C-M10,
/// C-M13). A cloud hub has no private network in front of it: its gate on port 443 takes TLS 1.3 with a client
/// certificate of the fleet's own Hub CA, and nothing else (`cloud_gate.py`). This file holds the pieces of that
/// identity that need no network:
///
/// - strict DER and PEM, the little of them that a P-256 key, a PKCS#10 request and an X.509 certificate need;
/// - the request (`CloudCSR`) that the hub's `cloud_hub.issue_device_cert` and the platform's `readCsr` take;
/// - the certificate (`CloudCertificate`): its key, its `tbsCertificate` digest (`cloud_gate.tbs_sha256`), its dates
///   and the 2/3-life rule of a renewal (C-M10);
/// - the owner's five signed cloud statements (`CloudStatement`), in the platform's form (`cloud-auth.ts`);
/// - the rules of a fleet's credentials on this device (`CloudCredentials`): the Hub CA is pinned at the claim and never
///   replaced from the platform after it (Q1), and a renewed certificate must chain to that pin.
///
/// The Keychain itself is `CloudKeychainStore` (CloudKeychain.swift); the TLS side is CloudTransport.swift.

// MARK: - Errors

/// **Why a cloud step refused**: a code that the caller decides on, and technical words for a log. This layer shows
/// nothing to the owner; a view that shows a refusal gives it words of its own by its code.
public struct CloudFleetError: LocalizedError, Equatable, Sendable {
    public enum Code: String, Sendable {
        case der, pem, csr, certificate, chain, statement, signature, hostname, keychain, pinned, notClaimed, pairing,
             platform, refused, renewal
    }

    public let code: Code
    public let says: String

    public init(_ code: Code, _ says: String) {
        self.code = code
        self.says = says
    }

    public var errorDescription: String? { says }
}

// MARK: - Hex and base64

enum CloudBytes {
    private static let digits = Array("0123456789abcdef".utf8)

    /// Lower-case hex.
    static func hex<Bytes: Sequence>(_ bytes: Bytes) -> String where Bytes.Element == UInt8 {
        var out: [UInt8] = []
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// The bytes of lower-case hex of exactly `count` bytes, or nil.
    static func unhex(_ text: String, count: Int) -> Data? {
        let chars = Array(text.utf8)
        guard chars.count == count * 2 else { return nil }
        var out = Data(capacity: count)
        var index = 0
        while index < chars.count {
            guard let high = nibble(chars[index]), let low = nibble(chars[index + 1]) else { return nil }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }

    private static func nibble(_ char: UInt8) -> UInt8? {
        switch char {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return char - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return char - UInt8(ascii: "a") + 10
        default: return nil
        }
    }

    static func sha256Hex(_ data: some DataProtocol) -> String { hex(SHA256.hash(data: data)) }

    /// Whether `text` is 64 lower-case hex characters (a SHA-256).
    static func isSha256Hex(_ text: String) -> Bool { unhex(text, count: 32) != nil }

    /// Standard base64, padded, in its one form (cloud-auth.ts `canonicalBase64`), or nil.
    static func canonicalBase64(_ text: String) -> Data? {
        guard !text.isEmpty, text.utf8.count % 4 == 0,
              text.utf8.allSatisfy({ isBase64($0) || $0 == UInt8(ascii: "=") }),
              let data = Data(base64Encoded: text), data.base64EncodedString() == text
        else { return nil }
        return data
    }

    static func isBase64(_ char: UInt8) -> Bool {
        switch char {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "+"), UInt8(ascii: "/"): return true
        default: return false
        }
    }

    /// base64url with no padding (RFC 4648 section 5).
    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The bytes of base64url with no padding, in its one form, or nil.
    static func unBase64URL(_ text: String) -> Data? {
        let ok = text.utf8.allSatisfy {
            switch $0 {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"): return true
            default: return false
            }
        }
        guard ok, !text.isEmpty, text.utf8.count % 4 != 1 else { return nil }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), base64URL(data) == text else { return nil }
        return data
    }

    static func random(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "the system's random source failed")
        return Data(bytes)
    }
}

// MARK: - DER

/// **Strict DER**: definite lengths in their shortest form, low tags only, and nothing past an element's parent. The
/// hub reads the same bytes (`cloud_hub._der_read_tlv`, `cloud_gate.tbs_certificate_bytes`) and the platform reads them
/// more strictly still (`cloud-auth.ts` `tlv`), so this reader refuses what either of them would.
enum CloudDER {
    struct Element: Equatable {
        let tag: UInt8
        let start: Int
        let value: Int
        let end: Int

        func whole(_ der: [UInt8]) -> [UInt8] { Array(der[start..<end]) }
        func content(_ der: [UInt8]) -> [UInt8] { Array(der[value..<end]) }
    }

    static func element(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }

    static func length(_ count: Int) -> [UInt8] {
        guard count >= 0x80 else { return [UInt8(count)] }
        var bytes: [UInt8] = [], rest = count
        while rest > 0 {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    static func sequence(_ parts: [UInt8]...) -> [UInt8] { element(0x30, Array(parts.joined())) }

    /// One element at `at` that ends at or before `limit`.
    static func read(_ der: [UInt8], at: Int, limit: Int, tag: UInt8? = nil) throws -> Element {
        let bad = CloudFleetError(.der, "the DER is not in its strict form")
        guard at >= 0, limit <= der.count, at + 2 <= limit else { throw bad }
        let found = der[at]
        guard found & 0x1F != 0x1F, tag == nil || found == tag else { throw bad }
        let first = der[at + 1]
        var length = 0, value = at + 2
        if first >= 0x80 {
            // 0x80 alone is the indefinite form; three length bytes are more than 16 MiB, far past any limit here.
            let count = Int(first & 0x7F)
            guard (1...3).contains(count), at + 2 + count <= limit, der[at + 2] != 0 else { throw bad }
            for byte in der[(at + 2)..<(at + 2 + count)] { length = length << 8 | Int(byte) }
            guard length >= 0x80 else { throw bad }
            value = at + 2 + count
        } else {
            length = Int(first)
        }
        guard value + length <= limit else { throw bad }
        return Element(tag: found, start: at, value: value, end: value + length)
    }

    /// The elements inside `outer`, one after the other to its end.
    static func children(_ der: [UInt8], of outer: Element) throws -> [Element] {
        var found: [Element] = [], at = outer.value
        while at < outer.end {
            let next = try read(der, at: at, limit: outer.end)
            found.append(next)
            at = next.end
        }
        return found
    }
}

enum CloudOID {
    static let ecPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]               // 1.2.840.10045.2.1
    static let prime256v1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]          // 1.2.840.10045.3.1.7
    static let ecdsaWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]     // 1.2.840.10045.4.3.2
    static let commonName: [UInt8] = [0x55, 0x04, 0x03]
    static let basicConstraints: [UInt8] = [0x55, 0x1D, 0x13]
    static let keyUsage: [UInt8] = [0x55, 0x1D, 0x0F]
    static let extendedKeyUsage: [UInt8] = [0x55, 0x1D, 0x25]
    static let subjectAltName: [UInt8] = [0x55, 0x1D, 0x11]
    static let subjectKeyIdentifier: [UInt8] = [0x55, 0x1D, 0x0E]
    static let authorityKeyIdentifier: [UInt8] = [0x55, 0x1D, 0x23]
    static let clientAuth: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02]          // 1.3.6.1.5.5.7.3.2
    static let serverAuth: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]          // 1.3.6.1.5.5.7.3.1

    /// The signature algorithm of every certificate and request here: `ecdsa-with-SHA256` with no parameters.
    static let ecdsaWithSHA256Algorithm = CloudDER.sequence(CloudDER.element(0x06, ecdsaWithSHA256))
}

// MARK: - P-256

enum CloudP256 {
    /// The DER of a P-256 SubjectPublicKeyInfo up to its 65-byte point: the one form that Node's `export` and
    /// OpenSSL write, and that the platform compares byte for byte (`readCsr`).
    static let spkiPrefix: [UInt8] = [0x30, 0x59]
        + CloudDER.sequence(CloudDER.element(0x06, CloudOID.ecPublicKey), CloudDER.element(0x06, CloudOID.prime256v1))
        + [0x03, 0x42, 0x00]

    /// The order n of the base point (FIPS 186-4 D.1.2.3).
    static let order: [UInt8] = Array(CloudBytes.unhex(
        "ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551", count: 32)!)

    static func spki(point: Data) -> Data { Data(spkiPrefix + point) }

    /// The 65-byte point of a SubjectPublicKeyInfo in its one P-256 form, on the curve; nil for anything else.
    static func point(spki: [UInt8]) -> Data? {
        guard spki.count == spkiPrefix.count + 65, Array(spki.prefix(spkiPrefix.count)) == spkiPrefix else { return nil }
        let point = Data(spki.suffix(65))
        return publicKey(point) == nil ? nil : point
    }

    /// The key of a 65-byte point `04 || X || Y` on the curve (CryptoKit refuses a point off it), or nil.
    static func publicKey(_ point: Data) -> P256.Signing.PublicKey? {
        guard point.count == 65, point.first == 0x04 else { return nil }
        return try? P256.Signing.PublicKey(x963Representation: point)
    }

    /// Whether `signature` is an ECDSA signature in strict DER (vault.py `der_signature`, cloud-auth.ts
    /// `derSignature`: one SEQUENCE of two positive INTEGERs in their shortest form, each below n) by `point` over
    /// SHA-256 of `message`.
    static func verify(signature: [UInt8], message: [UInt8], point: Data) -> Bool {
        guard strictSignature(signature), let key = publicKey(point),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(parsed, for: Data(message))
    }

    static func strictSignature(_ der: [UInt8]) -> Bool {
        guard der.count >= 2, der[0] == 0x30, der[1] < 0x80, Int(der[1]) == der.count - 2 else { return false }
        var at = 2
        for _ in 0..<2 {
            guard der.count - at >= 3, der[at] == 0x02, der[at + 1] >= 1, der[at + 1] < 0x80,
                  Int(der[at + 1]) <= der.count - at - 2 else { return false }
            let size = Int(der[at + 1])
            let number = Array(der[(at + 2)..<(at + 2 + size)])
            if number[0] & 0x80 != 0 || (size > 1 && number[0] == 0 && number[1] & 0x80 == 0) { return false }
            let digits = Array(number.drop { $0 == 0 })
            if digits.isEmpty || !belowOrder(digits) { return false }
            at += 2 + size
        }
        return at == der.count
    }

    private static func belowOrder(_ digits: [UInt8]) -> Bool {
        if digits.count != order.count { return digits.count < order.count }
        return digits.lexicographicallyPrecedes(order)
    }
}

// MARK: - PEM

/// **One PEM block, strictly** (cloud-auth.ts `pemDer`, cloud_hub.py `csr_pem_to_der`): at most 16 KiB of printable
/// ASCII, exactly one block of the label with only white space around it, and base64 in its one form inside.
public enum CloudPEM {
    public static let most = 16_384

    public static func encode(_ der: Data, label: String) -> String {
        let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n"
    }

    public static func decode(_ pem: String, label: String) throws -> Data {
        let refuse = CloudFleetError(.pem, "it must be exactly one \(label) PEM block of at most \(most) bytes")
        guard pem.utf8.count <= most,
              pem.utf8.allSatisfy({ $0 == 0x09 || $0 == 0x0A || $0 == 0x0D || (0x20...0x7E).contains($0) })
        else { throw refuse }
        let begin = Array("-----BEGIN \(label)-----".utf8), end = Array("-----END \(label)-----".utf8)
        let white: Set<UInt8> = [0x09, 0x0A, 0x0D, 0x20]
        let bytes = Array(pem.utf8.drop { white.contains($0) }.reversed().drop { white.contains($0) }.reversed())
        guard bytes.count > begin.count + end.count, Array(bytes.prefix(begin.count)) == begin,
              Array(bytes.suffix(end.count)) == end
        else { throw refuse }
        let middle = bytes[begin.count..<(bytes.count - end.count)]
        guard middle.allSatisfy({ CloudBytes.isBase64($0) || $0 == UInt8(ascii: "=") || white.contains($0) })
        else { throw refuse }
        let joined = String(decoding: middle.filter { !white.contains($0) }, as: UTF8.self)
        guard let der = CloudBytes.canonicalBase64(joined) else { throw refuse }
        return der
    }
}

// MARK: - The certificate request

/// **A PKCS#10 request of a P-256 key**: version 0, the subject `CN=<name>` as a UTF8String, the key as
/// `id-ecPublicKey` on `prime256v1`, no attributes (`A0 00`), signed with `ecdsa-with-SHA256` by its own key. These
/// are OpenSSL's own bytes for the same key and name (`openssl req -new -subj /CN=<name>`, CloudClientTests), which
/// the hub signs (`cloud_hub.issue_device_cert`) and the platform reads (`cloud-auth.ts` `readCsr`).
public struct CloudCSR: Equatable, Sendable {
    public let der: Data
    public let pem: String
    /// The key's 65-byte point `04 || X || Y`.
    public let point: Data
    /// The SHA-256 of the key's DER SubjectPublicKeyInfo: a create statement's `csr_sha256`.
    public let spkiSha256: String

    /// A device's name on the hub, the CN of its request and certificate (cloud_hub.py `DEVICE_CN`).
    public static func isDeviceName(_ text: String) -> Bool {
        let chars = Array(text.utf8)
        guard (1...64).contains(chars.count), isLowerAlnum(chars[0]) else { return false }
        return chars.dropFirst().allSatisfy {
            isLowerAlnum($0) || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-")
        }
    }

    static func isLowerAlnum(_ char: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(char) || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(char)
    }

    /// A new request for `key`, named `commonName`, read back strictly before it is given out.
    public static func make(key: any CloudDeviceKey, commonName: String) throws -> CloudCSR {
        guard isDeviceName(commonName) else { throw CloudFleetError(.csr, "the device name is not a hub device name") }
        let point = key.publicPoint
        guard CloudP256.publicKey(point) != nil else { throw CloudFleetError(.csr, "the key is not a P-256 point") }
        let info = requestInfo(point: point, commonName: commonName)
        let signature = try key.sign(Data(info))
        let der = CloudDER.sequence(info, CloudOID.ecdsaWithSHA256Algorithm,
                                    CloudDER.element(0x03, [0x00] + [UInt8](signature)))
        return try CloudCSR(pem: CloudPEM.encode(Data(der), label: "CERTIFICATE REQUEST"))
    }

    static func requestInfo(point: Data, commonName: String) -> [UInt8] {
        let name = CloudDER.sequence(CloudDER.element(0x31, CloudDER.sequence(
            CloudDER.element(0x06, CloudOID.commonName), CloudDER.element(0x0C, Array(commonName.utf8)))))
        return CloudDER.sequence([0x02, 0x01, 0x00], name, [UInt8](CloudP256.spki(point: point)), [0xA0, 0x00])
    }

    /// A request read strictly, as the platform's `readCsr` reads it: one PEM block, version 0, a P-256 key in its one
    /// DER form, nothing after the attributes, `ecdsa-with-SHA256`, and its own key's signature (its proof of
    /// possession).
    public init(pem: String) throws {
        do {
            let der = [UInt8](try CloudPEM.decode(pem, label: "CERTIFICATE REQUEST"))
            let outer = try CloudDER.read(der, at: 0, limit: der.count, tag: 0x30)
            guard outer.end == der.count else { throw CloudFleetError(.der, "bytes after the request") }
            let info = try CloudDER.read(der, at: outer.value, limit: outer.end, tag: 0x30)
            let version = try CloudDER.read(der, at: info.value, limit: info.end, tag: 0x02)
            guard version.content(der) == [0x00] else { throw CloudFleetError(.der, "the request is not of version 1") }
            let subject = try CloudDER.read(der, at: version.end, limit: info.end, tag: 0x30)
            let spki = try CloudDER.read(der, at: subject.end, limit: info.end, tag: 0x30)
            guard let point = CloudP256.point(spki: spki.whole(der)) else {
                throw CloudFleetError(.der, "the key is not an uncompressed P-256 point in its one DER form")
            }
            let attributes = try CloudDER.read(der, at: spki.end, limit: info.end, tag: 0xA0)
            guard attributes.end == info.end else { throw CloudFleetError(.der, "bytes after the attributes") }
            let algorithm = try CloudDER.read(der, at: info.end, limit: outer.end, tag: 0x30)
            guard algorithm.whole(der) == CloudOID.ecdsaWithSHA256Algorithm else {
                throw CloudFleetError(.der, "the request is not signed with ecdsa-with-SHA256")
            }
            let signature = try CloudDER.read(der, at: algorithm.end, limit: outer.end, tag: 0x03)
            guard signature.end == outer.end, signature.end > signature.value, der[signature.value] == 0 else {
                throw CloudFleetError(.der, "the signature is not a whole BIT STRING")
            }
            guard CloudP256.verify(signature: Array(der[(signature.value + 1)..<signature.end]),
                                   message: info.whole(der), point: point)
            else { throw CloudFleetError(.der, "the request's signature is not its own key's") }
            self.der = Data(der)
            self.pem = pem
            self.point = point
            self.spkiSha256 = CloudBytes.sha256Hex(spki.whole(der))
        } catch let error as CloudFleetError {
            throw CloudFleetError(.csr, "the CSR is not a valid P-256 certificate request: \(error.says)")
        }
    }
}

// MARK: - The certificate

/// **Where a certificate is in its life** (C-M10): renewal is due from two thirds of its life on, and a certificate
/// past its `notAfter` cannot renew over mTLS, because the gate cuts it (`cloud_gate.py`): it takes the recovery path.
public enum CloudCertLife: Equatable, Sendable {
    case notYetValid, fresh, renew, expired

    /// In whole seconds, as a certificate's times are: `renew` once `3 × (now − notBefore) ≥ 2 × (notAfter −
    /// notBefore)`, so the rule has no rounding at its edge.
    public static func of(notBefore: Int, notAfter: Int, now: Int) -> CloudCertLife {
        if now < notBefore { return .notYetValid }
        if now > notAfter { return .expired }
        return 3 * (now - notBefore) >= 2 * (notAfter - notBefore) ? .renew : .fresh
    }

    /// The first whole second at which renewal is due.
    public static func renewal(notBefore: Int, notAfter: Int) -> Int {
        notBefore + (2 * (notAfter - notBefore) + 2) / 3
    }
}

/// **An X.509 certificate of a fleet, read strictly**: a P-256 key, signed with `ecdsa-with-SHA256`, its dates in
/// UTCTime or GeneralizedTime, and the extensions that a Hub CA writes. An unknown critical extension refuses the
/// certificate, as RFC 5280 says.
public struct CloudCertificate: Equatable, Sendable {
    public let der: Data
    /// The `tbsCertificate` element, whole: what the issuer signed.
    let tbs: Data
    let issuer: Data
    let subject: Data
    public let notBefore: Date
    public let notAfter: Date
    /// The key's 65-byte point.
    public let point: Data
    public let isCA: Bool
    let usages: [Data]
    let signature: Data
    /// SHA-256 of the signed `tbsCertificate` bytes: the gate's and the hub's id of a device certificate
    /// (`cloud_gate.tbs_sha256`).
    public let tbsSha256: String
    /// SHA-256 of the DER SubjectPublicKeyInfo: the pin of a Hub CA (`ca_spki_sha256`), and the key of a leaf.
    public let spkiSha256: String

    public init(pem: String) throws {
        try self.init(der: CloudPEM.decode(pem, label: "CERTIFICATE"))
    }

    public init(der data: Data) throws {
        let der = [UInt8](data)
        let bad = { (says: String) in CloudFleetError(.certificate, says) }
        do {
            guard der.count <= CloudPEM.most else { throw bad("the certificate is too long") }
            let outer = try CloudDER.read(der, at: 0, limit: der.count, tag: 0x30)
            guard outer.end == der.count else { throw bad("bytes after the certificate") }
            let parts = try CloudDER.children(der, of: outer)
            guard parts.count == 3, parts[0].tag == 0x30, parts[1].tag == 0x30, parts[2].tag == 0x03 else {
                throw bad("the certificate is not tbsCertificate, signatureAlgorithm and signatureValue")
            }
            guard parts[1].whole(der) == CloudOID.ecdsaWithSHA256Algorithm else {
                throw bad("the certificate is not signed with ecdsa-with-SHA256")
            }
            let bits = parts[2].content(der)
            guard bits.count > 1, bits[0] == 0 else { throw bad("the signature is not a whole BIT STRING") }
            let fields = try CloudDER.children(der, of: parts[0])
            var at = 0
            func next(_ tag: UInt8, _ what: String) throws -> CloudDER.Element {
                guard at < fields.count, fields[at].tag == tag else { throw bad("the certificate has no \(what)") }
                at += 1
                return fields[at - 1]
            }
            if at < fields.count, fields[at].tag == 0xA0 {
                let version = try CloudDER.children(der, of: fields[at])
                guard version.count == 1, version[0].tag == 0x02, [[0x00], [0x01], [0x02]].contains(version[0].content(der))
                else { throw bad("the certificate's version is not 1, 2 or 3") }
                at += 1
            }
            _ = try next(0x02, "serial number")
            guard try next(0x30, "signature algorithm").whole(der) == CloudOID.ecdsaWithSHA256Algorithm else {
                throw bad("the certificate's two signature algorithms differ")
            }
            let issuer = try next(0x30, "issuer")
            let validity = try CloudDER.children(der, of: try next(0x30, "validity"))
            guard validity.count == 2 else { throw bad("the validity is not two times") }
            let subject = try next(0x30, "subject")
            let spki = try next(0x30, "key")
            guard let point = CloudP256.point(spki: spki.whole(der)) else { throw bad("its key is not a P-256 key") }
            if at < fields.count, fields[at].tag == 0x81 { at += 1 }
            if at < fields.count, fields[at].tag == 0x82 { at += 1 }
            var isCA = false, usages: [Data] = []
            if at < fields.count, fields[at].tag == 0xA3 {
                (isCA, usages) = try Self.extensions(der, fields[at])
                at += 1
            }
            guard at == fields.count else { throw bad("the certificate has fields after its extensions") }
            self.der = data
            self.tbs = Data(parts[0].whole(der))
            self.issuer = Data(issuer.whole(der))
            self.subject = Data(subject.whole(der))
            self.notBefore = try Self.time(der, validity[0])
            self.notAfter = try Self.time(der, validity[1])
            self.point = point
            self.isCA = isCA
            self.usages = usages
            self.signature = Data(bits.dropFirst())
            self.tbsSha256 = CloudBytes.sha256Hex(parts[0].whole(der))
            self.spkiSha256 = CloudBytes.sha256Hex(spki.whole(der))
        } catch let error as CloudFleetError where error.code == .der {
            throw bad(error.says)
        }
    }

    /// `basicConstraints` (whether it is a CA) and `extendedKeyUsage` (its purposes); every other critical
    /// extension that this reader does not know refuses the certificate, and so does an extension named twice.
    private static func extensions(_ der: [UInt8], _ wrapper: CloudDER.Element) throws -> (Bool, [Data]) {
        let bad = { (says: String) in CloudFleetError(.certificate, says) }
        let outer = try CloudDER.children(der, of: wrapper)
        guard outer.count == 1, outer[0].tag == 0x30 else { throw bad("the extensions are not one SEQUENCE") }
        let known: [[UInt8]] = [CloudOID.basicConstraints, CloudOID.keyUsage, CloudOID.extendedKeyUsage,
                                CloudOID.subjectAltName, CloudOID.subjectKeyIdentifier, CloudOID.authorityKeyIdentifier]
        var seen = Set<[UInt8]>(), isCA = false, usages: [Data] = []
        for item in try CloudDER.children(der, of: outer[0]) {
            let parts = try CloudDER.children(der, of: item)
            guard item.tag == 0x30, (2...3).contains(parts.count), parts[0].tag == 0x06, parts.last?.tag == 0x04 else {
                throw bad("an extension is not in its form")
            }
            let id = parts[0].content(der)
            var critical = false
            if parts.count == 3 {
                // DER writes a critical flag only when it is TRUE, and TRUE only as FF.
                guard parts[1].tag == 0x01, parts[1].content(der) == [0xFF] else { throw bad("an extension's flag") }
                critical = true
            }
            guard seen.insert(id).inserted else { throw bad("an extension is named twice") }
            guard known.contains(id) || !critical else { throw bad("an unknown critical extension") }
            guard id == CloudOID.basicConstraints || id == CloudOID.extendedKeyUsage else { continue }
            // Both values are one SEQUENCE: basicConstraints { cA BOOLEAN DEFAULT FALSE, pathLen }, and the purposes.
            let value = parts.last!.content(der)
            let inner = try CloudDER.read(value, at: 0, limit: value.count, tag: 0x30)
            guard inner.end == value.count else { throw bad("bytes after an extension's value") }
            if id == CloudOID.basicConstraints {
                let fields = try CloudDER.children(value, of: inner)
                if let flag = fields.first, flag.tag == 0x01 {
                    guard flag.content(value) == [0xFF] else { throw bad("basicConstraints' flag") }
                    isCA = true
                }
            } else {
                for purpose in try CloudDER.children(value, of: inner) {
                    guard purpose.tag == 0x06 else { throw bad("a purpose is not an OID") }
                    usages.append(Data(purpose.content(value)))
                }
            }
        }
        return (isCA, usages)
    }

    /// A UTCTime `YYMMDDHHMMSSZ` (years 1950 to 2049) or a GeneralizedTime `YYYYMMDDHHMMSSZ`, as RFC 5280 writes them.
    static func time(_ der: [UInt8], _ element: CloudDER.Element) throws -> Date {
        let bad = CloudFleetError(.certificate, "a time of the certificate is not in its form")
        let text = element.content(der)
        let digits = text.dropLast()
        guard text.last == UInt8(ascii: "Z"),
              digits.allSatisfy({ (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) })
        else { throw bad }
        let numbers = digits.map { Int($0 - UInt8(ascii: "0")) }
        func number(_ from: Int, _ count: Int) -> Int { numbers[from..<(from + count)].reduce(0) { $0 * 10 + $1 } }
        var year: Int, rest: Int
        switch (element.tag, text.count) {
        case (0x17, 13):
            year = number(0, 2)
            year += year >= 50 ? 1900 : 2000
            rest = 2
        case (0x18, 15):
            year = number(0, 4)
            rest = 4
        default:
            throw bad
        }
        let month = number(rest, 2), day = number(rest + 2, 2)
        let hour = number(rest + 4, 2), minute = number(rest + 6, 2), second = number(rest + 8, 2)
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...12).contains(month), (1...days[month - 1]).contains(day), hour < 24, minute < 60, second < 60
        else { throw bad }
        // Days since 1970-01-01 of a civil date (H. Hinnant's days_from_civil).
        let shifted = month <= 2 ? year - 1 : year
        let era = (shifted >= 0 ? shifted : shifted - 399) / 400
        let yearOfEra = shifted - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        let epochDays = era * 146_097 + dayOfEra - 719_468
        return Date(timeIntervalSince1970: TimeInterval(epochDays * 86_400 + hour * 3600 + minute * 60 + second))
    }

    public var pem: String { CloudPEM.encode(der, label: "CERTIFICATE") }
    public var isForClientAuth: Bool { usages.contains(Data(CloudOID.clientAuth)) }
    public var isForServerAuth: Bool { usages.contains(Data(CloudOID.serverAuth)) }

    /// Whether `ca` issued this certificate: its issuer is the CA's subject, and the CA's key signed it.
    public func isIssued(by ca: CloudCertificate) -> Bool {
        issuer == ca.subject && CloudP256.verify(signature: [UInt8](signature), message: [UInt8](tbs), point: ca.point)
    }

    public func isCurrent(at now: Date) -> Bool { notBefore <= now && now <= notAfter }

    public func life(at now: Date) -> CloudCertLife {
        CloudCertLife.of(notBefore: Int(notBefore.timeIntervalSince1970), notAfter: Int(notAfter.timeIntervalSince1970),
                         now: Int(now.timeIntervalSince1970.rounded(.down)))
    }

    /// From two thirds of its life on, also once it ended (C-M10).
    public func needsRenewal(at now: Date) -> Bool { [.renew, .expired].contains(life(at: now)) }

    /// The first second at which `needsRenewal` is true.
    public var renewalDate: Date {
        Date(timeIntervalSince1970: TimeInterval(CloudCertLife.renewal(
            notBefore: Int(notBefore.timeIntervalSince1970), notAfter: Int(notAfter.timeIntervalSince1970))))
    }
}

/// **A device certificate of a fleet, held to its Hub CA**, as the platform checks the first boot's two certificates
/// (`cloud-auth.ts` `checkFirstBootCertificates`): the CA is a CA that signed itself; the leaf is no CA, is not the CA,
/// was issued by it, is for `clientAuth` and has the key that this device holds; both are valid now. A certificate
/// starts at the hub's clock, so a device clock up to `skew` behind it still takes a certificate that was just made.
public enum CloudChain {
    public static let skew: TimeInterval = 300

    public static func check(ca: CloudCertificate, leaf: CloudCertificate, keySha256: String, now: Date) throws {
        guard ca.isCA, ca.isIssued(by: ca) else {
            throw CloudFleetError(.chain, "the Hub CA is not a CA certificate that signed itself")
        }
        guard !leaf.isCA, leaf.der != ca.der, leaf.isIssued(by: ca) else {
            throw CloudFleetError(.chain, "the certificate is not one that the Hub CA issued")
        }
        guard leaf.isForClientAuth else { throw CloudFleetError(.chain, "the certificate is not for clientAuth") }
        guard [ca, leaf].allSatisfy({ $0.notBefore <= now.addingTimeInterval(skew) && now <= $0.notAfter }) else {
            throw CloudFleetError(.chain, "a certificate is not valid now")
        }
        guard leaf.spkiSha256 == keySha256 else { throw CloudFleetError(.chain, "the certificate's key is not this device's key") }
    }
}

// MARK: - The owner's cloud statements

/// **What the owner signs for a cloud fleet** (cloud-auth.ts `STATEMENT_FIELDS`): the central vault's own form
/// (`OwnerStatement.canonical`), one flat object of exactly the fields of its kind, `v` 1, its `at` in whole Unix
/// seconds between 2020 and 2100, and each field in the form that the platform and its provisioner check. A statement
/// that the platform would refuse is never made here, so the owner's key never signs one.
public struct CloudStatement: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case create = "cloud-create"
        case serverAdd = "cloud-server-add"
        case serverRemove = "cloud-server-remove"
        case export = "cloud-export"
        case delete = "cloud-delete"

        /// The fields of a statement of this kind, all of them and no other, in the platform's order.
        public var fields: [String] {
            switch self {
            case .create: return ["v", "kind", "fleet", "csr_sha256", "owner_key_sha256", "region", "size", "at"]
            case .serverAdd: return ["v", "kind", "fleet", "machine", "size", "region", "private_ip", "at"]
            case .serverRemove: return ["v", "kind", "fleet", "machine", "at"]
            case .export: return ["v", "kind", "fleet", "at"]
            case .delete: return ["v", "kind", "fleet", "export_bundle_sha256", "at"]
            }
        }
    }

    /// The longest statement that the platform reads, in UTF-16 units (`STATEMENT_MOST`).
    public static let most = 4096
    /// The envelope of `at` (cloud-catalog.ts `MIN_CLOCK_SECONDS`, `MAX_CLOCK_SECONDS`).
    public static let clock = 1_577_836_800...4_102_444_800

    public let kind: Kind
    /// The canonical text: the bytes that the owner's key signs.
    public let text: String
    public let fields: [String: OwnerStatement.Value]

    public static func create(fleet: String, csrSha256: String, ownerKeySha256: String, region: String, size: String,
                              at: Int) throws -> CloudStatement {
        try make(.create, fleet: fleet, at: at, ["csr_sha256": .text(csrSha256), "owner_key_sha256": .text(ownerKeySha256),
                                                  "region": .text(region), "size": .text(size)])
    }

    public static func serverAdd(fleet: String, machine: String, size: String, region: String, privateIP: String,
                                 at: Int) throws -> CloudStatement {
        try make(.serverAdd, fleet: fleet, at: at, ["machine": .text(machine), "size": .text(size),
                                                     "region": .text(region), "private_ip": .text(privateIP)])
    }

    public static func serverRemove(fleet: String, machine: String, at: Int) throws -> CloudStatement {
        try make(.serverRemove, fleet: fleet, at: at, ["machine": .text(machine)])
    }

    public static func export(fleet: String, at: Int) throws -> CloudStatement {
        try make(.export, fleet: fleet, at: at, [:])
    }

    public static func delete(fleet: String, exportBundleSha256: String, at: Int) throws -> CloudStatement {
        try make(.delete, fleet: fleet, at: at, ["export_bundle_sha256": .text(exportBundleSha256)])
    }

    private static func make(_ kind: Kind, fleet: String, at: Int, _ more: [String: OwnerStatement.Value]) throws
        -> CloudStatement {
        var fields = more
        fields["v"] = .number(1)
        fields["kind"] = .text(kind.rawValue)
        fields["fleet"] = .text(fleet)
        fields["at"] = .number(at)
        return try read(kind, text: OwnerStatement.canonical(fields))
    }

    /// A statement of this kind read as the platform reads it (`readStatement`): its canonical text of exactly its
    /// fields, `v` 1, this kind, a time inside the envelope and each field in its form.
    public static func read(_ kind: Kind, text: String) throws -> CloudStatement {
        let refuse = { (says: String) in CloudFleetError(.statement, "the statement is not a valid \(kind.rawValue) statement: \(says)") }
        guard !text.isEmpty, text.utf16.count <= most else { throw refuse("it must be text of at most 4096 characters") }
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw refuse("it is not one JSON object")
        }
        var fields: [String: OwnerStatement.Value] = [:]
        for (key, value) in object {
            if let text = value as? String {
                fields[key] = .text(text)
            } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let whole = Int(exactly: number), whole.magnitude <= 9_007_199_254_740_991 {
                // `magnitude`, never `abs`: `abs(Int.min)` traps, and a statement is text from outside.
                fields[key] = .number(whole)
            } else {
                throw refuse("it holds a value that is not text or a whole number")
            }
        }
        guard OwnerStatement.canonical(fields) == text else { throw refuse("it is not in its canonical form") }
        guard Set(fields.keys) == Set(kind.fields), fields.count == kind.fields.count else {
            throw refuse("its fields are not the fields of its kind")
        }
        guard fields["kind"] == .text(kind.rawValue), fields["v"] == .number(1) else {
            throw refuse("its kind or its version is wrong")
        }
        guard case .number(let at) = fields["at"], clock.contains(at) else {
            throw refuse("its time is not whole Unix seconds between 2020 and 2100")
        }
        for (name, value) in fields where !["v", "kind", "at"].contains(name) {
            guard case .text(let text) = value, Self.inForm(name, text) else { throw refuse("its \(name) is not in its form") }
        }
        return CloudStatement(kind: kind, text: text, fields: fields)
    }

    static func inForm(_ name: String, _ value: String) -> Bool {
        switch name {
        case "fleet": return CloudHubName.isFleet(value)
        case "csr_sha256", "owner_key_sha256", "export_bundle_sha256": return CloudBytes.isSha256Hex(value)
        case "region", "size": return isName(value, most: 16)
        case "machine": return isName(value, most: 31)
        case "private_ip": return isIPv4(value)
        default: return false
        }
    }

    /// `^[a-z][a-z0-9-]{1,most-1}$`: a region and a size (16), and a machine (31; hub.py `SERVER_NAME`).
    static func isName(_ text: String, most: Int) -> Bool {
        let chars = Array(text.utf8)
        guard (2...most).contains(chars.count), (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(chars[0]) else {
            return false
        }
        return chars.allSatisfy { CloudCSR.isLowerAlnum($0) || $0 == UInt8(ascii: "-") }
    }

    /// One IPv4 address in its one dotted form: no leading zero, each part at most 255 (cloud-catalog.ts `ipv4Number`).
    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            guard (1...3).contains(part.count), part.allSatisfy({ ("0"..."9").contains($0) }),
                  part.count == 1 || part.first != "0", let value = Int(part) else { return false }
            return value <= 255
        }
    }

    /// Whether the owner's key `ownerKey` signed exactly `statement` (cloud-auth.ts `ownerSigned`): the key is the
    /// standard base64 of a 65-byte point on the curve, the signature the standard base64 of a strict DER signature over
    /// SHA-256 of the statement's UTF-8 bytes.
    public static func ownerSigned(statement: String, signature: String, ownerKey: String) -> Bool {
        guard let der = CloudBytes.canonicalBase64(signature), let point = CloudBytes.canonicalBase64(ownerKey) else {
            return false
        }
        return CloudP256.verify(signature: [UInt8](der), message: Array(statement.utf8), point: point)
    }
}

/// **A statement with the owner's signature and key**, the three values of a request's body.
public struct SignedCloudStatement: Equatable, Sendable {
    public let statement: CloudStatement
    /// Standard base64, padded, of the DER signature.
    public let signature: String
    /// Standard base64, padded, of the 65-byte point (`OwnerKey.publicKey`).
    public let ownerKey: String
}

extension OwnerKey {
    /// The owner's signature of a cloud statement, verified before it leaves this device: a key that signs wrong (a
    /// Secure Enclave key of another Mac) fails here and not at the platform.
    public func sign(_ statement: CloudStatement) throws -> SignedCloudStatement {
        let signature = try sign(statement.text)
        guard CloudStatement.ownerSigned(statement: statement.text, signature: signature, ownerKey: publicKey) else {
            throw CloudFleetError(.signature, "the owner key's signature of the statement does not verify")
        }
        return SignedCloudStatement(statement: statement, signature: signature, ownerKey: publicKey)
    }
}

/// **The `at` of the next statement of a fleet**: the platform takes a statement only when it is newer than the last
/// one that the fleet took (`highWater`), so two steps in one second would refuse the second. Each `at` of this process
/// is at least one second after the one before it for the same fleet.
public enum CloudStatementClock {
    private static let last = Mutex<[String: Int]>([:])

    public static func next(fleet: String, now: Int = OwnerStatement.now()) -> Int {
        last.withLock { kept in
            let at = max(now, (kept[fleet] ?? 0) + 1)
            kept[fleet] = at
            return at
        }
    }
}

// MARK: - The hub's name

/// **A cloud hub's name comes from its fleet id** (Q1): `<fleet>.<domain>`, which this app derives itself and checks
/// against what the platform says, so the platform cannot point a fleet at another host.
public enum CloudHubName {
    /// A fleet id: 16 lower-case hex characters (cloud-catalog.ts `FLEET_ID`).
    public static func isFleet(_ text: String) -> Bool { CloudBytes.unhex(text, count: 8) != nil }

    /// A new fleet id, made by this app (C-M2).
    public static func newFleet() -> String { CloudBytes.hex(CloudBytes.random(8)) }

    /// The platform's rule for the domain of hub names (cloud-api.ts `hubDomain`): lower-case labels and a top label
    /// of letters, at most 200 characters.
    public static func isDomain(_ text: String) -> Bool {
        let labels = text.split(separator: ".", omittingEmptySubsequences: false)
        guard text.utf8.count <= 200, labels.count >= 2, let top = labels.last, (2...63).contains(top.utf8.count),
              top.utf8.allSatisfy({ (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) })
        else { return false }
        return labels.dropLast().allSatisfy { label in
            let chars = Array(label.utf8)
            guard (1...63).contains(chars.count), CloudCSR.isLowerAlnum(chars[0]), CloudCSR.isLowerAlnum(chars.last!)
            else { return false }
            return chars.allSatisfy { CloudCSR.isLowerAlnum($0) || $0 == UInt8(ascii: "-") }
        }
    }

    public static func hostname(fleet: String, domain: String) throws -> String {
        guard isFleet(fleet), isDomain(domain) else { throw CloudFleetError(.hostname, "the fleet id or the domain is not in its form") }
        return "\(fleet).\(domain)"
    }

    /// The fleet of a hub's name, or nil when the name is not `<fleet>.<domain>`.
    public static func fleet(ofHost host: String) -> String? {
        let parts = host.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, isFleet(String(parts[0])), isDomain(String(parts[1])) else { return nil }
        return String(parts[0])
    }

    /// **A host as this app compares it** (C4-S5): lower case, and the one trailing dot of a fully qualified name gone,
    /// so `<fleet>.<domain>.` is the same hub as `<fleet>.<domain>`. Nil for an empty name and for one that ends in
    /// two dots, which is no name.
    public static func normalized(_ host: String) -> String? {
        var name = host.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        guard !name.isEmpty, !name.hasSuffix(".") else { return nil }
        return name
    }

    /// **Whether a host has the form of a cloud hub's name**, whatever dots end it: a hub session never gives such a
    /// host the system's own trust (C4-M4), so the test of the form is the wide one, and a name that `normalized`
    /// refuses (`<fleet>.<domain>..`) still counts as a cloud hub's, and fails closed.
    public static func isCloudForm(_ host: String?) -> Bool {
        guard var name = host?.lowercased() else { return false }
        while name.hasSuffix(".") { name.removeLast() }
        return fleet(ofHost: name) != nil
    }
}

// MARK: - The device key and the store

/// **A device's P-256 key for a cloud fleet**: in the Keychain (`CloudKeychainStore`), and in memory for a test.
public protocol CloudDeviceKey: Sendable {
    /// The Keychain's tag of the key (`CloudCredentials.newTag`).
    var tag: String { get }
    /// The 65-byte point `04 || X || Y`.
    var publicPoint: Data { get }
    /// An ECDSA signature in DER over SHA-256 of `message`.
    func sign(_ message: Data) throws -> Data
}

extension CloudDeviceKey {
    /// The SHA-256 of the key's DER SubjectPublicKeyInfo, as a certificate of this key carries it.
    public var spkiSha256: String { CloudBytes.sha256Hex(CloudP256.spki(point: publicPoint)) }
}

/// A device key in this process's memory: a test's, and the key that a Mac's file store reads for its program
/// (`CloudFileCredentialStore`, C4-M5). Never a key of the Keychain or of the Secure Enclave.
public struct SoftwareCloudDeviceKey: CloudDeviceKey {
    let key: P256.Signing.PrivateKey
    public let tag: String

    public init(tag: String, key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) {
        self.tag = tag
        self.key = key
    }

    public var publicPoint: Data { key.publicKey.x963Representation }
    public func sign(_ message: Data) throws -> Data { try key.signature(for: message).derRepresentation }
}

/// **What this device keeps for one cloud fleet**, in one item that is written whole: the swap of a renewal and the
/// claim are each one write. Before the claim it holds the key of the first request, the create as it went and the
/// status token of the create; after it, the pinned Hub CA and the certificate in use.
public struct CloudFleetRecord: Codable, Equatable, Sendable {
    public let fleet: String
    /// This device's name in its requests (`CloudCSR.isDeviceName`): `owner` for the owner's Mac.
    public let slot: String
    public let hubHostname: String
    public var keyTag: String
    /// The pinned Hub CA, from the claim on. Never replaced: a fleet with another CA is a new claim, after the owner
    /// removed this record himself.
    public var caDer: Data?
    public var caSpkiSha256: String?
    public var certificateDer: Data?
    /// The bearer of `GET /api/cloud/fleets/<fleet>/status`, until the claim.
    public var statusToken: String?
    /// **The create as it went to the platform** (C4-M2): the exact bytes of the body of `POST /api/cloud/fleets`,
    /// kept before its first send. The platform answers `repeat` with a new status token only to the same statement and
    /// the same signature (cloud-api.ts), and both are new at each signing (the clock's `at`, ECDSA's own chance), so a
    /// send after a lost answer must be these bytes again. Gone at the claim, or when the platform refused them.
    public var pendingCreate: Data?
    /// **A key of a renewal that is not the key in use** (C4-S4): the new key, written here before its request goes,
    /// so that a crash before the swap leaves a key that the next renewal finds and removes; or the old key, when its
    /// removal after the swap failed. Nil when no such key is left.
    public var pendingRenewalKeyTag: String?

    public var isClaimed: Bool { caDer != nil && caSpkiSha256 != nil && certificateDer != nil }
}

/// **The keys, certificates and records of cloud fleets on this device.** The Keychain is `CloudKeychainStore`, the
/// files of a Mac's program are `CloudFileCredentialStore` (CloudFileStore.swift); a test gives a store in memory, and
/// the rules (`CloudCredentials`) are the same for all of them. **A store that cannot say throws**: a locked Keychain or
/// a file that cannot be read is never "none", because "none" lets a caller go on as if there were no fleet.
public protocol CloudCredentialStore: Sendable {
    /// A new P-256 key under `tag`, kept by the store.
    func makeKey(tag: String) throws -> any CloudDeviceKey
    func key(tag: String) throws -> (any CloudDeviceKey)?
    /// Keeps a certificate of the key `tag`, so that the two make an identity.
    func keepCertificate(_ der: Data, tag: String) throws
    /// The identity of the key `tag` with exactly this certificate, for a TLS client certificate; nil when the store
    /// holds no such pair.
    func identity(tag: String, certificate der: Data) throws -> SecIdentity?
    /// Removes the key `tag` and its certificates. A key that is not there is no fault; one that stays is.
    func forget(tag: String) throws
    /// The fleet's record. Throws when the store cannot say (a locked Keychain), which is not "none".
    func record(fleet: String) throws -> CloudFleetRecord?
    func write(_ record: CloudFleetRecord) throws
    func remove(fleet: String) throws
    /// **The one renewal of `fleet` on this device at a time, across the processes that read this store** (N2): a hold
    /// until its `release`, or nil when another process holds it now. A store that one process alone renews from (an
    /// iPhone's Keychain, a test's memory) gives a hold at once, and the renewer's own `running` is the rule there.
    func holdRenewal(fleet: String) throws -> CloudRenewalHold?
}

extension CloudCredentialStore {
    public func holdRenewal(fleet: String) throws -> CloudRenewalHold? { CloudRenewalHold() }
}

/// **A hold of one fleet's renewal** (`CloudCredentialStore.holdRenewal`), until `release` or the end of the hold: the
/// end runs once.
public final class CloudRenewalHold: Sendable {
    private let end: Mutex<(@Sendable () -> Void)?>

    /// `end`: what ends the hold, such as the unlock of a file.
    public init(end: @escaping @Sendable () -> Void = {}) { self.end = Mutex(end) }

    public func release() {
        let ending = end.withLock { kept -> (@Sendable () -> Void)? in
            defer { kept = nil }
            return kept
        }
        ending?()
    }

    deinit { release() }
}

/// **What this device knows of a host, for its TLS** (C4-M4): the one answer of a lookup, in which "cannot say" is
/// never "none". Only `notCloud` lets a hub session give a host the system's own trust.
public enum CloudCredentialLookup: Sendable {
    /// A claimed fleet's hub: its pin and this device's identity of it.
    case found(CloudHostCredential)
    /// A host that does not have the form of a cloud hub's name: the system's own handling, as before.
    case notCloud
    /// A cloud hub's name of no fleet that this device claimed: its gate would take no certificate of this device, and
    /// no anchor is pinned for it.
    case unclaimed
    /// The store could not say (a locked Keychain, a file that cannot be read, a record that is no record).
    case error(any Error)
}

/// **The rules of a fleet's credentials on this device** (Q1, C-M10): the Hub CA is pinned once, at the claim, from
/// the first boot's certificates checked against this device's own key; no later answer of the platform replaces it;
/// a renewed certificate must chain to that pin and hold the new key; and each change is one write of the record.
public struct CloudCredentials: Sendable {
    public let store: any CloudCredentialStore
    /// The registry of this process whose kept pin a removal clears (C4-S5).
    let registry: CloudTrustRegistry

    public init(store: any CloudCredentialStore, registry: CloudTrustRegistry = .shared) {
        self.store = store
        self.registry = registry
    }

    /// **The steps of a fleet's start in this process, one at a time** (N4): each reads the record, changes it and
    /// writes it, so two creates at once take one kept body, and no step's write puts back what another one changed.
    private static let starting = NSLock()

    /// This device's own store (`CloudSystemStore`, C4-M5): the Data Protection Keychain on an iPhone; on a Mac, the
    /// Keychain where the app and its program `founderizer-cli` share it, else this user's own files.
    public static let system = CloudCredentials(store: CloudSystemStore.make())

    /// A tag of its own for each key: `<fleet>.<slot>.<16 hex>`.
    static func newTag(fleet: String, slot: String) -> String {
        "\(fleet).\(slot).\(CloudBytes.hex(CloudBytes.random(8)))"
    }

    /// The fleet of a key's tag (`newTag`), or nil.
    static func fleet(ofTag tag: String) -> String? {
        tag.split(separator: ".", maxSplits: 1).first.map(String.init).flatMap { CloudHubName.isFleet($0) ? $0 : nil }
    }

    /// **The first step of a fleet on this device**: a new key and its request, and the record that holds the key until
    /// the claim. A claimed fleet refuses, because its pin is never replaced here. An earlier start that did not end goes
    /// on with its own key, because a create that the platform took names that key's request, and only it can claim.
    public func begin(fleet: String, slot: String, hubHostname: String) throws -> (key: any CloudDeviceKey, csr: CloudCSR) {
        guard CloudHubName.fleet(ofHost: hubHostname) == fleet, CloudCSR.isDeviceName(slot) else {
            throw CloudFleetError(.hostname, "the hub's name is not this fleet's, or the device name is not in its form")
        }
        Self.starting.lock()
        defer { Self.starting.unlock() }
        if let earlier = try store.record(fleet: fleet) {
            guard !earlier.isClaimed else { throw CloudFleetError(.pinned, "this fleet is claimed on this device already") }
            if earlier.slot == slot, earlier.hubHostname == hubHostname, let key = try store.key(tag: earlier.keyTag) {
                return (key, try CloudCSR.make(key: key, commonName: slot))
            }
            try store.forget(tag: earlier.keyTag)
        }
        let key = try store.makeKey(tag: Self.newTag(fleet: fleet, slot: slot))
        do {
            let csr = try CloudCSR.make(key: key, commonName: slot)
            try store.write(CloudFleetRecord(fleet: fleet, slot: slot, hubHostname: hubHostname, keyTag: key.tag))
            return (key, csr)
        } catch {
            try? store.forget(tag: key.tag)
            throw error
        }
    }

    /// **The body of this fleet's create, kept before it goes** (C4-M2): the kept bytes when the start holds them, else
    /// `make()`'s, written into the record before they are given back, so that no send goes out that the store does not
    /// hold. Only for a start whose key is the key of `csrSha256`: a create names one key's request, and only that key
    /// can claim.
    public func createBody(fleet: String, csrSha256: String, make: () throws -> Data) throws -> Data {
        Self.starting.lock()
        defer { Self.starting.unlock() }
        guard var record = try store.record(fleet: fleet), !record.isClaimed else {
            throw CloudFleetError(.notClaimed, "this fleet has no start on this device to create")
        }
        guard let key = try store.key(tag: record.keyTag), key.spkiSha256 == csrSha256 else {
            throw CloudFleetError(.csr, "the request is not of the key of this fleet's start")
        }
        if let kept = record.pendingCreate { return kept }
        let body = try make()
        record.pendingCreate = body
        try store.write(record)
        return body
    }

    /// The platform read the kept create and refused it, so it did not take it: the next create is signed anew.
    public func dropCreate(fleet: String, body: Data) throws {
        Self.starting.lock()
        defer { Self.starting.unlock() }
        guard var record = try store.record(fleet: fleet), record.pendingCreate == body else { return }
        record.pendingCreate = nil
        try store.write(record)
    }

    /// Keeps the status token of the create, until the claim.
    public func keepStatusToken(_ token: String, fleet: String) throws {
        Self.starting.lock()
        defer { Self.starting.unlock() }
        guard var record = try store.record(fleet: fleet), !record.isClaimed else {
            throw CloudFleetError(.notClaimed, "this fleet has no start on this device to keep a token for")
        }
        record.statusToken = token
        try store.write(record)
    }

    /// **The claim** (the owner's first boot, or a phone's pairing): the Hub CA and this device's certificate, checked
    /// against the key of this fleet's start, become the record's pin and its certificate in one write, which drops the
    /// create and its token. Once a fleet is pinned, a certificate of another CA is refused (Q1); the same claim again
    /// changes nothing.
    @discardableResult
    public func claim(fleet: String, ca: CloudCertificate, certificate: CloudCertificate, now: Date = Date()) throws
        -> CloudFleetRecord {
        Self.starting.lock()
        defer { Self.starting.unlock() }
        guard var record = try store.record(fleet: fleet) else {
            throw CloudFleetError(.notClaimed, "this fleet has no start on this device")
        }
        if let pinned = record.caSpkiSha256, pinned != ca.spkiSha256 {
            throw CloudFleetError(.pinned, "this fleet's Hub CA is pinned already, and this is another one")
        }
        if record.isClaimed, record.certificateDer == certificate.der { return record }
        guard !record.isClaimed else { throw CloudFleetError(.pinned, "this fleet is claimed on this device already") }
        guard let key = try store.key(tag: record.keyTag) else { throw CloudFleetError(.keychain, "the start's key is gone") }
        try CloudChain.check(ca: ca, leaf: certificate, keySha256: key.spkiSha256, now: now)
        try store.keepCertificate(certificate.der, tag: key.tag)
        record.caDer = ca.der
        record.caSpkiSha256 = ca.spkiSha256
        record.certificateDer = certificate.der
        record.statusToken = nil
        record.pendingCreate = nil
        try store.write(record)
        return record
    }

    /// **A new key for a renewal of a claimed fleet** (C4-S4), not in use until `renew` takes its certificate; the
    /// caller holds the store's hold (`CloudCertRenewer`), so a key that the record names here is no running renewal's.
    /// A key that an earlier renewal left goes first. **The new key's tag is in the record before the key is made**
    /// (N6), so a crash at any point leaves no key that the record does not name: the next renewal removes it, and a
    /// tag with no key under it is no fault there.
    public func renewalKey(fleet: String) throws -> (key: any CloudDeviceKey, record: CloudFleetRecord) {
        guard var record = try store.record(fleet: fleet), record.isClaimed else {
            throw CloudFleetError(.notClaimed, "this fleet is not claimed on this device")
        }
        if let left = record.pendingRenewalKeyTag, left != record.keyTag {
            try store.forget(tag: left)
        }
        let tag = Self.newTag(fleet: fleet, slot: record.slot)
        record.pendingRenewalKeyTag = tag
        try store.write(record)
        do {
            return (try store.makeKey(tag: tag), record)
        } catch {
            try? abandonRenewal(fleet: fleet, keyTag: tag)
            throw error
        }
    }

    /// A renewal that ended in no certificate: its key goes, and then the record forgets it. A key that the store could
    /// not remove stays named in the record, for the next renewal. The key that the record uses never goes here.
    public func abandonRenewal(fleet: String, keyTag: String) throws {
        let record = try store.record(fleet: fleet)
        guard record?.keyTag != keyTag else { return }
        try store.forget(tag: keyTag)
        guard var record, record.pendingRenewalKeyTag == keyTag else { return }
        record.pendingRenewalKeyTag = nil
        try store.write(record)
    }

    /// **The swap of a renewal** (C-M10): the new certificate must chain to the pinned Hub CA, never to one that came
    /// with it, and hold the new key; then the record names the new key and certificate in one write, and only after
    /// that write does the old key go. A refusal leaves the record as it was, and the new key goes.
    ///
    /// **Only this renewal's record swaps** (N2): the record is read again here, and it must still name `key` as its
    /// renewal's key, with the key in the store. Else another renewal took its place (a process that did not take the
    /// hold), and its record, its key and the key in use stay as they are. The old key goes only while a new read of
    /// the record names the new key.
    public func renew(fleet: String, key: any CloudDeviceKey, certificate: CloudCertificate, now: Date = Date()) throws {
        let old: String
        var record: CloudFleetRecord
        do {
            guard let kept = try store.record(fleet: fleet), kept.isClaimed, let pinnedDer = kept.caDer else {
                throw CloudFleetError(.notClaimed, "this fleet is not claimed on this device")
            }
            guard kept.pendingRenewalKeyTag == key.tag, kept.keyTag != key.tag, try store.key(tag: key.tag) != nil else {
                throw CloudFleetError(.renewal, "another renewal of this fleet took the place of this one")
            }
            record = kept
            let pinned = try CloudCertificate(der: pinnedDer)
            guard pinned.spkiSha256 == record.caSpkiSha256 else { throw CloudFleetError(.pinned, "the pinned Hub CA changed") }
            try CloudChain.check(ca: pinned, leaf: certificate, keySha256: key.spkiSha256, now: now)
            try store.keepCertificate(certificate.der, tag: key.tag)
            old = record.keyTag
            record.keyTag = key.tag
            record.certificateDer = certificate.der
            record.pendingRenewalKeyTag = nil
            try store.write(record)
        } catch {
            try? abandonRenewal(fleet: fleet, keyTag: key.tag)
            throw error
        }
        do {
            // A record that another writer put back meanwhile keeps the key that it names.
            guard try store.record(fleet: fleet)?.keyTag == key.tag else { return }
            try store.forget(tag: old)
        } catch {
            // The swap stands; the old key, which nothing uses now, is named for the next renewal to remove.
            record.pendingRenewalKeyTag = old
            try? store.write(record)
        }
    }

    /// **The pin and the identity of a host, for its TLS** (`CloudTrustRegistry`, C4-M4). The identity is read at each
    /// handshake, so a renewal's swap is used from its next connection on; a store that cannot say is an `error`, and a
    /// cloud hub's name of no claimed fleet is `unclaimed`: both fail closed in a hub session.
    public func lookup(host: String) -> CloudCredentialLookup {
        guard CloudHubName.isCloudForm(host) else { return .notCloud }
        guard let name = CloudHubName.normalized(host), let fleet = CloudHubName.fleet(ofHost: name) else {
            return .error(CloudFleetError(.hostname, "the hub's name ends in more than one dot"))
        }
        let found: CloudFleetRecord?
        do { found = try store.record(fleet: fleet) } catch { return .error(error) }
        guard let record = found, record.hubHostname == name, record.isClaimed, let caDer = record.caDer,
              let pin = record.caSpkiSha256
        else { return .unclaimed }
        let store = store
        guard let credential = CloudHostCredential(fleet: fleet, hubHostname: name, caDer: caDer, caSpkiSha256: pin, identity: {
            guard let now = try store.record(fleet: fleet), let certificate = now.certificateDer else { return nil }
            return try store.identity(tag: now.keyTag, certificate: certificate)
        }) else {
            return .error(CloudFleetError(.pinned, "the fleet's pinned Hub CA is not a CA whose key is the pin"))
        }
        return .found(credential)
    }

    /// **Removes the fleet from this device**: its record, its keys and certificates, and its pin in this process's
    /// registry (C4-S5), so a new claim of the same hub in the same run meets no old pin. The owner's own step only.
    public func remove(fleet: String) throws {
        if let record = try store.record(fleet: fleet) {
            try store.forget(tag: record.keyTag)
            if let left = record.pendingRenewalKeyTag { try store.forget(tag: left) }
            registry.remove(host: record.hubHostname)
        }
        try store.remove(fleet: fleet)
    }
}
