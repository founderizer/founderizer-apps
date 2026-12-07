import CryptoKit
import Foundation
import Security

/// **The Keychain of this device's cloud fleets** (`CloudCredentialStore`): each fleet's record as one generic password,
/// its device key as a P-256 key, and the key's certificates, so that the system pairs them into the identity of a TLS
/// client certificate. This file and OwnerKey.swift are the only two that call `SecItem*` (OwnerKeyTests): a
/// generic password of `FleetKeychainItem` cannot hold a key or give back an identity.
///
/// - **Data Protection Keychain, this device only.** Every item is `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`
///   and never synchronized: it never leaves the device in a backup, and an iPhone's refresh in the background and its
///   pings reach the hub while the phone is locked (the review's Q2, trap 7), which `WhenUnlocked` would refuse.
/// - **The key cannot be read out where the device has a Secure Enclave**: it is made in the chip. Elsewhere it is a
///   key of the Keychain. A key that cannot sign once made (a virtual Mac that claims a chip) goes, and the Keychain's
///   own key is made in its place.
/// - **Only the app as it is signed for release keeps anything** (`FleetKeychainItem.developerIDSigned`, and the Data
///   Protection entitlement): an ad hoc copy, a test and an isolated build make no key and read nothing.
/// - **Every item names its access group** (C4-S7, `accessGroup`): an item that names none goes into the first group of
///   the app's entitlements, which on the iPhone is the seal group that the share extension reads too.
/// - **A read that fails throws**, and a removal reads its status: "the Keychain could not say" is never "none".
public struct CloudKeychainStore: CloudCredentialStore {
    static let recordService = "com.founderizer.cloud.fleet"

    /// **The access group of every cloud item.** On the iPhone, the app's own group `com.founderizer.mobile.links`,
    /// the second of `FleetMobile.entitlements`, which no extension lists (the first, the seal group, is shared with
    /// NeedSeal, and is where an item that names no group would go). On the Mac, the app's one group, which `release.sh`
    /// writes into its entitlements from the provisioning profile. Constants, as `SealKey.group` and
    /// `CompanyLinkKeychain.group` are: an app reads no group of its own entitlements on iOS.
    static let accessGroup: String = {
        #if os(macOS)
        return "6EBZ756H9Q.com.founderizer.app"
        #else
        return "6EBZ756H9Q.com.founderizer.mobile.links"
        #endif
    }()

    let usable: Bool
    /// The Keychain's own four calls, or a test's stand-in for `securityd`.
    let calls: any CloudKeychainCalls

    public init() {
        self.init(usable: !AppFolders.build.isolated && FleetKeychainItem.developerIDSigned
                      && FleetKeychainItem.dataProtectionEntitled,
                  calls: SystemCloudKeychain())
    }

    init(usable: Bool, calls: any CloudKeychainCalls) {
        self.usable = usable
        self.calls = calls
    }

    private var unusable: CloudFleetError {
        CloudFleetError(.keychain, "this build keeps no cloud key: only the app as it is signed for release does")
    }

    private static func query(_ itemClass: CFString) -> [String: Any] {
        [kSecClass as String: itemClass, kSecUseDataProtectionKeychain as String: true,
         kSecAttrAccessGroup as String: accessGroup]
    }

    private static func recordQuery(fleet: String) -> [String: Any] {
        var query = query(kSecClassGenericPassword)
        query[kSecAttrService as String] = recordService
        query[kSecAttrAccount as String] = fleet
        return query
    }

    // MARK: keys

    public func makeKey(tag: String) throws -> any CloudDeviceKey {
        guard usable else { throw unusable }
        if SecureEnclave.isAvailable, let key = try? make(tag: tag, enclave: true) { return key }
        return try make(tag: tag, enclave: false)
    }

