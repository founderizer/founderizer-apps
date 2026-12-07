import AppKit
import FleetCore
import SwiftUI

/// The four apps of Settings › Apps, each with its own page (`Destination.app`).
enum AppsGroup: String, CaseIterable, Hashable {
    case github, drive, gmail, mcp

    var title: String {
        switch self {
        case .github: "GitHub"
        case .drive: "Google Drive"
        case .gmail: "Gmail"
        case .mcp: String(l10n: "MCP servers")
        }
    }

    /// The kind of the resources that its page lists.
    var kind: String {
        switch self {
        case .github: "repo"
        case .drive: GoogleService.drive.rawValue
        case .gmail: GoogleService.gmail.rawValue
        case .mcp: "tool"
        }
    }

    var service: GoogleService? { self == .drive ? .drive : self == .gmail ? .gmail : nil }

    /// The apps that this hub has, for its features: the rows of Settings, Apps, and `setup_state`'s `places`.
    static func available(features: [String]) -> [AppsGroup] {
        allCases.filter { group in
            switch group {
            case .github: features.contains(Integrations.feature)
            case .drive, .gmail: features.contains(Google.feature)
            case .mcp: features.contains(MCP.feature)
            }
        }
    }
}

/// Settings › Apps, the page: **one row for each app, and each app has its own page** (the owner, 10 November 2026:
/// "performance of certain pages like the Apps one, maybe we should split it?", and his yes to the drawing). The four
/// groups stood on one page, and Google Drive, Gmail and MCP servers stood under the 213 repositories of his fleet. A row
/// is the app's mark, its name and how many it holds, with the chevron of a row that opens; the app's page
/// (`AppsSettings(only:)`) has what its group had, under its own title, with Apps as its back link, as a server's page
/// has Servers.
struct AppsPage: View {
    @Bindable var store: FleetStore
    /// When this visit began: "Last reading" waits for this visit's read to have its second (`Held`).
    @State private var opened = ContinuousClock.now

    private var features: [String] { store.state?.ui_features ?? [] }
    private var groups: [AppsGroup] { AppsGroup.available(features: features) }
    private var offered: Bool { features.contains(ResourceList.feature) }
    private var reading: ResourceList? { store.reading(AccessSettings.readingName) }
    /// When the first of the lists' reads that failed in a row failed (`AccessSettings.readOnce`): one break of them
    /// says nothing (`FleetStore.pageReadingIsOld`).
    private var failedSince: ContinuousClock.Instant? { store.reading(AccessSettings.name(nil) + ".failedSince") }

