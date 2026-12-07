import Foundation

/// Pure, deterministic state engine for the Living Company Canvas (Track A · Wave 2C).
///
/// Drives Day-0 onboarding templates, zero-cut `AgentCreation` morph coordinates, drag-and-drop canvas
/// coordinates (compatible with Hub `GET/POST /ui/company/layout`), drag-safe inline edits, interactive
/// Decision Cards from the nameless always-on chat, zoom bounds, and hybrid human+AI Teams email
/// placeholders (`V5-M4`: never on the Manager).
public struct CanvasPoint: Equatable, Hashable, Codable, Sendable {
    public static let coordinateLimit: Double = 100_000

    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var isValid: Bool {
        x.isFinite && y.isFinite && abs(x) <= Self.coordinateLimit && abs(y) <= Self.coordinateLimit
    }
}

public enum CanvasRole: String, Equatable, Hashable, Codable, Sendable {
    case manager
    case lead
    case worker
}

public enum CanvasCapability: String, Equatable, Hashable, Codable, Sendable, CaseIterable {
    case shell
    case web
    case browser
}

public struct CanvasNode: Equatable, Hashable, Codable, Identifiable, Sendable {
    public var id: String
    public var displayName: String
    public var role: CanvasRole
    public var title: String
    public var instructions: String
    public var reportsTo: String?
    public var capabilities: [CanvasCapability]
    public var position: CanvasPoint?
    /// Pending teammate work email for Founderizer for Teams (`V5-M4`: always nil on Manager).
    public var invitedEmail: String?
    public var runtime: String?
    public var account: String?
    public var model: String?

    public init(
        id: String,
        displayName: String,
        role: CanvasRole,
        title: String,
        instructions: String = "",
        reportsTo: String? = nil,
        capabilities: [CanvasCapability] = [.shell, .web],
        position: CanvasPoint? = nil,
        invitedEmail: String? = nil,
        runtime: String? = nil,
        account: String? = nil,
        model: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.role = role
        self.title = title
        self.instructions = instructions
        self.reportsTo = reportsTo
        self.capabilities = capabilities
        self.position = position
        self.invitedEmail = invitedEmail
        self.runtime = runtime
        self.account = account
        self.model = model
    }

    public var mayInviteHuman: Bool {
        role != .manager
    }

    public var humanInvitePrompt: String? {
        switch role {
        case .manager: return nil
        case .lead: return "Invite human to manage branch"
        case .worker: return "Invite human to join this team"
        }
    }
}

public enum CanvasOperationError: Error, Equatable, Sendable {
    case invalidAgentID
    case duplicateAgentID
    case agentNotFound(String)
    case cannotRemoveManager
    case cannotReparentManager
    case invalidParent(String)
    case reparentCycle
    case invalidCoordinate
    case managerCannotInviteHuman
    case invalidEmail
    case emptyDisplayName
    case emptyTitle
    case cardNotFound(String)
    case cardNotPending(String)
}

public enum CanvasOperation: Equatable, Codable, Sendable {
    case addAgent(
        id: String,
        displayName: String,
        role: CanvasRole,
        title: String,
        instructions: String,
        reportsTo: String?,
        capabilities: [CanvasCapability]
    )
    case updateDetails(id: String, displayName: String?, title: String?, instructions: String?)
    case removeAgent(id: String)
    case reparentAgent(id: String, reportsTo: String)
    case moveAgent(id: String, to: CanvasPoint?)
    case inviteHuman(agentId: String, email: String)
    case clearHumanInvite(agentId: String)
}

public enum CanvasCardStatus: String, Equatable, Codable, Sendable {
    case pending
    case accepted
    case skipped
}

/// Interactive Decision Card rendered inside the nameless always-on chat stream.
public struct CanvasDecisionCard: Equatable, Codable, Identifiable, Sendable {
    public var id: String
    public var prompt: String
    public var acceptLabel: String
    public var skipLabel: String
    public var operations: [CanvasOperation]
    public var status: CanvasCardStatus

    public init(
        id: String,
        prompt: String,
        acceptLabel: String = "Apply",
        skipLabel: String = "Skip",
        operations: [CanvasOperation],
        status: CanvasCardStatus = .pending
    ) {
        self.id = id
        self.prompt = prompt
        self.acceptLabel = acceptLabel
        self.skipLabel = skipLabel
        self.operations = operations
        self.status = status
    }
}

