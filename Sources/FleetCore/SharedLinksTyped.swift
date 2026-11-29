import Foundation

/// **The typed forms of the join** (a-join-wire.md v17, section 3; B9 design 10.26, point 1): what a person types or
/// pastes, read in one way on the Mac and the iPhone, as the hub's `teams_links.py` and the PC read it. Chat and files'
/// piece a2 pins each rule in the shared vectors' group `join2` (`typed`, `typed_numbers`, `typed_checks`), and the
/// tests hold these constants and functions to those entries; nothing here comes from the design's words alone.
///
/// Each text is read as Unicode code points (`unicodeScalars`, never `Character`, which joins a letter and a mark after
/// it). Only `a` to `z` become upper case, by their code points: never `uppercased()`, which maps other letters too (a
/// full-width letter, `ß`). Every list is a fixed list of code points, so each end computes the same with no table of
/// Unicode.
public enum SharedLinkTyped {
    /// The 20 letters of a code (no vowel and no Y), in their order: a letter's place gives the check letter.
    public static let alphabet: [Unicode.Scalar] = Array("BCDFGHJKLMNPQRSTVWXZ".unicodeScalars)
    /// The weights of the code's first 7 letters: the check letter has the place (Σ weight × place) mod 20.
    public static let weights = [3, 1, 7, 9, 11, 17, 13]
    /// Step 0: a text that holds one of these direction controls is a fault (the screen could show its letters in
    /// another order than the text has).
    public static let direction: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066,
                                                0x2067, 0x2068, 0x2069]
    /// Step 1: the characters that do not count. Invisible ones (the clean text has none of them), spaces and dashes
    /// (the reduced text has none of the three lists).
    public static let invisible: Set<UInt32> = [0x00AD, 0x200B, 0x200C, 0x200D, 0x2060, 0xFEFF]
    public static let spaces: Set<UInt32> = [0x000A, 0x000C, 0x000D, 0x001C, 0x001D, 0x001E, 0x0020, 0x0085, 0x00A0, 0x1680,
                                             0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009,
                                             0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
    public static let dashes: Set<UInt32> = [0x002D, 0x058A, 0x05BE, 0x1400, 0x1806, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014,
                                             0x2015, 0x2212, 0x2E17, 0x2E1A, 0x2E3A, 0x2E3B, 0x2E40, 0x2E5D, 0x301C, 0x3030,
                                             0x30A0, 0xFE31, 0xFE32, 0xFE58, 0xFE63, 0xFF0D]
    /// Step 3: the one character at most that can stand between the two groups of a code inside a pasted message.
    public static let separators: Set<UInt32> = [0x0020, 0x00A0, 0x002D, 0x2010, 0x2011, 0x2012, 0x2013, 0x2014, 0x2212]
    /// The digits of a typed number (the owner's answer to q29) and of the check (section 5b).
    public static let numberDigits = 10, checkDigits = 4

    /// What a typed or pasted code is.
    public enum Code: Equatable, Sendable {
        /// The code: 8 upper-case letters with a right check letter. It goes on to `find`.
        case code(String)
        /// A typing fault: the line "This code has a typing fault. Check it.", and no call goes out.
        case fault
        /// The text is not whole yet: nothing shows.
        case short
    }

    /// **The typed code** (section 3, steps 0 to 3): a direction control is a fault; else the typed form, when the
    /// reduced text has 8 code letters or fewer (fewer is `short`); else the rule for a pasted message, on the clean text:
    /// each candidate with a right check letter must give the same code.
    public static func code(_ text: String) -> Code {
        let scalars = Array(text.unicodeScalars)
        if scalars.contains(where: { direction.contains($0.value) }) { return .fault }
        let clean = scalars.filter { !invisible.contains($0.value) }
        let reduced = clean.filter { !spaces.contains($0.value) && !dashes.contains($0.value) }
        if reduced.count <= 8, reduced.allSatisfy(isCodeLetter) {
            guard reduced.count == 8 else { return .short }
            let code = reduced.map(upper)
            return rightCheckLetter(code) ? .code(String(String.UnicodeScalarView(code))) : .fault
        }
        var found: Set<String> = []
        for start in clean.indices {
            if start > 0, isASCIILetterOrDigit(clean[start - 1]) { continue }
            guard let first = letters(clean, from: start) else { continue }
            var next = start + 4
            if next < clean.count, separators.contains(clean[next].value) { next += 1 }
            guard let second = letters(clean, from: next) else { continue }
            if next + 4 < clean.count, isASCIILetterOrDigit(clean[next + 4]) { continue }
            let code = first + second
            if rightCheckLetter(code) { found.insert(String(String.UnicodeScalarView(code))) }
        }
        return found.count == 1 ? .code(found.first!) : .fault
    }

    /// **The typed number** (section 3): the reduced text of step 1, which must be exactly 10 ASCII digits; nil for each
    /// other text (9 or 11 digits, a letter, a digit of another script), which counts no wrong try.
    public static func number(_ typed: String) -> String? { digits(typed, count: numberDigits) }

    /// **The check's 4 digits** (sections 3 and 5b), in the same form as a number: nil for a value of another form,
    /// which counts no wrong value.
    public static func check(_ typed: String) -> String? { digits(typed, count: checkDigits) }

    // ------------------------------------------------------------------------------------------- inside

    static func digits(_ typed: String, count: Int) -> String? {
        let reduced = typed.unicodeScalars.filter {
            !invisible.contains($0.value) && !spaces.contains($0.value) && !dashes.contains($0.value)
        }
        guard reduced.count == count, reduced.allSatisfy({ (0x30...0x39).contains($0.value) }) else { return nil }
        return String(String.UnicodeScalarView(reduced))
    }

    /// One of the 20 letters, in upper or lower case, as an ASCII character.
    static func isCodeLetter(_ scalar: Unicode.Scalar) -> Bool { alphabet.contains(upper(scalar)) }

    /// `a` to `z` as `A` to `Z`, by their code points; each other character as it is.
    static func upper(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (0x61...0x7A).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0x20)! : scalar
    }

    static func isASCIILetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        (0x41...0x5A).contains(scalar.value) || (0x61...0x7A).contains(scalar.value) || (0x30...0x39).contains(scalar.value)
    }

    /// The 4 code letters at `start`, in upper case, or nil.
    static func letters(_ scalars: [Unicode.Scalar], from start: Int) -> [Unicode.Scalar]? {
        guard start + 4 <= scalars.count else { return nil }
        let four = scalars[start..<start + 4]
        return four.allSatisfy(isCodeLetter) ? four.map(upper) : nil
    }

    /// True for 8 upper-case code letters whose last is the check letter of the first 7.
    static func rightCheckLetter(_ code: [Unicode.Scalar]) -> Bool {
        guard code.count == 8 else { return false }
        var sum = 0
        for (weight, letter) in zip(weights, code.prefix(7)) {
            guard let place = alphabet.firstIndex(of: letter) else { return false }
            sum += weight * place
        }
        return alphabet[sum % alphabet.count] == code[7]
    }
}
