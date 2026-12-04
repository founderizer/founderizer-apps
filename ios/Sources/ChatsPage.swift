import FleetCore
import FleetMark
import SwiftUI

/// Chats: one row for each agent, with its state, the last line of the conversation, the time, and a mark when a
/// reply is unread (MOBILE-APP.md 10). The line comes from the compact read, which gives the newest 120 characters of
/// each conversation; the conversation itself is read when the owner opens it.
///
/// It is the platform's own list of conversations: a plain list, a round monogram with the agent's state on it, the
/// time at the right, and two lines of the last message.
///
/// **Settings is the round button at its top left, and a search field heads the list** (the owner's yes of 28 October
/// 2026 to the map of D-4, which took the Fleet tab away). The field keeps the rows whose name or last line hold what
/// he types.
struct ChatsPage: View {
    let store: MobileStore
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The headline's scale at this text size, which sizes a row's mark (`AgentAvatar.side`).
    @ScaledMetric(relativeTo: .headline) private var markScale: CGFloat = 1
    /// **Room over a row's mark for its motion, as the mark grows with the text**: a mark at work goes up to 0.3 of its
    /// side over its place (the drop's highest bounce). A row that a scroll put back over it (its cell came last)
    /// covers what passes the row's top edge with its own ground. The row's own room was measured for the motion of 20
    /// November 2026, whose drop went 23.2 units of 100 over its place: at the ordinary text size its tip touched the
    /// row's top edge, and at the larger sizes it passed it by up to 6 points. The smooth motion of 21 November goes
    /// 27.4 units: 4.2 more, so a row takes 5% of its mark's side more, and 0.35 of each point that its mark grows
    /// over its top; a mark that the smaller text sizes make smaller takes less, down to none.
    private var markRoom: CGFloat {
        let side = AgentAvatar.side(base: 40, scale: markScale)
        return max(0, side * 0.05 + (side - 40) * 0.35)
    }
    /// What the owner typed in the search field.
    @State private var search = ""
    /// The search field has the cursor: a tap anywhere on its capsule gives it.
    @FocusState private var searching: Bool
    /// The corner's round control, and the room under it before the list's first row.
    private static let corner: CGFloat = 44
    private static let underCorner: CGFloat = 12
    /// **10 points under the line over the page while it shows**, as Needs you's first head stands under it (margins
    /// pass, fault 7): the corner's control touched the line.
    private var underLine: CGFloat { store.unavailableWords == nil && !store.sample ? 0 : 10 }

