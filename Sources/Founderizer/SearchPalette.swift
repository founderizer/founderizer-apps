import FleetCore
import SwiftUI

/// One opening of the search card: a new one each time, so the card starts empty.
struct SearchRequest: Identifiable { let id = UUID() }

/// **Search, in a card over the dimmed window** (the owner's yes of 28 October 2026 to D-4: "a magnifier (and ⌘K)
/// opening a 460 × 370 card over the dimmed window — a field, then matching agents (glyph, name, last line) and tasks
/// (mark, title, T-n), Return opens the first"). With nine agents and hundreds of tasks nothing found a thing by its
/// name. The card is the app's one modal (`fleetModal`): a click outside it and Esc close it.
///
/// The field has the keyboard as the card opens. Return opens the highlighted row, which is the first one until the
/// arrow keys move it; a click opens any row. An agent opens its chat, a task its thread.
///
/// **In messages** (the owner's yes of 12 November 2026 to one picture, "Yes, all four"): under those groups, the
/// records whose words hold what he typed, from the hub (`MessageSearch`): the agent's glyph, the matching line on one
/// line with the typed words in medium weight, and the day at the right in muted text. The card asks after 3 characters
/// and 200 ms with no key, and a newer question takes the place of the one before it. A match opens the agent's chat
/// at that message, or the task's thread. With fewer characters, on a hub without the feature, while the hub does not
/// answer and when nothing matches, the group is not there.
struct SearchPalette: View {
    @Bindable var store: FleetStore
    let close: () -> Void
    @State private var query = ""
    /// The row Return opens, counted over the agents and then the tasks.
    @State private var highlighted = 0
    @FocusState private var focused: Bool
    /// The hub's message matches, and the words they were asked for: they stay until the answer for newer words comes.
    @State private var matches: [MessageMatch] = []
    @State private var matched = ""
    /// What matches, worked out once for each reading and each change of the words or the pins (`SearchFinds`).
    @State private var finds = SearchFinds()

    /// The card's size, the mockup's.
    static let size = CGSize(width: 460, height: 370)

    private enum Found: Identifiable {
        case agent(FleetAgent)
        case task(FleetTask)
        case message(MessageMatch)
        var id: String {
            switch self {
            case .agent(let agent): "agent \(agent.name)"
            case .task(let task): "task \(task.id)"
            case .message(let match): "message \(match.id)"
            }
        }
    }

