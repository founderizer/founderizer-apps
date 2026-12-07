import AppKit
import SwiftUI

extension View {
    /// **The window's three buttons stand in the middle of the band over the panes** (the margins of 30 October 2026, row
    /// 1, with the owner's crop: the sidebar's Search and + touched the window's top edge). The band is
    /// `FleetSpace.lights` high, and what stands in it — these buttons, the sidebar's two circles, a notice and its button —
    /// has its centre on the band's middle line: 18 pt from the window's top at 100 %, and `band` / 2 at a zoom. AppKit put
    /// the buttons of a hidden title bar 4 pt higher, on a line of their own.
    ///
    /// `band` is the band's height in the window's own points: `FleetSpace.lights` times the zoom the window is drawn at.
    /// It is the window's own band, for the root of a window's content; a bar of a view inside it holds over it while
    /// that view shows (`windowButtonsCentred(onBarOfHeight:)`).
    func windowButtonsCentred(inBand band: CGFloat) -> some View {
        background(WindowButtonsPlacement(band: band, leading: nil, bar: false))
    }

    /// **The window's three buttons on the middle line of a bar at the window's top edge, while this view shows** (the
    /// first run's bar of the Signal look, 29 November 2026: Back after the buttons, on one line with them). `height` is
    /// the bar's height in the view's own points; at a zoom the bar is that times the zoom (`viewZoom`), and so is the
    /// line. While the view shows, its bar holds over the window's band (`windowButtonsCentred(inBand:)`), through a
    /// resize, full screen and back, and a change of the window's look; when it goes, the buttons go back to the band's
    /// middle line, or to AppKit's own place in a window with no band. No element and no word: the window's own buttons
    /// move with their hit areas, and keep their hover, their click and the zoom button's menu.
    ///
    /// `leading` is the close button's middle from the window's left edge, in the view's own points (times the zoom, as
    /// the bar), with the other two at AppKit's own distance from it: the Signal stills draw it 25 pt in (24.75 pt in
    /// each still at 2x). With none, the buttons keep AppKit's own place across the window. When the view goes, they
    /// go back to AppKit's place across the window too.
    func windowButtonsCentred(onBarOfHeight height: CGFloat, leading: CGFloat? = nil) -> some View {
        modifier(WindowButtonsOnBar(height: height, leading: leading))
    }
}

/// The bar's height and the close button's middle in the window's own points: the view's at the zoom the window is
/// drawn at.
private struct WindowButtonsOnBar: ViewModifier {
    let height: CGFloat
    let leading: CGFloat?
    @Environment(\.viewZoom) private var zoom

    func body(content: Content) -> some View {
        content.background(WindowButtonsPlacement(band: height * zoom, leading: leading.map { $0 * zoom }, bar: true))
    }
}

/// **One view's ask for the line of its window's buttons**: while the view is in a window, its ask is in that window's
/// `WindowButtonsBands`, which places the buttons; when the view leaves the window, its ask goes.
private struct WindowButtonsPlacement: NSViewRepresentable {
    let band: CGFloat
    let leading: CGFloat?
    let bar: Bool

    func makeNSView(context: Context) -> Placer { Placer(band: band, leading: leading, bar: bar) }
    func updateNSView(_ view: Placer, context: Context) { view.place(band: band, leading: leading) }
    static func dismantleNSView(_ view: Placer, coordinator: ()) { view.leave() }

    final class Placer: NSView {
        private var band: CGFloat
        private var leading: CGFloat?
        private let bar: Bool
        /// The window that holds this view's ask.
        private weak var asked: NSWindow?

        init(band: CGFloat, leading: CGFloat?, bar: Bool) {
            self.band = band
            self.leading = leading
            self.bar = bar
            super.init(frame: .zero)
        }

        func place(band: CGFloat, leading: CGFloat?) {
            guard band != self.band || leading != self.leading else { return }
            self.band = band
            self.leading = leading
            ask()
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window !== asked else { return }
            leave()
            ask()
        }

        private func ask() {
            guard let window else { return }
            asked = window
            WindowButtonsBands.of(window).ask(ObjectIdentifier(self), band: band, leading: leading, bar: bar)
        }

        /// Also when the view leaves its window (`viewDidMoveToWindow` with no window).
        func leave() {
            guard let window = asked else { return }
            asked = nil
            WindowButtonsBands.existing(window)?.withdraw(ObjectIdentifier(self))
        }
    }
}

