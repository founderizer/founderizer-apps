import CoreGraphics
import Foundation
import Synchronization

// **An agent's avatar: a soft shape in a quiet colour, with live eyes** (the owner, 28 November 2026: "yes, good" to the
// moving demo, "Each its own" for the work motion, and "Yes, use these" to the avatars drawn by code; the brief and the
// reference are `founderizer-plans/agent-characters-2026-11-27/round10/BUILD-BRIEF.md` and `../round11/demo.html`).
// It takes the place of the glyph (`GlyphLook`) wherever an agent's mark shows.
//
// This file holds what an avatar is, and draws nothing: the 26 shapes as signed distance functions, cast to 44 outline
// points and fitted into a square; the bold colours; the 24 eye personalities; and the rule that gives an agent its
// avatar from its name (its id) and the hub's order of the team. `AvatarSim` moves it and `AvatarPainter` paints it, and
// each app shows that in its own views. Everything here is plain arithmetic in doubles, so the Windows app ports it from
// `app/vectors/agent-avatars.json`, which holds the outlines, the choices and the numbers (`AvatarVectorsTests`).
//
// Nothing here may change without changing the avatars on all three apps: `AvatarVectorsTests` holds the choices of the
// sample fleet to the vector file, so a change to the hash, the tables or the team rule fails the build instead of
// quietly giving an agent another face.

/// **The 26 shapes**: each a signed distance function in a unit box (y goes down), where its eyes sit (from the top, as
/// a share of its height) and how far apart. All of them are star-shaped about their centre, so a ray from the centre
/// meets the edge once (`AvatarShape.outline`).
public enum AvatarShape: String, CaseIterable, Sendable {
    case pebble, egg, bean, squircle, triangle, dome, capsule, drop, bun, hexagon, peanut, pear, lemon, loaf, cone,
         gumdrop, diamond, barrel, pentagon, tower, star, mochi, onigiri, clover, blob, bell

    /// Where the eyes sit, from the top of the shape as a share of its height, and how far apart, as a share of its width.
    public var eyes: (height: Double, apart: Double) {
        switch self {
        case .pebble: (0.46, 0.3)
        case .egg: (0.46, 0.28)
        case .bean: (0.5, 0.3)
        case .squircle: (0.44, 0.28)
        case .triangle: (0.62, 0.22)
        case .dome: (0.5, 0.3)
        case .capsule: (0.3, 0.36)
        case .drop: (0.6, 0.3)
        case .bun: (0.52, 0.3)
        case .hexagon: (0.46, 0.28)
        case .peanut: (0.27, 0.36)
        case .pear: (0.58, 0.3)
        case .lemon: (0.48, 0.26)
        case .loaf: (0.46, 0.28)
        case .cone: (0.62, 0.28)
        case .gumdrop: (0.42, 0.3)
        case .diamond: (0.48, 0.26)
        case .barrel: (0.4, 0.32)
        case .pentagon: (0.5, 0.28)
        case .tower: (0.32, 0.34)
        case .star: (0.5, 0.22)
        case .mochi: (0.5, 0.28)
        case .onigiri: (0.6, 0.24)
        case .clover: (0.48, 0.26)
        case .blob: (0.46, 0.3)
        case .bell: (0.44, 0.3)
        }
    }

