import AppKit
import FleetCore
import SwiftUI

private let mcpClient = MCPClient()

/// Adding an MCP server (owner feature `mcp`). The server is the unit: it is added once and belongs to the fleet,
/// and the list below hands it to the agents that should have it. Added from an agent's own page, it also gives it
/// to that agent, with Reads it on each of its keys (`MCPKeyGrants`), because that is plainly what the owner meant
/// there.
///
/// No console anywhere: a remote server is an address, a program is its line, and a key is never written in
/// `team.json`. Every key that the owner types goes from its secure field into the central vault as an API key of the
/// Secrets page, named after the server (`MCP.sessionVariable`), and the server names only that variable: a program's
/// in its `env`, a remote server's as its `key`. The form can find a server in the official MCP Registry
/// (`mcp_find`), or read a server's own published configuration, and drops any key that snippet carries.
///
/// Settings › Apps opens the form from the heading of its MCP servers, where every group of a page has its add (the
/// owner's map of 28 October 2026 put the MCP servers in Apps): the page keeps the form's state then (`shared`), and
/// the section draws only what there is to show. In an agent's `+` the section keeps its own, with the row that
/// opens the form.
struct MCPAddSection: View {
    let store: FleetStore
    /// One agent's page: the new server is given to it as well. nil is the fleet's own page.
    var agent: String?
    /// The page's own, when its header opens the form. nil keeps one here, with its own row and its own reading.
    var shared: MCPAdding?
    @State private var own = MCPAdding()

    private var model: MCPAdding { shared ?? own }

    var body: some View {
        if model.offered(store) {
            FormSection {
                if model.adding {
                    MCPForm(model: model, store: store, busy: !model.canChange(store), running: model.running,
                            add: { model.beginAdd(store: store, agent: agent) }, cancel: { model.close() })
                } else if shared == nil {
                    FormRow("Add an MCP server", symbol: "plus.circle") {
                        Button("Add") { model.open() }
                            .buttonStyle(FleetOutlineButtonStyle()).disabled(!model.canOpen(store))
                            .accessibilityIdentifier("mcp-add")
                    }
                }
                if let busy = model.busy {
                    FormRow(busy) {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            if model.cancelsSignIn {
                                Button("Cancel") { model.cancelSignIn() }.buttonStyle(FleetOutlineButtonStyle())
                            }
                        }
                    }
                } else if let said = model.said {
                    FormRow(said.text, symbol: said.warning ? "exclamationmark.triangle" : "checkmark.circle")
                }
            }
            .task(id: "\(store.hub)/\(store.state?.db ?? "")") {
                // A shared model is read by the page that keeps it, which is always there.
                if shared == nil { await model.start(store: store) }
            }
        }
    }
}

/// **One run of the MCP servers' section at a time** (`MCPAdding`): nothing, or one run — Add's whole saga (its keys into
/// the vault, the server, its sign-in and the give on an agent's page) or a Sign in again — with its busy line and
/// whether its sign-in waits for the browser, where Cancel stops it. Each run has its id, and only a step of the run that
/// goes on changes it: a run that another hub abandoned changes nothing when its answers come.
///
/// It was a busy line that each step set and cleared: between two steps of Add it was nil, so the form's Cancel, Add
/// and the rows' Sign in again were live in the middle of a saga, and another hub's form never stopped the last one's.
struct MCPRunLine: Equatable {
    struct Run: Equatable {
        let id: Int
        /// The busy line of the step that goes on.
        var words: String
        /// The sign-in waits for the browser: Cancel stops it.
        var waitsForBrowser = false
    }

    enum Phase: Equatable {
        case idle
        case running(Run)
    }

    private(set) var phase = Phase.idle
    private var runs = 0

    var running: Bool { phase != .idle }
    var words: String? { if case .running(let run) = phase { run.words } else { nil } }
    var cancels: Bool { if case .running(let run) = phase { run.waitsForBrowser } else { false } }

    /// A run begins with its first busy line: its id, or nil while another goes on.
    mutating func begin(_ words: String) -> Int? {
        guard phase == .idle else { return nil }
        runs += 1
        phase = .running(Run(id: runs, words: words))
        return runs
    }

    /// The run `id` still goes on.
    func live(_ id: Int) -> Bool { if case .running(let run) = phase { run.id == id } else { false } }

    /// The next step of the run `id`, with its busy line.
    mutating func step(_ id: Int, _ words: String) {
        guard case .running(var run) = phase, run.id == id else { return }
        run.words = words
        phase = .running(run)
    }

    /// The sign-in of the run `id` waits for the browser, or no longer does.
    mutating func waits(_ id: Int, _ waits: Bool) {
        guard case .running(var run) = phase, run.id == id else { return }
        run.waitsForBrowser = waits
        phase = .running(run)
    }

    /// The end of the run `id`, and of no later one: true when it was the one that went on.
    @discardableResult mutating func end(_ id: Int) -> Bool {
        guard live(id) else { return false }
        phase = .idle
        return true
    }

    /// Another hub or generation: the run that goes on is no longer the section's.
    mutating func abandon() { phase = .idle }
}

/// How one Connect ended.
private enum MCPConnectOutcome {
    case connected
    /// Cancel stopped it, or its run was abandoned.
    case stopped
    case failed(Error)
}

