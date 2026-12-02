@preconcurrency import AVFoundation
import FleetCore
import SwiftUI
import UIKit

/// **The microphone in Send's place** (element 1; the owner's yes of 25 November 2026): Send's circle, size and colour,
/// with the microphone in it, while the field is empty (`VoiceNote.showsInChat`, `showsOnCard`). A tap starts a
/// recording. A chat's wears the agent's colour, as its Send does; a card's the violet of its Send.
struct VoiceMicButton: View {
    let fill: Color
    let glyph: Color
    let action: () -> Void
    @ScaledMetric private var size: CGFloat

    init(side: CGFloat = 36, fill: Color, glyph: Color, action: @escaping () -> Void) {
        self.fill = fill
        self.glyph = glyph
        self.action = action
        _size = ScaledMetric(wrappedValue: side, relativeTo: .title2)
    }

    var body: some View {
        let touch = max(44, size)
        Button(action: action) {
            ZStack {
                Image(systemName: "circle.fill").font(.system(size: size)).foregroundStyle(fill)
                Image(systemName: "mic.fill").font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(glyph)
            }
            .frame(width: touch, height: touch)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-(touch - size) / 2)
        .frame(width: size, height: size)
        .accessibilityLabel(Text("Record a voice note"))
        .accessibilityIdentifier("record-voice-note")
    }
}

/// **The recording line** (element 2): inside the composer's capsule, in the place of its row, the words as he speaks,
/// the bin in a grey circle at the left, a red dot, the time and the sound's bars, and the stop square in a red circle
/// at the right. While the words are made after the stop, the square stays, dimmed and with no press.
struct VoiceRecordingLine: View {
    let voice: VoiceNotes
    let recording: VoiceNotes.Recording
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    @ScaledMetric(relativeTo: .title2) private var side: CGFloat = 36

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !recording.words.isEmpty {
                // the newest words, where the field's words begin
                Text(verbatim: recording.words)
                    .foregroundStyle(Brand.muted)
                    .lineLimit(4).truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 15).padding(.trailing, 18).padding(.top, 12)
                    .accessibilityIdentifier("voice-words")
            }
            HStack(spacing: 0) {
                // the bin in a grey circle, the stop square's size, as the page draws it (`.circ.off`)
                let touch = max(44, side)
                Button { voice.discard() } label: {
                    ZStack {
                        Image(systemName: "circle.fill").font(.system(size: side)).foregroundStyle(Color(.systemGray4))
                        Image(systemName: "trash").font(.system(size: side * 0.4, weight: .medium))
                            .foregroundStyle(Brand.muted)
                    }
                    .frame(width: touch, height: touch).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-(touch - side) / 2)
                .frame(width: side, height: side)
                .padding(.leading, max(0, (44 - side) / 2))   // centred where "+" stands
                .accessibilityLabel(Text("Throw the recording away"))
                .accessibilityIdentifier("voice-bin")
                HStack(spacing: 8) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(verbatim: VoiceNote.time(recording.seconds)).monospacedDigit()
                    VoiceBars(levels: Array(repeating: 0, count: max(0, VoiceNote.bars - recording.levels.count))
                              + recording.levels)
                }
                .padding(.leading, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Recording"))
                .accessibilityValue(Text(verbatim: VoiceNote.time(recording.seconds)))
                Spacer(minLength: 8)
                // **The stop square stays while the words are made**, dimmed and with no press: nothing new comes
                Button { voice.stop() } label: {
                    ZStack {
                        Image(systemName: "circle.fill").font(.system(size: side)).foregroundStyle(Color.red)
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(Color.white)
                            .frame(width: side * 0.3, height: side * 0.3)
                    }
                    .frame(width: touch, height: touch).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-(touch - side) / 2)
                .frame(width: side, height: side)
                .opacity(recording.finishing ? 0.4 : 1)
                .disabled(recording.finishing)
                .accessibilityLabel(Text("Stop recording"))
                .accessibilityIdentifier("voice-stop")
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .frame(height: line + 28)
            .padding(.leading, 3).padding(.trailing, 7)
        }
        .accessibilityIdentifier("voice-recording")
    }
}

/// The bars of a sound: each one as high as its level, 0 to 1. `share`: how far the sound has played, whose bars are
/// in `played`.
struct VoiceBars: View {
    let levels: [Float]
    var color: Color = Brand.muted
    var share: Double? = nil
    var played: Color = .primary

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                let done = share.map { Double(index) < $0 * Double(levels.count) } ?? false
                Capsule().fill(done ? played : color)
                    .frame(width: 2.5, height: 3 + 15 * CGFloat(min(max(level, 0), 1)))
            }
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

