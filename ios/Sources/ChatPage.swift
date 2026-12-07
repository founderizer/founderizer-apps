import FleetCore
import FleetMark
import SwiftUI
import UIKit

/// One agent's chat: the owner's messages in a grey bubble at the right and the agent's reports as bare text at the
/// left, as the Mac draws them (the owner's yes of 28 October 2026 to D-6: one look for his message on both screens),
/// a mark for the day and the time after a gap, and one time under the newest run. A message he wrote in WhatsApp or
/// Discord carries that app's mark on its bubble's corner. The requests the agent raised and that wait for him stand in
/// the conversation where they were raised, to answer there. The composer sends a message, and a long press on the last
/// message of this phone corrects it (MOBILE-APP.md 10). The manager's chat is where the owner writes a goal, as on the
/// Mac.
///
/// The shape is this platform's own chat: messages that follow each other from one side, in one client and within
/// five minutes, are one run, and the composer is one capsule of glass that grows with the text, with the
/// conversation scrolling under it. Over the conversation, the agent's mark and name stand in one glass
/// pill that opens its page; under his last message, the Mac's waiting line says what the answer waits for.
///
/// The conversation comes one page at a time from `GET /ui/mobile/chat/<agent>`: the last 30 items when the page
/// opens, then the items after its cursor while it stays open.
struct ChatPage: View {
    let store: MobileStore
    let agent: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.markTeam) private var team
    /// One line of the composer's text, so "+" and Send stand on that line's centre at every text size.
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22
    /// **Whether the chat follows its newest message, and the drag that may put the keyboard away** (`ChatPin`): at the
    /// newest message, or within 100 points of it, a new one may move the view, the Mac's own rule. While the owner
    /// reads further up, nothing pulls him down ("incoming updates must not pull a reader away from older messages"). A
    /// drag that began at the chat's end with the keyboard up and puts the keyboard away keeps the chat at its end (fix
    /// round 3, items 25 and 39), and the drag's own end does not undo it.
    @State private var pin = ChatPin()
    /// The view is at the newest message, or within 100 points of it, so a new one may move it.
    private var followsLatest: Bool { pin.follows }
    /// The composer's field has the cursor: a tap anywhere on its capsule gives it (fix round 2, item 53).
    @FocusState private var composerFocused: Bool
    /// **The waiting line as it showed in the frame before this one, or the run that took its place** (`WaitingHandoff`):
    /// a reply that comes then takes the line's place (`ArrivalFade`), as on the Mac, and keeps the line's words to its
    /// cross-fade's end: the line has gone from the frame after the reply came.
    @State private var handoff = WaitingHandoff()
    /// **His Send held back words that look like a key** (`ChatKeyPrompt`, `MobileStore.ChatKeyHold`; the owner, 22
    /// November 2026: "Keep it, as on the Mac"): the composer's line says so, in the words of Needs you's field, with
    /// Keep it, which sends those exact words. It belongs to these words of this send, in this mode: an edit of the box,
    /// or a correction that opens or ends, ends it, and the next Send asks again.
    @State private var keyPrompt = ChatKeyPrompt()
    /// **The talk with this agent, while its screen is up** (elements 6 and 7; `TalkSession`).
    @State private var talk: TalkSession?
    /// **A card that folds keeps its top edge where it stands** (`FoldFloor`, FleetCore; the owner, 1 December 2026:
    /// his press of Done "did not respond at all ... ALL cards need to be super responsive and smooth"): the chat keeps
    /// its height while the card folds, so the rows over it stay under his finger, until its next move to its end. The
    /// measures stand where no change draws the chat again (`ChatFoldBox`): a card's height changes in each frame of
    /// its fold.
    @State private var foldBox = ChatFoldBox()
    /// One more when the least height changes outside the chat's drawing: the body reads it again.
    @State private var foldDraw = 0
    /// Inline quote reply bar docked over the composer while the owner types a reply to a selected excerpt.
    @State private var quoting: QuoteDraft?

    private struct QuoteDraft: Hashable {
        let excerpt: String
        let editingID: UUID?
        let initialReply: String
    }

    private var items: [MobileChatItem] { store.items(for: agent) }
    /// The open requests this agent raised, the oldest first, as the conversation reads.
    private var needs: [OwnerNeed] { store.openNeeds.filter { $0.by == agent }.sorted { $0.raised < $1.raised } }
    /// **Every request of this agent that the chat places: the open ones and the answered ones** (fix round 2, item
    /// 103), so an answered one folds where it stood. An item that the hub's two lists both name for a moment is open.
    private var requests: [OwnerNeed] {
        let open = needs
        let ids = Set(open.map(\.id))
        return open + store.answeredNeeds.filter { $0.by == agent && !ids.contains($0.id) }
    }
    /// **What the composer writes** (`ComposerMode`, #188): this agent's draft, or the correction of one message of
    /// this chat. The correction that he opened in another chat is that chat's: its words stood in this composer too,
    /// with a Send that sent nothing, whenever this chat had a message of its own to correct.
    private var mode: ComposerMode { store.correction(in: agent).map { .correction(of: $0.item.key) } ?? .draft }
    /// The owner corrects a message of this chat now.
    private var isCorrecting: Bool { mode != .draft }
    /// The request that waits for its receipt, when it belongs to this chat. It stays on screen until the hub
    /// confirms it or refuses it definitively, and a confirmed one until the chat's read brings the message itself.
    private var waiting: PendingRequest? {
        // (this chat's own lane: a request of another chat or a card that waits meanwhile hides nothing of it, R23)
        for request in [store.messageRequest(to: agent), store.delivered] {
            // (his message under a card is no message of the chat: its card shows it, with the lines under the card)
            if let request, request.needID == nil, request.command == nil, (request.recipient ?? "manager") == agent {
                return request
            }
        }
        return nil
    }
    /// **His answers in words to requests of this agent, on their way or taken, until the chat's read brings each
    /// message itself** (the owner, 14 November 2026: "When I reply to a card, the conversation should follow!"), the
    /// oldest first: each is his message in this chat, as the hub writes it, from the frame he sends it. An option
    /// that he pressed is none: its card shows it. An answer that did not go is none either: its card says "Not
    /// sent", with Try again.
    private var waitingAnswers: [PendingRequest] {
        let asked = Set(requests.map(\.id))
        var going = store.deliveredAnswers.filter { $0.needID.map(asked.contains) == true }
        // (each card's own answer in its lane, R23)
        for need in requests.map(\.id) {
            if let request = store.answerRequest(for: need), request.answersInWords, !request.text.isEmpty,
               store.givenAnswer(to: need) != nil, !going.contains(where: { $0.requestID == request.requestID }) {
                going.append(request)
            }
        }
        return going
    }
    /// The composer writes the correction while one is open, and this agent's draft otherwise.
    private var text: Binding<String> {
        isCorrecting
            ? Binding(get: { store.correctionText }, set: { store.correctionText = $0 })
            : Binding(get: { store.draft(for: agent) }, set: { store.setDraft($0, for: agent) })
    }
    private var trimmed: String { text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var quotes: [ChatQuote] { isCorrecting ? [] : store.quotes(for: agent) }
    private var composed: String { isCorrecting ? trimmed : ChatQuote.compose(quotes, message: text.wrappedValue) }
    private var typedWords: String { isCorrecting ? text.wrappedValue : ChatQuote.ownerTypedText(quotes, message: text.wrappedValue) }
    /// The key of this chat's composer, for the files that the owner picked.
    private var composerKey: String { MobileStore.stageKey(agent: agent) }
    /// The files of this composer that the hub already holds. A correction carries none: it replaces the words of
    /// one message, and the files of that message stay with it.
    private var files: [Int] {
        // (a file that a message of this chat carries already is on its way with it: `filesOnTheirWay`)
        let away = store.filesOnTheirWay(in: composerKey)
        return isCorrecting ? [] : store.readyFiles(for: composerKey).filter { !away.contains($0) }
    }
    private var canSend: Bool {
        // (this chat's own lane, R23: a send of another chat, a card or a task holds nothing here)
        guard store.canWrite(in: store.chatScope(for: agent)), store.canChat(with: agent),
              composed.count <= MobileStore.textLimit else { return false }
        guard !isCorrecting else { return !trimmed.isEmpty }
        if store.filesAreWaiting(for: composerKey) { return false }
        return !composed.isEmpty || !files.isEmpty
    }

    var body: some View {
        // The chat's least height in this frame (`foldLeast`), read where it draws: it comes in the frame that a card
        // begins to fold, and in that frame's layout.
        let least = foldLeast
        // The chat's draw count, read here in its own body (a read in ScrollViewReader's closure drew only that closure
        // again, with the `least` of before): a tick of the box draws the chat, so `least` follows the box's
        // (`ChatFoldBox.tick`), and every count lays the rows out again (`LeastHeight.draw`).
        let draw = foldDraw &+ foldBox.tick.count
        // **One plain stack, not a lazy one** (fix round 1): a lazy stack measures the rows it has not drawn by guess, so
        // the end the chat opened at was a guess too — Nova's newest message stood under the composer and Manager's at
        // the largest text size stopped before its end. A chat holds its last pages, tens of items, and every one of
        // them is measured before the first frame.
        let rows = self.rows
        ScrollViewReader { proxy in
            ScrollView {
                // His time stands under the newest run, also when a card follows it.
                let newest = rows.last { $0.isRun }?.id
                // The chat's last row for a reply's arrival: the row of what he asked for, which comes with the reply
                // and stands under it, takes no line's place.
                let lastShown = rows.last { !$0.isAsk }?.id
                let arrived = store.arrivals[agent] ?? [:]
                // **The rows at their own height, and under them the room of a card that folds** (`LeastHeight`,
                // `FoldFloor`), over the conversation's end.
                VStack(alignment: .leading, spacing: 0) {
                    LeastHeight(least: least, box: foldBox, draw: draw) {
                        VStack(alignment: .leading, spacing: 10) {
                            // **A chat that opened with nothing read says so after a second** (fix round 2, item 104):
                            // the one loading look in its first slot, held half a second once it shows
                            // (`MobileStore.settle`). On a slow hub the chat stood empty until its read came.
                            if isBlank && !store.hasRead(chat: agent) && store.readCanCome {
                                LoadingLine(String(l10n: "Reading…"))
                            }
                            ForEach(rows) { row in
                                switch row {
                                case .run(let run):
                                    if let stamp = run.stamp { stampLine(stamp) }
                                    // **A reply takes the waiting line's place in one cross-fade** (D-6, fix round 3d):
                                    // the line went, and its place stood empty for three frames before the reply's fade
                                    // began.
                                    let arrival = Self.arrival(of: run, isLast: row.id == lastShown,
                                                               arrived: Set(arrived.keys),
                                                               line: handoff.line(for: row.id))
                                    bubbles(run, isNewest: row.id == newest, arrived: arrived, taking: arrival.taking)
                                case .request(let need, let stamp, let spoken):
                                    // A card raised an hour or a day after the row over it has its own mark.
                                    if let stamp { stampLine(stamp) }
                                    // **The request card in the chat** (D-7): what the agent asks him, answered where
                                    // it is asked, on the text column as the agent's words are (fix round 2, item 78:
                                    // it stood 2 points wider at each side). Answered, it is two lines (item 103).
                                    // **The stack's 10 points from the message above it, as between two runs** (margins
                                    // pass, fault 19): 4 more made it 14, though it belongs to the message above it.
                                    // **Measured in the chat's layout** (`CardShrinks`): a card that gets smaller with
                                    // no fold (Details closed, a line under it that goes) keeps its top too
                                    CardShrinks(id: need.id, box: foldBox) {
                                        NeedCard(store: store, need: need,
                                                 answerFiles: items.last { $0.answer_to == need.id }?.attachments ?? [],
                                                 spoken: spoken)
                                            // its presses that make it taller or shorter tell the chat in their own
                                            // update (`ChatFoldBox.grows`, `shrinks`)
                                            .environment(\.chatFolds, foldBox)
                                            // its top in the chat's content: only a card whose top shows keeps it as it
                                            // folds or gets smaller
                                            .onGeometryChange(for: CGFloat.self) {
                                                $0.frame(in: .named(Self.content)).minY
                                            } action: { foldBox.tops[need.id] = $0 }
                                    }
                                case .ask(let ask):
                                    // What he asked for here, under the reply of its turn: a tap opens its task.
                                    AskLine(store: store, row: ask)
                                }
                            }
                            // **What the answer waits for** ("Thinking"), its room kept from the send's first frame
                            // (fix round 2, item 74), so it comes into it at the receipt and moves nothing; it fades
                            // in. **It goes in one frame, and a reply that takes its place draws its last words at the
                            // top of the reply's own place, where the two cross-fade** (`ArrivalFade`; fix round 3d),
                            // so no frame shows neither.
                            if let line = waitingLine {
                                ChatWaitingLine(waiting: line.waiting, agent: agent)
                                    // Only its opacity moves: its place follows the conversation in the same frame.
                                    .animation(.easeOut(duration: 0.15)) { $0.opacity(line.shows ? 1 : 0) }
                                    .accessibilityHidden(!line.shows)
                                    .transition(.identity)
                            }
                        }
                        // the rows' own height: rows that fill the room of a folded card leave none
                        // (`FoldFloor.laidOut`)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            foldBox.natural = height
                            // (not while the room closes: the close goes to these rows' height, and clears at its end)
                            if !foldBox.closes, foldBox.floor.laidOut(Double(height)) { foldDraw &+= 1 }
                        }
                    }
                    // A least height that comes with a fold comes in that frame, also in a transaction that moves
                    // (a reading that brings a card): risen over 0.25 s, it stood under the rows' height while the card
                    // folded, and they moved. Only its close moves (`ChatFoldBox.closes`).
                    .transaction(value: least) { if !foldBox.closes { $0.animation = nil } }
                    // The end of the conversation, under the last run's time and under the room of a folded card: the
                    // stack's 10 points above it and its own 2 were the 12 at its foot, so a scroll to it shows the
                    // newest message whole.
                    Color.clear.frame(height: 12).id(Self.end)
                }
                // **The app's 16-point sides** (margins pass, fault 9): the column was 14, and the agent's words, the
                // cards and the lines stood 2 points in from it, so his bubbles alone reached 2 points past the edge
                // that every other page keeps.
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                // the content's own space, where the scroll view's geometry counts too: the cards' tops (`FoldFloor`)
                .coordinateSpace(.named(Self.content))
            }
            // The scroll view that opens with messages stands at their end, whatever its own anchor makes of the
            // composer under it: a scroll that is already there moves nothing.
            .onAppear {
                foldBox.onScreen = true
                foldBox.appeared = ProcessInfo.processInfo.systemUptime
                if !isBlank { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // **A chat's first messages come into a new scroll view, which opens at its end**: the first frame with
            // messages shows the newest one above the composer, and nothing moves after it. Into the scroll view
            // that stood empty they came at its top and then scrolled through the whole conversation to the newest
            // one — about 2,600 pt in 165 ms, with text sharp under the title until the push ended — or, in a short
            // one, came 31 px low and slid up over 200 ms.
            .id(isBlank)
            .background(Brand.canvas)
            // It opens at the end, a short chat sits on the composer, and what comes or goes at the end — a message,
            // the keyboard — keeps the end in view while he is there and keeps his place while he reads above.
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(.bottom, for: .alignment)
            // **A card that a press made taller grows under the view, and nothing over it moves** (`TopKeep`, `SizeAnchor`)
            .modifier(SizeAnchor(follows: followsLatest, anchor: foldBox.anchor))
            .scrollDismissesKeyboard(.interactively)
            // **Nothing reads sharp under the composer** (fix round 2, items 52 and 91): the system's soft edge fades
            // the conversation where it runs under the glass and in the band below it.
            .softBottomEdge()
            .onScrollPhaseChange { oldPhase, phase, context in
                if phase == .interacting || phase == .tracking {
                    if oldPhase == .idle { foldBox.touchFollowed = followsLatest }
                    // At its end with the keyboard up: the drag may be the one that puts the keyboard away.
                    pin.touched(fromIdle: oldPhase == .idle, keyboardUp: context.geometry.contentInsets.bottom > 200)
                    // his own drag: the chat's top that a card's press kept is his to move (`TopKeep`); a touch that
                    // does not move it (a tap on the card, which tracks) keeps it
                    if phase == .interacting { foldBox.endKeep() }
                } else if phase == .decelerating {
                    // **The drag's release flings the chat after the keyboard has gone** (fix round 3, items 25 and 39):
                    // it came back to its end with the keyboard, and the release's speed then carried it 166 points to
                    // its top over 0.5 s. A still scroll to the end in the fling's first frame stops it there.
                    if pin.flung() { Self.still { proxy.scrollTo(Self.end, anchor: .bottom) } }
                } else if phase == .idle && oldPhase != .animating {
                    // the room of a folded card is no row under the view (`FoldFloor`): a chat at its last row is at
                    // its end; and while a card's press keeps its top, a touch with no drag leaves the following as it
                    // was (`TopKeep.touched`)
                    let atEnd = foldBox.anchor.keep.touched(
                        atEnd: Self.toEnd(context.geometry)
                            - CGFloat(foldBox.floor.room(natural: Double(foldBox.natural))) < 100,
                        followed: foldBox.touchFollowed)
                    // Back at its end with the keyboard: it stays there until his next drag. After a drag that began
                    // at the end with the keyboard up, the keyboard may still be going: the wait below decides
                    // (`ChatPin.settleWait`). Else the chat follows where it stands.
                    pin.rested(atEnd: atEnd)
                }
            }
            // **The keyboard may still be going after such a drag: a drag that did not put it away is an ordinary
            // scroll**, 600 ms after it ended. One wait, which his next touch, his own message, the keyboard's leave and
            // the chat's own leave end (`ChatPin`): it was a task that nothing ended, and after his own message in that
            // time it took the chat off its end again, with the place of before the message.
            .task(id: pin.settleWait) {
                guard let wait = pin.settleWait else { return }
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                pin.settled(wait)
            }
            // **While he is at the end, the end stays in view**: when what the chat holds grows — a reply, the waiting
            // line, a request's card, a picture's place — or the room for it changes — the composer, the keyboard,
            // the line over the page — the newest line stands again on the composer, in the same frame. **The room
            // counts the insets** (fix round 2, items 73 and 77): the keyboard, the composer and the line over the page
            // change the scroll view's insets and not its frame, so the newest message stayed where the keyboard had
            // been, 45 to 145 points under the composer, and the next message jumped the chat 163 points.
            .onScrollGeometryChange(for: Room.self) { geometry in
                Room(content: geometry.contentSize.height, visible: geometry.visibleRect.height,
                     top: geometry.contentInsets.top, bottom: geometry.contentInsets.bottom)
            } action: { old, new in
                // **A drag that puts the keyboard away keeps a chat that was at its end there** (fix round 3, items 25
                // and 39), as Messages does: the drag itself scrolled the chat, and once the keyboard had gone the
                // newest message stood under the composer and a reply came out of view. The chat goes back to its end
                // with the keyboard, over its 0.25 s; nothing moves after the keyboard has gone.
                if new.bottom < old.bottom - 40, pin.keyboardWent() {
                    foldBox.endKeep()
                    // At the animation's end a still scroll to the end stops what is left of the drag's own motion: it went
                    // on and took the chat 350 points away from its end over 0.75 s after the keyboard had gone.
                    // The room of a folded card closes in the same motion (`FoldFloor`).
                    closeFoldRoom(motion: true, own: true)
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(Self.end, anchor: .bottom) } completion: {
                        // (not after his next drag began meanwhile: the chat is his to move then)
                        if pin.repinned { Self.still { proxy.scrollTo(Self.end, anchor: .bottom) } }
                    }
                    return
                }
                let room = old.visible != new.visible || old.top != new.top || old.bottom != new.bottom
                // **A card that a press made taller stays where it grew** (`TopKeep`): a change of the content alone
                // leaves the chat where it stands while the keep stands; a move of its room ends it (also while a touch
                // of his tracks), before the room of a folded card closes in that move
                let follows = foldBox.follows(room: room)
                guard followsLatest, old != new else { return }
                // **The keyboard, the composer or a bar moved the chat's end: the room of a folded card closes with
                // that move, in the chat's 0.25 s** (`FoldFloor`): kept, it stood over the keyboard and pushed the
                // newest rows out of the view; gone in one frame, every row dropped by it. A change of the content
                // alone is no such move: the room's own close changes it in each frame.
                if room { closeFoldRoom(motion: true, own: true) }
                guard follows else { return }
                Self.still { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // **The room of a folded card that stands wholly under the view goes at once** (`FoldFloor`): he reads
            // above it, and nothing that shows moves then.
            .onScrollGeometryChange(for: FoldWindow.self) { geometry in
                FoldWindow(top: geometry.visibleRect.minY + geometry.contentInsets.top,
                           bottom: geometry.visibleRect.maxY - geometry.contentInsets.bottom,
                           content: geometry.contentSize.height)
            } action: { _, now in
                foldBox.window = now
                let room = foldBox.floor.room(natural: Double(foldBox.natural))
                if room > 0, !followsLatest, Double(now.content - now.bottom) >= room - 0.5 {
                    Self.still { clearFoldRoom() }
                }
            }
            .onChange(of: items.last?.id) { old, id in
                // Only a new message in a chat that is already drawn moves the view, and only while he is at the end.
                guard old != nil, id != nil, followsLatest else { return }
                foldBox.endKeep()
                // the room of a folded card closes in the chat's 0.25 s, the newest row on the composer at its end
                closeFoldRoom(motion: true)
                Self.still { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .onChange(of: waiting?.requestID) { _, id in
                // **His own message is there in the frame his field empties in** (fix round 1), above the composer and
                // the keyboard, with no scroll to watch: it came 178 ms after the field cleared, at the end of an eased
                // scroll.
                guard id != nil else { return }
                pin.follow()
                foldBox.endKeep()
                // the room of a folded card goes at once: his message stands on the composer in that frame
                closeFoldRoom(motion: false, own: true)
                Self.still { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // **The chat follows the answer that he writes to a request**: his words stand at its end, also when he
            // wrote them in a card further up, and the agent's reply comes under them.
            .onChange(of: waitingAnswers.last?.requestID) { _, id in
                guard id != nil else { return }
                pin.follow()
                foldBox.endKeep()
                closeFoldRoom(motion: true)
                Self.still { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // **The last answer of this chat that waited with Undo leaves its wait** (`FoldFloor.answersEnd`): when it
            // went out, its card still folded, that is the chat's move to its end, and the room closes; Undo opens its
            // card into the room, and nothing closes.
            .onChange(of: heldHere) { before, now in
                guard now.isEmpty, !before.isEmpty, followsLatest else { return }
                let went = before.contains { id in requests.first { $0.id == id }.map(standsFolded) ?? false }
                // (his answer that went is the chat's move to its end, also where a press kept its top: `TopKeep`)
                let kept = went && foldBox.endKeep()
                guard foldBox.floor.answersEnd(went: went) || kept else { return }
                closeFoldRoom(motion: true)
                Self.still { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // **A row that comes at the chat's end while a card's press keeps its top** (a card raised with no message,
            // `TopKeep`): the chat moves to it, as it does to a new message, and the keep ends. With no keep, the anchor
            // at the end already shows it.
            .onChange(of: rows.last?.id) { _, _ in
                guard followsLatest, foldBox.endKeep() else { return }
                closeFoldRoom(motion: true)
                Self.still { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            // a new scroll view (`id(isBlank)`) has no room of a card of the one before, and its cards start again
            .onChange(of: isBlank) { _, _ in
                foldBox.heights.reset()
                foldBox.endKeep()
                // (and it opens at its end, whatever his last touch of the one before left: `ChatPin`)
                pin.reset()
                Self.still { clearFoldRoom() }
            }
            // The line as it shows. The frame that a reply comes in still holds the line before it, so the reply takes
            // that line's place; once the line has gone, the run that took it keeps its words to its cross-fade's end.
            .onChange(of: shownLine, initial: true) { old, now in
                var taker: String?
                if let old, now == nil, let last = rows.last(where: { !$0.isAsk }), case .run(let run) = last,
                   Self.arrival(of: run, isLast: true, arrived: Set((store.arrivals[agent] ?? [:]).keys),
                                line: old).taking != nil {
                    taker = last.id
                }
                handoff.follow(from: old, to: now, takenBy: taker)
            }
            // **A line that went is kept for its reply's cross-fade, and no longer** (`WaitingHandoff.lapses`): the run
            // that took a line kept it for good, and a line whose end no call followed would go to the next reply.
            .task(id: handoff.lapses(shown: shownLine != nil)) {
                guard let kept = handoff.lapses(shown: shownLine != nil) else { return }
                do { try await Task.sleep(for: .milliseconds(Int(ArrivalFade<EmptyView>.length * 1000) + 100)) }
                catch { return }
                handoff.lapsed(kept)
            }
        }
        // A card that comes or goes. An answered one folds to its two lines in one step (`NeedAnswered`). **Which cards
        // there are, not their order in the hub's two lists**: a request that he answers moves from the open list to
        // the answered one, behind the older answered ones, and that change of order alone animated the frame in which
        // the open card gives way to its fold, so the open card faded out, whole, over the fold and the rows under it
        // (seen in a simulator's recording, 14 November 2026).
        .animation(.easeOut(duration: 0.25), value: requests.map(\.id).sorted())
        .overlay {
            // **An empty chat shows his logo, muted, in the middle of the free space** (the owner, 20 October 2026:
            // "just the Founderizer logo, muted, centred"; his yes of 28 October 2026 to D-7 for the phone too). It
            // stood as a symbol, "No messages yet" and a sentence. A chat that was not read yet is not empty: it shows
            // nothing until its first read answers. Nor is a chat whose newest line the fleet's read names.
            if isBlank && store.hasRead(chat: agent) && store.agent(agent)?.last == nil {
                FounderizerMark(size: 96, plate: Self.emptyPlate, ink: Self.emptyInk)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .composerBar { composer }
        .task(id: agent) {
            store.beginWait(chat: agent)
            await store.refresh()
        }
        // What came while the chat was open draws at once the next time (item 75).
        .onDisappear {
            store.settleArrivals(of: agent)
            // a chat that comes on screen again has no room of a card that folded before, and its looks only prime
            // while it is off screen
            resetFoldRoom()
            foldBox.onScreen = false
        }
        .refreshable { await store.refresh() }
        .navigationTitle(agentName(agent))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The pill draws its own glass: the bar's shared one would be a second shape around it.
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .principal) { titlePill }
                    .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .principal) { titlePill }
            }
        }
        // **No message text under the title** (fix round 1): a chat opens at its end, so its words stood sharp under
        // the title and Back for the whole push (+62 → +410 ms), until the bar's soft edge came. The bar is the
        // page's own canvas from the first frame, and the pill and Back stand on it.
        .toolbarBackground(Brand.canvas, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        // **Talk at the top right** (element 6; the owner's yes of 25 November 2026): a spoken talk with this agent,
        // on a hub that takes it, on a phone that makes the words, in a chat that takes messages
        .toolbar {
            if VoiceNotes.shared.idle, TalkSession.shows(features: store.features, phoneReady: VoiceNote.phoneReady,
                                                        canChat: store.canChat(with: agent)) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { talk = .make(for: agent, in: store) } label: { Image(systemName: "waveform") }
                        .accessibilityLabel(Text("Talk"))
                        .accessibilityIdentifier("talk")
                }
            }
        }
        .fullScreenCover(item: $talk) { TalkPage(session: $0) }
        .hubBanner(store)
    }

    /// **The agent's mark and name in one glass pill over the conversation** (the owner's yes of 28 October 2026 to
    /// D-6): the mark at 20 points, moving while the agent works, grey while it is offline and dashed in setup. **The
    /// name opens the agent's own page** (D-5), with the "›" that says so, as a chat app opens a contact from the name
    /// over the conversation.
    private var titlePill: some View {
        Button { store.chatRoute.append(.agent(agent)) } label: {
            HStack(spacing: 8) {
                // With its presence dot, as every mark before a name (fix round 3, item 54; D-8 item 2).
                AgentMark(name: agent, state: state, size: 20)
                Text(agentName(agent)).font(.headline).foregroundStyle(Color.primary)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Brand.muted)
            }
            // The same room at the two ends of the capsule (margins pass, fault 21): the chevron's ink stood 15.5
            // points from the right end, the mark 12.5 from the left.
            .padding(.leading, 12).padding(.trailing, 11)
            // **Drawn 36 points high, its tap 44** (fix round 2, item 93): it was drawn 40.
            .frame(minHeight: 36)
            .titlePill()
            // **The dot stands over the glass, not in it** (fix round 3b, item 54): inside, the glass's vibrancy made
            // the green of work pale mint and the orange yellow in dark, with a grey halo and the glyph's line across
            // it. Over it, the dot is Chats' colour in every mode. Its place is the mark's corner, as on Chats.
            .overlay(alignment: .leading) {
                if state.hasDot(reduceMotion: reduceMotion) {
                    StatusDot(state: state, size: 8).offset(x: 24, y: 6).allowsHitTesting(false)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(agentName(agent)), \(state.words)")
        .accessibilityHint("Opens the agent's page")
        .accessibilityIdentifier("open-agent")
    }

    /// This agent's state, as its row on Chats shows it: at work also while the line under his last message says
    /// "Thinking" and moves, so the mark over the chat moves with the line's own.
    private var state: AgentState {
        guard let entry = store.agent(agent), let snapshot = store.snapshot else { return .unknown }
        return entry.mobileState(in: snapshot, isFresh: store.showsCurrent, thinking: shownLine?.moving == true)
    }

    /// **What the answer waits for, as the Mac's chat says it** (`ChatWaiting`, FleetCore; the owner's yes of 28
    /// October 2026 to D-6): "Thinking" while the agent holds his newest message and no reply names it, and "Usage
    /// limit" or "Not answering" while something that is not its work holds it. Nothing from a reading that is not
    /// current. **While his message is on its way the line keeps its room, unseen** (`shows` false; fix round 2, item
    /// 74): it shows at the receipt, in the room it had, so his bubble does not move when it comes. **So does an old
    /// reading that is being read again** (D-1 rule 2; fix round 3d): its words go, since an old reading cannot say
    /// that the agent works now, and come back when a read answers; nothing moves. A failed read has no line.
    private var waitingLine: (waiting: ChatWaiting, shows: Bool)? { waitingLine(answers: true) }

    /// The waiting line; `answers` false leaves his answers to requests out, as the rows of his asks wait
    /// (`asksWaitOn`).
    private func waitingLine(answers counted: Bool) -> (waiting: ChatWaiting, shows: Bool)? {
        let current = store.showsCurrent
        guard current || store.readsAgain, let entry = store.agent(agent), let snapshot = store.snapshot else {
            return nil
        }
        let pending: ChatWaiting.Pending
        var shows = current
        let answers = counted && Self.answersWait(entry, features: store.features)
        if let waiting {
            // A message the hub took and the chat's read has not brought yet is his newest message.
            if store.delivered?.requestID == waiting.requestID {
                pending = .waiting
            } else if waiting.refusal == nil, store.isSending(in: waiting.scope) {
                pending = .waiting
                // A line that already showed for his message before this one stays; else it waits for the receipt.
                shows = shows && Self.pending(in: items, turnEndedAfter: entry.turn_ended_after,
                                              answers: answers) == .waiting
            } else {
                return nil
            }
        } else {
            // a word of the agent with no link does not end the wait of a message that the hub calls late
            pending = Self.pending(in: items, turnEndedAfter: entry.turn_ended_after, answers: answers)
                .late(entry.chat_undelivered)
        }
        guard let line = ChatWaiting.of(agent: agent, pending: pending, sending: false, limit: entry.limit,
                                        // also when its server answers and his message does not arrive
                                        offline: !entry.helperIsRecent(serverTime: snapshot.time)
                                            || entry.chat_undelivered == true,
                                        until: { comingTime($0, now: store.hubNow) }) else { return nil }
        return (line, shows)
    }

    /// The waiting line while it shows.
    private var shownLine: ChatWaiting? { waitingLine.flatMap { $0.shows ? $0.waiting : nil } }

    /// **How a run comes into the chat** (D-6, fix round 3d): a run of the agent's words that came while the chat was
    /// open fades in, and when it is the last row it takes the place of the waiting line that showed over it, as the
    /// Mac's reply does (`ArrivalFade`). Under a card that waits at the end the line stood lower, under the card, and
    /// simply goes.
    static func arrival(of run: Run, isLast: Bool, arrived: Set<String>,
                        line: ChatWaiting?) -> (fades: Bool, taking: ChatWaiting?) {
        guard run.fromAgent, let first = run.items.first, arrived.contains(first.id) else { return (false, nil) }
        return (true, isLast ? line : nil)
    }

    /// **Whether this chat's line waits on his answer to a request too** (`ChatWaiting.waitsOnAnswers`, hub 1.283): the
    /// manager's chat, on a hub whose `turn_ended_after` counts such answers (`chat_waits_answers`). An older hub's
    /// turn end never counts one, and "Thinking" would stand under the card until the manager's next word.
    static func answersWait(_ entry: MobileAgent, features: Set<String>) -> Bool {
        ChatWaiting.waitsOnAnswers(role: entry.role, hubSays: features.contains(ChatWaiting.answersFeature))
    }

    /// **The message of his whose reply holds the row of his ask while that message is worked on**, as on the Mac
    /// (`ChatWaiting.asksWaitOn`): his newest message, never his answer to a request, whose card stands in no turn.
    /// `moving`: the line moves with his answers left out, so a message whose turn is over holds no row.
    static func asksWaitOn(_ lines: [MobileChatItem], moving: Bool) -> String? {
        moving ? lines.last { $0.kind == .message && $0.answer_to == nil }?.key : nil
    }

    /// What the hub shows about his newest message in this chat, by the Mac's rule (`FleetAgent.pendingChat`): only a
    /// reply that names that message answers it; a report since then that names none says nothing either way; a
    /// report the agent wrote first is no reply. **His answer to a request is no message that waits** (item 103), as on
    /// the Mac: "Thinking" stood under the folded card. **But in the manager's chat it is** (`answers`:
    /// `answersWait`, hub 1.283): the manager works on it in a turn of that chat, which ends the wait.
    /// **A message that the agent read in a turn that has ended is not worked on** (hub 1.110; the agent's
    /// `turn_ended_after`, as on the Mac): the manager wrote no reply to three messages that asked for none, and
    /// "Thinking" turned under them for more than an hour (10 November 2026).
    static func pending(in items: [MobileChatItem], turnEndedAfter: Double? = nil,
                        answers: Bool = false) -> ChatWaiting.Pending {
        guard let message = items.last(where: { $0.kind == .message && (answers || $0.answer_to == nil) })
        else { return .none }
        let replies = items.filter { $0.kind == .report && !$0.isPushed }
        if replies.contains(where: { $0.in_reply_to?.caseInsensitiveCompare(message.key) == .orderedSame }) {
            return .none
        }
        if replies.contains(where: { $0.in_reply_to == nil && $0.ts >= message.ts }) { return .spokenSince }
        if ChatWaiting.turnIsOver(sent: message.ts, turnEndedAfter: turnEndedAfter) { return .turnOver }
        return .waiting
    }

    /// What decides where the end of the chat stands: its content, the scroll view's height and its insets.
    private struct Room: Equatable {
        let content: CGFloat
        let visible: CGFloat
        let top: CGFloat
        let bottom: CGFloat
    }

    /// How far the end of the conversation stands below what shows over the composer: 0 at the end. The insets count,
    /// so a keyboard's 300 points under the composer are not taken for the end of the chat.
    static func toEnd(_ geometry: ScrollGeometry) -> CGFloat {
        geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY
    }

    /// A change of the view's place with no animation, whatever transaction it runs in.
    private static func still(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }

    /// **The empty chat's logo, muted, with its chevrons lighter than its plate in both appearances**, as the mark's own
    /// white chevrons are and as the Mac draws it (fix round 2, item 67): in dark the chevrons took the canvas, darker
    /// than the plate, and the logo read as its negative. Light keeps the bubble's plate and the canvas's chevrons; dark
    /// takes the Mac's two steps over the canvas.
    private static let emptyPlate = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0x1D / 255, green: 0x1E / 255, blue: 0x1F / 255, alpha: 1)
            : UIColor(named: "BrandBubble", in: nil, compatibleWith: traits) ?? .systemGray5
    })
    private static let emptyInk = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0x33 / 255, green: 0x34 / 255, blue: 0x36 / 255, alpha: 1)
            : UIColor(named: "BrandCanvas", in: nil, compatibleWith: traits) ?? .systemBackground
    })

    /// The id of the conversation's end.
    private static let end = "end"
    /// Nothing of the conversation is drawn yet: no message, no request of the agent's and none of his on its way, a
    /// message or an answer that he wrote.
    private var isBlank: Bool { items.isEmpty && waiting == nil && needs.isEmpty && waitingAnswers.isEmpty }

    // MARK: A card that folds keeps its place

    /// The name of the chat's content space, where the cards' tops and the scroll view's geometry count (`FoldFloor`).
    private static let content = "chat-content"

    /// **The chat's least height in this frame** (`FoldFloor`): its look at its cards, as each card stands by its own
    /// rule (`NeedCard`: folded once answered, and from his press while his answer waits with Undo or goes), read where
    /// the chat draws. So the least height comes in the frame that a card begins to fold, before its first smaller
    /// frame: a room that came at a measure of the card came a frame late, and the rows over it moved by that frame's
    /// step.
    private var foldLeast: CGFloat {
        let _ = foldDraw
        var open = Set<Int>(), folded = Set<Int>()
        for need in requests {
            if standsFolded(need) { folded.insert(need.id) } else { open.insert(need.id) }
        }
        let box = foldBox
        // While the chat is off screen (a page over it), its cards' looks only prime: a card answered elsewhere then
        // folds with tops and a view of before, and left a room for his return.
        guard box.onScreen else {
            box.floor.reset()
            box.floor.look(open: open, folded: folded, natural: Double(box.natural)) { _ in false }
            return 0
        }
        // **A card that he presses while the room closes keeps the height that shows** (both reviews of 1 December
        // 2026): the close stops where it stands, and does not clear the room at its end. That height is the close's
        // own at this moment, on its curve (`ChatFoldBox.closingHeight`).
        let shown = box.closes ? max(box.natural, box.closingHeight()) : box.natural
        let folds = box.floor.folds
        box.floor.look(open: open, folded: folded, natural: Double(shown)) { box.topInView($0) }
        if box.floor.folds != folds, box.closes {
            box.closes = false
            box.closeRun &+= 1
        }
        return CGFloat(box.floor.least)
    }

    /// The card of `need` stands folded by its own rule (`NeedCard`): answered, or from his press while his answer
    /// waits with Undo, waits for the hub, or goes.
    private func standsFolded(_ need: OwnerNeed) -> Bool {
        !need.isOpen || NeedCard.going(need, store: store, given: store.givenAnswer(to: need.id)) != nil
    }

    /// The requests of this chat whose answer waits its 5 seconds with Undo now (`MobileStore.heldAnswer`).
    private var heldHere: Set<Int> { Set(requests.lazy.filter { store.heldAnswer(to: $0.id) != nil }.map(\.id)) }

    /// **The room of a folded card closes at the chat's next move to its end** (`FoldFloor`): in the 0.25 s of the
    /// chat's own motions (`motion`), as the rows go down to the composer, or at once (his own message, which stands on
    /// the composer in its first frame; Reduce Motion). **While an answer of his to this chat waits with Undo, a move
    /// that the chat makes by itself leaves the room** (`FoldFloor.moved`; the Mac's rule): its close then moved the
    /// card that he had just pressed, and its Undo, from under his finger; the end of that wait closes it. His own
    /// moves (`own`: his message, the keyboard, a bar) close it all the same. A fold during the close stops it
    /// (`foldLeast`).
    private func closeFoldRoom(motion: Bool, own: Bool = false) {
        guard own ? foldBox.floor.least > 0 : foldBox.floor.moved(answerWaits: !heldHere.isEmpty) else { return }
        // a close that runs goes on to its end (the second reading of 1 December 2026): a second one found no room and
        // cleared it at once, and every row dropped by what the first had not closed yet. His own message stops it and
        // stands on the composer in its first frame.
        if foldBox.closes {
            guard !motion else { return }
            foldBox.closes = false
            foldBox.closeRun &+= 1
        }
        let natural = Double(foldBox.natural)
        guard motion, !reduceMotion, foldBox.floor.room(natural: natural) > 0 else {
            Self.still { clearFoldRoom() }
            return
        }
        foldBox.closeFrom = foldBox.floor.least
        foldBox.closeStart = .now
        foldBox.floor.closing(to: natural)
        foldBox.closes = true
        foldBox.closeRun &+= 1
        let run = foldBox.closeRun
        withAnimation(.easeOut(duration: 0.25)) { foldDraw &+= 1 } completion: {
            // the rows' own height, reached: no least height is left, unless a fold stopped this close
            guard foldBox.closeRun == run else { return }
            foldBox.closes = false
            Self.still { clearFoldRoom() }
        }
    }

    /// The room of a folded card goes in the transaction of the caller, and the chat draws its end again.
    private func clearFoldRoom() {
        if foldBox.floor.clear() { foldDraw &+= 1 }
    }

    /// A new view of the chat: no room, no close, and its cards' next look counts from that view's cards.
    private func resetFoldRoom() {
        let had = foldBox.floor.least > 0
        foldBox.floor.reset()
        foldBox.shrank = []
        foldBox.pressedOver = []
        foldBox.endKeep()
        foldBox.closes = false
        foldBox.closeRun &+= 1
        if had { Self.still { foldDraw &+= 1 } }
    }

    /// The part of the chat's content that shows between its bars, and the content's height, in the content's space.
    struct FoldWindow: Equatable {
        let top: CGFloat
        let bottom: CGFloat
        let content: CGFloat
    }

    // MARK: The runs

    /// One row of the conversation: a run of messages, or a request's card, with the mark for the day or the hour over
    /// a card that was raised that long after the row over it. `spoken`: his answer stands in the chat as his own
    /// message, so the folded card does not say it again.
    enum Row: Identifiable {
        case run(Run)
        case request(OwnerNeed, stamp: Double?, spoken: Bool)
        /// The row of a thing that he asked for in this chat (`ChatAskRow`), under the agent's reply of its turn.
        case ask(ChatAskRow)
        var id: String {
            switch self {
            case .run(let run): "run-" + run.id
            case .request(let need, _, _): "request-\(need.id)"
            case .ask(let row): "ask-" + row.id
            }
        }
        var isRun: Bool { if case .run = self { true } else { false } }
        var isAsk: Bool { if case .ask = self { true } else { false } }
    }

    /// **The places of this agent's requests among the items: each where it was raised** (the owner, 14 November 2026:
    /// "Cards during a thread should appear wherever in the conversation they were requested, not all at the bottom of
    /// the conversation!"; `ChatRequestPlaces.inTime`, FleetCore, the Mac's own rule): under everything that came before
    /// it and over everything that came after, with the agent's reply of its turn over it, and at the chat's end only
    /// while nothing came after it. Every waiting request that no message told him about stood at the end.
    /// **A request that is older than every item the phone holds**: the phone holds the newest pages of a chat and
    /// reads no earlier ones, so its place among the earlier messages is one that he cannot reach here. A waiting one
    /// stands over them all, and with no item at all it stands alone. An answered one stands where his answer is, when
    /// the phone holds that answer and it is an option that he pressed: its folded card ("✓ Correos") in the place of
    /// the message, which is no bubble, so that his press shows in the chat. His written words are his bubble there,
    /// with no card. Any other answered one that old is not drawn.
    /// `written`: the request numbers of the answers that this phone knows he wrote in words (`ChatPage.written`).
    static func places(of needs: [OwnerNeed], in items: [MobileChatItem], agent: String,
                       written: Set<String> = []) -> ChatRequestPlaces {
        // Read only while the agent has a request: most chats have none.
        guard !needs.isEmpty else { return ChatRequestPlaces() }
        let entries = entries(items, agent: agent, written: written)
        var places = ChatRequestPlaces.inTime(needs: needs, in: entries, whole: false)
        let placed = Set(places.after.values.joined()).union(places.before.values.joined()).union(places.atEnd)
        let unplaced = needs.filter { !placed.contains($0.id) }.sorted { ($0.raised, $0.id) < ($1.raised, $1.id) }
        // The answered ones whose pressed option the phone holds: each before the first drawn entry after that answer,
        // in the order of the answers, and over the cards that were raised there.
        var pressed: [(answer: Int, need: Int)] = []
        for need in unplaced where !need.isOpen {
            guard let answer = entries.firstIndex(where: { entry in
                if case .message(let message) = entry { message.kind == "answer" && message.need_id == need.id } else { false }
            }), places.hidden.contains(entries[answer].id) else { continue }
            pressed.append((answer, need.id))
        }
        for (answer, need) in pressed.sorted(by: { ($0.answer, $0.need) > ($1.answer, $1.need) }) {
            if let next = entries[answer...].first(where: { !places.hidden.contains($0.id) }) {
                places.before[next.id] = [need] + (places.before[next.id] ?? [])
            } else {
                places.atEnd = [need] + places.atEnd
            }
        }
        // The waiting ones: over every item, in the order they were raised.
        let older = unplaced.filter(\.isOpen).map(\.id)
        guard !older.isEmpty else { return places }
        if let first = entries.first(where: { !places.hidden.contains($0.id) }) {
            places.before[first.id] = older + (places.before[first.id] ?? [])
        } else {
            places.atEnd = older + places.atEnd
        }
        return places
    }

    /// The runs, with **each request's card in its place** (`places`): a run ends where a card stands. **What he
    /// answered in his own words is his message in the chat**, at its time, with the agent's reply under it, and its
    /// card folds to its title where it stands; **an option that he pressed is no second bubble** (fix round 2, item
    /// 103), because its card shows it. **A card counts for the marks of a day or an hour as a message does**, by the
    /// time it was raised, and never earlier than the row over it (the reply of its turn stands over it and came
    /// after it).
    /// `asks`: the rows of the things that he asked for in this chat, by the id of the row they stand under
    /// (`asks(in:places:reading:)`): an item's ("message-<request>", "report-<number>") or a card's ("need-<number>").
    static func rows(_ lines: [MobileChatItem], needs: [OwnerNeed], places: ChatRequestPlaces,
                     asks: [String: [ChatAskRow]] = [:]) -> [Row] {
        let byID = Dictionary(needs.map { ($0.id, $0) }) { first, _ in first }
        var rows: [Row] = []
        var run: [MobileChatItem] = []
        var stamp: Double?
        // The time of the row before, an item's or a card's: the marks for the day and the hour count from it.
        var previous: Double?

        func mark(at time: Double) -> Double? {
            guard let previous else { return time }
            let sameDay = Calendar.current.isDate(Date(timeIntervalSince1970: previous),
                                                  inSameDayAs: Date(timeIntervalSince1970: time))
            return time - previous > 3600 || !sameDay ? time : nil
        }
        func close() {
            if !run.isEmpty { rows.append(.run(Run(items: run, stamp: stamp))) }
            run = []
        }
        func cards(_ ids: [Int]) {
            for need in ids.compactMap({ byID[$0] }) {
                let time = max(need.raised, previous ?? need.raised)
                rows.append(.request(need, stamp: mark(at: time), spoken: places.spoken.contains(need.id)))
                previous = time
                rows += (asks["need-\(need.id)"] ?? []).map(Row.ask)
            }
        }

        for item in lines where !places.hidden.contains(item.id) {
            if let over = places.before[item.id], !over.isEmpty {
                close()
                cards(over)
            }
            if let last = run.last,
               last.kind != item.kind || last.client != item.client || last.isPushed != item.isPushed
                   || item.ts - last.ts > 300 {
                close()
            }
            if run.isEmpty { stamp = mark(at: item.ts) }
            run.append(item)
            previous = max(item.ts, previous ?? item.ts)
            // The row of what he asked for stands right under its turn's reply, or his message: a run ends there.
            if let mine = asks[item.id], !mine.isEmpty {
                close()
                rows += mine.map(Row.ask)
            }
            if let under = places.after[item.id], !under.isEmpty {
                close()
                cards(under)
            }
        }
        close()
        cards(places.atEnd)
        return rows
    }

    /// The conversation as FleetCore's `ChatEntry`, so FleetCore's rule reads the phone's items: the ids are the same
    /// ("message-<request>", "report-<number>"), a message that answers a request is an answer to it, and a report
    /// names the message that it answers. **A message of `written` has no event of the hub's** (`event_id` 0), which is
    /// how the rule knows his own words while the reading still has their request open: the phone reads the chat and
    /// the requests one after the other, so for a moment an answer stands beside its open request, and one that he
    /// wrote on this phone must not be taken for a pressed option whose words it happens to have.
    /// `names`: the name of each thing that he asked for, by his message's request_id (`MobileSnapshot.asked`).
    static func entries(_ items: [MobileChatItem], agent: String, written: Set<String> = [],
                        names: [String: String] = [:]) -> [ChatEntry] {
        items.compactMap { item in
            switch item.kind {
            case .message:
                var object: [String: Any] = ["request_id": item.key, "kind": "message", "text": item.text,
                                             "event_id": written.contains(item.key.lowercased()) ? 0 : 1,
                                             "created": item.ts, "client": item.client ?? "", "recipient": agent]
                // What he asked for: the name of the work it began, and the message that a correction replaced.
                if let asked = names[item.key] ?? names[item.key.lowercased()] { object["asked"] = asked }
                if let replaced = item.replaces { object["replaces_request_id"] = replaced }
                if let need = item.answer_to {
                    object["kind"] = "answer"
                    object["need_id"] = need
                }
                guard let data = try? JSONSerialization.data(withJSONObject: object),
                      let message = try? JSONDecoder().decode(OwnerMessage.self, from: data) else { return nil }
                return .message(message)
            case .report:
                guard let number = Int(item.key) else { return nil }
                // The message whose turn it took (hub 1.190), which places the row of what he asked for.
                let object: [String: Any] = ["id": number, "agent": agent, "text": item.text, "about": item.about ?? "",
                                             "created": item.ts, "in_reply_to": item.in_reply_to as Any? ?? NSNull(),
                                             "turn": item.turn as Any? ?? NSNull()]
                guard let data = try? JSONSerialization.data(withJSONObject: object),
                      let report = try? JSONDecoder().decode(ManagerReport.self, from: data) else { return nil }
                return .report(report)
            }
        }
    }

    /// Messages that follow each other from one side, written in one client and within five minutes, with the mark
    /// that goes above them when more than an hour or a day has passed since the message before.
    struct Run: Identifiable {
        let items: [MobileChatItem]
        let stamp: Double?
        var id: String { items.first?.id ?? "empty" }
        var fromAgent: Bool { items.first?.kind == .report }
    }

    /// **His message on its way, as the item it will be** (fix round 2, item 74), so it stands in its run, under its
    /// stamp, with the time's place under it from the send's first frame: the read that brings the message itself
    /// replaces it in place. It stood after every run, and the run above kept the newest time until the read moved it
    /// down, which lifted his bubble 16 points 63 ms after the send.
    private var waitingItem: MobileChatItem? {
        guard let waiting, inPlace == nil, !items.contains(where: { $0.kind == .message
            && $0.key.caseInsensitiveCompare(waiting.requestID.uuidString) == .orderedSame }) else { return nil }
        return MobileChatItem(waiting: waiting)
    }

    /// **His correction on its way of a message that nothing read yet, in that message's own bubble** (review A2; owner
    /// feature `edit_in_place`): the hub changes the message where it stands and writes no correction under it, so the
    /// new words show in its place and no second bubble comes. A stray "Correction" bubble stood at the end until his
    /// next send, and the old words stayed. The message's id, while the correction waits for its receipt.
    private var inPlace: String? { waiting.flatMap { store.editsInPlace($0) } }

    /// **His answers in words on their way, as the items they will be** (`waitingAnswers`): his bubbles at the chat's
    /// end from the send's first frame, each under its request's number, so the read that brings the message itself
    /// replaces it in place.
    private var waitingAnswerItems: [MobileChatItem] {
        waitingAnswers.filter { request in
            !items.contains { $0.kind == .message && $0.key.caseInsensitiveCompare(request.requestID.uuidString) == .orderedSame }
        }.map(MobileChatItem.init(waiting:))
    }

    /// The request numbers of the answers that this phone knows he wrote in words: the one on its way, and the ones
    /// that the hub took (`MobileStore.writtenAnswers`).
    private var written: Set<String> {
        var keys = store.writtenAnswers
        for request in store.outboxRequests where request.answersInWords {
            keys.insert(request.requestID.uuidString.lowercased())
        }
        return keys
    }

    /// The conversation as it draws: what the hub gave, a correction on its way in its message's place, and his
    /// words on their way at its end, a message or an answer that he wrote to a request.
    private var lines: [MobileChatItem] {
        let shown = if let inPlace, let waiting { MobileStore.edit(items, message: inPlace, to: waiting.text) } else { items }
        return shown + ((waitingItem.map { [$0] } ?? []) + waitingAnswerItems).sorted { $0.ts < $1.ts }
    }

    /// The conversation as rows: its runs, and the request cards in their places.
    private var rows: [Row] {
        let requests = self.requests
        let lines = self.lines
        let places = Self.places(of: requests, in: lines, agent: agent, written: written)
        return Self.rows(lines, needs: requests, places: places, asks: askRows(lines, places: places))
    }

    /// **The rows of what he asked for in this chat**, by the row they stand under: nothing for a chat where no message
    /// began an ask that the reading names, and made once for each reading and each change of the chat's messages or
    /// of what the chat waits for, not at each key that he types.
    private func askRows(_ lines: [MobileChatItem], places: ChatRequestPlaces) -> [String: [ChatAskRow]] {
        guard store.asksHere(lines) else { return [:] }
        let waitsOn = Self.asksWaitOn(lines, moving: waitingLine(answers: false)?.waiting.moving == true)
        let made = [store.snapshot.map { "\($0.db) \($0.time)" } ?? "", "\(lines.count)", lines.first?.id ?? "",
                    lines.last?.id ?? "", waitsOn ?? "", places.hidden.sorted().joined(separator: ","),
                    written.sorted().joined(separator: ",")]
            .joined(separator: "|")
        return store.askRows(agent, made: made) {
            let entries = Self.entries(lines, agent: agent, written: written, names: store.askNames)
            return Self.asks(in: entries, places: places, agent: agent, reading: store.askSummary(in: entries),
                             waitsOn: waitsOn)
        }
    }

    /// **Where the row of each thing that he asked for in this chat stands** (FleetCore's `ChatAskPlaces`, the Mac's own
    /// rule; the owner, 16 November 2026: "this tasks should also show inside the conversation!!"): by the id of the row
    /// it stands under, with what it says (`ChatAskRow`). Nothing without a reading that holds an ask of this chat.
    static func asks(in entries: [ChatEntry], places: ChatRequestPlaces, agent: String,
                     reading: (any FleetSummary)?, waitsOn: String? = nil) -> [String: [ChatAskRow]] {
        guard let reading else { return [:] }
        let asks = reading.asks
        let byID = Dictionary(asks.map { ($0.id, $0) }) { first, _ in first }
        var under: [String: [ChatAskRow]] = [:]
        var last: String?
        for part in ChatAskPlaces.rows(places.rows(of: entries), asks: asks, waitsOn: waitsOn) {
            if case .ask(let id) = part {
                if let last, let ask = byID[id] { under[last, default: []].append(ChatAskRow(ask, agent: agent, state: reading)) }
            } else {
                last = part.id
            }
        }
        return under
    }

    /// The run ends with the message that his correction on its way changes where it stands.
    private func endsInPlace(_ run: Run) -> Bool {
        guard let inPlace, let last = run.items.last else { return false }
        return last.kind == .message && last.key.caseInsensitiveCompare(inPlace) == .orderedSame
    }

    /// The mark for the day or the hour over a run, or over a card.
    private func stampLine(_ stamp: Double) -> some View {
        chatStamp(stamp)
            .font(.caption2).foregroundStyle(Brand.muted)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, 6)
    }

    // MARK: The bubbles

    /// One run, and **one time under the newest run only** (the owner's yes of 28 October 2026 to D-7): a time under
    /// every run said again what the marks for the day and the hour already say.
    /// `arrived`: the agent's words that came while the chat was open, with when they came. `line`: the waiting line
    /// that this run takes the place of, or nil.
    private func bubbles(_ run: Run, isNewest: Bool, arrived: [String: Date], taking line: ChatWaiting?) -> some View {
        let side: HorizontalAlignment = run.fromAgent ? .leading : .trailing
        // The chat app his messages of this run came from, on the corner of the run's last bubble; or the AI session
        // that sent them for him, there too (`OwnerHand`).
        let app = run.fromAgent ? nil : ChatAppMark.app(of: run.items.last?.client)
        let mark = run.fromAgent ? nil : run.items.last.flatMap { Self.look(of: $0, features: store.features).mark }
        // Bare reports of one run stand a paragraph apart; his bubbles of one run touch, as one block.
        let spacing: CGFloat = run.fromAgent ? 12 : 2
        return VStack(alignment: side, spacing: spacing) {
            ForEach(run.items) { item in
                // The agent's words that come while the chat is open fade in, as the Mac's reply does (item 75): its
                // words, not the time under them.
                ArrivalFade(since: run.fromAgent ? arrived[item.id] : nil) { shown in
                    Group {
                        if let waiting, item.id == waitingItem?.id {
                            waitingBubble(waiting)
                        } else {
                            let last = item.id == run.items.last?.id
                            bubble(item, fromAgent: run.fromAgent, app: last ? app : nil, mark: last ? mark : nil)
                        }
                    }
                    .opacity(shown)
                }
                .id(item.id)
            }
            // **The time stands 3 points under every run, on the run's own edge** (margins pass, fault 4): under an
            // agent's words it stood 13 points down, past the run's paragraph spacing, and 2 points in from the words.
            if isNewest || endsInPlace(run) { footnote(run).padding(.top, 3 - spacing) }
        }
        .frame(maxWidth: .infinity, alignment: run.fromAgent ? .leading : .trailing)
        .overlay(alignment: .topLeading) {
            // **The waiting line's last words, still, at the top of the reply that takes its place** (fix round 3d), on
            // the same clock as the reply's words: they fade out as the reply fades in, so the frame the line goes in
            // shows its words where the reply will stand. Its shimmer is a moving layer, and this is its last fifth of a
            // second.
            if let line, let first = run.items.first, let since = arrived[first.id] {
                ArrivalFade(since: since) { shown in
                    ChatWaitingLine(waiting: line, agent: agent, still: true).opacity(1 - shown)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    /// One message or one report. A long press offers the correction, as this platform offers to edit the last
    /// message of a conversation. An agent's report is drawn from its Markdown, as the Mac draws it, bare on the page;
    /// the owner's own message is drawn from its Markdown too, in the Mac's grey bubble (D-6). It was violet, and the
    /// agent's report sat in a grey bubble: the two screens drew one conversation two ways. His words were literal
    /// until 3 November 2026, when his numbered list read as one block of plain text ("it is so plain"). **Words that
    /// another hand sent for him stand in the bubble's outline** (owner feature `message_hands`, `OwnerHand`), and the
    /// AI session's mark (`mark`) on the corner where a chat app's goes.
    @ViewBuilder private func bubble(_ item: MobileChatItem, fromAgent: Bool, app: String? = nil,
                                     mark: OwnerHand.Runtime? = nil) -> some View {
        let look = fromAgent ? OwnerHand.Look.his : Self.look(of: item, features: store.features)
        // **His voice note plays in his bubble, under its words** (element 4), and its file row is not drawn as well
        let (sound, files) = VoiceNote.split(item.attachments, fromAgent: fromAgent)
        let body = VStack(alignment: fromAgent ? .leading : .trailing, spacing: 4) {
            // A message may carry files and no words: then the files are the message, and no empty bubble shows.
            if !item.text.isEmpty || sound != nil {
                if fromAgent {
                    ReplyText(text: item.text, onQuote: store.canChat(with: agent) ? { excerpt in
                        quoting = QuoteDraft(excerpt: excerpt, editingID: nil, initialReply: "")
                    } : nil)
                        .foregroundStyle(Color.primary)
                        .multilineTextAlignment(.leading)
                } else {
                    VoiceBubbleWords(text: item.text, sound: sound, store: store)
                        .textSelection(.enabled)
                        .foregroundStyle(Color.primary)
                        .multilineTextAlignment(.leading)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background {
                            if look.outlined {
                                Self.bubbleShape.strokeBorder(Brand.bubbleEdge, lineWidth: 1)
                            } else {
                                Self.bubbleShape.fill(Brand.bubble)
                            }
                        }
                        // Where he wrote it, when it was WhatsApp or Discord: the app's mark on the bubble's corner; or
                        // the mark of the AI session that wrote it for him.
                        .overlay(alignment: .bottomLeading) {
                            if let app {
                                ChatAppMark(app: app).offset(ChatAppMark.corner)
                            } else if let mark {
                                AISessionMark(runtime: mark).offset(AISessionMark.corner)
                            }
                        }
                }
            }
            if !files.isEmpty {
                AttachmentGallery(store: store, files: files,
                                  alignment: fromAgent ? .leading : .trailing)
            }
            if item.replaces != nil {
                Text("Correction").font(.caption2).foregroundStyle(Brand.muted)
            }
        }
        // A report takes the column's width, as the Mac's does; his bubble keeps its room at the left: 75 points, so it
        // is at most 80 % of the column (fix round 2, item 92; 56 let it take 85.5 %).
        .padding(fromAgent ? .trailing : .leading, fromAgent ? 24 : Self.bubbleRoom)
        .frame(maxWidth: .infinity, alignment: fromAgent ? .leading : .trailing)

        if store.canCorrect(item, in: agent) {
            body.contextMenu {
                // The composer takes the focus, its cursor after the last word (fix round 3c, item 1): it took one tap more.
                Button("Correct", systemImage: "pencil") { store.beginCorrection(item, in: agent); composerFocused = true }
            }
        } else if fromAgent, store.canChat(with: agent), let whole = ChatQuote.make(quote: item.text)?.quote {
            body.contextMenu {
                Button("Quote", systemImage: "quote.opening") {
                    quoting = QuoteDraft(excerpt: whole, editingID: nil, initialReply: "")
                }
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.text }
            }
        } else {
            body
        }
    }

    /// His bubble: one radius at every corner, as the Mac's bubble has.
    private static let bubbleShape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    /// **The look of his bubble of this message** (owner feature `message_hands`): the Mac's rule (`OwnerHand.look`) on
    /// the hand that the hub gives the item. A report is no bubble of his.
    static func look(of item: MobileChatItem, features: Set<String>) -> OwnerHand.Look {
        item.kind == .message ? OwnerHand.look(features: Array(features), hand: item.hand, runtime: item.runtime) : .his
    }

    /// The room at the left of his bubble.
    static let bubbleRoom: CGFloat = 75

    /// The time the newest run says quietly under itself. Where he wrote his own message is the chat app's mark on
    /// its bubble, and nothing for his own apps; "Sent first" under a report that answers nothing went with D-2.
    /// **Under his message on its way, the time's place says where it stands** (fix round 2, item 74): "Sending…" for a
    /// send that takes a second, then the time when the hub took it, in the place the message's own time will take.
    @ViewBuilder private func footnote(_ run: Run) -> some View {
        if let waiting, let last = run.items.last, last.id == waitingItem?.id {
            waitingSlot(waiting)
        } else if let waiting, endsInPlace(run), waiting.refusal != nil || !store.isSending(in: waiting.scope) {
            // A correction in place keeps the message's time while it goes; only what stops it takes the time's place.
            waitingSlot(waiting)
        } else {
            Text(run.items.last.map { fleetTime($0.ts) } ?? "")
                .font(.caption2).foregroundStyle(Brand.muted)
        }
    }

    /// **Where his message on its way stands, as the time's place under it says it** (`SendState`, #188): one value from
    /// the store's four signs of it, read in one place.
    enum SendState: Equatable {
        /// Sent: the hub confirmed it, and the message itself takes this place with the chat's next read.
        case delivered(at: Double)
        /// The hub refused it, in the phone's words of a refused write.
        case refused(String)
        /// Its send is on its way.
        case sending
        /// It did not go; `canRetry`: Try again can send it now.
        case notSent(canRetry: Bool)
    }

    private func sendState(of request: PendingRequest) -> SendState {
        if store.delivered?.requestID == request.requestID {
            return .delivered(at: request.createdAt.timeIntervalSince1970)
        }
        if let refusal = request.notSentLine { return .refused(refusal) }
        if store.isSending(in: request.scope) { return .sending }
        // (this message's own Try again: its request, whatever another lane holds, R23)
        return .notSent(canRetry: store.canRetry(request))
    }

    /// The time's place under his message on its way: one line of the time's own height from the first frame.
    private func waitingSlot(_ request: PendingRequest) -> some View {
        ZStack(alignment: .trailing) {
            Text(verbatim: "0:00").font(.caption2).hidden()
            switch sendState(of: request) {
            case .delivered(let time):
                Text(fleetTime(time)).font(.caption2).foregroundStyle(Brand.muted)
            case .refused(let refusal):
                // One line, as "Not sent · Try again" (fix round 3, item 29).
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(refusal).font(.caption2).foregroundStyle(Brand.warning)
                        .multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
                    // Each action only while it can act, never grey (review B2i).
                    TextAction(title: String(l10n: "Discard"), font: .caption) { store.discard(request) }
                }
            case .sending:
                Held { Text("Sending…").font(.caption2).foregroundStyle(Brand.muted) }
            case .notSent(let canRetry):
                HStack(spacing: 10) {
                    Text("Not sent").font(.caption2).foregroundStyle(Brand.warning)
                    if canRetry {
                        TextAction(title: String(l10n: "Try again"), font: .caption) { Task { await store.retry(request) } }
                    }
                }
            }
        }
        .accessibilityIdentifier("waiting-state")
    }

    /// His message on its way: the same bubble as a sent one, its files and "Correction". Where it stands is said in
    /// the time's place under it (`waitingSlot`), as this platform's own chat does; a bubble faded until it is
    /// confirmed takes the words with it, and the words are the part that has to stay readable.
    private func waitingBubble(_ request: PendingRequest) -> some View {
        // A voice note of the sample fleet: its sound stays on this phone, so this bubble is the one that plays it, as a
        // sent one does (element 4).
        let sound = store.sampleSound(of: request)
        return VStack(alignment: .trailing, spacing: 4) {
            // A 422 empties the text on this phone; then the bubble goes and only the reason stays.
            if !request.text.isEmpty || sound != nil {
                Group {
                    if let sound { VoiceBubbleWords(text: request.text, sound: sound, store: store) }
                    else { Text(verbatim: request.text) }
                }
                    .textSelection(.enabled)
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.leading)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Brand.bubble, in: Self.bubbleShape)
            }
            if !request.attachments.isEmpty {
                AttachmentStrip(store: store, composer: composerKey, sending: request.attachments)
                    .frame(maxWidth: 240, alignment: .trailing)
            }
            if request.replacesRequestID != nil {
                Text("Correction").font(.caption2).foregroundStyle(Brand.muted)
            }
        }
        .padding(.leading, Self.bubbleRoom)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityIdentifier("waiting-message")
    }

    // MARK: The composer

    @ViewBuilder private var composer: some View {
        // **A chat that takes no message has no composer** (T-05): its one line says why, in the composer's glass.
        // Echo's chat drew a field that took no words, a plus and a Send that could do nothing.
        if let words = store.chatUnavailableWords(agent) {
            ComposerNote(words: words, isWarning: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 15)
                .composerGlass()
                .padding(.horizontal, 16).padding(.bottom, 6)
        } else {
            VStack(spacing: 0) {
                if let active = quoting {
                    QuoteInlineBar(excerpt: active.excerpt, initialReply: active.initialReply, onCommit: { reply in
                        if let editingID = active.editingID {
                            store.updateQuote(editingID, reply: reply, in: agent)
                        } else if let created = ChatQuote.make(quote: active.excerpt, reply: reply) {
                            store.addQuote(created, to: agent)
                            if created.reply.isEmpty { composerFocused = true }
                        }
                        quoting = nil
                    }, onCancel: {
                        quoting = nil
                    })
                    .id(active)
                }
                field
            }
        }
    }

    /// **One capsule of glass, with "+" and Send inside it** (the owner's yes of 28 October 2026 to D-6), **16 points from
    /// the sides, the edge of the messages and the cards above it** (the owner, 30 October 2026: "16 pt, as the rest";
    /// margins pass, fault 17): it was 12, a 4-point step under a card. One line at rest is 50 points high; it grows with the text to ten lines, then scrolls, and a
    /// correction, the staged files and the one note stand inside it. The conversation scrolls under it.
    private var field: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCorrecting { correctionBanner }
            if !isCorrecting {
                IOSQuotedChipsStrip(quotes: quotes, onTap: { chip in
                    quoting = QuoteDraft(excerpt: chip.quote, editingID: chip.id, initialReply: chip.reply)
                }, onRemove: { id in
                    store.removeQuote(id, in: agent)
                })
                .padding(.horizontal, 14)
                .padding(.top, quotes.isEmpty ? 0 : 10)
                // 14 points from the capsule's edge at its side and at its top (margins pass, fault 20): the strip's own
                // 8 at the top, and 6 more.
                AttachmentStrip(store: store, composer: composerKey).padding(.horizontal, 14).padding(.top, 6)
            }
            // **A recording stands in the place of the row** (element 2): its words, the bin, the time and the stop
            if let recording = voice.recording(of: composerKey) { VoiceRecordingLine(voice: voice, recording: recording) }
            HStack(alignment: .bottom, spacing: 0) {
                // The two buttons stop growing at the largest ordinary text size, each with its 44-point touch, so
                // the field keeps its room: at the largest size they took 153 points and the field read "Mess…".
                // The page's title names the agent, so there the field says only "Message".
                // **"+" and Send on the line's centre** (T-28, fix round 1): each stands in a box the height of the
                // field's one line, so at every text size they are centred on it, and on the last line once it grows.
                if showsPlus {
                    AttachmentButton(store: store, composer: composerKey, bare: true)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(height: line + 28)
                }
                // The placeholder in the brand's colour for it: the system's grey was 1.7:1 on the field.
                let placeholder = isCorrecting ? String(l10n: "Correct your message")
                    : typeSize.isAccessibilitySize ? String(l10n: "Message") : String(l10n: "Message \(agentName(agent))")
                TextField(text: text, prompt: Text(placeholder).foregroundStyle(Brand.placeholder), axis: .vertical) {
                    Text(placeholder)
                }
                // Ten lines, then it scrolls, as the Mac's composer and his rule (fix round 2, item 94): it was six.
                .lineLimit(1...10)
                .textFieldStyle(.plain)
                .focused($composerFocused)
                .padding(.vertical, 14)
                .padding(.leading, showsPlus ? 0 : Self.wordsWithoutPlus - Self.rowStart)
                .padding(.trailing, 6)
                .accessibilityIdentifier("chat-text")
                // **Send is the agent's colour while it can send** (D-6): the circle in the glyph's own mid colour (fix
                // round 2, item 90; the deep step stood far from a blue glyph), the arrow near-black or white,
                // whichever reads stronger on it.
                let look = MarkTeam.look(of: agent, in: team)
                SendButton(enabled: canSend, label: isCorrecting ? String(l10n: "Send correction") : String(l10n: "Send message"), side: 36,
                           fill: look.mid, arrow: Self.arrow(on: look.mid)) {
                    await send(keeping: nil)
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(height: line + 28)
                .accessibilityIdentifier(isCorrecting ? "send-correction" : agent == "manager" ? "send-goal" : "send-message")
                // **The microphone in Send's place while the field is empty** (element 1; `VoiceNote.showsInChat`)
                .overlay {
                    if showsMic {
                        VoiceMicButton(fill: look.mid, glyph: Self.arrow(on: look.mid)) {
                            Task { await voice.start(.chat(agent), into: store) }
                        }
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                }
            }
            // **"+" is concentric with the capsule's round end, as Send is** (margins pass, fault 6): its centre stood
            // 28.8 points from the end, Send's 25.
            .padding(.leading, Self.rowStart).padding(.trailing, 7)
            .voiceHides(voice.recording(of: composerKey) != nil)
            if let note {
                // **On the left edge of the words that it counts** (margins pass, fault 5): it started 33.6 points to
                // their left, under "+".
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    ComposerNote(words: note.words, isWarning: note.isWarning, detail: note.detail)
                    // **Keep it** on the line about a key, at its end, as "Try again" on the line of a send: it sends
                    // the words that the line is about, and only while Send could send.
                    if case .key(let hold) = note {
                        TextAction(title: String(l10n: "Keep it"), enabled: canSend, font: .caption) {
                            Task { await send(keeping: hold) }
                        }
                        .accessibilityIdentifier("keep-key")
                    }
                }
                .padding(.leading, showsPlus ? Self.rowStart + 44 : Self.wordsWithoutPlus)
                .padding(.trailing, 18).padding(.bottom, 12)
            }
        }
        // **The whole capsule takes the tap** (fix round 2, item 53): only the field's 22-point line of words did.
        .background {
            RoundedRectangle(cornerRadius: 25, style: .continuous).fill(Color.clear)
                .contentShape(RoundedRectangle(cornerRadius: 25, style: .continuous))
                .onTapGesture { composerFocused = true }
        }
        .composerGlass()
        .padding(.horizontal, 16).padding(.bottom, 6)
        // The line about a key and its Keep it go with any edit of those words, and with a correction that opens or
        // ends: the next Send asks again.
        .onChange(of: typedWords) { _, words in keyPrompt.edited(words) }
        .onChange(of: mode) { _, _ in keyPrompt.modeChanged() }
        // **A correction whose message is no longer the one that the phone corrects here ends** (a newer message of
        // this phone in this chat): the phone offers only its last message to correct, and it stood with no composer.
        // The owner's changed words go into the chat's draft (`MobileStore.correctionMoved`). Also when the chat
        // opens: the newer message can come while the chat is closed (a reader of the first fix), and the words then
        // wait hidden.
        .onChange(of: store.correctable(in: agent)?.key, initial: true) { _, _ in store.correctionMoved(in: agent) }
        // a voice note's line goes with his words, and the recording stops, its words kept, when the chat goes
        .onChange(of: text.wrappedValue) { _, _ in voice.typed(in: composerKey) }
        .onDisappear { voice.left(composerKey) }
    }

    /// His Send, or his Keep it of the words that a Send held back: the store decides once, on the box's words, and
    /// gives back the hold that the composer shows, or nil. **A send that ends after a later press set the line leaves
    /// that line** (R23: the chat takes a Send while its last message waits for its receipt): the end of the earlier
    /// send took away the line of a key that he sent after it, and the key stayed in the box with no line. The press
    /// decides, not the hold's words: a Keep it of the same words as the later Send's had the same hold.
    /// **A hold of words or a mode that the box left while the send ran is no line** (`ChatKeyPrompt.ended`): it was
    /// kept, and came back as the line when he typed those words again, with no Send.
    private func send(keeping hold: MobileStore.ChatKeyHold?) async {
        let press = keyPrompt.pressed()
        let held = await isCorrecting ? store.sendCorrection(in: agent, keeping: hold) : store.send(to: agent, keeping: hold)
        keyPrompt.ended(press, held: held, box: boxHold)
    }

    /// The hold that a Send of the box would make now: of this chat, of the box's mode and of its words.
    private var boxHold: MobileStore.ChatKeyHold {
        MobileStore.ChatKeyHold(agent: agent, replaces: mode.replaces, words: typedWords)
    }

    /// The hold that the line about a key stands for: of this chat, of the box's mode and of its words now.
    private var keyLine: MobileStore.ChatKeyHold? {
        guard store.chatUnavailableWords(agent) == nil, store.storageError == nil else { return nil }
        return keyPrompt.line(box: boxHold)
    }

    /// "+" stands at the start of the field's line, before the words.
    private var showsPlus: Bool { store.supportsAttachments && !isCorrecting }
    /// The voice notes of the phone: one recording at a time (`VoiceNotes`).
    private var voice: VoiceNotes { VoiceNotes.shared }
    /// The microphone stands in Send's place (`VoiceNote.showsInChat`), while no recording runs.
    private var showsMic: Bool {
        voice.idle && VoiceNote.showsInChat(features: store.features, phoneReady: VoiceNote.phoneReady,
                                            words: composed, correcting: isCorrecting,
                                            canChat: store.canChat(with: agent),
                                            staged: !store.stagedFiles(for: composerKey).isEmpty)
    }
    /// From the capsule's left end to the start of its line, where "+" stands (44 points, so its centre is 25 from the
    /// end), and to the words when no "+" stands there.
    private static let rowStart: CGFloat = 3
    private static let wordsWithoutPlus: CGFloat = 18

    /// The arrow on an agent's colour (`SendButton.arrow(on:)`), which the share extension's Send takes too.
    static func arrow(on fill: Color) -> Color { SendButton.arrow(on: fill) }

    /// The owner corrects the last message: the line says so, and Cancel ends it.
    private var correctionBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "pencil")
            Text("Correcting your last message")
            Spacer(minLength: 8)
            TextAction(title: String(l10n: "Cancel"), font: .caption) { store.cancelCorrection() }
        }
        .font(.caption).foregroundStyle(Brand.muted)
        .padding(.horizontal, 18).padding(.top, 12)
    }

    /// At most one line under the composer, and only when it says something that the screen does not: why this chat
    /// takes no message, that the Outbox is blocked, that his words look like a key and did not go, or how near the
    /// hub's limit the text is. **One value for its words and the system's own words behind them** (`ComposerLine`,
    /// #188): they were two ladders, and the words of a recording stood over a file's failure with that failure's
    /// detail.
    private var note: ComposerLine? {
        if let words = store.chatUnavailableWords(agent) { return .unavailable(words) }
        if let words = store.storageError { return .storage(words, detail: store.storageErrorDetail) }
        // His Send held back words that look like a key: Needs you's own line, over a file's failure, which his
        // press did not answer.
        if let hold = keyLine { return .key(hold) }
        // no words heard in a recording, or a permission that he refused (`VoiceNotes`)
        if let words = voice.note(for: composerKey) { return .voice(words) }
        if let words = store.fileError { return .file(words, detail: store.fileErrorDetail) }
        if store.filesAreWaiting(for: composerKey) {
            // "did not go up" only for a file that failed: one that waits for its turn or for the unlock is on its way
            return .filesWait(failed: store.filesFailed(for: composerKey))
        }
        let count = composed.count
        if count > MobileStore.textLimit { return .overLimit }
        if count > MobileStore.textLimit - 500 { return .nearLimit(count) }
        // No line while the hub does not answer: the line over the page says it once (D-2).
        return nil
    }
}

