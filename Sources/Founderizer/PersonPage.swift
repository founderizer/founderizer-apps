import FleetCore
import SwiftUI

/// One person (UI-API.md 1.17): what the agent is told about them, who they may write to, where they write from, and
/// the conversations they have had. **Where they write from has no Add** (the owner's answer of 26 November 2026 to
/// question 3 of `channels-2026-11-26`: "A typed number is only a claim"): a sender's ID comes from Wrote and was not
/// answered, with Add, and a person of the org links their own chat app. Each control saves itself, as in an agent's Settings: a dropdown and a checkbox
/// at once, a field when it loses focus or on Return.
///
/// Remove takes everything of theirs with it — their conversations and every message — so it asks once in its own
/// row, and the line says what goes.
struct PersonPage: View {
    @Bindable var store: FleetStore
    let id: Int
    let snapshot: PeopleSnapshot?
    let back: () -> Void
    let changed: () async -> Void
    let removed: () -> Void
    let open: (Int) -> Void
    /// Opens the page of what this person may use of one agent ("<agent> for <person>", `PersonAccessPage`).
    var openAccess: (String) -> Void = { _ in }

    @State private var name = ""
    @State private var note = ""
    @State private var daily = ""
    @State private var saving = SaveMarks()
    /// **Remove person's one state**: its button, its confirmation, or the removal on its way (one press removes once).
    enum Removal: Equatable { case idle, confirming, removing }
    @State private var removal = Removal.idle
    @State private var problem: String?
    /// **The hub and the generation of the person on this page**, from the moment that it opened: a write goes there
    /// only while the app still reads them, and an answer after a move to another hub changes nothing here.
    @State private var home: PageHub?
    /// **The writes of this page, one after the other** (`enqueue`): each builds its change from the person as the hub
    /// has them after the write before it, so two fields saved at once never write over each other from one old reading.
    @State private var writes: Task<Void, Never>?
    @FocusState private var focus: String?
    private let client = PeopleClient()

    private var person: PeopleSnapshot.Person? { snapshot?.person(id) }
    /// The person as the store holds them now: a write that waited for the one before it reads them here, not from the
    /// snapshot that this view was made with.
    private var latest: PeopleSnapshot.Person? {
        (store.reading(PeoplePage.peopleName) as PeopleReading<PeopleSnapshot>?)?.value?.person(id) ?? person
    }
    private var roles: [PeopleSnapshot.Role] { snapshot?.roleList ?? [] }
    private var now: Double { store.state?.time ?? Date().timeIntervalSince1970 }
    private var canWrite: Bool { store.writesNow && store.state?.db != nil }
    /// The agents a person may reach: every configured agent but the fleet's manager, which the hub refuses.
    private var agents: [FleetAgent] { (store.state?.agents ?? []).filter { $0.role != "manager" } }