    private func make(tag: String, enclave: Bool) throws -> KeychainCloudDeviceKey {
        var kept: [String: Any] = [kSecAttrIsPermanent as String: true,
                                   kSecAttrApplicationTag as String: Data(tag.utf8),
                                   kSecAttrAccessGroup as String: Self.accessGroup,
                                   kSecAttrLabel as String: "Founderizer Cloud · device key"]
        var attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                                         kSecAttrKeySizeInBits as String: 256,
                                         kSecUseDataProtectionKeychain as String: true]
        if enclave {
            guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                                                               .privateKeyUsage, nil)
            else { throw CloudFleetError(.keychain, "the Secure Enclave's access control could not be made") }
            kept[kSecAttrAccessControl as String] = access
            attributes[kSecAttrTokenID as String] = kSecAttrTokenIDSecureEnclave
        } else {
            kept[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        attributes[kSecPrivateKeyAttrs as String] = kept
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            throw CloudFleetError(.keychain, "the Keychain did not make a device key")
        }
        do {
            let made = try KeychainCloudDeviceKey(tag: tag, key: key)
            let probe = Data("founderizer-cloud-key-check".utf8)
            guard CloudP256.verify(signature: [UInt8](try made.sign(probe)), message: [UInt8](probe),
                                   point: made.publicPoint)
            else { throw CloudFleetError(.keychain, "the new device key does not sign") }
            return made
        } catch {
            try? forget(tag: tag)
            throw error
        }
    }

    public func key(tag: String) throws -> (any CloudDeviceKey)? {
        guard usable else { return nil }
        var query = Self.query(kSecClassKey)
        query[kSecAttrApplicationTag as String] = Data(tag.utf8)
        query[kSecAttrKeyClass as String] = kSecAttrKeyClassPrivate
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, found) = calls.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let found, CFGetTypeID(found) == SecKeyGetTypeID() else {
            throw CloudFleetError(.keychain, "the Keychain did not give the device key (\(status))")
        }
        return try KeychainCloudDeviceKey(tag: tag, key: found as! SecKey)
    }

    // MARK: certificates and identities

    public func keepCertificate(_ der: Data, tag: String) throws {
        guard usable else { throw unusable }
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData) else {
            throw CloudFleetError(.certificate, "the system did not read the certificate")
        }
        var item = Self.query(kSecClassCertificate)
        item[kSecValueRef as String] = certificate
        item[kSecAttrLabel as String] = tag
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = calls.add(item)
        if status == errSecDuplicateItem {
            // A certificate's place in the Keychain is its issuer and serial number, and every Hub CA has the name
            // `CN=founderizer-hub-ca` (C4-S3): an item of the same place is this certificate only when its bytes are
            // these, and another fleet's certificate is never taken for it (the hub's serials are 128 random bits).
            guard try holds(der) else {
                throw CloudFleetError(.keychain, "the Keychain holds another certificate with this one's issuer and serial number")
            }
            return
        }
        guard status == errSecSuccess else {
            throw CloudFleetError(.keychain, "the Keychain did not keep the certificate (\(status))")
        }
    }

    /// Whether the cloud group holds a certificate of exactly the bytes `der`. The group holds the few certificates of
    /// this device's fleets only, so all of them are read and none is matched by an attribute of the Keychain's own
    /// spelling.
    private func holds(_ der: Data) throws -> Bool {
        var query = Self.query(kSecClassCertificate)
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, found) = calls.copy(query)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess, let certificates = found as? [SecCertificate] else {
            throw CloudFleetError(.keychain, "the Keychain did not give its certificates (\(status))")
        }
        return certificates.contains { SecCertificateCopyData($0) as Data == der }
    }

    /// The identity whose certificate is exactly `der`: the system pairs a certificate with the key of its public key.
    public func identity(tag: String, certificate der: Data) throws -> SecIdentity? {
        guard usable else { return nil }
        var query = Self.query(kSecClassIdentity)
        query[kSecReturnRef as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        let (status, found) = calls.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let identities = found as? [SecIdentity] else {
            throw CloudFleetError(.keychain, "the Keychain did not give its identities (\(status))")
        }
        return identities.first { identity in
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate else { return false }
            return SecCertificateCopyData(certificate) as Data == der
        }
    }

    /// Removes the key `tag` and its certificates (C4-S2). A delete takes no `kSecMatchLimit` (`securityd` refuses a
    /// delete with any match key, and the item stayed), and its status is read: only success and "not found" pass.
    public func forget(tag: String) throws {
        guard usable else { return }
        var key = Self.query(kSecClassKey)
        key[kSecAttrApplicationTag as String] = Data(tag.utf8)
        var certificates = Self.query(kSecClassCertificate)
        certificates[kSecAttrLabel as String] = tag
        for (what, query) in [("key", key), ("certificates", certificates)] {
            let status = calls.delete(query)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw CloudFleetError(.keychain, "the Keychain did not remove the \(what) of \(tag) (\(status))")
            }
        }
    }

    // MARK: records

    public func record(fleet: String) throws -> CloudFleetRecord? {
        guard usable else { return nil }
        var query = Self.recordQuery(fleet: fleet)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let (status, found) = calls.copy(query)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else {
            throw CloudFleetError(.keychain, "the Keychain did not give this fleet's record (\(status))")
        }
        let record = try JSONDecoder().decode(CloudFleetRecord.self, from: data)
        guard record.fleet == fleet else { throw CloudFleetError(.keychain, "the Keychain's record is another fleet's") }
        return record
    }

    /// One item written whole: `SecItemUpdate` of its data, or its first `SecItemAdd`.
    public func write(_ record: CloudFleetRecord) throws {
        guard usable else { throw unusable }
        let data = try JSONEncoder().encode(record)
        let query = Self.recordQuery(fleet: record.fleet)
        var status = calls.update(query, [kSecValueData as String: data])
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecAttrSynchronizable as String] = false
            item[kSecAttrLabel as String] = "Founderizer Cloud · fleet \(record.fleet)"
            status = calls.add(item)
        }
        guard status == errSecSuccess else {
            throw CloudFleetError(.keychain, "the Keychain did not keep this fleet's record (\(status))")
        }
    }

    public func remove(fleet: String) throws {
        guard usable else { return }
        let status = calls.delete(Self.recordQuery(fleet: fleet))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw CloudFleetError(.keychain, "the Keychain did not remove this fleet's record (\(status))")
        }
    }
}

