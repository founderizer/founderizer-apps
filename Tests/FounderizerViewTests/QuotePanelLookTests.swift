import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **The Quote pill and the inline reply show their words whole at every step of View › Bigger** (the owner, 3 December
/// 2026, of the pill over his selected chat words, which read "Quot" over "e": "completely unacceptable, fix"). Each
/// panel is the one that the app opens (`QuoteController.pillPanel`, `popoverPanel`), off every screen and clear, read
/// by the Mac's text recognition as a person reads it. A panel that gives its view less room than its words breaks the
/// word over two lines or cuts the line at its right edge, and the reading does not find them.
@Suite(.serialized, .timeLimit(.minutes(10))) struct QuotePanelLookTests {
    @Test func bothPanelsShowTheirWordsWholeAtEveryZoom() async throws {
        let (missed, screen) = try await ViewHost.onMainLoop(limit: 120) { () throws -> [String] in
            var missed: [String] = []
            for zoom in ViewZoom.steps.map({ CGFloat($0) }) {
                let pill = QuoteController.pillPanel(zoom: zoom, store: nil, press: {}, place: Self.offEveryScreen)
                missed += try Self.look("Quote", in: pill, as: "quote-pill-\(Int(zoom * 100)).png")
                    .map { "the pill at \(zoom): \($0)" }
                let reply = QuoteController.popoverPanel(excerpt: "Default to annual billing", width: 440, zoom: zoom,
                                                         store: nil, onCommit: { _ in }, onCancel: {},
                                                         place: Self.offEveryScreen)
                // the hint line's end: the right side of the panel, and its last line
                let name = "quote-reply-\(Int(zoom * 100)).png"
                missed += try Self.look("Leave blank to quote only", in: reply, as: name)
                    .map { "the inline reply at \(zoom): \($0)" }
            }
            return missed
        }
        #expect(missed.isEmpty, "what a panel did not show whole: \(missed)")
        #expect(screen.stayedHis)
    }

    /// Far from every screen, as the windows of `ViewHost`.
    static func offEveryScreen(_ size: NSSize) -> NSPoint { NSPoint(x: -40000, y: -40000) }

    /// What `panel`, clear and shown off every screen, does not show whole: `words`, or nothing. The panel goes at
    /// the end. Its picture is `name` in the folder of `FOUNDERIZER_PICTURES`, when a run names one.
    @MainActor static func look(_ words: String, in panel: QuotePanel, as name: String) throws -> [String] {
        panel.isReleasedWhenClosed = false
        panel.alphaValue = 0
        panel.orderFront(nil)
        defer {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        ViewHost.turn(0.2)
        var missed: [String] = []
        if try ViewHost.middle(of: words, in: panel, seconds: 5) == nil { missed.append(words) }
        try ViewHost.picture(of: panel, as: name)
        return missed
    }
}