    var body: some View {
        FleetPage(person?.name ?? String(l10n: "Person"), back: FleetBack("People", action: back)) {
            Group {
                if let person {
                    card(person)
                    let access = accessOf(person)
                    PersonAgentsCard(agents: agents, says: says(person),
                                     chosen: Binding(get: { person.agentNames }, set: { names in
                                         Task { await save("agents") { $0.agents = names } }
                                     }), saving: saving["agents"], disabled: !canWrite,
                                     access: access,
                                     accessSaving: saving.states.reduce(into: [:]) { mine, entry in
                                         if entry.key.hasPrefix("access.") { mine[String(entry.key.dropFirst(7))] = entry.value }
                                     },
                                     chooseAccess: { agent, all in
                                         if !all { openAccess(agent) }
                                         else if access[agent]?.isAll == false { Task { await setAll(agent) } }
                                     },
                                     retryAccess: { agent in Task { await setAll(agent) } })
                    handles(person)
                    conversations(person)
                    remove(person)
                } else {
                    FormSection { FormRow("This person is not there any more", symbol: "person.slash") }
                }
                if let problem {
                    Text(problem).font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("person-problem")
                }
            }
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        // Another person, hub or generation: the marks, the confirmation and the line of the one before go.
        .task(id: "\(id) \(store.hub) \(store.state?.db ?? "")") {
            saving.reset(); removal = .idle; problem = nil
            home = PageHub(store)
            fill()
        }
        .onChange(of: person?.name) { if rests("name") { fill("name") } }
        .onChange(of: person?.note) { if rests("note") { fill("note") } }
        .onChange(of: person?.daily_set) { if rests("daily") { fill("daily") } }
    }

    /// What this person may use of each agent of their list, where the hub gives it (feature `person_scope`): the select
    /// of the agent's row.
    private func accessOf(_ person: PeopleSnapshot.Person) -> [String: PersonScope] {
        guard store.state?.ui_features?.contains(PersonScope.feature) == true else { return [:] }
        return Dictionary(person.agents.compactMap { agent in agent.scope.map { (agent.agent, $0) } }) { first, _ in first }
    }

    /// The hub's own line for an agent of this person's list that cannot hold a conversation now.
    private func says(_ person: PeopleSnapshot.Person) -> [String: String] {
        Dictionary(uniqueKeysWithValues: person.unreachable.compactMap { agent in
            agent.says.map { (agent.agent, $0) }
        })
    }

    // MARK: who they are

    private func card(_ person: PeopleSnapshot.Person) -> some View {
        FormSection {
            FormRow("Name") {
                HStack(spacing: 8) {
                    SaveMark(state: saving["name"], retry: { Task { await saveName() } })
                    TextField(text: $name, prompt: Text(verbatim: "")) { Text("Name") }
                        .fieldPlaceholder(String(l10n: "Name"), shows: name.isEmpty).fleetField(focus: $focus, equals: "name").frame(width: 190)
                        .disabled(!canWrite)
                        .onSubmit { Task { await saveName() } }
                        .onChange(of: focus) { old, _ in if old == "name" { Task { await saveName() } } }
                        .accessibilityIdentifier("person-name")
                }
            }
            RoleRow(roles: roles, role: Binding(get: { person.role }, set: { role in
                Task { await save("role") { $0.role = role } }
            }), saving: saving["role"], disabled: !canWrite)
            // No symbol on Role, Messages a day and Blocked (the owner, 30 October 2026: "Remove the 3 icons"; margins
            // row 14): the card's titles begin at one edge, 16 points in, with Name and the note's.
            // **With no number to count against, no "of 0"** (the person access plan, section 8): no limit shows, where
            // "0 today of 0" stood for a role with no limit.
            FormRow("Messages a day", detail: person.todayWords) {
                HStack(spacing: 8) {
                    SaveMark(state: saving["daily"], retry: { Task { await saveDaily() } })
                    let usual = (roles.first { $0.role == person.role }?.daily ?? person.dailyLimit).map(String.init) ?? ""
                    TextField(text: $daily, prompt: Text(verbatim: "")) { Text(usual) }
                        .fieldPlaceholder(usual, shows: daily.isEmpty)
                        .fleetField(focus: $focus, equals: "daily").frame(width: 64)
                        .disabled(!canWrite)
                        .onSubmit { Task { await saveDaily() } }
                        .onChange(of: focus) { old, _ in if old == "daily" { Task { await saveDaily() } } }
                        .accessibilityIdentifier("person-daily")
                }
            }
            FormBlock("Note for the agent", detail: String(l10n: "No secrets: they can get this out of the agent.")) {
                // The one field look of a box of several lines (`fleetTextBox`; fix round 3, item 56).
                TextEditor(text: $note).font(FleetStyle.body).fleetTextBox(focus: $focus, equals: "note").frame(height: 72)
                    .disabled(!canWrite)
                    .onChange(of: focus) { old, _ in if old == "note" { Task { await saveNote() } } }
                    .accessibilityIdentifier("person-note")
            } accessory: {
                SaveMark(state: saving["note"], retry: { Task { await saveNote() } })
            }
            FormRow("Blocked", detail: person.isBlocked ? String(l10n: "Their messages are dropped.") : nil) {
                HStack(spacing: 8) {
                    SaveMark(state: saving["blocked"], retry: { Task { await block(!person.isBlocked) } })
                    Toggle("", isOn: Binding(get: { person.isBlocked }, set: { value in Task { await block(value) } }))
                        .labelsHidden().toggleStyle(FleetCheckboxStyle()).disabled(!canWrite)
                        .accessibilityIdentifier("person-blocked")
                }
            }
        }
    }

    // MARK: where they write from

    private func handles(_ person: PeopleSnapshot.Person) -> some View {
        FormSection("Writes from") {
            ForEach(person.handles) { handle in
                FormRow(handle.shown, detail: handle.name == nil ? nil : handle.handle) {
                    HStack(spacing: 8) {
                        BrandMark(app: handle.app, size: 13).foregroundStyle(FleetStyle.muted)
                        IconButton(symbol: "trash", words: String(l10n: "Remove this handle")) {
                            Task { await removeHandle(.exact(app: handle.app, handle: handle.handle)) }
                        }.disabled(!canWrite)
                            .accessibilityIdentifier("person-handle-remove-\(handle.id)")
                    }
                }
            }
            if person.handles.isEmpty {
                FormRow("No handle yet", symbol: "bubble.left",
                        warning: String(l10n: "Without one they cannot reach \(People.agentWords(person.agentNames))."))
            }
        }
    }

    // MARK: their conversations

    @ViewBuilder private func conversations(_ person: PeopleSnapshot.Person) -> some View {
        if !person.conversations.isEmpty {
            FormSection("Conversations") {
                ForEach(person.conversations) { conversation in
                    Button { open(conversation.id) } label: {
                        HStack(spacing: 0) {
                            RowMark { AgentGlyph(name: conversation.agent, size: GlyphSize.row) }
                            VStack(alignment: .leading, spacing: 3) {
                                Text(People.agentWord(conversation.agent)).font(FormMetrics.title).foregroundStyle(FleetStyle.text)
                                Text(conversation.state == "paused" ? String(l10n: "Paused") : conversation.last.map {
                                    String(l10n: "Last message \(activityAge($0, now: now).lowercased())")
                                } ?? String(l10n: "No message yet"))
                                    .font(FormMetrics.detail)
                                    .foregroundStyle(conversation.state == "paused" ? .orange : FleetStyle.muted)
                            }
                            Spacer(minLength: 12)
                            Image(systemName: "chevron.right").font(IconMetrics.symbol(11, weight: .semibold))
                                .foregroundStyle(FleetStyle.muted)
                        }
                        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 11).frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(FleetRowButtonStyle()).accessibilityIdentifier("person-conversation-\(conversation.id)")
                }
            }
        }
    }

    // MARK: remove

    @ViewBuilder private func remove(_ person: PeopleSnapshot.Person) -> some View {
        if removal != .idle {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").font(IconMetrics.symbol(13)).foregroundStyle(.orange)
                Text(person.conversations.isEmpty
                     ? "Everything of theirs goes. There is no undo."
                     : "Their \(person.conversations.count) conversations and every message go. There is no undo.")
                    .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Cancel") { if removal == .confirming { removal = .idle } }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(removal == .removing)
                Button("Remove person") { removePerson(person) }.buttonStyle(FleetDangerButtonStyle())
                    .disabled(!canWrite || removal == .removing).accessibilityIdentifier("person-remove-confirm")
            }
        } else {
            Button("Remove person") { removal = .confirming; problem = nil }.buttonStyle(FleetDangerButtonStyle())
                .disabled(!canWrite).help("Removes them, their conversations and every message of them.")
                .accessibilityIdentifier("person-remove")
        }
    }

