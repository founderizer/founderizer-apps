import FleetCore
import SwiftUI

enum CompanyCanvasMetrics {
    static let cardWidth: CGFloat = 236
    static let cardMinHeight: CGFloat = 118
    static let chatRailWidth: CGFloat = 340
}

struct CompanyChatEntry: Identifiable, Equatable, Sendable {
    enum Author: Equatable, Sendable { case owner, assistant }
    let id: String
    let author: Author
    let text: String
    let cardID: String?

    init(id: String = UUID().uuidString, author: Author, text: String, cardID: String? = nil) {
        self.id = id
        self.author = author
        self.text = text
        self.cardID = cardID
    }
}

/// **Living `Company` Canvas (Replacing `Agents`)** (`DESIGN-v5.md §1–§2`, Wave 2D):
/// - **Zero cheap badges:** clean typography, living Signal avatars (`AgentGlyph`), quiet monochrome icons.
/// - **Header:** company emblem + name on left, ONLY a quiet `Knowledge` button on right (no Assistant toggle, no Launch button!).
/// - **Zoomable (`0.4...2.0`) drag-and-drop canvas** with curved bezier org-chart lines and persisted positions.
/// - **Drag-safe hover edit pencils** beside Name, Role, and Instructions (text stays non-editable at rest so dragging anywhere moves the card smoothly).
/// - **Inside-card human silhouette icon (`V5-M4`)** on worker & lead cards ONLY (NEVER Manager!), capturing **work email** and calmly explaining the 3-step Founderizer for Teams pairing flow.
/// - **Easy delete with in-app confirmation modal** (`fleetModal`, zero OS dialogs, never Manager).
/// - **Nameless always-on native right chat column** with `ChatStyle.bubble` bubbles + **interactive Decision Cards**.
/// - **2-Step bottom CTA:** prominent centered bottom white capsule **`Continue`** → transitions cleanly to Step 2 (`Servers` → `Go live`).
struct CompanyCanvasView: View {
    @Binding var state: CompanyCanvasState
    @State private var chatEntries: [CompanyChatEntry]
    @State private var composerText = ""
    @State private var selectedAgentID: String?
    @State private var inspectingAgent: CanvasNode?
    @State private var inviteTarget: CanvasNode?
    @State private var deleteTarget: CanvasNode?
    @State private var inviteEmailInput = ""
    @State private var inviteError: String?
    @State private var dragOffsets: [String: CGSize] = [:]
    @State private var lastPinchZoom: Double?

    let isLiveFleet: Bool
    let onOpenKnowledge: () -> Void
    let onContinueToServers: () -> Void
    let onLayoutChanged: ([String: CanvasPoint]) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    init(
        state: Binding<CompanyCanvasState>,
        initialChat: [CompanyChatEntry]? = nil,
        isLiveFleet: Bool = false,
        onOpenKnowledge: @escaping () -> Void = {},
        onContinueToServers: @escaping () -> Void = {},
        onLayoutChanged: @escaping ([String: CanvasPoint]) -> Void = { _ in }
    ) {
        _state = state
        let company = state.wrappedValue.companyName
        _chatEntries = State(initialValue: initialChat ?? [
            CompanyChatEntry(
                author: .assistant,
                text: "Here is a starter team for \(company). Drag any card to organize your chart, click a card to edit instructions or knowledge, or tell me what to add or change."
            )
        ])
        self.isLiveFleet = isLiveFleet
        self.onOpenKnowledge = onOpenKnowledge
        self.onContinueToServers = onContinueToServers
        self.onLayoutChanged = onLayoutChanged
    }

    var body: some View {
        HStack(spacing: 0) {
            // LEFT / CENTER: Canvas Column
            VStack(spacing: 0) {
                headerBar
                Rectangle().fill(FleetStyle.line).frame(height: 1)

                ZStack(alignment: .bottom) {
                    canvasStage
                    bottomOverlayControls
                }
            }
            .background(FleetStyle.canvas)

            Rectangle().fill(FleetStyle.line).frame(width: 1)

            // RIGHT: Nameless always-on native chat column (no product name, no header toggle!)
            namelessChatColumn
                .frame(width: CompanyCanvasMetrics.chatRailWidth)
                .background(FleetStyle.rail)
        }
        .background(FleetStyle.canvas)
        .preferredColorScheme(.dark)
        .fleetModal(item: $inspectingAgent, sized: { _ in CGSize(width: 680, height: 540) }, escape: { inspectingAgent = nil }) { node in
            CompanyAgentModalView(
                node: bindingForNode(id: node.id),
                companyName: state.companyName,
                allNodes: state.nodes,
                onDismiss: { inspectingAgent = nil }
            )
        }
        .fleetModal(item: $inviteTarget) { node in
            humanInviteModal(for: node)
        }
        .fleetModal(item: $deleteTarget) { node in
            deleteConfirmationModal(for: node)
        }
    }

