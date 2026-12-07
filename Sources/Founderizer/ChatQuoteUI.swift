import AppKit
import FleetCore
import SwiftUI

/// **Quote and inline reply on selected chat text** (the owner's approval of 2 December 2026:
/// `~/dev/founderizer-plans/chat-quote-reply-2026-12-02/answers/`).
///
/// Highlighting text in a quotable conversation or task thread shows a compact floating **Quote** pill right above
/// the selection (and adds **Quote** to the right-click menu). Pressing **Quote** opens an inline reply popover beside
/// the highlighted text; pressing Return adds both the excerpt and the owner's inline reply as a compact chip inside
/// the composer capsule while keeping his reading position (or jumping focus to the composer if he left the inline
/// reply blank).
@MainActor final class QuoteController {
    static let shared = QuoteController()

    fileprivate struct Host {
        weak var view: NSView?
        let composer: String
        let store: FleetStore
        var enabled: Bool
    }

    private struct ActiveSelection {
        let excerpt: String
        let raw: String
        let screenRect: NSRect
        let host: Host
        let window: NSWindow
    }

    private enum Mode { case none, pill, popover }

    private var hosts: [UUID: Host] = [:]
    private var monitor: Any?
    private var scrollObserver: NSObjectProtocol?
    private var resignObserver: NSObjectProtocol?
    private var panel: QuotePanel?
    private var mode: Mode = .none
    private weak var parentWindow: NSWindow?

    private init() {}

    fileprivate func register(id: UUID, view: NSView, composer: String, store: FleetStore, enabled: Bool) {
        hosts[id] = Host(view: view, composer: composer, store: store, enabled: enabled)
        startMonitorsIfNeeded()
    }

    fileprivate func unregister(id: UUID) {
        hosts.removeValue(forKey: id)
        if hosts.isEmpty { hide() }
    }

    /// Shows the app's dark menu (`Copy` and `Quote`) when the owner right-clicks selected text inside a quotable
    /// chat or task thread (`FleetContextMenus.open`). Returns false otherwise so the system menu runs untouched.
    func rightClickMenu(in window: NSWindow, at pointInWindow: NSPoint, event: NSEvent) -> Bool {
        guard let sel = activeSelection(in: window) else { return false }
        hide()
        let items: [FleetMenuItem] = [
            FleetMenuItem(title: String(l10n: "Copy"), mark: .symbol("square.on.square")),
            FleetMenuItem(title: String(l10n: "Quote"), mark: .symbol("quote.opening")),
        ]
        let chosen = AppDefaults.store.object(forKey: ViewZoom.key) as? Double ?? 1
        let zoom = ViewZoom.shown(chosen, in: window.contentView?.bounds.size ?? .zero)
        FleetMenu.show(items, at: .pointer(window.convertPoint(toScreen: pointInWindow)), over: window, zoom: zoom,
                       opened: event.timestamp, choose: { [weak self] index in
                           if index == 0 {
                               let pb = NSPasteboard.general
                               pb.clearContents()
                               pb.setString(sel.raw, forType: .string)
                           } else if index == 1 {
                               self?.openInlinePopover(for: sel)
                           }
                       }, closed: {})
        return true
    }

    /// Closes any open Quote pill or inline reply popover.
    func hide() {
        if let panel {
            if let parent = panel.parent { parent.removeChildWindow(panel) }
            panel.orderOut(nil)
            self.panel = nil
        }
        mode = .none
        parentWindow = nil
    }