public enum CompanyTemplate: String, CaseIterable, Equatable, Sendable {
    case agency
    case saas
    case ecommerce
    case services
    case blank

    public var label: String {
        switch self {
        case .agency: return "Agency & Studio"
        case .saas: return "Software & SaaS"
        case .ecommerce: return "E-Commerce & Retail"
        case .services: return "Operations & Services"
        case .blank: return "Start Blank"
        }
    }

    public func makeNodes() -> [CanvasNode] {
        let juno = CanvasNode(
            id: "manager",
            displayName: "Juno",
            role: .manager,
            title: "Fleet Manager",
            instructions: "Coordinate the team, keep priorities clear, and escalate high-stakes decisions.",
            reportsTo: nil,
            capabilities: [.shell, .web]
        )
        switch self {
        case .blank:
            return [juno]
        case .agency:
            return [
                juno,
                CanvasNode(
                    id: "marco", displayName: "Marco", role: .lead, title: "Sales Lead",
                    instructions: "Qualify inbound leads, keep pipeline notes crisp, and draft tailored proposals.",
                    reportsTo: "manager", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "sofia", displayName: "Sofía", role: .worker, title: "Client Proposals",
                    instructions: "Prepare scope documents and follow up on open quotes using company pricing guides.",
                    reportsTo: "marco", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "iris", displayName: "Iris", role: .worker, title: "Front Desk & Inbox",
                    instructions: "Answer routine customer questions quickly and route complex requests to the right lead.",
                    reportsTo: "manager", capabilities: []
                ),
            ]
        case .saas:
            return [
                juno,
                CanvasNode(
                    id: "marco", displayName: "Marco", role: .lead, title: "Engineering Lead",
                    instructions: "Triage bug reports, review pull requests, and coordinate releases.",
                    reportsTo: "manager", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "leo", displayName: "Leo", role: .worker, title: "Product Engineer",
                    instructions: "Implement well-tested fixes and ship small incremental improvements.",
                    reportsTo: "marco", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "clara", displayName: "Clara", role: .worker, title: "Customer Support",
                    instructions: "Resolve customer tickets clearly and escalate confirmed bugs to engineering.",
                    reportsTo: "manager", capabilities: []
                ),
            ]
        case .ecommerce:
            return [
                juno,
                CanvasNode(
                    id: "iris", displayName: "Iris", role: .lead, title: "Customer Experience Lead",
                    instructions: "Monitor order issues, refunds, and shipping updates across every customer channel.",
                    reportsTo: "manager", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "clara", displayName: "Clara", role: .worker, title: "Order Support",
                    instructions: "Answer order status and return questions promptly following store policy.",
                    reportsTo: "iris", capabilities: []
                ),
                CanvasNode(
                    id: "leo", displayName: "Leo", role: .worker, title: "Catalog & Operations",
                    instructions: "Audit product listings, supplier restocks, and daily inventory alerts.",
                    reportsTo: "manager", capabilities: [.shell, .web]
                ),
            ]
        case .services:
            return [
                juno,
                CanvasNode(
                    id: "marco", displayName: "Marco", role: .lead, title: "Operations Lead",
                    instructions: "Track client deliverables, schedules, and weekly team priorities.",
                    reportsTo: "manager", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "sofia", displayName: "Sofía", role: .worker, title: "Admin & Finance",
                    instructions: "Keep invoices organized, verify vendor bills, and prepare weekly summaries.",
                    reportsTo: "marco", capabilities: [.shell, .web]
                ),
                CanvasNode(
                    id: "iris", displayName: "Iris", role: .worker, title: "Client Intake",
                    instructions: "Welcome new inquiries, collect required details, and schedule follow-ups.",
                    reportsTo: "manager", capabilities: []
                ),
            ]
        }
    }
}

public struct CompanyCanvasState: Equatable, Codable, Sendable {
    public static let minZoom: Double = 0.4
    public static let maxZoom: Double = 2.0
    public static let zoomStep: Double = 0.15

