import CryptoKit
import Foundation
import Testing
@testable import FleetCore

/// Founderizer updating itself (the owner's requirement 10, on the channel of PRODUCT.md 4.2 and 4.3).
///
/// Every one of these makes its own Ed25519 pair and proves the whole path against it, so the key this build
/// ships (`AppUpdate.shippedKey`) is checked in one test of its own and decides nothing else here.
struct AppUpdateTests {
    private static let channel = "https://platform.founderizer.com"

    /// A build the channel could answer with, and the JSON it would answer with, signed by a key of this test's.
    private struct Build {
        var version = "2026.11.1"
        var build = 42
        var url = "https://platform.founderizer.com/downloads/Founderizer-2026.11.1.zip"
        var sha256 = String(repeating: "a", count: 64)
        var size = 48_000_000
        var minimum: String? = "15.0"
        var notes: String? = "https://platform.founderizer.com/releases/2026.11.1"
        var hold = false

        var manifest: AppManifest {
            AppManifest(version: version, build: build, url: url, sha256: sha256, size: size,
                        minimumSystem: minimum, notes: notes, hold: hold, signature: "")
        }

        /// The answer of the channel: the fields, and the signature over exactly the bytes of `signedText`.
        /// `changing` is what a channel on the way would alter after the signing, which is the thing to refuse.
        func json(signedBy key: Curve25519.Signing.PrivateKey, changing: [String: Any] = [:],
                  signature override: String? = nil) throws -> Data {
            let signed = try key.signature(for: AppUpdate.signedText(manifest)).base64EncodedString()
            var body: [String: Any] = ["version": version, "build": build, "url": url, "sha256": sha256,
                                       "size": size, "hold": hold, "signature": override ?? signed]
            if let minimum { body["minimum"] = minimum }
            if let notes { body["notes"] = notes }
            for (name, value) in changing { body[name] = value }
            return try JSONSerialization.data(withJSONObject: body)
        }
    }

    private func pair() -> (key: Curve25519.Signing.PrivateKey, publicKey: Data) {
        let key = Curve25519.Signing.PrivateKey()
        return (key, key.publicKey.rawRepresentation)
    }

    // ------------------------------------------------------------ the build kept for the next launch's Update row

    /// **A build kept from the last launch shows the Update row only while it is newer than the build that runs** (review
    /// B, round 3 of 30 October 2026): an update that was put in place meanwhile must never show the row.
    @Test func aKeptWaitingBuildWaitsOnlyOverAnOlderBuild() {
        let kept = WaitingBuild(Build().manifest)
        #expect(kept.version == "2026.11.1" && kept.build == 42)
        #expect(kept.waits(over: AppVersion(name: "2026.10.1", build: 12)))
        #expect(!kept.waits(over: AppVersion(name: "2026.11.1", build: 42)))
        #expect(!kept.waits(over: AppVersion(name: "2026.12.1", build: 50)))
        // A build that does not say which one it is waits for nothing, as nothing is offered to it.
        #expect(!kept.waits(over: nil))
    }

    /// **The sidebar's Update says no version** (the owner, 14 November 2026: "no need to show the version to update
    /// too"): Update at rest, since a click opens the window that asks (15 November 2026); the download while it comes,
    /// Restarting… after it; Updating… or what the fleet's press waits for while it goes on; Try again after a failure.
    @Test func theBannerSaysTheStepAndNoVersion() {
        #expect(UpdateAsk.banner(app: nil) == "Update")
        #expect(UpdateAsk.banner(app: nil, failed: true) == "Try again")
        #expect(UpdateAsk.banner(app: .downloading(-1)) == "Downloading…")
        #expect(UpdateAsk.banner(app: .downloading(0.42), failed: true) == "Downloading… 42%")
        for step: AppUpdateInstaller.Step in [.checking, .installing, .installed] {
            #expect(UpdateAsk.banner(app: step, fleet: "Updating…") == "Restarting…")
        }
        #expect(UpdateAsk.banner(app: nil, fleet: "Updating…", failed: true) == "Updating…")
        #expect(UpdateAsk.banner(app: nil, fleet: "Waits for a task") == "Waits for a task")
    }

    /// **It reads back from the file kept with the fleet's**, and a launch that kept none, or a file that is no build,
    /// gives none.
    @Test func aKeptWaitingBuildReadsBack() throws {
        let kept = WaitingBuild(Build().manifest)
        #expect(WaitingBuild.kept(try JSONEncoder().encode(Optional(kept))) == kept)
        #expect(WaitingBuild.kept(try JSONEncoder().encode(WaitingBuild?.none)) == nil)
        #expect(WaitingBuild.kept(Data("not json".utf8)) == nil)
    }

    /// **A channel read that fails takes the kept build away** (review B, round 5 of 30 October 2026), as a failed read
    /// takes the kept health and releases away: the Update row stood on the build kept from the last launch, while the
    /// Updates page that it opens draws only this launch's reading and showed no build.
    @Test func aKeptWaitingBuildGoesWhenAChannelReadFails() {
        var kept = KeptReading(WaitingBuild(Build().manifest))
        #expect(kept.reading?.waits(over: AppVersion(name: "2026.10.1", build: 12)) == true)
        kept.readFailed()
        #expect(kept.reading == nil)
        #expect(KeptReading<WaitingBuild>().reading == nil)
    }

    // ------------------------------------------------------------ the bytes the signature covers

