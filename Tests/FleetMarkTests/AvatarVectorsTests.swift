import CoreGraphics
import Foundation
import Testing
@testable import FleetMark

/// **FleetMark's avatars are the ones of `app/vectors/agent-avatars.json`**, which a port of the same rules in Python
/// made apart from this code (`app/vectors/makers/agent_avatars.py`), and which the Windows app's library ports: each
/// shape's outline, the bold colours, the personalities, the choice of a name's avatar and of a team's, and the fitted
/// figures of the first avatars. **An agent keeps its avatar on every run and on all three apps**: a change of the
/// hash, of a table, of the team rule, of a shape or of the fitting gives an agent another face on one app, and fails
/// here. (A change that is meant: change both, and run `python3 app/vectors/make_vectors.py`.)
@Suite(.timeLimit(.minutes(1))) struct AvatarVectorsTests {
    static let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("vectors/agent-avatars.json")

    struct Seat: Decodable { let x: Double; let y: Double; let side: Double; let weights: [Double]? }
    struct Avatar: Decodable {
        /// Avatar `index` of the set, or the first avatar of `name`.
        let index: Int?; let name: String?
        let shape: Int; let shape_name: String; let tone: Int; let personality: Int; let seed: Double; let colour: String
        let top: String; let bottom: String; let work_motion: String; let rest: [[Double]]; let origin: [Double]
        let width: Double; let height: Double; let eye: Double; let seats: [Seat]; let mass: [Double]?
    }
    struct Shape: Decodable { let name: String; let eyes: [Double]; let outline: [[Double]] }
    struct Personality: Decodable {
        let name: String; let size: Double; let roundness: Double; let lid: Double; let slope: Double; let gaze: Double
        let range: Double; let blink_min: Double; let blink_max: Double; let double_blink: Double; let habit: String
        let firmness: Double; let work_motion: String
    }
    struct Named: Decodable { let name: String; let parts: [Int]; let next: [[Int]] }
    struct Team: Decodable { let names: [String]; let parts: [[Int]] }
    struct Document: Decodable {
        let points: Int; let count: Int; let shapes: [Shape]; let palette: [String]; let personalities: [Personality]
        let names: [Named]; let teams: [Team]; let avatars: [Avatar]
    }

    static func document() throws -> Document {
        try JSONDecoder().decode(Document.self, from: Data(contentsOf: file))
    }

    /// An avatar's three parts, as the file writes them: [shape, colour, personality].
    static func parts(_ look: AvatarLook) -> [Int] { [look.shapeIndex, look.tone, look.personalityIndex] }

    /// The file keeps 6 places.
    static func near(_ one: Double, _ two: Double) -> Bool { abs(one - two) < 2e-6 }
    static func near(_ points: [CGPoint], _ held: [[Double]]) -> Bool {
        points.count == held.count && zip(points, held).allSatisfy { near($0.x, $1[0]) && near($0.y, $1[1]) }
    }

    @Test("Each shape's outline, the colours and the personalities are the file's")
    func theTablesAreTheFiles() throws {
        let held = try Self.document()
        #expect(held.points == AvatarLook.points && held.count == AvatarLook.count)
        #expect(held.shapes.map(\.name) == AvatarShape.allCases.map(\.rawValue))
        for shape in held.shapes {
            let mine = try #require(AvatarShape(rawValue: shape.name))
            #expect(Self.near(mine.eyes.height, shape.eyes[0]) && Self.near(mine.eyes.apart, shape.eyes[1]), "\(shape.name)'s eyes")
            #expect(Self.near(mine.outline(seed: 1), shape.outline), "\(shape.name)'s outline is not the file's")
        }
        #expect(held.palette == AvatarLook.palette.map(\.hex))
        #expect(held.personalities.count == AvatarPersonality.all.count)
        for (file, mine) in zip(held.personalities, AvatarPersonality.all) {
            #expect(file.name == mine.name && file.size == mine.size && file.roundness == mine.roundness
                        && file.lid == mine.lid && file.slope == mine.slope && file.gaze == mine.gaze
                        && file.range == mine.range && file.blink_min == mine.blinkMin && file.blink_max == mine.blinkMax
                        && file.double_blink == mine.doubleBlink && file.habit == mine.habit.rawValue
                        && file.firmness == mine.firmness && file.work_motion == mine.habit.workMotion.rawValue,
                    "the personality \(mine.name) is not the file's")
        }
    }

    @Test("A name and a team get the file's avatars, and each avatar the file's figure")
    func theChoicesAndTheFiguresAreTheFiles() throws {
        let held = try Self.document()
        for named in held.names {
            #expect(Self.parts(AvatarLook(name: named.name)) == named.parts, "\(named.name) has another avatar")
            #expect((1...3).map { Self.parts(AvatarLook(name: named.name, attempt: $0)) } == named.next,
                    "\(named.name)'s next attempts are others")
        }
        for team in held.teams {
            let looks = AvatarLook.team(team.names)
            var seen: [String] = []
            for name in team.names where !seen.contains(name) { seen.append(name) }
            #expect(seen.map { Self.parts(looks[$0]!) } == team.parts, "the team \(team.names) has other avatars")
            // the hub's choice (`avatar_next`): each agent's avatar is its next after the file's avatars before it
            let held = team.parts.compactMap { AvatarLook(stored: $0[0], colour: $0[1], personality: $0[2]) }
            for (index, name) in seen.enumerated() {
                #expect(Self.parts(AvatarLook.next(name, after: Array(held.prefix(index)))) == team.parts[index],
                        "\(name)'s next avatar in the team \(team.names) is another than the file's")
            }
            // a team whose avatars the hub keeps keeps them all when its second agent leaves
            let left = seen.filter { $0 != seen.dropFirst().first }
            let kept = AvatarLook.team(left, stored: Dictionary(uniqueKeysWithValues: zip(seen, held)))
            #expect(left.allSatisfy { kept[$0] == looks[$0] }, "an agent of the team \(team.names) has another face after a removal")
        }
        for avatar in held.avatars {
            let look = avatar.index.map { AvatarLook(index: $0) } ?? AvatarLook(name: avatar.name ?? "")
            let figure = look.figure
            #expect(look.shapeIndex == avatar.shape && look.shape.rawValue == avatar.shape_name && look.tone == avatar.tone
                        && look.personalityIndex == avatar.personality && Self.near(look.seed, avatar.seed)
                        && look.colour.hex == avatar.colour && look.top.hex == avatar.top
                        && look.bottom.hex == avatar.bottom
                        && look.personality.habit.workMotion.rawValue == avatar.work_motion,
                    "avatar \(avatar.index ?? -1) \(avatar.name ?? "") is another one")
            #expect(Self.near(figure.rest, avatar.rest), "avatar \(avatar.index ?? -1)'s outline at rest")
            #expect(Self.near(figure.origin.x, avatar.origin[0]) && Self.near(figure.origin.y, avatar.origin[1])
                        && Self.near(figure.width, avatar.width) && Self.near(figure.height, avatar.height)
                        && Self.near(figure.eye, avatar.eye), "avatar \(avatar.index ?? -1)'s fit")
            for (mine, file) in zip(figure.seats, avatar.seats) {
                #expect(Self.near(mine.x, file.x) && Self.near(mine.y, file.y) && mine.side == file.side,
                        "avatar \(avatar.index ?? -1)'s eye seat")
                if let weights = file.weights {
                    #expect(zip(mine.weights, weights).allSatisfy { Self.near($0, $1) }, "avatar \(avatar.index ?? -1)'s eye weights")
                }
            }
            if let mass = avatar.mass {
                #expect(zip(figure.mass, mass).allSatisfy { Self.near($0, $1) }, "avatar \(avatar.index ?? -1)'s masses")
            }
        }
    }
}