    // MARK: - Header (Company Emblem + Name on Left, Quiet Knowledge on Right Only)

    private var headerBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                CompanyMonogram(name: state.companyName)
                VStack(alignment: .leading, spacing: 1) {
                    Text(state.companyName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FleetStyle.text)
                    Text("\(state.nodes.count) \(state.nodes.count == 1 ? "agent" : "agents")")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                }
            }

            Spacer()

            Button {
                onOpenKnowledge()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "book.closed")
                        .font(IconMetrics.symbol(12.5))
                    Text("Knowledge")
                        .font(.system(size: 12.5, weight: .medium))
                }
            }
            .buttonStyle(FleetOutlineButtonStyle())
            .accessibilityIdentifier("company-header-knowledge")
        }
        .padding(.horizontal, 22)
        .frame(height: 54)
    }

    // MARK: - Zoomable Drag-and-Drop Canvas

    private var canvasStage: some View {
        GeometryReader { geo in
            let coords = state.morphCoordinates(
                canvasWidth: max(600, geo.size.width),
                canvasHeight: max(460, geo.size.height - 76),
                cardWidth: CompanyCanvasMetrics.cardWidth,
                horizontalGap: 40,
                verticalStep: 174
            )
            let teamNames = state.nodes.map(\.id)

            ZStack(alignment: .topLeading) {
                // Subtle calm dot grid background
                Canvas { ctx, size in
                    let step: CGFloat = 28
                    var y: CGFloat = 14
                    while y < size.height {
                        var x: CGFloat = 14
                        while x < size.width {
                            ctx.fill(
                                Path(ellipseIn: CGRect(x: x, y: y, width: 1.5, height: 1.5)),
                                with: .color(.white.opacity(0.055))
                            )
                            x += step
                        }
                        y += step
                    }
                }
                .allowsHitTesting(false)

                ZStack(alignment: .topLeading) {
                    // Org-chart connector curves
                    Canvas { ctx, _ in
                        for node in state.nodes {
                            guard let parentID = node.reportsTo,
                                  let p0 = livePosition(for: parentID, coords: coords),
                                  let p1 = livePosition(for: node.id, coords: coords) else { continue }
                            var path = Path()
                            let start = CGPoint(x: p0.x, y: p0.y + 56)
                            let end = CGPoint(x: p1.x, y: p1.y - 56)
                            let midY = (start.y + end.y) / 2
                            path.move(to: start)
                            path.addCurve(
                                to: end,
                                control1: CGPoint(x: start.x, y: midY),
                                control2: CGPoint(x: end.x, y: midY)
                            )
                            ctx.stroke(path, with: .color(ShapeMetrics.line), lineWidth: ShapeMetrics.lineWidth)
                        }
                    }
                    .allowsHitTesting(false)

                    // Interactive agent cards
                    ForEach(state.nodes) { node in
                        if let pos = livePosition(for: node.id, coords: coords) {
                            CompanyAgentCard(
                                node: node,
                                selected: selectedAgentID == node.id,
                                onOpenModal: {
                                    selectedAgentID = node.id
                                    inspectingAgent = node
                                },
                                onSaveInline: { name, title, instructions in
                                    try? state.apply(.updateDetails(
                                        id: node.id,
                                        displayName: name,
                                        title: title,
                                        instructions: instructions
                                    ))
                                },
                                onRequestHumanInvite: {
                                    guard node.mayInviteHuman else { return }
                                    inviteEmailInput = node.invitedEmail ?? ""
                                    inviteError = nil
                                    inviteTarget = node
                                },
                                onRequestDelete: {
                                    guard node.role != .manager else { return }
                                    deleteTarget = node
                                }
                            )
                            .position(x: pos.x, y: pos.y)
                            .gesture(
                                DragGesture(minimumDistance: 6)
                                    .onChanged { value in
                                        dragOffsets[node.id] = CGSize(
                                            width: value.translation.width / state.zoom,
                                            height: value.translation.height / state.zoom
                                        )
                                    }
                                    .onEnded { value in
                                        let base = coords[node.id] ?? CanvasPoint(x: pos.x, y: pos.y)
                                        let next = CanvasPoint(
                                            x: (base.x + value.translation.width / state.zoom).rounded(),
                                            y: (base.y + value.translation.height / state.zoom).rounded()
                                        )
                                        dragOffsets[node.id] = nil
                                        if (try? state.apply(.moveAgent(id: node.id, to: next))) != nil {
                                            onLayoutChanged(state.payloadPositions())
                                        }
                                    }
                            )
                        }
                    }
                }
                .scaleEffect(state.zoom, anchor: .center)
                .frame(width: geo.size.width, height: geo.size.height)
                .environment(\.glyphTeam, teamNames)
            }
            .contentShape(Rectangle())
            .onTapGesture { selectedAgentID = nil }
            .gesture(
                MagnificationGesture()
                    .onChanged { mag in
                        let base = lastPinchZoom ?? state.zoom
                        lastPinchZoom = base
                        state.setZoom(base * Double(mag))
                    }
                    .onEnded { _ in lastPinchZoom = nil }
            )
        }
    }

    private func livePosition(for id: String, coords: [String: CanvasPoint]) -> CGPoint? {
        guard let base = coords[id] else { return nil }
        let delta = dragOffsets[id] ?? .zero
        return CGPoint(x: base.x + delta.width, y: base.y + delta.height)
    }

    // MARK: - Bottom Overlay: Zoom Controls (Bottom-Left) + Prominent Continue CTA (Bottom-Center)

    private var bottomOverlayControls: some View {
        ZStack {
            // Left: Zoom pill (- / 100% / + / Fit)
            HStack {
                HStack(spacing: 2) {
                    zoomButton(symbol: "minus", label: "Zoom out") { state.zoomOut() }
                    Button {
                        state.setZoom(1.0)
                    } label: {
                        Text("\(Int((state.zoom * 100).rounded()))%")
                            .font(FormMetrics.detailTitle)
                            .monospacedDigit()
                            .foregroundStyle(FleetStyle.muted)
                            .frame(minWidth: 42, minHeight: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Reset zoom to 100%")
                    zoomButton(symbol: "plus", label: "Zoom in") { state.zoomIn() }
                }
                .padding(.horizontal, 6)
                .frame(height: 32)
                .background(FleetStyle.surface.opacity(0.95), in: Capsule(style: .circular))
                .overlay(
                    Capsule(style: .circular)
                        .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
                )
                Spacer()
            }

            // Center: Prominent Step 1 → Step 2 CTA (separated from header Knowledge!)
            if !isLiveFleet {
                Button {
                    onContinueToServers()
                } label: {
                    HStack(spacing: 6) {
                        Text("Continue")
                        Image(systemName: "arrow.right")
                            .font(IconMetrics.symbol(11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 6)
                }
                .buttonStyle(FleetPrimaryButtonStyle())
                .accessibilityIdentifier("company-bottom-continue")
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 18)
    }

    private func zoomButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(IconMetrics.symbol(11, weight: .medium))
                .foregroundStyle(FleetStyle.text)
                .frame(width: 24, height: 24)
        }
        .buttonStyle(FleetIconButtonStyle(side: 24))
        .accessibilityLabel(label)
    }

    // MARK: - Nameless Always-On Right Native Chat Column (with Decision Cards!)

    private var namelessChatColumn: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(chatEntries) { entry in
                        chatBubble(for: entry)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 18)
                .padding(.bottom, 14)
            }

            Rectangle().fill(FleetStyle.line).frame(height: 1)

            // Native composer matching Founderizer agent chats
            HStack(alignment: .center, spacing: 8) {
                TextField("Describe a team change…", text: $composerText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(FleetStyle.text)
                    .lineLimit(1...4)
                    .onSubmit { sendChat() }
                    .accessibilityIdentifier("company-chat-composer")

                Button { sendChat() } label: {
                    Image(systemName: "arrow.up")
                        .font(IconMetrics.symbol(12, weight: .semibold))
                        .foregroundStyle(FleetStyle.ink)
                        .frame(width: 26, height: 26)
                        .background(
                            composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.white.opacity(0.25)
                                : Color.white,
                            in: Circle()
                        )
                }
                .buttonStyle(FleetIconButtonStyle(side: 26, filled: true))
                .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(FleetStyle.composer, in: RoundedRectangle(cornerRadius: ChatStyle.bubbleRadius))
            .overlay(
                RoundedRectangle(cornerRadius: ChatStyle.bubbleRadius)
                    .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
            )
            .padding(12)
        }
    }

    @ViewBuilder
    private func chatBubble(for entry: CompanyChatEntry) -> some View {
        if entry.author == .owner {
            HStack {
                Spacer(minLength: 28)
                Text(entry.text)
                    .font(ChatStyle.font)
                    .foregroundStyle(FleetStyle.text)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(ChatStyle.bubble, in: RoundedRectangle(cornerRadius: ChatStyle.bubbleRadius))
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(entry.text)
                    .font(ChatStyle.font)
                    .lineSpacing(4)
                    .foregroundStyle(FleetStyle.text.opacity(0.92))

                if let cardID = entry.cardID, let card = state.cards.first(where: { $0.id == cardID }) {
                    decisionCardView(card)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func decisionCardView(_ card: CanvasDecisionCard) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(card.prompt)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FleetStyle.text)

            switch card.status {
            case .pending:
                HStack(spacing: 8) {
                    Button(card.acceptLabel) {
                        try? state.acceptCard(id: card.id)
                    }
                    .buttonStyle(FleetPrimaryButtonStyle())

                    Button(card.skipLabel) {
                        try? state.skipCard(id: card.id)
                    }
                    .buttonStyle(FleetOutlineButtonStyle())
                }
            case .accepted:
                HStack(spacing: 5) {
                    Image(systemName: "checkmark")
                        .font(IconMetrics.symbol(11, weight: .semibold))
                        .foregroundStyle(FleetStyle.muted)
                    Text("Applied to canvas")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                }
            case .skipped:
                Text("Skipped")
                    .font(FormMetrics.detail)
                    .foregroundStyle(FleetStyle.muted)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FleetStyle.chrome, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
        .overlay(
            RoundedRectangle(cornerRadius: FormMetrics.radius)
                .strokeBorder(FleetStyle.hairline(0.1), lineWidth: FleetStyle.edgeWidth(contrast))
        )
    }

    private func sendChat() {
        let message = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return }
        composerText = ""
        chatEntries.append(CompanyChatEntry(author: .owner, text: message))

        let summaries = state.nodes.map {
            DayZeroCommandEngine.AgentSummary(id: $0.id, name: $0.displayName, role: $0.title, isManager: $0.role == .manager)
        }
        let proposal = DayZeroCommandEngine.propose(message: message, agents: summaries)
        let mappedOps = mapOperations(proposal.operations)

        if !mappedOps.isEmpty, let title = proposal.cardTitle {
            let card = CanvasDecisionCard(
                id: UUID().uuidString,
                prompt: title,
                acceptLabel: "Apply",
                skipLabel: "Skip",
                operations: mappedOps
            )
            state.cards.append(card)
            chatEntries.append(CompanyChatEntry(author: .assistant, text: proposal.reply, cardID: card.id))
        } else {
            chatEntries.append(CompanyChatEntry(author: .assistant, text: proposal.reply))
        }
    }

    private func mapOperations(_ ops: [DayZeroCommandEngine.Operation]) -> [CanvasOperation] {
        ops.compactMap { op in
            switch op {
            case let .addAgent(name, role, reportsTo, instructions):
                let slug = name.lowercased().filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
                let id = slug.count >= 2 ? slug : "agent-\(state.nodes.count + 1)"
                let canvasRole: CanvasRole = role.lowercased().contains("lead") ? .lead : .worker
                return .addAgent(
                    id: id,
                    displayName: name,
                    role: canvasRole,
                    title: role,
                    instructions: instructions,
                    reportsTo: reportsTo,
                    capabilities: [.shell, .web]
                )
            case let .removeAgent(id):
                return .removeAgent(id: id)
            case let .renameAgent(id, newName):
                return .updateDetails(id: id, displayName: newName, title: nil, instructions: nil)
            case let .updateRole(id, newRole):
                return .updateDetails(id: id, displayName: nil, title: newRole, instructions: nil)
            case .switchModel:
                return nil
            }
        }
    }

    // MARK: - Inside-Card Human Teammate Invite Modal (Work Email Only + 3-Step Teams Flow)

    private func humanInviteModal(for node: CanvasNode) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "person.badge.plus")
                    .font(IconMetrics.symbol(18))
                    .foregroundStyle(FleetStyle.text)
                    .frame(width: 36, height: 36)
                    .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text(node.role == .lead ? "Invite human to manage \(node.displayName)'s branch" : "Invite human to join \(node.displayName)'s team")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FleetStyle.text)
                    Text("Requires Founderizer for Teams")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                }
            }

            // Work email ONLY (never ask for their name — teammate sets their own display name on join!)
            VStack(alignment: .leading, spacing: 6) {
                Text("Work email")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(FleetStyle.text)
                TextField("clara@costastudio.com", text: $inviteEmailInput)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .foregroundStyle(FleetStyle.text)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
                    .overlay(
                        RoundedRectangle(cornerRadius: FormMetrics.inner)
                            .strokeBorder(FleetStyle.hairline(0.14), lineWidth: FleetStyle.edgeWidth(contrast))
                    )
                if let inviteError {
                    Text(inviteError)
                        .font(FormMetrics.detail)
                        .foregroundStyle(Color.orange)
                }
            }

            // Calm 3-step explanation of how Teams pairing works
            VStack(alignment: .leading, spacing: 8) {
                Text("How inviting a teammate works")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(FleetStyle.muted)
                inviteStep("1", "Once your team is live, Founderizer sends a confirmation invite email to this address.")
                inviteStep("2", "They open Founderizer on Mac, iPhone, or Windows and set their own display name — no server or AI setup needed.")
                inviteStep("3", "You confirm their one-time 4-digit pairing code in Needs you before they join this branch.")
            }
            .padding(12)
            .background(FleetStyle.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: FormMetrics.inner))

            HStack {
                if node.invitedEmail != nil {
                    Button("Remove invite") {
                        try? state.apply(.clearHumanInvite(agentId: node.id))
                        inviteTarget = nil
                    }
                    .buttonStyle(FleetOutlineButtonStyle())
                }
                Spacer()
                Button("Cancel") { inviteTarget = nil }
                    .buttonStyle(FleetOutlineButtonStyle())
                Button("Save invite") {
                    do {
                        try state.apply(.inviteHuman(agentId: node.id, email: inviteEmailInput))
                        inviteTarget = nil
                    } catch {
                        inviteError = "Enter a valid work email address."
                    }
                }
                .buttonStyle(FleetPrimaryButtonStyle())
            }
        }
        .padding(22)
        .frame(width: 440)
    }

    private func inviteStep(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(FormMetrics.detailTitle)
                .foregroundStyle(FleetStyle.muted)
                .frame(width: 18, height: 18)
                .background(FleetStyle.chrome, in: Circle())
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(FleetStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - In-App Delete Confirmation Modal (`fleetModal`, zero OS dialogs)

    private func deleteConfirmationModal(for node: CanvasNode) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                AgentGlyph(name: node.id, size: 32, dot: false)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remove \(node.displayName)?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FleetStyle.text)
                    Text("Any agents reporting to \(node.displayName) will report to their lead above.")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { deleteTarget = nil }
                    .buttonStyle(FleetOutlineButtonStyle())
                Button("Remove") {
                    try? state.apply(.removeAgent(id: node.id))
                    deleteTarget = nil
                }
                .buttonStyle(FleetDangerButtonStyle())
            }
        }
        .padding(22)
        .frame(width: 380)
    }

    private func bindingForNode(id: String) -> Binding<CanvasNode> {
        Binding(
            get: { state.node(id: id) ?? state.nodes[0] },
            set: { updated in
                if let idx = state.nodes.firstIndex(where: { $0.id == id }) {
                    state.nodes[idx] = updated
                }
            }
        )
    }
}