    private func startMonitorsIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyUp, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSScrollView.willStartLiveScrollNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                if self?.mode == .pill { self?.hide() }
            }
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            if mode == .pill { hide() }
        case .leftMouseDown, .rightMouseDown:
            guard AppFront.reaches(event) else { return }
            if let panel, event.window === panel { return }
            if mode != .none { hide() }
        case .leftMouseUp:
            guard AppFront.reaches(event), let window = event.window else { return }
            if let panel, window === panel { return }
            guard mode != .popover else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.mode != .popover else { return }
                self.refreshPill(in: window)
            }
        case .keyUp:
            guard !AppFront.holdsKeys, let window = event.window else { return }
            if let panel, window === panel { return }
            guard mode != .popover else { return }
            let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let selectionKey = mods.contains(.shift) || (mods.contains(.command) && event.charactersIgnoringModifiers?.lowercased() == "a")
            guard selectionKey else { return }
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.mode != .popover else { return }
                self.refreshPill(in: window)
            }
        default:
            break
        }
    }

    private func refreshPill(in window: NSWindow) {
        guard let sel = activeSelection(in: window) else {
            if mode == .pill { hide() }
            return
        }
        showPill(for: sel)
    }

    /// Reads the current non-editable text selection inside `window`, if it lies inside an enabled quotable host.
    private func activeSelection(in window: NSWindow) -> ActiveSelection? {
        guard window.isKeyWindow, !FleetMenu.isOpen else { return nil }
        let matchingHosts = hosts.values.filter { $0.enabled && $0.view?.window === window }
        guard !matchingHosts.isEmpty else { return nil }

        let extracted: (raw: String, screenRect: NSRect)? = {
            if let textView = window.firstResponder as? NSTextView, !textView.isEditable {
                let range = textView.selectedRange()
                let full = textView.string as NSString
                guard range.length > 0, NSMaxRange(range) <= full.length else { return nil }
                let raw = full.substring(with: range)
                var rect = textView.firstRect(forCharacterRange: range, actualRange: nil)
                if rect.isEmpty {
                    rect = window.convertToScreen(textView.convert(textView.bounds, to: nil))
                }
                return (raw, rect)
            }
            if let view = window.firstResponder as? NSView, !(view is NSTextView) {
                guard let raw = view.accessibilitySelectedText(), !raw.isEmpty else { return nil }
                let range = view.accessibilitySelectedTextRange()
                var rect = range.length > 0 ? view.accessibilityFrame(for: range) : .zero
                if rect.isEmpty {
                    rect = window.convertToScreen(view.convert(view.bounds, to: nil))
                }
                return (raw, rect)
            }
            return nil
        }()

        guard let extracted, let quote = ChatQuote.make(quote: extracted.raw) else { return nil }
        for host in matchingHosts {
            guard let view = host.view else { continue }
            let hostRect = window.convertToScreen(view.convert(view.bounds, to: nil))
            if hostRect.intersects(extracted.screenRect) || hostRect.contains(NSPoint(x: extracted.screenRect.midX, y: extracted.screenRect.midY)) {
                return ActiveSelection(excerpt: quote.quote, raw: extracted.raw, screenRect: extracted.screenRect, host: host, window: window)
            }
        }
        return nil
    }

    private func showPill(for sel: ActiveSelection) {
        hide()
        let panel = Self.pillPanel(zoom: Self.zoom(for: sel.window), store: sel.host.store, press: { [weak self] in
            self?.openInlinePopover(for: sel)
        }, place: { size in Self.pillOrigin(size: size, selection: sel.screenRect, window: sel.window) })
        sel.window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        self.parentWindow = sel.window
        self.mode = .pill
    }

    private func openInlinePopover(for sel: ActiveSelection) {
        hide()
        let width: CGFloat = min(440, max(300, sel.window.frame.width - 48))
        let panel = Self.popoverPanel(
            excerpt: sel.excerpt,
            width: width,
            zoom: Self.zoom(for: sel.window),
            store: sel.host.store,
            follows: (selection: sel.screenRect, bounds: sel.window.screen?.visibleFrame ?? sel.window.frame),
            onCommit: { [weak self] reply in
                if let item = ChatQuote.make(quote: sel.excerpt, reply: reply) {
                    sel.host.store.addQuote(item, to: sel.host.composer)
                    if item.reply.isEmpty {
                        sel.host.store.quoteFocusComposer = sel.host.composer
                    }
                }
                let parent = self?.parentWindow ?? sel.window
                self?.hide()
                parent.makeKey()
            },
            onCancel: { [weak self] in
                let parent = self?.parentWindow ?? sel.window
                self?.hide()
                parent.makeKey()
            },
            place: { size in Self.popoverOrigin(size: size, selection: sel.screenRect, window: sel.window) }
        )
        sel.window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        self.parentWindow = sel.window
        self.mode = .popover
    }

    /// **The Quote pill's panel, drawn at `zoom` (View › Bigger), as large as its view**, at the origin that `place`
    /// gives for that size. SwiftUI draws the zoom (`zoomedAsItsWindow`, as every menu of the app does), and the panel
    /// takes the hosting view's own fitting size. It scaled the hosting view's AppKit bounds before
    /// (`scaleUnitSquare`), which SwiftUI did not lay out in: the word had less room than it needs and broke over two
    /// lines, "Quot" over "e", at 100 % and worse at each step (the owner, 3 December 2026: "completely unacceptable").
    /// Its root checks each link that is pressed in it, with `store` (`checksLinks`), as each window's root does.
    static func pillPanel(zoom: CGFloat, store: FleetStore?, press: @escaping () -> Void,
                          place: (NSSize) -> NSPoint) -> QuotePanel {
        let hostView = NSHostingView(rootView: QuotePillView(action: press)
            .zoomedAsItsWindow().environment(\.viewZoom, zoom).preferredColorScheme(.dark).checksLinks(store: store))
        hostView.sizingOptions = [.intrinsicContentSize]
        return panel(showing: hostView, takesKey: false, leastHeight: 0, place: place)
    }

    /// **The inline reply's panel, drawn at `zoom`, `width` points wide at 100 %**, as the pill's (`pillPanel`): with
    /// the bounds scaled it cut its right side and its last line at each step over 100 %. Its root checks each link
    /// that is pressed in it, with `store` (`checksLinks`). With `follows` (the selection and the screen's bounds), it
    /// follows its card as his reply grows to its 4 lines (its `cardHeight`, which the card's `onHeight` calls;
    /// `follow`): from the frame that it opened with, not its frame at the time, because AppKit can make the panel
    /// taller first from one of its edges (its content view takes the card's size), which could move the edge at the
    /// selection over the words that he quoted.
    static func popoverPanel(excerpt: String, width: CGFloat, zoom: CGFloat, store: FleetStore?,
                             follows: (selection: NSRect, bounds: NSRect)? = nil,
                             onCommit: @escaping (String) -> Void, onCancel: @escaping () -> Void,
                             place: (NSSize) -> NSPoint) -> QuotePanel {
        weak var made: QuotePanel?
        let hostView = NSHostingView(rootView: QuoteReplyPopoverView(excerpt: excerpt, width: width,
                                                                     onHeight: { made?.cardHeight($0) },
                                                                     onCommit: onCommit, onCancel: onCancel)
            .zoomedAsItsWindow().environment(\.viewZoom, zoom).preferredColorScheme(.dark).checksLinks(store: store))
        hostView.sizingOptions = [.intrinsicContentSize]
        let panel = panel(showing: hostView, takesKey: true, leastHeight: 126, place: place)
        if let follows {
            let opened = panel.frame
            panel.cardHeight = { [weak panel] height in
                guard let panel else { return }
                follow(panel, opened: opened, height: height, zoom: zoom, selection: follows.selection,
                       bounds: follows.bounds)
            }
        }
        made = panel
        return panel
    }

    /// A panel of `hostView` at its fitting size, at the origin that `place` gives for that size.
    private static func panel(showing hostView: NSView, takesKey: Bool, leastHeight: CGFloat,
                              place: (NSSize) -> NSPoint) -> QuotePanel {
        let fit = hostView.fittingSize
        let size = NSSize(width: ceil(fit.width), height: max(leastHeight, ceil(fit.height)))
        let rect = NSRect(origin: place(size), size: size)
        let panel = QuotePanel(contentRect: rect,
                               styleMask: takesKey ? [.borderless] : [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.takesKey = takesKey
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isMovable = false
        hostView.frame = NSRect(origin: .zero, size: rect.size)
        hostView.autoresizingMask = [.width, .height]
        panel.contentView = hostView
        return panel
    }

    private static func zoom(for window: NSWindow) -> CGFloat {
        let chosen = AppDefaults.store.object(forKey: ViewZoom.key) as? Double ?? 1
        return ViewZoom.shown(chosen, in: window.contentView?.bounds.size ?? .zero)
    }

    private static func pillOrigin(size: NSSize, selection: NSRect, window: NSWindow) -> NSPoint {
        let bounds = window.screen?.visibleFrame ?? window.frame
        let x = min(max(selection.midX - size.width / 2, bounds.minX + 12), bounds.maxX - size.width - 12)
        let above = selection.maxY + 8
        let y = (above + size.height <= bounds.maxY - 8) ? above : max(bounds.minY + 8, selection.minY - size.height - 8)
        return NSPoint(x: round(x), y: round(y))
    }

    /// **The reply's panel at its card's new `height`**: the card's own height, which the zoom draws `zoom` times as
    /// tall, from `opened`, the frame that the panel opened with (`replyFrame`). A panel that is not shown stays as it is.
    static func follow(_ panel: NSWindow, opened: NSRect, height: CGFloat, zoom: CGFloat, selection: NSRect, bounds: NSRect) {
        guard panel.isVisible else { return }
        let fitted = replyFrame(opened, height: max(126, ceil(height * zoom)), selection: selection, bounds: bounds)
        if fitted != panel.frame { panel.setFrame(fitted, display: true) }
    }

    /// **The reply's panel at a new height** (the readers of composer-newline, round 1, S2): as his reply grows to its 4
    /// lines with Shift+Return, its card grows; the panel keeps its edge at the selection (its top when it stands below
    /// the selection, its foot when it stands above), so it covers no more of the words, and it stays on the screen. The
    /// bug that this catches: a panel sized once at its one-line card, which cut the card's foot (the hint, then Add).
    nonisolated static func replyFrame(_ frame: NSRect, height: CGFloat, selection: NSRect, bounds: NSRect) -> NSRect {
        var fitted = frame
        fitted.size.height = height
        if frame.maxY <= selection.minY {
            fitted.origin.y = max(bounds.minY + 12, frame.maxY - height)
        } else {
            fitted.origin.y = min(frame.origin.y, bounds.maxY - 12 - height)
        }
        return fitted
    }

    private static func popoverOrigin(size: NSSize, selection: NSRect, window: NSWindow) -> NSPoint {
        let bounds = window.screen?.visibleFrame ?? window.frame
        let x = min(max(selection.midX - size.width / 2, bounds.minX + 12), bounds.maxX - size.width - 12)
        let below = selection.minY - size.height - 8
        let y = (below >= bounds.minY + 12) ? below : min(bounds.maxY - size.height - 12, selection.maxY + 8)
        return NSPoint(x: round(x), y: round(y))
    }
}

/// Borderless dark floating panel for the **Quote** selection pill and the inline reply popover.
final class QuotePanel: NSPanel {
    var takesKey = false
    /// The reply's card at a new height, its own height at 100 % (`QuoteController.popoverPanel`): the reply's panel
    /// follows it. The pill's panel has no card that grows, and does nothing with it.
    var cardHeight: (CGFloat) -> Void = { _ in }
    override var canBecomeKey: Bool { takesKey }
    override var canBecomeMain: Bool { false }
}

// MARK: - Quotable region anchor

extension View {
    /// Marks a chat or task thread scroll region as quotable into `composer`. Zero per-row overhead so scrolling stays
    /// at full frame rate (`ChatSelection`).
    func quotableMessages(composer: String, store: FleetStore, enabled: Bool = true) -> some View {
        background(QuoteHostAnchor(composer: composer, store: store, enabled: enabled))
    }
}

private struct QuoteHostAnchor: NSViewRepresentable {
    let composer: String
    let store: FleetStore
    let enabled: Bool

    final class Coordinator {
        let id = UUID()
        deinit {
            let id = id
            Task { @MainActor in QuoteController.shared.unregister(id: id) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        PassthroughHostView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let id = context.coordinator.id
        let composer = composer, store = store, enabled = enabled
        QuoteController.shared.register(id: id, view: nsView, composer: composer, store: store, enabled: enabled)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        QuoteController.shared.unregister(id: coordinator.id)
    }
}

/// Transparent view that mirrors its SwiftUI container's bounds without intercepting mouse events.
private final class PassthroughHostView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Floating Quote pill & Inline reply popover views

private struct QuotePillView: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FleetStyle.link)
                Text("Quote")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(FleetStyle.text)
                    .lineLimit(1)
            }
            .padding(.leading, 9)
            .padding(.trailing, 11)
            .frame(height: 30)
            .background(hovered ? FleetStyle.pressed : FleetMenuMetrics.fill, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .padding(8)
        .fixedSize()
        .accessibilityIdentifier("quote-selection-pill")
    }
}

