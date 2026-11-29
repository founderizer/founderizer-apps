@preconcurrency import AVFoundation
import Foundation
import UIKit

/// **The sound of a talk on the phone**: one audio engine with the phone's echo control (voice processing, the
/// `voiceChat` mode). Apple's voice is made into sound pieces (`AVSpeechSynthesizer.write`) and played by the same
/// engine, so the echo control takes it out of what the microphone hears and his words over a reply stop it; the soft
/// sound of a wait plays there too. The sound session is active only while a talk runs: `stop` gives it back to the
/// other apps. A call pauses it, and its end starts it again; a call that ends with no word to go on, or an engine that
/// does not start again, ends the talk (`ended`). A new headset starts the engine again with the same hearing.
@MainActor final class TalkAudio: TalkMicrophone, TalkSpeaker {
    private var engine: AVAudioEngine?
    private var tonePlayer: AVAudioPlayerNode?
    private var speechPlayer: AVAudioPlayerNode?
    private var engineChanged: NSObjectProtocol?
    private let tap = TalkTap()
    private let voice = AVSpeechSynthesizer()
    private let pipe = SpeechPipe(format: TalkAudio.format)
    /// The words to say after the one that is said now, the one said now, and what follows the last.
    private var queue: [TalkSpeech] = []
    private var current: TalkSpeech?
    private var done: (@MainActor () -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var running = false

    var interrupted: (@MainActor (Bool) -> Void)?
    var ended: (@MainActor () -> Void)?

    var muted = false {
        didSet {
            tap.muted = muted
            engine?.inputNode.isVoiceProcessingInputMuted = muted
        }
    }

    var level: Float { tap.level }

    var waits = false {
        didSet {
            guard waits != oldValue else { return }
            if waits { playTone() } else { tonePlayer?.stop() }
        }
    }

    init() {
        pipe.finished = { [weak self] number in
            Task { @MainActor in self?.finished(number) }
        }
    }

    func allowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        default: return false
        }
    }

    func start() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        running = true
        do { try startEngine() } catch {
            stop()
            throw error
        }
        observe()
    }

    func feed(_ listening: (any VoiceListening)?) { tap.feed(listening) }

    /// **Everything stops, then the sound session goes back to the other apps**: once more after a moment where the
    /// system says that its sound is still busy, so that no session stays active after End.
    func stop() {
        running = false
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        hush()
        waits = false
        stopEngine()
        tap.end()
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) } catch {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard self?.running != true else { return }
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    // MARK: The voice

    func say(_ speech: [TalkSpeech], done: @escaping @MainActor () -> Void) {
        hush()
        queue = speech
        self.done = done
        next()
    }

    func hush() {
        queue = []
        current = nil
        done = nil
        pipe.cancel()
        speechPlayer?.stop()
        if voice.isSpeaking { voice.stopSpeaking(at: .immediate) }
    }

    /// The next words, made into sound pieces that the engine plays; the end of the last calls `done`.
    private func next() {
        guard running, let player = speechPlayer, engine?.isRunning == true, !queue.isEmpty else {
            let finished = done
            done = nil
            current = nil
            finished?()
            return
        }
        let one = queue.removeFirst()
        current = one
        let utterance = AVSpeechUtterance(string: one.words)
        utterance.voice = Self.voice(for: one.language)
        if !player.isPlaying { player.play() }
        let number = pipe.begin(player)
        let pipe = pipe
        voice.write(utterance) { buffer in pipe.take(buffer, number: number) }
    }

    private func finished(_ number: Int) {
        guard pipe.isCurrent(number), current != nil else { return }
        next()
    }

    /// **The voice of a language**: the phone's own region of it where it has one (Spain or Mexico, the United States or
    /// Britain), the best quality that the phone holds (premium, then enhanced, which he downloads in Settings), and no
    /// novelty voice and no personal voice.
    static func voice(for language: String) -> AVSpeechSynthesisVoice? {
        let region = Locale.preferredLanguages.first { VoiceLanguage.language(of: $0) == language }?
            .replacingOccurrences(of: "_", with: "-")
        func rank(_ voice: AVSpeechSynthesisVoice) -> Int {
            let quality = switch voice.quality {
            case .premium: 3
            case .enhanced: 2
            default: 1
            }
            return (voice.language.caseInsensitiveCompare(region ?? "") == .orderedSame ? 10 : 0) + quality
        }
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            VoiceLanguage.language(of: $0.language) == language
                && !$0.voiceTraits.contains(.isNoveltyVoice) && !$0.voiceTraits.contains(.isPersonalVoice)
        }
        return voices.max { rank($0) < rank($1) } ?? AVSpeechSynthesisVoice(language: language == "es" ? "es-ES" : "en-US")
    }

    // MARK: The engine

    /// The format of what the engine plays: the voice's pieces and the soft sound.
    nonisolated static let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!

    private func startEngine() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        try input.setVoiceProcessingEnabled(true)
        input.isVoiceProcessingInputMuted = muted
        // the voice and the soft sound are the engine's own, and no other sound of the phone is made quieter for it
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        let natural = input.outputFormat(forBus: 0)
        guard natural.sampleRate > 0, natural.channelCount > 0 else { throw VoiceFault.noMicrophone }
        tap.begin(natural: natural)
        input.installTap(onBus: 0, bufferSize: 4_096, format: natural, block: TalkTap.block(tap))
        let tone = AVAudioPlayerNode(), speech = AVAudioPlayerNode()
        for player in [tone, speech] {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: Self.format)
        }
        engine.prepare()
        self.engine = engine
        tonePlayer = tone
        speechPlayer = speech
        try engine.start()
        // **only this engine's change, and only when it stopped**: its own start changes its shape too, and a start
        // again for that would start it again for ever
        engineChanged = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                               object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let engine = self.engine, !engine.isRunning else { return }
                self.restart()
            }
        }
        if waits { playTone() }
    }

    private func stopEngine() {
        if let engineChanged { NotificationCenter.default.removeObserver(engineChanged) }
        engineChanged = nil
        tonePlayer?.stop()
        speechPlayer?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        tonePlayer = nil
        speechPlayer = nil
    }

    /// The engine's sound changed its shape (a headset came or went): it starts again, with the same hearing, and the
    /// words that it was saying are said again. An engine that does not start ends the talk.
    private func restart() {
        guard running else { return }
        let saying = current.map { [$0] + queue } ?? []
        let finished = done
        hush()
        stopEngine()
        guard (try? startEngine()) != nil else { return ended?() ?? () }
        if let finished, !saying.isEmpty { say(saying, done: finished) }
    }

    private func observe() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: .main) { [weak self] note in
            let kind = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            let resume = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? false
            MainActor.assumeIsolated {
                guard let self, self.running, let kind else { return }
                switch kind {
                case .began:
                    self.hush()
                    self.stopEngine()
                    self.interrupted?(true)
                case .ended:
                    // **a call that ends with no word to go on, or a sound that does not come back, ends the talk**:
                    // a paused talk would keep its key on a locked phone with nothing to end it
                    guard resume, (try? AVAudioSession.sharedInstance().setActive(true)) != nil,
                          (try? self.startEngine()) != nil else { return self.ended?() ?? () }
                    self.interrupted?(false)
                @unknown default: break
                }
            }
        })
        // **The app ends**: the talk ends, so that the leave that waited for it runs and the key goes
        observers.append(center.addObserver(forName: UIApplication.willTerminateNotification, object: nil,
                                            queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended?() }
        })
    }

    // MARK: The soft sound of a wait

    /// **A short, quiet tone every two seconds**, made here: 660 Hz for 0.14 s, faded in and out, at about -26 dB.
    nonisolated static let tone: AVAudioPCMBuffer? = {
        let rate = format.sampleRate, frames = AVAudioFrameCount(rate * 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        let length = Int(rate * 0.14), fade = Int(rate * 0.02)
        for index in 0..<Int(frames) {
            guard index < length else { samples[index] = 0; continue }
            let edge = Float(min(index, length - index, fade)) / Float(fade)
            samples[index] = 0.05 * min(edge, 1) * sin(2 * .pi * 660 * Float(index) / Float(rate))
        }
        return buffer
    }()

    private func playTone() {
        guard let tonePlayer, let engine, engine.isRunning, let tone = Self.tone else { return }
        tonePlayer.stop()
        tonePlayer.scheduleBuffer(tone, at: nil, options: [.loops])
        tonePlayer.play()
    }
}

