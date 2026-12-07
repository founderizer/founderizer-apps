import AppKit
import FleetCore
import FleetMark
import SwiftUI

/// **A name in a request's words is a badge with its icon** (the owner, 20 November 2026, of a card whose words linked
/// "worker-1": "for servers, show a server/vps or mac icon before its name, and enclose it in like a badge entirely, so
/// it is easily identifable. Same for agents, use the agent icon first and the badge/card to wrap it", "also show the
/// hand cursor when hovering it so we know it is clickable", and then "Badge them too" of repositories and the app's
/// pages). `CardNames.pieces` finds them; the words stay one text, so they wrap and centre as before.
///
/// The badge is drawn behind the words from their own layout (`Text.LayoutKey`): the text keeps a room before the name
/// for the icon, a no-break space with the link on it, so the icon never stands at the end of a line apart from its
/// name, and a press on the icon opens what the name opens.
enum CardBadgeText {
    /// The room before a badge's name, in the words' size: its edge, the icon and the gap after it (`CardBadge.icon`).
    static let slot: CGFloat = 1.18
    /// The room after its name, in the words' size.
    static let end: CGFloat = 0.36

    /// **A card's long reason, folded to its first lines** (Needs you's step and a chat's card): its names are read
    /// with its line breaks, as the open card reads them, and its words are drawn on one line, so a role at a line's
    /// start keeps its words folded as it does open (S3 of the validation of F23 N1: "We asked\nMarketing spend rose.").
    static func reason(_ why: String, names: CardNames?, size: CGFloat,
                       roles: [String: String] = AgentNames.shared.roles) -> Text {
        text(MessageBlock.inline(why), names: names, size: size, oneLine: true, roles: roles)
    }

    /// The pieces that `text` draws (`CardNames.pieces`, then `CardJoin.join`). **His own typed words keep a
    /// repository in inline code as code** (`RoleNames.Written`): its badge from a code is for the agent's words (the
    /// owner's "The repository's badge" of F9, of what an agent writes; the validation of F9, 24 November 2026), and his
    /// bubble in a chat keeps his code too (`ChatNames`).
    static func pieces(_ text: AttributedString, names: CardNames?, oneLine: Bool = false,
                       roles: [String: String] = AgentNames.shared.roles) -> [CardNames.Piece] {
        let his = text.runs[RoleNames.Written.self].contains { $0.0 == true }
        return names.map { CardJoin.join($0.pieces(text, codedRepositories: !his), roles: roles, oneLine: oneLine) } ?? []
    }

    /// `text` with each line break a space.
    private static func spaced(_ text: AttributedString) -> AttributedString {
        var words = text
        // from the end, so that each place before it stays where it was
        for index in words.characters.indices.filter({ words.characters[$0].isNewline }).reversed() {
            words.characters.replaceSubrange(index...index, with: " ")
        }
        return words
    }

