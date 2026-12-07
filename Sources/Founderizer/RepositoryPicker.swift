import FleetCore
import SwiftUI

/// **The list that gives an agent its repositories** (owner feature `repo_picker`): the owner's yes of 9 November 2026 to
/// the list as shown, and of 11 November 2026 to its place ("Yes, under the heading"). The + on the GitHub heading of an
/// agent's Can use opens it under the heading, over the agent's own rows: every repository that the fleet's GitHub Apps
/// reach, by account (`GET /ui/github/repos`), with a search field; each account's name with how many of its
/// repositories the agent has or gets and a tick for all of them that the search shows; a tick at the right of each
/// repository, ticked and dimmed where the agent has it already; Read or Write for all of them; Cancel and Add N.
///
/// Add gives them in one change (`POST /ui/team/repos` with `agent` and `level`), so every other agent keeps its own.
/// **It sends only what the agent does not hold yet** in the reading it writes against: the hub sets each repository it
/// names to the level, so a repository that the agent got meanwhile, at Write, would come down to Read. The card and its
/// ticks stay until the hub has taken the write; a refusal, or a hub that did not answer, is one line in the card. The
/// new rows show in the agent's list.
///
/// The list was built for the agent's GitHub card in Founderizer 0.1.150, a card that no page had drawn since 18 October
/// 2026, so it never reached the screen. A hub without the feature keeps the + that lists what the fleet already holds
/// (`AccessGive`).
///
/// **Its steps are one value** (`RepositoryPickerState`): the list is closed, or open for one agent with its search,
/// its ticks, its level and its lines; and apart from that, one Add goes to the hub or none. Each opening has its own
/// number, and each Add its ticket with the opening that it began in, so a read or an Add of an earlier opening, another
/// agent or another hub says nothing in the list that is open now.
@MainActor @Observable
final class RepositoryPicking {
    private(set) var state = RepositoryPickerState()
    /// The read of the list that the last opening started, with the hub and generation that it reads. An opening on
    /// another hub or generation cancels it. Closing the list does not: the list that it reads is kept for this hub's
    /// next opening (GitHub takes seconds), and what it says of its own opening goes nowhere once that opening is over.
    @ObservationIgnored private var reading: (task: Task<Void, Never>, hub: URL, database: String?)?

    /// The agent whose Can use has the list open, or nil.
    var openFor: String? { state.open?.agent }
    var search: String {
        get { state.open?.search ?? "" }
        set { state.edit { $0.search = newValue } }
    }
    var picked: Set<String> {
        get { state.open?.picked ?? [] }
        set { state.edit { $0.picked = newValue } }
    }
    var level: RepositoryAccess {
        get { state.open?.level ?? .read }
        set { state.edit { $0.level = newValue } }
    }
    /// The agent whose repositories are on their way to the hub, or nil.
    var givingFor: String? { state.giving?.agent }
    /// The list could not be read and none is kept: why, in a few words.
    var unread: String? { state.open?.unread }
    /// What the hub said of the last Add while the list is open: its refusal, or that it did not answer.
    var said: String? { state.open?.said }

    /// The list, read when the + opens it: the store's (`FleetStore.reading`), so the one he saw last is there at once.
    static let listName = "github.repositories"
    /// **The list, read before it is needed** (`PagePrefetch`), on its own, since GitHub takes some seconds when the hub
    /// has not read it in the last minute (6 s on the owner's hub, 11 November 2026): the rows of Can use name each
    /// account as GitHub writes it from their first frame (`keepNames`), where they said "abccorp" for those
    /// seconds and then "AbcCorp", and the + opens on the list.
    static let prefetch = PagePrefetch(listName, feature: Integrations.pickerFeature, apart: true) { hub, database in
        try await IntegrationsClient().repositories(hub: hub, database: database)
    }
    /// A write that got no answer can still have arrived: the words of the request line for a write the hub did not
    /// confirm (`FleetView`). They hold here too, since the next Add sends only what the agent still does not hold.
    static let unanswered = String(l10n: "Your hub did not confirm it. Sending it again does not send it twice.")

