import CryptoKit
import Foundation
import Testing
@testable import FleetCore

/// **The shared vectors of `app/vectors`**, which `make_vectors.py` made with the hub's own code (`vault.canonical`,
/// `vault.owner_signed`, `releases.py`, `autopublish.app_text`, `hub.device_signing`). The C# tests of the Windows app
/// (`windows/Founderizer.Core.Tests`) read the same files, so the Mac, the PC and the hub write and check the same bytes.
struct SharedVectorsTests {
    private static let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("vectors")

    private func vector(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: Self.folder.appendingPathComponent(name))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// Each flat case (text and whole numbers, the statements' values) is the text of the Mac's statement writer, byte
    /// for byte: the character classes that the .NET writer gets wrong, and the key order by code point.
    @Test func eachFlatCanonicalCaseIsTheStatementWritersText() throws {
        let cases = try #require(vector("canonical-json.json")["cases"] as? [[String: Any]])
        var flat = 0
        for item in cases where item["flat"] as? Bool == true {
            let name = item["name"] as? String ?? ""
            let object = try #require(item["object"] as? [String: Any])
            var fields: [String: OwnerStatement.Value] = [:]
            for (key, value) in object {
                if let text = value as? String {
                    fields[key] = .text(text)
                } else if let number = value as? NSNumber, !CFNumberIsFloatType(number) {
                    fields[key] = .number(number.intValue)
                } else {
                    Issue.record("\(name): \(key) is neither text nor a whole number")
                }
            }
            let text = OwnerStatement.canonical(fields)
            #expect(text == item["canonical"] as? String, "\(name)")
            #expect(hex(Data(text.utf8)) == item["utf8_hex"] as? String, "\(name)")
            flat += 1
        }
        #expect(flat >= 10)
    }

