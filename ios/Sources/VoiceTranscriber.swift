@preconcurrency import AVFoundation
import Foundation
import NaturalLanguage
import Speech

/// **The words of one recording, in one language** (decision D3: the phone makes them, with Apple's on-device
/// transcriber): the words, the mean confidence of its words where the transcriber gave one, and the locale.
struct VoiceHeard: Equatable, Sendable {
    let words: String
    let confidence: Double?
    let locale: String
}

/// **Which language the words come in.** The transcriber hears one language at a time and does not find it by itself.
/// The live words come in the language of the last note; the first time, in the first of English and Spanish among the
/// phone's own languages, else in the phone's language where the transcriber has it, else in English. At the stop the
/// file is heard again in the other of English and Spanish when its words are on the phone, and the result with the
/// higher score stays: the language recognizer's probability for its language times the mean confidence of its words.
/// The chosen language is the next note's.
enum VoiceLanguage {
    /// Where the language of the last note is kept.
    static let kept = "voiceNoteLanguage"
    /// The two languages that a note is heard in twice.
    static let pair = ["en", "es"]

    /// The language of a locale's identifier: "es" of "es-ES" and of "es_419".
    static func language(of identifier: String) -> String {
        String(identifier.prefix { $0 != "-" && $0 != "_" }).lowercased()
    }

    /// **The locales to try for the live words, in order**: the last note's; else the first English or Spanish of the
    /// phone's languages, else the phone's first language; and English last.
    static func live(last: String?, preferred: [String]) -> [String] {
        var tries: [String] = []
        if let last, !last.isEmpty { tries.append(last) }
        if let pick = preferred.first(where: { pair.contains(language(of: $0)) }) ?? preferred.first {
            tries.append(pick)
        }
        tries.append("en-US")
        var seen = Set<String>()
        return tries.filter { seen.insert($0).inserted }
    }

    /// **The other of English and Spanish**, in the phone's own form of it where the phone has one; nil for a note in
    /// a third language.
    static func other(of locale: String, preferred: [String]) -> String? {
        let heard = language(of: locale)
        guard pair.contains(heard), let other = pair.first(where: { $0 != heard }) else { return nil }
        return preferred.first { language(of: $0) == other } ?? (other == "en" ? "en-US" : "es-ES")
    }

    /// **The score of one hearing**: the probability that the words are in its language, times the mean confidence of
    /// its words (1 where the transcriber gave none). No words score 0.
    static func score(_ heard: VoiceHeard) -> Double {
        let words = heard.words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return 0 }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = pair.map { NLLanguage(rawValue: $0) }
        recognizer.processString(words)
        let hypotheses = recognizer.languageHypotheses(withMaximum: pair.count)
        let probability = hypotheses[NLLanguage(rawValue: language(of: heard.locale))] ?? 0
        return probability * (heard.confidence ?? 1)
    }

    /// The hearing that stays: the higher score, and the first one when the two are equal.
    static func better(_ first: VoiceHeard, _ second: VoiceHeard) -> VoiceHeard {
        score(second) > score(first) ? second : first
    }

    /// The words of a transcriber's text: its characters, and the mean confidence of its runs, by their length.
    @available(iOS 26.0, *)
    static func heard(_ text: AttributedString, in locale: String) -> VoiceHeard {
        var total = 0.0, weight = 0.0
        for run in text.runs {
            guard let confidence = run[AttributeScopes.SpeechAttributes.ConfidenceAttribute.self] else { continue }
            let length = Double(text[run.range].characters.count)
            total += confidence * length
            weight += length
        }
        return VoiceHeard(words: String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines),
                          confidence: weight > 0 ? total / weight : nil, locale: locale)
    }
}

/// **The transcriber, as a recording uses it**: Apple's on iOS 26 (`AppleWords`), none below it, and a stand-in in
/// the tests. Locales are their identifiers.
protocol VoiceWords: AnyObject, Sendable {
    /// The owner lets the phone make words of his speech; the first call asks him.
    func allowed() async -> Bool
    /// The identifier of the transcriber's locale for a language, or nil where it has none.
    func locale(for identifier: String) async -> String?
    /// The words of the locale are on the phone.
    func isInstalled(_ locale: String) async -> Bool
    /// Downloads the words of the locale, and says whether they are on the phone then.
    func install(_ locale: String) async -> Bool
    /// Starts to hear the sound that `take` will give, and says its words as they come.
    func listen(in locale: String, words: @escaping @MainActor @Sendable (String) -> Void) async throws
        -> any VoiceListening
    /// The words of a whole file.
    func transcribe(_ file: URL, in locale: String) async throws -> VoiceHeard
}

/// One live hearing: the sound's format that it takes, the sound itself from the microphone's thread, and its end.
protocol VoiceListening: AnyObject, Sendable {
    var format: AVAudioFormat? { get }
    func take(_ buffer: AVAudioPCMBuffer)
    /// The words of the whole recording, once its last sound is heard.
    func finish() async -> VoiceHeard
    func cancel() async
}

