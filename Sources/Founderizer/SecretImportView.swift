import AppKit
import FleetCore
import FleetImport
import SwiftUI
import UniformTypeIdentifiers

/// **Import** (Settings › Secrets, an outline button beside Add secret; the owner's yes of 11 November 2026 to its
/// pictures, with a Delete export file button and the two real logos): secrets from another password manager's export
/// file, Bitwarden's or 1Password's, into the fleet's vault. It is a setup's wizard, one step on a page and Back at the
/// page's top left (`SetupPage`, `SetupStep`):
///
///   1. **Where are your secrets now?** Bitwarden or 1Password, each "From an export file".
///   2. **Export your Bitwarden vault** (or 1Password data), in three numbered steps over Choose file.
///   3. **Enter the file password**, only for a Bitwarden file that has one.
///   4. **Choose what to import**: each item with a checkbox at its right, ticked except what the fleet's list has
///      already, one line for what is not imported, and Import N secrets.
///   5. **N secrets imported**, with Delete export file and Done.
///
/// The file is read in this process, once (`SecretImport`, the `FleetImport` target), with no program of a vendor, no
/// network and no file of its own. The values are in this view's state only: each is sealed to the central vault's key
/// and saved as Add secret saves one (`SecretEntryView.register`, then the vault's intake), and no agent gets it: the
/// owner gives each secret from its row. They are cleared when the import ends, at Back and when the view goes away. No
/// value reaches a log, a command argument, an environment variable or a temporary file.
struct SecretImportView: View {
    @Bindable var store: FleetStore
    /// The references that the import saved, or none: the Secrets page then reads its list again and marks them.
    let onDone: ([String]) -> Void

    private typealias Page = SecretImportFlow.Page
    /// The page and what runs on it (`SecretImportFlow`): one value, so Back and the end of a read or of an import never
    /// meet on two pages.
    @State private var flow = SecretImportFlow()
    private var page: Page { flow.page }
    private var busy: Bool { flow.busy }
    @State private var vendor = SecretImport.Vendor.bitwarden
    @State private var file: URL?
    /// The file's own password, until it has opened the file or the owner went back.
    @State private var password = ""
    @State private var reading: SecretImport?
    @State private var chosen: Set<Int> = []
    /// The titles that the fleet's list had when the file was read: such a row starts unchecked. And how many secrets it
    /// had, for the room that is left in it.
    @State private var known: Set<String> = []
    /// The variable names of the list's API keys. The list takes no second key of one name (the owner, 13 November
    /// 2026), so such a row of the file cannot be ticked: Add secret replaces the value of the key that is there.
    @State private var knownKeys: Set<String> = []
    /// The references of each title that the fleet's list has, for the comparison of a value.
    @State private var references: [String: [String]] = [:]
    /// The rows of a 1Password file whose title the list has already, and whose value is not the one that the fleet
    /// holds under it ("Changed in 1Password"), as the hub's salted fingerprints say. No value leaves the Mac.
    @State private var changed: Set<Int> = []
    @State private var comparing: Task<Void, Never>?
    @State private var catalogCount = 0
    @State private var message: String?
    /// The central vault's key, read as the import starts and again at Import; nil while the vault does not answer.
    @State private var central: String?
    private typealias Pending = SecretImportRows.Pending
    /// What came of each chosen row (`SecretImportRows`): on its way with its sealed copy, saved, or refused.
    @State private var rows = SecretImportRows()
    private var saved: [Int: String] { rows.saved }
    private var failed: [Int: String] { rows.failed }
    /// The rows of this import that are done (in the vault, or refused), of `importTotal`: the count in the importing
    /// step's moving title (the owner, 13 November 2026: "show some sort of progress bar there, otherwise it looks
    /// stuck!", his yes to a mark of progress inside that step).
    @State private var importDone = 0
    @State private var importTotal = 0
    @State private var deleted = false
    @State private var hub: URL
    @State private var database: String?

    init(store: FleetStore, onDone: @escaping ([String]) -> Void) {
        self.store = store; self.onDone = onDone
        _hub = State(initialValue: store.hub); _database = State(initialValue: store.state?.db)
    }

    /// The hub and the generation of this view, while the store still shows them and its reading is current.
    private var context: (hub: URL, db: String)? {
        guard let database, store.hub == hub, store.state?.db == database, store.writesNow, SecretEntryView.isOffered(by: store) else { return nil }
        return (hub, database)
    }

    private var room: Int { max(0, LoginSecret.maxCatalog - catalogCount) }

    var body: some View {
        SetupPage(back: { if flow.showsBack { SetupBack { back() }.keyboardShortcut(.cancelAction) } }) {
            switch page {
            case .source: sourceStep
            case .export: exportStep
            case .password: passwordStep
            case .choose: chooseStep
            case .importing:
                SetupStep(title: String(l10n: "Importing \(importDone) of \(Self.words(importTotal))"), waits: true) {
                    IconTile(symbol: "square.and.arrow.down", size: SetupMetrics.mark).accessibilityHidden(true)
                } content: { EmptyView() }
            case .done: doneStep
            }
        }
        .task { await readVaultKey() }
        .onDisappear { clear() }
    }

