import FleetCore
import SwiftUI

/// **A page's own reads that fail in a row, in one value**: none, or the words of the newest failure with the moment
/// that the first of them failed, from which one break of them says nothing (`FleetStore.pageReadingIsOld`). They were
/// two values on each page that reads for itself, the words and the moment, and one could stand without the other.
enum FailingReads: Equatable {
    case none
    case since(ContinuousClock.Instant, words: String)

    /// One more read failed with `words`: a read that fails after another one keeps the moment of the first.
    mutating func failed(_ words: String, at now: ContinuousClock.Instant = .now) {
        self = .since(since ?? now, words: words)
    }

    /// A read answered, or a new visit of the page begins.
    mutating func answered() { self = .none }

    var since: ContinuousClock.Instant? { if case .since(let since, _) = self { since } else { nil } }
    var words: String? { if case .since(_, let words) = self { words } else { nil } }

    /// The words of the reads that failed, once they have failed one whole break; nil before that.
    @MainActor func said(_ store: FleetStore) -> String? {
        words.flatMap { store.pageReadingIsOld(failedSince: since) ? $0 : nil }
    }
}

/// **What the place of a conversation's record shows, in its one order**, for a person's conversation
/// (`ConversationPage`) and for two agents' (`AgentConversationPage`): the record as a chat once it is read and holds
/// something; before the first read the loading line, or, once the reads have failed one whole break or the hub does
/// not answer, the row that says so; and the empty card for a record that is read and holds nothing.
enum ConversationShows: Equatable {
    case chat
    case loading
    /// The record was never read and cannot be now: the failed row, with the words of the reads that failed.
    case unavailable(String?)
    case empty

    static func of(read: Bool, items: Bool, said: String?, hubAnswers: Bool) -> ConversationShows {
        if read, items { return .chat }
        if !read { return said == nil && hubAnswers ? .loading : .unavailable(said) }
        return .empty
    }
}

/// **The Pause or the Let it run of one conversation on its way, in one value** (`ConversationPage`): nothing, the
/// write that runs, or the hub's words for the one that did not go. Each write has a number: an answer that comes after
/// the page went to another conversation, hub or fleet is that write's own, and changes nothing here.
enum PauseWrite: Equatable {
    case idle
    case sending(Int)
    case refused(String)

    var busy: Bool { if case .sending = self { true } else { false } }
    var problem: String? { if case .refused(let words) = self { words } else { nil } }

    /// A press: the number of the write that begins, or nil while one runs.
    mutating func begin(_ number: Int) -> Bool {
        guard !busy else { return false }
        self = .sending(number)
        return true
    }

    /// The write `number` ended, with the hub's words where it did not go. False when it is not this page's write any
    /// more: nothing of its answer is kept then.
    mutating func ended(_ number: Int, refused words: String? = nil) -> Bool {
        guard self == .sending(number) else { return false }
        self = words.map(PauseWrite.refused) ?? .idle
        return true
    }
}

/// One conversation (UI-API.md 1.17): the whole record, oldest first — what the person wrote, what the agent
/// answered and how it was delivered, what the agent asked the owner, and what the owner answered. The owner only
/// reads here; the four tools of the locked window are the agent's, and this page sends no message.
///
/// Pause keeps every message that arrives and lets no agent answer it; the open window stops at its next tool call.
/// The page reads the new items every 3 seconds while it shows, and a person's text is always plain text.
///
/// **It is a chat** (the owner's yes of 6 November 2026, with the chats between two agents): the person at the left and
/// the agent at the right, each in a bubble (`ReadChat`); under a reply how the chat app delivered it, and under a
/// person's message that the agent has not read it yet. What the agent asked the owner and what he answered stand in
/// the middle, in the look of the chat's time stamps, because the person never sees them.
struct ConversationPage: View {
    @Bindable var store: FleetStore
    let id: Int
    let backTitle: String
    let back: () -> Void

