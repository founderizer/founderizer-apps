import AppKit
import FleetCore
import SwiftUI

/// Settings › Servers: **the servers, and under them the owner's own devices** (the owner's map of 28 October 2026,
/// D-4: "Servers and devices are one section of Settings"; they were two pages of the main sidebar). Two groups, each
/// with its add on its heading: Servers with Add server, Your devices with Add device (`DevicesSection`).
///
/// The servers (owner feature `servers`, `GET /ui/servers` and `GET /ui/health` every 15 seconds while it shows): one
/// table in the style of the Agents page (`ServersTable`), with a row for each machine that runs agents or can run them,
/// also one with no agent — its mark, its name, its CPU, memory and disk, and a mark only where it needs something — and
/// each of its agents in a row under it, as the Agents page draws one. A click on a server opens the server's page, and
/// on an agent its chat. Add server, on the page's title, opens the wizard that adds one (`AddServerView` in
/// `AddMachineView.swift`). A hub without `servers` shows the machines of its agents (`GET /ui/machines`), as before.
struct ServersPage: View {
    @Bindable var store: FleetStore
    /// The readings are the store's (`FleetStore.reading`): the list he saw last shows in the first frame when he comes
    /// back, and the read that starts then changes only what changed. A server's page draws from the same list.
    private var list: ServerList? {
        get { store.reading("servers.list") } nonmutating set { store.keep(newValue, as: "servers.list") }
    }
    private var machines: MachineList? {
        get { store.reading("machines") } nonmutating set { store.keep(newValue, as: "machines") }
    }
    /// The hub's health, which a server's page draws too: each row's word goes by its helpers, as that page's does.
    private var health: FleetHealth? {
        get { store.reading("servers.health") } nonmutating set { store.keep(newValue, as: "servers.health") }
    }
    private var helpers: [FleetHealth.Helper] { health?.currentHelpers(at: time) ?? [] }
    /// How the page's reads stand (`ReadFailures`), for the hub and the database that its poll reads: when the first of
    /// the reads that failed in a row began to fail, and the hub's own line about the read it refused, when it wrote
    /// one. The row that says the servers cannot be read says it, instead of leaving the owner with nothing about why.
    @State private var reads = ReadFailures()
    private var failedSince: ContinuousClock.Instant? { reads.failedSince }
    private var reason: String? { reads.reason }
    /// The connected apps' readings and the one-time code of this visit: the page's own state, which goes with it.
    @State private var connect = ConnectedAppsModel()
    @Environment(\.openWindow) private var openWindow
    private var time: Double { store.state?.time ?? 0 }
    private var offered: Bool { store.state?.ui_features?.contains(Servers.feature) == true }
    private var older: Bool { !offered && store.state?.ui_features?.contains("machines") == true }
    /// The list, read before the page first opens (`PagePrefetch`).
    static let prefetch = PagePrefetch("servers.list", feature: Servers.feature) { try await HubClient().servers(hub: $0, database: $1) }

