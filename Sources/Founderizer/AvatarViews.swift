import AppKit
import FleetCore
import FleetMark
import SwiftUI
import Synchronization

// **An agent's avatar on the Mac**: the soft shape with live eyes that takes the place of its glyph wherever its mark
// shows (the owner's "Yes, use these" of 28 November 2026; `AvatarLook`, `AvatarSim` and `AvatarPainter` in FleetMark).
// Two forms, one look:
//
// - **Live** (`AvatarLive`, `AvatarLayerView`): where the agent itself is what the eye is on, the places where its glyph
//   moved for its work (its sidebar row, the pill over its chat, its status panel, the chat's "Thinking", the head of a
//   task's panel, a task's live line and a card of Working), the agent's page and the large marks. Its eyes follow the
//   pointer, blink on their own clock, notice him, show its state, and its body moves a little while it works. The body
//   is painted into a layer only while it bends; the eyes are painted into a layer of their own at each frame in which
//   they move; the work motion turns and moves the two together, on the layers.
// - **Still** (`AvatarStill`): in tables, lists and lines, the avatar at rest in its state, as a picture painted once.
//
// **One clock for every live avatar** (`AvatarClock`), which draws a frame only while one of them moves and stands
// still between their events (a blink, a glance, the pointer): the app does no work for an avatar at rest, and none for
// an avatar that no window shows. A new state of another agent changes nothing here (`AvatarLayerView.show`).

extension AgentGlyph {
    /// **The avatar's state from what the app knows** (point 6 of the brief): at work on his message, thinking; at work on
    /// a task, reading; a card or a problem that waits for him, needs; at its usage limit, tired; away, in setup or with
    /// no reading, asleep. Work shows only where the mark shows work (`works`), and only by a current reading.
    static func avatarState(_ presence: AgentPresence?, thinks: Bool, works: Bool) -> AvatarState {
        switch presence {
        case .working?: works ? (thinks ? .thinking : .reading) : .idle
        case .attention?: .needs
        case .limited?: .tired
        case .offline?, .setup?, .unknown?: .asleep
        case .workingAtLastRead?, .online?, nil: .idle
        }
    }
}

/// The avatars of the last team, so that each mark does not find them again.
@MainActor enum AvatarTeams {
    /// The avatars of each team that a window gave, by the team (the main window's and a card window's can differ).
    private static var looks: [[String]: [String: AvatarLook]] = [:]
    /// **The avatars that the hub keeps** (UI-API 1.426, AV-S2), by the agent: each mark draws its agent's own, and the
    /// rule over the order gives only an agent with none its next free avatar, as the hub gives it
    /// (`AvatarLook.team(_:stored:)`): so a removal changes no other face, and Add agent's preview is the hub's choice.
    private(set) static var stored: [String: AvatarLook] = [:]

    /// The kept avatars of a reading's agents (`FleetStore.state`); a change finds every team's avatars again.
    static func read(_ agents: [FleetAgent]) {
        var kept: [String: AvatarLook] = [:]
        for agent in agents {
            guard let parts = agent.avatar,
                  let look = AvatarLook(stored: parts.shape, colour: parts.colour, personality: parts.personality) else { continue }
            kept[agent.name] = look
        }
        guard kept != stored else { return }
        stored = kept
        looks = [:]
    }

    /// An agent that is not in the team (an earlier agent of an old task) has its kept avatar, or else the first avatar
    /// of its name.
    static func look(of name: String, in team: [String]) -> AvatarLook {
        if let known = looks[team] { return known[name] ?? stored[name] ?? AvatarLook(name: name) }
        if looks.count > 8 { looks = [:] }
        let made = AvatarLook.team(team, stored: stored)
        looks[team] = made
        return made[name] ?? stored[name] ?? AvatarLook(name: name)
    }
}

// MARK: - The still avatar

/// **The avatar at rest in a state**, as a picture painted once for each avatar, size, state and screen scale. A press
/// inside its shape makes it react as a live avatar does, for the reaction alone (`AvatarReaction`); it holds no view
/// of its own until a press lands on it (`AvatarStillPress`).
struct AvatarStill: View {
    let look: AvatarLook
    let size: CGFloat
    let state: AvatarState
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarsStill) private var still

    var body: some View {
        let picture = Group {
            if let image = AvatarStills.image(look, size: size, scale: scale, state: state) {
                Image(decorative: image, scale: scale).resizable().interpolation(.high).frame(width: size, height: size)
            } else {
                Color.clear.frame(width: size, height: size)
            }
        }
        // under Reduce Motion it does not react, and reads no press
        if Self.presses, !reduceMotion, !still {
            picture.modifier(AvatarStillPress(target: AvatarReaction.Target(look: look, size: size, state: state,
                                                                            square: CGRect(x: 0, y: 0, width: size, height: size))))
        } else {
            picture
        }
    }

    /// The press route of each picture (`AvatarStillPress`). A view test's measure of what it costs on a long board
    /// turns it off (the validator's AV2-S1); the app never does.
    static var presses = true
}

/// **How a still avatar learns of a press, with no view of its own** (the validator's AV2-S1, the reader's MUST of 2
/// December 2026): an AppKit view over each still made the scroll of a Tasks board of 320 tasks 20-28% slower and of a
/// chat of 300 messages 50-70%. So a still reads nothing at rest and in a scroll. A press makes the clock put its point
/// here for a moment (`AvatarStillPresses`); only then each still reads its square once, in its window's space
/// (`frame(in: .global)`), and the still that holds the press stands a view for its reaction (`AvatarStillSpot`), which
/// checks the press in its window as a badge's view does (`AvatarClock.answer`) and goes at the reaction's end.
private struct AvatarStillPress: ViewModifier {
    let target: AvatarReaction.Target
    /// Its view stands: made for a press, and kept while its reaction plays.
    @State private var stands = false
    /// The last press that it read. A still reads its square once for each press, so a still that comes under the
    /// point later (a scroll or a reflow just after the press) does not react to it; and a press while its view stood
    /// reached that view already (`AvatarClock.clicked`), so it does not play the reaction again at its end.
    @State private var read = 0

    func body(content: Content) -> some View {
        content.overlay {
            if stands {
                AvatarStillSpot(target: target) {
                    read = AvatarStillPresses.shared.press?.number ?? read
                    stands = false
                }.allowsHitTesting(false)
            } else if let press = AvatarStillPresses.shared.press, press.number != read {
                Color.clear.allowsHitTesting(false)
                    .onGeometryChange(for: Bool.self) { press.lands(on: $0.frame(in: .global)) } action: { lands in
                        read = press.number
                        if lands { stands = true }
                    }
            }
        }
    }
}

/// **The press that the still avatars read** (`AvatarStillPress`), for a moment after it (`AvatarClock.ask`): its
/// number and its point in its window's space. Nil the rest of the time: no still reads its square then.
@MainActor @Observable final class AvatarStillPresses {
    static let shared = AvatarStillPresses()

    fileprivate(set) var press: AvatarStillPressPoint? = nil
    /// The views that stills made for the presses of their own window (`AvatarClock.answer`): a view test's count, which
    /// says that only the still under a press makes one.
    @ObservationIgnored fileprivate(set) var made = 0

    /// The first still that reads a press: the clock watches the presses from now on.
    private init() { AvatarClock.shared.watchPresses() }
}

/// A press as the still avatars read it (`AvatarStillPresses`): its number, and its point in the space of SwiftUI's
/// `.global` in a host, which is its window's frame from the top left corner, title bar included, wherever the host
/// stands in the window (measured on 2 December 2026, with a host inside a plain view, in a window with a title bar and
/// in one without; a view test holds it).
struct AvatarStillPressPoint: Equatable, Sendable {
    let number: Int
    let place: CGPoint

    /// The point of a press in its window (`NSEvent.locationInWindow`, from the bottom left corner) in that space.
    @MainActor init(number: Int, at point: NSPoint, in window: NSWindow) {
        self.number = number
        place = CGPoint(x: point.x, y: window.frame.height - point.y)
    }

    /// Whether a still's square holds the press; its view then checks the press in its window (`AvatarClock.answer`).
    func lands(on square: CGRect) -> Bool { square.contains(place) }
}

/// **The view of a still avatar that a press landed on** (`AvatarStillPress`): over the picture, it takes no press
/// itself, so the press goes on to the row or the button under it. Once it stands in its window it answers the press
/// that made it (`AvatarClock.answer`), and it goes (`done`) when that press does not make it react, or when its
/// reaction ends. A press while it reacts reaches it as a badge's view (`AvatarClock.clicked`).
private struct AvatarStillSpot: NSViewRepresentable {
    let target: AvatarReaction.Target
    let done: () -> Void

    func makeNSView(context: Context) -> SpotView { SpotView() }

    func updateNSView(_ view: SpotView, context: Context) {
        view.target = target
        view.done = done
    }

    final class SpotView: NSView, AvatarSpot {
        var target: AvatarReaction.Target?
        var done: (() -> Void)?
        private lazy var reaction = AvatarReaction(host: self) { [weak self] in self?.done?() }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return reaction.end() }
            AvatarClock.shared.add(spot: self)
            // after the update that made it, outside SwiftUI's update
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.window != nil else { return }
                    AvatarClock.shared.answer(self)
                    if !self.reaction.plays { self.done?() }
                }
            }
        }

        func poke(at windowPoint: NSPoint) {
            guard let target, AvatarReaction.hits(convert(windowPoint, from: nil), target) else { return }
            reaction.play(target)
        }

        var middles: [NSPoint] { target.map { [convert(AvatarReaction.middle(of: $0), to: nil)] } ?? [] }

        func holds(_ windowPoint: NSPoint) -> Bool { target?.square.contains(convert(windowPoint, from: nil)) ?? false }
    }
}

