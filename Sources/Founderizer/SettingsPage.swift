import FleetCore
import SwiftUI

/// The sections of the Settings page, in its own sidebar. It takes the place of the hub connection popover and of the
/// Reporting lines, Projects and System status sheets.
///
/// **There is no Access section.** It listed every secret, repository, account and MCP server the fleet holds, each
/// one already a row of its own section here — Secrets, Apps — with the same detail behind it (the owner,
/// 24 October 2026: "there shouldn't even be an Access section, right? it's all done in each specific section!").
///
/// **Nine sections, in the owner's map of 28 October 2026** (D-4, "the whole map"): the servers and his own devices are
/// one section, Servers; they were pages of the main sidebar. The MCP servers are a group of Apps, where the other apps
/// his agents work in are. **The fleet's and this Mac's updates were a tenth, Updates, until 15 November 2026** (the
/// owner: "we can remove the settings > Updates page and move the automatic updates switch to General, where we can
/// also see the current versions"): an update is taken from the sidebar's Update, and General has the rest.
///
/// **Help is the last section since 16 November 2026** (the owner's "Build A", to the picture of Settings › Help with
/// Report a problem and Help improve Founderizer): the two ways to tell Founderizer about a problem, side by side. The
/// switch of error reports was a group of General until then.
enum SettingsTab: String, CaseIterable, Hashable {
    case general, servers, backup, status, stats, secrets, knowledge, apps, people, team, help

    /// A section by its name, also by the names of the pages that became parts of a section: `mcps` is Apps,
    /// `updates` and `subscription`, which are gone, General, and `devices` Servers.
    static func named(_ name: String) -> SettingsTab? {
        switch name {
        case "mcps": .apps
        case "updates", "subscription": .general
        case "devices": .servers
        default: SettingsTab(rawValue: name)
        }
    }

    var title: String {
        switch self {
        case .general: String(l10n: "General")
        case .servers: String(l10n: "Servers")
        case .backup: String(l10n: "Backup")
        case .secrets: String(l10n: "Secrets")
        case .knowledge: String(l10n: "Knowledge")
        case .apps: String(l10n: "Apps")
        case .people: String(l10n: "People")
        case .team: String(l10n: "Reporting lines")
        case .status: String(l10n: "System status")
        case .stats: String(l10n: "Stats")
        case .help: String(l10n: "Help")
        }
    }

    /// One symbol for each section, and none that another place of the window has: General's gear was the Settings
    /// row's own, and Apps' grid was the Dashboard's.
    var symbol: String {
        switch self {
        case .general: "switch.2"
        case .servers: "server.rack"
        case .backup: "clock.arrow.circlepath"
        case .secrets: "key"
        case .knowledge: "books.vertical"
        case .apps: "puzzlepiece.extension"
        case .people: "person.crop.circle"
        case .team: "arrow.triangle.branch"
        case .status: "waveform.path.ecg"
        case .stats: "chart.bar.xaxis"
        case .help: "lifepreserver"
        }
    }

    /// The sections that this hub offers. Two of them are always there: General, which is this Mac's own
    /// settings, and System status, which answers whether this Mac reaches the hub at all — and carries the one
    /// field that puts that right, so it has to be reachable exactly when nothing else is. Help is always there too:
    /// Report a problem needs no hub, and its window says what is wrong when the hub does not answer.
    static func available(features: [String]) -> [SettingsTab] {
        allCases.filter { tab in
            switch tab {
            case .general: true
            case .backup: true
            case .status: true
            case .help: true
            case .servers: features.contains(Servers.feature) || features.contains("machines")
                || features.contains(OwnerDevices.feature)
            case .secrets: features.contains("secrets")
            case .knowledge: features.contains(KnowledgeClient.feature)
            case .apps: features.contains(Integrations.feature) || features.contains(Google.feature)
                || features.contains(MCP.feature)
            case .people: features.contains(People.feature)
            case .team: features.contains("reporting_lines")
            case .stats: features.contains(TokenSeries.feature)       // UI-API.md 1.260
            }
        }
    }
}