/// The state of adding one MCP server: its draft, the step that goes on, and what the last one did. Whatever decides
/// whether the form is on the page keeps it, because a section that is not there cannot read what decides that.
@MainActor @Observable
final class MCPAdding {
    private(set) var snapshot: IntegrationsSnapshot?
    private(set) var adding = false
    var draft = MCPDraft()
    /// The run that goes on, if one does (`MCPRunLine`).
    private(set) var line = MCPRunLine()
    private(set) var message: (text: String, warning: Bool)?
    /// Add's saga, for its stop on another hub or generation.
    @ObservationIgnored private var run: Task<Void, Never>?
    /// The sign-in of the run, for its Cancel and its stop.
    @ObservationIgnored private var signIn: Task<MCPConnectOutcome, Never>?
    /// Find a server: the words in its field, and the servers that the hub found for them.
    var words = ""
    private(set) var found: [MCPFound]?
    /// A search is on its way.
    private(set) var finding = false
    /// The hub's version of each package that the Program line named, by `MCPPackageRef.key`.
    private(set) var versions: [String: MCPPackageVersion] = [:]
    /// The words of the search that is on its way or shown: Return and the pause after typing ask once.
    @ObservationIgnored private var asked: String?
    /// The words that a search, a lookup and a remote check put into the message line, so that their next answer takes
    /// away only those.
    @ObservationIgnored private var findSaid: String?
    @ObservationIgnored private var lookupSaid: String?
    @ObservationIgnored private var checkSaid: String?
    /// The last remote URL probed with `POST /ui/mcp/check`, and whether the owner chose an auth mode manually.
    @ObservationIgnored private var checkedAddress: String?
    @ObservationIgnored private var manualAuth = false
    /// **Each key of the form that Add registered with the vault**, by its row: its reference, its variable and whether
    /// the vault has its value. Add again after a step that failed puts no second key in, and a key whose step failed
    /// goes again under the same reference. No value is kept here.
    @ObservationIgnored private var keyed: [UUID: (reference: String, variable: String, done: Bool)] = [:]
    /// The name that the hub keeps the server of this form's Add under, and the name that its title gave then: Add again
    /// saves the same server, whose keys are named after it, and never a second one.
    @ObservationIgnored private var savingAs: (from: String, name: String)?
    @ObservationIgnored private let client = IntegrationsClient()

    /// The busy line of the step that goes on, or nil.
    var busy: String? { line.words }
    /// A run goes on: the form's Cancel and Paste wait for it.
    var running: Bool { line.running }
    /// The sign-in waits for the browser: Cancel stops it.
    var cancelsSignIn: Bool { line.cancels }

    func cancelSignIn() { if line.cancels { signIn?.cancel() } }

    /// The form, a step that goes on, or what the last one did.
    var shows: Bool { adding || busy != nil || message != nil }

    /// **The form's one message line**: what the last step did, or else why the form does not take its Program line
    /// (an image, a program that installs or runs code itself, a key in the line).
    var said: (text: String, warning: Bool)? {
        if let message { return message }
        guard adding, let refusal = draft.refusal else { return nil }
        return (refusal.words, true)
    }

    func offered(_ store: FleetStore) -> Bool { store.state?.ui_features?.contains(MCP.feature) == true }

    /// The form opens before the team is read (the loading contract, C4.2): only its own Add waits for that reading,
    /// which is the version a new server is written against (`canChange`).
    func canOpen(_ store: FleetStore) -> Bool { offered(store) && store.writesNow && !line.running }

    func canChange(_ store: FleetStore) -> Bool { canOpen(store) && snapshot != nil }

    /// The hub's version of the package that the Program line names, once its lookup answered.
    var resolved: MCPPackageVersion? { draft.package.flatMap { versions[$0.key] } }

    func open() {
        guard !line.running else { return }
        reset(); adding = true; message = nil
    }

    /// The form's Cancel: not while a run goes on, whose draft and keys it works on.
    func close() {
        guard !line.running else { return }
        closeForm()
    }

    private func closeForm() { reset(); adding = false }

    /// Stops the run that goes on, its sign-in and its loopback listener: what they get back changes nothing here.
    private func abandon() {
        run?.cancel(); run = nil
        signIn?.cancel(); signIn = nil
        line.abandon()
    }

    /// A form with nothing in it: no key of the last one stays in memory.
    private func reset() {
        draft = MCPDraft(); words = ""; found = nil; finding = false; asked = nil; versions = [:]; keyed = [:]
        savingAs = nil; checkedAddress = nil; checkSaid = nil; manualAuth = false
    }

    /// Another hub or another generation: the old one's form goes, and the servers are read again.
    func start(store: FleetStore) async {
        abandon()
        closeForm(); message = nil
        await read(store: store)
    }

    /// The servers again, for the marks of their rows (`MCPSignInAgain`), while the page shows.
    func refresh(store: FleetStore) async { await read(store: store) }