    /// The owner statement is the builder's text, its signature verifies, and a software key of the vector's scalar has
    /// its public key and signs what verifies.
    @Test func theOwnerStatementIsTheBuildersTextAndItsSignatureVerifies() throws {
        let v = try vector("owner-statement.json")
        let fields = try #require(v["fields"] as? [String: Any])
        let statement = try #require(v["statement"] as? String)
        let at = try #require(fields["at"] as? NSNumber).intValue
        #expect(OwnerStatement.ownerDevice(fleet: try #require(fields["fleet"] as? String),
                                           device: try #require(fields["device"] as? String),
                                           key: try #require(fields["key"] as? String), at: at) == statement)
        let publicKey = try #require(v["public_key"] as? String)
        let point = try #require(Data(base64Encoded: publicKey))
        let key = try P256.Signing.PublicKey(x963Representation: point)
        let signatureText = try #require(v["signature"] as? String)
        let der = try #require(Data(base64Encoded: signatureText))
        #expect(key.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: der), for: Data(statement.utf8)))
        #expect(!key.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: der), for: Data((statement + " ").utf8)))
        let scalarText = try #require(v["private_scalar_hex"] as? String)
        let scalar = try #require(Data(hexString: scalarText))
        let owner = SoftwareOwnerKey(try P256.Signing.PrivateKey(rawRepresentation: scalar))
        #expect(owner.publicKey == publicKey)
        let mineText = try owner.sign(statement)
        let mine = try P256.Signing.ECDSASignature(derRepresentation: try #require(Data(base64Encoded: mineText)))
        #expect(key.isValidSignature(mine, for: Data(statement.utf8)))
    }

    /// **The typed grant of a model account's key** (`owner-model-grant.json`, made with `vault.canonical` and checked
    /// with `vault.owner_signed`): for each provider of `lifecycle.KEY_PROVIDERS`, the Mac's statement is the vault's
    /// text, with the site of the app's own table (`ModelProvider.keySite`), and its signature verifies. Bugs: the app's
    /// site of a provider is not the vault's, so the vault refuses each grant of that provider's key; a provider that the
    /// hub has is missing here; the statement's text differs by a byte.
    @Test func eachModelGrantIsTheVaultsTextWithTheAppsOwnSiteOfItsProvider() throws {
        let v = try vector("owner-model-grant.json")
        let publicKey = try #require(v["public_key"] as? String)
        let point = try #require(Data(base64Encoded: publicKey))
        let key = try P256.Signing.PublicKey(x963Representation: point)
        let cases = try #require(v["cases"] as? [[String: Any]])
        var providers: [String] = []
        for item in cases {
            let name = try #require(item["provider"] as? String)
            let fields = try #require(item["fields"] as? [String: Any])
            let statement = try #require(item["statement"] as? String)
            let site = try #require(fields["site"] as? String)
            let provider = try #require(ModelProvider(rawValue: name), "\(name)")
            #expect(provider.keySite == site, "\(name)")
            #expect(OwnerStatement.modelGrant(fleet: try #require(fields["fleet"] as? String),
                                              login: try #require(item["login_given"] as? String),
                                              agent: try #require(fields["agent"] as? String),
                                              machine: try #require(fields["machine"] as? String), site: provider.keySite,
                                              at: try #require(fields["at"] as? NSNumber).intValue) == statement, "\(name)")
            let signature = try #require(item["signature"] as? String)
            let der = try #require(Data(base64Encoded: signature))
            #expect(key.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: der), for: Data(statement.utf8)))
            providers.append(name)
        }
        #expect(Set(providers) == Set(ModelProvider.allCases.filter { $0 != .own }.map(\.rawValue)))
        #expect(providers.count == Set(providers).count)
    }

    /// **One-hour owner-signed cloud launch authorization** (`owner-launch.json`, made with `vault.canonical` and
    /// checked with `vault.owner_signed`): unsorted/duplicate machines normalize identically to Python and verify.
    @Test func theOwnerLaunchStatementIsTheVaultsTextAndItsSignatureVerifies() throws {
        let v = try vector("owner-launch.json")
        let fields = try #require(v["fields"] as? [String: Any])
        let given = try #require(v["machines_given"] as? [String])
        let statement = try #require(v["statement"] as? String)
        let at = try #require(fields["at"] as? NSNumber).intValue
        let ttl = try #require(v["ttl"] as? NSNumber).intValue
        #expect(OwnerStatement.launch(fleet: try #require(fields["fleet"] as? String),
                                      machines: given, at: at, ttl: ttl) == statement)
        #expect(OwnerStatement.validatedLaunch(fleet: try #require(fields["fleet"] as? String),
                                               machines: given, at: at, ttl: ttl) == statement)
        #expect(OwnerStatement.validatedLaunch(fleet: "0123456789abcdef", machines: [], at: at, ttl: ttl) == nil)
        #expect(OwnerStatement.validatedLaunch(fleet: "0123456789abcdef", machines: ["door"], at: at, ttl: ttl) == nil)
        #expect(OwnerStatement.validatedLaunch(fleet: "0123456789abcdef", machines: ["Bad_Name"], at: at, ttl: ttl) == nil)
        #expect(OwnerStatement.validatedLaunch(fleet: "0123456789abcdef", machines: ["app-1"], at: at, ttl: 3601) == nil)
        #expect(OwnerStatement.validatedLaunch(fleet: "0123456789abcdef", machines: ["app-1"], at: at, ttl: 0) == nil)
        let publicKey = try #require(v["public_key"] as? String)
        let point = try #require(Data(base64Encoded: publicKey))
        let key = try P256.Signing.PublicKey(x963Representation: point)
        let signature = try #require(v["signature"] as? String)
        let der = try #require(Data(base64Encoded: signature))
        #expect(key.isValidSignature(try P256.Signing.ECDSASignature(derRepresentation: der), for: Data(statement.utf8)))
    }

    @Test func theDeviceBindingIsTheHMACOfTheKeyUnderTheQRsValue() throws {
        let v = try vector("device-binding.json")
        let bind = try #require(v["bind"] as? String)
        #expect(DeviceBinding.binding(bind: bind, key: try #require(v["key"] as? String)) == v["binding"] as? String)
        #expect(DeviceBinding.binding(bind: bind, key: try #require(v["recovery_key"] as? String))
                == v["recovery_binding"] as? String)
    }

    /// A build's manifest verifies with the app's own check, its signed text is the hub's, and each refused manifest is
    /// refused; the key file reads as the hub reads it.
    @Test func theAppsManifestVerifiesAndEachRefusedOneIsRefused() throws {
        let v = try vector("release-manifests.json")
        let app = try #require(v["app"] as? [String: Any])
        let channel = try #require(app["channel"] as? String)
        let keys = AppUpdate.keys(v["keys_text"] as? String)
        #expect(keys.map { $0.base64EncodedString() } == [v["public_key"] as? String])
        for text in try #require(v["keys_text_refused"] as? [String]) { #expect(AppUpdate.keys(text).isEmpty, "\(text)") }
        let data = try JSONSerialization.data(withJSONObject: try #require(app["manifest"]))
        let manifest = try AppUpdate.check(data, keys: keys, channel: channel)
        #expect(String(decoding: AppUpdate.signedText(manifest), as: UTF8.self) == app["signed_text"] as? String)
        let otherText = try #require(v["other_public_key"] as? String)
        let other = [try #require(Data(base64Encoded: otherText))]
        #expect(throws: AppUpdateUntrusted.self) { try AppUpdate.check(data, keys: other, channel: channel) }
        for refused in try #require(app["refused"] as? [[String: Any]]) {
            let bytes = try JSONSerialization.data(withJSONObject: try #require(refused["manifest"]))
            #expect(throws: AppUpdateUntrusted.self, "\(refused["name"] ?? "")") {
                try AppUpdate.check(bytes, keys: keys, channel: channel)
            }
        }
    }

    /// **A build's list of changes is read by its signed notes** (app-train-2026-11-28/DESIGN.md, (c)): the vector's
    /// manifest checks, its notes give the address and the hash of the body, and the body gives the lines and the count
    /// that release-host.py took (make_vectors.py checks it with the host's read_changes); and each of the vectors'
    /// `taken_lines` is a line here and none of `refused_lines` is, as on the host. Bug: the Mac's read of the list
    /// drifts from the file that the host takes, so no Mac shows a list; or a line counts letters or UTF-16 units, takes
    /// a character that the host refuses (DEL, C1, a mark of the text's order, a character with no width), or refuses
    /// the character just beside one of those ranges, which the host takes.
    @Test func theAppsListOfChangesIsReadByItsSignedNotes() throws {
        let v = try vector("release-manifests.json")
        let app = try #require(v["app"] as? [String: Any])
        let changes = try #require(app["changes"] as? [String: Any])
        let channel = try #require(app["channel"] as? String)
        let data = try JSONSerialization.data(withJSONObject: try #require(changes["manifest"]))
        let manifest = try AppUpdate.check(data, keys: AppUpdate.keys(v["keys_text"] as? String), channel: channel)
        #expect(String(decoding: AppUpdate.signedText(manifest), as: UTF8.self) == changes["signed_text"] as? String)
        let address = try #require(AppUpdate.changesAddress(manifest, channel: channel))
        let body = Data(try #require(changes["body"] as? String).utf8)
        let list = try #require(AppUpdate.readChanges(body, sha256: address.sha256, manifest: manifest))
        #expect(list.lines == changes["lines"] as? [String])
        #expect(list.count == changes["count"] as? Int)
        for (key, taken) in [("taken_lines", true), ("refused_lines", false)] {
            let cases = try #require(changes[key] as? [[String: String]])
            #expect(cases.count > 3, "\(key)")
            for item in cases {
                let line = try #require(item["line"])
                let one = AppUpdateChanges(version: manifest.version, build: manifest.build, lines: [line], count: 1)
                #expect((one != nil) == taken, "\(item["name"] ?? "")")
            }
        }
    }
}

private extension Data {
    init?(hexString: String) {
        guard hexString.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        var index = hexString.startIndex
        while index < hexString.endIndex {
            let next = hexString.index(index, offsetBy: 2)
            guard let byte = UInt8(hexString[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        self.init(bytes)
    }
}