    var body: some View {
        FleetPage("Apps") { rows } actions: { AccessSettings.lastReading(store, agent: nil, since: opened) }
            // The counts are the resources' reading, read as the lists read it (`AccessSettings.readOnce`).
            .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(offered)") {
                AccessSettings.visited(store, agent: nil)
                let start = ContinuousClock.now
                while !Task.isCancelled {
                    let current = await AccessSettings.readOnce(store, agent: nil, since: start)
                    do { try await store.nap(current || !offered ? 15 : 3) } catch { return }
                }
            }
    }

    /// **Nothing of the apps until the first reading is in, then all of them in one frame** (the loading contract, C5.1),
    /// as the page of four groups had it.
    @ViewBuilder private var rows: some View {
        if groups.isEmpty {
            FormSection { FormEmpty("This hub offers no app yet.", symbol: "puzzlepiece.extension") }
        } else if offered && reading == nil {
            // **One break of the hub says nothing** (17 November 2026): "Reading the resources…" stays until the reads
            // have failed one whole break, or the fleet's state is old.
            if store.pageReadingIsOld(failedSince: failedSince) {
                if !store.hubNoticeShows {
                    FormSection { FormRow("Founderizer cannot read the resources now.", detail: String(l10n: "It reads again when the hub answers.")) }
                }
            } else {
                LoadingLine(String(l10n: "Reading the resources…"))
            }
        } else {
            FormSection { ForEach(groups, id: \.self) { row($0) } }
        }
    }

    /// One app: its mark, its name and how many it holds; a click opens its page. GitHub's row carries the orange mark
    /// of its rows while the GitHub App does not reach a repository, so that one is not a page deeper than it was.
    private func row(_ group: AppsGroup) -> some View {
        let words = count(group)
        let unreached = group == .github && !(reading?.unreachedPages().isEmpty ?? true)
        return Button { store.destination = .app(group) } label: {
            FormRow(group.title, mark: mark(group)) {
                HStack(spacing: 8) {
                    if unreached {
                        Image(systemName: "exclamationmark.triangle.fill").font(IconMetrics.symbol(13)).foregroundStyle(.orange)
                            .help(AccessSettings.unreachedWords)
                    }
                    if let words { Text(words).foregroundStyle(FleetStyle.muted).lineLimit(1) }
                    Image(systemName: "chevron.right").font(IconMetrics.symbol(11, weight: .semibold)).foregroundStyle(FleetStyle.muted)
                }
            }
        }
        .buttonStyle(FleetRowButtonStyle())
        .accessibilityLabel(group.title)
        .accessibilityValue([words, unreached ? AccessSettings.unreachedWords : nil].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint("Opens its page")
        .accessibilityIdentifier("apps-\(group.rawValue)")
    }

    /// How many the fleet holds of it: "213 repositories", "No accounts", "3". None while the hub lists no resources.
    private func count(_ group: AppsGroup) -> String? {
        guard let reading else { return nil }
        let held = reading.resources.filter { $0.kind == group.kind }.count
        switch group {
        case .github: return held == 0 ? String(l10n: "No repositories") : held == 1 ? String(l10n: "1 repository") : String(l10n: "\(held) repositories")
        case .drive, .gmail: return held == 0 ? String(l10n: "No accounts") : held == 1 ? String(l10n: "1 account") : String(l10n: "\(held) accounts")
        case .mcp: return held == 0 ? String(l10n: "None") : "\(held)"
        }
    }

    @ViewBuilder private func mark(_ group: AppsGroup) -> some View {
        switch group {
        case .github: GitHubMark(size: 15).foregroundStyle(FleetStyle.text)
        case .drive: ServiceMark(service: .drive, size: 15)
        case .gmail: ServiceMark(service: .gmail, size: 15)
        case .mcp: Image(systemName: "puzzlepiece.extension").font(IconMetrics.symbol(13)).foregroundStyle(FleetStyle.text)
        }
    }
}

/// Settings › Apps: the apps the fleet works in — GitHub, Google Drive and Gmail — and its MCP servers, each its own
/// group with its own mark and its own action on its heading, the things the fleet holds in it, and which agents may
/// use each. The MCP servers were a section of their own, MCPs, beside this one, and GitHub stood in both (the owner's
/// map of 28 October 2026: one Apps, with "a group MCP servers with Add MCP server").
///
/// The unit is the account or the repository, never the agent. One account is connected once and belongs to the
/// fleet; then as many agents as the owner wants are given it, each at its own level, from the account's own
/// control. An agent's own Apps are this same view scoped to that agent, in its Can use: the same rows, each of which
/// opens the same card (D-5, one editor for each kind), with a − that takes it back from that agent, a + on each heading
/// that gives it one more the fleet already holds (`AccessGive`), and the empty card where it has nothing (the owner's
/// yes of 3 November 2026). GitHub's + opens the list of every repository that the fleet's GitHub Apps reach, where the
/// hub has it (`RepositoryPicking`): a repository that no agent holds yet is in no list of what the fleet holds.
struct AppsSettings: View {
    @Bindable var store: FleetStore
    /// One agent's own, or nil for the fleet's.
    var agent: String?
    /// **One app's own page of Settings › Apps** (the owner's yes of 10 November 2026): its group alone, under the page's
    /// title in place of its heading, with the heading's buttons at the right of that title and Apps as its back link.
    var only: AppsGroup?
    /// `GET /ui/team`, for the GitHub App: the store's (`FleetStore.reading`), the fleet's and each agent's under its own
    /// name, so the card he saw last is there in the first frame when he comes back.
    private var integrations: IntegrationsSnapshot? {
        get { store.reading("apps.integrations.\(agent ?? "fleet")") }
        nonmutating set { store.keep(newValue, as: "apps.integrations.\(agent ?? "fleet")") }
    }
    /// The resources of the three lists (`AccessSettings`), which each list reads for itself once there is a reading.
    private var resources: ResourceList? {
        store.reading(AccessSettings.readingName)
    }
    /// When this visit began: the lists' reading is not old before this visit's read has had a second (`Held`).
    @State private var opened = ContinuousClock.now
    /// The width of a form page's cards, which every heading here takes too (`FormSection`).
    @Environment(\.formMeasure) private var measure
    /// The Connect of each service on the fleet's page, whose button stands on the service's heading.
    @State private var drive = GoogleConnecting()
    @State private var gmail = GoogleConnecting()
    /// Adding an MCP server on the fleet's page, whose Add stands on the group's heading (`MCPAddSection`).
    @State private var mcp = MCPAdding()
    /// The list that gives an agent its repositories, whose + stands on the GitHub heading of its Can use and whose card
    /// opens under it (`RepositoryPicking`).
    @State private var repositories = RepositoryPicking()
    /// This visit's first reading of this hub generation (`AppsFirstRead`): the GitHub App read, and the resources
    /// read or failing since a moment.
    @State private var firstRead = AppsFirstRead()
    /// The GitHub App, read before the page first opens (`PagePrefetch`); the resources are `AccessSettings.prefetch`.
    static let prefetch = PagePrefetch("apps.integrations.fleet", feature: Integrations.feature) {
        try await IntegrationsClient().read(hub: $0, database: $1)
    }

