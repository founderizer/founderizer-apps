import Foundation

/// First-class hyperscaler cloud catalog, Finder-safe CLI discovery, silent preflight evaluation,
/// first-boot Tailscale user-data builder, and resumable multi-server launch journal (Track A · Wave 6A).
///
/// Implements the architectural requirements of `FABLE-REVIEW-V4 §A.3`:
/// - Uses the owner's installed vendor CLI (`aws`, `gcloud`, `az`) — never stores vendor API keys or OAuth tokens.
/// - Augments Finder's minimal PATH with standard Homebrew & Google Cloud SDK absolute directories only
///   (rejecting empty/relative PATH components so a cloned repo can never hijack CLI execution).
/// - Maps Auto-Mode RAM tiers (2 / 4 / 8 / 16 / 32 GB) directly to verified x86_64 Ubuntu instance types,
///   replacing the legacy 2 GB floor.
/// - Joins new VMs via a one-time first-boot Tailscale key so zero public SSH ports are opened and no manual
///   `ssh_from` IP entry is required.
public enum HyperscalerProvider: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case aws
    case gcp
    case azure

    public var displayName: String {
        switch self {
        case .aws: return "Amazon Web Services"
        case .gcp: return "Google Cloud"
        case .azure: return "Microsoft Azure"
        }
    }

    public var shortName: String {
        switch self {
        case .aws: return "AWS"
        case .gcp: return "Google Cloud"
        case .azure: return "Azure"
        }
    }

    public var cliBinary: String {
        switch self {
        case .aws: return "aws"
        case .gcp: return "gcloud"
        case .azure: return "az"
        }
    }

    public var officialInstallURL: String {
        switch self {
        case .aws: return "https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
        case .gcp: return "https://cloud.google.com/sdk/docs/install"
        case .azure: return "https://learn.microsoft.com/en-us/cli/azure/install-azure-cli-macos"
        }
    }

    public var signInHintCommand: String {
        switch self {
        case .aws: return "aws sso login"
        case .gcp: return "gcloud auth login"
        case .azure: return "az login"
        }
    }

    public var defaultRegion: String {
        switch self {
        case .aws: return "eu-central-1"
        case .gcp: return "europe-west3"
        case .azure: return "westeurope"
        }
    }
}

public enum HyperscalerArch: String, Codable, Equatable, Sendable {
    case x86_64
    case arm64
}

public struct HyperscalerInstanceSize: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { "\(provider.rawValue):\(code)" }
    public var provider: HyperscalerProvider
    public var code: String
    public var memoryGB: Int
    public var vCPUs: Int
    public var arch: HyperscalerArch
    public var approxMonthlyUSD: Int

    public init(
        provider: HyperscalerProvider,
        code: String,
        memoryGB: Int,
        vCPUs: Int,
        arch: HyperscalerArch = .x86_64,
        approxMonthlyUSD: Int
    ) {
        self.provider = provider
        self.code = code
        self.memoryGB = memoryGB
        self.vCPUs = vCPUs
        self.arch = arch
        self.approxMonthlyUSD = approxMonthlyUSD
    }
}

public enum HyperscalerCatalog {
    /// Verified x86_64 Ubuntu instance tiers aligned with Auto-Mode RAM sizing (2 / 4 / 8 / 16 / 32 GB).
    public static let sizes: [HyperscalerProvider: [HyperscalerInstanceSize]] = [
        .aws: [
            HyperscalerInstanceSize(provider: .aws, code: "t3.small", memoryGB: 2, vCPUs: 2, approxMonthlyUSD: 15),
            HyperscalerInstanceSize(provider: .aws, code: "t3.medium", memoryGB: 4, vCPUs: 2, approxMonthlyUSD: 30),
            HyperscalerInstanceSize(provider: .aws, code: "t3.large", memoryGB: 8, vCPUs: 2, approxMonthlyUSD: 61),
            HyperscalerInstanceSize(provider: .aws, code: "t3.xlarge", memoryGB: 16, vCPUs: 4, approxMonthlyUSD: 121),
            HyperscalerInstanceSize(provider: .aws, code: "t3.2xlarge", memoryGB: 32, vCPUs: 8, approxMonthlyUSD: 243),
        ],
        .gcp: [
            HyperscalerInstanceSize(provider: .gcp, code: "e2-small", memoryGB: 2, vCPUs: 2, approxMonthlyUSD: 13),
            HyperscalerInstanceSize(provider: .gcp, code: "e2-medium", memoryGB: 4, vCPUs: 2, approxMonthlyUSD: 25),
            HyperscalerInstanceSize(provider: .gcp, code: "e2-standard-2", memoryGB: 8, vCPUs: 2, approxMonthlyUSD: 49),
            HyperscalerInstanceSize(provider: .gcp, code: "e2-standard-4", memoryGB: 16, vCPUs: 4, approxMonthlyUSD: 98),
            HyperscalerInstanceSize(provider: .gcp, code: "e2-standard-8", memoryGB: 32, vCPUs: 8, approxMonthlyUSD: 196),
        ],
        .azure: [
            HyperscalerInstanceSize(provider: .azure, code: "Standard_B2s", memoryGB: 4, vCPUs: 2, approxMonthlyUSD: 30),
            HyperscalerInstanceSize(provider: .azure, code: "Standard_D2s_v5", memoryGB: 8, vCPUs: 2, approxMonthlyUSD: 70),
            HyperscalerInstanceSize(provider: .azure, code: "Standard_D4s_v5", memoryGB: 16, vCPUs: 4, approxMonthlyUSD: 140),
            HyperscalerInstanceSize(provider: .azure, code: "Standard_D8s_v5", memoryGB: 32, vCPUs: 8, approxMonthlyUSD: 280),
        ],
    ]

