import XCTest
@testable import FleetCore

final class HyperscalerCatalogTests: XCTestCase {
    func testRecommendedSizeMatchesAutoModeMemoryTiersAndX86Requirement() {
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .aws, minimumMemoryGB: 4)?.code, "t3.medium")
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .aws, minimumMemoryGB: 8)?.code, "t3.large")
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .aws, minimumMemoryGB: 16)?.code, "t3.xlarge")
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .gcp, minimumMemoryGB: 8)?.code, "e2-standard-2")
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .gcp, minimumMemoryGB: 16)?.code, "e2-standard-4")
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .azure, minimumMemoryGB: 8)?.code, "Standard_D2s_v5")
        XCTAssertEqual(HyperscalerCatalog.recommendedSize(provider: .azure, minimumMemoryGB: 2)?.code, "Standard_B2s")
        XCTAssertNil(HyperscalerCatalog.recommendedSize(provider: .aws, minimumMemoryGB: 128))
    }

    func testFinderSafeCLIDiscoveryAppendsHomebrewAndRejectsRelativePaths() {
        let paths = HyperscalerCLI.augmentedSearchPaths(
            environmentPath: ".:./bin:/usr/bin::/tmp/../etc:/bin",
            homeDirectory: "/tmp/example-home"
        )
        XCTAssertFalse(paths.contains("."))
        XCTAssertFalse(paths.contains("./bin"))
        XCTAssertFalse(paths.contains(""))
        XCTAssertFalse(paths.contains("/tmp/../etc"))
        XCTAssertTrue(paths.contains("/opt/homebrew/bin"))
        XCTAssertTrue(paths.contains("/tmp/example-home/google-cloud-sdk/bin"))

        let found = HyperscalerCLI.findBinary(
            for: .gcp,
            environmentPath: "/usr/bin:/bin",
            homeDirectory: "/tmp/example-home"
        ) { $0 == "/tmp/example-home/google-cloud-sdk/bin/gcloud" }
        XCTAssertEqual(found, "/tmp/example-home/google-cloud-sdk/bin/gcloud")
    }

    func testPreflightEvaluationCatchesMissingCLISignInNetworkAndQuotaBeforeSpend() {
        let size8 = HyperscalerCatalog.recommendedSize(provider: .aws, minimumMemoryGB: 8)!
        let size16 = HyperscalerCatalog.recommendedSize(provider: .aws, minimumMemoryGB: 16)!

        let missingCLI = HyperscalerPreflight.evaluate(.init(
            provider: .aws, cliPath: nil, signedInAccount: nil,
            hasDefaultNetwork: true, availableVCPUs: 32, plannedServers: [size8]
        ))
        XCTAssertEqual(missingCLI, .installCLI(provider: .aws, url: HyperscalerProvider.aws.officialInstallURL))
        XCTAssertFalse(missingCLI.canLaunch)

        let noLogin = HyperscalerPreflight.evaluate(.init(
            provider: .aws, cliPath: "/opt/homebrew/bin/aws", signedInAccount: "   ",
            hasDefaultNetwork: true, availableVCPUs: 32, plannedServers: [size8]
        ))
        XCTAssertEqual(noLogin, .signInRequired(provider: .aws, command: "aws sso login"))

        let noVPC = HyperscalerPreflight.evaluate(.init(
            provider: .aws, cliPath: "/opt/homebrew/bin/aws", signedInAccount: "123456789012",
            hasDefaultNetwork: false, availableVCPUs: 32, plannedServers: [size8]
        ))
        XCTAssertEqual(noVPC, .missingDefaultNetwork(provider: .aws))

        let lowQuota = HyperscalerPreflight.evaluate(.init(
            provider: .aws, cliPath: "/opt/homebrew/bin/aws", signedInAccount: "123456789012",
            hasDefaultNetwork: true, availableVCPUs: 4, plannedServers: [size8, size16]
        ))
        XCTAssertEqual(lowQuota, .insufficientVCPUQuota(needed: 6, available: 4))

        let ready = HyperscalerPreflight.evaluate(.init(
            provider: .aws, cliPath: "/opt/homebrew/bin/aws", signedInAccount: "123456789012",
            hasDefaultNetwork: true, availableVCPUs: 16, plannedServers: [size8, size16]
        ))
        XCTAssertEqual(ready, .ready(account: "123456789012", serverCount: 2, totalVCPUs: 6))
        XCTAssertTrue(ready.canLaunch)
    }

    func testFirstBootTailscaleUserDataRejectsInjectionAndProducesCleanJoinScript() throws {
        let script = try HyperscalerFirstBoot.userData(
            tailscaleAuthKey: "tskey-auth-kExampleKey1234567890",
            hostname: "costa-team-1"
        )
        XCTAssertTrue(script.contains("tailscale up --auth-key='tskey-auth-kExampleKey1234567890' --hostname='costa-team-1' --ssh"))
        XCTAssertFalse(script.contains("sshd"))

        XCTAssertThrowsError(try HyperscalerFirstBoot.userData(
            tailscaleAuthKey: "tskey-auth-kExampleKey1234567890",
            hostname: "bad;rm -rf /"
        ))
        XCTAssertThrowsError(try HyperscalerFirstBoot.userData(
            tailscaleAuthKey: "not-a-tailscale-key",
            hostname: "costa-team-1"
        ))
        XCTAssertThrowsError(try HyperscalerFirstBoot.userData(
            tailscaleAuthKey: "tskey-auth-abc'def;id",
            hostname: "costa-team-1"
        ))
    }

    func testLaunchJournalTracksResumableAndRollbackTargetsAcrossPartialLaunch() {
        var journal = HyperscalerLaunchJournal(entries: [
            .init(serverName: "costa-hub", provider: .gcp, region: "europe-west3", instanceCode: "e2-small"),
            .init(serverName: "costa-team-1", provider: .gcp, region: "europe-west3", instanceCode: "e2-standard-4"),
        ])
        XCTAssertFalse(journal.allReady)
        journal.transition("costa-hub", to: .ready, resourceID: "vm-001")
        journal.transition("costa-team-1", to: .failed, resourceID: "vm-002", error: "Quota timeout")
        XCTAssertEqual(journal.resumableEntries.map(\.serverName), ["costa-team-1"])
        XCTAssertEqual(journal.rollbackTargets.map(\.serverName), ["costa-hub", "costa-team-1"])

        journal.transition("costa-team-1", to: .ready)
        XCTAssertTrue(journal.allReady)
        XCTAssertTrue(journal.resumableEntries.isEmpty)
    }
}
