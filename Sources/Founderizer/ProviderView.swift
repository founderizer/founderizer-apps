import FleetCore
import SwiftUI

/// One agent's setup of another provider on one hub generation, kept by the store so that it outlives the view that
/// started it: the local installer over SSH (`session`), or on a server that joined with a join line the preparation
/// by the server's own service (`job`, owner feature `servers`).
@MainActor @Observable final class ProviderSetup {
    let session = ServerSetupSession()
    /// A machine check was asked after this session's finished setup.
    var checked = false
    /// **What the last read of the servers said of the agent's server**: nothing yet, or its server and whether it
    /// joined with a join line. Until a read answers, nobody knows that the server did not join: a read that failed
    /// made it "not joined" before, and the form then asked this Mac's installer, whose check of the developer tools
    /// can put macOS's dialog about them on the screen for a server that prepares a provider itself.
    enum ServerReading: Equatable {
        case unread
        case read(server: String?, joined: Bool)
    }

    /// The server's newest job when it prepares a provider for this agent, from the last read of the servers. The hub
    /// keeps the job; this copy shows it.
    private(set) var job: ServerJob?
    private(set) var serverReading = ServerReading.unread
    /// The reads of the servers while the preparation is open (`watch`): one at a time, and none once the store lets
    /// this setup go.
    @ObservationIgnored private var watcher: Task<Void, Never>?

    isolated deinit { watcher?.cancel() }

    /// The agent's server and whether it joined with a join line, from the same read.
    var server: String? { if case .read(let server, _) = serverReading { server } else { nil } }
    var joined: Bool { if case .read(_, let joined) = serverReading { joined } else { false } }

    /// The setup goes on: the local installer runs, or the server's preparation is open.
    var running: Bool { session.running || job?.isOpen == true }
    /// It waits for the owner: a prompt of the installer, or the sign-in of the server's preparation.
    var waits: Bool { (session.running && session.timeline.prompt != nil) || job?.state == "needs_owner" }

    /// The Provider row opens the provider form by itself: a setup that goes on, that stopped, or that prepared a
    /// provider which the agent does not use yet (`current`, its provider in team.json). A setup that ended for the
    /// provider that the agent runs now, also one that stopped, is from before its switch.
    func reopens(current: String?) -> Bool {
        if running { return true }
        if let job { return (job.state == "failed" || job.state == "done") && job.runtime != current }
        return session.timeline.run != nil && !(session.timeline.result != nil && session.configuration.runtime == current)
    }

    func follow(_ list: ServerList, agent: String) {
        let entry = list.server(of: agent)
        serverReading = .read(server: entry?.name, joined: entry?.joined == true)
        job = entry?.preparation(of: agent)
    }

    /// Reads the servers every 2 seconds while the preparation is open, also while another page shows, so that the
    /// agent's marks show it.
    func watch(store: FleetStore, agent: String) {
        guard watcher == nil, job?.isOpen == true else { return }
        let hub = store.hub, database = store.state?.db ?? ""
        watcher = Task { [weak self] in
            while let self, !Task.isCancelled, store.hub == hub, store.state?.db == database {
                if let read = try? await HubClient().servers(hub: hub, database: database) {
                    self.follow(read, agent: agent)
                    if self.job?.isOpen != true { break }
                }
                do { try await store.nap(2) } catch { break }
            }
            self?.watcher = nil
        }
    }
}

/// **The AI provider as the owner picks it in Add agent** (`ServerAI`): "Claude" and "ChatGPT", not their programs
/// (the owner, 17 November 2026: "AI Provider is just that: the provider"). Another runtime keeps its program's name.
func aiName(_ runtime: String) -> String {
    switch runtime {
    case "claude": ServerAI.claude.title
    case "codex": ServerAI.chatGPT.title
    default: providerName(runtime)
    }
}

