import AppKit
import FleetCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings > System status: **is my fleet connected, and is there anything I must do.**
///
/// The owner, 20 October 2026, reading his own Settings: "I only want to know if everything is connected like in
/// the System Status". So this page is that answer and the whole of it — one card, one row for each thing that can
/// be connected or not, each answered by a mark, with what stands behind it on the mark itself. Three rows that
/// were not that answer are gone: the hub's git revision, which meant nothing to him; "Agents answering 4 of 4",
/// which the rows themselves now say; and the headline that said there was no problem, which is the row he cuts.
///
/// **This Mac's own connection is the first row, and its fix is here.** It used to be a sentence and an address
/// field on Settings > General, where he met the address every day and could change it on any of them: "I have no
/// idea why we need to show the user and give it the option to change it!". The field is now what a cross carries
/// — it opens under the row when the hub does not answer, and behind the tick's own button when he asks for it —
/// so the ordinary day shows one mark, and the day the address really moves still has its one field.
///
/// **Your hub and What to do, and nothing that another section of Settings says** (the owner's map of 28 October
/// 2026, D-4: "System status (Your hub and What to do, one item per server)"). Its list of servers was the Servers
/// section's list a second time, each server's mark is on its row there, and the release it named is the first row of
/// Updates, beside it in the same sidebar.
///
/// **So the hub writes the fix and this page draws the button.** Every warning carries a `fix` line and, when it
/// is about one agent, that agent's name (owner API 1.5). This page reads those and `kind`; it parses no prose and
/// invents no advice. `FleetHealth.Warning.act` is the one place that decides what the button is, so a new warning
/// kind on the hub gets a button here, not a blank row.
///
/// **Nothing on it can disagree with anything else on it.** The marks and What to do are drawn from one `reading`,
/// replaced whole by each read, so there is no state in which the page says a thing needs him and does not say
/// which — and no state in which it keeps saying it after his hub has stopped.
struct HealthView: View {
    @Bindable var store: FleetStore
    @Environment(\.openWindow) private var openWindow
    /// The readings are the store's (`FleetStore.reading`): the page he saw last is there in its first frame when he
    /// comes back. The health is the reading a server's page draws too.
    private var reading: FleetHealth? {
        get { store.reading("servers.health") } nonmutating set { store.keep(newValue, as: "servers.health") }
    }
    /// The hub's health, read before the page first opens (`PagePrefetch`): System status and every server's page draw it.
    static let prefetch = PagePrefetch("servers.health") { try await HubClient().health(hub: $0, database: $1) }
    /// **This visit's reads** (`PageReadStreak`): nil until its first read has answered, then whether they reach the hub
    /// or fail, with the hub's words and the time of the first failure in a row (one break of them says nothing,
    /// `FleetStore.pageReadingIsOld`). Until it answers a first visit draws the hub's own row only, and what the read
    /// brings — the hub's figures and What to do — comes in one frame after it. Each hub and generation starts it again.
    @State private var answer: PageReadStreak?
    /// The page's reads: a press of Refresh while one is on its way runs one more when it ends (`RunAgain`), so the
    /// button that looks ready always acts.
    @State private var reads = RunAgain()
    @State private var copy = FleetCopyModel()
    /// He asked to change the hub address. A hub that does not answer opens it by itself.
    @State private var changingAddress = false
    /// Update fleet sends its requests: the agent whose request is on its way, of the agents it had at the press.
    @State private var updating: (at: Int, of: Int)?

    private var showsAddress: Bool { changingAddress || !store.isFresh }
    /// What the read brings is drawn: this visit's read has answered, the page has the reading from before, or no hub
    /// answers to read it from.
    private var ready: Bool { answer != nil || !store.isFresh || reading != nil }