enum VoiceFault: Error { case noMicrophone, noWords }

/// The transcriber of the phone: Apple's from iOS 26, none before it (the microphone does not show there).
func voiceWords() -> any VoiceWords {
    if #available(iOS 26.0, *) { return AppleWords() }
    return NoWords()
}

/// A phone before iOS 26 makes no words.
final class NoWords: VoiceWords {
    func allowed() async -> Bool { false }
    func locale(for identifier: String) async -> String? { nil }
    func isInstalled(_ locale: String) async -> Bool { false }
    func install(_ locale: String) async -> Bool { false }
    func listen(in locale: String, words: @escaping @MainActor @Sendable (String) -> Void) async throws
        -> any VoiceListening {
        throw VoiceFault.noWords
    }
    func transcribe(_ file: URL, in locale: String) async throws -> VoiceHeard { throw VoiceFault.noWords }
}

/// **Apple's on-device transcriber** (`SpeechAnalyzer` with `SpeechTranscriber`): the sound never leaves the phone, and
/// the words of a language are a download of Apple's, shared with other apps.
@available(iOS 26.0, *)
final class AppleWords: VoiceWords {
    func allowed() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { asked in
                SFSpeechRecognizer.requestAuthorization { asked.resume(returning: $0 == .authorized) }
            }
        default: return false
        }
    }

    func locale(for identifier: String) async -> String? {
        await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier))?.identifier
    }

    func isInstalled(_ locale: String) async -> Bool {
        await AssetInventory.status(forModules: [Self.transcriber(locale, live: false)]) == .installed
    }

    func install(_ locale: String) async -> Bool {
        let module = Self.transcriber(locale, live: false)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
                try await request.downloadAndInstall()
            }
        } catch { return false }
        return await AssetInventory.status(forModules: [module]) == .installed
    }

    func listen(in locale: String, words: @escaping @MainActor @Sendable (String) -> Void) async throws
        -> any VoiceListening {
        let transcriber = Self.transcriber(locale, live: true)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let (sound, input) = AsyncStream<AnalyzerInput>.makeStream()
        let listening = AppleListening(analyzer: analyzer, format: format, input: input, locale: locale,
                                       collecting: Task {
                                           var final = AttributedString()
                                           do {
                                               for try await result in transcriber.results {
                                                   if result.isFinal {
                                                       final += result.text
                                                       await words(String(final.characters))
                                                   } else {
                                                       await words(String((final + result.text).characters))
                                                   }
                                               }
                                           } catch {}
                                           return final
                                       })
        do { try await analyzer.start(inputSequence: sound) }
        catch {
            await listening.cancel()
            throw error
        }
        return listening
    }

    func transcribe(_ file: URL, in locale: String) async throws -> VoiceHeard {
        let transcriber = Self.transcriber(locale, live: false)
        let audio = try AVAudioFile(forReading: file)
        // the results are read from before the analysis starts, so none is missed
        let collecting = Task {
            var text = AttributedString()
            for try await result in transcriber.results where result.isFinal { text += result.text }
            return text
        }
        do {
            _ = try await SpeechAnalyzer(inputAudioFile: audio, modules: [transcriber], finishAfterFile: true)
        } catch {
            collecting.cancel()
            throw error
        }
        return VoiceLanguage.heard(try await collecting.value, in: locale)
    }

    /// The transcriber of a locale: with words while he speaks for the live line, and with the confidence of each word.
    private static func transcriber(_ locale: String, live: Bool) -> SpeechTranscriber {
        SpeechTranscriber(locale: Locale(identifier: locale), transcriptionOptions: [],
                          reportingOptions: live ? [.volatileResults] : [],
                          attributeOptions: [.transcriptionConfidence])
    }
}

/// One live hearing of Apple's transcriber.
@available(iOS 26.0, *)
final class AppleListening: VoiceListening {
    let format: AVAudioFormat?
    private let analyzer: SpeechAnalyzer
    private let input: AsyncStream<AnalyzerInput>.Continuation
    private let locale: String
    private let collecting: Task<AttributedString, Never>

    init(analyzer: SpeechAnalyzer, format: AVAudioFormat?, input: AsyncStream<AnalyzerInput>.Continuation,
         locale: String, collecting: Task<AttributedString, Never>) {
        self.analyzer = analyzer
        self.format = format
        self.input = input
        self.locale = locale
        self.collecting = collecting
    }

    func take(_ buffer: AVAudioPCMBuffer) { input.yield(AnalyzerInput(buffer: buffer)) }

    func finish() async -> VoiceHeard {
        input.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        return VoiceLanguage.heard(await collecting.value, in: locale)
    }

    func cancel() async {
        input.finish()
        await analyzer.cancelAndFinishNow()
        collecting.cancel()
    }
}
