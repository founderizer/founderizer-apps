import FleetCore
import SwiftUI

/// **The talk screen** (element 7; the owner's yes of 25 November 2026, as drawn): full screen, the agent's mark and
/// name, its state in one word, a ring with the sound's bars while it listens, his last words, "Before:" and the last
/// reply dim, and two round buttons, Mute and End. **The read-back** (element 8) takes the ring's place: the words said
/// back, the card's title under them with "Say "yes" or "no", or press.", and No and Yes in the buttons' place. No other
/// control: the talk starts with the press of Talk, and End, a minute of silence or a lost connection close it.
struct TalkPage: View {
    let session: TalkSession
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .title) private var ring: CGFloat = 150

    var body: some View {
        VStack(spacing: 0) {
            AgentMark(name: session.agent, state: session.state == .answering ? .working : .online, size: 74)
            Text(agentName(session.agent)).font(.headline).padding(.top, 10)
            Text(session.stateWords)
                .font(.subheadline)
                .foregroundStyle(session.problem == nil ? Brand.muted : Brand.warning)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
                .accessibilityAddTraits(.updatesFrequently)
                .accessibilityIdentifier("talk-state")
            if let back = session.readBack {
                readBack(back)
            } else {
                // **the ring shows only while it listens** (as drawn); its room stays, so nothing moves
                TalkRing(levels: session.levels, listening: !session.muted, side: ring)
                    .padding(.top, 34)
                    .opacity(session.state == .listening ? 1 : 0)
                said
            }
            Spacer(minLength: 16)
            buttons
        }
        .padding(.horizontal, 22).padding(.top, 26).padding(.bottom, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Brand.canvas)
        .task { await session.start() }
        .onChange(of: session.state) { _, now in if now == .ended { dismiss() } }
        // a talk never outlives its screen
        .onDisappear { session.end() }
    }

    /// His last words, and the last reply dim under them.
    @ViewBuilder private var said: some View {
        if !session.words.isEmpty {
            Text(verbatim: session.words)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(5).truncationMode(.head)
                .padding(.top, 30)
                .accessibilityIdentifier("talk-words")
        }
        if let before = session.before {
            Text("Before: “\(before)”")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Brand.muted)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.top, 12)
                .accessibilityIdentifier("talk-before")
        }
    }

    /// **The read-back** (element 8): the words that go, and what they answer.
    private func readBack(_ back: TalkSession.ReadBack) -> some View {
        VStack(spacing: 0) {
            Text(verbatim: back.question)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.top, 26)
            VStack(alignment: .leading, spacing: 4) {
                if let subject = back.subject { Text(verbatim: subject).font(.subheadline) }
                Text("Say \"yes\" or \"no\", or press.").font(.caption).foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.top, 18)
            .accessibilityElement(children: .combine)
        }
        .accessibilityIdentifier("talk-read-back")
    }

    /// Mute and End; No and Yes while the phone waits for a yes.
    @ViewBuilder private var buttons: some View {
        HStack(spacing: 46) {
            if session.readBack != nil {
                TalkButton(symbol: "xmark", label: String(l10n: "No"), fill: Brand.bubble, glyph: .primary) {
                    session.press(yes: false)
                }
                .accessibilityIdentifier("talk-no")
                TalkButton(symbol: "checkmark", label: String(l10n: "Yes"), fill: Brand.accent,
                           glyph: SendButton.arrow(on: Brand.accent)) {
                    session.press(yes: true)
                }
                .accessibilityIdentifier("talk-yes")
            } else {
                TalkButton(symbol: "mic.slash.fill", label: String(l10n: "Mute"),
                           fill: session.muted ? Color.primary : Brand.bubble,
                           glyph: session.muted ? Brand.canvas : .primary) {
                    session.toggleMute()
                }
                .disabled(session.problem != nil)
                .accessibilityAddTraits(session.muted ? .isSelected : [])
                .accessibilityIdentifier("talk-mute")
                TalkButton(symbol: "xmark", label: String(l10n: "End"), fill: .red, glyph: .white) {
                    session.end()
                }
                .accessibilityIdentifier("talk-end")
            }
        }
    }
}

/// A round button of the talk, 58 points, with its word under it.
private struct TalkButton: View {
    let symbol: String
    let label: String
    let fill: Color
    let glyph: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(glyph)
                    .frame(width: 58, height: 58)
                    .background(fill, in: Circle())
                Text(label).font(.caption2).foregroundStyle(Brand.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }
}

/// **The ring of the talk**: a soft circle with its halo, and the sound's bars in the accent while it listens; at rest
/// otherwise.
private struct TalkRing: View {
    let levels: [Float]
    let listening: Bool
    let side: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Brand.soft.opacity(0.55)).frame(width: side + 52, height: side + 52)
            Circle().fill(Brand.soft).frame(width: side, height: side)
            HStack(spacing: 4) {
                ForEach(Array(levels.enumerated()), id: \.offset) { _, level in
                    Capsule().fill(Brand.accent)
                        .frame(width: 4, height: 8 + 32 * CGFloat(listening ? min(max(level, 0), 1) : 0))
                }
            }
            .animation(.easeOut(duration: 0.1), value: levels)
        }
        .accessibilityHidden(true)
    }
}

extension TalkSession: Identifiable {
    /// **The talk of one agent's chat, as the phone runs it**: the store as its fleet (the sample's own talk in the
    /// sample fleet), the phone's sound, Apple's transcriber and the phone's clock. A voice note that plays stops.
    static func make(for agent: String, in store: MobileStore) -> TalkSession {
        VoicePlayer.shared.stop()
        let audio = TalkAudio()
        return TalkSession(agent: agent, fleet: store.sample ? SampleTalk(store: store) : store, microphone: audio,
                           speech: voiceWords(), speaker: audio, clock: TalkTime())
    }
}