    /// The signed distance from a point of the unit box to the shape's edge: negative inside. `seed` changes only the
    /// blob.
    public func distance(_ x: Double, _ y: Double, seed: Double) -> Double {
        typealias F = AvatarField
        switch self {
        case .pebble: return F.superEllipse(x, y, 1, 0.78, y > 0 ? 3.2 : 2.3)
        case .egg: return F.ellipse(x, y, 0.72 * (1 + 0.16 * y), 1)
        case .bean:
            let body = F.smoothMin(F.ellipse(x + 0.38, y + 0.02, 0.62, 0.55), F.ellipse(x - 0.4, y - 0.04, 0.6, 0.5), 0.35)
            return F.smoothMax(body, -F.circle(x, y, 0, -0.8, 0.32), 0.12)
        case .squircle: return F.superEllipse(x, y, 0.88, 0.88, 4.5)
        case .triangle: return F.polygon(x, y - 0.12, F.triangle) - 0.3
        case .dome: return F.smoothMax(F.ellipse(x, y - 0.42, 1, 1), y - 0.42, 0.22)
        case .capsule: return F.box(x, y, 0.52, 1, 0.52)
        case .drop: return F.smoothMin(F.circle(x, y, 0, 0.28, 0.66), F.ellipse(x, y + 0.3, 0.26, 0.6), 0.45)
        case .bun: return F.smoothMin(F.ellipse(x, y - 0.08, 1, 0.7), F.circle(x, y, 0, -0.62, 0.28), 0.25)
        case .hexagon: return F.polygon(x, y, F.hexagon) - 0.2
        case .peanut: return F.smoothMin(F.circle(x, y, 0, -0.42, 0.55), F.circle(x, y, 0, 0.42, 0.62), 0.3)
        case .pear: return F.smoothMin(F.circle(x, y, 0, 0.36, 0.64), F.circle(x, y, 0, -0.42, 0.38), 0.5)
        case .lemon: return F.superEllipse(x, y, 1, 0.6, 1.7)
        case .loaf: return F.box(x, y, 1, 0.56, 0.42)
        case .cone: return F.smoothMin(F.polygon(x, y - 0.05, F.cone) - 0.32, F.box(x, y - 0.7, 0.8, 0.25, 0.2), 0.2)
        case .gumdrop: return F.smoothMin(F.circle(x, y, 0, -0.18, 0.62), F.box(x, y - 0.48, 0.86, 0.36, 0.3), 0.35)
        case .diamond: return F.polygon(x, y, F.diamond) - 0.24
        case .barrel: return F.superEllipse(x / (1 + 0.12 * (1 - y * y)), y, 0.72, 1, 3)
        case .pentagon: return F.polygon(x, y + 0.05, F.pentagon) - 0.2
        case .tower: return F.box(x, y, 0.6, 0.95, 0.38)
        case .star: return F.polygon(x, y + 0.05, F.star) - 0.18
        case .mochi: return F.superEllipse(x, y > 0 ? y - 0.12 * x * x : y, 1, 0.6, 2.4)
        case .onigiri:
            return F.smoothMin(F.polygon(x, y - 0.1, F.onigiri) - 0.45, F.box(x, y - 0.6, 0.75, 0.2, 0.2), 0.2)
        case .clover:
            return F.smoothMin(F.smoothMin(F.circle(x, y, 0.42, 0, 0.5), F.circle(x, y, -0.42, 0, 0.5), 0.15),
                               F.smoothMin(F.circle(x, y, 0, 0.42, 0.5), F.circle(x, y, 0, -0.42, 0.5), 0.15), 0.15)
        case .blob:
            let angle = atan2(y, x)
            return F.length(x, y) - (0.9 + 0.07 * sin(3 * angle + seed) + 0.05 * sin(5 * angle + 2 * seed))
        case .bell: return F.smoothMin(F.ellipse(x, y + 0.1, 0.62, 0.8), F.box(x, y - 0.62, 0.92, 0.18, 0.18), 0.4)
        }
    }

    /// **The outline as `count` points**: a ray from the centre for each, from the top and clockwise on the screen,
    /// marched out in steps of 0.025 to the edge (at most 2.6), then 16 halvings of the last step. In the unit box.
    public func outline(seed: Double, count: Int = AvatarLook.points) -> [CGPoint] {
        (0..<count).map { index in
            let angle = -Double.pi / 2 + Double(index) * 2 * .pi / Double(count), c = cos(angle), s = sin(angle)
            var r = 0.0
            while r < 2.6 && distance(r * c, r * s, seed: seed) < 0 { r += 0.025 }
            var low = max(0, r - 0.025), high = r
            for _ in 0..<16 {
                let middle = (low + high) / 2
                if distance(middle * c, middle * s, seed: seed) < 0 { low = middle } else { high = middle }
            }
            return CGPoint(x: low * c, y: low * s)
        }
    }
}

