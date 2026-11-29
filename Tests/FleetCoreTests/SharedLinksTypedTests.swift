import Foundation
import Testing
@testable import FleetCore

/// **The join's typed forms and digits are the shared vectors'** (`join2` of `app/vectors/agent-sharing-vectors.json`,
/// Chat and files' piece a2; a-join-wire.md v17, sections 3 and 13), which the hub's `teams_links.py` and the PC hold
/// too: so a code, a number or 4 digits that a person types give the same result on the Mac, the iPhone, the PC and at
/// the hub, and both ends of a join make the same number and the same check.
@Suite(.timeLimit(.minutes(1)))
struct SharedLinksTypedTests {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("vectors").appendingPathComponent("agent-sharing-vectors.json")

    /// The group `join2` of the one file of the shared vectors, read in place.
    static func join2() throws -> [String: Any] {
        let all = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try #require(all["join2"] as? [String: Any], "join2")
    }

    static func entries(_ join2: [String: Any], _ key: String) throws -> [[String: Any]] {
        try #require(join2[key] as? [[String: Any]], "\(key)")
    }

    /// The bytes of a value of hex characters in `group`.
    static func bytes(_ group: [String: Any], _ key: String) throws -> Data {
        let text = try #require(group[key] as? String, "\(key)")
        var data = Data(), index = text.startIndex
        while index < text.endIndex {
            let next = try #require(text.index(index, offsetBy: 2, limitedBy: text.endIndex), "\(key)")
            data.append(try #require(UInt8(text[index..<next], radix: 16), "\(key)"))
            index = next
        }
        return data
    }

    /// **Each typed or pasted text gives the vectors' result** (section 3, steps 0 to 3): the code, `fault` or `short`.
    /// Bug: a direction control that is not a fault, a character that a fixed list misses or holds too many, a letter
    /// made upper case that is not `a` to `z`, a `Character` read in place of a code point, two separators or a run that
    /// touches a letter or a digit taken as a candidate, or two different right codes read as one.
    @Test func eachTypedTextGivesTheResultOfTheVectors() throws {
        let typed = try Self.entries(try Self.join2(), "typed")
        #expect(typed.count >= 100)
        for entry in typed {
            let text = try #require(entry["text"] as? String), result = try #require(entry["result"] as? String)
            let wanted: SharedLinkTyped.Code = result == "fault" ? .fault : result == "short" ? .short : .code(result)
            #expect(SharedLinkTyped.code(text) == wanted, "\(entry["rule"] ?? "?")")
        }
    }

    /// **A typed number and the check's digits are the vectors'** (section 3): exactly 10 and 4 ASCII digits after the
    /// characters that do not count, and none for each text of another form, which counts no wrong try. Bug: 9 or 11
    /// digits taken, a digit of another script taken, a direction control or a letter removed, or the zero at the left
    /// lost.
    @Test func eachTypedNumberAndCheckIsTheVectors() throws {
        let join2 = try Self.join2()
        let forms: [(String, String, (String) -> String?)] = [("typed_numbers", "number", SharedLinkTyped.number),
                                                              ("typed_checks", "check", SharedLinkTyped.check)]
        for (key, value, read) in forms {
            let entries = try Self.entries(join2, key)
            #expect(!entries.isEmpty, "\(key)")
            for entry in entries {
                let text = try #require(entry["text"] as? String)
                #expect(read(text) == entry[value] as? String, "\(key): \(entry["rule"] ?? "?")")
            }
        }
    }

    /// **The fixed lists, the alphabet, the weights and the lengths are the vectors'**, and the check letter takes each
    /// of `codes_right` and none of `codes_with_a_fault`. Bug: a list of this app that drifts from the hub's (a space
    /// or a dash that one end removes and the other does not), or the weights of an earlier version.
    @Test func theListsAndTheCheckLetterAreTheVectors() throws {
        let join2 = try Self.join2()
        func points(_ key: String) throws -> Set<UInt32> {
            Set(try #require(join2[key] as? [Int], "\(key)").map { UInt32($0) })
        }
        #expect(String(String.UnicodeScalarView(SharedLinkTyped.alphabet)) == join2["alphabet"] as? String)
        #expect(SharedLinkTyped.weights == join2["weights"] as? [Int])
        #expect(SharedLinkTyped.invisible == (try points("invisible")))
        #expect(SharedLinkTyped.spaces == (try points("spaces")))
        #expect(SharedLinkTyped.dashes == (try points("dashes")))
        #expect(SharedLinkTyped.direction == (try points("direction")))
        #expect(SharedLinkTyped.separators == Set(try #require(join2["separators"] as? String).unicodeScalars.map(\.value)))
        #expect(SharedLinkTyped.numberDigits == join2["digits"] as? Int && SharedLinkTyped.checkDigits == join2["check_digits"] as? Int)
        for code in try #require(join2["codes_right"] as? [String]) {
            #expect(SharedLinkTyped.code(code) == .code(code), "\(code)")
        }
        for entry in try Self.entries(join2, "codes_with_a_fault") {
            let code = try #require(entry["code"] as? String)
            if case .code = SharedLinkTyped.code(code) { Issue.record("\(entry["fault"] ?? "?"): \(code) is taken") }
        }
    }

    /// **The number and the check are the vectors'** (sections 3 and 5b): from `ts`, `K` and `r_d`, the 8 and 4 bytes of
    /// HKDF with `T2`, as unsigned big-endian numbers with zeros at the left, for the fixed inputs (whose check has a zero
    /// at its left), for `zero_at_left` (whose number has one) and for `changed_offer`. Bug: the label of `T1`, a
    /// little-endian read, or a lost zero at the left.
    @Test func theNumberAndTheCheckAreTheVectors() throws {
        let join2 = try Self.join2()
        #expect(SharedLinkJoinDigits.label == Data(try #require(join2["T2"] as? String).utf8))
        let inputs = try #require(join2["inputs"] as? [String: Any])
        let rD = try Self.bytes(inputs, "r_d")
        let zero = try #require(join2["zero_at_left"] as? [String: Any]), changed = try #require(join2["changed_offer"] as? [String: Any])
        let groups: [(String, [String: Any], Data)] = [("the fixed inputs", join2, rD),
                                                       ("zero_at_left", zero, try Self.bytes(zero, "r_d")),
                                                       ("changed_offer", changed, rD)]
        for (name, group, value) in groups {
            let ts = try Self.bytes(group, "ts"), k = try Self.bytes(group, "K")
            #expect(SharedLinkJoinDigits.number(ts: ts, k: k, rD: value) == group["number"] as? String, "\(name)")
            #expect(SharedLinkJoinDigits.check(ts: ts, k: k, rD: value) == group["check"] as? String, "\(name)")
        }
        #expect((join2["check"] as? String)?.first == "0" && (zero["number"] as? String)?.first == "0",
                "the vectors hold a zero at the left of the check and of the number")
    }
}
