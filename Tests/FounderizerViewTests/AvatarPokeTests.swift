import AppKit
import FleetCore
import FleetMark
import SwiftUI
import Testing
@testable import Founderizer

/// **A press on an agent's portrait makes it react** (the owner, 29 November 2026: "maybe clicking on the agents could
/// make them react? (poking?)", then "and I mean always, not only on that onboarding"): its eyes widen, blink once and
/// settle, its body stays still, only the portrait under the pointer reacts, the press still does what it did, nothing
/// reacts under Reduce Motion, and a new agent reacts only after its making. Each test presses as AppKit does, with a
/// mouse-down and a mouse-up through the window (`ViewHost.click`). Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct AvatarPokeTests {
    @MainActor static func avatars(in view: NSView) -> [AvatarLayerView] { AvatarMarkTests.avatars(in: view) }

    /// The middle of a live avatar's body, in its window's points: a press there is inside its own shape.
    @MainActor static func body(of avatar: AvatarLayerView) -> NSPoint { avatar.bodyMiddle ?? .zero }

    /// A corner of a live avatar's square, in its window's points: inside its square, outside its shape.
    @MainActor static func corner(of avatar: AvatarLayerView) -> NSPoint {
        let inset = AvatarLayerView.margin * avatar.side
        return avatar.convert(NSPoint(x: inset + 1, y: inset + 1), to: nil)
    }

    @MainActor static func press(_ point: NSPoint, in window: NSWindow) {
        ViewHost.atOnce(ViewHost.click(point, in: window))
    }

    /// A press of the secondary button and a Control-click, the Mac's secondary click, at a point of the window.
    @MainActor static func secondary(_ point: NSPoint, in window: NSWindow) {
        let presses: [(NSEvent.EventType, NSEvent.ModifierFlags)] = [(.rightMouseDown, []), (.rightMouseUp, []),
                                                                     (.leftMouseDown, .control), (.leftMouseUp, .control)]
        ViewHost.atOnce(presses.compactMap { type, flags in
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                               pressure: type == .rightMouseDown || type == .leftMouseDown ? 1 : 0)
        })
    }

    struct Grid: Sendable {
        let pokes: [Int], hitWidest: Double, otherWidest: Double, motion: Bool, paints: Int, corner: Int, secondary: Int,
            probe: Int
    }

    /// **In the welcome's grid, only the face under the pointer reacts, with its eyes only, and only to the primary
    /// button; a second press while it reacts does not start it again.** The bugs: a press that dents or moves the body,
    /// that pokes a neighbour too, that pokes a face from the corner of its square, a secondary click that pokes, or a
    /// reaction that starts again at each press.
    @Test func aPressOnAFaceOfTheGridMakesOnlyItsEyesReact() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> Grid in
            AvatarClock.seesCoveredWindows = true
            let host = NSHostingView(rootView: AvatarGrid(seeds: (0..<10).map(String.init), columns: 10, size: 60)
                .padding(20).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 900, height: 140))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { Self.avatars(in: host).count == 10 }
            ViewHost.turn(1)
            let faces = Self.avatars(in: host).sorted { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }
            faces.forEach { $0.resetWidest() }
            let hit = faces[4], paints = AvatarPainter.paints.count, probe = AvatarPokeProbe.count
            Self.press(Self.corner(of: hit), in: window)
            ViewHost.turn(0.3)
            let corner = hit.pokes
            Self.secondary(Self.body(of: hit), in: window)
            ViewHost.turn(0.3)
            let secondary = hit.pokes
            Self.press(Self.body(of: hit), in: window)
            var still = true
            for turn in 0..<12 {
                ViewHost.turn(0.1)
                still = still && hit.motionShown == .rest
                if turn == 2 { Self.press(Self.body(of: hit), in: window) }     // while its eyes still react
            }
            print("AVATAR-CLICK grid face 4: pokes \(hit.pokes), widest \(hit.widest), neighbours' widest \(faces[3].widest) and \(faces[5].widest)")
            return Grid(pokes: faces.map(\.pokes), hitWidest: hit.widest, otherWidest: max(faces[3].widest, faces[5].widest),
                        motion: still, paints: AvatarPainter.paints.count - paints, corner: corner, secondary: secondary,
                        probe: AvatarPokeProbe.count - probe)
        }
        #expect(seen.corner == 0, "a press in the corner of the face's square, outside its shape, poked it")
        #expect(seen.secondary == 0, "a secondary click poked the face")
        // the count that a test of another view reads (Setup's click test): one poke that made a face react
        #expect(seen.probe == 1, "AvatarPokeProbe counted \(seen.probe) pokes for one reaction")
        #expect(seen.pokes == [0, 0, 0, 0, 1, 0, 0, 0, 0, 0], "the faces poked: \(seen.pokes)")
        #expect(seen.hitWidest > 1.15, "the pressed face's eyes did not widen: \(seen.hitWidest)")
        #expect(seen.otherWidest < 1.05, "a neighbour's eyes widened: \(seen.otherWidest)")
        #expect(seen.motion && seen.paints == 0, "the pressed face's body moved (\(seen.paints) body paints)")
        #expect(screen.stayedHis)
    }

    /// **Under Reduce Motion a press makes nothing react.** The bug: a poke that plays whatever Reduce Motion says.
    @Test func underReduceMotionAPressMakesNothingReact() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (pokes: Int, widest: Double) in
            AvatarClock.seesCoveredWindows = true
            let host = NSHostingView(rootView: AvatarGrid(seeds: (0..<4).map(String.init), columns: 4, size: 60)
                .padding(20).environment(\.avatarsStill, true).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 420, height: 140))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { Self.avatars(in: host).count == 4 }
            ViewHost.turn(1)
            let face = Self.avatars(in: host)[1]
            face.resetWidest()
            Self.press(Self.body(of: face), in: window)
            ViewHost.turn(1.2)
            print("AVATAR-CLICK reduce motion: pokes \(face.pokes), widest \(face.widest)")
            return (face.pokes, face.widest)
        }
        #expect(seen.pokes == 0 && seen.widest <= 1.001, "under Reduce Motion the press made the face react: \(seen)")
        #expect(screen.stayedHis)
    }

    /// **A new agent reacts only after its making** (about 12 s), then as every portrait. The bug: a press that plays
    /// over the making, or a made agent that no longer reacts.
    @Test func aNewAgentReactsOnlyAfterItsMaking() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 90) { () -> (making: Int, made: Int, widest: Double) in
            AvatarClock.seesCoveredWindows = true
            let host = NSHostingView(rootView: AvatarCreation(name: "iris", size: 120) {}
                .environment(\.glyphTeam, ["iris"]).frame(width: 300, height: 300).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 300, height: 300))
            defer { ViewHost.close(window) }
            ViewHost.turn(2)
            // during the making: no live portrait stands, and a press in the middle of the page makes nothing react, live
            // or still (the reader's note: the check saw only a live layer's pokes; a still holds no view of its own)
            let reactions = AvatarReaction.played, standing = Self.avatars(in: host).count
            Self.press(NSPoint(x: 150, y: 150), in: window)
            ViewHost.turn(0.5)
            let making = standing + Self.avatars(in: host).map(\.pokes).reduce(0, +) + AvatarReaction.played - reactions
            ViewHost.turn(14) { !Self.avatars(in: host).isEmpty }
            ViewHost.turn(0.5)
            guard let portrait = Self.avatars(in: host).first else { return (making, -1, 0) }
            portrait.resetWidest()
            Self.press(Self.body(of: portrait), in: window)
            ViewHost.turn(1)
            print("AVATAR-CLICK creation: during the making \(making), after it pokes \(portrait.pokes), widest \(portrait.widest)")
            return (making, portrait.pokes, portrait.widest)
        }
        #expect(seen.making == 0, "during the making a portrait stood, or a press made one react: \(seen.making)")
        #expect(seen.made == 1 && seen.widest > 1.15, "the made agent did not react: \(seen)")
        #expect(screen.stayedHis)
    }

    /// **A press on an agent's avatar in the sidebar still opens its chat, and only that avatar reacts; so does its
    /// avatar on the chat's header** (the owner's "The same click still opens its row"). The bugs: a poke that takes the
    /// row's click, or that pokes the avatar of another row.
    @Test func aPressOnASidebarAvatarOpensItsChatAndOnlyThatAvatarReacts() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (opened: Bool, sidebar: [String: Int], pill: Int) in
            AvatarClock.seesCoveredWindows = true
            let store = try AvatarMarkTests.store(destination: .agent("manager"))
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            let root = window.contentView!
            ViewHost.turn(10) { Self.avatars(in: root).filter { $0.side == GlyphSize.list }.count >= AvatarMarkTests.names.count }
            ViewHost.turn(1)
            let sidebar = Self.avatars(in: root).filter { $0.side == GlyphSize.list && $0.convert(NSPoint.zero, to: nil).x < 300 }
            guard let nova = sidebar.first(where: { $0.name == "nova" }) else { return (false, [:], -1) }
            Self.press(Self.body(of: nova), in: window)
            let opened = ViewHost.turn(10) { store.destination == .agent("nova") }
            // the header of nova's chat
            ViewHost.turn(10) { Self.avatars(in: root).contains { $0.name == "nova" && $0.side == GlyphSize.row } }
            ViewHost.turn(0.5)
            let pill = Self.avatars(in: root).first { $0.name == "nova" && $0.side == GlyphSize.row }
            if let pill { Self.press(Self.body(of: pill), in: window) }
            ViewHost.turn(0.5)
            let pokes = Dictionary(sidebar.map { ($0.name, $0.pokes) }, uniquingKeysWith: +)
            print("AVATAR-CLICK sidebar: opened nova's chat \(opened), pokes \(pokes), the header's \(pill?.pokes ?? -1)")
            return (opened, pokes, pill?.pokes ?? -1)
        }
        #expect(seen.opened, "the press on nova's avatar did not open its chat")
        #expect(seen.sidebar["nova"] == 1 && seen.sidebar.filter { $0.key != "nova" }.values.allSatisfy { $0 == 0 },
                "the sidebar's avatars poked: \(seen.sidebar)")
        #expect(seen.pill == 1, "nova's avatar on the chat's header did not react: \(seen.pill)")
        #expect(screen.stayedHis)
    }

    /// What a press reached: a button's action or a badge's link.
    @MainActor final class Reached { var presses = 0; var opened: [URL] = [] }

    /// The squares of the stills that a test's view shows, by their agent, in their window's space (`frame(in:
    /// .global)`), as the view reports them: a still holds no view of its own to find it by.
    @MainActor final class Squares { var frames: [String: CGRect] = [:] }

    /// How far a test's row moves down (`Shifted`): a scroll or a reflow just after a press.
    @MainActor @Observable final class Shift { var y: CGFloat = 0 }

    /// A test's row, moved down by its shift.
    struct Shifted<Content: View>: View {
        let shift: Shift
        @ViewBuilder let content: Content
        var body: some View { content.offset(y: shift.y) }
    }

    /// A press held for a moment, as a person's click: the mouse-down, the window's updates, then the mouse-up.
    @MainActor static func held(_ point: NSPoint, in window: NSWindow) {
        ViewHost.atOnce([ViewHost.click(point, in: window)[0]])
        ViewHost.turn(0.15)
        ViewHost.atOnce([ViewHost.click(point, in: window)[1]])
    }

    /// A point of a host's space, from its top left corner, in the host's window.
    @MainActor static func point(_ place: NSPoint, of host: NSView) -> NSPoint {
        host.convert(host.isFlipped ? place : NSPoint(x: place.x, y: host.bounds.height - place.y), to: nil)
    }

    /// The middle of a still's body at `square`, in its host's window.
    @MainActor static func middle(of name: String, in team: [String], at square: CGRect, of host: NSView) -> NSPoint {
        Self.point(AvatarReaction.middle(of: AvatarReaction.Target(look: AvatarTeams.look(of: name, in: team), size: square.width,
                                                                  state: .idle, square: square)), of: host)
    }

    struct Still: Sendable {
        let standing: Int, made: Int, played: Int, corner: Int, again: Int, pokes: Int, widest: Double, presses: Int,
            after: Int, waits: Bool, frames: Int, inner: Int, reduced: Int, late: Int, lateWhile: Bool, moved: Int,
            movedThen: Int
    }

    /// **A still avatar reacts to a press for a moment, as a live one does, and costs nothing at rest** (the owner, 29
    /// November 2026: "and I mean always"): a live avatar stands over its picture while its eyes widen, blink once and
    /// settle, then goes with the view that held it; the press still does what it did, also a press held as a person's
    /// click; a press beside its shape, a press while it reacts (also near its end) and any press under Reduce Motion
    /// change nothing. A still reads its square once for each press, so a still that comes under the point just after
    /// the press does not react to it, and the next press there makes it react. A still at rest holds no view of
    /// its own, and a press waits for it only for a moment (the validator's AV2-S1: a view over each still made a long
    /// list's scroll 20-70% slower); a still in a host that does not fill a window with a title bar reacts too. The
    /// bugs: a still that never reacts, a reaction that stays (and keeps a live avatar on the clock, or its view over
    /// the picture), a press that the reaction takes from the button, a reaction that starts again at each press, a
    /// view over each still at rest, a view made at a press for each still and not only for the one under it, a press
    /// that never ends (each still then reads its square at each frame of a scroll), a press near the reaction's end
    /// that plays it again when it ends, a still that reacts to a press that it moved under after the press, or a press
    /// put in another space than its window's frame from the top left (a still under a title bar then misses it).
    @Test func aPressOnAStillAvatarMakesItReactForAMomentAndItsButtonStillActs() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> Still in
            AvatarClock.seesCoveredWindows = true
            let names = ["iris", "leo"]
            @MainActor func row(_ reached: Reached, _ squares: Squares, _ shift: Shift) -> AnyView {
                AnyView(Shifted(shift: shift) { HStack(spacing: 24) {
                    ForEach(names, id: \.self) { name in
                        Button { reached.presses += 1 } label: {
                            AgentGlyph(name: name, size: 40)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                                    MainActor.assumeIsolated { squares.frames[name] = frame }
                                }
                        }.buttonStyle(.plain)
                    }
                } }
                .padding(20).environment(\.glyphTeam, names).environment(\.glyphPresence, ["iris": .online, "leo": .online])
                .preferredColorScheme(.dark))
            }
            let reached = Reached(), squares = Squares(), shift = Shift()
            let host = NSHostingView(rootView: row(reached, squares, shift))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 300, height: 120))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { squares.frames.count == 2 }
            ViewHost.turn(0.5)
            guard let square = squares.frames["iris"], Self.avatars(in: host).isEmpty
            else { return Still(standing: -1, made: -1, played: -1, corner: 0, again: 0, pokes: 0, widest: 0, presses: 0,
                                after: -1, waits: true, frames: 0, inner: -1, reduced: 0, late: 0, lateWhile: false,
                                moved: 0, movedThen: 0) }
            let middle = Self.middle(of: "iris", in: names, at: square, of: host)
            let standing = AvatarClock.shared.spots(in: window).count, views = AvatarStillPresses.shared.made
            let start = AvatarReaction.played
            Self.press(Self.point(NSPoint(x: square.minX + 1, y: square.minY + 1), of: host), in: window)  // its square's corner
            ViewHost.turn(0.3)
            let corner = AvatarReaction.played - start, presses = reached.presses
            let pressedAt = ProcessInfo.processInfo.systemUptime
            Self.held(middle, in: window)
            ViewHost.turn(0.3)
            let played = AvatarReaction.played - start
            Self.press(middle, in: window)                                           // while it reacts
            ViewHost.turn(0.4)
            let again = AvatarReaction.played - start - played, made = AvatarStillPresses.shared.made - views
            let live = Self.avatars(in: host)
            let pokes = live.map(\.pokes).reduce(0, +), widest = live.map(\.widest).max() ?? 0
            // a press near the reaction's end: its moment outlasts the reaction
            ViewHost.turn(max(0, AvatarReaction.seconds - 0.3 - (ProcessInfo.processInfo.systemUptime - pressedAt)))
            let lateWhile = !Self.avatars(in: host).isEmpty
            Self.press(middle, in: window)
            ViewHost.turn(AvatarClock.pressWaits + 0.2)
            let late = AvatarReaction.played - start - played - again
            ViewHost.turn(AvatarReaction.seconds + 1) { Self.avatars(in: host).isEmpty && AvatarClock.shared.spots(in: window).isEmpty }
            let after = Self.avatars(in: host).count + AvatarClock.shared.spots(in: window).count, pressed = reached.presses - presses
            let waits = AvatarStillPresses.shared.press != nil
            let frames = AvatarClock.shared.frames
            ViewHost.turn(2)
            let rested = AvatarClock.shared.frames - frames
            // a press under the stills, then the row moves down under its point at once (a scroll or a reflow just
            // after a click): iris read its square at the press and does not react; the next press there makes it react
            let below = NSPoint(x: middle.x, y: middle.y - 45), movedStart = AvatarReaction.played
            Self.press(below, in: window)
            ViewHost.turn(0.1)
            shift.y = 45
            ViewHost.turn(0.2)
            let moved = AvatarReaction.played - movedStart
            Self.press(below, in: window)
            ViewHost.turn(0.3)
            let movedThen = AvatarReaction.played - movedStart - moved
            ViewHost.turn(AvatarReaction.seconds + 1) { Self.avatars(in: host).isEmpty && AvatarClock.shared.spots(in: window).isEmpty }
            // the same row in a host 40 points in from the corner of a plain view, in a window with a title bar: the
            // window's frame starts above that view
            let innerSquares = Squares()
            let inner = NSHostingView(rootView: row(Reached(), innerSquares, Shift()))
            inner.sizingOptions = []
            inner.frame = NSRect(x: 40, y: 20, width: 300, height: 120)
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 160))
            box.addSubview(inner)
            let boxed = ViewHost.window(showing: box, size: NSSize(width: 380, height: 160))
            defer { ViewHost.close(boxed) }
            boxed.styleMask.insert(.titled)
            boxed.setContentSize(NSSize(width: 380, height: 160))
            ViewHost.turn(10) { innerSquares.frames.count == 2 }
            ViewHost.turn(0.5)
            let before = AvatarReaction.played
            Self.press(Self.middle(of: "iris", in: names, at: square, of: inner), in: boxed)
            ViewHost.turn(0.5)
            let inside = AvatarReaction.played - before
            let bar = boxed.frame.height - box.frame.height, innerSquare = innerSquares.frames["iris"] ?? .null
            // under Reduce Motion (the avatars that stay still)
            let stillSquares = Squares()
            let still = NSHostingView(rootView: row(reached, stillSquares, Shift()).environment(\.avatarsStill, true))
            still.sizingOptions = []
            let other = ViewHost.window(showing: still, size: NSSize(width: 300, height: 120))
            defer { ViewHost.close(other) }
            ViewHost.turn(10) { stillSquares.frames.count == 2 }
            let reducedStart = AvatarReaction.played
            if let square = stillSquares.frames["iris"] { Self.press(Self.middle(of: "iris", in: names, at: square, of: still), in: other) }
            ViewHost.turn(0.5)
            print("AVATAR-CLICK still: standing \(standing), made \(made), played \(played), corner \(corner), again \(again), pokes \(pokes), "
                  + "widest \(widest), presses \(pressed), after \(after), waits \(waits), in a host inside \(inside) "
                  + "(its square \(innerSquare), a title bar of \(bar)), late \(late) (in the reaction \(lateWhile)), "
                  + "moved under \(moved), then \(movedThen)")
            return Still(standing: standing, made: made, played: played, corner: corner, again: again, pokes: pokes, widest: widest,
                         presses: pressed, after: after, waits: waits, frames: rested, inner: inside,
                         reduced: AvatarReaction.played - reducedStart + Self.avatars(in: still).count, late: late,
                         lateWhile: lateWhile, moved: moved, movedThen: movedThen)
        }
        #expect(seen.standing == 0, "the stills at rest held \(seen.standing) views of their own")
        // the press beside its shape and the press on it: one view each, and none while it reacts
        #expect(seen.made == 2, "three presses on one still of two made \(seen.made) views, not 2")
        #expect(seen.corner == 0, "a press in the corner of the still's square, outside its shape, made it react")
        #expect(seen.played == 1 && seen.pokes == 1 && seen.widest > 1.15, "the still did not react to the press: \(seen)")
        #expect(seen.again == 0, "a press while the still reacted started its reaction again")
        #expect(seen.lateWhile && seen.late == 0,
                "a press near the reaction's end played it again (\(seen.late)), or came after it (\(!seen.lateWhile))")
        #expect(seen.presses == 3, "the presses on the still did not reach its button: \(seen.presses) of 3")
        #expect(seen.moved == 0, "a still that moved under a press's point after the press reacted to it")
        #expect(seen.movedThen == 1, "the next press on the still that moved did not make it react: \(seen.movedThen)")
        #expect(seen.after == 0, "the live avatar or its view stayed over the picture after the reaction")
        #expect(!seen.waits, "the press still waited for the stills after its moment")
        #expect(seen.frames == 0, "the still after its reaction drew \(seen.frames) frames in 2 s at rest")
        #expect(seen.inner == 1, "the still of a host inside its window did not react: \(seen.inner)")
        #expect(seen.reduced == 0, "under Reduce Motion a press made the still react")
        #expect(screen.stayedHis)
    }

    /// **An agent's avatar in a badge of a card's or a chat's words reacts to a press, and the badge still opens the
    /// agent** (the owner's "and I mean always"). The bugs: a badge whose avatar never reacts, or a reaction that takes
    /// the badge's press.
    @Test func aPressOnABadgesAvatarMakesItReactAndTheBadgeStillOpens() async throws {
        let names = ["iris", "leo", "mia"]
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> [(played: Int, live: Int, opened: Int)] in
            AvatarClock.seesCoveredWindows = true
            let agents = names.map { (name: $0, role: Optional("Web Lead")) }
            let text = "Leo read the long list."
            return [true, false].map { chat in
                let reached = Reached()
                let words = Group {
                    if chat {
                        MessageText(text: text, chat: true, chatNames: ChatNames(agents: agents))
                    } else {
                        MessageText(text: text, chat: true, card: true, names: CardNames(agents: agents))
                    }
                }
                let host = NSHostingView(rootView: words.frame(width: 600, alignment: .topLeading).padding(24)
                    .environment(\.glyphTeam, names).environment(\.glyphPresence, ["iris": .online, "leo": .online, "mia": .online])
                    // a chat's words can be selected, as in the app: its badges then have their presses over the words
                    .environment(\.messageWordsSelectable, chat)
                    .environment(\.openURL, OpenURLAction { url in
                        MainActor.assumeIsolated { reached.opened.append(url) }
                        return .handled
                    })
                    .preferredColorScheme(.dark).frame(width: 700, height: 200, alignment: .topLeading).background(FleetStyle.canvas))
                host.sizingOptions = []
                let window = ViewHost.window(showing: host, size: NSSize(width: 700, height: 200))
                defer { ViewHost.close(window) }
                ViewHost.turn(10) { AvatarClock.shared.spots(in: window).contains { !$0.middles.isEmpty } }
                ViewHost.turn(0.5)
                let start = AvatarReaction.played
                guard let middle = AvatarClock.shared.spots(in: window).flatMap(\.middles).first else { return (-1, 0, 0) }
                Self.press(middle, in: window)
                ViewHost.turn(0.4)
                let live = Self.avatars(in: host).filter { $0.pokes == 1 }.count
                print("AVATAR-CLICK \(chat ? "chat" : "card") badge: played \(AvatarReaction.played - start), live \(live), opened \(reached.opened)")
                return (AvatarReaction.played - start, live, reached.opened.count)
            }
        }
        for (route, one) in zip(["chat", "card"], seen) {
            #expect(one.played == 1 && one.live == 1, "the \(route)'s badge's avatar did not react: \(one)")
            #expect(one.opened == 1, "the press on the \(route)'s badge did not open the agent: \(one)")
        }
        #expect(screen.stayedHis)
    }

    /// One live avatar of 64 points alone in a window, as the clock moves it.
    @MainActor static func alone(_ look: AvatarLook) -> (view: AvatarLayerView, window: NSWindow, host: NSView) {
        let side = 64 * (1 + 2 * AvatarLayerView.margin)
        let view = AvatarLayerView(frame: NSRect(x: 40, y: 40, width: side, height: side))
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 240))
        host.addSubview(view)
        let window = ViewHost.window(showing: host, size: NSSize(width: 240, height: 240))
        view.show(name: "nova", look: look, size: 64, state: .idle, hovers: 0, noticed: false, jumps: 0, reduceMotion: false,
                  followsPointer: false)
        return (view, window, host)
    }

    /// **A plan that a new state cuts shows the eyes of now at once, and a press while the eyes still react cuts
    /// nothing** (the reader's M1 of set 1): the eye layers kept the plan's end until the next frame, so a second poke
    /// flickered the wide eyes, and a pointer that came onto a row during a blink jumped the eyes. The bugs: a cut that
    /// does not show the eyes of now, or a refused poke that cuts the plan.
    @Test func aCutPlanShowsTheEyesOfNowAndARefusedPokeCutsNothing() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (cut: Int, now: Bool, refused: Int, pokes: Int) in
            AvatarClock.seesCoveredWindows = true
            let (view, window, _) = Self.alone(AvatarLook(index: 3))
            defer { ViewHost.close(window) }
            // an event that Core Animation plays (a blink or a glance), cut by the pointer that comes onto its row
            ViewHost.turn(10) { view.planning }
            let cuts = view.cuts
            view.show(name: "nova", look: AvatarLook(index: 3), size: 64, state: .idle, hovers: 0, noticed: true, jumps: 0,
                      reduceMotion: false, followsPointer: false)
            let cut = view.cuts - cuts, now = view.eyesMatchNow
            // a poke, its reaction planned, and a second press while its eyes still react
            ViewHost.turn(2)
            Self.press(Self.body(of: view), in: window)
            ViewHost.turn(1) { view.planning }
            let before = view.cuts
            Self.press(Self.body(of: view), in: window)
            ViewHost.turn(0.1)
            print("AVATAR-CLICK cut: \(cut), eyes of now \(now), refused press cut \(view.cuts - before), pokes \(view.pokes)")
            return (cut, now, view.cuts - before, view.pokes)
        }
        #expect(seen.cut == 1 && seen.now, "a cut plan left the eyes at the plan's end: \(seen)")
        #expect(seen.refused == 0 && seen.pokes == 1, "a press while the eyes reacted cut their plan: \(seen)")
        #expect(screen.stayedHis)
    }

    /// A view that takes a press, over a portrait: the toolbar over a row that scrolled under it.
    final class Cover: NSView {}

    /// **A view over the portrait, or a sheet over its window, takes the press: the portrait does not react** (the
    /// reader's S5 of set 1); nor does a still avatar under such a view, which has no view of its own until the press.
    /// The bugs: a press on the toolbar's button that pokes the row's portrait or makes the row's still react under it,
    /// or a portrait that reacts behind the sheet that blocks its window.
    @Test func aViewOverThePortraitOrASheetTakesThePress() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (covered: Int, sheet: Int, open: Int, still: [Int]) in
            AvatarClock.seesCoveredWindows = true
            let (view, window, host) = Self.alone(AvatarLook(index: 5))
            defer { ViewHost.close(window) }
            ViewHost.turn(1)
            let cover = Cover(frame: view.frame)
            host.addSubview(cover)
            Self.press(Self.body(of: view), in: window)
            ViewHost.turn(0.3)
            let covered = view.pokes
            cover.removeFromSuperview()
            let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80), styleMask: [.titled], backing: .buffered,
                                 defer: false)
            window.beginSheet(sheet)
            ViewHost.turn(0.3)
            Self.press(Self.body(of: view), in: window)
            ViewHost.turn(0.3)
            let behind = view.pokes
            window.endSheet(sheet)
            ViewHost.turn(0.3)
            Self.press(Self.body(of: view), in: window)
            ViewHost.turn(0.3)
            // a still in its host, and a view that takes the press in front of the host; then the same with no view
            let squares = Squares()
            let stillHost = NSHostingView(rootView: AgentGlyph(name: "iris", size: 40)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { squares.frames["iris"] = $0 }
                .padding(20).environment(\.glyphTeam, ["iris"]).environment(\.glyphPresence, ["iris": .online])
                .preferredColorScheme(.dark))
            stillHost.sizingOptions = []
            stillHost.frame = NSRect(x: 0, y: 0, width: 80, height: 80)
            let box = NSView(frame: stillHost.frame), front = Cover(frame: stillHost.frame)
            box.addSubview(stillHost)
            box.addSubview(front)
            let stills = ViewHost.window(showing: box, size: NSSize(width: 80, height: 80))
            defer { ViewHost.close(stills) }
            ViewHost.turn(10) { squares.frames["iris"] != nil }
            ViewHost.turn(0.3)
            var still: [Int] = []
            if let square = squares.frames["iris"] {
                for covered in [true, false] {
                    if !covered { front.removeFromSuperview() }
                    let start = AvatarReaction.played
                    Self.press(Self.middle(of: "iris", in: ["iris"], at: square, of: stillHost), in: stills)
                    ViewHost.turn(0.5)
                    still.append(AvatarReaction.played - start)
                }
            }
            print("AVATAR-CLICK covered \(covered), behind a sheet \(behind), open \(view.pokes), still covered and open \(still)")
            return (covered, behind, view.pokes, still)
        }
        #expect(seen.covered == 0, "a press on the view over the portrait poked it")
        #expect(seen.sheet == 0, "a press behind a sheet poked the portrait")
        #expect(seen.open == 1, "with nothing over it the portrait did not react: \(seen)")
        #expect(seen.still == [0, 1], "the still under a view that takes the press, then with none, reacted: \(seen.still)")
        #expect(screen.stayedHis)
    }
}
