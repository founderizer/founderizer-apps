import AppKit
import FleetCore
import FleetMark
import SwiftUI
import Testing
@testable import Founderizer

/// **The agents' avatars in the Mac app** (the owner's "Yes, use these" of 28 November 2026): each place of an agent's
/// mark draws its avatar, the sidebar's row keeps its size, Reduce Motion stops the motion, and a new state of another
/// agent paints no avatar again. Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct AvatarMarkTests {
    static let now = Double(Int(Date().timeIntervalSince1970))
    static let names = ["manager", "nova", "iris", "juno", "atlas", "remy"]

    /// A fleet of six: nova works on a task from the manager, iris is at its usage limit, juno does not answer, atlas is
    /// in setup, remy and the manager are online.
    @MainActor static func store(destination: Destination) throws -> FleetStore {
        let agents: [[String: Any]] = names.map { name in
            var agent: [String: Any] = ["name": name, "role": name == "manager" ? "manager" : "worker", "runtime": "claude",
                                        "can": [], "placed": true, "last_seen": name == "juno" ? now - 3600 : now]
            if name == "iris" { agent["limit"] = ["since": now - 60, "until": now + 3600, "reset_known": true] }
            if name == "atlas" { agent["active"] = false }
            return agent
        }
        let task: [String: Any] = ["id": 1, "title": "Check the pricing page", "details": "", "done_when": "Checked",
                                   "needs": "none", "goal": "", "owner": "nova", "requester": "manager", "state": "working",
                                   "created": now - 600, "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0,
                                   "started": now - 500, "last_activity": now - 5, "works": true]
        let state = try HubState.decode(JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "avatars-\(UUID().uuidString)", "time": now, "agents": agents, "tasks": [task],
            "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [], "reports": [],
            "ui_features": [String]()] as [String: Any]))
        let store = ViewHost.store(state)
        store.destination = destination
        return store
    }

    /// Every live avatar under a view.
    @MainActor static func avatars(in view: NSView) -> [AvatarLayerView] {
        var found: [AvatarLayerView] = [], queue = [view]
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let avatar = next as? AvatarLayerView { found.append(avatar) }
            queue += next.subviews
        }
        return found
    }

    struct Place: Sendable, CustomStringConvertible {
        let name: String, side: CGFloat
        var description: String { "\(name) \(side)" }
    }

    /// The bug that this catches: a place that still draws the agent's old glyph (a call that keeps the glyph's own
    /// figure, a size that falls through to it), or a live place that draws a still picture, so his sidebar, his chat's
    /// header, the task card of an agent at work or its page wear two faces for one agent.
    @Test func everyPlaceOfAnAgentsMarkDrawsItsAvatar() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (chat: [Place], board: [Place], table: [String], page: [Place]) in
            AvatarClock.seesCoveredWindows = true
            let store = try Self.store(destination: .agent("nova"))
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            @MainActor func live() -> [Place] {
                Self.avatars(in: window.contentView!).map { Place(name: $0.name, side: $0.side) }
            }
            // the sidebar's rows, the pill over nova's chat and its status panel
            ViewHost.turn(10) { live().contains { $0.name == "nova" && $0.side == GlyphSize.row } }
            let chat = live()
            // the Tasks board: nova's card in Working, its mark at work (live), or at rest while the reading is old
            let nova = AvatarTeams.look(of: "nova", in: Self.names)
            let paintedBefore = AvatarStills.painted(nova, size: GlyphSize.inline)
            store.destination = .activity
            ViewHost.turn(10) {
                live().contains { $0.name == "nova" && $0.side == GlyphSize.inline }
                    || (!paintedBefore && AvatarStills.painted(nova, size: GlyphSize.inline))
            }
            var board = live()
            if !paintedBefore && AvatarStills.painted(nova, size: GlyphSize.inline) {
                board.append(Place(name: "nova", side: GlyphSize.inline))
            }
            // the Agents table: its rows draw each avatar at rest
            store.destination = .agents
            ViewHost.turn(10) { Self.names.allSatisfy { AvatarStills.painted(AvatarTeams.look(of: $0, in: Self.names), size: GlyphSize.row) } }
            let table = Self.names.filter { AvatarStills.painted(AvatarTeams.look(of: $0, in: Self.names), size: GlyphSize.row) }
            // the agent's own page: its head, beside its name
            store.destination = .agentDetail("nova", .settings)
            ViewHost.turn(10) { live().contains { $0.name == "nova" && $0.side == GlyphSize.row } }
            return (chat, board, table, live())
        }
        for name in Self.names {
            #expect(seen.chat.contains { $0.name == name && $0.side == GlyphSize.list }, "the sidebar's row of \(name): \(seen.chat)")
        }
        #expect(seen.chat.contains { $0.name == "nova" && $0.side == GlyphSize.row }, "the pill over nova's chat: \(seen.chat)")
        #expect(seen.chat.filter { $0.name == "nova" && $0.side == GlyphSize.list }.count >= 2,
                "nova's status panel beside its chat: \(seen.chat)")
        #expect(seen.board.contains { $0.name == "nova" && $0.side == GlyphSize.inline },
                "the card of nova's job in Working: \(seen.board)")
        #expect(seen.table == Self.names, "the Agents table's rows drew the avatars of \(seen.table)")
        #expect(seen.page.contains { $0.name == "nova" && $0.side == GlyphSize.row }, "the head of nova's page: \(seen.page)")
        #expect(screen.stayedHis)
    }

    /// **The sidebar stays as today** (his words of 27 November 2026): the live avatar's room for its motion does not
    /// make the row taller or wider, and the avatar stands in the 28 points of the glyph's column. The bug: the margin
    /// of the avatar's layers taken into the row's layout, so every row grows and the list moves.
    @Test func theSidebarsRowKeepsItsSize() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (with: NSSize, without: NSSize, middle: NSPoint?, side: CGFloat?) in
            AvatarClock.seesCoveredWindows = true
            @MainActor func row(_ mark: AnyView) -> NSView {
                NSHostingView(rootView: AnyView(ChatRow(agent: "nova", preview: "Yes. The release note is in progress.",
                                                        selected: false, emphasized: false, time: "20:01", action: {}) {
                    mark
                } trailing: { EmptyView() }.frame(width: 300).environment(\.glyphTeam, Self.names).preferredColorScheme(.dark)))
            }
            let with = row(AnyView(AgentAvatar(name: "nova", presence: .online, size: GlyphSize.list, surface: FleetStyle.rail)))
            let without = row(AnyView(Color.clear.frame(width: GlyphSize.list, height: GlyphSize.list)))
            let window = ViewHost.window(showing: with, size: NSSize(width: 300, height: 50))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { !Self.avatars(in: with).isEmpty }
            let avatar = Self.avatars(in: with).first
            let middle = avatar.map { $0.convert(NSPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: with) }
            return (with.fittingSize, without.fittingSize, middle, avatar?.side)
        }
        #expect(seen.with == seen.without, "the row with the avatar is \(seen.with), without it \(seen.without)")
        #expect(seen.with.height == 50)
        #expect(seen.side == GlyphSize.list)
        let middle = try #require(seen.middle, "the row draws a live avatar")
        // the glyph's column: 10 points of padding, then 28 points; the row is 50 high
        #expect(abs(middle.x - 24) < 0.5 && abs(middle.y - 25) < 0.5, "the avatar stands at \(middle), not in its column")
        #expect(screen.stayedHis)
    }

    /// **With Reduce Motion an avatar at work does not move; it only blinks** (point 9 of the brief). The bug: a work
    /// motion that the layers play whatever Reduce Motion says, or a body that bends under it.
    @Test func reduceMotionStopsTheMotion() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (still: [AvatarPose.Motion], paints: Int, moving: [AvatarPose.Motion], bent: Int) in
            AvatarClock.seesCoveredWindows = true
            // a lively one, which bobs at work
            let look = AvatarLook(index: (0..<24).first { AvatarLook(index: $0).personality.habit.workMotion == .bob }!)
            let view = AvatarLayerView(frame: NSRect(x: 0, y: 0, width: 36.4, height: 36.4))
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
            host.addSubview(view)
            let window = ViewHost.window(showing: host, size: NSSize(width: 120, height: 120))
            defer { ViewHost.close(window) }
            view.show(name: "nova", look: look, size: 28, state: .thinking, hovers: 0, noticed: false, jumps: 0, reduceMotion: true)
            ViewHost.turn(0.3)
            let before = AvatarPainter.paints.count
            var still: [AvatarPose.Motion] = []
            for _ in 0..<20 { ViewHost.turn(0.1); still.append(view.motionShown) }
            let paints = AvatarPainter.paints.count - before
            // no hover: a hover's wobble paints the body, the work motion does not
            view.show(name: "nova", look: look, size: 28, state: .thinking, hovers: 0, noticed: false, jumps: 0, reduceMotion: false)
            let moved = AvatarPainter.paints.count
            var moving: [AvatarPose.Motion] = []
            for _ in 0..<20 { ViewHost.turn(0.1); moving.append(view.motionShown) }
            return (still, paints, moving, AvatarPainter.paints.count - moved)
        }
        #expect(seen.still.allSatisfy { $0 == .rest }, "the avatar moved under Reduce Motion: \(seen.still)")
        #expect(seen.paints == 0, "its body was painted again \(seen.paints) times under Reduce Motion: it bent")
        #expect(seen.moving.contains { $0.lift < -0.5 }, "without Reduce Motion it bobs at work: \(seen.moving)")
        #expect(seen.bent == 0, "its work motion was painted \(seen.bent) times: it is Core Animation's (AV1-M1)")
        #expect(screen.stayedHis)
    }

    /// **Avatars at work draw no frame: their work motion is Core Animation's** (the validator's AV1-M1, 29 November
    /// 2026: frame by frame each cost about 2% of a core, all day). Eight agents at work, half thinking and half reading,
    /// with the pointer moving over their window (their eyes do not follow it at work). The bugs: a work motion drawn
    /// frame by frame again, eyes at work that are drawn instead of planned, or a moving pointer that draws every avatar
    /// of its window or keeps the clock running for frames that draw nothing.
    @Test func avatarsAtWorkDrawNoFrameTheirMotionIsCoreAnimations() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (draws: Int, cycles: Int, moved: Bool, frames: Int) in
            AvatarClock.seesCoveredWindows = true
            let names = (0..<8).map { "agent-\($0)" }, cycles = AvatarLayerView.cycles
            let host = NSHostingView(rootView: HStack(spacing: 12) {
                ForEach(names, id: \.self) { AgentAvatar(name: $0, presence: .working, size: GlyphSize.list, moves: true) }
            }.padding(20).environment(\.glyphTeam, names).environment(\.glyphThinks, Set(names.prefix(4)))
                .preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 420, height: 80))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { Self.avatars(in: host).count == names.count }
            ViewHost.turn(2)
            let draws = AvatarClock.shared.draws, frames = AvatarClock.shared.frames, frame = window.frame
            var moved = false
            for step in 0..<60 {
                AvatarClock.pointerForTests = NSPoint(x: frame.minX + 20 + Double(step) * 6, y: frame.midY)
                ViewHost.turn(1.0 / 15)
                moved = moved || Self.avatars(in: host).contains { $0.motionShown != .rest }
            }
            AvatarClock.pointerForTests = nil
            return (AvatarClock.shared.draws - draws, AvatarLayerView.cycles - cycles, moved, AvatarClock.shared.frames - frames)
        }
        #expect(seen.cycles >= 8, "the work motion was handed to Core Animation \(seen.cycles) times for 8 avatars")
        #expect(seen.moved, "no avatar at work moved")
        #expect(seen.draws < 16, "8 avatars at work drew \(seen.draws) frames one by one in 4 s")
        // the pointer wakes no clock where no eye looks at it (the validator's note of e6e8ff400): only the plans' ends
        #expect(seen.frames < 30, "the pointer over avatars at work ran the clock for \(seen.frames) frames in 4 s")
        #expect(screen.stayedHis)
    }

    /// **A work cycle follows its avatar's look, and rests with its window** (the reader's M2 and S11 of e6e8ff400): a
    /// row that shows another working agent at the same size, or a kept avatar that replaces the rule's, plays the new
    /// look's motion ("Each its own"), and a window that does not show runs no repeating animation, which comes back
    /// when it shows. The bugs: an agent that breathes where its table says sway, or a cycle that the render server runs
    /// for a hidden window.
    @Test func aWorkCycleFollowsItsLookAndRestsWithItsWindow() async throws {
        let first = AvatarLook(index: (0..<24).first { AvatarLook(index: $0).personality.habit.workMotion == .bob }!)
        let second = AvatarLook(index: (0..<24).first { AvatarLook(index: $0).personality.habit.workMotion == .sway }!)
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (first: Bool, second: Bool, hidden: Bool, back: Bool) in
            AvatarClock.seesCoveredWindows = true
            let view = AvatarLayerView(frame: NSRect(x: 0, y: 0, width: 36.4, height: 36.4))
            let host = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 120))
            host.addSubview(view)
            let window = ViewHost.window(showing: host, size: NSSize(width: 120, height: 120))
            defer { ViewHost.close(window) }
            view.show(name: "nova", look: first, size: 28, state: .thinking, hovers: 0, noticed: false, jumps: 0, reduceMotion: false)
            ViewHost.turn(0.3)
            let playsFirst = view.workPlays && view.workLook == first
            view.show(name: "nova", look: second, size: 28, state: .thinking, hovers: 0, noticed: false, jumps: 0, reduceMotion: false)
            ViewHost.turn(0.3)
            let playsSecond = view.workPlays && view.workLook == second
            window.orderOut(nil)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            ViewHost.turn(10) { !view.workPlays }
            let hidden = !view.workPlays
            window.orderFront(nil)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            let back = ViewHost.turn(10) { view.workPlays && view.workLook == second }
            return (playsFirst, playsSecond, hidden, back)
        }
        #expect(seen.first && seen.second, "a new look at work kept the old look's cycle: \(seen)")
        #expect(seen.hidden, "the work cycle ran on for a window that does not show")
        #expect(seen.back, "the work cycle did not come back when its window showed again")
        #expect(screen.stayedHis)
    }

    /// **An avatar that rested while its window did not show wakes when it moves into a window that shows, and a rouse
    /// while no window shows it adds no work cycle** (the reader's notes of 1aba9c86c). The bugs: a mark that stays still
    /// after SwiftUI moves it into a shown window, or a cycle that the render server runs for a step of a hidden window.
    @Test func aRestingAvatarMovedIntoAShownWindowWakes() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (rested: Bool, roused: Bool, woke: Bool) in
            AvatarClock.seesCoveredWindows = true
            let look = AvatarLook(index: 4)
            let view = AvatarLayerView(frame: NSRect(x: 0, y: 0, width: 36.4, height: 36.4))
            let first = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 120)), second = NSView(frame: first.frame)
            first.addSubview(view)
            let hidden = ViewHost.window(showing: first, size: NSSize(width: 120, height: 120))
            let shown = ViewHost.window(showing: second, size: NSSize(width: 120, height: 120))
            defer { ViewHost.close(hidden); ViewHost.close(shown) }
            view.show(name: "nova", look: look, size: 28, state: .thinking, hovers: 0, noticed: false, jumps: 0, reduceMotion: false)
            ViewHost.turn(0.3)
            hidden.orderOut(nil)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: hidden)
            let rested = ViewHost.turn(10) { !view.workPlays }
            // a rouse while its window still does not show (an app's news, a reading look)
            AvatarClock.shared.shows(nil)
            let roused = view.workPlays
            // SwiftUI moves the view into a window that shows: the cycle comes back inside the move itself, so no later
            // news of a window can stand in for it (the read of 03f9564f7)
            second.addSubview(view)
            let woke = view.workPlays
            return (rested, roused, woke)
        }
        #expect(seen.rested, "the hidden window's avatar kept its work cycle")
        #expect(!seen.roused, "a rouse while no window showed the avatar added its work cycle")
        #expect(seen.woke, "the avatar moved into a window that shows stayed at rest")
        #expect(screen.stayedHis)
    }

    /// The presences and the thinking agents of the team, which the test changes as a reading of the hub does.
    @MainActor @Observable final class Team {
        var presences: [String: AgentPresence] = ["nova": .online, "iris": .online, "juno": .online]
    }

    /// The marks of two agents, live and at rest, with the window's presences of three.
    struct Marks: View {
        let team: Team
        var body: some View {
            HStack(spacing: 12) {
                ForEach(["nova", "iris"], id: \.self) { name in
                    AgentAvatar(name: name, presence: team.presences[name] ?? .online, size: GlyphSize.list, moves: true)
                    AgentGlyph(name: name, size: GlyphSize.row)
                    AgentGlyph(name: name, size: GlyphSize.inline)
                }
            }
            .padding(20)
            .environment(\.glyphTeam, ["nova", "iris", "juno"])
            .environment(\.glyphPresence, team.presences)
        }
    }

    /// **A new state of another agent paints no avatar again** (as the badges of item 9e: every agent's presence is in
    /// the environment of every mark, and some presence changes at most readings of a working fleet). The bug: a layer
    /// view that starts again, or paints again, at each update of SwiftUI, so that every reading paints every avatar of
    /// the window; or a still picture that is made again for each new presence. And the agent's own new state reaches
    /// its eyes also while Core Animation plays an event of it (the second reader's M1: it went to the plan's end, and
    /// the next frame took the plan's start again).
    @Test func anotherAgentsNewStatePaintsNoAvatar() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (changes: [Int], paints: [Int], own: Bool) in
            AvatarClock.seesCoveredWindows = true
            let team = Team()
            let host = NSHostingView(rootView: Marks(team: team).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 400, height: 80))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { Self.avatars(in: host).count == 2 }
            ViewHost.turn(0.5)
            var changes = [AvatarLayerView.changes], paints = [AvatarPainter.paints.count]
            for presence in [AgentPresence.working, .offline, .limited, .online] {
                team.presences["juno"] = presence       // an agent that no mark here shows
                ViewHost.turn(0.4)
                changes.append(AvatarLayerView.changes)
                paints.append(AvatarPainter.paints.count)
            }
            let before = AvatarLayerView.changes
            // its own state, while Core Animation plays an event of it: its avatar closes its eyes
            let iris = Self.avatars(in: host).first { $0.name == "iris" }
            ViewHost.turn(15) { iris?.planning == true }
            let planning = iris?.planning == true
            team.presences["iris"] = .offline
            ViewHost.turn(10) { iris?.eyesAsleep == true }
            return (changes, paints, AvatarLayerView.changes > before && planning && iris?.eyesAsleep == true)
        }
        #expect(Set(seen.changes).count == 1, "another agent's new state changed an avatar: \(seen.changes)")
        #expect(Set(seen.paints).count == 1, "another agent's new state painted an avatar again: \(seen.paints)")
        #expect(seen.own, "the agent's own new state, while an event of it plays, does not reach its eyes (they stay open)")
        #expect(screen.stayedHis)
    }

    /// **The pointer comes by the window's tracking area, and the eyes follow it** (AV-S1 of the validator, 29 November
    /// 2026: nothing looks at the pointer while the avatars rest). The bug: a window with no tracking area of the
    /// avatars, so that the eyes follow nothing, or follow only by a look that runs ten times a second.
    @Test func thePointerComesByTheWindowsTrackingAreaAndTheEyesFollowIt() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (left: CGFloat, right: CGFloat) in
            AvatarClock.seesCoveredWindows = true
            let host = NSHostingView(rootView: AgentAvatar(name: "nova", presence: .online, size: GlyphSize.hero, moves: true)
                .frame(width: 400, height: 160).environment(\.glyphTeam, Self.names).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 400, height: 160))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { !Self.avatars(in: host).isEmpty }
            ViewHost.turn(1)
            let avatar = try #require(Self.avatars(in: host).first)
            // as AppKit tells the window's tracking areas: far to the left, then far to the right
            ViewHost.pointerComes(to: NSPoint(x: 4, y: 80), in: window)
            ViewHost.turn(0.8)
            let left = avatar.eyesShift.x
            ViewHost.pointerComes(to: NSPoint(x: 396, y: 80), in: window)
            ViewHost.turn(0.8)
            return (left, avatar.eyesShift.x)
        }
        #expect(seen.left < -0.5 && seen.right > 0.5, "the eyes did not follow the pointer: \(seen.left) then \(seen.right) pt")
        #expect(screen.stayedHis)
    }

    /// **The avatars of a window that does not show wake nothing, and come back when it shows again** (AV-S1): no event
    /// is scheduled for them, and the window's news wakes them. The bugs: a hidden window that wakes the clock again
    /// and again, or avatars that stay frozen when their window comes back.
    @Test func aWindowThatDoesNotShowWakesNothingAndItsAvatarsComeBack() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> (hidden: Int, back: Bool) in
            AvatarClock.seesCoveredWindows = true
            let host = NSHostingView(rootView: HStack {
                ForEach(Self.names, id: \.self) { AgentAvatar(name: $0, presence: .online, size: GlyphSize.list) }
            }.padding(20).environment(\.glyphTeam, Self.names).preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 400, height: 80))
            defer { ViewHost.close(window) }
            ViewHost.turn(10) { Self.avatars(in: host).count == Self.names.count }
            ViewHost.turn(2)
            window.orderOut(nil)
            // as AppKit tells a window that leaves the screen: the test's window stands off every screen, so AppKit
            // tells it nothing, and each avatar would rest only at its own next event (alone, 4 wakes in 4 s)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            ViewHost.turn(1.5)
            let frames = AvatarClock.shared.frames
            ViewHost.turn(4)
            let hidden = AvatarClock.shared.frames - frames
            window.orderFront(nil)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            let planned = AvatarLayerView.planned
            let back = ViewHost.turn(10) { AvatarLayerView.planned > planned }
            return (hidden, back)
        }
        #expect(seen.hidden <= 1, "the hidden window's avatars woke the clock \(seen.hidden) times in 4 s")
        #expect(seen.back, "the avatars did not come back when their window showed again")
        #expect(screen.stayedHis)
    }

    /// **An agent named in a card's or a chat's words wears its avatar there too** (AV-S3 of the validator, 29 November
    /// 2026: one agent, one mark on a screen), with its eyes closed while it is away, as its mark shows it. The bug: a
    /// badge that still draws the agent's old glyph, or another agent's face.
    @Test func aBadgeInACardsOrAChatsWordsDrawsTheAgentsAvatar() async throws {
        let names = ["iris", "leo", "mia"]
        let (seen, screen) = try await ViewHost.onMainLoop { () -> [Set<[Int]>] in
            let agents = names.map { (name: $0, role: Optional("Web Lead")) }
            let text = "Iris read the long list, Leo read it, and Mia waits."
            return [true, false].map { chat in
                AvatarBadges.drawn.withLock { $0 = [] }
                let words = Group {
                    if chat {
                        MessageText(text: text, chat: true, chatNames: ChatNames(agents: agents))
                    } else {
                        MessageText(text: text, chat: true, card: true, names: CardNames(agents: agents))
                    }
                }
                let host = NSHostingView(rootView: words.frame(width: 600, alignment: .topLeading).padding(24)
                    .environment(\.glyphTeam, names)
                    .environment(\.glyphPresence, ["iris": .offline, "leo": .online, "mia": .setup])
                    .environment(\.messageWordsSelectable, false).preferredColorScheme(.dark)
                    .frame(width: 700, height: 200, alignment: .topLeading).background(FleetStyle.canvas))
                host.sizingOptions = []
                let window = ViewHost.window(showing: host, size: NSSize(width: 700, height: 200))
                defer { ViewHost.close(window) }
                ViewHost.turn(10) { AvatarBadges.drawn.withLock { $0.count >= 3 } }
                return AvatarBadges.drawn.withLock { $0 }
            }
        }
        let iris = AvatarLook.team(names)["iris"]!.code, leo = AvatarLook.team(names)["leo"]!.code
        let mia = AvatarLook.team(names)["mia"]!.code
        for (route, drawn) in zip(["chat", "card"], seen) {
            #expect(drawn.contains([iris, 1]), "the \(route)'s badge of Iris, who is away, is not her avatar with closed eyes: \(drawn)")
            #expect(drawn.contains([leo, 0]), "the \(route)'s badge of Leo is not his avatar: \(drawn)")
            // in setup its mark sleeps, so its badge does too (the reader's S8)
            #expect(drawn.contains([mia, 1]), "the \(route)'s badge of Mia, in setup, does not close her eyes: \(drawn)")
        }
        #expect(screen.stayedHis)
    }

    /// **An agent's colour on a control is its avatar's** (the owner, 29 November 2026: one colour per agent in every
    /// view; the second reader's M2): the Send of its chat, its Recommended badge, its part of the Agents strip and of
    /// the charts, whose legend draws its avatar. The bug: a control that keeps the old glyph's colour beside the avatar.
    @MainActor @Test func anAgentsColourOnAControlIsItsAvatars() {
        for name in Self.names {
            let colour = AvatarTeams.look(of: name, in: Self.names).colour
            let fill = NSColor(AgentTint(agent: name, team: Self.names).fill).usingColorSpace(.sRGB)!
            #expect(abs(fill.redComponent * 255 - colour.red) < 0.6 && abs(fill.greenComponent * 255 - colour.green) < 0.6
                        && abs(fill.blueComponent * 255 - colour.blue) < 0.6,
                    "\(name)'s control colour \(fill) is not its avatar's \(colour.hex)")
            // and its ink reads on it: 3:1 or more (D-6), so a colour that changes keeps the arrow of Send readable
            let ink = NSColor(AgentTint(agent: name, team: Self.names).ink).usingColorSpace(.sRGB)!
            func light(_ c: NSColor) -> Double {
                func one(_ v: CGFloat) -> Double { let v = Double(v); return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                return 0.2126 * one(c.redComponent) + 0.7152 * one(c.greenComponent) + 0.0722 * one(c.blueComponent)
            }
            let (a, b) = (light(fill), light(ink))
            #expect((max(a, b) + 0.05) / (min(a, b) + 0.05) >= 3, "\(name)'s ink on its control reads at less than 3:1")
        }
    }

    /// **The marks draw the avatar that the hub keeps for each agent, and Add agent's preview is the hub's next choice**
    /// (UI-API 1.426, AV-S2; the area's read of the hub's piece, 29 November 2026). After a removal the rule over the
    /// order gives an agent after the one that left another face, and a new agent another avatar than the hub stores.
    /// The bugs: a mark that draws by the order where the hub keeps a face, or a preview of a face that the hub will not
    /// store. A colour that this app's palette does not hold yet is drawn by the rule.
    @MainActor @Test func theHubsKeptAvatarsAreDrawnAndAddAgentsPreviewIsTheHubsChoice() throws {
        defer { AvatarTeams.read([]) }
        let team = ["nova", "atlas", "remy", "iris", "juno", "leo"]
        let given = AvatarLook.team(team)           // the hub's first start: the rule over the order of the state
        let left = team.filter { $0 != "atlas" }
        func agent(_ name: String, _ look: AvatarLook?) -> String {
            let avatar = look.map { #", "avatar": {"shape": \#($0.shapeIndex), "colour": \#($0.tone), "personality": \#($0.personalityIndex)}"# }
            return #"{"name": "\#(name)", "role": "worker", "runtime": "claude", "can": []\#(avatar ?? "")}"#
        }
        // GET /ui/state after atlas left
        let state = "[" + left.map { agent($0, given[$0]) }.joined(separator: ", ") + "]"
        AvatarTeams.read(try JSONDecoder().decode([FleetAgent].self, from: Data(state.utf8)))
        let changed = left.filter { AvatarLook.team(left)[$0] != given[$0] }
        #expect(!changed.isEmpty, "the case shows no face that the rule over the order would change")
        for name in left {
            #expect(AvatarTeams.look(of: name, in: left) == given[name], "\(name) wears another face than the hub keeps")
        }
        // the agents in a grid of their names (Setup's first run) wear their kept faces too
        #expect(AvatarGrid.members(seeds: left, palette: .agents).map(\.look) == left.map { given[$0]! },
                "a grid of the agents' names shows other faces than the hub keeps")
        // Add agent's preview: the team and the new agent's key (`AddAgentView`); the hub's `avatar_next` gives
        // [22, 1, 15] (`app/vectors/makers/agent_avatars.py`'s rule)
        let preview = AvatarTeams.look(of: "orla", in: left + ["orla"])
        let hub = AvatarLook.next("orla", after: left.map { given[$0]! })
        #expect(preview == hub && [hub.shapeIndex, hub.tone, hub.personalityIndex] == [22, 1, 15],
                "the preview of a new agent is not the hub's choice: \(preview)")
        #expect(AvatarLook.team(left + ["orla"])["orla"] != hub, "the case cannot tell the hub's choice from the order's")
        // an agent whose colour comes from a later palette
        AvatarTeams.read(try JSONDecoder().decode([FleetAgent].self, from: Data(
            #"[{"name": "zoe", "role": "worker", "runtime": "claude", "can": [], "avatar": {"shape": 3, "colour": 99, "personality": 4}}]"#.utf8)))
        #expect(AvatarTeams.look(of: "zoe", in: ["zoe"]) == AvatarLook(name: "zoe"),
                "a colour that the palette does not hold was not drawn by the rule")
    }
}