/// The app's and the team's settings, in the window: a sidebar of their own with a row for each section, and the open
/// section at the right, under its title. Each team form keeps its own Save, conflict and request lines.
struct SettingsPage: View {
    @Bindable var store: FleetStore
    let tab: SettingsTab
    /// A page of the section that takes its place, with the section still selected: a server's page, Add server.
    var detail: AnyView? = nil
    let select: (SettingsTab) -> Void
    /// The fleet's channels, read by the page and not by the section they decide the existence of.
    ///
    /// **A view whose body can be empty cannot read anything of its own.** The section used to hold this read in
    /// its own `.task`, and the moment its body became conditional the view resolved to nothing, SwiftUI
    /// installed no task, the read never happened — so the condition stayed false for ever. Whatever decides
    /// that a block is not there has to live outside the block.
    ///
    /// The store keeps it (`FleetStore.reading`), so both sections are there in the first frame when he comes back.
    private var channels: ChatAppsSnapshot? { store.reading(AgentPage.channelsName) }
    /// When General first asked for the channels on this hub, and whether that read has answered (`GeneralReadGate`).
    /// Until it has, General draws neither of its sections, for at most a second, so the two come in one frame:
    /// Channels came 311 ms after Notifications on the owner's Mac.
    @State private var gate = GeneralReadGate.idle
    /// Owner feature `default_models`: each provider's default and the models that its servers report, read by the
    /// page for the same reason as the channels, and kept by the store.
    private var defaults: DefaultModelsPage? {
        get { store.reading("defaults.page") } nonmutating set { store.keep(newValue, as: "defaults.page") }
    }
    /// The default models, read before General first opens (`PagePrefetch`), as the channels are (`AgentPage.prefetch`):
    /// the page's first visit drew its title alone for the 430 ms that this read took, and then its sections
    /// (10 November 2026).
    static let defaultsPrefetch = PagePrefetch("defaults.page", feature: DefaultModels.feature) {
        try await DefaultModelsClient().read(hub: $0, database: $1)
    }
    /// Owner feature `owner_profile`: the fleet's name for the owner (Your profile), read and kept as the defaults are.
    private var profile: OwnerProfilePage? {
        get { store.reading("profile.page") } nonmutating set { store.keep(newValue, as: "profile.page") }
    }
    /// Feature `company` (Founderizer for Teams, owner API 1.349): the company's name and logo, the rows Company and Logo
    /// of Your profile, read at each read of General's loop: a write changes no generation, and `GET /ui/state` does not
    /// carry them, so a change from another of his devices shows at the next read.
    private var company: CompanyPage? {
        get { store.reading("company.page") } nonmutating set { store.keep(newValue, as: "company.page") }
    }
    /// The rows' company writes: the loop keeps a company reading only from a read that started after the last one.
    @State private var companyWrites = CompanyWrites()
    /// Report a problem's window, which Help's row opens as the Help menu does.
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let tabs = SettingsTab.available(features: store.state?.ui_features ?? [])
        let shown = tabs.contains(tab) ? tab : .general
        HStack(spacing: 0) {
            PageSidebar(items: tabs.map { .init(value: $0, title: $0.title, symbol: $0.symbol) }, selection: shown,
                        identifier: "settings-tab", select: select) {
                // On the page title's line (margins row 3).
                Text("Settings").font(FormMetrics.title).accessibilityAddTraits(.isHeader)
                    .padding(.top, FormMetrics.sidebarHeadingTop - FleetSpace.lights - FleetSpace.back)
            }
            Rule(vertical: true)
            // Each section is a page of its own and brings its own title and actions: the shell adds no second
            // header and no second column.
            Group {
                if let detail, shown == tab {
                    detail
                } else {
                    switch shown {
                    case .general: FleetPage("General") { general }
                    case .servers: ServersPage(store: store)
                    case .backup: BackupSettings(store: store)
                    case .secrets: SecretsPage(store: store)
                    case .knowledge: KnowledgePage(store: store)
                    case .apps: AppsPage(store: store)
                    case .people: PeoplePage(store: store)
                    case .team: TeamEditor(store: store)
                    case .status: HealthView(store: store)
                    case .stats: StatsPage(store: store)
                    case .help: FleetPage("Help") { help }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // **The generation is a version, not an identity.** Every write of the owner's that touches the
            // configuration — a secret, a grant, a profile — commits it and gives the fleet a new generation, so a
            // page keyed by it was destroyed and built again at the moment of the owner's own save. He saw the
            // screen blink and come back, and SwiftUI aborted the app on the third one: a field still held the
            // keyboard, and the responder chain reached the view that had just gone (`swift_abortRetainUnowned`,
            // 22 October 2026). The reading below follows the generation; the view does not.
            .id("\(store.hub)/\(shown.rawValue)")
            // The page of a section that he opens stands beside the sidebar, which stays, in the frame he opens it (the
            // owner's decision A1, 6 December 2026): it faded in over 0.15 s.
            .pageNotices(store)
            // The title and the header's button stand where every page has them (`columnPull`).
            .environment(\.columnPull, (FleetStyle.pageSidebarWidth + 1) / 2)
        }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(shown.rawValue)/\(generalReads)") {
            let features = store.state?.ui_features ?? []
            let chat = features.contains(ChatApps.feature), models = features.contains(DefaultModels.feature)
            let own = features.contains(OwnerProfile.feature)
            // the company's rows stand in Your profile: no read while there is no section to hold them
            let teams = own && features.contains(CompanyProfile.feature)
            guard shown == .general, chat || models || own else { return }
            let key = gateKey
            gate.ask(key)
            while !Task.isCancelled {
                if let db = store.state?.db {
                    let hub = store.hub, start = store.pageReadStart()
                    let channelsStart = store.pageReadStart()
                    // the reads at once, so that the sections come in one frame
                    async let chatRead = chat ? try? await AgentPage.readAccounts(store, hub: hub, database: db, from: channelsStart) : nil
                    async let modelsRead = models ? try? await DefaultModelsClient().read(hub: hub, database: db) : nil
                    async let profileRead = own ? try? await OwnerProfileClient().read(hub: hub, database: db) : nil
                    let companyMark = companyWrites.mark
                    async let companyRead = teams ? try? await CompanyProfileClient().read(hub: hub, database: db) : nil
                    let (freshChannels, freshDefaults, freshProfile, freshCompany)
                        = await (chatRead, modelsRead, profileRead, companyRead)
                    if !Task.isCancelled {
                        if let freshChannels { store.keep(freshChannels, as: AgentPage.channelsName, from: channelsStart) }
                        if let freshDefaults { store.keep(freshDefaults, as: "defaults.page", from: start) }
                        if let freshProfile { store.keep(freshProfile, as: "profile.page", from: start) }
                        // of this generation only (the readings above check it through `from`), and only from a
                        // read that no company write of the page began or ended during (`CompanyWrites`)
                        if let freshCompany, store.state?.db == db, companyWrites.accepts(companyMark) { company = freshCompany }
                    }
                }
                if !Task.isCancelled { gate.answer(key) }
                do { try await store.nap(15) } catch { return }
            }
        }
        // The switch of error reports, read here and not by its section, which draws nothing before a reading.
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(shown.rawValue)/\(offersErrorReports)") {
            guard shown == .help, offersErrorReports else { return }
            await ErrorReportsModel.of(store).poll(store: store)
        }
    }

