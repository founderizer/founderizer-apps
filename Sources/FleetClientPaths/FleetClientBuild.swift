import Darwin
import Foundation
#if os(macOS)
import Security
#endif

/// The app and its command line program must select the same state before either opens a file.
///
/// A development build is isolated: it keeps Application Support/Founderizer-Dev, ~/.founderizer-dev and the
/// com.founderizer.app.dev defaults domain, and it reaches only a loopback hub. A build is a development build when it
/// is a debug build, or when its outermost app is not signed with a Developer ID, as every release is. A release stays
/// live wherever the customer put it (~/Applications, a copy that Finder renamed, the disk image), so its updates keep
/// coming. An ad hoc build is isolated, also at /Applications/Founderizer.app. `--connect-live-fleet`, or
/// FOUNDERIZER_LIVE_FLEET=1, which the app passes on to the programs that it starts, makes a development build live.
public struct FleetClientBuild: Sendable {
    public let isolated: Bool
    public static let development = Self(debug: true, developerID: false, arguments: [], testing: false)
    public static let liveArgument = "--connect-live-fleet"
    public static let liveVariable = "FOUNDERIZER_LIVE_FLEET"

    public init(debug: Bool, developerID: Bool, arguments: [String], environment: [String: String] = [:], testing: Bool) {
        isolated = (debug || !developerID) && !testing && !Self.liveOptIn(arguments: arguments, environment: environment)
    }

    public static func liveOptIn(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains(liveArgument) || environment[liveVariable] == "1"
    }

    /// The build of the program at `executable`. The signature that counts is the outermost app's (`appPath`), or the
    /// program's own outside an app. `signed` reads it, and a build that is isolated or live anyway reads none.
    public static func of(debug: Bool, executable: String?, bundle: String, arguments: [String],
                          environment: [String: String], testing: Bool, signed: (String) -> Bool) -> Self {
        let app = appPath(executable: executable, bundle: bundle)
        let code = app.hasSuffix(".app") ? app : executable ?? app
        let decided = debug || testing || liveOptIn(arguments: arguments, environment: environment)
        return Self(debug: debug, developerID: !decided && signed(code), arguments: arguments,
                    environment: environment, testing: testing)
    }

    /// Check the runner itself. A test argument or a checkout with "test" in its name is not a runner.
    public static let inTestRun: Bool = {
        let process = ProcessInfo.processInfo
        let bundle = Bundle.main
        let runner = bundle.executableURL?.lastPathComponent ?? process.processName
        return NSClassFromString("XCTestCase") != nil || process.environment["XCTestConfigurationFilePath"] != nil
            || bundle.bundleURL.pathExtension == "xctest" || runner == "xctest" || runner == "swiftpm-testing-helper"
            || runner.hasSuffix("PackageTests.xctest")
            || (runner.hasSuffix("PackageTests") && bundle.executableURL?.pathComponents.contains {
                $0.hasSuffix(".xctest")
            } == true)
    }()

    public static let current: Self = {
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        // The variable as it is now: the setup service sets it after its start for an app that was opened live.
        let environment = getenv(liveVariable).map { [liveVariable: String(cString: $0)] } ?? [:]
        let arguments = ProcessInfo.processInfo.arguments
        #if os(macOS)
        return of(debug: debug, executable: Bundle.main.executableURL?.resolvingSymlinksInPath().path,
                  bundle: Bundle.main.bundleURL.resolvingSymlinksInPath().path, arguments: arguments,
                  environment: environment, testing: inTestRun, signed: developerIDSigned(path:))
        #elseif targetEnvironment(simulator)
        // A simulator is a program of this Mac: Fleet Mobile there reads the Mac user's home (`OwnerMacKey.home`) and
        // calls from the Mac's address. A debug run is isolated as a debug Mac build is; a simulator has no Developer ID.
        return Self(debug: debug, developerID: true, arguments: arguments, environment: environment, testing: inTestRun)
        #else
        // Fleet Mobile on an iPhone has its own app container and device credentials.
        return Self(debug: false, developerID: true, arguments: [], testing: false)
        #endif
    }()

    /// Apple's mark of a Developer ID application on the leaf certificate, and of the Developer ID authority on its
    /// issuer. Every build that `release.sh` makes carries both.
    public static let developerIDRequirement = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] "
        + "and certificate leaf[field.1.2.840.113635.100.6.1.13]"

    #if os(macOS)
    /// Whether the code at `path` is signed with a Developer ID. The check reads the signature and its certificates,
    /// not each file of the bundle, so a start pays milliseconds for it.
    public static func developerIDSigned(path: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(developerIDRequirement as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess
    }

    /// Whether the process `pid` was started with `--connect-live-fleet`. The setup service asks it of the app that
    /// connects to it, because launchd starts an XPC service with an environment of its own, and macOS gives another
    /// process's arguments but not its environment: the service follows the app's argument, not the variable.
    public static func liveOptIn(pid: pid_t) -> Bool {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return false }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return false }
        let count = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        // The executable's path, then the arguments, each ending in NUL, with more NULs after the path.
        let words = buffer[MemoryLayout<Int32>.size..<size].split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        guard count >= 1, words.count > count else { return false }
        return words[1...count].contains(liveArgument)
    }
    #endif

    /// A program inside the app (its command line program, its XPC service) takes the place of the outermost app.
    /// Foundation reports the executable's directory as the bundle of a command line tool, and the .xpc folder as the
    /// bundle of an XPC service.
    public static func appPath(executable: String?, bundle: String) -> String {
        let parts = (executable as NSString?)?.pathComponents ?? []
        return parts.firstIndex { $0.hasSuffix(".app") }.map { NSString.path(withComponents: Array(parts[...$0])) } ?? bundle
    }

    public var defaultsDomain: String { isolated ? "com.founderizer.app.dev" : "com.founderizer.app" }

    public func appDirectory(in support: URL) -> URL {
        support.appendingPathComponent(isolated ? "Founderizer-Dev" : "Founderizer", isDirectory: true)
    }

    public func clientDirectory(in home: URL) -> URL {
        home.appendingPathComponent(isolated ? ".founderizer-dev" : ".founderizer", isDirectory: true)
    }

    /// A development process can use a local test hub without consulting the production settings or resolving DNS.
    public func permitsHub(_ url: URL) -> Bool {
        guard isolated else { return true }
        guard let host = url.host(percentEncoded: false)?.lowercased() else { return false }
        if host == "localhost" || host == "[::1]" || host == "::1" { return true }
        var ipv4 = in_addr()
        return inet_pton(AF_INET, host, &ipv4) == 1 && UInt32(bigEndian: ipv4.s_addr) >> 24 == 127
    }
}