    /// The owner copies a server's published configuration and the form fills itself. Nothing is sent: the snippet
    /// is read on this Mac, and a key in it is dropped. A Docker image, or a program that installs or runs code itself,
    /// says why it is no server for Founderizer.
    func paste() {
        guard !line.running else { return }
        guard let text = NSPasteboard.general.string(forType: .string) else {
            message = (String(l10n: "There is nothing to paste."), true)
            return
        }
        guard let read = MCP.read(snippet: text) else {
            message = (MCP.refusal(snippet: text)?.words ?? String(l10n: "That is not a server's configuration."), true)
            return
        }
        draft = read
        keyed = [:]; savingAs = nil; found = nil; asked = nil; checkedAddress = nil; checkSaid = nil; manualAuth = false
        message = nil
    }

    /// Add on a row of Find a server: the form takes that server, and the list goes.
    func pick(_ server: MCPFound) {
        guard !line.running else { return }
        draft = MCPDraft(found: server)
        keyed = [:]; savingAs = nil; found = nil; asked = nil; checkedAddress = nil; checkSaid = nil; manualAuth = false
        message = nil
    }

    /// The owner chose an auth mode manually: auto-detection on URL entry will not override it.
    func setAuth(_ auth: MCPAuth) {
        if draft.auth != auth { manualAuth = true }
        draft.auth = auth
    }

    /// One field of a program's row. A key that the vault has already gets a new one when its value changes.
    func set(_ field: WritableKeyPath<MCPVariable, String>, to text: String, of id: UUID) {
        guard let index = draft.variables.firstIndex(where: { $0.id == id }) else { return }
        if field == \MCPVariable.value, draft.variables[index].value != text, keyed[id]?.done == true { keyed[id] = nil }
        draft.variables[index][keyPath: field] = text
    }

    /// A remote server's key, in its secure field. A key that the vault has already gets a new one when it changes.
    func setRemoteKey(_ text: String) {
        if draft.remoteKey != text, keyed[draft.remoteKeyID]?.done == true { keyed[draft.remoteKeyID] = nil }
        draft.remoteKey = text
    }

    /// **Find a server**: the hub asks the official MCP Registry for these words (`mcp_find`). Return and the pause
    /// after typing call it; the same words ask once. A refusal is the form's message line, in the hub's words.
    func find(store: FleetStore) async {
        guard adding else { return }
        guard let given = MCP.findWords(words) else {
            found = nil; asked = nil; finding = false
            take(&findSaid)
            return
        }
        guard given != asked, store.state?.ui_features?.contains(MCP.findFeature) == true, let db = store.state?.db else { return }
        asked = given
        finding = true
        do {
            let servers = try await mcpClient.find(hub: store.hub, database: db, client: store.installation, words: given)
            guard asked == given, adding else { return }
            found = servers; finding = false
            take(&findSaid)
        } catch {
            guard asked == given else { return }
            asked = nil; finding = false
            guard !Self.cancelled(error), adding else { return }
            found = nil
            let said = Self.readReason(error)
            message = (said, true); findSaid = said
        }
    }

    /// **The version of the package that the Program line names** (`POST /ui/mcp/package`, `mcp_packages`): the newest
    /// that is at least 7 days old, or the one that the line names when it is. Add waits for it, and writes exactly
    /// that. A refusal (a version newer than 7 days, no such package) is the form's message line, in the hub's words.
    func lookUp(store: FleetStore) async {
        guard adding, let package = draft.package else {
            take(&lookupSaid)
            return
        }
        guard versions[package.key] == nil, store.state?.ui_features?.contains(MCP.packagesFeature) == true,
              let db = store.state?.db else { return }
        do {
            let answer = try await mcpClient.package(hub: store.hub, database: db, client: store.installation, of: package)
            guard adding, !Task.isCancelled else { return }
            versions[package.key] = answer
            take(&lookupSaid)
        } catch {
            guard !Self.cancelled(error), !Task.isCancelled, adding else { return }
            let said = Self.readReason(error)
            message = (said, true); lookupSaid = said
        }
    }

    /// **Auto-detect auth and check a remote server's address** (`POST /ui/mcp/check`, `mcp_check`): after a short
    /// pause on a valid remote address, asks the hub whether the server answers as an MCP server, fills an empty title
    /// from its server name and selects `No sign-in`, `Connect in the browser` or `An API key` unless the owner chose
    /// one manually.
    func checkAddress(store: FleetStore) async {
        guard adding, !line.running, draft.kind == .remote, let url = MCP.address(draft.address) else {
            checkedAddress = nil
            take(&checkSaid)
            return
        }
        guard url != checkedAddress, store.state?.ui_features?.contains(MCP.checkFeature) == true,
              let db = store.state?.db else { return }
        let hub = store.hub
        checkedAddress = url
        let typed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = MCPServerSpec(title: typed.isEmpty ? "MCP" : typed, url: url, auth: .oauth)
        do {
            let result = try await mcpClient.check(hub: hub, database: db, client: store.installation,
                                                   name: draft.name ?? "probe", server: probe)
            guard adding, !line.running, !Task.isCancelled, store.hub == hub, store.state?.db == db,
                  MCP.address(draft.address) == url else { return }
            draft.apply(result, chooseAuth: !manualAuth)
            if let says = result.says, !says.isEmpty {
                if result.answers == false {
                    message = (says, true); checkSaid = says
                } else if result.answers == true && result.needs == nil {
                    message = (says, false); checkSaid = says
                } else {
                    take(&checkSaid)
                }
            } else {
                take(&checkSaid)
            }
        } catch {
            guard !Self.cancelled(error), !Task.isCancelled, adding, !line.running, store.hub == hub,
                  store.state?.db == db, MCP.address(draft.address) == url else { return }
            let said = Self.readReason(error)
            message = (said, true); checkSaid = said
        }
    }