/// The signed distance functions that the shapes are made of, as the demo writes them. A length is `sqrt(x*x + y*y)`
/// (not `hypot`), so every app computes the same doubles.
enum AvatarField {
    static func length(_ x: Double, _ y: Double) -> Double { (x * x + y * y).squareRoot() }
    static func ellipse(_ x: Double, _ y: Double, _ a: Double, _ b: Double) -> Double {
        (length(x / a, y / b) - 1) * min(a, b)
    }
    static func circle(_ x: Double, _ y: Double, _ cx: Double, _ cy: Double, _ r: Double) -> Double {
        length(x - cx, y - cy) - r
    }
    static func box(_ x: Double, _ y: Double, _ bx: Double, _ by: Double, _ r: Double) -> Double {
        let qx = abs(x) - bx + r, qy = abs(y) - by + r
        return length(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r
    }
    static func superEllipse(_ x: Double, _ y: Double, _ a: Double, _ b: Double, _ n: Double) -> Double {
        (pow(pow(abs(x / a), n) + pow(abs(y / b), n), 1 / n) - 1) * min(a, b)
    }
    static func smoothMin(_ a: Double, _ b: Double, _ k: Double) -> Double {
        let q = max(k - abs(a - b), 0) / k
        return min(a, b) - q * q * k * 0.25
    }
    static func smoothMax(_ a: Double, _ b: Double, _ k: Double) -> Double { -smoothMin(-a, -b, k) }

    /// The distance to a polygon of corners `v`, negative inside.
    static func polygon(_ x: Double, _ y: Double, _ v: [(x: Double, y: Double)]) -> Double {
        var d = (x - v[0].x) * (x - v[0].x) + (y - v[0].y) * (y - v[0].y), sign = 1.0, j = v.count - 1
        for i in 0..<v.count {
            let ex = v[j].x - v[i].x, ey = v[j].y - v[i].y, wx = x - v[i].x, wy = y - v[i].y
            let t = min(max((wx * ex + wy * ey) / (ex * ex + ey * ey), 0), 1), bx = wx - ex * t, by = wy - ey * t
            d = min(d, bx * bx + by * by)
            let c1 = y >= v[i].y, c2 = y < v[j].y, c3 = ex * wy > ey * wx
            if (c1 && c2 && c3) || (!c1 && !c2 && !c3) { sign = -sign }
            j = i
        }
        return sign * d.squareRoot()
    }

    /// A regular polygon of `n` corners on a circle of `radius`, its first corner at `turn` (radians; -π/2 is the top);
    /// with `inner`, a star of `2n` corners whose odd corners stand on a circle of `inner`.
    static func regular(_ n: Int, _ radius: Double, _ turn: Double, inner: Double? = nil) -> [(x: Double, y: Double)] {
        let corners = inner == nil ? n : 2 * n
        return (0..<corners).map { index in
            let angle = turn + Double(index) * 2 * .pi / Double(corners)
            let r = inner != nil && index % 2 == 1 ? inner! : radius
            return (r * cos(angle), r * sin(angle))
        }
    }

    static let up = -Double.pi / 2
    static let triangle = regular(3, 0.75, up)
    static let hexagon = regular(6, 0.8, up)
    static let diamond = regular(4, 0.76, up)
    static let pentagon = regular(5, 0.8, up)
    static let star = regular(5, 0.82, up, inner: 0.48)
    static let onigiri = regular(3, 0.55, up)
    static let cone: [(x: Double, y: Double)] = [(0, -0.62), (0.52, 0.85), (-0.52, 0.85)]
}

/// **An eye personality**: how its eyes look and move, and its habit. Sizes are shares of the eye's base size, the gaze
/// speed a rate per second, the blink gap in seconds, the firmness of its body from 0 (jelly) to 1 (firm).
public struct AvatarPersonality: Sendable, Equatable {
    /// **One small thing that it does now and then while idle** (`AvatarSim`), and the work motion that goes with it
    /// (the owner's "Each its own", 28 November 2026).
    public enum Habit: String, Sendable, CaseIterable {
        case slowBlink = "slowblink", tilt, squint, smile, lookUp = "lookup", dart, shy, double = "dbl", none,
             oneEye = "oneeye"

        /// **The motion of its body while its agent works**: the calm ones breathe, the curious ones sway, the lively ones
        /// bob (`OWNSTYLE` of the demo).
        public var workMotion: AvatarWorkMotion {
            switch self {
            case .slowBlink, .none, .squint, .oneEye: .breathe
            case .tilt, .lookUp, .shy: .sway
            case .smile, .double, .dart: .bob
            }
        }
    }

    public let name: String
    /// The eye's size, as a share of the base size.
    public let size: Double
    /// Its height as a share of its width.
    public let roundness: Double
    /// How much of the eye its upper lid covers at rest, from 0.
    public let lid: Double
    /// The lid's slope: positive is stern (down to the inside), negative is kind (up to the inside).
    public let slope: Double
    /// How fast it looks (the spring's rate, per second).
    public let gaze: Double
    /// How far it looks: a larger range turns its eyes further for the same pointer.
    public let range: Double
    /// The shortest and the longest gap between two blinks, in seconds.
    public let blinkMin: Double
    public let blinkMax: Double
    /// The chance that a blink is two.
    public let doubleBlink: Double
    public let habit: Habit
    /// Its body: 1 is firm, 0 is jelly.
    public let firmness: Double

