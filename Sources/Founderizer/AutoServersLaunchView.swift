import FleetCore
import FleetMark
import SwiftUI

/// **Step 2: where the team runs, one decision per screen** (the owner's "1. yes, build it / 2. confirmed" of
/// 6 December 2026 to `founderizer-cloud-release-2026-12-06/onboarding-cloud-mockup.html`, v4). Each screen asks one
/// thing:
///
/// 1. `chooseHosting`: two cards, Founderizer Cloud or his own servers.
/// 2. `cloudServers`: the servers that `FleetSizingPlanner.planFleet` sized, one card each, at Founderizer Cloud's
///    prices, with Customize (a size picker on each team server; the hub keeps its small size) and the dock's one
///    `Go live`. The region is the cloud's own choice: no picker.
/// 3. `chooseProvider`: his own servers' providers, AWS, Google Cloud and Azure over the developer clouds with their
///    real logos (`CloudLogo`), This Mac and any VPS. A provider that still needs its connect step goes to the caller
///    (`onChooseOwnProvider`), which brings the view to its servers when it is done (`ownProviderReady`); every other
///    one goes on to `ownServers`, the same cards at his provider's sizes.
/// 4. The launch: the same cards while the servers start in parallel, each with its state, its bar and, when it needs
///    him, Retry. Only the caller's `liveCoordinator` shows it, once the create and the payment went through: `Go live`
///    only hands the selection to the caller ("Statuses must be true", `UI-PATTERNS.md`). No other control: the owner,
///    of its "Keep editing team": "drop that keep editing, for now".
///
/// No card shows an address, a command or a log.
struct AutoServersLaunchView: View {
    enum Step: Equatable {
        case chooseHosting
        case cloudServers
        case chooseProvider
        case ownServers
    }

    let companyName: String
    let nodes: [CanvasNode]
    /// The servers that the planner made for the team, the hub first.
    private let plans: [FleetSizingPlanner.ServerPlan]
    /// Founderizer Cloud's sizes and prices: the owner's four, or a live catalog's.
    private let tiers: [CloudTier]
    /// The servers that start, from the caller once the create and the payment went through: while it is nil, no
    /// screen says that a server starts.
    let liveCoordinator: ProvisioningCoordinator?
    /// True while the caller's create, Checkout or provider start of the last `onGoLive` runs: holds `Go live`,
    /// Customize and Change off, including across view recreation. This is a hold only — the caller always answers
    /// every `onGoLive` call with `liveCoordinator` or that press's `notStarted`.
    let awaitingLaunch: Bool
    /// One of his own providers whose connect step the caller finished: the view shows its servers. The caller sets it
    /// at the step's end, and back to nil when another connect step starts.
    let ownProviderReady: HostingChoice?
    let onBackToTeam: () -> Void
    let onOpenKnowledge: () -> Void
    /// He chose one of his own providers. True: it still needs its connect step (a token, a sign-in), which the caller
    /// shows now and ends with `ownProviderReady`; false: the step goes on to its servers. Nil: every provider goes on
    /// to its servers, and the caller's `onGoLive` takes the connect step.
    let onChooseOwnProvider: ((HostingChoice) -> Bool)?
    /// He pressed `Go live`, once: the caller creates the servers (on Founderizer Cloud with its Checkout) and starts
    /// them with `liveCoordinator`. `Go live`, Customize and Change stay off until the caller answers: with
    /// `liveCoordinator`, or with the press's `notStarted` when no server starts (a refusal, a failed create, a
    /// cancelled Checkout), in the call itself or at any time after it. Only the last press's `notStarted` turns them on.
    let onGoLive: @MainActor (LaunchSelection, _ notStarted: @escaping @MainActor () -> Void) -> Void
    /// He pressed Retry on the server of this id (a `ServerSlot.id` of `liveCoordinator`).
    let onRetryServer: (String) -> Void

    @State private var step: Step
    @State private var provider: HostingChoice
    /// The owner's Customize picks: a team server's id to its size's `key` (`cx53`). The cards, the total and the
    /// checkout's sizes come from them with `plans` and `tiers` at each draw (`currentSelection`).
    @State private var customTierIDs: [String: String] = [:]
    @State private var customizing: Bool
    /// He pressed `Go live`, and the caller has not answered with `liveCoordinator`, `notStarted` or the end of
    /// `awaitingLaunch`.
    @State private var launchPending = false
    /// The number of his last press of `Go live`: a `notStarted` of an earlier press, called late, frees no later one.
    @State private var launchPress = 0

    init(
        companyName: String,
        nodes: [CanvasNode],
        tiers: [CloudTier] = CloudTier.defaultTiers,
        initialStep: Step = .chooseHosting,
        initialProvider: HostingChoice = .founderizerCloud,
        initialCustomizing: Bool = false,
        liveCoordinator: ProvisioningCoordinator? = nil,
        awaitingLaunch: Bool = false,
        ownProviderReady: HostingChoice? = nil,
        onBackToTeam: @escaping () -> Void = {},
        onOpenKnowledge: @escaping () -> Void = {},
        onChooseOwnProvider: ((HostingChoice) -> Bool)? = nil,
        onGoLive: @escaping @MainActor (LaunchSelection, _ notStarted: @escaping @MainActor () -> Void) -> Void
            = { _, notStarted in notStarted() },
        onRetryServer: @escaping (String) -> Void = { _ in }
    ) {
        self.companyName = companyName
        self.nodes = nodes
        plans = FleetSizingPlanner.planFleet(agents: nodes.map { node in
            FleetSizingPlanner.AgentSpec(
                id: node.id,
                isManager: node.role == .manager,
                shell: node.capabilities.contains(.shell),
                browser: node.capabilities.contains(.browser)
            )
        })
        self.tiers = tiers.isEmpty ? CloudTier.defaultTiers : tiers
        self.liveCoordinator = liveCoordinator
        self.awaitingLaunch = awaitingLaunch
        self.ownProviderReady = ownProviderReady
        self.onBackToTeam = onBackToTeam
        self.onOpenKnowledge = onOpenKnowledge
        self.onChooseOwnProvider = onChooseOwnProvider
        self.onGoLive = onGoLive
        self.onRetryServer = onRetryServer
        // a view that comes back in the place of the caller's connect step opens on its provider's servers
        _step = State(initialValue: ownProviderReady == nil ? initialStep : .ownServers)
        _provider = State(initialValue: ownProviderReady ?? initialProvider)
        _customizing = State(initialValue: initialCustomizing)
    }