struct QuoteReplyPopoverView: View {
    let excerpt: String
    let width: CGFloat
    /// The card's height, at each change: the panel follows it.
    var onHeight: (CGFloat) -> Void = { _ in }
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    /// One line of the reply's 13.5-point words, as AppKit lays it out: the step by which the reply's box grows.
    @MainActor static let line = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 13.5))

    @State private var reply = ""
    @FocusState private var focused: Bool

    private var composing: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(FleetStyle.link)
                    .frame(width: 2)
                Text(excerpt)
                    .font(FormMetrics.detail)
                    .foregroundStyle(FleetStyle.muted)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            HStack(alignment: .bottom, spacing: 7) {
                TextField("Add your reply…", text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(FleetStyle.text)
                    // up to 4 lines, then they scroll (a line limit held the 5th line where no wheel reached it)
                    .growingField(1...4, line: Self.line)
                    .focused($focused)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 9)
                    .background(FleetStyle.composer, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(FleetStyle.accent.opacity(0.75), lineWidth: 1))
                    .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                        if let kept = ComposerReturn.keeps(press) { return kept }
                        onCommit(reply)
                        return .handled
                    }
                    .onKeyPress(keys: [.escape], phases: .down) { _ in
                        if composing { return .ignored }
                        onCancel()
                        return .handled
                    }
                    .accessibilityIdentifier("quote-inline-input")

                Button { onCommit(reply) } label: {
                    Text("Add")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(FleetStyle.canvas)
                        .padding(.horizontal, 13)
                        .frame(height: 31)
                        .background(FleetStyle.text, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("quote-inline-add")
            }

            HStack {
                Text("Return adds to composer · Esc cancels")
                Spacer(minLength: 8)
                Text("Leave blank to quote only")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(FleetStyle.muted)
        }
        .padding(10)
        .frame(width: width - 16)
        .background(FleetMenuMetrics.fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.6), radius: 16, y: 6)
        .padding(8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
        .onExitCommand { onCancel() }
        .onAppear {
            DispatchQueue.main.async { focused = true }
        }
    }
}