/// **The voice's sound pieces on their way to the engine**: each piece of one utterance, in the engine's format, on its
/// player, and the end of the utterance once its last piece has been played. A hush makes every piece of an older one
/// count for nothing. Its own lock, because the voice and the player call it on their own threads.
final class SpeechPipe: @unchecked Sendable {
    private let lock = NSLock()
    private let format: AVAudioFormat
    private var number = 0
    private var player: AVAudioPlayerNode?
    private var converter: AVAudioConverter?
    private var playing = 0
    private var written = false
    var finished: (@Sendable (Int) -> Void)?

    init(format: AVAudioFormat) { self.format = format }

    /// A new utterance, on this player: its number.
    func begin(_ player: AVAudioPlayerNode) -> Int {
        lock.withLock {
            number += 1
            self.player = player
            playing = 0
            written = false
            return number
        }
    }

    func cancel() {
        lock.withLock {
            number += 1
            player = nil
        }
    }

    func isCurrent(_ number: Int) -> Bool { lock.withLock { number == self.number } }

    /// One piece of the voice's sound; an empty one is its end.
    func take(_ buffer: AVAudioBuffer, number: Int) {
        let end = lock.withLock { () -> Bool in
            guard number == self.number, let player else { return false }
            guard let piece = buffer as? AVAudioPCMBuffer, piece.frameLength > 0 else {
                written = true
                return playing == 0
            }
            if converter?.inputFormat != piece.format { converter = AVAudioConverter(from: piece.format, to: format) }
            guard let converter, let sound = VoiceTap.convert(piece, with: converter) else { return false }
            playing += 1
            player.scheduleBuffer(sound, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.played(number)
            }
            return false
        }
        if end { finished?(number) }
    }

