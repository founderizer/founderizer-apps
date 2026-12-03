import AppKit
import FleetMark
import SwiftUI
import Testing
@testable import Founderizer

/// **The avatars of the onboarding "Signal"** (the owner's yes of 29 November 2026; Setup draws its screens with these
/// views): the welcome's grid of forty with forty expressions and no agent's face changed, each view drawing, Reduce
/// Motion, the grid's cost at rest, and the making of an agent that ends once, at its time.
@Suite(.serialized, .timeLimit(.minutes(10))) struct AvatarOnboardingTests {
    /// The welcome's composition (`round11.js`): avatars 0 to 39.
    static let welcome = (0..<40).map(String.init)

    /// The bug: a grid whose places from 25 repeat the agents' 24 expressions, or an agent's avatar that takes one of the
    /// grid's 16, so that an agent's face changes in the sidebar.
    @MainActor @Test func theGridsFortyFacesHaveFortyExpressionsAndNoAgentTakesOneOfTheGrids() {
        let members = AvatarGrid.members(seeds: Self.welcome, palette: .agents)
        let personalities = members.map { $0.options.personality ?? $0.look.personality }
        #expect(Set(personalities.map(\.name)).count == 40, "the welcome has \(Set(personalities.map(\.name)).count) expressions")
        let grid = Set(AvatarPersonality.grid.map(\.name))
        // a grid of agents' names: each keeps its own avatar and personality
        let agents = (1...40).map { "agent-\($0)" }, team = AvatarLook.team(agents)
        let named = AvatarGrid.members(seeds: agents, palette: .agents)
        #expect(named.allSatisfy { $0.options.personality == nil && $0.look == team[$0.seed] },
                "a grid of agents' names gave an agent a face that is not its own")
        #expect((0..<AvatarLook.count).allSatisfy { !grid.contains(AvatarLook(index: $0).personality.name) })
        let sixty = AvatarLook.team((1...60).map { "agent-\($0)" })
        #expect(sixty.values.allSatisfy { !grid.contains($0.personality.name) })
    }

    @MainActor static func avatars(in view: NSView) -> [AvatarLayerView] { AvatarMarkTests.avatars(in: view) }

    /// Each view draws: the grid its forty, the single view its one at its size, the creation its making. The bug: a
    /// view that draws nothing, or the glyph.
    @Test func eachViewDrawsItsAvatars() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (grid: Int, single: [CGFloat], making: Bool) in
            AvatarClock.seesCoveredWindows = true
            let host = NSHostingView(rootView: VStack(spacing: 20) {
                AvatarGrid(seeds: Self.welcome, columns: 10, size: 40)
                HStack {
                    AvatarView(name: "juno", size: 96, eyesFollowPointer: true)
                    AvatarCreation(name: "iris", size: 96) {}
                }
            }.environment(\.glyphTeam, ["juno", "iris"]).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 900, height: 500))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { Self.avatars(in: host).count >= 41 }
            var making = false, queue: [NSView] = [host]
            while !queue.isEmpty { let next = queue.removeFirst(); making = making || next is GlyphMakingView; queue += next.subviews }
            let avatars = Self.avatars(in: host)
            // the grid's avatars are named by their seeds
            return (avatars.filter { Int($0.name) != nil }.count, avatars.filter { $0.name == "juno" }.map(\.side), making)
        }
        #expect(seen.grid == 40, "the grid drew \(seen.grid) avatars")
        #expect(seen.single == [96], "the single view drew \(seen.single)")
        #expect(seen.making, "the creation draws the making")
        #expect(screen.stayedHis)
    }

    /// **At rest the grid costs nothing between its events** (Setup's ask: forty live at rest stay cheap): its blinks,
    /// looks and habits play on Core Animation, so the clock draws no frame for them; under Reduce Motion the eyes stay
    /// in the middle while the pointer moves. The bugs: a clock that draws every avatar at each frame, or eyes that
    /// Reduce Motion lets follow the pointer.
    @Test func theGridAtRestDrawsNoFrameAndReduceMotionKeepsTheEyesCentred() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> (draws: Int, planned: Int, off: [Double], followed: Int) in
            AvatarClock.seesCoveredWindows = true
            defer { AvatarClock.pointerForTests = nil }
            let host = NSHostingView(rootView: AvatarGrid(seeds: Self.welcome, columns: 10, size: 40)
                .padding(20).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 700, height: 280))
            ViewHost.turn(10) { Self.avatars(in: host).count == 40 }
            ViewHost.turn(3)
            let draws = AvatarClock.shared.draws, planned = AvatarLayerView.planned
            ViewHost.turn(6)
            let atRest = (AvatarClock.shared.draws - draws, AvatarLayerView.planned - planned)
            ViewHost.close(window)
            // the same grid under Reduce Motion, with the pointer going over it
            let still = NSHostingView(rootView: AvatarGrid(seeds: Self.welcome, columns: 10, size: 40)
                .padding(20).environment(\.avatarsStill, true).preferredColorScheme(.dark))
            still.sizingOptions = []
            let other = ViewHost.window(showing: still, size: NSSize(width: 700, height: 280))
            defer { ViewHost.close(other) }
            ViewHost.turn(10) { Self.avatars(in: still).count == 40 }
            let frame = other.frame, before = AvatarClock.shared.draws
            for step in 0..<60 {
                AvatarClock.pointerForTests = NSPoint(x: frame.minX + 20 + Double(step) * 10, y: frame.minY + 60 + Double(step % 7) * 20)
                ViewHost.turn(1.0 / 30)
            }
            let off = Self.avatars(in: still).map { $0.eyesOffCentre }
            return (atRest.0, atRest.1, off, AvatarClock.shared.draws - before)
        }
        // six seconds of forty faces: their events are planned, and the clock draws next to no avatar frame by frame
        #expect(seen.planned > 20, "the grid's events were not handed to Core Animation: \(seen.planned)")
        #expect(seen.draws < 40, "the grid at rest drew \(seen.draws) avatars frame by frame in 6 s")
        #expect(seen.off.allSatisfy { $0 < 0.05 }, "under Reduce Motion an eye left the middle: \(seen.off.max() ?? 0) pt")
        #expect(seen.followed == 0, "under Reduce Motion the pointer's moves drew \(seen.followed) avatars frame by frame")
        #expect(screen.stayedHis)
    }

    /// **The making ends once, at about 12 s; under Reduce Motion at once, and again at once for the next name.** The
    /// bugs: an end that never comes, comes twice, or keeps the next step of Add agent waiting under Reduce Motion.
    @Test func theCreationEndsOnceAtItsTime() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> (moving: [Double], still: [Double]) in
            AvatarClock.seesCoveredWindows = true
            final class Ends { var times: [Double] = [] }
            var results: [[Double]] = []
            for still in [false, true] {
                let ends = Ends(), began = CACurrentMediaTime()
                let creation = { (name: String) in
                    AvatarCreation(name: name, size: 96) { ends.times.append(CACurrentMediaTime() - began) }
                        .environment(\.avatarsStill, still).environment(\.glyphTeam, ["iris", "leo"]).preferredColorScheme(.dark)
                }
                let host = NSHostingView(rootView: creation("iris"))
                host.sizingOptions = []
                let window = ViewHost.window(showing: host, size: NSSize(width: 300, height: 300))
                ViewHost.turn(still ? 2 : 14)
                if still {
                    // the next agent's making, in the same view (the reader's S9)
                    host.rootView = creation("leo")
                    ViewHost.turn(1)
                }
                ViewHost.close(window)
                results.append(ends.times)
            }
            return (results[0], results[1])
        }
        #expect(seen.moving.count == 1 && (11.5...13.5).contains(seen.moving.first ?? 0), "the making ended at \(seen.moving)")
        #expect(seen.still.count == 2 && (seen.still.first ?? 9) < 1, "under Reduce Motion the two makings ended at \(seen.still)")
        #expect(screen.stayedHis)
    }

    /// **A making that began earlier goes on from its frame** (Setup's "Adding" page, which shows again during it): a
    /// view that shows 5 s into the making draws its frame of 5 s, not its first; one that shows after its end shows the
    /// made agent at once and ends once, with no frame of its making first. The bugs: a making that starts again each
    /// time its page shows, or a made agent that makes itself again, also for a moment only (its making's glyph shows,
    /// and its clock moves, until the making's wait of 0 s ends on the next turn).
    @Test func aMakingThatBeganEarlierGoesOnFromItsFrame() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (at: Double, made: Int, ends: Int, moved: Double) in
            AvatarClock.seesCoveredWindows = true
            final class Ends { var count = 0 }
            let ends = Ends()
            let host = NSHostingView(rootView: AvatarCreation(name: "iris", size: 96, startedAt: Date().addingTimeInterval(-5)) {}
                .environment(\.glyphTeam, ["iris", "leo"]).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 300, height: 300))
            ViewHost.turn(0.5)
            let at = CACurrentMediaTime() - GlyphMakingClock.start("iris")
            ViewHost.close(window)
            let made = NSHostingView(rootView: AvatarCreation(name: "leo", size: 96, startedAt: Date().addingTimeInterval(-20)) {
                ends.count += 1
            }.environment(\.glyphTeam, ["iris", "leo"]).preferredColorScheme(.dark))
            made.sizingOptions = []
            // how far leo's making had gone before its view showed: a glyph of its making that shows moves it
            // (`GlyphMakingClock.resume` and `shows`), and the made agent leaves it where it stood
            let before = CACurrentMediaTime() - GlyphMakingClock.start("leo")
            let other = ViewHost.window(showing: made, size: NSSize(width: 300, height: 300))
            ViewHost.turn(1)
            let portraits = AvatarMarkTests.avatars(in: made).count
            ViewHost.close(other)
            let moved = abs(CACurrentMediaTime() - GlyphMakingClock.start("leo") - before)
            return (at, portraits, ends.count, moved)
        }
        #expect((5.2...6.5).contains(seen.at), "a view that showed 5 s into the making drew its frame of \(seen.at) s")
        #expect(seen.made == 1 && seen.ends == 1, "a making past its end did not show the made agent at once: \(seen)")
        #expect(seen.moved < 0.5, "a making past its end showed its making first: its clock moved \(seen.moved) s")
        #expect(screen.stayedHis)
    }
}