    /// Choose the smallest verified instance tier meeting `minimumMemoryGB` and architecture requirements.
    public static func recommendedSize(
        provider: HyperscalerProvider,
        minimumMemoryGB: Int,
        requiresX86: Bool = true
    ) -> HyperscalerInstanceSize? {
        let candidates = (sizes[provider] ?? []).filter { size in
            size.memoryGB >= minimumMemoryGB && (!requiresX86 || size.arch == .x86_64)
        }
        return candidates.min { lhs, rhs in
            if lhs.memoryGB != rhs.memoryGB { return lhs.memoryGB < rhs.memoryGB }
            return lhs.approxMonthlyUSD < rhs.approxMonthlyUSD
        }
    }
}

public enum HyperscalerCLI {
    /// Build a strictly absolute-only search path list that recovers Homebrew and Google Cloud SDK locations
    /// when Founderizer is launched from Finder (where `PATH` is only `/usr/bin:/bin:/usr/sbin:/sbin`).
    ///
    /// Security invariant: empty, relative, or traversal-containing segments are always discarded so a working
    /// directory or cloned repository can never shadow `aws`, `gcloud`, or `az`.
    public static func augmentedSearchPaths(
        environmentPath: String?,
        homeDirectory: String? = nil
    ) -> [String] {
        var result: [String] = []
        var seen: Set<String> = []

        func appendSafe(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("/") else { return }
            let parts = trimmed.split(separator: "/")
            guard !parts.contains("..") && !parts.contains(".") else { return }
            let normalized = "/" + parts.joined(separator: "/")
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }

        for raw in (environmentPath ?? "").split(separator: ":", omittingEmptySubsequences: false) {
            appendSafe(String(raw))
        }

        let standardExtras = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/opt/homebrew/share/google-cloud-sdk/bin",
            "/usr/local/share/google-cloud-sdk/bin",
            "/usr/bin",
            "/bin",
        ]
        for extra in standardExtras {
            appendSafe(extra)
        }

        if let home = homeDirectory, home.hasPrefix("/") {
            appendSafe(home + "/google-cloud-sdk/bin")
            appendSafe(home + "/.local/bin")
        }

        return result
    }

    /// Resolve a CLI binary across strictly absolute search paths using an injectable executable checker.
    public static func findBinary(
        for provider: HyperscalerProvider,
        environmentPath: String?,
        homeDirectory: String? = nil,
        isExecutable: (String) -> Bool
    ) -> String? {
        for dir in augmentedSearchPaths(environmentPath: environmentPath, homeDirectory: homeDirectory) {
            let candidate = dir == "/" ? "/\(provider.cliBinary)" : "\(dir)/\(provider.cliBinary)"
            if isExecutable(candidate) {
                return candidate
            }
        }
        return nil
    }
}

public struct HyperscalerPreflightFacts: Equatable, Sendable {
    public var provider: HyperscalerProvider
    public var cliPath: String?
    public var signedInAccount: String?
    public var hasDefaultNetwork: Bool
    public var availableVCPUs: Int?
    public var plannedServers: [HyperscalerInstanceSize]

    public init(
        provider: HyperscalerProvider,
        cliPath: String?,
        signedInAccount: String?,
        hasDefaultNetwork: Bool,
        availableVCPUs: Int?,
        plannedServers: [HyperscalerInstanceSize]
    ) {
        self.provider = provider
        self.cliPath = cliPath
        self.signedInAccount = signedInAccount
        self.hasDefaultNetwork = hasDefaultNetwork
        self.availableVCPUs = availableVCPUs
        self.plannedServers = plannedServers
    }

