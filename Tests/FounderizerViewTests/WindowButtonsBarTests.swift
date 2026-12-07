import AppKit
import SwiftUI
import Testing
@testable import Founderizer

/// **The window's three buttons stand on the middle line of a view's bar while it shows, and go back when it goes**
/// (`windowButtonsCentred(onBarOfHeight:leading:)`; the first run's bar of the Signal look, 29 November 2026, has Back
/// after the buttons, on one line with them, and the stills draw the close button 25 pt in from the window's left edge).
/// The bugs that these catch: the window's own band and the bar move the buttons in turn, and the band wins; AppKit's
/// layout after a resize puts them back at its own place while the bar shows; the buttons stay on the bar's line after
/// the bar went; the buttons stay at AppKit's place across the window on the bar, or stay at the bar's after it went; a button drawn on the bar's line outside the title bar, where no
/// click reaches it; a zone of the pointer that stays where AppKit put the buttons, so that the pointer on a moved button
/// shows no symbols; and a bar at a zoom whose buttons stand on the middle line of the bar at 100 %.
@Suite(.serialized, .timeLimit(.minutes(10))) struct WindowButtonsBarTests {
    /// Whether the page shows its bar.
    @MainActor @Observable final class Shows {
        var bar: Bool
        init(bar: Bool) { self.bar = bar }
    }

    /// A page with a bar of 59 pt at its top while `shows.bar`, the close button's middle 25 pt in, in a window whose
    /// root has the app's band of 36 pt when `band`, as `FleetView` has.
    struct Page: View {
        let shows: Shows
        let band: Bool

        var body: some View {
            VStack(spacing: 0) {
                if shows.bar { Color.clear.frame(height: 59).windowButtonsCentred(onBarOfHeight: 59, leading: 25) }
                Color.clear
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .modifier(Band(on: band))
        }
    }

    private struct Band: ViewModifier {
        let on: Bool

        @ViewBuilder func body(content: Content) -> some View {
            if on { content.windowButtonsCentred(inBand: FleetSpace.lights) } else { content }
        }
    }

    struct Seen: Sendable {
        /// The middle of the close button from the window's top, in points, at each step.
        var middles: [String: Double] = [:]
        /// The middle of the close button from the window's left edge, in points, at each step.
        var lefts: [String: Double] = [:]
        /// From the close button's middle to the next button's, in points, at each step.
        var spacings: [String: Double] = [:]
        /// At each step, whether the button's hit area moved with it: the button is wholly inside each view that holds
        /// it, and a click at its middle reaches it.
        var reached: [String: Bool] = [:]
        /// At each step, whether a zone of the pointer of the buttons' size (a tracking area of the button or of a view
        /// that holds it, less than three buttons high) covers the button's middle, where the pointer shows the
        /// buttons' symbols. A zone of the whole window or of its title bar says nothing of the buttons.
        var hover: [String: Bool] = [:]
    }

    /// The bar and the window's band come into the window together, and the bar holds, the close button 25 pt in with
    /// AppKit's own distance to the next button; a resize keeps the buttons there; when the bar goes they stand on the
    /// band's line again (18 pt) at AppKit's place across the window, and on the bar's when it comes again. AppKit's own
    /// place is a window of the same title bar with no ask.
    @Test func theBarHoldsOverTheWindowsBandThroughAResizeAndTheBandComesBackWhenItGoes() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            var seen = Seen()
            let plain = ViewHost.window(showing: NSView(), size: Self.size, titleBar: true)
            try Self.read("appkit", until: nil, in: plain, into: &seen)
            ViewHost.close(plain)
            let shows = Shows(bar: true)
            let window = Self.window(Page(shows: shows, band: true), zoom: 1)
            defer { ViewHost.close(window) }
            try Self.read("first", until: 29.5, in: window, into: &seen)
            try Self.resize(window, to: NSSize(width: 1000, height: 640))
            try Self.read("resized", until: nil, in: window, into: &seen)
            shows.bar = false
            try Self.read("gone", until: 18, in: window, into: &seen)
            shows.bar = true
            try Self.read("again", until: 29.5, in: window, into: &seen)
            return seen
        }
        for step in ["first", "resized", "again"] {
            let middle = try #require(seen.middles[step])
            #expect(abs(middle - 29.5) <= 0.501, "\(step): the close button's middle is on the bar's (\(middle) pt down)")
        }
        let gone = try #require(seen.middles["gone"])
        #expect(abs(gone - 18) <= 0.501, "gone: the close button's middle is on the band's again (\(gone) pt down)")
        let appkit = try #require(seen.lefts["appkit"]), spacing = try #require(seen.spacings["appkit"])
        #expect(abs(appkit - 25) > 2, "AppKit's own place across the window is not the bar's (\(appkit) pt in)")
        for step in ["first", "resized", "again"] {
            let left = try #require(seen.lefts[step]), apart = try #require(seen.spacings[step])
            #expect(abs(left - 25) <= 0.501, "\(step): the close button's middle is 25 pt in (\(left) pt)")
            #expect(abs(apart - spacing) <= 0.501, "\(step): the buttons are AppKit's distance apart (\(apart), \(spacing))")
        }
        let goneLeft = try #require(seen.lefts["gone"])
        #expect(abs(goneLeft - appkit) <= 0.501, "gone: the close button is at AppKit's place across the window (\(goneLeft), \(appkit))")
        #expect(seen.reached == ["appkit": true, "first": true, "resized": true, "gone": true, "again": true],
                "a click at each place of the button reaches it")
        #expect(screen.stayedHis)
    }

    /// At 132 % the bar is 78 pt in the window's points, and the buttons stand on its middle line, the close button
    /// 25 × 132 % in, with the pointer's zone as at AppKit's own place; in a window with no band of its own, they go
    /// back to AppKit's own place, across the window too, when the bar goes, and stay there after a resize.
    @Test func aBarAtAZoomInAWindowWithNoBandGivesAppKitsOwnPlaceBackWhenItGoes() async throws {
        let zoom = 1.3225
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let shows = Shows(bar: false)
            let window = Self.window(Page(shows: shows, band: false), zoom: zoom)
            defer { ViewHost.close(window) }
            var seen = Seen()
            try Self.read("own", until: nil, in: window, into: &seen)
            let own = seen.middles["own"] ?? 0
            shows.bar = true
            try Self.read("bar", until: 59 * zoom / 2, in: window, into: &seen)
            shows.bar = false
            try Self.read("gone", until: own, in: window, into: &seen)
            try Self.resize(window, to: NSSize(width: 1000, height: 640))
            try Self.read("gone, resized", until: nil, in: window, into: &seen)
            return seen
        }
        let own = try #require(seen.middles["own"])
        let bar = try #require(seen.middles["bar"])
        #expect(abs(own - 59 * zoom / 2) > 2, "AppKit's own place is not the bar's line (\(own) pt down)")
        #expect(abs(bar - 59 * zoom / 2) <= 0.501, "the close button's middle is on the zoomed bar's (\(bar) pt down)")
        for step in ["gone", "gone, resized"] {
            let middle = try #require(seen.middles[step])
            #expect(abs(middle - own) <= 0.501, "\(step): the close button is at AppKit's own place (\(middle), \(own))")
        }
        let ownLeft = try #require(seen.lefts["own"]), barLeft = try #require(seen.lefts["bar"])
        #expect(abs(barLeft - 25 * zoom) <= 0.501, "the close button's middle is 25 pt in at the zoom (\(barLeft) pt)")
        #expect(abs((seen.spacings["bar"] ?? 0) - (seen.spacings["own"] ?? 0)) <= 0.501,
                "the buttons are AppKit's distance apart on the bar (\(seen.spacings))")
        for step in ["gone", "gone, resized"] {
            let left = try #require(seen.lefts[step])
            #expect(abs(left - ownLeft) <= 0.501, "\(step): the close button is at AppKit's place across the window (\(left), \(ownLeft))")
        }
        #expect(seen.reached["bar"] == true, "a click at the button on the zoomed bar reaches it")
        // AppKit's own place is the control: with no zone of a tracking area there, AppKit shows the symbols another way
        #expect(seen.hover["bar"] == seen.hover["own"] && seen.hover["gone"] == seen.hover["own"],
                "the pointer's zone covers the button as at AppKit's own place (\(seen.hover))")
        #expect(screen.stayedHis)
    }

    /// The window of a test: the app's title bar over the page, at the zoom given.
    @MainActor private static func window(_ page: Page, zoom: CGFloat) -> NSWindow {
        let host = NSHostingView(rootView: page.environment(\.viewZoom, zoom))
        host.sizingOptions = []
        return ViewHost.window(showing: host, size: size, titleBar: true)
    }

    /// The Signal preview's window.
    private static let size = NSSize(width: 1184, height: 740)

    /// A resize of the window, as a drag of its edge ends: AppKit lays its title bar out again.
    @MainActor private static func resize(_ window: NSWindow, to size: NSSize) throws {
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
        try frameView(of: window).layoutSubtreeIfNeeded()
    }

    /// The close button at this step: after the app has run until its middle is `expected`, or, with nothing to wait
    /// for (a resize, AppKit's own place), after AppKit's own layout and a short turn of the app, so that a layout of
    /// AppKit's that comes after the step is in the reading.
    @MainActor private static func read(_ step: String, until expected: Double?, in window: NSWindow,
                                        into seen: inout Seen) throws {
        if let expected {
            ViewHost.turn(10) { (try? Self.close(in: window)).map { abs($0.middle - expected) <= 0.501 } ?? false }
        } else {
            try Self.frameView(of: window).layoutSubtreeIfNeeded()
            ViewHost.turn(0.5)
        }
        let button = try Self.close(in: window)
        seen.middles[step] = button.middle
        seen.lefts[step] = button.left
        seen.spacings[step] = button.spacing
        seen.reached[step] = button.reached
        seen.hover[step] = button.hover
    }

    @MainActor private static func frameView(of window: NSWindow) throws -> NSView {
        guard let view = window.contentView?.superview else { throw ViewHost.Missing(description: "the window's frame view") }
        return view
    }

    /// The close button's middle from the window's top and from its left edge, the distance to the next button's
    /// middle, whether its hit area is where it draws, and whether a zone of the pointer covers its middle.
    @MainActor private static func close(in window: NSWindow) throws
        -> (middle: Double, left: Double, spacing: Double, reached: Bool, hover: Bool) {
        guard let button = window.standardWindowButton(.closeButton),
              let next = window.standardWindowButton(.miniaturizeButton) else {
            throw ViewHost.Missing(description: "the window's close and minimize buttons")
        }
        let nextFrame = next.convert(next.bounds, to: nil)
        let root = try Self.frameView(of: window)
        let frame = button.convert(button.bounds, to: nil)
        let middle = NSPoint(x: frame.midX, y: frame.midY)
        var inside = true
        var hover = false
        for view in sequence(first: button as NSView, next: \.superview) {
            if view !== button, view !== root {
                inside = inside && view.convert(view.bounds, to: nil).insetBy(dx: -0.01, dy: -0.01).contains(frame)
            }
            for area in view.trackingAreas {
                let zone = view.convert(area.options.contains(.inVisibleRect) ? view.visibleRect : area.rect, to: nil)
                if zone.height < 3 * frame.height, zone.contains(middle) { hover = true }
            }
            if view === root { break }
        }
        let hit = root.hitTest(middle)
        let reached = inside && (hit.map { $0 === button || $0.isDescendant(of: button) } ?? false)
        return (Double(window.frame.height - frame.midY), Double(frame.midX), Double(nextFrame.midX - frame.midX), reached,
                hover)
    }
}