    @Test func theSignedTextIsOneLineForEachFieldInOneOrder() {
        let build = Build()
        let text = String(decoding: AppUpdate.signedText(build.manifest), as: UTF8.self)
        #expect(text == """
        founderizer-app-1
        2026.11.1
        42
        https://platform.founderizer.com/downloads/Founderizer-2026.11.1.zip
        aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
        48000000
        15.0
        https://platform.founderizer.com/releases/2026.11.1
        false

        """)
    }

    @Test func anAbsentFieldIsAnEmptyLineAndNotAMissingOne() {
        var build = Build()
        build.minimum = nil
        build.notes = nil
        let text = String(decoding: AppUpdate.signedText(build.manifest), as: UTF8.self)
        #expect(text.hasSuffix("\n48000000\n\n\nfalse\n"))
    }

    @Test func aMacBuildIsNotAFleetRelease() throws {
        // The same key signs both messages. The first line is what keeps one from ever being read as the other.
        let (key, published) = pair()
        let build = Build()
        let fleetBytes = Data(("founderizer-release-1\n" + build.version + "\n").utf8)
        let wrongSignature = try key.signature(for: fleetBytes).base64EncodedString()
        let raw = try build.json(signedBy: key, signature: wrongSignature)
        #expect(throws: AppUpdateUntrusted.self) {
            try AppUpdate.check(raw, keys: [published], channel: Self.channel)
        }
    }

    // ------------------------------------------------------------ the signature decides

    @Test func aSignedBuildIsRead() throws {
        let (key, published) = pair()
        let manifest = try AppUpdate.check(try Build().json(signedBy: key), keys: [published], channel: Self.channel)
        #expect(manifest.version == "2026.11.1")
        #expect(manifest.build == 42)
        #expect(manifest.hold == false)
        #expect(manifest.notesLink(channel: Self.channel)?.absoluteString
                == "https://platform.founderizer.com/releases/2026.11.1")
    }

    @Test func withoutAKeyEveryBuildIsRefused() throws {
        let (key, _) = pair()
        let raw = try Build().json(signedBy: key)
        let refused = #expect(throws: AppUpdateUntrusted.self) {
            try AppUpdate.check(raw, keys: [], channel: Self.channel)
        }
        #expect(refused?.says.contains("no release key") == true)
    }

    @Test func thisBuildCarriesTheReleaseKeysItChecksWith() {
        // The lines of `release-key.pub`, and the first key line of `early-key.pub` (the Mac's early key: the
        // second, the release server's, signs no build), in the fleet repository. A build that carried another line,
        // or none, would refuse every update we publish, so this test is the one that would catch a character lost
        // on the way. The early key is trusted only for a fleet that takes releases early.
        #expect(AppUpdate.keys(AppUpdate.shippedKeys).map { $0.base64EncodedString() } ==
                ["8Gc80zgZcWqA7nX3+lChW09v2cOSi0lfjf4OzFiY2Ao=", "pQ2RwJ1nL5KXI7dv6Pt71GHMqk61hMA0NQmPUwlSFiY="])
        #expect(AppUpdate.keys(AppUpdate.earlyKeys).map { $0.base64EncodedString() } ==
                ["VxNkV9MNGrcPp62dGE9/mQjXsfgq7WAfWfnNzWSGZe4="])
        #expect(AppUpdate.trusted(early: false).count == 2)
        #expect(AppUpdate.trusted(early: true).count == 3)
        #expect(AppUpdate.carriesKey)
    }

    @Test func anyKeyOfTheSetChecksABuild() throws {
        let (key, published) = pair()
        let (_, other) = pair()
        let manifest = try AppUpdate.check(try Build().json(signedBy: key), keys: [other, published], channel: Self.channel)
        #expect(manifest.build == 42)
    }

    @Test func anotherKeysSignatureIsRefused() throws {
        let (key, _) = pair()
        let (_, somebodyElse) = pair()
        #expect(throws: AppUpdateUntrusted.self) {
            try AppUpdate.check(try Build().json(signedBy: key), keys: [somebodyElse], channel: Self.channel)
        }
    }

    @Test func oneFieldChangedOnTheWayIsRefused() throws {
        let changes: [[String: Any]] = [["hold": true], ["build": 99], ["version": "2026.99.9"], ["size": 1024],
                                        ["sha256": String(repeating: "b", count: 64)],
                                        ["url": "https://platform.founderizer.com/downloads/other.zip"],
                                        ["notes": "https://platform.founderizer.com/releases/other"],
                                        ["minimum": "26.0"]]
        let (key, published) = pair()
        for change in changes {
            let raw = try Build().json(signedBy: key, changing: change)
            #expect(throws: AppUpdateUntrusted.self, "\(change.keys.first ?? "") changed on the way") {
                try AppUpdate.check(raw, keys: [published], channel: Self.channel)
            }
        }
    }

    @Test func aHeldBuildKeepsItsHoldThroughTheSignature() throws {
        // The hold is inside the signed bytes, so a held build is read as held and cannot be flipped on the way.
        let (key, published) = pair()
        var build = Build()
        build.hold = true
        let manifest = try AppUpdate.check(try build.json(signedBy: key), keys: [published], channel: Self.channel)
        #expect(manifest.hold)
    }

    // ------------------------------------------------------------ what is read before the signature is computed

    @Test func anAnswerThatIsNotTheShapeIsNotRead() throws {
        let changes: [[String: Any]] = [["url": "http://platform.founderizer.com/a.zip"],
                                        ["url": "https://example.com/a.zip"],
                                        ["url": "https://user:pass@platform.founderizer.com/a.zip"],
                                        ["url": "https://platform.founderizer.com/a.dmg"],
                                        ["notes": "https://example.com/notes"],
                                        ["build": "42"], ["build": 0], ["size": 0], ["size": 900_000_000],
                                        ["sha256": "not hex"], ["version": ""], ["version": "2026\n11"],
                                        ["minimum": "twenty six"], ["hold": "false"], ["signature": ""]]
        let (key, published) = pair()
        for change in changes {
            let raw = try Build().json(signedBy: key, changing: change)
            #expect(throws: AppUpdateUntrusted.self, "\(change) is not the shape") {
                try AppUpdate.check(raw, keys: [published], channel: Self.channel)
            }
        }
    }

    @Test func anAnswerThatIsNotJSONIsNotRead() {
        #expect(throws: AppUpdateUntrusted.self) {
            try AppUpdate.readManifest(Data("<html>not our channel</html>".utf8), channel: Self.channel)
        }
    }

    @Test func theKeyFileFormatIsTheHubsOwn() {
        let key = Data(repeating: 7, count: 32).base64EncodedString()
        let other = Data(repeating: 8, count: 32).base64EncodedString()
        #expect(AppUpdate.keys("# a comment\n\n\(key)\n") == [Data(repeating: 7, count: 32)])
        #expect(AppUpdate.keys("\(key)\n\(other)") == [Data(repeating: 7, count: 32), Data(repeating: 8, count: 32)])
        #expect(AppUpdate.keys(Array(repeating: key, count: 5).joined(separator: "\n")).isEmpty)    // four at most
        #expect(AppUpdate.keys("\(key)\n" + Data(repeating: 7, count: 31).base64EncodedString()).isEmpty) // half read
        #expect(AppUpdate.keys("not base64 at all !!").isEmpty)
        #expect(AppUpdate.keys(nil).isEmpty)
    }

    @Test func aMacWhoseFleetTakesReleasesEarlyAsksTheEarlyTrack() async throws {
        let (key, published) = pair()
        let body = try Build().json(signedBy: key)
        final class Seen: @unchecked Sendable { var urls: [URL] = [] }
        let seen = Seen()
        for early in [false, true] {
            _ = await AppUpdateChannel(channel: Self.channel, early: early, keys: [published]) { url, _ in
                seen.urls.append(url)
                return (200, body)
            }.read(installed: AppVersion(name: "2026.10.1", build: 12), system: Self.sonoma)
        }
        #expect(seen.urls.map(\.absoluteString) == ["https://platform.founderizer.com/releases/app",
                                                    "https://platform.founderizer.com/releases/app?track=early"])
    }

    // ------------------------------------------------------------ what the channel's answer means for this Mac

    private func channel(_ status: Int, _ body: Data, fleet: String? = nil,
                         key: Data?, seen: @escaping @Sendable (URL, [String: String]) -> Void = { _, _ in })
    -> AppUpdateChannel {
        AppUpdateChannel(channel: Self.channel, fleet: fleet, keys: key.map { [$0] } ?? []) { url, headers in
            seen(url, headers)
            return (status, body)
        }
    }

    private static let sonoma = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 0)

    @Test func aNewerBuildIsOffered() async throws {
        let (key, published) = pair()
        let reading = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: AppVersion(name: "2026.10.1", build: 12), system: Self.sonoma)
        #expect(reading.offered)
        #expect(reading.manifest?.build == 42)
        #expect(reading.says.contains("2026.11.1"))
    }

    @Test func theSameBuildIsNotOffered() async throws {
        let (key, published) = pair()
        let reading = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: AppVersion(name: "2026.11.1", build: 42), system: Self.sonoma)
        #expect(!reading.offered && reading.current && !reading.unreachable)
        #expect(reading.says.contains("newest build"))
    }

    @Test func anOlderMacIsToldWhatItNeedsAndNothingIsOffered() async throws {
        let (key, published) = pair()
        var build = Build()
        build.minimum = "26.0"
        let reading = await channel(200, try build.json(signedBy: key), key: published)
            .read(installed: AppVersion(name: "2026.10.1", build: 12), system: Self.sonoma)
        #expect(!reading.offered)
        #expect(reading.says.contains("needs macOS 26.0"))
        #expect(reading.says.contains("15.4"))
    }

    @Test func aHeldBuildIsNeverOffered() async throws {
        let (key, published) = pair()
        var build = Build()
        build.hold = true
        let reading = await channel(200, try build.json(signedBy: key), key: published)
            .read(installed: AppVersion(name: "2026.10.1", build: 12), system: Self.sonoma)
        #expect(!reading.offered)
        #expect(reading.says.contains("held"))
    }

    @Test func anAppThatCannotTellItsOwnBuildOffersNothing() async throws {
        let (key, published) = pair()
        let reading = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: nil, system: Self.sonoma)
        #expect(!reading.offered)
        #expect(reading.says.contains("cannot tell which build it is"))
    }

    @Test func withoutAKeyTheChannelIsNotEvenAsked() async throws {
        let asked = Asked()
        let reading = await AppUpdateChannel(channel: Self.channel, keys: [],
                                             fetch: { url, _ in asked.note(url); return (200, Data()) })
            .read(installed: AppVersion(name: "1", build: 1), system: Self.sonoma)
        #expect(asked.count == 0)
        #expect(!reading.offered)
        #expect(reading.says.contains("no release key"))
    }

    /// What the channel answered, in a few plain words (T-35, fix round 2), and no word of a subscription: Founderizer
    /// has none. Only today's channel answers `401` or `402`, to a fleet whose hub holds no token.
    @Test func aRefusalOfOurChannelIsSaidAsWhatItAnswered() async throws {
        let (_, published) = pair()
        for status in [401, 402] {
            let reading = await channel(status, Data(), fleet: "0123456789abcdef", key: published)
                .read(installed: AppVersion(name: "2026.10.1", build: 12), system: Self.sonoma)
            #expect(reading.refused)
            #expect(!reading.offered)
            #expect(reading.says == "Our channel refused your team (\(status)). Nothing changed on this Mac.")
            #expect(reading.says.split(separator: " ").count <= 12)
            for word in ["subscription", "lapsed", "plan", "account", "pay"] { #expect(!reading.says.lowercased().contains(word)) }
        }
    }

    @Test func aMacWithNoFleetIsNotToldThatItsFleetWasRefused() async throws {
        // No fleet of this Mac was refused: it has not been linked to one, so our side has nothing to look up.
        let (_, published) = pair()
        let reading = await channel(402, Data(), key: published)
            .read(installed: AppVersion(name: "2026.10.1", build: 12), system: Self.sonoma)
        #expect(!reading.refused)
        #expect(!reading.offered)
        #expect(reading.says.contains("does not know your team yet"))
    }

    @Test func nothingPublishedAndOurOwnFailureEachSayTheirOwnLine() async throws {
        let (_, published) = pair()
        let nothing = await channel(404, Data(), key: published)
            .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
        #expect(nothing.says.contains("No build of Founderizer is published"))
        #expect(!nothing.refused)
        let ours = await channel(503, Data(), key: published)
            .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
        #expect(ours.says.contains("could not answer with a build it had checked"))
        #expect(!nothing.unreachable && ours.unreachable)
    }

    @Test func aChannelThatCannotBeReachedChangesNothing() async throws {
        let (_, published) = pair()
        let reading = await AppUpdateChannel(channel: Self.channel, keys: [published],
                                             fetch: { _, _ in throw URLError(.notConnectedToInternet) })
            .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
        #expect(reading.status == 0 && reading.unreachable)
        #expect(!reading.offered && !reading.current)
        #expect(reading.says.contains("could not reach"))
        // A server error, as while our site deploys, is a read that did not reach the channel too.
        for status in [500, 502, 504] {
            let failed = await channel(status, Data(), key: published)
                .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
            #expect(failed.status == status && failed.unreachable && !failed.offered)
        }
    }

    /// The row of "Founderizer for Mac" (the owner, 28 October 2026: "instead of showing this, it should say 'Update
    /// available'. Also build number is not needed"): a newer build is Update available with its version, this one is
    /// Up to date, the version has no build number, and reads that fail are said only after a day of them.
    @Test func theRowSaysUpdateAvailableOrUpToDateAndNoBuildNumber() async throws {
        let (key, published) = pair()
        let older = AppVersion(name: "2026.10.1", build: 12), newest = AppVersion(name: "2026.11.1", build: 42)
        let offered = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: older, system: Self.sonoma)
        #expect(AppUpdateWords.state(offered) == "Update available: 2026.11.1")
        let current = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: newest, system: Self.sonoma)
        #expect(AppUpdateWords.state(current) == "Up to date")
        // Never read yet: no line, and the version at the right by its name alone.
        #expect(AppUpdateWords.state(nil) == nil)
        #expect(AppUpdateWords.version(older) == "2026.10.1")
        // Anything else is the channel's own line (a held build here).
        var held = Build(); held.hold = true
        let holding = await channel(200, try held.json(signedBy: key), key: published)
            .read(installed: older, system: Self.sonoma)
        #expect(AppUpdateWords.state(holding)?.contains("held") == true)
        // A failure is not news before a day of them.
        let since = Date(timeIntervalSince1970: 1_792_660_000)
        #expect(AppUpdateWords.failing(since: nil, now: since) == nil)
        #expect(AppUpdateWords.failing(since: since, now: since.addingTimeInterval(23 * 3600)) == nil)
        #expect(AppUpdateWords.failing(since: since, now: since.addingTimeInterval(24 * 3600))?
            .hasPrefix("Our channel has not answered since") == true)
    }

    /// Founderizer › Check for Updates… (the owner's yes of 14 November 2026 to its picture): "Founderizer 2026.11.1 is
    /// ready" over "You have 2026.10.1." with Update and Restart only while this Mac can take the build; "Founderizer is
    /// up to date"; and every other read the channel's own line under the version that runs.
    @Test func theCheckWindowOffersUpdateAndRestartOnlyForABuildThisMacCanTake() async throws {
        let (key, published) = pair()
        let older = AppVersion(name: "2026.10.1", build: 12), newest = AppVersion(name: "2026.11.1", build: 42)
        let offered = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: older, system: Self.sonoma)
        #expect(AppUpdateWords.check(offered, running: older, cannotReplace: nil)
            == .init(title: "Founderizer 2026.11.1 is ready", line: "You have 2026.10.1.", offers: true))
        // A Mac that cannot replace the app where it stands is told why, with no button that would fail.
        #expect(AppUpdateWords.check(offered, running: older, cannotReplace: "Move it to Applications.")
            == .init(title: "Founderizer 2026.11.1 is ready", line: "Move it to Applications.", offers: false))
        let current = await channel(200, try Build().json(signedBy: key), key: published)
            .read(installed: newest, system: Self.sonoma)
        #expect(AppUpdateWords.check(current, running: newest, cannotReplace: nil)
            == .init(title: "Founderizer is up to date", line: "You have 2026.11.1.", offers: false))
        var held = Build(); held.hold = true
        let holding = await channel(200, try held.json(signedBy: key), key: published)
            .read(installed: older, system: Self.sonoma)
        let heldWords = AppUpdateWords.check(holding, running: older, cannotReplace: nil)
        #expect(heldWords.title == "You have Founderizer 2026.10.1" && heldWords.line == holding.says && !heldWords.offers)
        let away = await AppUpdateChannel(channel: Self.channel, keys: [published],
                                          fetch: { _, _ in throw URLError(.notConnectedToInternet) })
            .read(installed: older, system: Self.sonoma)
        let awayWords = AppUpdateWords.check(away, running: older, cannotReplace: nil)
        #expect(awayWords.line.contains("could not reach") && !awayWords.offers)
    }

    /// A build that waits goes in by itself during the first run only while the setup's first page shows with no install
    /// begun, and never from the claim of an install until he leaves the setup's last screens.
    @Test func theSetupHoldsABuildExceptOnItsFirstPageAtRest() {
        #expect(!AppUpdatePolicy.setupHolds(beforeHub: true, setupAtRest: true, wizardHolds: false))
        #expect(AppUpdatePolicy.setupHolds(beforeHub: true, setupAtRest: false, wizardHolds: false))
        #expect(AppUpdatePolicy.setupHolds(beforeHub: false, setupAtRest: false, wizardHolds: true))
        #expect(AppUpdatePolicy.setupHolds(beforeHub: true, setupAtRest: true, wizardHolds: true))
        // A Mac whose hub answered and that shows no setup: the hub's own rules alone.
        #expect(!AppUpdatePolicy.setupHolds(beforeHub: false, setupAtRest: false, wizardHolds: false))
    }

    @Test func aChannelThatIsNotHTTPSIsNotAsked() async throws {
        let asked = Asked()
        let reading = await AppUpdateChannel(channel: "http://platform.founderizer.com",
                                             keys: [Data(repeating: 1, count: 32)],
                                             fetch: { url, _ in asked.note(url); return (200, Data()) })
            .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
        #expect(asked.count == 0)
        #expect(reading.says.contains("not an HTTPS address"))
    }

    @Test func theFleetIdGoesInAHeaderAndNeverInTheAddress() async throws {
        let (key, published) = pair()
        let asked = Asked()
        _ = await channel(200, try Build().json(signedBy: key), fleet: "0123456789abcdef", key: published,
                          seen: { url, headers in asked.note(url, headers) })
            .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
        #expect(asked.last?.url.absoluteString == "https://platform.founderizer.com/releases/app")
        #expect(asked.last?.url.query == nil)
        #expect(asked.last?.headers[AppUpdate.fleetHeader] == "0123456789abcdef")
    }

    @Test func aMacWithNoFleetSendsNoFleet() async throws {
        let (key, published) = pair()
        let asked = Asked()
        _ = await channel(200, try Build().json(signedBy: key), fleet: "not a fleet id", key: published,
                          seen: { url, headers in asked.note(url, headers) })
            .read(installed: AppVersion(name: "a", build: 1), system: Self.sonoma)
        #expect(asked.last?.headers[AppUpdate.fleetHeader] == nil)
    }

    @Test func thisMacIsComparedWithTheMacOSTheBuildNeeds() {
        let here = OperatingSystemVersion(majorVersion: 15, minorVersion: 4, patchVersion: 1)
        #expect(AppUpdateChannel.meets("15", system: here))
        #expect(AppUpdateChannel.meets("15.4", system: here))
        #expect(AppUpdateChannel.meets("15.4.1", system: here))
        #expect(!AppUpdateChannel.meets("15.4.2", system: here))
        #expect(!AppUpdateChannel.meets("15.5", system: here))
        #expect(!AppUpdateChannel.meets("26.0", system: here))
        #expect(AppUpdateChannel.meets("14.9", system: here))
    }

    /// The update nobody presses: asked at the start and every five minutes, put in place only while the owner is away.
    /// After a read that failed (our site restarts with each release), the next one comes after one minute. When he
    /// comes back to the app, a read comes once the last one is a minute old (the owner, 16 November 2026: "the UPDATE
    /// button on the left sidebar takes too long to show when there is an update!").
    @Test func theAppAsksAtItsStartEveryFiveMinutesSoonAfterAFailedReadAndWhenHeComesBack() {
        let start = Date(timeIntervalSince1970: 1_792_660_000)
        func asks(after minutes: Double, failures: Int = 0, cameBack: Bool = false) -> Bool {
            AppUpdatePolicy.shouldAsk(lastAsked: start, failures: failures, cameBack: cameBack,
                                      now: start.addingTimeInterval(minutes * 60))
        }
        #expect(AppUpdatePolicy.shouldAsk(lastAsked: nil, now: start))
        #expect(!asks(after: 4.9) && asks(after: 5))
        #expect(!asks(after: 0.9, failures: 1) && asks(after: 1, failures: 1))
        #expect(!asks(after: 4.9, failures: 2) && asks(after: 5, failures: 2))       // then the usual pace again
        #expect(!asks(after: 0.9, cameBack: true) && asks(after: 1, cameBack: true))
        #expect(asks(after: 1, failures: 3, cameBack: true))                         // also while reads fail
        #expect(asks(after: -1))                                                     // a clock set back
    }

    /// The signal of a new build (16 November 2026): the Mac that publishes posts it when a build that its push hook
    /// started has ended, and the next tick reads the channel at once, but not sooner than ten seconds after the last
    /// read, so a burst of signals reads once.
    @Test func aSignalOfANewBuildReadsAtOnceButNotTwiceInTenSeconds() {
        let start = Date(timeIntervalSince1970: 1_792_660_000)
        func asks(after seconds: Double, signalled: Bool) -> Bool {
            AppUpdatePolicy.shouldAsk(lastAsked: start, signalled: signalled, now: start.addingTimeInterval(seconds))
        }
        #expect(AppUpdatePolicy.signal == "com.founderizer.app.read-updates")
        #expect(!asks(after: 9.9, signalled: true) && asks(after: 10, signalled: true))
        #expect(!asks(after: 60, signalled: false) && asks(after: 60, signalled: true))
        #expect(asks(after: 300, signalled: false))                                    // the usual pace stays
    }

    @Test func aNewBuildIsPutInPlaceOnlyWhileTheOwnerIsAway() {
        let now = Date(timeIntervalSince1970: 1_792_660_000)
        let away = now.addingTimeInterval(-AppUpdatePolicy.away)
        func install(automatic: Bool = true, published: Bool = true, offered: Bool = true, awaySince: Date? = away,
                     busy: Bool = false) -> Bool {
            AppUpdatePolicy.shouldInstall(automatic: automatic, published: published, offered: offered,
                                          awaySince: awaySince, busy: busy, now: now)
        }
        #expect(install())
        #expect(!install(awaySince: nil))                                   // he is using the app
        #expect(!install(awaySince: now.addingTimeInterval(-30)))           // he left it half a minute ago
        #expect(!install(automatic: false))                                 // the fleet's switch is off
        #expect(!install(published: false))                                 // a development build stays
        #expect(!install(offered: false))                                   // nothing newer, or it is held
        #expect(!install(busy: true))                                       // a request of his is on its way
    }

    // ------------------------------------------------------------ the update's list of changes (P4)

    /// The list of changes of a build, as release-host.py takes it beside the build's files.
    private static func listBody(version: String = "2026.11.1", build: Any = 42, count: Any = 3,
                                 lines: Any = ["Invoices with a PDF reach the inbox again", "The app starts faster"],
                                 extra: [String: Any] = [:]) throws -> Data {
        var fields: [String: Any] = ["version": version, "build": build, "count": count, "lines": lines]
        for (name, value) in extra { fields[name] = value }
        return try JSONSerialization.data(withJSONObject: fields)
    }

    private static func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// The build whose signed notes name the list `body` by its SHA-256, or by `sha256`, as release-host.py signs them.
    private static func listed(_ body: Data, sha256: String? = nil) -> Build {
        var build = Build()
        build.notes = "https://platform.founderizer.com/downloads/Founderizer-2026.11.1.changes.json?sha256="
            + (sha256 ?? hex(body))
        return build
    }

    /// One read of a channel that answers `build`'s signed manifest at releases/app and `list` at every other address
    /// (none: no answer), for a Mac that runs `installed`.
    private func readWithList(_ build: Build, list: (Int, Data)?, installed: AppVersion = AppVersion(name: "2026.10.1", build: 12),
                              earlier: AppUpdateChanges? = nil, listWait: TimeInterval = AppUpdateChannel.listWait,
                              listTakes: TimeInterval = 0, asked: Asked = Asked()) async throws -> AppUpdateReading {
        let (key, published) = pair()
        let manifest = try build.json(signedBy: key)
        return await AppUpdateChannel(channel: Self.channel, fleet: "0123456789abcdef", keys: [published],
                                      listWait: listWait) { url, headers in
            asked.note(url, headers)
            if url.path == "/releases/app" { return (200, manifest) }
            if listTakes > 0 { try await Task.sleep(nanoseconds: UInt64(listTakes * 1_000_000_000)) }
            guard let list else { throw URLError(.notConnectedToInternet) }
            return list
        }.read(installed: installed, system: Self.sonoma, earlier: earlier)
    }

    /// **An offered build gives its list for the Update row** (the owner's answer of 28 November 2026: "the newest
    /// change, then and N more, the list on a press"): the lines and the count of the file that its signed notes name,
    /// read once, with no fleet id. Bug: the read asks another address, sends the fleet id with a download, or gives the
    /// row the number of lines in place of the count of changes, which the 50 lines do not all hold.
    @Test func anOfferedBuildGivesTheLinesAndCountOfItsSignedList() async throws {
        let body = try Self.listBody()
        let asked = Asked()
        let reading = try await readWithList(Self.listed(body), list: (200, body), asked: asked)
        #expect(reading.offered)
        #expect(reading.changes?.lines == ["Invoices with a PDF reach the inbox again", "The app starts faster"])
        #expect(reading.changes?.count == 3)
        #expect(reading.changes?.version == "2026.11.1" && reading.changes?.build == 42)
        #expect(asked.count == 2)
        #expect(asked.last?.url.absoluteString == Self.listed(body).notes)
        #expect(asked.last?.headers[AppUpdate.fleetHeader] == nil)
    }

    /// **A list that is not the one its notes signed gives none, and the build is still offered** (the design's (c)):
    /// another hash, other bytes, more than 16 KB, another version or build, an answer other than 200, and no answer.
    /// Bug: a check is missing, so a list changed on the way, a list of another build, or a file too large for the row
    /// reaches the row; or a list that fails takes the offer of the build away.
    @Test func aListWithAWrongHashSizeVersionOrBuildGivesNone() async throws {
        let good = try Self.listBody()
        let big = good + Data(repeating: 0x20, count: AppUpdateChanges.fileMost + 1 - good.count)
        let edge = good + Data(repeating: 0x20, count: AppUpdateChanges.fileMost - good.count)
        let otherVersion = try Self.listBody(version: "2026.10.1"), otherBuild = try Self.listBody(build: 41)
        let cases: [(String, Build, (Int, Data)?)] = [
            ("another hash", Self.listed(good, sha256: String(repeating: "0", count: 64)), (200, good)),
            ("other bytes than the signed ones", Self.listed(good), (200, try Self.listBody(count: 4))),
            ("more than 16 KB", Self.listed(big), (200, big)),
            ("another version", Self.listed(otherVersion), (200, otherVersion)),
            ("another build", Self.listed(otherBuild), (200, otherBuild)),
            ("an answer other than 200", Self.listed(good), (404, good)),
            ("no answer", Self.listed(good), nil),
        ]
        for (name, build, list) in cases {
            let reading = try await readWithList(build, list: list)
            #expect(reading.offered, "\(name)")
            #expect(reading.changes == nil, "\(name)")
        }
        let atMost = try await readWithList(Self.listed(edge), list: (200, edge))
        #expect(atMost.changes?.count == 3)                                     // exactly 16 KB is a list
    }

    /// **Notes that name no list of ours give none, and nothing more is asked**: an old manifest's
    /// `<channel>/download` (each build before lists came), no notes, a query other than exactly `sha256=<hex>`, and
    /// another host, plain HTTP or a user in the address; and a build that is not offered asks for no list. Bug: the read
    /// fetches any notes address (another host's), or each five-minute read of an up-to-date Mac fetches the list.
    @Test func notesThatNameNoListOfOursGiveNoneAndAskNothing() async throws {
        let body = try Self.listBody(), hash = Self.hex(body)
        let file = "https://platform.founderizer.com/downloads/Founderizer-2026.11.1.changes.json"
        for notes in ["https://platform.founderizer.com/download", nil, "\(file)?sha256=\(hash.uppercased())",
                      "\(file)?sha256=\(hash)&more=1", "\(file)?sha256=\(hash.dropLast())", file] {
            var build = Build()
            build.notes = notes
            let asked = Asked()
            let reading = try await readWithList(build, list: (200, body), asked: asked)
            #expect(reading.offered && reading.changes == nil, "\(notes ?? "no notes")")
            #expect(asked.count == 1, "\(notes ?? "no notes")")
        }
        // The manifest's own read refuses notes of another host, so the address alone is asked here.
        for notes in ["https://example.net/downloads/Founderizer-2026.11.1.changes.json?sha256=\(hash)",
                      "http://platform.founderizer.com/downloads/Founderizer-2026.11.1.changes.json?sha256=\(hash)",
                      "https://someone@platform.founderizer.com/downloads/Founderizer-2026.11.1.changes.json?sha256=\(hash)"] {
            var build = Build()
            build.notes = notes
            #expect(AppUpdate.changesAddress(build.manifest, channel: Self.channel) == nil, "\(notes)")
        }
        // A build that is not offered: this one runs already, it is held, or it needs a newer macOS.
        var held = Self.listed(body), newer = Self.listed(body)
        held.hold = true
        newer.minimum = "26.0"
        for (name, build, installed) in [("the build that runs", Self.listed(body), AppVersion(name: "2026.11.1", build: 42)),
                                         ("a held build", held, AppVersion(name: "2026.10.1", build: 12)),
                                         ("a build for a newer macOS", newer, AppVersion(name: "2026.10.1", build: 12))] {
            let asked = Asked()
            let reading = try await readWithList(build, list: (200, body), installed: installed, asked: asked)
            #expect(!reading.offered && reading.changes == nil && asked.count == 1, "\(name)")
        }
    }

    /// **The read of the list never holds the update** (the readers' round 2): it ends within
    /// `AppUpdateChannel.listWait`, so an Update and Restart, or the install of a build, which waits for the read, waits
    /// no longer; and a read of the list that fails itself (no answer, none in time, a 5xx) keeps the earlier list of
    /// the same version and build, so one failed read does not take the row's words away, while a 404 (the list was
    /// taken down) gives none. Bug: the read of the list has no limit of its own (only the 20 s of a silent network,
    /// after a whole body), a failed read gives "Update" alone, a list taken down stays on each Mac that read it until
    /// the next build, or a list of another build is kept.
    @Test func aListReadThatFailsOrTakesTooLongHoldsNothingAndKeepsTheEarlierList() async throws {
        let body = try Self.listBody()
        let earlier = try #require(AppUpdateChanges(version: "2026.11.1", build: 42, lines: ["The list read before"], count: 1))
        let started = Date()
        let slow = try await readWithList(Self.listed(body), list: (200, body), earlier: earlier, listWait: 0.2, listTakes: 30)
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(slow.offered && slow.changes == earlier)
        for (name, list) in [("no answer", nil), ("an error of the site", (500, body)), ("a site that restarts", (503, body))]
                as [(String, (Int, Data)?)] {
            let reading = try await readWithList(Self.listed(body), list: list, earlier: earlier)
            #expect(reading.offered && reading.changes == earlier, "\(name)")
        }
        // A list that is gone is no list, a list of another build is not this build's, and a file that its check
        // refuses is no list.
        for status in [404, 410, 403] {
            let gone = try await readWithList(Self.listed(body), list: (status, body), earlier: earlier)
            #expect(gone.offered && gone.changes == nil, "\(status)")
        }
        let older = try #require(AppUpdateChanges(version: "2026.10.1", build: 12, lines: ["An older list"], count: 1))
        let otherBuild = try await readWithList(Self.listed(body), list: nil, earlier: older)
        #expect(otherBuild.offered && otherBuild.changes == nil)
        let refused = try await readWithList(Self.listed(body), list: (200, try Self.listBody(count: 4)), earlier: earlier)
        #expect(refused.offered && refused.changes == nil)
        #expect(AppUpdateChannel.listWait == 5)
    }

    /// **A list's answer is read to one byte past its limit and no further** (the readers' round 2): the real read
    /// takes at most `AppUpdateChanges.fileMost` + 1 bytes, which `AppUpdate.readChanges` then refuses. Bug: an answer
    /// of any length is loaded whole before the 16 KB check.
    @Test func aListAnswerIsReadOnlyToOneBytePastItsLimit() async throws {
        let endless = AsyncStream<UInt8>(unfolding: { 0x20 })
        let most = AppUpdateChanges.fileMost + 1
        let read = try await AppUpdateChannel.capped(endless, most: most)
        #expect(read.count == most)
        let short = AsyncStream<UInt8> { going in
            for byte in Data("{}".utf8) { going.yield(byte) }
            going.finish()
        }
        let whole = try await AppUpdateChannel.capped(short, most: most)
        #expect(whole == Data("{}".utf8))
    }

    /// **A list keeps its rules, or there is none**, so the row needs no guess (the App shell area's ask): 1 to 50
    /// lines, a count of at least its lines, and the file's four fields (the rule of one line is held to the vectors'
    /// lines, `SharedVectorsTests`). Bug: a list of no line gives the row no `lines[0]`, a count below the lines gives
    /// "and -1 more", or 51 lines pass the limit that the file's 16 KB and the window count on.
    @Test func aListThatBreaksARuleIsNoList() throws {
        func read(_ body: Data) -> AppUpdateChanges? {
            AppUpdate.readChanges(body, sha256: Self.hex(body), manifest: Build().manifest)
        }
        let widest = Array(repeating: String(repeating: "x", count: 140), count: 50)
        let widestBody = try Self.listBody(count: 50, lines: widest)
        let oneBody = try Self.listBody(count: 1, lines: ["One change"])
        #expect(read(widestBody)?.lines == widest)
        #expect(read(oneBody)?.count == 1)
        let broken: [([String], Int)] = [([], 0), ([], 3), (["one", "two"], 1), (Array(repeating: "a", count: 51), 51),
                                         (["one", ""], 2)]
        for (lines, count) in broken {
            let body = try Self.listBody(count: count, lines: lines)
            #expect(read(body) == nil, "\(lines) \(count)")
            #expect(AppUpdateChanges(version: "2026.11.1", build: 42, lines: lines, count: count) == nil, "\(lines)")
        }
        let noCount: [String: Any] = ["version": "2026.11.1", "build": 42, "lines": ["a"]]
        let wrongForm = [try JSONSerialization.data(withJSONObject: noCount),
                         try Self.listBody(extra: ["notes": "more"]), try Self.listBody(lines: ["a", 5] as [Any]),
                         try Self.listBody(count: "3"), Data("not json".utf8), Data(#"["a list"]"#.utf8)]
        for body in wrongForm { #expect(read(body) == nil, "\(String(decoding: body, as: UTF8.self))") }
    }

    /// **The kept build keeps only the list of its own version and build** (the App shell area's ask: the row draws in
    /// the launch's first frame from `WaitingBuild`): the list goes to disk and back with its build; a list of another
    /// version or build, a list that breaks a rule on disk, and a file kept before lists came give nil, and the build
    /// still waits. Bug: the row shows the list of an older update over a newer build, or a damaged list on disk loses
    /// the waiting build.
    @Test func aKeptBuildKeepsOnlyTheListOfItsOwnVersionAndBuild() throws {
        let manifest = Build().manifest
        let list = try #require(AppUpdateChanges(version: "2026.11.1", build: 42, lines: ["One change"], count: 1))
        let kept = WaitingBuild(manifest, changes: list)
        #expect(kept.changes == list)
        #expect(WaitingBuild.kept(try JSONEncoder().encode(Optional(kept)))?.changes == list)
        #expect(WaitingBuild(manifest, changes: AppUpdateChanges(version: "2026.10.1", build: 42, lines: ["Older"],
                                                                 count: 1)).changes == nil)
        #expect(WaitingBuild(manifest, changes: AppUpdateChanges(version: "2026.11.1", build: 41, lines: ["Older"],
                                                                 count: 1)).changes == nil)
        #expect(WaitingBuild.kept(Data(#"{"version": "2026.11.1", "build": 42}"#.utf8)) == WaitingBuild(manifest))
        // From a reading, as the app keeps it: the build that it offers with its list, and nothing when it offers none.
        let offered = AppUpdateReading(status: 200, says: "", manifest: manifest, offered: true, changes: list)
        #expect(WaitingBuild(reading: offered) == kept)
        #expect(WaitingBuild(reading: AppUpdateReading(status: 200, says: "", manifest: manifest, current: true,
                                                       changes: list)) == nil)
        #expect(WaitingBuild(reading: AppUpdateReading(status: 0, says: "", unreachable: true)) == nil)
        for other in [#"{"version": "2026.10.1", "build": 12, "count": 1, "lines": ["Older"]}"#,
                      #"{"version": "2026.11.1", "build": 42, "count": 0, "lines": []}"#,
                      #"{"version": "2026.11.1", "build": 42, "count": 1, "lines": ["one\ntwo"]}"#, #""a list""#] {
            let file = Data((#"{"version": "2026.11.1", "build": 42, "changes": "# + other + "}").utf8)
            #expect(WaitingBuild.kept(file) == WaitingBuild(manifest), "\(other)")
        }
    }

    /// **The Mac app keeps the waiting build with its list** (the readers' round 2): its target has no tests, so its
    /// source is read, with each run of spaces and line ends as one space. Bug: the keep goes back to
    /// `WaitingBuild.init` of the manifest alone, and the next launch's first frame says "Update" alone.
    @Test func theMacAppKeepsTheWaitingBuildFromItsReading() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let model = try String(contentsOf: app.appendingPathComponent("Sources/Founderizer/AppUpdateModel.swift"),
                               encoding: .utf8).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(model.contains("store.keepForNextLaunch(reading.flatMap(WaitingBuild.init(reading:)), as: \"app-update\")"))
        #expect(!model.contains("WaitingBuild.init)") && !model.contains("WaitingBuild($0"))
        // Each read of the channel hands over the list that the app holds, and each keep the read that decided.
        #expect(model.components(separatedBy: ".read(installed: running, earlier: listed)").count == 4)
        #expect(!model.contains("decided(store)"))
    }

    /// What the injected read was asked, kept where a `@Sendable` closure may write it.
    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [(url: URL, headers: [String: String])] = []
        func note(_ url: URL, _ headers: [String: String] = [:]) {
            lock.lock(); defer { lock.unlock() }
            seen.append((url, headers))
        }
        var count: Int { lock.lock(); defer { lock.unlock() }; return seen.count }
        var last: (url: URL, headers: [String: String])? { lock.lock(); defer { lock.unlock() }; return seen.last }
    }
}