    /// Takes away the line that one lookup put into the message line, and only that line.
    private func take(_ said: inout String?) {
        if let words = said, message?.text == words { message = nil }
        said = nil
    }

    /// **Add: each key into the central vault, then the server, while the form stays.** A server never names a key that
    /// is not there, and **the form closes only once the hub took the server**: a step that failed, or that got no
    /// answer, keeps the form with its rows and the keys that it registered (`keyed`), and Add again saves the same
    /// server under the same name (`savingAs`) with the same keys, and no second one. Then its sign-in and, on an
    /// agent's page, that agent's server and keys. A remote server of Find a server whose Connect finds no OAuth is
    /// saved again with no sign-in, and the message line says so.
    ///
    /// **The saga is one run** (`MCPRunLine`): its busy line stands from its first step to its last, and each step's own
    /// outcome, never the message line, decides whether the next one goes (a search's or a lookup's refusal in the
    /// message line stopped an Add that the hub had taken).
    func beginAdd(store: FleetStore, agent: String?) {
        let features = store.state?.ui_features ?? []
        let typed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canChange(store), let server = draft.server(features: features, resolved: resolved), let name = draft.name,
              store.state?.db != nil,
              let id = line.begin(draft.keyValues.isEmpty ? String(l10n: "Adding \(typed)…") : String(l10n: "Saving…"))
        else { return }
        message = nil
        run = Task { await add(server, name: name, typed: typed, store: store, agent: agent, run: id) }
    }

    private func add(_ added: MCPServerSpec, name: String, typed: String, store: FleetStore, agent: String?,
                     run id: Int) async {
        defer { if line.end(id) { run = nil } }
        var server = added
        let free: String
        if let savingAs, savingAs.from == name {
            free = savingAs.name
        } else {
            free = snapshot.map { snapshot in
                var free = name, number = 2
                while !snapshot.free(name: free) {
                    free = String(name.prefix(28)) + "-\(number)"
                    number += 1
                }
                return free
            } ?? name
            savingAs = (name, free)
        }
        let signsIn = draft.kind == .remote && draft.auth == .oauth, picked = draft.picked, remote = draft.kind == .remote
        let keys = draft.keyValues
        if !keys.isEmpty {
            line.step(id, String(l10n: "Saving…"))
            do {
                let variables = try await vault(keys, server: free, store: store)
                guard line.live(id) else { return }
                if remote { server.key = variables[MCP.remoteKey] } else { server.env = variables }
            } catch {
                if line.live(id) { message = (Self.reason(error), true) }
                return
            }
        }
        let saved = server
        guard await change(String(l10n: "Adding \(typed)…"), run: id, store: store, { current, hub, db in
            try await mcpClient.save(hub: hub, database: db, client: store.installation, sha256: current.sha256,
                                     name: free, server: saved)
            return String(l10n: "\(typed) is in Founderizer as \(free).")
        }) else { return }
        closeForm()
        if signsIn, let tool = snapshot?.servers.first(where: { $0.name == free })?.tool {
            let outcome = await connect(free, title: tool.title, run: id, store: store)
            guard line.live(id) else { return }
            await read(store: store)
            await AccessSettings.readOnce(store, agent: nil)
            if case .failed(let refused) = outcome {
                // A server of the MCP Registry that has no OAuth at all: the same server, with no sign-in.
                guard picked, MCP.hasNoOAuth(refused) else { return }
                let open = MCPServerSpec(title: saved.title, url: saved.url, auth: .none)
                guard await change(String(l10n: "Adding \(typed)…"), run: id, store: store, { current, hub, db in
                    try await mcpClient.save(hub: hub, database: db, client: store.installation,
                                             sha256: current.sha256, name: free, server: open)
                    return String(l10n: "\(typed) needs no sign-in. Founderizer added it with no sign-in.")
                }) else { return }
            }
        }
        if let agent, line.live(id) { await give(free, to: agent, run: id, store: store) }
    }

    /// **Sign in again** on the row of a server whose access ended (`MCPSignInAgain`): the Connect that Add makes, with
    /// its busy line, its Cancel and its message line over the list. One run, as Add is.
    func signInAgain(_ name: String, title: String, store: FleetStore) async {
        guard canOpen(store), let id = line.begin(String(l10n: "Starting the sign-in to \(title)…")) else { return }
        defer { line.end(id) }
        message = nil
        _ = await connect(name, title: title, run: id, store: store)
        if line.live(id) {
            await read(store: store)
            await AccessSettings.readOnce(store, agent: nil)
        }
    }