/// **The voice note that waits in a composer** (element 3): a chip, "Voice note · 0:12", with a play glyph that plays
/// it here. Its x takes the sound out and leaves the words. It goes up as every staged file does: a ring while it goes,
/// a ↻ and "Not sent" when it did not.
struct VoiceNoteChip: View {
    let store: MobileStore
    let file: MobileStore.StagedFile
    let composer: String
    /// The x: no x on a message that is on its way.
    let removable: Bool
    @State private var seconds: TimeInterval?

    var body: some View {
        let key = "staged-\(file.requestID)"
        let player = VoicePlayer.shared
        let failed = file.failure != nil
        HStack(spacing: 6) {
            Button {
                if failed, let composer = store.composerOf(file) {
                    Task { await store.upload(file, for: composer) }
                } else if let data = store.stagedBytes(file) {
                    player.toggle(key, data: data)
                }
            } label: {
                ZStack {
                    Circle().fill(Brand.muted)
                    if store.uploading.contains(file.requestID) {
                        ProgressView().controlSize(.mini).tint(.white)
                    } else {
                        Image(systemName: failed ? "arrow.clockwise" : player.playing == key ? "pause.fill" : "play.fill")
                            .font(.system(size: 8, weight: .bold)).foregroundStyle(.white)
                    }
                }
                .frame(width: 18, height: 18)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-13)
            .accessibilityLabel(failed ? Text("Send the voice note again")
                                : player.playing == key ? Text("Pause the voice note") : Text("Play the voice note"))
            Text(failed ? String(l10n: "Not sent")
                 : String(l10n: "Voice note · \(VoiceNote.time(seconds ?? VoiceNote.seconds(ofSize: file.size)))"))
                .font(.caption).foregroundStyle(failed ? Brand.warning : Color.primary)
                .lineLimit(1)
        }
        .padding(.leading, 6).padding(.trailing, 9).padding(.vertical, 5)
        .background(Brand.bubble, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if removable {
                Button {
                    if player.playing == key || player.paused == key { player.stop() }
                    store.removeStaged(file, for: composer)
                } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 17))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.55))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(-13.5)
                .offset(x: 6, y: -6)
                .accessibilityLabel(Text("Take the voice note out"))
            }
        }
        .accessibilityIdentifier("staged-voice-note")
        .task(id: file.requestID) { seconds = store.stagedBytes(file).flatMap(VoicePlayer.seconds(of:)) }
    }
}

/// **The play line of his voice note** (element 4), inside his bubble under the words: play or pause, the sound's bars
/// and its length. The first press reads the file from the hub (`GET /ui/attachments/<id>`, checked as every file),
/// then it plays here. The bars are the file's own mark, drawn from its SHA-256, so they stand before any byte is here.
struct VoicePlayLine: View {
    let store: MobileStore
    let file: MessageAttachment
    /// The hairline over it, under his words; none for a voice note with no words.
    var line = true
    @State private var reading = false
    @State private var seconds: TimeInterval?

    var body: some View {
        let key = "file-\(file.id)-\(file.sha256)"
        let player = VoicePlayer.shared
        let playing = player.playing == key
        HStack(spacing: 8) {
            Button { Task { await press(key) } } label: {
                ZStack {
                    if reading {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 13, weight: .semibold))
                    }
                }
                .frame(width: 18, height: 18)
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-13)
            .accessibilityLabel(playing ? Text("Pause the voice note") : Text("Play the voice note"))
            .accessibilityValue(Text(verbatim: VoiceNote.time(seconds ?? VoiceNote.seconds(ofSize: file.size))))
            .accessibilityIdentifier("play-\(file.id)")
            VoiceBars(levels: Self.mark(of: file), share: player.share(of: key))
            // one line, smaller where a narrow bubble at a large text size leaves it less room (`WordsOverSound`)
            Text(verbatim: VoiceNote.time(seconds ?? VoiceNote.seconds(ofSize: file.size)))
                .font(.caption).monospacedDigit().foregroundStyle(AttachmentGallery.sizeInk)
                .lineLimit(1).minimumScaleFactor(0.5)
                .accessibilityHidden(true)
        }
        .padding(.top, line ? 7 : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { if line { Rectangle().fill(Brand.separator).frame(height: 1) } }
    }

    private func press(_ key: String) async {
        let player = VoicePlayer.shared
        if player.playing == key { return player.pause() }
        if player.paused == key { return player.resume() }
        reading = store.heldBytes(of: file) == nil
        defer { reading = false }
        // the read that ran before the press, if one did: it ends with the bytes or with its failure, as a file's open
        // waits for it (`AttachmentGallery.place`)
        await store.load(file)
        while store.heldBytes(of: file) == nil, store.reads(file), !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let data = store.heldBytes(of: file) else { return }
        seconds = VoicePlayer.seconds(of: data)
        player.play(data, key: key)
    }

    /// The bars of a file: one for each of the first hex digits of its SHA-256.
    static func mark(of file: MessageAttachment) -> [Float] {
        file.sha256.prefix(VoiceNote.bars).map { Float(0.2 + 0.8 * Double($0.hexDigitValue ?? 0) / 15) }
    }
}