@MainActor enum AvatarStills {
    private struct Key: Hashable {
        let look: AvatarLook, size: CGFloat, scale: CGFloat, state: AvatarState
    }
    private static var made: [Key: CGImage] = [:]

    static func image(_ look: AvatarLook, size: CGFloat, scale: CGFloat, state: AvatarState) -> CGImage? {
        let key = Key(look: look, size: size, scale: max(1, scale), state: state)
        if let known = made[key] { return known }
        let image = AvatarPainter.image(AvatarSim.still(look, size: Double(size), state: state), scale: Double(key.scale))
        made[key] = image
        return image
    }

    /// Whether a still picture of this avatar at this size was painted: a view test's probe of the places that draw it.
    static func painted(_ look: AvatarLook, size: CGFloat) -> Bool { made.keys.contains { $0.look == look && $0.size == size } }
}

/// **An agent's avatar in a badge of a text** (a request card's words, a chat's; the validator's AV-S3 of 29 November
/// 2026): its still picture, as its marks show it at rest, eyes closed while it is away. Painted once for each avatar,
/// size and scale, and from any thread, since a chat's renderer draws its badges where SwiftUI calls it.
enum AvatarBadges {
    private struct Key: Hashable { let code: Int, side: Int, scale: Int, asleep: Bool }
    private static let made = Mutex<[Key: CGImage]>([:])
    /// The avatars that badges drew, by their code (`AvatarLook.code`) and closed eyes: a view test's probe.
    static let drawn = Mutex<Set<[Int]>>([])

    static func draw(_ code: Int, asleep: Bool, in place: CGRect, context: inout GraphicsContext) {
        let side = max(1, Int(min(place.width, place.height).rounded())), scale = max(1, Int(context.environment.displayScale.rounded(.up)))
        let key = Key(code: code, side: side, scale: scale, asleep: asleep)
        let image = made.withLock { $0[key] } ?? {
            let pose = AvatarSim.still(AvatarLook(code: code), size: Double(side), state: asleep ? .asleep : .idle)
            let image = AvatarPainter.image(pose, scale: Double(scale))
            if let image { made.withLock { $0[key] = image } }
            return image
        }()
        guard let image else { return }
        drawn.withLock { _ = $0.insert([code, asleep ? 1 : 0]) }
        let square = CGRect(x: place.midX - CGFloat(side) / 2, y: place.midY - CGFloat(side) / 2, width: CGFloat(side),
                            height: CGFloat(side))
        context.draw(Image(decorative: image, scale: CGFloat(scale)), in: square)
    }
}

// MARK: - A still avatar's reaction

/// **The pokes that made a portrait react, live or still, in this run of the app**: a view test's count (Setup's
/// click test reads it), as `BadgeDraws` counts the badges' drawings. Nothing in the app reads it.
@MainActor enum AvatarPokeProbe {
    private(set) static var count = 0
    static func note() { count += 1 }
}

/// The avatar of a place that a press makes react (`AvatarReaction`): its look, side and state, and its square in the
/// host view's flipped coordinates.
struct AvatarReactionTarget: Equatable, Sendable {
    let look: AvatarLook
    let size: CGFloat
    let state: AvatarState
    let square: CGRect
}

/// **A place that shows an avatar as a still picture** (the badges of a card's or a chat's words, and a still while a
/// press made its view: `AvatarStillSpot`): a press of the primary button inside the avatar's own shape makes it react
/// (`AvatarReaction`). The clock's watch of the presses tells it (`AvatarClock.clicked`); it takes no press itself, so
/// the press still does what it did.
@MainActor protocol AvatarSpot: AnyObject {
    var window: NSWindow? { get }
    /// A press at this point of its window: the avatar under it reacts, if one is there.
    func poke(at windowPoint: NSPoint)
    /// Whether a point of its window is in the square of one of its avatars: the cheap test before any other.
    func holds(_ windowPoint: NSPoint) -> Bool
    /// A point of the window inside each of its avatars' shapes: a view test's probe.
    var middles: [NSPoint] { get }
}

/// **A still avatar reacts to a press as a live one does** (the owner, 29 November 2026: "maybe clicking on the agents
/// could make them react? (poking?)", then "and I mean always"): for the reaction alone a live avatar stands over the
/// picture in the same pose (`AvatarLayerView`), its eyes widen, blink once and settle, and it goes again, so a still
/// costs nothing at rest and the picture under it is not drawn again. Its eyes do not follow the pointer. A press while
/// it reacts changes nothing; under Reduce Motion its place does not react at all.
@MainActor final class AvatarReaction {
    typealias Target = AvatarReactionTarget

    /// How long the live avatar stands over the picture: the poke, and its eyes' settling.
    static let seconds = AvatarShot.surprise.seconds + 0.6
    /// The reactions that played, for a view test.
    private(set) static var played = 0

    private weak var host: NSView?
    private var live: AvatarLayerView?
    private var ends: DispatchWorkItem?
    /// Told when a reaction ends at its time: a still's view then goes (`AvatarStillSpot`).
    private let ended: (() -> Void)?

    init(host: NSView, ended: (() -> Void)? = nil) {
        self.host = host
        self.ended = ended
    }

    /// Its live avatar stands over the picture now.
    var plays: Bool { live != nil }

    /// The still pose of a target, as its picture shows it, kept for the next press.
    private struct Key: Hashable {
        let look: AvatarLook, size: CGFloat, state: AvatarState
    }
    private static var poses: [Key: AvatarPose] = [:]
    private static func pose(_ target: Target) -> AvatarPose {
        let key = Key(look: target.look, size: target.size, state: target.state)
        if let known = poses[key] { return known }
        if poses.count > 64 { poses = [:] }
        let pose = AvatarSim.still(target.look, size: Double(target.size), state: target.state)
        poses[key] = pose
        return pose
    }

    /// Whether a point of the host (flipped) is inside the avatar's own shape: a press beside it, in the corner of its
    /// square, makes nothing react.
    static func hits(_ point: NSPoint, _ target: Target) -> Bool {
        guard target.square.contains(point) else { return false }
        return AvatarPainter.path(pose(target).outline)
            .contains(CGPoint(x: point.x - target.square.minX, y: point.y - target.square.minY))
    }

    /// The middle of the avatar's body in the host: a view test's point inside its shape.
    static func middle(of target: Target) -> NSPoint {
        let box = pose(target).bounds
        return NSPoint(x: target.square.minX + box.midX, y: target.square.minY + box.midY)
    }

    /// The avatar of `target` reacts.
    func play(_ target: Target) {
        guard let host, live == nil else { return }
        let margin = AvatarLayerView.margin * target.size
        let view = AvatarLayerView(frame: target.square.insetBy(dx: -margin, dy: -margin))
        host.addSubview(view)
        view.show(name: "", look: target.look, size: target.size, state: target.state, hovers: 0, noticed: false, jumps: 0,
                  reduceMotion: false, followsPointer: false)
        view.layoutSubtreeIfNeeded()
        view.poke()
        live = view
        Self.played += 1
        let ends = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.end()
                self?.ended?()
            }
        }
        self.ends = ends
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.seconds, execute: ends)
    }

    /// The picture again: the live avatar goes.
    func end() {
        ends?.cancel()
        ends = nil
        live?.removeFromSuperview()
        live = nil
    }
}

// MARK: - The live avatar

/// **The live avatar**, as layers that its clock moves.
struct AvatarLive: NSViewRepresentable {
    let name: String
    let look: AvatarLook
    let size: CGFloat
    let state: AvatarState
    /// Each time the pointer comes onto the avatar, one more: a small wobble.
    let hovers: Int
    /// The pointer is on its row: it looks up, its eyes a little wider (`ChatRow`).
    let noticed: Bool
    /// Each time it took his answer to its request, one more (`AgentGlyph.jumps`).
    let jumps: Int
    let reduceMotion: Bool
    /// A decorative grid's colour, personality and body in place (`AvatarSim.Options`); none for an agent's mark.
    var options = AvatarSim.Options()
    /// Its eyes follow the pointer; false: they look around and blink.
    var followsPointer = true
    /// A habit under way when it first shows, begun so many seconds ago, for so long (`AvatarSim.opening`).
    var opening: (kind: AvatarShot, since: Double, seconds: Double)?

    func makeNSView(context: Context) -> AvatarLayerView { AvatarLayerView() }
    func updateNSView(_ view: AvatarLayerView, context: Context) {
        view.show(name: name, look: look, size: size, state: state, hovers: hovers, noticed: noticed, jumps: jumps,
                  reduceMotion: reduceMotion, options: options, followsPointer: followsPointer, opening: opening)
    }
}

/// **The layers of a live avatar**: a holder, which the work motion turns, moves and scales about the avatar's bottom
/// centre; in it the body's picture and, over it, the eyes' picture. The view is larger than the avatar's square by
/// `margin` on each side, so a bob, a poke and a wide look stay inside it.
final class AvatarLayerView: NSView {
    /// The room around the square, as a share of its side.
    static let margin: CGFloat = 0.15

