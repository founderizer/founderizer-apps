import Foundation
import Testing
@testable import FleetCore

/// **The code that carries its hub** (F7 B3 of the owner's feedback of 22 November 2026): FleetCore's `PairingCode`
/// against `app/vectors/join-code.json`, which `makers/join_code.py` writes with a second writing of the rule and the
/// hub's own alphabet. The phone's and the PC's readers take the same file, so a code that the Mac shows reads the
/// same on each.
struct PairingCodeVectorsTests {
    private static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("vectors").appendingPathComponent("join-code.json")

    private func vectors() throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: Self.file)) as? [String: Any])
    }

    /// A hub at a Tailscale address and the hub's port gives 13 characters, which come back as that hub and its code;
    /// each other hub (another port, a name, https, an address outside 100.64.0.0/10, a path) gives the 8 of today.
    @Test func anAddressAndACodeGiveThirteenCharactersAndComeBack() throws {
        let file = try vectors()
        #expect(String(PairingCode.alphabet) == file["alphabet"] as? String)
        #expect(PairingCode.port == file["port"] as? Int)
        let cases = try #require(file["shown"] as? [[String: Any]])
        var thirteen = 0, eight = 0
        for item in cases {
            let name = item["name"] as? String ?? ""
            let hubText = try #require(item["hub"] as? String, "\(name)")
            let hub = try #require(URL(string: hubText), "\(name)")
            let code = try #require(item["code"] as? String)
            let shown = try #require(item["shown"] as? String)
            #expect(PairingCode.shown(hub: hub, code: code) == shown, "\(name)")
            if let back = item["reads_as"] as? [String: Any] {
                let hubBackText = try #require(back["hub"] as? String)
                let hubBack = try #require(URL(string: hubBackText))
                let codeBack = try #require(back["code"] as? String)
                #expect(shown.count == 15, "\(name)")
                #expect(PairingCode.read(shown) == .withHub(hubBack, code: codeBack), "\(name)")
                thirteen += 1
            } else {
                #expect(shown == code, "\(name): a hub outside the rule gives the 8")
                eight += 1
            }
        }
        #expect(thirteen >= 20 && eight >= 12)
    }

    /// What a person types: spaces, hyphens and small letters are no fault, 8 characters are a code for the hub that
    /// the device knows, and a typing fault that the check bits do not see reads as another hub.
    @Test func eachTypedFormReadsAsTheFileSays() throws {
        let cases = try #require(try vectors()["read"] as? [[String: Any]])
        for item in cases {
            let name = item["name"] as? String ?? ""
            let typed = try #require(item["typed"] as? String)
            let code = try #require(item["code"] as? String)
            if let hub = item["hub"] as? String {
                let url = try #require(URL(string: hub))
                #expect(PairingCode.read(typed) == .withHub(url, code: code), "\(name)")
            } else {
                #expect(PairingCode.read(typed) == .code(code), "\(name)")
            }
        }
        #expect(cases.count >= 6)
    }

    /// A wrong check character, a changed character, two swapped, a wrong length or a character outside the alphabet
    /// is refused: the reader gives no hub and no code, so nothing goes to any address.
    @Test func aWrongCheckCharacterIsRefusedBeforeAnyRequest() throws {
        let file = try vectors()
        let cases = try #require(file["refused"] as? [[String: Any]])
        for item in cases {
            let typed = try #require(item["typed"] as? String)
            #expect(PairingCode.read(typed) == nil, "\(item["name"] as? String ?? "")")
        }
        #expect(cases.contains { $0["name"] as? String == "the check character changed" })
        // Every change of one character of a code: the share that the check bits refuse is the file's, about 9 in 10.
        let singles = try #require(file["single_changes"] as? [String: Any])
        let plain = Array(try #require(singles["of"] as? String).filter { $0 != "-" })
        var changes = 0, refused = 0
        for place in plain.indices {
            for character in PairingCode.alphabet where character != plain[place] {
                var text = plain
                text[place] = character
                changes += 1
                if PairingCode.read(String(text)) == nil { refused += 1 }
            }
        }
        #expect(changes == singles["changes"] as? Int)
        #expect(refused == singles["refused"] as? Int)
        #expect(Double(refused) / Double(changes) > 0.85)
    }
}