    /// The hub has the list and the agent's own list to show its result in.
    static func offered(_ store: FleetStore) -> Bool {
        let features = store.state?.ui_features ?? []
        return features.contains(Integrations.pickerFeature) && features.contains(ResourceList.feature)
    }

    /// The repositories that an agent holds in a reading of Can use, at any level.
    static func held(_ reading: ResourceList?, agent: String) -> Set<String> {
        Set((reading?.resources ?? []).filter { $0.kind == "repo" && $0.holders.contains { $0.agent == agent } }.map(\.what))
    }

    func show(store: FleetStore, agent: String) {
        guard let opening = state.show(agent) else { return }
        if let reading, reading.hub != store.hub || reading.database != store.state?.db { reading.task.cancel() }
        reading = (Task { await read(store, opening: opening) }, store.hub, store.state?.db)
    }

    /// Closes the list, whatever goes on: another agent's page, another hub or generation (`AppsSettings`). An Add that
    /// goes on still ends, and says what the hub said under the agent's rows.
    func close() { state.close() }

    /// Cancel of the card: not while the card's own Add goes to the hub, whose ticks stay until the hub has taken it.
    func cancel() { if state.cancels { close() } }

    /// Every repository that the fleet's GitHub Apps reach, kept for this hub generation. A reading that could not read
    /// every App keeps the accounts that the one before it had (`RepositoryList.keeping`).
    private func read(_ store: FleetStore, opening: Int) async {
        guard let database = store.state?.db else { return }
        let hub = store.hub
        do {
            try await Self.keepList(store)
            guard !Task.isCancelled else { return }
            state.read(nil, opening: opening)
        } catch {
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database,
                  (store.reading(Self.listName) as RepositoryList?) == nil else { return }
            if case HubError.refusal(let refused) = error { state.read(refused.words, opening: opening) }
            else { state.read(String(l10n: "Founderizer cannot read GitHub now."), opening: opening) }
        }
    }

    /// One reading of the list into the store, shared with any other that is on its way (`FleetStore.read`).
    private static func keepList(_ store: FleetStore) async throws {
        guard let database = store.state?.db else { return }
        let hub = store.hub
        let list = try await store.read(listName) { try await IntegrationsClient().repositories(hub: hub, database: database) }
        guard store.hub == hub, store.state?.db == database else { return }
        store.keep(list.keeping(store.reading(listName)), as: listName)
    }

    /// **The accounts as GitHub writes them** ("AbcCorp", where team.json keeps "abccorp"), for the rows of
    /// Can use that hold an owner's repositories at one level (`AccessSettings`): the list, read once for this hub
    /// generation when none is kept. While it cannot be read, a row names the owner as team.json keeps it.
    static func keepNames(_ store: FleetStore) async {
        guard offered(store), (store.reading(listName) as RepositoryList?) == nil else { return }
        try? await keepList(store)
    }