    private var hasGitHub: Bool { store.state?.ui_features?.contains(Integrations.feature) == true }
    private var hasGoogle: Bool { store.state?.ui_features?.contains(Google.feature) == true }
    private var hasMCP: Bool { store.state?.ui_features?.contains(MCP.feature) == true }
    /// The resources can be read and are not yet.
    private var listsWait: Bool {
        store.state?.ui_features?.contains(ResourceList.feature) == true && store.isFresh && resources == nil
    }
    /// **Nothing of the apps until the first reading is in, then all of them in one frame** (the loading contract, C5.1).
    /// Three headings stood each over a reading row of its own, and the rows' going moved Google Drive up 44 pt and
    /// Gmail 88 pt on the owner's Mac. The fleet's page waits for its GitHub App too, whose card is under the first heading.
    /// The GitHub App's card is on this page: the fleet's page of every group, or GitHub's own.
    private var drawsApp: Bool { agent == nil && hasGitHub && (only == nil || only == .github) }
    private var waits: Bool {
        (hasGitHub || hasGoogle || hasMCP) && (listsWait || drawsApp && integrations == nil && !firstRead.appRead(readKey))
    }
    /// The hub and generation that the first reading is of: a reading of another one says nothing here.
    private var readKey: String { "\(store.hub)\n\(store.state?.db ?? "")" }