    /// The servers that Go live sends, as the cards show them: the planner's, at `tiers`' sizes and prices, with the
    /// owner's picks that still hold their agents.
    private var currentSelection: LaunchSelection {
        LaunchSelection(provider: provider, plans: plans, tiers: tiers, picks: customTierIDs)
    }

    /// The servers' dock and its `Go live`, only before a launch.
    private var showsDock: Bool { liveCoordinator == nil && (step == .cloudServers || step == .ownServers) }

    /// `Go live`, Customize and Change are off from its press to the caller's answer.
    private var launchHeld: Bool { launchPending || awaitingLaunch }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(FleetStyle.line).frame(height: 1)
            ZStack(alignment: .bottom) {
                stepPage
                if showsDock {
                    goLiveDock
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
            .background(ground)
            .animation(.easeInOut(duration: 0.22), value: liveCoordinator == nil)
        }
        .background(FleetStyle.canvas)
        .environment(\.glyphTeam, nodes.map(\.id))
        .preferredColorScheme(.dark)
        .onChange(of: awaitingLaunch) { _, awaiting in if !awaiting { launchPending = false } }
        .onChange(of: liveCoordinator == nil) { _, waiting in if !waiting { launchPending = false } }
        .onChange(of: ownProviderReady) { _, ready in
            guard let ready else { return }
            use(ready)
            show(.ownServers)
        }
    }

    // MARK: - The window's head

    private var header: some View {
        HStack(spacing: 12) {
            HStack(spacing: 11) {
                CompanyMonogram(name: companyName)
                Text(companyName)
                    .font(ServerStepMetrics.headerTitle)
                    .foregroundStyle(FleetStyle.text)
                    .lineLimit(1)
                if liveCoordinator == nil {
                    HStack(spacing: 6) {
                        Text("1. Team").foregroundStyle(FleetStyle.muted)
                        Text("·").foregroundStyle(FleetStyle.muted)
                        Text("2. Servers").font(FormMetrics.detailTitle).foregroundStyle(FleetStyle.text)
                    }
                    .font(FormMetrics.detail)
                    .padding(.leading, 10)
                }
            }
            Spacer(minLength: 12)
            Button(action: onOpenKnowledge) {
                HStack(spacing: 6) {
                    Image(systemName: "book.closed").font(IconMetrics.symbol(12))
                    Text("Knowledge")
                }
            }
            .buttonStyle(FleetOutlineButtonStyle())
            .accessibilityIdentifier("servers-header-knowledge")
        }
        .padding(.horizontal, 24)
        .frame(height: ServerStepMetrics.headerHeight)
    }

    /// The page's ground: the canvas, with the violet's faint light from the top.
    private var ground: some View {
        ZStack {
            FleetStyle.canvas
            RadialGradient(
                colors: [FleetStyle.accent.opacity(0.085), .clear],
                center: .top,
                startRadius: 0,
                endRadius: ServerStepMetrics.glow
            )
        }
    }

    // MARK: - The screens

    @ViewBuilder private var stepPage: some View {
        if let liveCoordinator {
            page(width: ServerStepMetrics.wideWidth, centered: false) { launching(liveCoordinator) }
                .transition(.opacity)
        } else {
            choicePage
        }
    }

    @ViewBuilder private var choicePage: some View {
        switch step {
        case .chooseHosting:
            page(width: ServerStepMetrics.narrowWidth, centered: true) { chooseHosting }
                .transition(.opacity)
        case .cloudServers, .ownServers:
            page(width: ServerStepMetrics.wideWidth, centered: false) { plannedServers }
                .transition(.opacity)
        case .chooseProvider:
            page(width: ServerStepMetrics.wideWidth, centered: true) { chooseProvider }
                .transition(.opacity)
        }
    }

    /// One screen's column: in the middle of the window's height for a choice, from the top for the server cards, which
    /// keep the dock's room under them.
    private func page<Content: View>(width: CGFloat, centered: Bool, @ViewBuilder _ content: () -> Content) -> some View {
        let column = VStack(alignment: .leading, spacing: 24) { content() }
            .frame(maxWidth: width, alignment: .leading)
        return GeometryReader { window in
            ScrollView {
                column
                    .padding(.horizontal, 48)
                    .padding(.top, 40)
                    .padding(.bottom, centered ? 64 : 104)
                    .frame(maxWidth: .infinity, minHeight: window.size.height, alignment: centered ? .center : .top)
            }
        }
    }

