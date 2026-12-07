import AppKit
import FleetCore
import SwiftUI

/// **Day-0 Single-Field Entry** (`DESIGN-v5.md §2`, Wave 2D):
/// calm dark-only welcome screen with the living Signal `AvatarGrid`, headline "Your own team of AI agents.",
/// one single input (`Company name or website` — zero API key dropdown), prominent `Build my team` white capsule,
/// quiet `Start blank`, and auto-detected 1-click `Open in Claude` / `Open in Codex` pills (`DoItLink`) shown
/// only when installed on this Mac.
struct DayZeroEntryView: View {
    @State private var companyInput: String
    let detectedAIs: [DetectedLocalAI]
    let onBuildTeam: (_ companyName: String, _ websiteURL: URL?) -> Void
    let onStartBlank: (_ companyName: String) -> Void
    let onOpenExternalAI: (_ app: DoItApp, _ press: DoItLink.Press) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    private static let wallSeeds = (0..<40).map(String.init)

    init(
        initialInput: String = "",
        detectedAIs: [DetectedLocalAI] = LocalAICLIDetector.detect(
            isBundleInstalled: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
        ),
        onBuildTeam: @escaping (_ companyName: String, _ websiteURL: URL?) -> Void,
        onStartBlank: @escaping (_ companyName: String) -> Void,
        onOpenExternalAI: @escaping (_ app: DoItApp, _ press: DoItLink.Press) -> Void = { _, _ in }
    ) {
        _companyInput = State(initialValue: initialInput)
        self.detectedAIs = detectedAIs
        self.onBuildTeam = onBuildTeam
        self.onStartBlank = onStartBlank
        self.onOpenExternalAI = onOpenExternalAI
    }

    private var availableDesktopApps: [DoItApp] {
        detectedAIs.compactMap { item in
            guard item.isAvailable, let app = item.cli.desktopApp else { return nil }
            return app
        }
    }

    private var parsedCompany: (name: String, website: URL?) {
        let trimmed = companyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = SafeWebsiteURL.parse(trimmed), let host = url.host {
            let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let base = cleanHost.split(separator: ".").first.map(String.init) ?? cleanHost
            let label = base.prefix(1).uppercased() + base.dropFirst()
            return (label, url)
        }
        return (trimmed.isEmpty ? "My Company" : trimmed, nil)
    }

    var body: some View {
        ZStack {
            FleetStyle.canvas.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: FleetSpace.lights)

                // Living Signal avatar wall
                AvatarGrid(
                    seeds: Self.wallSeeds,
                    columns: 10,
                    size: 40,
                    // the bold colours that the owner approved for the Signal grid, which every avatar grid takes
                    palette: WelcomePage.palette
                )
                .frame(height: 196)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.0),
                            .init(color: .black, location: 0.14),
                            .init(color: .black, location: 0.86),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .padding(.bottom, 22)

                // Headline + calm subtitle
                VStack(spacing: 8) {
                    Text("Your own team of AI agents.")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(FleetStyle.text)
                        .multilineTextAlignment(.center)

                    Text("Shape your org chart first — servers and models come next.")
                        .font(.system(size: 14))
                        .foregroundStyle(FleetStyle.muted)
                        .multilineTextAlignment(.center)
                }
                .padding(.bottom, 26)

                // Single serene input field (zero API dropdown!)
                VStack(spacing: 14) {
                    TextField("Company name or website (e.g. costastudio.com)", text: $companyInput)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(FleetStyle.text)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
                        .overlay(
                            RoundedRectangle(cornerRadius: FormMetrics.radius)
                                .strokeBorder(FleetStyle.hairline(0.14), lineWidth: FleetStyle.edgeWidth(contrast))
                        )
                        .onSubmit { triggerBuild() }
                        .accessibilityIdentifier("dayzero-company-input")

                    HStack(spacing: 12) {
                        Button("Build my team") { triggerBuild() }
                            .buttonStyle(FleetPrimaryButtonStyle())
                            .keyboardShortcut(.defaultAction)
                            .accessibilityIdentifier("dayzero-build-team")

                        Button("Start blank") {
                            onStartBlank(parsedCompany.name)
                        }
                        .buttonStyle(FleetOutlineButtonStyle())
                        .accessibilityIdentifier("dayzero-start-blank")
                    }
                }
                .frame(maxWidth: 440)

                // Optional 1-click "Open in Claude" / "Open in Codex" only when installed
                if !availableDesktopApps.isEmpty {
                    VStack(spacing: 10) {
                        Text("Or start from an AI app already on this Mac")
                            .font(FormMetrics.detail)
                            .foregroundStyle(FleetStyle.muted)

                        HStack(spacing: 10) {
                            ForEach(availableDesktopApps, id: \.self) { app in
                                Button {
                                    let press = DayZeroDeepLink.press(
                                        app,
                                        companyName: parsedCompany.name,
                                        website: parsedCompany.website?.absoluteString
                                    )
                                    onOpenExternalAI(app, press)
                                } label: {
                                    HStack(spacing: 7) {
                                        ProviderIcon(runtime: app.rawValue, provider: nil, size: 14)
                                        Text(app == .claude ? "Open in Claude" : "Open in Codex")
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(FleetStyle.text)
                                    }
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(FleetStyle.surface, in: Capsule(style: .circular))
                                    .overlay(
                                        Capsule(style: .circular)
                                            .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("dayzero-open-\(app.rawValue)")
                            }
                        }
                    }
                    .padding(.top, 26)
                }

                Spacer(minLength: 36)
            }
            .padding(.horizontal, 32)
        }
        .preferredColorScheme(.dark)
    }

    private func triggerBuild() {
        let info = parsedCompany
        onBuildTeam(info.name, info.website)
    }
}