/// Change an agent's provider (`runtime_switch`): ChatGPT (Codex) or Claude (Claude Code), the only providers that
/// Fleet switches. The hub
/// decides whether the agent can switch now and says why not. This view sends the one command and shows the new
/// provider as ready only after the agent's helper has loaded it. When the target provider is not installed or not
/// signed in on the agent's machine, its setup runs here first; the switch stays a separate step. On a server that
/// joined with a join line, the server's own service prepares it (`server_prepare`, with `ServerJobView`); on a
/// machine that this Mac set up, the local installer does it over SSH (`prepare_runtime`).
struct ProviderView: View {
    @Bindable var store: FleetStore
    let agent: String
    /// After a switch that changed team.json from `base` to `result`: the agent's Settings read the new defaults.
    var onSwitched: ((_ base: String, _ result: String) -> Void)?
    @State private var line: ReportingLine?
    @State private var configured: String?
    @State private var teamHash: String?
    @State private var machine: MachineStatus?
    /// The last reading failed. A later good reading clears it.
    @State private var readError: String?
    /// When the first of the reads that failed in a row failed: one break of them says nothing
    /// (`FleetStore.pageReadingIsOld`).
    @State private var readFailedSince: ContinuousClock.Instant?
    /// The words of the reads that failed, once they have failed one whole break; the row stands with its name until
    /// then (17 November 2026).
    private var saidReadError: String? {
        readError.flatMap { store.pageReadingIsOld(failedSince: readFailedSince) ? $0 : nil }
    }
    /// **What stopped this row's newest request**: the switch, or the server's preparation, which the hub refused or
    /// did not answer. One request's words at a time: each request takes the words of the one before away, so the words
    /// of an old switch never stand over those of a later preparation.
    enum RequestStop: Equatable {
        case switching(String)
        case preparing(String)

        var words: String {
            switch self {
            case .switching(let words), .preparing(let words): words
            }
        }
    }
    @State private var requestStop: RequestStop?
    @State private var preparing = false
    /// This view asked this Mac's installer if it can run (`askInstaller`).
    @State private var installerAsked = false
    @State private var busy = false
    /// The provider that this view switched to, until its helper has loaded it.
    @State private var asked: String?
    /// The agent's own setup of the target provider on this view's hub generation. The store keeps it, so it goes on
    /// while another tab or page shows; Stop setup stops it.
    private let held: ProviderSetup
    private var setup: ServerSetupSession { held.session }
    /// The agent's machine in team.json, which binds its setup.
    @State private var placement: String?
    private let hub: URL
    private let database: String?

    /// The provider change, under the provider row of the agent's Settings tab. The row's own button hides it.
    init(store: FleetStore, agent: String, onSwitched: ((_ base: String, _ result: String) -> Void)? = nil) {
        self.store = store; self.agent = agent; self.onSwitched = onSwitched
        hub = store.hub; database = store.state?.db
        held = store.providerSetup(hub: hub, database: database, agent: agent)
    }

