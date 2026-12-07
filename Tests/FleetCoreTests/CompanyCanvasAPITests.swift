import Foundation
import Testing
@testable import FleetCore

struct CompanyCanvasAPITests {
    @Test func layoutPayloadPreservesExplicitNullClearsAndBuildsDBQuery() throws {
        let payload = CompanyLayoutUpdatePayload(
            positions: [
                "marco": PersistedCanvasPoint(x: 420, y: 260),
                "iris": nil,
            ],
            reset: false
        )
        let data = try payload.jsonData()
        let obj = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["reset"] as? Bool == false)
        let positions = try #require(obj["positions"] as? [String: Any])
        let marco = try #require(positions["marco"] as? [String: Any])
        #expect(marco["x"] as? Double == 420)
        #expect(marco["y"] as? Double == 260)
        #expect(positions["iris"] is NSNull)
        #expect(CompanyLayoutUpdatePayload.layoutPath(db: "gen-42") == "/ui/company/layout?db=gen-42")
    }

    @Test func layoutResponseAndKnowledgeAccessRoundTripJSON() throws {
        let json = """
        {"db":"gen-42","positions":{"manager":{"x":480,"y":120,"updated":1790000001.5}}}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(CompanyLayoutResponse.self, from: json)
        #expect(decoded.db == "gen-42")
        #expect(decoded.positions["manager"]?.x == 480)
        #expect(decoded.positions["manager"]?.y == 120)

        let access = KnowledgeAccessUpdate(
            path: "sales/pricing.md",
            visibility: .subtree,
            anchors: ["marco"],
            customerVisible: false
        )
        let encoded = try JSONEncoder().encode(access)
        let parsed = try JSONDecoder().decode(KnowledgeAccessUpdate.self, from: encoded)
        #expect(parsed == access)
        #expect(parsed.customer_visible == false)
    }

    @Test func runtimeSwitchTargetsSplitMapsCleanlyIntoBlockerAndMissingTables() throws {
        let raw = """
        {
          "claude": {"ready": true, "blockers": [], "missing": []},
          "grok": {"ready": false, "blockers": [], "missing": ["account_required"]},
          "opencode": {"ready": false, "blockers": ["manager_not_supported"], "missing": ["runtime_not_installed"]}
        }
        """.data(using: .utf8)!
        let targets = try JSONDecoder().decode([String: RuntimeSwitchTargetStatus].self, from: raw)
        let split = RuntimeSwitchTargets.split(targets)
        #expect(split.blockers["claude"] == nil)
        #expect(split.blockers["opencode"] == ["manager_not_supported"])
        #expect(split.missing["grok"] == ["account_required"])
        #expect(split.missing["opencode"] == ["runtime_not_installed"])
    }
}
