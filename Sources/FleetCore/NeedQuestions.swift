import Foundation

/// **One question of a card with steps** (owner feature `need_steps`, owner API 1.404; the owner's "B: steps" of 28
/// November 2026, with his note "For the same question, one card can be enough... sometimes the agent has multiple
/// questions and answers, so there are too many options!", and his "Yes, build it" of the same day to the pictures of
/// the other places). One card holds two or three questions of one job, which he answers one after the other: the
/// change happens only at his last press. The hub gives each question as `OwnerNeed.steps` holds it:
///
/// - `label`: one or two words beside its mark over the title ("Add", "Name"), which the hub puts before the answer's
///   line of that question ("Name: Nico").
/// - `question`: what it asks. The first one's is the card's title.
/// - `options` and `recommended`: its answers, as an item's own (the first one's are the item's `options` and
///   `recommended`).
/// - `ends`: on the first question only, its options that end the card (No), in the options' own words.
///
/// No type here is named after a step: on the Mac `NeedStep`, `onStep` and `StepKeys` mean the request at hand.
public struct NeedQuestion: Decodable, Equatable, Sendable {
    public let label: String
    public let question: String?
    public let options: [String]
    public let recommended: String?
    public let ends: [String]?

    /// The most questions of one card (the hub's `STEPS_MOST`).
    public static let most = 3

    /// The option at `index` ends the card: an option of the first question that the hub names in `ends` (No).
    public func endsCard(_ index: Int) -> Bool {
        options.indices.contains(index) && (ends ?? []).contains(options[index])
    }

    /// The index of the option that the agent recommends, where the hub names its badge (`need_recommended`); nil
    /// where none has it, as `OwnerNeed.recommendedRow` reads an item's.
    public func recommendedOption(features: [String]?) -> Int? {
        guard features?.contains(NeedRecommended.feature) == true,
              let words = recommended?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty else { return nil }
        return options.firstIndex(of: words)
    }

    /// **The option whose words he typed**, by the hub's compare (`words`), or nil: his own apps send such words as
    /// that option's press (design section 2), so he never meets the hub's refusal of an option's words as an answer.
    public func option(typed: String) -> Int? {
        let said = Self.words(typed)
        guard !said.isEmpty else { return nil }
        return options.firstIndex { Self.words($0) == said }
    }

    /// **Words as the hub compares them** (`hub.door_answer_words`): their letters and digits in one case, with one
    /// space where marks, quotes, underscores or spaces stood between them, and none at either end. Words with no
    /// letter or digit are "". The one case is Python's `casefold`, code point by code point: its fold where it is not
    /// lowercasing (`folds`: "Straße" is "strasse", "ﬁle" is "file", "µs" is "μs"), else the lowercase. The shared
    /// vectors (`app/vectors/answer-words.json`) hold the hub's own answers.
    public static func words(_ text: String) -> String {
        var out = "", gap = false
        for original in text.unicodeScalars {
            for scalar in (folds[original.value] ?? String(original).lowercased()).unicodeScalars {
                switch scalar.properties.generalCategory {
                case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .decimalNumber, .letterNumber, .otherNumber:
                    if gap, !out.isEmpty { out.append(" ") }
                    gap = false
                    out.unicodeScalars.append(scalar)
                default:
                    gap = true
                }
            }
        }
        return out
    }

    /// **Python's `casefold` where it is not lowercasing**, by code point: 297 of them in Unicode 15.0 (Python 3.12),
    /// among them ß, ſ, ς, µ, the ligatures ﬀ to ﬆ, Greek with ypogegrammeni and Cherokee. Made with Python as
    /// `{c: c.casefold() for c in map(chr, range(0x110000)) if c.casefold() != c.lower()}`, written below as
    /// "<code point>=<the code points of its fold>" in hexadecimal.
    static let folds: [UInt32: String] = {
        var table: [UInt32: String] = [:]
        for entry in foldsText.split(separator: ",") {
            let parts = entry.split(separator: "=")
            guard parts.count == 2, let code = UInt32(parts[0], radix: 16) else { continue }
            let scalars = parts[1].split(separator: " ").compactMap { UInt32($0, radix: 16).flatMap { Unicode.Scalar($0) } }
            table[code] = String(String.UnicodeScalarView(scalars))
        }
        return table
    }()

