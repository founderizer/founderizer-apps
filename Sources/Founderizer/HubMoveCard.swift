import FleetCore
import SwiftUI

/// A press in the Server menu of an agent's Runs on on the hub's own server of a hub that takes no agents: the agent and
/// that server, whose confirmation stands over the window (`HubMoveCard`).
struct HubMoveRequest: Identifiable, Equatable {
    let agent: String
    let server: String
    /// The hub's read says that the server has no service yet: root's step comes (else the hub writes the word and
    /// moves the agent in one commit, and no root run is needed).
    var step = true
    var id: String { "\(agent)/\(server)" }
}

/// **"Move <Role> to the hub's server?" over the window** (F1 of the owner's feedback, piece P8: his "Yes, with that one
/// confirmation" of 22 November 2026, and his "Yes, as drawn" to picture 3): in the pattern of Delete agent's card
/// (`AgentDeleteCard`), the agent's glyph, the question, the approved two sentences of the fleet on one server
/// (`ServersStep.one`), then Cancel and the white Move, because a move removes nothing. Move runs the move
/// (`HubShareModel.move`): the hub's word that its own server takes agents, this Mac's step on that server, then the
/// move. While it runs the card says Moving, as Delete's says Deleting, and has no Cancel; a stop's words stay in the
/// card, where Move tries again (the hub gives its answer of the word again, and the step runs again). A click on the
/// dimmed window or Esc still closes the card, and a move that runs goes on: the agent's Server row then says a stop.
struct HubMoveCard: View {
    @Bindable var store: FleetStore
    let request: HubMoveRequest
    let close: () -> Void
    @State private var refusal: String?

    private var share: HubShareModel { store.hubShare() }

    var body: some View {
        VStack(spacing: 14) {
            AgentGlyph(name: request.agent, size: GlyphSize.hero, dot: false)
            Text(String(l10n: "Move \(request.agent.agentLabel) to the hub's server?")).font(FormMetrics.title)
                .accessibilityAddTraits(.isHeader)
            Text(ServersStep.one.means).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
            if let refusal {
                Text(refusal).foregroundStyle(.orange).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("hub-move-refusal")
            }
            HStack(spacing: 8) {
                // While the move runs there is nothing to cancel: root's step on the hub's server goes on to its end.
                if !(share.moving || share.running) {
                    Button("Cancel") { close() }.buttonStyle(FleetOutlineButtonStyle()).keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("hub-move-cancel")
                }
                // The app's one loading look while the move runs (T-13), and Move only while it can act.
                if share.moving || share.running {
                    ShimmeringWords(text: String(l10n: "Moving")).accessibilityElement().accessibilityLabel("Moving")
                } else if store.canWrite {
                    Button("Move") { Task { await move() } }.buttonStyle(FleetPrimaryButtonStyle())
                        .accessibilityIdentifier("hub-move-confirm")
                }
            }.padding(.top, 4)
        }
        .multilineTextAlignment(.center)
        .padding(22).frame(width: 360)
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
    }

    private func move() async {
        refusal = nil
        if let words = await share.move(agent: request.agent, server: request.server, share: true, step: request.step,
                                        store: store) {
            refusal = words
        } else {
            close()
        }
    }
}