    /// Each key into the central vault as an API key of the Secrets page, and the variable of each: the server's name,
    /// then the program's own variable, or `<SERVER>_KEY` for a remote server's key (`MCP.sessionVariable`), so no
    /// key of the fleet is ever replaced here and no key is named as a variable that a session holds already.
    private func vault(_ keys: [MCPKeyValue], server: String, store: FleetStore) async throws -> [String: String] {
        guard let database = store.state?.db else { throw MCPStop(String(l10n: "No current status of this hub. Nothing was sent.")) }
        let team = try await HubClient().team(hub: store.hub, database: database)
        // The keys that this form registered before are its own, and no other key of that name.
        let ours = Set(keyed.values.map(\.reference))
        var taken = Set((team.logins ?? [:]).compactMap { reference, entry in
            entry.isAPIKey && !ours.contains(reference) ? entry.name : nil
        })
        var variables: [String: String] = [:]
        for key in keys {
            let made = keyed[key.id]
            if let made, made.done {
                variables[key.name] = made.variable
                taken.insert(made.variable)
                continue
            }
            guard let variable = made?.variable ?? MCP.sessionVariable(for: key.name, server: server, taken: taken) else {
                throw MCPStop(String(l10n: "The hub did not take this change. Try again."))
            }
            taken.insert(variable)
            let reference = made?.reference ?? DoorKeyReference.make()
            keyed[key.id] = (reference, variable, false)
            try await Self.put(key.value, variable: variable, reference: reference, store: store)
            keyed[key.id] = (reference, variable, true)
            variables[key.name] = variable
        }
        return variables
    }

    /// One value into the central vault as an API key, as the door's keys go in (`DoorKeys.put`) but held by no agent
    /// yet: sealed here to the vault's key that this Mac pinned, registered with the hub under `reference`, and sent.
    /// The value is in memory for this call only, and no line of the app writes it anywhere.
    private static func put(_ value: String, variable: String, reference: String, store: FleetStore) async throws {
        guard let database = store.state?.db else { throw MCPStop(String(l10n: "No current status of this hub. Nothing was sent.")) }
        let hub = store.hub, client = store.installation
        guard let reading = try await VaultClient().reading(hub: hub, database: database), let fleet = reading.fleetID,
              let recipient = reading.trusted(pin: CentralVaultPins.recipient(hub: hub, fleet: fleet)) else {
            throw MCPStop(String(l10n: "The central vault does not answer with the key this Mac pinned. Nothing was sent."))
        }
        var secret = LoginSecret()
        secret.kind = .apiKey
        secret.env = variable
        secret.password = value
        if let problem = secret.problem { throw MCPStop(problem) }
        let item = try secret.value()
        let sealed = try AgeSeal.seal(item, to: recipient)
        let salts = try await HubClient().secretSalts(hub: hub, database: database, login: reference)
        // The central vault takes a value only with its fingerprint: without one, the hub step makes a catalog entry
        // that can never hold the value.
        let prints = try SecretFingerprint.of(item, salts: salts)
        guard SecretFingerprint.areValid(prints) else {
            throw MCPStop(String(l10n: "The central vault takes a value only with a fingerprint, and this one has none: it has fewer than 8 characters or holds white space. Nothing was sent."))
        }
        _ = try await SecretsClient().add(hub: hub, database: database, client: client, login: reference, title: secret.title,
                                          kind: .apiKey, variable: secret.variable, fingerprints: prints)
        _ = try await VaultClient().intake(hub: hub, database: database, client: client, login: reference, ciphertext: sealed)
        await GrantSigning.afterIntake([reference], store: store, hub: hub, database: database)
    }

    /// On an agent's page: the server for that agent, then Reads it on each of the server's keys (`MCPKeyGrants`), as
    /// the server's card gives it.
    private func give(_ name: String, to agent: String, run id: Int, store: FleetStore) async {
        let installation = store.installation, label = agent.agentLabel, client = client
        _ = await change(String(l10n: "Giving \(label) the server \(name)…"), run: id, store: store) { current, hub, db in
            let agents = Integrations.agents(current.agents(of: name), agent: agent, on: true,
                                             order: current.lines.map(\.agent))
            _ = try await client.saveTool(hub: hub, database: db, client: installation, sha256: current.sha256,
                                          tool: name, agents: agents)
            try await MCPKeyGrants.follow(name, agent: agent, giving: true, store: store, hub: hub, database: db)
            return String(l10n: "\(label) gets \(name) in its next task session.")
        }
    }

    /// One Connect of the run `id`: the hub finds the server's OAuth endpoints and registers Founderizer as a client,
    /// the owner signs in in his browser, and the loopback listener catches the code. No token reaches the app. It runs
    /// as a task of its own, so that its Cancel can stop the wait for the browser, and the end of its run stops it.
    private func connect(_ name: String, title: String, run id: Int, store: FleetStore) async -> MCPConnectOutcome {
        guard let db = store.state?.db, line.live(id) else { return .stopped }
        let hub = store.hub, installation = store.installation
        line.step(id, String(l10n: "Starting the sign-in to \(title)…"))
        message = nil
        let task = Task { () -> MCPConnectOutcome in
            do {
                let loopback = try await GoogleLoopback.open()
                defer { loopback.stop() }
                let start = try await mcpClient.connect(hub: hub, database: db, client: installation, name: name,
                                                        redirectURI: loopback.redirectURI)
                guard line.live(id) else { return .stopped }
                line.step(id, String(l10n: "Waiting for the sign-in in your browser…"))
                line.waits(id, true)
                NSWorkspace.shared.open(start.url)
                let code = try await loopback.code(state: start.state)
                line.waits(id, false)
                guard line.live(id) else { return .stopped }
                line.step(id, String(l10n: "Saving the connection…"))
                let done = try await mcpClient.finish(hub: hub, database: db, client: installation, state: start.state,
                                                      code: code)
                guard line.live(id) else { return .stopped }
                message = (done.tools.isEmpty ? String(l10n: "\(title) is connected.")
                           : String(l10n: "\(title) is connected · \(done.tools.count) tools."), false)
                return .connected
            } catch {
                line.waits(id, false)
                guard line.live(id) else { return .stopped }
                if Task.isCancelled {
                    message = (String(l10n: "The sign-in stopped."), false)
                    return .stopped
                }
                message = (Self.reason(error), true)
                return .failed(error)
            }
        }
        signIn = task
        let outcome = await task.value
        if line.live(id) { signIn = nil }
        return outcome
    }