    var body: some View {
        FleetPage("System status") {
            connected
            if ready, noOwnerKey || !(reading?.warnings.isEmpty ?? true) {
                // What to do from a kept reading waits a second for the read that can clear it (the loading contract, C4.4).
                // At once, from the reading kept last: these are the hub's own words about its machines, and the read
                // that starts changes them in place. Held for its second, What to do came 50 ms after the page on
                // every visit.
                toPutRight(reading)
            }
        } actions: {
            // A press while a read is on its way reads once more after it: the button stays as it is. **Only while it
            // can act** (never grey): while the hub does not answer, the window's notice has Try again.
            if store.isFresh {
                IconButton(symbol: "arrow.clockwise", words: String(l10n: "Refresh system status")) { Task { await refresh() } }
            }
        }
        .font(FleetStyle.body).background(FleetStyle.canvas)
        // **It reads again while it shows, as every other live screen of this app does.** It read once, when
        // the page opened, and then stood there: the owner met it on 20 October 2026 saying "One thing needs
        // you" fifty-one minutes after his hub had stopped saying so — the copy warning had cleared and nothing
        // told the page. "I see that one thing needs me and there is nowhere to be seen!! come on, it is
        // frustrating! are you sure I need to do something?!". A page whose whole job is to be current was the
        // one page that was not. Fifteen seconds, the same as the other secondary reads.
        .task(id: "\(store.hub)/\(store.state?.db ?? "")") {
            // Another hub or generation: the reads of the last one, and what its Save copy said, say nothing to it.
            answer = nil
            copy.forget()
            while !Task.isCancelled {
                await refresh()
                // Again in 3 s after a read that failed, as the lists do: its row goes as soon as the hub is back.
                do { try await store.nap(answer?.isFailing == true ? 3 : 15) } catch { return }
            }
        }
    }

    // ---------------------------------------------------------------- is everything connected

    /// The whole answer, in one card for each **kind of thing that can be connected**: his hub, and a copy that is not
    /// being kept. The servers his agents run on and the release are the Servers and Updates sections' own (D-4).
    ///
    /// It was one undivided list, and the owner read it on 20 October 2026: "consider the list of checks you
    /// added, they dont make any sense, there is no organization, you put rows that are servers, a row that's
    /// your hub... it does not feel professional. Rearrange them and make it make sense!". He was right: a hub, a
    /// machine and a version number answer three different questions, and a reader of one flat column has to work
    /// out which question each row is answering before the mark beside it means anything.
    ///
    /// **A heading is not a sentence.** Each row is still one mark with everything behind it, which is the rule
    /// he set for every screen; the headings only say what the marks under them are marks of. The copy's card is
    /// there only when a copy he asked for is not kept.
    private var connected: some View {
        Group {
            FormSection("Your hub") {
                FormMarkRow(title: String(l10n: "Connected"), state: store.isFresh ? .good : .bad, words: store.connectionLabel,
                            detail: hubDetail,
                            act: showsAddress ? nil : (String(l10n: "Change the address"), { changingAddress = true }),
                            whoActs: showsAddress ? String(l10n: "The address is below.") : nil,
                            identifier: "health-hub")
                if showsAddress { address }
                // A hub that answers this app and not its own status is one more thing that is not connected, so
                // it is one more row of this card, with the one thing he can do about it.
                // Not while the window's notice says the outage (`FleetStore.hubNoticeShows`; fix round 3, item 33).
                // **One break of the hub says nothing** (17 November 2026): only once its reads have failed one whole
                // break.
                if let error = answer?.words, !store.hubNoticeShows, store.pageReadingIsOld(failedSince: answer?.failedSince) {
                    FormMarkRow(title: String(l10n: "The hub's own status"), state: .bad, words: String(l10n: "Cannot be read"), detail: error,
                                act: (String(l10n: "Report a problem"), { openWindow(id: FounderizerApp.reportWindow) }),
                                identifier: "health-error")
                }
                if ready, let reading { hubFacts(reading) }
            }
            // The only thing about copies that belongs on this page: one he asked for and is not getting.
            // Everything he sets, the copy he takes himself and the way back are Settings > Backup.
            if ready && copyNotKept {
                FormSection("Backup") { copyRow }
            }
        }
    }

