import FleetCore
import SwiftUI

/// **End-to-End Living Company Onboarding & Canvas Flow** (`DESIGN-v5.md`, Wave 2D + Wave 6B):
/// orchestrates the complete zero-cut flow:
/// 1. `DayZeroEntryView` (single field, zero API dropdown, auto-detected 1-click Open in Claude/Codex)
/// 2. `CompanyMorphView` (real `AvatarCreation` at exact canvas coordinates morphing continuously into cards)
/// 3. `CompanyCanvasView` (Step 1: zoomable drag-and-drop org chart, drag-safe hover pencils, worker/lead human invite,
///    nameless always-on chat with Decision Cards, prominent bottom `Continue`)
/// 4. `AutoServersLaunchView` (Step 2, one decision per screen: Founderizer Cloud or his own servers, the sized
///    server cards with Customize and `Go live`, then the servers starting in parallel). The caller owns the launch:
///    the live catalog, its own providers' connect steps, the create and the payment, and the coordinator that shows
///    the servers start (`AutoServersLaunchView`'s inputs of the same names).
struct CompanyExperienceFlowView: View {
    typealias Servers = AutoServersLaunchView

    enum Step: Equatable {
        case entry
        case morphing
        case team
        case servers
    }

    @State private var step: Step
    @State private var canvasState: CompanyCanvasState
    let tiers: [Servers.CloudTier]
    let liveCoordinator: ProvisioningCoordinator?
    let awaitingLaunch: Bool
    let ownProviderReady: Servers.HostingChoice?
    let onOpenKnowledge: () -> Void
    let onChooseOwnProvider: ((Servers.HostingChoice) -> Bool)?
    let onGoLive: @MainActor (Servers.LaunchSelection, _ notStarted: @escaping @MainActor () -> Void) -> Void
    let onRetryServer: (String) -> Void

    init(
        initialStep: Step = .entry,
        companyName: String = "Costa Studio",
        template: CompanyTemplate = .agency,
        tiers: [Servers.CloudTier] = Servers.CloudTier.defaultTiers,
        liveCoordinator: ProvisioningCoordinator? = nil,
        awaitingLaunch: Bool = false,
        ownProviderReady: Servers.HostingChoice? = nil,
        onOpenKnowledge: @escaping () -> Void = {},
        onChooseOwnProvider: ((Servers.HostingChoice) -> Bool)? = nil,
        onGoLive: @escaping @MainActor (Servers.LaunchSelection, _ notStarted: @escaping @MainActor () -> Void) -> Void
            = { _, notStarted in notStarted() },
        onRetryServer: @escaping (String) -> Void = { _ in }
    ) {
        _step = State(initialValue: initialStep)
        _canvasState = State(initialValue: CompanyCanvasState(companyName: companyName, template: template))
        self.tiers = tiers
        self.liveCoordinator = liveCoordinator
        self.awaitingLaunch = awaitingLaunch
        self.ownProviderReady = ownProviderReady
        self.onOpenKnowledge = onOpenKnowledge
        self.onChooseOwnProvider = onChooseOwnProvider
        self.onGoLive = onGoLive
        self.onRetryServer = onRetryServer
    }

    var body: some View {
        ZStack {
            switch step {
            case .entry:
                DayZeroEntryView(
                    onBuildTeam: { name, website in
                        canvasState = CompanyCanvasState(
                            companyName: name,
                            websiteHost: website?.host,
                            template: .agency
                        )
                        step = .morphing
                    },
                    onStartBlank: { name in
                        canvasState = CompanyCanvasState(companyName: name, template: .blank)
                        step = .team
                    }
                )
                .transition(.opacity)

            case .morphing:
                CompanyMorphView(state: canvasState) {
                    step = .team
                }
                .transition(.identity)

            case .team:
                CompanyCanvasView(
                    state: $canvasState,
                    onOpenKnowledge: onOpenKnowledge,
                    onContinueToServers: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            step = .servers
                        }
                    }
                )
                .transition(.opacity)

            case .servers:
                AutoServersLaunchView(
                    companyName: canvasState.companyName,
                    nodes: canvasState.nodes,
                    tiers: tiers,
                    liveCoordinator: liveCoordinator,
                    awaitingLaunch: awaitingLaunch,
                    ownProviderReady: ownProviderReady,
                    onBackToTeam: {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            step = .team
                        }
                    },
                    onOpenKnowledge: onOpenKnowledge,
                    onChooseOwnProvider: onChooseOwnProvider,
                    onGoLive: onGoLive,
                    onRetryServer: onRetryServer
                )
                .transition(.opacity)
            }
        }
        .background(FleetStyle.canvas)
        .preferredColorScheme(.dark)
    }
}
