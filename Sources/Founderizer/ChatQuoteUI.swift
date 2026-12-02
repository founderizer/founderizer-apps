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
        let zoom = Self.zoom(for: sel.window)
        let content = QuotePillView { [weak self] in
            self?.openInlinePopover(for: sel)
        }
        .preferredColorScheme(.dark)
        let hostView = NSHostingView(rootView: content)
        let fit = hostView.fittingSize
        let size = NSSize(width: max(76, ceil(fit.width * zoom)), height: max(30, ceil(fit.height * zoom)))
        let origin = Self.pillOrigin(size: size, selection: sel.screenRect, window: sel.window)
        let panel = makePanel(rect: NSRect(origin: origin, size: size), takesKey: false, hostView: hostView, zoom: zoom)
        sel.window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)
        self.panel = panel
        self.parentWindow = sel.window
        self.mode = .pill
    }

    private func openInlinePopover(for sel: ActiveSelection) {
        hide()
        let zoom = Self.zoom(for: sel.window)
        let width: CGFloat = min(440, max(300, sel.window.frame.width - 48))
        let content = QuoteReplyPopoverView(
            excerpt: sel.excerpt,
            width: width,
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
            }
        )
        .preferredColorScheme(.dark)
        let hostView = NSHostingView(rootView: content)
        hostView.setFrameSize(NSSize(width: width, height: 152))
        let fit = hostView.fittingSize
        let size = NSSize(width: ceil(width * zoom), height: max(126, ceil(fit.height * zoom)))
        let origin = Self.popoverOrigin(size: size, selection: sel.screenRect, window: sel.window)
        let panel = makePanel(rect: NSRect(origin: origin, size: size), takesKey: true, hostView: hostView, zoom: zoom)
        sel.window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        self.parentWindow = sel.window
        self.mode = .popover
    }

    private func makePanel(rect: NSRect, takesKey: Bool, hostView: NSView, zoom: CGFloat) -> QuotePanel {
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
        if zoom != 1 {
            hostView.scaleUnitSquare(to: NSSize(width: zoom, height: zoom))
        }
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
        .accessibilityIdentifier("quote-selection-pill")
    }
}

private struct QuoteReplyPopoverView: View {
    let excerpt: String
    let width: CGFloat
    let onCommit: (String) -> Void
    let onCancel: () -> Void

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
                    .lineLimit(1...4)
                    .focused($focused)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 9)
                    .background(FleetStyle.composer, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(FleetStyle.accent.opacity(0.75), lineWidth: 1))
                    .onKeyPress(keys: [.return], phases: .down) { press in
                        if press.modifiers.contains(.shift) || composing { return .ignored }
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

private struct QuotedChipView: View {
    let item: ChatQuote
    let editing: Bool
    let onBeginEdit: () -> Void
    let onSave: (String) -> Void
    let onCancel: () -> Void
    let onRemove: () -> Void

    @State private var hovered = false
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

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
                    TextField("Add your reply…", text: $draft)
                        .textFieldStyle(.plain)
                        .font(FormMetrics.text)
                        .foregroundStyle(FleetStyle.text)
                        .focused($fieldFocused)
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .background(FleetStyle.composer, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(FleetStyle.accent, lineWidth: 0.75))
                        .onSubmit { onSave(draft) }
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