    /// A screen's title, the kicker over it, and its few actions at its right.
    private func head<Actions: View>(kicker: String?, title: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .bottom, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                if let kicker {
                    Text(kicker)
                        .font(FormMetrics.detailTitle)
                        .textCase(.uppercase)
                        .tracking(0.25)
                        .foregroundStyle(FleetStyle.muted)
                }
                Text(title)
                    .font(FormMetrics.pageTitle)
                    .foregroundStyle(FleetStyle.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) { actions() }
        }
    }

    private func backLabel(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.left").font(IconMetrics.symbol(11, weight: .semibold))
            Text(title)
        }
    }

    private func show(_ next: Step) {
        withAnimation(.easeInOut(duration: 0.22)) { step = next }
    }

    // MARK: 1. Founderizer Cloud or his own servers

    private var chooseHosting: some View {
        Group {
            head(kicker: nil, title: "Where should \(companyName) run?") {
                Button(action: onBackToTeam) { backLabel("Back to team") }
                    .buttonStyle(GhostStyle())
                    .keyboardShortcut(.cancelAction)
            }
            VStack(spacing: 14) {
                Button { use(.founderizerCloud); show(.cloudServers) } label: {
                    hostingCard(
                        title: HostingChoice.founderizerCloud.title,
                        detail: HostingChoice.founderizerCloud.subtitle,
                        price: "From €\(tiers.map(\.monthlyEUR).min() ?? 0)/mo"
                    ) {
                        RoundedRectangle(cornerRadius: FormMetrics.radius)
                            .fill(LinearGradient(colors: [FleetStyle.link, FleetStyle.accent],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .shadow(color: FleetStyle.accent.opacity(0.38), radius: 13, y: 10)
                            .overlay {
                                Image(systemName: "cloud")
                                    .font(IconMetrics.symbol(22, weight: .medium))
                                    .foregroundStyle(.white)
                            }
                    }
                }
                .buttonStyle(ChoiceStyle(kind: .cloud))
                .accessibilityIdentifier("servers-hosting-cloud")

                Button { show(.chooseProvider) } label: {
                    hostingCard(title: "Your own servers", detail: "AWS, Google Cloud, Hetzner, Mac, or any VPS", price: nil) {
                        RoundedRectangle(cornerRadius: FormMetrics.radius)
                            .fill(Color.white.opacity(0.055))
                            .overlay(RoundedRectangle(cornerRadius: FormMetrics.radius).strokeBorder(FleetStyle.line, lineWidth: 1))
                            .overlay {
                                Image(systemName: "server.rack")
                                    .font(IconMetrics.symbol(20))
                                    .foregroundStyle(FleetStyle.text)
                            }
                    }
                }
                .buttonStyle(ChoiceStyle(kind: .card))
                .accessibilityIdentifier("servers-hosting-own")
            }
        }
    }

    private func hostingCard<Mark: View>(title: String, detail: String, price: String?,
                                         @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 20) {
            HStack(spacing: 18) {
                mark().frame(width: ServerStepMetrics.choiceMark, height: ServerStepMetrics.choiceMark)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(ServerStepMetrics.choiceTitle).foregroundStyle(FleetStyle.text)
                    Text(detail).font(FormMetrics.text).foregroundStyle(FleetStyle.muted)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 12) {
                if let price {
                    Text(price).font(ServerStepMetrics.emphasis).foregroundStyle(FleetStyle.text).monospacedDigit()
                }
                Image(systemName: "chevron.right")
                    .font(IconMetrics.symbol(14, weight: .medium))
                    .foregroundStyle(FleetStyle.muted)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// The provider that the cards show, with the planner's sizes there: a new provider starts again from them, and the
    /// same one keeps what Customize chose.
    private func use(_ provider: HostingChoice) {
        guard self.provider != provider else { return }
        self.provider = provider
        customTierIDs = [:]
        customizing = false
    }

    // MARK: 2. Choose a provider (his own servers)

    private var chooseProvider: some View {
        Group {
            head(kicker: "Your own servers", title: "Choose a provider") {
                Button { show(.chooseHosting) } label: { backLabel("Back") }
                    .buttonStyle(GhostStyle())
                    .keyboardShortcut(.cancelAction)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                ForEach(HostingChoice.enterprise) { providerTile($0, compact: false) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(HostingChoice.developer) { providerTile($0, compact: true) }
            }
        }
    }

    private func providerTile(_ choice: HostingChoice, compact: Bool) -> some View {
        Button { chooseOwn(choice) } label: {
            HStack(spacing: 13) {
                ProviderMark(choice: choice, side: compact ? 32 : 38)
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.title).font(ServerStepMetrics.emphasis).foregroundStyle(FleetStyle.text)
                    Text(choice.subtitle).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, compact ? 14 : 18)
            .padding(.vertical, compact ? 12 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ChoiceStyle(kind: .tile, chosen: provider == choice))
        .accessibilityIdentifier("servers-provider-\(choice.rawValue)")
    }

    private func chooseOwn(_ choice: HostingChoice) {
        use(choice)
        if onChooseOwnProvider?(choice) == true { return }
        show(.ownServers)
    }

    // MARK: 3. The planned servers, with Customize and Go live

    private var plannedServers: some View {
        let selection = currentSelection
        let cloud = provider == .founderizerCloud
        let servers = selection.servers
        let height = ServerStepMetrics.cardHeight(agentCounts: servers.map { $0.isHub ? 1 : $0.plan.agents.count })
        return Group {
            head(kicker: provider.title, title: "Your servers are ready to launch") {
                Button {
                    customizing = false
                    show(cloud ? .chooseHosting : .chooseProvider)
                } label: { backLabel("Change") }
                    .buttonStyle(GhostStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(launchHeld)
                Button(customizing ? "Done" : "Customize") {
                    withAnimation(.easeInOut(duration: 0.18)) { customizing.toggle() }
                }
                .buttonStyle(GhostStyle(active: customizing))
                .disabled(launchHeld)
                .accessibilityIdentifier("servers-customize")
            }
            serverGrid {
                ForEach(servers) { server in
                    ServerCard(
                        name: server.name,
                        detail: Self.detail(isHub: server.isHub, agents: server.plan.agents.count),
                        memory: "\(server.size.memoryGB) GB",
                        isHub: server.isHub,
                        members: members(server.plan.agents.map(\.id)),
                        height: height
                    ) {
                        ProviderMark(choice: provider, side: 34)
                    } foot: {
                        plannedFoot(server, in: selection)
                    }
                }
            }
        }
    }

    @ViewBuilder private func plannedFoot(_ server: LaunchServer, in selection: LaunchSelection) -> some View {
        if customizing && !server.isHub {
            SizePicker(options: selection.options, server: server) { size in
                var picked = selection
                guard picked.choose(tierID: size.key, for: server.id) else { return }
                withAnimation(.easeInOut(duration: 0.15)) { customTierIDs[server.id] = size.key }
            }
        } else {
            footLine(
                strong: server.size.monthlyEUR.map { "€\($0)/mo" } ?? server.size.id
                    ?? (provider == .localMac ? "Local" : "Linux"),
                quiet: customizing ? "Fixed small hub" : provider.title
            )
        }
    }

    private var goLiveDock: some View {
        let selection = currentSelection
        let count = selection.servers.count
        return HStack(spacing: 16) {
            HStack(spacing: 4) {
                Text(count == 1 ? "1 server ·" : "\(count) servers ·").foregroundStyle(FleetStyle.muted)
                Group {
                    if let total = selection.monthlyEUR {
                        Text("€\(total)/mo")
                    } else {
                        Text(provider.title)
                    }
                }
                .font(FormMetrics.title)
                .foregroundStyle(FleetStyle.text)
            }
            .font(FormMetrics.text)
            .monospacedDigit()
            .lineLimit(1)

            Button(action: goLive) {
                HStack(spacing: 6) {
                    Text("Go live")
                    Image(systemName: "arrow.up.right").font(IconMetrics.symbol(11, weight: .semibold))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
            }
            .buttonStyle(FleetPrimaryButtonStyle())
            .disabled(launchHeld)
            .accessibilityIdentifier("servers-go-live")
        }
        .padding(.leading, 20)
        .padding([.trailing, .vertical], 8)
        .background(FleetStyle.surface.opacity(0.96), in: Capsule(style: .circular))
        .overlay(Capsule(style: .circular).strokeBorder(FleetStyle.hairline(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 25, y: 20)
    }

    /// Hands the selection to the caller once: a second press, also one in the same turn, or one after a launch began,
    /// does nothing until the caller answers (`liveCoordinator`, the press's `notStarted`, or the end of
    /// `awaitingLaunch`). No Return key presses it: it makes servers that cost money.
    private func goLive() {
        guard !launchHeld, liveCoordinator == nil, step == .cloudServers || step == .ownServers else { return }
        launchPress += 1
        let press = launchPress
        launchPending = true
        customizing = false
        onGoLive(currentSelection) { if launchPress == press { launchPending = false } }
    }

    // MARK: 4. Starting the servers

    private func launching(_ launch: ProvisioningCoordinator) -> some View {
        let height = ServerStepMetrics.cardHeight(agentCounts: launch.slots.map { $0.isHubServer ? 1 : $0.assignedAgents.count })
        return Group {
            head(kicker: provider.title,
                 title: launch.isAllReady ? "\(companyName) is live" : "Starting your servers") { EmptyView() }
            serverGrid {
                ForEach(launch.slots) { slot in
                    ServerCard(
                        name: slot.displayName,
                        detail: provider.title,
                        memory: "\(slot.ramGB) GB",
                        isHub: slot.isHubServer,
                        members: members(slot.assignedAgents),
                        height: height
                    ) {
                        ProviderMark(choice: provider, side: 34)
                    } foot: {
                        launchFoot(slot)
                    }
                }
            }
        }
    }

    @ViewBuilder private func launchFoot(_ slot: ProvisioningCoordinator.ServerSlot) -> some View {
        switch slot.stage {
        case .needsAttention(let reason):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(IconMetrics.symbol(12))
                    .foregroundStyle(.orange)
                Text("Needs attention").font(FormMetrics.title).foregroundStyle(FleetStyle.text)
                Spacer(minLength: 8)
                Button("Retry server") { onRetryServer(slot.id) }
                .buttonStyle(FleetOutlineButtonStyle())
            }
            Text(reason).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
        case .ready:
            footLine(strong: "Ready", quiet: "Active")
            ProgressTrack(fraction: 1)
        default:
            footLine(strong: "Setting up", quiet: "In progress")
            ProgressTrack(fraction: Self.progress(slot.stage))
        }
    }

    /// How far one server is, by the weights of `ProvisioningCoordinator.fractionComplete`.
    private static func progress(_ stage: ProvisioningCoordinator.Stage) -> Double {
        switch stage {
        case .queued, .needsAttention: 0
        case .creating: 0.25
        case .connecting: 0.55
        case .securing: 0.80
        case .ready: 1
        }
    }

    // MARK: - Parts of the cards

    private func serverGrid<Cards: View>(@ViewBuilder _ cards: () -> Cards) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16), count: 3), spacing: 16) {
            cards()
        }
    }

    private func footLine(strong: String, quiet: String) -> some View {
        HStack(spacing: 8) {
            Text(strong).font(FormMetrics.title).foregroundStyle(FleetStyle.text).monospacedDigit()
            Spacer(minLength: 8)
            Text(quiet).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
        }
        .lineLimit(1)
    }

    private static func detail(isHub: Bool, agents: Int) -> String {
        isHub ? "Messages, memory & vault" : agents == 1 ? "1 agent" : "\(agents) agents"
    }

    /// The team's agents by their ids, in that order; an id that the team does not hold shows as itself.
    private func members(_ ids: [String]) -> [ServerMember] {
        ids.map { id in
            let node = nodes.first { $0.id == id }
            return .init(id: id, name: node?.displayName ?? id.capitalized, title: node?.title ?? "")
        }
    }
}

// MARK: - Providers

extension AutoServersLaunchView {
    /// Where the servers run: Founderizer Cloud, or one of his own providers.
    enum HostingChoice: String, CaseIterable, Identifiable {
        case founderizerCloud = "founderizer-cloud"
        case aws
        case gcp
        case azure
        case hetzner
        case digitalOcean = "digitalocean"
        case vultr
        case akamai
        case hostinger
        case contabo
        case localMac = "mac"
        case otherVPS = "vps"

        /// The enterprise clouds, in the first row of Choose a provider.
        static let enterprise: [HostingChoice] = [.aws, .gcp, .azure]
        /// The developer clouds, This Mac and any VPS, in the grid under them.
        static let developer: [HostingChoice] = [.hetzner, .digitalOcean, .vultr, .akamai, .hostinger, .contabo,
                                                 .localMac, .otherVPS]

        var id: String { rawValue }

        var title: String {
            switch self {
            case .founderizerCloud: "Founderizer Cloud"
            case .aws: "Amazon AWS"
            case .gcp: "Google Cloud"
            case .azure: "Microsoft Azure"
            case .hetzner: "Hetzner"
            case .digitalOcean: "DigitalOcean"
            case .vultr: "Vultr"
            case .akamai: "Akamai"
            case .hostinger: "Hostinger"
            case .contabo: "Contabo"
            case .localMac: "This Mac"
            case .otherVPS: "Other VPS"
            }
        }

        var subtitle: String {
            switch self {
            case .founderizerCloud: "Managed private servers · zero setup"
            case .aws: "Uses your AWS CLI"
            case .gcp: "Uses gcloud CLI"
            case .azure: "Uses Azure CLI"
            case .hetzner: "Best price"
            case .digitalOcean: "Simple to use"
            case .vultr: "Many regions"
            case .akamai: "Linode"
            case .hostinger: "Monthly plans"
            case .contabo: "High memory"
            case .localMac: "Local"
            case .otherVPS: "Any Linux by SSH"
            }
        }

        var hyperscaler: HyperscalerProvider? {
            switch self {
            case .aws: .aws
            case .gcp: .gcp
            case .azure: .azure
            default: nil
            }
        }

        /// The developer cloud whose real logo `CloudLogo` holds.
        var cloudProvider: CloudProvider? { CloudProvider(rawValue: rawValue) }
    }

    // MARK: - Sizes, prices and the selection that Go live sends

    /// **A Founderizer Cloud size and its price a month** (the owner's prices of 6 December 2026). A live catalog's
    /// sizes (`size`, `ram_gb`, `monthly_cents` / 100) take the place of `defaultTiers` where the app has read it.
    struct CloudTier: Equatable, Hashable, Identifiable, Sendable {
        /// The cloud's name for the size, which its checkout takes (`cx43`).
        let id: String
        let memoryGB: Int
        let monthlyEUR: Int

        /// The owner's four, as `CloudPlatformClient.Size.defaultTiers`.
        static let defaultTiers: [CloudTier] = [
            CloudTier(id: "cx23", memoryGB: 4, monthlyEUR: 15),
            CloudTier(id: "cx33", memoryGB: 8, monthlyEUR: 25),
            CloudTier(id: "cx43", memoryGB: 16, monthlyEUR: 45),
            CloudTier(id: "cx53", memoryGB: 32, monthlyEUR: 85),
        ]

        /// The smallest of `tiers` with at least `tierGB` of memory (a plan's `recommendedTierGB`), the cheaper one of
        /// two with the same memory, and the largest when none has as much (the planner keeps a team server at 16 GB or
        /// under): the size that the checkout's client picks (`CloudPlatformClient.Size.forTierGB`).
        static func forTierGB(_ tierGB: Int, in tiers: [CloudTier] = defaultTiers) -> CloudTier {
            let ordered = (tiers.isEmpty ? defaultTiers : tiers)
                .sorted { ($0.memoryGB, $0.monthlyEUR) < ($1.memoryGB, $1.monthlyEUR) }
            return ordered.first { $0.memoryGB >= tierGB } ?? ordered.last ?? defaultTiers[0]
        }

        var size: LaunchServer.Size { .init(memoryGB: memoryGB, id: id, monthlyEUR: monthlyEUR) }
    }

    /// One server of the selection: a plan of the planner and the size it gets.
    struct LaunchServer: Equatable, Identifiable {
        /// A size of a server on one provider.
        struct Size: Equatable, Hashable, Sendable {
            let memoryGB: Int
            /// The provider's name for it, which its order takes: a Founderizer Cloud tier (`cx43`) or a hyperscaler's
            /// instance type (`t3.xlarge`); nil where the provider's own step picks the type by its memory.
            let id: String?
            /// Its price a month where Founderizer Cloud bills it; nil where the provider bills him.
            let monthlyEUR: Int?

            /// Its name in Customize's picks: its `id`, or its memory where the provider names none. Two sizes of one
            /// memory stay two picks.
            var key: String { id ?? "\(memoryGB)gb" }
        }

        /// `hub`, `team-1`, `team-2`, ...: the slot of its launch.
        let id: String
        let name: String
        let plan: FleetSizingPlanner.ServerPlan
        var size: Size

        var isHub: Bool { plan.hasHub }

        /// Whether `size` holds the plan's agents with no swap (`FleetSizingPlanner`).
        func fits(_ size: Size) -> Bool {
            plan.fits(soldGB: Double(size.memoryGB), architecture: .x86, diskGB: plan.minimumDiskGB)
        }
    }

    /// **The servers that Go live starts, each with its size**: what the cards show, what Customize changes, and what
    /// goes to the provider. On Founderizer Cloud, `hubSize` and `workerSizes` are the sizes of its one checkout
    /// (`CloudPlatformClient.createFleet`), each one of `tiers`. The hub keeps its small size; a team server takes any
    /// of `options` that holds its agents.
    struct LaunchSelection: Equatable {
        let provider: HostingChoice
        /// The sizes that a team server can take on this provider, smallest first.
        let options: [LaunchServer.Size]
        private(set) var servers: [LaunchServer]
        /// Founderizer Cloud's sizes and prices that this selection's come from.
        private let tiers: [CloudTier]

        /// A team server's least: one Shell agent needs 4 GB (`FleetSizingPlanner`).
        static let leastTeamGB = 4

        /// The planner's servers on `provider`, each at the smallest size that holds it, then the owner's `picks` (a
        /// team server's id to a size's `key`) that hold their server's agents.
        init(provider: HostingChoice, plans: [FleetSizingPlanner.ServerPlan], tiers: [CloudTier] = CloudTier.defaultTiers,
             picks: [String: String] = [:]) {
            let tiers = tiers.isEmpty ? CloudTier.defaultTiers : tiers
            let bigEnough = tiers.filter { $0.memoryGB >= Self.leastTeamGB }
            let teamTiers = bigEnough.isEmpty ? tiers : bigEnough
            let sizes = Self.sizes(on: provider, tiers: tiers)
            let teamSizes = provider == .founderizerCloud ? Self.sorted(teamTiers.map(\.size))
                : sizes.filter { $0.memoryGB >= Self.leastTeamGB }
            var team = 0
            self.provider = provider
            self.tiers = tiers
            options = teamSizes
            servers = plans.map { plan in
                // on Founderizer Cloud each server is one of its tiers, so that the checkout has a size for each
                let size = provider == .founderizerCloud
                    ? CloudTier.forTierGB(plan.recommendedTierGB, in: plan.hasHub ? tiers : teamTiers).size
                    : (plan.hasHub ? sizes : teamSizes).fitting(plan.recommendedTierGB, memory: \.memoryGB)
                        ?? LaunchServer.Size(memoryGB: plan.recommendedTierGB, id: nil, monthlyEUR: nil)
                if plan.hasHub { return LaunchServer(id: "hub", name: "Hub Server", plan: plan, size: size) }
                team += 1
                return LaunchServer(id: "team-\(team)", name: "Team Server \(team)", plan: plan, size: size)
            }
            for (serverID, key) in picks { choose(tierID: key, for: serverID) }
        }

        /// Founderizer Cloud's size of the hub; nil on another provider.
        var hubSize: String? {
            guard provider == .founderizerCloud, let hub = servers.first(where: \.isHub) else { return nil }
            return cloudID(of: hub)
        }

        /// Founderizer Cloud's size of each team server, in the order of `servers`; empty on another provider.
        var workerSizes: [String] {
            provider == .founderizerCloud ? servers.filter { !$0.isHub }.map { cloudID(of: $0) } : []
        }

        /// The month's price in euros where Founderizer Cloud bills every server; nil where a provider bills him.
        var monthlyEUR: Int? {
            let prices = servers.compactMap(\.size.monthlyEUR)
            return prices.count == servers.count ? prices.reduce(0, +) : nil
        }

        /// Gives the team server `serverID` the option whose `key` is `tierID` (a Founderizer Cloud tier's id, `cx53`).
        /// The hub keeps its size, and a size too small for the server's agents is refused. True when the server took it.
        @discardableResult
        mutating func choose(tierID: String, for serverID: String) -> Bool {
            guard let index = servers.firstIndex(where: { $0.id == serverID }), !servers[index].isHub,
                  let size = options.first(where: { $0.key == tierID }), servers[index].fits(size)
            else { return false }
            servers[index].size = size
            return true
        }

        /// A server's Founderizer Cloud size: its own id, which every size of `tiers` has; the tier of its memory
        /// stands in for one with none, so that the checkout never loses a server.
        private func cloudID(of server: LaunchServer) -> String {
            server.size.id ?? CloudTier.forTierGB(server.size.memoryGB, in: tiers).id
        }

        /// The sizes of a server on `provider`, smallest first: Founderizer Cloud's tiers, a hyperscaler's x86 types
        /// (`HyperscalerCatalog`), or the memory alone where the provider's own step picks the type.
        private static func sizes(on provider: HostingChoice, tiers: [CloudTier]) -> [LaunchServer.Size] {
            if provider == .founderizerCloud { return sorted(tiers.map(\.size)) }
            if let hyperscaler = provider.hyperscaler {
                return sorted((HyperscalerCatalog.sizes[hyperscaler] ?? [])
                    .filter { $0.arch == .x86_64 }
                    .map { .init(memoryGB: $0.memoryGB, id: $0.code, monthlyEUR: nil) })
            }
            return FleetSizingPlanner.standardTiersGB.filter { $0 <= 32 }.map { .init(memoryGB: $0, id: nil, monthlyEUR: nil) }
        }

        private static func sorted(_ sizes: [LaunchServer.Size]) -> [LaunchServer.Size] {
            sizes.sorted { $0.memoryGB < $1.memoryGB }
        }
    }
}

private extension Array {
    /// The smallest element with at least `memoryGB`, and the largest when none has as much; of two with one memory, the
    /// first. Nil only when empty.
    func fitting(_ memoryGB: Int, memory: (Element) -> Int) -> Element? {
        filter { memory($0) >= memoryGB }.min { memory($0) < memory($1) } ?? self.max { memory($0) < memory($1) }
    }
}

// MARK: - Measures

/// The step's own measures, from the owner's mock-up of 6 December 2026, as a setup step keeps its own
/// (`SetupMetrics`). Every other word takes `FormMetrics`.
private enum ServerStepMetrics {
    /// The company's name in the window's head, a choice's title, a server's name, and a provider's name and a price.
    static let headerTitle = Font.system(size: 18, weight: .semibold)
    static let choiceTitle = Font.system(size: 17.5, weight: .semibold)
    static let cardTitle = Font.system(size: 14.5, weight: .semibold)
    static let emphasis = Font.system(size: 14, weight: .medium)

    static let headerHeight: CGFloat = 58
    /// The column of a choice between two cards, and of every other screen.
    static let narrowWidth: CGFloat = 660, wideWidth: CGFloat = 940
    /// How far the violet light reaches from the top of the page.
    static let glow: CGFloat = 620
    /// The mark of a choice's card.
    static let choiceMark: CGFloat = 50

    /// A server card: its least height, its padding and the room of its head, and its foot's room for the tallest foot
    /// (a server that needs him: its Retry over its reason).
    static let cardLeast: CGFloat = 288, cardPadding: CGFloat = 20, cardHead: CGFloat = 34, cardGap: CGFloat = 14
    static let footRoom: CGFloat = 64
    /// A row of an agent on its server, and the rows a card shows before "N more".
    static let memberRow: CGFloat = 34, memberGap: CGFloat = 7, memberRows = 4

    /// **Every card of a screen is as high as the tallest**: room for the most agent rows that a card shows.
    static func cardHeight(agentCounts rows: [Int]) -> CGFloat {
        let most = CGFloat(rows.map { Swift.max(1, Swift.min($0, memberRows)) }.max() ?? 1)
        let members = most * memberRow + (most - 1) * memberGap
        return Swift.max(cardLeast, cardPadding * 2 + cardHead + cardGap * 2 + members + footRoom)
    }
}

// MARK: - Cards and controls

/// An agent on a server's card: its id (its glyph), its name and its title.
private struct ServerMember: Identifiable {
    let id: String
    let name: String
    let title: String
}

/// **A server's card**: its mark, its name and its memory, the agents that run on it (or the hub's own row, which runs
/// none), and a foot: its price, its sizes, or its state while it starts.
private struct ServerCard<Mark: View, Foot: View>: View {
    let name: String
    let detail: String
    let memory: String
    let isHub: Bool
    let members: [ServerMember]
    let height: CGFloat
    @ViewBuilder let mark: Mark
    @ViewBuilder let foot: Foot
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FormMetrics.radius)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 11) {
                    mark
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name).font(ServerStepMetrics.cardTitle).foregroundStyle(FleetStyle.text)
                        Text(detail).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                    }
                    .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(memory)
                    .font(FormMetrics.detailTitle)
                    .foregroundStyle(FleetStyle.muted)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(height: ServerStepMetrics.cardHead)

            VStack(spacing: ServerStepMetrics.memberGap) { rows }
                .padding(.top, ServerStepMetrics.cardGap)

            Spacer(minLength: ServerStepMetrics.cardGap)

            VStack(alignment: .leading, spacing: 8) { foot }
                .padding(.top, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Rectangle().fill(FleetStyle.line).frame(height: 1) }
        }
        .padding(ServerStepMetrics.cardPadding)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .topLeading)
        .background(LinearGradient(colors: [FleetStyle.lifted, FleetStyle.surface], startPoint: .top, endPoint: .bottom),
                    in: shape)
        .overlay(shape.strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast)))
        .shadow(color: .black.opacity(0.32), radius: 14, y: 12)
    }

    @ViewBuilder private var rows: some View {
        if isHub {
            row(name: "Isolated hub", note: "No agents") { symbol("lock") }
        } else {
            let most = ServerStepMetrics.memberRows
            let shown = members.count > most ? Array(members.prefix(most - 1)) : members
            ForEach(shown) { member in
                row(name: member.name, note: member.title) {
                    AgentGlyph(name: member.id, size: GlyphSize.row, dot: false)
                }
            }
            if shown.count < members.count {
                row(name: "\(members.count - shown.count) more", note: "") { symbol("person.2") }
            }
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(IconMetrics.symbol(12)).foregroundStyle(FleetStyle.muted)
    }

    private func row<Avatar: View>(name: String, note: String, @ViewBuilder avatar: () -> Avatar) -> some View {
        HStack(spacing: 9) {
            avatar().frame(width: 24, height: 24)
            Text(name).font(FormMetrics.title).foregroundStyle(FleetStyle.text)
            Spacer(minLength: 8)
            Text(note).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
        }
        .lineLimit(1)
        .padding(.horizontal, 9)
        .frame(height: ServerStepMetrics.memberRow)
        .background(Color.white.opacity(0.035), in: RoundedRectangle(cornerRadius: FormMetrics.inner))
    }
}

