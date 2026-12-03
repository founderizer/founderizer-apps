import CoreGraphics
import Foundation

// **How an avatar moves: a soft body and eyes with weight** (the brief's "Soft body" and "The eyes", the demo's `step`,
// `tick` and `draw`). This is the demo's arithmetic, frame by frame, with no drawing and no clock of its own: an app
// calls `tick` at each frame that it shows, with the time and where the pointer is, and paints the pose that comes
// back (`AvatarPainter`). Between two events nothing moves, and `atRest` and `nextEvent` say so, so an app draws no
// frame for an avatar that stands still.

/// What an agent is doing, as its avatar shows it with its eyes (point 6 of the brief).
public enum AvatarState: String, Sendable, CaseIterable {
    /// It follows the pointer and, with no pointer, looks around now and then.
    case idle
    /// It works on his message: its eyes up to one side, and its body moves (`AvatarWorkMotion`).
    case thinking
    /// It works on a task: its eyes move along lines, and its body moves.
    case reading
    /// A card waits for him: it looks straight at him and does not wander.
    case needs
    /// It is paused or away: its eyes are closed.
    case asleep
    /// It is at its usage limit: heavy lids.
    case tired
}

/// A short thing that the eyes do once (the demo's `play`).
public enum AvatarShot: String, Sendable, CaseIterable {
    /// The pointer came onto its row: it looks up, its eyes a little wider.
    case notice
    /// A short smile with the eyes: its work is done.
    case smile
    case slowBlink = "slowblink", squint, tilt, lookUp = "lookup", dart, double = "dbl"
    /// A poke: the eyes open wide and blink.
    case surprise

    public var seconds: Double {
        switch self {
        case .notice: 0.7
        case .smile: 1.1
        case .slowBlink: 0.9
        case .squint: 1.4
        case .tilt: 1.6
        case .lookUp: 1.8
        case .dart: 1.2
        case .double: 0.5
        case .surprise: 0.9
        }
    }
}

/// The demo's small random numbers: xorshift32, each value from 0 to 0.99999 in steps of 1/100000.
public struct AvatarRandom: Sendable {
    private var state: UInt32
    public init(seed: UInt32) { state = seed == 0 ? 1 : seed }
    public mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 17
        state ^= state << 5
        return Double(state % 100_000) / 100_000
    }
}

/// **One eye as it is drawn**, in the square's points, before the work motion (`AvatarPose.motion`) turns and moves the
/// whole avatar.
public struct AvatarEyePose: Sendable, Equatable {
    /// How a closed eye is drawn: a smile's arch ("done") or a sleeping curve ("paused").
    public enum Closed: Sendable, Equatable { case happy, asleep }

    public var centre: CGPoint
    /// Its half-width and the half-height that is open now.
    public var width: Double
    public var height: Double
    /// Nil while it is open.
    public var closed: Closed?
    /// How much of it the upper lid covers, from 0 to 0.95, and the lid's slope in radians.
    public var lid: Double
    public var lidSlope: Double
    /// The lid's colour: the body's gradient at the eye's height.
    public var lidColour: AvatarColour
    /// The eye's own turn (a tilt of the look), in radians.
    public var turn: Double
    /// How much it stretches along `stretchAngle` while it moves fast, keeping its area.
    public var stretch: Double
    public var stretchAngle: Double
    /// The small white light (not under 40 pt).
    public var light: Bool
}

/// **What to paint at one frame**: the body's outline and the eyes in the square's points, and the work motion that
/// moves the whole avatar about the anchor (`AvatarFigure.anchor`).
public struct AvatarPose: Sendable {
    public struct Motion: Sendable, Equatable {
        /// Up and down in points, a turn in radians, and the two scales.
        public var lift: Double = 0, turn: Double = 0, scaleX: Double = 1, scaleY: Double = 1
        public static let rest = Motion()
    }

    public var outline: [CGPoint]
    public var motion: Motion
    public var eyes: [AvatarEyePose]
    /// The box of the outline, which the body's gradient fills from top to bottom.
    public var bounds: CGRect
    public let size: Double
    public let look: AvatarLook
    /// The top and the bottom of the body's gradient: the avatar's own colour, or a decorative grid's
    /// (`AvatarSim.Options.colour`).
    public let top: AvatarColour
    public let bottom: AvatarColour

    /// The transform of the work motion in the square's points: scale, turn and lift about the anchor.
    public var transform: CGAffineTransform {
        let anchor = CGPoint(x: AvatarFigure.anchor.x * size, y: AvatarFigure.anchor.y * size)
        return CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
            .concatenating(CGAffineTransform(scaleX: motion.scaleX, y: motion.scaleY))
            .concatenating(CGAffineTransform(rotationAngle: motion.turn))
            .concatenating(CGAffineTransform(translationX: anchor.x, y: anchor.y + motion.lift))
    }
}

