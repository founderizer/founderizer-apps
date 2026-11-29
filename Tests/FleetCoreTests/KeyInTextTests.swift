import Foundation
import Testing
@testable import FleetCore

/// **Every part of a text that looks like a key** (`KeyInText.all`). A knowledge file's box asks only about a key that
/// an edit adds to the file, so it compares the key-like parts of its text with those of the hub's text. The bug that
/// this catches: a reading that gives only the first part, or the same key twice as its shape and as a run, so a key
/// that he adds after one that the file holds already is saved with no question, or a file's own key reads as new.
struct KeyInTextTests {
    /// Made-up keys with the shapes of real ones, each in two parts so that no scan of the repository takes it for a key.
    private static let stripe = "sk_test_" + "EXAMPLEexample0123456789"
    /// Its body reads as random too, so the run that it is would count it a second time.
    private static let github = "ghp_" + "Z3nB6yH1cF5jD0sGe4Ua9Q7vK2mX9pL4tR8w"
    /// A run with no shape of its own that reads as random.
    private static let run = "Q7vK2mX9pL4" + "tR8wZ3nB6yH1cF5jD0sGe4U"

    @Test func everyKeyLikePartIsReadOnceInTheOrderOfTheText() {
        let text = "Old: \(Self.stripe). New: \(Self.github). Token=\(Self.run) and a name, camelCaseName, stays."
        #expect(KeyInText.all(in: text).map(String.init) == [Self.stripe, Self.github, Self.run])
        // each part stands where it is in the text, so the part alone can be cut out of it
        if let second = KeyInText.all(in: text).dropFirst().first {
            #expect(text[second.startIndex..<second.endIndex] == Self.github)
        }
        // the first of them is the one that `first(in:)` finds
        #expect(KeyInText.first(in: text).map { String(text[$0]) } == Self.stripe)
        #expect(KeyInText.all(in: "The launch is on Monday, at https://example.com/a/9f86d081884c7d659a2feaa0c55ad015.").isEmpty)
        // the GitHub shape comes after Stripe's in the list of shapes and first in the text: the merge keeps the text's
        // order, so the run of the GitHub key's body overlaps it (Reader A, 28 November 2026)
        let later = "New: \(Self.github). Old: \(Self.stripe)."
        #expect(KeyInText.all(in: later).map(String.init) == [Self.github, Self.stripe])
    }