    public var companyName: String
    public var websiteHost: String?
    public var nodes: [CanvasNode]
    public var zoom: Double
    public var cards: [CanvasDecisionCard]

    public init(
        companyName: String,
        websiteHost: String? = nil,
        template: CompanyTemplate = .agency
    ) {
        self.companyName = companyName
        self.websiteHost = websiteHost
        self.nodes = template.makeNodes()
        self.zoom = 1.0
        self.cards = []
    }

    public init(
        companyName: String,
        websiteHost: String? = nil,
        nodes: [CanvasNode],
        zoom: Double = 1.0,
        cards: [CanvasDecisionCard] = []
    ) {
        self.companyName = companyName
        self.websiteHost = websiteHost
        self.nodes = nodes
        self.zoom = Self.clampZoom(zoom)
        self.cards = cards
    }

    public static func clampZoom(_ value: Double) -> Double {
        guard value.isFinite else { return 1.0 }
        return min(maxZoom, max(minZoom, value))
    }

    public mutating func setZoom(_ value: Double) {
        zoom = Self.clampZoom(value)
    }

    public mutating func zoomIn() {
        setZoom(zoom + Self.zoomStep)
    }

    public mutating func zoomOut() {
        setZoom(zoom - Self.zoomStep)
    }

    public var managerID: String {
        nodes.first(where: { $0.role == .manager })?.id ?? "manager"
    }

    public func node(id: String) -> CanvasNode? {
        nodes.first(where: { $0.id == id })
    }