    private var matches: Bool { store.hub == hub && store.state?.db == database }
    /// **The server's preparation that this row shows**: one of the provider that the switch goes to, while it goes on,
    /// after a failure, and after its end until the hub has the server's new reading (`RuntimeSwitch.shows`). A
    /// preparation of the provider that the agent runs now is from before its switch: its stop said "could not set up"
    /// of the other provider.
    private var job: ServerJob? { line?.runtime_switch?.shows(held.job) }
    /// The setup over SSH is of the provider that the switch goes to: one of the provider that the agent runs now is
    /// from before its switch too, and its end says nothing of this row.
    private var setupIsTarget: Bool { setup.configuration.runtime == line?.runtime_switch?.to }
    private var time: Double { store.state?.time ?? 0 }
    private var runtime: String { configured ?? store.state?.agents.first { $0.name == agent }?.runtime ?? "" }
    private var provider: ProviderState { ProviderState(configured: runtime, machine: machine, at: time) }
    /// A refused switch of this agent that the outbox keeps.
    private var refusal: String? {
        mine?.refusalLine
    }
    /// This agent's switch in the Outbox, in whatever lane and wherever another request waits (R23).
    private var mine: PendingRequest? {
        store.outboxRequests.first { request in
            guard case .agentRuntime(let name, _, _)? = request.command else { return false }
            return name == agent
        }
    }
    /// Why the store cannot send now, when nothing else says it. **A request on its way is not a reason** (fix round
    /// 2, item 99): a save of the same card said "A saved request is waiting." here in orange while it went, and the
    /// buttons went with it. That save says "Saving…" in its own row after a second; a press here waits for it.
    /// **Nor is another row's request that waits** (fix round 3b): an unanswered save of Tools said so in its own row
    /// and in the window's request line, and here a third time. Only this row's own switch is said here.
    private var sendBlock: String? {
        if !matches { return String(l10n: "The connection changed. Open this tab again.") }
        if !store.isFresh { return String(l10n: "No current hub status.") }
        if let refusal { return refusal }
        if let mine, !store.isSending(in: mine.scope) {
            return String(l10n: "A saved request is waiting.")
        }
        return nil
    }
    /// **The one row that the Provider row opens**: the other provider, what stands between the agent and it, and
    /// the one thing to press now. Nothing else — the steps of a setup are on the server's own page, and the line
    /// that said "Model and reasoning use provider defaults." is behind the Switch button, where the decision is.
    var body: some View {
        let readiness = line?.runtime_switch
        let blocker = RuntimeSwitch.unavailable(offered: store.state?.ui_features?.contains(RuntimeSwitch.feature) == true,
                                                readiness: readiness)
        Group {
            if line == nil && saidReadError == nil {
                // The row stands with its name while it is read, and what it says comes in its place: no spinner,
                // which is the pages' one loading look (the page's own line says that it reads).
                FormRow("The other provider")
            } else if let blocker {
                FormRow("The other provider", detail: blocker)
            } else if let readiness, let to = readiness.to {
                targetRow(readiness, to: to)
                askView(to)
            } else {
                FormRow("The other provider", detail: String(l10n: "\(aiName(runtime)) cannot switch."))
            }
        }
        .onChange(of: setup.timeline.result?.status) { _, status in if status == "ok" { Task { await afterSetup() } } }
        // A running setup stays with its agent while another tab or page shows: the agent's row in the sidebar has
        // a progress mark, and Stop is its stop control. A refused switch leaves the outbox with this view.
        .onDisappear { discardRefused() }
        .task {
            // **The agent's server first, and this Mac's installer only for a machine that this Mac set up.** A server
            // that joined with a join line prepares a provider itself, so this form asks nothing of the installer for
            // it. It asked each time it showed, and on a Mac with no developer tools that call opened macOS's dialog
            // about them (the onboarding test of 13 November 2026).
            readError = nil; readFailedSince = nil
            await refresh()
            await askInstaller()
            // A setup that finished while this view did not show still gets its machine check.
            if setup.timeline.result?.status == "ok" { await afterSetup() }
            await poll(readsFirst: false)
        }
    }

    /// The other provider, in one row: its name, one line of where it stands, one orange line when something went
    /// wrong, and one control.
    @ViewBuilder private func targetRow(_ readiness: RuntimeSwitch, to: String) -> some View {
        let place = machineName
        FormRow(aiName(to), mark: ProviderIcon(runtime: to, size: 18),
                detail: detailWords(readiness, to: to, machine: place), warning: warningWords(to: to, machine: place)) {
            control(readiness, to: to)
        }.help(helpWords(readiness, to: to))
    }

    /// Where the other provider stands, in one line and in his own words. A reason the hub gave is the hub's own
    /// sentence; a setup that runs says what it is doing and never which of its steps it is on.
    private func detailWords(_ readiness: RuntimeSwitch, to: String, machine: String) -> String? {
        if provider.switchingFrom != nil { return String(l10n: "Switching…") }
        if asked == to && !provider.isConfirmed { return String(l10n: "Waiting for the agent to load it…") }
        if preparing || job?.state == "queued" { return String(l10n: "Starting the setup on \(machine)…") }
        if job?.state == "needs_owner" || (setup.running && setup.timeline.prompt != nil) { return String(l10n: "Waiting for you") }
        if setupRunning { return String(l10n: "Setting up on \(machine)…") }
        if readiness.ready { return String(l10n: "Ready to switch") }
        // The first reason, in a few words; the others are on the row's hover (`helpWords`), not a pointer to them.
        return readiness.rowReasons(current: runtime, machine: machine, agent: agent).first
    }

