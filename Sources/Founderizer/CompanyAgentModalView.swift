import FleetCore
import SwiftUI

/// Lightweight UI representation of an owner Knowledge document for the Agent Modal's hierarchical view
/// (backed by Hub Wave 2B `visibility: company | subtree | agent` + `V5-M1` `customer_visible`).
struct CompanyKnowledgeDocument: Identifiable, Equatable, Sendable {
    enum Visibility: String, Equatable, Sendable {
        case company
        case subtree
        case agent
    }

    let id: String
    let path: String
    let title: String
    var visibility: Visibility
    /// Anchor agent id when `visibility == .subtree` or `.agent`.
    var anchorID: String?
    /// `V5-M1` customer-session isolation: false by default so internal/company docs never enter customer chats.
    var customerVisible: Bool

    init(
        id: String = UUID().uuidString,
        path: String,
        title: String,
        visibility: Visibility,
        anchorID: String? = nil,
        customerVisible: Bool = false
    ) {
        self.id = id
        self.path = path
        self.title = title
        self.visibility = visibility
        self.anchorID = anchorID
        self.customerVisible = customerVisible
    }
}

/// **Ultra-Minimal Agent Modal** (`DESIGN-v5.md §3`, Wave 2D):
/// calm, spacious, zero-badge `fleetModal` card with 4 focused tabs:
/// 1. **Instructions** (default): plain editable prompt ONLY — zero manual trigger checkboxes, zero "Runs on its own /
///    Ask me first" split, zero Preview button.
/// 2. **Knowledge**: hierarchical inheritance ("From <Company>", "From <Lead>") + assigned files with Lead
///    `Only <Lead>` / `Share with team` toggle, honest `Only <Agent> (+ Manager)` label, and `V5-M1` `Visible to customers`.
/// 3. **Apps & Email**: Gmail / Google Workspace, Company Domain Email (Microsoft 365, Fastmail, Zoho, iCloud, Resend,
///    custom IMAP/SMTP — autonomous sending by default), Google Drive, MCP servers.
/// 4. **AI Model**: single clean selector row opening the scalable searchable grouped `ModelPickerCatalog` (100+ models
///    + guarded Local Model Servers + honest capability notes).
struct CompanyAgentModalView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case instructions = "Instructions"
        case knowledge = "Knowledge"
        case apps = "Apps & Email"
        case model = "AI Model"
        var id: String { rawValue }
    }

    @Binding var node: CanvasNode
    let companyName: String
    let allNodes: [CanvasNode]
    @State private var selectedTab: Tab
    @State private var documents: [CompanyKnowledgeDocument]
    @State private var knowledgeSearch = ""
    @State private var modelSearch = ""
    @State private var modelPickerExpanded: Bool
    @State private var emailConnected: Bool
    @State private var selectedEmailPreset = "Google Workspace"
    @State private var customEmailAddress = ""
    let onDismiss: () -> Void
    let onConnectLocalServer: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    private static let emailPresets = [
        "Google Workspace",
        "Microsoft 365",
        "Fastmail",
        "Zoho Mail",
        "iCloud Mail",
        "Resend",
        "Custom IMAP / SMTP",
    ]

    private static let defaultCatalogEntries: [ModelPickerEntry] = [
        ModelPickerEntry(id: "claude-sonnet", group: .anthropic, displayName: "Claude Sonnet 4.6", runtime: "claude", modelID: "claude-sonnet-4-6"),
        ModelPickerEntry(id: "claude-opus", group: .anthropic, displayName: "Claude Opus 4.5", runtime: "claude", modelID: "claude-opus-4-5"),
        ModelPickerEntry(id: "codex-gpt5", group: .openai, displayName: "Codex · GPT-5.2", runtime: "codex", modelID: "gpt-5.2"),
        ModelPickerEntry(id: "gemini-25-pro", group: .google, displayName: "Gemini 2.5 Pro", runtime: "opencode", accountID: "google", accountTitle: "Google API", modelID: "gemini/gemini-2.5-pro"),
        ModelPickerEntry(id: "grok-4", group: .xai, displayName: "Grok 4", runtime: "grok", accountID: "xai", accountTitle: "xAI API", modelID: "grok-4"),
        ModelPickerEntry(id: "openrouter-auto", group: .openrouter, displayName: "OpenRouter · Auto", runtime: "opencode", accountID: "openrouter", accountTitle: "OpenRouter", modelID: "openrouter/auto"),
        ModelPickerEntry(id: "opencode-go", group: .opencodeGo, displayName: "OpenCode Go", runtime: "opencode", accountID: "opencode-go", accountTitle: "OpenCode Go", modelID: "opencode/default"),
        ModelPickerEntry(id: "ollama-cloud", group: .ollamaCloud, displayName: "Ollama Cloud", runtime: "opencode", accountID: "ollama", accountTitle: "Ollama Cloud", modelID: "ollama/llama3.3"),
        ModelPickerEntry(id: "local-studio", group: .localServer, displayName: "Local Model Server (Private Network)", runtime: "opencode", accountID: "own-local", accountTitle: "Guarded Local Server", modelID: "local/qwen-32b", isLocalServer: true),
    ]

    init(
        node: Binding<CanvasNode>,
        companyName: String,
        allNodes: [CanvasNode],
        initialTab: Tab = .instructions,
        initialModelPickerExpanded: Bool = false,
        initialDocuments: [CompanyKnowledgeDocument]? = nil,
        emailConnected: Bool = false,
        onDismiss: @escaping () -> Void = {},
        onConnectLocalServer: @escaping () -> Void = {}
    ) {
        _node = node
        self.companyName = companyName
        self.allNodes = allNodes
        _selectedTab = State(initialValue: initialTab)
        _modelPickerExpanded = State(initialValue: initialModelPickerExpanded)
        _emailConnected = State(initialValue: emailConnected)
        _documents = State(initialValue: initialDocuments ?? [
            CompanyKnowledgeDocument(path: "company/brand-voice.md", title: "Brand Voice & Tone Guide", visibility: .company),
            CompanyKnowledgeDocument(path: "company/pricing-2026.md", title: "2026 Pricing & Packaging", visibility: .company, customerVisible: true),
            CompanyKnowledgeDocument(path: "sales/enterprise-playbook.md", title: "Sales Discovery Playbook", visibility: .subtree, anchorID: "marco"),
            CompanyKnowledgeDocument(path: "agents/escalation-notes.md", title: "Escalation Contacts", visibility: .agent, anchorID: node.wrappedValue.id),
        ])
        self.onDismiss = onDismiss
        self.onConnectLocalServer = onConnectLocalServer
    }

    var body: some View {
        VStack(spacing: 0) {
            // Modal header
            HStack(spacing: 12) {
                AgentGlyph(name: node.id, size: 34, dot: false)
                    .environment(\.glyphTeam, allNodes.map(\.id))

                VStack(alignment: .leading, spacing: 2) {
                    Text(node.displayName)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(FleetStyle.text)
                    Text(node.title)
                        .font(.system(size: 12.5))
                        .foregroundStyle(FleetStyle.muted)
                }

                Spacer()

                Button { onDismiss() } label: {
                    Image(systemName: "xmark")
                        .font(IconMetrics.symbol(12, weight: .medium))
                        .foregroundStyle(FleetStyle.muted)
                }
                .buttonStyle(FleetIconButtonStyle())
                .accessibilityLabel("Close")
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            // Calm 4-tab bar
            HStack(spacing: 4) {
                ForEach(Tab.allCases) { tab in
                    let active = selectedTab == tab
                    Button { selectedTab = tab } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 12.5, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? FleetStyle.text : FleetStyle.muted)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(
                                active ? FleetStyle.surface : Color.clear,
                                in: RoundedRectangle(cornerRadius: FormMetrics.inner)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("agent-modal-tab-\(tab.rawValue.lowercased())")
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 12)

            Rectangle().fill(FleetStyle.line).frame(height: 1)

            // Active tab body
            ScrollView {
                Group {
                    switch selectedTab {
                    case .instructions: instructionsTab
                    case .knowledge: knowledgeTab
                    case .apps: appsAndEmailTab
                    case .model: aiModelTab
                    }
                }
                .padding(22)
            }
        }
        .background(FleetStyle.canvas)
        .preferredColorScheme(.dark)
    }

    // MARK: - 1. Instructions (Plain Prompt ONLY — No Manual Triggers, No Ask-Me-First, No Preview!)

    private var instructionsTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Instructions")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(FleetStyle.text)
                Text("Describe \(node.displayName)'s responsibilities in plain language. It infers schedules, email wakes, and when to check with you from these instructions and its connected apps.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(FleetStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            TextEditor(text: $node.instructions)
                .scrollContentBackground(.hidden)
                .font(.system(size: 13.5))
                .foregroundStyle(FleetStyle.text)
                .padding(12)
                .frame(minHeight: 240)
                .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
                .overlay(
                    RoundedRectangle(cornerRadius: FormMetrics.radius)
                        .strokeBorder(FleetStyle.hairline(0.12), lineWidth: FleetStyle.edgeWidth(contrast))
                )
                .accessibilityIdentifier("agent-modal-instructions-editor")
        }
    }

    // MARK: - 2. Hierarchical Knowledge (Inherited + Assigned + Share with Team + V5-M1 customer_visible)

    private var ancestorIDs: [String] {
        var ids: [String] = []
        var cursor = node.reportsTo
        var seen: Set<String> = [node.id]
        while let curr = cursor, seen.insert(curr).inserted {
            ids.append(curr)
            cursor = allNodes.first(where: { $0.id == curr })?.reportsTo
        }
        return ids
    }

    private var knowledgeTab: some View {
        let query = knowledgeSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = documents.filter {
            query.isEmpty || $0.title.lowercased().contains(query) || $0.path.lowercased().contains(query)
        }
        let companyDocs = filtered.filter { $0.visibility == .company }
        let inheritedSubtreeDocs = filtered.filter { doc in
            doc.visibility == .subtree && doc.anchorID.map { ancestorIDs.contains($0) } == true
        }
        let ownDocs = filtered.filter { doc in
            (doc.visibility == .agent || doc.visibility == .subtree) && doc.anchorID == node.id
        }

        return VStack(alignment: .leading, spacing: 18) {
            // Search Knowledge (backed by Hub FTS5 Wave 5C)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(IconMetrics.symbol(12))
                    .foregroundStyle(FleetStyle.muted)
                TextField("Search Knowledge files…", text: $knowledgeSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(FleetStyle.text)
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
            .overlay(
                RoundedRectangle(cornerRadius: FormMetrics.inner)
                    .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
            )

            // Inherited from Company
            if !companyDocs.isEmpty {
                knowledgeGroup(title: "Inherited from \(companyName)") {
                    ForEach(companyDocs) { doc in
                        knowledgeRow(doc: doc, inherited: true, sourceLabel: companyName)
                    }
                }
            }

            // Inherited from Lead Ancestors
            if !inheritedSubtreeDocs.isEmpty {
                let leadName = allNodes.first(where: { $0.id == inheritedSubtreeDocs.first?.anchorID })?.displayName ?? "Lead"
                knowledgeGroup(title: "Inherited from \(leadName)") {
                    ForEach(inheritedSubtreeDocs) { doc in
                        knowledgeRow(doc: doc, inherited: true, sourceLabel: leadName)
                    }
                }
            }

            // Assigned directly to this Agent
            knowledgeGroup(title: "Assigned to \(node.displayName)") {
                if ownDocs.isEmpty {
                    Text("No private documents assigned to \(node.displayName) yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(FleetStyle.muted)
                        .padding(14)
                } else {
                    ForEach(ownDocs) { doc in
                        knowledgeRow(doc: doc, inherited: false, sourceLabel: nil)
                    }
                }
            }

            Button {
                let nextIdx = documents.count + 1
                documents.append(CompanyKnowledgeDocument(
                    path: "agents/\(node.id)-guide-\(nextIdx).md",
                    title: "\(node.displayName) Reference \(nextIdx)",
                    visibility: .agent,
                    anchorID: node.id,
                    customerVisible: false
                ))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(IconMetrics.symbol(11.5, weight: .semibold))
                    Text("Add or pick from Knowledge")
                        .font(.system(size: 12.5, weight: .medium))
                }
            }
            .buttonStyle(FleetOutlineButtonStyle())
        }
    }

    private func knowledgeGroup<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FleetStyle.muted)
            VStack(spacing: 0) {
                content()
            }
            .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
            .overlay(
                RoundedRectangle(cornerRadius: FormMetrics.radius)
                    .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
            )
        }
    }

    private func knowledgeRow(doc: CompanyKnowledgeDocument, inherited: Bool, sourceLabel: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text")
                .font(IconMetrics.symbol(13))
                .foregroundStyle(FleetStyle.muted)

            VStack(alignment: .leading, spacing: 2) {
                Text(doc.title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FleetStyle.text)
                if inherited, let sourceLabel {
                    Text("Read-only via \(sourceLabel)")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                } else if doc.visibility == .subtree {
                    Text("Shared with \(node.displayName) and everyone underneath")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                } else {
                    // Honest disclosure per DESIGN-v5 §3 (Manager reads owner files)
                    Text("Only \(node.displayName) (+ Manager)")
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                }
            }

            Spacer()

            if !inherited, let idx = documents.firstIndex(where: { $0.id == doc.id }) {
                if node.role == .lead {
                    Button(documents[idx].visibility == .subtree ? "Share with team" : "Only \(node.displayName)") {
                        documents[idx].visibility = documents[idx].visibility == .subtree ? .agent : .subtree
                    }
                    .buttonStyle(FleetOutlineButtonStyle())
                }
                Toggle("Customers", isOn: $documents[idx].customerVisible)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .help(documents[idx].customerVisible
                          ? "Visible in customer conversations"
                          : "Internal only — never shared in customer conversations")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - 3. Apps & Autonomous Email (Zero Forced Drafts, Zero Domain Walls)

    private var appsAndEmailTab: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Company Email")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(FleetStyle.text)
                Text("\(node.displayName) can read incoming mail and reply autonomously using your domain. High-stakes actions or new external contacts still follow your rules.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(FleetStyle.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "envelope")
                        .font(IconMetrics.symbol(15))
                        .foregroundStyle(FleetStyle.text)
                        .frame(width: 30, height: 30)
                        .background(FleetStyle.chrome, in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(selectedEmailPreset)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(FleetStyle.text)
                        Text(emailConnected ? "Connected · Inbound wake active" : "Choose your company email provider")
                            .font(.system(size: 12))
                            .foregroundStyle(FleetStyle.muted)
                    }

                    Spacer()

                    Picker("Provider", selection: $selectedEmailPreset) {
                        ForEach(Self.emailPresets, id: \.self) { preset in
                            Text(preset).tag(preset)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170)
                }

                HStack(spacing: 10) {
                    TextField("\(node.id)@costastudio.com", text: $customEmailAddress)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(FleetStyle.text)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(FleetStyle.canvas, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
                        .overlay(
                            RoundedRectangle(cornerRadius: FormMetrics.inner)
                                .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
                        )

                    Button(emailConnected ? "Connected" : "Connect email") {
                        emailConnected.toggle()
                    }
                    .buttonStyle(FleetOutlineButtonStyle())
                }
            }
            .padding(14)
            .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
            .overlay(
                RoundedRectangle(cornerRadius: FormMetrics.radius)
                    .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
            )

            // Additional Connected Tools
            VStack(spacing: 0) {
                toolRow(symbol: "folder", title: "Google Drive", detail: "Read and update shared company folders")
                Divider().overlay(FleetStyle.line)
                toolRow(symbol: "puzzlepiece.extension", title: "MCP Tools", detail: "Connect custom internal tools or CRM servers")
            }
            .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
            .overlay(
                RoundedRectangle(cornerRadius: FormMetrics.radius)
                    .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
            )
        }
    }

    private func toolRow(symbol: String, title: String, detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(IconMetrics.symbol(14))
                .foregroundStyle(FleetStyle.muted)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(FleetStyle.text)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(FleetStyle.muted)
            }
            Spacer()
            Button("Configure") {}
                .buttonStyle(FleetOutlineButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    // MARK: - 4. Scalable Searchable Grouped AI Model Picker (+ Local Model Servers!)

    private var blockersByRuntime: [String: [String]] {
        var blockers: [String: [String]] = [:]
        if node.role == .manager {
            // Honest capability notice: OpenCode Manager awaits OPENCODE_DB continuation export
            blockers["opencode"] = ["manager_not_supported"]
        }
        if node.capabilities.contains(.browser) {
            blockers["grok"] = ["browser_not_supported"]
            blockers["opencode"] = ["browser_not_supported"]
        }
        if !node.capabilities.contains(.shell) {
            blockers["grok"] = ["shell_off_not_supported"]
            blockers["opencode"] = ["shell_off_not_supported"]
        }
        return blockers
    }

    private static func modelProvider(for entry: ModelPickerEntry) -> ModelProvider? {
        switch entry.group {
        case .google: .gemini
        case .xai: .grok
        case .openrouter: .openRouter
        case .opencodeGo: .openCodeGo
        case .ollamaCloud: .ollamaCloud
        case .localServer: .own
        case .anthropic, .openai: nil
        }
    }

    private var aiModelTab: some View {
        let currentRuntime = node.runtime ?? "claude"
        let currentEntry = Self.defaultCatalogEntries.first {
            $0.runtime == currentRuntime && ($0.modelID == node.model || node.model == nil)
        } ?? Self.defaultCatalogEntries[0]

        let sections = ModelPickerCatalog.sections(
            entries: Self.defaultCatalogEntries,
            query: modelSearch,
            currentRuntime: currentRuntime,
            currentAccountID: node.account,
            currentModelID: node.model ?? currentEntry.modelID,
            blockersByRuntime: blockersByRuntime
        )

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("AI Model")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(FleetStyle.text)
                Text("Switch providers anytime without losing \(node.displayName)'s instructions, knowledge, or memory.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(FleetStyle.muted)
            }

            // Clean single Model selector row (replaces unscalable 6-card grid!)
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    modelPickerExpanded.toggle()
                }
            } label: {
                HStack(spacing: 10) {
                    ProviderIcon(runtime: currentEntry.runtime, provider: Self.modelProvider(for: currentEntry), size: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(currentEntry.displayName)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(FleetStyle.text)
                        Text(currentEntry.group.rawValue)
                            .font(FormMetrics.detail)
                            .foregroundStyle(FleetStyle.muted)
                    }
                    Spacer()
                    Image(systemName: modelPickerExpanded ? "chevron.up" : "chevron.down")
                        .font(IconMetrics.symbol(11, weight: .medium))
                        .foregroundStyle(FleetStyle.muted)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
                .overlay(
                    RoundedRectangle(cornerRadius: FormMetrics.radius)
                        .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent-modal-model-row")

            if modelPickerExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    // Search bar scaling cleanly to 100+ models
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(IconMetrics.symbol(12))
                            .foregroundStyle(FleetStyle.muted)
                        TextField("Search models or providers…", text: $modelSearch)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(FleetStyle.text)
                            .accessibilityIdentifier("agent-modal-model-search")
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(FleetStyle.canvas, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
                    .overlay(
                        RoundedRectangle(cornerRadius: FormMetrics.inner)
                            .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
                    )

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(sections) { section in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(section.group.rawValue)
                                        .font(FormMetrics.detailTitle)
                                        .foregroundStyle(FleetStyle.muted)
                                        .padding(.horizontal, 6)

                                    ForEach(section.rows) { row in
                                        Button {
                                            guard row.isAvailable else { return }
                                            node.runtime = row.entry.runtime
                                            node.account = row.entry.accountID
                                            node.model = row.entry.modelID
                                        } label: {
                                            HStack(spacing: 10) {
                                                ProviderIcon(runtime: row.entry.runtime, provider: Self.modelProvider(for: row.entry), size: 14)
                                                    .opacity(row.isAvailable ? 1 : 0.45)
                                                VStack(alignment: .leading, spacing: 1) {
                                                    Text(row.entry.displayName)
                                                        .font(.system(size: 13, weight: row.isCurrent ? .semibold : .regular))
                                                        .foregroundStyle(row.isAvailable ? FleetStyle.text : FleetStyle.muted)
                                                    if let reason = row.unavailableReason {
                                                        Text(reason)
                                                            .font(FormMetrics.detail)
                                                            .foregroundStyle(FleetStyle.muted)
                                                    }
                                                }
                                                Spacer()
                                                if row.isCurrent {
                                                    Image(systemName: "checkmark")
                                                        .font(IconMetrics.symbol(11, weight: .semibold))
                                                        .foregroundStyle(FleetStyle.link)
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                        }
                                        .buttonStyle(FleetRowButtonStyle())
                                        .disabled(!row.isAvailable)
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 270)

                    Rectangle().fill(FleetStyle.line).frame(height: 1)

                    Button {
                        onConnectLocalServer()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(IconMetrics.symbol(11, weight: .semibold))
                            Text("Connect local model server")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                    }
                    .buttonStyle(FleetOutlineButtonStyle())
                }
                .padding(14)
                .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
                .overlay(
                    RoundedRectangle(cornerRadius: FormMetrics.radius)
                        .strokeBorder(FleetStyle.line, lineWidth: FleetStyle.edgeWidth(contrast))
                )
            }
        }
    }
}
