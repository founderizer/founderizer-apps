import Foundation

/// **Hub JSON Wire Contracts for the Living Company Canvas, Hierarchical Knowledge, Assistant Proposals, and
/// Multi-Runtime Switching** (Waves 2A, 2B, 2E, 3A, 5C):
/// pure `Codable` request/response payloads matching `hub.py` byte-for-byte, with zero networking side effects so
/// every route can be tested deterministically in `FleetCoreTests` and reused identically across macOS and iOS.
public enum CompanyHubFeatures {
    public static let layout = "company_layout"
    public static let knowledgeHierarchy = "knowledge_hierarchy"
    public static let knowledgeFTS = "knowledge_fts"
    public static let assistant = "company_assistant"
    public static let runtimeSwitchMulti = "runtime_switch_multi"
    public static let osUpdatesGate = "os_updates_gate"
    public static let frontDeskGmail = "frontdesk_gmail"
}

// MARK: - Wave 2A: GET/POST /ui/company/layout

public struct PersistedCanvasPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let updated: Double?

    public init(x: Double, y: Double, updated: Double? = nil) {
        self.x = x
        self.y = y
        self.updated = updated
    }
}

public struct CompanyLayoutResponse: Codable, Equatable, Sendable {
    public let db: String?
    public let positions: [String: PersistedCanvasPoint]

    public init(db: String? = nil, positions: [String: PersistedCanvasPoint]) {
        self.db = db
        self.positions = positions
    }
}

/// Encodes `POST /ui/company/layout` preserving explicit JSON `null` values when clearing an agent's pinned position.
public struct CompanyLayoutUpdatePayload: Equatable, Sendable {
    public let positions: [String: PersistedCanvasPoint?]
    public let reset: Bool

    public init(positions: [String: PersistedCanvasPoint?] = [:], reset: Bool = false) {
        self.positions = positions
        self.reset = reset
    }

    public func jsonData() throws -> Data {
        var root: [String: Any] = ["reset": reset]
        var map: [String: Any] = [:]
        for (agent, point) in positions {
            if let point {
                map[agent] = ["x": point.x, "y": point.y]
            } else {
                map[agent] = NSNull()
            }
        }
        if !positions.isEmpty || !reset {
            root["positions"] = map
        }
        return try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    public static func layoutPath(db: String?) -> String {
        guard let db, !db.isEmpty,
              let encoded = db.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return "/ui/company/layout"
        }
        return "/ui/company/layout?db=\(encoded)"
    }
}

// MARK: - Wave 2B: POST /ui/knowledge/access (Hierarchical Inheritance + V5-M1 customer_visible)

public struct KnowledgeAccessUpdate: Codable, Equatable, Sendable {
    public enum Visibility: String, Codable, Equatable, Sendable {
        case company
        case subtree
        case agent
    }

    public let path: String
    public let visibility: Visibility
    public let anchors: [String]?
    public let customer_visible: Bool?

    public init(
        path: String,
        visibility: Visibility,
        anchors: [String]? = nil,
        customerVisible: Bool? = nil
    ) {
        self.path = path
        self.visibility = visibility
        self.anchors = anchors
        self.customer_visible = customerVisible
    }
}

// MARK: - Wave 2E: GET /ui/company/templates & POST /ui/company/assistant/propose

public struct CompanyAssistantProposeRequest: Codable, Equatable, Sendable {
    public let message: String
    public let company_name: String?
    public let website: String?

    public init(message: String, companyName: String? = nil, website: String? = nil) {
        self.message = message
        self.company_name = companyName
        self.website = website
    }

    public static let templatesPath = "/ui/company/templates"
    public static let proposePath = "/ui/company/assistant/propose"
}

public struct CompanyAssistantProposeResponse: Codable, Equatable, Sendable {
    public let ok: Bool
    public let reply: String
    public let refused_secret: Bool?

    public init(ok: Bool, reply: String, refusedSecret: Bool? = nil) {
        self.ok = ok
        self.reply = reply
        self.refused_secret = refusedSecret
    }
}

// MARK: - Wave 3A: GET /ui/team per-agent switch_targets readiness map

public struct RuntimeSwitchTargetStatus: Codable, Equatable, Sendable {
    public let ready: Bool
    public let blockers: [String]
    public let missing: [String]

    public init(ready: Bool, blockers: [String] = [], missing: [String] = []) {
        self.ready = ready
        self.blockers = blockers
        self.missing = missing
    }
}

public enum RuntimeSwitchTargets {
    /// Extracts blocker and missing maps keyed by runtime id for `ModelPickerCatalog.sections(...)`.
    public static func split(
        _ targets: [String: RuntimeSwitchTargetStatus]
    ) -> (blockers: [String: [String]], missing: [String: [String]]) {
        var blockers: [String: [String]] = [:]
        var missing: [String: [String]] = [:]
        for (runtime, status) in targets {
            if !status.blockers.isEmpty { blockers[runtime] = status.blockers }
            if !status.missing.isEmpty { missing[runtime] = status.missing }
        }
        return (blockers, missing)
    }
}
