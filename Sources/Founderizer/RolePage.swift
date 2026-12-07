import FleetCore
import SwiftUI

/// One role of the fleet (plan P1, owner feature `contact_roles`), a sub-page of People: its name, whether the conversations of
/// the people who hold it run with the agent's own tools, and what the agent is told about such a person, in the
/// owner's own words. Each control saves itself, as on a person's page: the switch at once, the name and the words
/// when they lose focus (the name on Return too) and when the page goes away.
///
/// The owner writes the name as he reads it ("Key account"), and the hub keeps it as its key (`key-account`,
/// `RoleList.name(from:)`). A rename takes the people who hold the role with it, in the hub's same write, and the
/// page is then the role's under its new name (`renamed`).
struct RolePage: View {
    @Bindable var store: FleetStore
    let name: String
    let roles: RoleList?
    let back: () -> Void
    let changed: () async -> Void
    let renamed: (String) -> Void

    private enum Field { case name, prompt }

    @State private var typedName = ""
    @State private var prompt = ""
    @State private var saving = SaveMarks()
    @State private var problem: String?
    /// **Where the role is, for its saves** (`RoleHome`): its hub and generation from the moment that the page opened,
    /// its name in the hub (which a rename moves before the page follows it), and whether the page still shows. A save
    /// that the page's going away queued goes to that hub under that name, and moves no page.
    @State private var home: RoleHome?
    /// The save on its way. The next one waits for it, so a rename and a change of the words reach the hub in order,
    /// each with the role's name of that moment.
    @State private var sending: Task<Void, Never>?
    @FocusState private var focus: Field?
    private let client = PeopleClient()

    /// The role's place: its hub and generation, its name there, and whether its page shows.
    struct RoleHome: Equatable {
        let at: PageHub
        /// The role's name in the hub: the page's name, or the new one of a rename that the page did not follow yet.
        var key: String
        /// The page shows: a rename's answer moves the page to the new name only then (`renamed`).
        var shown = true
    }

    private var role: RoleList.Role? { roles?.role(name) }
    private var canWrite: Bool { store.writesNow && store.state?.db != nil }