/// **His words and the play line of their voice note, in one bubble** (element 4): the line under the words, with a
/// hairline as wide as the wider of the two. A voice note with no words is its play line alone.
struct VoiceBubbleWords: View {
    let text: String
    let sound: MessageAttachment?
    let store: MobileStore

    var body: some View {
        WordsOverSound {
            if !text.isEmpty { ReplyText(text: text, inBubble: true) }
            if let sound {
                VoicePlayLine(store: store, file: sound, line: !text.isEmpty).padding(.top, text.isEmpty ? 0 : 6)
                    .layoutValue(key: PlayLineRow.self, value: true)
            }
        }
    }
}

/// A column whose play line is as wide as the rows over it: the words wrap in the width that they are given, and the
/// play line takes only what it needs, its own width, or that width where its own is wider. **Only the play line is
/// measured at its own width** (`PlayLineRow`): the last row was, so his message with no voice note, whose last row
/// is its words, was measured on one line, as wide as its words were long, and one message of his longer than a line
/// made the whole chat wider than the screen, its line over the page, cards, replies and composer cut at both edges
/// (the sample fleet's Fleet Manager chat, 1 December 2026: about 21 points past each edge of an iPhone 17 Pro).
private struct WordsOverSound: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = sizes(subviews, proposal)
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var top = bounds.minY
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
            subview.place(at: CGPoint(x: bounds.minX, y: top),
                          proposal: ProposedViewSize(width: bounds.width, height: height))
            top += height
        }
    }

    private func sizes(_ subviews: Subviews, _ proposal: ProposedViewSize) -> [CGSize] {
        let given = ProposedViewSize(width: proposal.width, height: nil)
        return subviews.map { subview in
            guard subview[PlayLineRow.self] else { return subview.sizeThatFits(given) }
            let own = subview.sizeThatFits(.unspecified)
            guard let width = proposal.width, own.width > width else { return own }
            return subview.sizeThatFits(given)
        }
    }
}

/// The row of `WordsOverSound` that is the play line.
private struct PlayLineRow: LayoutValueKey {
    static let defaultValue = false
}

/// **One sound plays at a time on the phone**: a voice note of a composer or of a message. The audio session is the
/// playing sound's only while it plays, and a recording stops it.
@MainActor @Observable final class VoicePlayer {
    static let shared = VoicePlayer()

    /// **Nothing plays after the app leaves the front** (the review of 25 November 2026): a voice note that played when
    /// the screen locked went on in the back, with no talk that runs.
    init() {
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    /// The sound that plays, and the one that waits paused, by its key.
    private(set) var playing: String?
    private(set) var paused: String?
    /// How far it has played, 0 to 1.
    private(set) var played: Double = 0
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var following: Task<Void, Never>?

    func share(of key: String) -> Double? { playing == key || paused == key ? played : nil }

    /// A press of a play glyph: it plays, pauses or goes on.
    func toggle(_ key: String, data: Data) {
        if playing == key { pause() } else if paused == key { resume() } else { play(data, key: key) }
    }

    func play(_ data: Data, key: String) {
        guard VoiceNotes.shared.idle else { return }
        stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            let player = try AVAudioPlayer(data: data)
            guard player.play() else { return stop() }
            self.player = player
            playing = key
            played = 0
            follow()
        } catch { stop() }
    }

    func pause() {
        guard let key = playing else { return }
        player?.pause()
        following?.cancel()
        playing = nil
        paused = key
    }

    func resume() {
        guard let key = paused, let player, VoiceNotes.shared.idle, player.play() else { return }
        paused = nil
        playing = key
        follow()
    }

    func stop() {
        following?.cancel()
        following = nil
        let held = player != nil
        player?.stop()
        player = nil
        playing = nil
        paused = nil
        played = 0
        if held { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
    }

    private func follow() {
        following?.cancel()
        following = Task { [weak self] in
            while !Task.isCancelled, let self, let player = self.player {
                guard player.isPlaying else { return self.stop() }
                self.played = player.duration > 0 ? player.currentTime / player.duration : 0
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// The length of a sound, from its bytes.
    static func seconds(of data: Data) -> TimeInterval? { (try? AVAudioPlayer(data: data)).map(\.duration) }
}

extension View {
    /// The composer's own row goes while a recording stands in its place (element 2).
    @ViewBuilder func voiceHides(_ hides: Bool) -> some View {
        if hides { EmptyView() } else { self }
    }
}
