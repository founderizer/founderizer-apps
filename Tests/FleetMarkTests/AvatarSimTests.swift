import CoreGraphics
import Foundation
import Testing
@testable import FleetMark

/// **How an avatar moves**, as the owner approved it from the moving demo (28 November 2026): the rule that gives a
/// team's agents different faces, the work motion of each personality ("Each its own"), Reduce Motion, the eyes that
/// follow the pointer with weight, and the rest between two events that lets an app draw no frame for an avatar that
/// stands still.
@Suite(.timeLimit(.minutes(1))) struct AvatarSimTests {
    /// 60 frames a second for `seconds`, from `start`: the pose of each frame.
    static func run(_ sim: inout AvatarSim, from start: Double, seconds: Double, input: AvatarSim.Input = .init())
        -> [AvatarPose] {
        (1...Int(seconds * 60)).map { sim.tick(at: start + Double($0) / 60, input: input) }
    }

    /// The bug that this catches: a team rule that checks only the shapes (or only the colours), so that two agents of
    /// one small team wear the same colour or the same eyes; a rule that changes earlier agents when one comes; or one
    /// that changes most later agents when one leaves (the second reader's M3: one choice over all free avatars did).
    @Test("A team's avatars differ in shape, colour and personality, a new agent changes no other, a leaving one few")
    func aTeamsAvatarsDifferAndANewAgentChangesNone() {
        let names = (1...24).map { "agent-\($0)" }
        let looks = AvatarLook.team(names)
        #expect(Set(names.map { looks[$0]!.shapeIndex }).count == 24)
        #expect(Set(names.map { looks[$0]!.personalityIndex }).count == 24)
        // a team no larger than the palette has as many colours as agents (a larger team starts the colours again)
        let colours = AvatarLook.palette.count
        #expect(Set(names.prefix(colours).map { looks[$0]!.tone }).count == colours,
                "two of the first \(colours) agents share a colour")
        let more = AvatarLook.team(names + ["agent-25"])
        #expect(names.allSatisfy { more[$0] == looks[$0] }, "the new agent at the end changed an earlier agent's avatar")
        // a team of ten whose second agent leaves: one choice over all the free avatars changed all eight after it
        let ten = Array(names.prefix(10)), before = AvatarLook.team(ten), after = AvatarLook.team(ten.filter { $0 != "agent-2" })
        let changed = ten.dropFirst(2).filter { after[$0] != before[$0] }
        // only the agents whose first free attempt it held: the maker's own port gives these three
        #expect(Array(changed) == ["agent-7", "agent-9", "agent-10"], "the agent that left changed \(changed)")
    }

    /// The owner's table of "Each its own" (the brief's point 8): which habit takes which motion at work.
    static let owners: [AvatarPersonality.Habit: AvatarWorkMotion] = [
        .slowBlink: .breathe, .none: .breathe, .squint: .breathe, .oneEye: .breathe,
        .tilt: .sway, .lookUp: .sway, .shy: .sway,
        .smile: .bob, .double: .bob, .dart: .bob,
    ]

    /// **Each its own** (the owner's choice of 28 November 2026): the calm ones breathe, the curious ones sway, the
    /// lively ones bob. The bug: one motion for all, or the motion of another habit.
    @Test("At work, each personality moves its own way, and its body bends")
    func eachPersonalityMovesItsOwnWayAtWork() {
        #expect(AvatarPersonality.Habit.allCases.allSatisfy { $0.workMotion == Self.owners[$0] },
                "a habit takes another motion than the owner's table")
        for index in 0..<AvatarPersonality.all.count {
            // the avatar of personality `index`: (i * 7) % 24 == index
            let look = AvatarLook(index: (0..<24).first { ($0 * 7) % 24 == index }!)
            var sim = AvatarSim(look: look, size: 28, seed: 3, now: 0, state: .thinking)
            let poses = Self.run(&sim, from: 0, seconds: 4)
            let scale = poses.contains { abs($0.motion.scaleY - 1) > 0.01 }, turn = poses.contains { abs($0.motion.turn) > 0.02 }
            let lift = poses.contains { $0.motion.lift < -0.5 }
            let wanted = Self.owners[look.personality.habit]!
            #expect(scale == (wanted == .breathe) && turn == (wanted == .sway) && lift == (wanted == .bob),
                    "\(look.personality.name) should \(wanted): scale \(scale), turn \(turn), lift \(lift)")
            if wanted != .breathe {
                let rest = AvatarSim.still(look, size: 28, state: .idle).outline
                #expect(poses.contains { zip($0.outline, rest).contains { abs($0.x - $1.x) > 0.05 || abs($0.y - $1.y) > 0.05 } },
                        "\(look.personality.name): the soft body does not bend under its motion")
            }
        }
    }

    /// **On the app's layers the work motion is one repeating cycle, and the body does not bend for it** (the
    /// validator's AV1-M1, 29 November 2026: drawn frame by frame, each agent at work cost about 2% of a core). The cycle
    /// starts and ends at rest, so nothing jumps where Core Animation starts it or repeats it; it lasts its motion's
    /// time at the personality's pace; and a lively avatar's landing squashes it, as its soft body did. The bugs: a body
    /// that still bends (so the app paints it at every frame), a cycle that jumps at its seam, or a cycle of another
    /// motion than the owner's table.
    @Test("On the app's layers the work motion is one repeating cycle, and the body does not bend for it")
    func theWorkMotionOnLayersIsOneCycle() {
        func near(_ one: AvatarPose.Motion, _ two: AvatarPose.Motion) -> Bool {
            abs(one.lift - two.lift) < 1e-6 && abs(one.turn - two.turn) < 1e-6 && abs(one.scaleX - two.scaleX) < 1e-6
                && abs(one.scaleY - two.scaleY) < 1e-6
        }
        let seconds: [AvatarWorkMotion: Double] = [.breathe: 2.6, .sway: 2.8, .bob: 1.1]
        for index in 0..<AvatarPersonality.all.count {
            let look = AvatarLook(index: (0..<24).first { ($0 * 7) % 24 == index }!)
            var sim = AvatarSim(look: look, size: 28, seed: 3, now: 0, state: .thinking, options: .init(workOnLayers: true))
            let still = AvatarSim.still(look, size: 28, state: .idle)
            let poses = Self.run(&sim, from: 0, seconds: 3)
            #expect(poses.allSatisfy { $0.outline == still.outline } && !sim.bodyMoving, "avatar \(index)'s body bent at work")
            let cycle = sim.workCycle(count: 48), kind = look.personality.habit.workMotion
            #expect(near(cycle.motions.first!, .rest) && near(cycle.motions.last!, .rest), "avatar \(index)'s cycle jumps at its seam")
            #expect(abs(cycle.period - seconds[kind]! / look.personality.pace) < 1e-9, "avatar \(index)'s cycle lasts \(cycle.period) s")
            let motions = cycle.motions
            switch kind {
            case .breathe: #expect(motions.contains { $0.scaleY > 1.03 } && motions.allSatisfy { $0.lift == 0 && $0.turn == 0 })
            case .sway: #expect(motions.contains { $0.turn > 0.06 } && motions.allSatisfy { $0.lift == 0 && $0.scaleY == 1 })
            case .bob: #expect(motions.contains { $0.lift < -1.5 } && motions.contains { $0.scaleY < 0.965 } && motions.allSatisfy { $0.turn == 0 })
            }
        }
    }

    /// **With Reduce Motion the body stays still and the eyes stay centred; they only blink** (point 9 of the brief).
    /// The bug: a work motion, a wobble or a look that Reduce Motion leaves on.
    @Test("With Reduce Motion an avatar at work stays still, its eyes centred, and it blinks")
    func reduceMotionLeavesOnlyTheBlinks() {
        for index in [0, 1, 10] {
            let look = AvatarLook(index: index)
            var sim = AvatarSim(look: look, size: 28, seed: 5, now: 0, state: .thinking)
            sim.nudge(1, reduceMotion: true)
            sim.poke(time: 0, reduceMotion: true)
            let input = AvatarSim.Input(pointer: CGPoint(x: 200, y: -50), reduceMotion: true)
            let poses = Self.run(&sim, from: 0, seconds: 12, input: input)
            let rest = AvatarSim.still(look, size: 28, state: .idle)
            #expect(poses.allSatisfy { $0.motion == .rest }, "avatar \(index): the body moved")
            #expect(poses.allSatisfy { zip($0.outline, rest.outline).allSatisfy { abs($0.x - $1.x) < 1e-9 && abs($0.y - $1.y) < 1e-9 } },
                    "avatar \(index): the body bent")
            #expect(poses.allSatisfy { zip($0.eyes, rest.eyes).allSatisfy { abs($0.centre.x - $1.centre.x) < 0.01 && abs($0.centre.y - $1.centre.y) < 0.01 } },
                    "avatar \(index): the eyes left the middle")
            #expect(poses.contains { $0.eyes[0].height < rest.eyes[0].height * 0.5 }, "avatar \(index) never blinked")
        }
    }

    /// **Eyes with weight follow the pointer**: they go a little too far and come back. The bug: eyes that do not
    /// follow, or that jump to the pointer with no spring.
    @Test("The eyes follow the pointer, a little too far and back")
    func theEyesFollowThePointerWithWeight() {
        let look = AvatarLook(index: 1)
        var sim = AvatarSim(look: look, size: 28, seed: 9, now: 0, state: .idle)
        let still = AvatarSim.still(look, size: 28, state: .idle).eyes[0].centre.x
        let poses = Self.run(&sim, from: 0, seconds: 1.5, input: .init(pointer: CGPoint(x: 400, y: 17)))
        let shifts = poses.map { $0.eyes[0].centre.x - still }
        let end = shifts.last!
        #expect(end > 1, "the eyes did not look to the right: \(end)")
        #expect(shifts.max()! > end + 0.05, "the eyes have no weight: they did not go past their place")
    }

    /// **An avatar at rest draws no frame until its next event** (a blink, a glance, a habit): the app's clock stops
    /// while every avatar rests. The bug: an avatar that never rests, so the app draws each of them at every frame.
    @Test("An idle avatar comes to rest, and nothing moves until its next event")
    func anIdleAvatarRestsUntilItsNextEvent() {
        for index in [0, 5, 7, 24] {
            var sim = AvatarSim(look: AvatarLook(index: index), size: 28, seed: 11, now: 0, state: .idle)
            var t = 0.0
            while !sim.atRest && t < 30 { t += 1.0 / 60; sim.tick(at: t, input: .init()) }
            #expect(sim.atRest, "avatar \(index) did not come to rest")
            let next = sim.nextEvent(pointerMoved: nil, reduceMotion: false)
            #expect(next.isFinite && next > t, "avatar \(index) has no next event: it would never blink again")
            let before = sim.pose
            let steps = Int(max(0, (next - t) * 60) - 1)
            for step in 0..<steps { sim.tick(at: t + Double(step + 1) / 60, input: .init()) }
            let after = sim.pose
            #expect(zip(before.eyes, after.eyes).allSatisfy { $0 == $1 } && before.outline == after.outline,
                    "avatar \(index) moved between two events")
        }
    }

    /// **The states show in the eyes** (point 6): paused closes them, a waiting card keeps them on him, work done is a
    /// smile. The bug: a state that the eyes do not show.
    @Test("Paused closes the eyes, a card keeps them still, and work done is a smile")
    func theStatesShowInTheEyes() {
        let look = AvatarLook(index: 2)
        var asleep = AvatarSim(look: look, size: 28, seed: 2, now: 0, state: .asleep)
        #expect(Self.run(&asleep, from: 0, seconds: 1).last!.eyes.allSatisfy { $0.closed == .asleep })
        var needs = AvatarSim(look: look, size: 28, seed: 2, now: 0, state: .needs)
        let centre = AvatarSim.still(look, size: 28, state: .needs).eyes[0].centre
        let waiting = Self.run(&needs, from: 0, seconds: 12)
        #expect(waiting.allSatisfy { abs($0.eyes[0].centre.x - centre.x) < 0.05 }, "a waiting card's agent looked around")
        var done = AvatarSim(look: look, size: 28, seed: 2, now: 0, state: .idle)
        done.smile(at: 0.5)
        let smiled = Self.run(&done, from: 0, seconds: 3)
        #expect(smiled[50..<100].contains { $0.eyes.allSatisfy { $0.closed == .happy } }, "no smile after the work")
        #expect(smiled.suffix(60).contains { $0.eyes.allSatisfy { $0.closed == nil } }, "the smile did not end")
    }

    /// **Under Reduce Motion a body in place does not answer a pointer that stays on it** (the welcome grid; the second
    /// reader's S1): its eyes keep their look and shape, and only blink. The bug: a habit's answer (a smile, a squint,
    /// wider eyes) that plays whatever Reduce Motion says.
    @Test("Under Reduce Motion a body in place does not answer a pointer that stays on it")
    func reduceMotionAnswersNoPointerThatStays() {
        for index in 0..<24 {
            let look = AvatarLook(index: index), options = AvatarSim.Options(stationary: true)
            var sim = AvatarSim(look: look, size: 80, seed: 4, now: 0, options: options)
            let face = CGPoint(x: 40, y: 44), still = AvatarSim.still(look, size: 80, state: .idle, options: options)
            let poses = Self.run(&sim, from: 0, seconds: 2, input: .init(pointer: face, reduceMotion: true))
            #expect(poses.allSatisfy { pose in zip(pose.eyes, still.eyes).allSatisfy {
                $0.closed != .happy && abs($0.width - $1.width) < 0.01 && abs($0.lid - $1.lid) < 0.01 } },
                    "\(look.personality.name) answered the pointer under Reduce Motion")
        }
    }

    /// **A poke makes the eyes react, and the body stays where it is** (the owner, 29 November 2026: "maybe clicking on
    /// the agents could make them react? (poking?)", "and I mean always"): the eyes open wide, blink once and settle.
    /// The bugs: a poke that dents or moves the body, eyes that do not react or stay wide, a poke during the reaction
    /// that starts it again, or an avatar that never reacts again.
    @Test("A poke makes the eyes widen, blink once and settle, and the body stays still")
    func aPokeMovesOnlyTheEyes() {
        for (index, options) in [(3, AvatarSim.Options()), (11, AvatarSim.Options(stationary: true))] {
            let look = AvatarLook(index: index)
            var sim = AvatarSim(look: look, size: 64, seed: 8, now: 0, options: options)
            let still = AvatarSim.still(look, size: 64, state: .idle, options: options)
            _ = Self.run(&sim, from: 0, seconds: 0.5)
            sim.poke(time: 0.5, reduceMotion: false)
            let poses = Self.run(&sim, from: 0.5, seconds: 2)
            #expect(poses.allSatisfy { $0.outline == still.outline && $0.motion == .rest }, "a poke moved avatar \(index)'s body")
            #expect(poses.prefix(54).contains { $0.eyes[0].width > still.eyes[0].width * 1.15 }, "avatar \(index)'s eyes did not widen")
            // its blink, as stage.js draws it: the eye falls to under a third of its height
            #expect(poses.prefix(54).contains { $0.eyes[0].height < still.eyes[0].height / 3 }, "avatar \(index)'s eyes did not blink")
            #expect(abs(poses.last!.eyes[0].width - still.eyes[0].width) < 0.02, "avatar \(index)'s eyes stayed wide")
            let later = sim.poke(time: 2.6, reduceMotion: false)
            #expect(later, "avatar \(index) did not react to a poke after it settled")
            // a poke while the eyes still react changes nothing: the same frames as with one poke
            var once = AvatarSim(look: look, size: 64, seed: 8, now: 0, options: options), twice = once
            for one in [true, false] {
                var copy = one ? once : twice
                _ = Self.run(&copy, from: 0, seconds: 0.5)
                copy.poke(time: 0.5, reduceMotion: false)
                _ = Self.run(&copy, from: 0.5, seconds: 0.3)
                if one { once = copy } else { twice = copy }
            }
            let again = twice.poke(time: 0.8, reduceMotion: false)
            #expect(!again, "a poke while avatar \(index)'s eyes still react played again")
            let onceEyes = Self.run(&once, from: 0.8, seconds: 1.2).map(\.eyes)
            let twiceEyes = Self.run(&twice, from: 0.8, seconds: 1.2).map(\.eyes)
            #expect(onceEyes == twiceEyes, "a poke while avatar \(index)'s eyes still react changed them")
        }
    }
}