    var body: some View {
        Group {
            if let only {
                FleetPage(only.title, back: FleetBack("Apps") { store.destination = .settings(.apps) }) {
                    // Connect account stands in the header from the first frame, so its notice and its wait stand too
                    // while the list waits for its first reading (the review of 16 November 2026).
                    if waits, let service = only.service, connecting(service).shows { connectStatus(service) }
                    if waits { waiting } else { page(only) }
                } actions: {
                    lastReading
                    actions(only)
                }
            } else {
                // A section of a page, never a page: an agent's Apps brings its own title.
                VStack(alignment: .leading, spacing: FleetSpace.block) {
                    if waits {
                        waiting
                    } else {
                        if hasGitHub { github }
                        if hasGoogle {
                            service(.drive)
                            service(.gmail)
                        }
                        if hasMCP { mcpServers }
                    }
                    if !hasGitHub && !hasGoogle && !hasMCP {
                        FormSection { FormEmpty("This hub offers no app yet.", symbol: "puzzlepiece.extension") }
                    }
                }
            }
        }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/apps") { await readFirst() }
        // One agent's ticks never stand on another agent's page: the page keeps this view when it goes from one agent's
        // Can use to another's, or to another hub. A new hub generation closes the list too: its reading is kept by
        // generation, so the open card would wait for ever on the old one.
        .onChange(of: "\(store.hub)\n\(store.state?.db ?? "")\n\(agent ?? "")") {
            repositories.close()
            mcp.close()
            // A notice that showed for another hub is no yes for this one (Google's policy: only its Continue is).
            drive.dismiss(); gmail.dismiss()
        }
        // The MCP servers' form keeps its state here, where the page always is (`MCPAdding`). Its servers are read
        // again on the lists' clock, so the mark and Sign in again of a row stay true while the page shows.
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(agent ?? "")/mcp") {
            guard agentCanUseMCP && hasMCP && (only == nil || only == .mcp) else { return }
            await mcp.start(store: store)
            while !Task.isCancelled {
                do { _ = try await store.nap(15) } catch { return }
                await mcp.refresh(store: store)
            }
        }
    }

    /// True on the fleet's page and on any worker or lead agent's page (the manager never loads custom MCP servers).
    private var agentCanUseMCP: Bool {
        guard let agent else { return true }
        return (store.state?.agents.first { $0.name == agent }?.role) != "manager"
    }

    private func mcpIsConnected(_ name: String) -> Bool {
        (mcp.snapshot ?? integrations)?.tools?[name]?.connected == true
    }

    /// **Sign in again on the row of a server whose access ended** (the owner's "Yes, all three" and "Row and Needs
    /// you", 15 November 2026): an MCP server that signs in with the hub's Connect, whose access ended or was refused,
    /// that has no connection, or whose access cannot renew and ends within 14 days of the hub's time, gets the warning
    /// mark and Sign in again on its row (`MCPSignInAgain`). The fleet's page only, which keeps the form's state; the
    /// reading of the page's first frame until the form's own is in.
    private func renewal(_ resource: FleetResource) -> AnyView? {
        guard agent == nil, resource.kind == "tool", let tool = (mcp.snapshot ?? integrations)?.tools?[resource.what],
              let reason = tool.signIn(at: store.state?.time) else { return nil }
        return AnyView(MCPSignInAgain(store: store, model: mcp, name: resource.what, title: tool.title, reason: reason))
    }

    /// While the hub does not answer nothing is read: the lists' failed line, never "Reading…". **Not while the
    /// window's notice says the outage** (`FleetStore.hubNoticeShows`; fix round 3, item 33): it is said once, over the
    /// page. **One break of the hub says nothing** (17 November 2026): "Reading…" stays until the first read's retries
    /// have failed one whole break.
    @ViewBuilder private var waiting: some View {
        let failed = firstRead.failingSince(readKey).map { store.pageReadingIsOld(failedSince: $0) } ?? false
        if failed || store.connectionError != nil {
            if !store.hubNoticeShows {
                FormSection { FormRow("Founderizer cannot read the resources now.", detail: String(l10n: "It reads again when the hub answers.")) }
            }
        } else {
            LoadingLine(String(l10n: "Reading the resources…"))
        }
    }

    /// One app's page, under its title: what its group had under its heading, and its list.
    @ViewBuilder private func page(_ group: AppsGroup) -> some View {
        switch group {
        case .github:
            GitHubAppSection(store: store, app: integrations?.github) { await readIntegrations() }
            AccessSettings(store: store, kinds: [group.kind], agent: nil)
        case .drive, .gmail:
            if let service = group.service, connecting(service).shows { connectStatus(service) }
            AccessSettings(store: store, kinds: [group.kind], agent: nil)
        case .mcp:
            if mcp.shows { MCPAddSection(store: store, shared: mcp) }
            AccessSettings(store: store, kinds: [group.kind], agent: nil, accessory: renewal, mcpConnected: mcpIsConnected)
        }
    }

    /// One app's page's buttons, at the right of its title: its group's heading had them.
    @ViewBuilder private func actions(_ group: AppsGroup) -> some View {
        switch group {
        case .github: addOnGitHub
        case .drive, .gmail: if let service = group.service { connectButton(service) }
        case .mcp: addMCPServer
        }
    }

    /// **Add on GitHub, only while a row of this page has the orange mark** (the owner's yes of 2 November 2026): a
    /// repository that the hub's GitHub App does not reach. GitHub lets only a person add one to the App's installation,
    /// so the button opens that page (each page once; usually the one installation's).
    @ViewBuilder private var addOnGitHub: some View {
        let pages = resources?.unreachedPages(of: agent) ?? []
        if !pages.isEmpty {
            Button { pages.forEach { NSWorkspace.shared.open($0) } } label: {
                Label("Add on GitHub", systemImage: "arrow.up.right")
            }
            .buttonStyle(FleetOutlineButtonStyle())
            .accessibilityIdentifier("github-add-on-github")
        }
    }

    /// Bringing another account of one Google service into the fleet. **The press shows the notice before Google's page**
    /// (the owner's "Yes, both as drawn" of 16 November 2026), and only its Continue starts the Connect.
    private func connectButton(_ service: GoogleService) -> some View {
        let connect = connecting(service)
        return Button { connect.ask() } label: {
            Label("Connect account", systemImage: "plus")
        }
        .buttonStyle(FleetOutlineButtonStyle()).disabled(!connect.canConnect(store))
        .accessibilityIdentifier("google-connect-\(service.rawValue)")
    }

    /// The notice, the wait or the last result of one service's Connect, whose Continue starts the Connect.
    private func connectStatus(_ service: GoogleService) -> some View {
        let connect = connecting(service)
        return GoogleConnectStatus(model: connect, service: service, canContinue: connect.canContinue(store)) {
            // The lists read the new account at once, into the store's reading that they draw: no list is built again,
            // so an open card, a Disconnect that asks or an Add folder field stays as it was.
            connect.start(store: store, service: service) { await AccessSettings.readOnce(store, agent: nil) }
        }
    }

    @ViewBuilder private var addMCPServer: some View {
        if agentCanUseMCP && mcp.offered(store) {
            Button { mcp.open() } label: { Label("Add MCP server", systemImage: "plus") }
                .buttonStyle(FleetOutlineButtonStyle())
                .disabled(mcp.adding || !mcp.canOpen(store))
                .accessibilityIdentifier("mcp-add")
        }
    }

    private func connecting(_ service: GoogleService) -> GoogleConnecting { service == .drive ? drive : gmail }

    /// **The MCP servers, one group of Apps**: the servers the fleet holds, each with the agents that use it, and Add
    /// MCP server on the group's heading, where every group of a page has its add. The form opens under the heading.
    private var mcpServers: some View {
        // The list brings its own room over it (`AccessSettings.lead`), and none while it draws nothing (margins row 20).
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: FleetSpace.inside) {
                heading(String(l10n: "MCP servers")) {
                    Image(systemName: "puzzlepiece.extension").font(IconMetrics.symbol(13)).foregroundStyle(FleetStyle.text)
                } accessory: {
                    if !hasGitHub && !hasGoogle { lastReading }
                    addMCPServer
                    if let agent { AccessGive(store: store, agent: agent, kind: "tool") }
                }
                if agentCanUseMCP && mcp.shows { MCPAddSection(store: store, agent: agent, shared: mcp) }
            }
            AccessSettings(store: store, kinds: ["tool"], agent: agent, lead: FleetSpace.inside, accessory: renewal,
                           mcpConnected: mcpIsConnected)
        }
    }

    private var github: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: FleetSpace.inside) {
                heading("GitHub") { GitHubMark(size: Self.markSide).foregroundStyle(FleetStyle.text) } accessory: {
                    lastReading
                    addOnGitHub
                    if let agent {
                        // Every repository that the GitHub Apps reach, where the hub lists them; else what the fleet
                        // already holds.
                        if RepositoryPicking.offered(store) {
                            RepositoryPickerPlus(store: store, agent: agent, model: repositories)
                        } else {
                            AccessGive(store: store, agent: agent, kind: "repo")
                        }
                    }
                }
                if let agent, repositories.openFor == agent, RepositoryPicking.offered(store) {
                    RepositoryPickerCard(store: store, agent: agent, model: repositories)
                }
                // Whether this card is there at all is the card's own business. The condition was here, and it took
                // the whole section out of the tree the moment a save succeeded — so the one line that tells him to
                // delete the .pem file he had just downloaded was the one line he never saw. The card now hides
                // itself when it has nothing to ask and nothing to say, which is the same quiet page without that.
                if agent == nil {
                    GitHubAppSection(store: store, app: integrations?.github) { await readIntegrations() }
                }
            }
            AccessSettings(store: store, kinds: ["repo"], agent: agent, lead: FleetSpace.inside)
        }
    }

    /// One Google service: the accounts the fleet holds, each with the agents that use it. Bringing another account
    /// in is the heading's own button on the fleet's page — where a group of a page has its action — and no longer a
    /// row of its own over the list. An agent's has none: an account is connected and given here, in Settings.
    private func service(_ service: GoogleService) -> some View {
        let connect = connecting(service)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: FleetSpace.inside) {
                heading(service == .drive ? "Google Drive" : "Gmail") { ServiceMark(service: service, size: Self.markSide) } accessory: {
                    if service == .drive && !hasGitHub { lastReading }
                    if agent == nil {
                        connectButton(service)
                    } else if let agent {
                        AccessGive(store: store, agent: agent, kind: service.rawValue)
                    }
                }
                if agent == nil, connect.shows { connectStatus(service) }
            }
            // The three lists draw one reading, and the first of them on the page says when it is the last one.
            AccessSettings(store: store, kinds: [service.rawValue], agent: agent, lead: FleetSpace.inside)
        }
    }

    /// The lists' "Last reading", in the heading row of the page's first group (`AccessSettings.lastReading`).
    private var lastReading: some View { AccessSettings.lastReading(store, agent: agent, since: opened) }

    /// **The side of a heading's mark**: the brand marks' 15 points, and the frame of every heading's mark, so the words of
    /// the four headings begin at one x (margins row 21). The MCP servers' symbol is 19 points wide at its 13 and put its
    /// words 4 points to the right of the others.
    private static let markSide: CGFloat = 15

    private func heading(_ words: String, @ViewBuilder mark: () -> some View,
                         @ViewBuilder accessory: () -> some View) -> some View {
        // **Its button ends on its card's edge** (D-8 item 8): the heading took the page's 1,100 pt while its card took
        // the form's 680, so "Connect account" and "Add MCP server" stood 330–420 pt right of their cards.
        HStack(spacing: 8) {
            mark().frame(width: Self.markSide)
            Text(words).font(FormMetrics.heading).foregroundStyle(FleetStyle.text).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory()
        }.frame(minHeight: FormMetrics.headingRow).padding(.leading, 2)
            .frame(maxWidth: measure ?? .infinity, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func readIntegrations() async {
        guard hasGitHub, let database = store.state?.db else { return }
        let hub = store.hub
        let fresh = try? await IntegrationsClient().read(hub: hub, database: database)
        if store.hub == hub, store.state?.db == database, let fresh { integrations = fresh }
    }

    /// The page's first reading: the GitHub App, once for this hub generation as before, and the resources while the
    /// lists have none, again every 3 seconds while that read fails. Both are kept in one frame; from then on each list
    /// reads for itself.
    private func readFirst() async {
        guard let database = store.state?.db else { return }
        let hub = store.hub, start = ContinuousClock.now, first = waits, key = readKey
        firstRead.begin(key)
        let app = drawsApp ? try? await IntegrationsClient().read(hub: hub, database: database) : nil
        let request = store.pageReadStart()
        let list = listsWait ? try? await AccessSettings.readResources(store, hub: hub, database: database, from: request) : nil
        if first { await store.settle(since: start) }
        guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return }
        if let app { integrations = app }
        if let list { store.keep(list, as: AccessSettings.readingName, from: request) }
        firstRead.answered(key, listsWait: listsWait)
        while firstRead.failingSince(key) != nil {
            do { try await store.nap(3) } catch { return }
            let request = store.pageReadStart()
            let list = listsWait ? try? await AccessSettings.readResources(store, hub: hub, database: database, from: request) : nil
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return }
            if let list { store.keep(list, as: AccessSettings.readingName, from: request) }
            firstRead.answered(key, listsWait: listsWait)
        }
    }
}