/// A device key in the Keychain or the Secure Enclave: the system signs, and the private half never comes out.
struct KeychainCloudDeviceKey: CloudDeviceKey, @unchecked Sendable {
    let tag: String
    let key: SecKey
    let publicPoint: Data

    init(tag: String, key: SecKey) throws {
        guard let open = SecKeyCopyPublicKey(key), let raw = SecKeyCopyExternalRepresentation(open, nil) as Data?,
              CloudP256.publicKey(raw) != nil
        else { throw CloudFleetError(.keychain, "the device key is not a P-256 key") }
        self.tag = tag
        self.key = key
        self.publicPoint = raw
    }

    func sign(_ message: Data) throws -> Data {
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, message as CFData, nil) else {
            throw CloudFleetError(.keychain, "the device key did not sign")
        }
        return signature as Data
    }
}

/// **The four calls of the Keychain that `CloudKeychainStore` makes**, so that a test can stand in for `securityd`
/// (as `FleetKeychainBackend` does for `FleetKeychainItem`). The store's queries are the same for both.
protocol CloudKeychainCalls: Sendable {
    func add(_ item: [String: Any]) -> OSStatus
    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?)
    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

/// The system's own Keychain.
struct SystemCloudKeychain: CloudKeychainCalls {
    func add(_ item: [String: Any]) -> OSStatus { SecItemAdd(item as CFDictionary, nil) }

    func copy(_ query: [String: Any]) -> (OSStatus, CFTypeRef?) {
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        return (status, found)
    }

    func update(_ query: [String: Any], _ changes: [String: Any]) -> OSStatus {
        SecItemUpdate(query as CFDictionary, changes as CFDictionary)
    }

    func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}
