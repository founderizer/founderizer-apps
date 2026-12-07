import CryptoKit
import Foundation
import Security
import Synchronization
import Testing
@testable import FleetCore

/// **Founderizer Cloud on this device** (Wave C4): the request, the certificates, the owner's statements, the pin and
/// its renewal, the pairing of a phone, the platform's wire and the words of a cloud hub's TLS failure. No network, no
/// real Keychain: the certificates below were made by the hub's own OpenSSL commands (`cloud_hub.init_ca`,
/// `issue_device_cert`, and the planned `issue_server_cert` of C-M10) from fixed example keys, with
/// `founderizer-plans/founderizer-cloud-release-2026-12-06/c4-fixtures/make_fixtures.py`, so the bytes that this app
/// reads and writes are OpenSSL's and not only its own.
struct CloudClientTests {
    // MARK: fixtures (all from 2026-12-06 08:38:35 UTC)

    static let caPem = """
        -----BEGIN CERTIFICATE-----
        MIIBYjCCAQigAwIBAgIUJ6I2yK11X3NVECw/KQ8B8rVyLA8wCgYIKoZIzj0EAwIw
        HTEbMBkGA1UEAwwSZm91bmRlcml6ZXItaHViLWNhMB4XDTI2MTIwNjA4MzgzNVoX
        DTM2MTIwMzA4MzgzNVowHTEbMBkGA1UEAwwSZm91bmRlcml6ZXItaHViLWNhMFkw
        EwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENB+IuOHzoQaOPBgFHbhqAA3dmwg1VMiX
        B9q4a7JGOfZhKoKDkw5s/dYrZ16X7uScrg6C42v6x1XW/qaaqkcnJaMmMCQwEgYD
        VR0TAQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwCgYIKoZIzj0EAwIDSAAw
        RQIhAIzBCdQHurvhYqwV9AKXbcqx6THgMq8Cq39/cGmUbtjmAiA9rQP0CtsETHEw
        hLSBJtvFUrStmA9Pr623vb1pFNd1fg==
        -----END CERTIFICATE-----

        """
    /// Another fleet's Hub CA, with the same name.
    static let otherCaPem = """
        -----BEGIN CERTIFICATE-----
        MIIBYjCCAQigAwIBAgIUdd0NkRpydFQA+PUfJRqquSq2CskwCgYIKoZIzj0EAwIw
        HTEbMBkGA1UEAwwSZm91bmRlcml6ZXItaHViLWNhMB4XDTI2MTIwNjA4MzgzNVoX
        DTM2MTIwMzA4MzgzNVowHTEbMBkGA1UEAwwSZm91bmRlcml6ZXItaHViLWNhMFkw
        EwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEmKbIaD7gjyFyyiPrRBOs7Y7lqAvGatpZ
        sx1qRrESrbjXM4vx/YVODKGaCj0T0CjALaCvyfmCUtmp2/1FVPWbRKMmMCQwEgYD
        VR0TAQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwCgYIKoZIzj0EAwIDSAAw
        RQIgQ2yYXqoLKFnYTYPObm15FoZu7dXtQ8eZDna0z/q1tuwCIQCFixtHZ/z/UC+b
        WP54oU/QPJUZGVI74Lx6oirHdol8wA==
        -----END CERTIFICATE-----

        """
    /// The owner's first certificate: CN=owner, clientAuth, 90 days, for `ownerKey`.
    static let ownerPem = """
        -----BEGIN CERTIFICATE-----
        MIIBUzCB+6ADAgECAgIKETAKBggqhkjOPQQDAjAdMRswGQYDVQQDDBJmb3VuZGVy
        aXplci1odWItY2EwHhcNMjYxMjA2MDgzODM1WhcNMjcwMzA2MDgzODM1WjAQMQ4w
        DAYDVQQDDAVvd25lcjBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABOHYcMGN5Vuu
        NWvOOzlpgUPbt8v4quB6kyeVh9b8I995Kdv0OrPvFQSFP1q3r1UPP2wA03Cd5j4k
        ot8ro+7IFqqjODA2MAwGA1UdEwEB/wQCMAAwDgYDVR0PAQH/BAQDAgeAMBYGA1Ud
        JQEB/wQMMAoGCCsGAQUFBwMCMAoGCCqGSM49BAMCA0cAMEQCICa1IFKHLXpJHoUg
        YzHq0JrzOFOC/33CTgyYVt0T1f+1AiAQ7CRlj2uCQ420IIJhx2vFwPyRSFwfLYL3
        gPFW36o20Q==
        -----END CERTIFICATE-----

        """
    /// A phone's certificate: CN=phone-1, clientAuth, 90 days, for `phoneKey`, of the same Hub CA.
    static let phonePem = """
        -----BEGIN CERTIFICATE-----
        MIIBVjCB/aADAgECAgILIjAKBggqhkjOPQQDAjAdMRswGQYDVQQDDBJmb3VuZGVy
        aXplci1odWItY2EwHhcNMjYxMjA2MDgzODM1WhcNMjcwMzA2MDgzODM1WjASMRAw
        DgYDVQQDDAdwaG9uZS0xMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAE7oXn3D7b
        wyCKhTaVUxbeL9RtVEULrQlmv0kpWU4qqEXE1BoSyHO57ILhgwdNithN/2RFL3cK
        gAyvDPsFiPSOcqM4MDYwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwFgYD
        VR0lAQH/BAwwCgYIKwYBBQUHAwIwCgYIKoZIzj0EAwIDSAAwRQIhAKxaaCpNo+Zl
        1N5rWipdboagYJAwEacrPRHLphzDaL/QAiBqtR0w9tEgjby76avTaq4W9RaWXPwq
        A2HWZeMq6X6M9g==
        -----END CERTIFICATE-----

        """
    /// The other CA's certificate for a key that is not `phoneKey`: what a CA between the two devices would hand out.
    static let foreignPem = """
        -----BEGIN CERTIFICATE-----
        MIIBVTCB/aADAgECAgIMMzAKBggqhkjOPQQDAjAdMRswGQYDVQQDDBJmb3VuZGVy
        aXplci1odWItY2EwHhcNMjYxMjA2MDgzODM1WhcNMjcwMzA2MDgzODM1WjASMRAw
        DgYDVQQDDAdwaG9uZS0xMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEALYnHVey
        kwKgh+bIwSz+laWeZVDrKPCIU1fr0bkex9AKvBdbZIL1takO5po7XK9WJ6QNKipR
        sHlug3Ux0GkBLKM4MDYwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwFgYD
        VR0lAQH/BAwwCgYIKwYBBQUHAwIwCgYIKoZIzj0EAwIDRwAwRAIgPGyviAnsS145
        VOgP9gGyn5H9yRPVfTz5m35Uxo92SZ0CIFMzt1NGcGK62Q6v2FkomXYtjEYJxrDx
        GfL2tZbiYwr1
        -----END CERTIFICATE-----

        """
    /// The hub's server certificate for `serverHost`: serverAuth, its SAN, 397 days, of the Hub CA.
    static let serverPem = """
        -----BEGIN CERTIFICATE-----
        MIIBnTCCAUSgAwIBAgICDUQwCgYIKoZIzj0EAwIwHTEbMBkGA1UEAwwSZm91bmRl
        cml6ZXItaHViLWNhMB4XDTI2MTIwNjA4MzgzNVoXDTI4MDEwNzA4MzgzNVowLTEr
        MCkGA1UEAwwiMDEyMzQ1Njc4OWFiY2RlZi5jbG91ZC5leGFtcGxlLmNvbTBZMBMG
        ByqGSM49AgEGCCqGSM49AwEHA0IABEJ8LLgsOH+O/tH4fav+AlGpEq7G0nZd10Cr
        FWRpusEH2NY/UtJELxlG8RE+aI6BLlTR6aW3DoKC9EgBeCBBVUyjZDBiMAwGA1Ud
        EwEB/wQCMAAwDgYDVR0PAQH/BAQDAgeAMBMGA1UdJQQMMAoGCCsGAQUFBwMBMC0G
        A1UdEQQmMCSCIjAxMjM0NTY3ODlhYmNkZWYuY2xvdWQuZXhhbXBsZS5jb20wCgYI
        KoZIzj0EAwIDRwAwRAIgBWreFizoGpM9t1zTneeVqRL8gintd7nUswpE9lJYwPYC
        IAHyYh1qGp7j1+40+YvJT/5VBCt7XzUwIzrod1e8YT43
        -----END CERTIFICATE-----

        """
    /// `openssl req -new -key owner.key -subj /CN=owner`.
    static let ownerCsrPem = """
        -----BEGIN CERTIFICATE REQUEST-----
        MIHJMHICAQAwEDEOMAwGA1UEAwwFb3duZXIwWTATBgcqhkjOPQIBBggqhkjOPQMB
        BwNCAATh2HDBjeVbrjVrzjs5aYFD27fL+KrgepMnlYfW/CPfeSnb9Dqz7xUEhT9a
        t69VDz9sANNwneY+JKLfK6PuyBaqoAAwCgYIKoZIzj0EAwIDRwAwRAIgfaONET1E
        Weqh3kqVP0Y9NdK0oJ2rL1xwzbAosTohTFACIAgkxA+Yfkd/vWNjTtsPDd8ZJhBB
        FN85sQ4YNpBl80+J
        -----END CERTIFICATE REQUEST-----

        """
    /// Its CertificationRequestInfo, the bytes that the key signs.
    static let ownerRequestInfo = "30720201003010310e300c06035504030c056f776e65723059301306072a8648ce3d020106082a8648ce3d"
        + "03010703420004e1d870c18de55bae356bce3b39698143dbb7cbf8aae07a93279587d6fc23df7929dbf43ab3ef1504853f5ab7af550f3f6c"
        + "00d3709de63e24a2df2ba3eec816aaa000"

    static let caSpki = "32936c9acca16e7b40e8ce440c3df35daeb04afb8f707b413c3142f75595e771"
    static let otherCaSpki = "4005c60b51c81529b503836dd75bff5d1186d3ed198b0e4fd09e25df03feaf11"
    static let ownerSpki = "75c0834b22ebf86f4ec29ce473b1d4b06333b249228cccc8bde1b9d94770df39"
    static let phoneSpki = "455ef81badd2ff045d6a743e2fee0805b922e8de21ebd34f247dad2a37ef8ba9"
    /// `cloud_hub.tbs_sha256` of each, computed by Python over OpenSSL's DER.
    static let caTbs = "fccbeffcd98a8f7f6ebd431384e6963c416234aba1f15509e54e5b5a9ae98be8"
    static let ownerTbs = "30160b47e38877b87528ebaaa5120fd657bcec5d7dbb1d1c13f926847f365f5d"
    static let serverTbs = "21d8b9df4954d10d2dc15134d5fc12dd1eb305cc3fdf84226b9c80aac220cc25"

    static func key(_ raw: String) -> P256.Signing.PrivateKey {
        try! P256.Signing.PrivateKey(rawRepresentation: CloudBytes.unhex(raw, count: 32)!)
    }
    static var ownerKey: P256.Signing.PrivateKey { key("7c1d5cbff09ed59f818e2711fe53320bb60feb4a9658b07b80c7852c8a782bbf") }
    static var phoneKey: P256.Signing.PrivateKey { key("65600ec4071f728caf6df4e91ee8516adce0b64e1ee058d676b5383ed7f488bd") }

    static let issued = Date(timeIntervalSince1970: 1_796_546_315)            // 2026-12-06 08:38:35
    static let deviceEnds = Date(timeIntervalSince1970: 1_804_322_315)        // 2027-03-06 08:38:35
    static let renewalDue = Date(timeIntervalSince1970: 1_801_730_315)        // 2027-02-04 08:38:35, 60 of 90 days
    static let january = Date(timeIntervalSince1970: 1_798_761_600)           // 2027-01-01
    static let serverHost = "0123456789abcdef.cloud.example.com"
    static let domain = "cloud.example.com"

    static func certificate(_ pem: String) -> CloudCertificate { try! CloudCertificate(pem: pem) }

    /// The name of a lookup's case, and its pin when it found one.
    static func kind(_ lookup: CloudCredentialLookup) -> String {
        switch lookup {
        case .found: return "found"
        case .notCloud: return "notCloud"
        case .unclaimed: return "unclaimed"
        case .error: return "error"
        }
    }

    static func found(_ lookup: CloudCredentialLookup) -> CloudHostCredential? {
        if case .found(let credential) = lookup { return credential }
        return nil
    }