    private(set) var name = ""
    private var look: AvatarLook?
    private var options = AvatarSim.Options()
    private var followsPointer = true
    private var size: CGFloat = 0
    private var state = AvatarState.idle
    private var reduceMotion = false
    private var hovers = 0, noticed = false, jumps = 0
    private var sim: AvatarSim?
    private let holder = CALayer(), body = CALayer(), eyes = CALayer()
    /// Each eye as layers that move, so a frame paints no picture of them (`EyeLayers`).
    private var eyeShapes: [EyeLayers] = []
    /// What the two pictures show now: the outline of the body's, the eyes of the eyes'.
    private var paintedOutline: [CGPoint] = []
    private var paintedEyes: [AvatarEyePose] = []
    private var scale: CGFloat = 2
    /// It moves and needs each frame; else nothing moves until `due`, its next event.
    private(set) var awake = true
    private(set) var due: CFTimeInterval = 0
    /// Its body moves: the clock draws at its full rate.
    var smooth: Bool { sim?.bodyMoving ?? false }
    /// It counts in the clock while it is in a window.
    private var counted = false
    /// The changes that `show` made: a view test reads it, to see that another agent's new state changes no avatar.
    static var changes = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(holder)
        holder.addSublayer(body)
        holder.addSublayer(eyes)
        for part in [holder, body, eyes] { part.actions = ["contents": NSNull(), "transform": NSNull(), "bounds": NSNull(), "position": NSNull()] }
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { nil }

    isolated deinit { if counted { AvatarClock.shared.remove(self) } }

    override var isFlipped: Bool { true }
    /// A click goes to the row or the button under the avatar.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// **What SwiftUI gives**: only a change of its own agent's look, size or state, or a hover, does anything, so a new
    /// state of another agent, which updates every mark of the window, paints none.
    func show(name: String, look: AvatarLook, size: CGFloat, state: AvatarState, hovers: Int, noticed: Bool, jumps: Int,
              reduceMotion: Bool, options: AvatarSim.Options = AvatarSim.Options(), followsPointer: Bool = true,
              opening: (kind: AvatarShot, since: Double, seconds: Double)? = nil) {
        let now = CACurrentMediaTime()
        var changed = false
        self.name = name
        self.followsPointer = followsPointer
        // a change while a plan plays goes to the avatar of now, not to the plan's end (the second reader's M1)
        if look != self.look || size != self.size || options != self.options || state != self.state
            || reduceMotion != self.reduceMotion || hovers != self.hovers || noticed != self.noticed || jumps != self.jumps {
            unplan(at: now)
        }
        if look != self.look || size != self.size || options != self.options || sim == nil {
            self.look = look
            self.size = size
            self.state = state
            self.options = options
            var played = options
            played.workOnLayers = true
            widestBase = look.figure.eyeRadius(size: Double(size), personality: options.personality ?? look.personality)
            sim = AvatarSim(look: look, size: Double(size), seed: AvatarClock.shared.seed(for: look), now: now, state: state,
                            options: played)
            if let opening, !reduceMotion { sim?.opening(opening.kind, since: opening.since, seconds: opening.seconds, at: now) }
            paintedOutline = []
            paintedEyes = []
            needsLayout = true
            changed = true
        }
        if state != self.state {
            let worked = self.state == .thinking || self.state == .reading
            self.state = state
            sim?.set(state, at: now)
            // work that ends: a short smile with the eyes
            if worked && state == .idle && !reduceMotion { sim?.smile(at: now) }
            changed = true
        }
        if reduceMotion != self.reduceMotion { self.reduceMotion = reduceMotion; changed = true }
        if hovers != self.hovers {
            if hovers > self.hovers && !reduceMotion { sim?.nudge(0.6, reduceMotion: false) }
            self.hovers = hovers
            changed = true
        }
        if noticed != self.noticed {
            if noticed && !reduceMotion { sim?.play(.notice, at: now); sim?.nudge(0.6, reduceMotion: false) }
            self.noticed = noticed
            changed = true
        }
        if jumps != self.jumps {
            if jumps > self.jumps && !reduceMotion { sim?.nudge(0.9, reduceMotion: false); sim?.smile(at: now) }
            self.jumps = jumps
            changed = true
        }
        if changed {
            Self.changes += 1
            awake = true
            AvatarClock.shared.wake()
        }
        showWork()
    }

    /// **The work motion, as one repeating animation of Core Animation** (the validator's AV1-M1, 29 November 2026):
    /// breathe, sway or bob by its personality ("Each its own"), a cycle of `AvatarSim.workCycle` on the holder, so the
    /// app draws no frame for it, as the old glyph's `WorkMark` did. It starts where a cycle starts, so nothing jumps, and
    /// at the end of the work it eases back in a third of a second; under Reduce Motion it stops at once.
    private func showWork() {
        guard let sim, let look else { return }
        let works = (state == .thinking || state == .reading) && !reduceMotion && !options.stationary && !unseen
        // the cycle of this look and size plays already (the reader's M2: another look at the same size is another cycle)
        if works, let work, work.size == size, work.look == look, holder.animation(forKey: "work") != nil { return }
        let now = CACurrentMediaTime()
        // the cycle that plays goes: eased back from where it stands, or at once under Reduce Motion and where no window
        // shows it
        if work != nil || holder.animation(forKey: "work") != nil {
            let shown = holder.presentation()?.transform ?? holder.transform
            holder.removeAnimation(forKey: "work")
            work = nil
            if !reduceMotion && !unseen {
                let back = CABasicAnimation(keyPath: "transform")
                back.fromValue = NSValue(caTransform3D: shown)
                back.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                back.duration = 0.35
                back.timingFunction = CAMediaTimingFunction(name: .easeOut)
                holder.add(back, forKey: "work.end")
                easedUntil = now + back.duration
            }
        }
        guard works else { return }
        // the new cycle starts where one starts, after the ease back (the reader's S14: the ease is not cut)
        let cycle = sim.workCycle(count: 48), from = max(now, easedUntil)
        let begins = cycle.origin + (((from - cycle.origin) / cycle.period).rounded(.up)) * cycle.period
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = cycle.motions.map { NSValue(caTransform3D: Self.transform($0)) }
        animation.duration = cycle.period
        animation.repeatCount = .infinity
        animation.beginTime = holder.convertTime(begins, from: nil)
        animation.calculationMode = .linear
        animation.isRemovedOnCompletion = false
        holder.add(animation, forKey: "work")
        work = (begins, cycle.period, cycle.motions, size, look)
        Self.cycles += 1
    }

    /// The work cycle that Core Animation plays: from when, how long, its motions, at which size, for which look.
    private var work: (begins: CFTimeInterval, period: Double, motions: [AvatarPose.Motion], size: CGFloat, look: AvatarLook)?
    /// When the ease back of the last cycle ends.
    private var easedUntil: CFTimeInterval = 0
    /// No window shows it and nothing is due for it (`rest(until: .infinity)`): no work cycle runs for it (the reader's S11).
    private var unseen = false
    /// A work cycle plays on its layers, for a view test.
    var workPlays: Bool { holder.animation(forKey: "work") != nil }
    /// The look whose work cycle plays, for a view test.
    var workLook: AvatarLook? { work?.look }
    /// The work cycles handed to Core Animation, for a view test.
    static var cycles = 0

    /// The holder's transform of a work motion: scale, then turn, then lift, about the holder's anchor.
    static func transform(_ motion: AvatarPose.Motion) -> CATransform3D {
        CATransform3DConcat(CATransform3DConcat(CATransform3DMakeScale(motion.scaleX, motion.scaleY, 1),
                                                CATransform3DMakeRotation(motion.turn, 0, 0, 1)),
                            CATransform3DMakeTranslation(0, motion.lift, 0))
    }

    /// It has something new to look at: it draws from the next frame.
    func rouse() {
        awake = true
        scrolledAway = false
        // its window shows again: its work cycle comes back at the next start of a cycle; a rouse while no window shows
        // it (a reading look) adds none for one step (the reader's note of 1aba9c86c)
        if unseen, windowShows {
            unseen = false
            showWork()
        }
    }

    /// No window shows it: the clock asks again at `time` (a view of a window that shows, scrolled away from it), or
    /// when its window shows again.
    func rest(until time: CFTimeInterval) {
        awake = false
        due = time
        scrolledAway = time.isFinite
        // no window shows it: no repeating animation runs for it in the render server either (the reader's S11)
        if !time.isFinite, !unseen {
            unseen = true
            showWork()
        }
    }

    /// The scroll of its window took it out of view.
    private(set) var scrolledAway = false

    /// A poke: its eyes react (`AvatarSim.poke`); a poke while they still react changes nothing.
    func poke() {
        let t = CACurrentMediaTime()
        // a press while the eyes still react: nothing is cut, nothing wakes (the reader's M1)
        guard !reduceMotion, sim != nil, t >= pokedUntil else { return }
        unplan(at: t)
        guard sim?.poke(time: t, reduceMotion: false) == true else { return }
        pokedUntil = t + AvatarShot.surprise.seconds
        pokes += 1
        AvatarPokeProbe.note()
        awake = true
        AvatarClock.shared.wake()
    }