    /// The words of `text` with each name that `names` finds as a badge, a name and its role beside it as one
    /// (`CardJoin`), each link of its own a piece with its mark (`LinkRun`, which `linkPresses` gives the hand), and
    /// the rest as it is. `size` is the size of the words' font. `values`: each value of a request's words, which the
    /// agent put in inline code, is a piece with its mark too, which `cardValues` draws as a chip (`CardValueText`). A
    /// text with no name, no link and no such value is the one `Text` that it was. `oneLine`: the names are read with
    /// the words' line breaks, and the words are drawn on one line (`CardJoin.join`). `roles`: each agent's role, by
    /// its name, the hub's newest reading's by default.
    static func text(_ text: AttributedString, names: CardNames?, size: CGFloat, values: Bool = false,
                     oneLine: Bool = false, roles: [String: String] = AgentNames.shared.roles) -> Text {
        // a link that would open an app at a place that the words chose is plain words (`CardNames.linksThatOpen`)
        let safe = CardNames.linksThatOpen(text)
        let pieces = Self.pieces(safe, names: names, oneLine: oneLine, roles: roles)
        let text = oneLine ? Self.spaced(safe) : safe
        let chips = values && (names == nil ? [text] : pieces.filter { $0.badge == nil }.map(\.words))
            .contains { !CardValues.runs(in: $0).isEmpty }
        guard chips || pieces.contains(where: { $0.badge != nil }) || LinkRun.has(text) else { return Text(text) }
        var drawn: [Text] = [], index = 0, links = 0, found = 0
        // Words that are no badge: each link among them is a piece of its own, with its mark, and so is each value.
        func words(_ piece: AttributedString) {
            let (plain, values) = chips ? CardValueText.marked(piece, size: size) : (piece, [])
            for (url, range) in plain.runs[\.link] {
                guard let url else {
                    drawn += CardValueText.texts(plain, range, values: values, size: size, index: &found)
                    continue
                }
                drawn.append(Text(AttributedString(plain[range])).customAttribute(LinkRun(index: links, url: url)))
                links += 1
            }
        }
        for piece in pieces {
            guard let target = piece.badge else {
                words(piece.words)
                continue
            }
            var room = AttributedString("\u{00A0}")
            room.link = target.url
            room.swiftUI.kern = size * slot
            // the role beside an agent's name is grey, as in a chat's badge ("Wren · Marketing"; `mutedRole`), and no
            // part of the name's link, as in the picture of his answer F23-1 (b) and in a chat's badge: the link is the
            // name, and the badge's press is its own (`cardBadges`), so the role keeps the press
            var name = piece.words.mutedRole()
            for (mark, range) in name.runs[RoleNames.RolePart.self] where mark == true { name[range].link = nil }
            if let last = name.characters.indices.last { name[last..<name.endIndex].swiftUI.kern = size * end }
            let shown = String(piece.words.characters)
            drawn.append(Text(room).customAttribute(CardBadge(index: index, icon: true, target: target, words: shown)))
            drawn.append(Text(name).customAttribute(CardBadge(index: index, icon: false, target: target, words: shown)))
            index += 1
        }
        if pieces.isEmpty { words(text) }
        guard let first = drawn.first else { return Text(text) }
        return drawn.dropFirst().reduce(first) { Text("\($0)\($1)") }
    }
}

/// The mark of a badge's pieces in a text's layout: which badge of the text, and whether it is the room of its icon.
struct CardBadge: TextAttribute {
    let index: Int
    let icon: Bool
    let target: CardNames.Target
    /// The badge's words as they show: the name, and the role beside it where the words write it. The view test's
    /// probe of what a drawing drew (`BadgeDraws`); no drawing reads them.
    let words: String

    /// One badge on one line: a name that breaks at a hyphen at a line's end is a badge on each line, and only the
    /// first has the icon.
    struct Part: Identifiable, Equatable {
        /// The text's place in the view and the badge's in the text, which both lines of one badge share.
        let badge: String
        let line: Int
        let target: CardNames.Target
        /// The badge's words (`CardBadge.words`): the view test's probe; the canvas draws no words, and reads the
        /// frames, the rooms and the pointer's badge.
        let words: String
        /// In the coordinates of the view that holds the texts.
        let frame: CGRect
        /// The room of the icon, where this line has it.
        let room: CGRect?
        var id: String { "\(badge)-\(line)" }
        /// Where its icon stands, on the line that has the icon's room.
        var icon: CGRect? { room.map { CardBadge.icon(room: $0, frame: frame) } }
    }

    /// Where a badge's icon stands in the room before its name, on the line that has the room.
    static func icon(room: CGRect, frame: CGRect) -> CGRect {
        let em = frame.height / 1.3
        return CGRect(x: room.minX + em * 0.3, y: frame.midY - em * 0.41, width: em * 0.82, height: em * 0.82)
    }

    /// How far the badges' canvas reaches past the text on each side: a badge stands 6% of its line over the line and
    /// under it, and its edge half a point more, so a badge of the first or the last line drew past a canvas of the
    /// text's own size, which cut it flat (the owner, 20 November 2026: "badge cutting off at the bottom side").
    static let bleed: CGFloat = 4

    /// The badges of the texts of a view, from their layouts.
    static func parts(_ layouts: Text.LayoutKey.Value, in proxy: GeometryProxy) -> [Part] {
        var parts: [Part] = []
        for (place, anchored) in layouts.enumerated() {
            let origin = proxy[anchored.origin]
            for (number, line) in anchored.layout.enumerated() {
                for badge in badges(of: line, offset: origin) {
                    parts.append(Part(badge: "\(place)-\(badge.index)", line: number, target: badge.target, words: badge.words,
                                      frame: badge.frame, room: badge.room))
                }
            }
        }
        return parts
    }