    /// The one orange line: a setup that stopped, or a switch the hub refused. **Never the installer's own
    /// sentence** — that one names a hub's worker user at him (the owner, 20 October 2026: "look at the messages,
    /// what do they even mean, they dont make any sense!"). It stays in the row's hover text, where a reason that
    /// he cannot act on belongs.
    private func warningWords(to: String, machine: String) -> String? {
        if let message = requestStop?.words ?? sendBlock { return message }
        if job?.state == "failed" { return String(l10n: "Founderizer could not set up \(aiName(to)) on \(machine).") }
        if !held.joined, setupIsTarget, setupStarted, !setup.running, setup.timeline.result?.status != "ok",
           setup.timeline.result != nil || setup.error != nil {
            return String(l10n: "Founderizer could not set up \(aiName(to)) on \(machine).")
        }
        return saidReadError
    }

    /// Behind the row: what a switch would change, and the words of whatever stopped a setup — the installer's own
    /// sentence and the hub's reasons, which are true and are not his to act on.
    private func helpWords(_ readiness: RuntimeSwitch, to: String) -> String {
        var lines: [String] = []
        let reasons = readiness.rowReasons(current: runtime, machine: machineName, agent: agent)
        if reasons.count > 1 { lines += reasons }
        if setupIsTarget, let summary = setup.timeline.result?.summary, !summary.isEmpty, setup.timeline.result?.status != "ok" {
            lines.append(summary)
        }
        // The helper's own words of a run of the provider that the agent runs now are from before its switch; its
        // words with no run (it cannot be reached) stay.
        if let error = setup.error, !held.joined, setup.timeline.run == nil || setupIsTarget || setup.running {
            lines.append(error)
        }
        if let detail = job?.detail, job?.state == "failed" { lines.append(detail) }
        if readiness.ready {
            lines.append(String(l10n: "Switching sets the model and the reasoning back to the defaults of \(aiName(to))."))
        }
        return lines.joined(separator: "\n")
    }

    /// One control, the one that applies now.
    @ViewBuilder private func control(_ readiness: RuntimeSwitch, to: String) -> some View {
        if setup.running && !held.joined {
            Button("Stop") { Task { await setup.cancel() } }
                .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("stop-provider-setup")
                .help("Stops the setup. Set up again continues from its saved steps.")
        } else if job?.isOpen == true {
            Button("Open \(held.server ?? String(l10n: "server"))") { store.destination = .server(held.server ?? agent) }
                .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("open-provider-server")
                .help("The steps of the setup are on the server's own page.")
        } else if setupRunning {
            ProgressView().controlSize(.small)
        } else if readiness.needsSetup, canSetUp {
            // **Only while it can act** (never grey; the owner: "dont show the send button if it's not clickable").
            if !busy && sendBlock == nil && (held.joined || placement != nil) {
                Button(setupTried ? "Try again" : "Set up") { Task { await startTarget(to) } }
                    .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("setup-provider")
                    .accessibilityLabel("Set up \(aiName(to)) on \(machineName)")
                    .help("Founderizer installs \(aiName(to)) on this agent's server. You sign in yourself.")
            }
        } else if readiness.to != nil {
            if readiness.ready && !busy && sendBlock == nil && provider.switchingFrom == nil && !setupRunning {
                Button("Switch") { Task { await switchTo(to) } }
                    .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("switch-provider")
                    .accessibilityLabel("Switch to \(aiName(to))")
            }
        }
    }

    /// The one thing a setup can ask him, under the row: a server identity to confirm, or the provider's own
    /// sign-in page and its code. Everything else a setup does it does by itself.
    @ViewBuilder private func askView(_ to: String) -> some View {
        if held.joined, job?.state == "needs_owner", let prompt = job?.prompt,
           let url = prompt.signInURL, let code = prompt.deviceCode {
            // **The steps over the code, as on every sign-in** (`SetupSteps`, the owner's rule of 10 November 2026): the
            // first one's link opens the provider's page with the code copied for it.
            FormBlock("Sign in to \(aiName(to))") {
                VStack(alignment: .leading, spacing: 12) {
                    SetupSteps.deviceCode(at: url, width: nil)
                        .environment(\.openURL, OpenURLAction { _ in copyMessage(code); NSWorkspace.shared.open(url); return .handled })
                    Text(code).font(FormMetrics.oneTimeCode).textSelection(.enabled)
                        .accessibilityIdentifier("provider-code")
                }
            } accessory: {
                // The code's own Copy (the owner, 20 November 2026: "add a button to copy the code").
                CopyButton(text: code).accessibilityIdentifier("provider-code-copy")
            }
        } else if !held.joined, setup.running, (setup.timeline.prompt ?? setup.timeline.signIn) != nil {
            FormBlock("The setup needs you") { SetupPromptView(session: setup) }
        }
    }