// MARK: - Compact quoted chips inside ComposerCapsule

/// **Compact quoted reply chips** rendered inside `ComposerCapsule`'s `above` slot.
/// Clicking a chip opens inline editing of its reply right inside the chip; `×` removes it.
struct QuotedChipsStrip: View {
    @Bindable var store: FleetStore
    let composer: String
    @State private var editingID: UUID?

    var body: some View {
        let quotes = store.quotes(for: composer)
        if !quotes.isEmpty {
            QuoteChipsLayout(spacing: 6) {
                ForEach(quotes) { item in
                    QuotedChipView(
                        item: item,
                        editing: editingID == item.id,
                        onBeginEdit: { editingID = item.id },
                        onSave: { updated in
                            store.updateQuote(item.id, reply: updated, in: composer)
                            editingID = nil
                        },
                        onCancel: { editingID = nil },
                        onRemove: {
                            if editingID == item.id { editingID = nil }
                            store.removeQuote(item.id, in: composer)
                        }
                    )
                }
            }
            .accessibilityIdentifier("quoted-chips-strip")
        }
    }
}

/// One chip of the strip: a click opens the edit box of its reply. Not private, for its test (`ComposerNewLineTests`).
struct QuotedChipView: View {
    let item: ChatQuote
    let editing: Bool
    let onBeginEdit: () -> Void
    let onSave: (String) -> Void
    let onCancel: () -> Void
    let onRemove: () -> Void

