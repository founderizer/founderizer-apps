import AppKit
import FleetMark
import SwiftUI

// An agent's own mark: **its avatar**, a soft shape in a quiet colour with live eyes, from its name and its place in the
// hub's list of agents, so an agent looks the same on every page, on every Mac and in every run (the owner's "Yes, use
// these" of 28 November 2026; it took the place of the glyph). The provider's icon is for the provider and its
// account, not for the agent. Where the agent itself is what the eye is on, its eyes live: they follow the pointer,
// blink, notice him and show what it does, and its body moves a little while it works, plainly enough to be the one sign
// of work (an agent at work has no dot). Elsewhere it is the avatar at rest in its state. See UI-PATTERNS.md.
//
// The avatar itself — `AvatarLook`, its motion `AvatarSim` and its painting `AvatarPainter` — is `FleetMark`, which this
// app and the owner's iPhone app both link. The views are this app's own (`AvatarViews.swift`).

/// **The sizes of an agent's glyph**, and every glyph of the app stands at one of them. The owner, 27 October 2026, of
/// two dot sizes side by side: "why are they different?!?! they should all be like the smaller ones" — and the
/// glyphs came in ten sizes, 14 to 48 points, most of them under 6 points apart, so two lists side by side drew one
/// agent at two sizes that read as a mistake. Four steps, each a clear step from the next, and a fifth on the two
/// pages where the glyph makes itself (`making`).
enum GlyphSize {
    /// Beside a name in a line of words: a select, a server's agents, a Tasks card, Knowledge, a conversation, agent
    /// messages, Secrets, a request's "From".
    static let inline: CGFloat = 16
    /// The leading mark of a form row (`RowMark`, as wide as its column): Conversations, a person's page, Access; the
    /// chat's pill (the lead's call on T-04); and the head of an agent's page, whose name begins where its rows' words do.
    static let row: CGFloat = 22
    /// A list of agents: the main sidebar, and the first card of an agent's status panel and of a task's panel.
    static let list: CGFloat = 28
    /// The mark over a setup step, the agents to choose from in Add person, and the agent on the card that deletes it.
    static let hero: CGFloat = 48
    /// **The glyph that makes itself on "Adding <agent>" and "Setting up <agent>"** (`AgentGlyph.making`; the owner,
    /// 20 November 2026, of those pages: "while you're at it, maybe in these sscreens we can make the icon larger to be
    /// more important"): twice a setup step's mark, and its whole motion with it. It is the size of those pages also
    /// while it stands still: under Reduce Motion, or on the chat's "Setting up" of an agent that this Mac does not
    /// add.
    static let making: CGFloat = 96
}