    /// A made-up signed token in the shape of a real one, in parts.
    private static let token = "eyJ" + "hbGciOiJIUzI1NiJ9" + "." + "eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0" + "."
        + "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
    /// The shared pattern of a signed token, each part of 8 to 4,096 letters, as the three copies of the rule hold it.
    private static let plainToken = try! NSRegularExpression(
        pattern: #"\beyJ[A-Za-z0-9_-]{8,4096}\.eyJ[A-Za-z0-9_-]{8,4096}\.[A-Za-z0-9_-]{8,4096}"#)
    /// The private key's shape before its walk: in a text of the first plane, ICU's code points are its UTF-16 units.
    private static let plainPrivateKey = try! NSRegularExpression(
        pattern: #"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----(?:[\s\S]{0,20000}?-----END (?:[A-Z0-9]+ )*PRIVATE KEY-----)?"#)

    /// The places of a text's parts, in UTF-16 units.
    private static func places(_ text: String) -> [NSRange] {
        KeyInText.all(in: text).map { NSRange($0.startIndex..<$0.endIndex, in: text) }
    }

    /// Texts of signed tokens' starts, parts and marks, and of private keys' lines, from a fixed sequence: runs of
    /// letters at each limit of a token's part, starts inside a run, and 20,000 units around a private key's bound.
    private static func walkTexts() -> [String] {
        var seed: UInt64 = 20_261_128
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % bound
        }
        let letters = KeyInTextVectorsTests.letters, header = KeyInTextVectorsTests.header
        let end = KeyInTextVectorsTests.endLine
        let lengths = [7, 8, 9, 4_095, 4_096, 4_097, 5_000]
        // U+E000 stands for a lone first half of a pair (below)
        let befores: [String] = [" ", "-", "_", ".", "a", "\u{00E9}", "\u{0301}", "", "\u{1D400}", "\u{1F600}", "\u{FF9E}",
                                 "\u{E000}"]
        let marks: [String] = [".", " ", "-", "\n"]
        let middles: [String] = [".eyJ", ".", "-eyJ"], afters: [String] = [".", " ", "-"]
        let edges: [String] = [" ", "-", "."]
        func part() -> String { letters(lengths[next(lengths.count)]) }
        func pick(_ items: [String]) -> String { items[next(items.count)] }
        let pieces: [() -> String] = [
            { pick(befores) + "eyJ" },
            { part() }, { ".eyJ" + part() }, { "-eyJ" + part() },
            { ["eyJ", part(), pick(middles), part(), pick(afters), part()].joined() },
            // a whole token after a boundary, whose parts are at their limits: about 1 in 3 is a token
            { [pick(edges), "eyJ", part(), ".eyJ", part(), ".", part()].joined() },
            { [pick(edges), "eyJ", part(), ".eyJ", part(), ".", part()].joined() },
            { [pick(edges), "eyJ", part(), ".eyJ", part(), ".", part()].joined() },
            { pick(marks) },
            { header }, { end },
            { [header, "\n", letters(19_994 + next(11)), "\n", end].joined() },
        ]
        return (0..<300).map { _ in
            let text = (0..<1 + next(8)).map { _ in pieces[next(pieces.count)]() }.joined()
            guard text.contains("\u{E000}") else { return text }
            // no Swift string of its own holds a lone half of a pair, so this text is an NSString's, as a text view's is
            let units = text.utf16.map { $0 == 0xE000 ? 0xD800 : $0 }
            return NSString(characters: units, length: units.count) as String
        }
    }

    /// The texts from a fixed sequence (`walkTexts`), made once for the tests that read them.
    private static let generated = walkTexts()

    /// Each text of the vectors file: its texts, the texts at the walks' limits, and the saved forms.
    private static let vectorTexts = KeyInTextVectorsTests.texts.map(\.text) + KeyInTextVectorsTests.limits.map(\.text)
        + KeyInTextVectorsTests.saved.map { KeyInText.savedForm($0.text) }

    /// **The walks of a signed token and of a private key find what a plain search of their shapes finds** (the
    /// follow-ups of 28 November 2026): the token's walk on each text of the vectors file and from a fixed sequence,
    /// and `all(in:)` and `first(in:)` on the texts of the first plane among those at the walks' limits and those from
    /// the sequence, which hold no other key-like part (outside the first plane ICU counted the old private key's bound
    /// in code points). The bugs that this catches: a skip after a failed try that leaves out a start that a plain
    /// search finds (the old skip went on at the end of the run also after a first part of more than 4,096 letters,
    /// and a skip to 4,096 before it leaves out a first part of 4,096 letters), a token's part with no top, a start
    /// after a pair, a half of a pair or a joiner read otherwise, and a private key's bound of 20,000 read as less.
    @Test func theWalksFindWhatAPlainSearchOfTheirShapesFinds() {
        var tokens = 0, keys = 0, differ: [String] = []
        for text in Self.vectorTexts + Self.generated {
            let whole = NSRange(location: 0, length: (text as NSString).length)
            let tokenFinds = Self.plainToken.matches(in: text, range: whole).map(\.range)
            if KeyInText.shapeFinds(in: KeyInText.units(text)).last != tokenFinds { differ.append(String(text.prefix(40))) }
        }
        let limits = KeyInTextVectorsTests.limits.map(\.text)
        for text in (limits + Self.generated) where text.utf16.count == text.unicodeScalars.count {
            let whole = NSRange(location: 0, length: (text as NSString).length)
            let keyFinds = Self.plainPrivateKey.matches(in: text, range: whole).map(\.range)
            let tokenFinds = Self.plainToken.matches(in: text, range: whole).map(\.range)
            tokens += tokenFinds.count
            keys += keyFinds.count
            // a token that overlaps a private key is no part of its own
            let own = tokenFinds.filter { token in !keyFinds.contains { NSIntersectionRange($0, token).length > 0 } }
            let parts = (keyFinds + own).sorted { $0.location < $1.location }
            if Self.places(text) != parts || KeyInText.first(in: text).map({ NSRange($0, in: text) }) != parts.first {
                differ.append(String(text.prefix(40)))
            }
        }
        #expect(differ.isEmpty, "the walks and a plain search differ in \(differ.count) texts: \(differ.prefix(3))")
        // a copy of the sequence in Python finds about 115 tokens and 205 private keys in the texts of the first plane
        #expect(tokens > 60 && keys > 100, "the texts hold tokens and private keys: \(tokens), \(keys)")
    }

    /// **The first part of a text is the first part of all its parts** (Readers A and B, 28 November 2026): on each text
    /// of the vectors file and from the fixed sequence. `first(in:)` took the first find of any shape, also one that
    /// `all(in:)` leaves out because it overlaps a find of a shape before it in the list, and "Save it as a secret" cuts
    /// what `first(in:)` gives, while the hub reads the vectors' `found` as the first of the parts that it hashes.
    @Test func theFirstPartIsTheFirstOfAllParts() {
        let differ = (Self.vectorTexts + Self.generated).filter { text in
            KeyInText.first(in: text).map { NSRange($0, in: text) } != Self.places(text).first
        }
        #expect(differ.isEmpty, "first(in:) is not all(in:)'s first part in \(differ.count) texts: \(differ.prefix(3).map { $0.prefix(40) })")
    }

    /// **A token after a long run of a token's letters is found** (the follow-ups of 28 November 2026): ICU's backtrack
    /// stack overflowed at about 100,000 letters after " eyJ" with no ".", and NSRegularExpression then found no token in
    /// the whole text, which the hub found. The bug that this catches: a plain search of a token with no top. The walk
    /// tries that start once, so a token with no top alone does not fail here: the vectors' parts of 4,097 letters hold
    /// the top.
    @Test func aTokenAfterALongRunOfItsLettersIsFound() {
        let text = " eyJ" + String(repeating: "a", count: 400_000) + " " + Self.token
        let place = NSRange(location: 400_005, length: Self.token.utf16.count)
        #expect(KeyInText.first(in: text).map { NSRange($0, in: text) } == place)
        #expect(Self.places(text) == [place])
    }

    /// **A key after a long run of its shape's letters is found** (Reader A, 28 November 2026): ICU ran a shape's
    /// `[set]{n,}` with one frame on its backtrack stack for each letter, so after some 350,000 to 600,000 letters of
    /// one shape's run the stack overflowed, and NSRegularExpression then gave no find of that shape in the whole text,
    /// which the hub found. The bug that this catches: a shape written `[set]{n,}` again. Each key is looked for in its
    /// own shape's finds (`shapeFinds`, by its place in `patterns`), not in `all(in:)`: a key whose letters read as random
    /// is also a run, so `all(in:)` found the GitHub key after its shape had overflowed (Reader A of the readers' round).
    /// Each of the 11 shapes written `[set]{n}[set]*` has its case.
    @Test func aKeyAfterALongRunOfItsShapesLettersIsFound() {
        let letters = String(repeating: "a", count: 600_000)
        // the place of each shape in `shapeFinds`: 0 is the private key, 1 to 13 are `patterns`, 14 the signed token
        let keys: [(shape: Int, start: String, key: String)] = [
            (1, "sk-", "sk-" + "abcdefghijklmnopqrstuvwxyz0123"), (1, "sk-ant-", "sk-ant-" + "api03-abcdefghijklmnopqrstuvwxyz"),
            (2, "sk_live_", "sk_live_" + "EXAMPLEexample0123456789"), (3, "whsec_", "whsec_" + "EXAMPLEexample0123456789"),
            (4, "ghp_", Self.github), (5, "github_pat_", "github_pat_" + "11EXAMPLE0example0EXAMPLE0example0EXAMPLE0ex"),
            (6, "glpat-", "glpat-" + "EXAMPLEexample01234567"), (7, "xoxb-", "xoxb-" + "1234567890-EXAMPLEexample"),
            (8, "xapp-", "xapp-" + "1-EXAMPLE-0123456789"),
            (11, "SG.", "SG." + "abcdefghijklmnopqrst" + "." + "abcdefghijklmnopqrst"),
            (12, "hf_", "hf_" + "EXAMPLEexampleEXAMPLEex"), (13, "xai-", "xai-" + "EXAMPLEexampleEXAMPLEexample0123"),
        ]
        for (shape, start, key) in keys {
            let text = " " + start + letters + " " + key
            let place = NSRange(location: text.utf16.count - key.utf16.count, length: key.utf16.count)
            let finds = KeyInText.shapeFinds(in: KeyInText.units(text))
            #expect(finds[shape].contains(place), "the key after 600,000 letters after \(start), by its own shape")
            #expect(Self.places(text).contains(place), "the key after 600,000 letters after \(start), as a part")
        }
    }

    /// **A megabyte of a shape's starts is read in seconds, not minutes** (the follow-ups of 28 November 2026): a plain
    /// search of a signed token tried each "eyJ" of a long run against the rest of the run (" " + "eyJ-" x 10,000 took
    /// 8.7 s, and a megabyte minutes), the lazy search of a private key read up to 20,000 units after each header
    /// (a megabyte of headers with no END line took 10.15 s for each call), a try that copies the whole text costs its
    /// length for each start, and a check of each find against each find before it costs the square of their count (a
    /// megabyte of keys and runs mixed is about 43,000 parts). Each call has its own bound: the walks take about 0.4 s
    /// for each, and the Mac is shared and busy.
    @Test func aMegabyteOfStartsIsReadInSeconds() {
        let header = KeyInTextVectorsTests.header + "\n"
        let pieces: [String] = [" ", "sk_live_" + "abcdefghijklmnop", " ", "xoxb-" + "1234567890", " ",
                                "AKIA" + "IOSFODNN7EXAMPLE", " ", Self.run]
        let mixed = pieces.joined()
        func repeated(_ piece: String) -> String { String(repeating: piece, count: (1 << 20) / piece.utf16.count + 1) }
        for text in [repeated("eyJ-"), repeated(header), repeated(" eyJabcdefgh"), repeated(mixed)] {
            var count = 0
            let first = ContinuousClock().measure { _ = KeyInText.first(in: text) }
            let all = ContinuousClock().measure { count = KeyInText.all(in: text).count }
            #expect(first < .seconds(4) && all < .seconds(4), "\(text.prefix(12).debugDescription): \(first), \(all)")
            if text.hasPrefix(header) { #expect(count == text.utf16.count / header.utf16.count, "each header alone") }
            if text.hasPrefix(mixed) { #expect(count == 4 * (text.utf16.count / mixed.utf16.count), "each key and run") }
        }
    }

    /// **A private key's bound counts UTF-16 units, as the hub and the PC count them** (the validator's N2, 28 November
    /// 2026): ICU counted the lazy part of the old shape in code points, so 10,001 emoji (20,002 units) between a header
    /// and its last line were one key on the Mac and the header alone at the hub, which then refused his "Keep it".
    @Test func aPrivateKeysBoundCountsUTF16Units() {
        let header = KeyInTextVectorsTests.header, end = KeyInTextVectorsTests.endLine
        func lengths(_ between: String) -> [Int] { KeyInText.all(in: header + between + end).map(\.utf16.count) }
        let whole = header.utf16.count + 20_000 + end.utf16.count
        #expect(lengths(String(repeating: "\u{1F600}", count: 10_000)) == [whole])
        #expect(lengths(String(repeating: "\u{1F600}", count: 10_001)) == [header.utf16.count])
        #expect(lengths(String(repeating: "a", count: 20_000)) == [whole])
        #expect(lengths(String(repeating: "a", count: 20_001)) == [header.utf16.count])
    }
}