    var body: some View {
        let agents = matchingAgents
        let tasks = matchingTasks
        let messages = shownMatches
        let found = agents.map(Found.agent) + tasks.map(Found.task) + messages.map(Found.message)
        VStack(spacing: 0) {
            // **One mark column and one words column down the card** (margins row 13): the magnifier where the rows'
            // marks and "Agents" stand, 22 points in, and the words 34 after it (`RowMark`), where the names and the
            // tasks' titles begin. They stood at 19.5 and 46, the rows' marks at 24.5 and their words at 55 and 56.5.
            HStack(spacing: 0) {
                RowMark {
                    Image(systemName: "magnifyingglass").font(IconMetrics.symbol(15)).foregroundStyle(FleetStyle.muted)
                }.accessibilityHidden(true)
                // Its placeholder in the muted words that read (it was 2.29:1; `fieldPlaceholder`), and Esc closes the
                // card from the field that has the keyboard, as a click outside it does (D-4).
                TextField(text: $query, prompt: Text(verbatim: "")) { Text("Search") }
                    .fieldPlaceholder(String(l10n: "Search"), shows: query.isEmpty)
                    .textFieldStyle(.plain).font(ChatStyle.font).foregroundStyle(FleetStyle.text)
                    .focused($focused)
                    .onExitCommand { close() }
                    .onSubmit { if found.indices.contains(highlighted) { open(found[highlighted]) } }
                    .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(found.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                    .accessibilityIdentifier("search-field")
            }
            .padding(.horizontal, 22).frame(height: 44)
            Rule().padding(.top, 4).padding(.bottom, 8)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if !agents.isEmpty {
                            label(String(l10n: "Agents")).padding(.top, 4).padding(.bottom, 6)
                            ForEach(Array(agents.enumerated()), id: \.element.id) { index, agent in
                                agentRow(agent, highlighted: highlighted == index).id(index)
                            }
                        }
                        if !tasks.isEmpty {
                            label(String(l10n: "Tasks")).padding(.top, agents.isEmpty ? 4 : 12).padding(.bottom, 4)
                            ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                                taskRow(task, highlighted: highlighted == agents.count + index).id(agents.count + index)
                            }
                        }
                        if !messages.isEmpty {
                            let before = agents.count + tasks.count
                            label(String(l10n: "In messages")).padding(.top, before == 0 ? 4 : 12).padding(.bottom, 4)
                            ForEach(Array(messages.enumerated()), id: \.element.id) { index, match in
                                messageRow(match, highlighted: highlighted == before + index).id(before + index)
                            }
                        }
                    }.padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
                .onChange(of: highlighted) { _, row in scroll.scrollTo(row) }
            }
        }
        .padding(.top, 8)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .top)
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        .onChange(of: query) { _, _ in highlighted = 0 }
        .task { focused = true }
        // The hub's matches: 200 ms after the last key, and only for the words that stand in the field then. A newer
        // question cancels this one, and an answer for words that are no longer there is dropped.
        .task(id: MessageSearch.asks(query)) { await askHub(MessageSearch.asks(query)) }
        .accessibilityIdentifier("search-card")
    }

    // MARK: what matches

    /// The words the owner typed, without the room around them.
    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The agents whose name holds the words, in the sidebar's order: the ones he pinned first, then the hub's.
    private var matchingAgents: [FleetAgent] {
        let listed = store.state?.agents ?? []
        let key = SearchFinds.AgentsKey(reading: store.readingCount, words: words, pinned: store.pinned)
        if let kept = finds.agents, kept.key == key { return kept.list }
        let ordered = ChatList.order(listed.map(\.name), pinned: store.pinned).compactMap { name in listed.first { $0.name == name } }
        let list = words.isEmpty ? ordered : ordered.filter { AgentNames.shared.matches($0.name, words) }  // role or name
        finds.agents = (key, list)
        return list
    }

    /// The tasks whose title or number holds the words, the one that moved last first. With nothing typed, the newest
    /// ones: the card is as quick to open a recent task as an agent. The history is read and sorted once for each
    /// reading, and filtered once for each change of the words: ↑ and ↓ draw the card again and read none of it.
    private var matchingTasks: [FleetTask] {
        let reading = store.readingCount
        if let kept = finds.tasks, kept.reading == reading, kept.words == words { return kept.list }
        let sorted: [FleetTask]
        if let kept = finds.sorted, kept.reading == reading {
            sorted = kept.list
        } else {
            sorted = (store.state?.tasks ?? []).sorted { ($0.activityTime, $0.id) > ($1.activityTime, $1.id) }
            finds.sorted = (reading, sorted)
        }
        let list: [FleetTask]
        if words.isEmpty {
            list = Array(sorted.prefix(20))
        } else {
            let number = words.uppercased().hasPrefix("T-") ? String(words.dropFirst(2)) : words
            list = Array(sorted.filter { $0.title.localizedStandardContains(words) || String($0.id) == number }.prefix(50))
        }
        finds.tasks = (reading, words, list)
        return list
    }

    /// The matches while the field holds words enough for them, on a hub that has the search.
    private var shownMatches: [MessageMatch] {
        guard MessageSearch.asks(query) != nil, store.state?.ui_features?.contains(MessageSearch.feature) == true else { return [] }
        return matches
    }

    private func askHub(_ words: String?) async {
        guard let words else { matches = []; matched = ""; return }
        guard let database = store.state?.db, store.state?.ui_features?.contains(MessageSearch.feature) == true else { return }
        let hub = store.hub
        do {
            try await Task.sleep(for: MessageSearch.wait)
            let found = try await HubClient().messageMatches(hub: hub, database: database, words: words)
            guard !Task.isCancelled, MessageSearch.asks(query) == words, store.hub == hub else { return }
            matches = found; matched = words
        } catch {
            // Cancelled by a newer key: what shows stays. The hub did not answer: nothing shows for it.
            guard !Task.isCancelled else { return }
            matches = []; matched = ""
        }
    }

    // MARK: rows

    private func label(_ words: String) -> some View {
        Text(words).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).padding(.horizontal, 22)
            .accessibilityAddTraits(.isHeader)
    }

    /// An agent: its glyph, its name and its role in muted (`AgentNameLine`), and the newest thing it did, as its row
    /// in the sidebar says it. A search by role finds the row, and the row shows the role that it found.
    private func agentRow(_ agent: FleetAgent, highlighted: Bool) -> some View {
        let entries = store.chatTimeline.entries(for: agent.name, limit: ChatList.rowReads)
        // The line of its sidebar row, in the same one order (`ChatList.line`): a request that waits for him in orange,
        // the check of a saved key's card, or its words.
        let line = ChatList.line(agent.name, entries: entries, whole: entries.count >= store.chatTimeline.count(for: agent.name),
                                 needs: store.state?.needs ?? [], tasks: store.openTasksByAgent[agent.name] ?? [],
                                 features: store.state?.ui_features)
        let request = line?.request, savedKey = line?.isSavedKey == true, preview = line?.words
        return SearchRow(highlighted: highlighted, height: 48) { open(.agent(agent)) } content: {
            // The `row` step, 22 pt, with its dot (D-8; fix round 2: a search avatar is 18–24, and this was 28).
            RowMark { AgentGlyph(name: agent.name, size: GlyphSize.row, ground: highlighted ? FleetStyle.bubble : FleetStyle.canvas) }
            VStack(alignment: .leading, spacing: 2) {
                AgentNameLine(agent: agent.name).font(FormMetrics.title)
                if let preview, savedKey {
                    KeyMarkLine(word: preview)
                } else if let preview {
                    Text(preview).font(FormMetrics.detail).foregroundStyle(request == nil ? FleetStyle.muted : Color.orange).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityLabel([agent.name.agentLabel, AgentNames.shared.role(agent.name), preview].compactMap { $0 }
            .joined(separator: ", "))
        .accessibilityIdentifier("search-agent-\(agent.name)")
    }

    /// A task: its state as a mark and its title. Its number still finds it (T-61, or 61), and the row does not show it
    /// (3 November 2026: "I dont want these codes"). A task in work has its mark in the green of work, as on
    /// the Tasks board (D-8: a state is never violet), still here, where the card is for finding and not for watching.
    /// **An ended task wears the board's result look** (fix round 3, item 21): its mark's colour is the one tint of every
    /// screen (`FleetTask.tint`), the green of a checked result and the red of the board's badges, where ⌘K drew a muted
    /// outline check and an orange "!".
    private func taskRow(_ task: FleetTask, highlighted: Bool) -> some View {
        // **One order for every task's mark** (`FleetTask.mark`, review B5): a limited task was green work here while
        // its thread said "Usage limit", and a result not accepted a muted circle where the board has a red badge.
        let mark = task.mark(in: store.state)
        return SearchRow(highlighted: highlighted, height: 40) { open(.task(task)) } content: {
            RowMark { Image(systemName: mark.symbol).font(IconMetrics.symbol(14)).foregroundStyle(task.tint(in: store.state).color) }
            Text(task.title).font(FormMetrics.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 12)
        }
        .help(task.title)
        .accessibilityLabel(task.title)
        .accessibilityIdentifier("search-task-\(task.id)")
    }

    /// A message that matches: the agent's glyph, its line with the typed words in medium weight, cut at its end, and
    /// its day at the right in muted text.
    private func messageRow(_ match: MessageMatch, highlighted: Bool) -> some View {
        SearchRow(highlighted: highlighted, height: 40) { open(.message(match)) } content: {
            RowMark { AgentGlyph(name: match.agent, size: GlyphSize.row, ground: highlighted ? FleetStyle.bubble : FleetStyle.canvas) }
            Text(Self.marked(match.snippet, words: matched)).font(FormMetrics.text).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 12)
            Text(Self.day(match.at)).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1).fixedSize()
        }
        .help(match.snippet)
        .accessibilityLabel("\(match.agent.agentLabel), \(Self.day(match.at)): \(match.snippet)")
        .accessibilityIdentifier("search-message-\(match.id)")
    }

    /// The line with the words that matched in medium weight.
    static func marked(_ line: String, words: String) -> AttributedString {
        var text = AttributedString(line)
        for range in MessageSearch.highlights(in: line, words: words) {
            guard let low = AttributedString.Index(range.lowerBound, within: text),
                  let high = AttributedString.Index(range.upperBound, within: text) else { continue }
            text[low..<high].font = FormMetrics.text.weight(.medium)
        }
        return text
    }

    /// The day of a match: the time today, the weekday in the last week ("Tue"), else the date ("2 Nov"), with the
    /// year when it is another year.
    static func day(_ timestamp: Double, now: Date = .now) -> String {
        let date = Date(timeIntervalSince1970: timestamp), calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days > 0 && days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private func open(_ found: Found) {
        switch found {
        case .agent(let agent): store.destination = .agent(agent.name)
        case .task(let task): openTask(task.id)
        case .message(let match):
            // His chat with the agent at that message; else the task that the record is part of; else the agent's chat.
            if let entry = match.chatEntry {
                store.chatFocus = ChatFocus(agent: match.agent, entry: entry, at: match.at)
                store.destination = .agent(match.agent)
            } else if let task = match.taskNumber, store.state?.task(id: task) != nil {
                openTask(task)
            } else {
                store.destination = .agent(match.agent)
            }
        }
        close()
    }

    /// **A task opens in the detail card once this card has gone** (`FleetMotion.cardOut`): two cards over the window
    /// would dim it twice for that moment, and the keyboard goes to the window under this card as it goes, then to the
    /// detail card's own window as that one comes.
    private func openTask(_ id: Int) {
        let store = store
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(FleetMotion.cardOut))
            store.show(.task(id))
        }
    }
}