    var body: some View {
        // **A table, at the column's 1,100 pt** (D-8 item 8: "boards and tables keep 1,100"; the D-4 mockup, panel 3):
        // it was a 680-pt card list whose rows took 102–109 pt.
        FleetPage("Servers", board: true) {
            Group {
                if offered, let list {
                    if store.pageReadingIsOld(failedSince: failedSince) && !store.hubNoticeShows { lastReading }
                    // No line under the list about what a click does: every row says it with its own pointer,
                    // and the other lists of the app (Apps, Devices) carry none. **No heading over the table**: the
                    // page's title says "Servers" and carries Add server (the owner's yes of 13 November 2026 to the
                    // clean page; "Servers" stood twice, as the title and as the heading under it).
                    if list.servers.isEmpty {
                        FormSection { FormEmpty("No servers yet", symbol: "server.rack") }
                    } else {
                        ServersTable(store: store, list: list, helpers: helpers)
                    }
                } else if older, let machines {
                    if store.pageReadingIsOld(failedSince: failedSince) && !store.hubNoticeShows { lastReading }
                    FormSection(footer: String(l10n: "Update the Founderizer hub to add servers here.")) {
                        ForEach(Self.groups(machines), id: \.name) { olderRow($0.name, $0.rows) }
                    }
                } else if !offered && !older {
                    if !devices {
                        FormSection { FormEmpty("This hub does not report its servers yet.", symbol: "server.rack") }
                    }
                } else if saysFailed || store.connectionError != nil {
                    // **While the hub does not answer, nothing is being read**, so the page says it cannot read the
                    // servers instead of a "Reading the servers…" that would stand for as long as the hub is down.
                    // **Not while the window's notice says the outage** (`FleetStore.hubNoticeShows`; fix round 3, item
                    // 33: it is said once, over the page): the title and its Add server stand alone, as while it reads.
                    FormSection {
                        if !store.hubNoticeShows {
                            FormRow("Founderizer cannot read the servers now.",
                                    detail: ([reason] + [String(l10n: "It reads again when the hub answers.")]).compactMap { $0 }.joined(separator: " "))
                        }
                    }
                } else {
                    // The title and its Add server from the first frame; the wait is the line under them.
                    LoadingLine(String(l10n: "Reading the servers…"))
                }
            }
            // His own devices beside this Mac, the section's second group: drawn with the servers, and read meanwhile.
            if devices {
                // Held, it draws no loading line of its own, which took the page's first slot while the group was
                // hidden, so the page showed no line at all (fix round 3b): the servers' line is the one he sees.
                DevicesSection(store: store, held: holdsDevices)
                    .frame(height: holdsDevices ? 0 : nil, alignment: .top).clipped()
                    .opacity(holdsDevices ? 0 : 1).accessibilityHidden(holdsDevices)
            }
            // The connected apps under his devices (hub feature `connected_apps`): only while one of their two groups
            // has something to show, so that the page gets no empty block; and with the devices, after the servers.
            let groupsDraw = connectedApps && !holdsDevices && connect.draws(now: connectNow)
            if groupsDraw {
                let running = switchModel.running
                ConnectedAppsGroups(model: connect, now: connectNow, canAct: connectCanAct,
                                    choose: { level in Task { await connect.choose(level, store: store) } },
                                    revoke: { connection in Task { await connect.revoke(connection, store: store) } },
                                    turnOff: running ? nil : { switchModel.turnOff(store: store) },
                                    turningOff: switchModel.run == .turningOff,
                                    offStop: switchModel.offStop,
                                    report: { openWindow(id: FounderizerApp.reportWindow) })
            }
            // Turn on, its wait and its failure row (the owner's yes of 13 November 2026 to the pictures 2a to 2d): only
            // while the hub names `connect_offer`, and never while it serves `connected_apps`.
            // A Turn off runs and the working groups went before the store read that the hub serves them no more:
            // "Turning off…" stands on, where the group was gone for a moment between its two headings.
            let offerShows = offerShows == .nothing && switchModel.run == .turningOff && !groupsDraw
                ? ConnectGate.Show.turningOff : offerShows
            if !holdsDevices, offerShows != .nothing {
                let canAct = connectCanAct
                // Turn off while the feature is on and does not work, behind the confirmation of the working state.
                let offersOff = !switchModel.running && ConnectGate.offersTurnOff(
                    offerShows, state: connect.isFor(store) ? connect.state : nil, canAct: canAct)
                ConnectAppOffer(show: offerShows, canAct: canAct,
                                turnOn: { switchModel.turnOn(store: store) },
                                tryAgain: { connect.confirmingOff = false; switchModel.tryAgain(store: store) },
                                report: { openWindow(id: FounderizerApp.reportWindow) },
                                turnOff: offersOff ? { connect.confirmingOff = false; switchModel.turnOff(store: store) } : nil,
                                confirmingOff: connect.confirmingOff,
                                // **No confirmation while no app is connected** (the owner's yes of 13 November 2026):
                                // "Every connected app stops at once" stood over "Connected apps did not turn on", and
                                // nothing would stop. A state that this page could not read keeps the confirmation.
                                askOff: {
                                    if !ConnectGate.asksBeforeTurnOff(connect.isFor(store) ? connect.state : nil) {
                                        connect.confirmingOff = false; switchModel.turnOff(store: store)
                                    } else {
                                        connect.confirmingOff = true
                                    }
                                },
                                cancelOff: { connect.confirmingOff = false })
            }
            // Under the connected apps' groups, as the devices' own line stands under their card.
            if !holdsDevices, groupsDraw || offerShows != .nothing, let at = connectOldAt {
                // The devices' own sentence, word for word, so that it is one sentence of the app in each language.
                Text("Last reading \(Servers.age(at, now: connectNow)). Founderizer reads again every 15 seconds.")
                    .font(FormMetrics.detail).foregroundStyle(.orange).accessibilityIdentifier("connect-stale")
            }
        } actions: { addServer }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(offered)") { await poll() }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(connectedApps)/\(connectOffer)/\(switchModel.ended)") {
            await connect.run(store: store)
        }
        // A stop that only work on the server repairs goes when he leaves the page, so that Turn on is there again.
        .onDisappear { switchModel.left() }
        // The hub serves them: a Turn on that stopped has nothing left to do.
        .onChange(of: connectedApps, initial: true) { _, serves in if serves { switchModel.served() } }
        // A turn ended: a last reading from before it says nothing true of the feature any more.
        .onChange(of: switchModel.ended) { connect.turnEnded() }
        // A code that ended while the app was in the background is replaced when it comes to the front.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if connectedApps { Task { await connect.activated(store: store) } }
        }
    }

    /// The hub serves the connected apps of its remote MCP address. No hub names the feature yet.
    private var connectedApps: Bool { store.state?.ui_features?.contains(ConnectedApps.feature) == true }
    /// The hub lets this Mac turn them on, or waits for them to be ready (UI-API.md, version 1.151). No hub names it yet.
    private var connectOffer: Bool { store.state?.ui_features?.contains(ConnectedApps.offer) == true }
    /// Turn on and Turn off: the run is the store's, so that it goes on whatever page shows.
    private var switchModel: ConnectSwitchModel { store.connectSwitch() }
    /// What the group of Turn on shows, from the hub's answer and the store's run.
    private var offerShows: ConnectGate.Show {
        ConnectGate.show(features: store.state?.ui_features, state: connect.isFor(store) ? connect.state : nil,
                         run: switchModel.run, canAct: connectCanAct)
    }
    /// A button of the connected apps can act: the hub takes a write, the page reads this hub, and what it shows is
    /// no last reading (`ConnectedAppsModel.isOld`).
    private var connectCanAct: Bool { store.canWrite && connect.isFor(store) && !connect.isOld }
    /// **The last reading's line of the connected apps**, in the words and the look of the line under "Your devices"
    /// (the owner's yes of 13 November 2026, "Yes, add it"). Not while the window's notice says the outage
    /// (`FleetStore.hubNoticeShows`), as there; and not while this page's own line at its top is drawn, which says
    /// that the page is a last reading: one outage is said once (fix round 3, item 33: Servers said one outage three
    /// times). The hub's time of the reading that the groups show, or nil while no line is due.
    private var connectOldAt: Double? {
        guard connect.isOld, connect.isFor(store), !store.hubNoticeShows, !topLineShows else { return nil }
        return connect.readAt
    }
    /// The page's own line "Last reading. Founderizer reads the servers again when the hub answers." is drawn: only
    /// over a list of servers or of machines that was read. **One break of the hub says nothing** (17 November 2026):
    /// it stood from the first read that a restart of the hub refused, and up to 15 s after the hub answered again.
    private var topLineShows: Bool {
        store.pageReadingIsOld(failedSince: failedSince) && !store.hubNoticeShows
            && ((offered && list != nil) || (older && machines != nil))
    }
    private var connectNow: Double { store.state?.time ?? Date().timeIntervalSince1970 }

    /// The hub serves the owner's own devices (`mobile`).
    private var devices: Bool { store.state?.ui_features?.contains(OwnerDevices.feature) == true }

    /// **"Your devices" never moves down when the servers come** (fix round 3, items 9 and 13): until the server list's
    /// first read answers, its one line stands in the first slot and the devices' group waits under it, read but drawn
    /// as nothing; then both come in one frame, or the devices' group keeps its own place under the list. It stood
    /// under the line, with a line of its own, and went 536 pt down when the list came on a slow hub.
    private var holdsDevices: Bool { offered && list == nil && !saysFailed && store.connectionError == nil }
    /// The page says that it cannot read the servers: its reads have failed one whole break, or the fleet's state is
    /// old. **One break of the hub says nothing** (17 November 2026): the line under the title stays until then.
    private var saysFailed: Bool { reads.failed && store.pageReadingIsOld(failedSince: failedSince) }

    /// **Add server, on the page's title** (the owner's yes of 13 November 2026 to the clean page), in the look of Add
    /// device on the heading of his devices: one kind of button, one look.
    @ViewBuilder private var addServer: some View {
        if offered {
            Button { store.destination = .addServer } label: { Label("Add server", systemImage: "plus") }
                .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("servers-add")
        }
    }

    private var lastReading: some View {
        Label("Last reading. Founderizer reads the servers again when the hub answers.", systemImage: "clock.arrow.circlepath")
            .font(FormMetrics.detail).foregroundStyle(.orange)
    }

    /// The agents here, one line each: the agent's glyph and name, then what it runs on (`AgentAccountLine`).
    @ViewBuilder private func agents(_ names: [String], alignment: HorizontalAlignment) -> some View {
        if names.isEmpty {
            Text("No agent").font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
        } else {
            VStack(alignment: alignment, spacing: 6) {
                ForEach(names, id: \.self) { name in
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            AgentGlyph(name: name, size: GlyphSize.inline)
                            Text(name.agentLabel).lineLimit(1).truncationMode(.middle)
                        }.frame(minWidth: 0, idealWidth: 96, maxWidth: 96, alignment: .leading)
                        if let agent = store.state?.agents.first(where: { $0.name == name }) {
                            AgentAccountLine(store: store, agent: agent)
                        }
                    }
                }
            }.font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
        }
    }

    // MARK: A hub without servers

    /// The machines in the hub's order, each with the readings of its agents.
    static func groups(_ reading: MachineList) -> [(name: String, rows: [MachineStatus])] {
        var names: [String] = [], rows: [String: [MachineStatus]] = [:]
        for status in reading.machines {
            if rows[status.machine] == nil { names.append(status.machine) }
            rows[status.machine, default: []].append(status)
        }
        return names.map { ($0, rows[$0] ?? []) }
    }

    private func olderRow(_ name: String, _ rows: [MachineStatus]) -> some View {
        let first = rows[0]
        let mac = first.os.name?.localizedCaseInsensitiveContains("mac") == true
        let words = first.reported_at == nil ? String(l10n: "No reading yet") : !store.isFresh || !first.isCurrent(at: time) ?
            String(l10n: "Last reading \(activityAge(first.reported_at ?? 0, now: time).lowercased())") : String(l10n: "Reported")
        return Button { store.destination = .server(name) } label: {
            HStack(spacing: 12) {
                IconTile(symbol: mac ? "desktopcomputer" : "server.rack")
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(FormMetrics.title).foregroundStyle(FleetStyle.text).lineLimit(1)
                    Text([first.os.name, first.address].compactMap { $0 }.joined(separator: " · "))
                        .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
                }.padding(.vertical, 10)
                Spacer(minLength: 12)
                agents(rows.map(\.agent), alignment: .trailing).padding(.vertical, 8)
                // A server that reports says nothing, as the cards above mark only a server that needs something.
                Text(words == String(l10n: "Reported") ? "" : words).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                    .frame(minWidth: 110, alignment: .trailing)
            }.padding(.horizontal, FormMetrics.rowInset).frame(minHeight: FormMetrics.twoLineRow)
        }.buttonStyle(FleetRowButtonStyle()).accessibilityIdentifier("server-\(name)")
    }

    /// Reads the servers and the health every 15 seconds while the page shows, and 3 seconds after a read that got no
    /// answer.
    /// A failed read keeps the last reading.
    private func poll() async {
        let start = ContinuousClock.now
        // The failures of another hub or database say nothing of this one's.
        reads = ReadFailures()
        while !Task.isCancelled {
            if store.isFresh, let database = store.state?.db {
                let hub = store.hub
                if offered {
                    let first = list == nil
                    do {
                        let read = try await HubClient().servers(hub: hub, database: database)
                        guard !Task.isCancelled else { return }
                        if first { await store.settle(since: start) }
                        if store.hub == hub, store.state?.db == database { list = read; reads.answered() }
                    } catch {
                        guard !Task.isCancelled else { return }
                        if first { await store.settle(since: start) }
                        if store.hub == hub, store.state?.db == database { reads.fail(reason: HubError.said(error)) }
                    }
                    if let read = try? await HubClient().health(hub: hub, database: database),
                       store.hub == hub, store.state?.db == database { health = read }
                } else if older {
                    let first = machines == nil
                    do {
                        let read = try await HubClient().machines(hub: hub, database: database)
                        guard !Task.isCancelled else { return }
                        if first { await store.settle(since: start) }
                        if store.hub == hub, store.state?.db == database { machines = read; reads.answered() }
                    } catch {
                        guard !Task.isCancelled else { return }
                        if first { await store.settle(since: start) }
                        if store.hub == hub, store.state?.db == database { reads.fail(reason: HubError.said(error)) }
                    }
                }
            }
            // Again in 3 s after a read that got no answer, as the other lists do: the line goes as soon as the hub is
            // back. A refusal in the hub's own words (`reason`) waits the 15 s: it says the same again.
            do { try await store.nap(reads.failed && reason == nil ? 3 : 15) } catch { return }
        }
    }
}