    /// The 24 personalities, in the demo's order (`P`).
    public static let all: [AvatarPersonality] = [
        .init("Calm", 1.0, 1.15, 0.28, 0, 8, 0.8, 3.5, 7, 0.05, .slowBlink, 0.6),
        .init("Curious", 1.15, 1.25, 0, 0, 22, 1.25, 2.5, 5, 0.15, .tilt, 0.4),
        .init("Sleepy", 1.0, 1.1, 0.5, 0, 5, 0.55, 4, 8, 0, .slowBlink, 0.2),
        .init("Focused", 0.9, 1.0, 0.3, 0.6, 26, 0.9, 3, 6, 0.05, .squint, 0.9),
        .init("Kind", 1.05, 1.2, 0.15, -0.5, 12, 1, 2.8, 6, 0.2, .smile, 0.4),
        .init("Thoughtful", 1.0, 1.15, 0.2, 0, 10, 0.8, 3, 6, 0.1, .lookUp, 0.6),
        .init("Alert", 1.1, 1.3, 0, 0.2, 30, 1.3, 2, 4.5, 0.1, .dart, 0.8),
        .init("Shy", 0.95, 1.2, 0.1, -0.3, 14, 1, 2.2, 5, 0.25, .shy, 0.3),
        .init("Content", 1.0, 1.1, 0.2, -0.2, 9, 0.8, 3.5, 7, 0.1, .smile, 0.3),
        .init("Patient", 1.0, 1.15, 0.25, 0, 7, 0.7, 4, 8, 0.05, .slowBlink, 0.7),
        .init("Bright", 1.2, 1.3, 0, 0, 20, 1.1, 2.2, 4.5, 0.35, .double, 0.2),
        .init("Steady", 0.95, 1.1, 0.15, 0.1, 12, 0.9, 3, 6, 0.05, .none, 1),
        .init("Amused", 1.0, 1.1, 0.2, -0.2, 16, 1, 2.5, 5, 0.2, .smile, 0.3),
        .init("Dreamy", 1.05, 1.2, 0.35, -0.2, 6, 0.7, 3.5, 7, 0.05, .lookUp, 0.2),
        .init("Determined", 0.9, 1.0, 0.25, 0.7, 24, 1, 3, 6, 0.05, .squint, 0.9),
        .init("Gentle", 1.0, 1.2, 0.2, -0.4, 9, 0.9, 3, 6, 0.15, .slowBlink, 0.4),
        .init("Sceptical", 1.0, 1.1, 0.3, 0.4, 14, 0.9, 3, 6, 0.05, .oneEye, 0.8),
        .init("Cheerful", 1.15, 1.25, 0, -0.2, 20, 1.1, 2.3, 4.8, 0.3, .smile, 0.1),
        .init("Quiet", 0.85, 1.1, 0.2, 0, 8, 0.7, 3.5, 7, 0.05, .none, 0.7),
        .init("Wide awake", 1.3, 1.35, 0, 0, 26, 1.3, 4, 9, 0.05, .dart, 0.5),
        .init("Relaxed", 1.0, 1.05, 0.4, -0.1, 6, 0.7, 4, 8, 0.05, .slowBlink, 0.1),
        .init("Serious", 0.9, 1.0, 0.3, 0.5, 18, 0.9, 3.5, 7, 0, .none, 1),
        .init("Warm", 1.05, 1.2, 0.1, -0.4, 12, 1, 2.8, 6, 0.2, .smile, 0.3),
        .init("Wondering", 1.1, 1.25, 0.05, -0.1, 12, 1.1, 2.8, 6, 0.1, .lookUp, 0.4),
    ]