    /// What the hub row holds: where this Mac is connected, and when it last heard back. A hub that does not
    /// answer carries the hub's own words instead, which is the only thing that says why.
    private var hubDetail: String? {
        // A Mac that was never given a hub has no address to show and no failure of a hub to tell: the address of no
        // hub stood here with "This Mac cannot find your hub" (`FleetStore.hubIsUnset`).
        if store.hubIsUnset { return nil }
        let where_ = store.hub.absoluteString
        if let trouble = store.connectionError { return "\(where_) — \(trouble)" }
        guard let last = store.lastSuccess else { return where_ }
        return String(l10n: "\(where_) · last refresh \(last.formatted(date: .omitted, time: .standard))")
    }

    /// The one field this page keeps, and it is not on the face of it: the hub moves about once in the life of a
    /// fleet, so the address shows when the hub does not answer and when he asks for it, and never otherwise.
    private var address: some View {
        FormRow("Hub address") {
            HStack(spacing: 8) {
                TextField(text: $store.addressText, prompt: Text(verbatim: "")) { Text("Hub address") }
                    .fieldPlaceholder(String(l10n: "Hub address"), shows: store.addressText.isEmpty).fleetField().frame(width: 230)
                    .onSubmit { Task { await connect() } }.accessibilityIdentifier("hub-address")
                Button("Connect") { Task { await connect() } }.buttonStyle(FleetOutlineButtonStyle())
                    .disabled(store.sending).accessibilityIdentifier("hub-connect")
            }
        }
    }

    /// A copy he asked for and is not getting. It is on this card and not behind Details, because the folder he
    /// chose can be renamed, unplugged or signed out of, and a copy that quietly stopped is the one failure a
    /// backup must never keep to itself. A copy that is being kept says nothing here: the hub's own `backup_old`
    /// warning is what speaks when one goes missing.
    private var copyNotKept: Bool {
        let schedule = store.copies.schedule
        return schedule.on && (!schedule.hasFolder || schedule.failure != nil)
    }

    private var copyRow: some View {
        let schedule = store.copies.schedule
        let gone = !schedule.hasFolder
        return FormMarkRow(title: String(l10n: "A copy of your fleet"), state: .bad,
                           words: gone ? String(l10n: "No folder") : String(l10n: "Not kept"),
                           detail: gone ? String(l10n: "Founderizer has no folder to put a copy in, so it keeps none.")
                               : schedule.failure,
                           act: gone ? (String(l10n: "Choose a folder"), { store.copies.choose() })
                               : (String(l10n: "Open Backup"), { store.destination = .settings(.backup) }),
                           identifier: "health-copy")
    }

    // ---------------------------------------------------------------- what to do about it

    /// **This Mac could not register its key for the hub by itself** (`OwnerKeyModel.cannot`): the hub is one from
    /// before the key, this Mac reads it, and it has no SSH connection to the hub's server that the registration can
    /// use. Then the hub knows this Mac by its address alone, and so a VM or a container on this Mac too.
    private var noOwnerKey: Bool { store.isFresh && store.keyModel().cannot }

    /// The one block that this Mac says itself (the owner's yes of 14 November 2026 to its picture, "One row in System
    /// status"): what is wrong, and the one line that puts it right, which he runs on the hub's server.
    private var ownerKeyBlock: some View {
        FormBlock(String(l10n: "The hub knows this Mac by its address only"),
                  detail: String(l10n: "A program in a VM or a container on this Mac can act as you. Run this on the hub's server:")) {
            Text(verbatim: "sh hub.sh --reclaim")
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(FleetStyle.text)
                .textSelection(.enabled)
        }
        .accessibilityIdentifier("health-warning-owner-key")
    }

    /// One block for each thing that is wrong: what the hub said, the line it wrote for putting it right, and the one
    /// button that does it.
    ///
    /// **One block for each server** (D-4 and D-2, the owner's yes of 28 October 2026: "one item per server"; "Mini's
    /// two become one"). The hub raises one warning for each fact, so one server that went quiet stood here twice —
    /// "Mini is not answering", "Mini sent no status" — each with its own "Open Mini". The warnings about one agent's
    /// server are one block now: the first one's title, what the hub said in each, and each button once.
    private func toPutRight(_ reading: FleetHealth?) -> some View {
        FormSection("What to do", footer: copy.said ?? copy.failure) {
            if noOwnerKey { ownerKeyBlock }
            if let reading { hubBlocks(reading) }
        }
    }