    /// Apply one typed canvas operation with full invariant checking.
    public mutating func apply(_ operation: CanvasOperation) throws {
        switch operation {
        case let .addAgent(rawID, rawDisplayName, role, rawTitle, instructions, reportsTo, capabilities):
            let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isValidAgentID(id), role != .manager else {
                throw CanvasOperationError.invalidAgentID
            }
            guard !nodes.contains(where: { $0.id == id }) else {
                throw CanvasOperationError.duplicateAgentID
            }
            let displayName = rawDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !displayName.isEmpty else { throw CanvasOperationError.emptyDisplayName }
            guard !title.isEmpty else { throw CanvasOperationError.emptyTitle }
            let parentID = reportsTo ?? managerID
            guard let parent = node(id: parentID), parent.role == .manager || parent.role == .lead else {
                throw CanvasOperationError.invalidParent(parentID)
            }
            nodes.append(CanvasNode(
                id: id,
                displayName: displayName,
                role: role,
                title: title,
                instructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines),
                reportsTo: parentID,
                capabilities: capabilities
            ))

        case let .updateDetails(id, displayName, title, instructions):
            guard let idx = nodes.firstIndex(where: { $0.id == id }) else {
                throw CanvasOperationError.agentNotFound(id)
            }
            if let displayName {
                let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CanvasOperationError.emptyDisplayName }
                nodes[idx].displayName = trimmed
            }
            if let title {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CanvasOperationError.emptyTitle }
                nodes[idx].title = trimmed
            }
            if let instructions {
                nodes[idx].instructions = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            }

        case let .removeAgent(id):
            guard let idx = nodes.firstIndex(where: { $0.id == id }) else {
                throw CanvasOperationError.agentNotFound(id)
            }
            let target = nodes[idx]
            guard target.role != .manager else {
                throw CanvasOperationError.cannotRemoveManager
            }
            let fallbackParent = target.reportsTo ?? managerID
            nodes.remove(at: idx)
            for i in nodes.indices where nodes[i].reportsTo == id {
                nodes[i].reportsTo = fallbackParent
            }

        case let .reparentAgent(id, newParentID):
            guard let idx = nodes.firstIndex(where: { $0.id == id }) else {
                throw CanvasOperationError.agentNotFound(id)
            }
            guard nodes[idx].role != .manager else {
                throw CanvasOperationError.cannotReparentManager
            }
            guard newParentID != id else {
                throw CanvasOperationError.reparentCycle
            }
            guard let parent = node(id: newParentID), parent.role == .manager || parent.role == .lead else {
                throw CanvasOperationError.invalidParent(newParentID)
            }
            if wouldCycle(child: id, newParent: newParentID) {
                throw CanvasOperationError.reparentCycle
            }
            nodes[idx].reportsTo = newParentID

        case let .moveAgent(id, point):
            guard let idx = nodes.firstIndex(where: { $0.id == id }) else {
                throw CanvasOperationError.agentNotFound(id)
            }
            if let point, !point.isValid {
                throw CanvasOperationError.invalidCoordinate
            }
            nodes[idx].position = point

        case let .inviteHuman(agentId, rawEmail):
            guard let idx = nodes.firstIndex(where: { $0.id == agentId }) else {
                throw CanvasOperationError.agentNotFound(agentId)
            }
            guard nodes[idx].mayInviteHuman else {
                throw CanvasOperationError.managerCannotInviteHuman
            }
            let email = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard Self.isValidEmail(email) else {
                throw CanvasOperationError.invalidEmail
            }
            nodes[idx].invitedEmail = email

        case let .clearHumanInvite(agentId):
            guard let idx = nodes.firstIndex(where: { $0.id == agentId }) else {
                throw CanvasOperationError.agentNotFound(agentId)
            }
            nodes[idx].invitedEmail = nil
        }
    }

    /// Atomically applies a batch of operations (all succeed or state remains unchanged).
    public mutating func applyAll(_ operations: [CanvasOperation]) throws {
        var copy = self
        for op in operations {
            try copy.apply(op)
        }
        self = copy
    }

    public mutating func acceptCard(id: String) throws {
        guard let idx = cards.firstIndex(where: { $0.id == id }) else {
            throw CanvasOperationError.cardNotFound(id)
        }
        guard cards[idx].status == .pending else {
            throw CanvasOperationError.cardNotPending(id)
        }
        try applyAll(cards[idx].operations)
        cards[idx].status = .accepted
    }

    public mutating func skipCard(id: String) throws {
        guard let idx = cards.firstIndex(where: { $0.id == id }) else {
            throw CanvasOperationError.cardNotFound(id)
        }
        guard cards[idx].status == .pending else {
            throw CanvasOperationError.cardNotPending(id)
        }
        cards[idx].status = .skipped
    }

    /// Deterministic tree coordinates used both by the `AgentCreation` morph animation and by auto-layout,
    /// guaranteeing zero jump/cut when the loading choreography transforms into the live interactive Canvas.
    public func morphCoordinates(
        canvasWidth: Double = 960,
        canvasHeight: Double = 640,
        cardWidth: Double = 224,
        horizontalGap: Double = 44,
        verticalStep: Double = 176
    ) -> [String: CanvasPoint] {
        guard !nodes.isEmpty else { return [:] }
        let rootID = managerID
        var children: [String: [String]] = [:]
        let known = Set(nodes.map(\.id))
        for n in nodes where n.id != rootID {
            let parent = (n.reportsTo.flatMap { known.contains($0) ? $0 : nil }) ?? rootID
            children[parent, default: []].append(n.id)
        }
        var depthOf: [String: Int] = [:]
        var levels: [[String]] = []
        var queue: [(String, Int)] = [(rootID, 0)]
        var visited: Set<String> = [rootID]
        while !queue.isEmpty {
            let (curr, d) = queue.removeFirst()
            depthOf[curr] = d
            while levels.count <= d { levels.append([]) }
            levels[d].append(curr)
            for child in children[curr] ?? [] where !visited.contains(child) {
                visited.insert(child)
                queue.append((child, d + 1))
            }
        }
        // Any detached nodes land cleanly on level 1.
        for n in nodes where !visited.contains(n.id) {
            while levels.count <= 1 { levels.append([]) }
            levels[1].append(n.id)
        }

        let totalHeight = Double(max(1, levels.count - 1)) * verticalStep
        let startY = max(72.0, (canvasHeight - totalHeight) / 2.0)
        var out: [String: CanvasPoint] = [:]
        for (levelIdx, ids) in levels.enumerated() {
            let count = ids.count
            let rowWidth = Double(count) * cardWidth + Double(max(0, count - 1)) * horizontalGap
            let startX = (canvasWidth - rowWidth) / 2.0 + cardWidth / 2.0
            let y = startY + Double(levelIdx) * verticalStep
            for (colIdx, id) in ids.enumerated() {
                if let manual = node(id: id)?.position, manual.isValid {
                    out[id] = manual
                } else {
                    let x = startX + Double(colIdx) * (cardWidth + horizontalGap)
                    out[id] = CanvasPoint(x: x, y: y)
                }
            }
        }
        return out
    }

    /// Manual positions dictionary ready for Hub `POST /ui/company/layout`.
    public func payloadPositions() -> [String: CanvasPoint] {
        var out: [String: CanvasPoint] = [:]
        for n in nodes {
            if let p = n.position, p.isValid {
                out[n.id] = p
            }
        }
        return out
    }

    private func wouldCycle(child: String, newParent: String) -> Bool {
        var cursor: String? = newParent
        var seen: Set<String> = []
        while let curr = cursor {
            if curr == child { return true }
            if !seen.insert(curr).inserted { return true }
            cursor = node(id: curr)?.reportsTo
        }
        return false
    }

    public static func isValidAgentID(_ id: String) -> Bool {
        guard id.count >= 2 && id.count <= 31 else { return false }
        guard id != "owner" && id != "hub" && id != "manager" else { return false }
        let scalars = Array(id.unicodeScalars)
        guard let first = scalars.first, first >= "a" && first <= "z" else { return false }
        return scalars.allSatisfy { s in
            (s >= "a" && s <= "z") || (s >= "0" && s <= "9") || s == "-"
        }
    }

    public static func isValidEmail(_ email: String) -> Bool {
        guard email.count >= 5 && email.count <= 254 else { return false }
        guard !email.contains(where: { $0.isWhitespace || $0.isNewline }) else { return false }
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains(".") else { return false }
        let domainLabels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        return domainLabels.count >= 2 && domainLabels.allSatisfy { !$0.isEmpty }
    }
}