    /// The agents whose name or last line hold the words of the search, in the hub's order; every agent while the
    /// field is empty.
    private var shown: [MobileAgent] {
        let words = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return store.agents }
        return store.agents.filter { agent in
            AgentNames.shared.matches(agent.name, words)        // its role or its name
                || (agent.last.map { MessageBlock.plain($0.preview).localizedStandardContains(words) } ?? false)
        }
    }

    var body: some View {
        List {
            // No search over a phone with no hub: there is nothing to find.
            if !store.hasNoHub {
                searchField
                    .listRowSeparator(.hidden)
                    .brandRows(cards: false)
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 6, trailing: 16))
            }
            // Nothing of this hub was ever read and its read is on its way: after a second, the one loading line.
            if store.readsTheHub {
                LoadingLine(String(l10n: "Reading the hub…"))
                    .listRowSeparator(.hidden)
                    .brandRows(cards: false)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
            ForEach(shown) { agent in
                Button { store.chatRoute.append(.chat(agent.name)) } label: { row(agent) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken(agent))
                    .listRowSeparator(.hidden)
                    .brandRows(cards: false)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }
        }
        .listStyle(.plain)
        // **A row is as high as what it holds** (margins pass, fault 22): the list's 52-point least height put 3
        // points over the search field's 46, so it stood 15 points under the corner's control, not 12.
        .environment(\.defaultMinListRowHeight, 0)
        // The search field starts under the corner's control, as the first row of Fleet did under its own.
        .contentMargins(.top, Self.corner + Self.underCorner + underLine, for: .scrollContent)
        .scrollDismissesKeyboard(.immediately)
        .brandPage()
        .overlay {
            // **One title and no second line** (the owner's yes of 28 October 2026 to D-2). A hub that does not
            // answer says so once, in the line over the page, and the launch mark stays until the list comes.
            if store.agents.isEmpty && store.snapshot != nil && store.showsCurrent {
                ContentUnavailableView("No agents yet", systemImage: "message")
            } else if store.snapshot == nil {
                // **The launch mark stays until the list comes** (the owner's yes of 28 October 2026 to D-8): the
                // violet plate with its white chevrons, 96 points, in the middle of the screen, where the launch
                // screen drew it, so nothing moves from the launch to the first frame. **A phone with no hub says under
                // it how to add one, and offers the sample fleet** (the owner's yes of 11 November 2026 to its picture).
                if store.hasNoHub && typeSize.isAccessibilitySize {
                    // At the largest sizes the words do not fit under a mark that stays still: they scroll with it.
                    ScrollView {
                        VStack(spacing: 24) {
                            FounderizerMark(size: 96, plate: Brand.violet).accessibilityHidden(true)
                            NoHubWords(store: store)
                        }
                        .padding(.horizontal, 16).padding(.vertical, 48)
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 24) {
                        FounderizerMark(size: 96, plate: Brand.violet)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        if store.hasNoHub { NoHubWords(store: store).frame(width: 300) }
                    }
                    // The mark's middle is the stack's middle, so the words hang under a mark that does not move.
                    .alignmentGuide(VerticalAlignment.center) { $0[.top] + 48 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                }
            }
        }
        .refreshable { await store.refresh() }
        .tabRootPage()
        // Settings: the page's one control, a round button over the page at its top left.
        .overlay(alignment: .topLeading) {
            NavigationLink(value: ChatsRoute.settings) {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .cornerControl()
            .accessibilityLabel("Settings")
            .accessibilityIdentifier("open-settings")
            .padding(.leading, 16)
            .padding(.top, underLine)
        }
        // The connection line pushes the corner's control and the list down: the way to Settings stays in reach while
        // the hub does not answer, which is when Settings is wanted.
        .hubBanner(store)
    }

    /// The search field: a magnifier and the words, in the quiet fill of a composer's field.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Brand.muted)
                .accessibilityHidden(true)
            TextField(text: $search, prompt: Text("Search").foregroundStyle(Brand.placeholder)) {
                Text("Search")
            }
            .textFieldStyle(.plain)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .focused($searching)
            .accessibilityIdentifier("chats-search")
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        // **The whole capsule takes the tap** (fix round 2, item 53): only its 22-point line of words did.
        .background { Capsule().fill(Brand.bubble).onTapGesture { searching = true } }
    }

    /// The agent's state as its row shows it: at work also while its chat says "Thinking" (`MobileStore.thinks`).
    private func state(of agent: MobileAgent) -> AgentState {
        store.snapshot.map {
            agent.mobileState(in: $0, isFresh: store.showsCurrent, thinking: store.thinks(agent.name))
        } ?? .unknown
    }

    /// **The line under an agent's name: what it does now while it works** (hub 1.148; the owner, 13 November 2026, to
    /// the picture of this line in the Mac's sidebar: "Yes, build it"), in the agent's own words for its command or the
    /// hub's plain words for a tool; else a request that waits for him when its card is the newest thing in the chat,
    /// its title in orange (`needsYou`, `waitingRequest`); else the last line of its conversation, as before.
    private func line(of agent: MobileAgent, _ state: AgentState) -> (text: String, needsYou: Bool) {
        if state == .working, let action = store.snapshot?.action(of: agent.name) { return (action, false) }
        if let request = request(of: agent) { return (request.title, true) }
        return (Self.lastLine(agent.last, features: store.features), false)
    }

    /// The request whose card is the newest thing in this agent's chat and that waits for him, or nil.
    private func request(of agent: MobileAgent) -> OwnerNeed? {
        Self.waitingRequest(agent: agent.name, last: agent.last,
                            items: store.hasRead(chat: agent.name) ? store.items(for: agent.name) : nil,
                            open: store.openNeeds, answered: store.answeredNeeds)
    }

    /// **The time at the row's end: the conversation's last line, or the waiting card that is its line** (the card's,
    /// or the reply over it when that came later, as the chat's own marks of time count a card).
    private func rowTime(of agent: MobileAgent) -> Double? {
        if let request = request(of: agent) { return max(request.raised, agent.last?.ts ?? 0) }
        return agent.last?.ts
    }

    /// **The request that waits for him when its card is the newest thing in the agent's chat** (the owner, 14 November
    /// 2026: "why does the preview not show the card if the card is the latest element on the chat?", his "Yes, build
    /// it" to its title in orange on the Mac's sidebar, and "Yes, iPhone too"; the Mac's `ChatList.waitingRequest`).
    /// A chat that this phone holds up to its newest line places its cards as its page draws them (`ChatPage.places`),
    /// so a card under the agent's reply of its turn ("It is in Needs you.") is still the newest thing. A chat that it
    /// has not read yet, or whose newest line came since, has only that line here: the newest waiting request is the
    /// line when it was raised after it, until the background read of that chat brings its items. A request that he
    /// answered with an option leaves his answer as the last line, as his written words do.
    static func waitingRequest(agent: String, last: MobilePreview?, items: [MobileChatItem]?, open: [OwnerNeed],
                               answered: [OwnerNeed]) -> OwnerNeed? {
        let mine = open.filter { $0.by == agent && $0.isActiveOpen() }
        guard let newest = mine.max(by: { ($0.raised, $0.id) < ($1.raised, $1.id) }) else { return nil }
        if let items, let held = items.last, held.ts >= last?.ts ?? 0 {
            let ids = Set(mine.map(\.id))
            let requests = mine + answered.filter { $0.by == agent && !ids.contains($0.id) }
            let rows = ChatPage.rows(items, needs: requests, places: ChatPage.places(of: requests, in: items, agent: agent))
            guard case .request(let need, _, _)? = rows.last, need.isActiveOpen() else { return nil }
            return need
        }
        return newest.raised >= last?.ts ?? 0 ? newest : nil
    }

    private func row(_ agent: MobileAgent) -> some View {
        let unread = store.hasNewReply(from: agent.name)
        let state = state(of: agent)
        let (line, needsYou) = line(of: agent, state)
        let rowTime = rowTime(of: agent)
        // **At the accessibility text sizes the mark stands beside the name** (margins pass, fault 13): centred on the
        // row, it stood beside the preview's lines, about 100 points under the name.
        return HStack(alignment: typeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
            // **0.69 of the 58-point row** (fix round 2, item 56), as the references draw a list's marks (Grok Bot 28
            // in 44, 0.64): 42 stood in the row at 0.72, and 46 at 0.74 before it.
            AgentAvatar(name: agent.name, state: state, base: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                // At the accessibility text sizes a name and a time no longer share a line, so they stack.
                // **The time ends on the row's right edge, and the unread mark stands before it** (margins pass,
                // faults 3 and 12): a clear mark after the time kept its place in every row, so the times stood 14
                // points in from the edge that the search field and the cards keep, and at the accessibility sizes it
                // took a line of its own.
                heading {
                    agentNameLine(agent.name).font(.headline)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    if typeSize.isAccessibilitySize {
                        if rowTime != nil || unread {
                            HStack(spacing: 6) {
                                if let rowTime { time(rowTime) }
                                if unread { unreadMark }
                            }
                        }
                    } else {
                        Spacer(minLength: 6)
                        if unread { unreadMark }
                        if let rowTime { time(rowTime) }
                    }
                }
                // One line, as a list of conversations gives: the row is the name and the mark, and the words
                // under them are only enough to know which conversation this is.
                // **While the agent works, the same line moves as the chat's "Thinking" does** (the owner, 13 November
                // 2026, of the Mac's sidebar: "The subtitle text on the sidebar task item should animate like the
                // Thinking label, while the agent is Thinking", and of the phone: "Yes, iPhone too"): the still line
                // keeps its place and its height, clear, and the moving words stand over it, cut where it is cut.
                // Still with Reduce Motion and at the accessibility text sizes, where the line wraps.
                let moves = state == .working && !reduceMotion && !typeSize.isAccessibilitySize
                // A request that waits for him is its title in the orange of words that ask him to act (`Brand.warning`).
                Text(line)
                    .font(.subheadline).foregroundStyle(needsYou ? Brand.warning : Brand.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .opacity(moves ? 0 : 1)
                    .overlay(alignment: .leading) {
                        if moves {
                            ShimmeringWords(text: line, style: .subheadline, fits: true)
                                .accessibilityHidden(true)
                        }
                    }
            }
        }
        .padding(.top, 4 + markRoom)
        .padding(.bottom, 4)
        // **The whole row takes the tap** (fix round 2, item 53): a plain button takes it on its words only, so the
        // right of a row with a short line ("Noted, thanks.") opened nothing.
        .contentShape(Rectangle())
    }

    /// The row as VoiceOver reads it, each fact once: "Manager, Online, 15:29, Passed on to Nova…". It read the name
    /// twice, once for the mark and once for the words.
    private func spoken(_ agent: MobileAgent) -> String {
        let state = state(of: agent)
        var parts = [agentNameSpoken(agent.name), state.words]
        if let rowTime = rowTime(of: agent) { parts.append(ChatList.time(rowTime, now: store.hubNowOfTheDay)) }
        if store.hasNewReply(from: agent.name) { parts.append(String(l10n: "Unread reply")) }
        parts.append(line(of: agent, state).text)
        return parts.joined(separator: ", ")
    }

    /// **When the conversation's last line is from, as a chat app writes it** (`ChatList.time`, the Mac sidebar's own
    /// rule since 13 November 2026, when the owner asked for "this relative time label on the side menu too"): the time
    /// of day for today, "Yesterday", the weekday within the last week, else the date in numbers. It was the time of
    /// day alone, so a line of yesterday evening read "20:51" beside one of this morning. It names a day at most, so it
    /// follows the day (`hubNowOfTheDay`), and the list draws nothing again at each read of an unchanged fleet.
    private func time(_ ts: Double) -> some View {
        Text(ChatList.time(ts, now: store.hubNowOfTheDay)).font(.subheadline).foregroundStyle(Brand.muted).fixedSize()
    }

    /// A reply he has not read: the one violet dot.
    private var unreadMark: some View {
        Circle().fill(Brand.accent)
            .frame(width: 8, height: 8)
            .accessibilityLabel("Unread reply")
    }

    private var heading: AnyLayout {
        typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
    }

    /// The last line of the conversation: who wrote it and its first words. Its words lose their Markdown marks here,
    /// as its bubble draws them, the owner's as an agent's (the Mac's list does the same). **"You: " only before his
    /// own words**: words that another hand sent for him, which his chat draws in the bubble's outline, have that hand's
    /// words before them (owner feature `message_hands`, `OwnerHand.rowLine`).
    static func lastLine(_ last: MobilePreview?, features: Set<String>) -> String {
        // No full stop: an empty line in the Mac's form (fix round 2, item 35).
        guard let last else { return String(l10n: "No messages yet") }
        let words = MessageBlock.plain(last.preview)
        let text = last.isFromAgent ? words : OwnerHand.rowLine(words, features: Array(features), hand: last.hand)
        return text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// **What a phone with no hub says under the launch mark** (the owner's yes of 11 November 2026 to its picture): where
/// on the Mac its code is made, and the sample fleet to look at first. The way in on the Mac is the code's picture,
/// which the phone's camera opens (`MobileStore.openLink`).
private struct NoHubWords: View {
    let store: MobileStore

    var body: some View {
        VStack(spacing: 8) {
            Text("Add this phone")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            Text("In Founderizer on your Mac: Settings, Servers, Add device.")
                .font(.body)
                .foregroundStyle(Brand.muted)
                .fixedSize(horizontal: false, vertical: true)
            TextAction(title: String(l10n: "See a sample fleet"), font: .body) { store.startSample() }
                .padding(.top, 10)
                .accessibilityIdentifier("see-sample")
        }
        // Every line in the middle, also where the largest text sizes wrap the title and the action.
        .multilineTextAlignment(.center)
        .accessibilityIdentifier("no-hub")
    }
}