    @ViewBuilder private func hubBlocks(_ reading: FleetHealth) -> some View {
        Group {
            // One block for each agent's server, each fact once (`FleetHealth.blocks`, which Report a problem draws too).
            ForEach(Array(FleetHealth.blocks(reading.warnings, manager: store.state?.agents.first(where: { $0.role == "manager" })?.name,
                                             reportsOff: reportsOff).enumerated()), id: \.offset) { _, block in
                if !block.updates.isEmpty {
                    updates(block, reading: reading)
                } else {
                    FormBlock(block.title, detail: block.detail) {
                        VStack(alignment: .leading, spacing: 9) {
                            if !block.fixes.isEmpty {
                                Text(block.fixes.joined(separator: " "))
                                    .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack(spacing: FleetSpace.actions) {
                                ForEach(Array(block.acts.enumerated()), id: \.offset) { _, act in button(for: act, reading: reading) }
                            }
                        }
                    }
                    .accessibilityIdentifier("health-warning-\(block.first.kind)")
                }
            }
        }
    }

    /// **The agents that run an older version: one table and one button** (the owner, 4 November 2026: "this should be a
    /// table and why woudl we want to update one but not the others? there should be a button to update the fleet, and
    /// simplify this!", and his yes to its mockup). The title says how many, Update fleet stands beside it, and each
    /// agent is a row of the card: its glyph and name, its role and its server, and "Update failed" where its last
    /// update failed.
    @ViewBuilder private func updates(_ block: FleetHealth.Block, reading: FleetHealth) -> some View {
        let list = store.reading("servers.list") as ServerList?
        // The role beside the label, none where the role is the label ("Fleet Manager" stands once).
        let role = { (agent: String) in AgentNames.shared.role(agent) ?? "" }
        let server = { (agent: String) in list?.server(of: agent)?.name ?? "" }
        let failures = Set(block.warnings.filter { $0.kind == "machine_failed" }.compactMap(\.agent))
        // Every column as wide as its widest entry, so the rows' columns stand at one place, and every row takes one
        // line or two at the same window width.
        let names = Self.width(block.updates.map(\.agentLabel)) + GlyphSize.inline + 8
        let roles = Self.width(block.updates.map(role))
        let servers = Self.width(block.updates.map(server))
        let failed = failures.isEmpty ? 0 : (String(l10n: "Update failed") as NSString)
            .size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width.rounded(.up)
        FormBlock(block.title) { EmptyView() } accessory: { button(for: .updateFleet(block.updates), reading: reading) }
            .accessibilityIdentifier("health-warning-update")
        ForEach(block.updates, id: \.self) { agent in
            let who = HStack(spacing: 8) {
                AgentGlyph(name: agent, size: GlyphSize.inline)
                Text(agent.agentLabel).foregroundStyle(FleetStyle.text)
            }.frame(width: names, alignment: .leading)
            let mark = Text(failures.contains(agent) ? "Update failed" : "").font(FormMetrics.detail).foregroundStyle(.orange)
                .frame(width: failed, alignment: .trailing)
            // One line while it fits; in a narrow window the server and the mark go on a second line under the name.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    who
                    if roles > 0 { Text(role(agent)).foregroundStyle(FleetStyle.muted).frame(width: roles, alignment: .leading) }
                    Text(server(agent)).foregroundStyle(FleetStyle.muted).frame(width: servers, alignment: .leading)
                    Spacer(minLength: 0)
                    if failed > 0 { mark }
                }.frame(minHeight: FormMetrics.row)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 12) {
                        who
                        if roles > 0 { Text(role(agent)).foregroundStyle(FleetStyle.muted) }
                    }
                    HStack(spacing: 12) {
                        Text(server(agent)).foregroundStyle(FleetStyle.muted)
                        Spacer(minLength: 0)
                        if failed > 0 { mark }
                    }.padding(.leading, GlyphSize.inline + 8)
                }.padding(.vertical, 8).frame(minHeight: FormMetrics.twoLineRow)
            }
            .lineLimit(1).font(FormMetrics.text)
            .padding(.horizontal, FormMetrics.rowInset)
            .accessibilityElement(children: .combine).accessibilityIdentifier("health-update-\(agent)")
        }
    }

    /// **The switch Help improve Founderizer is off**, in the hub's reading of it (Settings › Help): the block of the hub's
    /// own faults then has the button that opens it (the owner, 25 November 2026: "show a button there to be able to go to
    /// the telemetry setting t send it automatically"). No reading, or a hub with no switch: no button.
    private var reportsOff: Bool {
        store.state?.ui_features?.contains(ErrorReportsState.feature) == true
            && (store.reading(ErrorReportsModel.name) as ErrorReportsState?)?.send == false
    }

    /// The widest of some words in the row's 13 points, at most 180, as on Agents.
    private static func width(_ texts: [String]) -> CGFloat {
        min(180, texts.map { ($0 as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width.rounded(.up) }.max() ?? 0)
    }

    /// The one button of a warning. Each is a thing this app really does: the two copy routes, the machine update
    /// command, a page of this app, or the report window — never a control that does nothing.
    @ViewBuilder private func button(for act: FleetHealth.Warning.Act, reading: FleetHealth) -> some View {
        switch act {
        case .saveCopy:
            // `isFresh`, not `canWrite`: taking the copy is a GET and confirming it goes straight to the hub,
            // neither through the outbox. A refused request waiting there must not block the one button that
            // stands between him and losing his fleet.
            // **Only while it can act** (never grey): not while the hub does not answer or keeps no copies, and while
            // the copy is being taken its place says so in moving words.
            if copy.busy {
                ShimmeringWords(text: String(l10n: "Saving…")).accessibilityIdentifier("health-saving-copy")
            } else if store.isFresh && reading.takesCopies {
                Button(act.label) { Task { await save() } }
                    .buttonStyle(FleetPrimaryButtonStyle())
                    // Why the last copy was not recorded, in the hub's or the system's own words, where he presses again.
                    .help(copy.cause ?? "")
                    .accessibilityIdentifier("health-save-copy")
            }
        case .update(let agent):
            Button(act.label) { Task { await store.command(.machineUpdate(agent: agent)); await refresh() } }
                .buttonStyle(FleetPrimaryButtonStyle()).disabled(store.sending || !store.canWrite)
        case .updateFleet(let agents):
            // One request for each agent, one after the other; while they go, its place says so in moving words, as
            // Save copy's does, with the agent whose request is on its way of them all ("Updating 3 of 11…": the owner,
            // 13 November 2026, "other long actions where we actually know the progress"). Each helper updates when it
            // has no task, and its row leaves the table as the hub takes its request.
            if let updating {
                let words = FleetHealth.Warning.Act.updatingWords(updating.at, of: updating.of)
                // **The words stand in the button's own place**: its room is kept, so no row under it moves, and they
                // stand on the title's line, as the button's words did. Moving words give a row no text baseline, so
                // beside the title they hung 13 pt under its line (seen on the screen check of 13 November 2026).
                Button(act.label) {}.buttonStyle(FleetPrimaryButtonStyle()).hidden().accessibilityHidden(true)
                    .overlay(alignment: .trailing) {
                        // Digits of one width: the light's pass starts again when the words change their width
                        // (`ShimmerView.sweep`), and a count that changes each moment would never let it cross them.
                        ShimmeringWords(text: words, font: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
                            .fixedSize()
                            .accessibilityElement().accessibilityLabel(words).accessibilityIdentifier("health-updating")
                    }
            } else {
                Button(act.label) { updateFleet(agents) }
                    .buttonStyle(FleetPrimaryButtonStyle()).disabled(store.sending || !store.canWrite)
                    .accessibilityIdentifier("health-update-fleet")
            }
        case .openAgent(let name):
            Button(act.label) { store.destination = .agent(name) }.buttonStyle(FleetOutlineButtonStyle())
        case .openMachine(let name):
            // **The button names the page it opens** (fix round 3c): "Open Mini" opened the page called "mac-mini".
            Button("Open \(serverTitle(name))") { store.destination = .server(name) }.buttonStyle(FleetOutlineButtonStyle())
        case .tellUs:
            // Nothing on his side repairs the hub's own records or a schema step they refused. The report window
            // reads the whole fleet itself and carries this reading with it, so this is the action, not a dead end.
            Button(act.label) { openWindow(id: FounderizerApp.reportWindow) }
                .buttonStyle(FleetOutlineButtonStyle())
        case .openReports:
            // Settings › Help, where the switch stands, as the other buttons of a page open their page.
            Button(act.label) { store.destination = .settings(.help) }
                .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("health-open-reports")
        }
    }

    // ---------------------------------------------------------------- the hub's own figures

    /// The three figures of the hub, in the hub's own card. They stood behind a Details fold until the owner
    /// read this page on 20 October 2026: "Also the collapsed details can't be there! ... the others dont need
    /// to be hidden". They are three short rows and they answer a question he is already on this page to ask, so
    /// hiding them bought nothing and cost a click on the day they mattered.
    ///
    /// The hub's git revision was a row here and is gone. It is a support fact and it already travels as one:
    /// Report a problem carries it with every report, under "Sent with it", where it is read before it is sent.
    @ViewBuilder private func hubFacts(_ reading: FleetHealth) -> some View {
        FormMarkRow(title: String(l10n: "Database"),
                    state: reading.hub.integrity.result == "ok" ? .good
                        : reading.hub.integrity.result == nil ? .unknown : .bad,
                    words: reading.hub.integrity.result == "ok" ? String(l10n: "Sound")
                        : reading.hub.integrity.result ?? String(l10n: "Not checked"),
                    detail: String(l10n: "\(bytes(reading.hub.db_bytes)), checked \(fleetDate(reading.hub.integrity.at))."),
                    act: reading.hub.integrity.result != nil && reading.hub.integrity.result != "ok"
                        ? (String(l10n: "Report a problem"), { openWindow(id: FounderizerApp.reportWindow) }) : nil,
                    identifier: "health-database")
        FormRow("Started") { value(fleetDate(reading.hub.started_at)) }
        FormRow("Disk") { value(disk(reading.hub)).rolls(words: disk(reading.hub)) }
    }

    /// **How much of the hub's disk is used, and on which server** (the owner, 4 November 2026: "it is also not clear what
    /// Free Space means, and how much we're using, and where it is"): "11,9 of 74,8 GB used on worker-2". A hub before
    /// the load readings says its free space alone.
    private func disk(_ hub: FleetHealth.Hub) -> String {
        guard let free = hub.disk_free_bytes, let total = hub.disk_total_bytes, total > 0 else {
            return hub.disk_free_bytes.map { String(l10n: "\(FleetHealth.storageWords($0)) free") } ?? String(l10n: "Not measured")
        }
        let used = LoadWords.used(Double(total - min(free, total)), of: Double(total))
        return hub.machine.map { String(l10n: "\(used) on \($0)") } ?? used
    }

    /// The title of the server's page that `.server(name)` opens (`ServerPage.title`): the server's own name, its
    /// machine's on a hub without servers, else the agent's name as everywhere.
    private func serverTitle(_ name: String) -> String {
        let list = store.reading("servers.list") as ServerList?
        if let server = list?.servers.first(where: { $0.name == name }) ?? list?.server(of: name) { return server.name }
        if store.state?.ui_features?.contains(Servers.feature) != true,
           let machine = (store.reading("machines") as MachineList?)?.machines.first(where: { $0.agent == name })?.machine {
            return machine
        }
        return store.state?.agents.contains { $0.name == name } == true ? name.agentLabel : name
    }

    private func value(_ text: String) -> some View { Text(text).foregroundStyle(FleetStyle.muted).textSelection(.enabled) }
    /// One decimal at most (`FleetHealth.storageWords`; fix round 3b): "829,83 GB" became "829,8 GB" 0.1 s after the
    /// page opened, when the read that followed the kept one found 30 MB less.
    private func bytes(_ value: Int64?) -> String { value.map(FleetHealth.storageWords) ?? String(l10n: "Not measured") }

    // ---------------------------------------------------------------- reading it

    private func connect() async {
        await store.connect()
        if store.connectionError == nil { changingAddress = false }
    }

    private func save() async {
        await copy.save(store: store)
        await refresh()
    }

    /// Update fleet: one request for each agent, one after the other, with the place of the one on its way
    /// (`updating`). A request the hub did not take stops the rest: its line says why, and the next press sends the
    /// ones still in the table.
    /// **Only to the hub and the records of the press**: the agents are that fleet's, so a change of either stops the
    /// rest, and the page of the new one reads by itself.
    private func updateFleet(_ agents: [String]) {
        guard updating == nil else { return }
        let hub = store.hub, database = store.state?.db
        updating = (1, agents.count)
        Task {
            defer { updating = nil }
            for (index, agent) in agents.enumerated() {
                guard store.hub == hub, store.state?.db == database else { return }
                updating = (index + 1, agents.count)
                guard await store.command(.machineUpdate(agent: agent)) else { break }
            }
            guard store.hub == hub, store.state?.db == database else { return }
            await refresh()
        }
    }

    private func refresh() async {
        await reads.run { await read() }
    }

    private func read() async {
        guard store.isFresh, let database = store.state?.db else { return }
        let hub = store.hub
        let result: FleetHealth?, failure: String?
        do {
            result = try await HubClient().health(hub: hub, database: database); failure = nil
        } catch {
            // The hub writes a line for the owner beside every status it refuses with. He reads that one; a status
            // number and a sentence of ours are the same sentence to him.
            result = nil; failure = HubError.said(error) ?? String(l10n: "Cannot read system status. Try Refresh.")
        }
        guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return }
        var streak = answer ?? .reaching
        if let result { reading = result; streak.reach() } else { streak.fail(failure) }
        answer = streak
        // The switch of the hub's own faults with each reading that has them: its button stands only while it is off.
        if result?.warnings.contains(where: { $0.kind == "hub_fault" }) == true,
           store.state?.ui_features?.contains(ErrorReportsState.feature) == true {
            await ErrorReportsModel.of(store).read(store: store)
        }
        // The servers of the agents to update, for their rows, where nothing has read them yet.
        if result?.warnings.contains(where: { FleetHealth.isUpdate($0.kind) }) == true,
           store.state?.ui_features?.contains(Servers.feature) == true,
           (store.reading("servers.list") as ServerList?) == nil,
           let list = try? await HubClient().servers(hub: hub, database: database),
           store.hub == hub, store.state?.db == database {
            store.keep(list, as: "servers.list")
        }
    }
}