    // MARK: saving

    /// The hub's words in this field, or in all three.
    private func fill(_ field: String? = nil) {
        guard let person else { return }
        if field == nil || field == "name" { name = person.name }
        if field == nil || field == "note" { note = person.note ?? "" }
        if field == nil || field == "daily" { daily = person.daily_set.map(String.init) ?? "" }
    }

    /// A new reading may change this field: it has not the cursor, and no save of it waits, is on its way or failed.
    /// Else it keeps the owner's words, which Try again still needs.
    private func rests(_ field: String) -> Bool {
        switch saving[field] {
        case nil, .saved: focus != field
        default: false
        }
    }

    /// **One write of this page, after the write before it.** It goes only to the page's own hub and generation: a
    /// waiting write still tries when its turn comes so a stalled hub shows its refusal and Try again rather than
    /// dropping silently.
    private func enqueue(_ mark: (field: String, number: Int)?,
                         _ work: @escaping @MainActor (PageHub, PeopleSnapshot.Person, String) async -> Void) {
        guard let place = home ?? PageHub(store), place.isCurrent(in: store) else {
            if let mark { saving.end(mark.field, mark.number, nil) }
            return
        }
        let before = writes
        writes = Task {
            await before?.value
            guard place.isCurrent(in: store), let person = latest else {
                if let mark { saving.end(mark.field, mark.number, nil) }
                return
            }
            await work(place, person, store.installation)
        }
    }