    /// Gives the agent the ticked repositories that it does not hold yet, at the chosen level, in one write against the
    /// version of the team that its Can use read. When the team changed meanwhile (409), it reads it again and gives
    /// what the agent still does not hold, once more.
    func add(store: FleetStore, agent: String) async {
        guard state.giving == nil, state.open?.agent == agent, let database = store.state?.db,
              var reading: ResourceList = store.reading(AccessSettings.readingName) else { return }
        let hub = store.hub, client = store.installation, choice = level
        var repos = picked.subtracting(Self.held(reading, agent: agent)).sorted()
        guard !repos.isEmpty, let ticket = state.beginGive(agent: agent) else { return }
        defer { state.endGive(ticket) }
        // An older line under the agent's rows says nothing of this Add.
        store.keep(nil as String?, as: AccessSettings.saidName(agent, kind: "repo"))
        var words: String?
        for attempt in 1...2 {
            do {
                _ = try await IntegrationsClient().giveRepositories(hub: hub, database: database, client: client,
                                                                    sha256: reading.sha256, repos: repos, agent: agent,
                                                                    access: choice)
                words = nil
                break
            } catch let HubError.refusal(refused) where refused.status == 409 && attempt == 1 {
                guard let fresh = try? await AccessSettings.readResources(store, hub: hub, database: database)
                else { words = refused.words; break }
                reading = fresh
                repos = repos.filter { !Self.held(fresh, agent: agent).contains($0) }
                if repos.isEmpty { words = nil; break }
            } catch let HubError.refusal(refused) {
                words = refused.words
                break
            } catch is URLError {
                words = Self.unanswered
                break
            } catch {
                words = String(l10n: "The hub did not take this change. Try again.")
                break
            }
        }
        guard store.hub == hub, store.state?.db == database else { return }
        switch state.gave(ticket, refused: words) {
        case .closeList:
            store.keep(nil as String?, as: AccessSettings.saidName(agent, kind: "repo"))
            close()
        case .inList:
            break
        case .underRows:
            // The list was closed meanwhile, or is another opening's: the line under the agent's rows, as for every + of
            // Can use.
            store.keep(words, as: AccessSettings.saidName(agent, kind: "repo"))
        }
        let request = store.pageReadStart()
        if let fresh = try? await AccessSettings.readResources(store, hub: hub, database: database, from: request),
           store.hub == hub, store.state?.db == database {
            store.keep(fresh, as: AccessSettings.readingName, from: request)
        }
    }
}

/// **The steps of the list that gives an agent its repositories** (`RepositoryPicking`): closed, or open for one agent
/// with what its card holds; and one Add that goes to the hub, or none. The lines and the ticks of an opening are in
/// it and go with it, so no line of one agent's list stands in another's.
struct RepositoryPickerState: Equatable {
    /// The list, open for one agent.
    struct Open: Equatable {
        let agent: String
        /// The number of this opening: a read or an Add of an earlier one says nothing in it.
        let opening: Int
        var search = ""
        var picked: Set<String> = []
        var level: RepositoryAccess = .read
        /// The list could not be read and none is kept: why, in a few words.
        var unread: String?
        /// What the hub said of the last Add of this opening: its refusal, or that it did not answer.
        var said: String?
    }

    /// One Add on its way to the hub: the agent, and the opening of the list that it began in.
    struct Giving: Equatable {
        let agent: String
        let opening: Int
        let ticket: Int
    }

    /// Where the words of an Add that ended go.
    enum Outcome: Equatable {
        /// The hub took it, in the list that is still open: the list closes.
        case closeList
        /// The hub refused it, or did not answer, in the list that is still open: its line in the list.
        case inList
        /// The list is closed, or another opening's: the line under the agent's rows.
        case underRows
    }

    private(set) var open: Open?
    private(set) var giving: Giving?
    private var openings = 0
    private var tickets = 0

    /// Opens the list for `agent`, new, and answers the number of this opening; nil while that agent's Add goes on, whose
    /// + is its spinner.
    mutating func show(_ agent: String) -> Int? {
        guard giving?.agent != agent else { return nil }
        openings += 1
        open = Open(agent: agent, opening: openings)
        return openings
    }

    mutating func close() { open = nil }

    /// Cancel of the card closes it, unless the card's own Add goes on.
    var cancels: Bool { !(open != nil && giving?.opening == open?.opening) }

    /// One change of the open card: its search, its ticks or its level. Nothing while the list is closed, and not the
    /// ticks or the level while its Add goes on.
    mutating func edit(_ change: (inout Open) -> Void) {
        guard var current = open else { return }
        let before = current
        change(&current)
        if giving?.opening == current.opening, current.picked != before.picked || current.level != before.level { return }
        open = current
    }

