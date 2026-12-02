import Foundation
@testable import FleetCore
import FleetOwnerAPI
import Testing
@testable import Founderizer

/// Run both app-link tools through their production reads and writes. Supply a synthetic signed
/// statement in place of a Keychain lookup. The server records every request, including the grant
/// after signing and the standing before revocation.
@MainActor
struct OwnerCatalogExecutionTests {
    @Test func secretToolsSendEveryDeclaredOperation() async throws {
        let hub = try LoopbackHub(state: Data())
        defer { hub.stop() }
        let place = LinkTools.Place(hub: try #require(URL(string: hub.address)), database: "g", client: "test")
        let login = "bws://" + UUID().uuidString.lowercased()
        let sha = String(repeating: "a", count: 64)
        let rev = String(sha.prefix(40))
        let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("FleetOwnerAPITests/Fixtures")
        let catalog = try #require(JSONValue.parse(try Data(contentsOf: fixtures.appendingPathComponent("owner-tools.json"))))
        let parity = try #require(JSONValue.parse(try Data(contentsOf: fixtures.appendingPathComponent("owner-parity.json"))))
        let mount = "/catalog"
        hub.give(Data("""
            {"db":"g","revision":"\(rev)","sha256":"\(sha)","lines":[{"agent":"manager","role":"manager"}],
             "open_tasks":{},"logins":{}}
            """.utf8), at: mount + "/ui/team")
        hub.give(Data(#"{"db":"g","fleet":"1234567890abcdef","central":{"ok":true}}"#.utf8), at: mount + "/ui/vault")
        hub.give(Data("""
            {"db":"g","sha256":"\(sha)","audience":"workers","limit":10,"kinds":[],"resources":[]}
            """.utf8), at: mount + "/ui/resources")
        for path in ["/ui/vault/grant", "/ui/secrets/grant", "/ui/resources"] {
            hub.answer("POST", mount + path) { request in
                guard var receipt = JSONValue.parse(request.body)?.object else { return (400, Data()) }
                receipt["ok"] = .bool(true)
                receipt["changed"] = .bool(true)
                receipt["client"] = .string("test")
                receipt["sha256"] = .string(sha)
                return (200, Data(JSONValue.object(receipt).dumps().utf8))
            }
        }

        let sign: GrantSigning.Sign = { _, _ in
            ("test", Data(repeating: 1, count: 32).base64EncodedString())
        }
        var executed = Set(try #require(parity["catalog_execution"]?.object).keys)

        func check(_ name: String, _ result: OwnerChannel.Answer, since offset: Int) throws {
            guard case .result = result else { Issue.record("\(name): \(result)"); return }
            let tool = try #require(catalog["program_tools"]?.array?.first { $0["name"]?.string == name })
            let keys = try #require(tool["operations"]?.array).compactMap(\.string)
            var seen = Set<String>()
            for request in hub.requests.dropFirst(offset) {
                let key = try #require(keys.first { key in
                    let op = catalog["operations"]?[key]
                    guard let path = op?["path"]?.string else { return false }
                    return op?["method"]?.string == request.method && mount + path == request.path
                }, "Undeclared request from \(name): \(request.method) \(request.path)")
                if request.method == "POST" {
                    let body = try #require(JSONValue.parse(request.body)?.object)
                    let fields = try #require(catalog["operations"]?[key]?["body"]?.object)
                    #expect(Set(body.keys).isSubset(of: fields.keys))
                    #expect(body["db"] == .string("g") && body["request_id"]?.string != nil)
                } else {
                    #expect(request.query == "db=g")
                }
                seen.insert(key)
            }
            #expect(seen == Set(keys))
            if seen == Set(keys) { executed.insert(name) }
        }

        var grant = LinkTools.grantDesk(store: { nil }, sign: sign)
        grant.ready = { place }
        grant.signs = { _ in true }
        grant.holdsKey = { _ in true }
        let granted = await HubWireOperation.$mount.withValue(mount) {
            await GrantSecret.answer(fields: ["login": .string(login), "agent": .string("worker"), "level": .null],
                                               value: nil, desk: grant, line: .init())
        }
        try check(GrantSecret.name, granted, since: 0)

        let offset = hub.requests.count
        var share = LinkTools.shareDesk(store: { nil }, sign: sign)
        share.ready = { place }
        share.features = { _ in .init(signs: true, standings: true) }
        share.holdsKey = { _ in true }
        let shared = await HubWireOperation.$mount.withValue(mount) {
            await ShareSecret.answer(fields: ["login": .string(login), "max": .null],
                                              value: nil, desk: share, line: .init())
        }
        try check(ShareSecret.name, shared, since: offset)
        #expect(executed.count * 100 >= 85 * HubWireCatalog.names.count)
    }
}