    /// Until when its eyes react to the last poke.
    private var pokedUntil: CFTimeInterval = 0

    /// The pokes that made it react, for a view test.
    private(set) var pokes = 0

    /// **Whether a click at a point of its window pokes it: inside its own shape** ("Only the portrait under the
    /// pointer reacts"), so a click beside its head, or on a neighbour, pokes nothing.
    func hits(_ windowPoint: NSPoint) -> Bool {
        guard let sim else { return false }
        let local = convert(windowPoint, from: nil), inset = Self.margin * size
        // the square first: a press elsewhere in the window makes no path (the reader's S6)
        guard CGRect(x: inset, y: inset, width: size, height: size).contains(local) else { return false }
        return AvatarPainter.path(sim.pose.outline).contains(CGPoint(x: local.x - inset, y: local.y - inset))
    }

    override func layout() {
        super.layout()
        // a layout while a plan plays shows the avatar of now, not the plan's end (the second reader's N2)
        unplan(at: CACurrentMediaTime())
        let side = bounds.width
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let anchor = CGPoint(x: Self.margin * size + AvatarFigure.anchor.x * size,
                             y: Self.margin * size + AvatarFigure.anchor.y * size)
        holder.bounds = bounds
        holder.anchorPoint = CGPoint(x: side > 0 ? anchor.x / side : 0.5, y: side > 0 ? anchor.y / bounds.height : 0.5)
        holder.position = anchor
        body.frame = bounds
        eyes.frame = bounds
        if let sim, let look {
            // the eyes' layers, made once for the avatar and its size, then moved
            let radius = look.figure.eyeRadius(size: Double(size), personality: look.personality)
            if eyeShapes.count != 2 || eyeShapes[0].radius != radius || eyeShapes[0].scale != scale {
                eyeShapes.forEach { $0.root.removeFromSuperlayer() }
                eyeShapes = (0..<2).map { _ in EyeLayers(radius: radius, roundness: look.personality.roundness,
                                                         light: size >= 40, scale: scale) }
                eyeShapes.forEach { eyes.addSublayer($0.root) }
            }
            paintedEyes = []
            paint(sim.pose)
        }
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !counted {
            counted = true
            AvatarClock.shared.add(self)
        } else if window == nil, counted {
            counted = false
            AvatarClock.shared.remove(self)
        }
        if window != nil { viewDidChangeBackingProperties() }
        // a view that rested where no window showed it, now in a window that shows: it moves again (the reader's note);
        // a working view moved into a window that does not show rests at the next step, not at its plan's end (up to
        // 4 s), because rouse() adds no cycle while no window shows it (the read of 03f9564f7)
        if sim != nil, window != nil {
            rouse()
            AvatarClock.shared.wake()
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        guard scale != self.scale else { return }
        self.scale = scale
        paintedOutline = []
        paintedEyes = []
        needsLayout = true
    }

    /// Whether a window shows it now: in a window on the screen that is not covered, not hidden, and in its scroll's view.
    var isShown: Bool {
        guard let window, window.isVisible, !isHiddenOrHasHiddenAncestor, sim != nil else { return false }
        if !AvatarClock.seesCoveredWindows && !window.occlusionState.contains(.visible) { return false }
        return !visibleRect.isEmpty
    }

    /// The square's point under a point of the screen, while the pointer is in its window.
    private func local(_ screen: NSPoint?) -> CGPoint? {
        guard let screen, let window, window.frame.contains(screen) else { return nil }
        let point = convert(window.convertPoint(fromScreen: screen), from: nil), inset = Self.margin * size
        return CGPoint(x: point.x - inset, y: point.y - inset)
    }

    /// Where it looks instead of the pointer, in the screen's points (`AvatarGaze`).
    private var lookAt: NSPoint? { AvatarGaze.target(for: name, state: state, from: self) }

    /// The middle of the avatar on the screen.
    var screenMiddle: NSPoint? {
        guard let window else { return nil }
        let inset = Self.margin * size
        let middle = convert(NSPoint(x: inset + size / 2, y: inset + size * 0.6), to: nil)
        return window.convertPoint(toScreen: middle)
    }

    /// **One frame**: the avatar's next pose, painted where it changed. True while it moves.
    @discardableResult
    func draw(at t: CFTimeInterval, pointer: NSPoint?, moved: CFTimeInterval?) -> Bool {
        guard bounds.width > 0 else { return false }
        unplan(at: t)
        guard var sim else { return false }
        let input = AvatarSim.Input(pointer: followsPointer ? local(pointer) : nil, lookAt: local(lookAt), reduceMotion: reduceMotion)
        let pose = sim.tick(at: t, input: input)
        self.sim = sim
        paint(pose)
        noteWidest(pose.eyes)
        awake = !sim.atRest || AvatarGaze.busy(name)
        if !awake { due = sim.nextEvent(pointerMoved: moved, reduceMotion: reduceMotion) }
        return awake
    }

    /// The frames that Core Animation plays now: from the avatar as it was at `began`, with the input it had then.
    private var plan: (began: CFTimeInterval, ends: CFTimeInterval, start: AvatarSim, input: AvatarSim.Input)?
    /// The step of a plan's frames.
    private static let planStep = 1.0 / 60

    /// **An event while nothing else moves** (a blink, a glance, a habit, a new state of its eyes): its frames until it
    /// rests again are worked out now and played by Core Animation, so the app draws no frame meanwhile and its clock
    /// stops until the next event. False when it cannot be planned (its body moves, or a look of `AvatarGaze` runs):
    /// then the clock draws it frame by frame.
    func plan(at t: CFTimeInterval, pointer: NSPoint?, moved: CFTimeInterval?) -> Bool {
        guard bounds.width > 0, eyeShapes.count == 2, !AvatarGaze.busy(name) else { return false }
        unplan(at: t)
        guard var sim else { return false }
        let input = AvatarSim.Input(pointer: followsPointer ? local(pointer) : nil, lookAt: local(lookAt), reduceMotion: reduceMotion)
        let start = sim, step = Self.planStep
        var poses: [AvatarPose] = [], time = t
        repeat {
            let pose = sim.tick(at: time, input: input)
            if sim.bodyMoving { return false }
            poses.append(pose)
            noteWidest(pose.eyes)
            time += step
        } while !sim.atRest && poses.count < 240
        // eyes that move by themselves at work (thinking up to one side, reading along lines) never rest: they are
        // planned four seconds at a time, and the clock wakes for the next four
        let rests = sim.atRest
        guard rests || state == .thinking || state == .reading, let last = poses.last else { return false }
        self.sim = sim
        let inset = Self.margin * size
        for (index, layers) in eyeShapes.enumerated() {
            let eyes = poses.map { $0.eyes[index] }
            layers.play(eyes.map { layers.frame($0, inset: inset) }, eyes: eyes, began: t, step: step)
        }
        paintedEyes = last.eyes
        let ends = t + step * Double(poses.count - 1)
        plan = (t, ends, start, input)
        awake = false
        due = rests ? max(ends, sim.nextEvent(pointerMoved: moved, reduceMotion: reduceMotion)) : ends
        Self.planned += 1
        return true
    }

    /// The plans made, for a view test.
    static var planned = 0

    /// A plan that still plays at `t` stops where it stands: the avatar is worked out again to `t`, with the input of
    /// the plan, so the next frame goes on from what the screen shows.
    private func unplan(at t: CFTimeInterval) {
        guard let plan else { return }
        self.plan = nil
        let cut = t < plan.ends
        if cut {
            var sim = plan.start, time = plan.began
            while time < t {
                sim.tick(at: time, input: plan.input)
                time += Self.planStep
            }
            self.sim = sim
            // the rest of the event goes on from here, at the next frame
            awake = true
            AvatarClock.shared.wake()
            cuts += 1
        }
        eyeShapes.forEach { $0.stop() }
        paintedEyes = []
        // the eyes of now at once, not the plan's end that the layers keep until the next frame (the reader's M1)
        if cut, let sim {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            paint(sim.pose)
            CATransaction.commit()
        }
    }

    /// The plans that were cut while they played, for a view test.
    private(set) var cuts = 0
    /// The eye layers show the eyes of the avatar now, for a view test.
    var eyesMatchNow: Bool {
        guard let sim else { return false }
        return !paintedEyes.isEmpty && Self.same(paintedEyes, sim.pose.eyes)
    }

    /// The pointer is over its window, and it follows it (not under Reduce Motion, not with eyes that do not follow).
    func follows(_ screen: NSPoint) -> Bool {
        looksAtPointerNow && windowShows && (window?.frame.contains(screen) ?? false)
    }

    /// Its eyes follow a pointer now, in its state too: idle or with a card that waits, not at work, asleep or tired.
    var looksAtPointerNow: Bool { followsPointerNow && (sim?.looksAtPointer ?? false) }

    /// Its eyes follow a pointer now.
    var followsPointerNow: Bool { followsPointer && !reduceMotion }

    /// Its window shows on the screen: not hidden, not minimized, not covered, and the app not hidden.
    var windowShows: Bool {
        guard let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden else { return false }
        return AvatarClock.seesCoveredWindows || window.occlusionState.contains(.visible)
    }

    private func paint(_ pose: AvatarPose) {
        let inset = Double(Self.margin * size), side = Double(bounds.width), pixel = 0.25 / Double(scale)
        let bent = paintedOutline.count != pose.outline.count
            || zip(paintedOutline, pose.outline).contains { abs($0.x - $1.x) > pixel || abs($0.y - $1.y) > pixel }
        if bent, let context = AvatarPainter.context(side: side, scale: Double(scale)) {
            context.translateBy(x: inset, y: inset)
            AvatarPainter.paintBody(pose, in: context, scale: Double(scale))
            body.contents = context.makeImage()
            body.contentsScale = scale
            paintedOutline = pose.outline
        }
        if !Self.same(pose.eyes, paintedEyes), eyeShapes.count == pose.eyes.count {
            for (layers, eye) in zip(eyeShapes, pose.eyes) { layers.show(eye, inset: inset) }
            paintedEyes = pose.eyes
        }
        // the work motion is Core Animation's (`showWork`)
    }

    /// **Two poses of the eyes that look the same**: within a twentieth of a point, a fiftieth of their lid, the same
    /// closed curve. A smaller change is no new picture.
    static func same(_ one: [AvatarEyePose], _ two: [AvatarEyePose]) -> Bool {
        one.count == two.count && zip(one, two).allSatisfy { a, b in
            abs(a.centre.x - b.centre.x) < 0.05 && abs(a.centre.y - b.centre.y) < 0.05 && abs(a.width - b.width) < 0.03
                && abs(a.height - b.height) < 0.03 && abs(a.lid - b.lid) < 0.02 && a.closed == b.closed
                && abs(a.turn - b.turn) < 0.01 && abs(a.stretch - b.stretch) < 0.01
                && (a.stretch < 0.01 || abs(a.stretchAngle - b.stretchAngle) < 0.05)
        }
    }

    /// The pose's motion as the layer shows it now, for a view test.
    var motionShown: AvatarPose.Motion {
        guard let work, holder.animation(forKey: "work") != nil, work.motions.count > 1 else { return .rest }
        let now = CACurrentMediaTime()
        guard now >= work.begins else { return .rest }
        let place = ((now - work.begins) / work.period).truncatingRemainder(dividingBy: 1) * Double(work.motions.count - 1)
        let index = min(Int(place), work.motions.count - 2), share = place - Double(index)
        let one = work.motions[index], two = work.motions[index + 1]
        var motion = AvatarPose.Motion.rest
        motion.lift = one.lift + (two.lift - one.lift) * share
        motion.turn = one.turn + (two.turn - one.turn) * share
        motion.scaleX = one.scaleX + (two.scaleX - one.scaleX) * share
        motion.scaleY = one.scaleY + (two.scaleY - one.scaleY) * share
        return motion
    }
    /// Its size, the square's side, for a view test.
    var side: CGFloat { size }

    /// Where its eyes stand from their place at rest, on average, in points: a view test's probe of their look.
    var eyesShift: CGPoint {
        guard let look, !paintedEyes.isEmpty else { return .zero }
        let still = AvatarSim.still(look, size: Double(size), state: .idle, options: options)
        let moves = zip(paintedEyes, still.eyes).map { CGPoint(x: $0.centre.x - $1.centre.x, y: $0.centre.y - $1.centre.y) }
        return CGPoint(x: moves.map(\.x).reduce(0, +) / CGFloat(moves.count), y: moves.map(\.y).reduce(0, +) / CGFloat(moves.count))
    }

    /// The widest that its eyes stood, as a share of their width at rest, in the frames and plans since `resetWidest`:
    /// a view test's probe of a poke's wide eyes.
    private(set) var widest = 0.0
    func resetWidest() { widest = 0 }
    private func noteWidest(_ eyes: [AvatarEyePose]) {
        guard let first = eyes.first, widestBase > 0 else { return }
        widest = max(widest, first.width / widestBase)
    }
    /// Its eyes' width at rest, found once for each look and size (the reader's S3: not in each frame).
    private var widestBase = 0.0

    /// The middle of its body, in its window's points: a view test's place to press.
    var bodyMiddle: NSPoint? {
        guard let sim else { return nil }
        let box = sim.pose.bounds, inset = Self.margin * size
        return convert(NSPoint(x: inset + box.midX, y: inset + box.midY), to: nil)
    }

    /// Its eyes are closed as asleep: a view test's probe of a state that reached the eyes.
    var eyesAsleep: Bool { !paintedEyes.isEmpty && paintedEyes.allSatisfy { $0.closed == .asleep } }

    /// Core Animation plays a plan of it now: a view test's probe.
    var planning: Bool { plan.map { CACurrentMediaTime() < $0.ends } ?? false }

    /// How far its eyes stand from their place at rest, in points: a view test's probe of Reduce Motion.
    var eyesOffCentre: Double {
        guard let look, !paintedEyes.isEmpty else { return 0 }
        let still = AvatarSim.still(look, size: Double(size), state: .idle, options: options)
        return zip(paintedEyes, still.eyes).map { hypot(Double($0.centre.x - $1.centre.x), Double($0.centre.y - $1.centre.y)) }
            .max() ?? 0
    }

    /// **What its layers show now, as one picture of the view's bounds**: the body's and the eyes' pictures with the
    /// work motion, as Core Animation puts them together. A view test's pictures for the readers take it, since a
    /// window's cached drawing leaves out a layer's own contents.
    func picture() -> CGImage? {
        guard let context = AvatarPainter.context(side: Double(bounds.width), scale: Double(scale)) else { return nil }
        let anchor = holder.position, motion = motionShown
        context.translateBy(x: anchor.x, y: anchor.y + motion.lift)
        context.rotate(by: motion.turn)
        context.scaleBy(x: motion.scaleX, y: motion.scaleY)
        context.translateBy(x: -anchor.x, y: -anchor.y)
        for part in [body] {
            guard let contents = part.contents else { continue }
            guard CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { continue }
            let image = contents as! CGImage, frame = part.frame
            // the context's y goes down: a picture is drawn upright in a y that goes up
            context.saveGState()
            context.translateBy(x: frame.minX, y: frame.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: frame.size))
            context.restoreGState()
        }
        // the eyes' layers hold shapes and colours only, which draw as on the screen in a space whose y goes down
        eyes.render(in: context)
        return context.makeImage()
    }
}