    /// The read of the list of `opening` ended: nil when it was read, else why not. Another opening's says nothing.
    mutating func read(_ unread: String?, opening: Int) {
        guard open?.opening == opening else { return }
        open?.unread = unread
    }

    /// An Add begins, for the agent whose list is open: its ticket, or nil while another goes on.
    mutating func beginGive(agent: String) -> Int? {
        guard giving == nil, let open, open.agent == agent else { return nil }
        tickets += 1
        giving = Giving(agent: agent, opening: open.opening, ticket: tickets)
        self.open?.said = nil
        return tickets
    }

    /// The Add of `ticket` ended (`refused`: the words of a refusal, or nil when the hub took it): where its words go.
    mutating func gave(_ ticket: Int, refused: String?) -> Outcome {
        guard let giving, giving.ticket == ticket, open?.opening == giving.opening else { return .underRows }
        if refused == nil { return .closeList }
        open?.said = refused
        return .inList
    }

    /// The Add of `ticket` is over, and no other one.
    mutating func endGive(_ ticket: Int) { if giving?.ticket == ticket { giving = nil } }
}

/// The + on the GitHub heading of an agent's Can use, with the list: it opens the list, and waits while the list's Add
/// goes to the hub. It is there once the agent's list is read and while the hub answers; what is left to give is the
/// list's to say, since what the GitHub Apps reach is read only when it opens.
struct RepositoryPickerPlus: View {
    @Bindable var store: FleetStore
    let agent: String
    let model: RepositoryPicking

    var body: some View {
        let reading: ResourceList? = store.reading(AccessSettings.readingName)
        if model.givingFor == agent {
            ProgressView().controlSize(.small).frame(width: IconMetrics.side, height: IconMetrics.side)
                .padding(.trailing, FormMetrics.rowInset)
        } else if reading != nil, store.isFresh {
            IconButton(symbol: "plus", words: String(l10n: "Give \(agent.agentLabel) repositories")) { model.show(store: store, agent: agent) }
                .disabled(model.openFor == agent)
                // In the column of the rows' −, which stand the rows' inset in from the card's edge.
                .padding(.trailing, FormMetrics.rowInset)
                .accessibilityIdentifier("access-give-repo")
        }
    }
}

/// **The search row of a list of repositories**: each word in a repository's name without its owner
/// (`RepositoryList.Account.shown(by:)`). The list of Can use's + and the page of what a person may use of an agent
/// (`PersonAccessPage`) draw it.
struct RepositorySearch: View {
    @Binding var text: String
    var identifier = "agent-github-search"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(IconMetrics.symbol(14)).foregroundStyle(FleetStyle.muted).frame(width: 22)
                .padding(.trailing, 4).accessibilityHidden(true)
            TextField(text: $text, prompt: Text(verbatim: "")) { Text("Search") }
                .fieldPlaceholder(String(l10n: "Search"), shows: text.isEmpty).fleetField()
                .accessibilityIdentifier(identifier)
        }.padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 10)
    }
}

/// The list itself, a card under the GitHub heading (`RepositoryPicking`).
struct RepositoryPickerCard: View {
    @Bindable var store: FleetStore
    let agent: String
    @Bindable var model: RepositoryPicking

    /// The tallest the repositories stand before they scroll inside the card.
    private static let most: CGFloat = 360

    /// One account with the repositories of it that the search shows.
    private struct Shown: Identifiable {
        let account: RepositoryList.Account
        let repos: [String]
        var id: String { account.account }
    }

    private var list: RepositoryList? { store.reading(RepositoryPicking.listName) }

