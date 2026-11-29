import CryptoKit
import Foundation

/// **The join's digits** (a-join-wire.md v21, sections 3 and 5b): the number that the owner types and the 4 digits of the
/// check that the person types, which both ends make after `accept` from `ts`, `K` and the device's `r_d`. Chat and
/// files' piece a2 pins them in the shared vectors' group `join2` (`number`, `check`, `zero_at_left`), which the hub's
/// `teams_links.py` holds too.
public enum SharedLinkJoinDigits {
    /// `T2`, the start of each label of the join: the ASCII text `fz-link/2 `, with its one space at the end.
    public static let label = Data("fz-link/2 ".utf8)

    /// The number of an ask: the first 8 bytes of `HKDF(salt=ts, ikm=K, info=T2 ‖ "number" ‖ r_d)`, mod 10,000,000,000.
    public static func number(ts: Data, k: Data, rD: Data) -> String {
        digits(ts: ts, k: k, rD: rD, word: "number", length: 8, count: SharedLinkTyped.numberDigits)
    }

    /// The check of a join: the first 4 bytes of `HKDF(salt=ts, ikm=K, info=T2 ‖ "confirm" ‖ r_d)`, mod 10,000.
    public static func check(ts: Data, k: Data, rD: Data) -> String {
        digits(ts: ts, k: k, rD: rD, word: "confirm", length: 4, count: SharedLinkTyped.checkDigits)
    }

    /// The bytes as an unsigned big-endian number, mod 10 to the power of `count`, with zeros at the left.
    static func digits(ts: Data, k: Data, rD: Data, word: String, length: Int, count: Int) -> String {
        let bytes = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: k), salt: ts, info: label + Data(word.utf8) + rD,
                                           outputByteCount: length).withUnsafeBytes { Data($0) }
        let value = bytes.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        var modulus: UInt64 = 1
        for _ in 0..<count { modulus *= 10 }
        let text = String(value % modulus)
        return String(repeating: "0", count: count - text.count) + text
    }
}