/// **What a chat's composer writes** (#188): this agent's draft, or the correction of one message of this chat, by
/// that message's request number.
enum ComposerMode: Equatable {
    case draft
    case correction(of: String)

    /// The message that a Send of this mode replaces, or nil for a message of its own.
    var replaces: String? { if case .correction(let key) = self { key } else { nil } }
}

/// **The one line under a chat's composer** (#188), with the system's own words behind it when it is a failure that
/// gave some.
enum ComposerLine: Equatable {
    /// Why this chat takes no message.
    case unavailable(String)
    /// The Outbox is blocked.
    case storage(String, detail: String?)
    /// His Send held back words that look like a key: the line has Keep it, which sends this hold.
    case key(MobileStore.ChatKeyHold)
    /// No words heard in a recording, or a permission that he refused.
    case voice(String)
    /// What went wrong with a file that he picked or opened.
    case file(String, detail: String?)
    /// A file of the message is not on the hub yet; `failed`: one of them did not go up.
    case filesWait(failed: Bool)
    case overLimit
    case nearLimit(Int)

    var words: String {
        switch self {
        case .unavailable(let words), .storage(let words, _), .voice(let words), .file(let words, _): words
        case .key: String(l10n: "That looks like a key. Never send a key in a message.")
        case .filesWait(let failed):
            failed ? String(l10n: "A file did not go up. Send it again, or take it out.") : String(l10n: "Sending a file…")
        // The Mac's words over the limit, and one number format in both lines (T-33): it read "16.127 of 16,000
        // characters.", and then "16.000" near the limit and "16,000" over it.
        case .overLimit: String(l10n: "Use no more than \(MobileStore.textLimit.formatted()) characters.")
        case .nearLimit(let count): String(l10n: "\(count.formatted()) of \(MobileStore.textLimit.formatted()) characters")
        }
    }

