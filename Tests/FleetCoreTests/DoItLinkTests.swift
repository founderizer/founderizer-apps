import Foundation
import Testing
@testable import FleetCore

/// **A Do it icon puts the whole prompt, as it is, into a new session of Claude Code or Codex** (`DoItLink`; the owner's
/// "Yes, build it" of 28 November 2026). The owner reads the prompt in the app's box and presses Send, so a link that
/// changes one character of it gives his agent another order than the one that the app wrote.
@Suite struct DoItLinkTests {
    /// Each character that a query value can lose or change goes byte for byte: `&`, `#` and `=` would end the value,
    /// `+` would reach the app as a space (the apps read the value as a web form does), `%` would start a code, and a
    /// new line, a quote, an emoji and a space are no characters of a link. The bug that this catches: an encoding of
    /// URLComponents' own, which leaves `+` and `&`, so a step "press + then Save & close" reaches the agent cut or
    /// changed. The value comes back whole, and the link names no folder (`folder`, `path`), which the Claude app
    /// would ask the owner to confirm.
    @Test func thePromptGoesWholeAsOneValue() throws {
        let prompt = "Press + & then = for 100% #1\n\"Save\" it 😀 now"
        let encoded = "Press%20%2B%20%26%20then%20%3D%20for%20100%25%20%231%0A%22Save%22%20it%20%F0%9F%98%80%20now"
        #expect(DoItLink.press(.claude, prompt: prompt)
                == .open(try #require(URL(string: "claude://code/new?q=" + encoded))))
        #expect(DoItLink.press(.codex, prompt: prompt)
                == .open(try #require(URL(string: "codex://threads/new?prompt=" + encoded))))
        for app in DoItApp.allCases {
            guard case .open(let link) = DoItLink.press(app, prompt: prompt) else {
                Issue.record("\(app) gives no link")
                continue
            }
            let items = try #require(URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(items.map(\.name) == [app == .claude ? "q" : "prompt"])
            #expect(items.first?.value == prompt)
        }
    }

    /// **A prompt that the Claude app would cut is copied, and the app opens with an empty box** (the Claude app cuts its
    /// `q` at 14,336 UTF-16 units; the same limit for Codex). At 14,336 it goes in the link; at 14,337 it does not, and
    /// an emoji counts two, as the app's JavaScript counts it. Claude opens a new Claude Code session with no prompt;
    /// Codex, whose new chat needs a parameter, opens itself. The bug that this catches: a prompt cut at its end, whose
    /// lost lines are the rules and the last steps, or a count by characters, which lets a prompt with emoji through.
    @Test func aPromptTooLongForTheLinkIsCopiedAndTheAppOpensEmpty() throws {
        let fits = String(repeating: "a", count: DoItLink.longest)
        #expect(DoItLink.longest == 14_336)
        #expect(DoItLink.press(.claude, prompt: fits) == .open(try #require(URL(string: "claude://code/new?q=" + fits))))
        #expect(DoItLink.press(.codex, prompt: fits)
                == .open(try #require(URL(string: "codex://threads/new?prompt=" + fits))))
        let empty = try #require(URL(string: "claude://code/new"))
        for long in [fits + "a", String(repeating: "a", count: DoItLink.longest - 1) + "😀"] {
            #expect(DoItLink.press(.claude, prompt: long) == .copyThenOpen(empty))
            #expect(DoItLink.press(.codex, prompt: long) == .copyThenOpen(nil))
        }
    }
}