    /// **The 16 more eye personalities of the welcome page's grid** (round11.js of the onboarding "Signal", the owner's
    /// yes of 29 November 2026), for its avatars 24 to 39, so its 40 faces have 40 expressions. No agent's avatar takes
    /// one: an agent's personality is always one of `all`.
    public static let grid: [AvatarPersonality] = [
        .init("Pensive", 0.98, 1.09, 0.34, -0.12, 10, 0.79, 4.1, 7.6, 0.08, .lookUp, 0.6),
        .init("Wry", 0.97, 1.10, 0.23, 0.27, 18, 0.92, 3.3, 6.2, 0.12, .oneEye, 0.6),
        .init("Observant", 1.04, 1.25, 0.08, 0.11, 28, 1.18, 3.4, 6.7, 0.11, .dart, 0.8),
        .init("Bashful", 0.92, 1.21, 0.13, -0.41, 13, 0.75, 2.9, 5.1, 0.30, .shy, 0.4),
        .init("Playful", 1.17, 1.18, 0.07, -0.34, 23, 1.16, 2.5, 5.8, 0.32, .smile, 0.3),
        .init("Composed", 0.91, 1.12, 0.25, 0.06, 11, 0.73, 4.5, 8.2, 0.03, .slowBlink, 0.8),
        .init("Intent", 0.94, 1.19, 0.20, 0.68, 27, 1.04, 3.2, 6.7, 0.04, .squint, 0.9),
        .init("Inquisitive", 1.17, 1.28, 0.04, -0.12, 19, 1.16, 2.8, 5.2, 0.22, .tilt, 0.4),
        .init("Drowsy", 1.07, 1.07, 0.55, -0.10, 6, 0.60, 4.3, 8.6, 0, .slowBlink, 0.2),
        .init("Expectant", 1.18, 1.33, 0.04, 0.13, 25, 1.21, 2.5, 5.3, 0.31, .double, 0.5),
        .init("Affectionate", 1.08, 1.16, 0.12, -0.52, 14, 0.89, 3.1, 6.2, 0.18, .smile, 0.3),
        .init("Methodical", 0.91, 1.05, 0.27, 0.31, 16, 0.86, 3.8, 6.9, 0.05, .squint, 0.9),
        .init("Cautious", 0.95, 1.20, 0.18, 0.16, 12, 0.82, 2.7, 5.5, 0.20, .oneEye, 0.7),
        .init("Delighted", 1.22, 1.25, 0.04, -0.35, 21, 1.14, 2.3, 5.0, 0.34, .smile, 0.3),
        .init("Attentive", 1.02, 1.26, 0.10, -0.07, 24, 1.11, 3.3, 6.3, 0.10, .tilt, 0.65),
        .init("Reflective", 0.98, 1.13, 0.30, -0.19, 9, 0.77, 4.2, 7.8, 0.06, .lookUp, 0.5),
    ]

    init(_ name: String, _ size: Double, _ roundness: Double, _ lid: Double, _ slope: Double, _ gaze: Double,
         _ range: Double, _ blinkMin: Double, _ blinkMax: Double, _ doubleBlink: Double, _ habit: Habit,
         _ firmness: Double) {
        self.name = name; self.size = size; self.roundness = roundness; self.lid = lid; self.slope = slope
        self.gaze = gaze; self.range = range; self.blinkMin = blinkMin; self.blinkMax = blinkMax
        self.doubleBlink = doubleBlink; self.habit = habit; self.firmness = firmness
    }

    /// **The pace of its work motion**: a fast looker moves 1.25 times as fast, a slow one 0.8 times.
    public var pace: Double { gaze > 18 ? 1.25 : gaze < 8 ? 0.8 : 1 }
}

/// How the whole avatar moves while its agent works (point 8 of the brief).
public enum AvatarWorkMotion: String, Sendable, CaseIterable {
    /// Wider by 1.8% and taller by 3.5% on a sine of 2.6 s, from the bottom centre.
    case breathe
    /// A turn of 0.07 radians (4 degrees) on a sine of 2.8 s, about the bottom centre.
    case sway
    /// Up by 6% of the size on a half sine of 1.1 s; the soft body squashes as it lands.
    case bob
}

/// A colour in sRGB, from 0 to 255 for each part, as the demo's arithmetic mixes them.
public struct AvatarColour: Sendable, Equatable {
    public let red: Double, green: Double, blue: Double

    public init(red: Double, green: Double, blue: Double) { self.red = red; self.green = green; self.blue = blue }

    init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        red = Double(value >> 16 & 0xFF); green = Double(value >> 8 & 0xFF); blue = Double(value & 0xFF)
    }

    /// This colour `share` of the way to `other`.
    public func mixed(_ other: AvatarColour, _ share: Double) -> AvatarColour {
        AvatarColour(red: red + (other.red - red) * share, green: green + (other.green - green) * share,
                     blue: blue + (other.blue - blue) * share)
    }

    public static let white = AvatarColour(red: 255, green: 255, blue: 255)
    public static let black = AvatarColour(red: 0, green: 0, blue: 0)
    /// The eyes' dark ink, #1B1A1F.
    public static let ink = AvatarColour(hex: "#1B1A1F")

    /// As a colour of CoreGraphics in sRGB, each part rounded to a whole level as a canvas does.
    public func cgColor(alpha: Double = 1) -> CGColor {
        CGColor(srgbRed: red.rounded() / 255, green: green.rounded() / 255, blue: blue.rounded() / 255, alpha: alpha)
    }

