import FleetCore
import SwiftUI

/// Who said a message of a chat that the owner reads: the name over a run of bubbles, with its mark.
enum ReadChatSpeaker: Equatable {
    case agent(String)
    case person(String)

    var name: String {
        switch self {
        case .agent(let agent): People.agentWord(agent)
        case .person(let name): name
        }
    }
}

/// One message in a bubble: at the right when the agent of the page said it (`ours`), else at the left.
struct ReadChatMessage {
    let id: String
    let ours: Bool
    let who: ReadChatSpeaker
    let text: String
    /// An agent's words to another agent are drawn from their Markdown, as in its chat; the words of a conversation with
    /// a person stay plain text, as the chat app carried them.
    let markdown: Bool
    let created: Double?
    /// What stands under the bubble and always shows: how a reply was delivered, or that a person's message waits.
    var under: AnyView? = nil
    /// Files stand under it (`under`): a message of files and no words has no bubble over them (CHAT-APPS.md 8.1).
    var files = false
}

/// One line in the middle of the chat, between its bubbles, in the look of its time stamps: what the agent asked the
/// owner and what he answered, which the other side of the chat never sees.
struct ReadChatNote {
    let id: String
    let created: Double?
    let symbol: String
    let who: String
    let state: (words: String, attention: Bool)?
    let text: String
}

/// One entry of a chat that the owner reads and does not write in (`ReadChat`).
enum ReadChatEntry: Identifiable {
    case message(ReadChatMessage)
    case note(ReadChatNote)

    var id: String {
        switch self {
        case .message(let message): message.id
        case .note(let note): note.id
        }
    }

    var created: Double? {
        switch self {
        case .message(let message): message.created
        case .note(let note): note.created
        }
    }
}

/// **A conversation that the owner reads, drawn as a chat** (the owner, 6 November 2026: "it needs to look like a
/// chat", and his yes to its mockup the same day; the look of the inbox of his other product, where he reads a buyer's
/// conversation with his store): the agent of the page at the right and the other side at the left, both in bubbles,
/// with the speaker's name over each run of its messages, the day and the time in the middle when an hour or a day lies
/// between two messages (`ChatStamp`), and the newest at the bottom, where the chat opens.
///
/// **Both sides have a bubble** because the bubble at the right of the agent's own chat is always his words: here a
/// filled one is the agent of the page and an outlined one the other side, and a name says whose run it is. **No
/// composer and no Pause of its own**: he reads what the two sides wrote. The time and Copy of a message are on hover,
/// beside its bubble, as in his own chat.
struct ReadChat: View {
    let entries: [ReadChatEntry]
    /// What stands under the newest entry: the reading's own line.
    var footer: AnyView? = nil
    /// The store whose new readings wait while the chat moves (`FleetStore.scroll(_:moving:)`).
    var store: FleetStore? = nil
    @State private var end = ChatEnd()
    /// The rows whose words can be selected: the row under the pointer and the row whose words he pressed last.
    @State private var selection = ChatSelection()
    /// **Its first frame lays out its newest rows only**, as an agent's chat does (`ManagerView.rows`, `ChatRows`):
    /// `firstRows` entries, then `rowsPerTurn` more a moment after each frame, until all stand, while it keeps its
    /// bottom. A conversation of no more entries, and rows that do not fill its room, stand all at once.
    @State private var rows: ChatRows
    /// The step to its next rows (`ChatWaits.grow`): one at a time, and none after the chat went.
    @State private var waits = ChatWaits()
    static let firstRows = ManagerView.firstRows, rowsPerTurn = ManagerView.rowsPerTurn
    /// Its entries at its first draw and at its last, in the store's record of the chats' draws (`FleetStore.chatDraws`,
    /// which a test reads), under a key that no agent's name can be: those have no capitals.
    static let drawKey = "ReadChat"

    init(entries: [ReadChatEntry], footer: AnyView? = nil, store: FleetStore? = nil) {
        self.entries = entries
        self.footer = footer
        self.store = store
        _rows = State(initialValue: entries.count > Self.firstRows ? .first(Self.firstRows) : .whole)
    }

    /// Between two runs of messages, and over a line in the middle.
    private static let runGap: CGFloat = 18
    /// Between two bubbles of one run.
    private static let bubbleGap: CGFloat = 6