    /// The readings are the store's (`FleetStore.reading`), by the conversation's number wherever it opens: the record
    /// he read last shows in the first frame when he comes back, and the read that starts then adds only what is new.
    private var head: Conversation? {
        get { store.reading(Self.headName(id)) } nonmutating set { store.keep(newValue, as: Self.headName(id)) }
    }
    private var items: [ConversationItem] {
        get { store.reading("conversation.items.\(id)") ?? [] } nonmutating set { store.keep(newValue, as: "conversation.items.\(id)") }
    }
    private var readAt: Date? {
        get { store.reading("conversation.read_at.\(id)") } nonmutating set { store.keep(newValue, as: "conversation.read_at.\(id)") }
    }
    /// The reads of this visit that failed in a row (`FailingReads`): one break of them says nothing.
    @State private var reads = FailingReads.none
    /// The words of the reads that failed, once they have failed one whole break.
    private var saidError: String? { reads.said(store) }
    /// His Pause or Let it run on its way, or the words of the one that did not go (`PauseWrite`).
    @State private var write = PauseWrite.idle
    /// The writes that this page began, so that each one has a number of its own.
    @State private var writes = 0
    private let client = PeopleClient()

    private var now: Double { store.state?.time ?? Date().timeIntervalSince1970 }
    private var canWrite: Bool { store.writesNow && store.state?.db != nil && !write.busy }
    /// What the record's place shows (`ConversationShows`).
    private var shows: ConversationShows {
        .of(read: readAt != nil, items: !items.isEmpty, said: saidError, hubAnswers: store.connectionError == nil)
    }
    /// The head of one conversation, which the Conversations list keeps too when a row opens it.
    static func headName(_ id: Int) -> String { "conversation.head.\(id)" }

    var body: some View {
        ReadChatPage(title: head?.person?.name ?? String(l10n: "Conversation"), back: FleetBack(backTitle, action: back)) {
            if let head {
                Button(head.isPaused ? "Let it run" : "Pause") { Task { await pause(!head.isPaused) } }
                    .buttonStyle(FleetOutlineButtonStyle()).disabled(!canWrite)
                    .help(head.isPaused
                          ? "The agent answers again, and reads what came in while it was paused."
                          : "Every message is kept, and no agent answers it.")
                    .accessibilityIdentifier("conversation-pause")
            }
        } chat: {
            if shows == .chat {
                ReadChat(entries: entries, footer: AnyView(status.padding(.top, 12)), store: store)
            } else {
                // The first visit, a read that failed, or a conversation with nothing in it yet: a page's blocks under
                // its name.
                VStack(alignment: .leading, spacing: FleetSpace.block) {
                    switch shows {
                    case .loading:
                        // The first visit: nothing of the record until it is read, then all of it in one frame. While
                        // the hub does not answer nothing is read, and the failed row stands in its place.
                        LoadingLine(String(l10n: "Reading the conversation…"))
                    case .unavailable(let said):
                        // Not while the window's notice says the outage (`FleetStore.hubNoticeShows`; fix round 3,
                        // item 33).
                        if !store.hubNoticeShows {
                            FormSection {
                                FormRow("The conversation is unavailable", symbol: "exclamationmark.circle", warning: said)
                                    .accessibilityIdentifier("conversation-failed")
                            }
                        }
                    case .chat, .empty:
                        FormSection { FormEmpty("No messages yet", symbol: "bubble.left") }
                    }
                    status
                }
                .frame(maxWidth: FormMetrics.formWidth, alignment: .leading)
                .padding(.top, FleetSpace.block)
                .fleetColumn()
            }
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(id)") {
            // A new visit: the reads of the one before say nothing to it, and a write of it that still runs is not
            // this visit's (`PauseWrite.ended`).
            reads.answered(); write = .idle
            let start = ContinuousClock.now
            while !Task.isCancelled {
                await read(since: start)
                do { try await store.nap(3) } catch { return }
            }
        }
    }

    /// The record as a chat: what the person wrote at the left, the agent's replies at the right, and what the agent
    /// asked the owner and his answers in the middle.
    private var entries: [ReadChatEntry] {
        let agent = head?.agent ?? "", person = head?.person?.name
        return items.map { item -> ReadChatEntry in
            switch item.who {
            case "person":
                .message(ReadChatMessage(id: item.id, ours: false, who: .person(item.said(person: person, agent: agent)),
                                         text: item.text, markdown: false, created: item.created,
                                         under: personUnder(item), files: !(item.attachments ?? []).isEmpty))
            case "agent":
                .message(ReadChatMessage(id: item.id, ours: true, who: .agent(agent), text: item.text, markdown: false,
                                         created: item.created, under: agentUnder(item)))
            default:
                .note(ReadChatNote(id: item.id, created: item.created, symbol: Self.symbol(item),
                                   who: item.said(person: person, agent: agent), state: item.actionState, text: item.text))
            }
        }
    }