    /// Reads the typed name at the press so a reading landing before the save's turn cannot overwrite it via `fill()`.
    private func saveName() async {
        let typed = name
        await save("name") { $0.name = typed }
    }

    /// Reads the typed note at the press so a reading landing before the save's turn cannot overwrite it via `fill()`.
    private func saveNote() async {
        let typed = note
        await save("note") { $0.note = typed }
    }

    /// One change of one field, against the person as the hub has them when its turn comes. Nothing to change writes
    /// nothing.
    private func save(_ field: String, _ change: @escaping @MainActor (inout PersonInput) -> Void) async {
        guard person != nil, canWrite else { return }
        let number = saving.begin(field); problem = nil
        enqueue((field, number)) { home, person, installation in
            var input = PersonInput(person)
            change(&input)
            if let why = input.problem(adding: false) {
                if saving.end(field, number, .failed(why)) { problem = why }
                return
            }
            do {
                let receipt = try await client.change(hub: home.hub, database: home.db, client: installation,
                                                      person: person, to: input)
                guard home.isCurrent(in: store) else { return }
                saving.end(field, number, receipt == nil ? nil : .saved)
                await changed()
                if receipt != nil { markSaved(field, number) }
            } catch {
                guard home.isCurrent(in: store) else { return }
                if saving.end(field, number, .failed(People.reason(error))) { problem = People.reason(error) }
                await changed()
            }
        }
    }

    private func saveDaily() async {
        let said = daily.trimmingCharacters(in: .whitespacesAndNewlines)
        guard said.isEmpty || Int(said) != nil else {
            saving.set("daily", .failed(String(l10n: "Write a number, or nothing for the role's own number.")))
            problem = String(l10n: "Write a number, or nothing for the role's own number.")
            return
        }
        await save("daily") { $0.daily = said.isEmpty ? nil : Int(said) }
    }

    /// **All access with one agent of their list**, chosen in its row's select: goes at once to this page's hub and
    /// generation (never queued behind a slower field save, so a later narrowing on the access page cannot be
    /// overwritten). Try again sends All again.
    private func setAll(_ agent: String) async {
        guard let person, canWrite, let place = home ?? PageHub(store), place.isCurrent(in: store) else { return }
        let field = "access.\(agent)"
        let number = saving.begin(field); problem = nil
        let installation = store.installation
        do {
            _ = try await client.scope(hub: place.hub, database: place.db, client: installation, person: person.id,
                                       agent: agent, list: nil)
            guard place.isCurrent(in: store) else { return }
            saving.end(field, number, .saved)
            await changed()
            markSaved(field, number)
        } catch {
            guard place.isCurrent(in: store) else { return }
            if saving.end(field, number, .failed(People.reason(error))) { problem = People.reason(error) }
            await changed()
        }
    }