    /// The badges of one line of a text's layout, in their order: each one's frame on the line, 6% of the line over
    /// and under it, and the room of its icon where the line has it, moved by `offset` (the text's place in a view).
    /// The card's canvas reads them from the layout of its texts (`parts`).
    static func badges(of line: Text.Layout.Line, offset: CGPoint)
        -> [(index: Int, target: CardNames.Target, words: String, frame: CGRect, room: CGRect?)] {
        var order: [Int] = [], frames: [Int: CGRect] = [:], rooms: [Int: CGRect] = [:]
        var targets: [Int: CardNames.Target] = [:], words: [Int: String] = [:]
        for run in line {
            guard let badge = run[CardBadge.self] else { continue }
            let frame = run.typographicBounds.rect.offsetBy(dx: offset.x, dy: offset.y)
            if let kept = frames[badge.index] { frames[badge.index] = kept.union(frame) } else {
                order.append(badge.index)
                frames[badge.index] = frame
                targets[badge.index] = badge.target
                words[badge.index] = badge.words
            }
            if badge.icon { rooms[badge.index] = frame }
        }
        return order.compactMap { index in
            guard let frame = frames[index], let target = targets[index] else { return nil }
            return (index, target, words[index] ?? "", frame.insetBy(dx: 0, dy: -frame.height * 0.06), rooms[index])
        }
    }

    /// What a badge shows in the room before its name, ready to draw: an agent's avatar, a symbol in the link's colour,
    /// or a mark that is a view of its own (`CardBadgeIcon.isMark`), which the caller draws.
    enum Room: Equatable {
        /// An agent's avatar at rest (`AvatarBadges`), by its three parts in one number (`AvatarLook.code`), with its
        /// eyes closed while it is away.
        case avatar(Int, asleep: Bool)
        case symbol(String)
        case mark

        /// **An agent's own avatar, as its marks wear it** (the validator's AV-S3, 29 November 2026: one agent, one
        /// mark on a screen), with its eyes closed while the agent is not there, as its mark shows it.
        static func agent(_ look: AvatarLook, absent: Bool) -> Room { .avatar(look.code, asleep: absent) }
    }

    /// **An agent that its badge shows with closed eyes**: away, with no reading, or in setup, as its mark shows it
    /// (`AgentGlyph.avatarState`; the reader's S8).
    static func away(_ presence: AgentPresence?) -> Bool { presence == .offline || presence == .unknown || presence == .setup }

    /// **The avatar that a badge shows in `place`, for its reaction to a press** (`AvatarReaction`): its square as
    /// `AvatarBadges` draws it, moved by `offset` (the press's place among the texts). Nil for a badge with no avatar.
    static func avatar(_ room: Room?, at place: CGRect?, offset: CGPoint = .zero) -> AvatarReaction.Target? {
        guard case .avatar(let code, let asleep)? = room, let place else { return nil }
        let side = max(1, min(place.width, place.height).rounded())
        return AvatarReaction.Target(look: AvatarLook(code: code), size: side, state: asleep ? .asleep : .idle,
                                     square: CGRect(x: place.midX - side / 2 - offset.x, y: place.midY - side / 2 - offset.y,
                                                    width: side, height: side))
    }

    /// **One badge**, as the card's canvas (`CardBadges`) and a chat's (`ChatBadgeIcon.draw`) both draw it: a
    /// soft violet fill with a violet edge in `frame` (violet is what he can press), a little more of both under the
    /// pointer (`over`), and in `place`, the icon's place on the line that has its room, what `room` shows; `mark` draws
    /// a mark there.
    static func draw(_ frame: CGRect, over: Bool, room: Room?, at place: CGRect?, in context: inout GraphicsContext,
                     mark: (inout GraphicsContext, CGRect) -> Void) {
        let shape = RoundedRectangle(cornerRadius: frame.height / 1.3 * 0.36, style: .continuous)
        context.fill(shape.path(in: frame), with: .color(FleetStyle.link.opacity(over ? 0.2 : 0.12)))
        context.stroke(shape.path(in: frame.insetBy(dx: 0.5, dy: 0.5)),
                       with: .color(FleetStyle.link.opacity(over ? 0.5 : 0.3)), lineWidth: 1)
        guard let place, let room else { return }
        switch room {
        case .avatar(let index, let asleep):
            AvatarBadges.draw(index, asleep: asleep, in: place, context: &context)
        case .symbol(let name):
            let symbol = Text(Image(systemName: name))
                .font(.system(size: place.width * 0.86, weight: .medium)).foregroundColor(FleetStyle.link)
            context.draw(symbol, at: CGPoint(x: place.midX, y: place.midY), anchor: .center)
        case .mark:
            mark(&context, place)
        }
    }
}