    private func played(_ number: Int) {
        let end = lock.withLock { () -> Bool in
            guard number == self.number else { return false }
            playing -= 1
            return written && playing == 0
        }
        if end { finished?(number) }
    }
}

/// **What the microphone's thread does with each piece of a talk's sound**: it gives it to the hearing that runs, in
/// that hearing's format, and keeps how loud it was. Its own lock, because the microphone's thread is no actor's.
final class TalkTap: @unchecked Sendable {
    private let lock = NSLock()
    private var natural: AVAudioFormat?
    private var listening: (any VoiceListening)?
    private var converter: AVAudioConverter?
    private var silent = false
    private var loudness: Float = 0

    func begin(natural: AVAudioFormat) {
        lock.withLock {
            self.natural = natural
            converter = listening?.format.flatMap { AVAudioConverter(from: natural, to: $0) }
        }
    }

    /// The hearing that the sound goes to now; nil: the sound goes nowhere.
    func feed(_ listening: (any VoiceListening)?) {
        lock.withLock {
            self.listening = listening
            converter = natural.flatMap { natural in listening?.format.flatMap { AVAudioConverter(from: natural, to: $0) } }
        }
    }

    var muted: Bool {
        get { lock.withLock { silent } }
        set { lock.withLock { silent = newValue } }
    }

    var level: Float { lock.withLock { loudness } }

    func end() {
        lock.withLock {
            listening = nil
            converter = nil
            natural = nil
            loudness = 0
        }
    }

    /// The tap's block, made outside any actor: the microphone's thread calls it.
    static func block(_ tap: TalkTap) -> AVAudioNodeTapBlock {
        { buffer, _ in tap.heard(buffer) }
    }

    private func heard(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            loudness = silent ? 0 : VoiceTap.loudness(of: buffer)
            guard !silent, let listening else { return }
            if let converter {
                if let piece = VoiceTap.convert(buffer, with: converter) { listening.take(piece) }
            } else if listening.format == nil {
                listening.take(buffer)
            }
        }
    }
}