    @State private var hovered = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool
    /// One line of the reply's 13-point words (`FormMetrics.text`), as AppKit lays it out.
    @MainActor static let line = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: 13))

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 1)
                .fill(FleetStyle.link)
                .frame(width: 2)
                .padding(.vertical, 1)

            VStack(alignment: .leading, spacing: editing ? 4 : 1) {
                Text(verbatim: "“\(item.quote)”")
                    .font(FormMetrics.detail)
                    .foregroundStyle(FleetStyle.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if editing {
                    // **The chip's reply keeps its lines** (the readers of composer-newline, round 1, S3; the PC's MUST
                    // 1): the reply box's rules, up to 4 lines, then they scroll; Shift+Return makes a new line, and
                    // Return saves (`ComposerReturn`).
                    TextField("Add your reply…", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(FormMetrics.text)
                        .foregroundStyle(FleetStyle.text)
                        .growingField(1...4, line: Self.line)
                        .focused($fieldFocused)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .background(FleetStyle.composer, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(FleetStyle.accent, lineWidth: 0.75))
                        .onKeyPress(keys: [.return], phases: [.down, .repeat]) { press in
                            if let kept = ComposerReturn.keeps(press) { return kept }
                            onSave(draft)
                            return .handled
                        }
                        .onKeyPress(keys: [.escape], phases: .down) { _ in
                            onCancel()
                            return .handled
                        }
                        .onChange(of: fieldFocused) { _, now in
                            if !now, editing { onSave(draft) }
                        }
                } else if !item.reply.isEmpty {
                    Text(item.reply)
                        .font(FormMetrics.text)
                        .foregroundStyle(FleetStyle.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: editing ? .infinity : 340, alignment: .leading)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(FleetStyle.muted)
                    .frame(width: 20, height: 20)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Remove quote")
            .accessibilityLabel("Remove quote")
        }
        .fixedSize(horizontal: !editing, vertical: true)
        .padding(.vertical, 5)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .background(editing ? FleetMenuMetrics.fill : hovered ? FleetStyle.lifted : FleetStyle.surface,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(editing ? FleetStyle.link.opacity(0.45) : Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovered = $0 }
        .onTapGesture {
            guard !editing else { return }
            draft = item.reply
            onBeginEdit()
            DispatchQueue.main.async { fieldFocused = true }
        }
        .onChange(of: editing) { _, now in
            if now {
                draft = item.reply
                DispatchQueue.main.async { fieldFocused = true }
            }
        }
    }
}

/// Wrapping horizontal flow layout for compact quoted chips inside a composer capsule.
private struct QuoteChipsLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            usedWidth = max(usedWidth, min(maxWidth, x + size.width))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