    var isWarning: Bool {
        switch self {
        case .nearLimit: false
        case .filesWait(let failed): failed
        case .unavailable, .storage, .key, .voice, .file, .overLimit: true
        }
    }

    /// The system's own words behind the line, for VoiceOver.
    var detail: String? {
        switch self {
        case .storage(_, let detail), .file(_, let detail): detail
        case .unavailable, .key, .voice, .filesWait, .overLimit, .nearLimit: nil
        }
    }
}

/// **The line about a key under a chat's composer, and the presses that it follows** (#188): the hold that his last
/// Send gave back, and his presses of Send and Keep it, counted, so the end of a send knows whether a later press
/// came (R23: the chat takes a Send while its last message waits for its receipt).
struct ChatKeyPrompt: Equatable {
    private(set) var hold: MobileStore.ChatKeyHold?
    private(set) var presses = 0

    /// His press of Send or Keep it, with its number.
    mutating func pressed() -> Int {
        presses += 1
        return presses
    }

    /// The send of press `press` ended with `held`. **A send that ends after a later press set the line leaves that
    /// line**: the press decides, not the hold's words. **A hold of other words or of the other mode than the box has
    /// now (`box`) is no line**: he edited the box, or opened or ended a correction, while the send ran.
    mutating func ended(_ press: Int, held: MobileStore.ChatKeyHold?, box: MobileStore.ChatKeyHold) {
        if let held, held == box {
            hold = held
        } else if presses == press {
            hold = nil
        }
    }