/// **The asks of one window's views, and the one line of its buttons that they give.** The last bar that shows holds
/// (`windowButtonsCentred(onBarOfHeight:leading:)`), and with none the window's band (`windowButtonsCentred(inBand:)`);
/// so the two never move the buttons in turn, whichever came into the window first. When the last ask goes, the buttons
/// go back to AppKit's own place, taken before the first move; when a bar that moved them across the window goes, the
/// band puts them back at AppKit's place across it.
///
/// Puts the title bar as high as the band, at the window's top, and each of the three buttons in its middle, and puts
/// them there again whenever AppKit lays the title bar out again (AppKit moves them back after a resize, a zoom of the
/// window and a new title) and after a change of the window's look. The title bar stays clear: a click on the band
/// reaches the page under it, as before. In full screen the system shows the buttons in its own bar, and nothing here touches them; they
/// are placed again when the window comes back.
@MainActor private final class WindowButtonsBands {
    private static var all: [ObjectIdentifier: WindowButtonsBands] = [:]
    private static let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    /// The window's own, made at its first ask. A window that went leaves its entry until the next window asks.
    static func of(_ window: NSWindow) -> WindowButtonsBands {
        if let bands = existing(window) { return bands }
        for gone in all.values where gone.window == nil { gone.stop() }
        let bands = WindowButtonsBands(window)
        all[ObjectIdentifier(window)] = bands
        return bands
    }

    static func existing(_ window: NSWindow) -> WindowButtonsBands? {
        guard let bands = all[ObjectIdentifier(window)], bands.window === window else { return nil }
        return bands
    }

    private struct Ask {
        let view: ObjectIdentifier
        var band: CGFloat
        /// The close button's middle from the window's left edge; none: AppKit's own place across the window.
        var leading: CGFloat?
        var bar: Bool
    }

    /// AppKit's own title bar: its height, and each button's place in it.
    private struct Own {
        let height: CGFloat
        let origins: [NSWindow.ButtonType: NSPoint]
    }

    private weak var window: NSWindow?
    /// In the order in which the views came.
    private var asks: [Ask] = []
    private var own: Own?
    /// A bar moved the buttons across the window, and AppKit's place across it is still to come back.
    private var movedAcross = false
    private var observers: [NSObjectProtocol] = []
    private var look: NSKeyValueObservation?
    /// While this sets the frames: their notices come back at once, and change nothing more.
    private var placing = false

    private init(_ window: NSWindow) {
        self.window = window
        follow(window)
    }

    func ask(_ view: ObjectIdentifier, band: CGFloat, leading: CGFloat?, bar: Bool) {
        if let index = asks.firstIndex(where: { $0.view == view }) {
            // the whole ask, its bar too: a new placer at the address of one whose ask stayed takes none of the old
            // one's (the code readers of 2 December 2026)
            asks[index].band = band
            asks[index].leading = leading
            asks[index].bar = bar
        } else {
            asks.append(Ask(view: view, band: band, leading: leading, bar: bar))
        }
        place()
    }

    func withdraw(_ view: ObjectIdentifier) {
        asks.removeAll { $0.view == view }
        place()
    }

    /// The ask that holds: the last bar's, or else the window's own band.
    private var holding: Ask? { asks.last(where: \.bar) ?? asks.last }