/// One server's page: **the machine in one card, and its agents in one card under it.**
///
/// The owner, 27 October 2026, of the page it replaces: "This page is a mess, machine data is duplicated, we need to
/// simplify it a lot!" — and of the server list beside it: "here I should see the AI provider and the account being
/// used as well as the usage % value!" So a machine that is well has no mark and no card that says so (13 November
/// 2026: "Nothing" beside its name); the standing card is there only when something goes on or waits for him (a
/// restart, a helper to update, what a closer look found, a machine that is not connected). Then the Server card —
/// system, private address, Founderizer, security — and the Agents card: one line for each agent with its provider,
/// its account and the used share of each window, and the way into the machine as that agent (13 November 2026, his
/// yes to the picture, after "terrible design!" of a header whose agent buttons had pushed the name out). There is no Details line any more: the server's own list of providers
/// is gone, because it looks for them as another user and showed two crosses on a machine whose agent was signed in,
/// and so is the second copy of the machine's facts that each agent's reading drew under it. Nor is there a Look
/// closer in the header (the owner, 6 November 2026: "I dont like it, we should remove it from the UI"): a closer look
/// runs only from the standing card's Find out why, and after a restart or an update that this Mac drives.
///
/// `name` is a server's name, or, from a place that knows only the agent, the agent's name: the page then shows
/// that agent's server.
struct ServerPage: View {
    @Bindable var store: FleetStore
    @Environment(\.openWindow) private var openWindow
    let name: String
    let addAgent: (String) -> Void
    let retry: (ServerEntry, ServerJob) -> Void
    /// The servers, as the Servers list read them last: a click on a row opens this page whole in its first frame.
    private var list: ServerList? {
        get { store.reading("servers.list") } nonmutating set { store.keep(newValue, as: "servers.list") }
    }
    /// The reading of each agent's machine (`GET /ui/machines`). This page needs it for four things: the link and
    /// the code of a sign-in live there, and only while that sign-in waits; whether a helper here runs the fleet's
    /// own revision, which only the hub can say; **how this Mac reaches the machine** — its address, and the user
    /// and port the fleet has on record (`MachineReach`), so the page asks the owner for none of them; and the
    /// system a server reports, which says which machine it is for the checks.
    private var readings: [MachineStatus] { (store.reading("machines") as MachineList?)?.machines ?? [] }
    /// The hub's own live answer about every helper (`GET /ui/health`): whether it is reporting, when it was last
    /// heard from, and the hub's own line where something is wrong. **This is what the page's one word comes
    /// from.** It costs nothing, it is current, and it needs neither the owner's SSH nor a button he must press.
    private var health: FleetHealth? {
        get { store.reading("servers.health") } nonmutating set { store.keep(newValue, as: "servers.health") }
    }
    /// **The page's own state, of the server that it shows** (`ServerPageState`): its reads, its remove and the Try
    /// again of a deleted agent's removal. The same view shows another server when `name` changes, and none of it
    /// stands for that one.
    @State private var page = ServerPageState()
    /// The page says that it cannot read the server: its reads have failed one whole break, or the fleet's state is
    /// old (`FleetStore.pageReadingIsOld`; 17 November 2026). "Reading the server…" stays until then. One break of
    /// them says nothing.
    private var saysFailed: Bool { page.reads.failed && store.pageReadingIsOld(failedSince: page.reads.failedSince) }
    private var removing: Bool { page.removal.busy }
    private var error: String? { page.removal.words }
    /// The question before the remove of a server that this Mac bought at a provider that bills by the month.
    @State private var bought: BoughtRemoval?
    /// The provider's ids of the servers whose renewal this page ended: a press after the hub's refusal asks the hub
    /// alone.
    @State private var renewalOff: Set<String> = []
    /// The hub's words when it refused Try again on a deleted agent's removal.
    private var againRefused: String? { page.again.words }
    private var time: Double { store.state?.time ?? 0 }
    private var offered: Bool { store.state?.ui_features?.contains(Servers.feature) == true }
    private var signInOffered: Bool { store.state?.ui_features?.contains(MachineLogin.feature) == true }
    private var server: ServerEntry? { list?.servers.first { $0.name == name } ?? list?.server(of: name) }
    /// The server's own name; before anything is read, **never a key** (fix round 3, item 34): opened from an agent, the
    /// page said "atlas" over nothing; it says that agent's name as everywhere, "Atlas".
    private var title: String {
        if let server { return server.name }
        return store.state?.agents.contains { $0.name == name } == true ? name.agentLabel : name
    }

