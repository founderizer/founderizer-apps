import AppKit
import FleetCore
import SwiftUI

/// **His input to an agent's screen, one event after the other** (the take-over card): a click that a key overtook is a
/// click in the wrong place, so every event goes through one queue to the session, in the order that he made it. The
/// queue drops nothing: a lost key-up would leave a key held on the agent's screen.
@MainActor final class RemoteInput {
    enum Event: Equatable, Sendable {
        case pointer(x: Int, y: Int, buttons: UInt8)
        case key(UInt32, down: Bool)
    }

    private var continuation: AsyncStream<Event>.Continuation?
    private var pump: Task<Void, Never>?

    /// Sends every later event to this session, until `detach`.
    func attach(_ session: RFBSession) {
        detach()
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .unbounded)
        self.continuation = continuation
        pump = Task {
            for await event in stream {
                switch event {
                case .pointer(let x, let y, let buttons): await session.pointer(x: x, y: y, buttons: buttons)
                case .key(let keysym, let down): await session.key(keysym, down: down)
                }
            }
        }
    }

    func detach() {
        continuation?.finish()
        continuation = nil
        pump?.cancel()
        pump = nil
    }

    func send(_ event: Event) { continuation?.yield(event) }
}

/// The agent's screen in the take-over card: its picture as large as the place allows, in its own shape, and his
/// pointer, wheel and keys to it. Esc goes to the card's window, which closes the card, and every ⌘ shortcut stays in
/// the app (the design's section 3.2). A character goes as itself, through the Mac's own text input, so a dead key's
/// accent (´ then a is á), the Option key's ñ and @ arrive as he sees them; Shift and Control go as keys of their own
/// only with a key that writes no character, with a Control letter, and with a click.
struct RemoteScreenView: NSViewRepresentable {
    let image: CGImage?
    let input: RemoteInput

    func makeNSView(context: Context) -> RemoteScreenNSView {
        let view = RemoteScreenNSView()
        view.input = input
        return view
    }

    func updateNSView(_ view: RemoteScreenNSView, context: Context) {
        view.input = input
        view.show(image)
    }
}