extension EnvironmentValues {
    /// The SF Symbol of each server of the fleet by its name, for its badge in a request's words: a Mac or a server
    /// rack, as Settings › Servers marks its kind (`ServerEntry.symbol`). A server that it does not hold is a rack.
    @Entry var cardServerSymbols: [String: String] = [:]
}

/// What a badge shows before its name: what the app shows for the same thing elsewhere.
enum CardBadgeIcon: Hashable {
    /// An agent's own glyph, by its name.
    case glyph(String)
    /// An SF Symbol, in the link's colour.
    case symbol(String)
    /// The GitHub mark, in the link's colour, as Settings › Apps marks GitHub.
    case github
    /// The mark of Google Drive or Gmail, in its own colours.
    case service(GoogleService)
    /// **A skill that the owner gave an agent** (owner feature `message_skills`): the bolt (`skillSymbol`) in the link's
    /// colour, not the closed book of a knowledge file. The badge of a gift in his message (`SkillBadge`) and the chip of
    /// a skill in the box show it; no name of a card's words is a skill (`of(_:servers:)`).
    case skill

    /// The SF Symbol of a skill's mark (`skill`).
    static let skillSymbol = "bolt"

    /// A server's kind (a Mac or a server rack, `ServerEntry.symbol`), a repository's GitHub, and a page's own mark: the
    /// symbol of its section in Settings, of its row in the sidebar, or the mark of its app on the Apps page.
    @MainActor static func of(_ target: CardNames.Target, servers: [String: String]) -> CardBadgeIcon {
        switch target {
        case .agent(let name): .glyph(name)
        case .server(let name): .symbol(servers[name] ?? "server.rack")
        case .repository: .github
        case .knowledge: .symbol("book.closed")     // one file; the Knowledge page's own mark is books.vertical
        // the marks of the secret's own detail (`SecretsPage.detail`): an API key, or a login
        case .secret(_, let key): .symbol(key ? "key.horizontal" : "person.badge.key")
        case .page(let page):
            switch FleetStore.cardPage(page) {
            case .settings(let tab): .symbol(tab.symbol)
            case .app(.github): .github
            case .app(.drive): .service(.drive)
            case .app(.gmail): .service(.gmail)
            case .app(.mcp): .symbol("puzzlepiece.extension")
            case .activity: .symbol("rectangle.split.3x1")      // the Tasks row of the sidebar
            case .agents: .symbol(AgentsPage.symbol)
            default: .symbol("macwindow")
            }
        }
    }

    /// A mark that is a view of its own, which the badges' canvas draws as one of its symbols.
    var isMark: Bool {
        switch self {
        case .github, .service: true
        case .glyph, .symbol, .skill: false
        }
    }
}

extension View {
    /// The badges of the names in the texts of this view (`CardBadgeText`), and a press on one that opens it, with the
    /// hand under the pointer; and the press of each link of the texts (`linkPresses`), unless `links` is false: a
    /// `MessageText` gives each of its blocks their own. A card's folded reason, which takes this, has no selection
    /// field, so its links keep their presses as its badges do.
    func cardBadges(_ on: Bool = true, links: Bool = true) -> some View {
        modifier(CardBadges(on: on)).linkPresses(links, always: true)
    }
}