/// Taking the owner's own copy of his fleet, from the one button that does it.
///
/// The hub makes the copy in passing files and keeps none on its own machine, so a copy exists only once this Mac
/// has it and has said so (`POST /ui/backups/confirm`). The order here is therefore the only honest one: take it,
/// check that what arrived is what the hub sent, let the owner say where it goes, put it there, and **only then**
/// tell the hub. A copy he did not keep never clears the warning.
@MainActor @Observable
final class FleetCopyModel {
    /// **Where the last press of Save copy is** (`save`): one value, so a line never stands beside a wait, nor a failure
    /// beside the words of a copy that was confirmed.
    enum Outcome: Equatable {
        /// Nothing pressed yet, or what it said was of another hub (`forget`).
        case idle
        /// The copy is taken, checked, placed and confirmed now.
        case saving
        /// He closed the panel: nothing was written.
        case notSaved
        /// It is on his disk and the hub recorded it.
        case saved(URL)
        /// It is on his disk, and the hub did not record it: why, in the hub's or the system's own words.
        case unrecorded(URL, at: Date, cause: String)
        /// Nothing was kept: why.
        case failed(String, at: Date)
    }
    private(set) var outcome = Outcome.idle

    var busy: Bool { outcome == .saving }
    /// The line of a press that ended well, or that wrote nothing.
    var said: String? {
        switch outcome {
        case .notSaved: String(l10n: "Nothing was saved, so your fleet still has no confirmed copy.")
        case .saved(let kept): String(l10n: "Saved to \(kept.path) and confirmed with your hub.")
        default: nil
        }
    }
    /// The line of a press that failed.
    var failure: String? {
        switch outcome {
        // The copy is on his disk, which is the half that matters; only the hub's record is missing.
        case .unrecorded(let kept, _, _):
            String(l10n: "Saved to \(kept.path), but your hub did not record it. Press \(FleetHealth.Warning.Act.saveCopy.label) again.")
        case .failed(let words, _): words
        default: nil
        }
    }
    /// When `failure` came: a copy kept after it ends its warning (`CopySchedule.warning`).
    var failedAt: Date? {
        switch outcome {
        case .unrecorded(_, let at, _), .failed(_, let at): at
        default: nil
        }
    }
    /// The system's own words for a copy the hub did not record: behind the line, never in it.
    var cause: String? { if case .unrecorded(_, _, let cause) = outcome { cause } else { nil } }
    /// Where the owner wants the copy: his Mac's save panel (`panel`), or a test's own place.
    @ObservationIgnored var place: @MainActor (FleetCopy) -> URL? = FleetCopyModel.panel

