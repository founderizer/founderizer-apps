import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **Where the hub names the key of an agent's model account, the app signs a typed grant** (the typed model-key
/// grant, 1 December 2026): the central vault keeps a `model_grant` only for a model key saved for the site that it
/// names, so a hub that names another secret as the account's key gets no grant of it.
@Suite struct ModelAccountGrantTests {
    private static let key = "bws://21111111-2222-4333-8444-55555555555B"

    private static func source(_ name: String) throws -> String {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Founderizer/\(name)")
        return try String(contentsOf: file, encoding: .utf8)
    }

    /// The body of the first function whose head starts with `head`, up to its closing brace at that indentation.
    private static func body(_ text: String, _ head: String, indent: String) throws -> Substring {
        let start = try #require(text.range(of: head))
        let end = try #require(text.range(of: "\n\(indent)}\n", range: start.upperBound..<text.endIndex))
        return text[start.lowerBound..<end.lowerBound]
    }

    /// The bug that this catches: the statement of a grant with a site is a plain `grant` (or no `model_grant` at all),
    /// so the vault keeps a grant of whatever reference the hub named.
    @Test func aGrantWithASiteIsAModelGrantAndOneWithoutIsAPlainGrant() {
        #expect(GrantSigning.statement(grantOn: "worker-1", login: Self.key, agent: "nova", site: "https://api.x.ai",
                                       fleet: "0f1e2d3c4b5a6978", at: 7)
                == OwnerStatement.modelGrant(fleet: "0f1e2d3c4b5a6978", login: Self.key, agent: "nova", machine: "worker-1",
                                             site: "https://api.x.ai", at: 7))
        #expect(GrantSigning.statement(grantOn: "worker-1", login: Self.key, agent: "nova", site: nil,
                                       fleet: "0f1e2d3c4b5a6978", at: 7)
                == OwnerStatement.grant(fleet: "0f1e2d3c4b5a6978", login: Self.key, agent: "nova", machine: "worker-1", at: 7))
        #expect(GrantSigning.statement(grantOn: nil, login: Self.key, agent: "nova", site: "https://api.x.ai",
                                       fleet: "0f1e2d3c4b5a6978", at: 7)
                == OwnerStatement.ungrant(fleet: "0f1e2d3c4b5a6978", login: Self.key, agent: "nova", at: 7))
    }

    /// The bugs that this catches: the give of a provider's key loses its site, so the app signs a plain `grant` of
    /// whatever reference the hub named (the hole that the typed grant closes); the site is not the provider's own; the
    /// owner's model server's key, which the hub names on Try again, gets a plain grant there.
    @Test func aProvidersKeyIsAModelGrantOfItsSiteAndTheOwnServersKeyIsPlainOnlyWhereTheFormMadeIt() throws {
        for provider in ModelProvider.allCases where provider != .own {
            #expect(provider.keySite.hasPrefix("https://"))
            for source in [ModelAccountGrant.KeySource.madeByTheForm, .namedByTheHub] {
                #expect(try ModelAccountGrant.statement(Self.key, provider: provider, key: source, agent: "nova",
                                                        machine: "worker-1", fleet: "0f1e2d3c4b5a6978", at: 7)
                        == OwnerStatement.modelGrant(fleet: "0f1e2d3c4b5a6978", login: Self.key, agent: "nova",
                                                     machine: "worker-1", site: provider.keySite, at: 7))
            }
        }
        #expect(try ModelAccountGrant.statement(Self.key, provider: .own, key: .madeByTheForm, agent: "nova",
                                                machine: "worker-1", fleet: "0f1e2d3c4b5a6978", at: 7)
                == OwnerStatement.grant(fleet: "0f1e2d3c4b5a6978", login: Self.key, agent: "nova", machine: "worker-1", at: 7))
        #expect(throws: ModelAccountGrant.NotSigned.self) {
            try ModelAccountGrant.statement(Self.key, provider: .own, key: .namedByTheHub, agent: "nova",
                                            machine: "worker-1", fleet: "0f1e2d3c4b5a6978", at: 7)
        }
    }

    /// The bugs that this catches: a give signs without that statement (a plain `grant` of the hub's reference), or
    /// `signed` drops the give's statement and signs its own plain one; the agent's setup page (Try again), where the
    /// hub names the key, says that the form made it; a second caller says so.
    @Test func eachGiveSignsThatStatementAndOnlyAddAgentSaysTheFormMadeTheKey() throws {
        let signing = try Self.source("GrantSigning.swift")
        let give = try Self.body(signing, "static func give(_ secret: String", indent: "    ")
        #expect(give.contains("try Self.statement(secret, provider: provider, key: key, agent: agent, machine: machine"))
        let signed = try Self.body(signing, "private static func signed(grantOn machine", indent: "    ")
        #expect(signed.contains("try make($0, fleet, at)"))
        #expect(signed.contains("let statement = made ?? Self.statement(grantOn: machine"))
        let again = try Self.body(try Self.source("AgentSetupWizard.swift"), "private func grantAgain(", indent: "    ")
        #expect(again.contains("key: .namedByTheHub"))
        #expect(!again.contains(".madeByTheForm"))
        #expect(try Self.source("AddAgentView.swift").contains("key: .madeByTheForm"))
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Founderizer")
        var users: [String] = []
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        where name.hasSuffix(".swift") && name != "GrantSigning.swift" {
            let text = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
            if text.contains(".madeByTheForm") { users.append(name) }
        }
        #expect(users == ["AddAgentView.swift"])
    }
}