    var body: some View {
        let held = RepositoryPicking.held(store.reading(AccessSettings.readingName), agent: agent)
        let giving = model.picked.subtracting(held).count
        FormSection {
            RepositorySearch(text: $model.search)
            if let list {
                let accounts = list.accounts.map { Shown(account: $0, repos: $0.shown(by: model.search)) }.filter { !$0.repos.isEmpty }
                if accounts.isEmpty {
                    // As Knowledge says it of its filter.
                    FormEmpty("No repository matches the search.", symbol: "magnifyingglass")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(accounts) { shown in
                                if shown.id != accounts.first?.id { Rule().padding(.horizontal, FormMetrics.rowInset) }
                                accountRow(shown.account, shown: shown.repos, held: held)
                                Rule().padding(.horizontal, FormMetrics.rowInset)
                                ForEach(shown.repos, id: \.self) { repositoryRow($0, held: held.contains($0)) }
                            }
                        }
                        // The ticks wait while their write is on its way: the card closes when the hub has taken it.
                        .disabled(model.givingFor == agent)
                    }.frame(maxHeight: Self.most)
                }
                if let problem = list.problem { line(problem) }
            } else if let unread = model.unread {
                line(unread)
            } else {
                LoadingLine(String(l10n: "Reading GitHub…")).padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 10)
            }
            if let said = model.said { line(said).accessibilityIdentifier("agent-github-said") }
            HStack(spacing: 8) {
                FleetSegmented("Access of \(agent.agentLabel) to the repositories it gets", selection: $model.level,
                               options: [FleetOption(RepositoryAccess.read, "Read"), FleetOption(RepositoryAccess.write, "Write")])
                    .disabled(model.givingFor == agent)
                Spacer(minLength: 8)
                // Not while its Add goes: the card and its ticks stay until the hub has taken it.
                Button("Cancel") { model.cancel() }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(model.givingFor == agent)
                    .accessibilityIdentifier("agent-github-cancel")
                Button(giving == 0 ? "Add" : "Add \(giving)") { Task { await model.add(store: store, agent: agent) } }
                    .buttonStyle(FleetPrimaryButtonStyle())
                    .disabled(giving == 0 || !store.writesNow || model.givingFor != nil)
                    .accessibilityIdentifier("agent-github-add-picked")
            }.padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 10)
        }
    }

    /// One orange line of the card: what could not be read, or what the hub said of the last Add.
    private func line(_ words: String) -> some View {
        Text(words).font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 10)
    }

    /// One account: its name as GitHub writes it, how many of its repositories the agent has or gets, and a tick for
    /// all of them that the search shows; ticked and dimmed, as their rows, when the agent has every one of them.
    private func accountRow(_ account: RepositoryList.Account, shown: [String], held: Set<String>) -> some View {
        let free = shown.filter { !held.contains($0) }
        return FormRow(account.account) {
            HStack(spacing: 10) {
                Text("\(account.chosen(held: held, picked: model.picked)) of \(account.repos.count)")
                    .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).monospacedDigit()
                Toggle("", isOn: Binding(get: { free.allSatisfy(model.picked.contains) },
                                         set: { on in if on { model.picked.formUnion(free) } else { model.picked.subtract(free) } }))
                    .labelsHidden().toggleStyle(FleetCheckboxStyle()).disabled(free.isEmpty)
                    .accessibilityLabel("Every repository of \(account.account)")
            }
        }.accessibilityIdentifier("agent-github-account-\(account.account)")
    }

    /// One repository: its name without its owner, and its tick, ticked and dimmed where the agent has it already.
    private func repositoryRow(_ repo: String, held: Bool) -> some View {
        HStack(spacing: 8) {
            Text(Integrations.name(repo)).font(FormMetrics.text).foregroundStyle(FleetStyle.text).lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 16)
            Toggle("", isOn: Binding(get: { held || model.picked.contains(repo) },
                                     set: { on in if on { model.picked.insert(repo) } else { model.picked.remove(repo) } }))
                .labelsHidden().toggleStyle(FleetCheckboxStyle()).disabled(held)
                .accessibilityLabel(repo)
        }
        .padding(.horizontal, FormMetrics.rowInset).frame(minHeight: FormMetrics.row)
        .opacity(held ? 0.55 : 1)
        .accessibilityIdentifier("agent-github-pick-\(repo)")
    }
}