    var body: some View {
        // the newest rows of the first frames while they grow; each row is drawn after the entry before it in the whole
        // chat, so a row looks as it will once all stand (its time over it, its speaker's name)
        let shown = rows.growing.map { entries.count > $0 ? Array(entries.suffix($0)) : entries } ?? entries
        let hidden = entries.count - shown.count
        let _ = store?.drewChat(Self.drawKey, entries: shown.count)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, entry in
                        let previous = hidden + index > 0 ? entries[hidden + index - 1] : nil
                        let stamp = entry.created.flatMap { ChatStamp.time($0, after: previous?.created) }
                        if let stamp { ChatStamp(time: stamp).padding(.top, previous == nil ? 0 : Self.runGap) }
                        row(entry, after: stamp == nil ? previous : nil, first: previous == nil || stamp != nil)
                            .wordsSelectable(in: selection, row: "\(entry.id)")
                            .accessibilityIdentifier("chat-item-\(entry.id)")
                    }
                    footer
                    Color.clear.frame(height: FleetSpace.bottom)
                    Color.clear.frame(height: 1).id("latest")
                }
                .threadRows(top: FleetSpace.block)
            }
            .keepsEnd($end)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // the rows that come after the first frame come in over what shows, which stays where it stands
            .defaultScrollAnchor(rows.keepsBottom ? .bottom : nil, for: .sizeChanges)
            .onAppear { grow() }
            .onChange(of: rows) { before, now in
                // the last rows stand: a chat that follows its end stands there
                if before.growing != nil, now.growing == nil, end.followsLatest { proxy.scrollTo("latest", anchor: .bottom) }
                grow()
            }
            // newest rows that do not fill the room would stand at its top and move down as the rest came: all at once
            .onScrollGeometryChange(for: Bool.self, of: { $0.contentSize.height <= $0.containerSize.height }) { _, short in
                if short { rows.fits() }
            }
            // its step to the next rows ends with it (`ChatWaits`)
            .onDisappear { waits.end() }
            // What scrolls up fades under the name over it instead of being cut by it, as an agent's chat fades under its
            // pill (`topFade`).
            .topFade(24)
            // No row gets or loses its selectable words while the chat moves (`ChatWordsSelection`).
            .scrollsAsAChat(selection, store: store)
            // A message that comes while he reads the newest stands under it, and the chat follows it there.
            .onChange(of: entries.last?.id) { _, _ in
                if end.followsLatest { proxy.scrollTo("latest", anchor: .bottom) }
            }
        }
    }

    /// **The next rows after the first frame** (`rows`), as an agent's chat takes them (`ManagerView.grow`):
    /// `rowsPerTurn` more a moment after the frame that this one draws, so that a key or a click that came meanwhile goes
    /// first, until all stand; then the bottom is let go one update later (`ChatRows.settled`).
    private func grow() {
        let all = entries.count
        // one step waits at a time: the step of a frame that came again takes the place of the one before it
        waits.grow?.cancel()
        if let first = rows.growing, first < all {
            waits.grow = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
                rows.grow(fill: 0, by: Self.rowsPerTurn, of: all)
            }
        } else if rows.growing != nil {
            // no more entries than the first frame's: they all stand already
            rows.all()
        } else if rows.keepsBottom {
            waits.grow = Task { @MainActor in
                guard !Task.isCancelled else { return }
                rows.settled()
            }
        }
    }

    /// An entry under the one before it: a bubble of the same speaker's run closes up under it, a new run starts with
    /// its speaker's name, and a line in the middle stands on its own.
    @ViewBuilder private func row(_ entry: ReadChatEntry, after previous: ReadChatEntry?, first: Bool) -> some View {
        switch entry {
        case .message(let message):
            let sameRun: Bool = if case .message(let before) = previous { before.who == message.who && before.ours == message.ours } else { false }
            VStack(alignment: message.ours ? .trailing : .leading, spacing: 5) {
                if !sameRun { speaker(message) }
                ReadBubble(message: message)
            }
            .padding(.top, sameRun ? Self.bubbleGap : first ? 0 : Self.runGap)
        case .note(let note):
            noteLine(note).padding(.top, first ? 0 : Self.runGap)
        }
    }

    /// The name over a run, with its mark beside it on the run's own side.
    private func speaker(_ message: ReadChatMessage) -> some View {
        HStack(spacing: 6) {
            if !message.ours { mark(message.who) }
            Text(message.who.name).lineLimit(1)
            if message.ours { mark(message.who) }
        }
        .font(ChatStyle.detail).foregroundStyle(FleetStyle.muted)
        .frame(maxWidth: .infinity, alignment: message.ours ? .trailing : .leading)
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func mark(_ who: ReadChatSpeaker) -> some View {
        switch who {
        case .agent(let agent): AgentGlyph(name: agent, size: GlyphSize.inline)
        case .person: Image(systemName: "person.crop.circle").font(IconMetrics.symbol(13)).accessibilityHidden(true)
        }
    }

    /// What the agent asked the owner, or what he answered: in the middle, in the stamps' size, with its state where it
    /// waits for him. Its whole text is on hover.
    private func noteLine(_ note: ReadChatNote) -> some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: note.symbol).font(IconMetrics.symbol(11)).accessibilityHidden(true)
                Text(note.who)
                if let state = note.state {
                    Text(state.words).foregroundStyle(state.attention ? Color.orange : FleetStyle.muted)
                }
            }
            if !note.text.isEmpty {
                Text(verbatim: note.text).lineLimit(3).multilineTextAlignment(.center).selectableWords()
            }
        }
        .font(ChatStyle.detail).foregroundStyle(FleetStyle.muted)
        .frame(maxWidth: .infinity)
        .help(note.text)
        .accessibilityElement(children: .combine)
    }
}