    /// The box's words changed: the line goes with any edit of its words.
    mutating func edited(_ words: String) {
        if let hold, hold.words != words { self.hold = nil }
    }

    /// A correction opened or ended.
    mutating func modeChanged() { hold = nil }

    /// The hold that the line stands for: the one of this chat, of the box's mode and of its words now (`box`).
    func line(box: MobileStore.ChatKeyHold) -> MobileStore.ChatKeyHold? { hold == box ? hold : nil }
}

/// **Whether a chat follows its newest message, and the drag that may put the keyboard away** (#187). One value in the
/// place of `followsLatest`, `endAtDrag` and `repinned`, and of a 600 ms task that nothing ended. The bugs that it
/// stops: his own message inside those 600 ms was undone by the wait's end, which put the chat off its end with the
/// place of before the message; a touch that began while the chat moved by itself kept the mark of a drag before it,
/// and its release took the chat to its end; and a new scroll view (`id(isBlank)`) kept the marks of the one before.
struct ChatPin: Equatable {
    enum Phase: Equatable {
        /// At the newest message, or within 100 points of it: a new one may move the view.
        case following
        /// He reads further up: nothing pulls him down.
        case reading
        /// His touch is on the chat, or its scroll still moves after it. `fromEnd`: the chat was at its end with the
        /// keyboard up when the touch began, so this may be the drag that puts the keyboard away.
        case touching(fromEnd: Bool)
        /// That drag ended, and the keyboard may still be going: the wait of this number decides, with whether the
        /// chat stood at its end then.
        case settling(wait: Int, atEnd: Bool)
        /// The chat went back to its end with the keyboard, until his next drag. `released`: his finger left the chat
        /// since, so the next touch is a new drag.
        case repinned(released: Bool)
    }