    // MARK: the steps

    private var sourceStep: some View {
        SetupStep(title: String(l10n: "Where are your secrets now?")) {
            IconTile(symbol: "square.and.arrow.down", size: SetupMetrics.mark).accessibilityHidden(true)
        } content: {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 2), spacing: 14) {
                SetupChoice(title: "Bitwarden", line: String(l10n: "From an export file"), mark: { VaultBrandMark(vendor: .bitwarden) },
                            choose: { open(.bitwarden) }).accessibilityIdentifier("import-bitwarden")
                SetupChoice(title: "1Password", line: String(l10n: "From an export file"), mark: { VaultBrandMark(vendor: .onePassword) },
                            choose: { open(.onePassword) }).accessibilityIdentifier("import-1password")
            }
        }
    }

    private var exportStep: some View {
        SetupStep(title: vendor == .bitwarden ? String(l10n: "Export your Bitwarden vault") : String(l10n: "Export your 1Password data")) {
            VaultBrandMark(vendor: vendor, size: SetupMetrics.mark)
        } content: {
            SetupSteps(vendor == .bitwarden ? Self.bitwardenSteps : Self.onePasswordSteps)
            if let message { SetupWarning(message) }
            Button("Choose file") { pickFile() }.buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .disabled(busy).accessibilityIdentifier("import-choose-file")
        }
    }

    private var passwordStep: some View {
        SetupStep(title: String(l10n: "Enter the file password")) { VaultBrandMark(vendor: vendor, size: SetupMetrics.mark) } content: {
            SetupSecureField(placeholder: String(l10n: "File password"), text: $password) { openLocked() }
                .accessibilityIdentifier("import-password")
            if let message { SetupWarning(message) }
            Button("Open") { openLocked() }.buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .disabled(busy || password.isEmpty)
        }
    }

    @ViewBuilder private var chooseStep: some View {
        if let reading {
            // **The list at a form's width, under the manager's logo, and Import always in view** (the owner, 13
            // November 2026: "Build all four"): at the VPS page's 540 pt each long name was cut where the names differ,
            // the page had no mark where every other page of the import has one, and Import stood under the last row.
            SetupStep(title: String(l10n: "Choose what to import"), width: FormMetrics.formWidth) {
                VaultBrandMark(vendor: vendor, size: SetupMetrics.mark)
            } content: {
                FormSection(lazy: true) {
                    if reading.rows.isEmpty { FormEmpty("Nothing to import", symbol: "key") }
                    ForEach(reading.rows) { row in pickRow(row) }
                }
                if let line = reading.skippedLine { Text(line).foregroundStyle(FleetStyle.muted) }
                SetupAction {
                    if chosen.count > room {
                        SetupWarning(String(l10n: "The list has room for \(room) more secrets. Uncheck \(chosen.count - room)."))
                    } else if let message { SetupWarning(message) }
                    Button("Import \(Self.words(chosen.count))") { Task { await importChosen() } }
                        .buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .disabled(busy || chosen.isEmpty || chosen.count > room || context == nil).accessibilityIdentifier("import-save")
                }
            }
        }
    }

    /// One item, as a row of the Secrets list draws a secret (its kind's tile, its name, its kind), with a checkbox at its
    /// right. A row that the vaults cannot read as it is says why, in Add secret's words, and cannot be ticked. A row
    /// that the list has says "In Founderizer already", or "Changed in 1Password" when its value differs, after its
    /// kind; the vault's name stands at the right. An API key whose variable name a key of the list has cannot be
    /// ticked (`isHeldKey`): the list takes no second key of one name.
    private func pickRow(_ row: SecretImport.Row) -> some View {
        let secret = row.secret
        let kind = secret.kind == .login ? String(l10n: "Login") : String(l10n: "API key")
        let isChanged = row.problem == nil && changed.contains(row.id)
        // **The kind is its tile's, with the word on hover** (the owner, 13 November 2026: "Build all four"): "API key"
        // under each of 40 names told nothing. A second line only for news.
        let detail = row.problem ?? (isChanged || !known.contains(secret.title) ? nil : String(l10n: "In Founderizer already"))
        return ImportRow(title: secret.title, monospaced: secret.kind == .apiKey, kind: kind, detail: detail, problem: row.problem != nil,
                         changed: isChanged, vault: row.vault,
                         symbol: secret.kind == .login ? "person.badge.key" : "key.horizontal",
                         on: Binding(get: { chosen.contains(row.id) },
                                     set: { on in if on { chosen.insert(row.id) } else { chosen.remove(row.id) } }),
                         locked: busy || isHeldKey(secret))
            .accessibilityIdentifier("import-row-\(row.id)")
    }

    /// An API key of the file whose variable name a key of the list has: the list takes no second one, so its row
    /// keeps its words ("In Founderizer already", or the mark of a changed value) and cannot be ticked.
    private func isHeldKey(_ secret: LoginSecret) -> Bool { secret.kind == .apiKey && knownKeys.contains(secret.title) }

    private var doneStep: some View {
        SetupStep(title: failed.isEmpty ? (saved.count == 1 ? String(l10n: "1 secret imported") : String(l10n: "\(saved.count) secrets imported"))
                  : String(l10n: "\(saved.count) of \(chosen.count) imported")) {
            IconTile(symbol: failed.isEmpty ? "checkmark" : "exclamationmark.triangle", size: SetupMetrics.mark).accessibilityHidden(true)
        } content: {
            if !failed.isEmpty {
                FormSection {
                    ForEach(failed.keys.sorted(), id: \.self) { index in
                        FormRow(reading?.rows[index].secret.title ?? "", symbol: "exclamationmark.circle", warning: failed[index])
                    }
                }
                Button("Try again") { Task { await importChosen() } }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(busy || context == nil).accessibilityIdentifier("import-retry")
            }
            SetupAction {
            if let message { SetupWarning(message) }
            Text(deleted ? "The export file is deleted." : "The export file still holds your secrets.")
                .foregroundStyle(deleted ? FleetStyle.muted : FleetStyle.text)
            HStack(spacing: 8) {
                if deleted {
                    Button("Done") { finish() }.buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("import-done")
                } else {
                    Button("Delete export file") { deleteFile() }.buttonStyle(FleetPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                        .disabled(busy).accessibilityIdentifier("import-delete-file")
                    Button("Done") { finish() }.buttonStyle(FleetOutlineButtonStyle()).disabled(busy)
                        .accessibilityIdentifier("import-done")
                }
            }
            }
        }
    }

    // MARK: the steps' words

    /// What to do in each manager, in its own words (Bitwarden: Tools › Export, and Settings › Export data of Secrets
    /// Manager; 1Password: File › Export, then 1PUX or CSV). The first step names the page of the manager's own help.
    static let bitwardenSteps = [String(l10n: "In [Bitwarden](https://bitwarden.com/help/export-your-data/), open Tools › Export. For Secrets Manager: Settings › Export data."),
                                 String(l10n: "Choose .json, or .json (Encrypted) with Password protected."),
                                 String(l10n: "Save the file on this Mac.")]
    static let onePasswordSteps = [String(l10n: "In [1Password](https://support.1password.com/export/), choose File › Export, then your account."),
                                   String(l10n: "Choose 1PUX, or CSV."),
                                   String(l10n: "Save the file on this Mac.")]

    static func words(_ count: Int) -> String { count == 1 ? String(l10n: "1 secret") : String(l10n: "\(count) secrets") }

    // MARK: what the steps do

    private func open(_ chosenVendor: SecretImport.Vendor) {
        guard flow.open() else { return }
        vendor = chosenVendor; message = nil
    }

    /// Back, also while the file is read or an import gets ready: what runs then ends with nothing changed
    /// (`SecretImportFlow.back`).
    private func back() {
        guard let left = flow.back() else { return }
        message = nil
        switch left {
        case .source: clear(); onDone([])
        case .password: password = ""
        case .choose: comparing?.cancel(); reading = nil; chosen = []; changed = []
        case .export, .importing, .done: break
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = vendor == .bitwarden ? [.json] : [.commaSeparatedText, UTType(filenameExtension: "1pux") ?? .data]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        file = url
        Task { await read(url, password: nil) }
    }

    private func openLocked() {
        guard let file, !password.isEmpty else { return }
        Task { await read(file, password: password) }
    }

    /// Reads the file away from the main thread, then the fleet's list, so that a row that the list has starts unticked.
    private func read(_ url: URL, password given: String?) async {
        guard let run = flow.startRead() else { return }
        message = nil
        let chosenVendor = vendor
        let result = await Task.detached { () -> Result<SecretImport, SecretImport.Failure> in
            do { return .success(try SecretImport.read(url, vendor: chosenVendor, password: given)) }
            catch let failure as SecretImport.Failure { return .failure(failure) }
            catch { return .failure(.unreadable) }
        }.value
        // a Back while the file was read: this read ends with nothing changed
        guard flow.reads(run) else { return }
        switch result {
        case .failure(.password(let wrong)):
            message = wrong ? SecretImport.Failure.password(wrong: true).errorDescription : nil
            flow.endRead(run, at: .password)
        case .failure(let failure):
            message = failure.errorDescription
            flow.endRead(run, at: .export)
        case .success(let made):
            var catalog: [String: TeamLogin]?
            if let context { catalog = try? await HubClient().team(hub: context.hub, database: context.db).logins }
            guard flow.endRead(run, at: .choose) else { return }
            password = ""
            if let catalog {
                known = Set(catalog.values.map(\.name)); catalogCount = catalog.count
                knownKeys = Set(catalog.values.filter(\.isAPIKey).map(\.name))
                references = Dictionary(grouping: catalog.keys.sorted()) { catalog[$0]?.name ?? "" }
            } else {
                known = []; knownKeys = []; catalogCount = 0; references = [:]
            }
            reading = made
            chosen = Set(made.rows.filter { $0.problem == nil && !known.contains($0.secret.title) }.map(\.id))
            message = nil
            changed = []
            comparing?.cancel()
            comparing = Task { await compare(made) }
        }
    }

    /// **Changed in 1Password**: for each row of a 1Password file whose title the fleet's list has already, the
    /// fingerprints of its value with the salts of each secret of that title (`GET /ui/secrets/salts`), and the hub's
    /// answer whether it holds that value (`GET /ui/secrets/same`). Only salted fingerprints go to the hub, as Add
    /// secret sends them. A row whose value has no fingerprint (shorter than 8 characters), a hub without the feature
    /// and a hub that does not answer show nothing new. The row stays unticked as every row that the list has.
    private func compare(_ made: SecretImport) async {
        guard made.vendor == .onePassword, let context,
              store.state?.ui_features?.contains(SecretImport.compareFeature) == true else { return }
        let client = HubClient()
        for row in made.rows where row.problem == nil && known.contains(row.secret.title) {
            var answers: [Bool?] = []
            for reference in references[row.secret.title] ?? [] {
                guard !Task.isCancelled else { return }
                guard let salts = try? await client.secretSalts(hub: context.hub, database: context.db, login: reference),
                      let value = try? row.secret.value(),
                      let prints = try? SecretFingerprint.of(value, salts: salts), SecretFingerprint.areValid(prints),
                      let same = try? await client.secretSame(hub: context.hub, database: context.db, login: reference,
                                                               fingerprints: prints)
                else { answers.append(nil); continue }
                answers.append(same)
            }
            guard !Task.isCancelled, reading == made else { return }
            if SecretImport.isChanged(answers) { changed.insert(row.id) }
        }
    }

    /// The central vault's key, as Add secret reads it: the key that this Mac pinned at Set up, while the hub names it.
    private func readVaultKey() async {
        guard let context, store.state?.ui_features?.contains(CentralVault.feature) == true,
              let reading = try? await VaultClient().reading(hub: context.hub, database: context.db), let fleet = reading.fleetID else {
            central = nil; return
        }
        central = reading.trusted(pin: CentralVaultPins.recipient(hub: context.hub, fleet: fleet))
    }

    /// Each chosen row once, as Add secret saves one: sealed to the vault's key, registered with the hub (its
    /// fingerprints and its catalog entry), then taken by the central vault. A row that failed keeps its reference and
    /// its sealed copy, so Try again goes on from the step that failed and never makes a second secret of it.
    ///
    /// A hub with `secrets_import` registers all the rows in one command and one commit, after the salts of each
    /// reference; then the central vault takes them, `lanes` at a time. An older hub gets each row's two steps one row
    /// after the other, as before. An import of 143 keys took 9 minutes one row at a time (the owner, 13 November 2026:
    /// "it needs to be much faster!!").
    ///
    /// The rows go on from local values: the view can go away while the import runs (`clear()` empties `pending`), and
    /// a row that the hub registered must still reach the vault, else it stays in the list with no value.
    private func importChosen() async {
        guard !busy, let reading else { return }
        guard !Self.running else {
            message = String(l10n: "An import runs already. Try again when it has ended."); return
        }
        guard let run = flow.startImport() else { return }
        message = nil; Self.running = true
        defer { Self.running = false; flow.importEnds(run) }
        await readVaultKey()
        // a Back while the vault's key was read: nothing was sent, and nothing more is
        guard flow.prepares(run) else { return }
        guard let central, let context else {
            message = String(l10n: "Founderizer Vault does not answer. Nothing was sent. Try again in a moment."); return
        }
        // The room that the list has now: a row that the hub registered before is in it already.
        let team = try? await HubClient().team(hub: context.hub, database: context.db)
        guard flow.prepares(run) else { return }
        guard let catalog = team?.logins else {
            message = String(l10n: "The hub did not answer. Nothing was sent. Try again in a moment."); return
        }
        let rows = reading.rows.filter { chosen.contains($0.id) && saved[$0.id] == nil }
        // From here the import goes on to its end, also when the page goes (`clear`): Back no longer shows.
        flow.importBegins(run)
        self.rows.newTry()
        importDone = 0; importTotal = rows.count
        catalogCount = catalog.count
        var left = room
        var steps: [ImportStep] = []
        // The titles that the list has now and did not have when the file was read: another import saved those rows
        // since (one of the same file, which ended while this page waited), and a login would go in a second time.
        let since = Set(catalog.values.map(\.name)).subtracting(known)
        for row in rows {
            if var step = self.rows.pending(row.id) {
                // The hub took it in an earlier try whose answer was lost: it is in the list, and only its intake is left.
                if !step.registered, catalog[step.reference] != nil { step.registered = true; self.rows.registered(row.id) }
                if step.registered { steps.append(ImportStep(row: row, step: step)); continue }
            } else if since.contains(row.secret.title) {
                refuse(row.id, String(l10n: "In Founderizer already")); continue
            }
            guard left > 0 else {
                refuse(row.id, String(l10n: "The list has \(LoginSecret.maxCatalog) secrets and takes no more.")); continue
            }
            if self.rows.pending(row.id) == nil {
                do {
                    self.rows.seal(row.id, Pending(reference: "bws://\(UUID().uuidString.lowercased())",
                                                   sealed: try AgeSeal.seal(try row.secret.value(), to: central)))
                } catch {
                    refuse(row.id, String(l10n: "Founderizer could not seal it for the vault. Nothing was sent.")); continue
                }
            }
            left -= 1
            if let step = self.rows.pending(row.id) { steps.append(ImportStep(row: row, step: step)) }
        }
        if store.state?.ui_features?.contains(SecretCommand.importFeature) == true {
            let ready = await registerAll(steps.filter { !$0.step.registered }, hub: context.hub, database: context.db)
            await intakeAll(steps.filter(\.step.registered) + ready, hub: context.hub, database: context.db)
        } else {
            for var item in steps {
                if !item.step.registered {
                    do {
                        try await SecretEntryView.register(item.step.reference, title: item.row.secret.title, kind: item.row.secret.kind,
                                                           variable: item.row.secret.variable,
                                                           address: SecretCommand.address(for: item.row.secret, features: store.state?.ui_features),
                                                           value: try item.row.secret.value(),
                                                           hub: context.hub, database: context.db, installation: store.installation)
                    } catch { refuse(item.row.id, Self.reason(error)); continue }
                    item.step.registered = true; self.rows.registered(item.row.id)
                }
                await intakeAll([item], hub: context.hub, database: context.db)
            }
        }
    }

    /// One row of an import on its way: the row, with its reference and its sealed copy, in a local value.
    private struct ImportStep {
        let row: SecretImport.Row
        var step: Pending
    }

    /// Requests of one import at the same time: four, so that the app's other reads of the hub keep their connections.
    private static let lanes = 4

    /// Whether an import runs in this app. An import goes on to its end after its page closed, and a second one of the
    /// same file would then register again each row that the first one has not registered yet: a login can be in the
    /// list two times. So a second import waits for the first.
    private static var running = false

    /// One row that is done with no value in the vault: its reason, and one more in the step's count.
    private func refuse(_ row: Int, _ reason: String) {
        rows.refuse(row, reason); importDone += 1
    }

    /// The hub step of these rows in one command (feature `secrets_import`): the salts of each reference, `lanes` at a
    /// time, then the fingerprints of each value here, and one import with them all. Returns the rows that the hub
    /// took, registered. A row that the hub refuses, whose salts did not come, or that the app cannot send keeps its
    /// reference and its sealed copy for Try again, and the others go on.
    private func registerAll(_ items: [ImportStep], hub: URL, database: String) async -> [ImportStep] {
        var salts: [Int: SecretSalts] = [:]
        let client = HubClient()
        await withTaskGroup(of: (Int, SecretSalts?, String?).self) { group in
            var next = items.map { ($0.row.id, $0.step.reference) }.makeIterator()
            for _ in 0..<Self.lanes {
                guard let (id, reference) = next.next() else { break }
                group.addTask { await Self.salts(of: reference, row: id, client: client, hub: hub, database: database) }
            }
            for await (id, got, problem) in group {
                if let got { salts[id] = got } else { refuse(id, problem ?? String(l10n: "The hub did not answer.")) }
                if let (id, reference) = next.next() {
                    group.addTask { await Self.salts(of: reference, row: id, client: client, hub: hub, database: database) }
                }
            }
        }
        var sent: [ImportStep] = [], entries: [SecretImportEntry] = []
        for item in items {
            guard let got = salts[item.row.id] else { continue }
            let secret = item.row.secret
            do {
                let entry = SecretImportEntry(login: item.step.reference, title: secret.title, kind: secret.kind, variable: secret.variable,
                                              address: SecretCommand.address(for: secret, features: store.state?.ui_features),
                                              fingerprints: try SecretFingerprint.of(try secret.value(), salts: got))
                guard SecretCommand.isValid(entry) else {
                    refuse(item.row.id, String(l10n: "Founderizer cannot send this item: its name, kind or variable is not one that the list takes."))
                    continue
                }
                entries.append(entry); sent.append(item)
            } catch { refuse(item.row.id, Self.reason(error)) }
        }
        guard !entries.isEmpty else { return [] }
        do {
            let answers = try await SecretsClient().importAll(hub: hub, database: database, client: store.installation,
                                                              entries: entries)
            var took: [ImportStep] = []
            for (item, answer) in zip(sent, answers) {
                if let answer { refuse(item.row.id, answer); continue }
                var done = item
                done.step.registered = true; rows.registered(item.row.id)
                took.append(done)
            }
            return took
        } catch {
            for item in sent { refuse(item.row.id, Self.reason(error)) }
            return []
        }
    }

    /// The central vault takes these rows, `lanes` at a time. A row that it took is saved; one that it did not take
    /// keeps its reference and its sealed copy for Try again, under the same reference.
    private func intakeAll(_ items: [ImportStep], hub: URL, database: String) async {
        let client = VaultClient(), installation = store.installation
        await withTaskGroup(of: (Int, String, String?).self) { group in
            var next = items.map { ($0.row.id, $0.step.reference, $0.step.sealed) }.makeIterator()
            for _ in 0..<Self.lanes {
                guard let (id, reference, sealed) = next.next() else { break }
                group.addTask {
                    await Self.intake(reference, sealed, row: id, client: client, hub: hub, database: database, installation: installation)
                }
            }
            for await (id, reference, problem) in group {
                if let problem {
                    refuse(id, problem)
                } else {
                    rows.save(id, reference: reference); importDone += 1
                }
                if let (id, reference, sealed) = next.next() {
                    group.addTask {
                        await Self.intake(reference, sealed, row: id, client: client, hub: hub, database: database, installation: installation)
                    }
                }
            }
        }
        let accepted = Set(items.compactMap { saved[$0.row.id] })
        await GrantSigning.afterIntake(accepted, store: store, hub: hub, database: database)
    }

    /// One reference's salts, for a task of `registerAll`: the row with its salts, or with the reason that it has none.
    private nonisolated static func salts(of reference: String, row: Int, client: HubClient, hub: URL,
                                          database: String) async -> (Int, SecretSalts?, String?) {
        do { return (row, try await client.secretSalts(hub: hub, database: database, login: reference), nil) }
        catch { return (row, nil, reason(error)) }
    }

    /// One row into the central vault, for a task of `intakeAll`: the row and its reference, and nil or the reason
    /// that it is not there.
    private nonisolated static func intake(_ reference: String, _ sealed: String, row: Int, client: VaultClient, hub: URL,
                                           database: String, installation: String) async -> (Int, String, String?) {
        do {
            _ = try await client.intake(hub: hub, database: database, client: installation, login: reference, ciphertext: sealed)
            return (row, reference, nil)
        } catch { return (row, reference, reason(error)) }
    }

    private nonisolated static func reason(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(l10n: "The hub did not answer.")
    }

    /// Deletes the export file itself, not into the Trash: it holds the owner's secrets.
    private func deleteFile() {
        guard let file else { return }
        do { try FileManager.default.removeItem(at: file); deleted = true; message = nil }
        catch { message = String(l10n: "Founderizer could not delete the file. Delete it in Finder, and empty the Trash.") }
    }

    private func finish() {
        let references = saved.keys.sorted().compactMap { saved[$0] }
        clear()
        onDone(references)
    }

    /// No value stays when the import ends or goes: the rows, the password and the sealed copies.
    private func clear() { comparing?.cancel(); reading = nil; password = ""; chosen = []; rows.dropSealed(); changed = [] }
}

/// **The import's page and what runs on it, as one value** (`SecretImportView`): the page, and nothing, a read of the
/// file, an import that gets ready (the vault's key and the list read again) or an import on its way, each read and
/// each import with its own number. Back stands on every page before the import's own, also while a read or an import
/// gets ready: it leaves the page and ends that work, whose end then changes nothing, where Back once wiped the read
/// rows under a read or an import that went on and put its page over the one that Back showed. Once an import is on
/// its way it goes on to its end, and Back does not stand.
struct SecretImportFlow: Equatable {
    enum Page: Equatable { case source, export, password, choose, importing, done }
    enum Work: Equatable { case idle, reading(Int), preparing(Int), importing(Int) }
    private(set) var page = Page.source
    private(set) var work = Work.idle
    private var count = 0

    var busy: Bool { work != .idle }
    var showsBack: Bool { page != .importing && page != .done }

    /// A manager chosen on the first page.
    mutating func open() -> Bool {
        guard page == .source, !busy else { return false }
        page = .export
        return true
    }

    /// Back: the page that it left, or nil where Back does not stand. A read, or an import that gets ready, ends.
    mutating func back() -> Page? {
        guard showsBack else { return nil }
        if case .importing = work { return nil }
        let left = page
        work = .idle
        switch page {
        case .source: break
        case .export: page = .source
        case .password, .choose: page = .export
        case .importing, .done: return nil
        }
        return left
    }

    /// A read of the file starts: its number, or nil while something runs.
    mutating func startRead() -> Int? {
        guard !busy, page == .export || page == .password else { return nil }
        count += 1
        work = .reading(count)
        return count
    }

    /// The read `run` is still the one that runs: no Back came.
    func reads(_ run: Int) -> Bool { work == .reading(run) }

    /// The read `run` ends on `next`; false when a Back ended it, and nothing changes then.
    @discardableResult mutating func endRead(_ run: Int, at next: Page) -> Bool {
        guard reads(run) else { return false }
        work = .idle
        page = next
        return true
    }

    /// Import or Try again: its number, or nil while something runs.
    mutating func startImport() -> Int? {
        guard !busy, page == .choose || page == .done else { return nil }
        count += 1
        work = .preparing(count)
        return count
    }

    /// The import `run` still gets ready: no Back came.
    func prepares(_ run: Int) -> Bool { work == .preparing(run) }

    /// The import `run` is on its way, on its own page.
    mutating func importBegins(_ run: Int) {
        guard prepares(run) else { return }
        work = .importing(run)
        page = .importing
    }

    /// The import `run` ended: on its last page when it was on its way, else where it got ready.
    mutating func importEnds(_ run: Int) {
        switch work {
        case .importing(run): work = .idle; page = .done
        case .preparing(run): work = .idle
        default: break
        }
    }
}

/// **What came of each chosen row of an import**, by the row's number (`SecretImportView`): on its way, with its
/// reference and its value sealed to the vault's key (and the reason of its last try, when it failed), saved under its
/// reference, or refused with no sealed copy. One state for each row, so a row is never saved and on its way at once. A
/// row on its way goes again from its sealed copy at Try again, under the same reference.
struct SecretImportRows: Equatable {
    struct Pending: Equatable {
        let reference: String
        let sealed: String
        var registered = false
    }
    enum Outcome: Equatable { case sealed(Pending, refused: String?), saved(String), refused(String) }
    private(set) var outcomes: [Int: Outcome] = [:]

    func pending(_ row: Int) -> Pending? {
        if case .sealed(let pending, _)? = outcomes[row] { return pending }
        return nil
    }
    var saved: [Int: String] {
        outcomes.compactMapValues { if case .saved(let reference) = $0 { reference } else { nil } }
    }
    var failed: [Int: String] {
        outcomes.compactMapValues { outcome in
            switch outcome {
            case .sealed(_, let refused): refused
            case .refused(let reason): reason
            case .saved: nil
            }
        }
    }

    mutating func seal(_ row: Int, _ pending: Pending) { outcomes[row] = .sealed(pending, refused: nil) }

    mutating func registered(_ row: Int) {
        guard case .sealed(var pending, let refused)? = outcomes[row] else { return }
        pending.registered = true
        outcomes[row] = .sealed(pending, refused: refused)
    }

    /// The row did not get into the vault: it keeps its sealed copy, when it has one, for Try again.
    mutating func refuse(_ row: Int, _ reason: String) {
        if case .sealed(let pending, _)? = outcomes[row] {
            outcomes[row] = .sealed(pending, refused: reason)
        } else {
            outcomes[row] = .refused(reason)
        }
    }

    mutating func save(_ row: Int, reference: String) { outcomes[row] = .saved(reference) }

    /// A new try: the reasons of the last one go, and the sealed copies stay.
    mutating func newTry() {
        outcomes = outcomes.compactMapValues { outcome in
            switch outcome {
            case .sealed(let pending, _): .sealed(pending, refused: nil)
            case .refused: nil
            case .saved: outcome
            }
        }
    }

    /// No sealed copy stays when the import ends or goes; the saved references do.
    mutating func dropSealed() {
        outcomes = outcomes.filter { if case .sealed = $0.value { false } else { true } }
    }
}

/// One item of the file: the Secrets list's row (its kind's tile, its name, its kind) with a checkbox at its right.
private struct ImportRow: View {
    let title: String
    let monospaced: Bool
    /// "API key" or "Login": its tile shows it, and the word is on the tile's hover.
    let kind: String
    /// The second line, only for news: why it cannot be imported, or "In Founderizer already".
    let detail: String?
    let problem: Bool
    /// "Changed in 1Password" as its second line, in the text's own colour (the owner's yes of 12 November 2026 to its
    /// picture, which had the kind before it).
    let changed: Bool
    /// The name of the 1Password vault that holds the item, at the right in muted text; nil for a file that names none.
    let vault: String?
    let symbol: String
    @Binding var on: Bool
    let locked: Bool
    @Environment(\.stepText) private var stepText

    var body: some View {
        let titleFont = FormMetrics.onStep(stepText, weight: .medium) ?? FormMetrics.title
        let detailFont = FormMetrics.onStep(stepText) ?? FormMetrics.detail
        let twoLines = changed || detail != nil
        HStack(spacing: 12) {
            IconTile(symbol: symbol).help(kind)
            VStack(alignment: .leading, spacing: 3) {
                // **Cut in the middle**, where a name is too long for its row: names of one file share their start
                // ("NORTHWIND_PLATFORM_…"), and the end is what tells them apart.
                Text(title).font(monospaced ? titleFont.monospaced() : titleFont).foregroundStyle(FleetStyle.text)
                    .lineLimit(1).truncationMode(.middle)
                if changed {
                    Text("Changed in 1Password").font(detailFont).foregroundStyle(FleetStyle.text).lineLimit(1)
                } else if let detail {
                    Text(detail).font(detailFont)
                        .foregroundStyle(problem ? Color.orange : FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.vertical, twoLines ? 10 : 6).multilineTextAlignment(.leading)
            // The name and its news take the room first, so that the vault's name at the right does not fold them.
            .layoutPriority(1)
            Spacer(minLength: 12)
            if let vault {
                Text(vault).font(detailFont).foregroundStyle(FleetStyle.muted).lineLimit(1).fixedSize()
            }
            Toggle("", isOn: $on).labelsHidden().toggleStyle(FleetCheckboxStyle()).disabled(problem || locked)
                .accessibilityLabel(title).accessibilityHint(kind)
        }
        .padding(.horizontal, FormMetrics.rowInset).frame(minHeight: twoLines ? FormMetrics.twoLineRow : FormMetrics.row)
        .opacity(problem ? 0.7 : 1)
    }
}

/// **The logo of a password manager on a white tile**, as `CloudMark` draws a provider's: its mark in its own colour in
/// the middle of the tile. The mark is the SVG path data of Simple Icons 16.36.0 (CC0; the colours are its own, Bitwarden
/// #175DDC and 1Password #145FE4), drawn by AppKit as a template image, so that the app bundles no image file and reads
/// no network, as `BrandMark` draws a chat app's. The logos are their owners' marks: Founderizer shows them only to name
/// the manager that a file comes from.
struct VaultBrandMark: View {
    let vendor: SecretImport.Vendor
    var size: CGFloat = 34

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.26)
        ZStack {
            tile.fill(Color.white)
            Image(nsImage: Self.image(vendor)).renderingMode(.template).resizable().interpolation(.high)
                .aspectRatio(contentMode: .fit).foregroundStyle(Self.color(vendor)).frame(width: size * 0.65, height: size * 0.65)
        }
        .frame(width: size, height: size).clipShape(tile).accessibilityHidden(true)
    }

    static func color(_ vendor: SecretImport.Vendor) -> Color {
        switch vendor {
        case .bitwarden: Color(red: 0x17 / 255, green: 0x5D / 255, blue: 0xDC / 255)
        case .onePassword: Color(red: 0x14 / 255, green: 0x5F / 255, blue: 0xE4 / 255)
        }
    }

    @MainActor private static func image(_ vendor: SecretImport.Vendor) -> NSImage {
        switch vendor {
        case .bitwarden: bitwarden
        case .onePassword: onePassword
        }
    }

    // simple-icons@16.36.0 icons/bitwarden.svg (SHA-256 024626ec…) and icons/1password.svg (SHA-256 7153e7c2…).
    @MainActor private static let bitwarden = image(path: "M21.722.296A.964.964 0 0 0 21.018 0H2.982a.959.959 0 0 0-.703.296.96.96 0 0 0-.297.702v12c0 .895.174 1.783.523 2.665.349.88.783 1.66 1.3 2.345.517.68 1.132 1.346 1.848 1.993a21.807 21.807 0 0 0 1.98 1.609c.605.427 1.235.83 1.893 1.212.657.381 1.125.638 1.4.772.276.134.5.241.664.311a.916.916 0 0 0 .814 0c.168-.073.389-.177.667-.311.275-.134.743-.394 1.401-.772a25.305 25.305 0 0 0 1.894-1.212A21.891 21.891 0 0 0 18.348 20c.716-.647 1.33-1.31 1.847-1.993s.949-1.463 1.3-2.345c.35-.879.524-1.767.524-2.665V1.001a.95.95 0 0 0-.297-.705zm-2.325 12.815c0 4.344-7.397 8.087-7.397 8.087V2.57h7.397v10.54z")
    @MainActor private static let onePassword = image(path: "M12 0c6.627 0 12 5.373 12 12 0 6.628-5.373 12-12 12S0 18.628 0 12C0 5.373 5.373 0 12 0m-.893 4.86c-.485 0-.727.001-.913.095a.87.87 0 0 0-.378.379c-.094.185-.095.428-.095.912v2.747c0 .12 0 .182.016.238q.02.075.065.138a1 1 0 0 0 .175.162l.695.564c.113.092.17.139.19.194a.22.22 0 0 1 0 .15c-.02.056-.077.102-.19.194l-.695.564a1 1 0 0 0-.175.162.4.4 0 0 0-.065.138 1 1 0 0 0-.016.238v6.019c0 .485 0 .728.095.913a.87.87 0 0 0 .378.378c.186.094.428.094.913.094h1.786c.485 0 .727 0 .913-.094a.87.87 0 0 0 .378-.378c.095-.185.095-.428.095-.913v-2.747c0-.12 0-.182-.016-.238a.4.4 0 0 0-.065-.138 1 1 0 0 0-.175-.162l-.695-.564c-.113-.092-.17-.138-.191-.193a.22.22 0 0 1 0-.152c.02-.055.078-.1.19-.193l.696-.564a1 1 0 0 0 .175-.162.4.4 0 0 0 .065-.138 1 1 0 0 0 .016-.238V6.246c0-.484 0-.727-.095-.912a.87.87 0 0 0-.378-.379c-.186-.094-.428-.094-.913-.094Z")

    private static func image(path: String) -> NSImage {
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24"><path d=""#
            + ChatApps.spacedPath(path) + #""/></svg>"#
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage(systemSymbolName: "key.horizontal", accessibilityDescription: nil) ?? NSImage()
        image.isTemplate = true
        return image
    }
}