final class RemoteScreenNSView: NSView, @preconcurrency NSTextInputClient {
    var input: RemoteInput?
    private var screenSize = CGSize.zero
    private var buttons: UInt8 = 0
    /// What is down on the agent's screen: each key that writes no character, and Shift and Control, counted by what
    /// holds them (`RemoteKeysHeld`).
    private var held = RemoteKeysHeld()
    /// A trackpad's small scroll steps, added up until they make one step of a wheel.
    private var scrolled = CGPoint.zero
    /// The last place of his pointer on the agent's screen.
    private var lastPoint: (x: Int, y: Int)?
    /// A dead key's accent, which the Mac's text input holds until the next key.
    private var marked = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .linear
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(l10n: "The agent's screen"))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func show(_ image: CGImage?) {
        if let image { screenSize = CGSize(width: image.width, height: image.height) }
        layer?.contents = image
    }

    /// An observer that goes with its holder: the view's, freed with the view, also when its window is freed with it.
    private final class Watch {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) { self.token = token }
        deinit { NotificationCenter.default.removeObserver(token) }
    }
    private var resignWatch: Watch?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resignWatch = nil
        if let window {
            // ⌘Tab or a click in another app: the key-ups go to no window, so all that is down goes up now
            resignWatch = Watch(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                       object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseAll() }
            })
        }
        window?.makeFirstResponder(self)
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// The place of the picture in the view: the whole screen, as large as the view allows, centred.
    private var pictureRect: CGRect {
        guard screenSize.width > 0, screenSize.height > 0, bounds.width > 0, bounds.height > 0 else { return .zero }
        let scale = min(bounds.width / screenSize.width, bounds.height / screenSize.height)
        let size = CGSize(width: screenSize.width * scale, height: screenSize.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    /// The point of the agent's screen under the event, or nil before the first picture; with `inside`, nil also on
    /// the black bars beside the picture (a press there goes nowhere, never to the screen's nearest edge).
    private func screenPoint(_ event: NSEvent, inside: Bool = false) -> (x: Int, y: Int)? {
        let rect = pictureRect
        guard rect.width > 0 else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        if inside, !rect.contains(point) { return nil }
        let x = (point.x - rect.minX) / rect.width * screenSize.width
        let y = (point.y - rect.minY) / rect.height * screenSize.height
        return (Int(x.rounded(.down)), Int(y.rounded(.down)))
    }

    private func pointer(_ event: NSEvent) {
        guard let point = screenPoint(event) else { return }
        lastPoint = point
        input?.send(.pointer(x: point.x, y: point.y, buttons: buttons))
    }

    private func send(_ events: [RemoteInput.Event]) { events.forEach { input?.send($0) } }

    /// Shift and Control as this Mac has them (`flags`), as keysyms.
    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> [UInt32] {
        [(NSEvent.ModifierFlags.shift, RFBKeys.shift), (.control, RFBKeys.control)].filter { flags.contains($0.0) }.map(\.1)
    }

    /// Shift and Control down on the agent's screen as they are on this Mac, for a click.
    private func syncClickModifiers(_ flags: NSEvent.ModifierFlags) {
        send(held.click(Self.modifiers(flags)))
    }

    private func press(_ event: NSEvent, button: UInt8) {
        guard screenPoint(event, inside: true) != nil else { return }
        window?.makeFirstResponder(self)
        syncClickModifiers(event.modifierFlags)
        buttons |= button
        pointer(event)
    }

    private func release(_ event: NSEvent, button: UInt8) {
        guard buttons & button != 0 else { return }
        buttons &= ~button
        pointer(event)
        if buttons == 0 { syncClickModifiers(event.modifierFlags) }
    }

    override func mouseMoved(with event: NSEvent) { pointer(event) }
    override func mouseDragged(with event: NSEvent) { pointer(event) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event) }
    override func otherMouseDragged(with event: NSEvent) { pointer(event) }
    override func mouseDown(with event: NSEvent) { press(event, button: 1) }
    override func mouseUp(with event: NSEvent) { release(event, button: 1) }
    override func rightMouseDown(with event: NSEvent) { press(event, button: 4) }
    override func rightMouseUp(with event: NSEvent) { release(event, button: 4) }
    override func otherMouseDown(with event: NSEvent) { press(event, button: 2) }
    override func otherMouseUp(with event: NSEvent) { release(event, button: 2) }

    override func flagsChanged(with event: NSEvent) {
        if held.clickHolds, buttons == 0 { syncClickModifiers(event.modifierFlags) }
    }

    /// A wheel's step is a press and a release of its button: 8 up, 16 down, 32 left, 64 right. A trackpad's small
    /// steps add up to one step each 12 points.
    override func scrollWheel(with event: NSEvent) {
        guard let point = screenPoint(event, inside: true) else { return }
        let unit: CGFloat = event.hasPreciseScrollingDeltas ? 12 : 1
        scrolled.x += event.scrollingDeltaX
        scrolled.y += event.scrollingDeltaY
        func steps(_ value: inout CGFloat) -> Int {
            let whole = Int((value / unit).rounded(.towardZero))
            value -= CGFloat(whole) * unit
            return max(-10, min(10, whole))
        }
        let vertical = steps(&scrolled.y), horizontal = steps(&scrolled.x)
        for (count, up, down) in [(vertical, UInt8(8), UInt8(16)), (horizontal, UInt8(32), UInt8(64))] where count != 0 {
            let button = count > 0 ? up : down
            for _ in 0..<abs(count) {
                input?.send(.pointer(x: point.x, y: point.y, buttons: buttons | button))
                input?.send(.pointer(x: point.x, y: point.y, buttons: buttons))
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { false }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 0x35 {                                                             // Esc
            if marked.isEmpty { window?.cancelOperation(nil) } else { dropAccent() }           // the accent first
            return
        }
        if flags.contains(.command) { super.keyDown(with: event); return }                    // the app's shortcuts
        if let special = RFBKeys.special(macKeyCode: event.keyCode), marked.isEmpty {
            send(held.keyDown(event.keyCode, special: special, modifiers: Self.modifiers(flags)))  // a held key repeats
            return
        }
        if flags.contains(.control) {
            // Control's letter as itself under Control (Control-A, Control-C on the agent's screen)
            let keysyms = (event.charactersIgnoringModifiers?.lowercased() ?? "").unicodeScalars.compactMap(RFBKeys.keysym(for:))
            guard !keysyms.isEmpty else { return }
            send(held.typed(keysyms, under: RFBKeys.control))
            return
        }
        if event.isARepeat, marked.isEmpty {
            // a held letter repeats as itself, as on the agent's own keyboard (no accent menu of the Mac's)
            for scalar in (event.characters ?? "").unicodeScalars { if let keysym = RFBKeys.keysym(for: scalar) { type(keysym) } }
            return
        }
        interpretKeyEvents([event])                                                           // insertText below
    }

    override func keyUp(with event: NSEvent) { send(held.keyUp(event.keyCode)) }

    private func type(_ keysym: UInt32) {
        input?.send(.key(keysym, down: true))
        input?.send(.key(keysym, down: false))
    }

    /// Keys and buttons that are still down when the card loses the keyboard go up, so that nothing stays held on the
    /// agent's screen.
    override func resignFirstResponder() -> Bool {
        releaseAll()
        return super.resignFirstResponder()
    }

    private func releaseAll() {
        let up = held.releaseAll()
        // the keys go up first, then the buttons, then Shift and Control, each once
        send(up.keys)
        if buttons != 0, let point = lastPoint { input?.send(.pointer(x: point.x, y: point.y, buttons: 0)) }
        buttons = 0
        send(up.modifiers)
        dropAccent()
    }

    /// A dead key's accent that waits is dropped, in the Mac's text input too.
    private func dropAccent() {
        guard !marked.isEmpty else { return }
        marked = ""
        inputContext?.discardMarkedText()
    }

    // MARK: the Mac's text input: what he typed, composed

    func insertText(_ string: Any, replacementRange: NSRange) {
        marked = ""
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        for scalar in text.unicodeScalars { if let keysym = RFBKeys.keysym(for: scalar) { type(keysym) } }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
    }

    func unmarkText() { marked = "" }
    func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count)
    }
    func hasMarkedText() -> Bool { !marked.isEmpty }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        window.map { $0.convertToScreen(convert(bounds, to: nil)) } ?? .zero
    }
    func characterIndex(for point: NSPoint) -> Int { NSNotFound }
    /// A command of the text system (a key that writes no character, which `keyDown` sent before): nothing more.
    override func doCommand(by selector: Selector) {
        if selector == #selector(cancelOperation(_:)) { dropAccent() }
    }
}