    /// Set up the other provider: the server's own service where the server joined with a join line, else the local
    /// installer over SSH. One button, one meaning.
    private func startTarget(_ runtime: String) async {
        if held.joined { await prepare(runtime) } else { await startSetup(runtime) }
    }

    /// A setup of this provider has already been tried and did not finish.
    private var setupTried: Bool {
        job?.state == "failed" || (!held.joined && setupIsTarget && setupStarted && setup.timeline.result?.status != "ok")
    }

    /// Founderizer can run the setup: the server does it itself, or this Mac's bundled installer can.
    private var canSetUp: Bool {
        if held.joined { return store.state?.ui_features?.contains(Servers.prepareFeature) == true }
        return setupOffered
    }

    /// The agent's machine, as the hub names it: every line of this row says where, because the owner has four.
    private var machineName: String { placement ?? held.server ?? String(l10n: "its server") }

    private var setupRunning: Bool { setup.running || setup.busy || job?.isOpen == true || preparing }
    private var setupStarted: Bool { setup.running || setup.busy || setup.timeline.run != nil }

    /// Asks the hub for the preparation of `runtime` on the agent's server. The server's own service does it, and its
    /// job shows here and on the server's page.
    private func prepare(_ runtime: String) async {
        guard matches, let database, let server = held.server, !preparing, !busy else { return }
        preparing = true; defer { preparing = false }
        requestStop = nil
        do {
            _ = try await HubClient().prepareServerRuntime(hub: hub, database: database, client: store.installation,
                                                           server: server, agent: agent, runtime: runtime)
        } catch let HubError.refusal(refused) { requestStop = .preparing(refused.words) }
        catch { requestStop = .preparing(String(l10n: "The hub has not answered. Look at the server's page before you try again.")) }
        await refresh()
    }

    /// The bundled installer can set up a provider, and the hub reports machines.
    private var setupOffered: Bool {
        setup.executor?.supportsRuntimePreparation == true && store.state?.ui_features?.contains("machines") == true
    }

    /// The target provider's setup on the agent's own machine, bound to this hub generation and that machine. A second
    /// start is the same command: the installer continues its own saved run.
    private func startSetup(_ runtime: String) async {
        // One run at a time: a press while it starts or runs starts nothing more.
        guard matches, let database, let placement, !setup.running, !setup.busy else { return }
        var configuration = ServerConfiguration()
        configuration.hub = hub.absoluteString; configuration.auth = "agent"
        configuration.prepareRuntime = agent; configuration.runtime = runtime
        configuration.generation = database; configuration.machine = placement
        setup.configuration = configuration
        setup.hubReady = store.isFresh && store.state?.ui_features?.contains("machines") == true
        held.checked = false
        await setup.start()
    }

    /// A finished setup over SSH changes nothing on the hub by itself, and the hub has no job of it to follow: a fresh
    /// machine check updates the readiness. It is a save, so a request that is on its way when the setup ends makes
    /// it wait, and never drops it; it runs on its own, so this view goes on reading meanwhile, and its answer wakes
    /// this view's read.
    private func afterSetup() async {
        guard !held.checked else { return }
        held.checked = true
        if matches {
            let store = store, agent = agent
            Task { _ = await store.save(.machineCheck(agent: agent)) }
        }
        await refresh()
    }

    /// Reads again every 3 seconds while a switch waits for its helper or the server prepares a provider, else every 15
    /// seconds.
    /// **This Mac's installer, asked one time by this view, and only for a machine that this Mac set up.** It is
    /// asked again after each read until then, because the kept reading of the agent's server can be old: an agent
    /// that moved from a joined server to such a machine would else stay with no Set up button while this view shows.
    private func askInstaller() async {
        guard serverKnown, !held.joined, !installerAsked else { return }
        installerAsked = true
        // A run keeps its text: a new availability reading would remove the text of a run that failed while this view
        // did not show.
        if setup.timeline.run == nil || !setup.available { await setup.check() }
        await setup.checkExecutor()
    }