    /// What the last press said goes, when the page shows another hub or generation: never a press that goes on.
    func forget() { if outcome != .saving { outcome = .idle } }

    func save(store: FleetStore) async {
        guard !busy, let database = store.state?.db else { return }
        // The hub of this copy, read once (as `FleetCopyKeeper.keepOne`): another hub met meanwhile is not its hub.
        let hub = store.hub
        outcome = .saving
        let client = HubClient()
        var taken: FleetCopy?
        defer { taken.map { try? FileManager.default.removeItem(at: $0.file.deletingLastPathComponent()) } }
        do {
            let copy = try await client.takeCopy(hub: hub, database: database)
            taken = copy
            // Only a copy in the one form that a hub writes is kept (`OwnerAccess.checkHubForm`): before the panel, so a
            // copy that is not kept replaces no file of his, and no hub's own key stays with him.
            let file = copy.file
            let form = try await Task.detached(priority: .utility) { try OwnerAccess.checkHubForm(file) }.value
            guard let kept = place(copy) else {
                outcome = .notSaved
                return
            }
            // The copy that the owner keeps is the hub's as the hub wrote it: its records and its sealed vault, and no
            // access key (Q-R01, `OwnerAccess`). On the Mac's own disk a file of that name stays whole until the copy
            // replaces it in one step, and on another disk the copy goes as main did (`FleetCopy.put`, the audit's
            // finding 2); nothing but the chosen file is written in its folder. Off the main actor, since a move to
            // another disk and the flush of its bytes can take a while, and in the lock of the copies' folder, which
            // the automatic copy and retention take too (`FleetCopy.inFolderLock`).
            try await FleetCopy.inFolderLock { try FleetCopy.put(try form.unchanged(), at: kept) }
            do {
                try await client.confirmCopy(hub: hub, database: database, client: store.installation,
                                             sha256: copy.sha256, bytes: copy.bytes)
                outcome = .saved(kept)
            } catch {
                outcome = .unrecorded(kept, at: Date(), cause: HubError.said(error)
                                        ?? (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        } catch {
            outcome = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription, at: Date())
        }
    }

    /// Where the owner wants it. His Mac's own save panel, and nowhere this app chose for him — and the panel is
    /// where the question "what does it save?" is answered in full, because that is where he is looking.
    static func panel(_ copy: FleetCopy) -> URL? {
        let panel = NSSavePanel()
        panel.title = String(l10n: "Save a copy of your fleet")
        panel.prompt = String(l10n: "Save")
        panel.message = String(l10n: "Everything your hub holds: its records and your own configuration, in one file. It cannot carry a server's vault key, so the logins its own vault made stay on that server.")
        panel.nameFieldStringValue = copy.suggestedName
        panel.allowedContentTypes = [.zip]
        panel.isExtensionHidden = false
        // The panel asked the owner before it came back with a name that is taken. Nothing removes that file here:
        // `FleetCopy.put` replaces it, on the Mac's own disk only once the copy is there (the audit's finding 2).
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }
}