    private(set) var phase = Phase.following
    private var waits = 0

    /// The view is at the newest message, so a new one may move it.
    var follows: Bool {
        switch phase {
        case .following, .repinned: true
        case .reading, .touching, .settling: false
        }
    }

    /// The chat went back to its end with the keyboard, and his next drag has not begun.
    var repinned: Bool { if case .repinned = phase { true } else { false } }

    /// The number of the wait for the keyboard that runs now, or nil.
    var settleWait: Int? { if case .settling(let wait, _) = phase { wait } else { nil } }

    /// **His touch is on the chat** (the scroll's phase is tracking or interacting). `fromIdle`: the scroll stood still
    /// before it. The same touch going on, and the same drag that put the keyboard away, change nothing; a new touch
    /// ends a wait and a return to the end of before, and the chat follows nothing while it lasts.
    mutating func touched(fromIdle: Bool, keyboardUp: Bool) {
        if !fromIdle {
            if case .touching = phase { return }
            if case .repinned(released: false) = phase { return }
        }
        phase = .touching(fromEnd: follows && keyboardUp)
    }

    /// **The scroll runs on after his release.** True when the chat went back to its end with the keyboard: the caller
    /// stops the fling there.
    mutating func flung() -> Bool {
        guard repinned else { return false }
        phase = .repinned(released: true)
        return true
    }