struct AgentGlyph: View {
    let name: String
    /// nil: the agent's presence as the window knows it (`glyphPresence`), so one agent wears one look in every place
    /// of a screen; an agent the window does not know is the avatar at rest, with no dot.
    var presence: AgentPresence?
    var size: CGFloat = GlyphSize.list
    /// **Whether this mark shows the agent's work by moving**: only where the agent itself is what the eye is on —
    /// its row of the main sidebar, the pill over its chat, its status panel, the chat's "Thinking", the head of a
    /// task's panel, a task's live line and a card of Working. A table draws an agent at work at rest, so a screen
    /// does not move in many places for one agent. Its eyes live there too (`live`).
    var moves = false
    /// **Its status dot stands on its lower right corner, by default** (D-8 item 2, "as everywhere else"; fix round 2 of
    /// 29 October 2026): wherever the mark stands for the agent, it wears the dot of the presence it shows, as its
    /// sidebar row does. False where the caller draws no status.
    var dot = true
    /// What the dot's ring stands on, so the ring parts the dot from the mark: nil for a card's surface on a card and the
    /// canvas elsewhere.
    var ground: Color?
    /// It wobbles and smiles once when this turns true: the agent took his answer to its request (`NeedsBoard.took`).
    var jumps = false
    /// **The moving words of "Adding <agent>" or "Setting up <agent>" under it, while the avatar makes itself**
    /// (`MakingGlyph`; the owner's "Yes, build it" of 20 November 2026): the sequence of its making from the agent's
    /// one clock, and the light of those words over it; at its end the eyes open for the first time. Nil everywhere
    /// else. It stands still under Reduce Motion.
    var making: String?
    /// False: it makes itself only for an agent that this Mac adds (`glyphAdding`), or to go on with a making of its
    /// agent that shows as it comes (the chat's own "Setting up", which also shows while the session of an agent that
    /// ran for weeks starts again: the owner's words were "when creating an agent or setitng it up for the first
    /// time"). Else it stands still.
    var begins = true
    /// **Its eyes live here also where it shows no work** (`AgentAvatar`: the sidebar's row, the agent's page and
    /// panels, a select): where the agent itself is what the eye is on. The large marks (48 points and more) live too.
    var live = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.glyphTeam) private var team
    @Environment(\.glyphPresence) private var presences
    @Environment(\.glyphThinks) private var thinking
    @Environment(\.glyphRowHovered) private var rowHovered
    @Environment(\.onCard) private var onCard
    @Environment(\.glyphDots) private var dots
    @Environment(\.glyphAdding) private var adding
    @State private var pops = 0
    @State private var hovers = 0
    @State private var jumped = 0

    private struct Pop { var scale = 1.0 }

    /// A mark shows work only for an agent at work by a current reading (`working`; at work by an old one it rests,
    /// `workingAtLastRead`), and never with Reduce Motion.
    static func moves(_ presence: AgentPresence?, reduceMotion: Bool) -> Bool { presence == .working && !reduceMotion }

    var body: some View {
        let look = AvatarTeams.look(of: name, in: team)
        let state = presence ?? presences[name]
        let lives = live || moves || size >= GlyphSize.hero
        let avatar = Self.avatarState(state, thinks: thinking.contains(name), works: moves)
        Group {
            if let making, !reduceMotion, begins || adding.contains(name) || GlyphMakingClock.showing(name) {
                MakingGlyph(name: name, look: look, words: making, size: size)
            // Layers that one clock moves only while they move. A SwiftUI timeline made the window update its whole view
            // tree for each frame: about 30% of a processor core for two glyphs of 18 points.
            } else if lives {
                AvatarLive(name: name, look: look, size: size, state: avatar, hovers: hovers, noticed: rowHovered,
                           jumps: jumped, reduceMotion: reduceMotion)
                    .frame(width: size * (1 + 2 * AvatarLayerView.margin), height: size * (1 + 2 * AvatarLayerView.margin))
                    .padding(-size * AvatarLayerView.margin)
                    .allowsHitTesting(false)
            } else {
                AvatarStill(look: look, size: size, state: avatar)
            }
        }
        .frame(width: size, height: size)
        .keyframeAnimator(initialValue: Pop(), trigger: pops) { view, pop in view.scaleEffect(pop.scale) } keyframes: { _ in
            KeyframeTrack(\.scale) {
                SpringKeyframe(1.18, duration: 0.14)
                SpringKeyframe(1, duration: 0.45, spring: .bouncy)
            }
        }
        // **The pointer on a live avatar gives it a small wobble**; an avatar at rest makes the small jump that the
        // glyph made. Work starts without a jump. An avatar that makes itself has a jump of its own in its sequence.
        .onHover { inside in
            guard inside && !reduceMotion && making == nil else { return }
            if lives { hovers += 1 } else { pops += 1 }
        }
        .onChange(of: jumps) { _, now in
            guard now && !reduceMotion else { return }
            if lives { jumped += 1 } else { pops += 1 }
        }
        // **The avatar at rest that begins to make itself starts its agent's making again** (his press on Add agent);
        // an avatar that comes making goes on from the agent's clock.
        .onChange(of: making != nil) { was, now in if !was && now { GlyphMakingClock.restart(name) } }
        .accessibilityHidden(true)
        // The one dot of the app, 6 points at every size of the mark, its centre on the mark's lower right corner; it
        // neither jumps nor moves with the avatar, and its words are its hover and its VoiceOver label (`StatusDot`).
        .overlay(alignment: .bottomTrailing) {
            if dot, dots, let state {
                StatusDot(presence: state, ring: ground ?? (onCard ? FleetStyle.surface : FleetStyle.canvas))
                    .offset(x: StatusDot.side / 2, y: StatusDot.side / 2)
            }
        }
        // **An avatar that makes itself keeps the mock-up's room under it**: the step's gap grows with the mark, 36 pt
        // under the pages' 96 as 18 under the mock-up's 48, so its rings stop at the title, as he saw them. Also when
        // it stands still, so the page does not move between the two.
        .padding(.bottom, making == nil ? 0 : max(0, SetupMetrics.gap * (size / GlyphSize.hero - 1)))
    }
}

