import AppKit
import FleetMark
import SwiftUI

// **The avatars of the onboarding "Signal"** (the owner's yes of 29 November 2026 to its screens,
// `founderizer-plans/macos-onboarding-designs-2026-11-29/signal-motion/`, with `round11.js` and `stage.js`): the
// welcome page's grid of forty, one avatar alone on a setup step, and the making of an agent on Add agent. Setup's screens
// draw them; they are this file's three views, on the live avatars' one clock (`AvatarClock`).

/// **The colours of a grid's bodies.** `.agents`, the default: each avatar's own quiet colour, as every agent's mark
/// wears it. `.decorative`: the welcome page's bold colours, one for each place of the grid in reading order (or taken
/// in turn when there are fewer); no agent's own mark ever takes one.
enum AvatarPalette {
    case agents
    case decorative([Color])

    /// The colour of the grid's place `index` of `count`; nil for the avatar's own.
    func colour(at index: Int, of count: Int) -> AvatarColour? {
        guard case .decorative(let colours) = self, !colours.isEmpty else { return nil }
        let colour = colours[colours.count == count ? index : index % colours.count]
        guard let rgb = NSColor(colour).usingColorSpace(.sRGB) else { return nil }
        return AvatarColour(red: Double(rgb.redComponent) * 255, green: Double(rgb.greenComponent) * 255,
                            blue: Double(rgb.blueComponent) * 255)
    }
}

extension EnvironmentValues {
    /// **The avatars of these views stand still and only blink**, as under Reduce Motion: a view test sets it, which
    /// cannot set the Mac's own Reduce Motion.
    @Entry var avatarsStill = false
}

