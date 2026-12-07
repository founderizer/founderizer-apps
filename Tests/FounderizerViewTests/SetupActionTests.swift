import AppKit
import FleetCore
import Foundation
import Observation
import SwiftUI
import Testing
@testable import Founderizer

/// **A step's way on stays in view** (`SetupAction`, `SetupActionBar`): under the step while it fits, and at the
/// window's bottom while it scrolls, drawn once.
@Suite(.serialized, .timeLimit(.minutes(10))) struct SetupActionTests {
    /// What the test's step holds: its height, and whether its button shows.
    @MainActor @Observable final class Step {
        var tall = false
        var shows = false
    }

    private struct Page: View {
        let step: Step
        var body: some View {
            SetupPage {
                VStack(spacing: SetupMetrics.gap) {
                    Text(verbatim: "A step").frame(height: step.tall ? 1600 : 40)
                    SetupAction { if step.shows { Button { } label: { Text(verbatim: "Continue") } } }
                }
            }
        }
    }

    /// **A button that comes while its step scrolls shows**: a step that held no button when it began to scroll (a
    /// button that shows only while it can be pressed) had kept no room for one, and its button then never showed,
    /// above or below the page's fold. A bug here: the page's one way on is out of his reach.
    @Test func aButtonThatComesWhileItsStepScrollsShows() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> Bool in
            let step = Step(), size = NSSize(width: 800, height: 600)
            let host = NSHostingView(rootView: Page(step: step).preferredColorScheme(.dark)
                .frame(width: size.width, height: size.height))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: size)
            defer { ViewHost.close(window) }
            ViewHost.turn(0.5)
            step.tall = true
            ViewHost.turn(0.5)
            step.shows = true
            return try ViewHost.middle(of: "Continue", in: window, seconds: 10) != nil
        }
        #expect(screen.stayedHis)
        #expect(seen, "the button never showed")
    }
}