    /// The hub has the switch of error reports (owner feature error_reports).
    private var offersErrorReports: Bool { store.state?.ui_features?.contains(ErrorReportsState.feature) == true }

    /// Which of General's readings the hub offers: a hub that gains one while the page shows starts its loop again.
    private var generalReads: String {
        let features = store.state?.ui_features ?? []
        return "\(features.contains(ChatApps.feature))/\(features.contains(DefaultModels.feature))/"
            + "\(features.contains(OwnerProfile.feature))/\(features.contains(CompanyProfile.feature))"
    }

    /// The gate's key: the hub and the section. **Not the generation**: each write of his gives the fleet a new one, and
    /// General held whole for a second after each save on it would blank the page he writes in. **Not the readings that
    /// the hub offers** either: a reading that comes while General shows (`company`, when the fleet gets Teams) adds its
    /// section to the ones there, and a wait would build them all again, with a half-typed Name sent, its cursor lost and
    /// an open provider card closed.
    private var gateKey: String { "\(store.hub)/\(shown.rawValue)" }
    private var shown: SettingsTab { SettingsTab.available(features: store.state?.ui_features ?? []).contains(tab) ? tab : .general }

    /// The channels or the default models are offered and not read yet on this page.
    private var channelsWait: Bool {
        let features = store.state?.ui_features ?? []
        return !gate.answered(gateKey) && (features.contains(ChatApps.feature) && channels == nil ||
                             features.contains(DefaultModels.feature) && defaults == nil ||
                             features.contains(OwnerProfile.feature) && profile == nil ||
                             features.contains(OwnerProfile.feature) && features.contains(CompanyProfile.feature)
                                && company == nil)
    }

    /// What is left here is what he sets: when Founderizer tells him something, and whether his agents receive
    /// messages. The hub's address, its connection and its generation were all here on 20 October 2026 and none
    /// of them was his to set — "this hub generation is useless for the user", "I have no idea why we need to
    /// show the user and give it the option to change it! I only want to know if everything is connected like in
    /// the System Status". The connection is now one mark on System status, which carries the address with it;
    /// the generation is this app's own concurrency token and is nowhere he reads, which is where a token belongs.
    @ViewBuilder private var general: some View {
        if channelsWait {
            if let asked = gate.since(gateKey) { Held(since: asked) { sections } }
        } else {
            sections
        }
    }