extension EnvironmentValues {
    /// The names of the hub's agents in the hub's order, for the glyphs. The window gives it one time.
    @Entry var glyphTeam: [String] = []
    /// Every agent's presence, as the window reads it, for the glyphs that are given none: the Agents table drew
    /// Scout filled and Mini in colour while the sidebar beside it drew Scout in setup and Mini offline.
    @Entry var glyphPresence: [String: AgentPresence] = [:]
    /// The notices stand over a conversation or a task thread, whose column is the narrower one of prose (`BandNotice`).
    @Entry var noticeReading = false
    /// False where a glyph is the subject of what shows and no status: **a setup step's mark draws no dot** (the lead's
    /// call of 29 October 2026, fix round 2; `SetupStep`), as the agent being set up is the step's subject.
    @Entry var glyphDots = true
    /// The agents that this Mac adds, until their chat opens (`FleetStore.isAdding`): the chat's own "Setting up" makes
    /// their glyph (`AgentGlyph.begins`). The window gives it.
    @Entry var glyphAdding: Set<String> = []
    /// **The agents that work on his newest chat message** (`FleetStore.thinks`, the chat's "Thinking"): their avatars
    /// think, with their eyes up to one side; an agent at work on a task reads. The window gives it.
    @Entry var glyphThinks: Set<String> = []
    /// The pointer is on the row of this mark (`ChatRow`): its avatar notices him.
    @Entry var glyphRowHovered = false
}

/// The looks of the last team, so that each glyph does not find them again: also each badge of an agent in a
/// request's words (`CardBadges`).
@MainActor enum GlyphTeams {
    private static var names: [String] = []
    private static var looks: [String: GlyphLook] = [:]

    /// An agent that is not in the team (an earlier agent of an old task) has the first look of its name.
    static func look(of name: String, in team: [String]) -> GlyphLook {
        if team != names { names = team; looks = GlyphLook.team(team) }
        return looks[name] ?? GlyphLook(name: name)
    }
}

/// **An agent's own colour, where a control speaks to that agent** (the owner's yes of 28 October 2026, D-6: a chat's Send
/// in the agent's colour): **its avatar's own colour** since 29 November 2026 (before, the middle of its glyph's
/// gradient), so the Send reads as the avatar beside it. **Its ink is white wherever white reads 3:1
/// on it** — the least a symbol asks — **and near-black (`FleetStyle.ink`) on the lighter hues** (fix round 3, item 53):
/// D-6 approved a white arrow on blue and orchid, and the lighter mid colour of fix round 2 had turned both near-black
/// by a rule that took whichever ink stood further from it.
struct AgentTint {
    let fill: Color
    let ink: Color

    /// **An agent's own colour is its avatar's** (the owner, 29 November 2026: one colour per agent in every view; the
    /// second reader's M2): the Send of its chat, its Recommended badge, its part of the Agents strip and of the charts,
    /// in the bold colour that its avatar wears, with the same ink rule.
    @MainActor init(agent: String, team: [String]) {
        let colour = AvatarTeams.look(of: agent, in: team).colour
        let tint = Self.tint(of: [colour.red / 255, colour.green / 255, colour.blue / 255])
        fill = tint.fill
        ink = tint.ink
    }

    /// The colour of a look that no agent of the team has: a model's in Settings › Stats, where the models of one chart
    /// take the looks of a team of their own (`GlyphLook.team`), so they differ as a team's agents do: the middle of
    /// its gradient.
    @MainActor init(look: GlyphLook) {
        func components(_ color: Color) -> [CGFloat] {
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return [0, 0, 0] }
            return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent]
        }
        let tint = Self.tint(of: zip(components(look.light), components(look.deep)).map { ($0 + $1) / 2 })
        fill = tint.fill
        ink = tint.ink
    }

    /// A colour of sRGB parts and its ink, by white's contrast on it (WCAG 2): **white wherever white reads 3:1 on
    /// it**, the least a symbol asks, and near-black (`FleetStyle.ink`) on the lighter colours.
    @MainActor private static func tint(of rgb: [CGFloat]) -> (fill: Color, ink: Color) {
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            func linear(_ value: CGFloat) -> CGFloat { value <= 0.040_45 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
        }
        let light = luminance(rgb)
        return (fill: Color(.sRGB, red: Double(rgb[0]), green: Double(rgb[1]), blue: Double(rgb[2])),
                ink: 1.05 / (light + 0.05) >= 3 ? Color.white : FleetStyle.ink)
    }
}

/// An agent as its glyph with the status dot of a presence its caller knows, on the ground its caller names. The dot is
/// the one dot of the app, 6 points at every size of the glyph, with a ring of the surface under it, and its centre on
/// the glyph's lower right corner: it grew with the glyph and stood 11 points beside the sidebar's 6 on every agent page
/// (the owner, 27 October 2026: "they should all be like the smaller ones"). Every glyph draws it (`AgentGlyph.dot`).
struct AgentAvatar: View {
    let name: String
    let presence: AgentPresence
    var size: CGFloat = GlyphSize.list
    var surface = FleetStyle.surface
    /// The mark shows the agent's work by moving (`AgentGlyph.moves`): the head of its status panel. Its eyes live
    /// in every place of this view (`AgentGlyph.live`).
    var moves = false

    var body: some View {
        AgentGlyph(name: name, presence: presence, size: size, moves: moves, ground: surface, live: true)
    }
}