    public var hex: String {
        String(format: "#%02X%02X%02X", Int(red.rounded()), Int(green.rounded()), Int(blue.rounded()))
    }
}

/// **The avatar of one agent: three parts, each addressable by its place** (a shape of `AvatarShape`, a colour of
/// `palette`, a personality of `AvatarPersonality.all`) and the blob's seed. The parts are apart, so that the hub can keep
/// each one and a longer palette later changes no agent. `code` holds the three in one number for a badge or a cache.
public struct AvatarLook: Sendable, Equatable, Hashable {
    /// The number of outline points.
    public static let points = 44
    /// **The bold colours** (the owner, 29 November 2026: "no of course we need to use the bold colors I approved
    /// everywhere! we could even have more colors"; `signal-agent-colors.json` of the onboarding "Signal"): the eight
    /// that he approved, in their order (orange, green, violet, blue, pink, teal, amber, coral), then three more of the
    /// same family, each at least as far from every other (ΔE2000 13.6) as the closest two of the eight are, in their
    /// lightness and colour, and with the eyes' ink at 4:1 or more on it: lime, sky and crimson.
    public static let palette: [AvatarColour] = [
        "#F9670F", "#14C371", "#905AFB", "#1A84FC", "#FB3499", "#14B8A3", "#FFB83F", "#FF6B59",
        "#B8D115", "#2BC2F0", "#F02252",
    ].map(AvatarColour.init(hex:))
    /// How many avatars the three parts make: 26 shapes × the colours × 24 personalities.
    public static var count: Int { AvatarShape.allCases.count * palette.count * AvatarPersonality.all.count }

    /// The place of its shape in `AvatarShape.allCases`, of its colour in `palette`, of its personality in
    /// `AvatarPersonality.all`.
    public let shapeIndex: Int
    public let tone: Int
    public let personalityIndex: Int
    /// The blob's seed; the other shapes do not read it.
    public let seed: Double

    /// **An avatar of its three parts.** Its blob's seed comes from them alone, so a longer palette changes no blob.
    /// **The avatar that the hub keeps for an agent** (UI-API 1.426: `avatar` {shape, colour, personality}), or nil when a
    /// part is outside this app's lists: a colour that a later palette added is drawn by the rule until the app has it.
    public init?(stored shape: Int, colour: Int, personality: Int) {
        guard (0..<AvatarShape.allCases.count).contains(shape), Self.palette.indices.contains(colour),
              AvatarPersonality.all.indices.contains(personality) else { return nil }
        self.init(shape: shape, tone: colour, personality: personality)
    }

    public init(shape: Int, tone: Int, personality: Int) {
        shapeIndex = ((shape % AvatarShape.allCases.count) + AvatarShape.allCases.count) % AvatarShape.allCases.count
        self.tone = ((tone % Self.palette.count) + Self.palette.count) % Self.palette.count
        personalityIndex = ((personality % AvatarPersonality.all.count) + AvatarPersonality.all.count)
            % AvatarPersonality.all.count
        seed = 1 + Double(shapeIndex + 26 * (self.tone + 64 * personalityIndex)) * 1.7
    }

    /// **Avatar `index` of the set** (the demo's `SET`): shape `index % 26`, colour `(index * step) % colours` where
    /// `step` is the first of 3, 5, 7, 11 and 13 that shares no factor with the number of colours (3 for 11), and
    /// personality `(index * 7) % 24`, so neighbours differ in all three; its blob's seed `1 + index * 1.7`.
    public init(index: Int) {
        let colours = Self.palette.count
        let step = [3, 5, 7, 11, 13].first { Self.coprime($0, colours) } ?? 1
        // each modulo before its multiply: a large number does not overflow (the reader's note)
        shapeIndex = ((index % 26) + 26) % 26
        tone = (((index % colours) + colours) % colours * step) % colours
        personalityIndex = (((index % 24) + 24) % 24 * 7) % 24
        seed = 1 + Double(index) * 1.7
    }

    private static func coprime(_ a: Int, _ b: Int) -> Bool {
        var (x, y) = (a, b)
        while y != 0 { (x, y) = (y, x % y) }
        return x == 1
    }

    /// The three parts in one number: shape + 26 × (colour + 64 × personality), for a badge or a cache. It does not
    /// change when the palette grows.
    public var code: Int { shapeIndex + 26 * (tone + 64 * personalityIndex) }

    /// The avatar of a `code`.
    public init(code: Int) { self.init(shape: code % 26, tone: (code / 26) % 64, personality: code / (26 * 64)) }