    public var totalPlannedVCPUs: Int {
        plannedServers.reduce(0) { $0 + $1.vCPUs }
    }
}

public enum HyperscalerPreflightStatus: Equatable, Sendable {
    case ready(account: String, serverCount: Int, totalVCPUs: Int)
    case installCLI(provider: HyperscalerProvider, url: String)
    case signInRequired(provider: HyperscalerProvider, command: String)
    case missingDefaultNetwork(provider: HyperscalerProvider)
    case insufficientVCPUQuota(needed: Int, available: Int)

    public var canLaunch: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum HyperscalerPreflight {
    /// Evaluate zero-cost preflight checks before creating any cloud VM.
    public static func evaluate(_ facts: HyperscalerPreflightFacts) -> HyperscalerPreflightStatus {
        guard facts.cliPath != nil else {
            return .installCLI(provider: facts.provider, url: facts.provider.officialInstallURL)
        }
        guard let account = facts.signedInAccount?.trimmingCharacters(in: .whitespacesAndNewlines),
              !account.isEmpty else {
            return .signInRequired(provider: facts.provider, command: facts.provider.signInHintCommand)
        }
        guard facts.hasDefaultNetwork else {
            return .missingDefaultNetwork(provider: facts.provider)
        }
        let needed = facts.totalPlannedVCPUs
        if let available = facts.availableVCPUs, available < needed {
            return .insufficientVCPUQuota(needed: needed, available: available)
        }
        return .ready(account: account, serverCount: facts.plannedServers.count, totalVCPUs: needed)
    }
}

public enum HyperscalerFirstBootError: Error, Equatable, Sendable {
    case invalidHostname
    case invalidTailscaleAuthKey
}

public enum HyperscalerFirstBoot {
    /// Build a minimal cloud-init first-boot script that joins the VM directly to the fleet's Tailscale network
    /// without opening any public SSH port (`FABLE-REVIEW-V4 §A.3`).
    public static func userData(tailscaleAuthKey: String, hostname: String) throws -> String {
        let host = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = tailscaleAuthKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let hostValid = !host.isEmpty && host.count <= 32
            && host.first!.isASCII && host.first!.isLetter
            && host.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }
            && !host.hasSuffix("-")
        guard hostValid else { throw HyperscalerFirstBootError.invalidHostname }

        let keyValid = key.hasPrefix("tskey-auth-") && key.count >= 20 && key.count <= 200
            && key.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        guard keyValid else { throw HyperscalerFirstBootError.invalidTailscaleAuthKey }

        return """
        #!/bin/sh
        set -eu
        export DEBIAN_FRONTEND=noninteractive
        curl -fsSL https://tailscale.com/install.sh | sh
        tailscale up --auth-key='\(key)' --hostname='\(host)' --ssh
        """
    }
}

/// Resumable per-server state journal so a partial multi-server hyperscaler launch can resume or roll back cleanly.
public struct HyperscalerLaunchJournal: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Equatable, Sendable {
        case planned
        case creating
        case joining
        case ready
        case failed
        case rolledBack
    }

    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id: String { serverName }
        public var serverName: String
        public var provider: HyperscalerProvider
        public var region: String
        public var instanceCode: String
        public var cloudResourceID: String?
        public var phase: Phase
        public var errorMessage: String?

        public init(
            serverName: String,
            provider: HyperscalerProvider,
            region: String,
            instanceCode: String,
            cloudResourceID: String? = nil,
            phase: Phase = .planned,
            errorMessage: String? = nil
        ) {
            self.serverName = serverName
            self.provider = provider
            self.region = region
            self.instanceCode = instanceCode
            self.cloudResourceID = cloudResourceID
            self.phase = phase
            self.errorMessage = errorMessage
        }
    }

    public var entries: [Entry]

    public init(entries: [Entry] = []) {
        self.entries = entries
    }

    public mutating func transition(_ serverName: String, to phase: Phase, resourceID: String? = nil, error: String? = nil) {
        guard let idx = entries.firstIndex(where: { $0.serverName == serverName }) else { return }
        entries[idx].phase = phase
        if let resourceID { entries[idx].cloudResourceID = resourceID }
        entries[idx].errorMessage = error
    }

    /// Servers that still need creation/joining when resuming an interrupted multi-server launch.
    public var resumableEntries: [Entry] {
        entries.filter { $0.phase == .planned || $0.phase == .failed || $0.phase == .joining }
    }

    /// Servers that already allocated a cloud VM and must be deleted if the owner cancels or rolls back.
    public var rollbackTargets: [Entry] {
        entries.filter { $0.cloudResourceID != nil && $0.phase != .rolledBack }
    }

    public var allReady: Bool {
        !entries.isEmpty && entries.allSatisfy { $0.phase == .ready }
    }
}