    var body: some View {
        // **No mark beside the name while the server is well** (the owner's answer "Nothing", 13 November 2026, as on
        // the Servers list): the standing card says what is not well.
        FleetPage(title, back: FleetBack("Servers") { store.destination = .settings(.servers) }) {
            Group {
                if let server {
                    if let job = server.job, job.kind == "install", job.isOpen || job.state == "failed" && server.agents.contains(job.agent ?? "") {
                        ServerJobView(job: job, server: server.name,
                                      retry: job.state == "failed" ? { retry(server, job) } : nil,
                                      onMac: server.isMac, openSignIn: { store.destination = .signIn($0, job.runtime) })
                    }
                    // A provider's preparation shows while it goes on; after a failure, its agent's Change provider has
                    // Try again.
                    if let job = server.job, job.kind == "prepare", job.isOpen {
                        // The sign-in of the provider that the job prepares, which is not the agent's own yet.
                        ServerJobView(job: job, server: server.name, retry: nil,
                                      openSignIn: { store.destination = .signIn($0, job.runtime) })
                    }
                    // **A deleted agent's removal** (the owner's yes of 7 November 2026 to Delete…) shows while it goes
                    // on, and after a failure with Try again, which is the same Delete again: the agent has left the
                    // fleet, so this page is the one place that still names it.
                    if let job = server.job, job.kind == "remove", job.isOpen || job.state == "failed", let agent = job.agent {
                        ServerJobView(job: job, server: server.name, retry: job.state == "failed" ? { removeAgain(agent) } : nil,
                                      onMac: server.isMac)
                        if let againRefused {
                            Text(againRefused).font(FormMetrics.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    // The standing card only when it has something to say: a machine that is well has its tick
                    // beside its name. An install that goes on is the page's own subject while it runs, and it
                    // already says where the machine stands, so the standing waits for it to end.
                    if server.job?.isOpen != true {
                        if !MachineStandingSection.isWell(standing(server), model: model(server), portStep: MachineStandingSection
                            .portStep(store: store, model: model(server), server: server)) {
                            MachineStandingSection(store: store, model: model(server), server: server, readings: readings,
                                                   connected: connection(server))
                        }
                        signIn(server)
                    }
                    serverCard(server)
                    if !server.agents.isEmpty { agentsCard(server) }
                    if server.agents.isEmpty && server.joined && !server.hub { removal(server) }
                } else if offered && list != nil {
                    FormSection { FormEmpty("Founderizer has no server named \(name).", symbol: "server.rack") }
                } else if store.state != nil && !offered {
                    // A hub from before the `servers` feature (none since October 2026) has no server to read here: the
                    // words of the Servers list for a hub with neither `servers` nor `machines`. Its old details of a
                    // server are gone (19 November 2026).
                    FormSection { FormEmpty("This hub does not report its servers yet.", symbol: "server.rack") }
                } else if saysFailed || store.connectionError != nil {
                    // Not while the window's notice says the outage (`FleetStore.hubNoticeShows`; fix round 3, item 33).
                    if !store.hubNoticeShows {
                        FormSection { FormRow("Founderizer cannot read this server now.", detail: String(l10n: "It reads again when the hub answers.")) }
                    }
                } else {
                    LoadingLine(String(l10n: "Reading the server…"))
                }
            }
        } actions: {
            if let server { serverActions(server) }
        }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(name)") {
            // Another server, or another hub: its remove's stop, its Try again and its question go; and the failures
            // of another reading say nothing of this one's.
            if page.show("\(store.hub)|\(name)") { bought = nil }
            page.reads = ReadFailures()
            await poll()
        }
    }

    /// The hub's own answer about one server: are its helpers reporting? A reading of the hub that is not current
    /// gives no answer at all, which the page says rather than calling an old reading "Connected".
    private func connection(_ server: ServerEntry) -> MachineConnection {
        guard let health else { return saysFailed ? .unknown : .waiting }
        return MachineConnection.of(server, helpers: health.helpers, warnings: health.warnings,
                                    time: time, fresh: store.isFresh)
    }

    /// The sign-in of every agent here whose machine says it is not signed in — the commonest thing to put right
    /// after an install, and the owner's own step, which no installer can take for him. So it is under the state
    /// row that asks for it and not behind Details, where an agent that is signed in keeps its card: signing in
    /// again is a rare thing to want. The row says nothing the state row said already.
    @ViewBuilder private func signIn(_ server: ServerEntry) -> some View {
        // The machine readings now come whatever the hub offers, because the connection is read from them. The
        // sign-in itself is still the hub's own route, so it is offered only where the hub has it.
        let waiting = signInOffered ? server.signIns(readings) : []
        ForEach(waiting) { reading in
            MachineSignInSection(store: store, agent: reading.agent, reading: reading,
                                 fresh: store.isFresh && reading.isCurrent(at: time), refresh: readMachines,
                                 title: waiting.count > 1 ? reading.agent.agentLabel : nil, alreadySaid: true)
        }
        // **Codex of the screen tasks of a Mac** (`ScreenSignIn`; the owner's "Yes, both rows" of 19 November 2026 to
        // the drawing): the same card for a sign-in that ended or a sign-out, which opens the sign-in page of Codex
        // for an agent of that Mac; and for a Mac that says that it has no ChatGPT app, one line with no button,
        // because a sign-in there does not help its screen tasks. Nothing of the page said either, so the line says it.
        switch server.screenSignIn(readings, at: time) {
        case .signIn(let agent):
            if signInOffered, let reading = readings.first(where: { $0.agent == agent }) {
                MachineSignInSection(store: store, agent: agent, reading: reading,
                                     fresh: store.isFresh && reading.isCurrent(at: time), refresh: readMachines,
                                     title: nil, provider: ScreenSignIn.provider)
            }
        case .noApp:
            FormSection { FormRow(ScreenSignIn.chatGPT, detail: ScreenSignIn.notInstalled) }
                .accessibilityIdentifier("server-no-chatgpt-app")
        case nil: EmptyView()
        }
    }

    /// Which machine this is, for the checks: the hub's own, a Linux machine that joined, or a Mac. **The hub's
    /// own report says it** — the hub names its own machine, and every machine reports the system it runs — so
    /// the page derives it and asks the owner nothing about where a checkout lives. A server whose kind no
    /// reading has set yet is told by the system the machines of its agents report.
    static func checkout(_ server: ServerEntry, readings: [MachineStatus] = []) -> MachineCheckout {
        if server.hub { return .hub }
        if server.isMac { return .macWorker }
        if server.kind == nil,
           readings.first(where: { $0.machine == server.name })?.os.name?
            .localizedCaseInsensitiveContains("mac") == true { return .macWorker }
        return .linuxWorker
    }

    /// **The page's one action, Add agent** (the owner's yes of 13 November 2026 to the picture), in the look of Add
    /// server. Each agent opens from its own line in the Agents card: one button for each agent stood here, and five of
    /// them took the title's room, so the server's name went and the header grew some 600 points high.
    @ViewBuilder private func serverActions(_ server: ServerEntry) -> some View {
        if server.available {
            Button { addAgent(server.name) } label: { Label("Add agent", systemImage: "plus") }
                .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("server-add-agent")
        }
    }

    /// The checks of this machine, which the standing card reads.
    private func model(_ server: ServerEntry) -> MachineChecksModel {
        store.checksModel(machine: server.name, kind: Self.checkout(server, readings: readings),
                          linux: server.reportsLinux(readings: readings))
    }

    private func standing(_ server: ServerEntry) -> ServerStanding {
        MachineStandingSection.standing(store: store, model: model(server), server: server, readings: readings,
                                        connected: connection(server))
    }

    /// **Connected is a tick beside the name**, with the word and its line behind it, as on the Servers list. A
    /// machine that is not connected has none: the card under the name says what is wrong.
    /// **The machine, in one card**: its system, its private address, Founderizer on it and its security, each a
    /// mark or a value with its words behind it. The providers are not here: each agent's card names the one it runs
    /// on, from that agent's own reading.
    @ViewBuilder private func serverCard(_ server: ServerEntry) -> some View {
        // The manager's own server takes no agent (manager_alone): its card says no more of that, and it offers no Add
        // agent. Its other reasons stay, as on every server.
        let shown = server.why.filter { $0 != "manager_alone" }
        let reasons = server.available || server.why.contains("has_agent") || shown.isEmpty ? nil
            : shown.map(Servers.reason).joined(separator: " ")
        FormSection("Server", footer: reasons) {
            if let reading = server.reading {
                let fresh = store.isFresh && reading.isCurrent(at: time)
                // A reading's age is a yes-or-no fact — is this current? — so it is a mark, and the date it was read
                // is behind it. The system name stays the row's own title.
                FormMarkRow(title: reading.os.name ?? String(l10n: "System not reported"), state: fresh ? .good : .warn,
                            symbol: server.symbol, words: fresh ? String(l10n: "Current") : String(l10n: "Last reading"),
                            detail: String(l10n: "Read \(fleetDate(reading.reported_at))."),
                            whoActs: fresh ? nil : String(l10n: "The server sends its own reading every few minutes."),
                            identifier: "server-reading")
                if let address = server.address { FormRow("Private address", symbol: "network") { value(address) } }
                FormMarkRow(title: "Founderizer", state: reading.current == false ? .warn
                            : reading.current == true ? .good : .unknown,
                            symbol: "arrow.triangle.2.circlepath",
                            words: reading.current == false ? String(l10n: "Update available")
                                : reading.current == true ? String(l10n: "Up to date") : String(l10n: "Not reported"),
                            detail: reading.revision.map { String(l10n: "It runs \(String($0.prefix(12))).") } ?? String(l10n: "It reported no revision."),
                            whoActs: reading.current == false && server.joined
                                ? String(l10n: "The server updates itself when it has no job.") : nil,
                            identifier: "server-revision")
                if let security = reading.security { securityRow(server, security) }
            } else if server.load == nil || server.joined {
                FormRow("No reading yet", detail: server.joined ? String(l10n: "Its server service sends one within a minute of its start.") : nil)
            }
            // The hub's own machine has its figures with no reading of its own: the hub reads them itself. One that
            // joined still owes its service's reading, and says so.
            if let load = server.load { loadRows(load) }
        }
    }

    /// **CPU, Memory and Disk, one row each** (the owner's yes of 4 November 2026 to the mockup: "A server's own page gets
    /// three rows"): the share of the processors in use, and how much of the memory and of the disk, orange at 90% or
    /// more, gray for a reading older than ten minutes, with its time on hover.
    @ViewBuilder private func loadRows(_ load: ServerLoad) -> some View {
        let old = !store.isFresh || !load.isCurrent(at: time)
        let when = old ? load.at.map { String(l10n: "Last reading \(fleetDate($0))") } : nil
        FormRow("CPU", symbol: "cpu") { loadValue(load.cpu.map(LoadWords.percent), share: load.cpu, old: old, help: when) }
            .accessibilityIdentifier("server-cpu")
        FormRow("Memory", symbol: "memorychip") {
            loadValue(Self.used(load.memory_used, load.memory_total), share: load.memory, old: old, help: when)
        }.accessibilityIdentifier("server-memory")
        FormRow("Disk", symbol: "internaldrive") {
            loadValue(Self.used(load.disk_used, load.disk_total), share: load.disk, old: old, help: when)
        }.accessibilityIdentifier("server-disk")
    }

    /// "11,9 of 74,8 GB used", or nil where a part was not read.
    static func used(_ used: Double?, _ total: Double?) -> String? {
        guard let used, let total, total > 0 else { return nil }
        return LoadWords.used(used, of: total)
    }

    private func loadValue(_ words: String?, share: Double?, old: Bool, help: String?) -> some View {
        Text(words ?? String(l10n: "Not reported")).multilineTextAlignment(.trailing).textSelection(.enabled)
            // A new reading rolls to its digits, as on the Agents page and a server's card (`rolls`).
            .rolls(words: words ?? "")
            .foregroundStyle(!old && ServerLoad.isHigh(share ?? 0) ? Color.orange : FleetStyle.muted)
            .help(help ?? "")
    }

    /// **Security in one row**: the private network and, on a server, its firewall and its automatic security updates
    /// (`securityParts`: a Mac's firewall is its owner's choice).
    /// A tick when all are on; a cross that names what is off, with Report a problem, because the fix is work on the
    /// machine itself. Each one, and the security updates that wait, are behind the mark.
    private func securityRow(_ server: ServerEntry, _ security: ServerReading.Security) -> some View {
        let parts = server.securityParts(security, at: time)
        let off = parts.filter { $0.on == false }.map(\.name)
        let state: MarkState = !off.isEmpty ? .bad : parts.contains { $0.on == nil } ? .unknown : .good
        let waiting = (security.pending_security ?? 0) > 0 ? " · " + String(l10n: "\(security.pending_security ?? 0) security updates are waiting.") : ""
        return FormMarkRow(title: String(l10n: "Security"), state: state, symbol: "lock.shield",
                           words: !off.isEmpty ? Servers.offWords(parts) : state == .good ? String(l10n: "All on") : String(l10n: "Not reported"),
                           detail: parts.map { "\($0.name): \($0.words)" }.joined(separator: " · ") + waiting,
                           act: state == .bad ? problem : nil,
                           whoActs: state == .unknown ? String(l10n: "The server reports these with its own reading.") : nil,
                           identifier: "server-security")
    }

    /// **The agents on this server, in one card** (the owner's yes of 13 November 2026 to the picture; five cards stood
    /// here, each with its provider, the same account and the same usage, and a Terminal row): one line for each agent
    /// in the columns of the Servers cards (`AgentUsageLine`), the windows' heads on the card's heading, a click that
    /// opens the agent, and its Terminal and Screen Sharing at the line's end. The widest layout that fits the page.
    @ViewBuilder private func agentsCard(_ server: ServerEntry) -> some View {
        let bars = UsageBar.bars(for: store.state?.agents ?? [], time: time, isFresh: store.isFresh)
        let columns = UsageBar.columns(server.agents.compactMap { bars[$0] }, at: time)
        let parts = ServerCards.parts(columns)
        let layouts = ServerCardLayout.candidates(role: ServerCards.roleWidth(server.agents),
                                                  account: ServerCards.accountWidth(server.agents, store: store), parts: parts)
        ViewThatFits(in: .horizontal) {
            agentsBlock(server, layout: layouts[0], parts: parts, columns: columns, bars: bars)
            if layouts.count > 3 { agentsBlock(server, layout: layouts[1], parts: parts, columns: columns, bars: bars) }
            agentsBlock(server, layout: layouts[layouts.count - 2], parts: parts, columns: columns, bars: bars)
            agentsBlock(server, layout: layouts[layouts.count - 1], parts: parts, columns: columns, bars: bars)
        }
    }

    /// The Agents heading with the windows' heads over their cells on a wide card, and the card of its lines.
    private func agentsBlock(_ server: ServerEntry, layout: ServerCardLayout, parts: ServerCardLayout.Parts,
                             columns: [String], bars: [String: UsageBar]) -> some View {
        let access = server.agents.contains { reading(of: $0).map(Self.hasScreen) ?? false } ? Self.screenAccess : Self.terminalAccess
        // The start of a wide line before its cells: the glyph, the role, the logo and the account.
        let lead = layout.role.flatMap { role in layout.account.map { parts.glyph + parts.small + role + parts.roleToAccount + $0 } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                if let lead, !columns.isEmpty {
                    Text("Agents").frame(width: CGFloat(lead) + FormMetrics.rowInset - 2, alignment: .leading)
                    HStack(spacing: CGFloat(parts.gap)) {
                        ForEach(columns, id: \.self) { title in
                            Text(title).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
                                .frame(width: CGFloat(parts.wideCell), alignment: .leading)
                        }
                    }.padding(.leading, CGFloat(parts.gap)).accessibilityHidden(true)
                    Spacer(minLength: 0)
                } else {
                    Text("Agents")
                    Spacer(minLength: 0)
                }
            }
            .font(FormMetrics.heading).foregroundStyle(FleetStyle.text).accessibilityAddTraits(.isHeader)
            .frame(minHeight: FormMetrics.headingRow).padding(.leading, 2)
            FormSection {
                ForEach(server.agents, id: \.self) { name in
                    agentLine(name, layout: layout, parts: parts, columns: columns, bar: bars[name], access: access)
                }
            }
        }
    }

    /// One agent's line: the agent, which opens its page, then its Terminal and its Screen Sharing.
    private func agentLine(_ name: String, layout: ServerCardLayout, parts: ServerCardLayout.Parts, columns: [String],
                           bar: UsageBar?, access: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button { store.destination = .agentDetail(name, .settings) } label: {
                AgentUsageLine(store: store, name: name, layout: layout, parts: parts, columns: columns, bar: bar)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open the agent").accessibilityIdentifier("server-agent-\(name)")
            Group {
                if let reading = reading(of: name),
                   reading.sshURL != nil || reading.screenSharingConnection != nil || reading.screenSharingURL != nil {
                    MachineAccessButtons(reading: reading, fresh: store.isFresh && reading.isCurrent(at: time))
                        .labelStyle(.iconOnly)
                } else {
                    Color.clear.frame(height: 1)
                }
            }
            .frame(width: access, alignment: .trailing).padding(.leading, CGFloat(parts.gap))
        }
        .padding(.horizontal, FormMetrics.rowInset).frame(minHeight: FormMetrics.row)
    }

    /// The machine reading of one agent here: its Terminal and its Screen Sharing come from it.
    private func reading(of agent: String) -> MachineStatus? { readings.first { $0.agent == agent } }

    private static func hasScreen(_ reading: MachineStatus) -> Bool {
        reading.screenSharingConnection != nil || reading.screenSharingURL != nil
    }

    /// The end of a line: Terminal alone, or Terminal, Screen Sharing and its Disconnect, each a mark of 16 points.
    private static let terminalAccess: CGFloat = 20
    private static let screenAccess: CGFloat = 16 * 3 + 12 * 2

    /// The one thing a cross carries when the work is on the machine itself and no button of this app does it:
    /// the report window, which reads the whole fleet and carries this reading to one of his own agents.
    private var problem: (words: String, run: () -> Void) {
        (String(l10n: "Report a problem"), { openWindow(id: FounderizerApp.reportWindow) })
    }

    /// Remove server, a danger button at the end of the page, with the hub's refusal under it: no row of its own named
    /// the same as its button, and no line under it (D-2).
    @ViewBuilder private func removal(_ server: ServerEntry) -> some View {
        VStack(alignment: .leading, spacing: FleetSpace.inside) {
            Button("Remove server") { Task { await ask(server) } }.buttonStyle(FleetDangerButtonStyle())
                .disabled(removing || !store.canWrite || server.job?.isOpen == true)
                .help("It leaves Founderizer. Its files stay on the server, and it can join again with a new line.")
                .accessibilityIdentifier("server-remove")
            if let error {
                Text(error).font(FormMetrics.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
        .fleetModal(item: $bought) { removal in
            BoughtRemovalCard(removal: removal, canWrite: store.canWrite) { bought = nil } remove: {
                await removeBought(server, removal)
            }
        }
    }

    /// **Remove server**: a server that this Mac bought at a provider that bills by the month asks first, with the date
    /// until which it is paid (the owner's "Remove ends the renewal" of 25 November 2026); any other goes at once.
    private func ask(_ server: ServerEntry) async {
        // The press waits while the provider is read: a second press would start a second remove.
        guard !page.removal.busy else { return }
        let scope = page.scope
        page.removal = .reading(kept: page.removal.words)
        let found: (CloudProvider, String)?
        do {
            found = try await Self.boughtAt(server.name, hub: store.hub)
        } catch {
            // A server that may be one that this Mac bought, at a provider that cannot be read now: no remove, so that
            // the fleet never loses a server whose renewal goes on.
            page.set(.stopped(String(l10n: "This server may renew each month, and its provider cannot be read now: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription) Try again.")), of: scope)
            return
        }
        guard page.scope == scope else { return }
        page.removal = page.removal.words.map(ServerPageState.Removal.stopped) ?? .idle
        guard let (provider, id) = found else { await remove(server); return }
        bought = BoughtRemoval(name: server.name, provider: provider, serverID: id)
        let until = try? await CloudServers(provider: provider).paidUntil(id: id)
        if page.scope == scope, bought?.serverID == id { bought?.until = until }
    }
    /// **Where a server of this name was bought monthly for this hub**: by its build's record and the id that the
    /// provider gave. A purchase of this hub whose provider gave no id (a payment that it still took, say) is found by
    /// its name at that record's provider alone: a name is no proof of a server that this Mac bought, so no other
    /// provider and no other hub's server is read.
    private static func boughtAt(_ name: String, hub: URL) async throws -> (CloudProvider, String)? {
        let records = BuildRecords.shared.all()
        if let record = BoughtServers.record(named: name, hub: hub, in: records), let id = record.serverID {
            return (record.provider, id)
        }
        let lower = name.lowercased()
        guard let unanswered = BoughtServers.unanswered(named: name, hub: hub, in: records) else { return nil }
        let listed = try await CloudServers(provider: unanswered.provider).servers()
        return listed.first { $0.name.lowercased() == lower || $0.name.lowercased().hasPrefix(lower + ".") }
            .map { (unanswered.provider, $0.id) }
    }

    /// The renewal ends at the provider first, then the hub removes the server: a provider that refuses leaves the
    /// server in the fleet, and nothing is paid for a server that is gone from it. nil, or the words of the stop.
    private func removeBought(_ server: ServerEntry, _ removal: BoughtRemoval) async -> String? {
        let scope = page.scope, hub = store.hub, database = store.state?.db
        if !renewalOff.contains(removal.serverID) {
            do {
                _ = try await CloudServers(provider: removal.provider).deleteServer(id: removal.serverID)
                renewalOff.insert(removal.serverID)
            } catch {
                let why = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                // The page's own line says it too: a card that was closed meanwhile shows nothing.
                let words = String(l10n: "\(removal.provider.name) did not end the renewal: \(why)")
                page.set(.stopped(words), of: scope)
                return words
            }
        }
        guard page.scope == scope else { return nil }
        guard let refused = await remove(server, scope: scope, hub: hub, database: database) else {
            if page.scope == scope { bought = nil }; return nil
        }
        let words = String(l10n: "The renewal is off at \(removal.provider.name). \(refused)")
        page.set(.stopped(words), of: scope)
        return words
    }

    /// Try again on a deleted agent's removal that stopped: the hub gives its server the job again. One at a time, and
    /// the hub's refusal shows only on the page of the server that it was pressed on.
    private func removeAgain(_ agent: String) {
        guard page.again != .sending else { return }
        let scope = page.scope
        page.again = .sending
        Task {
            let refused = await AgentDeletion.send(store: store, agent: agent)
            guard page.scope == scope else { return }
            page.again = refused.map(ServerPageState.Again.refused) ?? .idle
        }
    }

    /// The hub removes the server: nil, or the words of its stop. The page goes to Servers only while it still shows
    /// that server.
    @discardableResult
    private func remove(_ server: ServerEntry, scope: String? = nil, hub: URL? = nil, database: String? = nil) async -> String? {
        guard let database = database ?? store.state?.db else { return page.removal.words }
        let scope = scope ?? page.scope, hub = hub ?? store.hub
        page.removal = .removing
        let words: String?
        do {
            let team = try await HubClient().team(hub: hub, database: database)
            _ = try await HubClient().removeServer(hub: hub, database: database, client: store.installation,
                                                   server: server.name, sha256: team.sha256)
            // Package 4 of the vault's gates: this Mac signs no pin of that machine again, and sends its unpin by itself.
            if store.hub == hub { store.vaultModel().removed(server.name, store: store) }
            words = nil
        } catch let HubError.refusal(refused) { words = refused.words }
        catch { words = String(l10n: "The hub has not answered. Try again.") }
        guard page.scope == scope else { return words }
        page.removal = words.map(ServerPageState.Removal.stopped) ?? .idle
        if words == nil { store.destination = .settings(.servers) }
        return words
    }

    private func value(_ text: String) -> some View {
        Text(text).foregroundStyle(FleetStyle.muted).multilineTextAlignment(.trailing).textSelection(.enabled)
    }


    /// Reads the per-agent machine readings once. A read that fails keeps the last ones, so a sign-in waiting on
    /// the face does not come and go with one unanswered request.
    ///
    /// It takes the hub's `machines` feature and nothing narrower. The sign-in was once the only thing here that
    /// needed these readings; the connection this page reads the checks over now comes from them too, and a page
    /// that asked the owner to type an address because his hub offers no machine sign-in would be asking him for
    /// a fact it is holding.
    private func readMachines() async {
        guard store.isFresh, store.state?.ui_features?.contains("machines") == true,
              let database = store.state?.db else { return }
        let hub = store.hub
        guard let read = try? await HubClient().machines(hub: hub, database: database), !Task.isCancelled,
              store.hub == hub, store.state?.db == database else { return }
        store.keep(read, as: "machines")
    }

    /// Reads the servers every 5 seconds while the page shows, every 2 seconds while a job of this server goes on
    /// or a sign-in waits for the owner — the link and the code must be on the screen as soon as the machine has
    /// them. The machine readings come in this same loop, never in one of their own.
    private func poll() async {
        while !Task.isCancelled {
            if let database = store.state?.db, store.isFresh {
                let hub = store.hub
                if offered {
                    let read = try? await HubClient().servers(hub: hub, database: database)
                    guard !Task.isCancelled else { return }
                    if store.hub == hub, store.state?.db == database {
                        if let read { list = read; page.reads.answered() } else { page.reads.fail(reason: nil) }
                    }
                    await readMachines()
                    // The one word of each server's page comes from this reading. A read that fails keeps the
                    // last one, so the word does not come and go with one unanswered request.
                    if let read = try? await HubClient().health(hub: hub, database: database),
                       store.hub == hub, store.state?.db == database { health = read }
                }
            }
            // A sign-in that runs for an agent of this server, also one of Codex of its screen tasks (`ScreenSignIn`).
            let signingIn = signInOffered && readings.contains { server?.agents.contains($0.agent) == true && $0.login?.isOpen == true }
            do { try await store.nap(server?.job?.isOpen == true || signingIn ? 2 : 5) } catch { return }
        }
    }
}

/// **What an agent runs on**, as the Servers list and a server's page say it: the provider, the address of its
/// account (the provider's name where no address is read) and the used share of each window of that account, in
/// words and without a bar (the owner, 27 October 2026: "here I should see the AI provider and the account being used
/// as well as the usage % value!", and of the bars: "both %, no bar"). The provider, the plan, each window's full
/// name and reset, and the age of an old reading are on hover.
struct AgentAccount {
    let provider: String
    /// The account's address, the provider's name without one, or Local model.
    let name: String
    /// "5 h 0% · 7 d 12%", Not reported, or nothing for a local model.
    let usage: String
    /// The reading is old: its numbers are muted, and its time is on hover.
    let old: Bool
    let help: String
    let usageHelp: String

    @MainActor init(_ agent: FleetAgent, store: FleetStore) {
        let time = store.state?.time ?? 0
        // **An agent on a key or a model server** (picture 9, his "Yes, as shown"): the AI that he picked, and "Key" or
        // the model server's address where a plan has its email; no usage, because neither has an allowance.
        if let account = agent.model_account, let picked = agent.modelProvider {
            provider = picked.label
            name = account.accountWords
            help = [picked.label, account.kind == "server" ? account.address : nil].compactMap { $0 }.joined(separator: " · ")
            usage = ""; old = false; usageHelp = ""
            return
        }
        provider = providerName(agent.runtime)
        let address = AccountEmail(limits: agent.accountLimits, at: time, fresh: store.isFresh,
                                   features: store.state?.ui_features ?? [])
            .flatMap { email -> String? in
                switch email {
                case .current(let value), .old(let value): value
                case .unknown: nil
                }
            }
        name = agent.local_model == true ? String(l10n: "Local model") : address ?? provider
        let bar = UsageBar.bars(for: store.state?.agents ?? [], time: time, isFresh: store.isFresh)[agent.name]
        help = [provider, bar?.reading?.plan, address].compactMap { $0 }.joined(separator: " · ")
        guard bar?.isLocalModel != true else {
            usage = ""; old = false; usageHelp = ""; return
        }
        guard let reading = bar?.reading, !reading.windows.isEmpty else {
            usage = String(l10n: "Not reported"); old = false; usageHelp = bar?.problem ?? ""; return
        }
        let windows = reading.ownWindows(at: time)
        old = !store.isFresh || reading.isStale(at: time)
        usage = windows.map { "\($0.shortLabel) · \(Int($0.used_percent.rounded()))%" }.joined(separator: " · ")
        usageHelp = (windows.map { window -> String in
            let used = window.used_percent.formatted(.number.precision(.fractionLength(0...1)))
            guard let resets = window.resets_at else { return String(l10n: "\(window.label): \(used)% used") }
            return String(l10n: "\(window.label): \(used)% used, resets \(fleetDate(ResetLine.minute(resets)))")
        } + [old ? String(l10n: "Last reading \(fleetDate(reading.collected_at))") : nil,
             bar?.limit.map { String(l10n: "Usage limit until \(fleetComingTime($0.until, now: time))") }].compactMap { $0 })
            .joined(separator: "\n")
    }
}

/// One agent's `AgentAccount` in a row of the Servers list: the provider's mark and the account, then the shares in
/// one column, so that the shares of every row stand at one place.
struct AgentAccountLine: View {
    @Bindable var store: FleetStore
    let agent: FleetAgent
    /// A column of the Servers table: the account and the shares each in a column as wide in every row.
    var table = false
    /// The shares' column: the width of "5 h · 100% · 7 d · 100%" in the row's 12-pt figures.
    static let usageWidth: CGFloat = ("5 h · 100% · 7 d · 100%" as NSString)
        .size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).width.rounded(.up)
    /// The account's column at its widest.
    static let accountWidth: CGFloat = 230
    /// **The least an account keeps: its mark and eight characters** (T-17, fix round 2: "fo", "v", "s" at 960 pt).
    static let accountLeast: CGFloat = 14 + 6 + ("founder@" as NSString)
        .size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width.rounded(.up) + 10

    var body: some View {
        let account = AgentAccount(agent, store: store)
        let name = HStack(spacing: 6) {
            ProviderIcon(runtime: agent.runtime, provider: agent.modelProvider, size: 14)
            Text(account.name).lineLimit(1).truncationMode(.middle)
        }.help(account.help)
        // **The shares are never cut** (T-17: "5 h · 34…" at every width): their column is as wide as two windows at
        // their widest and never narrower than its own words, and the account gives way to "…" in their place.
        let usage = Text(account.usage).monospacedDigit().lineLimit(1).fixedSize().rolls(words: account.usage)
            .foregroundStyle(account.old ? FleetStyle.muted : FleetStyle.text).help(account.usageHelp)
        if table {
            HStack(spacing: 12) {
                name.frame(minWidth: Self.accountLeast, idealWidth: Self.accountLeast, maxWidth: Self.accountWidth,
                           alignment: .leading)
                usage.frame(width: Self.usageWidth, alignment: .leading)
            }
        } else {
            // Under the server's name, in a narrow window: the account keeps its eight characters, and the shares go
            // on a line of their own when the two do not fit side by side.
            ViewThatFits(in: .horizontal) {
                // Side by side while its eight characters and the shares fit; the account gives way to "…" first.
                HStack(spacing: 12) {
                    name.frame(minWidth: Self.accountLeast, idealWidth: Self.accountLeast, maxWidth: Self.accountWidth,
                               alignment: .leading)
                    usage
                }
                VStack(alignment: .leading, spacing: 4) {
                    name.frame(minWidth: Self.accountLeast, maxWidth: Self.accountWidth, alignment: .leading)
                    usage
                }
            }
        }
    }
}

/// **The question before the remove of a server that this Mac bought monthly**, as the owner drew it on 25 November
/// 2026: its name, until when its provider keeps it paid, and Cancel or Remove, in a card over the page
/// (`fleetModal`).
struct BoughtRemoval: Identifiable {
    let name: String
    let provider: CloudProvider
    let serverID: String
    /// Until when the provider keeps it paid, once read; nil until then, or where the provider does not say.
    var until: Date?
    var id: String { serverID }
}

struct BoughtRemovalCard: View {
    let removal: BoughtRemoval
    let canWrite: Bool
    let close: () -> Void
    let remove: () async -> String?
    @State private var busy = false
    @State private var refusal: String?

    var body: some View {
        VStack(spacing: 14) {
            Text("Remove \(removal.name)?").font(FormMetrics.title).accessibilityAddTraits(.isHeader)
            Text(BoughtServers.line(removal.provider, until: removal.until)).foregroundStyle(FleetStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let refusal {
                Text(refusal).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("bought-remove-refusal")
            }
            HStack(spacing: 8) {
                Button("Cancel") { close() }.buttonStyle(FleetOutlineButtonStyle()).keyboardShortcut(.cancelAction)
                    .disabled(busy)
                if busy {
                    ShimmeringWords(text: String(l10n: "Removing")).accessibilityElement().accessibilityLabel("Removing")
                } else if canWrite {
                    Button("Remove", role: .destructive) {
                        Task {
                            busy = true; refusal = nil
                            refusal = await remove()
                            busy = false
                        }
                    }
                    .buttonStyle(FleetDangerButtonStyle()).accessibilityIdentifier("bought-remove-confirm")
                }
            }.padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(22).frame(width: 360)
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
    }
}

/// **How a page's reads of the hub stand, as one value**: answered, or failing since the first of the reads that
/// failed in a row, with the hub's own line about the read that it refused when it wrote one. One break of them says
/// nothing (`FleetStore.pageReadingIsOld`), so the time of the first failure stays while they go on failing.
struct ReadFailures: Equatable {
    enum State: Equatable {
        case answered
        case failing(since: ContinuousClock.Instant, reason: String?)
    }

    private(set) var state = State.answered

    var failed: Bool { state != .answered }
    var failedSince: ContinuousClock.Instant? {
        if case .failing(let since, _) = state { return since }
        return nil
    }
    var reason: String? {
        if case .failing(_, let reason) = state { return reason }
        return nil
    }

    mutating func answered() { state = .answered }

    /// A read failed, with the hub's own words or none.
    mutating func fail(reason: String?, at now: ContinuousClock.Instant = .now) {
        state = .failing(since: failedSince ?? now, reason: reason)
    }
}

/// **A server page's own state, of the one server that it shows** (`ServerPage`): its reads, its remove and the Try
/// again of a deleted agent's removal. Work that ends after the page went to another server or hub writes nothing
/// here (`set(_:of:)`, `scope`).
struct ServerPageState {
    /// The remove of the server: none, the read of its provider (a stop before it stays on the screen meanwhile), the
    /// hub's remove, or its stop. A press waits while one goes on.
    enum Removal: Equatable {
        case idle
        case reading(kept: String?)
        case removing
        case stopped(String)

        var busy: Bool {
            switch self {
            case .reading, .removing: true
            case .idle, .stopped: false
            }
        }

        var words: String? {
            switch self {
            case .reading(let kept): kept
            case .stopped(let words): words
            case .idle, .removing: nil
            }
        }
    }

    /// Try again on a deleted agent's removal: none, on its way to the hub, or refused in the hub's words.
    enum Again: Equatable {
        case idle
        case sending
        case refused(String)

        var words: String? {
            if case .refused(let words) = self { return words }
            return nil
        }
    }

    /// The hub and the server that this state is of.
    private(set) var scope: String?
    var reads = ReadFailures()
    var removal = Removal.idle
    var again = Again.idle

    /// The page shows `scope` now: the state of another server goes. True when it went.
    mutating func show(_ scope: String) -> Bool {
        guard scope != self.scope else { return false }
        self = ServerPageState()
        self.scope = scope
        return true
    }

    /// The end of a remove's step, for the server of `scope` only.
    mutating func set(_ removal: Removal, of scope: String?) {
        if scope == self.scope { self.removal = removal }
    }
}