/// **Customize's sizes of one team server**, in a row: the chosen one outlined in violet, and a size too small for its
/// agents muted, with no press.
private struct SizePicker: View {
    let options: [AutoServersLaunchView.LaunchServer.Size]
    let server: AutoServersLaunchView.LaunchServer
    let pick: (AutoServersLaunchView.LaunchServer.Size) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(options, id: \.self) { option in
                let chosen = option == server.size, fits = server.fits(option)
                Button { pick(option) } label: {
                    VStack(spacing: 1) {
                        Text("\(option.memoryGB) GB")
                            .font(FormMetrics.detailTitle)
                            .foregroundStyle(fits ? FleetStyle.text : FleetStyle.muted)
                        if let price = option.monthlyEUR {
                            Text("€\(price)")
                                .font(FormMetrics.detail)
                                .foregroundStyle(chosen ? FleetStyle.text : FleetStyle.muted)
                        }
                    }
                    .monospacedDigit()
                    .lineLimit(1)
                }
                .buttonStyle(SizeOptionStyle(chosen: chosen))
                .disabled(!fits)
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
    }
}

private struct SizeOptionStyle: ButtonStyle {
    let chosen: Bool

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, chosen: chosen) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let chosen: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: FormMetrics.inner), hot = hovered && isEnabled
            configuration.label
                .frame(maxWidth: .infinity, minHeight: 40)
                .background(chosen ? FleetStyle.link.opacity(0.16)
                            : Color.white.opacity(!isEnabled ? 0 : configuration.isPressed ? 0.1 : hot ? 0.07 : 0.035),
                            in: shape)
                .overlay(shape.strokeBorder(chosen ? FleetStyle.link : hot ? FleetStyle.hairline(0.15) : FleetStyle.line,
                                            lineWidth: chosen ? 1 : FleetStyle.edgeWidth(contrast)))
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}