/// **The first reading of Settings › Apps, for one hub generation** (`AppsSettings.readKey`): it waits for the GitHub
/// App and the resources, then is read, or failing since the moment its first read failed (its retries keep that
/// moment). A reading of another hub or generation is no reading of this one: the page of another hub waits for its own
/// first read, and a failure of the hub before says nothing about it.
struct AppsFirstRead: Equatable {
    enum Phase: Equatable {
        case waiting
        case failing(since: ContinuousClock.Instant)
        case read
    }

    private(set) var key: String?
    private(set) var phase = Phase.waiting

    /// The page's first read of `key` starts.
    mutating func begin(_ key: String) {
        guard key != self.key else { return }
        self.key = key
        phase = .waiting
    }

    /// A read of `key` answered: the resources are read, or still wait (the read failed).
    mutating func answered(_ key: String, listsWait: Bool, now: ContinuousClock.Instant = .now) {
        guard key == self.key else { return }
        if !listsWait {
            phase = .read
        } else if case .failing = phase {
            return
        } else {
            phase = .failing(since: now)
        }
    }

    /// The GitHub App was read for `key`.
    func appRead(_ key: String) -> Bool { key == self.key && phase != .waiting }

    /// When the first read of `key` failed, while its retries fail.
    func failingSince(_ key: String) -> ContinuousClock.Instant? {
        if key == self.key, case .failing(let since) = phase { since } else { nil }
    }
}