/// **One eye as layers that move** (the painter's eye, `AvatarPainter.paintEyes`): an oval of the eyes' ink, cut to its
/// shape, with the small white light (from 40 pt) and the upper lid in the body's colour inside it; and the curve of a
/// closed eye. Each is made once for its size; a frame (`Frame`) sets only where it stands, its turn, its stretch, how
/// open it is and how far its lid comes down, so a moving eye paints no picture, and a run of frames can be handed to
/// Core Animation as keyframes (`play`), so that the app draws nothing while it plays.
private final class EyeLayers {
    /// The values of the layers at one moment.
    struct Frame {
        var centre = CGPoint.zero
        var open = CATransform3DIdentity, closed = CATransform3DIdentity
        var shut = false
        var kind: AvatarEyePose.Closed?
        var lidY: CGFloat = 0
        var lidTurn = CATransform3DIdentity
    }

    let root = CALayer()
    /// The open eye: its holder moves and turns, the ball is cut to the oval, and the lid turns inside it.
    private let open = CALayer(), ball = CALayer(), cut = CAShapeLayer(), shine = CAShapeLayer()
    private let lidTurn = CALayer(), lid = CALayer()
    private let closed = CAShapeLayer()
    let radius: Double
    let scale: CGFloat
    private let high: Double
    /// The lid's height: from above the oval to past its bottom; it moves down as it closes.
    private let lidHeight: Double
    private var shownKind: AvatarEyePose.Closed?
    private var shownColour: AvatarColour?
    private static let keys = ["position", "transform", "hidden"]