/// **One avatar in motion.** Places are in the square's points (its side is `size`), y going down.
public struct AvatarSim: Sendable {
    /// What the app tells it at a frame: where the pointer is, in the square's points, while it moved in the last 4
    /// seconds (nil otherwise, also outside the window); a place to look at instead (another agent's avatar, the text
    /// box); and Reduce Motion.
    public struct Input: Sendable {
        public var pointer: CGPoint?
        public var lookAt: CGPoint?
        public var reduceMotion: Bool
        public init(pointer: CGPoint? = nil, lookAt: CGPoint? = nil, reduceMotion: Bool = false) {
            self.pointer = pointer; self.lookAt = lookAt; self.reduceMotion = reduceMotion
        }
    }

    /// **What a decorative grid changes** (the welcome page of the onboarding "Signal", its `round11.js` and `stage.js`):
    /// a colour and a personality of its own, and a body in place (`stationary`): no work motion, no wobble, firmer eyes
    /// that look further, a lid that follows the look, eyes kept on the face, a look at rest that changes every 2 to 7
    /// seconds in place of glancing around, and a short answer of its habit when the pointer stays on it. An agent's own
    /// avatar takes none of these.
    public struct Options: Sendable, Equatable {
        public var colour: AvatarColour?
        public var personality: AvatarPersonality?
        public var stationary: Bool
        /// **The work motion plays on the app's layers** (`workCycle`), as one repeating animation: the body does not
        /// bend for it and the motion keeps no clock drawing (the validator's AV1-M1, 29 November 2026: frame by frame
        /// it cost about 2% of a core for each agent at work). The body still bends for a wobble.
        public var workOnLayers: Bool
        public init(colour: AvatarColour? = nil, personality: AvatarPersonality? = nil, stationary: Bool = false,
                    workOnLayers: Bool = false) {
            self.colour = colour; self.personality = personality; self.stationary = stationary
            self.workOnLayers = workOnLayers
        }
    }

    private struct Eyes {
        var lx = 0.0, ly = 0.0, vx = 0.0, vy = 0.0, near = 0.0, lid = 0.0, open = 1.0, happy = 0.0, shut = 0.0
        var w = 1.0, tilt = 0.0
    }
    private struct Target { var lx = 0.0, ly = 0.0, lid = 0.0, open = 1.0, happy = 0.0, shut = 0.0, w = 1.0, tilt = 0.0 }

    public let look: AvatarLook
    public let size: Double
    private let personality: AvatarPersonality
    private let stationary: Bool
    private let workOnLayers: Bool
    private let top: AvatarColour, bottom: AvatarColour
    /// A body in place: its look at rest, the next one and when; the pointer's stay on it and its next answer.
    private var restBase = CGPoint.zero, restGaze = CGPoint.zero, restAt = 0.0
    private var hoverAt: Double?, canNotice = 0.0
    private let rest: [CGPoint]
    private let mass: [Double]
    private let seats: [AvatarFigure.Seat]
    private let width: Double, height: Double, eyeRadius: Double
    private let anchor: CGPoint
    private var d: [CGPoint], v: [CGPoint]
    private var random: AvatarRandom
    public private(set) var state: AvatarState = .idle
    private var stateBegan: Double
    /// A smile after work, for 1.4 s (the demo's state `happy`).
    private var happySince: Double?
    private var shot: (kind: AvatarShot, began: Double, seconds: Double)?
    private var eyes = Eyes()
    private var nextBlink: Double, blinkBegan: Double?, doubles = false
    private var nextHabit: Double
    private var wander = CGPoint.zero, nextWander = 0.0
    private var motion = AvatarPose.Motion(), lastLift = 0.0, liftSpeed = 0.0, lastTurn = 0.0, turnSpeed = 0.0
    private var working = 0.0
    private let phase: Double
    private var lastTick: Double?
    private var blinkOpen = 1.0
    private var lastLook = (x: 0.0, y: 0.0, near: 0.0)
    private var bodyMoves = false
    private var continuous = false
    /// The outline at rest and its box, made once: a body at rest is this outline.
    private let restOutline: [CGPoint]
    private let restBounds: CGRect