    @ViewBuilder private var sections: some View {
        Group {
            // Owner feature owner_profile: the name that the agents call him by, above Notifications (his "Mac account
            // + Settings row" to its picture, 16 November 2026). No section from a hub that does not know the setting.
            // Under Name, the rows Company and Logo only while the hub lists `company` (Founderizer for Teams; his "Yes,
            // there" of 25 November 2026): with the feature gone, a kept reading draws nothing.
            if let profile, profile.name != nil {
                let teams = store.state?.ui_features?.contains(CompanyProfile.feature) == true
                OwnerProfileSection(store: store, page: profile, company: teams ? company : nil, writes: companyWrites,
                                    reloaded: { self.profile = $0 }, companyReloaded: { self.company = $0 })
            }
            FormSection("Notifications") {
                // No line under it (D-2): the row's words say what it does.
                FormRow("Tell me when I am needed", symbol: "bell", warning: store.notifications.status) {
                    Toggle("Tell me when I am needed", isOn: Binding(get: { store.notifications.enabled },
                                                                    set: { _ in Task { await store.notifications.toggle() } }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .disabled(store.notifications.requestingPermission).accessibilityIdentifier("notification-toggle")
                }
                .help(store.notifications.status == nil ? "" : store.notifications.cause ?? "")
            }
            // The release this fleet runs, the build this Mac runs, and the Automatic updates switch (the owner, 15
            // November 2026: "move the automatic updates switch to General, where we can also see the current
            // versions"); Settings › Updates is gone. It reads the releases route, from a hub that has it; this Mac's
            // build shows from every hub.
            UpdatesSection(store: store)
            // Owner feature default_models: a row for each provider that his servers report, and for one whose default
            // stays set while none does. No section while there is no row.
            if let defaults, !defaults.runtimes.isEmpty {
                DefaultModelsSection(store: store, page: defaults) { self.defaults = $0 }
            }
            // A channel of his, anywhere in the fleet. Until there is one there is nothing to pause, so there
            // is no section — not an empty one, and not one that reports a bridge he has no use for.
            if let channels, !channels.accounts.isEmpty {
                ChannelsSettings(store: store, channels: channels).id(store.hub)
            }
        }
    }

    /// **Settings › Help** (the owner's "Build A" of 16 November 2026, to its picture): Report a problem, whose Report…
    /// opens the window that Help → Report a problem… opens, and under it the group Error reports with its one switch,
    /// Help improve Founderizer, while the hub has the switch (owner feature error_reports). The row of Report a problem
    /// stands with every hub and with none: the window needs no hub to say what is wrong.
    @ViewBuilder private var help: some View {
        FormSection {
            FormRow("Report a problem", symbol: "exclamationmark.bubble") {
                Button("Report…") { openWindow(id: FounderizerApp.reportWindow) }
                    .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("help-report-problem")
            }
        }
        if offersErrorReports {
            ErrorReportsSection(store: store)
        }
    }
}

/// **General's wait for its first readings, on one key** (`SettingsPage.gateKey`: the hub and the section): asked when the
/// page's loop starts on a key, answered when its first round ends. Another key is neither asked nor answered, so the page
/// of another hub waits for its own first round, and its sections come in one frame as on a first visit; the answer of a
/// round of the key before counts for nothing. A reading that the hub offers later on the same key gets no wait.
enum GeneralReadGate: Equatable {
    case idle
    case asked(key: String, since: ContinuousClock.Instant)
    case answered(key: String, since: ContinuousClock.Instant)

    /// The loop starts on `key`: a new key waits again from now; the same key keeps what it had (the loop starts again
    /// at each new generation and at each change of the readings that the hub offers, which is no new visit).
    mutating func ask(_ key: String, at now: ContinuousClock.Instant = .now) {
        if since(key) == nil { self = .asked(key: key, since: now) }
    }

    /// The first round on `key` ended.
    mutating func answer(_ key: String) {
        if case .asked(let asked, let since) = self, asked == key { self = .answered(key: key, since: since) }
    }

    /// When the page first asked on `key`, or nil while it has not.
    func since(_ key: String) -> ContinuousClock.Instant? {
        switch self {
        case .asked(let asked, let since) where asked == key, .answered(let asked, let since) where asked == key: since
        default: nil
        }
    }

    func answered(_ key: String) -> Bool {
        if case .answered(let answered, _) = self { answered == key } else { false }
    }
}

/// The provider whose card shows over Settings › General, by its runtime.
private struct ShownProvider: Identifiable { let id: String }

/// Settings › General › Default models (owner feature `default_models`, owner API 1.108): for each AI provider that his
/// fleet runs, the model and the reasoning that an agent without its own gets. The owner, 9 November 2026: "There
/// should be a default for each somewhere under settings, and then each agent can be changed individually".
///
/// **One row for each provider, and its own card** (the owner, 10 November 2026, of two menus side by side on each row:
/// "both dropdowns there don't make any sense!! what do they even mean? ... what if we have multiple AI providers, it
/// will be a mess!! I would configure each one individually", and his yes to the drawing): the row is the provider's
/// icon, its name and its choice in a few words ("Automatic", "Opus · High") with the chevron of a row that opens; a
/// click opens the provider's card, with Done, a Model menu and a Reasoning menu under their names, "Automatic" first
/// in each. An agent's own choice stays under AI provider › Change on its page, where "Default (Opus)" is the first
/// option.
private struct DefaultModelsSection: View {
    @Bindable var store: FleetStore
    let page: DefaultModelsPage
    let reloaded: (DefaultModelsPage) -> Void
    /// Each row's save, from his pick to a page that holds it (`DefaultModelSaves`).
    @State private var saves = DefaultModelSaves()
    /// The provider whose card is open.
    @State private var open: ShownProvider?
    private static let client = DefaultModelsClient()

    var body: some View {
        FormSection("Default models") {
            ForEach(page.runtimes, id: \.self) { runtime in row(runtime) }
        }
        // Each page that the store keeps, also one with the values of the page before (the page's loop keeps an
        // unchanged page with no change to watch): a saved value whose 10 seconds ended before a page read after its
        // answer came waits for such a page.
        .onChange(of: store.readingKept(DefaultModelsSection.pageName)) {
            if let newest: DefaultModelsPage = store.reading(DefaultModelsSection.pageName) { saves.settle(newest.defaults) }
        }
        // The rows' clock: Saved goes after its 3 seconds, and a page that still lacks a saved value 10 seconds after
        // its answer shows the hub's. It runs whether or not a new page came. It reads the store's page, the newest,
        // with when the store kept it: a page read before the answer decides nothing. It ends with the view.
        .task(id: saves.deadline) {
            guard let deadline = saves.deadline else { return }
            try? await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            let newest: DefaultModelsPage? = store.reading(DefaultModelsSection.pageName)
            saves.tick(now: max(.now, deadline), defaults: (newest ?? page).defaults,
                       read: store.readingDate(DefaultModelsSection.pageName))
        }
        .fleetModal(item: $open) { card($0.id) }
        // `-openProvider <runtime>` opens one provider's card, so that it can be looked at without a click to it, as
        // `-openResource` opens a repository's.
        .onAppear { if open == nil { open = AppDefaults.store.string(forKey: "openProvider").map(ShownProvider.init) } }
    }

    /// One provider: its icon, its name and its choice, and a click opens its card. A save that failed says so here
    /// too, for a card that he closed before its answer came; its Try again is in the card.
    private func row(_ runtime: String) -> some View {
        let words = summary(runtime)
        return Button { open = ShownProvider(id: runtime) } label: {
            FormRow(providerName(runtime), mark: ProviderIcon(runtime: runtime, size: 18), warning: saves.mark(runtime)?.failure) {
                HStack(spacing: 8) {
                    Text(words).foregroundStyle(FleetStyle.muted).lineLimit(1)
                    Image(systemName: "chevron.right").font(IconMetrics.symbol(11, weight: .semibold)).foregroundStyle(FleetStyle.muted)
                }
            }
        }
        .buttonStyle(FleetRowButtonStyle())
        .accessibilityLabel(providerName(runtime))
        .accessibilityValue(words)
        .accessibilityHint("Opens its model and reasoning")
        .accessibilityIdentifier("default-models-\(runtime)")
    }

    /// The choice in a few words: the model's name or Automatic, and the reasoning after a dot where one is chosen.
    private func summary(_ runtime: String) -> String {
        let value = shown(runtime)
        let model = value.model.map { name in page.models[runtime]?.first { $0.model == name }?.display_name ?? name }
        return ([model ?? automaticChoice] + [value.effort.map(reasoningName)].compactMap { $0 }).joined(separator: " · ")
    }

    /// **The provider's card** (the owner's yes of 10 November 2026): its icon and name with Done, then Model and
    /// Reasoning, each a menu under its own name. A pick saves at once, as the row's two menus did; the card says
    /// Saving…, Saved or Try again beside Done, and a refusal's words under the menus.
    private func card(_ runtime: String) -> some View {
        let value = shown(runtime)
        let options = page.models[runtime] ?? []
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                ProviderIcon(runtime: runtime, size: 30)
                Text(providerName(runtime)).font(FormMetrics.title).lineLimit(1).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                SaveMark(state: saves.mark(runtime)) { retry(runtime) }
                Button("Done") { open = nil }.buttonStyle(FleetOutlineButtonStyle()).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("default-models-done")
            }
            FormSection {
                FormRow("Model") {
                    FleetSelect("Model", selection: Binding(get: { value.model ?? "" }, set: { name in
                        let next = name.isEmpty ? nil : name
                        guard next != value.model else { return }
                        // the reasoning stays where the new model offers it, else it goes back to Automatic
                        let effort = value.effort.flatMap { DefaultModels.efforts(options, for: next).contains($0) ? $0 : nil }
                        choose(runtime, ModelDefault(model: next, effort: effort))
                    }), options: Self.models(options, current: value.model))
                        .disabled(!store.writesNow).accessibilityIdentifier("default-model-\(runtime)")
                }
                FormRow("Reasoning") {
                    FleetSelect("Reasoning", selection: Binding(get: { value.effort ?? "" }, set: { level in
                        let next = level.isEmpty ? nil : level
                        guard next != value.effort else { return }
                        choose(runtime, ModelDefault(model: value.model, effort: next))
                    }), options: Self.efforts(page.efforts(runtime, for: value.model), current: value.effort))
                        .disabled(!store.writesNow).accessibilityIdentifier("default-effort-\(runtime)")
                }
            }
            if let failure = saves.mark(runtime)?.failure {
                Text(failure).font(FormMetrics.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        }
        .padding(22).frame(width: 440)
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
    }

    /// Automatic, the models his servers report, and a saved model that none of them reports now.
    private static func models(_ options: [RuntimeModels.Option], current: String?) -> [FleetOption<String>] {
        [FleetOption("", automaticChoice)] +
            options.map { FleetOption($0.model, $0.display_name, subtitle: $0.default ? String(l10n: "The provider's default") : nil) } +
            (current.map { name in options.contains { $0.model == name } ? [] : [FleetOption(name, name, subtitle: String(l10n: "Not offered now"))] } ?? [])
    }

    /// Automatic, the levels that the model takes, and a saved level that it does not take.
    private static func efforts(_ levels: [String], current: String?) -> [FleetOption<String>] {
        [FleetOption("", automaticChoice)] + levels.map { FleetOption($0, reasoningName($0)) } +
            (current.map { levels.contains($0) ? [] : [FleetOption($0, reasoningName($0), subtitle: String(l10n: "Not offered for this model"))] } ?? [])
    }

    /// The value on its way; the hub's once a save of it failed, beside Try again, which sends the failed one again.
    private func shown(_ runtime: String) -> ModelDefault { saves.shown(runtime, page: page.defaults[runtime]) }

    private func choose(_ runtime: String, _ value: ModelDefault) {
        guard store.writesNow else { return }
        if saves.choose(runtime, value) { Task { await drain(runtime) } }
    }

    private func retry(_ runtime: String) {
        guard store.writesNow else { return }
        if saves.retry(runtime) { Task { await drain(runtime) } }
    }

    /// The saves of one row, one at a time: a value that he picked while one was on its way goes next, and only the
    /// newest one's answer marks the row. **One drain for each row**: a drain runs while the row is `sending`, and only
    /// the drain that `choose` or `retry` started; it ends after the read of the page that follows the newest answer, so
    /// a pick during that read starts the next drain and no two send at once.
    private func drain(_ runtime: String) async {
        guard let database = store.state?.db else { saves.drop(runtime); return }
        var latest: DefaultModelsPage?
        while case .sending(let value, let id, _)? = saves.rows[runtime] {
            do {
                _ = try await Self.client.save(hub: store.hub, database: database, client: store.installation,
                                               runtime: runtime, value: value, requestID: id)
                guard !saves.answered(runtime, value, at: .now) else { continue }   // a newer value waits: it goes next
                // The row keeps its value until a page that holds it comes: this read, or the page's next one.
                if let fresh = try? await Self.client.read(hub: store.hub, database: database), store.state?.db == database {
                    latest = fresh
                    reloaded(fresh)
                }
                break
            } catch let HubError.refusal(refused) {
                guard saves.failed(runtime, value, .refused(refused.words)) else { break }
            } catch {
                guard saves.failed(runtime, value, .unanswered(id)) else { break }
            }
        }
        // The page that this save read came while the row still sent, so `settle` passed it over: it does it now.
        if let latest { saves.settle(latest.defaults) }
        await store.refresh()
    }

    /// The store's name of the page (`SettingsPage.defaults`), which the rows' clock reads.
    static let pageName = "defaults.page"
}

/// **The saves of Settings › General › Default models**, one row for each runtime, from his pick to a page that holds it.
/// One case at a time for each row: a save on its way (with the newer pick that goes after it), saved and waiting for a
/// page that holds it, refused, sent with no answer (Try again sends the same request), or changed elsewhere. No row: the
/// hub's page shows.
struct DefaultModelSaves: Equatable {
    enum Row: Equatable {
        /// `sent` is on its way as request `requestID`; `next` is a newer pick, which goes when it is answered.
        case sending(sent: ModelDefault, requestID: String, next: ModelDefault?)
        /// The hub took `value` at `at`; Saved shows while `marked`, and the row shows `value` until a page holds it.
        case saved(ModelDefault, at: Date, marked: Bool)
        /// Saved at `at`, and its 10 seconds ended with no page read after its answer (the read after the save
        /// failed): the row shows `value`, with no mark and no clock, until such a page comes and decides.
        case waitsForPage(ModelDefault, at: Date)
        /// A page holds the saved value, and Saved still shows for the rest of its 3 seconds.
        case settled(at: Date)
        case refused(ModelDefault, words: String)
        case unanswered(ModelDefault, requestID: String)
        /// A page lacked the saved value 10 seconds after its answer: the hub's value shows.
        case changedElsewhere
    }

    /// How a save that did not go ended.
    enum Failure: Equatable { case refused(String), unanswered(String) }

    static let markSeconds: TimeInterval = 3
    static let elsewhereSeconds: TimeInterval = 10
    static let unansweredWords = String(l10n: "The hub has not answered. Try again sends the same request.")

    private(set) var rows: [String: Row] = [:]
    /// The ids of new requests: a test gives fixed ones.
    var newID: () -> String = { UUID().uuidString.lowercased() }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.rows == rhs.rows }

    /// The row's mark beside Done and its warning.
    func mark(_ runtime: String) -> SaveState? {
        switch rows[runtime] {
        case .sending?: .saving
        case .saved(_, _, let marked)?: marked ? .saved : nil
        case .waitsForPage?: nil
        case .settled?: .saved
        case .refused(_, let words)?: .failed(words)
        case .unanswered?: .failed(Self.unansweredWords)
        case .changedElsewhere?: .changedElsewhere
        case nil: nil
        }
    }

    /// The value the row shows: the one on its way or saved; the hub's once a save of it failed.
    func shown(_ runtime: String, page: ModelDefault?) -> ModelDefault {
        switch rows[runtime] {
        case .sending(let sent, _, let next)?: next ?? sent
        case .saved(let value, _, _)?, .waitsForPage(let value, _)?: value
        default: page ?? ModelDefault()
        }
    }

    /// The next moment that the rows' clock changes a row: the end of a Saved mark, or the end of a saved value's wait.
    var deadline: Date? {
        rows.values.compactMap { row -> Date? in
            switch row {
            case .saved(_, let at, let marked): at.addingTimeInterval(marked ? Self.markSeconds : Self.elsewhereSeconds)
            case .settled(let at): at.addingTimeInterval(Self.markSeconds)
            default: nil
            }
        }.min()
    }

    /// He picked `value`: true when a drain must start, false when one is on its way and the value goes after it.
    mutating func choose(_ runtime: String, _ value: ModelDefault) -> Bool {
        if case .sending(let sent, let id, _)? = rows[runtime] {
            rows[runtime] = .sending(sent: sent, requestID: id, next: value == sent ? nil : value)
            return false
        }
        rows[runtime] = .sending(sent: value, requestID: newID(), next: nil)
        return true
    }

    /// Try again: a refused value as a new request, one with no answer as the same request. True when a drain must start.
    mutating func retry(_ runtime: String) -> Bool {
        switch rows[runtime] {
        case .refused(let value, _)?: rows[runtime] = .sending(sent: value, requestID: newID(), next: nil)
        case .unanswered(let value, let id)?: rows[runtime] = .sending(sent: value, requestID: id, next: nil)
        default: return false
        }
        return true
    }

    /// The hub took `value`: true when a newer pick goes next (the row stays `sending`), false when the row is saved.
    mutating func answered(_ runtime: String, _ value: ModelDefault, at: Date) -> Bool {
        guard case .sending(let sent, _, let next)? = rows[runtime], sent == value else { return false }
        if let next {
            rows[runtime] = .sending(sent: next, requestID: newID(), next: nil)
            return true
        }
        rows[runtime] = .saved(value, at: at, marked: true)
        return false
    }

    /// A save of `value` did not go: true when a newer pick goes next, false when the row says the failure.
    mutating func failed(_ runtime: String, _ value: ModelDefault, _ failure: Failure) -> Bool {
        guard case .sending(let sent, _, let next)? = rows[runtime], sent == value else { return false }
        if let next {
            rows[runtime] = .sending(sent: next, requestID: newID(), next: nil)
            return true
        }
        switch failure {
        case .refused(let words): rows[runtime] = .refused(value, words: words)
        case .unanswered(let id): rows[runtime] = .unanswered(value, requestID: id)
        }
        return false
    }

    /// No save can go (no generation): the row shows the hub's value.
    mutating func drop(_ runtime: String) { rows[runtime] = nil }

    /// A page that holds a row's value ends its wait, and also a save with no answer that took effect. One that still
    /// lacks a saved value ten seconds after the answer shows the hub's: it was changed elsewhere. **Only a page read
    /// after the answer says so** (`read`, when the store kept the page; nil for a page that comes now): a page from
    /// before the save lacks the value too, and the row then waits for a newer one (`waitsForPage`).
    mutating func settle(_ defaults: [String: ModelDefault], now: Date = .now, read: Date? = nil) {
        let read = read ?? now
        for (runtime, row) in rows {
            let holds = { (value: ModelDefault) in (defaults[runtime] ?? ModelDefault()) == value }
            switch row {
            case .saved(let value, let at, let marked):
                if holds(value) {
                    rows[runtime] = marked ? .settled(at: at) : nil
                } else if now.timeIntervalSince(at) >= Self.elsewhereSeconds {
                    rows[runtime] = read >= at ? .changedElsewhere : .waitsForPage(value, at: at)
                }
            case .waitsForPage(let value, let at):
                if holds(value) {
                    rows[runtime] = nil
                } else if read >= at {
                    rows[runtime] = .changedElsewhere
                }
            case .refused(let value, _), .unanswered(let value, _):
                if holds(value) { rows[runtime] = nil }
            case .sending, .settled, .changedElsewhere:
                break
            }
        }
    }

    /// The rows' clock at `now`, with the newest page's values and when the store kept that page (`read`, nil with no
    /// page): Saved marks that ended go, and saved values that waited long enough are settled against the page.
    mutating func tick(now: Date, defaults: [String: ModelDefault], read: Date?) {
        for (runtime, row) in rows {
            switch row {
            case .saved(let value, let at, true) where now.timeIntervalSince(at) >= Self.markSeconds:
                rows[runtime] = .saved(value, at: at, marked: false)
            case .settled(let at) where now.timeIntervalSince(at) >= Self.markSeconds:
                rows[runtime] = nil
            default:
                break
            }
        }
        settle(defaults, now: now, read: read ?? .distantPast)
    }
}

/// Settings > General > Channels: the one switch that is his and is about the whole fleet — do his agents
/// receive messages from WhatsApp and Discord at all.
///
/// **It is not there until he has a channel.** The owner, 20 October 2026, with a screenshot of this row reading
/// "Receive messages · No bridge" with the switch on: "what is even that?? I would not show it, I dont
/// understand what it does, we discussed that...". He was right twice over. His fleet has no WhatsApp number and
/// no Discord bot, so the switch paused nothing, and the orange "No bridge" reported a fault he did not have —
/// there is nothing for a bridge to carry. A channel is connected on the agent's own Channels page, which is
/// where the offer belongs; this section is only the pause that no one agent's page could hold, and it shows when
/// there is something to pause.
///
/// The bridge's own state went with the dot. It is not the owner's to fix from here, and each account's card on
/// the agent's Channels page already says what the bridge last reported about that account, where he acts on it.
private struct ChannelsSettings: View {
    @Bindable var store: FleetStore
    /// What the page read. The section does not read it: see `SettingsPage.channels`.
    let channels: ChatAppsSnapshot
    @State private var sending = false
    @State private var problem: String?
    private let client = ChatAppsClient()