    init(radius: Double, roundness: Double, light: Bool, scale: CGFloat) {
        self.radius = radius
        self.scale = scale
        high = radius * roundness
        lidHeight = 2 * radius + 2 * radius * roundness
        let ball = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * high)
        for layer in [root, open, self.ball, cut, shine, lidTurn, lid, closed] as [CALayer] {
            layer.actions = ["position": NSNull(), "transform": NSNull(), "bounds": NSNull(), "hidden": NSNull(),
                             "path": NSNull(), "backgroundColor": NSNull(), "frame": NSNull()]
            layer.contentsScale = scale
        }
        open.bounds = ball
        self.ball.frame = ball
        self.ball.backgroundColor = AvatarColour.ink.cgColor()
        cut.frame = ball
        cut.path = CGPath(ellipseIn: ball, transform: nil)
        self.ball.mask = cut
        if light {
            let r = radius * 0.28
            shine.path = CGPath(ellipseIn: CGRect(x: radius - radius * 0.32 - r, y: high - high * 0.38 - r, width: 2 * r,
                                                  height: 2 * r), transform: nil)
            shine.fillColor = AvatarColour.white.cgColor(alpha: 0.92)
            self.ball.addSublayer(shine)
        }
        lidTurn.frame = ball
        lid.bounds = CGRect(x: 0, y: 0, width: 4 * radius, height: lidHeight)
        lid.position = CGPoint(x: radius, y: -lidHeight / 2)
        lidTurn.addSublayer(lid)
        self.ball.addSublayer(lidTurn)
        open.addSublayer(self.ball)
        closed.fillColor = nil
        closed.strokeColor = AvatarColour.ink.cgColor()
        closed.lineCap = .round
        closed.lineWidth = max(radius * 0.42, 1.1)
        closed.isHidden = true
        root.addSublayer(open)
        root.addSublayer(closed)
    }

    /// The values of the layers for the eye of a pose, `inset` from the view's edge.
    func frame(_ eye: AvatarEyePose, inset: CGFloat) -> Frame {
        var frame = Frame()
        frame.centre = CGPoint(x: eye.centre.x + inset, y: eye.centre.y + inset)
        let w = eye.width / radius, turn = CATransform3DMakeRotation(eye.turn, 0, 0, 1)
        frame.closed = CATransform3DConcat(CATransform3DMakeScale(w, w, 1), turn)
        frame.shut = eye.closed != nil
        frame.kind = eye.closed
        // the oval at its width and its open height, stretched along its way, turned with the look
        let size = CATransform3DMakeScale(w, max(eye.height, 0.01) / high, 1)
        let way = CATransform3DMakeRotation(eye.stretchAngle, 0, 0, 1), back = CATransform3DMakeRotation(-eye.stretchAngle, 0, 0, 1)
        let stretch = CATransform3DConcat(CATransform3DConcat(back, CATransform3DMakeScale(1 + eye.stretch, 1 / (1 + eye.stretch), 1)), way)
        frame.open = CATransform3DConcat(CATransform3DConcat(size, stretch), turn)
        // the lid's bottom edge at its share of the oval's height, turned by its slope about the middle
        frame.lidY = (eye.lid > 0.01 ? eye.lid * 2 * high : 0) - lidHeight / 2
        frame.lidTurn = CATransform3DMakeRotation(eye.lidSlope, 0, 0, 1)
        return frame
    }

    /// The closed curve of `kind`, and the lid's colour, set where they changed.
    private func dress(kind: AvatarEyePose.Closed?, colour: AvatarColour) {
        if let kind, kind != shownKind {
            shownKind = kind
            let a = radius * 0.95, path = CGMutablePath()
            if kind == .happy {
                path.move(to: CGPoint(x: -a, y: a * 0.25))
                path.addQuadCurve(to: CGPoint(x: a, y: a * 0.25), control: CGPoint(x: 0, y: -a * 0.9))
            } else {
                path.move(to: CGPoint(x: -a, y: -a * 0.1))
                path.addQuadCurve(to: CGPoint(x: a, y: -a * 0.1), control: CGPoint(x: 0, y: a * 0.75))
            }
            closed.path = path
        }
        if shownColour.map({ abs($0.red - colour.red) + abs($0.green - colour.green) + abs($0.blue - colour.blue) > 1.5 }) ?? true {
            shownColour = colour
            lid.backgroundColor = colour.cgColor()
        }
    }

    /// One frame at once (the live clock), and no keyframes left.
    func show(_ eye: AvatarEyePose, inset: CGFloat) {
        stop()
        let frame = frame(eye, inset: inset)
        dress(kind: frame.kind, colour: eye.lidColour)
        set(frame)
    }

    private func set(_ frame: Frame) {
        open.position = frame.centre
        open.transform = frame.open
        open.isHidden = frame.shut
        closed.position = frame.centre
        closed.transform = frame.closed
        closed.isHidden = !frame.shut
        lid.position = CGPoint(x: radius, y: frame.lidY)
        lidTurn.transform = frame.lidTurn
    }

    /// **A run of frames, one each `step` seconds from `began`, played by Core Animation**: each value that changes is
    /// a keyframe animation, the layers' own values are the last frame's, and the app draws nothing meanwhile.
    func play(_ frames: [Frame], eyes: [AvatarEyePose], began: CFTimeInterval, step: Double) {
        stop()
        guard let last = frames.last, let lastEye = eyes.last else { return }
        dress(kind: frames.last { $0.kind != nil }?.kind, colour: lastEye.lidColour)
        set(last)
        guard frames.count > 1 else { return }
        playing = true
        let duration = step * Double(frames.count - 1)
        func add(_ layer: CALayer, _ key: String, _ values: [Any], discrete: Bool = false) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.duration = duration
            animation.calculationMode = discrete ? .discrete : .linear
            animation.beginTime = layer.convertTime(began, from: nil)
            animation.fillMode = .both
            animation.isRemovedOnCompletion = true
            layer.add(animation, forKey: "plan." + key)
        }
        add(open, "position", frames.map { NSValue(point: $0.centre) })
        add(open, "transform", frames.map { NSValue(caTransform3D: $0.open) })
        add(closed, "position", frames.map { NSValue(point: $0.centre) })
        add(closed, "transform", frames.map { NSValue(caTransform3D: $0.closed) })
        if frames.contains(where: { $0.shut != last.shut }) {
            add(open, "hidden", frames.map { NSNumber(value: $0.shut) }, discrete: true)
            add(closed, "hidden", frames.map { NSNumber(value: !$0.shut) }, discrete: true)
        }
        add(lid, "position", frames.map { NSValue(point: CGPoint(x: radius, y: $0.lidY)) })
        if frames.contains(where: { !CATransform3DEqualToTransform($0.lidTurn, last.lidTurn) }) {
            add(lidTurn, "transform", frames.map { NSValue(caTransform3D: $0.lidTurn) })
        }
    }

    /// No keyframes: the layers show their own values.
    func stop() {
        guard playing else { return }
        playing = false
        for layer in [open, closed, lid, lidTurn] { for key in Self.keys { layer.removeAnimation(forKey: "plan." + key) } }
    }
    private var playing = false
}

// MARK: - Where the eyes look instead of the pointer

/// **Places that an agent's avatar looks at** (details 3 and 4 of the brief): the chat's text box while he writes to it
/// (it watches his words), his message for a moment after he sends it (it reads it, then thinks), and the avatar of
/// another agent while one gives the other a task (the sender looks at the other's row, which looks back). Only an
/// avatar that is not at work looks there: at work it thinks or reads.
@MainActor enum AvatarGaze {
    /// The text box of an agent's chat while it has the keyboard.
    private static var typing: (agent: String, box: @MainActor () -> NSRect?)?
    /// His message to an agent, just sent: it reads it until then.
    private static var reading: (agent: String, until: CFTimeInterval)?
    /// Glances between two agents: who looks at whom, until when.
    private static var glances: [(from: String, to: String, until: CFTimeInterval)] = []
    /// The newest task from one agent to another that it glanced for.
    private static var glanced = 0

    /// The chat's text box of `agent` has the keyboard (`box` gives its place on the screen), or not (`nil`).
    static func watch(_ agent: String?, box: (@MainActor () -> NSRect?)?) {
        let was = typing?.agent
        if let agent, let box { typing = (agent, box) } else { typing = nil }
        changed(from: was)
    }

    /// The text box of `agent`'s chat lost the keyboard or left: only its own look ends (the second reader's S2), so a
    /// box of another agent that has the keyboard keeps its avatar watching it.
    static func unwatch(_ agent: String) {
        guard typing?.agent == agent else { return }
        let was = typing?.agent
        typing = nil
        changed(from: was)
    }

    private static func changed(from was: String?) {
        // a new look, not each update of the box
        guard typing?.agent != was else { return }
        if let was { AvatarClock.shared.rouse(was) }
        if let agent = typing?.agent { AvatarClock.shared.rouse(agent) }
    }

    /// He sent a message to `agent`: it reads it, over the box, for 1.1 s.
    static func sent(to agent: String) {
        reading = (agent, CACurrentMediaTime() + 1.1)
        AvatarClock.shared.rouse(agent)
    }

    /// **A new task from one agent of the team to another** in this reading, made in its last 20 seconds: the two look
    /// at each other, the sender first.
    static func see(_ state: HubState?) {
        guard let state else { return }
        let team = Set(state.agents.map(\.name))
        // the reading's window: a task of the last 20 seconds is in it, and `tasks` would load the whole history
        guard let task = state.windowTasks.filter({ $0.id > glanced && $0.requester != $0.owner && team.contains($0.requester)
            && team.contains($0.owner) && state.time - $0.created < 20 }).max(by: { $0.id < $1.id }) else { return }
        glanced = task.id
        glance(from: task.requester, to: task.owner)
    }

    /// A look from one agent's avatars to the other's for 1.5 s, and the other's back from a moment later.
    static func glance(from sender: String, to other: String) {
        let now = CACurrentMediaTime()
        glances.removeAll { $0.until < now }
        glances.append((sender, other, now + 1.5))
        glances.append((other, sender, now + 1.9))
        AvatarClock.shared.rouse(sender)
        AvatarClock.shared.rouse(other)
    }

    static func target(for agent: String, state: AvatarState, from view: AvatarLayerView) -> NSPoint? {
        guard state == .idle || state == .needs else { return nil }
        let now = CACurrentMediaTime()
        if let typing, typing.agent == agent, let box = typing.box() {
            // his message stands over the box for a moment after he sends it
            if let reading, reading.agent == agent, reading.until > now { return NSPoint(x: box.midX, y: box.maxY + 60) }
            return NSPoint(x: box.midX, y: box.midY)
        }
        guard !glances.isEmpty, let glance = glances.first(where: { $0.from == agent && $0.until > now }) else { return nil }
        return AvatarClock.shared.middle(of: glance.to, besides: view)
    }