    /// `seed` makes its own blinks, glances and phase; `now` is the clock's time in seconds.
    public init(look: AvatarLook, size: Double, seed: UInt32, now: Double, state: AvatarState = .idle,
                options: Options = Options()) {
        let figure = look.figure
        self.look = look
        self.size = size
        personality = options.personality ?? look.personality
        stationary = options.stationary
        workOnLayers = options.workOnLayers
        top = options.colour.map { $0.mixed(.white, 0.06) } ?? look.top
        bottom = options.colour.map { $0.mixed(.black, 0.12) } ?? look.bottom
        rest = figure.rest.map { CGPoint(x: $0.x * size, y: $0.y * size) }
        mass = figure.mass
        seats = figure.seats.map { AvatarFigure.Seat(x: $0.x * size, y: $0.y * size, weights: $0.weights, side: $0.side) }
        width = figure.width * size
        height = figure.height * size
        eyeRadius = figure.eyeRadius(size: size, personality: personality)
        anchor = CGPoint(x: AvatarFigure.anchor.x * size, y: AvatarFigure.anchor.y * size)
        let anchor = self.anchor
        restOutline = rest.map { CGPoint(x: anchor.x + $0.x, y: anchor.y + $0.y) }
        restBounds = Self.box(restOutline)
        d = Array(repeating: .zero, count: rest.count)
        v = Array(repeating: .zero, count: rest.count)
        random = AvatarRandom(seed: seed)
        phase = random.next() * 10
        self.state = state
        stateBegan = now
        eyes.lid = personality.lid
        nextBlink = now + 0.5 + random.next() * 3
        nextHabit = now + 4 + random.next() * 6
        // its first look around comes a moment after it shows, as its next ones do
        nextWander = now + 0.5 + random.next() * 1.5
        if stationary {
            // a group portrait: each its own look at rest, its first habit and blink at its own time (stage.js)
            let habit = personality.habit
            restBase = CGPoint(x: (random.next() - 0.5) * 0.8,
                               y: (random.next() - 0.5) * 0.36 + (habit == .lookUp ? -0.28 : habit == .shy ? 0.17 : 0))
            restGaze = restBase
            restAt = now + 1.4 + random.next() * 5.8
            nextHabit = now + 1.4 + random.next() * 10
            nextBlink = now + 0.35 + random.next() * 6.7
        }
        settle(at: now, input: Input())
    }

    // MARK: what the app tells it

    /// A new state from what the app knows; the same state again changes nothing.
    public mutating func set(_ new: AvatarState, at t: Double) {
        guard new != state else { return }
        state = new
        stateBegan = t
    }

    /// The short smile of work that is done: 1.4 s with the eyes as a smile's arch, then its state again.
    public mutating func smile(at t: Double) { happySince = t }

    public mutating func play(_ kind: AvatarShot, at t: Double, seconds: Double? = nil) {
        shot = (kind, t, seconds ?? kind.seconds)
    }

    /// **A habit already under way when it first shows**, as in a group portrait (the welcome grid's opening looks):
    /// begun `since` seconds ago, for `seconds`; a smile shows at once, and a look up stands up already.
    public mutating func opening(_ kind: AvatarShot, since: Double, seconds: Double, at t: Double) {
        shot = (kind, t - since, seconds)
        if kind == .smile { eyes.happy = 1; eyes.shut = 1 }
        if kind == .lookUp { eyes.lx = 0.4; eyes.ly = -0.65 }
    }

    /// A small push on every point: a wobble. Reduce Motion leaves the body still.
    public mutating func nudge(_ strength: Double, reduceMotion: Bool) {
        guard !reduceMotion, !stationary else { return }
        for i in rest.indices {
            v[i].y -= strength * size * 0.8 * mass[i]
            v[i].x += strength * size * 0.3 * (rest[i].x / width)
        }
        bodyMoves = true
    }

    /// **A poke: its eyes react, and its body stays where it is** (the owner, 29 November 2026: "maybe clicking on the
    /// agents could make them react? (poking?)", and "and I mean always, not only on that onboarding"; `stage.js`'s
    /// poke): its eyes open wide, blink once and settle; a poke while they still react changes nothing, and its habit
    /// does not answer the pointer until they have settled. Under Reduce Motion nothing reacts. Whether it reacted.
    @discardableResult public mutating func poke(time t: Double, reduceMotion: Bool) -> Bool {
        guard !reduceMotion, shot?.kind != .surprise else { return false }
        play(.surprise, at: t)
        hoverAt = .infinity
        canNotice = max(canNotice, t + AvatarShot.surprise.seconds)
        return true
    }

    // MARK: a frame

    /// **One frame**: the eyes' targets from its state, its habit and the pointer, the eyes' springs, its blinks, and
    /// the soft body under its work motion. `dt` is at most 33 ms, as the demo's; after a pause the body does not take
    /// the pause as a jump.
    @discardableResult
    public mutating func tick(at t: Double, input: Input) -> AvatarPose {
        let dt = min(0.033, max(0, t - (lastTick ?? t)))
        let resumes = lastTick.map { t - $0 > 0.1 } ?? true
        lastTick = t
        eyesStep(at: t, dt: dt, input: input)
        bodyStep(at: t, dt: dt, reduceMotion: input.reduceMotion, resumes: resumes)
        return pose
    }