    /// Under a person's words: the files that came with them (CHAT-APPS.md 8.1; the owner's "Yes, show them" of 20
    /// November 2026), drawn at the left as the agent's files are drawn at the right, and that the agent has not read
    /// the message yet.
    private func personUnder(_ item: ConversationItem) -> AnyView? {
        let files = item.attachments ?? [], unread = item.read_at == nil
        guard !files.isEmpty || unread else { return nil }
        return AnyView(VStack(alignment: .leading, spacing: 8) {
            // 12 points under the words (the row's own gap is 4), as under a chat's messages
            if !files.isEmpty {
                MessageFilesView(store: store, files: files, alignment: .leading, keeps: false).padding(.top, item.text.isEmpty ? 0 : 8)
            }
            if unread { Text("Not read yet").font(ChatStyle.detail).foregroundStyle(FleetStyle.muted) }
        })
    }

    /// Under the agent's words: the files that it sent with them (CHAT-APPS.md 20; the owner's "Yes, build it" of 15
    /// November 2026), drawn as his own files are drawn, and how the words were delivered.
    private func agentUnder(_ item: ConversationItem) -> AnyView? {
        let files = item.attachments ?? []
        guard !files.isEmpty || item.delivery != nil else { return nil }
        return AnyView(VStack(alignment: .trailing, spacing: 8) {
            if !files.isEmpty {
                MessageFilesView(store: store, files: files, alignment: .trailing, keeps: false).padding(.top, item.text.isEmpty ? 0 : 8)
            }
            if let delivery = item.delivery {
                ConversationDeliveryLine(store: store, delivery: delivery, app: head?.app)
            }
        })
    }

    /// The mark of a line in the middle: his own answer, or what the agent asked him for.
    private static func symbol(_ item: ConversationItem) -> String {
        switch item.who {
        case "owner": "person.crop.circle.fill"
        case "action": item.need?.kind == "work" ? "tray.and.arrow.up" : "questionmark.bubble"
        default: "circle"
        }
    }

    @ViewBuilder private var status: some View {
        if let problem = write.problem {
            Text(problem).font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("conversation-problem")
        } else if let saidError, readAt != nil, !store.hubNoticeShows {
            // Not while the window's notice says the outage (`FleetStore.hubNoticeShows`). **One break of the hub says
            // nothing** (17 November 2026): it stood from the first read that a restart of the hub refused.
            Text("Last reading \(readAt!.formatted(date: .omitted, time: .shortened)). \(saidError) Founderizer reads again.")
                .font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("conversation-stale")
        }
    }

    // MARK: the hub

    /// The pages after the newest item this page has: at most 25 pages of 200 in one reading. The head comes with the
    /// items, so a first reading draws its title and its record in one frame.
    private func read(since start: ContinuousClock.Instant? = nil) async {
        guard let db = store.state?.db else { return }
        let hub = store.hub, first = readAt == nil
        var fresh = items, record: Conversation?, pages = 0
        do {
            while !Task.isCancelled, pages < 25 {
                let page = try await client.conversation(hub: hub, database: db, id: id,
                                                         after: fresh.compactMap(\.number).max() ?? 0)
                guard store.hub == hub, store.state?.db == db else { return }
                record = page.head
                fresh += page.items.filter { item in !fresh.contains { $0.id == item.id } }
                pages += 1
                if page.items.count < 200 { break }
            }
            if first, let start { await store.settle(since: start) }
            guard store.hub == hub, store.state?.db == db else { return }
            if let record { head = record }
            items = fresh; readAt = Date()
            // The words of this visit's reads are the visit's own: a read that the page's next visit ended says
            // nothing to that visit (the record itself is kept under its own number, whoever shows it).
            if !Task.isCancelled { reads.answered() }
        } catch {
            // A read that the visit's end stopped did not fail.
            guard !Task.isCancelled else { return }
            if first, let start { await store.settle(since: start) }
            guard !Task.isCancelled, store.hub == hub, store.state?.db == db else { return }
            if let record { head = record }
            reads.failed(People.reason(error))
        }
    }