/// **The welcome page's grid of avatars** (four rows of ten): each body stands in place, its eyes follow the pointer in
/// the window with its own firmness, and each face changes its look, blinks and shows its habit on a clock of its own,
/// seeded by its seed. A seed that is a number is that avatar of the set (the welcome's composition of `round11.js`:
/// avatars 0 to 39, those from 24 with the 16 more personalities of the grid, so forty faces have forty expressions);
/// any other seed is an agent's name, in the hub's order, and takes that agent's own avatar (`AvatarLook.team`). Each body is drawn at the size that gives it the weight of the others (the stage's
/// zoom), centred in its place. At rest it costs nothing between two events; under Reduce Motion the eyes stay centred
/// and only blink.
struct AvatarGrid: View {
    let seeds: [String]
    let columns: Int
    let size: CGFloat
    let palette: AvatarPalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarsStill) private var still

    init(seeds: [String], columns: Int, size: CGFloat, palette: AvatarPalette = .agents) {
        self.seeds = seeds
        self.columns = columns
        self.size = size
        self.palette = palette
    }

    /// One place of the grid: its avatar, its options, the habit that it shows at first, and its body's scale.
    struct Member: Identifiable {
        let id: Int
        let seed: String
        let look: AvatarLook
        let options: AvatarSim.Options
        let opening: (kind: AvatarShot, since: Double, seconds: Double)?
        /// The share of the place's size at which the avatar is drawn, so every body has about the same weight.
        let zoom: CGFloat
    }

    /// The welcome's habits already under way at its first frame, by avatar (`stage.js`, `openingLooks`).
    static let openings: [Int: (kind: AvatarShot, since: Double, seconds: Double)] = [
        23: (.smile, 0.27, 1.42), 37: (.smile, 0.16, 1.58), 35: (.squint, 0.30, 1.50), 33: (.double, 0.11, 0.64),
        7: (.tilt, 0.54, 1.62), 39: (.lookUp, 0.33, 1.74),
    ]

    /// **The places of the grid.**
    static func members(seeds: [String], palette: AvatarPalette) -> [Member] {
        let numbers = seeds.compactMap { Int($0) }.filter { $0 >= 0 }
        let byNumber = numbers.count == seeds.count && !seeds.isEmpty
        let team = byNumber ? [:] : AvatarLook.team(seeds, stored: AvatarTeams.stored)
        return seeds.enumerated().map { place, seed in
            let look = byNumber ? AvatarLook(index: numbers[place]) : team[seed] ?? AvatarLook(name: seed)
            let set = byNumber ? numbers[place] : place
            // the grid's 16 more expressions only for the welcome's own composition: a name is an agent's, and keeps
            // its own personality (the second reader's N7)
            let personality = byNumber && set >= 24 && set < 24 + AvatarPersonality.grid.count
                ? AvatarPersonality.grid[set - 24] : nil
            let options = AvatarSim.Options(colour: palette.colour(at: place, of: seeds.count), personality: personality,
                                            stationary: true)
            let figure = look.figure
            let zoom = min(63.0 / 80 / (figure.width * figure.height).squareRoot(), 78.0 / 80 / figure.width,
                           70.0 / 80 / figure.height)
            return Member(id: place, seed: seed, look: look, options: options,
                          opening: byNumber ? openings[numbers[place]] : nil, zoom: CGFloat(zoom))
        }
    }

    var body: some View {
        let members = Self.members(seeds: seeds, palette: palette), across = max(1, columns)
        let rows = stride(from: 0, to: members.count, by: across).map { Array(members[$0..<min($0 + across, members.count)]) }
        // the stage's steps: 109.1 across and 91.5 down for places of 80
        Grid(horizontalSpacing: size * 0.364, verticalSpacing: size * 0.144) {
            ForEach(rows.indices, id: \.self) { row in
                GridRow {
                    ForEach(rows[row]) { member in place(member) }
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// One place: the avatar at its zoom, its body's middle at the place's middle.
    private func place(_ member: Member) -> some View {
        let side = size * member.zoom, margin = AvatarLayerView.margin, figure = member.look.figure
        let top = size / 2 + CGFloat(figure.height) * side / 2 - AvatarFigure.anchor.y * side
        return AvatarLive(name: member.seed, look: member.look, size: side, state: .idle, hovers: 0, noticed: false,
                          jumps: 0, reduceMotion: reduceMotion || still, options: member.options, followsPointer: true,
                          opening: member.opening)
            .frame(width: side * (1 + 2 * margin), height: side * (1 + 2 * margin))
            .position(x: size / 2, y: top + side / 2)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
    }
}

/// **One agent's avatar alone, large** (the manager on a setup step): its own avatar, as its marks wear it, its body in
/// place; its eyes follow the pointer in the window, or with `eyesFollowPointer` false look around; it blinks and shows
/// its habit. Under Reduce Motion the eyes stay centred and only blink.
struct AvatarView: View {
    let name: String
    let size: CGFloat
    let eyesFollowPointer: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarsStill) private var still
    @Environment(\.glyphTeam) private var team

    init(name: String, size: CGFloat, eyesFollowPointer: Bool) {
        self.name = name
        self.size = size
        self.eyesFollowPointer = eyesFollowPointer
    }

    var body: some View {
        let margin = AvatarLayerView.margin
        AvatarLive(name: name, look: AvatarTeams.look(of: name, in: team), size: size, state: .idle, hovers: 0,
                   noticed: false, jumps: 0, reduceMotion: reduceMotion || still,
                   options: AvatarSim.Options(stationary: true), followsPointer: eyesFollowPointer)
            .frame(width: size * (1 + 2 * margin), height: size * (1 + 2 * margin))
            .padding(-size * margin)
            .frame(width: size, height: size)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// **An agent's avatar that makes itself, in place** (Add agent's creation): the making of its glyph's place
/// (`MakingGlyph`) from its start, about 12 seconds, which ends with its eyes opening for the first time; then `onEnd`,
/// once, and the portrait in place, which a poke makes react. With `startedAt`, the making began then and went on all
/// the time: a view that shows during it goes on from that frame (Setup's "Adding" page, which shows again), and one
/// that shows after its end shows the made agent at once and calls `onEnd` at once. Under Reduce Motion it is the
/// avatar at rest with its eyes open, and `onEnd` comes at once.
struct AvatarCreation: View {
    let name: String
    let size: CGFloat
    /// When the making began, or nil: it begins when the view shows.
    let startedAt: Date?
    let onEnd: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarsStill) private var still
    @Environment(\.glyphTeam) private var team
    @State private var ended = false

    /// The making's end: its eyes opened (`FleetMotion.Making.eyesOpen`) and blinked once (`firstBlink`).
    static let seconds = 12.0

    init(name: String, size: CGFloat, startedAt: Date? = nil, onEnd: @escaping @MainActor () -> Void) {
        self.name = name
        self.size = size
        self.startedAt = startedAt
        self.onEnd = onEnd
    }

    /// The seconds of the making so far: since `startedAt`, or none for a making that begins now.
    private var elapsed: Double { startedAt.map { max(0, Date().timeIntervalSince($0)) } ?? 0 }

    var body: some View {
        let look = AvatarTeams.look(of: name, in: team)
        Group {
            if reduceMotion || still {
                AvatarStill(look: look, size: size, state: .idle)
                    .onAppear { end() }
            } else if ended || elapsed >= Self.seconds {
                // made: the portrait in place, whose eyes follow the pointer and react to a poke (the owner's "maybe
                // clicking on the agents could make them react?"; a new agent reacts only after its making)
                AvatarLive(name: name, look: look, size: size, state: .idle, hovers: 0, noticed: false, jumps: 0,
                           reduceMotion: false, options: AvatarSim.Options(stationary: true))
                    .frame(width: size * (1 + 2 * AvatarLayerView.margin), height: size * (1 + 2 * AvatarLayerView.margin))
                    .padding(-size * AvatarLayerView.margin)
                    .allowsHitTesting(false)
                    // a making that ended while no view showed it ends here at once
                    .onAppear { end() }
            } else {
                MakingGlyph(name: name, look: look, words: "", size: size)
                    .onAppear {
                        if startedAt == nil { GlyphMakingClock.restart(name) } else { GlyphMakingClock.resume(name, elapsed: elapsed) }
                    }
                    .task(id: name) {
                        try? await Task.sleep(for: .seconds(max(0, Self.seconds - elapsed)))
                        if !Task.isCancelled { end() }
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        // another agent's making ends once too (the second reader's N7)
        .onChange(of: name) {
            ended = false
            // the still picture stays the same view: a new name ends at once under Reduce Motion too (the reader's S9)
            if reduceMotion || still { end() }
        }
    }

    private func end() {
        guard !ended else { return }
        ended = true
        onEnd()
    }
}