/// **What the search card found, kept with the reading and the words that it was found for** (`SearchPalette`), in a
/// box that SwiftUI does not observe: ↑ and ↓ draw the card again, and each draw read the whole history of tasks,
/// sorted it and filtered every title, and ordered and filtered the agents.
private final class SearchFinds {
    struct AgentsKey: Equatable { let reading: Int, words: String, pinned: [String] }
    var agents: (key: AgentsKey, list: [FleetAgent])?
    /// Every task of the reading, the one that moved last first.
    var sorted: (reading: Int, list: [FleetTask])?
    var tasks: (reading: Int, words: String, list: [FleetTask])?
}

/// One row of the search card: the whole row is the button, with the sidebar's soft fill under the pointer and its
/// stronger one on the row that Return opens.
private struct SearchRow<Content: View>: View {
    let highlighted: Bool
    let height: CGFloat
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            // No spacing of its own: a row's mark stands in `RowMark`, which keeps its words 34 points after it.
            HStack(spacing: 0) { content }
                .padding(.horizontal, 14).frame(height: height)
                .background(RoundedRectangle(cornerRadius: FormMetrics.inner)
                    .fill(highlighted ? FleetStyle.bubble : hovered ? Color.white.opacity(0.04) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .padding(.horizontal, 8)
        .accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}