    /// **The scroll came to rest** (not after a motion of the chat's own), `atEnd`: within 100 points of its end.
    mutating func rested(atEnd: Bool) {
        switch phase {
        case .repinned:
            phase = .repinned(released: true)
        case .touching(fromEnd: true), .settling:
            waits += 1
            phase = .settling(wait: waits, atEnd: atEnd)
        case .touching(fromEnd: false), .following, .reading:
            phase = atEnd ? .following : .reading
        }
    }

    /// The wait of this number ended and the keyboard stayed: the drag was an ordinary scroll. A wait that his next
    /// touch, his own message or the keyboard's leave ended decides nothing.
    mutating func settled(_ wait: Int) {
        guard case .settling(let running, let atEnd) = phase, running == wait else { return }
        phase = atEnd ? .following : .reading
    }

    /// **The keyboard goes away.** True when a drag that began at the chat's end with the keyboard up put it away: the
    /// chat goes back to its end with the keyboard, and stays there until his next drag.
    mutating func keyboardWent() -> Bool {
        switch phase {
        case .touching(fromEnd: true):
            phase = .repinned(released: false)
            return true
        case .settling:
            phase = .repinned(released: true)
            return true
        case .following, .reading, .touching(fromEnd: false), .repinned:
            return false
        }
    }

