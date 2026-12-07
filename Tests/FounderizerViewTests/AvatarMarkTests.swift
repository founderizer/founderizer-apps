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
