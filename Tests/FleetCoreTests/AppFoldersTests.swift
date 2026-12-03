import Foundation
import Testing
@testable import FleetCore

struct AppFoldersTests {
    private let installed = "/Applications/Founderizer.app"
    private let checkout = "/tmp/build/Founderizer.app"
    private let support = URL(fileURLWithPath: "/sample/Library/Application Support")
    private let home = URL(fileURLWithPath: "/sample")
    private let fleet = URL(string: "http://100.64.0.7:8765")!
    private let local = URL(string: "http://127.0.0.1:8765")!

    @Test func aDevelopmentBuildKeepsItsOwnStateAndCannotUseARemoteHub() {
        for (debug, developerID) in [(true, true), (false, false), (true, false)] {
            let build = AppFolders.Build(debug: debug, developerID: developerID, arguments: [], testing: false)
            #expect(build.appDirectory(in: support).path == support.path + "/Founderizer-Dev")
            #expect(build.clientDirectory(in: home).path == home.path + "/.founderizer-dev")
            #expect(build.defaultsDomain == "com.founderizer.app.dev")
            #expect(!build.permitsHub(fleet))
            #expect(build.permitsHub(local))
        }
    }

    @Test func aReleaseExplicitOptInAndInjectedTestHomesKeepTheirPaths() {
        let cases: [(Bool, Bool, [String], [String: String], Bool)] = [
            (false, true, [], [:], false), (true, false, ["--connect-live-fleet"], [:], false),
            (true, false, [], ["FOUNDERIZER_LIVE_FLEET": "1"], false), (true, false, [], [:], true)]
        for (debug, developerID, arguments, environment, testing) in cases {
            let build = AppFolders.Build(debug: debug, developerID: developerID, arguments: arguments,
                                         environment: environment, testing: testing)
            #expect(build.appDirectory(in: support).path == support.path + "/Founderizer")
            #expect(build.clientDirectory(in: home).path == home.path + "/.founderizer")
            #expect(build.defaultsDomain == "com.founderizer.app")
            #expect(build.permitsHub(fleet))
        }
        #expect(AppFolders.Build(debug: true, developerID: false, arguments: [],
                                 environment: ["FOUNDERIZER_LIVE_FLEET": "0"], testing: false).isolated)
    }

    /// The signature decides, never the place. A bug here: a customer's release in ~/Applications, a copy that Finder
    /// renamed or the app on its disk image reads the development state, refuses its hub and takes no update; or an ad
    /// hoc build at /Applications/Founderizer.app reads the live fleet.
    @Test func aDeveloperIDReleaseStaysLiveWhereverItIsAndAnAdHocBuildIsIsolatedAnywhere() {
        let signed: Set<String> = ["/Users/someone/Applications/Founderizer.app", "/Applications/Founderizer 2.app",
                                   "/Volumes/Founderizer/Founderizer.app"]
        func build(_ executable: String, debug: Bool = false, arguments: [String] = []) -> (AppFolders.Build, [String]) {
            var read: [String] = []
            let bundle = (executable as NSString).deletingLastPathComponent
            let made = AppFolders.Build.of(debug: debug, executable: executable, bundle: bundle, arguments: arguments,
                                           environment: [:], testing: false) { path in
                read.append(path)
                return signed.contains(path)
            }
            return (made, read)
        }
        for app in signed {
            for inside in ["Contents/MacOS/Founderizer", "Contents/MacOS/founderizer-cli",
                           "Contents/XPCServices/com.founderizer.setup.xpc/Contents/MacOS/FleetSetupService"] {
                let (release, read) = build(app + "/" + inside)
                #expect(!release.isolated, "\(app)/\(inside)")
                #expect(read == [app], "the outermost app's signature counts")
                #expect(release.appDirectory(in: support).path == support.path + "/Founderizer")
                #expect(release.clientDirectory(in: home).path == home.path + "/.founderizer")
                #expect(release.defaultsDomain == "com.founderizer.app")
                #expect(release.permitsHub(fleet))
            }
        }
        let (adHoc, adHocRead) = build(installed + "/Contents/MacOS/Founderizer")
        #expect(adHoc.isolated && adHocRead == [installed])
        let (unbundled, unbundledRead) = build("/sample/checkout/.build/release/Founderizer")
        #expect(unbundled.isolated && unbundledRead == ["/sample/checkout/.build/release/Founderizer"])
        let (debug, debugRead) = build("/Users/someone/Applications/Founderizer.app/Contents/MacOS/Founderizer", debug: true)
        #expect(debug.isolated && debugRead.isEmpty, "a debug build reads no signature")
        let (opened, openedRead) = build(installed + "/Contents/MacOS/Founderizer", arguments: ["--connect-live-fleet"])
        #expect(!opened.isolated && openedRead.isEmpty)
        #expect(!AppFolders.Build.developerIDSigned(path: Bundle.main.bundlePath), "a test runner has no Developer ID")
        #expect(!AppFolders.Build.developerIDSigned(path: "/sample/missing/Founderizer.app"))
    }

    /// The setup service reads the live word of the app that connects to it, from the arguments that the app was
    /// started with. A bug here: a development app opened with --connect-live-fleet runs its Screen Sharing from the
    /// development SSH ledger, which has none of the live fleet's accounts.
    @Test func theLiveWordOfAnotherProcessIsReadFromItsStart() throws {
        func started(_ arguments: [String], environment: [String: String] = [:]) throws -> Bool {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", "sleep 30"] + arguments
            child.environment = environment.merging(["PATH": "/usr/bin:/bin"]) { first, _ in first }
            try child.run()
            defer { child.terminate(); child.waitUntilExit() }
            return AppFolders.Build.liveOptIn(pid: child.processIdentifier)
        }
        #expect(try started(["--connect-live-fleet"]))
        #expect(try started(["sh", "--other", "--connect-live-fleet"]))
        #expect(try !started(["sh", "--other"]))
        #expect(try !started(["sh"], environment: ["FOUNDERIZER_LIVE_FLEET": "1"]), "no process reads another's environment")
        #expect(!AppFolders.Build.liveOptIn(pid: getpid()))
    }

    /// The command line program and the setup XPC service of the installed app read the app's own state. A bug here:
    /// the setup service of a release reads its SSH ledger from Founderizer-Dev, and screen sharing finds no account.
    @Test func programsInsideTheInstalledAppTakeItsPlace() {
        for inside in ["Contents/MacOS/Founderizer", "Contents/MacOS/founderizer-cli",
                       "Contents/XPCServices/com.founderizer.setup.xpc/Contents/MacOS/FleetSetupService"] {
            let executable = installed + "/" + inside
            let bundle = (executable as NSString).deletingLastPathComponent
            #expect(AppFolders.Build.appPath(executable: executable, bundle: bundle) == installed)
        }
        let swiftRun = "/sample/checkout/.build/debug/Founderizer"
        #expect(AppFolders.Build.appPath(executable: swiftRun, bundle: "/sample/checkout/.build/debug")
                == "/sample/checkout/.build/debug")
        #expect(AppFolders.Build.appPath(executable: checkout + "/Contents/MacOS/Founderizer", bundle: checkout) == checkout)
    }

    @Test func aDevelopmentClientCannotReadTheInstalledClientsKeyForTheSameHub() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let live = AppFolders.Build(debug: true, developerID: false, arguments: ["--connect-live-fleet"], testing: false)
        let keys = OwnerMacKey.folder(home: directory, build: live)
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        let name = try #require(OwnerMacKey.name(hub: local))
        let sample = String(repeating: "x", count: 40)
        try Data(sample.utf8).write(to: keys.appendingPathComponent(name))
        let isolated = OwnerMacKey.folder(home: directory, build: .development)
        #expect(OwnerMacKey.key(in: isolated.appendingPathComponent(name)) == nil)
        #expect(OwnerMacKey.key(in: keys.appendingPathComponent(name)) == sample)
        #expect(!FileManager.default.fileExists(atPath: isolated.path))
    }

    @Test func pollingCannotStartInfrastructureWork() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Founderizer")
        // The store is `FleetStore.swift` and its extensions, `FleetStore+<part>.swift` (R25), read as one text, so a
        // call that moves to another of its files is still found.
        let parts = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0 == "FleetStore.swift" || ($0.hasPrefix("FleetStore+") && $0.hasSuffix(".swift")) }.sorted()
        #expect(parts.count > 1, "the store's files: \(parts)")
        let store = try parts.map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
            .joined(separator: "\n")
        #expect(store.components(separatedBy: "func start() {").count == 2, "the store has one poll")
        let pollStart = try #require(store.range(of: "func start() {"))
        let poll = try #require(store[pollStart.upperBound...].components(separatedBy: "\n    }").first)
        for helper in ["copies", "vaultModel", "keyModel", "accessModel", "hardeningModel", "doorModel", "madeModel",
                       "ownerSigning", "DoorSyncModel", "OwnerAccessModel", "OwnerSigning"] {
            #expect(!poll.contains(helper), "The poll started work owned by \(helper)")
        }
        let clientTimers = ["self.updates", "ErrorReportsSender.shared", "FirstRunReportsSender"]
        for line in poll.components(separatedBy: .newlines) where line.contains(".tick(") {
            let receiver = line.components(separatedBy: ".tick(")[0].trimmingCharacters(in: .whitespaces)
            #expect(clientTimers.contains(receiver), "Unexpected background work in the UI poll: \(receiver)")
        }
        #expect(!store.contains("vaultModel().tick"))
    }

    /// An isolated build reads a test hub on loopback, while this Mac's own Tailscale and SSH reach the live fleet: the
    /// work with the owner key never starts in it, and it finds no door. A bug here (R22, round 2): a debug build that a
    /// test hub answers finds the live door on this Mac's Tailscale at its start, and writes the test hub's view into
    /// the live door's access file over root's SSH, which ends every key card of the live fleet.
    @Test func anIsolatedBuildStartsNoOwnerKeyWorkAndFindsNoDoor() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Founderizer")
        for (file, head) in [("OwnerSigningCoordinator.swift", "func start(store: FleetStore) {"),
                             ("DoorSync.swift", "func provision(store: FleetStore) async -> Bool? {"),
                             ("DoorSync.swift", "private static func tailnet() async -> [DoorAccess.Device]? {")] {
            let text = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
            let start = try #require(text.range(of: head), "\(file) has no \(head)")
            let first = text[start.upperBound...].components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("//") } ?? ""
            #expect(first.hasPrefix("guard ") && first.contains("!AppFolders.build.isolated"),
                    "\(file): \(head) runs on in an isolated build")
        }
    }

    /// A path of the client's own state is made by `FleetClientBuild` alone, which chooses the live or the development
    /// one. A bug here: a new string ".founderizer" in another file reads or writes the live fleet's keys from a
    /// development build.
    @Test func noSourceOutsideTheFenceNamesTheClientsFolder() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let fence: Set<String> = ["FleetClientPaths/FleetClientBuild.swift", "FleetCore/AppFolders.swift"]
        // A string literal on one line, and in it the folder as a path component. "~/.founderizer" is words for a
        // person or an agent: Foundation never opens a path that starts with "~".
        let literal = try Regex(#""((?:[^"\\\n]|\\.)*)""#)
        let folder = try Regex(#"(?:^|/)\.founderizer(?:-dev)?(?:/|$)"#)
        var found: [String] = []
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
        while let file = files?.nextObject() as? URL {
            guard file.pathExtension == "swift" else { continue }
            let name = file.path.replacingOccurrences(of: sources.path + "/", with: "")
            guard !fence.contains(name) else { continue }
            for (number, line) in try String(contentsOf: file, encoding: .utf8).components(separatedBy: .newlines).enumerated() {
                let code = line.trimmingCharacters(in: .whitespaces)
                guard !code.hasPrefix("//") else { continue }
                for match in code.matches(of: literal) {
                    let text = String(match.output[1].substring ?? "").replacingOccurrences(of: "~/.founderizer", with: "~")
                    if text.contains(folder) { found.append("\(name):\(number + 1)") }
                }
            }
        }
        #expect(found.isEmpty, "Write the client's folder with FleetClientBuild.clientDirectory: \(found)")
    }
}
