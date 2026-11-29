import CryptoKit
import Foundation
import Testing
@testable import FleetCore

/// **The member's link holds the one file of test vectors** (`app/vectors/agent-sharing-vectors.json`, piece 2 of Teams
/// design 4), which the hub's `teams_links.py` and the Windows app hold too: so the three ends seal, open and write the
/// same bytes, and a member's app joins and talks to a real hub. The file is read in place; no copy is kept.
/// The value of an optional, or an issue and a throw. `#require` cannot hold a call of a mutating method (it calls it on
/// a copy that it may not change) or another `#require`, and these tests have both.
func linkNeed<T>(_ value: T?, _ what: String = "", sourceLocation: SourceLocation = #_sourceLocation) throws -> T {
    guard let value else {
        Issue.record("nothing where a value was needed \(what)", sourceLocation: sourceLocation)
        throw LinkNeedMissing()
    }
    return value
}

struct LinkNeedMissing: Error {}

struct SharedLinksVectorsTests {
    /// The bytes of a text of lower-case or upper-case hex, or nil.
    static func hexData(_ text: String) -> Data? {
        guard text.utf8.count % 2 == 0 else { return nil }
        var data = Data(), index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("vectors").appendingPathComponent("agent-sharing-vectors.json")

    static func vectors() throws -> [String: Any] {
        try linkNeed(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    static func bytes(_ v: [String: Any], _ key: String) throws -> Data {
        try linkNeed(SharedLinksVectorsTests.hexData(try linkNeed(v[key] as? String)), "\(key)")
    }

    /// **The link's keys are the file's** (spec 3.3, as today's hub makes them): the public keys of the fixed private
    /// keys, `dh` from each end, `K` from the file's secret and salt, and the five keys and boxes of `linkKeys`. A wrong
    /// label, salt or order of HKDF changes one of them. (The keys of the join, a-join-wire.md, are a later piece.)
    @Test func theLinksKeysAreTheFilesValues() throws {
        let v = try Self.vectors()
        let inputs = try linkNeed(v["inputs"] as? [String: Any])
        let s = try Self.bytes(inputs, "S"), hPriv = try Self.bytes(inputs, "h_priv"), dPriv = try Self.bytes(inputs, "d_priv")
        let hPub = try Self.bytes(v, "h_pub"), deviceKey = try Self.bytes(v, "device_key"), inv = try Self.bytes(v, "inv")
        #expect(SharedLinkWire.publicKey(hPriv) == hPub)
        #expect(SharedLinkWire.publicKey(dPriv) == deviceKey)
        let dh = try linkNeed(SharedLinkWire.shared(private: dPriv, public: hPub))
        #expect(dh == (try Self.bytes(v, "dh")))
        #expect(SharedLinkWire.shared(private: hPriv, public: deviceKey) == dh)
        let k = SharedLinkWire.linkKey(secret: s, inv: inv, dh: dh, deviceKey: deviceKey)
        #expect(k == (try Self.bytes(v, "K")))
        let keys = SharedLinkWire.linkKeys(inv: inv, k: k)
        #expect(keys.up == (try Self.bytes(v, "k_up")))
        #expect(keys.down == (try Self.bytes(v, "k_down")))
        #expect(keys.end == (try Self.bytes(v, "k_end")))
        #expect(keys.boxUp == v["box_up"] as? String)
        #expect(keys.boxDown == v["box_down"] as? String)
        #expect(SharedLinkSecrets(inv: inv, k: k, deviceKey: deviceKey).keys == keys)
    }

    /// **Each message of the file, sealed and opened**: its JSON padded and sealed with its key and its own nonce is its
    /// sealed bytes, and those bytes open to its padded JSON. A message past the sealed limit is refused before the
    /// cipher, with `too_long`; a text of 4,001 code points (4,000 graphemes) seals, and the app refuses it first.
    @Test func eachMessageSealsAndOpensToTheFilesBytes() throws {
        let v = try Self.vectors()
        let messages = try linkNeed(v["messages"] as? [[String: Any]])
        var checked = 0, refused = 0
        for entry in messages {
            let name = try linkNeed(entry["name"] as? String)
            let json = try linkNeed(entry["json"] as? String)
            let key = try Self.bytes(v, try linkNeed(entry["key"] as? String))
            #expect(SharedLinkWire.pad(json).count == entry["plain_length"] as? Int, "\(name)")
            #expect(SharedLinkWire.sealedSize(json) == entry["sealed_length"] as? Int, "\(name)")
            guard let sealedText = entry["sealed_base64"] as? String else {
                #expect(entry["refused_with"] as? String == "too_long", "\(name)")
                #expect(throws: SharedLinkWire.SealError.tooLarge) { try SharedLinkWire.seal(key, json) }
                refused += 1
                continue
            }
            let nonce = try Self.bytes(entry, "nonce")
            let sealed = try linkNeed(Data(base64Encoded: sealedText))
            #expect(try SharedLinkWire.seal(key, json, nonce: nonce) == sealed, "\(name)")
            #expect(SharedLinkWire.openBytes(key, sealed) == SharedLinkWire.pad(json), "\(name)")
            #expect(SharedLinkWire.open(key, sealed) != nil, "\(name)")
            if entry["refused_with"] as? String == "too_long" {
                let text = try linkNeed(SharedLinkWire.open(key, sealed)?.text("text"))
                #expect(text.count == SharedLinkWire.textMost, "\(name): Swift's count is graphemes")
                #expect(SharedLinkWire.textProblem(text) == "too_long", "\(name)")
            }
            checked += 1
        }
        #expect(checked >= 35 && refused == 1)
    }

    /// What each end refuses: a public key that gives a shared secret of zeros, and a message of 33 levels; 32 levels
    /// with brackets in a string are taken.
    @Test func eachRefusedValueIsRefused() throws {
        let v = try Self.vectors()
        let refused = try linkNeed(v["refused"] as? [String: Any])
        let privateKey = try Self.bytes(refused, "private_key")
        for zero in try linkNeed(refused["public_keys_of_zeros"] as? [String]) {
            #expect(SharedLinkWire.shared(private: privateKey, public: try linkNeed(SharedLinksVectorsTests.hexData(zero))) == nil, "\(zero)")
        }
        let deep = try linkNeed(refused["too_deep"] as? [String: Any]), taken = try linkNeed(refused["deep_taken"] as? [String: Any])
        let kUp = try Self.bytes(v, "k_up")
        let deepBytes = try linkNeed(Data(base64Encoded: try linkNeed(deep["sealed_base64"] as? String)))
        #expect(SharedLinkWire.openBytes(kUp, deepBytes) != nil, "its seal opens")
        #expect(SharedLinkWire.open(kUp, deepBytes) == nil, "and its 33 levels are refused")
        #expect(SharedLinkWire.open(kUp, try linkNeed(Data(base64Encoded: try linkNeed(taken["sealed_base64"] as? String)))) != nil)
    }

    /// **A member's ping is read in its member form only** (B9's m1, the vectors' `member`): the seal key of its link
    /// opens it to the agent and the number of its chat, another link's key opens nothing, and a part that carries a
    /// need and options gives only its news; the owner's form is never tried with a link key, though the same key
    /// sealed it.
    @Test func aMemberPingOpensInItsMemberFormOnly() throws {
        let v = try Self.vectors()
        let member = try linkNeed(v["member"] as? [String: Any])
        let seal = try Self.bytes(member, "seal_key"), other = try Self.bytes(member, "another_seal_key")
        let json = try linkNeed(member["json"] as? String)
        let payload = Data(try linkNeed(member["payload_json"] as? String).utf8)
        let top = try linkNeed(JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let sealed = try linkNeed(Data(base64Encoded: try linkNeed(top["sealed"] as? String)))
        #expect(try SharedLinkWire.seal(seal, json, nonce: try Self.bytes(member, "nonce")) == sealed)
        #expect(sealed.count == member["sealed_length"] as? Int)
        let mine = UUID(), theirs = UUID()
        #expect(SharedLinkPing.open(payload, keys: [(theirs, other), (mine, seal)])
                == SharedLinkPing.News(link: mine, agent: "atlas", n: 3))
        #expect(SharedLinkPing.open(payload, keys: [(theirs, other)]) == nil)
        let forms = try linkNeed(member["with_need"] as? [String: Any])
        let memberForm = try linkNeed(forms["member_form"] as? [String: Any])
        let ownerForm = try linkNeed(forms["owner_form"] as? [String: Any])
        #expect(SharedLinkPing.open(Data(try linkNeed(memberForm["payload_json"] as? String).utf8), keys: [(mine, seal)])
                == SharedLinkPing.News(link: mine, agent: "atlas", n: 4), "its need and options are not read")
        #expect(SharedLinkPing.open(Data(try linkNeed(ownerForm["payload_json"] as? String).utf8), keys: [(mine, seal)]) == nil)
        // our side may add a sound of "default", and never a badge (B9 10.7)
        func with(_ extra: [String: Any]) throws -> Data {
            var aps = try linkNeed(top["aps"] as? [String: Any])
            aps.merge(extra) { _, new in new }
            var changed = top
            changed["aps"] = aps
            return try JSONSerialization.data(withJSONObject: changed)
        }
        #expect(SharedLinkPing.open(try with(["sound": "default"]), keys: [(mine, seal)])?.n == 3)
        #expect(SharedLinkPing.open(try with(["badge": 1]), keys: [(mine, seal)]) == nil, "a member ping has no badge")
        #expect(SharedLinkPing.open(try with(["sound": "chime"]), keys: [(mine, seal)]) == nil)
    }

}