// MARK: - Zero-Badge Drag-Safe Agent Card with Hover Edit Pencils & Inside-Card Human Invite Icon

private struct CompanyAgentCard: View {
    enum InlineField { case name, title, instructions }

    let node: CanvasNode
    let selected: Bool
    let onOpenModal: () -> Void
    let onSaveInline: (_ name: String?, _ title: String?, _ instructions: String?) -> Void
    let onRequestHumanInvite: () -> Void
    let onRequestDelete: () -> Void

    @State private var hovered = false
    @State private var editing: InlineField?
    @State private var draft = ""
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Top row: Living Avatar + Name + Hover Pencil + Quiet Provider Icon + Delete (non-manager)
            HStack(alignment: .center, spacing: 10) {
                AgentGlyph(name: node.id, size: 30, dot: false)

                VStack(alignment: .leading, spacing: 2) {
                    // Name row (drag-safe at rest; pencil reveals on hover)
                    HStack(spacing: 4) {
                        if editing == .name {
                            inlineTextField { saveEdit() }
                        } else {
                            Text(node.displayName)
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(FleetStyle.text)
                                .lineLimit(1)
                            if hovered {
                                editPencil("Edit name") { beginEdit(.name, initial: node.displayName) }
                            }
                        }
                    }

                    // Role / Title row (drag-safe at rest; pencil reveals on hover)
                    HStack(spacing: 4) {
                        if editing == .title {
                            inlineTextField { saveEdit() }
                        } else {
                            Text(node.title)
                                .font(.system(size: 12))
                                .foregroundStyle(FleetStyle.muted)
                                .lineLimit(1)
                            if hovered {
                                editPencil("Edit role") { beginEdit(.title, initial: node.title) }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if hovered && node.role != .manager {
                    Button { onRequestDelete() } label: {
                        Image(systemName: "trash")
                            .font(IconMetrics.symbol(11))
                            .foregroundStyle(FleetStyle.muted)
                    }
                    .buttonStyle(FleetIconButtonStyle(side: 22))
                    .help("Remove \(node.displayName)")
                } else if let runtime = node.runtime {
                    ProviderIcon(runtime: runtime, provider: nil, size: 13)
                        .opacity(0.75)
                }
            }

            // Instructions excerpt (drag-safe at rest; hover pencil edits inline)
            HStack(alignment: .top, spacing: 4) {
                if editing == .instructions {
                    inlineTextField { saveEdit() }
                } else {
                    Text(node.instructions.isEmpty ? "Add plain-language instructions…" : node.instructions)
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted.opacity(0.88))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if hovered {
                        editPencil("Edit instructions") { beginEdit(.instructions, initial: node.instructions) }
                    }
                }
            }

            // Inside-card human silhouette icon for Worker & Lead cards ONLY (NEVER Manager, V5-M4!)
            if node.mayInviteHuman {
                HStack(spacing: 6) {
                    Button {
                        onRequestHumanInvite()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: node.invitedEmail == nil ? "person.badge.plus" : "person.crop.circle.badge.checkmark")
                                .font(IconMetrics.symbol(11.5))
                                .foregroundStyle(node.invitedEmail == nil ? FleetStyle.muted : FleetStyle.link)
                            if let email = node.invitedEmail {
                                Text(email)
                                    .font(FormMetrics.detail)
                                    .foregroundStyle(FleetStyle.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .background(
                            hovered ? Color.white.opacity(0.06) : Color.clear,
                            in: Capsule(style: .circular)
                        )
                    }
                    .buttonStyle(.plain)
                    .help(node.humanInvitePrompt ?? "Invite human teammate")
                    .accessibilityIdentifier("canvas-human-invite-\(node.id)")

                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(width: CompanyCanvasMetrics.cardWidth, alignment: .leading)
        .frame(minHeight: CompanyCanvasMetrics.cardMinHeight, alignment: .topLeading)
        .background(
            selected ? FleetStyle.lifted : FleetStyle.surface,
            in: RoundedRectangle(cornerRadius: FormMetrics.radius)
        )
        .overlay(
            RoundedRectangle(cornerRadius: FormMetrics.radius)
                .strokeBorder(
                    selected ? FleetStyle.accent.opacity(0.65) : hovered ? FleetStyle.hairline(0.18) : FleetStyle.line,
                    lineWidth: selected ? 1.2 : FleetStyle.edgeWidth(contrast)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: FormMetrics.radius))
        .onHover { hovered = $0 }
        .onTapGesture {
            if editing == nil { onOpenModal() }
        }
        .onExitCommand { editing = nil }
        .accessibilityIdentifier("canvas-node-\(node.id)")
    }

    private func editPencil(_ helpText: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "pencil")
                .font(IconMetrics.symbol(10))
                .foregroundStyle(FleetStyle.muted)
        }
        .buttonStyle(FleetIconButtonStyle(side: 18))
        .help(helpText)
    }

    private func inlineTextField(onCommit: @escaping () -> Void) -> some View {
        TextField("", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(FleetStyle.text)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(FleetStyle.canvas, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(FleetStyle.accent.opacity(0.6), lineWidth: 1))
            .onSubmit { onCommit() }
    }

    private func beginEdit(_ field: InlineField, initial: String) {
        draft = initial
        editing = field
    }

    private func saveEdit() {
        guard let field = editing else { return }
        switch field {
        case .name: onSaveInline(draft, nil, nil)
        case .title: onSaveInline(nil, draft, nil)
        case .instructions: onSaveInline(nil, nil, draft)
        }
        editing = nil
    }
}