    private static let foldsText: String = ([
        "B5=3BC,DF=73 73,149=2BC 6E,17F=73,1F0=6A 30C,345=3B9,390=3B9 308 301,3B0=3C5 308 301,3C2=3C3,",
        "3D0=3B2,3D1=3B8,3D5=3C6,3D6=3C0,3F0=3BA,3F1=3C1,3F5=3B5,587=565 582,13A0=13A0,13A1=13A1,13A2=13A2,",
        "13A3=13A3,13A4=13A4,13A5=13A5,13A6=13A6,13A7=13A7,13A8=13A8,13A9=13A9,13AA=13AA,13AB=13AB,13AC=13AC,",
        "13AD=13AD,13AE=13AE,13AF=13AF,13B0=13B0,13B1=13B1,13B2=13B2,13B3=13B3,13B4=13B4,13B5=13B5,13B6=13B6,",
        "13B7=13B7,13B8=13B8,13B9=13B9,13BA=13BA,13BB=13BB,13BC=13BC,13BD=13BD,13BE=13BE,13BF=13BF,13C0=13C0,",
        "13C1=13C1,13C2=13C2,13C3=13C3,13C4=13C4,13C5=13C5,13C6=13C6,13C7=13C7,13C8=13C8,13C9=13C9,13CA=13CA,",
        "13CB=13CB,13CC=13CC,13CD=13CD,13CE=13CE,13CF=13CF,13D0=13D0,13D1=13D1,13D2=13D2,13D3=13D3,13D4=13D4,",
        "13D5=13D5,13D6=13D6,13D7=13D7,13D8=13D8,13D9=13D9,13DA=13DA,13DB=13DB,13DC=13DC,13DD=13DD,13DE=13DE,",
        "13DF=13DF,13E0=13E0,13E1=13E1,13E2=13E2,13E3=13E3,13E4=13E4,13E5=13E5,13E6=13E6,13E7=13E7,13E8=13E8,",
        "13E9=13E9,13EA=13EA,13EB=13EB,13EC=13EC,13ED=13ED,13EE=13EE,13EF=13EF,13F0=13F0,13F1=13F1,13F2=13F2,",
        "13F3=13F3,13F4=13F4,13F5=13F5,13F8=13F0,13F9=13F1,13FA=13F2,13FB=13F3,13FC=13F4,13FD=13F5,1C80=432,",
        "1C81=434,1C82=43E,1C83=441,1C84=442,1C85=442,1C86=44A,1C87=463,1C88=A64B,1E96=68 331,1E97=74 308,",
        "1E98=77 30A,1E99=79 30A,1E9A=61 2BE,1E9B=1E61,1E9E=73 73,1F50=3C5 313,1F52=3C5 313 300,",
        "1F54=3C5 313 301,1F56=3C5 313 342,1F80=1F00 3B9,1F81=1F01 3B9,1F82=1F02 3B9,1F83=1F03 3B9,",
        "1F84=1F04 3B9,1F85=1F05 3B9,1F86=1F06 3B9,1F87=1F07 3B9,1F88=1F00 3B9,1F89=1F01 3B9,1F8A=1F02 3B9,",
        "1F8B=1F03 3B9,1F8C=1F04 3B9,1F8D=1F05 3B9,1F8E=1F06 3B9,1F8F=1F07 3B9,1F90=1F20 3B9,1F91=1F21 3B9,",
        "1F92=1F22 3B9,1F93=1F23 3B9,1F94=1F24 3B9,1F95=1F25 3B9,1F96=1F26 3B9,1F97=1F27 3B9,1F98=1F20 3B9,",
        "1F99=1F21 3B9,1F9A=1F22 3B9,1F9B=1F23 3B9,1F9C=1F24 3B9,1F9D=1F25 3B9,1F9E=1F26 3B9,1F9F=1F27 3B9,",
        "1FA0=1F60 3B9,1FA1=1F61 3B9,1FA2=1F62 3B9,1FA3=1F63 3B9,1FA4=1F64 3B9,1FA5=1F65 3B9,1FA6=1F66 3B9,",
        "1FA7=1F67 3B9,1FA8=1F60 3B9,1FA9=1F61 3B9,1FAA=1F62 3B9,1FAB=1F63 3B9,1FAC=1F64 3B9,1FAD=1F65 3B9,",
        "1FAE=1F66 3B9,1FAF=1F67 3B9,1FB2=1F70 3B9,1FB3=3B1 3B9,1FB4=3AC 3B9,1FB6=3B1 342,1FB7=3B1 342 3B9,",
        "1FBC=3B1 3B9,1FBE=3B9,1FC2=1F74 3B9,1FC3=3B7 3B9,1FC4=3AE 3B9,1FC6=3B7 342,1FC7=3B7 342 3B9,",
        "1FCC=3B7 3B9,1FD2=3B9 308 300,1FD3=3B9 308 301,1FD6=3B9 342,1FD7=3B9 308 342,1FE2=3C5 308 300,",
        "1FE3=3C5 308 301,1FE4=3C1 313,1FE6=3C5 342,1FE7=3C5 308 342,1FF2=1F7C 3B9,1FF3=3C9 3B9,1FF4=3CE 3B9,",
        "1FF6=3C9 342,1FF7=3C9 342 3B9,1FFC=3C9 3B9,AB70=13A0,AB71=13A1,AB72=13A2,AB73=13A3,AB74=13A4,",
        "AB75=13A5,AB76=13A6,AB77=13A7,AB78=13A8,AB79=13A9,AB7A=13AA,AB7B=13AB,AB7C=13AC,AB7D=13AD,AB7E=13AE,",
        "AB7F=13AF,AB80=13B0,AB81=13B1,AB82=13B2,AB83=13B3,AB84=13B4,AB85=13B5,AB86=13B6,AB87=13B7,AB88=13B8,",
        "AB89=13B9,AB8A=13BA,AB8B=13BB,AB8C=13BC,AB8D=13BD,AB8E=13BE,AB8F=13BF,AB90=13C0,AB91=13C1,AB92=13C2,",
        "AB93=13C3,AB94=13C4,AB95=13C5,AB96=13C6,AB97=13C7,AB98=13C8,AB99=13C9,AB9A=13CA,AB9B=13CB,AB9C=13CC,",
        "AB9D=13CD,AB9E=13CE,AB9F=13CF,ABA0=13D0,ABA1=13D1,ABA2=13D2,ABA3=13D3,ABA4=13D4,ABA5=13D5,ABA6=13D6,",
        "ABA7=13D7,ABA8=13D8,ABA9=13D9,ABAA=13DA,ABAB=13DB,ABAC=13DC,ABAD=13DD,ABAE=13DE,ABAF=13DF,ABB0=13E0,",
        "ABB1=13E1,ABB2=13E2,ABB3=13E3,ABB4=13E4,ABB5=13E5,ABB6=13E6,ABB7=13E7,ABB8=13E8,ABB9=13E9,ABBA=13EA,",
        "ABBB=13EB,ABBC=13EC,ABBD=13ED,ABBE=13EE,ABBF=13EF,FB00=66 66,FB01=66 69,FB02=66 6C,FB03=66 66 69,",
        "FB04=66 66 6C,FB05=73 74,FB06=73 74,FB13=574 576,FB14=574 565,FB15=574 56B,FB16=57E 576,",
        "FB17=574 56D",
    ] as [String]).joined()

