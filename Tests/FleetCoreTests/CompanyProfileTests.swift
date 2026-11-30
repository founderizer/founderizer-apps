import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import FleetCore

/// The company's name and logo of Settings › General › Your profile (Founderizer for Teams, owner API 1.349): the field
/// Company as the hub counts and trims a name, and the logo's tile, which shows only a PNG that a member's app shows.
struct CompanyProfileTests {
    /// The field holds one line with no character that the hub refuses in a name (control, format, line and paragraph
    /// separators, private use, unassigned, and a character newer than the Unicode of the oldest hub's Python) and no
    /// white space before it, so that he never meets the hub's own words for a character that he cannot see. The bugs
    /// that it catches: a pasted line end or tab, a joiner inside an emoji, a soft hyphen, the Apple logo of the option
    /// key, or an emoji newer than Unicode 13.0 go to the hub, which refuses the whole name in its own English.
    @Test func theFieldHoldsOneLineWithNoCharacterThatTheHubRefuses() {
        #expect(CompanyProfile.fieldText("Example\nLabs") == "Example Labs")
        #expect(CompanyProfile.fieldText("Example\r\n\r\nLabs") == "Example Labs")
        #expect(CompanyProfile.fieldText("Example\tLabs") == "Example Labs")
        #expect(CompanyProfile.fieldText("Example\t\nLabs") == "Example Labs")
        #expect(CompanyProfile.fieldText("Example\u{2028}Labs\u{85}") == "Example Labs ")
        // a joiner goes, and the emoji's parts stay
        #expect(CompanyProfile.fieldText("Acme \u{1F469}\u{200D}\u{1F4BB}") == "Acme \u{1F469}\u{1F4BB}")
        #expect(CompanyProfile.fieldText("Ac\u{00AD}me\u{200B} Labs\u{2066}") == "Acme Labs")      // format characters
        #expect(CompanyProfile.fieldText("\u{F8FF}Acme\u{0007}\u{0378}") == "Acme")               // private use, control, unassigned
        // an emoji newer than Unicode 13.0, which a hub on Python 3.10 takes as unassigned, and one of 13.0
        #expect(CompanyProfile.fieldText("Acme \u{1FA77}\u{1FAE9}") == "Acme ")                   // Unicode 15.0 and 16.0
        #expect(CompanyProfile.fieldText("Acme \u{1FAE0}\u{1FAD6}") == "Acme \u{1FAD6}")          // 14.0 goes, 13.0 stays
        // what the hub keeps stays: a letter's mark, a flag, an emoji's form, a sign
        #expect(CompanyProfile.fieldText("Caf\u{0065}\u{0301} \u{1F1EA}\u{1F1F8} \u{2764}\u{FE0F} & Co.")
                == "Caf\u{0065}\u{0301} \u{1F1EA}\u{1F1F8} \u{2764}\u{FE0F} & Co.")
        // no white space before the name; the space after it stays while he types
        #expect(CompanyProfile.fieldText("  \u{3000}\tAcme  ") == "Acme  ")
        #expect(CompanyProfile.fieldText(" ") == "")
    }

    /// The field stops at 60 code points, as the hub counts them, in whole characters, and counts no white space before
    /// the name. The bugs that it catches: a count of the characters that a person sees lets through a name that the hub
    /// refuses; a cut inside a flag leaves half of it at the end of the name, which the hub keeps as a stray sign; a
    /// space before a pasted name takes the place of its last letter.
    @Test func theFieldStopsAt60CodePointsInWholeCharacters() {
        let a = { (count: Int) in String(repeating: "a", count: count) }
        #expect(CompanyProfile.fieldText(a(60)) == a(60))
        #expect(CompanyProfile.fieldText(a(70)) == a(60))
        // a flag is two code points: 59 letters and a flag are 61, so the flag stays out whole
        #expect(CompanyProfile.fieldText(a(59) + "\u{1F1EA}\u{1F1F8}") == a(59))
        #expect(CompanyProfile.fieldText(a(58) + "\u{1F1EA}\u{1F1F8}") == a(58) + "\u{1F1EA}\u{1F1F8}")
        // a keycap is three: it stays out whole after 58 letters
        #expect(CompanyProfile.fieldText(a(58) + "1\u{FE0F}\u{20E3}") == a(58))
        // a family's joiners go (the field keeps no format character), and its people are whole characters
        #expect(CompanyProfile.fieldText(a(58) + "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}")
                == a(58) + "\u{1F468}\u{1F469}")
        // a space and 60 letters, pasted: the 60 letters
        #expect(CompanyProfile.fieldText(" " + a(60)) == a(60))
    }

    /// Over 60 code points, the characters that he did not touch stay (those that the field's text and the new text
    /// have in common at their end, counted first, and at their start), and of his edit the field takes the whole
    /// characters that fit between them, or none: then the text stays as it was, and the field never gets shorter by an
    /// edit that adds. The bugs that it catches: a paste over a word in the middle of a long name cuts the name's end,
    /// out of his sight in a field narrower than the name; a paste over a whole word is lost while the word stays; a
    /// paste before his name that begins as his name does takes his name's start for its own and cuts it; a mark typed
    /// after a full field's last letter joins that letter and takes it away; a letter put into a full field drops its
    /// last letter; an edit that joins the first character after it (a half flag, a Malayalam letter that joins the next
    /// one) takes that character away.
    @Test func theFieldKeepsWhatHeDidNotTouchAndTakesWhatFitsOfHisEdit() {
        let a = { (count: Int) in String(repeating: "a", count: count) }
        let b = { (count: Int) in String(repeating: "b", count: count) }
        // a full field takes nothing more, in its middle, at its start or at its end
        let full = String(repeating: "ab", count: 30)
        #expect(CompanyProfile.fieldText(String(full.prefix(30)) + "X" + String(full.dropFirst(30)), was: full) == full)
        #expect(CompanyProfile.fieldText("X" + full, was: full) == full)
        #expect(CompanyProfile.fieldText(full + "X", was: full) == full)
        // a paste over a word in the middle of a long name: what fits goes there, and the name's end stays
        let long = a(20) + " word " + b(30)                                                   // 56 code points
        #expect(CompanyProfile.fieldText(a(20) + " Exampleszz " + b(30), was: long) == a(20) + " Examples " + b(30))
        // "Labs" selected whole, and a paste of more than 60 code points over it that ends with "Labs"
        let x = String(repeating: "x", count: 60)
        #expect(CompanyProfile.fieldText("Example " + x + " Labs", was: "Labs")
                == "Example " + String(repeating: "x", count: 48) + "Labs")
        #expect(CompanyProfile.fieldText("Example " + x + " Labs", was: "Example Labs")
                == "Example " + String(repeating: "x", count: 47) + " Labs")
        // a long paste before his name that begins as his name does, at its start or after its first word: his whole
        // name stays, and the paste's end goes
        let paste = "Acme Holdings International Group of Example Companies and Partners"
        #expect(CompanyProfile.fieldText(paste + "Acme Labs", was: "Acme Labs") == String(paste.prefix(51)) + "Acme Labs")
        let after = " International Holdings Group of Example Companies and Partners"
        #expect(CompanyProfile.fieldText("Acme" + after + " Labs", was: "Acme Labs") == "Acme" + String(after.prefix(51)) + " Labs")
        // an edit that would join the first character after it into its own: the text stays as it was
        let flag = a(58) + "\u{1F1EA}\u{1F1F8}"
        #expect(CompanyProfile.fieldText(a(58) + "XY\u{1F1EB}\u{1F1EA}\u{1F1F8}", was: flag) == flag)
        #expect(CompanyProfile.fieldText(a(59) + "X\u{0D4E}Z", was: a(59) + "Z") == a(59) + "Z")
        // a mark typed after a full field's last letter would join it: the field stays as it was
        #expect(CompanyProfile.fieldText(a(59) + "b\u{0301}", was: a(59) + "b") == a(59) + "b")
        // a flag put into the middle of a name of 59: it does not fit, and nothing goes
        let c = String(repeating: "c", count: 59)
        #expect(CompanyProfile.fieldText("ccc\u{1F1EA}\u{1F1F8}" + String(c.dropFirst(3)), was: c) == c)
        // an edit that fits in part but leaves the field shorter than it was: the field stays as it was
        let named = String(repeating: "x", count: 57) + "abc"
        #expect(CompanyProfile.fieldText(String(repeating: "x", count: 57) + "\u{1F1EA}\u{1F1F8}1\u{FE0F}\u{20E3}",
                                         was: named) == named)
        // a paste into an empty field, over the whole text, or at the end of a short name takes what fits
        #expect(CompanyProfile.fieldText(String(repeating: "d", count: 70), was: "") == String(repeating: "d", count: 60))
        #expect(CompanyProfile.fieldText(String(repeating: "d", count: 70), was: "Example Labs")
                == String(repeating: "d", count: 60))
        #expect(CompanyProfile.fieldText("Acme " + String(repeating: "d", count: 70), was: "Acme ")
                == "Acme " + String(repeating: "d", count: 55))
        // an edit that fits is his, whatever it was
        #expect(CompanyProfile.fieldText("Acme Labs", was: "Acme") == "Acme Labs")
    }

    /// **Each edit keeps what he did not touch, or leaves the text as it was** (a property, over 4,000 edits of a fixed
    /// seed, in a few tenths of a second): an old text that the field holds, a selection in it by code points, and his
    /// words in its place, of letters, a space, the halves of a flag, a joined emoji, a combining mark, a joiner, a
    /// Malayalam letter that joins the next one, a skin tone, a character that the hub refuses and a line end. For each,
    /// the field holds at most 60 code points; its text is a fixed point of the rule; a new line of 60 code points or
    /// fewer is the text, as he typed it; else it is the old text, or whole characters of the new line in their order
    /// that keep each code point that he did not touch (white space at the very start apart, which the field never
    /// holds). The bugs that it catches: a seam of the rule that nobody thought of, where an edit takes a character of
    /// his name away with no word; and a rule that refuses his everyday typing, which leaves the text as it was.
    @Test func eachEditKeepsWhatHeDidNotTouchOrLeavesTheTextAsItWas() {
        let pieces: [String] = ["a", "b", "Z", " ", "\u{1F1EA}", "\u{1F1F8}", "\u{1F468}\u{200D}\u{1F469}", "\u{0301}",
                                "\u{200D}", "\u{0D4E}", "\u{1F3FD}", "\u{200B}", "\n"]
        var random = Seeded(state: 20_261_126)
        func text(_ most: Int) -> [Unicode.Scalar] {
            let count = Int.random(in: 0...most, using: &random)
            return (0..<count).flatMap { _ in Array(pieces.randomElement(using: &random)!.unicodeScalars) }
        }
        var failures: [String] = []
        for _ in 0..<4000 {
            let old = CompanyProfile.fieldText(Self.string(text(70)))
            let scalars = Array(old.unicodeScalars)
            let from = Int.random(in: 0...scalars.count, using: &random)
            let to = Int.random(in: from...scalars.count, using: &random)
            let new = Self.string(scalars[..<from] + text(Bool.random(using: &random) ? 4 : 70) + scalars[to...])
            let result = CompanyProfile.fieldText(new, was: old)
            var untouched = Array(scalars[..<from]) + Array(scalars[to...])
            while let first = untouched.first, CompanyProfile.hubSpace.contains(first) { untouched.removeFirst() }
            let line = CompanyProfile.oneLine(new)
            let holds = result.unicodeScalars.count <= CompanyProfile.nameMost
                && CompanyProfile.fieldText(result, was: result) == result
                && (line.unicodeScalars.count > CompanyProfile.nameMost || result == line)
                && (result == old || Self.isSubsequence(Array(result), of: Array(line)))
                && (result == old || Self.isSubsequence(untouched, of: Array(result.unicodeScalars)))
            if !holds {
                failures.append([old, new, result].map { $0.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ") }
                    .joined(separator: " | "))
            }
        }
        #expect(failures.isEmpty, "\(failures.count) edits, the first: \(failures.prefix(2))")
    }

    /// A text of these code points.
    static func string<Scalars: Sequence>(_ scalars: Scalars) -> String where Scalars.Element == Unicode.Scalar {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// Each item of `part` is in `whole`, in its order.
    static func isSubsequence<Item: Equatable>(_ part: [Item], of whole: [Item]) -> Bool {
        var at = 0
        for item in whole where at < part.count && item == part[at] { at += 1 }
        return at == part.count
    }

    /// A random generator of a fixed seed (SplitMix64): each run walks the same edits.
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// The save trims the name at both ends as the hub does, and nothing inside; white space alone is no name. Apple's
    /// set of white space also holds U+200B, which the hub's `str.strip` keeps: a name with U+200B at an end reaches the
    /// hub without it, a shorter name that the hub takes. The bug that it catches: a name with a space or a separator
    /// at an end that the app sends and the hub trims, so that the row and the hub hold two values.
    @Test func theSaveTrimsTheNameAtBothEnds() {
        #expect(CompanyProfile.sentName("  Example Labs \u{3000}") == "Example Labs")
        #expect(CompanyProfile.sentName("\u{A0}Example Labs\u{1F}\t") == "Example Labs")
        #expect(CompanyProfile.sentName("Example  Labs") == "Example  Labs")
        #expect(CompanyProfile.sentName("Example Labs\u{200B}") == "Example Labs")
        #expect(CompanyProfile.sentName(" \t\u{2003} ") == "")
        #expect(CompanyProfile.sentName("") == "")
    }

    /// **The large logo goes only beside a small one, and only to a hub that takes it** (owner API 1.398): `png128` with
    /// `png` data and a large picture, to a hub whose features of that send name `company_large`; to any other hub the
    /// small one alone, as before; and a removal (`png` null) never carries `png128`, which the hub refuses. The bugs
    /// that it catches: a hub of before refuses the whole write for an unknown field, so his logo never saves there; and
    /// the hub refuses the trash's write, so the trash does nothing.
    @Test func theLargeLogoGoesOnlyBesideASmallOneToAHubThatTakesIt() {
        let small = Data([0x89, 0x50, 0x4E, 0x47, 0x01]), large = Data([0x89, 0x50, 0x4E, 0x47, 0x02])
        let takes = [CompanyProfile.feature, "company_large"], before = [CompanyProfile.feature]
        let both = CompanyProfileClient.logoFields(png: small, png128: large, features: takes)
        #expect(Set(both.keys) == ["png", "png128"])
        #expect(both["png"] as? String == small.base64EncodedString())
        #expect(both["png128"] as? String == large.base64EncodedString())
        let older = CompanyProfileClient.logoFields(png: small, png128: large, features: before)
        #expect(Set(older.keys) == ["png"] && older["png"] as? String == small.base64EncodedString(),
                "a hub that does not name company_large: the small one alone")
        #expect(Set(CompanyProfileClient.logoFields(png: small, png128: nil, features: takes).keys) == ["png"],
                "no large picture: the small one alone")
        let removal = CompanyProfileClient.logoFields(png: nil, png128: large, features: takes)
        #expect(Set(removal.keys) == ["png"] && removal["png"] is NSNull, "a removal: png null, and nothing else")
    }

    /// A PNG of `side` x `side` pixels, opaque noise when `busy`, else one colour.
    private static func png(side: Int, busy: Bool = false) throws -> Data {
        let context = try #require(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.3, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        if busy, let memory = context.data?.assumingMemoryBound(to: UInt8.self) {
            var seed: UInt32 = 12_345
            for at in 0..<(side * side * 4) where at % 4 != 3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                memory[at] = UInt8(truncatingIfNeeded: seed >> 24)
            }
        }
        let image = try #require(context.makeImage())
        let made = NSMutableData()
        let out = try #require(CGImageDestinationCreateWithData(made, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, nil)
        #expect(CGImageDestinationFinalize(out))
        return made as Data
    }

    private static func page(_ fields: [String: Any]) throws -> CompanyPage {
        try JSONDecoder().decode(CompanyPage.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    /// The tile draws the hub's PNG only when a member's app would show it too: a PNG of at most 12,288 bytes and 128
    /// pixels a side (decision D87 f). Bytes of another kind, or that do not read as base64, draw no tile and keep the
    /// name. The bugs that it catches: a hub answer of another shape takes the name away with the logo, and a large
    /// picture is decoded and drawn.
    @Test func theTileShowsOnlyAPNGThatAMembersAppShowsAndABadOneKeepsTheName() throws {
        let logo = try Self.png(side: 64)
        let shown = try Self.page(["db": "g-1", "name": "Example Labs", "logo": "0123456789abcdef",
                                   "png": logo.base64EncodedString()])
        #expect(shown == CompanyPage(db: "g-1", name: "Example Labs", logo: "0123456789abcdef", png: logo))
        #expect(CompanyProfile.logoImage(try #require(shown.png))?.width == 64)
        let none = try Self.page(["db": "g-1", "name": NSNull(), "logo": NSNull(), "png": NSNull()])
        #expect(none == CompanyPage(db: "g-1", name: nil, logo: nil, png: nil))
        // a png that is no base64: no tile, and the name stays
        let unread = try Self.page(["db": "g-1", "name": "Example Labs", "logo": "0123456789abcdef", "png": "not base64!"])
        #expect(unread.name == "Example Labs" && unread.png == nil)
        // bytes that a member's app does not show
        let busy = try Self.png(side: 120, busy: true)
        #expect(busy.count > CompanyProfile.logoMost)
        #expect(CompanyProfile.logoImage(busy) == nil)
        #expect(CompanyProfile.logoImage(try Self.png(side: 129)) == nil)
        #expect(CompanyProfile.logoImage(Data("GIF89a".utf8)) == nil)
        #expect(CompanyProfile.logoImage(try Self.png(side: 128)) != nil)
        // an answer with no generation is no page
        #expect(throws: (any Error).self) { try Self.page(["name": "Example Labs"]) }
    }
}