    /// The time until which a look of `agent` goes on by itself, so that its clock draws until then.
    static func busy(_ agent: String) -> Bool {
        let now = CACurrentMediaTime()
        return (reading.map { $0.agent == agent && $0.until > now } ?? false)
            || glances.contains { ($0.from == agent) && $0.until > now }
    }
}

/// **The place of a chat's text box for its agent's avatar**, while it has the keyboard (`AvatarGaze.watch`).
struct AvatarGazeSpot: NSViewRepresentable {
    let agent: String
    let watching: Bool

    final class Spot: NSView { var agent = "" }

    func makeNSView(context: Context) -> Spot {
        let view = Spot()
        view.setAccessibilityElement(false)
        return view
    }

    func updateNSView(_ view: Spot, context: Context) {
        if view.agent != agent && !view.agent.isEmpty { AvatarGaze.unwatch(view.agent) }
        view.agent = agent
        guard watching else { return AvatarGaze.unwatch(agent) }
        weak var spot = view
        let box: @MainActor () -> NSRect? = {
            guard let spot, let window = spot.window else { return nil }
            return window.convertToScreen(spot.convert(spot.bounds, to: nil))
        }
        AvatarGaze.watch(agent, box: box)
    }

    static func dismantleNSView(_ view: Spot, coordinator: ()) { AvatarGaze.unwatch(view.agent) }
}

// MARK: - The clock

/// **The one clock of the live avatars**: a display link that runs only while one of them moves, and a timer for the
/// next event of the others. **At rest it does nothing**: the pointer comes by a tracking area of each window with
/// avatars (`AvatarPointer`), so a move over that window wakes it and nothing looks at the pointer meanwhile, and a
/// move under Reduce Motion wakes nothing; an avatar of a window that does not show (hidden, minimized, covered, the
/// app hidden) has no event scheduled, and the window's own news wakes it (`shows`). A click on an avatar pokes it (the
/// click still goes to the row under it).
/// **The pointer over one window with avatars**: the owner of the window's tracking area, which hands its moves to the
/// clock (`AvatarClock.pointer`). It reads nothing between two moves.
@MainActor final class AvatarPointer: NSResponder {
    weak var window: NSWindow?
    var area: NSTrackingArea?

    init(window: NSWindow) {
        self.window = window
        super.init()
    }
    required init?(coder: NSCoder) { nil }

    override func mouseMoved(with event: NSEvent) { AvatarClock.shared.pointer(at: event.locationInWindow, in: window) }
    override func mouseEntered(with event: NSEvent) { AvatarClock.shared.pointer(at: event.locationInWindow, in: window) }
    override func mouseExited(with event: NSEvent) { AvatarClock.shared.pointerLeft(window) }
}

@MainActor final class AvatarClock: NSObject {
    static let shared = AvatarClock()
    /// A test's window stands off every screen, where the window server reports it covered.
    static var seesCoveredWindows = false

    fileprivate let views = NSHashTable<AvatarLayerView>.weakObjects()
    private var link: CADisplayLink?
    /// The frames' timer on a Mac with no screen, in place of the link.
    private var ticker: Timer?
    private var running = false
    private var timer: Timer?
    private var clicks: Any?
    /// The tracking area of each window with avatars, by the window.
    private var pointers: [ObjectIdentifier: AvatarPointer] = [:]
    private var listening = false
    private var mouse = NSPoint(x: -1e9, y: -1e9)
    /// When the pointer last moved over a window with avatars, and whether it was over one.
    private var moved: CFTimeInterval?
    private var over = false
    private var seeds: UInt32 = 0
    /// The frames that it drew, for a view test.
    private(set) var frames = 0

    /// Its own blinks and glances for each avatar on the screen.
    func seed(for look: AvatarLook) -> UInt32 {
        seeds &+= 1
        return UInt32(truncatingIfNeeded: look.code &* 7919 &+ Int(seeds) &* 104_729)
    }

    func add(_ view: AvatarLayerView) {
        views.add(view)
        watchPresses()
        if let window = view.window { track(window) }
        listen()
        wake()
    }

    /// The places that show a still avatar with a view of their own (`AvatarSpot`): the badges of a text, and a still
    /// while a press made its view. A press makes theirs react. They wake nothing at rest.
    private let spots = NSHashTable<AnyObject>.weakObjects()

    func add(spot: AvatarSpot) {
        spots.add(spot)
        watchPresses()
    }

    /// The places of still avatars with a view of their own in a window, for a view test.
    func spots(in window: NSWindow) -> [AvatarSpot] {
        spots.allObjects.compactMap { $0 as? AvatarSpot }.filter { $0.window === window }
    }