    /// His Pause or Let it run: one at a time (`PauseWrite`). **Its answer is kept only while the page still shows
    /// that conversation on that hub and fleet**: the store keeps a conversation's head by its number in the fleet
    /// that it reads now, so the answer of a write that outlived its page would stand under another fleet's
    /// conversation of the same number.
    private func pause(_ pause: Bool) async {
        guard canWrite, let db = store.state?.db else { return }
        let hub = store.hub, shown = id
        writes += 1
        let number = writes
        guard write.begin(number) else { return }
        var refusal: String?, receipt: Conversation?
        do {
            receipt = try await client.conversation(hub: hub, database: db, client: store.installation,
                                                    id: shown, pause: pause).conversation
        } catch { refusal = People.reason(error) }
        guard store.hub == hub, store.state?.db == db, id == shown, write.ended(number, refused: refusal) else { return }
        if let receipt { head = receipt }
        await read()
    }
}

/// **One agent's conversation with another agent, as a chat** (the owner, 6 November 2026: "it needs to look like a
/// chat", and his yes to its mockup the same day): every message between the two, the agent of the page at the right and
/// the other at the left, newest at the bottom (`ReadChat`). Under the other agent's page the sides change. He reads it:
/// the two agents write it, so it has no composer and no Pause. It reads what came since every 3 seconds while it shows,
/// into the reading that the agent's Conversations keep (`AgentMessagesReading`).
struct AgentConversationPage: View {
    @Bindable var store: FleetStore
    let agent: String
    let other: String
    let back: () -> Void
    /// The reads of this visit that failed in a row (`FailingReads`): "Reading the conversation…" stays until they
    /// have failed one whole break (`FleetStore.pageReadingIsOld`; 17 November 2026).
    @State private var reads = FailingReads.none
    private var saidFailure: String? { reads.said(store) }

    private var kept: [AgentMessage]? { store.reading(AgentMessagesReading.name(agent)) }
    private var messages: [AgentMessage] {
        AgentConversation.of(agent, messages: kept ?? []).first { $0.other == other }?.messages ?? []
    }

    var body: some View {
        ReadChatPage(title: People.agentWord(other), back: FleetBack("People", action: back)) {
            EmptyView()
        } chat: {
            let shows = ConversationShows.of(read: kept != nil, items: !messages.isEmpty, said: saidFailure,
                                             hubAnswers: store.connectionError == nil)
            if shows == .chat {
                ReadChat(entries: messages.map { message in
                    .message(ReadChatMessage(id: message.label, ours: message.sender == agent, who: .agent(message.sender),
                                             text: message.text, markdown: true, created: message.created))
                }, store: store)
            } else {
                VStack(alignment: .leading, spacing: FleetSpace.block) {
                    switch shows {
                    case .loading:
                        LoadingLine(String(l10n: "Reading the conversation…"))
                    case .unavailable(let said):
                        if !store.hubNoticeShows {
                            FormSection {
                                FormRow("The conversation is unavailable", symbol: "exclamationmark.circle", warning: said)
                                    .accessibilityIdentifier("conversation-failed")
                            }
                        }
                    case .chat, .empty:
                        FormSection { FormEmpty("No messages yet", symbol: "bubble.left") }
                    }
                }
                .frame(maxWidth: FormMetrics.formWidth, alignment: .leading)
                .padding(.top, FleetSpace.block)
                .fleetColumn()
            }
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(agent)") {
            reads.answered()
            while !Task.isCancelled {
                let outcome = await AgentMessagesReading.read(store, agent: agent)
                // A read that the visit's end stopped did not fail.
                guard !Task.isCancelled else { return }
                switch outcome {
                case .read: reads.answered()
                case .failed(let reason): reads.failed(reason)
                case .notAsked: break
                }
                do { try await store.nap(3) } catch { return }
            }
        }
    }
}
