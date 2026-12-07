import AppKit
import SwiftUI

// The app's short motions (the owner's yes of 17 November 2026 to the moving demo of ten changes: "All ten"). Each
// one moves a thing that the app already drew in one frame, adds no element and no word, and stands still under
// Reduce Motion. One curve, ease-out, and the times that UI-PATTERNS.md names under "Short motions". **A page, a chat
// and the selected row of a sidebar have no motion** (the owner's decisions A1 and A2, 6 December 2026: "instant cut
// everywhere"): each stands in its place in the frame he opens it, as Notes and Linear switch.
enum FleetMotion {
    /// The cards of a lane that close the room of a card that left, and the fade of a card that came.
    static let lane = Animation.easeOut(duration: 0.2)
    /// A card's fill when the pointer leaves it; it comes at once.
    static let pointerOut = Animation.easeOut(duration: 0.15)
    /// A pressed card, to its smaller size and back.
    static let press = Animation.easeOut(duration: 0.12)
    /// A usage bar to the length of a new reading.
    static let bar = Animation.easeOut(duration: 0.3)
    /// A number that rolls to a new reading (`rolls(_:)`, `rolls(words:)`).
    static let number = Animation.easeOut(duration: 0.25)
    /// "Latest": the chat to its end.
    static let latest = Animation.easeOut(duration: 0.25)
    /// His own message, up from the composer; and the badge of his held answer, up to its place (`AnswerBadge`).
    static let sent = Animation.easeOut(duration: 0.18)
    /// The words of the badge of his held answer, which his next answer changes in place.
    static let badgeWords = Animation.easeOut(duration: 0.15)
    /// The card over the page: its window's fade in and out, and the card's own growth to its size.
    static let cardIn = 0.15, cardOut = 0.12, cardGrows = Animation.easeOut(duration: 0.18)
    /// A menu's window: its fade in and out.
    static let menuIn = 0.1, menuOut = 0.08
    /// A key request's card in a chat, to its title and the ring of his save and back, and the ring to its check
    /// (`KeySaveMark`; the owner, 20 November 2026: "much smoother and simple").
    static let keySave = Animation.easeOut(duration: 0.22)

    /// The system's Reduce Motion, for the windows that AppKit moves (a view reads its own environment).
    @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// **The making of an agent's glyph on "Adding <agent>" and "Setting up <agent>"** (`MakingGlyph`; the owner's
    /// "Yes, build it" of 20 November 2026 to the moving mock-up of `founderizer-plans/agent-icon-making-2026-11-20`,
    /// whose script is the reference for every time): seconds from the start of the agent's one clock
    /// (`GlyphMakingClock`), each part as its start and its length. Parts 1 to 5 play one time, in 11 s; part 6 goes on
    /// until the chat opens, which can be at any moment.
    enum Making {
        /// Part 1: the sketch's frame of lines fades in; the point of light pops, with its halo; the dotted circle
        /// opens and turns until the frame goes; the four hairlines, one after the other.
        static let frame = (at: 0.0, takes: 0.2), point = (at: 0.15, takes: 0.45), halo = (at: 0.2, takes: 0.4)
        static let circle = (at: 0.3, takes: 0.9), turns = (at: 0.3, takes: 8.6)
        static let hairlines = (at: 0.5, takes: 0.7, apart: 0.06)
        /// Part 2: the construction lines, one after the other inside this time (for the flower's six lobes, one each
        /// 0.34 s, 0.5 s each), each with a dot that pops a moment before it; then the last line, and the halo swells
        /// once.
        static let lines = (from: 1.5, to: 3.7, overlap: 0.16), dot = (before: 0.05, takes: 0.35)
        static let lastLine = (at: 3.55, takes: 0.6), swell = (at: 4.05, takes: 0.55)
        /// Part 3: the point goes to the outline's start and draws the outline; each line goes once the point is 80%
        /// through the part that it builds, and a spark pops at each joint as the point passes it.
        static let toOutline = (at: 4.6, takes: 0.4), pen = (at: 5.0, takes: 3.0)
        static let lineGoes = (through: 0.8, takes: 0.45), spark = (before: 0.05, takes: 0.55, last: 0.7)
        /// The bright end of the drawn line, which fades in and out at the pen's ends.
        static let bright = (at: 5.0, takes: 3.15)
        /// Part 4: the point goes to the inner mark's place, the frame of lines goes, the colour grows, and the drawn
        /// line fades into it.
        static let back = (at: 8.0, takes: 0.4), frameGoes = (at: 8.0, takes: 0.7)
        static let colour = (at: 8.35, takes: 0.9), drawn = (at: 5.0, takes: 4.8)
        /// Part 5: the halo goes, the point becomes the inner mark, and the whole glyph jumps once while a ring and six
        /// rays go out.
        static let haloGoes = (at: 9.4, takes: 0.3), core = (at: 9.55, takes: 0.55)
        static let jump = (at: 10.0, takes: 0.55), ring = (at: 10.0, takes: 1.0)
        static let rays = (at: 10.0, takes: 0.65, apart: 0.02)
        /// Part 6, until the chat opens: the light of the moving words passes over the glyph too, a short light goes
        /// round its outline, and a soft ring goes out every 5.6 s.
        static let light = (at: 10.9, takes: 0.4), comet = (at: 11.3, takes: 0.5, round: 4.2)
        static let pulse = (at: 13.4, every: 5.6)
        /// **The avatar's eyes** (the owner's "Yes, use these" of 28 November 2026): closed, as two sleeping curves,
        /// where the point lands between them; they open for the first time with the jump, blink once, and then blink
        /// on their own every 4.6 s until the chat opens. A blink is 0.16 s, as the live eyes' (`AvatarSim`).
        static let eyesClosed = (at: 9.55, takes: 0.3), eyesOpen = (at: 10.05, takes: 0.45)
        static let firstBlink = (at: 11.1, takes: 0.16), blinks = (at: 13.0, every: 4.6)
    }
}