    /// **The presses of the primary button**, watched before the window takes them and handed back untouched.
    fileprivate func watchPresses() {
        guard clicks == nil else { return }
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { AvatarClock.shared.clicked(event) }
            return event
        }
    }

    /// **The pointer over a window with avatars, by a tracking area of its content view**: its moves come as events, so
    /// nothing looks at the pointer while the avatars rest. The area is set again when the window's view has lost it.
    private func track(_ window: NSWindow) {
        guard let root = window.contentView else { return }
        let key = ObjectIdentifier(window)
        // the closed windows' first: a new window can take a closed one's address (the reader's S10)
        pointers = pointers.filter { $0.value.window != nil }
        let pointer = pointers[key].flatMap { $0.window === window ? $0 : nil } ?? AvatarPointer(window: window)
        pointers[key] = pointer
        if let area = pointer.area, root.trackingAreas.contains(area) { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: pointer, userInfo: nil)
        root.addTrackingArea(area)
        pointer.area = area
    }

    /// **A window that shows again wakes its avatars**: its occlusion, its return from the Dock, the app shown again.
    private func listen() {
        guard !listening else { return }
        listening = true
        let centre = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didDeminiaturizeNotification,
                     NSApplication.didUnhideNotification, NSApplication.didChangeOcclusionStateNotification] {
            centre.addObserver(forName: name, object: nil, queue: .main) { note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated { AvatarClock.shared.shows(window) }
            }
        }
        // a scroll brings an avatar back into its window's view
        centre.addObserver(forName: NSView.boundsDidChangeNotification, object: nil, queue: .main) { note in
            guard let clip = note.object as? NSClipView else { return }
            MainActor.assumeIsolated { AvatarClock.shared.scrolled(in: clip) }
        }
        // a screen that comes or goes: the display link of the screen that shows the avatars now (the reader's S4)
        centre.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AvatarClock.shared.relink() }
        }
    }

    /// A view of `window` scrolled: its avatars that the scroll had taken out of view draw again.
    private func scrolled(in clip: NSClipView) {
        guard let window = clip.window else { return }
        // only the avatars of the view that scrolled (the reader's S4)
        let back = views.allObjects.filter { $0.window === window && $0.scrolledAway && $0.isDescendant(of: clip) }
        guard !back.isEmpty else { return }
        back.forEach { $0.rouse() }
        wake()
    }

    /// The display link again, from the screen of the avatars' window now.
    private func relink() {
        link?.invalidate()
        link = nil
        ticker?.invalidate()
        ticker = nil
        guard running else { return }
        running = false
        wake()
    }

    /// A window, or the whole app (nil), may show again: its avatars draw from the next frame, or rest again if not.
    func shows(_ window: NSWindow?) {
        let woken = views.allObjects.filter { window == nil || $0.window === window }
        guard !woken.isEmpty else { return }
        woken.forEach { $0.rouse() }
        wake()
    }

    /// **The pointer moved over a window with avatars** (`AvatarPointer`): they follow it. Under Reduce Motion, when no
    /// avatar of the window follows a pointer, nothing wakes.
    fileprivate func pointer(at point: NSPoint, in window: NSWindow?) {
        // only an avatar whose eyes look at the pointer now wakes the clock: a window of avatars at work stays asleep
        guard let window, views.allObjects.contains(where: { $0.window === window && $0.looksAtPointerNow }) else { return }
        mouse = window.convertPoint(toScreen: point)
        moved = CACurrentMediaTime()
        over = true
        wake()
    }

    /// The pointer left a window with avatars: they look around again.
    fileprivate func pointerLeft(_ window: NSWindow?) {
        guard over else { return }
        over = false
        mouse = NSPoint(x: -1e9, y: -1e9)
        moved = CACurrentMediaTime()
        wake()
    }

    func remove(_ view: AvatarLayerView) {
        views.remove(view)
        if views.allObjects.isEmpty { stop() }
    }

    /// The middle of another agent's avatar on the screen, in the same window: the one nearest in its column.
    func middle(of agent: String, besides view: AvatarLayerView) -> NSPoint? {
        let mine = view.screenMiddle
        return views.allObjects.filter { $0.name == agent && $0.isShown && $0.window === view.window }
            .compactMap { $0.screenMiddle }
            .min { one, two in
                guard let mine else { return false }
                return abs(one.x - mine.x) < abs(two.x - mine.x)
            }
    }

    /// The avatars of an agent (all of them for nil) have a new place to look at: they draw from the next frame.
    func rouse(_ agent: String?) {
        for view in views.allObjects where agent == nil || view.name == agent { view.rouse() }
        wake()
    }

    /// Something changed: draw from the next frame.
    func wake() {
        timer?.invalidate()
        timer = nil
        guard !running else { return }
        running = true
        for window in Set(views.allObjects.compactMap { $0.window }) { track(window) }
        if link == nil, ticker == nil {
            if let screen = views.allObjects.lazy.compactMap({ $0.window?.screen }).first ?? NSScreen.main
                ?? NSScreen.screens.first {
                let link = screen.displayLink(target: self, selector: #selector(frame(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                link.add(to: .main, forMode: .common)
                self.link = link
            } else {
                let ticker = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
                    MainActor.assumeIsolated { AvatarClock.shared.step() }
                }
                RunLoop.main.add(ticker, forMode: .common)
                self.ticker = ticker
            }
        }
        link?.isPaused = false
        // a display that sleeps gives its link no frame: then a timer draws them
        let woke = frames
        watch?.invalidate()
        let watch = Timer(timeInterval: 0.25, repeats: false) { _ in
            MainActor.assumeIsolated { AvatarClock.shared.noFrame(since: woke) }
        }
        RunLoop.main.add(watch, forMode: .common)
        self.watch = watch
    }

    private var watch: Timer?

    private func noFrame(since woke: Int) {
        watch = nil
        guard running, frames == woke, ticker == nil else { return }
        link?.isPaused = true
        let ticker = Timer(timeInterval: 1.0 / 60, repeats: true) { _ in
            MainActor.assumeIsolated { AvatarClock.shared.step() }
        }
        RunLoop.main.add(ticker, forMode: .common)
        self.ticker = ticker
    }

    private func pause() {
        running = false
        link?.isPaused = true
        ticker?.invalidate()
        ticker = nil
        watch?.invalidate()
        watch = nil
    }

    private func stop() {
        pause()
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }

    @objc private func frame(_ link: CADisplayLink) { step() }

    /// **The pointer of a view test**, whose own pointer stays where it is: a new place is a move of the pointer, as a
    /// tracking area tells one.
    static var pointerForTests: NSPoint? {
        didSet {
            guard let point = pointerForTests, point != oldValue else { return }
            let clock = AvatarClock.shared
            let window = clock.views.allObjects.compactMap { $0.window }.first { $0.frame.contains(point) }
            if let window { clock.pointer(at: window.convertPoint(fromScreen: point), in: window) } else { clock.pointerLeft(nil) }
        }
    }

    /// The avatars that were drawn, frame by frame, for a view test.
    private(set) var draws = 0

    /// **One frame: only the avatars that move, or whose next event is due, or that follow a pointer that moves over
    /// their window.** An avatar at rest costs nothing until then. At 30 frames a second while only eyes move, at 60
    /// while a body moves or the pointer does.
    private func step() {
        guard running else { return }
        let t = CACurrentMediaTime()
        let all = views.allObjects
        let following = moved.map { t - $0 < 0.1 } ?? false
        let active = moved.map { t - $0 < AvatarSim.pointerSeconds } ?? false
        // eyes that follow the pointer move at 30 frames a second under 40 points, at 60 from there
        var moving = following, smooth = false
        frames += 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // whether a window shows it is asked only of an avatar that would draw now
        for view in all where view.awake || t >= view.due || (following && view.follows(mouse)) {
            let start = CACurrentMediaTime()
            guard view.isShown else {
                // out of sight: nothing until its window shows again (`shows`); a view scrolled away in a window that
                // shows is asked again in five seconds
                view.rest(until: view.windowShows ? t + 5 : .infinity)
                timing.hidden += CACurrentMediaTime() - start
                continue
            }
            // an event while its body and the pointer stand still: Core Animation plays it, with no frame of ours
            if !(following && view.follows(mouse)), !view.smooth,
               view.plan(at: t, pointer: active ? mouse : nil, moved: active ? moved : nil) {
                timing.plan += CACurrentMediaTime() - start
                continue
            }
            draws += 1
            if view.draw(at: t, pointer: active ? mouse : nil, moved: active ? moved : nil) {
                moving = true
                // 30 frames a second under 40 points, 60 from there, for a body that wobbles and for the pointer
                smooth = smooth || ((view.smooth || following) && view.side >= 40)
            }
            timing.draw += CACurrentMediaTime() - start
        }
        let commit = CACurrentMediaTime()
        CATransaction.commit()
        timing.commit += CACurrentMediaTime() - commit
        timing.frame += CACurrentMediaTime() - t
        let rate: Float = smooth ? 60 : 30
        if let link, link.preferredFrameRateRange.preferred != rate {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: rate, preferred: rate)
        }
        guard !moving else { return }
        // all of them stand still: no frame until the next event; the pointer's moves come by the tracking areas
        pause()
        let next = all.map { $0.due }.min() ?? .infinity
        if next.isFinite { schedule(at: next) }
    }

    /// Where the clock's time goes, in seconds: a view test's measure of the cost.
    struct Timing { var frame = 0.0, draw = 0.0, commit = 0.0, hidden = 0.0, plan = 0.0 }
    var timing = Timing()

    private func schedule(at time: CFTimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: max(0.005, time - CACurrentMediaTime()), repeats: false) { _ in
            MainActor.assumeIsolated {
                AvatarClock.shared.timer = nil
                AvatarClock.shared.wake()
            }
        }
        timer.tolerance = 0.01
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// **Whether a view stands in front of another in their window**: by the order of the two branches under the view
    /// that holds both, the later one drawn over the earlier.
    static func stands(_ one: NSView, before two: NSView) -> Bool {
        func chain(_ view: NSView) -> [NSView] {
            var chain: [NSView] = [], next: NSView? = view
            while let view = next { chain.append(view); next = view.superview }
            return chain.reversed()
        }
        let a = chain(one), b = chain(two)
        var depth = 0
        while depth < a.count, depth < b.count, a[depth] === b[depth] { depth += 1 }
        guard depth > 0, depth < a.count, depth < b.count else { return true }
        let branches = a[depth - 1].subviews
        guard let first = branches.firstIndex(where: { $0 === a[depth] }),
              let second = branches.firstIndex(where: { $0 === b[depth] }) else { return true }
        return first > second
    }

    /// Whether a press that `hit` takes reaches a portrait's view: a view in front of the portrait that takes it (the
    /// toolbar over a row that scrolled under it) takes it, and a portrait that takes no press over what does (the
    /// pill over a chat) still reacts (the reader's S5).
    private static func reaches(_ view: NSView, _ hit: NSView) -> Bool {
        hit === view || view.isDescendant(of: hit) || !stands(hit, before: view)
    }

    private func clicked(_ event: NSEvent) {
        // only the primary button pokes: a Control-click is the Mac's secondary click
        guard let window = event.window, !event.modifierFlags.contains(.control) else { return }
        // a sheet over the window takes the press
        guard window.attachedSheet == nil, let top = window.contentView?.superview ?? window.contentView,
              let hit = top.hitTest(event.locationInWindow) else { return }
        let point = event.locationInWindow
        // the click goes on to the row or the button under the avatar: the monitor hands it back untouched
        for view in views.allObjects where view.window === window && view.isShown && view.hits(point)
            && Self.reaches(view, hit) {
            view.poke()
        }
        // a badge's avatar, or a still's that reacts now, under the press reacts for a moment (`AvatarReaction`)
        // the square first, then the views in front (the reader's S12: no walk of the view tree for each still)
        for spot in spots(in: window) where spot.holds(point) && ((spot as? NSView).map { Self.reaches($0, hit) } ?? false) {
            spot.poke(at: point)
        }
        ask(point, in: window, hit: hit)
    }

    // MARK: The press that the still avatars answer

    /// A press that waits for the still under it (`AvatarStillPress`): its point, its window and the view that takes it.
    private struct Waiting {
        let number: Int
        let point: NSPoint
        weak var window: NSWindow?
        weak var hit: NSView?
    }
    private var waiting: Waiting?
    private var pressed = 0
    /// How long a press waits for the still under it: each still reads its square once, in the next update of the
    /// window, and the still under the point stands its view in the one after. A still that comes under the point after
    /// that first read makes nothing react.
    static let pressWaits = 0.5

    /// **The still avatars hold no view: a press waits for a moment** (`AvatarStillPresses`), and the still under it
    /// makes a view for its reaction, which answers it (`answer`).
    private func ask(_ point: NSPoint, in window: NSWindow, hit: NSView) {
        pressed += 1
        let number = pressed
        waiting = Waiting(number: number, point: point, window: window, hit: hit)
        AvatarStillPresses.shared.press = .init(number: number, at: point, in: window)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pressWaits) {
            MainActor.assumeIsolated { AvatarClock.shared.endPress(number) }
        }
    }

    /// The press's moment is over: no still reads its square until the next press.
    private func endPress(_ number: Int) {
        guard waiting?.number == number else { return }
        waiting = nil
        AvatarStillPresses.shared.press = nil
    }

    /// **The view that a still made for the press that waits** (`AvatarStillSpot`): it reacts if the press is in its
    /// window and on it, and no view in front of it takes the press, as a badge's view does. A still of another window
    /// at the same place makes a view too, which goes again.
    func answer(_ spot: NSView & AvatarSpot) {
        guard let waiting, let window = waiting.window, spot.window === window else { return }
        AvatarStillPresses.shared.made += 1
        guard let hit = waiting.hit, spot.holds(waiting.point), Self.reaches(spot, hit) else { return }
        spot.poke(at: waiting.point)
    }
}