private struct CardBadges: ViewModifier {
    let on: Bool
    /// The badge under the pointer, which fills a little more.
    @State private var hovered: String?
    @Environment(\.openURL) private var openURL
    @Environment(\.glyphTeam) private var team
    @Environment(\.glyphPresence) private var presences
    @Environment(\.cardServerSymbols) private var symbols
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.avatarsStill) private var still

    func body(content: Content) -> some View {
        if on {
            content
                .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                    GeometryReader { proxy in
                        let parts = CardBadge.parts(layouts, in: proxy)
                        let icons = parts.reduce(into: [String: CardBadgeIcon]()) { icons, part in
                            icons[part.id] = CardBadgeIcon.of(part.target, servers: symbols)
                        }
                        CardBadgeCanvas(parts: parts, rooms: icons.mapValues { room($0) }, marks: icons.filter { $0.value.isMark },
                                        hovered: hovered).equatable()
                            .padding(-CardBadge.bleed)      // the canvas reaches past the text, so no badge edge is cut
                    }
                }
                .overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                    GeometryReader { proxy in
                        ForEach(CardBadge.parts(layouts, in: proxy)) { part in press(part) }
                    }
                }
        } else {
            content
        }
    }

    /// The press of one badge: the link of its name opens, with the hand under the pointer (`BadgePress`). The words
    /// keep their link for the keyboard and VoiceOver, so this press is hidden from both.
    private func press(_ part: CardBadge.Part) -> some View {
        BadgePress(open: { if let url = part.target.url { openURL(url) } }, hover: { inside in
            if inside { hovered = part.badge } else if hovered == part.badge { hovered = nil }
        }, avatar: reduceMotion || still ? nil
            : CardBadge.avatar(room(CardBadgeIcon.of(part.target, servers: symbols)), at: part.icon, offset: part.frame.origin))
        .frame(width: part.frame.width, height: part.frame.height)
        .accessibilityHidden(true)
        // last: a modifier after it takes the whole text, and the press of the last badge then took every press on it
        .position(x: part.frame.midX, y: part.frame.midY)
    }

    /// What a badge shows in the room before its name, ready to draw (`CardBadge.Room`): an agent's avatar, its eyes
    /// closed while the agent is away, a symbol, or the room of a mark that is a view of its own (the canvas's symbol).
    private func room(_ icon: CardBadgeIcon) -> CardBadge.Room {
        switch icon {
        case .glyph(let name):
            .agent(AvatarTeams.look(of: name, in: team), absent: CardBadge.away(presences[name]))
        case .symbol(let name): .symbol(name)
        case .skill: .symbol(CardBadgeIcon.skillSymbol)
        case .github, .service: .mark
        }
    }
}

/// **The canvas behind the badges of a view's texts** (`CardBadges`), as the values that it draws: SwiftUI draws it again
/// only when a badge moves, what one shows before its name changes, or the pointer comes onto one or leaves it. A
/// canvas that only a closure described was drawn again at every update of the view that held it, and every agent's
/// presence is in that view's environment: a new presence of any agent of the team drew the badges of every card
/// again, each drawing on the GPU, which held about 224 MiB of the app's graphics memory for over a second (item 9e of
/// the Mac app's performance plan, 28 November 2026).
private struct CardBadgeCanvas: View, Equatable {
    let parts: [CardBadge.Part]
    /// What each badge shows before its name, by the part's id.
    let rooms: [String: CardBadge.Room]
    /// The badges whose mark is a view of its own (`CardBadgeIcon.isMark`), by the part's id.
    let marks: [String: CardBadgeIcon]
    let hovered: String?

    nonisolated static func == (lhs: CardBadgeCanvas, rhs: CardBadgeCanvas) -> Bool {
        lhs.parts == rhs.parts && lhs.rooms == rhs.rooms && lhs.marks == rhs.marks && lhs.hovered == rhs.hovered
    }

    var body: some View {
        Canvas { context, _ in
            let shown = parts.map(\.words)
            BadgeDraws.card.withLock { $0.count += 1; $0.words = shown }
            context.translateBy(x: CardBadge.bleed, y: CardBadge.bleed)     // the text's own places
            // a badge with its icon in the room before its name (`CardBadge.draw`): a mark that is a view of its own is
            // the canvas's symbol
            for part in parts {
                CardBadge.draw(part.frame, over: hovered == part.badge, room: rooms[part.id], at: part.icon, in: &context) { context, place in
                    if let mark = context.resolveSymbol(id: part.id) { context.draw(mark, in: place) }
                }
            }
        } symbols: {
            ForEach(parts.filter { $0.icon != nil && marks[$0.id] != nil }) { part in
                if let icon = marks[part.id], let frame = part.icon { mark(icon, side: frame.width).tag(part.id) }
            }
        }
    }

    /// The marks that are views of their own, at the icon's side.
    @ViewBuilder private func mark(_ icon: CardBadgeIcon, side: CGFloat) -> some View {
        switch icon {
        case .github: GitHubMark(size: side).foregroundStyle(FleetStyle.link)
        case .service(let service): ServiceMark(service: service, size: side)
        case .glyph, .symbol, .skill: EmptyView()
        }
    }
}

