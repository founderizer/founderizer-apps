@preconcurrency import AVFoundation
import FleetCore
import Foundation
import Observation
import UIKit

/// **The microphone, as a recording uses it**: the phone's own (`MicrophoneCapture`), and a stand-in in the tests.
@MainActor protocol VoiceCapture: AnyObject {
    /// The owner lets the app use the microphone; the first call asks him.
    func allowed() async -> Bool
    /// Starts to record into `file`, and gives each piece of the sound to `take` too, in `format`.
    func start(into file: URL, words format: AVAudioFormat?, take: (@Sendable (AVAudioPCMBuffer) -> Void)?) throws
    /// The seconds in the file so far.
    var seconds: TimeInterval { get }
    /// How loud the last piece was, 0 to 1.
    var level: Float { get }
    /// Stops, and closes the file.
    func stop()
}

/// **The phone's microphone**: AAC in an `.m4a`, mono, 16 kHz, 32 kbit/s (about 240 KB a minute), written in the
/// app's own temporary folder with file protection. The audio session is the recording's only while it records. One
/// tap of the microphone's sound feeds the file and the live words, each in its own format.
@MainActor final class MicrophoneCapture: VoiceCapture {
    private var engine: AVAudioEngine?
    private let tap = VoiceTap()

    /// The file's format, as the hub's voice note is.
    static let fileSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000,
                                              AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000]

    func allowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .undetermined: return await AVAudioApplication.requestRecordPermission()
        default: return false
        }
    }

    func start(into file: URL, words format: AVAudioFormat?, take: (@Sendable (AVAudioPCMBuffer) -> Void)?) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        do {
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let natural = input.outputFormat(forBus: 0)
            guard natural.sampleRate > 0, natural.channelCount > 0 else { throw VoiceFault.noMicrophone }
            let written = try AVAudioFile(forWriting: file, settings: Self.fileSettings,
                                          commonFormat: .pcmFormatFloat32, interleaved: false)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen],
                                                   ofItemAtPath: file.path)
            tap.begin(file: written, natural: natural, words: format, take: take)
            input.installTap(onBus: 0, bufferSize: 4_096, format: natural, block: VoiceTap.block(tap))
            engine.prepare()
            try engine.start()
            self.engine = engine
        } catch {
            stop()
            throw error
        }
    }

    var seconds: TimeInterval { tap.seconds }
    var level: Float { tap.level }

    func stop() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        tap.end()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// **What the microphone's thread does with each piece of sound**: it writes it to the file at 16 kHz mono, gives it
/// to the live words in their format, and keeps how loud it was and how much is written. Its own lock, because the
/// microphone's thread is no actor's.
final class VoiceTap: @unchecked Sendable {
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var toFile: AVAudioConverter?
    private var toWords: AVAudioConverter?
    private var take: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var written: AVAudioFramePosition = 0
    private var loudness: Float = 0

    func begin(file: AVAudioFile, natural: AVAudioFormat, words: AVAudioFormat?,
               take: (@Sendable (AVAudioPCMBuffer) -> Void)?) {
        lock.withLock {
            self.file = file
            toFile = AVAudioConverter(from: natural, to: file.processingFormat)
            toWords = words.flatMap { AVAudioConverter(from: natural, to: $0) }
            self.take = words == nil ? nil : take
            written = 0
            loudness = 0
        }
    }

    /// The file closes, and nothing more is written or heard.
    func end() {
        lock.withLock {
            file?.close()
            file = nil
            toFile = nil
            toWords = nil
            take = nil
        }
    }

    var seconds: TimeInterval { lock.withLock { Double(written) / 16_000 } }
    var level: Float { lock.withLock { loudness } }

    /// The tap's block, made outside any actor: the microphone's thread calls it.
    static func block(_ tap: VoiceTap) -> AVAudioNodeTapBlock {
        { buffer, _ in tap.heard(buffer) }
    }

    private func heard(_ buffer: AVAudioPCMBuffer) {
        lock.withLock {
            guard let file else { return }
            if let toFile, let piece = Self.convert(buffer, with: toFile) {
                try? file.write(from: piece)
                written += AVAudioFramePosition(piece.frameLength)
            }
            if let toWords, let take, let piece = Self.convert(buffer, with: toWords) { take(piece) }
            loudness = Self.loudness(of: buffer)
        }
    }