    /// **Whether the agent's server is known**: a hub with no servers has none that joined, and on a hub with them a read
    /// of the servers answered (`ProviderSetup.ServerReading`). Until then this Mac's installer is asked nothing.
    private var serverKnown: Bool {
        store.state?.ui_features?.contains(Servers.feature) != true || held.serverReading != .unread
    }

    /// - `readsFirst`: false when the caller read a moment ago. It reads for this view's hub generation only: once the
    /// store reads another, nothing here can read, so the loop ends (it napped on for as long as the view showed).
    private func poll(readsFirst: Bool = true) async {
        var reads = readsFirst
        while !Task.isCancelled, matches {
            if reads {
                await refresh()
                await askInstaller()
            }
            reads = true
            let state = provider
            // After a finished setup, only its own reasons (install, sign-in) keep the fast reads; another blocker, such
            // as an unlinked chat, waits at the usual interval.
            let prepared = setup.timeline.result?.status == "ok" ||
                (held.job?.state == "done" && held.job?.runtime == line?.runtime_switch?.to)
            let waiting = state.switchingFrom != nil || (asked != nil && !state.isConfirmed) || held.job?.isOpen == true ||
                (prepared && line?.runtime_switch?.needsSetup == true)
            // Also 3 s after a read that failed: its warning goes as soon as the hub is back.
            do { try await store.nap(waiting || readError != nil ? 3 : 15) } catch { return }
        }
    }

    private func refresh() async {
        guard matches, let database else { return }
        let client = HubClient()
        // The agent's server first, so that a server that joined with a join line never shows the SSH setup.
        if store.state?.ui_features?.contains(Servers.feature) == true,
           let list = try? await client.servers(hub: hub, database: database) {
            guard !Task.isCancelled, matches else { return }
            held.follow(list, agent: agent)
            held.watch(store: store, agent: agent)
        }
        do {
            let team = try await client.team(hub: hub, database: database)
            guard !Task.isCancelled, matches else { return }
            line = team.lines.first { $0.agent == agent }; teamHash = team.sha256
            configured = team.members.first { $0.agent == agent }?.placement?.runtime
            placement = team.members.first { $0.agent == agent }?.placement?.machine
            if store.state?.ui_features?.contains("machines") == true {
                let list = try? await client.machines(hub: hub, database: database)
                guard !Task.isCancelled, matches else { return }
                machine = list?.machines.first { $0.agent == agent }
            }
            readError = nil; readFailedSince = nil
            // The provider that this view switched to is loaded: the wait for it is over.
            if let asked, runtime == asked, provider.isConfirmed { self.asked = nil }
        } catch {
            if !Task.isCancelled { readError = String(l10n: "No current provider reading."); readFailedSince = readFailedSince ?? .now }
        }
    }

    /// One command. A receipt that changed the runtime tells the agent's Settings, which then show the new provider's
    /// defaults. A refusal stays shown; the readiness then comes from the hub again.
    private func switchTo(_ runtime: String) async {
        guard !busy, !preparing, let base = teamHash, matches else { return }
        busy = true; defer { busy = false }
        requestStop = nil
        // Another save of its lane goes first, in the lane's order (R23).
        let command = OwnerCommand.agentRuntime(agent: agent, sha256: base, runtime: runtime)
        guard await store.writable(in: command.outboxScope) else { return }
        // the receipt of this switch, never another command's that went meanwhile
        let sent = await store.commandWithReceipt(command, turnTaken: true)
        if sent.confirmed {
            if let receipt = sent.receipt, let result = receipt.sha256, receipt.changed?.settingChanges?.isEmpty == false {
                asked = runtime
                onSwitched?(base, result)
            }
            await store.refresh()
        } else {
            // (this agent's own switch, never another lane's words: R23)
            requestStop = .switching(refusal ?? String(l10n: "The switch was not confirmed."))
        }
        await refresh()
    }

    /// A refused switch of this agent stays in the outbox only while this view shows it.
    private func discardRefused() {
        guard let mine, mine.refusal != nil else { return }
        store.discard(mine)
    }
}