    /// The identity of a fixture key and its OpenSSL certificate, made in memory as the Mac's file store makes it.
    static func identity(_ key: P256.Signing.PrivateKey, _ pem: String) -> SecIdentity? {
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeyClass as String: kSecAttrKeyClassPrivate, kSecAttrKeySizeInBits as String: 256]
        guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, nil),
              let certificate = SecCertificateCreateWithData(nil, certificate(pem).der as CFData)
        else { return nil }
        return SecIdentityCreate(nil, certificate, secKey)
    }

    /// A folder of this test's own, gone at the end of the test that made it.
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("cloud-\(UUID().uuidString)", isDirectory: true)
    }

    // MARK: the request

    /// The request is OpenSSL's own bytes for the same key and name: a hub signs it (`issue_device_cert`), and the
    /// platform compares its key's DER byte for byte (`readCsr`). A different encoding of the name, the key or the
    /// attributes would be refused there, or would name another `csr_sha256`.
    @Test func theRequestIsOpenSSLsOwnBytesAndReadsBackStrictly() throws {
        let key = SoftwareCloudDeviceKey(tag: "t", key: Self.ownerKey)
        #expect(CloudBytes.hex(CloudCSR.requestInfo(point: key.publicPoint, commonName: "owner")) == Self.ownerRequestInfo)
        let made = try CloudCSR.make(key: key, commonName: "owner")
        #expect(made.spkiSha256 == Self.ownerSpki && key.spkiSha256 == Self.ownerSpki)
        #expect(made.point == key.publicPoint)
        #expect(made.pem.hasPrefix("-----BEGIN CERTIFICATE REQUEST-----\n") && made.pem.hasSuffix("-----END CERTIFICATE REQUEST-----\n"))
        let openssl = try CloudCSR(pem: Self.ownerCsrPem)
        #expect(openssl.spkiSha256 == Self.ownerSpki && openssl.point == key.publicPoint)
        // The same request info inside both, after the outer header: only the signature (ECDSA's own chance) differs.
        let info = try #require(CloudBytes.unhex(Self.ownerRequestInfo, count: Self.ownerRequestInfo.count / 2))
        #expect(made.der.dropFirst(3).starts(with: info) && openssl.der.dropFirst(3).starts(with: info))
        #expect(throws: CloudFleetError.self) { try CloudCSR.make(key: key, commonName: "Owner") }
    }

    /// A request that the platform's `readCsr` refuses is refused here first: a signature that is not its key's (no
    /// proof of possession), bytes after it, two blocks, another label, a damaged base64.
    @Test func aRequestThatThePlatformRefusesIsRefusedHere() throws {
        let good = try CloudCSR.make(key: SoftwareCloudDeviceKey(tag: "t", key: Self.ownerKey), commonName: "owner")
        var der = [UInt8](good.der)
        der[der.count - 3] ^= 0x01
        let pems = [
            CloudPEM.encode(Data(der), label: "CERTIFICATE REQUEST"),
            CloudPEM.encode(good.der + Data([0x00]), label: "CERTIFICATE REQUEST"),
            good.pem + good.pem,
            CloudPEM.encode(good.der, label: "NEW CERTIFICATE REQUEST"),
            good.pem.replacingOccurrences(of: "\n-----END", with: "=\n-----END"),
            good.pem.replacingOccurrences(of: "-----BEGIN CERTIFICATE REQUEST-----", with: "junk\n-----BEGIN CERTIFICATE REQUEST-----"),
        ]
        for pem in pems {
            let error = #expect(throws: CloudFleetError.self) { try CloudCSR(pem: pem) }
            #expect(error?.code == .csr)
        }
        // The request of another key's signature: OpenSSL's info with our own key's DER swapped in is never valid.
        #expect(throws: CloudFleetError.self) {
            try CloudCSR(pem: Self.ownerCsrPem.replacingOccurrences(of: "BwNCAATh2HDB", with: "BwNCAATh2HDC"))
        }
    }

    /// DER is read in its one form: no long form for a short length, no indefinite length, nothing past its parent.
    @Test func derIsReadInItsOneForm() throws {
        #expect(try CloudDER.read([0x30, 0x01, 0x05], at: 0, limit: 3).end == 3)
        for bytes: [UInt8] in [[0x30, 0x81, 0x01, 0x05], [0x30, 0x80, 0x05, 0x00, 0x00], [0x30, 0x02, 0x05],
                               [0x30, 0x82, 0x00, 0x81] + [UInt8](repeating: 0, count: 0x81), [0x1F, 0x01, 0x00]] {
            #expect(throws: CloudFleetError.self, "\(bytes.prefix(4))") { try CloudDER.read(bytes, at: 0, limit: bytes.count) }
        }
        #expect(CloudDER.length(0x7F) == [0x7F] && CloudDER.length(0x80) == [0x81, 0x80] && CloudDER.length(0x100) == [0x82, 0x01, 0x00])
    }

    // MARK: the certificates

    /// The digests are the hub's and the gate's (`tbs_sha256`) and the platform's (`spkiSha256`), and the dates,
    /// purposes and issuer are those that OpenSSL wrote.
    @Test func aCertificateIsReadAsTheHubAndThePlatformReadIt() throws {
        let ca = Self.certificate(Self.caPem), owner = Self.certificate(Self.ownerPem)
        let server = Self.certificate(Self.serverPem), foreign = Self.certificate(Self.foreignPem)
        #expect(ca.spkiSha256 == Self.caSpki && ca.tbsSha256 == Self.caTbs && ca.isCA)
        #expect(owner.spkiSha256 == Self.ownerSpki && owner.tbsSha256 == Self.ownerTbs && !owner.isCA)
        #expect(server.tbsSha256 == Self.serverTbs && server.isForServerAuth && !server.isForClientAuth)
        #expect(owner.isForClientAuth && !owner.isForServerAuth)
        #expect(owner.notBefore == Self.issued && owner.notAfter == Self.deviceEnds)
        #expect(ca.notAfter == Date(timeIntervalSince1970: 2_111_906_315))
        #expect(ca.isIssued(by: ca) && owner.isIssued(by: ca) && server.isIssued(by: ca))
        #expect(!foreign.isIssued(by: ca) && foreign.isIssued(by: Self.certificate(Self.otherCaPem)))
        #expect(try CloudCertificate(der: owner.der) == owner && owner.pem == Self.ownerPem)
        var damaged = [UInt8](owner.der)
        damaged[damaged.count - 5] ^= 0x01
        #expect((try? CloudCertificate(der: Data(damaged)))?.isIssued(by: ca) != true)
        #expect(throws: CloudFleetError.self) { try CloudCertificate(der: owner.der + Data([0])) }
        #expect(throws: CloudFleetError.self) { try CloudCertificate(pem: Self.ownerCsrPem) }
    }

    /// RFC 5280's two forms of a time, each read to the second; another form is refused.
    @Test func bothFormsOfATimeAreRead() throws {
        func time(_ tag: UInt8, _ text: String) throws -> Date {
            let der = CloudDER.element(tag, Array(text.utf8))
            return try CloudCertificate.time(der, CloudDER.read(der, at: 0, limit: der.count))
        }
        #expect(try time(0x17, "261206083835Z") == Self.issued)
        #expect(try time(0x18, "20261206083835Z") == Self.issued)
        #expect(try time(0x17, "491231235959Z") == Date(timeIntervalSince1970: 2_524_607_999))
        #expect(try time(0x17, "500101000000Z") == Date(timeIntervalSince1970: -631_152_000))
        #expect(try time(0x18, "20280229000000Z") == Date(timeIntervalSince1970: 1_835_395_200))
        for (tag, text) in [(UInt8(0x17), "261206083835"), (0x17, "2612060838Z"), (0x18, "20270229000000Z"),
                            (0x17, "261306083835Z"), (0x17, "261206243835Z"), (0x18, "261206083835Z")] {
            #expect(throws: CloudFleetError.self, "\(text)") { try time(tag, text) }
        }
    }

    /// **Renewal is due from two thirds of a certificate's life on** (C-M10), to the second, and one that ended is
    /// expired: the gate cuts it, so it cannot renew over mTLS.
    @Test func renewalIsDueAtTwoThirdsOfTheLifeAndNotBefore() {
        #expect(CloudCertLife.of(notBefore: 1000, notAfter: 1900, now: 999) == .notYetValid)
        #expect(CloudCertLife.of(notBefore: 1000, notAfter: 1900, now: 1599) == .fresh)
        #expect(CloudCertLife.of(notBefore: 1000, notAfter: 1900, now: 1600) == .renew)
        #expect(CloudCertLife.of(notBefore: 1000, notAfter: 1900, now: 1900) == .renew)
        #expect(CloudCertLife.of(notBefore: 1000, notAfter: 1900, now: 1901) == .expired)
        #expect(CloudCertLife.renewal(notBefore: 1000, notAfter: 1900) == 1600)
        // A life that three does not divide: due at the first whole second past two thirds.
        #expect(CloudCertLife.renewal(notBefore: 0, notAfter: 100) == 67)
        #expect(CloudCertLife.of(notBefore: 0, notAfter: 100, now: 66) == .fresh)
        #expect(CloudCertLife.of(notBefore: 0, notAfter: 100, now: 67) == .renew)
        let owner = Self.certificate(Self.ownerPem)
        #expect(owner.renewalDate == Self.renewalDue)
        #expect(!owner.needsRenewal(at: Self.renewalDue.addingTimeInterval(-1)))
        #expect(owner.needsRenewal(at: Self.renewalDue) && owner.life(at: Self.renewalDue) == .renew)
        #expect(owner.life(at: Self.deviceEnds) == .renew)
        #expect(owner.life(at: Self.deviceEnds.addingTimeInterval(1)) == .expired && owner.needsRenewal(at: Self.deviceEnds.addingTimeInterval(1)))
    }

    /// The first boot's certificates are held as the platform holds them (`checkFirstBootCertificates`); each fault is
    /// refused.
    @Test func aDeviceCertificateMustChainToItsCAAndHoldThisDevicesKey() throws {
        let ca = Self.certificate(Self.caPem), owner = Self.certificate(Self.ownerPem)
        try CloudChain.check(ca: ca, leaf: owner, keySha256: Self.ownerSpki, now: Self.january)
        // A device clock a minute behind the hub still takes a certificate that was just made.
        try CloudChain.check(ca: ca, leaf: owner, keySha256: Self.ownerSpki, now: Self.issued.addingTimeInterval(-60))
        let faults: [(CloudCertificate, CloudCertificate, String, Date)] = [
            (ca, owner, Self.phoneSpki, Self.january),                                     // another key
            (Self.certificate(Self.otherCaPem), owner, Self.ownerSpki, Self.january),      // another CA
            (owner, owner, Self.ownerSpki, Self.january),                                  // a leaf as the CA
            (ca, ca, Self.caSpki, Self.january),                                           // the CA as the leaf
            (ca, Self.certificate(Self.serverPem), "", Self.january),                      // not for clientAuth
            (ca, owner, Self.ownerSpki, Self.deviceEnds.addingTimeInterval(1)),            // ended
            (ca, owner, Self.ownerSpki, Self.issued.addingTimeInterval(-3600)),            // not yet
        ]
        for (index, (caCert, leaf, key, now)) in faults.enumerated() {
            let error = #expect(throws: CloudFleetError.self, "fault \(index)") {
                try CloudChain.check(ca: caCert, leaf: leaf, keySha256: key, now: now)
            }
            #expect(error?.code == .chain)
        }
    }

    // MARK: the owner's statements

    /// **Each statement is the platform's exactly** (`STATEMENT_FIELDS`, `canonicalJson`): its canonical text, its
    /// fields and no other, and the owner's P-256 signature that `ownerSigned` takes. A field added, missing or in
    /// another order would be refused by the platform and the provisioner.
    @Test func eachCloudStatementIsThePlatformsCanonicalTextAndSignature() throws {
        let fleet = "0123456789abcdef", sha = String(repeating: "ab", count: 32), at = 1_797_000_000
        let made: [(CloudStatement, String)] = [
            (try .create(fleet: fleet, csrSha256: Self.ownerSpki, ownerKeySha256: sha, region: "fsn1", size: "cx23", at: at),
             #"{"at":1797000000,"csr_sha256":"\#(Self.ownerSpki)","fleet":"0123456789abcdef","kind":"cloud-create","owner_key_sha256":"\#(sha)","region":"fsn1","size":"cx23","v":1}"#),
            (try .serverAdd(fleet: fleet, machine: "worker-1", size: "cx33", region: "nbg1", privateIP: "10.77.0.10", at: at),
             #"{"at":1797000000,"fleet":"0123456789abcdef","kind":"cloud-server-add","machine":"worker-1","private_ip":"10.77.0.10","region":"nbg1","size":"cx33","v":1}"#),
            (try .serverRemove(fleet: fleet, machine: "worker-1", at: at),
             #"{"at":1797000000,"fleet":"0123456789abcdef","kind":"cloud-server-remove","machine":"worker-1","v":1}"#),
            (try .export(fleet: fleet, at: at), #"{"at":1797000000,"fleet":"0123456789abcdef","kind":"cloud-export","v":1}"#),
            (try .delete(fleet: fleet, exportBundleSha256: sha, at: at),
             #"{"at":1797000000,"export_bundle_sha256":"\#(sha)","fleet":"0123456789abcdef","kind":"cloud-delete","v":1}"#),
        ]
        #expect(Set(made.map { $0.0.kind }) == Set(CloudStatement.Kind.allCases))
        let owner = SoftwareOwnerKey()
        for (statement, text) in made {
            #expect(statement.text == text)
            #expect(Set(statement.fields.keys) == Set(statement.kind.fields) && statement.fields.count == statement.kind.fields.count)
            #expect(try CloudStatement.read(statement.kind, text: text) == statement)
            let signed = try owner.sign(statement)
            #expect(signed.ownerKey == owner.publicKey && Data(base64Encoded: signed.ownerKey)?.count == 65)
            #expect(CloudStatement.ownerSigned(statement: text, signature: signed.signature, ownerKey: signed.ownerKey))
            #expect(!CloudStatement.ownerSigned(statement: text.replacingOccurrences(of: "1797000000", with: "1797000001"),
                                                signature: signed.signature, ownerKey: signed.ownerKey))
            #expect(!CloudStatement.ownerSigned(statement: text, signature: signed.signature, ownerKey: SoftwareOwnerKey().publicKey))
            // A statement of one kind is never read as another.
            for other in CloudStatement.Kind.allCases where other != statement.kind {
                #expect(throws: CloudFleetError.self) { try CloudStatement.read(other, text: text) }
            }
        }
    }

    /// A statement that the platform would refuse is never made, so the owner's key never signs one.
    @Test func aStatementOutOfItsFormIsNeverMade() {
        let sha = String(repeating: "ab", count: 32), at = 1_797_000_000
        let refused: [() throws -> CloudStatement] = [
            { try .export(fleet: "0123456789ABCDEF", at: at) },
            { try .export(fleet: "0123456789abcde", at: at) },
            { try .export(fleet: "0123456789abcdef", at: 1_500_000_000) },
            { try .export(fleet: "0123456789abcdef", at: 4_102_444_801) },
            { try .create(fleet: "0123456789abcdef", csrSha256: "AB" + sha.dropFirst(2), ownerKeySha256: sha, region: "fsn1", size: "cx23", at: at) },
            { try .create(fleet: "0123456789abcdef", csrSha256: sha, ownerKeySha256: sha, region: "Fsn1", size: "cx23", at: at) },
            { try .create(fleet: "0123456789abcdef", csrSha256: sha, ownerKeySha256: sha, region: "fsn1", size: "c", at: at) },
            { try .serverAdd(fleet: "0123456789abcdef", machine: "w", size: "cx23", region: "fsn1", privateIP: "10.77.0.10", at: at) },
            { try .serverAdd(fleet: "0123456789abcdef", machine: "worker-1", size: "cx23", region: "fsn1", privateIP: "10.77.0.010", at: at) },
            { try .serverAdd(fleet: "0123456789abcdef", machine: "worker-1", size: "cx23", region: "fsn1", privateIP: "10.77.0.256", at: at) },
            { try .delete(fleet: "0123456789abcdef", exportBundleSha256: "", at: at) },
        ]
        for (index, make) in refused.enumerated() {
            let error = #expect(throws: CloudFleetError.self, "case \(index)") { try make() }
            #expect(error?.code == .statement)
        }
        for text in [#"{"at":1797000000,"fleet":"0123456789abcdef","kind":"cloud-export","v":1} "#,
                     #"{"fleet":"0123456789abcdef","at":1797000000,"kind":"cloud-export","v":1}"#,
                     #"{"at":1797000000,"fleet":"0123456789abcdef","kind":"cloud-export","v":2}"#,
                     #"{"at":1797000000,"fleet":"0123456789abcdef","kind":"cloud-export","more":"x","v":1}"#,
                     #"{"at":1797000000.5,"fleet":"0123456789abcdef","kind":"cloud-export","v":1}"#,
                     #"{"at":true,"fleet":"0123456789abcdef","kind":"cloud-export","v":1}"#,
                     // `abs(Int.min)` traps (C4-S8): the smallest whole number is refused, never a crash of the app.
                     #"{"at":-9223372036854775808,"fleet":"0123456789abcdef","kind":"cloud-export","v":1}"#] {
            #expect(throws: CloudFleetError.self, "\(text)") { try CloudStatement.read(.export, text: text) }
        }
    }

    /// Two steps of one fleet in one second would make the platform refuse the second as a replay (`highWater`).
    @Test func theStatementsOfAFleetHaveTimesThatOnlyGrow() {
        let fleet = CloudHubName.newFleet()
        let first = CloudStatementClock.next(fleet: fleet, now: 1_797_000_000)
        let second = CloudStatementClock.next(fleet: fleet, now: 1_797_000_000)
        #expect(first == 1_797_000_000 && second == 1_797_000_001)
        #expect(CloudStatementClock.next(fleet: fleet, now: 1_797_000_100) == 1_797_000_100)
    }

    // MARK: the pin and the renewal

    /// **The Hub CA is pinned once, at the claim** (Q1): the first boot's certificates against this device's key, in
    /// one write; another CA after it is refused, and a new start of a claimed fleet too.
    @Test func theHubCAIsPinnedOnceAndNeverReplaced() throws {
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let credentials = CloudCredentials(store: store)
        let fleet = "0123456789abcdef"
        let (key, csr) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: Self.serverHost)
        #expect(csr.spkiSha256 == Self.ownerSpki)
        try credentials.keepStatusToken("token", fleet: fleet)
        // A start again (the app quit while the hub was made) goes on with the key that the create named.
        let (same, again) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: Self.serverHost)
        #expect(same.tag == key.tag && again.spkiSha256 == Self.ownerSpki && store.keyTags == [key.tag])
        #expect(try store.record(fleet: fleet)?.statusToken == "token")
        #expect(Self.kind(credentials.lookup(host: Self.serverHost)) == "unclaimed", "a start is no pin")
        // A certificate of another CA, or for another key, is never taken.
        #expect(throws: CloudFleetError.self) {
            try credentials.claim(fleet: fleet, ca: Self.certificate(Self.otherCaPem), certificate: Self.certificate(Self.foreignPem), now: Self.january)
        }
        #expect(throws: CloudFleetError.self) {
            try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.phonePem), now: Self.january)
        }
        #expect(try store.record(fleet: fleet)?.isClaimed == false)
        let record = try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem),
                                           now: Self.january)
        #expect(record.caSpkiSha256 == Self.caSpki && record.keyTag == key.tag && record.statusToken == nil)
        #expect(store.certificates(of: key.tag) == [Self.certificate(Self.ownerPem).der])
        let pinned = try #require(Self.found(credentials.lookup(host: Self.serverHost)))
        #expect(pinned.caSpkiSha256 == Self.caSpki && pinned.fleet == fleet)
        // The same hub by its fully qualified name; a name that ends in two dots is no name, and fails closed.
        #expect(Self.found(credentials.lookup(host: Self.serverHost.uppercased() + "."))?.hubHostname == Self.serverHost)
        #expect(Self.kind(credentials.lookup(host: Self.serverHost + "..")) == "error")
        #expect(Self.kind(credentials.lookup(host: "100.84.1.2")) == "notCloud")
        // A store that cannot say is an error, never "no fleet" (C4-M4).
        store.fail(true)
        #expect(Self.kind(credentials.lookup(host: Self.serverHost)) == "error")
        store.fail(false)
        // The same claim again changes nothing; another CA is refused for ever.
        #expect(try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january) == record)
        let other = #expect(throws: CloudFleetError.self) {
            try credentials.claim(fleet: fleet, ca: Self.certificate(Self.otherCaPem), certificate: Self.certificate(Self.foreignPem), now: Self.january)
        }
        #expect(other?.code == .pinned)
        let claimed = #expect(throws: CloudFleetError.self) {
            try credentials.begin(fleet: fleet, slot: "owner", hubHostname: Self.serverHost)
        }
        #expect(claimed?.code == .pinned)
        #expect(try store.record(fleet: fleet) == record)
    }

    /// **A certificate renews itself at two thirds of its life, over the hub, and swaps in one write** (C-M10, C4-S4):
    /// before it nothing is sent; at it the request goes to the hub's own name, and the hub's answer must chain to the
    /// pinned CA and hold the new key; a CA's answer that is not the pin's leaves the
    /// record as it was and the new key gone; a key that a crashed renewal left is removed by the next one; the old key
    /// goes only after the swap; an ended certificate is expired.
    @Test func aCertificateRenewsAtTwoThirdsAndSwapsOnlyToThePinnedCA() async throws {
        let fleet = CloudHubName.newFleet(), host = "\(fleet).\(Self.domain)"
        let store = MemoryCloudStore(queued: [Self.ownerKey, Self.phoneKey, P256.Signing.PrivateKey(), Self.phoneKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (ownerKey, _) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: host)
        try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january)
        let answer = CloudValue(Self.foreignPem)
        let stand = CloudStand.open(host: host) { seen in
            #expect(seen.method == "POST" && seen.path == "/ui/cloud/certs/renew")
            #expect(seen.host == host, "the hub's own name, never its number")
            #expect(seen.body.flatMap { $0["csr_pem"] }.flatMap { try? CloudCSR(pem: $0) }?.spkiSha256 == Self.phoneSpki)
            let body = try! JSONEncoder().encode(["cert_pem": answer.value, "ca_pem": Self.otherCaPem])
            return (200, String(decoding: body, as: UTF8.self), [:])
        }
        let renewer = CloudCertRenewer(credentials: credentials, session: stand.session)

        #expect(try await renewer.renewIfDue(fleet: fleet, now: Self.renewalDue.addingTimeInterval(-1)) == .fresh(due: Self.renewalDue))
        #expect(stand.seen.isEmpty)
        let before = try store.record(fleet: fleet)
        await #expect(throws: CloudFleetError.self) { try await renewer.renewIfDue(fleet: fleet, now: Self.renewalDue) }
        #expect(try store.record(fleet: fleet) == before)
        #expect(store.keyTags == [ownerKey.tag], "the refused renewal's key is gone")

        // A renewal that a crash ended after its key was made: the key is named in the record, and the next one
        // removes it, while the key in use stays until its swap.
        let (left, _) = try credentials.renewalKey(fleet: fleet)
        #expect(try store.record(fleet: fleet)?.pendingRenewalKeyTag == left.tag)
        #expect(Set(store.keyTags) == [ownerKey.tag, left.tag])

        answer.set(Self.phonePem)
        #expect(try await renewer.renewIfDue(fleet: fleet, now: Self.renewalDue) == .renewed(until: Self.deviceEnds))
        let renewed = try #require(try store.record(fleet: fleet))
        #expect(renewed.certificateDer == Self.certificate(Self.phonePem).der && renewed.caSpkiSha256 == Self.caSpki)
        #expect(store.keyTags == [renewed.keyTag] && renewed.keyTag != ownerKey.tag, "the old key and the left one went")
        #expect(renewed.pendingRenewalKeyTag == nil)
        #expect(stand.seen.count == 2)

        #expect(try await renewer.renewIfDue(fleet: fleet, now: Self.deviceEnds.addingTimeInterval(1)) == .expired)
        #expect(try await renewer.renewIfDue(fleet: CloudHubName.newFleet(), now: Self.renewalDue) == .notClaimed)
        #expect(stand.seen.count == 2)
    }

    /// **One renewal of a fleet at a time in this process** (C4-S4), whichever renewer starts it: the app's start, its
    /// traffic and a second renewer of the same fleet never make two keys for one certificate.
    @Test func oneRenewalOfAFleetRunsAtATimeInTheWholeProcess() async throws {
        let fleet = CloudHubName.newFleet(), host = "\(fleet).\(Self.domain)"
        let store = MemoryCloudStore(queued: [Self.ownerKey, Self.phoneKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        _ = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: host)
        try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january)
        let (entered, arrived) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let stand = CloudStand.open(host: host) { _ in
            arrived.yield()
            release.wait()
            return (200, String(decoding: try! JSONEncoder().encode(["cert_pem": Self.phonePem]), as: UTF8.self), [:])
        }
        let first = CloudCertRenewer(credentials: credentials, session: stand.session)
        let running = Task { try await first.renewIfDue(fleet: fleet, now: Self.renewalDue) }
        for await _ in entered { break }
        let second = CloudCertRenewer(credentials: credentials, session: stand.session)
        #expect(try await second.renewIfDue(fleet: fleet, now: Self.renewalDue) == .renewing)
        release.signal()
        #expect(try await running.value == .renewed(until: Self.deviceEnds))
        #expect(stand.seen.count == 1)
    }

    /// **One renewal of a fleet at a time on a Mac, across its processes** (N2): the app and `founderizer-cli` read
    /// one folder, and its lock file lets one of them renew. While another process holds it, a renewal makes no key,
    /// sends nothing and changes no record; once it is free, the renewal goes. Each fleet has its own lock, a file of
    /// mode 600, and a link in its place is refused.
    @Test func oneRenewalOfAFleetRunsAtATimeAcrossTheProcessesOfAMac() async throws {
        let root = Self.folder(), folder = root.appendingPathComponent("cloud", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = CloudFileCredentialStore(folder: folder)
        let credentials = CloudCredentials(store: files, registry: CloudTrustRegistry())
        let fleet = CloudHubName.newFleet(), host = "\(fleet).\(Self.domain)"
        let (key, _) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: host)
        // The fixture's key in the key's place, so that the OpenSSL certificate is its own.
        let place = folder.appendingPathComponent("\(key.tag).key")
        try Data(Self.ownerKey.rawRepresentation.base64EncodedString().utf8).write(to: place)
        chmod(place.path, 0o600)
        try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january)
        let claimed = try files.record(fleet: fleet)
        let stand = CloudStand.open(host: host) { _ in
            (200, String(decoding: try! JSONEncoder().encode(["cert_pem": Self.phonePem]), as: UTF8.self), [:])
        }
        let renewer = CloudCertRenewer(credentials: credentials, session: stand.session)

        // The other process: an open of its own of the same file, whose lock refuses this one's.
        let other = try #require(try files.holdRenewal(fleet: fleet))
        #expect(try files.holdRenewal(fleet: fleet) == nil)
        #expect(try files.holdRenewal(fleet: CloudHubName.newFleet()) != nil, "each fleet has its own lock")
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(try await renewer.renewIfDue(fleet: fleet, now: Self.renewalDue) == .renewing)
        #expect(try files.record(fleet: fleet) == claimed && stand.seen.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == kept, "no key was made")
        let lock = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("\(fleet).lock").path)
        #expect(lock[.posixPermissions] as? Int == 0o600)
        other.release()
        // Free again: the renewal goes (the answer is not of its new key, so it ends as a refusal).
        await #expect(throws: CloudFleetError.self) { try await renewer.renewIfDue(fleet: fleet, now: Self.renewalDue) }
        #expect(try files.record(fleet: fleet) == claimed && stand.seen.count == 1)
        let linked = CloudHubName.newFleet()
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("\(linked).lock"),
                                                   withDestinationURL: root.appendingPathComponent("elsewhere"))
        #expect(throws: CloudFleetError.self) { _ = try files.holdRenewal(fleet: linked) }
    }

    /// **A renewal whose place another one took swaps nothing and removes no key of the other** (N2): a process that
    /// did not take the hold named a renewal key of its own in the record while this renewal's request was on its way.
    /// The record keeps the certificate and the key in use and names the other's key still, and only this renewal's
    /// own key goes, so no record is left that names a key that is gone.
    @Test func aRenewalWhosePlaceAnotherTookChangesNothingOfTheOthers() async throws {
        let fleet = CloudHubName.newFleet(), host = "\(fleet).\(Self.domain)"
        let store = MemoryCloudStore(queued: [Self.ownerKey, Self.phoneKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (ownerKey, _) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: host)
        try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january)
        let theirs = "\(fleet).owner.00000000000000ff"
        let stand = CloudStand.open(host: host) { _ in
            _ = try! store.makeKey(tag: theirs)
            var record = try! store.record(fleet: fleet)!
            record.pendingRenewalKeyTag = theirs
            try! store.write(record)
            // A certificate of this renewal's own key: only the record says that its place was taken.
            return (200, String(decoding: try! JSONEncoder().encode(["cert_pem": Self.phonePem]), as: UTF8.self), [:])
        }
        let before = try #require(try store.record(fleet: fleet))
        let renewer = CloudCertRenewer(credentials: credentials, session: stand.session)
        let refused = await #expect(throws: CloudFleetError.self) { try await renewer.renewIfDue(fleet: fleet, now: Self.renewalDue) }
        #expect(refused?.code == .renewal && stand.seen.count == 1)
        let after = try #require(try store.record(fleet: fleet))
        #expect(after.keyTag == ownerKey.tag && after.certificateDer == before.certificateDer, "the identity in use stays")
        #expect(after.pendingRenewalKeyTag == theirs, "the other renewal's key stays named")
        #expect(Set(store.keyTags) == [ownerKey.tag, theirs], "only this renewal's own key went")
        // Its own key is never the key in use: an abandon that names that key leaves it.
        try credentials.abandonRenewal(fleet: fleet, keyTag: ownerKey.tag)
        #expect(Set(store.keyTags) == [ownerKey.tag, theirs])
    }

    /// **The traffic to a cloud hub starts the look at its certificate** (C4-S4), at most once an hour for each fleet
    /// and in a task of its own; a plain hub's traffic starts nothing.
    @Test func theHubTrafficLooksAtTheCertificateOnceAnHour() async throws {
        let renewer = CloudCertRenewer(credentials: CloudCredentials(store: MemoryCloudStore(), registry: CloudTrustRegistry()))
        let fleet = CloudHubName.newFleet(), url = URL(string: "https://\(fleet).\(Self.domain)/ui/state")!
        let look = try #require(renewer.renewIfDue(for: url, now: Self.january))
        #expect(await look.value == .notClaimed)
        #expect(renewer.renewIfDue(for: url, now: Self.january.addingTimeInterval(CloudCertRenewer.checkEvery - 1)) == nil)
        #expect(renewer.renewIfDue(for: URL(string: "https://\(fleet).\(Self.domain)./ui/x")!, now: Self.january) == nil,
                "the fully qualified name is the same fleet")
        #expect(renewer.renewIfDue(for: url, now: Self.january.addingTimeInterval(CloudCertRenewer.checkEvery)) != nil)
        #expect(renewer.renewIfDue(for: URL(string: "http://\(fleet).\(Self.domain)/ui/state")!) == nil)
        #expect(renewer.renewIfDue(for: URL(string: "http://100.84.1.2:8765/ui/state")!) == nil)
    }

    // MARK: the transport

    /// **A cloud hub's server must chain to its pinned Hub CA and no other** (Q2): its own name in the SAN, the pin as
    /// the one anchor, and a date inside its life. A system root never stands in for the pin.
    @Test func aCloudHubsServerCertificateMustChainToThePin() throws {
        let ca = Self.certificate(Self.caPem), other = Self.certificate(Self.otherCaPem)
        let pinned = try #require(CloudHostCredential(fleet: "0123456789abcdef", hubHostname: Self.serverHost,
                                                      caDer: ca.der, caSpkiSha256: ca.spkiSha256) { nil })
        let otherPin = try #require(CloudHostCredential(fleet: "0123456789abcdef", hubHostname: Self.serverHost,
                                                        caDer: other.der, caSpkiSha256: other.spkiSha256) { nil })
        let elsewhere = try #require(CloudHostCredential(fleet: "1123456789abcdef", hubHostname: "1123456789abcdef.cloud.example.com",
                                                         caDer: ca.der, caSpkiSha256: ca.spkiSha256) { nil })
        func trust(_ pem: String) -> SecTrust {
            var trust: SecTrust?
            let leaf = SecCertificateCreateWithData(nil, Self.certificate(pem).der as CFData)!
            SecTrustCreateWithCertificates(leaf, SecPolicyCreateBasicX509(), &trust)
            return trust!
        }
        #expect(CloudTrustCheck.passes(trust(Self.serverPem), host: Self.serverHost, credential: pinned, at: Self.january))
        #expect(!CloudTrustCheck.passes(trust(Self.serverPem), host: Self.serverHost, credential: otherPin, at: Self.january))
        #expect(!CloudTrustCheck.passes(trust(Self.serverPem), host: elsewhere.hubHostname, credential: elsewhere, at: Self.january))
        #expect(!CloudTrustCheck.passes(trust(Self.serverPem), host: Self.serverHost, credential: pinned,
                                        at: Date(timeIntervalSince1970: 1_833_000_000)))
        #expect(!CloudTrustCheck.passes(trust(Self.ownerPem), host: Self.serverHost, credential: pinned, at: Self.january),
                "a client certificate is no server's")
        // A pin is made only for a CA whose key is the pin, under its own fleet's name.
        #expect(CloudHostCredential(fleet: "0123456789abcdef", hubHostname: Self.serverHost, caDer: ca.der, caSpkiSha256: Self.otherCaSpki) { nil } == nil)
        #expect(CloudHostCredential(fleet: "0123456789abcdef", hubHostname: Self.serverHost, caDer: Self.certificate(Self.ownerPem).der,
                                    caSpkiSha256: Self.ownerSpki) { nil } == nil)
        #expect(CloudHostCredential(fleet: "1123456789abcdef", hubHostname: Self.serverHost, caDer: ca.der, caSpkiSha256: Self.caSpki) { nil } == nil)
    }

    /// A challenge of `method` for `host`, with the server's trust of a certificate when `trust` names one.
    static func challenge(_ host: String, _ method: String, trust pem: String? = nil) -> URLAuthenticationChallenge {
        var trust: SecTrust?
        if let pem, let leaf = SecCertificateCreateWithData(nil, certificate(pem).der as CFData) {
            SecTrustCreateWithCertificates(leaf, SecPolicyCreateBasicX509(), &trust)
        }
        return URLAuthenticationChallenge(protectionSpace: TrustSpace(host: host, method: method, trust: trust),
                                          proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                                          error: nil, sender: ChallengeSender())
    }

    /// **The challenges of a hub session** (C4-M4): a host that does not have a cloud hub's form gets the system's own
    /// handling, so a plain hub and every other site are as before. A cloud hub's name never does: one of no claimed
    /// fleet, one whose credential the store cannot read, and one that ends in two dots are cancelled; a claimed one
    /// takes only a server of its pin, and gives this device's identity. Each cancel says why, with a code of its own
    /// for a store that cannot say (N6), and a server that passes its pin clears that.
    @Test func aCloudHubsChallengesFailClosedAndOtherHostsAreAsBefore() throws {
        let ca = Self.certificate(Self.caPem)
        let unclaimed = "1123456789abcdef.cloud.example.com", unread = "2123456789abcdef.cloud.example.com"
        let bare = "3123456789abcdef.cloud.example.com", locked = "4123456789abcdef.cloud.example.com"
        let registry = CloudTrustRegistry(source: { host in
            host == unread ? .error(CloudFleetError(.keychain, "the Keychain is locked")) : .unclaimed
        }, verifyAt: Self.january)
        #expect(Self.identity(Self.ownerKey, Self.ownerPem) != nil)
        registry.register(try #require(CloudHostCredential(fleet: "0123456789abcdef", hubHostname: Self.serverHost,
                                                           caDer: ca.der, caSpkiSha256: ca.spkiSha256) {
            Self.identity(Self.ownerKey, Self.ownerPem)
        }))
        registry.register(try #require(CloudHostCredential(fleet: "3123456789abcdef", hubHostname: bare,
                                                           caDer: ca.der, caSpkiSha256: ca.spkiSha256) { nil }))
        func answer(_ host: String, _ method: String, trust: String? = nil) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            HubSessions.handleChallenge(Self.challenge(host, method, trust: trust), registry: registry)
        }
        for method in [NSURLAuthenticationMethodServerTrust, NSURLAuthenticationMethodClientCertificate] {
            #expect(answer("100.84.1.2", method).0 == .performDefaultHandling)
            #expect(answer("hub.tail1234.ts.net", method).0 == .performDefaultHandling)
            for host in [unclaimed, unread, unclaimed + "..", unclaimed.uppercased() + "."] {
                #expect(answer(host, method).0 == .cancelAuthenticationChallenge, "\(host) \(method)")
            }
        }
        #expect(registry.refusal(host: unclaimed)?.code == .clientCertificateRequired)
        // A store that cannot say is no fault of a certificate (N6): a locked Keychain is never "no certificate".
        #expect(registry.refusal(host: unread)?.code == .secureConnectionFailed)
        #expect(registry.lastRefusal(host: unread)?.contains("could not read") == true)
        // A server that is not of the pin is refused; the pin's own passes, by the hub's fully qualified name too, and
        // ends the refusal.
        #expect(answer(Self.serverHost, NSURLAuthenticationMethodServerTrust, trust: Self.ownerPem).0 == .cancelAuthenticationChallenge)
        #expect(answer(Self.serverHost, NSURLAuthenticationMethodServerTrust).0 == .cancelAuthenticationChallenge)
        #expect(registry.refusal(host: Self.serverHost)?.code == .serverCertificateUntrusted)
        let passed = answer(Self.serverHost.uppercased() + ".", NSURLAuthenticationMethodServerTrust, trust: Self.serverPem)
        #expect(passed.0 == .useCredential && passed.1 != nil)
        #expect(registry.refusal(host: Self.serverHost) == nil)
        // The client certificate is this device's identity of the fleet, and a device that holds none is cancelled.
        let client = answer(Self.serverHost, NSURLAuthenticationMethodClientCertificate)
        var given: SecCertificate?
        if let identity = client.1?.identity { SecIdentityCopyCertificate(identity, &given) }
        #expect(client.0 == .useCredential && given.map { SecCertificateCopyData($0) as Data } == Self.certificate(Self.ownerPem).der)
        #expect(answer(bare, NSURLAuthenticationMethodClientCertificate).0 == .cancelAuthenticationChallenge)
        #expect(registry.refusal(host: bare)?.code == .clientCertificateRequired)
        registry.register(try #require(CloudHostCredential(fleet: "4123456789abcdef", hubHostname: locked,
                                                           caDer: ca.der, caSpkiSha256: ca.spkiSha256) {
            throw CloudFleetError(.keychain, "the Keychain is locked")
        }))
        #expect(answer(locked, NSURLAuthenticationMethodClientCertificate).0 == .cancelAuthenticationChallenge)
        #expect(registry.refusal(host: locked)?.code == .secureConnectionFailed)
        #expect(answer(Self.serverHost, NSURLAuthenticationMethodHTTPBasic).0 == .cancelAuthenticationChallenge)
        #expect(registry.isCloudHub(URL(string: "https://\(Self.serverHost)/ui/state")) && !registry.isCloudHub(URL(string: "http://100.84.1.2:8765")))
        #expect(registry.isCloudHub(URL(string: "https://\(unclaimed)./ui/state")), "a redirect of any cloud hub's name is refused")
        // A hub session takes TLS 1.3 at least, the gate's only version.
        let session = HubSessions.session(configuration: .ephemeral, registry: registry)
        defer { session.invalidateAndCancel() }
        #expect(session.configuration.tlsMinimumSupportedProtocolVersion == .TLSv13)
        #expect(session.delegate is HubSessionDelegate)
    }

    /// **A refused pin reaches the caller as a TLS failure, never as a cancel** (C4-S1): the callers drop a cancel as
    /// the owner's own, so a server that is not the pin's would say nothing. The error has the refusal's code and its
    /// words for a log, and is not tried again; any other error, and the caller's own cancel, are as they came.
    @Test func aRefusedPinReachesTheCallerAsATLSFailureNeverAsACancel() async throws {
        let registry = CloudTrustRegistry()
        let url = URL(string: "https://\(Self.serverHost)/ui/state")!
        #expect((HubSessions.surfaced(URLError(.cancelled), url: url, registry: registry) as? URLError)?.code == .cancelled)
        _ = HubSessions.handleChallenge(Self.challenge(Self.serverHost, NSURLAuthenticationMethodServerTrust), registry: registry)
        let refused = try #require(HubSessions.surfaced(URLError(.cancelled), url: url, registry: registry) as? URLError)
        #expect(refused.code == .clientCertificateRequired)
        #expect((refused.userInfo[HubSessions.refusalKey] as? String)?.contains("claimed no fleet") == true)
        #expect(!HubReach.worthAgain(refused))
        let wrapped = await #expect(throws: URLError.self) {
            try await HubSessions.surfacing(url, registry: registry) { () async throws -> Int in throw URLError(.cancelled) }
        }
        #expect(wrapped?.code == .clientCertificateRequired)
        #expect((HubSessions.surfaced(URLError(.timedOut), url: url, registry: registry) as? URLError)?.code == .timedOut)
        let own = Task { () -> URLError.Code? in
            while !Task.isCancelled { await Task.yield() }
            return (HubSessions.surfaced(URLError(.cancelled), url: url, registry: registry) as? URLError)?.code
        }
        own.cancel()
        #expect(await own.value == .cancelled)
    }

    /// **A host is one name however it ends, and a removed fleet leaves no pin behind** (C4-S5): the registry keeps a
    /// found pin under the hub's name in lower case with no trailing dot, and `CloudCredentials.remove` takes it out,
    /// so a new claim of the same hub in the same run meets no old pin.
    @Test func aRemovedFleetLeavesNoPinInTheRegistry() throws {
        #expect(CloudHubName.normalized("Hub.Example.COM.") == "hub.example.com")
        for none in ["", ".", "hub.example.com..", "..", "a..."] { #expect(CloudHubName.normalized(none) == nil, "\(none)") }
        #expect(CloudHubName.isCloudForm(Self.serverHost + "..") && !CloudHubName.isCloudForm("hub.example.com."))
        // The registry reads the store as the shared one reads this device's (`CloudCredentials.system`).
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let registry = CloudTrustRegistry { CloudCredentials(store: store, registry: CloudTrustRegistry()).lookup(host: $0) }
        let credentials = CloudCredentials(store: store, registry: registry)
        _ = try credentials.begin(fleet: "0123456789abcdef", slot: "owner", hubHostname: Self.serverHost)
        try credentials.claim(fleet: "0123456789abcdef", ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem),
                              now: Self.january)
        #expect(registry.credential(forHost: Self.serverHost.uppercased() + ".")?.caSpkiSha256 == Self.caSpki)
        try credentials.remove(fleet: "0123456789abcdef")
        #expect(Self.kind(registry.lookup(host: Self.serverHost)) == "unclaimed", "the removal took the kept pin out")
        #expect(store.keyTags.isEmpty && store.fleets.isEmpty)
    }

    /// **No hub client is made past the hub transport** (C-M13, C4-S6, N1): every session of every target of the
    /// Mac app and of the iPhone's app and its extensions comes from `HubSessions.session`, or answers its challenges
    /// with `HubSessions.handleChallenge` on a TLS 1.3 configuration, or is named here with whom it calls; and no file
    /// takes `URLSession.shared`, in any spelling (`URLSession.shared`, `URLSession = .shared`, `session: .shared`),
    /// except the calls named here, each to a site that is no hub, by its count. `URLSession.shared` gives a cloud hub's
    /// name the system's trust, and a client that took it as its default sent the owner's key past the pin (N1).
    @Test func everyHubSessionAnswersACloudHubsChallenges() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let elsewhere: [String: String] = [
            "ProblemReport.swift": "our own site, for a report", "SharedLinksMailbox.swift": "the platform's link mailbox",
            "MacNetwork.swift": "Tailscale's download", "AppUpdateInstall.swift": "the release channel",
            "AppUpdate.swift": "the release channel", "TailscaleFleetKey.swift": "the providers' APIs",
            "PrivateNetwork.swift": "Tailscale's API", "MacInstallerLink.swift": "a Mac's installer on the local network",
            "CloudPlatformClient.swift": "the platform's Founderizer Cloud API",
            "CloudTransport.swift": "HubSessions.session itself",
            "VaultBrowser.swift": "a browser's own debugging port on 127.0.0.1",
            "BitwardenStore.swift": "Bitwarden's API",
            // The vault broker takes no FleetCore: a Mac is no worker of a cloud fleet yet (C-S11, lanes/cloud-c4-swift.md).
            "VaultHub.swift": "the vault broker's hub on the private network",
        ]
        let shared: [String: (count: Int, whom: String)] = [
            "GuideProgram.swift": (1, "downloads.claude.ai, a provider's own program"),
            "SellerModels.swift": (1, "a seller's public list of models (opencode.ai, openrouter.ai, ollama.com)"),
            "GitHubAppKey.swift": (2, "api.github.com"), "GitHubManifest.swift": (2, "api.github.com"),
        ]
        #expect(Self.sharedSessions(in: "init(session: URLSession = .shared)") == 1)
        #expect(Self.sharedSessions(in: "var s: URLSession? = .shared; let t: URLSession=.shared") == 2)
        #expect(Self.sharedSessions(in: "try await URLSession.shared.data(for: r); URLSession\n    .shared.bytes(for: r)") == 2)
        #expect(Self.sharedSessions(in: "DoorSetupClient(session: .shared).view(hub: hub)") == 1)
        #expect(Self.sharedSessions(in: "names: AgentNames = .shared, ledger: SSHKeyLedger = .shared, HubSessions.common") == 0)
        var read = 0, past: [String] = [], iPhone = 0
        let sources = try FileManager.default.contentsOfDirectory(atPath: app.appendingPathComponent("Sources").path).sorted()
        #expect(sources.count >= 14 && sources.contains("FleetVaultCore") && sources.contains("Founderizer"))
        for folder in sources.map({ "Sources/\($0)" }) + ["ios/Sources", "ios/Share", "ios/NeedActions", "ios/NeedSeal"] {
            let at = app.appendingPathComponent(folder)
            let files = (FileManager.default.enumerator(atPath: at.path)?.allObjects as? [String] ?? []).sorted()
            for file in files where file.hasSuffix(".swift") {
                read += 1
                if folder.hasPrefix("ios/") { iPhone += 1 }
                let name = (file as NSString).lastPathComponent
                let code = try String(contentsOf: at.appendingPathComponent(file), encoding: .utf8).components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
                let found = Self.sharedSessions(in: code)
                if found != (shared[name]?.count ?? 0) {
                    past.append("\(folder)/\(file) (URLSession.shared \(found) times)")
                }
                // A delegate of its own that says it forwards a hub's challenges must forward them.
                if name != "CloudTransport.swift", code.contains("HubChallengeForwarding"),
                   !code.contains("HubSessions.handleChallenge(challenge)") {
                    past.append("\(folder)/\(file) (HubChallengeForwarding)")
                }
                guard elsewhere[name] == nil else { continue }
                if code.contains("URLSession(configuration:"),
                   !(code.contains("HubSessions.handleChallenge(challenge)") && code.contains("HubSessions.harden(configuration)")) {
                    past.append("\(folder)/\(file)")
                }
            }
        }
        #expect(read > 500 && iPhone > 40)
        #expect(past.isEmpty, "these files make a hub session past HubSessions: \(past)")
    }

    /// The times that a text takes `URLSession.shared`: by its name, as the default or the value of a `URLSession`, or
    /// as the `.shared` of an argument named `session`.
    static func sharedSessions(in text: String) -> Int {
        let pattern = try! NSRegularExpression(
            pattern: #"URLSession\s*\.\s*shared\b|URLSession\s*\??\s*=\s*\.shared\b|\bsession\s*:\s*\.shared\b"#)
        return pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// **A cloud hub's request keeps its name on the wire and carries the owner's key** (C4-M3). The key of a hub on
    /// the private network goes to the number that named its file; a cloud hub's TLS is pinned to its fleet's Hub CA
    /// under its name, so its key is filed by that name with no lookup, and the request goes to that name: SNI, the
    /// pin's name check and the gate all see it. Its fully qualified name is the same hub; a name that ends in two dots
    /// gets no key, and a plain http request to such a name follows the private network's rule.
    @Test func aCloudHubsRequestKeepsItsNameAndCarriesTheOwnersKey() async throws {
        let home = Self.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let fleet = CloudHubName.newFleet(), host = "\(fleet).\(Self.domain)", key = "k" + String(repeating: "m", count: 42)
        let noLookup: @Sendable (String) -> String? = { name in
            Issue.record("a cloud hub's name was looked up: \(name)")
            return "203.0.113.7"
        }
        let hub = URL(string: "https://\(host)")!
        try OwnerMacKey.keep(key, hub: hub, home: home, lookup: noLookup)
        let file = OwnerMacKey.folder(home: home).appendingPathComponent("\(host)_443")
        #expect(OwnerMacKey.key(in: file) == key, "filed by the hub's name")
        for written in ["https://\(host)/ui/state", "https://\(host.uppercased()).:443/ui/state"] {
            let (wire, sent, _) = OwnerMacKey.signing(URLRequest(url: URL(string: written)!), home: home, lookup: noLookup)
            #expect(sent == key && wire.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)", "\(written)")
            #expect(wire.url?.absoluteString == written, "the request keeps its name: \(written)")
        }
        #expect(OwnerMacKey.signing(URLRequest(url: URL(string: "https://\(host)../ui/state")!), home: home, lookup: noLookup).key == nil)
        #expect(OwnerMacKey.signing(URLRequest(url: URL(string: "http://\(host)/ui/state")!), home: home,
                                    lookup: { _ in "100.64.0.9" }).key == nil, "a plain http name is looked up, and has no file")
        // Through the hub transport's own send: the hub's name and the key reach the hub.
        let stand = CloudStand.open(host: host) { _ in (200, #"{"db":"g1"}"#, [:]) }
        let (_, response) = try await stand.session.hubData(for: URLRequest(url: URL(string: "https://\(host)/ui/state")!),
                                                            home: home, lookup: noLookup)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(stand.seen.map(\.host) == [host] && stand.seen.map(\.authorization) == ["Bearer \(key)"])
    }

    /// **A cloud hub gets no key and no byte on a session that does not pin it** (N1): `URLSession.shared` and a
    /// session with no delegate give a cloud hub's name the system's trust, so a proxy that inspects TLS, or a holder of
    /// a public certificate for that name, would read the owner's key and could answer the door's reads. Each send of
    /// the hub transport (`hubData`, `hubBytes`, `hubRead`, `OwnerMacKey.authorized`) and the door's two clients refuse
    /// such a session before the key is read, and the stand-in, which `URLSession.shared` reaches here too, sees nothing.
    /// The door's clients take a hub session when none is given, as does a delegate of its own that forwards.
    @Test func aCloudHubGetsNoKeyAndNoByteOnASessionThatDoesNotPinIt() async throws {
        let home = Self.folder()
        defer { try? FileManager.default.removeItem(at: home) }
        let fleet = CloudHubName.newFleet(), host = "\(fleet).\(Self.domain)", hub = URL(string: "https://\(host)")!
        let noLookup: @Sendable (String) -> String? = { _ in nil }
        try OwnerMacKey.keep("k" + String(repeating: "p", count: 42), hub: hub, home: home, lookup: noLookup)
        let stand = CloudStand.open(host: host) { _ in (200, #"{"db":"g1"}"#, [:]) }
        // A send that the guard let through reaches the stand-in, never the network.
        URLProtocol.registerClass(CloudStandProtocol.self)
        defer { URLProtocol.unregisterClass(CloudStandProtocol.self) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudStandProtocol.self]
        let bare = URLSession(configuration: configuration)
        defer { bare.invalidateAndCancel() }
        let request = URLRequest(url: hub.appendingPathComponent("ui/state"))
        for session in [URLSession.shared, bare] {
            let refusals: [URLError?] = [
                await #expect(throws: URLError.self) { _ = try await session.hubData(for: request, home: home, lookup: noLookup) },
                await #expect(throws: URLError.self) { _ = try await session.hubBytes(for: request, home: home, lookup: noLookup) },
                await #expect(throws: URLError.self) { _ = try await session.hubRead(for: request, home: home, lookup: noLookup) },
                #expect(throws: URLError.self) { _ = try OwnerMacKey.authorized(request, for: session, home: home, lookup: noLookup) },
                await #expect(throws: URLError.self) { _ = try await DoorSetupClient(session: session).view(hub: hub, database: "g1") },
                await #expect(throws: URLError.self) {
                    try await ServerGrantClient(session: session).grant(hub: hub, database: "g1", client: "test", agent: "ada",
                                                                        server: "box-1", level: "read")
                },
            ]
            for refusal in refusals {
                #expect(refusal?.code == .serverCertificateUntrusted && refusal?.userInfo[HubSessions.refusalKey] != nil)
            }
        }
        #expect(stand.seen.isEmpty, "no request, so no key, reached the hub")
        #expect(HubSessions.pins(DoorSetupClient().session) && HubSessions.pins(ServerGrantClient().session))
        #expect(HubSessions.common.configuration.tlsMinimumSupportedProtocolVersion == .TLSv13)
        let forwarding = URLSession(configuration: .ephemeral, delegate: CopyDownload(file: home.appendingPathComponent("copy")),
                                    delegateQueue: nil)
        defer { forwarding.invalidateAndCancel() }
        #expect(HubSessions.pins(forwarding) && !HubSessions.pins(.shared) && !HubSessions.pins(bare))
        // A hub session sends, with the key.
        _ = try await stand.session.hubData(for: request, home: home, lookup: noLookup)
        #expect(stand.seen.map(\.authorization) == ["Bearer k" + String(repeating: "p", count: 42)])
    }

    /// **The program inside the Mac app has the Mac's own identity** (C4-M5, C-M13): `founderizer-cli`, signed with no
    /// Keychain group, reads the fleet's record, key and certificate from this user's files, which only this user can
    /// read, and makes the same TLS identity as the app. A folder that another user could change is refused, and the
    /// hub's TLS then fails closed.
    @Test func theProgramInsideTheAppSharesTheMacsIdentityInThisUsersFiles() throws {
        let root = Self.folder(), folder = root.appendingPathComponent("cloud", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fleet = "0123456789abcdef"
        let app = CloudCredentials(store: CloudFileCredentialStore(folder: folder), registry: CloudTrustRegistry())
        let (key, _) = try app.begin(fleet: fleet, slot: "owner", hubHostname: Self.serverHost)
        func mode(_ name: String) throws -> Int {
            try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.posixPermissions] as? Int ?? -1
        }
        #expect(try mode("") == 0o700 && mode("\(key.tag).key") == 0o600 && mode("\(fleet).record") == 0o600)
        // The fixture's key in the key's place, in the store's own form, so that the OpenSSL certificate is its own.
        let place = folder.appendingPathComponent("\(key.tag).key")
        try Data(Self.ownerKey.rawRepresentation.base64EncodedString().utf8).write(to: place)
        chmod(place.path, 0o600)
        try app.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january)
        #expect(try mode("\(key.tag).cert") == 0o600)

        let program = CloudCredentials(store: CloudFileCredentialStore(folder: folder), registry: CloudTrustRegistry())
        let pinned = try #require(Self.found(program.lookup(host: Self.serverHost)))
        #expect(pinned.caSpkiSha256 == Self.caSpki)
        let identity = try #require(try pinned.identity())
        var certificate: SecCertificate?, secKey: SecKey?
        #expect(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess && SecIdentityCopyPrivateKey(identity, &secKey) == errSecSuccess)
        #expect(certificate.map { SecCertificateCopyData($0) as Data } == Self.certificate(Self.ownerPem).der)
        let message = Data("the identity signs with the certificate's own key".utf8)
        let signature = try #require(secKey.flatMap { SecKeyCreateSignature($0, .ecdsaSignatureMessageX962SHA256, message as CFData, nil) })
        #expect(CloudP256.verify(signature: [UInt8](signature as Data), message: [UInt8](message), point: Self.ownerKey.publicKey.x963Representation))
        // A certificate that is not the kept one makes no identity.
        #expect(try CloudFileCredentialStore(folder: folder).identity(tag: key.tag, certificate: Self.certificate(Self.phonePem).der) == nil)

        chmod(folder.path, 0o770)
        #expect(Self.kind(program.lookup(host: Self.serverHost)) == "error", "a folder that another user can change")
        chmod(folder.path, 0o700)
        try program.remove(fleet: fleet)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? ["?"]).isEmpty)
    }

    /// **A Mac's fleet stays in the store where it started** (C4-M5): in this user's files while the program beside the
    /// app cannot read the app's Keychain group, in the Keychain where it can; every later step (a renewal's key, the
    /// claim's certificate) goes to that same store; and a Keychain that cannot say is an error, never a reason to read
    /// the files instead.
    @Test func aMacsFleetStaysInTheStoreWhereItStarted() throws {
        let keychain = MemoryCloudStore(queued: [Self.ownerKey]), files = MemoryCloudStore(queued: [Self.ownerKey])
        let inFiles = CloudCredentials(store: CloudMacStore(keychain: keychain, files: files, startsInKeychain: false),
                                       registry: CloudTrustRegistry())
        _ = try inFiles.begin(fleet: "0123456789abcdef", slot: "owner", hubHostname: Self.serverHost)
        try inFiles.claim(fleet: "0123456789abcdef", ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem),
                          now: Self.january)
        #expect(files.fleets == ["0123456789abcdef"] && keychain.fleets.isEmpty && keychain.keyTags.isEmpty)
        let shared = CloudCredentials(store: CloudMacStore(keychain: keychain, files: files, startsInKeychain: true),
                                      registry: CloudTrustRegistry())
        let other = "1123456789abcdef"
        _ = try shared.begin(fleet: other, slot: "owner", hubHostname: "\(other).\(Self.domain)")
        #expect(keychain.fleets == [other] && files.fleets == ["0123456789abcdef"])
        let (renewal, _) = try shared.renewalKey(fleet: "0123456789abcdef")
        #expect(files.keyTags.contains(renewal.tag) && !keychain.keyTags.contains(renewal.tag))
        #expect(Self.found(shared.lookup(host: Self.serverHost)) != nil)
        keychain.fail(true)
        #expect(Self.kind(shared.lookup(host: Self.serverHost)) == "error")
        // This build keeps nothing: no Keychain and no files is no fleet, and no start.
        let none = CloudMacStore(keychain: nil, files: nil, startsInKeychain: false)
        #expect(try none.record(fleet: "0123456789abcdef") == nil)
        #expect(throws: CloudFleetError.self) {
            _ = try CloudCredentials(store: none, registry: CloudTrustRegistry())
                .begin(fleet: "0123456789abcdef", slot: "owner", hubHostname: Self.serverHost)
        }
    }

    /// **The Keychain store as `securityd` takes it** (C4-S2, C4-S3, C4-S7, C4-M4): every item names the cloud group,
    /// never the app's first group (on the iPhone, the seal group of the share extension); a removal takes the key and
    /// every certificate of its tag with a delete that holds no match key, and reads its status; a certificate of
    /// another fleet with the same issuer and serial is never taken for this one; and a Keychain that cannot say makes
    /// the hub's lookup an error.
    @Test func theKeychainStoreNamesItsGroupRemovesWhatItKeepsAndComparesCertificates() throws {
        let fake = FakeKeychain()
        let store = CloudKeychainStore(usable: true, calls: fake)
        let owner = Self.certificate(Self.ownerPem).der, tag = "0123456789abcdef.owner.0011223344556677"
        try store.keepCertificate(owner, tag: tag)
        try store.keepCertificate(owner, tag: tag)
        try store.write(CloudFleetRecord(fleet: "0123456789abcdef", slot: "owner", hubHostname: Self.serverHost, keyTag: tag))
        #expect(try store.record(fleet: "0123456789abcdef")?.keyTag == tag)
        #expect(fake.groups == [CloudKeychainStore.accessGroup])
        // The same issuer and serial with other bytes: another fleet's certificate, which this one never stands for.
        var other = [UInt8](owner)
        other[other.count - 5] ^= 0x01
        let refused = #expect(throws: CloudFleetError.self) { try store.keepCertificate(Data(other), tag: "1123456789abcdef.owner.00") }
        #expect(refused?.code == .keychain)
        fake.put([kSecClass as String: kSecClassKey, kSecAttrApplicationTag as String: Data(tag.utf8),
                  kSecAttrAccessGroup as String: CloudKeychainStore.accessGroup])
        try store.forget(tag: tag)
        try store.remove(fleet: "0123456789abcdef")
        #expect(fake.count == 0, "the key, the certificate and the record left the Keychain")
        try store.forget(tag: tag)
        fake.fail(errSecInteractionNotAllowed)
        #expect(throws: CloudFleetError.self) { try store.forget(tag: tag) }
        #expect(Self.kind(CloudCredentials(store: store, registry: CloudTrustRegistry()).lookup(host: Self.serverHost)) == "error")
    }

    // MARK: the pairing of a phone

    /// The QR's text is read only in its one form, and every value in its own.
    @Test func aPairingCodeIsReadOnlyInItsOneForm() throws {
        let invitation = try CloudPairing.Invitation.make(host: Self.serverHost, caSpkiSha256: Self.caSpki)
        #expect(invitation.secret.count == 32 && invitation.box.count == 32 && invitation.fleet == "0123456789abcdef")
        #expect(try CloudPairing.Invitation(url: invitation.url) == invitation)
        let secret = CloudBytes.base64URL(invitation.secret), box = invitation.box
        let good = "founderizer://cloud-pair?box=\(box)&secret=\(secret)&host=\(Self.serverHost)&ca=\(Self.caSpki)"
        #expect(invitation.url == good)
        for bad in [
            good.replacingOccurrences(of: "founderizer://", with: "https://"),
            good.replacingOccurrences(of: "cloud-pair?", with: "cloud-pair/x?"),
            good.replacingOccurrences(of: "cloud-pair?", with: "cloud-pair:443?"),
            good + "&extra=1", good + "#x", good.replacingOccurrences(of: "&ca=\(Self.caSpki)", with: ""),
            good.replacingOccurrences(of: "&ca=", with: "&host=x&ca="),
            good.replacingOccurrences(of: box, with: box.uppercased()),
            good.replacingOccurrences(of: "box=\(box)", with: "box=\(box.dropLast(2))"),
            good.replacingOccurrences(of: secret, with: secret + "A"),
            good.replacingOccurrences(of: secret, with: CloudBytes.base64URL(Data(count: 16))),
            good.replacingOccurrences(of: Self.serverHost, with: "example.com"),
            good.replacingOccurrences(of: Self.caSpki, with: Self.caSpki.uppercased()),
            "founderizer://cloud-pair?host=\(Self.serverHost)&box=\(box)&secret=\(secret)&ca=\(Self.caSpki)",
        ] {
            #expect(throws: CloudFleetError.self, "\(bad)") { try CloudPairing.Invitation(url: bad) }
        }
    }

    /// **A phone joins from the Mac through a mailbox that cannot read it** (C-M5): the request carries the secret's
    /// HMAC, the reply is sealed to the box, the hub and the pin, and the phone ends with the pinned CA and its own
    /// certificate.
    @Test func aPhoneJoinsFromTheMacThroughASealedBox() throws {
        let invitation = try CloudPairing.Invitation.make(host: Self.serverHost, caSpkiSha256: Self.caSpki)
        let phone = SoftwareCloudDeviceKey(tag: "phone", key: Self.phoneKey)
        let request = try CloudCSR.make(key: phone, commonName: "phone")
        let slot = try CloudPairing.csrSlot(csr: request, invitation: invitation)
        #expect(CloudPlatformClient.isPairData(slot))
        let seen = try CloudPairing.openCSRSlot(slot, invitation: invitation)
        #expect(seen.spkiSha256 == Self.phoneSpki)
        let reply = CloudPairing.Reply(deviceCertificatePem: Self.phonePem, deviceKey: "device-key-of-example",
                                       hubCAPem: Self.caPem, deviceName: "phone-1")
        let sealed = try CloudPairing.sealReply(reply, for: seen, invitation: invitation, now: Self.january)
        #expect(CloudPlatformClient.isPairData(sealed) && !sealed.contains("device-key-of-example"))
        let bundle = try CloudPairing.openReply(sealed, invitation: invitation, key: phone, now: Self.january)
        #expect(bundle.fleet == "0123456789abcdef" && bundle.hubHostname == Self.serverHost)
        #expect(bundle.caSpkiSha256 == Self.caSpki && bundle.certificate == Self.certificate(Self.phonePem))
        #expect(bundle.deviceKey == "device-key-of-example" && bundle.deviceName == "phone-1")
        // The phone's claim pins what the pairing named.
        let credentials = CloudCredentials(store: MemoryCloudStore(queued: [Self.phoneKey]))
        _ = try credentials.begin(fleet: bundle.fleet, slot: "phone", hubHostname: bundle.hubHostname)
        #expect(try credentials.claim(fleet: bundle.fleet, ca: bundle.ca, certificate: bundle.certificate, now: Self.january).caSpkiSha256 == Self.caSpki)
    }

    /// Every fault of a pairing is refused: a request with another secret or of another box, a changed reply, a reply
    /// opened with another secret or another pin, a CA that is not the QR's, and a certificate for another key.
    @Test func aPairingRefusesAnotherSecretATamperedBoxAndAnotherCA() throws {
        let invitation = try CloudPairing.Invitation.make(host: Self.serverHost, caSpkiSha256: Self.caSpki)
        let stranger = try CloudPairing.Invitation(box: invitation.box, secret: CloudBytes.random(32), host: invitation.host,
                                                   caSpkiSha256: invitation.caSpkiSha256)
        let otherBox = try CloudPairing.Invitation(box: CloudBytes.hex(CloudBytes.random(16)), secret: invitation.secret,
                                                   host: invitation.host, caSpkiSha256: invitation.caSpkiSha256)
        let otherPin = try CloudPairing.Invitation(box: invitation.box, secret: invitation.secret, host: invitation.host,
                                                   caSpkiSha256: Self.otherCaSpki)
        let phone = SoftwareCloudDeviceKey(tag: "phone", key: Self.phoneKey)
        let request = try CloudCSR.make(key: phone, commonName: "phone")
        for forged in [try CloudPairing.csrSlot(csr: request, invitation: stranger), try CloudPairing.csrSlot(csr: request, invitation: otherBox)] {
            #expect(throws: CloudFleetError.self) { try CloudPairing.openCSRSlot(forged, invitation: invitation) }
        }
        // The secret keys nothing itself: an HMAC under the raw secret is no HMAC of this pairing, only one under its
        // own key from HKDF (`founderizer-cloud-pair-csr-v1`) is.
        let rawMac = HMAC<SHA256>.authenticationCode(for: Data("founderizer-cloud-pair-csr-v1|\(invitation.box)|\(request.pem)".utf8),
                                                    using: SymmetricKey(data: invitation.secret))
        let rawSlot = CloudBytes.base64URL(Data(OwnerStatement.canonical(["csr_pem": .text(request.pem),
                                                                           "mac": .text(CloudBytes.hex(rawMac))]).utf8))
        #expect(throws: CloudFleetError.self) { try CloudPairing.openCSRSlot(rawSlot, invitation: invitation) }
        let reply = CloudPairing.Reply(deviceCertificatePem: Self.phonePem, deviceKey: "device-key-of-example",
                                       hubCAPem: Self.caPem, deviceName: "phone-1")
        let sealed = try CloudPairing.sealReply(reply, for: request, invitation: invitation, now: Self.january)
        var flipped = Array(sealed)
        flipped[20] = flipped[20] == "A" ? "B" : "A"
        for (data, opener) in [(String(flipped), invitation), (sealed, stranger), (sealed, otherPin), (sealed, otherBox)] {
            #expect(throws: CloudFleetError.self) { try CloudPairing.openReply(data, invitation: opener, key: phone, now: Self.january) }
        }
        // The Mac seals nothing that the phone would refuse: another CA than the pin, a certificate for another key.
        let foreign = CloudPairing.Reply(deviceCertificatePem: Self.foreignPem, deviceKey: "k", hubCAPem: Self.otherCaPem, deviceName: "phone-1")
        let pinned = #expect(throws: CloudFleetError.self) { try CloudPairing.sealReply(foreign, for: request, invitation: invitation) }
        #expect(pinned?.code == .pinned)
        let owners = CloudPairing.Reply(deviceCertificatePem: Self.ownerPem, deviceKey: "k", hubCAPem: Self.caPem, deviceName: "phone-1")
        #expect(throws: CloudFleetError.self) { try CloudPairing.sealReply(owners, for: request, invitation: invitation, now: Self.january) }
        // A reply sealed rightly to the box but holding another CA (what a Mac in the middle would send) is refused by
        // the phone itself, by the QR's pin.
        let text = OwnerStatement.canonical(["device_cert_pem": .text(Self.foreignPem), "device_key": .text("k"),
                                             "hub_ca_pem": .text(Self.otherCaPem), "device_name": .text("phone-1")])
        let box = try AES.GCM.seal(Data(text.utf8), using: invitation.sealKey, authenticating: invitation.sealed).combined!
        let error = #expect(throws: CloudFleetError.self) {
            try CloudPairing.openReply(CloudBytes.base64URL(box), invitation: invitation, key: phone, now: Self.january)
        }
        #expect(error?.code == .pinned)
    }

    // MARK: the platform's wire

    /// **Each call is the platform's wire** (`cloud-api.ts`): its method and path, a body of exactly its keys, the
    /// owner's statement of its kind signed with the owner's key, and the answer checked before it is used.
    @Test func eachPlatformCallIsTheWireOfCloudAPI() async throws {
        let fleet = CloudHubName.newFleet(), hub = "\(fleet).\(Self.domain)", token = CloudBytes.base64URL(Data(repeating: 7, count: 32))
        // The hub's own join code: 12 symbols (C4-M1), as `hub.py` makes it.
        let join = "ABCD2345WXYZ"
        let pay = "https://checkout.stripe.com/c/pay/cs_test_a1B2c3D4#fidkdWxOYHwnPyd1blpxYHZxWjA0"
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { seen in
            switch (seen.method, seen.path) {
            case ("POST", "/api/cloud/fleets"):
                return (201, #"{"fleet_id":"\#(fleet)","hub_hostname":"\#(hub)","status_token":"\#(token)","state":"awaiting_payment","checkout_url":"\#(pay)"}"#, [:])
            case ("POST", "/api/cloud/fleets/\(fleet)/servers"):
                return (202, #"{"fleet_id":"\#(fleet)","machine":"worker-1","private_ip":"10.77.0.10","state":"queued"}"#, [:])
            case ("DELETE", "/api/cloud/fleets/\(fleet)/servers/worker-1"):
                return (202, #"{"fleet_id":"\#(fleet)","machine":"worker-1","state":"removing"}"#, [:])
            case ("POST", "/api/cloud/fleets/\(fleet)/export"):
                return (200, #"{"fleet_id":"\#(fleet)","state":"export_requested","export_requested_at":"2027-01-01T00:00:00.000Z"}"#, [:])
            case ("POST", "/api/cloud/fleets/\(fleet)/delete"):
                return (202, #"{"fleet_id":"\#(fleet)","state":"deleting"}"#, [:])
            default:
                return (404, #"{"error":"unknown","says":"No."}"#, [:])
            }
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        let owner = SoftwareOwnerKey()
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (_, csr) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: hub)
        let ownerBearer = OwnerMacKey.digest("owner-bearer-key-of-example")

        let made = try await client.createFleet(fleet: fleet, region: "fsn1", size: "cx23", csr: csr, ownerKeySha256: ownerBearer,
                                                ownerKey: owner, credentials: credentials, at: 1_797_000_000)
        #expect(made == .init(fleet: fleet, hubHostname: hub, statusToken: token, state: "awaiting_payment",
                              checkoutURL: URL(string: pay), repeated: false))
        #expect(try store.record(fleet: fleet)?.statusToken == token, "the status token is kept before the create ends")
        #expect(try store.record(fleet: fleet)?.pendingCreate == stand.seen.first?.raw, "the create as it went, kept")
        let create = try #require(stand.seen.first?.body)
        #expect(Set(create.keys) == ["statement", "signature", "owner_p256_pub", "csr_pem"])
        #expect(try CloudPlatformClient.encoded(create) == stand.seen.first?.raw, "with no workers, the create of before")
        #expect(create["owner_p256_pub"] == owner.publicKey && create["csr_pem"] == csr.pem)
        let said = try CloudStatement.read(.create, text: create["statement"] ?? "")
        #expect(said.fields["csr_sha256"] == .text(Self.ownerSpki) && said.fields["owner_key_sha256"] == .text(ownerBearer))
        #expect(said.fields["fleet"] == .text(fleet) && said.fields["at"] == .number(1_797_000_000))
        #expect(CloudStatement.ownerSigned(statement: said.text, signature: create["signature"] ?? "", ownerKey: owner.publicKey))

        let added = try await client.addServer(fleet: fleet, machine: "worker-1", size: "cx33", region: "fsn1",
                                               privateIP: "10.77.0.10", joinCode: join, ownerKey: owner)
        #expect(added.machine == "worker-1" && added.state == "queued")
        let removed = try await client.removeServer(fleet: fleet, machine: "worker-1", ownerKey: owner)
        #expect(removed.state == "removing")
        let export = try await client.requestExport(fleet: fleet, ownerKey: owner)
        #expect(export.exportRequestedAt == "2027-01-01T00:00:00.000Z")
        let deleted = try await client.requestDelete(fleet: fleet, exportBundleSha256: String(repeating: "cd", count: 32), ownerKey: owner)
        #expect(deleted.state == "deleting")

        let steps = stand.seen.dropFirst()
        let kinds: [CloudStatement.Kind] = [.serverAdd, .serverRemove, .export, .delete]
        #expect(steps.map(\.method) == ["POST", "DELETE", "POST", "POST"])
        #expect(steps.map { Set(($0.body ?? [:]).keys) } == [["statement", "signature", "join_code"], ["statement", "signature"],
                                                            ["statement", "signature"], ["statement", "signature"]])
        var last = 0
        for (step, kind) in zip(steps, kinds) {
            let statement = try CloudStatement.read(kind, text: step.body?["statement"] ?? "")
            #expect(CloudStatement.ownerSigned(statement: statement.text, signature: step.body?["signature"] ?? "", ownerKey: owner.publicKey))
            guard case .number(let at) = statement.fields["at"] else { Issue.record("no at"); continue }
            #expect(at > last, "each step is newer than the one before it")
            last = at
        }
        #expect(steps.first?.body?["join_code"] == join)
        await #expect(throws: CloudFleetError.self) {
            try await client.removeServer(fleet: fleet, machine: "hub", ownerKey: owner)
        }
        #expect(stand.seen.count == 5, "nothing is sent for the hub")
        // A join code as the hub shows it, and as the platform reads it: 12 to 128 URL-safe characters.
        for code in ["ABCD-2345-WXYZ", "abcd_2345_wxyz", String(repeating: "a", count: 128)] {
            #expect(CloudPlatformClient.isJoinCode(code), "\(code)")
        }
        for code in ["ABCD2345WXY", String(repeating: "a", count: 129), "ABCD2345WXY=", "ABCD 2345 WXYZ", "ABCD/2345+WXYZ"] {
            #expect(!CloudPlatformClient.isJoinCode(code), "\(code)")
        }
    }

    /// **A create whose answer was lost goes again byte for byte** (C4-M2): the platform answers `repeat` with a new
    /// status token only to the same statement and signature, and a new signing makes new ones (`at` from the clock,
    /// ECDSA's own chance), which it would refuse as `409 exists`. So the second create sends the kept bytes, whatever
    /// the call says, keeps the token, and gets the same page to pay on; once the payment moved the fleet on, the same
    /// bytes read it with no page; and the claim drops the kept create. A refusal in the platform's own form that no
    /// send of those bytes can pass (a hub above the platform's memory limit of a fleet, `403 limit`; a checkout that
    /// ended unpaid, `410 payment_expired`) drops it at once, and the next create is signed anew, with the size of its
    /// own call; a `409` (a fleet of this id is there) keeps it, because only those bytes can still get the `repeat`;
    /// and so does a page of a proxy or a firewall with the same status, which never read the create (N4).
    @Test func aCreateWhoseAnswerWasLostGoesAgainByteForByte() async throws {
        let fleet = CloudHubName.newFleet(), hub = "\(fleet).\(Self.domain)", token = CloudBytes.base64URL(Data(repeating: 5, count: 32))
        let pay = "https://checkout.stripe.com/c/pay/cs_test_e5F6g7H8"
        let taken = CloudValue<Data?>(nil), state = CloudValue(#""state":"awaiting_payment","checkout_url":"\#(pay)""#)
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { seen in
            let created = #"{"fleet_id":"\#(fleet)","hub_hostname":"\#(hub)","status_token":"\#(token)",\#(state.value)"#
            guard let first = taken.value else {
                taken.set(seen.raw)
                return (0, "", [:])
            }
            return seen.raw == first ? (200, created + #","repeat":true}"#, [:])
                : (409, #"{"error":"exists","says":"A fleet with this id exists. Make a new fleet id."}"#, [:])
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        let owner = SoftwareOwnerKey()
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (_, csr) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: hub)
        func create(_ at: Int) async throws -> CloudPlatformClient.Created {
            try await client.createFleet(fleet: fleet, region: "fsn1", size: "cx23", csr: csr, ownerKeySha256: Self.ownerSpki,
                                         ownerKey: owner, credentials: credentials, at: at)
        }
        await #expect(throws: URLError.self) { try await create(1_797_000_000) }
        #expect(try store.record(fleet: fleet)?.pendingCreate == stand.seen.first?.raw && stand.seen.first?.raw != nil)
        #expect(try store.record(fleet: fleet)?.statusToken == nil)
        let again = try await create(1_797_000_100)
        #expect(again.repeated && again.statusToken == token && again.checkoutURL == URL(string: pay))
        #expect(stand.seen.count == 2 && stand.seen[1].raw == stand.seen[0].raw, "the same bytes, not a new signing")
        #expect(try store.record(fleet: fleet)?.statusToken == token)
        // The payment is in: the webhook moved the fleet on, and the same bytes read it, with no page to pay on.
        for moved in ["provisioning", "active"] {
            state.set(#""state":"\#(moved)","checkout_url":null"#)
            let paid = try await create(1_797_000_200)
            #expect(paid.repeated && paid.state == moved && paid.checkoutURL == nil)
        }
        #expect(stand.seen.count == 4 && stand.seen.allSatisfy { $0.raw == stand.seen[0].raw })
        try credentials.claim(fleet: fleet, ca: Self.certificate(Self.caPem), certificate: Self.certificate(Self.ownerPem), now: Self.january)
        #expect(try store.record(fleet: fleet)?.pendingCreate == nil)

        // Refusals of the platform that no send of the same bytes can pass (the hub's memory is above its limit of a
        // fleet; its checkout ended with no payment): the kept create goes, and a new one is signed for the next call,
        // so a smaller size is the one that goes.
        let other = CloudHubName.newFleet(), otherHub = "\(other).\(Self.domain)"
        let dead = CloudValue((403, #"{"error":"limit","says":"The hub's memory is above the platform's limit of a fleet."}"#))
        let refusing = CloudStand.open(host: "q\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { _ in
            (dead.value.0, dead.value.1, [:])
        }
        let refused = try CloudPlatformClient(hubDomain: Self.domain, base: refusing.base, session: refusing.session)
        let store2 = MemoryCloudStore()
        let credentials2 = CloudCredentials(store: store2, registry: CloudTrustRegistry())
        let (_, csr2) = try credentials2.begin(fleet: other, slot: "owner", hubHostname: otherHub)
        for (size, code) in [("cx53", "limit"), ("cx23", "payment_expired")] {
            if code == "payment_expired" {
                dead.set((410, #"{"error":"payment_expired","says":"That checkout expired before payment completed. Start a new one."}"#))
            }
            let refusal = await #expect(throws: CloudPlatformClient.Refusal.self) {
                try await refused.createFleet(fleet: other, region: "fsn1", size: size, csr: csr2, ownerKeySha256: Self.ownerSpki,
                                              ownerKey: owner, credentials: credentials2)
            }
            #expect(refusal?.code == code)
            #expect(try store2.record(fleet: other)?.pendingCreate == nil)
            let sent = try CloudStatement.read(.create, text: refusing.seen.last?.body?["statement"] ?? "")
            #expect(sent.fields["size"] == .text(size), "a new signing, with this call's size")
        }
        #expect(refusing.seen.count == 2 && refusing.seen[0].raw != refusing.seen[1].raw)
        // A 409: the platform holds a fleet of this id, and only the kept bytes can still get its `repeat`.
        let third = CloudHubName.newFleet()
        let existing = CloudStand.open(host: "r\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { _ in
            (409, #"{"error":"exists","says":"A fleet with this id exists. Make a new fleet id."}"#, [:])
        }
        let exists = try CloudPlatformClient(hubDomain: Self.domain, base: existing.base, session: existing.session)
        let store3 = MemoryCloudStore()
        let credentials3 = CloudCredentials(store: store3, registry: CloudTrustRegistry())
        let (_, csr3) = try credentials3.begin(fleet: third, slot: "owner", hubHostname: "\(third).\(Self.domain)")
        await #expect(throws: CloudPlatformClient.Refusal.self) {
            try await exists.createFleet(fleet: third, region: "fsn1", size: "cx23", csr: csr3, ownerKeySha256: Self.ownerSpki,
                                         ownerKey: owner, credentials: credentials3)
        }
        #expect(try store3.record(fleet: third)?.pendingCreate == existing.seen.first?.raw && existing.seen.first?.raw != nil)
        // A 403 that is no refusal of the platform: a proxy's page. The kept bytes stay and go again.
        let fourth = CloudHubName.newFleet()
        let proxy = CloudStand.open(host: "s\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { _ in
            (403, "<html><body><h1>403 Forbidden</h1></body></html>", ["Content-Type": "text/html"])
        }
        let proxied = try CloudPlatformClient(hubDomain: Self.domain, base: proxy.base, session: proxy.session)
        let store4 = MemoryCloudStore()
        let credentials4 = CloudCredentials(store: store4, registry: CloudTrustRegistry())
        let (_, csr4) = try credentials4.begin(fleet: fourth, slot: "owner", hubHostname: "\(fourth).\(Self.domain)")
        for _ in 0..<2 {
            let refusal = await #expect(throws: CloudPlatformClient.Refusal.self) {
                try await proxied.createFleet(fleet: fourth, region: "fsn1", size: "cx23", csr: csr4, ownerKeySha256: Self.ownerSpki,
                                              ownerKey: owner, credentials: credentials4)
            }
            #expect(refusal?.status == 403 && refusal?.code == "")
            #expect(try store4.record(fleet: fourth)?.pendingCreate == proxy.seen.first?.raw && proxy.seen.first?.raw != nil)
        }
        #expect(proxy.seen.count == 2 && proxy.seen[1].raw == proxy.seen[0].raw, "the same bytes again")
        // A create names one key's request, and only the key of the fleet's start: another key's is never sent.
        let wrongKey = await #expect(throws: CloudFleetError.self) {
            try await refused.createFleet(fleet: other, region: "fsn1", size: "cx23", csr: csr, ownerKeySha256: Self.ownerSpki,
                                          ownerKey: owner, credentials: credentials2)
        }
        #expect(wrongKey?.code == .csr && refusing.seen.count == 2)
    }

    /// **The page to pay on is Stripe's hosted Checkout, and no other** (the owner's decision of 6 December 2026: a new
    /// fleet goes straight to Stripe's Checkout, with no invite). The app opens that page for the owner, so a create's
    /// answer that names another page (another scheme, host, port or user, a look-alike or `xn--` name, a backslash, no
    /// path) is refused in any state, as is one that waits for a payment with no page, one in a state that is not a
    /// create's, and one that has moved on but still names a page; nothing of a refused answer is kept, and the next
    /// call sends the same bytes.
    @Test func thePageToPayOnIsStripesCheckoutAndNoOther() async throws {
        let fleet = CloudHubName.newFleet(), hub = "\(fleet).\(Self.domain)", token = CloudBytes.base64URL(Data(repeating: 3, count: 32))
        let said = CloudValue("")
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { _ in
            (201, #"{"fleet_id":"\#(fleet)","hub_hostname":"\#(hub)","status_token":"\#(token)",\#(said.value)}"#, [:])
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        let owner = SoftwareOwnerKey()
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (_, csr) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: hub)
        func create() async throws -> CloudPlatformClient.Created {
            try await client.createFleet(fleet: fleet, region: "fsn1", size: "cx23", csr: csr, ownerKeySha256: Self.ownerSpki,
                                         ownerKey: owner, credentials: credentials, at: 1_797_000_000)
        }
        let path = "/c/pay/cs_test_a1B2c3D4"
        var wrong = ["http://checkout.stripe.com\(path)", "https://evil.example.com\(path)", "javascript:alert(1)//checkout.stripe.com",
                     "https://checkout.stripe.com@evil.example.com\(path)", "https://pay@checkout.stripe.com\(path)",
                     "https://checkout.stripe.com.evil.example.com\(path)", "https://checkout.stripe.com%2Eevil.example.com\(path)",
                     "https://checkout.stripe.com:8443\(path)", "https://checkout.stripe.com/", "https://checkout.stripe.com",
                     "https://evil.example.com/?next=https://checkout.stripe.com\(path)", path, "",
                     "https://checkout.xn--stripe-.com\(path)", "https://xn--checkout-.stripe.com\(path)",
                     // A backslash, escaped once for JSON: a browser reads it as a slash.
                     #"https://evil.example.com\\@checkout.stripe.com\#(path)"#,
                     #"https://checkout.stripe.com\\@evil.example.com\#(path)"#]
            .map { #""state":"awaiting_payment","checkout_url":"\#($0)""# }
        // A create's states are C3's three, and only `awaiting_payment` has a page to pay on.
        wrong += [#""state":"awaiting_payment""#, #""state":"awaiting_payment","checkout_url":null"#,
                  #""state":"provisioning","checkout_url":"https://evil.example.com\#(path)""#,
                  #""state":"provisioning","checkout_url":"https://checkout.stripe.com\#(path)""#,
                  #""state":"active","checkout_url":"https://checkout.stripe.com\#(path)""#,
                  #""state":"payment_expired","checkout_url":null"#, #""state":"queued","checkout_url":null"#,
                  #""state":"","checkout_url":null"#]
        for answer in wrong {
            said.set(answer)
            let refused = await #expect(throws: CloudFleetError.self, "\(answer)") { try await create() }
            #expect(refused?.code == .platform)
            #expect(try store.record(fleet: fleet)?.statusToken == nil, "nothing of a refused answer is kept")
        }
        for page in ["https://checkout.stripe.com\(path)#fidkdWxOYHwnPyd1blpxYHZxWjA0", "https://CHECKOUT.STRIPE.COM\(path)"] {
            said.set(#""state":"awaiting_payment","checkout_url":"\#(page)""#)
            let made = try await create()
            #expect(made.state == "awaiting_payment" && made.checkoutURL == URL(string: page))
            #expect(try store.record(fleet: fleet)?.statusToken == token)
        }
        #expect(stand.seen.count == wrong.count + 2 && stand.seen.allSatisfy { $0.raw == stand.seen[0].raw })
    }

    /// **A create carries the owner's planned workers, and keeps them with its bytes** (the owner's yes of 6 December
    /// 2026: one Checkout for the hub and its workers): `workers` is a list of sizes beside the four keys, in the order
    /// that he chose, and only when he planned one; a size out of its form is refused before anything is signed, kept or
    /// sent; a later call sends the kept bytes, whatever workers it names; and a kept create holds the four texts and,
    /// at most, `workers` as a list of one size or more. The adds of those workers go one after the other, and one that
    /// meets another change of the fleet (`409 busy`) goes again after its wait; no other refusal is that one.
    @Test func aCreateCarriesItsPlannedWorkersAndKeepsThem() async throws {
        let fleet = CloudHubName.newFleet(), hub = "\(fleet).\(Self.domain)", token = CloudBytes.base64URL(Data(repeating: 4, count: 32))
        let pay = "https://checkout.stripe.com/c/pay/cs_test_w1X2y3Z4"
        let lost = CloudValue(true)
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { seen in
            guard seen.path == "/api/cloud/fleets" else {
                return (409, #"{"error":"busy","says":"Another change of this fleet runs now. Send again in a minute."}"#,
                        ["Retry-After": "30"])
            }
            return lost.value ? (0, "", [:])
                : (200, #"{"fleet_id":"\#(fleet)","hub_hostname":"\#(hub)","status_token":"\#(token)","state":"awaiting_payment","checkout_url":"\#(pay)","repeat":true}"#, [:])
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        let owner = SoftwareOwnerKey()
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (_, csr) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: hub)
        func create(_ workers: [String]) async throws -> CloudPlatformClient.Created {
            try await client.createFleet(fleet: fleet, region: CloudPlatformClient.defaultRegion, size: "cx23", workers: workers,
                                         csr: csr, ownerKeySha256: Self.ownerSpki, ownerKey: owner, credentials: credentials)
        }
        for wrong in [[""], ["CX23"], ["bad size"], ["cx33", "c"]] {
            let refused = await #expect(throws: CloudFleetError.self, "\(wrong)") { try await create(wrong) }
            #expect(refused?.code == .platform)
        }
        #expect(try store.record(fleet: fleet)?.pendingCreate == nil, "nothing signed or kept")
        #expect(stand.seen.isEmpty, "nothing sent")

        await #expect(throws: URLError.self) { try await create(["cx43", "cx33"]) }
        let first = try #require(stand.seen.first?.raw)
        #expect(try store.record(fleet: fleet)?.pendingCreate == first)
        let sent = try #require(JSONSerialization.jsonObject(with: first) as? [String: Any])
        #expect(Set(sent.keys) == ["statement", "signature", "owner_p256_pub", "csr_pem", "workers"])
        #expect(sent["workers"] as? [String] == ["cx43", "cx33"], "his workers, in his order")
        let said = try CloudStatement.read(.create, text: sent["statement"] as? String ?? "")
        #expect(said.fields["region"] == .text("fsn1") && said.fields["size"] == .text("cx23"))
        lost.set(false)
        let again = try await create([])
        #expect(again.repeated && again.checkoutURL == URL(string: pay))
        #expect(stand.seen.count == 2 && stand.seen[1].raw == first, "the kept bytes and their workers, whatever this call names")

        // A kept create: the four texts, and `workers` only as a list of one size or more.
        let four = sent.filter { $0.key != "workers" }
        func takes(_ body: [String: Any]) -> Bool {
            guard let data = try? JSONSerialization.data(withJSONObject: body) else { return false }
            return (try? CloudPlatformClient.checkCreate(data, fleet: fleet, csrSha256: csr.spkiSha256)) != nil
        }
        #expect(takes(four) && takes(sent) && takes(four.merging(["workers": ["cx23"]]) { $1 }))
        for wrong in ["cx23", 123, [String](), ["cx23", ""], ["CX23"], ["cx23", 7] as [Any], NSNull()] as [Any] {
            #expect(!takes(four.merging(["workers": wrong]) { $1 }), "\(wrong)")
        }
        #expect(!takes(sent.merging(["region": "fsn1"]) { $1 }), "no sixth key")
        #expect(!takes(sent.filter { $0.key != "csr_pem" }), "no key missing")

        let busy = await #expect(throws: CloudPlatformClient.Refusal.self) {
            try await client.addServer(fleet: fleet, machine: "worker-1", size: "cx43", region: CloudPlatformClient.defaultRegion,
                                       privateIP: "10.77.0.10", joinCode: "ABCD2345WXYZ", ownerKey: owner)
        }
        #expect(busy?.isBusy == true && busy?.retryAfter == 30)
        for (status, code) in [(409, "exists"), (409, ""), (429, "busy"), (503, "busy")] {
            #expect(!CloudPlatformClient.Refusal(status: status, code: code, says: "", retryAfter: 30).isBusy, "\(status) \(code)")
        }
    }

    /// **A plan of memory takes the smallest size that holds it** (the owner's tiers and prices of 6 December 2026): a
    /// hub of 2 GB is a cx23 at EUR 15 a month, and a plan above the largest size takes the largest; of two sizes with
    /// the same memory, the cheaper one; and with no size, none.
    @Test func aPlanOfMemoryTakesTheSmallestSizeThatHoldsIt() {
        let taken = [2, 4, 8, 16, 32, 64].map { CloudPlatformClient.Size.forTierGB($0) }
        #expect(taken.map { $0?.size } == ["cx23", "cx23", "cx33", "cx43", "cx53", "cx53"])
        #expect(taken.map { $0?.monthlyEUR } == [15, 15, 25, 45, 85, 85])
        let sizes = [CloudPlatformClient.Size(size: "cx99", vcpu: 4, ramGB: 8, monthlyCents: 3000),
                     CloudPlatformClient.Size(size: "cx33", vcpu: 4, ramGB: 8, monthlyCents: 2500),
                     CloudPlatformClient.Size(size: "cx23", vcpu: 2, ramGB: 4, monthlyCents: 1500)]
        #expect(CloudPlatformClient.Size.forTierGB(6, in: sizes)?.size == "cx33")
        #expect(CloudPlatformClient.Size.forTierGB(2, in: sizes)?.size == "cx23", "in any order")
        #expect(CloudPlatformClient.Size.forTierGB(8, in: []) == nil)
    }

    /// **The catalog is read only in its form** (`GET /api/cloud/catalog`): each region and size is one that a create
    /// can name, once, each region's label and zone can be shown, and each size has its processors, its memory and its
    /// price a month; a platform that takes creates sells at least one region and one size. Anything else is refused,
    /// never shown as a price to choose.
    @Test func theCatalogIsReadOnlyInItsForm() async throws {
        let said = CloudValue("")
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { seen in
            seen.method == "GET" && seen.path == "/api/cloud/catalog" && seen.raw == nil ? (200, said.value, [:])
                : (404, #"{"error":"unknown","says":"No."}"#, [:])
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        func region(_ id: String = "fsn1", label: String = "Falkenstein, Germany", zone: String = "eu-central") -> String {
            #"{"id":"\#(id)","label":"\#(label)","zone":"\#(zone)"}"#
        }
        let fsn1 = region()
        func size(_ name: String = "cx23", vcpu: Int = 2, ram: Int = 4, cents: Int = 1500) -> String {
            #"{"size":"\#(name)","vcpu":\#(vcpu),"ram_gb":\#(ram),"monthly_cents":\#(cents)}"#
        }
        let cx23 = size(), cx33 = size("cx33", vcpu: 4, ram: 8, cents: 2500)
        func catalog(_ available: Bool = true, currency: String = "eur", regions: [String]? = nil, sizes: [String]? = nil) -> String {
            #"{"available":\#(available),"currency":"\#(currency)","regions":[\#((regions ?? [fsn1]).joined(separator: ","))],"#
                + #""sizes":[\#((sizes ?? [cx23, cx33]).joined(separator: ","))]}"#
        }
        said.set(catalog())
        let sold = CloudPlatformClient.Catalog(
            available: true, currency: "eur",
            regions: [CloudPlatformClient.Region(id: "fsn1", label: "Falkenstein, Germany", zone: "eu-central")],
            sizes: [CloudPlatformClient.Size(size: "cx23", vcpu: 2, ramGB: 4, monthlyCents: 1500),
                    CloudPlatformClient.Size(size: "cx33", vcpu: 4, ramGB: 8, monthlyCents: 2500)])
        #expect(try await client.catalog() == sold)
        said.set(catalog(false, regions: [], sizes: []))
        #expect(try await client.catalog().available == false, "a platform that takes no create may sell nothing yet")
        // C3's own answer while it takes no create: `available: false`, with all its regions and sizes.
        said.set(catalog(false, regions: [fsn1, region("nbg1", label: "Nuremberg, Germany"), region("hel1", label: "Helsinki, Finland")],
                         sizes: [cx23, cx33, size("cx43", vcpu: 8, ram: 16, cents: 4500), size("cx53", vcpu: 16, ram: 32, cents: 8500)]))
        let closed = try await client.catalog()
        #expect(!closed.available && closed.regions.map(\.id) == ["fsn1", "nbg1", "hel1"]
                && closed.sizes.map(\.size) == ["cx23", "cx33", "cx43", "cx53"])
        #expect(closed.sizes == CloudPlatformClient.Size.defaultTiers, "the app's tiers are the platform's sizes and prices")
        let wrong = [catalog(regions: []), catalog(sizes: []), catalog(sizes: [size(vcpu: 0)]), catalog(sizes: [size(ram: 0)]),
                     catalog(sizes: [size(cents: 0)]), catalog(sizes: [size(cents: -1500)]), catalog(false, sizes: [size(vcpu: 0)]),
                     catalog(sizes: [cx23, cx23]), catalog(sizes: [size("CX23")]), catalog(sizes: [size("cx 23")]),
                     catalog(regions: [fsn1, fsn1]), catalog(regions: [region("FSN1")]),
                     catalog(currency: "EUR"), catalog(currency: "euro"), catalog(currency: ""),
                     catalog(sizes: [#"{"size":"cx23","vcpu":2,"ram_gb":4}"#]),
                     // A label or a zone that the app cannot show: empty, longer than 80, or with a control character.
                     catalog(regions: [region(label: "")]), catalog(regions: [region(zone: "")]),
                     catalog(regions: [region(label: String(repeating: "a", count: 81))]),
                     catalog(regions: [region(label: #"Falkenstein,\nGermany"#)]), catalog(regions: [region(zone: #"eu\tcentral"#)])]
        for answer in wrong {
            said.set(answer)
            await #expect(throws: CloudFleetError.self, "\(answer)") { try await client.catalog() }
        }
        #expect(stand.seen.count == wrong.count + 3)
    }

    /// **Two creates at once take one kept body** (N4): the second waits for the first one's write and gives the same
    /// bytes, so no create goes out that the record does not hold, and no write puts back what another one changed.
    @Test func twoCreatesAtOnceTakeOneKeptBody() async throws {
        let fleet = CloudHubName.newFleet()
        let store = MemoryCloudStore(queued: [Self.ownerKey])
        let credentials = CloudCredentials(store: store, registry: CloudTrustRegistry())
        let (_, csr) = try credentials.begin(fleet: fleet, slot: "owner", hubHostname: "\(fleet).\(Self.domain)")
        let (entered, arrived) = AsyncStream<Void>.makeStream()
        let release = DispatchSemaphore(value: 0), made = CloudValue(0)
        let first = Task.detached {
            try credentials.createBody(fleet: fleet, csrSha256: csr.spkiSha256) {
                arrived.yield()
                // The second create's own signing ends this wait; with the steps one at a time, it never comes.
                _ = release.wait(timeout: .now() + 0.5)
                made.set(made.value + 1)
                return Data("first".utf8)
            }
        }
        for await _ in entered { break }
        let second = Task.detached {
            try credentials.createBody(fleet: fleet, csrSha256: csr.spkiSha256) {
                release.signal()
                made.set(made.value + 1)
                return Data("second".utf8)
            }
        }
        let (one, two) = (try await first.value, try await second.value)
        #expect(one == Data("first".utf8) && two == one && made.value == 1)
        #expect(try store.record(fleet: fleet)?.pendingCreate == one)
    }

    /// **The status read gives a bootstrap only once it is checked** (Q1): the hub's name is the one that the fleet
    /// id makes, and the owner's certificate chains to the Hub CA and holds the key of our request. A refusal comes
    /// back with its code and its wait.
    @Test func theStatusGivesABootstrapOnlyWhenItChainsToOurKey() async throws {
        let fleet = CloudHubName.newFleet(), hub = "\(fleet).\(Self.domain)", token = CloudBytes.base64URL(Data(repeating: 9, count: 32))
        let boot = CloudValue((Self.caPem, Self.ownerPem, hub)), unpaid = CloudValue<String?>(nil)
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { seen in
            if seen.path == "/api/cloud/fleets/\(fleet)/status" {
                #expect(seen.authorization == "Bearer \(token)" && seen.method == "GET")
                if let state = unpaid.value {
                    return (200, #"{"fleet_id":"\#(fleet)","hub_hostname":"\#(hub)","state":"\#(state)","private_cidr":"10.77.0.0/24","#
                                 + #""hub_private_ip":"10.77.0.2","servers":[],"bootstrap":null}"#, [:])
                }
                let (ca, owner, host) = boot.value
                let body = try! JSONSerialization.data(withJSONObject: [
                    "fleet_id": fleet, "hub_hostname": host, "state": "active", "private_cidr": "10.77.0.0/24",
                    "hub_private_ip": "10.77.0.2",
                    "servers": [["machine": "hub", "role": "hub", "size": "cx23", "region": "fsn1", "private_ip": "10.77.0.2", "state": "running"]],
                    "bootstrap": ["ready": true, "hub_ca_pem": ca, "owner_cert_pem": owner]])
                return (200, String(decoding: body, as: UTF8.self), [:])
            }
            return (429, #"{"error":"too_many","says":"Too many calls. Wait and send again."}"#, ["Retry-After": "30"])
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        // Before the payment (and after a checkout that ended unpaid), the same token reads a fleet with no server yet.
        for state in ["awaiting_payment", "payment_expired"] {
            unpaid.set(state)
            let before = try await client.fleetStatus(fleetId: fleet, statusToken: token, csrSha256: Self.ownerSpki, now: Self.january)
            #expect(before.state == state && before.servers.isEmpty && before.bootstrap == nil)
        }
        unpaid.set(nil)
        let status = try await client.fleetStatus(fleetId: fleet, statusToken: token, csrSha256: Self.ownerSpki, now: Self.january)
        #expect(status.hubHostname == hub && status.state == "active" && status.servers.map(\.privateIP) == ["10.77.0.2"])
        #expect(status.bootstrap?.ca.spkiSha256 == Self.caSpki && status.bootstrap?.owner == Self.certificate(Self.ownerPem))
        await #expect(throws: CloudFleetError.self) {
            try await client.fleetStatus(fleetId: fleet, statusToken: token, csrSha256: Self.phoneSpki, now: Self.january)
        }
        for wrong in [(Self.otherCaPem, Self.ownerPem, hub), (Self.caPem, Self.foreignPem, hub), (Self.caPem, Self.ownerPem, "\(fleet).example.com")] {
            boot.set(wrong)
            await #expect(throws: CloudFleetError.self) {
                try await client.fleetStatus(fleetId: fleet, statusToken: token, csrSha256: Self.ownerSpki, now: Self.january)
            }
        }
        let refusal = await #expect(throws: CloudPlatformClient.Refusal.self) { try await client.getPairBox(boxId: String(repeating: "a", count: 32)) }
        #expect(refusal == CloudPlatformClient.Refusal(status: 429, code: "too_many", says: "Too many calls. Wait and send again.",
                                                       retryAfter: 30))
        #expect(throws: CloudFleetError.self) { try CloudPlatformClient(hubDomain: "Cloud.Example.com", base: stand.base) }
        #expect(throws: CloudFleetError.self) { try CloudPlatformClient(hubDomain: Self.domain, base: URL(string: "http://platform.example.com")!) }
    }

    /// The pairing mailbox: a slot is written once with exactly `slot` and `data`, and a read gives both slots.
    @Test func thePairingMailboxIsTheWireOfCloudAPI() async throws {
        let box = CloudBytes.hex(CloudBytes.random(16))
        let stand = CloudStand.open(host: "p\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).example.com") { seen in
            switch (seen.method, seen.path) {
            case ("POST", "/api/cloud/pair/\(box)"): return (201, #"{"ok":true,"expires_at":"2027-01-01T00:10:00.000Z"}"#, [:])
            case ("GET", "/api/cloud/pair/\(box)"): return (200, #"{"csr":"Y3Ny","reply":null,"expires_at":"2027-01-01T00:10:00.000Z"}"#, [:])
            default: return (404, #"{"error":"unknown_box","says":"No."}"#, [:])
            }
        }
        let client = try CloudPlatformClient(hubDomain: Self.domain, base: stand.base, session: stand.session)
        #expect(try await client.putPairSlot(boxId: box, slot: .csr, data: "Y3Ny") == "2027-01-01T00:10:00.000Z")
        #expect(stand.seen.first?.body == ["slot": "csr", "data": "Y3Ny"])
        #expect(try await client.getPairBox(boxId: box) == .init(csr: "Y3Ny", reply: nil, expiresAt: "2027-01-01T00:10:00.000Z"))
        await #expect(throws: CloudFleetError.self) { try await client.putPairSlot(boxId: box, slot: .reply, data: "not base64url!") }
        await #expect(throws: CloudFleetError.self) { try await client.getPairBox(boxId: box.uppercased()) }
        #expect(stand.seen.count == 2)
    }

    // MARK: the words

    /// **This layer's refusal of a cloud hub is a typed error that is never tried again, and has no words of its own
    /// on a screen** (C4-S1, N6, and the owner's rule that nothing new shows before his yes): a server that is not the
    /// pin's, a device with no certificate of the fleet, a store that cannot say and a session with no pin each reach
    /// the caller as a `URLError` of their own code, with the system's own description and this layer's words under
    /// `refusalKey` for a log only. A cloud hub's reach line is one of the owner's two lines of 6 December 2026 for its
    /// code (`HubReach.words`), never this layer's words. A TLS failure that this layer did not make is tried again as
    /// before.
    @Test func aCloudHubsRefusalIsTypedNeverTriedAgainAndHasNoWordsOfItsOwn() throws {
        let ca = Self.certificate(Self.caPem)
        let unclaimed = "1123456789abcdef.cloud.example.com", unread = "2123456789abcdef.cloud.example.com"
        let registry = CloudTrustRegistry(source: { host in
            host == unread ? .error(CloudFleetError(.keychain, "the Keychain is locked")) : .unclaimed
        }, verifyAt: Self.january)
        registry.register(try #require(CloudHostCredential(fleet: "0123456789abcdef", hubHostname: Self.serverHost,
                                                           caDer: ca.der, caSpkiSha256: ca.spkiSha256) { nil }))
        _ = HubSessions.handleChallenge(Self.challenge(Self.serverHost, NSURLAuthenticationMethodServerTrust, trust: Self.ownerPem),
                                        registry: registry)
        _ = HubSessions.handleChallenge(Self.challenge(unclaimed, NSURLAuthenticationMethodClientCertificate), registry: registry)
        _ = HubSessions.handleChallenge(Self.challenge(unread, NSURLAuthenticationMethodServerTrust), registry: registry)
        func cloud(_ host: String) -> URL { URL(string: "https://\(host)/ui/state")! }
        let unpinned = #expect(throws: URLError.self) {
            try HubSessions.requirePinned(URLSession.shared, for: cloud(Self.serverHost))
        }
        let refusals: [(URLError?, URLError.Code)] = [
            (HubSessions.surfaced(URLError(.cancelled), url: cloud(Self.serverHost), registry: registry) as? URLError, .serverCertificateUntrusted),
            (HubSessions.surfaced(URLError(.cancelled), url: cloud(unclaimed), registry: registry) as? URLError, .clientCertificateRequired),
            (HubSessions.surfaced(URLError(.cancelled), url: cloud(unread), registry: registry) as? URLError, .secureConnectionFailed),
            (unpinned, .serverCertificateUntrusted),
        ]
        for (refusal, code) in refusals {
            let refusal = try #require(refusal, "\(code)")
            #expect(refusal.code == code)
            #expect(refusal.userInfo[HubSessions.refusalKey] is String, "this layer's words, for a log")
            #expect(refusal.localizedDescription == URLError(code).localizedDescription, "the system's own words")
            #expect(!HubReach.worthAgain(refusal))
            let hub = try #require(refusal.failingURL)
            let words = HubReach.words(refusal, hub: hub)
            #expect(words == HubReach.words(URLError(code), hub: hub))
            #expect(words.says == (code == .clientCertificateRequired ? "Device not recognized." : "Hub certificate mismatch."))
        }
        #expect(HubReach.worthAgain(URLError(.secureConnectionFailed)), "a TLS failure of the network is tried again")
    }
}

// MARK: - stand-ins

/// A store of cloud credentials in memory, whose new keys are the queued fixture keys first. `failing`: every read
/// throws, as a locked Keychain does.
final class MemoryCloudStore: CloudCredentialStore {
    private struct State {
        var queued: [P256.Signing.PrivateKey]
        var keys: [String: SoftwareCloudDeviceKey] = [:]
        var certificates: [String: [Data]] = [:]
        var records: [String: CloudFleetRecord] = [:]
        var failing = false
    }

    private let state: Mutex<State>

    init(queued: [P256.Signing.PrivateKey] = []) { state = Mutex(State(queued: queued)) }

    var keyTags: [String] { state.withLock { $0.keys.keys.sorted() } }
    var fleets: [String] { state.withLock { $0.records.keys.sorted() } }
    func certificates(of tag: String) -> [Data] { state.withLock { $0.certificates[tag] ?? [] } }
    func fail(_ failing: Bool) { state.withLock { $0.failing = failing } }

    private func readable() throws {
        if state.withLock({ $0.failing }) { throw CloudFleetError(.keychain, "the stand-in store cannot say") }
    }

    func makeKey(tag: String) throws -> any CloudDeviceKey {
        state.withLock { kept in
            let key = SoftwareCloudDeviceKey(tag: tag, key: kept.queued.isEmpty ? P256.Signing.PrivateKey() : kept.queued.removeFirst())
            kept.keys[tag] = key
            return key
        }
    }

    func key(tag: String) throws -> (any CloudDeviceKey)? {
        try readable()
        return state.withLock { $0.keys[tag] }
    }

    func keepCertificate(_ der: Data, tag: String) throws { state.withLock { $0.certificates[tag, default: []].append(der) } }
    func identity(tag: String, certificate der: Data) throws -> SecIdentity? { try readable(); return nil }

    func forget(tag: String) throws {
        state.withLock {
            $0.keys[tag] = nil
            $0.certificates[tag] = nil
        }
    }

    func record(fleet: String) throws -> CloudFleetRecord? {
        try readable()
        return state.withLock { $0.records[fleet] }
    }

    func write(_ record: CloudFleetRecord) throws { state.withLock { $0.records[record.fleet] = record } }
    func remove(fleet: String) throws { state.withLock { $0.records[fleet] = nil } }
}

/// **A stand-in for `securityd`** as `CloudKeychainStore` meets it: items with their attributes, an item that names no
/// access group goes to the app's first group (`seal`, as on the iPhone), a certificate whose issuer and serial number
/// are taken already is a duplicate, a delete with any match key is refused ("match not supported by delete"), and
/// `failing` is the status of every call. It makes no key and no identity.
final class FakeKeychain: CloudKeychainCalls, @unchecked Sendable {
    static let firstGroup = "seal"
    private let lock = NSLock()
    private var items: [[String: Any]] = []
    private var failure: OSStatus?

    func fail(_ status: OSStatus?) { lock.withLock { failure = status } }
    var count: Int { lock.withLock { items.count } }
    var groups: Set<String> { lock.withLock { Set(items.compactMap { $0[kSecAttrAccessGroup as String] as? String }) } }

    func put(_ item: [String: Any]) { lock.withLock { items.append(item) } }

    private static let keys = [kSecClass, kSecAttrService, kSecAttrAccount, kSecAttrLabel, kSecAttrApplicationTag,
                               kSecAttrAccessGroup].map { $0 as String }

    private static func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
        keys.allSatisfy { key in query[key].map { (item[key] as? NSObject)?.isEqual($0) == true } ?? true }
    }

    private static func place(_ item: [String: Any]) -> [Data]? {
        guard (item[kSecClass as String] as? String) == (kSecClassCertificate as String),
              let reference = item[kSecValueRef as String] else { return nil }
        let certificate = reference as! SecCertificate
        return [SecCertificateCopyNormalizedIssuerSequence(certificate) as Data? ?? Data(),
                SecCertificateCopySerialNumberData(certificate, nil) as Data? ?? Data(),
                (item[kSecAttrAccessGroup as String] as? String).map { Data($0.utf8) } ?? Data()]
    }

    func add(_ item: [String: Any]) -> OSStatus {
        lock.withLock {
            if let failure { return failure }
            var item = item
            if item[kSecAttrAccessGroup as String] == nil { item[kSecAttrAccessGroup as String] = Self.firstGroup }
            if let place = Self.place(item), items.contains(where: { Self.place($0) == place }) { return errSecDuplicateItem }
            items.append(item)
            return errSecSuccess
        }
    }

    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        lock.withLock {
            if let failure { return (failure, nil) }
            let found = items.filter { Self.matches($0, query) }
            guard let first = found.first else { return (errSecItemNotFound, nil) }
            if query[kSecReturnData as String] != nil {
                return (errSecSuccess, (first[kSecValueData as String] as? Data).map { $0 as CFData })
            }
            let references: [AnyObject] = found.compactMap { item in item[kSecValueRef as String].map { $0 as AnyObject } }
            guard !references.isEmpty else { return (errSecItemNotFound, nil) }
            let all = (query[kSecMatchLimit as String] as? String) == (kSecMatchLimitAll as String)
            return (errSecSuccess, all ? references as CFArray : references[0])
        }
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        lock.withLock {
            if let failure { return failure }
            let places = items.indices.filter { Self.matches(items[$0], query) }
            guard !places.isEmpty else { return errSecItemNotFound }
            for place in places { items[place].merge(changes) { $1 } }
            return errSecSuccess
        }
    }

    func delete(_ query: [String: Any]) -> OSStatus {
        lock.withLock {
            if let failure { return failure }
            if query[kSecMatchLimit as String] != nil { return errSecParam }
            let before = items.count
            items.removeAll { Self.matches($0, query) }
            return items.count == before ? errSecItemNotFound : errSecSuccess
        }
    }
}

/// A protection space of a server's trust, which a test cannot get from `URLProtectionSpace`'s own initializer.
final class TrustSpace: URLProtectionSpace, @unchecked Sendable {
    private let trust: SecTrust?

    init(host: String, method: String, trust: SecTrust?) {
        self.trust = trust
        super.init(host: host, port: 443, protocol: NSURLProtectionSpaceHTTPS, realm: nil, authenticationMethod: method)
    }

    required init?(coder: NSCoder) { return nil }

    override var serverTrust: SecTrust? { trust }
}

/// One value that a stand-in's answer reads and a test changes.
final class CloudValue<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>

    init(_ value: Value) { mutex = Mutex(value) }

    var value: Value { mutex.withLock { $0 } }
    func set(_ value: Value) { mutex.withLock { $0 = value } }
}

/// The sender of a challenge that a test makes by hand.
final class ChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}

/// **A stand-in for the platform or a hub, by its host**, answering in this process: no port, no network. Each test
/// opens one under a host of its own, so tests side by side never meet. An answer of status 0 is an answer lost on
/// the way: the request arrived, and the caller gets `networkConnectionLost`.
final class CloudStand: Sendable {
    struct Seen: Sendable {
        let method: String
        let host: String
        let path: String
        let authorization: String?
        /// The body's bytes as they came.
        let raw: Data?
        let body: [String: String]?
    }

    typealias Answer = @Sendable (Seen) -> (Int, String, [String: String])

    private static let open = Mutex<[String: CloudStand]>([:])
    let host: String
    /// A hub session of a registry of its own, as every client of this app has one: the hub transport refuses a cloud
    /// hub on any other (`HubSessions.requirePinned`). The stand-in answers with no TLS, so no challenge comes.
    let session: URLSession
    private let answer: Answer
    private let calls = Mutex<[Seen]>([])

    private init(host: String, answer: @escaping Answer) {
        self.host = host
        self.answer = answer
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CloudStandProtocol.self]
        session = HubSessions.session(configuration: configuration, registry: CloudTrustRegistry())
    }

    static func open(host: String, answer: @escaping Answer) -> CloudStand {
        let stand = CloudStand(host: host, answer: answer)
        open.withLock { $0[host] = stand }
        return stand
    }

    static func stand(for host: String?) -> CloudStand? { host.flatMap { host in open.withLock { $0[host] } } }

    var base: URL { URL(string: "https://\(host)")! }
    var seen: [Seen] { calls.withLock { $0 } }

    func take(_ request: URLRequest) -> (Int, String, [String: String]) {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            body = data
        }
        let seen = Seen(method: request.httpMethod ?? "GET", host: request.url?.host ?? "", path: request.url?.path ?? "",
                        authorization: request.value(forHTTPHeaderField: "Authorization"), raw: body,
                        body: body.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) })
        calls.withLock { $0.append(seen) }
        return answer(seen)
    }
}

final class CloudStandProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { CloudStand.stand(for: request.url?.host) != nil }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let stand = CloudStand.stand(for: url.host) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let (status, body, headers) = stand.take(request)
        guard status != 0 else {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: headers.merging(["Content-Type": "application/json"]) { a, _ in a })!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
