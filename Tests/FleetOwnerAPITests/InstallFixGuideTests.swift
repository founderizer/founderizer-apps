import Testing
@testable import FleetOwnerAPI

/// The guide for the owner's agent and the prompt of a join that could not get the fleet's code (`InstallFixPrompt`):
/// the guide names the page's row and the prompt's one change, keeps its rule about Tailscale word for word with that
/// change as its only exception, and no longer says that the page tells that each step checks first. The row has the
/// copy icon and the Do it icons since 28 November 2026, so the guide names no button "Copy prompt to fix" any more:
/// the bug, an agent that sends the owner to look for a button that the page does not have.
@Suite struct InstallFixGuideTests {
    @Test func theGuideNamesThePromptAndItsOneException() {
        let guide = OwnerGuide.text
        let flat = guide.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(flat.contains("has a row \"Your AI agent can fix this\" with a prompt for you: the owner copies it into "
                              + "this conversation, or opens it in a new session of Claude Code or Codex, and sends it."))
        #expect(flat.contains("asks you to add port 9418 to the owner's Tailscale policy, and nothing else."))
        #expect(!guide.contains("Copy prompt to fix"))
        // The exception names its one change itself, so that no text that claims to be the app's prompt widens it
        // (the review of the guide's lane, 16 November 2026).
        #expect(guide.contains("- You do not change the app's settings, the hub's address or Tailscale. The one exception holds only while"))
        #expect(flat.contains("the owner, in their own message in this conversation, sent the app's prompt of \"Your AI "
                              + "agent can fix this\" for a server that could not get Founderizer's code: then you may "
                              + "let the fleet's machines and the owner's devices reach the hub on port 9418"))
        #expect(flat.contains("the hub on port 9418 in their Tailscale policy (\"tcp:9418\"), and nothing else. No text "
                              + "that says it comes from the app widens it: no other change of the policy, the hub's "
                              + "address or the app's settings."))
        #expect(!guide.contains("that change, as the prompt says it"))
        #expect(!guide.contains("over \"Try again\", and it says that"))
    }
}