/// One message of a `ReadChat` in its bubble, with its time and Copy beside it on hover, on its last line and taking no
/// height, as the owner's own message has them (`OwnerBubble`); what stands under it always shows.
struct ReadBubble: View {
    let message: ReadChatMessage
    @State private var hovered = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: message.ours ? .trailing : .leading, spacing: 4) {
            // a message of files and no words (a person's picture alone, CHAT-APPS.md 8.1) is its files, with no empty
            // bubble over them and its time on hover, as the owner's own message in his chat is; a message with no
            // words and no file (one whose file did not come) keeps its bubble, so that it and its time still show
            let filesAlone = message.text.isEmpty && message.files
            if !filesAlone { bubble }
            if let under = message.under {
                under.frame(maxWidth: .infinity, alignment: message.ours ? .trailing : .leading)
            }
            if filesAlone {
                // the time under the files on hover, at their side: the files take the column's whole width, so a
                // time beside them, as beside a bubble, would stand at the column's other edge
                time.font(ChatStyle.detail).foregroundStyle(FleetStyle.muted).frame(height: 20)
                    .opacity(hovered ? 1 : 0).accessibilityHidden(!hovered)
            }
        }
        .contentShape(Rectangle()).onHover { hovered = $0; if !$0 { copied = false } }
        .contextMenu {
            if !message.text.isEmpty {      // never a copy of no words, which would empty the clipboard
                Button("Copy message", systemImage: "square.on.square") { copyMessage(message.text) }
                    .labelStyle(.titleAndIcon)
            }
        }
    }

    private var bubble: some View {
        BubbleLayout(trailing: message.ours) {
            words
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background {
                    // The agent of the page in the fill of the owner's own bubble, the other side in its outline.
                    let shape = RoundedRectangle(cornerRadius: ChatStyle.bubbleRadius)
                    if message.ours { shape.fill(ChatStyle.bubble) } else { shape.strokeBorder(FleetStyle.hairline(0.16), lineWidth: 1) }
                }
                .overlay(alignment: message.ours ? .bottomLeading : .bottomTrailing) {
                    footer.fixedSize()
                        .alignmentGuide(.leading) { $0[.trailing] + 8 }
                        .alignmentGuide(.trailing) { $0[.leading] - 8 }
                        // Its middle on the middle of the last line: the bubble's 12 points under it, then half a line.
                        .alignmentGuide(.bottom) { $0[VerticalAlignment.center] + 12 + ChatStyle.line / 2 }
                }
        }
    }

    @ViewBuilder private var words: some View {
        if message.markdown {
            MessageText(text: message.text, chat: true).equatable()
        } else {
            Text(verbatim: message.text).font(ChatStyle.font).lineSpacing(ChatStyle.lineSpacing)
                .foregroundStyle(FleetStyle.text).selectableWords().fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Its time and Copy, under the pointer only: Copy next to the bubble on either side.
    private var footer: some View {
        HStack(spacing: 10) {
            if message.ours { time }
            if !message.text.isEmpty {      // never a copy of no words, which would empty the clipboard
                MessageAction(symbol: copied ? "checkmark" : "square.on.square", label: String(l10n: "Copy message")) {
                    copyMessage(message.text); copied = true
                }
            }
            if !message.ours { time }
        }
        .font(ChatStyle.detail).foregroundStyle(FleetStyle.muted).frame(height: 20)
        .opacity(hovered ? 1 : 0).allowsHitTesting(hovered).accessibilityHidden(!hovered)
    }

    @ViewBuilder private var time: some View {
        if let created = message.created { Text(messageAge(created)).help(fleetDate(created)) }
    }
}

/// **A chat that the owner reads, under its name, with the way back over the name**: the name and the back link stand
/// where every page has its own, with the page's actions at the right, and they stay while the chat under them scrolls,
/// because a name that scrolls out of reach is no name. The chat stands in the column of prose (`ReadChat`).
struct ReadChatPage<Actions: View, Chat: View>: View {
    let title: String
    let back: FleetBack
    @ViewBuilder var actions: Actions
    @ViewBuilder var chat: Chat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageHeader(title) { actions }
                .frame(maxWidth: FormMetrics.formWidth, alignment: .leading)
                .padding(.top, FleetSpace.top)
                .overlay(alignment: .topLeading) { back.padding(.top, FleetSpace.back) }
                .fleetColumn()
            chat.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }
}