/// **A badge's press is an AppKit view, so the hand comes with the pointer** (the owner, 20 November 2026: "while
/// hovering a badge, the typing cursor blinks briefly before showing the hand"). The selectable words lay an AppKit
/// field over the text whose cursor rect gives the I-beam on the whole text, badges included, and AppKit sets it in the
/// event that crosses the field's edge; a SwiftUI hover sets the hand only at the next drawing, so the I-beam showed
/// first. This view lies over the field, so AppKit sends it the cursor's events of its own place, and it sets the hand in
/// those same events: where the pointer comes in, where it moves, and where the cursor is asked for. A link's press is
/// this view too (`LinkPresses`).
struct BadgePress: NSViewRepresentable {
    let open: () -> Void
    let hover: (Bool) -> Void
    /// The agent's avatar that the badge shows, in this view's place, which a press makes react (`AvatarReaction`).
    var avatar: AvatarReaction.Target? = nil

    func makeNSView(context: Context) -> PressView { PressView() }

    func updateNSView(_ view: PressView, context: Context) {
        view.open = open
        view.hover = hover
        view.avatar = avatar
    }

    final class PressView: NSView, AvatarSpot {
        var open: () -> Void = {}
        var hover: (Bool) -> Void = { _ in }
        var avatar: AvatarReaction.Target? {
            didSet { if avatar != nil, window != nil { AvatarClock.shared.add(spot: self) } }
        }
        private lazy var reaction = AvatarReaction(host: self)

        override var isFlipped: Bool { true }

        func poke(at windowPoint: NSPoint) {
            guard let avatar, AvatarReaction.hits(convert(windowPoint, from: nil), avatar) else { return }
            reaction.play(avatar)
        }

        var middles: [NSPoint] { avatar.map { [convert(AvatarReaction.middle(of: $0), to: nil)] } ?? [] }

        func holds(_ windowPoint: NSPoint) -> Bool { avatar?.square.contains(convert(windowPoint, from: nil)) ?? false }
        /// A press that began here, which a release here opens.
        private var pressed = false
        /// The pointer is over this view by its last event: what a window that loses the keyboard ends (`hovers`).
        private var hovering = false
        private var resigned: NSObjectProtocol?

        /// **The tracking of a window that stands over other apps works in any state.** A request card's own window
        /// is a panel that does not take the app to the front (`NeedPanel`): it stands over another app, which has the
        /// keyboard, so a tracking of the key window gave no hand and no lighter look until the press (a check in a
        /// guest Mac, 21 November 2026). The app's other windows keep the key window's tracking.
        private var tracksAlways: Bool { window?.styleMask.contains(.nonactivatingPanel) ?? false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas { removeTrackingArea(area) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseEnteredAndExited, .mouseMoved,
                                                                  tracksAlways ? .activeAlways : .activeInKeyWindow,
                                                                  .inVisibleRect], owner: self))
        }

        /// **A window that loses the keyboard ends the hover of its presses**: the key window's tracking sends no
        /// `mouseExited` then, so the lighter look of a badge or a chip stayed until the pointer came in and went out
        /// again. A view that leaves its window ends it too, and its watch of the window goes with it.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let resigned { NotificationCenter.default.removeObserver(resigned) }
            resigned = nil
            hovers(false)
            updateTrackingAreas()
            if window == nil { reaction.end() } else if avatar != nil { AvatarClock.shared.add(spot: self) }
            guard let window, !tracksAlways else { return }
            // no queue: the window posts it on the main thread, and the block runs there at once
            resigned = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window,
                                                              queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.hovers(false) }
            }
        }

        private func hovers(_ inside: Bool) {
            guard inside != hovering else { return }
            hovering = inside
            hover(inside)
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
        override func mouseEntered(with event: NSEvent) {
            NSCursor.pointingHand.set()
            hovers(true)
        }
        override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
        override func mouseExited(with event: NSEvent) { hovers(false) }
        /// A press in a window that is not in front opens the badge too, as the link under it did.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        /// A press on a badge never moves the window, whose content runs to its top edge.
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { pressed = true }
        /// A double click opens it once.
        override func mouseUp(with event: NSEvent) {
            defer { pressed = false }
            if pressed, event.clickCount <= 1, bounds.contains(convert(event.locationInWindow, from: nil)) { open() }
        }
    }
}
