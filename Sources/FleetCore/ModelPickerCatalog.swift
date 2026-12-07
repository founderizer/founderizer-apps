import Foundation

/// Searchable, grouped Model Picker catalog scaling to 100+ models across plan runtimes, API key providers,
/// and guarded Local Model Servers (`own`), honoring Hub `switch_targets` + per-agent `blockers` (Wave 3A).
public enum ModelPickerGroup: String, CaseIterable, Equatable, Hashable, Codable, Sendable {
    case anthropic = "Anthropic"
    case openai = "OpenAI"
    case google = "Google"
    case xai = "xAI"
    case openrouter = "OpenRouter"
    case opencodeGo = "OpenCode Go"
    case ollamaCloud = "Ollama Cloud"
    case localServer = "Local / On-Server Models"
}

public struct ModelPickerEntry: Equatable, Hashable, Codable, Identifiable, Sendable {
    public var id: String
    public var group: ModelPickerGroup
    public var displayName: String
    public var runtime: String
    public var accountID: String?
    public var accountTitle: String?
    public var modelID: String?
    public var isLocalServer: Bool

    public init(
        id: String,
        group: ModelPickerGroup,
        displayName: String,
        runtime: String,
        accountID: String? = nil,
        accountTitle: String? = nil,
        modelID: String? = nil,
        isLocalServer: Bool = false
    ) {
        self.id = id
        self.group = group
        self.displayName = displayName
        self.runtime = runtime
        self.accountID = accountID
        self.accountTitle = accountTitle
        self.modelID = modelID
        self.isLocalServer = isLocalServer
    }
}

public struct ModelPickerRow: Equatable, Identifiable, Sendable {
    public var entry: ModelPickerEntry
    public var isCurrent: Bool
    public var isAvailable: Bool
    public var unavailableReason: String?

    public var id: String { entry.id }

    public init(entry: ModelPickerEntry, isCurrent: Bool, isAvailable: Bool, unavailableReason: String?) {
        self.entry = entry
        self.isCurrent = isCurrent
        self.isAvailable = isAvailable
        self.unavailableReason = unavailableReason
    }
}

public struct ModelPickerSection: Equatable, Identifiable, Sendable {
    public var group: ModelPickerGroup
    public var rows: [ModelPickerRow]

    public var id: String { group.rawValue }
}

public enum ModelPickerCatalog {
    /// Translate Hub `switch_target_blockers` / `missing` codes into honest, plain-language captions.
    public static func plainReason(blockers: [String], missing: [String] = []) -> String? {
        if blockers.contains("manager_not_supported") {
            return "Available after ACP Manager parity"
        }
        if blockers.contains("linux_only") || missing.contains("linux_only") {
            return "Requires a Linux server"
        }
        if blockers.contains("browser_not_supported") {
            return "Browser agents stay on Claude or Codex for now"
        }
        if blockers.contains("shell_off_not_supported") {
            return "Customer-facing agents stay on Claude for now"
        }
        if blockers.contains("screen_not_supported") {
            return "Screen agents require a runtime with screen access"
        }
        if missing.contains("account_required") {
            return "Add an API key or model server first"
        }
        if missing.contains("account_key_not_delivered") {
            return "Waiting for key delivery to this server"
        }
        if missing.contains("runtime_not_installed") {
            return "Install this runtime on the server first"
        }
        if missing.contains("runtime_not_signed_in") {
            return "Sign in on the server first"
        }
        if let first = blockers.first ?? missing.first {
            return "Unavailable right now (\(first))"
        }
        return nil
    }

    /// Filter and group entries by multi-token search query and per-agent target eligibility.
    public static func sections(
        entries: [ModelPickerEntry],
        query: String,
        currentRuntime: String,
        currentAccountID: String?,
        currentModelID: String?,
        blockersByRuntime: [String: [String]],
        missingByRuntime: [String: [String]] = [:]
    ) -> [ModelPickerSection] {
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var grouped: [ModelPickerGroup: [ModelPickerRow]] = [:]
        for entry in entries {
            if !tokens.isEmpty {
                let haystack = [
                    entry.displayName,
                    entry.group.rawValue,
                    entry.runtime,
                    entry.modelID ?? "",
                    entry.accountTitle ?? "",
                ].joined(separator: " ").lowercased()
                if !tokens.allSatisfy({ haystack.contains($0) }) {
                    continue
                }
            }
            let sameRuntime = entry.runtime == currentRuntime
            let isCurrent = sameRuntime
                && entry.accountID == currentAccountID
                && entry.modelID == currentModelID
            let blockers = sameRuntime ? [] : (blockersByRuntime[entry.runtime] ?? [])
            let missing = sameRuntime ? [] : (missingByRuntime[entry.runtime] ?? [])
            let reason = isCurrent ? nil : plainReason(blockers: blockers, missing: missing)
            let row = ModelPickerRow(
                entry: entry,
                isCurrent: isCurrent,
                isAvailable: isCurrent || reason == nil,
                unavailableReason: reason
            )
            grouped[entry.group, default: []].append(row)
        }

        return ModelPickerGroup.allCases.compactMap { group in
            guard let rows = grouped[group], !rows.isEmpty else { return nil }
            return ModelPickerSection(group: group, rows: rows)
        }
    }
}