/// **A window's fade, in this app's own steps**: the alpha of a card's or a menu's window from where it stands to its
/// end over a time, ease-out, and then what comes after (the window leaves). It sets the window's alpha itself, 120
/// times a second, by the clock, and does not use AppKit's `animator()`: a window that closes must leave whatever
/// animation context AppKit has at that moment, and a SwiftUI update can call this inside one. A new run takes the
/// place of the one before it, from the alpha of that moment, so a card that closes while it comes goes from there.
/// A window that leaves with no fade stops its run first (`stop`), so that no run sets the alpha of a window that has
/// left. A run whose owner is gone ends its own timer.
@MainActor final class WindowFade {
    private var timer: Timer?
    private var step: (() -> Void)?

    func run(_ window: NSWindow, to end: CGFloat, over seconds: Double, then done: @escaping @MainActor () -> Void = {}) {
        stop()
        let start = window.alphaValue, began = CACurrentMediaTime()
        step = { [weak self, weak window] in
            guard let self else { return }
            guard let window else { self.stop(); return }
            let passed = min(1, (CACurrentMediaTime() - began) / max(seconds, 0.001))
            window.alphaValue = start + (end - start) * (1 - (1 - passed) * (1 - passed))
            if passed >= 1 {
                self.stop()
                done()
            }
        }
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] timer in
            // Its owner is gone, and nothing can stop it any more: it ends itself.
            guard self != nil else { timer.invalidate(); return }
            MainActor.assumeIsolated { self?.step?() }
        }
        // Also while a menu or a scroll holds the run loop.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Ends the run where it stands, with nothing after it.
    func stop() {
        timer?.invalidate()
        timer = nil
        step = nil
    }
}

extension Destination {
    /// **The page that a place shows**: the page where his held answer waits (`AnswerHolds`, `AnswerBadge`). All of
    /// Settings is one page here, and all of one agent's details: their own sidebar stays while the part beside it
    /// changes.
    var page: String {
        switch self {
        case .needs: "needs"
        // Tasks, also as an agent's chat panel opens it (`activityFrom`): one board, so one page also when only its
        // back link goes.
        case .activity, .activityFrom: "tasks"
        case .agents: "agents"
        case .addAgent: "add-agent"
        case .agent(let name): "agent/\(name)"
        case .signIn(let name, let runtime): "sign-in/\(name)/\(runtime ?? "")"
        case .agentDetail(let name, _), .agentRule(let name, _): "details/\(name)"
        case .settings, .server, .addServer, .app, .connectKey: "settings"
        }
    }
}

extension View {
    /// A value in words that changes rolls to its new digits, as a count does (`rolls(_:)` of a number): a share of
    /// usage, a load, a size.
    func rolls(words: String) -> some View { modifier(RollsWords(words: words)) }

    /// **A pressed card is 98% of its size and comes back over 0.12 s** (`FleetMotion.press`). Under Reduce Motion it
    /// keeps its size and is a little dimmer while it is pressed, so a press still shows.
    func pressScale(_ pressed: Bool) -> some View { modifier(PressScale(pressed: pressed)) }

    /// **A menu's list comes 4 points down into its place** while its window fades in (`FleetMenu.show`,
    /// `FleetMotion.menuIn`). Each menu is a new list, so each one comes.
    func menuArrives() -> some View { modifier(MenuArrival()) }
}

private struct MenuArrival: ViewModifier {
    @State private var arrived = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.offset(y: arrived || reduceMotion ? 0 : -4)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: FleetMotion.menuIn)) { arrived = true } }
    }
}

private struct RollsWords: ViewModifier {
    let words: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.contentTransition(.numericText())
            .animation(reduceMotion ? nil : FleetMotion.number, value: words)
    }
}

private struct PressScale: ViewModifier {
    let pressed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
            .opacity(pressed && reduceMotion ? 0.85 : 1)
            .animation(reduceMotion ? nil : FleetMotion.press, value: pressed)
    }
}

/// A lane's card that is a button (Needs you): plain, and 98% of its size while it is pressed, as a card of Tasks is.
struct BoardCardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.pressScale(configuration.isPressed) }
}

extension AnyTransition {
    /// A card that comes into a lane fades in while the cards under it make room; a card that leaves goes at once, and
    /// the cards under it close its room (`FleetMotion.lane`, which the lane gives).
    static var laneCard: AnyTransition { .asymmetric(insertion: .opacity, removal: .identity) }

    /// **His own message comes up 8 points from the composer and fades in over 0.18 s** (the owner's yes of 17 November
    /// 2026): an agent's reply fades in (`ReplyArrival`), and his own words stood there in one frame.
    static var sentMessage: AnyTransition {
        .asymmetric(insertion: .offset(y: 8).combined(with: .opacity).animation(FleetMotion.sent), removal: .identity)
    }

    /// **The badge of his held answer comes up 8 points and fades in over 0.18 s, as his own message does, and fades out
    /// over 0.12 s, as the card over the page does** (`AnswerBadge`; the owner's "slightly animated nicely", 22 November
    /// 2026).
    static var answerBadge: AnyTransition {
        .asymmetric(insertion: .offset(y: 8).combined(with: .opacity).animation(FleetMotion.sent),
                    removal: .opacity.animation(.easeOut(duration: FleetMotion.cardOut)))
    }
}