    var body: some View {
        FleetPage(People.roleWord(name), back: FleetBack("People", action: back)) {
            Group {
                if let role {
                    FormSection {
                        FormRow("Name") {
                            HStack(spacing: 8) {
                                SaveMark(state: saving["name"], retry: keepName)
                                TextField(text: $typedName, prompt: Text(verbatim: "")) { Text("Name") }
                                    .fieldPlaceholder(String(l10n: "Name"), shows: typedName.isEmpty).fleetField(focus: $focus, equals: .name).frame(width: 190)
                                    .disabled(!canWrite)
                                    .onSubmit(keepName)
                                    .accessibilityIdentifier("role-name")
                            }
                        }
                        FormRow("The agent's tools", symbol: "wrench.and.screwdriver") {
                            HStack(spacing: 8) {
                                SaveMark(state: saving["tools"], retry: { save("tools", tools: !role.tools) })
                                Toggle("", isOn: Binding(get: { role.tools }, set: { on in
                                    save("tools", tools: on)
                                })).toggleStyle(.switch).controlSize(.small).labelsHidden().disabled(!canWrite)
                                    .accessibilityLabel("The agent's tools")
                                    .accessibilityIdentifier("role-tools")
                            }
                        }
                        FormBlock("What the agent is told") {
                            // The one field look of a box of several lines (`fleetTextBox`; fix round 3, item 56).
                            TextEditor(text: $prompt).font(FleetStyle.body)
                                .fleetTextBox(focus: $focus, equals: .prompt).frame(height: 180).disabled(!canWrite)
                                .accessibilityIdentifier("role-prompt")
                        } accessory: {
                            SaveMark(state: saving["prompt"], retry: keepPrompt)
                        }
                    }
                } else if roles != nil {
                    FormSection { FormRow("This role is not there any more", symbol: "person.slash") }
                }
                if let problem {
                    Text(problem).font(FormMetrics.detail).foregroundStyle(.orange).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("role-problem")
                }
            }
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        .task(id: name) {
            // The page follows the role's name, or opens on another role: its name in the hub is the page's now.
            if let at = home?.at ?? PageHub(store) { home = RoleHome(at: at, key: name) }
            // A rename moves the page while the owner may already type in the other field: that field keeps his words.
            if focus != .name { typedName = People.roleWord(name) }
            if focus != .prompt { prompt = role?.prompt ?? "" }
        }
        .onChange(of: role?.prompt) { if focus != .prompt { prompt = role?.prompt ?? "" } }
        .onChange(of: focus) { old, _ in
            if old == .name { keepName() }
            if old == .prompt { keepPrompt() }
        }
        // Back, Esc or another page: what was typed and not saved yet goes with it.
        .onDisappear { keepName(); keepPrompt(); home?.shown = false }
        .onAppear { home?.shown = true }
    }

    /// Renames the role to what the owner typed, made into the name the hub keeps. It is read here, before anything
    /// waits, so that the page going away loses none of it. The same name writes nothing.
    private func keepName() {
        guard role != nil else { return }
        guard let made = RoleList.name(from: typedName) else {
            saving.set("name", .failed(RoleList.nameRule)); problem = RoleList.nameRule
            return
        }
        guard made != (home?.key ?? name) else { return }
        save("name", rename: made)
    }

    /// Saves the words as they are now, as the hub takes them: without the spaces at their ends. They are read here,
    /// before anything waits, so that the page going away loses none of them. Nothing changed writes nothing.
    private func keepPrompt() {
        guard let role else { return }
        let said = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard said != role.prompt else { return }
        if said.isEmpty || said.count > RoleList.promptMax {
            let why = said.isEmpty ? String(l10n: "Write what the agent is told about such a person.")
                                   : String(l10n: "That is too long: at most \(RoleList.promptMax.formatted()) characters.")
            saving.set("prompt", .failed(why)); problem = why
            return
        }
        save("prompt", prompt: said)
    }

    /// One change of one field of this role, after the save before it.
    private func save(_ field: String, prompt: String? = nil, tools: Bool? = nil, rename: String? = nil) {
        let before = sending
        let number = saving.begin(field); problem = nil
        sending = Task {
            await before?.value
            await send(field, number, prompt: prompt, tools: tools, rename: rename)
        }
    }

    /// After a rename the hub's new reading comes first, and then the page follows the role to its new name, so it
    /// never shows the role as gone. **A save goes to the role's own hub and generation** (`home`): one that the
    /// page's going away queued after the app moved to another hub goes there, never to a role of the same name on the
    /// new one; it reads nothing again there, and moves no page.
    private func send(_ field: String, _ number: Int, prompt: String?, tools: Bool?, rename: String?) async {
        guard let place = home else { saving.end(field, number, nil); return }
        let here = place.at.isCurrent(in: store)
        guard !here || canWrite, rename != place.key else { saving.end(field, number, nil); return }
        do {
            _ = try await client.role(hub: place.at.hub, database: place.at.db, client: store.installation, name: place.key,
                                      prompt: prompt, tools: tools, rename: rename)
            if let rename, home?.at == place.at { home?.key = rename }
            saving.end(field, number, .saved)
            guard place.at.isCurrent(in: store) else { return }
            await changed()
            if let rename, home?.shown == true, home?.key == rename { renamed(rename) }
            Task {
                try? await Task.sleep(for: .seconds(2))
                saving.fade(field, number)
            }
        } catch {
            if saving.end(field, number, .failed(People.reason(error))), place.at.isCurrent(in: store) {
                problem = People.reason(error)
            }
            if place.at.isCurrent(in: store) { await changed() }
        }
    }
}