    /// One piece in another format: its own rate and its own channels. (A talk's microphone converts so too, `TalkTap`.)
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> AVAudioPCMBuffer? {
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        let room = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: room) else { return nil }
        var given = false
        var failure: NSError?
        let status = converter.convert(to: out, error: &failure) { _, state in
            if given {
                state.pointee = .noDataNow
                return nil
            }
            given = true
            state.pointee = .haveData
            return buffer
        }
        return status == .error || out.frameLength == 0 ? nil : out
    }

    /// How loud a piece is, 0 to 1: its loudness in decibels from -50 to 0.
    static func loudness(of buffer: AVAudioPCMBuffer) -> Float {
        guard let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return 0 }
        var sum: Float = 0
        for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
        let decibels = 10 * log10(max(sum / Float(buffer.frameLength), 1e-10))
        return min(max((decibels + 50) / 50, 0), 1)
    }
}

/// **Where a recording's words and sound go**: the store's composers (`MobileStore`), and a stand-in in the tests.
@MainActor protocol VoiceComposer: AnyObject {
    /// The words go into the target's field, marked as spoken (`VoiceMarks`).
    func put(_ words: String, into target: VoiceTarget)
    /// The sound is staged as a file of the target's composer: "Voice note.m4a", `audio/mp4`.
    func stage(_ sound: Data, into target: VoiceTarget) async
    /// The target still takes words: its chat takes messages, or its card is open.
    func takes(_ target: VoiceTarget) -> Bool
    /// The target is a card that the reading may have left out, because a row did not decode and the reading shows the
    /// card in neither list (`MobileSnapshot.leavesNeedsOut`): its recording ends as a stop, and its words go into the
    /// card's draft, which stays.
    func mayBeLeftOut(_ target: VoiceTarget) -> Bool
    /// The composers are the sample fleet's (`MobileStore.sample`), whose words and sounds end with it.
    var sample: Bool { get }
}

extension VoiceComposer {
    var sample: Bool { false }
    func mayBeLeftOut(_ target: VoiceTarget) -> Bool { false }
}

/// **The recording of a voice note** (elements 2 and 3): one at a time on the phone, for one composer. A tap on the
/// microphone starts it; the stop square, or 15 minutes, stops it: the words go into the composer's field, where he can
/// fix a word, and the sound is staged as a file of that composer (`MobileStore.stage`). The bin throws it away. No
/// words heard: the composer's note line says so, and no sound is staged. Nothing goes before his Send (decision D1).
/// It stops when the app leaves the front or a call takes the microphone, and is thrown away when its chat stops taking
/// messages or its card closes.
@MainActor @Observable final class VoiceNotes {
    static let shared = VoiceNotes(capture: MicrophoneCapture(), words: voiceWords())

    /// The recording on its way.
    struct Recording: Equatable {
        let id = UUID()
        let target: VoiceTarget
        /// The words so far, as he speaks.
        var words = ""
        var seconds: TimeInterval = 0
        /// How loud the newest pieces were, the newest last.
        var levels: [Float] = []
        /// It stopped, and its words are being made.
        var finishing = false
    }

    private(set) var recording: Recording?
    /// A tap on the microphone asks for the permissions and the language now, for this composer: a second tap does
    /// nothing.
    private(set) var starting: VoiceTarget?
    /// The one line of a composer about its last recording: no words heard, a refused permission, or words that this
    /// phone cannot make.
    private(set) var notes: [String: String] = [:]

    private let capture: any VoiceCapture
    private let speech: any VoiceWords
    private let defaults: UserDefaults
    let longest: TimeInterval
    private let tick: Duration
    @ObservationIgnored private weak var composer: (any VoiceComposer)?
    /// The recording began in the sample fleet.
    @ObservationIgnored private var inSample = false
    @ObservationIgnored private var listening: (any VoiceListening)?
    @ObservationIgnored private var locale: String?
    @ObservationIgnored private var file: URL?
    /// A stop, a leave or the move to the back came while it started: nothing more starts.
    @ObservationIgnored private var startStopped = false
    @ObservationIgnored private var ticking: Task<Void, Never>?