    /// The pose of the last frame.
    public var pose: AvatarPose {
        // a body at rest is its outline at rest, with no bend under its eyes
        let bent = bodyMoves
        let outline = bent ? rest.indices.map { CGPoint(x: anchor.x + rest[$0].x + d[$0].x, y: anchor.y + rest[$0].y + d[$0].y) }
            : restOutline
        let bounds = bent ? Self.box(outline) : restBounds
        let c = eyes, p = personality
        let speed = AvatarField.length(c.vx, c.vy), stretch = min(stationary ? 0.055 : 0.28, speed * 0.035)
        let angle = atan2(c.vy, c.vx)
        let shown = seats.enumerated().map { index, seat -> AvatarEyePose in
            var bendX = 0.0, bendY = 0.0
            if bent { for i in rest.indices { bendX += d[i].x * seat.weights[i]; bendY += d[i].y * seat.weights[i] } }
            let rx = eyeRadius * c.w, ry = rx * p.roundness
            var x = anchor.x + seat.x + bendX + c.lx * rx * (stationary ? 1.12 : 0.95) - seat.side * c.near * rx * 0.35
            let y = anchor.y + seat.y + bendY + c.ly * ry * (stationary ? 0.79 : 0.55)
            if stationary {
                // the two eyes stay on the face, also on a narrow head (stage.js)
                var left = Double.infinity, right = -Double.infinity
                for (i, q) in outline.enumerated() {
                    let next = outline[(i + 1) % outline.count]
                    if (q.y > y) == (next.y > y) { continue }
                    let cross = q.x + (y - q.y) * (next.x - q.x) / (next.y - q.y)
                    left = min(left, cross); right = max(right, cross)
                }
                if right - left > rx * 2.2 { x = min(max(x, left + rx * 1.09), right - rx * 1.09) }
            }
            let open = min(max(c.open, 0), 1) * blinkOpen
            let lid = min(max(c.lid + (p.habit == .oneEye && index == 1 ? 0.18 : 0), 0), 0.95)
            let height = max(0.5, ry * max(0.08, open))
            let share = bounds.height > 0 ? min(max((y - bounds.minY) / bounds.height, 0), 1) : 0
            let closed: AvatarEyePose.Closed? = c.shut > 0.5 || open < 0.1 ? (c.happy > 0.5 ? .happy : .asleep) : nil
            return AvatarEyePose(centre: CGPoint(x: x, y: y), width: rx, height: height, closed: closed, lid: lid,
                                 lidSlope: p.slope * 0.32 * (index == 1 ? -1 : 1),
                                 lidColour: top.mixed(bottom, share),
                                 turn: (index == 1 ? -1 : 1) * c.tilt * 0.5, stretch: stretch, stretchAngle: angle,
                                 light: size >= 40)
        }
        return AvatarPose(outline: outline, motion: motion, eyes: shown, bounds: bounds, size: size, look: look, top: top,
                          bottom: bottom)
    }