    public var shape: AvatarShape { AvatarShape.allCases[shapeIndex] }
    public var colour: AvatarColour { Self.palette[tone] }
    public var personality: AvatarPersonality { AvatarPersonality.all[personalityIndex] }
    /// The top of its gradient: its colour mixed 6% to white.
    public var top: AvatarColour { colour.mixed(.white, 0.06) }
    /// The bottom of its gradient: its colour mixed 12% to black.
    public var bottom: AvatarColour { colour.mixed(.black, 0.12) }

    /// **The avatar of a name at an attempt**: FNV-1a of the UTF-8 of "fleet-avatar:", the name in lower case and, from
    /// the second attempt, "#" and the attempt, modulo `count`, read as shape (modulo 26), then colour, then personality.
    /// The prefix is fixed: a new one would give every agent another avatar.
    public init(name: String, attempt: Int = 0) {
        let combination = Int(Self.hash(name, attempt: attempt) % UInt64(Self.count))
        let shapes = AvatarShape.allCases.count, colours = Self.palette.count
        self.init(shape: combination % shapes, tone: (combination / shapes) % colours,
                  personality: combination / (shapes * colours))
    }

    /// FNV-1a, 64 bits (not `hashValue`, which changes with each run).
    public static func hash(_ name: String, attempt: Int = 0) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in ("fleet-avatar:" + name.lowercased() + (attempt == 0 ? "" : "#\(attempt)")).utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return hash
    }

    /// How many attempts a name has in a team.
    public static let attempts = 400

    /// **The shapes, the colours and the personalities that the next agent finds used** after the agents of these looks,
    /// in the team's order (the hub's `avatar_used`): each of the three starts again once the team used all of it.
    static func used(_ looks: [AvatarLook]) -> (shapes: Set<Int>, tones: Set<Int>, personalities: Set<Int>) {
        var shapes = Set<Int>(), tones = Set<Int>(), personalities = Set<Int>()
        for look in looks.map(Optional.some) + [nil] {
            if shapes.count == AvatarShape.allCases.count { shapes = [] }
            if tones.count == palette.count { tones = [] }
            if personalities.count == AvatarPersonality.all.count { personalities = [] }
            guard let look else { break }
            shapes.insert(look.shapeIndex)
            tones.insert(look.tone)
            personalities.insert(look.personalityIndex)
        }
        return (shapes, tones, personalities)
    }

    /// **The avatar of the agent of this name after the agents of these looks, in the team's order** (the hub's
    /// `avatar_next`): its first attempt (`init(name:attempt:)`) whose shape, colour and personality no earlier agent
    /// has, or else its first attempt that shares the fewest.
    public static func next(_ name: String, after looks: [AvatarLook]) -> AvatarLook {
        let used = used(looks)
        var best: (look: AvatarLook, shared: Int)?
        for attempt in 0..<attempts {
            let look = AvatarLook(name: name, attempt: attempt)
            let shared = (used.shapes.contains(look.shapeIndex) ? 1 : 0) + (used.tones.contains(look.tone) ? 1 : 0)
                + (used.personalities.contains(look.personalityIndex) ? 1 : 0)
            if best == nil || shared < best!.shared { best = (look, shared) }
            if shared == 0 { break }
        }
        return best!.look
    }

    /// **The avatars of a team, in the hub's order of its agents** (the second reader's M3, 29 November 2026): each
    /// agent's `next` after the agents before it. So the first agent wears the avatar of its name, a team differs in all
    /// three while it has no more agents than each list, and a new agent at the end changes no other agent. The hub keeps
    /// each agent's avatar once it has given it (UI-API 1.426, `stored`): an agent of `stored` wears its own, and an agent
    /// with none takes its `next` after the stored avatars of the team in its order and the ones given before it, as the
    /// hub gives it (`avatar_rows`), so that a removal changes no other agent and Add agent's preview is the hub's choice.
    /// With no stored avatar this is the rule over the order alone, for a hub of before. The Mac, the iPhone and the PC
    /// give one agent one avatar (`app/vectors/agent-avatars.json`).
    public static func team(_ names: [String], stored: [String: AvatarLook] = [:]) -> [String: AvatarLook] {
        var looks: [String: AvatarLook] = [:], order: [AvatarLook] = []
        for name in names where looks[name] == nil {
            if let held = stored[name] {
                looks[name] = held
                order.append(held)
            }
        }
        for name in names where looks[name] == nil {
            let look = next(name, after: order)
            looks[name] = look
            order.append(look)
        }
        return looks
    }

    /// Its outline in the unit box (`AvatarShape.outline`), made once for each shape (and each blob's seed).
    public var outline: [CGPoint] { AvatarFigure.outline(of: self) }

    /// Its figure fitted into a square of side 1 (`AvatarFigure`), made once for each shape (and each blob's seed).
    public var figure: AvatarFigure { AvatarFigure.of(self) }
}