    /// One change of the run `id` against the team.json version this section read: true when the hub took it. When the
    /// team changed meanwhile (409), it reads again and makes the same change once more.
    private func change(_ words: String, run id: Int, store: FleetStore,
                        _ work: (IntegrationsSnapshot, URL, String) async throws -> String) async -> Bool {
        guard var current = snapshot, let db = store.state?.db, line.live(id) else { return false }
        let hub = store.hub
        line.step(id, words)
        message = nil
        var took = false
        do {
            for attempt in 1...2 {
                do {
                    let said = try await work(current, hub, db)
                    guard line.live(id) else { return false }
                    message = (said, false)
                    took = true
                    break
                } catch let error as HubError where error.conflict && attempt == 1 {
                    current = try await client.read(hub: hub, database: db)
                }
            }
        } catch {
            guard line.live(id) else { return false }
            message = (Self.reason(error), true)
        }
        guard line.live(id) else { return false }
        await read(store: store)
        await AccessSettings.readOnce(store, agent: nil)
        return took
    }

    private func read(store: FleetStore) async {
        guard offered(store), let db = store.state?.db else { return }
        let hub = store.hub
        let fresh = try? await client.read(hub: hub, database: db)
        if store.hub == hub, store.state?.db == db, let fresh { snapshot = fresh }
    }

    private static func reason(_ error: Error) -> String {
        if case HubError.refusal(let refused) = error { return refused.words }
        if error is URLError { return String(l10n: "The hub did not answer. Look at the list before you try again.") }
        return error.localizedDescription
    }

    /// Why a search or a lookup has no answer: the hub's words, or that it did not answer. Neither wrote anything.
    private static func readReason(_ error: Error) -> String {
        if case HubError.refusal(let refused) = error { return refused.words }
        if error is URLError { return String(l10n: "The hub did not answer.") }
        return error.localizedDescription
    }

    /// A search or a lookup that newer words or a closed form stopped: it says nothing.
    private static func cancelled(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }
}

/// **The grants that go with one give of an MCP server** (`MCPServerKeys`): after the hub took the server for the agent,
/// the app reads the team again and signs and writes each key's "Reads it", or its end, as a key's own page does:
/// signed for the central vault before the hub's grant, and the end after it (`GrantSigning`).
@MainActor
enum MCPKeyGrants {
    static func follow(_ server: String, agent: String, giving: Bool, store: FleetStore, hub: URL,
                       database: String) async throws {
        let client = store.installation
        let integrations = try await IntegrationsClient().read(hub: hub, database: database)
        let logins = try await HubClient().team(hub: hub, database: database).logins ?? [:]
        let tools = integrations.lines.first { $0.agent == agent }?.tools ?? []
        for (login, grant) in MCPServerKeys.grants(server: server, agent: agent, giving: giving,
                                                   tools: integrations.tools ?? [:], agentTools: tools, logins: logins) {
            if grant != nil {
                try await GrantSigning.grant(grant, login: login, agent: agent, store: store, hub: hub, database: database)
            }
            _ = try await SecretsClient().grant(hub: hub, database: database, client: client, login: login, agent: agent,
                                                grant: grant)
            if grant == nil {
                try await GrantSigning.grant(nil, login: login, agent: agent, store: store, hub: hub, database: database)
            }
        }
    }
}

/// A stop of Add, in the owner's words, in the form's message line.
private struct MCPStop: LocalizedError {
    let errorDescription: String?
    init(_ says: String) { errorDescription = says }
}

/// The form: where the server comes from (Find a server, its pasted configuration, or typed), what it is called, where
/// it is, and how it signs in or which settings and keys its program takes. Add stays off until the form is one the
/// hub takes, so a mistake needs no round trip.
private struct MCPForm: View {
    @Bindable var model: MCPAdding
    let store: FleetStore
    let busy: Bool
    /// A run of the model goes on (`MCPRunLine`): Cancel and Paste wait for it, as Add does.
    let running: Bool
    let add: () -> Void
    let cancel: () -> Void

    /// The words of the left column: a field's name, and a program's variable.
    private static let label: CGFloat = 180
    /// The search's example word, which is a server's name in every language.
    private static let example = "notion"
    /// The tallest the results stand before they scroll inside the form.
    private static let results: CGFloat = 264
    /// The pause after typing before a search or a lookup goes.
    private static let pause: Duration = .milliseconds(600)

