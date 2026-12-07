import FleetCore
import SwiftUI

/// **Continuous Zero-Cut `AvatarCreation` Morph → Living `Company` Canvas** (`DESIGN-v5.md §2`, Wave 2D):
/// places each proposed agent's real `AvatarCreation` view at the **exact** target coordinates computed by
/// `CompanyCanvasState.morphCoordinates(...)`. As the pearl traces finish and the avatars open their eyes,
/// the cards, org-chart curves, quiet header, right chat column, and bottom `Continue` CTA materialize directly
/// around those exact avatars — zero cut between animation and interactive canvas.
struct CompanyMorphView: View {
    let state: CompanyCanvasState
    /// `0.0` = pure full-screen avatar creation choreography; `1.0` = materialized live canvas cards.
    @State private var morphProgress: Double
    let autoPlay: Bool
    let onMorphComplete: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    init(
        state: CompanyCanvasState,
        initialProgress: Double = 0.0,
        autoPlay: Bool = true,
        onMorphComplete: @escaping () -> Void = {}
    ) {
        self.state = state
        _morphProgress = State(initialValue: initialProgress)
        self.autoPlay = autoPlay
        self.onMorphComplete = onMorphComplete
    }

    var body: some View {
        GeometryReader { geo in
            let chatWidth = 340.0 * morphProgress
            let canvasWidth = max(480, geo.size.width - chatWidth)
            let canvasHeight = max(420, geo.size.height - 92)
            let coords = state.morphCoordinates(
                canvasWidth: canvasWidth,
                canvasHeight: canvasHeight,
                cardWidth: CompanyCanvasMetrics.cardWidth,
                horizontalGap: 40,
                verticalStep: 172
            )
            let teamNames = state.nodes.map(\.id)

            ZStack(alignment: .topLeading) {
                FleetStyle.canvas.ignoresSafeArea()

                HStack(spacing: 0) {
                    VStack(spacing: 0) {
                        // Top bar glides in gently during morph
                        HStack {
                            HStack(spacing: 10) {
                                CompanyMonogram(name: state.companyName)
                                Text(state.companyName)
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(FleetStyle.text)
                            }
                            Spacer()
                            Text("Shaping your team…")
                                .font(FormMetrics.detail)
                                .foregroundStyle(FleetStyle.muted)
                                .opacity(1.0 - morphProgress)
                        }
                        .padding(.horizontal, 24)
                        .frame(height: 52)
                        .opacity(0.35 + 0.65 * morphProgress)

                        // Canvas stage where avatars live at their exact final card coordinates
                        ZStack(alignment: .topLeading) {
                            // Connector curves fade in smoothly between exact coordinates
                            Canvas { ctx, _ in
                                guard morphProgress > 0.1 else { return }
                                let alpha = min(1.0, (morphProgress - 0.1) / 0.7) * 0.28
                                for node in state.nodes {
                                    guard let parentID = node.reportsTo,
                                          let from = coords[parentID],
                                          let to = coords[node.id] else { continue }
                                    var path = Path()
                                    let start = CGPoint(x: from.x, y: from.y + 42)
                                    let end = CGPoint(x: to.x, y: to.y - 42)
                                    let midY = (start.y + end.y) / 2
                                    path.move(to: start)
                                    path.addCurve(
                                        to: end,
                                        control1: CGPoint(x: start.x, y: midY),
                                        control2: CGPoint(x: end.x, y: midY)
                                    )
                                    ctx.stroke(path, with: .color(.white.opacity(alpha)), lineWidth: 1.5)
                                }
                            }
                            .allowsHitTesting(false)

                            // Each avatar stands at its exact final coordinates while its card materializes around it
                            ForEach(state.nodes) { node in
                                if let pt = coords[node.id] {
                                    ZStack {
                                        // Materializing card shell
                                        RoundedRectangle(cornerRadius: FormMetrics.radius)
                                            .fill(FleetStyle.surface.opacity(morphProgress))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: FormMetrics.radius)
                                                    .strokeBorder(
                                                        FleetStyle.hairline(0.08 * morphProgress),
                                                        lineWidth: FleetStyle.edgeWidth(contrast)
                                                    )
                                            )
                                            .frame(width: CompanyCanvasMetrics.cardWidth, height: 112)
                                            .scaleEffect(0.92 + 0.08 * morphProgress)

                                        HStack(alignment: .top, spacing: 12) {
                                            AvatarCreation(name: node.id, size: 36, startedAt: autoPlay ? nil : Date.distantPast) {}
                                                .frame(width: 36, height: 36)

                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(node.displayName)
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundStyle(FleetStyle.text)
                                                    .lineLimit(1)
                                                Text(node.title)
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(FleetStyle.muted)
                                                    .lineLimit(1)
                                                Text(node.instructions)
                                                    .font(FormMetrics.detail)
                                                    .foregroundStyle(FleetStyle.muted.opacity(0.85))
                                                    .lineLimit(2)
                                                    .padding(.top, 2)
                                            }
                                            .opacity(morphProgress)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(14)
                                        .frame(width: CompanyCanvasMetrics.cardWidth)
                                    }
                                    .position(x: pt.x, y: pt.y)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environment(\.glyphTeam, teamNames)
                    }

                    // Right nameless chat rail slides in seamlessly
                    if chatWidth > 1 {
                        Rectangle()
                            .fill(FleetStyle.line)
                            .frame(width: 1)
                            .opacity(morphProgress)

                        FleetStyle.rail
                            .frame(width: chatWidth)
                            .opacity(morphProgress)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            guard autoPlay else { return }
            if reduceMotion {
                morphProgress = 1.0
                onMorphComplete()
                return
            }
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(.easeInOut(duration: 0.75)) {
                morphProgress = 1.0
            }
            try? await Task.sleep(for: .milliseconds(800))
            onMorphComplete()
        }
    }
}

/// Quiet monochrome company monogram emblem used in the Company Canvas header.
struct CompanyMonogram: View {
    let name: String

    private var letter: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.first.map { String($0).uppercased() } ?? "F"
    }

    var body: some View {
        Text(letter)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(FleetStyle.text)
            .frame(width: 24, height: 24)
            .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(FleetStyle.line, lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}