    init(capture: any VoiceCapture, words: any VoiceWords, defaults: UserDefaults = .standard,
         longest: TimeInterval = VoiceNote.longest, tick: Duration = .milliseconds(100)) {
        self.capture = capture
        speech = words
        self.defaults = defaults
        self.longest = longest
        self.tick = tick
        // **It stops, its words and sound kept, when it cannot go on**: the app leaves the front, a call takes the
        // microphone, the engine's sound changes its shape, or the microphone itself goes away (a headset unplugged).
        let center = NotificationCenter.default
        for name in [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification,
                     .AVAudioEngineConfigurationChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] change in
            let reason = (change.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt)
                .flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            guard reason == .oldDeviceUnavailable || AVAudioSession.sharedInstance().currentRoute.inputs.isEmpty
            else { return }
            // only a recording that runs (it hears, so its capture starts): while one starts, the session has no input
            // yet, and a headset that comes then is no reason to stop it
            MainActor.assumeIsolated {
                guard let self, self.recording?.finishing == false, self.listening != nil else { return }
                self.stop()
            }
        }
    }

    /// The one failure line: no language, no words of it on the phone, a transcriber that fails, a microphone that
    /// does not start.
    static var cannotMake: String { String(l10n: "This iPhone cannot make the words. Try again later.") }

    /// No recording runs or starts: a microphone may show.
    var idle: Bool { recording == nil && starting == nil }

    /// The recording of this composer, when it runs.
    func recording(of composer: String) -> Recording? {
        guard let recording, recording.target.composer == composer else { return nil }
        return recording
    }

    func note(for composer: String) -> String? { notes[composer] }

    /// His words in the composer: its line about the last recording goes.
    func typed(in composer: String) {
        if notes[composer] != nil { notes[composer] = nil }
    }

    /// **A tap on the microphone.** It asks for the microphone and for the words the first time, picks the language of
    /// the live words, and starts. **It never waits on a download**: when the words of that language are not on the
    /// phone, it starts their download for the next tap, records nothing, and the note line says so. **A stop, a leave
    /// or the move to the back while it starts** ends it there: after each wait it goes on only for this recording,
    /// not stopped, and else cancels what it started.
    func start(_ target: VoiceTarget, into composer: any VoiceComposer) async {
        guard recording == nil, starting == nil else { return }
        starting = target
        startStopped = false
        defer { starting = nil }
        let inSample = composer.sample
        notes[target.composer] = nil
        VoicePlayer.shared.stop()
        Self.clearOldFiles()
        guard await capture.allowed() else {
            notes[target.composer] = String(l10n: "Founderizer may not use the microphone. Allow it in the iPhone's Settings.")
            return
        }
        guard !startStopped else { return }
        guard await speech.allowed() else {
            notes[target.composer] =
                String(l10n: "Founderizer may not turn your speech into words. Allow it in the iPhone's Settings.")
            return
        }
        var locale: String?
        for identifier in VoiceLanguage.live(last: defaults.string(forKey: VoiceLanguage.kept),
                                             preferred: Locale.preferredLanguages) {
            if let found = await speech.locale(for: identifier) { locale = found; break }
        }
        guard !startStopped else { return }
        guard let locale, await speech.isInstalled(locale) else {
            if let locale { Task { [speech] in _ = await speech.install(locale) } }
            if !startStopped { notes[target.composer] = Self.cannotMake }
            return
        }
        guard !startStopped, recording == nil else { return }
        let now = Recording(target: target)
        recording = now
        self.composer = composer
        self.inSample = inSample
        self.locale = locale
        let place = Self.newFile()
        file = place
        let heard: any VoiceListening
        do {
            heard = try await speech.listen(in: locale) { [weak self] words in self?.heard(words, in: now.id) }
        } catch {
            return fail(now, Self.cannotMake)
        }
        guard recording?.id == now.id, recording?.finishing == false else {
            await heard.cancel()
            return
        }
        listening = heard
        do {
            try capture.start(into: place, words: heard.format, take: Self.feed(heard))
        } catch {
            return fail(now, Self.cannotMake)
        }
        ticking = Task { [weak self] in await self?.count(now.id) }
    }

    /// **The stop square, or 15 minutes**: the words are made, then they go into the field and the sound is staged.
    func stop() {
        if recording == nil, starting != nil { startStopped = true }
        guard var now = recording, !now.finishing else { return }
        now.finishing = true
        now.seconds = capture.seconds
        recording = now
        ticking?.cancel()
        capture.stop()
        let heard = listening, file = self.file, locale = self.locale
        listening = nil
        Task { await finish(now, heard: heard, file: file, locale: locale) }
    }

    /// **The bin**: the recording and its sound go, and no words.
    func discard() {
        guard let now = recording else { return }
        ticking?.cancel()
        if !now.finishing { capture.stop() }
        let heard = listening
        listening = nil
        Task { await heard?.cancel() }
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        recording = nil
    }

    /// The composer leaves the screen: its recording stops, and its words stay in the field.
    func left(_ composer: String) {
        if recording == nil, starting?.composer == composer { startStopped = true }
        if recording(of: composer)?.finishing == false { stop() }
    }

    /// What the microphone's thread gives the live words, made outside any actor.
    nonisolated private static func feed(_ heard: any VoiceListening) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { heard.take($0) }
    }

    private func heard(_ words: String, in id: UUID) {
        guard recording?.id == id, recording?.finishing == false else { return }
        recording?.words = words.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The clock of the recording line, its bars, and its end at 15 minutes.
    private func count(_ id: UUID) async {
        while !Task.isCancelled, let now = recording, now.id == id, !now.finishing {
            let seconds = capture.seconds
            recording?.seconds = seconds
            recording?.levels = Array((now.levels + [capture.level]).suffix(VoiceNote.bars))
            if seconds >= longest { return stop() }
            if let composer, !composer.takes(now.target) { return composer.mayBeLeftOut(now.target) ? stop() : discard() }
            try? await Task.sleep(for: tick)
        }
    }

    /// The words of the recording, in the better of its two languages, then into its composer; or the note line. A
    /// recording that never heard (stopped while it started) has no words.
    private func finish(_ now: Recording, heard listening: (any VoiceListening)?, file: URL?, locale: String?) async {
        var heard = await listening?.finish()
        var failed = false
        // no live words: the file, in the same language, whose words are on the phone
        if listening != nil, heard?.words.isEmpty ?? true, let file, let locale {
            do { heard = try await speech.transcribe(file, in: locale) } catch { failed = true }
        }
        // the other of English and Spanish, only when its words are on the phone (also when the first heard none: he may
        // have spoken the other); else their download, for the next note, and no wait on it
        if let first = heard, let file,
           let other = VoiceLanguage.other(of: first.locale, preferred: Locale.preferredLanguages),
           let found = await speech.locale(for: other) {
            if await speech.isInstalled(found) {
                if let second = try? await speech.transcribe(file, in: found) {
                    heard = VoiceLanguage.better(first, second)
                }
            } else {
                Task { [speech] in _ = await speech.install(found) }
            }
        }
        guard recording?.id == now.id, let composer else { return }
        defer {
            if let file { try? FileManager.default.removeItem(at: file) }
            if self.file == file { self.file = nil }
        }
        // He left the sample fleet while its words were made: they go with it, and into no composer of a hub.
        guard composer.sample == inSample else {
            recording = nil
            return
        }
        let words = heard?.words.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let heard, !words.isEmpty else {
            recording = nil
            notes[now.target.composer] = failed ? Self.cannotMake : String(l10n: "No words were heard.")
            return
        }
        defaults.set(heard.locale, forKey: VoiceLanguage.kept)
        composer.put(words, into: now.target)
        recording = nil
        // **Words that look like a key stand in the field**, where the composer's key line holds them at Send, and
        // their sound is not staged: it would carry the key to the hub as a file
        guard !KeyInText.contains(words), let file, let sound = try? Data(contentsOf: file), !sound.isEmpty else { return }
        await composer.stage(sound, into: now.target)
    }

    private func fail(_ now: Recording, _ words: String) {
        guard recording?.id == now.id else { return }
        discard()
        notes[now.target.composer] = words
    }

    /// The app's own temporary folder of recordings, which only this app reads.
    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("VoiceNotes", isDirectory: true) }

    /// A new file in that folder.
    private static func newFile() -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                 attributes: [.protectionKey: FileProtectionType.completeUnlessOpen])
        return folder.appendingPathComponent(UUID().uuidString.lowercased() + ".m4a")
    }

    /// **A recording that a force quit left goes at the first tap of a run**: its sound waited in the folder with no
    /// Send and no bin.
    private static var cleared = false
    static func clearOldFiles() {
        guard !cleared else { return }
        cleared = true
        for left in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: left)
        }
    }
}