    private var features: [String] { store.state?.ui_features ?? [] }
    private var finds: Bool { features.contains(MCP.findFeature) }
    private var packages: Bool { features.contains(MCP.packagesFeature) }
    private var complete: Bool { model.draft.isComplete(features: features, resolved: model.resolved) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if finds { search } else { kind; Spacer(minLength: 0) }
                Button("Paste its configuration") { model.paste() }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(running)
                    .accessibilityIdentifier("mcp-paste")
            }
            if finds {
                results
                HStack { kind; Spacer(minLength: 0) }
            }
            field(String(l10n: "Name"), "Acme CRM", text: $model.draft.title, identifier: "mcp-title")
            if model.draft.kind == .remote {
                field(String(l10n: "Address"), "https://mcp.example.com/", text: $model.draft.address, identifier: "mcp-address")
                Picker("", selection: Binding(get: { model.draft.auth }, set: { model.setAuth($0) })) {
                    ForEach(model.draft.choices, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.radioGroup).labelsHidden().accessibilityIdentifier("mcp-auth")
                if model.draft.auth == .key {
                    // The same row as a program's key: its value goes into the vault as <SERVER>_KEY.
                    HStack(spacing: 10) {
                        label(String(l10n: "API key"))
                        keyField(Binding(get: { model.draft.remoteKey }, set: { model.setRemoteKey($0) }),
                                 words: String(l10n: "API key"), identifier: "mcp-key")
                    }
                }
            } else {
                program
                ForEach(model.draft.variables) { variable($0) }
                if packages {
                    Button { model.draft.addSetting() } label: {
                        Label("Add a setting", systemImage: "plus").padding(.vertical, IconMetrics.reach).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).padding(.vertical, -IconMetrics.reach).font(FormMetrics.text)
                    .foregroundStyle(FleetStyle.link).disabled(busy)
                    .accessibilityIdentifier("mcp-add-setting")
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(FleetOutlineButtonStyle()).disabled(running)
                Button(model.draft.kind == .remote && model.draft.auth == .oauth ? "Add and sign in" : "Add", action: add)
                    .buttonStyle(FleetPrimaryButtonStyle()).disabled(!complete || busy)
                    .accessibilityIdentifier("mcp-save")
            }
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 12)
        // A short pause after typing: a search, and the version of the package that the Program line names.
        .task(id: model.words) {
            do { try await Task.sleep(for: Self.pause) } catch { return }
            await model.find(store: store)
        }
        .task(id: model.draft.package?.key ?? "") {
            do { try await Task.sleep(for: Self.pause) } catch { return }
            await model.lookUp(store: store)
        }
        .task(id: model.draft.kind == .remote ? (MCP.address(model.draft.address) ?? "") : "") {
            do { try await Task.sleep(for: Self.pause) } catch { return }
            await model.checkAddress(store: store)
        }
    }

    private var kind: some View {
        FleetSegmented("Kind", selection: $model.draft.kind, options: MCPKind.allCases.map { FleetOption($0, $0.title) })
            .accessibilityIdentifier("mcp-kind")
    }