/// Safe public-website URL parser for Day-0 company lookup (`V4-M10`).
///
/// Refuses `.local`, `localhost`, single-label LAN names, RFC 1918 private IPs, loopback, link-local,
/// CGNAT/Tailscale (`100.64.0.0/10`), and private IPv6 ranges so Day-0 lookup never triggers macOS Local
/// Network dialogs or SSRF into internal hosts.
public enum SafeWebsiteURL {
    public static func parse(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace }) else { return nil }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let comps = URLComponents(string: candidate),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              comps.user == nil, comps.password == nil,
              let rawHost = comps.host?.lowercased(),
              !rawHost.isEmpty else {
            return nil
        }
        let host = rawHost.hasSuffix(".") ? String(rawHost.dropLast()) : rawHost
        guard !isBlockedHost(host) else { return nil }
        return comps.url
    }

    public static func isBlockedHost(_ rawHost: String) -> Bool {
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        if host.isEmpty || host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local")
            || host.hasSuffix(".internal") || host.hasSuffix(".home.arpa") {
            return true
        }
        if let v4 = parseIPv4(host) {
            return isPrivateOrLocalIPv4(v4)
        }
        if host.contains(":") {
            // Block all raw IPv6 literals for website lookup (loopback, ULA, link-local, IPv4-mapped).
            return true
        }
        // Public DNS domain requires at least two non-empty labels.
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return true }
        return false
    }

    private static func parseIPv4(_ host: String) -> (UInt8, UInt8, UInt8, UInt8)? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var bytes: [UInt8] = []
        for p in parts {
            guard let val = UInt8(p) else { return nil }
            bytes.append(val)
        }
        return (bytes[0], bytes[1], bytes[2], bytes[3])
    }

    private static func isPrivateOrLocalIPv4(_ ip: (UInt8, UInt8, UInt8, UInt8)) -> Bool {
        let (a, b, _, _) = ip
        if a == 0 || a == 10 || a == 127 { return true }                       // unspecified, 10/8, loopback
        if a == 169 && b == 254 { return true }                                 // link-local / cloud metadata
        if a == 172 && (16...31).contains(b) { return true }                    // 172.16/12
        if a == 192 && b == 168 { return true }                                 // 192.168/16
        if a == 100 && (64...127).contains(b) { return true }                   // CGNAT / Tailscale 100.64/10
        if a >= 224 { return true }                                             // multicast & reserved
        return false
    }
}
