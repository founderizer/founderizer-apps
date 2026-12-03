import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **A new presence of an agent that a text does not name draws none of its badges again** (item 9e of the Mac app's
/// performance plan, 28 November 2026). Each drawing of badges is on the GPU, and one drawing kept about 224 MiB of the
/// app's graphics memory in use for over a second; every agent's presence is in the environment of each text, and some
/// presence changes at most readings of a working fleet: also another agent that goes away. **A new presence of the
/// agent that a badge names, alone, draws that badge again**, because its glyph turns grey (the badge's room carries
/// it, `CardBadge.Room.agent(_:absent:)`); **so does a chat's badge whose agent has a new role**, and a card's badge
/// that moves in its words. The bugs that this catches: a chat's renderer (`ChatBadgeRenderer`) or a card's canvas
/// (`CardBadgeCanvas`) that is new at each update of its text, so that a reading drew every badge of the chat and of
/// Needs you again, those out of view too; icons made for the whole team in place of the badges' own agents, so that
/// every badge drew again when any agent went away; an equality that leaves out what a badge shows before its name
/// (the renderer's icons, the canvas's rooms), so that the glyph of an agent that went away stays in colour; a
/// renderer's equality that drops the badges' ranges in the words, so that SwiftUI keeps the old renderer and a badge
/// keeps its old width after a new role; and a canvas's equality that leaves out its parts, so that a badge's fill stays
/// where its name was. (A card draws a role only where its words write one, so the hub's new role is a chat's case;
/// `BadgeDraws` keeps the words of the badges of the last drawing, the test's probe of the renderer that drew.)
@Suite(.serialized, .timeLimit(.minutes(10))) struct BadgeRedrawTests {
    /// A text of one line that names two agents of the team, and not the third one (mia); and the same words in
    /// another order, of the same width, where Leo's badge stands further left.
    static let text = "Iris read the long list, and Leo read it."
    static let moved = "Iris read it, and Leo read the long list."
    static let names = ["iris", "leo", "mia"]

    /// The presences and roles of the team, which the test changes as a reading of the hub does.
    @MainActor @Observable final class Team {
        var presences: [String: AgentPresence] = ["iris": .online, "leo": .online, "mia": .online]
        var roles: [String: String] = ["iris": "Web Analytics", "leo": "Web Lead", "mia": "Sales"]
        var text = BadgeRedrawTests.text
    }

    /// The updates of the text's view: it reads the team, as the window does for the views under it.
    @MainActor final class Updates { var count = 0 }

    /// The text as a chat draws an agent's message (`chat`), or as a request's card draws its words.
    struct Words: View {
        let chat: Bool
        let team: Team
        let updates: Updates
        var body: some View {
            let presences = team.presences
            let agents = BadgeRedrawTests.names.map { (name: $0, role: team.roles[$0]) }, text = team.text
            let _ = (updates.count += 1)
            Group {
                if chat {
                    MessageText(text: text, chat: true, chatNames: ChatNames(agents: agents))
                } else {
                    MessageText(text: text, chat: true, card: true, names: CardNames(agents: agents))
                }
            }
            .environment(\.glyphTeam, BadgeRedrawTests.names)
            .environment(\.glyphPresence, presences)
            // the words at rest, as every row of a chat that the pointer is not on (`ChatSelection`): a renderer draws
            // a chat's badges there (`ChatBadgeRenderer`); the words that can be selected take none
            .environment(\.messageWordsSelectable, false)
        }
    }

    struct Seen: Sendable {
        let route: String
        /// The text's view had the updates of the other agent's two presences.
        let updated: Bool
        /// The drawings of the badges before and after the other agent's work, after it went away, after the named
        /// agent went away, and after its new role (a chat) or the words' new order (a card).
        let first: Int, other: Int, away: Int, named: Int, last: Int
        /// The words of the badges of the last drawing, after the new role.
        let words: [String]
    }

    @Test func aPresenceOfAnotherAgentDrawsNoBadgeAgain() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 100) { () -> [Seen] in
            try [true, false].map { chat in
                let draws = chat ? BadgeDraws.chat : BadgeDraws.card
                func count() -> Int { draws.withLock { $0.count } }
                let team = Team(), updates = Updates()
                let size = NSSize(width: 700, height: 200)
                let host = NSHostingView(rootView: Words(chat: chat, team: team, updates: updates)
                    .frame(width: 600, alignment: .topLeading).padding(24).preferredColorScheme(.dark)
                    .frame(width: size.width, height: size.height, alignment: .topLeading).background(FleetStyle.canvas))
                host.sizingOptions = []
                let start = count()
                let window = ViewHost.window(showing: host, size: size)
                defer { ViewHost.close(window) }
                guard ViewHost.turn(10, until: { count() > start }) else {
                    throw ViewHost.Missing(description: "the badges of the \(chat ? "chat's" : "card's") words are not drawn")
                }
                // the drawings of the window's first frames: a drawing comes in the frame after its update, and half a
                // second is many frames
                ViewHost.turn(0.5)
                let first = count(), before = updates.count
                team.presences["mia"] = .working            // an agent that the words do not name begins to work
                var updated = ViewHost.turn(10) { updates.count > before }
                ViewHost.turn(0.5)
                let other = count(), working = updates.count
                team.presences["mia"] = .offline            // and goes away: its own glyph would turn grey
                updated = ViewHost.turn(10) { updates.count > working } && updated
                ViewHost.turn(0.5)
                let away = count()
                team.presences["iris"] = .offline           // the agent of a badge went away: its glyph turns grey
                ViewHost.turn(10) { count() > away }
                let named = count()
                if chat {
                    team.roles["iris"] = "Field Research"   // the agent of a badge has a new role, which the chat shows
                    ViewHost.turn(10) { draws.withLock { $0.words.contains { $0.contains("Field Research") } } }
                } else {
                    team.text = BadgeRedrawTests.moved      // Leo's badge moves left, in words of the same width
                    ViewHost.turn(10) { count() > named }
                }
                return Seen(route: chat ? "chat" : "card", updated: updated, first: first, other: other, away: away,
                            named: named, last: count(), words: draws.withLock { $0.words })
            }
        }
        for pass in seen {
            #expect(pass.updated, "\(pass.route): the words' view had the new presences")
            #expect(pass.other == pass.first,
                    "\(pass.route): another agent's work drew the badges again (\(pass.first) drawings, then \(pass.other))")
            #expect(pass.away == pass.other,
                    "\(pass.route): another agent that went away drew the badges again (\(pass.other) drawings, then \(pass.away))")
            #expect(pass.named > pass.away,
                    "\(pass.route): the agent that a badge names went away, alone: its badge draws again, with a grey glyph")
        }
        let chat = try #require(seen.first { $0.route == "chat" }), card = try #require(seen.first { $0.route == "card" })
        #expect(chat.last > chat.named, "the chat: the named agent's new role draws its badge again")
        #expect(chat.words.contains { $0.contains("Field Research") } && !chat.words.contains { $0.contains("Web Analytics") },
                "the chat: the badge draws the new role, not the old one: \(chat.words)")
        #expect(card.last > card.named, "the card: a badge that moved in its words draws again, where its name is now")
        #expect(screen.stayedHis)
    }
}