    /// **Find a server**, over the official MCP Registry: Return, or a short pause after typing, asks the hub.
    private var search: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(IconMetrics.symbol(14)).foregroundStyle(FleetStyle.muted)
                .accessibilityHidden(true)
            TextField(text: $model.words, prompt: Text(verbatim: "")) { Text("Find a server") }
                .fieldPlaceholder(Self.example, shows: model.words.isEmpty).fleetField()
                .onSubmit { Task { await model.find(store: store) } }
                .accessibilityIdentifier("mcp-find")
        }
    }

    /// The servers that the hub found, under the field: each with its mark, its title, who publishes it and where it
    /// comes from, and Add, which fills the form below.
    @ViewBuilder private var results: some View {
        if let found = model.found {
            if found.isEmpty {
                Text("No server matches the search.").font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) { ForEach(found) { result($0) } }
                }.frame(maxHeight: Self.results)
            }
        } else if model.finding {
            LoadingLine(String(l10n: "Searching…"))
        }
    }

    private func result(_ server: MCPFound) -> some View {
        HStack(spacing: 0) {
            RowMark {
                Image(systemName: server.isProgram ? "terminal" : "globe").font(IconMetrics.symbol(15))
                    .foregroundStyle(FleetStyle.text)
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(server.title).font(FormMetrics.title).foregroundStyle(FleetStyle.text).lineLimit(1)
                Text(server.line).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
            }
            .help(server.description ?? "")
            Spacer(minLength: 12)
            Button { model.pick(server) } label: {
                Text("Add").padding(.vertical, IconMetrics.reach).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.vertical, -IconMetrics.reach).font(FormMetrics.title)
            .foregroundStyle(FleetStyle.link).disabled(busy)
            .accessibilityIdentifier("mcp-found-\(server.id)")
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }

    /// The Program line, and beside it the version that the hub gave its package: "0.9.0 · PyPI".
    private var program: some View {
        HStack(spacing: 10) {
            label(String(l10n: "Program"))
            TextField(text: $model.draft.command, prompt: Text(verbatim: "")) { Text("Program") }
                .fieldPlaceholder("uvx mcp-server-acme", shows: model.draft.command.isEmpty)
                .fleetField(wrong: !model.draft.command.isEmpty && model.draft.line == nil)
                .accessibilityIdentifier("mcp-command")
                // Return adds a complete form, and asks the hub again for a version that it did not give.
                .onSubmit { if complete && !busy { add() } else { Task { await model.lookUp(store: store) } } }
            if let resolved = model.resolved {
                Text(resolved.words).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1).fixedSize()
                    .textSelection(.enabled).accessibilityIdentifier("mcp-version")
            }
        }
    }

    /// One setting or key of the program: its name at the left (a field of its own in a row that he added), and its
    /// value: a secure field with a lock for a key, which goes into the vault, and a plain field for a setting. A row
    /// whose name the one rule of a secret calls a key's is a key row (`MCPVariable.isKey`).
    @ViewBuilder private func variable(_ row: MCPVariable) -> some View {
        HStack(spacing: 10) {
            if row.named {
                Text(row.name).font(FormMetrics.code).foregroundStyle(FleetStyle.muted).lineLimit(1).truncationMode(.middle)
                    .frame(width: Self.label, alignment: .leading).help(row.about.isEmpty ? row.name : row.about)
            } else {
                TextField(text: binding(\.name, of: row.id), prompt: Text(verbatim: "")) { Text("Name") }
                    .fieldPlaceholder("ACME_REGION", shows: row.name.isEmpty).font(FormMetrics.code)
                    .fleetField(wrong: !row.name.isEmpty && MCP.settingName(row.name) == nil)
                    .frame(width: Self.label)
            }
            if row.isKey {
                keyField(binding(\.value, of: row.id), words: row.name, identifier: "mcp-key-\(row.name)")
            } else {
                let value = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
                TextField(text: binding(\.value, of: row.id), prompt: Text(verbatim: "")) { Text(verbatim: row.name) }
                    .fleetField(wrong: !value.isEmpty && !MCP.plainValue(value))
                    .onSubmit { if complete && !busy { add() } }
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// **A key's field**, of a program's key row and of a remote server's key: a secure field with a lock, whose value
    /// goes into the central vault and never into `team.json`; an orange edge while it holds a key that the vault
    /// refuses.
    private func keyField(_ value: Binding<String>, words: String, identifier: String) -> some View {
        let key = value.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return SecureField(text: value, prompt: Text(verbatim: "")) { Text(verbatim: words) }
            .padding(.trailing, 18)
            .fleetField(wrong: !key.isEmpty && !MCP.isKeyValue(key))
            .overlay(alignment: .trailing) {
                Image(systemName: "lock.fill").font(IconMetrics.symbol(11)).foregroundStyle(FleetStyle.muted)
                    .padding(.trailing, 10).allowsHitTesting(false).accessibilityHidden(true)
            }
            .onSubmit { if complete && !busy { add() } }
            .accessibilityIdentifier(identifier)
    }

    /// One field of a row, through the model, which forgets a key's vault step when its value changes.
    private func binding(_ field: WritableKeyPath<MCPVariable, String>, of id: UUID) -> Binding<String> {
        Binding(get: { model.draft.variables.first { $0.id == id }?[keyPath: field] ?? "" },
                set: { model.set(field, to: $0, of: id) })
    }

    private func label(_ words: String) -> some View {
        Text(words).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).frame(width: Self.label, alignment: .leading)
    }

    private func field(_ label: String, _ hint: String, text: Binding<String>, identifier: String) -> some View {
        HStack(spacing: 10) {
            self.label(label)
            TextField(text: text, prompt: Text(verbatim: "")) { Text(hint) }
                .fieldPlaceholder(hint, shows: text.wrappedValue.isEmpty).fleetField()
                .accessibilityIdentifier(identifier).onSubmit { if complete && !busy { add() } }
        }
    }
}

/// **The mark and Sign in again on the row of a server whose access ended** (the owner's "Yes, all three" and "Row and
/// Needs you", 15 November 2026): the warning mark with its reason behind it, and the Connect of the form
/// (`MCPAdding.signInAgain`), whose busy and message lines stand over the list. Settings › Apps › MCP servers gives it
/// to its rows (`AccessSettings.accessory`).
struct MCPSignInAgain: View {
    let store: FleetStore
    let model: MCPAdding
    /// The server's name at the hub, and its title for the busy line.
    let name: String
    let title: String
    let reason: MCPSignIn

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").font(IconMetrics.symbol(13)).foregroundStyle(.orange)
                .help(words).accessibilityLabel(words)
            Button("Sign in again") { Task { await model.signInAgain(name, title: title, store: store) } }
                .buttonStyle(FleetOutlineButtonStyle()).disabled(!model.canOpen(store))
                .accessibilityIdentifier("mcp-sign-in-again-\(name)")
        }
    }

    /// The reason behind the mark: the hub's own words of an access that ended (else that it has no connection), that
    /// it has no connection, or when its access ends.
    private var words: String {
        switch reason {
        case .ended(let said): said ?? String(l10n: "Not connected")
        case .notConnected: String(l10n: "Not connected")
        case .ends(let at): String(l10n: "Valid until \(fleetComingTime(at, now: store.state?.time ?? at)).")
        }
    }
}
