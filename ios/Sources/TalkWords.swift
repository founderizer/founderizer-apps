import FleetCore
import Foundation
import NaturalLanguage

/// Words that the phone says aloud, and their language ("en" or "es").
struct TalkSpeech: Equatable, Sendable {
    let words: String
    let language: String
}

/// **The words of a talk** (owner feature `voice_talk`; the owner's yes of 25 November 2026 to elements 6, 7 and 8 of the
/// voice study): what he says to the phone itself, as plain phrases in English and Spanish, what never goes by voice,
/// what of a reply is read aloud, and the phone's own lines. Accents, case and marks do not count. **Never a guess**: a
/// sentence that is none of these phrases goes to the agent as he said it.
enum TalkWords {

    // MARK: Plain words

    /// The words in small letters with no accent and no mark, one space between two: how phrases are compared.
    static func plain(_ words: String) -> String { tokens(words).joined(separator: " ") }

    static func tokens(_ words: String) -> [String] { spans(words).map(\.token) }

    /// Each word of a text as it is compared, and where it stands in the text: letters and digits, and the apostrophes
    /// inside it ("what's" is "whats").
    private static func spans(_ words: String) -> [(token: String, range: Range<String.Index>)] {
        var found: [(String, Range<String.Index>)] = []
        var start: String.Index?
        var index = words.startIndex
        func close(at end: String.Index) {
            guard let from = start else { return }
            start = nil
            let token = words[from..<end].filter { !Self.apostrophes.contains($0) }
                .folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: posix)
            if !token.isEmpty { found.append((token, from..<end)) }
        }
        while index < words.endIndex {
            let character = words[index]
            let inWord = character.isLetter || character.isNumber
                || (apostrophes.contains(character) && start != nil)
            if inWord { start = start ?? index } else { close(at: index) }
            index = words.index(after: index)
        }
        close(at: words.endIndex)
        return found
    }

    private static let apostrophes: Set<Character> = ["'", "\u{2019}", "\u{2018}"]
    private static let posix = Locale(identifier: "en_US_POSIX")

    // MARK: What he says to the phone

    /// What a sentence means to the phone: one of its fast questions, a command, or words for the agent.
    enum Meaning: Equatable, Sendable {
        case needs, running, lastReply
        /// "answer <an option or words>", "new work <words>", and "stop <task>" or "pause <task>", with the words after
        /// the command as he said them.
        case answer(String), work(String), control(ControlAction, String)
        case words
    }

    static func meaning(of sentence: String) -> Meaning {
        let all = spans(sentence)
        let first = all.firstIndex { !leadIns.contains($0.token) } ?? all.count
        var last = all.count
        while last > first, trailing.contains(all[last - 1].token) { last -= 1 }
        let phrase = all[first..<last].map(\.token).joined(separator: " ")
        if needsPhrases.contains(phrase) { return .needs }
        if runningPhrases.contains(phrase) { return .running }
        if replyPhrases.contains(phrase) { return .lastReply }
        let said = all[first...].map(\.token)
        for (prefix, make) in commands {
            let words = prefix.split(separator: " ").map(String.init)
            guard said.count > words.count, Array(said.prefix(words.count)) == words else { continue }
            let rest = sentence[all[first + words.count].range.lowerBound...]
            return make(rest.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return .words
    }

    /// Words before a phrase that change nothing of it, and words after a question that change nothing of it.
    private static let leadIns: Set<String> = ["please", "ok", "okay", "hey", "so", "oye", "vale", "bueno", "porfavor"]
    private static let trailing: Set<String> = ["please", "now", "today", "right", "ahora", "hoy", "mismo", "favor", "por"]

    private static let needsPhrases: Set<String> = [
        "what needs me", "what needs my attention", "what needs an answer", "what needs my answer",
        "what is waiting for me", "whats waiting for me", "what waits for me", "does anything need me",
        "is anything waiting for me", "anything for me",
        "que me necesita", "que necesita de mi", "que me espera", "que esta esperando por mi", "que hay pendiente",
        "que hay pendiente para mi", "que tengo pendiente", "que esta pendiente", "que hay para mi",
        "que hay por atender", "que tengo por atender", "hay algo para mi", "algo para mi",
    ]
    private static let runningPhrases: Set<String> = [
        "what is running", "whats running", "what runs", "what is in progress", "whats in progress",
        "what tasks are running", "which tasks are running", "what work is running",
        "que esta corriendo", "que corre", "que se esta ejecutando", "que esta en marcha", "que hay en marcha",
        "que esta en curso", "que hay en curso", "que tareas estan en marcha", "que tareas hay en marcha",
        "que tareas estan en curso", "que tareas hay en curso",
    ]
    private static let replyPhrases: Set<String> = [
        "read me the last reply", "read the last reply", "read me your last reply", "read me the last answer",
        "read the last answer", "read me the last message", "read the last message", "read the last reply again",
        "read it again", "repeat the last reply", "say that again", "repeat that",
        "leeme la ultima respuesta", "lee la ultima respuesta", "leeme el ultimo mensaje", "lee el ultimo mensaje",
        "leela otra vez", "leelo otra vez", "repite la ultima respuesta", "repite eso", "repitelo",
    ]
    /// The commands by their first words, the longer ones first.
    private static let commands: [(String, @Sendable (String) -> Meaning)] = [
        ("my answer is", { .answer(tidy($0)) }), ("mi respuesta es", { .answer(tidy($0)) }),
        ("answer with", { .answer(tidy($0)) }), ("responde con", { .answer(tidy($0)) }),
        ("contesta con", { .answer(tidy($0)) }),
        ("answer", { .answer(tidy($0)) }), ("responde", { .answer(tidy($0)) }), ("contesta", { .answer(tidy($0)) }),
        ("new work", { .work($0) }), ("new task", { .work($0) }), ("trabajo nuevo", { .work($0) }),
        ("nuevo trabajo", { .work($0) }), ("tarea nueva", { .work($0) }), ("nueva tarea", { .work($0) }),
        ("pon en pausa", { .control(.pause, $0) }), ("pause", { .control(.pause, $0) }),
        ("pausa", { .control(.pause, $0) }), ("pausar", { .control(.pause, $0) }),
        // ("para" is no stop: it starts many Spanish sentences, "para el lunes, ...")
        ("stop", { .control(.stop, $0) }), ("deten", { .control(.stop, $0) }), ("detener", { .control(.stop, $0) }),
    ]

    /// The words of an answer with no full stop at their end, which the transcriber writes.
    private static func tidy(_ words: String) -> String {
        words.trimmingCharacters(in: CharacterSet(charactersIn: ".,;: ").union(.whitespacesAndNewlines))
    }

    /// **The owner's yes, whole**: these words and no others. "Yes, but ..." is no yes.
    static func isYes(_ words: String) -> Bool { yesPhrases.contains(plain(words)) }
    private static let yesPhrases: Set<String> = [
        "yes", "yes please", "yes send it", "yes send", "send", "send it",
        "si", "si por favor", "si envialo", "si enviala", "si envia", "envia", "envialo", "enviala", "si mandalo",
    ]

    /// A no, anywhere in the words: the side that sends nothing.
    static func isNo(_ words: String) -> Bool { tokens(words).contains { noWords.contains($0) } }
    private static let noWords: Set<String> = ["no", "cancel", "dont", "cancela", "cancelalo", "cancelar"]

    // MARK: Which one he means

    /// Words of a task's or a card's title that name nothing.
    private static let fillers: Set<String> = [
        "the", "a", "an", "task", "work", "job", "one", "on", "of", "to", "for",
        "el", "la", "lo", "los", "las", "un", "una", "tarea", "trabajo", "de", "del", "en", "a", "al",
    ]

    /// The words name this title: each word of theirs that says something is a word of it.
    static func names(_ words: String, _ title: String) -> Bool {
        let wanted = tokens(words).filter { !fillers.contains($0) }
        let have = Set(tokens(title))
        return wanted.contains { $0.count >= 3 } && wanted.allSatisfy(have.contains)
    }

    /// The words name something: a word of three letters or more that is no filler ("it", "the task" name nothing).
    static func namesAny(_ words: String) -> Bool {
        tokens(words).contains { $0.count >= 3 && !fillers.contains($0) }
    }

    /// The one title that he means, by its words or by its place ("the first", "2"); nil where that is not one.
    static func pick(_ words: String, from titles: [String]) -> Int? {
        if let place = place(words, of: titles.count) { return place }
        let named = titles.indices.filter { names(words, titles[$0]) }
        return named.count == 1 ? named[0] : nil
    }

    /// The option that he means, by all its words or by its place; nil for an answer in words.
    static func option(_ words: String, in options: [String]) -> Int? {
        let said = plain(words)
        let same = options.indices.filter { plain(options[$0]) == said }
        if same.count == 1 { return same[0] }
        return same.isEmpty ? place(words, of: options.count) : nil
    }

    /// A place in a list: "two", "option 2", "the second one", "la segunda".
    private static func place(_ words: String, of count: Int) -> Int? {
        var left = tokens(words).filter { !placeFillers.contains($0) }
        if left.count == 2, left[1] == "one" || left[1] == "option" || left[1] == "opcion" { left.removeLast() }
        guard left.count == 1, let index = places.firstIndex(where: { $0.contains(left[0]) }), index < count
        else { return nil }
        return index
    }
    private static let placeFillers: Set<String> = ["the", "option", "number", "el", "la", "opcion", "numero"]
    private static let places: [Set<String>] = [
        ["1", "one", "first", "uno", "una", "primero", "primera", "primer"],
        ["2", "two", "second", "dos", "segundo", "segunda"], ["3", "three", "third", "tres", "tercero", "tercera"],
        ["4", "four", "fourth", "cuatro", "cuarto", "cuarta"], ["5", "five", "fifth", "cinco", "quinto", "quinta"],
        ["6", "six", "sixth", "seis", "sexto", "sexta"],
    ]

    /// What his words answer on a card: one of its options, or the words.
    static func press(_ words: String, on need: OwnerNeed) -> MobileStore.WaitingPress {
        guard let index = option(words, in: need.choices) else { return .words(words, files: []) }
        return need.combines ? .ticked([index]) : .option(index)
    }

    /// The words of that answer, as the phone reads them back.
    static func words(of press: MobileStore.WaitingPress, on need: OwnerNeed) -> String {
        switch press {
        case .option(let index): need.choices.indices.contains(index) ? need.choices[index] : ""
        case .ticked(let indexes): indexes.filter(need.choices.indices.contains).map { need.choices[$0] }.joined(separator: "; ")
        case .words(let words, _): words
        }
    }

    // MARK: What never goes by voice

    /// **Words that never go by voice**: a key (the composer's own check, `KeyInText`), a card number, a bank account, a
    /// key that he spells out, and a password, a PIN or a one-time code that he names with its value. They go nowhere,
    /// and the phone says its line.
    static func neverGoes(_ words: String) -> Bool {
        if KeyInText.contains(words) { return true }
        let flat = words.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: posix)
        if matches(flat, code) || matches(flat, namedWithDigits) { return true }
        if all(flat, namedInWords, group: 1).contains(where: { !noValue.contains($0) }) { return true }
        if all(flat, digits).contains(where: isCardIn) { return true }
        if all(flat, account).contains(where: isAccount) { return true }
        return spelled(words)
    }

    /// **A secret named with its value that holds a digit** ("my PIN 4321", "the wifi password hunter22").
    private static let namedWithDigits = try! NSRegularExpression(
        pattern: #"\b(?:password|passcode|contrasena|pin|token|api key|clave)\s*(?:is|es|:)?\s+(?=\S*[0-9])\S{4,}"#)
    /// **A password, a passcode or a PIN named with a value in plain words** ("my wifi password is sunflower"): the
    /// word after "is", "es" or ":", unless it is a word that is no value (`noValue`). Not after "clave" or "token",
    /// which name other things too ("la clave es hablar con el cliente", "the token is used for ...").
    private static let namedInWords = try! NSRegularExpression(
        pattern: #"\b(?:password|passcode|contrasena|pin)\s*(?:is|es|:|=)\s*([^\s.,;!?]{4,})"#)
    /// The words after "the password is" that are no password: "wrong", "expired", "the same".
    private static let noValue: Set<String> = [
        "wrong", "expired", "correct", "incorrect", "invalid", "valid", "different", "same", "ready", "saved", "stored",
        "changed", "reset", "missing", "needed", "required", "fine", "okay", "weak", "strong", "secure", "safe", "long",
        "short", "empty", "blank", "unknown", "locked", "lost", "forgotten", "still", "already", "also", "there", "here",
        "this", "that", "your", "their", "what", "where", "being", "going", "very", "none", "case", "important", "new",
        "located", "shown", "written", "sent", "kept",
        "mala", "malo", "incorrecta", "incorrecto", "correcta", "correcto", "nueva", "nuevo", "vieja", "viejo", "misma",
        "mismo", "caducada", "caducado", "valida", "invalida", "segura", "seguro", "debil", "larga", "corta", "otra",
        "otro", "esta", "este", "importante", "necesaria", "distinta", "igual", "vacia", "todavia", "tambien", "aqui",
        "nuestra", "tuya", "suya",
    ]
    private static let code = try! NSRegularExpression(
        pattern: #"\b(?:code|codigo|otp)\s*(?:is|es|:)?\s+(?:[0-9][ -]?){6,8}(?![0-9])"#)
    /// A run of groups of digits, one space or dash between two ("4242 4242 4242 4242 123").
    private static let digits = try! NSRegularExpression(pattern: #"(?<![0-9])[0-9]+(?:[ -][0-9]+)*(?![0-9])"#)
    /// An account's start, its country and check digits, also spoken apart ("ES 91 2100 ...").
    private static let account = try! NSRegularExpression(pattern: #"\b[a-z]{2} ?[0-9]{2}(?: ?[a-z0-9]){11,30}\b"#)

    private static func matches(_ text: String, _ shape: NSRegularExpression) -> Bool {
        shape.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    private static func all(_ text: String, _ shape: NSRegularExpression, group: Int = 0) -> [String] {
        shape.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range(at: group), in: text).map { String(text[$0]) } }
    }

    /// **A card number in a run of groups of digits**: each part of 13 to 19 digits that starts and ends at a group's
    /// edge, so that the number of its security code after it ("... 4242 123") hides nothing.
    private static func isCardIn(_ run: String) -> Bool {
        let groups = run.split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        for first in groups.indices {
            var number = ""
            for group in groups[first...] {
                number += group
                if number.count > 19 { break }
                if number.count >= 13, isCard(number) { return true }
            }
        }
        return false
    }

    /// The check digit of a card number (Luhn).
    private static func isCard(_ number: String) -> Bool {
        var sum = 0
        for (place, digit) in number.compactMap(\.wholeNumberValue).reversed().enumerated() {
            let twice = place % 2 == 1 ? digit * 2 : digit
            sum += twice > 9 ? twice - 9 : twice
        }
        return (13...19).contains(number.count) && sum % 10 == 0
    }

    /// **The check digits of a bank account (IBAN)**: its number, moved and read in base ten, leaves 1 of 97. The
    /// words after an account can stand on its end, so it is tried at the end of each of its groups, and only there.
    private static func isAccount(_ match: String) -> Bool {
        var number = ""
        var ends: [String] = []
        for group in match.split(separator: " ") {
            number += group.uppercased()
            if (15...34).contains(number.count) { ends.append(number) }
        }
        // (the part after its first four is an account's number, mostly digits: "es 20 de mayo de 2025" is none)
        return ends.contains { iban in
            guard iban.dropFirst(4).filter(\.isNumber).count >= 10 else { return false }
            var rest = 0
            for character in iban.dropFirst(4) + iban.prefix(4) {
                guard let value = Int(String(character), radix: 36) else { return false }
                rest = (rest * (value > 9 ? 100 : 10) + value) % 97
            }
            return rest == 1
        }
    }

    /// A key that he spells: twelve letters and digits or more, one after the other, with both among them.
    private static func spelled(_ words: String) -> Bool {
        var run = ""
        for token in tokens(words) + [""] {
            if token.count == 1 { run += token; continue }
            if run.count >= 12, run.contains(where: \.isNumber), run.contains(where: \.isLetter) { return true }
            run = ""
        }
        return false
    }

    // MARK: What is read aloud

    /// The most words of a reply that are read aloud, about (his D7: short spoken replies).
    static let most = 60

    /// **A reply as it reads aloud**: its sentences, with no link, no code, no table and no mark of Markdown, and with
    /// nothing that looks like a key. A link keeps the words that it stands under, when they are words.
    static func aloud(_ reply: String) -> String {
        MessageBlock.parse(reply).compactMap { block -> String? in
            switch block.kind {
            case .code, .table, .rule: return nil
            case .paragraph, .heading, .item, .quote: break
            }
            var words = ""
            let inline = MessageBlock.inline(block.text)
            for run in inline.runs where run.inlinePresentationIntent?.contains(.code) != true {
                let text = String(inline[run.range].characters)
                words += run.link != nil && isAddress(text) ? " " : text
            }
            return sentence(tidied(words))
        }.joined(separator: " ")
    }

    private static func isAddress(_ words: String) -> Bool { !words.contains(" ") && matches(words, address) }
    private static let address = try! NSRegularExpression(
        pattern: #"(?:[a-z][a-z0-9+.-]*://|www\.)[^\s<>\[\]()]+|\b[a-z0-9-]+(?:\.[a-z0-9-]+)+/[^\s<>\[\]()]*"#,
        options: .caseInsensitive)

    /// One line of a block's words, with no address, no key, and nothing of the marks that stood around them.
    private static func tidied(_ words: String) -> String {
        var line = address.stringByReplacingMatches(in: words, range: NSRange(words.startIndex..., in: words),
                                                    withTemplate: " ")
        for key in KeyInText.all(in: line).map(String.init) { line = line.replacingOccurrences(of: key, with: " ") }
        for (mark, plain) in [(#"[\[(<«“"]\s*[\])>»”"]"#, " "), (#"\s+"#, " "), (#"\s+([.,;:!?])"#, "$1"),
                              (#"[:,;(]\s*\.?\s*$"#, "."), (#"([.!?])\.$"#, "$1")] {
            line = line.replacingOccurrences(of: mark, with: plain, options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        return line
    }

    /// The words with a mark at their end, so that the voice pauses there; nil for no word.
    private static func sentence(_ words: String) -> String? {
        guard words.contains(where: { $0.isLetter || $0.isNumber }), let last = words.last else { return nil }
        return ".!?…:".contains(last) ? words : words + "."
    }

    /// **A long reply is cut at a sentence**: its first sentences up to about 60 words, and whether more came after
    /// them. A first sentence that is longer alone is cut at 60 words.
    static func short(_ words: String, most: Int = most) -> (words: String, cut: Bool) {
        func count(_ text: some StringProtocol) -> Int { text.split(whereSeparator: \.isWhitespace).count }
        guard count(words) > most else { return (words, false) }
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = words
        var kept = words.startIndex, spoken = 0
        tokenizer.enumerateTokens(in: words.startIndex..<words.endIndex) { range, _ in
            spoken += count(words[range])
            guard spoken <= most else { return false }
            kept = range.upperBound
            return true
        }
        if kept > words.startIndex {
            return (words[..<kept].trimmingCharacters(in: .whitespacesAndNewlines), true)
        }
        return (words.split(whereSeparator: \.isWhitespace).prefix(most).joined(separator: " "), true)
    }

    /// What the phone says of a reply: its first sentences in their own language, and "More is in the chat." where more
    /// came after them or nothing of it reads aloud.
    static func speech(of reply: String, else language: String) -> [TalkSpeech] {
        let (words, cut) = short(aloud(reply))
        var speech: [TalkSpeech] = []
        if !words.isEmpty { speech.append(TalkSpeech(words: words, language: self.language(of: words, else: language))) }
        if cut || words.isEmpty { speech.append(phone(more)) }
        return speech
    }

    /// English or Spanish: the language of the words, or `other` where they do not tell.
    static func language(of words: String, else other: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = VoiceLanguage.pair.map { NLLanguage(rawValue: $0) }
        recognizer.processString(words)
        guard let best = recognizer.languageHypotheses(withMaximum: 1).first, best.value >= 0.6 else { return other }
        return best.key.rawValue
    }

    /// The phone's own words, in the language of the app.
    static func phone(_ words: String) -> TalkSpeech { TalkSpeech(words: words, language: appLanguage) }
    static var appLanguage: String {
        VoiceLanguage.language(of: Bundle.main.preferredLocalizations.first ?? "en") == "es" ? "es" : "en"
    }

    /// **His words without the phone's own voice in them**: the words that the microphone heard while the phone spoke,
    /// without those at their start that follow the phone's words in their order, with one word heard wrong or left out
    /// on the way ("notes" for "note"). Such a start counts when two of its words or more are the phone's, or when all
    /// that was heard is it.
    static func withoutEcho(_ words: String, of spoken: String) -> String {
        let heard = spans(words), said = tokens(spoken)
        guard !heard.isEmpty, !said.isEmpty else { return words }
        let tokens = heard.map(\.token)
        var best: (end: Int, matches: Int) = (0, 0)
        for start in said.indices where said[start] == tokens[0] {
            if let run = echoed(tokens, said, 0, start, miss: true), run.end > best.end { best = run }
        }
        if best.end == heard.count, best.matches >= 1 { return "" }
        guard best.matches >= 2 else { return words }
        // one word after a run of the phone's words is no word of his yet: it can be the next word of its echo
        guard heard.count - best.end >= 2 else { return "" }
        return String(words[heard[best.end].range.lowerBound...])
    }

    /// How far the heard words follow the said ones in order from `i` and `j`: the heard place after the last word that
    /// matched, and how many matched; one miss (a word heard wrong, one more, or one left out) only between two matches.
    private static func echoed(_ heard: [String], _ said: [String], _ i: Int, _ j: Int,
                               miss: Bool) -> (end: Int, matches: Int)? {
        var i = i, j = j, matches = 0
        var end: Int?
        while i < heard.count, j < said.count {
            if heard[i] == said[j] {
                i += 1; j += 1; matches += 1
                end = i
                continue
            }
            guard miss, end != nil else { break }
            let tries = [echoed(heard, said, i + 1, j + 1, miss: false), echoed(heard, said, i, j + 1, miss: false),
                         echoed(heard, said, i + 1, j, miss: false)].compactMap { $0 }
            if let next = tries.max(by: { $0.end < $1.end }) { return (next.end, matches + next.matches) }
            break
        }
        return end.map { ($0, matches) }
    }

    /// The words of `text` after its first `count` words, as they stand in it; nil where it has no more.
    static func words(of text: String, after count: Int) -> String? {
        let all = spans(text)
        guard count < all.count else { return nil }
        return String(text[all[count].range.lowerBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// How many of the first words of `heard` stand one after the other somewhere in the phone's `line`.
    static func run(_ heard: [String], in line: String) -> Int {
        let said = tokens(line)
        var best = 0
        for start in said.indices {
            var length = 0
            while length < heard.count, start + length < said.count, heard[length] == said[start + length] { length += 1 }
            best = max(best, length)
        }
        return best
    }

    /// **Mostly his own words**: more than half of them are no word that the phone said. Words heard while the phone
    /// spoke count as his, to stop it or to go, only so.
    static func mostlyHis(_ words: String, of spoken: String) -> Bool {
        let heard = tokens(words), said = Set(tokens(spoken))
        guard !said.isEmpty else { return !heard.isEmpty }
        return heard.filter { !said.contains($0) }.count * 2 > heard.count
    }

    // MARK: The phone's own lines

    static var key: String { String(l10n: "That sounded like a key. Keys never go by voice.") }
    static var never: String { String(l10n: "That one waits for you in Needs you.") }
    /// The read-back's hint, as the screen shows it (`TalkPage`), and said after its question.
    static var hint: String { String(l10n: "Say \"yes\" or \"no\", or press.") }
    /// A Stop while the screen is locked (`TalkSession.locked`).
    static var stopLocked: String { String(l10n: "Open Founderizer to stop a task.") }
    static var more: String { String(l10n: "More is in the chat.") }
    static var sent: String { String(l10n: "Sent.") }
    static var notSent: String { String(l10n: "Not sent") }
    static var whichOne: String { String(l10n: "Which one?") }
    static var noReply: String { String(l10n: "There is no reply yet.") }

    /// "What needs me?": each open item with the agent that asks, and each task that only he can move.
    static func needs(_ needs: [OwnerNeed], tasks: [(title: String, words: String)],
                      names: AgentNames) -> String {
        let items = needs.map { String(l10n: "From \(names.label($0.by)): \($0.shownTitle)") }
            + tasks.map { "\($0.title): \($0.words)" }
        return items.isEmpty ? String(l10n: "Nothing needs you") : list(items)
    }

    /// "What is running?": each task that its agent works on now.
    static func running(_ tasks: [TalkTask], names: AgentNames) -> String {
        tasks.isEmpty ? String(l10n: "Nothing is running")
            : list(tasks.map { "\(names.label($0.agent)): \($0.title)" })
    }

    /// "Which one?", with each one by its number.
    static func which(_ titles: [String]) -> String {
        whichOne + " " + list(titles.enumerated().map { "\($0.offset + 1): \($0.element)" })
    }

    /// Lines that the voice reads one after the other, with a mark at the end of each.
    private static func list(_ lines: [String]) -> String {
        lines.compactMap { sentence($0.trimmingCharacters(in: .whitespacesAndNewlines)) }.joined(separator: " ")
    }

    static func answer(_ words: String, to agent: String, names: AgentNames) -> String {
        String(l10n: "Answer \(names.label(agent))'s question: “\(words)”?")
    }
    static func work(_ words: String, for agent: String, names: AgentNames) -> String {
        String(l10n: "New work for \(names.label(agent)): “\(words)”?")
    }
    static func control(_ action: ControlAction, _ title: String) -> String {
        action == .pause ? String(l10n: "Pause “\(title)”?") : String(l10n: "Stop “\(title)”?")
    }
}