    /// Each option is one answer to press, as `OwnerNeed.choices` takes them: two at least, each one line with no
    /// space at its ends, and no two alike in any case.
    fileprivate var drawable: Bool {
        options.count >= 2
            && options.allSatisfy { option in
                !option.isEmpty && option == option.trimmingCharacters(in: .whitespacesAndNewlines)
                    && option.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value != 127 }
            }
            && Set(options.map { $0.lowercased() }).count == options.count
    }
}

/// **What a press of an option does on a card with steps** (design section 5).
public enum QuestionPress: Equatable, Sendable {
    /// It goes on: the next question comes, and nothing is sent or held. The indexes that he pressed now.
    case goesOn([Int])
    /// An option of the first question that ends the card (No): it goes as `choice`, its index.
    case ends(Int)
    /// An option of the last question: his whole press, an index for each question, which goes as `steps`.
    case sends([Int])
}

extension OwnerNeed {
    /// **The questions that the card asks one after the other**, or nil, and the card is the card of before: an item
    /// with no steps, a request for a key or a login, a list of fewer than two or more than three, a question whose
    /// options are not each one answer to press, or a first question whose options are not the item's own (a press at
    /// the first question sends an index of those).
    public var questions: [NeedQuestion]? {
        guard let steps, (2...NeedQuestion.most).contains(steps.count), !asksForSecret,
              steps.allSatisfy(\.drawable), steps[0].options == choices else { return nil }
        return steps
    }

    /// **What his press of option `index` does**, at the question after the ones that he pressed (`pressed`, an index
    /// for each); nil where the card has no questions, or the indexes are not its own.
    public func pressing(_ index: Int, after pressed: [Int]) -> QuestionPress? {
        guard let questions, pressed.count < questions.count, pressedSoFar(pressed),
              questions[pressed.count].options.indices.contains(index) else { return nil }
        if pressed.isEmpty, questions[0].endsCard(index) { return .ends(index) }
        let now = pressed + [index]
        return now.count == questions.count ? .sends(now) : .goesOn(now)
    }

    /// `pressed` are presses that went on: an index of its question's options for each question before the last, and
    /// none of the first question's that end the card.
    public func pressedSoFar(_ pressed: [Int]) -> Bool {
        guard let questions, pressed.count < questions.count else { return false }
        if let first = pressed.first, questions[0].endsCard(first) { return false }
        return zip(pressed, questions).allSatisfy { $1.options.indices.contains($0) }
    }

    /// `pressed` is his whole press: an index for each question, the first not one that ends the card.
    public func wholePress(_ pressed: [Int]) -> Bool {
        guard let questions, pressed.count == questions.count else { return false }
        return pressedSoFar(Array(pressed.dropLast()))
            && questions[pressed.count - 1].options.indices.contains(pressed[pressed.count - 1])
    }

    /// **The hub's answer of a whole press**: a line for each question, "<label>: <option>", as the hub writes it, so
    /// what the card shows while it waits is what the reading brings.
    public func questionsAnswer(_ pressed: [Int]) -> String {
        guard let questions else { return "" }
        return zip(pressed, questions).compactMap { index, question in
            question.options.indices.contains(index) ? "\(question.label): \(question.options[index])" : nil
        }.joined(separator: "\n")
    }
}