    /// His own message, or his answer to a request, stands at the chat's end: the chat follows it.
    mutating func follow() {
        if !repinned { phase = .following }
    }

    /// A new scroll view, which opens at its end.
    mutating func reset() { phase = .following }
}

/// **The waiting line's hand-over to the reply that takes its place** (#196). One value in the place of `lastLine`,
/// `lineShowing` and `taken`: the run that took a line kept it for good, and a line whose end no call followed went to
/// the next reply.
struct WaitingHandoff: Equatable {
    enum Phase: Equatable {
        /// No line showed in the frame before this one, and no reply keeps one.
        case none
        /// This line showed in the frame before this one: a reply that comes now takes its place.
        case showing(ChatWaiting)
        /// The run of this id took the line's place, and keeps its words to its cross-fade's end.
        case taken(run: String, line: ChatWaiting)
    }

    private(set) var phase = Phase.none

    /// The line that the row `row` may take the place of: the one that it took, or the one that showed last.
    func line(for row: String) -> ChatWaiting? {
        switch phase {
        case .none: nil
        case .showing(let line): line
        case .taken(let run, let line): run == row ? line : nil
        }
    }

    /// **The line as it shows changed**, from `old` to `now`. `taker`: the id of the reply's run that takes the place
    /// of a line that went.
    mutating func follow(from old: ChatWaiting?, to now: ChatWaiting?, takenBy taker: String?) {
        if let now {
            phase = .showing(now)
        } else if let old, let taker {
            phase = .taken(run: taker, line: old)
        } else if case .showing = phase {
            phase = .none
        }
    }

    /// What ends by itself when the cross-fade's time has passed, or nil: a line that a reply took, and one that went
    /// while no call followed its end (`shown` false: no line shows now).
    func lapses(shown: Bool) -> Phase? {
        shown || phase == .none ? nil : phase
    }

    /// The time of `kept` has passed: nothing keeps that line any more.
    mutating func lapsed(_ kept: Phase) {
        if phase == kept { phase = .none }
    }
}

/// **The agent's words that came while the chat was open fade in, from the time they came**, opacity only, over 0.2 s,
/// easing out, as the Mac's reply does (fix round 2, item 75; D-6, fix round 3d). `content` takes how far they have
/// come, 0 to 1, and the waiting line's last words take the same clock, so the two cross-fade as one. The fade ran
/// from the view's own appearance, three frames after its room came, and those frames showed neither the line nor the
/// reply; SwiftUI's insertion transitions, tried first, ran the two fades at different times. What the chat opened
/// with draws at once, and only the fade's fifth of a second runs on the frame clock.
struct ArrivalFade<Content: View>: View {
    /// When the words came, or nil for words that stand at once.
    let since: Date?
    let content: (Double) -> Content
    /// **The arrival whose fade has ended**: the frame clock stops for it. By the arrival's own time, not a flag (#196):
    /// a view that is kept for words that came later fades those in too, where a flag set once said "ended" for good.
    @State private var ended: Date?

    init(since: Date?, @ViewBuilder content: @escaping (Double) -> Content) {
        self.since = since
        self.content = content
        _ended = State(initialValue: since.flatMap { Date().timeIntervalSince($0) > Self.length ? $0 : nil })
    }

    static var length: TimeInterval { 0.2 }

    /// How far the words have come at `now`: 0 when they came, 1 a fifth of a second later, easing out.
    static func shown(since: Date, at now: Date) -> Double {
        let time = min(max(now.timeIntervalSince(since) / length, 0), 1)
        return 1 - (1 - time) * (1 - time)
    }

    /// The time that the fade of words that came at `since` still has at `now`, with 50 ms after its end; none once it
    /// has passed.
    static func left(since: Date, at now: Date) -> TimeInterval {
        max(0, length + 0.05 - now.timeIntervalSince(since))
    }

    var body: some View {
        if let since {
            let settled = ended == since
            TimelineView(.animation(minimumInterval: nil, paused: settled)) { context in
                content(settled ? 1 : Self.shown(since: since, at: context.date))
            }
            // one wait for each arrival, which ends with the view
            .task(id: since) {
                guard ended != since else { return }
                let left = Self.left(since: since, at: Date())
                if left > 0 {
                    do { try await Task.sleep(for: .milliseconds(Int(left * 1000))) } catch { return }
                }
                ended = since
            }
        } else {
            content(1)
        }
    }
}

/// **The Mac's waiting line under his last message** (`ChatWaitingLine` there; the owner's yes of 28 October 2026 to
/// D-6): one muted line, no bubble. While the agent works on his message it says "Thinking" with a band of light moving
/// across it, the motion his own projects use for a wait ("remove that circle, I liked the Thinking text animation");
/// while something that is not the agent's work holds it, the two words stand still in orange beside a clock. Under
/// Reduce Motion and at the accessibility text sizes the words stand still. A change of words slides for 150 ms.
///
/// **The agent's own mark stands before "Thinking" and moves as it does at work** (the owner, 13 November 2026, of the
/// Mac's chat: "On the conversation itself, the Thinking label should have the agent icon animating too", and of the
/// phone: "Yes, iPhone too"): with no dot, at rest with Reduce Motion and in the line's last frames under a reply. A
/// wait that is not the agent's work keeps its orange mark and no agent's mark.
struct ChatWaitingLine: View {
    let waiting: ChatWaiting
    /// The agent whose answer the chat waits for, or nil for the words alone.
    var agent: String?
    /// The words without their band of light, as the line's last frames under a reply that takes its place.
    var still = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    /// The mark's side beside the line's words: 18 points at the ordinary text size, and it grows with them by half.
    @ScaledMetric(relativeTo: .subheadline) private var scale: CGFloat = 1
    private var markSide: CGFloat { 18 * min(scale, 1.5) }

    var body: some View {
        HStack(spacing: 6) {
            if waiting.moving, let agent {
                AgentMark(name: agent, state: still ? .online : .working, size: markSide, moves: !still)
            }
            if waiting.moving && !still && !reduceMotion && !typeSize.isAccessibilitySize {
                ShimmeringWords(text: waiting.says, style: .subheadline)
            } else {
                if !waiting.moving {
                    // The state's own mark in the colour of its words: the board's hourglass for a usage limit (fix
                    // round 3), the clock for the other waits.
                    Image(systemName: waiting.symbol).foregroundStyle(Brand.warning)
                }
                Text(waiting.says)
                    .foregroundStyle(waiting.moving ? Brand.muted : Brand.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(waiting.says)
                    .transition(swap)
            }
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: waiting.says)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: waiting.moving)
        // The two words are the line; who waits and until when are what VoiceOver reads, as the Mac's hover gives.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(waiting.detail ?? waiting.says)
        .accessibilityAddTraits(.updatesFrequently)
        .accessibilityIdentifier("chat-waiting")
    }

    private var swap: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(insertion: .offset(y: 8).combined(with: .opacity),
                           removal: .offset(y: -8).combined(with: .opacity))
    }
}

/// An agent's words, drawn from their Markdown by the Mac's own rules (`MessageBlock`, FleetCore): a heading at
/// `.headline`, list marks, a quote behind a 2-point bar, code as 13-point monospaced text on the bubble's inset fill in
/// a strip that scrolls sideways and never wraps (`CodeStrip`), a table as a grid that scrolls the same way, and bold,
/// italic, inline code and links inside them. The phone drew every mark as typed: `**`, `#`, `>`, the fences and `|---|`. It adds no
/// control but the chip of a request's value (`values`): a code block's Copy waits for the owner's word on it.
struct ReplyText: View {
    let text: String
    /// **Each value that the agent put in inline code is a chip with a copy icon** (`CardValueWords`; the owner's "Yes,
    /// as drawn" of 21 November 2026): only in the words of a request's card (`NeedPlainWords`), in a paragraph,
    /// a heading, a list item and a quote. A chat's messages, a table's cells and code in a link keep inline code's flat
    /// fill.
    var values = false
    /// Drawn inside an owner bubble: quotes render as compact nested reference strips paired tightly with their reply.
    var inBubble = false
    /// When set, partial text selections show **Quote** in the native iOS edit menu next to Copy (`QuotableText`).
    var onQuote: ((String) -> Void)? = nil

    var body: some View {
        let blocks = Self.drawn(text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                let top: CGFloat = index == 0 ? 0
                    : inBubble && blocks[index - 1].kind == .quote && blocks[index].kind != .quote ? 5
                    : inBubble && blocks[index].kind == .quote ? 10 : 8
                block(blocks[index]).padding(.top, top)
            }
        }
    }

    @ViewBuilder private func block(_ block: Drawn) -> some View {
        switch block.kind {
        case .paragraph:
            if onQuote == nil, let link = Self.onlyLink(block.formatted) {
                // **A link that is a paragraph of its own takes a tap 44 points high** (fix round 2, item 53), the
                // line keeping its height: "Read the full announcement" took one on its 20-point line only.
                Link(destination: link) {
                    Text(block.formatted)
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                }
                .padding(.vertical, -12)
            } else {
                words(block.formatted)
            }
        case .heading:
            words(block.formatted, font: .preferredFont(forTextStyle: .headline)).font(.headline)
        case .item:
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                // Digits of one width (margins pass, fault 10): "1." was 2.6 points narrower than "2.", so the
                // first item's words started to the left of the others'.
                Text(block.marker).monospacedDigit()
                words(block.formatted)
            }
            // An item under another starts where that item's words start, as on the Mac.
            .padding(.leading, CGFloat(block.level) * 16)
        case .quote:
            if inBubble {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 2)
                    words(block.formatted)
                        .font(.footnote)
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(3)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 5)
                .padding(.horizontal, 9)
                .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                // The bar is the quote's own height, whatever the words wrap to.
                words(block.formatted, color: UIColor(Brand.muted)).foregroundStyle(Brand.muted)
                    .padding(.leading, 10)
                    .overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.6)).frame(width: 2) }
            }
        case .code:
            CodeStrip(text: block.text)
        case .rule:
            Divider()
        case .table:
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(block.cells.indices, id: \.self) { row in
                        GridRow {
                            ForEach(block.cells[row].indices, id: \.self) { column in
                                Text(block.cells[row][column]).fontWeight(row == 0 ? .semibold : .regular)
                            }
                        }
                        if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
            }
        }
    }

    /// A block's words: with their values as chips where this text draws them (`values`) and the words hold one,
    /// selectable with **Quote** where `onQuote` is set, else the `Text` that they were.
    @ViewBuilder private func words(_ formatted: AttributedString,
                                    font: UIFont = .preferredFont(forTextStyle: .body),
                                    color: UIColor = .label) -> some View {
        if values, !CardValues.runs(in: formatted).isEmpty {
            CardValueWords(words: formatted)
        } else if let onQuote {
            QuotableText(attributed: formatted, font: font, color: color, onQuote: onQuote)
        } else {
            Text(formatted)
        }
    }

    /// The address of a paragraph that is one link and nothing else, or nil.
    static func onlyLink(_ text: AttributedString) -> URL? {
        guard let first = text.runs.first?.link,
              text.runs.allSatisfy({ $0.link == first || String(text[$0.range].characters).allSatisfy(\.isWhitespace) })
        else { return nil }
        return first
    }

    // MARK: Reading the marks once

    /// One block with its inline marks read, ready to draw.
    private struct Drawn {
        let kind: MessageBlock.Kind
        let text: String
        let marker: String
        /// A list item's depth (`MessageBlock.level`).
        let level: Int
        let formatted: AttributedString
        let cells: [[AttributedString]]
    }

    private final class Parsed: NSObject {
        let blocks: [Drawn]
        init(_ blocks: [Drawn]) { self.blocks = blocks }
    }

    /// A reply is read once and drawn many times: a chat scrolls, and a read redraws it. **512 replies and 8 MB**
    /// (slice 5): at 200 and 2 MB a long chat let its replies go while it scrolled, and read each one again.
    private static let cache: NSCache<NSString, Parsed> = {
        let cache = NSCache<NSString, Parsed>()
        cache.countLimit = 512
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private static func drawn(_ text: String) -> [Drawn] {
        if let kept = cache.object(forKey: text as NSString) { return kept.blocks }
        let blocks = MessageBlock.parse(text).map { block in
            Drawn(kind: block.kind, text: block.text, marker: block.marker, level: block.level,
                  formatted: block.kind == .code || block.kind == .rule ? AttributedString() : inline(block.text),
                  cells: block.cells.map { $0.map(inline) })
        }
        cache.setObject(Parsed(blocks), forKey: text as NSString, cost: text.utf8.count * 4)
        return blocks
    }

    /// Bold, italic and links as the system draws them, and **inline code as the Mac's chip** (T-10): monospaced, on
    /// the bubble's fill, as the Mac draws it on `FleetStyle.bubble`. It stood on the card's white, the page's own
    /// tone in light, so it read as a square white patch.
    private static func inline(_ text: String) -> AttributedString {
        var result = MessageBlock.inline(text)
        for run in result.runs where run.inlinePresentationIntent?.contains(.code) == true {
            result[run.range].font = .system(.subheadline, design: .monospaced)
            result[run.range].backgroundColor = Brand.bubble
        }
        return result
    }
}