    /// Block or unblock goes at once (never queued behind a slower field save).
    private func block(_ blocked: Bool) async {
        guard let person, canWrite, let place = home ?? PageHub(store), place.isCurrent(in: store) else { return }
        let number = saving.begin("blocked"); problem = nil
        let installation = store.installation
        do {
            _ = try await client.block(hub: place.hub, database: place.db, client: installation,
                                       person: person.id, blocked: blocked)
            guard place.isCurrent(in: store) else { return }
            saving.end("blocked", number, .saved)
            await changed()
            markSaved("blocked", number)
        } catch {
            guard place.isCurrent(in: store) else { return }
            if saving.end("blocked", number, .failed(People.reason(error))) { problem = People.reason(error) }
        }
    }

    /// Remove handle goes at once (never queued behind a slower field save).
    private func removeHandle(_ handle: PersonInput.HandleInput) async {
        guard let person, canWrite, let place = home ?? PageHub(store), place.isCurrent(in: store) else { return }
        problem = nil
        let installation = store.installation
        do {
            _ = try await client.handle(hub: place.hub, database: place.db, client: installation,
                                        person: person.id, handle: handle, delete: true)
        } catch {
            guard place.isCurrent(in: store) else { return }
            problem = People.reason(error)
        }
        guard place.isCurrent(in: store) else { return }
        await changed()
    }

    /// Remove person, once: the confirmation's press removes after the writes before it, and a second press sends
    /// nothing.
    private func removePerson(_ person: PeopleSnapshot.Person) {
        guard canWrite, removal == .confirming else { return }
        removal = .removing; problem = nil
        let before = writes
        guard let place = home ?? PageHub(store), place.isCurrent(in: store) else { removal = .confirming; return }
        writes = Task {
            await before?.value
            guard removal == .removing else { return }
            guard place.isCurrent(in: store), store.writesNow else { removal = .confirming; return }
            do {
                _ = try await client.remove(hub: place.hub, database: place.db, client: store.installation, person: person.id)
                guard removal == .removing, place.isCurrent(in: store) else { return }
                removal = .idle
                removed()
            } catch {
                guard removal == .removing, place.isCurrent(in: store) else { return }
                problem = People.reason(error)
                removal = .idle
            }
        }
    }

    /// "Saved" stays for a moment, as every other control that saves itself, and goes only while it is still the mark
    /// of this save.
    private func markSaved(_ field: String, _ number: Int) {
        Task {
            try? await Task.sleep(for: .seconds(2))
            saving.fade(field, number)
        }
    }
}

/// **The save marks of a page's fields** (Saving…, Saved, a refusal), each with the number of the save that set it.
/// A save's answer, and the end of its "Saved" a moment later, change a field's mark only while the mark is still that
/// save's: the 2-second end of an older save's "Saved" cleared the mark of a newer one, and an answer that came after the
/// page was made again for another person or hub set a mark there.
struct SaveMarks: Equatable {
    private(set) var states: [String: SaveState] = [:]
    private var owners: [String: Int] = [:]
    private var last = 0

    subscript(field: String) -> SaveState? { states[field] }

    /// A save of this field starts: its mark is Saving…, and the number that this gives names the save.
    mutating func begin(_ field: String) -> Int { set(field, .saving) }

    /// The field's mark says this, as a save of its own (a refusal before anything went, or nothing): every save
    /// before it is no longer the mark's.
    @discardableResult mutating func set(_ field: String, _ state: SaveState?) -> Int {
        last += 1
        owners[field] = last
        states[field] = state
        return last
    }

    /// The save `number` of this field ended with `state`: the mark changes only while it is still that save's. True
    /// when it changed.
    @discardableResult mutating func end(_ field: String, _ number: Int, _ state: SaveState?) -> Bool {
        guard owners[field] == number else { return false }
        states[field] = state
        return true
    }

    /// The moment after "Saved": the mark goes, only while it is still that save's "Saved".
    mutating func fade(_ field: String, _ number: Int) {
        if owners[field] == number, states[field] == .saved { states[field] = nil }
    }

    /// Every mark goes, and no save that is on its way changes one any more: their numbers never come again.
    mutating func reset() {
        states = [:]
        owners = [:]
    }
}