/// A server's bar while it starts: 3 points high, in the violet.
private struct ProgressTrack: View {
    let fraction: Double

    var body: some View {
        Capsule(style: .circular)
            .fill(Color.white.opacity(0.09))
            .frame(height: 3)
            .overlay(alignment: .leading) {
                GeometryReader { track in
                    Capsule(style: .circular)
                        .fill(FleetStyle.link)
                        .frame(width: track.size.width * min(max(fraction, 0), 1))
                }
            }
            .accessibilityElement()
            .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// **A quiet press in a screen's head**: Back, Change and Customize. Its words are muted until the pointer comes; an
/// active one (Customize while it is open) wears the violet.
private struct GhostStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, active: active) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let active: Bool
        @State private var hovered = false

        var body: some View {
            let shape = Capsule(style: .circular)
            configuration.label
                .font(FormMetrics.text)
                .foregroundStyle(active || hovered ? FleetStyle.text : FleetStyle.muted)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(active ? FleetStyle.link.opacity(0.14)
                            : Color.white.opacity(configuration.isPressed ? 0.09 : hovered ? 0.06 : 0),
                            in: shape)
                .overlay { if active { shape.strokeBorder(FleetStyle.link.opacity(0.35), lineWidth: 1) } }
                .contentShape(shape)
                .onHover { hovered = $0 }
        }
    }
}