    private static func box(_ points: [CGPoint]) -> CGRect {
        var minX = Double.infinity, maxX = -Double.infinity, minY = Double.infinity, maxY = -Double.infinity
        for point in points {
            minX = min(minX, point.x); maxX = max(maxX, point.x); minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// **Nothing moves until `nextEvent`**: the body is still, the eyes are at their place, no blink or habit runs, and
    /// its state's eyes do not move by themselves.
    public var atRest: Bool { !bodyMoves && !continuous && blinkBegan == nil && shot == nil && happySince == nil }

    /// Its body moves (a wobble, or its work motion where the app does not play it on layers): a clock draws it at its
    /// full rate then.
    public var bodyMoving: Bool { bodyMoves || (working > 0.001 && !workOnLayers) }

    /// Its eyes look at a pointer in its state now: idle, or with a card that waits; not while it works, sleeps, is
    /// tired or smiles. Elsewhere a moving pointer gives it nothing to draw.
    public var looksAtPointer: Bool { happySince == nil && (state == .idle || state == .needs) }

    /// **One cycle of its work motion**, for an app that plays it as a repeating animation: its length in seconds, a
    /// time of the clock where a cycle starts (the motion then is the rest: no jump), and `count` + 1 motions at equal
    /// steps from that start to the next. A lively avatar's landing squashes it by 4% for an eighth of its hop, as its
    /// soft body did.
    public func workCycle(count: Int) -> (period: Double, origin: Double, motions: [AvatarPose.Motion]) {
        let pace = personality.pace
        let period = switch personality.habit.workMotion {
        case .breathe: 2.6 / pace
        case .sway: 2.8 / pace
        case .bob: 1.1 / pace
        }
        // the motion is at rest where the time and the phase make a whole number of cycles
        let origin = -phase
        let motions = (0...count).map { step -> AvatarPose.Motion in
            let t = origin + period * Double(step) / Double(count)
            var motion = workMotion(at: t, 1)
            if personality.habit.workMotion == .bob {
                let q = Double(step) / Double(count), squash = q < 0.125 ? 0.04 * sin(.pi * q / 0.125) : 0
                motion.scaleY = 1 - squash
                motion.scaleX = 1 + squash * 0.5
                if step == count { motion = AvatarPose.Motion() }
            }
            return motion
        }
        return (period, origin, motions)
    }

    /// **The box in the square that its eyes can reach**: their seats, as far as they look, open wide and stretch, and
    /// as far as the body bends. A layer of the eyes needs no more.
    public var eyesBox: CGRect {
        let reach = eyeRadius * 1.3 * 1.3, look = eyeRadius * 1.3 * 1.4, bend = size * 0.12
        let left = seats[0], right = seats[1], high = eyeRadius * 1.3 * personality.roundness
        let minX = anchor.x + min(left.x, right.x) - reach - look - bend, maxX = anchor.x + max(left.x, right.x) + reach + look + bend
        let minY = anchor.y + min(left.y, right.y) - high * 2 - bend, maxY = anchor.y + max(left.y, right.y) + high * 2 + bend
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// **When something will move next** without a new input: a blink, a habit, a glance around, the end of the
    /// pointer's 4 seconds, or the end of a smile. Infinity when nothing is due.
    public func nextEvent(pointerMoved: Double?, reduceMotion: Bool) -> Double {
        var next = Double.infinity
        if blinks { next = min(next, nextBlink) }
        if !reduceMotion, base == .idle, habitPlays { next = min(next, nextHabit) }
        if let moved = pointerMoved { next = min(next, moved + Self.pointerSeconds) }
        else if !reduceMotion, base == .idle { next = min(next, stationary ? restAt : nextWander) }
        // a pointer that stays on a body in place: its habit answers it
        if stationary, !reduceMotion, let since = hoverAt, since.isFinite { next = min(next, max(since + 0.37, canNotice)) }
        return next
    }

    /// The pointer leads the eyes for this long after it last moved; then they look around.
    public static let pointerSeconds = 4.0

    /// Its state as the eyes show it now: a smile after work for 1.4 s, else its state.
    private var base: AvatarState { state }
    private var blinks: Bool { state != .asleep && happySince == nil }
    private var habitPlays: Bool { ![.none, .shy, .oneEye].contains(personality.habit) }

    /// The eyes at rest in its state, at once: for a still picture and for the first frame.
    public mutating func settle(at t: Double, input: Input) {
        let target = targets(at: t, input: input).target
        let seen = lastLook
        eyes.lx = seen.x; eyes.ly = seen.y; eyes.near = seen.near; eyes.vx = 0; eyes.vy = 0
        eyes.lid = target.lid; eyes.open = target.open; eyes.happy = target.happy; eyes.shut = target.shut
        eyes.w = target.w; eyes.tilt = target.tilt
    }

    private mutating func targets(at t: Double, input: Input) -> (target: Target, look: (Double, Double, Double)) {
        let p = personality, st = t - stateBegan
        var target = Target(lid: p.lid), pointerMode = true, wanders = true
        continuous = false
        if let since = happySince, t - since > 1.4 { happySince = nil }
        switch happySince == nil ? state : nil {
        case .thinking?:
            pointerMode = false
            target.lx = (look.shapeIndex % 2 == 1 ? 0.55 : -0.55) + 0.12 * sin(st * 1.1)
            target.ly = -0.6
            continuous = !input.reduceMotion
        case .reading?:
            pointerMode = false
            let line = 1.4, row = Int(floor(st / line)) % 3, share = st.truncatingRemainder(dividingBy: line) / line
            target.lx = share < 0.85 ? -0.7 + floor(share / 0.85 * 4) * 0.47 : -0.7
            target.ly = 0.15 + Double(row) * 0.18
            target.lid = max(target.lid, 0.2)
            continuous = !input.reduceMotion
        case .needs?:
            wanders = false
            target.w = 1.1
            target.lid = max(0, p.lid - 0.15)
        case .asleep?:
            pointerMode = false
            target.shut = 1
        case .tired?:
            pointerMode = false
            target.lid = 0.55
            target.ly = 0.3
        case .idle?:
            if !input.reduceMotion, t > nextHabit, shot == nil, habitPlays {
                let kind = AvatarShot(rawValue: p.habit.rawValue) ?? .slowBlink
                shot = (kind, t, kind.seconds)
                nextHabit = t + 7 + random.next() * 9
            }
        case nil:
            // the smile after work
            pointerMode = false
            target.happy = 1
            target.shut = 1
        }
        if let current = shot {
            let q = (t - current.began) / current.seconds
            if q >= 1 { shot = nil } else {
                let s = q <= 0 ? 0 : sin(.pi * q)
                switch current.kind {
                case .notice: target.w = 1 + 0.15 * s; target.lid = max(0, target.lid - 0.2 * s)
                case .surprise:
                    target.w = 1 + 0.28 * s; target.lid = 0
                    if q > 0.55 && q < 0.7 { target.open = 0.05 }
                case .smile: if q > 0.1 && q < 0.85 { target.happy = 1; target.shut = 1 }
                case .slowBlink: target.open = 1 - s
                case .squint: target.lid = max(target.lid, 0.5 * s + target.lid * (1 - s))
                case .tilt: target.tilt = 0.18 * s
                case .lookUp: pointerMode = false; target.lx = 0.45; target.ly = -0.7
                case .dart: pointerMode = false; target.lx = q < 0.33 ? -0.8 : q < 0.66 ? 0.8 : 0; target.ly = 0
                case .double: target.open = abs(cos(q * 2 * .pi)) < 0.3 ? 0.1 : 1
                }
            }
        }
        // where to look: from the face's middle, 60% down the square
        let cx = size / 2, cy = size * 0.6
        var gaze = (0.0, 0.0, 0.0)
        if stationary && input.lookAt == nil {
            // a body in place (stage.js): the pointer, as far as its range goes, measured from its eyes; its own look
            // at rest otherwise; a habit's own look while it plays
            if let pointer = input.pointer {
                let dx = Double(pointer.x) - cx, dy = Double(pointer.y) - (anchor.y + seats[0].y)
                let distance = AvatarField.length(dx, dy), soft = size * 0.55
                let span = (distance * distance + soft * soft).squareRoot(), range = 0.78 + min(0.29, p.range * 0.22)
                gaze = (range * dx / span, range * dy / span, 0)
                // its habit's answer to a pointer that stays on it, never under Reduce Motion (the second reader's S1)
                if distance < size * 0.5 && !input.reduceMotion {
                    if hoverAt == nil { hoverAt = t }
                    if let since = hoverAt, t - since > 0.37, t >= canNotice {
                        let answer: AvatarShot = switch p.habit {
                        case .oneEye: .squint
                        case .smile: .smile
                        case .lookUp: .tilt
                        case .double: .double
                        case .shy: .slowBlink
                        default: .notice
                        }
                        shot = (answer, t, answer == .double ? 0.51 : 0.78)
                        hoverAt = .infinity
                        canNotice = t + 5.4
                    }
                } else {
                    hoverAt = nil
                }
            } else {
                hoverAt = nil
                if t >= restAt {
                    restGaze = CGPoint(x: restBase.x + (random.next() - 0.5) * 0.5 * p.range,
                                       y: restBase.y + (random.next() - 0.5) * 0.29)
                    restAt = t + 2.1 + random.next() * 5.2
                }
                gaze = pointerMode ? (Double(restGaze.x), Double(restGaze.y), 0) : (target.lx, target.ly, 0)
            }
        } else if let at = input.lookAt {
            let dx = Double(at.x) - cx, dy = Double(at.y) - cy, distance = AvatarField.length(dx, dy)
            let unit = distance == 0 ? 1 : distance
            gaze = (dx / unit, dy / unit, 0)
        } else if pointerMode {
            if let pointer = input.pointer {
                let dx = Double(pointer.x) - cx, dy = Double(pointer.y) - cy, distance = AvatarField.length(dx, dy)
                let m = min(1, distance / ((size * 1.1 + 70) / p.range))
                gaze = distance == 0 ? (0, 0, 1)
                    : (dx / distance * m, dy / distance * m, min(max(1 - distance / (size * 0.5), 0), 1))
                if p.habit == .shy && distance < size * 1.2 {
                    let away = -gaze.0 * 0.9
                    gaze = (away == 0 ? 0.8 : away, 0.35, 0)
                    target.lid = max(target.lid, 0.15)
                }
            } else if wanders {
                if t > nextWander {
                    let wide = random.next() >= 0.6
                    wander = wide ? CGPoint(x: (random.next() - 0.5) * 1.4, y: (random.next() - 0.5) * 0.7)
                        : CGPoint(x: (random.next() - 0.5) * 0.4, y: (random.next() - 0.5) * 0.25)
                    nextWander = t + 1.5 + random.next() * 3
                }
                gaze = (Double(wander.x), Double(wander.y), 0)
            }
        } else {
            gaze = (target.lx, target.ly, 0)
        }
        if input.reduceMotion { gaze = (0, 0, 0); target.tilt = 0 }
        // a body in place: its lid follows its look up and down (stage.js)
        if stationary && input.lookAt == nil { target.lid = min(max(target.lid + 0.07 * gaze.1, 0), 0.78) }
        lastLook = gaze
        return (target, gaze)
    }

    private mutating func eyesStep(at t: Double, dt: Double, input: Input) {
        let (target, look) = targets(at: t, input: input)
        // a body in place has firmer eyes, damped more (stage.js)
        let p = personality, w0 = stationary ? 14 + p.gaze * 0.52 : p.gaze * 0.9, ke = w0 * w0
        let ce = 2 * (stationary ? 0.88 : 0.62) * w0
        // With Reduce Motion the eyes do not travel: they stand at once where their state puts them; only blinks move.
        if input.reduceMotion {
            eyes.lx = look.0; eyes.ly = look.1; eyes.vx = 0; eyes.vy = 0; eyes.near = look.2
            eyes.lid = target.lid; eyes.open = target.open; eyes.happy = target.happy; eyes.shut = target.shut
            eyes.w = target.w; eyes.tilt = target.tilt
        }
        eyes.vx += (ke * (look.0 - eyes.lx) - ce * eyes.vx) * dt
        eyes.vy += (ke * (look.1 - eyes.ly) - ce * eyes.vy) * dt
        eyes.lx += eyes.vx * dt
        eyes.ly += eyes.vy * dt
        let ease = 1 - exp(-dt * 14)
        eyes.near += (look.2 - eyes.near) * ease
        eyes.lid += (target.lid - eyes.lid) * ease
        eyes.open += (target.open - eyes.open) * ease
        eyes.happy += (target.happy - eyes.happy) * ease
        eyes.shut += (target.shut - eyes.shut) * ease
        eyes.w += (target.w - eyes.w) * ease
        eyes.tilt += (target.tilt - eyes.tilt) * ease
        // the eyes stand at their place: no frame needed for them
        // (a hundredth of the eye's look is under a tenth of a point at every size of the app)
        let still = abs(eyes.vx) < 0.05 && abs(eyes.vy) < 0.05 && abs(look.0 - eyes.lx) < 0.01
            && abs(look.1 - eyes.ly) < 0.01 && abs(look.2 - eyes.near) < 0.01 && abs(target.lid - eyes.lid) < 0.005
            && abs(target.open - eyes.open) < 0.005 && abs(target.happy - eyes.happy) < 0.005
            && abs(target.shut - eyes.shut) < 0.005 && abs(target.w - eyes.w) < 0.005
            && abs(target.tilt - eyes.tilt) < 0.005
        if still {
            // at their place, exactly: a pose at rest stays the same pose until the next event
            eyes.lx = look.0; eyes.ly = look.1; eyes.vx = 0; eyes.vy = 0; eyes.near = look.2
            eyes.lid = target.lid; eyes.open = target.open; eyes.happy = target.happy; eyes.shut = target.shut
            eyes.w = target.w; eyes.tilt = target.tilt
        } else {
            continuous = true
        }
        var open = 1.0
        if blinks, blinkBegan == nil, t > nextBlink {
            blinkBegan = t
            doubles = random.next() < p.doubleBlink
        }
        if let began = blinkBegan {
            let share = (t - began) / 0.16
            if share >= 1 {
                if doubles { doubles = false; blinkBegan = t + 0.08 } else {
                    blinkBegan = nil
                    nextBlink = t + p.blinkMin + random.next() * (p.blinkMax - p.blinkMin)
                }
            } else if share >= 0 {
                open = share < 0.42 ? 1 - share / 0.42 : (share - 0.42) / 0.58
            }
        }
        if !blinks { blinkBegan = nil }
        blinkOpen = open
    }

    /// The work motion at a time, at a strength `k` from 0 (none) to 1.
    private func workMotion(at t: Double, _ k: Double) -> AvatarPose.Motion {
        var motion = AvatarPose.Motion()
        guard k > 0.001 else { return motion }
        let tt = t + phase, pace = personality.pace
        switch personality.habit.workMotion {
        case .breathe:
            let s = sin(tt * 2 * .pi / 2.6 * pace)
            motion.scaleX = 1 - 0.018 * s * k
            motion.scaleY = 1 + 0.035 * s * k
        case .sway:
            motion.turn = 0.07 * sin(tt * 2 * .pi / 2.8 * pace) * k
        case .bob:
            let q = (tt * pace / 1.1).truncatingRemainder(dividingBy: 1)
            motion.lift = -size * 0.06 * sin(.pi * q) * k
        }
        return motion
    }

    private func works(reduceMotion: Bool) -> Bool {
        (state == .thinking || state == .reading) && !reduceMotion && !stationary
    }

    private mutating func bodyStep(at t: Double, dt: Double, reduceMotion: Bool, resumes: Bool) {
        let works = self.works(reduceMotion: reduceMotion)
        working += ((works ? 1 : 0) - working) * (1 - exp(-dt * 3))
        // Reduce Motion stops the work motion and the body at once, with no fade (the second reader's N3)
        if reduceMotion {
            working = 0
            if bodyMoves { for i in d.indices { d[i] = .zero; v[i] = .zero }; bodyMoves = false }
        }
        if !works && working < 0.001 { working = 0 }
        let k = working
        motion = workMotion(at: t, k)
        // after a pause, the motion's speed is its own and no jump: as if the frames before had come
        if resumes {
            let frame = 1.0 / 60, one = workMotion(at: t - frame, k), two = workMotion(at: t - 2 * frame, k)
            lastLift = one.lift; liftSpeed = (one.lift - two.lift) / frame
            lastTurn = one.turn; turnSpeed = (one.turn - two.turn) / frame
        }
        // the body's own acceleration pushes the soft points the other way: a squash on landing, a lag in a sway; on
        // the app's layers the motion is rigid, and its squash is a keyframe of the cycle (`workCycle`)
        let step = resumes ? 1.0 / 60 : max(dt, 1e-3)
        let speed = (motion.lift - lastLift) / step, accelerates = (speed - liftSpeed) / step
        lastLift = motion.lift; liftSpeed = speed
        let spin = (motion.turn - lastTurn) / step, spins = (spin - turnSpeed) / step
        lastTurn = motion.turn; turnSpeed = spin
        let lift = workOnLayers ? 0 : accelerates, turn = workOnLayers ? 0 : spins
        let pushed = workOnLayers ? 0 : k
        guard dt > 0, !stationary, bodyMoves || pushed > 0.001 || lift != 0 || turn != 0 else { return }
        let firm = personality.firmness, stiff = 160 + 340 * firm, pull = 900.0, damp = 7 + 9 * firm
        let count = rest.count, half = dt / 2, limit = size * 0.12
        var energy = 0.0
        for _ in 0..<2 {
            for i in 0..<count {
                let a = d[(i + count - 1) % count], b = d[(i + 1) % count], m = mass[i], p = rest[i]
                let fx = -stiff * d[i].x - damp * v[i].x + pull * (a.x + b.x - 2 * d[i].x) * 0.05 + turn * p.y * m * 25
                let fy = -stiff * d[i].y - damp * v[i].y + pull * (a.y + b.y - 2 * d[i].y) * 0.05 - lift * m * 1.0
                v[i].x += fx * half; v[i].y += fy * half
                d[i].x += v[i].x * half; d[i].y += v[i].y * half
                // the bottom rests on the floor
                if p.y > -height * 0.04 && d[i].y > 0 { d[i].y *= 0.5 }
                d[i].x = min(max(d[i].x, -limit), limit)
                d[i].y = min(max(d[i].y, -limit), limit)
                energy += abs(v[i].x) + abs(v[i].y) + abs(d[i].x) * 8 + abs(d[i].y) * 8
            }
        }
        bodyMoves = energy > Double(count) * 0.02 || pushed > 0.001
        // at rest, exactly at rest: the painted body at rest is its picture
        if !bodyMoves {
            for i in 0..<count { d[i] = .zero; v[i] = .zero }
        }
    }

    /// **The avatar at rest in a state**, with no motion: its eyes at their place for the state, open.
    public static func still(_ look: AvatarLook, size: Double, state: AvatarState, options: Options = Options()) -> AvatarPose {
        var sim = AvatarSim(look: look, size: size, seed: 1, now: 0, state: state, options: options)
        sim.settle(at: 0, input: Input(reduceMotion: true))
        if state == .thinking {
            // the thinking look, up to one side, which Reduce Motion would centre
            sim.eyes.lx = look.shapeIndex % 2 == 1 ? 0.55 : -0.55
            sim.eyes.ly = -0.6
        } else if state == .reading {
            sim.eyes.lx = -0.7
            sim.eyes.ly = 0.15
        } else if state == .tired {
            sim.eyes.ly = 0.3
        }
        return sim.pose
    }
}