/// **A code block scrolls sideways and never wraps, as the Mac's does, and a line that runs on never reads as cut**
/// (T-10): while words stand past an edge, that edge fades over 16 points, and the system's scroll indicator shows
/// once when the block comes. A line ended at the block's edge inside a word ("…staging.brightde") with no sign that
/// there was more.
private struct CodeStrip: View {
    let text: String
    /// The edges that have words past them now.
    @State private var hidden: Edge.Set = []

    var body: some View {
        ScrollView(.horizontal) {
            Text(verbatim: text).font(.system(.footnote, design: .monospaced))
                .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .scrollIndicatorsFlash(onAppear: true)
        .onScrollGeometryChange(for: Edge.Set.self) { geometry in
            var edges: Edge.Set = []
            if geometry.visibleRect.minX > 0.5 { edges.insert(.leading) }
            if geometry.visibleRect.maxX < geometry.contentSize.width - 0.5 { edges.insert(.trailing) }
            return edges
        } action: { _, edges in
            hidden = edges
        }
        .mask {
            HStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: hidden.contains(.leading) ? 16 : 0)
                Color.black
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: hidden.contains(.trailing) ? 16 : 0)
            }
        }
        .background(Brand.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}


/// **The row of one thing that he asked for, in the agent's chat** (`ChatAskRow`, `ChatAskPlaces`; the owner, 16 November
/// 2026: "this tasks should also show inside the conversation!! like in codex or claude code!", and to its picture:
/// what he asked in that chat, a tap opens the task, the Mac and the iPhone): the Mac's row on the phone — its mark in
/// the colours of a task's mark (`MobileStore.color`), its name on one line and one line under it, on the surface of a
/// card in the shape of a card of the chat (`NeedCard.shape`), with the chevron of a row that opens a page.
private struct AskLine: View {
    @Bindable var store: MobileStore
    let row: ChatAskRow
    @ScaledMetric(relativeTo: .title3) private var markWidth: CGFloat = 22
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Until when its work is parked, in the words of a task's page ("Resumes at 15:00"), else its own line.
    private var line: String {
        guard let until = row.until else { return row.line }
        return resumesTime(until, now: store.hubNow)
    }
    /// What VoiceOver reads under the title.
    private var words: String { row.until == nil ? row.words : line }

    var body: some View {
        Button {
            if let task = row.task { store.chatRoute.append(.task(task)) }
        } label: {
            // At the accessibility text sizes the mark stands over the title, as on the rows of Tasks, and the words
            // take as many lines as they need.
            let large = typeSize.isAccessibilitySize
            HStack(spacing: 12) {
                (large ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))) {
                    Image(systemName: row.symbol).font(.title3).symbolRenderingMode(.hierarchical)
                        .foregroundStyle(MobileStore.color(row.tint)).frame(width: large ? nil : markWidth)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).lineLimit(large ? nil : 1).foregroundStyle(.primary)
                        // The word of a result that did not succeed is red, as on Tasks; every other line is muted.
                        Text(line).font(.footnote).lineLimit(large ? nil : 1)
                            .foregroundStyle(row.tint == .failed ? Color.red : Brand.muted)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Brand.muted)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.surface, in: NeedCard.shape(onPage: false))
            .overlay(NeedCard.shape(onPage: false).strokeBorder(Brand.cardEdge, lineWidth: 1))
            .contentShape(NeedCard.shape(onPage: false))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([row.title, words].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("chat-ask-\(row.id)")
    }
}

/// **The measures of the chat's folding cards** (`FoldFloor`), in a box that SwiftUI does not observe: a change draws
/// nothing, and the chat reads it where it draws (`ChatPage.foldDraw`). A card's top and the chat's rows change their
/// measures in each frame of a fold and of a scroll.
@MainActor final class ChatFoldBox {
    var floor = FoldFloor()
    /// The chat's rows at their own height in their last layout, with no least height.
    var natural: CGFloat = 0
    /// Each card's top in the chat's content, in its last layout.
    var tops: [Int: CGFloat] = [:]
    /// The part of the content that shows between the bars, at the last scroll.
    var window: ChatPage.FoldWindow?
    /// The chat is on screen (`onAppear`, `onDisappear`).
    var onScreen = false
    /// The room closes in a motion now: the one change of the least height that moves.
    var closes = false
    /// The least height and the moment at the start of that close (`ChatPage.closeFoldRoom`).
    var closeFrom: Double = 0
    var closeStart = Date.distantPast
    /// One more for each close, and when a fold stops one: the close's end clears the room only while it is the last.
    var closeRun = 0

    /// The rows' height that the close of the room shows now: on the close's own curve (the chat's 0.25 s, easing
    /// out), from its start to its end, the least height. A measure of the drawn content came a frame late, and a close
    /// moves 20 to 40 points in its first frames.
    func closingHeight() -> CGFloat {
        let done = UnitCurve.easeOut.value(at: min(1, max(0, Date.now.timeIntervalSince(closeStart) / 0.25)))
        return CGFloat(closeFrom + (self.floor.least - closeFrom) * done)
    }

    /// The card's top stands in the part that shows, under the title's bar and over the composer: a top under a bar is
    /// out of the view, and a folded card kept there stood hidden under it.
    func topInView(_ id: Int) -> Bool {
        guard let top = tops[id], let window else { return false }
        return top >= window.top && top < window.bottom
    }

    /// Each card's own height in the chat's layouts (`CardShrinks`). **Kept while a page stands over the chat**: SwiftUI
    /// measures again only a card that changed, so records that went at `onDisappear` missed the next shrink of every
    /// card, however long after he came back.
    var heights = CardHeights()
    /// The cards that got smaller in the layout that runs now, until the chat's own measure in it (`LeastHeight`).
    var shrank: Set<Int> = []
    /// When the chat came on screen (`onAppear`; seconds of the system's uptime): a card that changed while a page stood
    /// over it settles in the chat's first layouts after (`CardHeights.settles`), and keeps nothing.
    var appeared: Double = 0
    /// **One more when the chat's layout changed the least height** (`settleShrinks`): the chat's body draws again, so the
    /// drawn `least` follows the box's. With the drawn one of before, a close of the room started from it and closed in
    /// one frame.
    let tick = FoldTick()

    /// **The chat keeps its top while a card that a press made taller stands under the view** (`TopKeep`): read where the
    /// chat sets its anchor for a size change (`SizeAnchor`), so a press changes that anchor in its own update, before
    /// the layout that grows the card.
    let anchor = ChatAnchor()
    /// The cards whose press in this update stands over all that it takes away (`FoldFloor.shrinks(pressedOver:)`),
    /// until the end of the layout that draws it.
    var pressedOver: Set<Int> = []

    /// **A press inside a card makes it taller in this update** (Details opened, the field of Needs clarification
    /// opened): the chat keeps its top in each frame of its growth, and does not go to its end after it (`TopKeep`).
    func grows() { anchor.keep.grows() }

    /// **A press inside the card `id` makes it shorter in this update**: `pressedOver`, all that goes stands under the
    /// place that he pressed (Details closed on a card whose reason stands whole), so the card keeps its room also with
    /// its top over the view (`settleShrinks`).
    func shrinks(_ id: Int, pressedOver over: Bool) {
        if over { pressedOver.insert(id) }
    }

    /// The chat's geometry changed, its room for rows (`room`) or its content alone: true when it goes to its end now, if
    /// it follows it (`TopKeep.changed`). Nothing that SwiftUI observes changes where no keep stands.
    func follows(room: Bool) -> Bool {
        guard anchor.keep.keeps else { return true }
        // a change of the content alone: the keep stands as it is
        guard room else { return false }
        return anchor.keep.changed(room: room)
    }

    /// The chat followed its end as his last touch on it began (`TopKeep.touched`).
    var touchFollowed = true

    /// The chat moves to its newest row by itself, or he takes it: a top that a press kept is kept no more. True when it
    /// was kept.
    @discardableResult
    func endKeep() -> Bool {
        guard anchor.keep.keeps else { return false }
        return anchor.keep.end()
    }

    /// The card `id` measured `height` in the layout that runs now, at the chat's one width (`LeastHeight`; a measure
    /// with no height proposed: the others are a container's questions, not the card that shows).
    func measured(_ id: Int, proposal: ProposedViewSize, height: CGFloat) {
        guard proposal.height == nil, let width = proposal.width, width.isFinite, width > 0 else { return }
        if heights.measured(id, width: Double(width), height: Double(height), at: ProcessInfo.processInfo.systemUptime) {
            shrank.insert(id)
        }
    }

    /// **The cards that got smaller in this layout keep the chat's height in it** (`FoldFloor.shrinks`): the height that
    /// showed is the rows' own in their last layout, or, while the room closes, the close's drawn height in this frame
    /// of its motion (`drawn`), and a card whose top shows stops that close there, as a fold does. A card whose top is
    /// out of the view lets the room go, and the close with it. Off screen, and in the first moment after the chat came
    /// back, nothing is kept.
    func settleShrinks(drawn: CGFloat) {
        guard !shrank.isEmpty else { return }
        let cards = shrank
        shrank = []
        guard onScreen, ProcessInfo.processInfo.systemUptime - appeared >= CardHeights.settles else { return }
        let inView = cards.allSatisfy(topInView)
        // each card's top in the view, or a press of his over all that went from it (`grows`' twin, `shrinks`)
        let pressed = cards.allSatisfy { topInView($0) || pressedOver.contains($0) }
        let shown = closes ? max(natural, drawn) : natural
        let before = floor.least
        floor.shrinks(topInView: inView, shown: Double(shown), pressedOver: pressed)
        let stopped = closes
        if closes {
            closes = false
            closeRun &+= 1
        }
        guard floor.least != before || stopped else { return }
        // the body after this layout (no state changes in a layout)
        let tick = tick
        Task { @MainActor in tick.count &+= 1 }
    }
}

/// **The top that a card's press keeps** (`TopKeep`, `ChatFoldBox.grows`): read where the chat sets its anchor for a size
/// change (`SizeAnchor`), so a press draws that anchor again and not the chat's rows.
@MainActor @Observable final class ChatAnchor {
    var keep = TopKeep()
}

extension EnvironmentValues {
    /// The folds of the chat that a request's card stands in (`ChatFoldBox`): its presses that make it taller or
    /// shorter tell the chat in their own update. Nil outside a chat.
    @Entry var chatFolds: ChatFoldBox? = nil
}

/// **The chat's anchor for a change of its size**: at its end it keeps its end on the composer, so a reply, a card or a
/// picture's place that comes there shows; reading further up it keeps its top. **From a press that makes a card taller**
/// (`TopKeep`), it keeps its top, as the Mac's chat does: Details opened at the chat's end moved
/// the card's title and the link up about 30 points under his finger (measured in the simulator with the sample fleet).
private struct SizeAnchor: ViewModifier {
    let follows: Bool
    let anchor: ChatAnchor

    func body(content: Content) -> some View {
        content.defaultScrollAnchor(follows && !anchor.keep.keeps ? .bottom : .top, for: .sizeChanges)
    }
}

/// **The chat's body draws again after its own layout changed the least height** (`ChatFoldBox.settleShrinks`): read
/// where the chat draws, so a change of it draws the chat again.
@MainActor @Observable final class FoldTick {
    var count = 0
}

/// **A card of the chat at its own height, measured in the chat's layout** (`ChatFoldBox.measured`; the owner, 1
/// December 2026: "ALL cards need to be super responsive and smooth"): a card that gets smaller with no fold — Details
/// closed, the field of Needs clarification back to its link, a line under the card that goes, a line that he deletes in
/// its box — is known in the layout that draws it, before the chat's own height is set there (`LeastHeight`). The chat
/// at its end pulled every row over the card down by that height in the frame of his tap (measured in the simulator
/// with the sample fleet: about 30 points for Details, 21 for "Not sent" with Discard). It places the card as it is.
private struct CardShrinks: Layout {
    let id: Int
    let box: ChatFoldBox

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let card = subviews.first else { return .zero }
        let size = card.sizeThatFits(proposal)
        // SwiftUI lays out on the main thread
        MainActor.assumeIsolated { box.measured(id, proposal: proposal, height: size.height) }
        return size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
    }
}

/// **The chat's rows at their own height, with a room under them up to `least`** (`FoldFloor`): drawn in the same
/// layout as the rows, so a card that folds in a frame leaves the chat's height as it was in that frame, and nothing
/// over the card moves. It animates, so the room closes over the frames of a motion as a card's fold does (`Fold`).
/// **A card that got smaller in this layout keeps the chat's height in it** (`CardShrinks`, `settleShrinks`): the least
/// height is the box's, read after the rows' measure; the drawn `least` counts only while the room closes, whose motion
/// it carries. **The rows at the width that the chat offers**, measured and placed: placed at its own width, one row
/// wider than the column widened every row (his bubble measured on one line made the chat 411.7 points wide where 370
/// were offered, ae7a43830), and the cards were measured at both widths in turn.
private struct LeastHeight: Layout {
    var least: CGFloat
    let box: ChatFoldBox
    /// The chat's draw count (`foldDraw` and the box's tick): one more lays the rows out again, so a room that the box
    /// cleared leaves the drawing too. With the same `least` as before, SwiftUI kept its last layout, and the room stood.
    let draw: Int
    var animatableData: CGFloat {
        get { least }
        set { least = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let rows = subviews.first else { return .zero }
        let size = rows.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        // SwiftUI lays out on the main thread
        let held = MainActor.assumeIsolated { () -> CGFloat in
            box.settleShrinks(drawn: least)
            let floor = CGFloat(box.floor.least)
            return box.closes ? max(least, floor) : floor
        }
        let width = proposal.width.map { min(size.width, $0) } ?? size.width
        return CGSize(width: width, height: max(size.height, held))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                              proposal: ProposedViewSize(width: proposal.width ?? bounds.width, height: nil))
        // a card measured while the rows are placed, after this layout's own measure, keeps nothing in a later layout,
        // and a press's mark over what goes holds for its own layout only
        MainActor.assumeIsolated {
            box.shrank = []
            box.pressedOver = []
        }
    }
}