/// **A choice of this step that is one press**: the card of a way to run, or a provider's tile. It lifts under the
/// pointer; the Founderizer Cloud card and the chosen tile wear the violet.
private struct ChoiceStyle: ButtonStyle {
    enum Kind { case cloud, card, tile }
    let kind: Kind
    var chosen = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, kind: kind, chosen: chosen)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        let chosen: Bool
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var hovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: FormMetrics.radius)
            configuration.label
                .background(fill, in: shape)
                .overlay(shape.strokeBorder(edge, lineWidth: kind == .cloud || chosen ? 1 : FleetStyle.edgeWidth(contrast)))
                .shadow(color: .black.opacity(kind == .tile ? 0 : 0.34), radius: 18, y: 14)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .contentShape(shape)
                .onHover { hovered = $0 }
        }

        private var fill: AnyShapeStyle {
            switch kind {
            case .cloud:
                AnyShapeStyle(LinearGradient(
                    stops: [.init(color: FleetStyle.accent.opacity(hovered ? 0.23 : 0.18), location: 0),
                            .init(color: hovered ? FleetStyle.lifted : FleetStyle.surface, location: 0.56)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            case .card:
                hovered ? AnyShapeStyle(FleetStyle.lifted)
                    : AnyShapeStyle(LinearGradient(colors: [FleetStyle.lifted, FleetStyle.surface],
                                                   startPoint: .top, endPoint: .bottom))
            case .tile:
                AnyShapeStyle(chosen ? FleetStyle.link.opacity(0.09) : hovered ? FleetStyle.lifted : FleetStyle.surface)
            }
        }

        private var edge: Color {
            switch kind {
            case .cloud: FleetStyle.link.opacity(hovered ? 0.72 : 0.40)
            case .card, .tile: chosen ? FleetStyle.link : hovered ? FleetStyle.hairline(0.15) : FleetStyle.line
            }
        }
    }
}

// MARK: - Marks of the providers

/// **A provider's mark on its dark tile**: the real logo of a developer cloud (`CloudLogo`), the mock-up's drawing of
/// AWS, Google Cloud and Azure, whose logos it does not hold, Founderizer Cloud's cloud, a Mac or a server rack.
private struct ProviderMark: View {
    let choice: AutoServersLaunchView.HostingChoice
    let side: CGFloat

    var body: some View {
        let mark = (side * 0.58).rounded()
        ZStack {
            RoundedRectangle(cornerRadius: FormMetrics.inner).fill(Color.white.opacity(0.05))
            if let cloud = choice.cloudProvider, let logo = CloudLogo.image(cloud.rawValue) {
                logo.resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .frame(width: mark, height: mark)
                    .clipShape(RoundedRectangle(cornerRadius: CloudLogo.fillsTile(cloud.rawValue) ? mark * 0.22 : 0))
            } else {
                switch choice {
                case .aws, .gcp, .azure: HyperscalerMark(choice: choice).frame(width: mark, height: mark)
                case .localMac: symbol("desktopcomputer", color: FleetStyle.text)
                case .founderizerCloud: symbol("cloud", color: FleetStyle.link)
                default: symbol("server.rack", color: FleetStyle.muted)
                }
            }
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name).font(IconMetrics.symbol((side * 0.47).rounded(), weight: .medium)).foregroundStyle(color)
    }
}

/// **The mock-up's marks of AWS, Google Cloud and Azure**, drawn in a box of 24 units in the providers' own colours, as
/// the logos of `CloudLogo` keep theirs.
private struct HyperscalerMark: View {
    let choice: AutoServersLaunchView.HostingChoice

    var body: some View {
        GeometryReader { box in
            let unit = box.size.width / 24
            switch choice {
            case .aws:
                ZStack {
                    MarkPath(steps: [.move(4, 15.5), .curve(20, 15.5, 8.5, 18.5, 15.5, 18.5)])
                        .stroke(Colors.awsOrange, style: StrokeStyle(lineWidth: 2.3 * unit, lineCap: .round))
                    MarkPath(steps: [.move(18.2, 13.8), .line(20.7, 15), .line(19.3, 17.4)])
                        .stroke(Colors.awsOrange, style: StrokeStyle(lineWidth: 2 * unit, lineCap: .round, lineJoin: .round))
                    Text(verbatim: "AWS")
                        .font(IconMetrics.symbol(8.5 * unit, weight: .bold))
                        .foregroundStyle(FleetStyle.text)
                        .fixedSize()
                        .position(x: 12 * unit, y: 8.6 * unit)
                }
            case .gcp:
                let line = StrokeStyle(lineWidth: 2.4 * unit, lineCap: .round)
                ZStack {
                    MarkPath(steps: [.move(7, 18), .line(17, 18), .arc(17.9, 9.1, radius: 4.5, sweep: false),
                                     .arc(6.5, 7.5, radius: 6, sweep: false)])
                        .stroke(Colors.googleBlue, style: line)
                    MarkPath(steps: [.move(6.5, 7.5), .arc(7, 18, radius: 4.5, sweep: false)])
                        .stroke(Colors.googleRed, style: line)
                    MarkPath(steps: [.move(7, 18), .line(12, 18)])
                        .stroke(Colors.googleGreen, style: line)
                    MarkPath(steps: [.move(16.5, 9.1), .arc(17.5, 18, radius: 4.5, sweep: true)])
                        .stroke(Colors.googleYellow, style: line)
                }
            default:
                ZStack {
                    MarkPath(steps: [.move(10.5, 4), .line(4, 19), .line(9.2, 19), .line(14.5, 4), .close])
                        .fill(Colors.azureBlue)
                    MarkPath(steps: [.move(13, 8.5), .line(9.5, 19), .line(20, 19), .line(15.5, 8.5), .close])
                        .fill(Colors.azureCyan.opacity(0.9))
                }
            }
        }
    }

    /// The logos' own colours, which are `FleetStyle`'s tokens.
    private typealias Colors = FleetStyle.HyperscalerColors
}

/// A path of a mark, in a box of 24 units that the shape's frame scales: an SVG path's moves, lines, curves and arcs.
private struct MarkPath: Shape {
    enum Step {
        case move(CGFloat, CGFloat)
        case line(CGFloat, CGFloat)
        /// To the point, with its two control points.
        case curve(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)
        /// SVG's arc to the point, the smaller of the two; `sweep` turns clockwise on the screen.
        case arc(CGFloat, CGFloat, radius: CGFloat, sweep: Bool)
        case close
    }

    let steps: [Step]

    func path(in rect: CGRect) -> Path {
        let unit = rect.width / 24
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * unit, y: rect.minY + y * unit) }
        var path = Path()
        var at = CGPoint.zero
        for step in steps {
            switch step {
            case .move(let x, let y):
                at = CGPoint(x: x, y: y)
                path.move(to: point(x, y))
            case .line(let x, let y):
                at = CGPoint(x: x, y: y)
                path.addLine(to: point(x, y))
            case .curve(let x, let y, let x1, let y1, let x2, let y2):
                at = CGPoint(x: x, y: y)
                path.addCurve(to: point(x, y), control1: point(x1, y1), control2: point(x2, y2))
            case .arc(let x, let y, let radius, let sweep):
                for next in Self.arc(from: at, to: CGPoint(x: x, y: y), radius: radius, sweep: sweep) {
                    path.addLine(to: point(next.x, next.y))
                }
                at = CGPoint(x: x, y: y)
            case .close:
                path.closeSubpath()
            }
        }
        return path
    }

    /// The points of SVG's smaller arc from `start` to `end` (its centre by the SVG specification's own steps), in
    /// short lines; a radius too small for the two points grows to half their distance, as SVG's does.
    private static func arc(from start: CGPoint, to end: CGPoint, radius: CGFloat, sweep: Bool) -> [CGPoint] {
        let dx = (end.x - start.x) / 2, dy = (end.y - start.y) / 2
        let half = (dx * dx + dy * dy).squareRoot()
        guard half > 0 else { return [end] }
        let r = max(radius, half)
        let rise = (r * r - half * half).squareRoot() / half * (sweep ? 1 : -1)
        let centre = CGPoint(x: start.x + dx - rise * dy, y: start.y + dy + rise * dx)
        let from = atan2(start.y - centre.y, start.x - centre.x)
        var to = atan2(end.y - centre.y, end.x - centre.x)
        if sweep { while to < from { to += 2 * .pi } } else { while to > from { to -= 2 * .pi } }
        let pieces = 16
        return (1...pieces).map { piece in
            let angle = from + (to - from) * CGFloat(piece) / CGFloat(pieces)
            return CGPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle))
        }
    }
}