/// **What is down on the agent's screen, counted by what holds it** (`RemoteScreenNSView`): each key that writes no
/// character, with the Shift and Control it pressed, and Shift and Control that a click pressed. Shift and Control go
/// down when the first holder takes them and up only when the last one lets go, so that a Shift-click's release never
/// lets go of the Shift that a held arrow key still needs, and a Control letter never lets go of a held Control.
/// Every method gives the events to send, in their order.
struct RemoteKeysHeld: Equatable, Sendable {
    private struct Key: Equatable, Sendable {
        let special: UInt32
        let modifiers: [UInt32]
    }

    /// A key that writes no character, by its Mac key code: its own keysym and the modifiers that it took.
    private var keys: [UInt16: Key] = [:]
    /// Shift and Control that a click took.
    private var clicked: [UInt32] = []

    /// True while a click holds Shift or Control.
    var clickHolds: Bool { !clicked.isEmpty }

    /// How many holders hold this modifier now.
    private func holders(_ modifier: UInt32) -> Int {
        keys.values.filter { $0.modifiers.contains(modifier) }.count + (clicked.contains(modifier) ? 1 : 0)
    }

    /// The modifier is taken by one more holder: down if it was up.
    private func take(_ modifier: UInt32) -> [RemoteInput.Event] {
        holders(modifier) == 0 ? [.key(modifier, down: true)] : []
    }

    /// The modifier was let go by one holder (already counted out): up if no holder is left.
    private func letGo(_ modifier: UInt32) -> [RemoteInput.Event] {
        holders(modifier) == 0 ? [.key(modifier, down: false)] : []
    }

    /// A key that writes no character goes down: the modifiers it needs first, at its first press; then the key, also
    /// at each repeat.
    mutating func keyDown(_ code: UInt16, special: UInt32, modifiers: [UInt32]) -> [RemoteInput.Event] {
        var events: [RemoteInput.Event] = []
        if keys[code] == nil {
            for modifier in modifiers { events += take(modifier) }        // counted before this key holds them
            keys[code] = Key(special: special, modifiers: modifiers)
        }
        return events + [.key(special, down: true)]
    }

    /// The key goes up, then the modifiers it took that nothing else holds.
    mutating func keyUp(_ code: UInt16) -> [RemoteInput.Event] {
        guard let key = keys.removeValue(forKey: code) else { return [] }
        return [.key(key.special, down: false)] + key.modifiers.reversed().flatMap(letGo)
    }

    /// A click's Shift and Control become `wanted`: what it no longer wants goes up unless another holder holds it,
    /// what it newly wants goes down unless another holder already holds it.
    mutating func click(_ wanted: [UInt32]) -> [RemoteInput.Event] {
        var events: [RemoteInput.Event] = []
        for modifier in clicked where !wanted.contains(modifier) {
            clicked.removeAll { $0 == modifier }
            events += letGo(modifier)
        }
        for modifier in wanted where !clicked.contains(modifier) {
            events += take(modifier)
            clicked.append(modifier)
        }
        return events
    }

    /// Characters typed under a modifier (a Control letter): the modifier goes down and up around them only when no
    /// holder holds it already.
    func typed(_ keysyms: [UInt32], under modifier: UInt32) -> [RemoteInput.Event] {
        let around = holders(modifier) == 0
        return (around ? [.key(modifier, down: true)] : [])
            + keysyms.flatMap { [RemoteInput.Event.key($0, down: true), .key($0, down: false)] }
            + (around ? [.key(modifier, down: false)] : [])
    }

    /// Everything goes up, each key and each modifier once: the keys, and then Shift and Control.
    mutating func releaseAll() -> (keys: [RemoteInput.Event], modifiers: [RemoteInput.Event]) {
        let specials = keys.values.map { RemoteInput.Event.key($0.special, down: false) }
        var modifiers: [UInt32] = []
        for modifier in keys.values.flatMap(\.modifiers) + clicked where !modifiers.contains(modifier) {
            modifiers.append(modifier)
        }
        keys = [:]; clicked = []
        return (specials, modifiers.map { .key($0, down: false) })
    }
}