    /// The window's resizes, its return from full screen, its move to a screen of another scale (the buttons stand on
    /// whole pixels of that screen), its look, and AppKit's own layout of its title bar.
    private func follow(_ window: NSWindow) {
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, of object: AnyObject) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.place() }
            })
        }
        for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification,
                     NSWindow.didExitFullScreenNotification, NSWindow.didChangeBackingPropertiesNotification] {
            watch(name, of: window)
        }
        look = window.observe(\.effectiveAppearance) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.place() }
        }
        guard let container = Self.container(of: window) else { return }
        // AppKit's own layout of the title bar, which follows none of the window's notifications (a new title).
        container.postsFrameChangedNotifications = true
        watch(NSView.frameDidChangeNotification, of: container)
        for kind in Self.kinds {
            guard let button = window.standardWindowButton(kind) else { continue }
            button.postsFrameChangedNotifications = true
            watch(NSView.frameDidChangeNotification, of: button)
        }
    }

    /// The view that holds the title bar, at the top of the window's frame view.
    private static func container(of window: NSWindow) -> NSView? {
        window.standardWindowButton(.closeButton)?.superview?.superview
    }

    private func place() {
        guard !placing else { return }
        placing = true
        defer { placing = false }
        guard let window else { return stop() }
        guard !window.styleMask.contains(.fullScreen), let container = Self.container(of: window),
              container.superview === window.contentView?.superview else {
            // AppKit's place comes back after full screen; a window with no title bar has nothing to give back
            if holding == nil, own == nil { stop() }
            return
        }
        if let holding {
            // AppKit's own place, before the first move of this window's asks
            if own == nil { own = Self.own(of: window, container) }
            put(holding, in: window, container)
        } else {
            if let own { Self.put(back: own, in: window, container) }
            stop()
        }
    }

    private static func own(of window: NSWindow, _ container: NSView) -> Own {
        var origins: [NSWindow.ButtonType: NSPoint] = [:]
        for kind in kinds { if let button = window.standardWindowButton(kind) { origins[kind] = button.frame.origin } }
        return Own(height: container.frame.height, origins: origins)
    }

    /// Each frame is set only where it differs, so the notices of the frames set here end at once. The title bar is
    /// the band's height in whole points; each button's top is the band's middle less half the button, on the
    /// screen's own pixels (at 115 % the band's middle is 20.7 pt down). The title bar's height takes the buttons'
    /// hit areas down with them: a button outside it would draw, and no click would reach it.
    ///
    /// Across the window: the close button's middle at the ask's `leading`, on the screen's pixels, and the other two at
    /// AppKit's own distance from it; with no `leading`, AppKit's own place, put back once after a bar that moved them.
    private func put(_ ask: Ask, in window: NSWindow, _ container: NSView) {
        let height = ask.band.rounded(.up)
        let pixel = max(window.backingScaleFactor, 1)
        func onPixels(_ value: CGFloat) -> CGFloat { (value * pixel).rounded() / pixel }
        let close = window.standardWindowButton(.closeButton)
        // the close button's left edge, in the window's points
        let left = ask.leading.flatMap { leading in close.map { onPixels(leading - $0.frame.width / 2) } }
        let own = self.own, back = movedAcross
        Self.move(window, container, height: height) { kind, button in
            let top = onPixels((ask.band - button.frame.height) / 2)
            // The title bar's own points run up from its bottom edge.
            let y = height - top - button.frame.height
            var x = button.frame.minX
            if let left, let holder = button.superview, let mine = own?.origins[kind],
               let first = own?.origins[.closeButton] {
                x = holder.convert(NSPoint(x: left, y: 0), from: nil).x + mine.x - first.x
            } else if back, let mine = own?.origins[kind] {
                x = mine.x
            }
            return NSPoint(x: x, y: y)
        }
        movedAcross = left != nil
    }

    private static func put(back own: Own, in window: NSWindow, _ container: NSView) {
        move(window, container, height: own.height) { kind, button in own.origins[kind] ?? button.frame.origin }
    }

    /// The title bar at the window's top, `height` high, and each button at the origin that `to` gives. **The pointer's
    /// zones follow a button that moved**: each view from the buttons up to the window's frame view lays its tracking
    /// areas out again, so that the symbols that the pointer shows in the buttons come where they stand now. AppKit does
    /// that by itself only for a view whose own frame changed, and a zone that a view over the buttons keeps for them
    /// would stay at their old place.
    private static func move(_ window: NSWindow, _ container: NSView, height: CGFloat,
                             to origin: (NSWindow.ButtonType, NSButton) -> NSPoint) {
        var moved = false
        let frame = NSRect(x: 0, y: window.frame.height - height, width: window.frame.width, height: height)
        if container.frame != frame {
            container.frame = frame
            moved = true
        }
        var buttons: [NSButton] = []
        for kind in kinds {
            guard let button = window.standardWindowButton(kind) else { continue }
            buttons.append(button)
            let place = origin(kind, button)
            if button.frame.origin != place {
                button.setFrameOrigin(place)
                moved = true
            }
        }
        guard moved, let holder = buttons.first?.superview else { return }
        for button in buttons { button.updateTrackingAreas() }
        // the views that hold the buttons, up to the window's frame view
        for view in sequence(first: holder, next: \.superview) {
            view.updateTrackingAreas()
            if view === container.superview { break }
        }
    }

    /// When no view asks any more, or the window is gone.
    private func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        look?.invalidate()
        look = nil
        if let entry = Self.all.first(where: { $0.value === self }) { Self.all.removeValue(forKey: entry.key) }
    }
}