    private var paused: Bool { store.state?.chat_apps?.paused ?? channels.paused }

    var body: some View {
        FormSection("Channels") {
            // A line only while it is paused (D-2): the switch says the rest.
            FormRow("Receive messages", symbol: "antenna.radiowaves.left.and.right",
                    detail: paused ? String(l10n: "Paused: nothing comes in and nothing goes out.") : nil,
                    warning: problem) {
                HStack(spacing: 14) {
                    if sending { ProgressView().controlSize(.small) }
                    Toggle("Receive messages", isOn: Binding(get: { !paused },
                                                             set: { on in Task { await setPaused(!on) } }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .disabled(sending || !store.writesNow)
                        .accessibilityIdentifier("settings-receive-messages")
                }
            }
        }
    }

    private func setPaused(_ value: Bool) async {
        guard store.writesNow, !sending, let db = store.state?.db else { return }
        sending = true; problem = nil
        defer { sending = false }
        do {
            _ = try await client.pause(hub: store.hub, database: db, client: store.installation, paused: value)
        } catch { problem = ChatAppWords.reason(error) }
        await store.refresh()
    }
}

/// Settings > Backup: the whole of what he sets about the copies this Mac keeps.
///
/// **A switch and a route, and nothing else.** The owner, 20 October 2026, looking at this card when it also
/// carried a sentence about when the next copy was due, a How often dropdown and a three-line footer about what a
/// copy holds: "I've talked about this so many times! Dont add more fields or elements!! Just enable/disable
/// switch (on by default) and a route. Remove the 3 lines explaining it at the bottom, come on!". So the card is
/// those two rows. The switch is on for a fleet that has never been asked (`CopyDefault.on`) and the folder is
/// taken for him, so the ordinary fleet keeps copies without him setting anything at all.
///
/// What the three lines said has not been lost, it has been put where it is read instead of skipped: the save
/// panel says what a copy holds at the moment he names the file, and every copy carries its own `RESTORE.md`,
/// which is the only list that can be right about the copy it is inside. Every day one sentence stood here and
/// every day it was the same sentence, which is how a warning becomes wallpaper.
private struct CopySettings: View {
    @Bindable var keeper: FleetCopyKeeper
    /// What went wrong with the copy that he took himself with Save copy (`FleetCopyModel.failure`), or nil, and when.
    var saveFailure: String? = nil
    var saveFailedAt: Date? = nil

    var body: some View {
        FormSection("A copy of your fleet") {
            // The failure stays: a copy that quietly stopped is the one thing a backup must never keep to
            // itself, and it is a row that is there only when there is something to say. A Save copy that failed
            // says so here too, in the same place (`CopySchedule.warning`): the page had no word for it.
            FormRow("Keep a copy automatically", symbol: "clock.arrow.circlepath",
                    warning: keeper.schedule.warning(saved: saveFailure, savedAt: saveFailedAt)) {
                HStack(spacing: 10) {
                    if keeper.busy { ProgressView().controlSize(.small) }
                    Toggle("Keep a copy automatically", isOn: Binding(get: { keeper.schedule.on },
                                                                     set: { keeper.setOn($0) }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .accessibilityIdentifier("copy-automatic")
                }
            }
            if keeper.schedule.on {
                FormRow("Where", symbol: "folder",
                        detail: CopyFolder.whereWords(folder: keeper.shownFolderName, kept: keeper.kept)) {
                    HStack(spacing: FleetSpace.actions) {
                        if FleetCopyKeeper.iCloudDrive != nil, !keeper.holdsICloud {
                            Button("Use iCloud Drive") { keeper.useICloud() }
                                .buttonStyle(FleetOutlineButtonStyle())
                                .accessibilityIdentifier("copy-icloud")
                        }
                        Button(keeper.shownFolderName == nil ? "Choose a folder" : "Change\u{2026}") { keeper.choose() }
                            .buttonStyle(FleetOutlineButtonStyle())
                            .accessibilityIdentifier("copy-folder")
                    }.fixedSize()
                }
                .accessibilityIdentifier("copy-where")
            }
        }
    }
}

/// Settings > Backup: everything about a copy of his fleet, in one place of its own.
///
/// The owner, 20 October 2026: "The copy of your fleet and the auto updates should probably be on its own Backup
/// section". They were in two places and neither was one he would look for — the switch was a card at the bottom
/// of General, and the copy itself was behind a Details fold on System status. A backup is one subject, so it is
/// one section: what is kept automatically, where it goes, the copy he takes himself, and the way back.
///
/// System status keeps one thing about copies and only one: the cross that says a copy he asked for is not being
/// kept. That is a fault, and faults are what that page answers.
struct BackupSettings: View {
    @Bindable var store: FleetStore
    @State private var copy = FleetCopyModel()

    var body: some View {
        FleetPage("Backup") {
            CopySettings(keeper: store.copies, saveFailure: copy.failure, saveFailedAt: copy.failedAt)
            // The way back. `restore` is its own feature: a hub from before owner API 1.5's second half serves
            // the copy routes and not this one, and the app offers nothing a hub cannot do.
            if RestoreOffer.inHealth(store.state) {
                FormSection {
                    RestoreRows(store: store, model: store.restore, go: { store.destination = $0 })
                }
            }
        } actions: {
            // `isFresh`, not `canWrite`: taking the copy is a GET and confirming it goes straight to the hub,
            // neither through the outbox. A refused request waiting there must not block the one button that
            // stands between him and losing his fleet.
            // **Only while it can act** (never grey): not while the hub does not answer, and while the copy is being
            // taken its place says so in moving words.
            if copy.busy {
                ShimmeringWords(text: String(l10n: "Saving\u{2026}")).accessibilityIdentifier("backup-saving-copy")
            } else if store.writesNow {
                Button(FleetHealth.Warning.Act.saveCopy.label) { Task { await copy.save(store: store) } }
                    .buttonStyle(FleetPrimaryButtonStyle())
                    .accessibilityIdentifier("backup-save-copy")
            }
        }
        .font(FleetStyle.body).background(FleetStyle.canvas)
        // On the page, which stays: on the rows it can run at each change of what they draw, so that the end of a wait
        // would take its own words away (`RestoreModel.left`).
        .onDisappear { store.restore.left() }
    }
}