/// **An avatar fitted into a square of side 1**: its bottom at 95% of the square, centred, at most 88% wide and 84%
/// high. Every place is relative to the anchor at the bottom centre (0.5, 0.95), with y going down, so each point of
/// the outline has a y of 0 or less. A square of side `size` scales every number by `size`.
public struct AvatarFigure: Sendable {
    /// One eye's seat on the body, and how much each outline point pulls it when the body bends: weights that add up
    /// to 1, larger for the points nearer the eye.
    public struct Seat: Sendable {
        public let x: Double, y: Double
        public let weights: [Double]
        /// -1 for the left eye, 1 for the right one.
        public let side: Double
    }

    /// The outline at rest, from the anchor.
    public let rest: [CGPoint]
    /// The width and the height of the outline.
    public let width: Double, height: Double
    /// Each outline point's weight for the work motion's push: 0.3 at the bottom, 1 at the top.
    public let mass: [Double]
    /// The left eye's seat and the right one's.
    public let seats: [Seat]
    /// The eye's base width (its half-width), before the personality's size and the small sizes' 1.2.
    public let eye: Double
    /// The centre of the shape's own box, from which its outline was cast: each outline point stands on a ray from here.
    public let origin: CGPoint
    /// The anchor, at the bottom centre.
    public static let anchor = CGPoint(x: 0.5, y: 0.95)

    init(look: AvatarLook) {
        let raw = AvatarFigure.outline(of: look)
        let minX = raw.map(\.x).min()!, maxX = raw.map(\.x).max()!, minY = raw.map(\.y).min()!, maxY = raw.map(\.y).max()!
        let scale = min(0.88 / Double(maxX - minX), 0.84 / Double(maxY - minY))
        let rest = raw.map { CGPoint(x: (Double($0.x) - Double(minX + maxX) / 2) * scale, y: (Double($0.y) - Double(maxY)) * scale) }
        let width = Double(maxX - minX) * scale, height = Double(maxY - minY) * scale
        self.rest = rest
        origin = CGPoint(x: -Double(minX + maxX) / 2 * scale, y: -Double(maxY) * scale)
        self.width = width
        self.height = height
        mass = rest.map { 0.3 + 0.7 * min(max(-Double($0.y) / height, 0), 1) }
        let eyes = look.shape.eyes, y = -height * (1 - eyes.height), x = min(width * eyes.apart * 0.86, height * 0.32)
        seats = [-1.0, 1.0].map { side in
            let weights = rest.map { point -> Double in
                let dx = Double(point.x) - side * x, dy = Double(point.y) - y
                return exp(-(dx * dx + dy * dy) / (height * height * 0.08))
            }
            let sum = weights.reduce(0, +)
            return Seat(x: side * x, y: y, weights: weights.map { $0 / sum }, side: side)
        }
        eye = (width * height).squareRoot() * 0.082
    }

    /// The radius of an eye at a size of the square: the base, times the personality's size, times 1.2 under 40 pt.
    public func eyeRadius(size: Double, personality: AvatarPersonality) -> Double {
        eye * size * personality.size * (size < 40 ? 1.2 : 1)
    }

    private static let made = Mutex<(outlines: [Int: [CGPoint]], figures: [Int: AvatarFigure])>(([:], [:]))

    /// The cache's key of an avatar's outline: its shape, or a blob's seed. Only the blob reads its seed, so the other
    /// shapes share one outline.
    private static func key(_ look: AvatarLook) -> Int {
        look.shape == .blob ? Int(truncatingIfNeeded: look.seed.bitPattern) & Int.max : -1 - look.shapeIndex
    }

    /// The unit outline of an avatar.
    static func outline(of look: AvatarLook) -> [CGPoint] {
        let key = key(look)
        if let known = made.withLock({ $0.outlines[key] }) { return known }
        let outline = look.shape.outline(seed: look.seed)
        made.withLock { $0.outlines[key] = outline }
        return outline
    }

    static func of(_ look: AvatarLook) -> AvatarFigure {
        let key = key(look)
        if let known = made.withLock({ $0.figures[key] }) { return known }
        let figure = AvatarFigure(look: look)
        made.withLock { $0.figures[key] = figure }
        return figure
    }
}
