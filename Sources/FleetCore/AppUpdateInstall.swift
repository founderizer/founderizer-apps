#if os(macOS)
import CryptoKit
import Foundation
import Security

/// Taking a checked Mac build and putting it in place of this one (the owner's requirement 10).
///
/// Nothing here runs by itself. The owner presses Update, and this is what that press does: download the zip the
/// manifest named, check its size and its checksum, unpack it, check that the bundle inside is the one the
/// manifest described and is signed by whoever signed the app that is running, and only then move it into place.
/// Every step can fail, and a step that fails leaves the Mac exactly as it was — the app the owner is using is
/// moved aside for the length of one rename, and put back if the new one does not land.
///
/// **Two signatures, both of them necessary.** The Ed25519 signature on the manifest says that our channel sent
/// this build; Apple's own code signature on the bundle says that the owner's Developer ID made it. A channel
/// that is taken over can change the manifest but cannot produce a bundle Apple's check accepts, and a build
/// signed by somebody else cannot be announced by our channel. This is what Sparkle's EdDSA key buys, bought
/// instead with the notarization the product already needs.
public struct AppUpdateInstaller: Sendable {
    /// The application bundle to replace: this app's own, unless a test says otherwise.
    public let bundle: URL
    /// What the new bundle must call itself. A build that is not Founderizer is never put in Founderizer's place.
    public let identifier: String
    /// The Apple Developer team that signed the app that is running, or nil when it is signed ad hoc — a build
    /// made on the owner's own Mac, before the Apple paperwork of `APPLE-SETUP.md` is done. The new build must
    /// match: ad hoc accepts ad hoc, Developer ID accepts that one team and nothing else.
    public let team: String?
    /// The code-signature check. The real one is Apple's; a test puts its own here, because this package ships no
    /// signed build to check against.
    private let verifyCode: @Sendable (URL, String) throws -> Void
    private let download: @Sendable (URL, Int, @Sendable @escaping (Double) -> Void) async throws -> URL

    public init(bundle: URL = Bundle.main.bundleURL,
                identifier: String = Bundle.main.bundleIdentifier ?? "com.founderizer.app",
                team: String? = AppUpdateInstaller.signingTeam(of: Bundle.main.bundleURL),
                verifyCode: (@Sendable (URL, String) throws -> Void)? = nil,
                download: (@Sendable (URL, Int, @Sendable @escaping (Double) -> Void) async throws -> URL)? = nil) {
        self.bundle = bundle
        self.identifier = identifier
        self.team = team
        self.verifyCode = verifyCode ?? AppUpdateInstaller.checkSignature
        self.download = download ?? AppUpdateInstaller.fetch
    }

    /// Where an update stands, for the one line under the button.
    public enum Step: Equatable, Sendable {
        /// 0 to 1, or -1 when the channel did not say how big the download is.
        case downloading(Double)
        case checking
        case installing
        case installed

        public var says: String {
            switch self {
            case .downloading(let part):
                return part < 0 ? String(l10n: "Downloading…") : String(l10n: "Downloading… \(Int(part * 100))%")
            case .checking: return String(l10n: "Checking what was downloaded…")
            case .installing: return String(l10n: "Putting the new Founderizer in place…")
            case .installed: return String(l10n: "Founderizer is updated. It restarts now.")
            }
        }
    }

    /// Download, check, and replace. It answers where the new app is, which is where the old one was.
    ///
    /// - Parameter progress: called as each step begins. It is called from a task of this method's, so the screen
    ///   hops to the main actor itself.
    @discardableResult
    public func install(_ manifest: AppManifest,
                        progress: @Sendable @escaping (Step) -> Void = { _ in }) async throws -> URL {
        try canReplace()
        guard let url = URL(string: manifest.url) else { throw AppUpdateFailure.manifest }
        let work = try AppUpdateInstaller.workFolder()
        defer { try? FileManager.default.removeItem(at: work) }

        progress(.downloading(-1))
        let zip = work.appendingPathComponent("Founderizer.zip")
        let downloaded = try await download(url, manifest.size) { progress(.downloading($0)) }
        try? FileManager.default.removeItem(at: zip)
        try FileManager.default.moveItem(at: downloaded, to: zip)

        progress(.checking)
        try AppUpdateInstaller.checkBytes(of: zip, against: manifest)
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        let new = try await AppUpdateInstaller.unpack(zip, into: unpacked)
        try checkBundle(new, against: manifest)
        try verifyCode(new, AppUpdateInstaller.requirement(identifier: identifier, team: team))

        progress(.installing)
        try AppUpdateInstaller.swap(new, over: bundle)
        progress(.installed)
        return bundle
    }

    // ------------------------------------------------------------ what must be true before anything is downloaded

    /// Whether this app can replace itself at all, with the reason when it cannot. The screen asks this before it
    /// offers the button, so the owner is never told to press something that cannot work.
    public func canReplace() throws {
        guard !bundle.path.contains("/AppTranslocation/") else { throw AppUpdateFailure.translocated }
        let parent = bundle.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw AppUpdateFailure.readOnly(parent.path)
        }
    }

    /// nil when this app can replace itself, or the line that says why it cannot.
    public var cannotReplace: String? {
        do { try canReplace(); return nil } catch { return (error as? AppUpdateFailure)?.errorDescription }
    }

    // ------------------------------------------------------------ the checks

    /// The size and the checksum of what was downloaded, against what the signed manifest said they would be.
    static func checkBytes(of file: URL, against manifest: AppManifest) throws {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? nil
        guard size == manifest.size else { throw AppUpdateFailure.size }
        guard try digest(of: file) == manifest.sha256 else { throw AppUpdateFailure.checksum }
    }

    /// The SHA-256 of a file, read in pieces so that a build of any size costs one megabyte of memory.
    static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let piece = try handle.read(upToCount: 1024 * 1024), !piece.isEmpty { hasher.update(data: piece) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The bundle inside the zip, which must be the one the manifest described. A manifest that names one version
    /// and a bundle that is another is a mismatch, and a mismatch is refused rather than guessed at.
    func checkBundle(_ app: URL, against manifest: AppManifest) throws {
        let read = try AppUpdateInstaller.identity(of: app)
        guard read.identifier == identifier else { throw AppUpdateFailure.notFounderizer(read.identifier) }
        guard read.build == manifest.build, read.version == manifest.version else {
            throw AppUpdateFailure.mismatch(said: String(l10n: "\(manifest.version) (build \(manifest.build))"),
                                            found: String(l10n: "\(read.version) (build \(read.build))"))
        }
    }

    /// What an application bundle says it is.
    static func identity(of app: URL) throws -> (identifier: String, version: String, build: Int) {
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist), data.count <= 1024 * 1024,
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String,
              let build = Int((info["CFBundleVersion"] as? String) ?? "") else {
            throw AppUpdateFailure.unreadableBundle
        }
        return (identifier, version, build)
    }

    /// What the new bundle's code signature must satisfy.
    ///
    /// With a team: Apple's own anchor, our bundle identifier, and that team's certificate — the designated
    /// requirement of a Developer ID build, which nobody else can satisfy. Without one: the identifier alone,
    /// which is all an ad-hoc build can prove, and the screen says as much so that nobody mistakes a development
    /// build for a checked one.
    public static func requirement(identifier: String, team: String?) -> String {
        guard let team, !team.isEmpty else { return "identifier \"\(identifier)\"" }
        return "anchor apple generic and identifier \"\(identifier)\" "
            + "and certificate leaf[subject.OU] = \"\(team)\""
    }

    /// Apple's own check of a bundle, against that requirement: every architecture, and the nested code too, so a
    /// changed helper inside the bundle is caught as well as a changed main executable.
    public static func checkSignature(of app: URL, requirement text: String) throws {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else {
            throw AppUpdateFailure.unsigned
        }
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement else { throw AppUpdateFailure.unsigned }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let status = SecStaticCodeCheckValidity(code, flags, requirement)
        guard status == errSecSuccess else { throw AppUpdateFailure.wrongSignature(status) }
    }

    /// The Apple Developer team that signed a bundle, or nil when it is signed ad hoc or not at all.
    public static func signingTeam(of app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let read = info as? [String: Any] else { return nil }
        let team = read[kSecCodeInfoTeamIdentifier as String] as? String
        return (team?.isEmpty ?? true) ? nil : team
    }

    // ------------------------------------------------------------ the pieces that touch the disk

    /// A folder of this run's own, inside the system's temporary area and readable by nobody else.
    static func workFolder() throws -> URL {
        let work = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("founderizer-update-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return work
    }

    /// `ditto -x -k`, which is how a Mac unpacks an application zip: it keeps the symbolic links and the extended
    /// attributes that a bundle's code signature is computed over, and `unzip` does not.
    static func unpack(_ zip: URL, into folder: URL) async throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let answer = try await LocalShell.run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path], timeout: 300)
        guard answer.ok else { throw AppUpdateFailure.cannotUnpack(answer.lines.last ?? String(l10n: "ditto refused the download")) }
        let inside = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard inside.count == 1, let app = inside.first else { throw AppUpdateFailure.notOneApp(inside.count) }
        return app
    }

    /// The replacement itself: the old app aside, the new one in its place, the old one to the trash. If the new
    /// one does not land, the old one goes back and the Mac is as it was.
    static func swap(_ new: URL, over old: URL) throws {
        let files = FileManager.default
        let aside = old.deletingLastPathComponent()
            .appendingPathComponent(".\(old.lastPathComponent).replaced-\(UUID().uuidString)")
        try files.moveItem(at: old, to: aside)
        do { try files.moveItem(at: new, to: old) } catch {
            try? files.moveItem(at: aside, to: old)
            throw AppUpdateFailure.cannotReplace(error.localizedDescription)
        }
        if (try? files.trashItem(at: aside, resultingItemURL: nil)) == nil { try? files.removeItem(at: aside) }
    }

    /// The download, straight to a file, with the progress the owner watches. It refuses a body bigger than the
    /// manifest said before it has written it, so a channel that promises ten megabytes cannot send a gigabyte; that
    /// stop is `AppUpdateFailure.size`, never the cancel of the owner's own task. The session is invalidated when the
    /// download ends, so no session of an earlier press stays in memory.
    private static let fetch: @Sendable (URL, Int, @Sendable @escaping (Double) -> Void) async throws -> URL = {
        url, size, progress in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 3600
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("application/zip", forHTTPHeaderField: "Accept")
        let watcher = DownloadWatcher(expected: size, report: progress)
        let file: URL, answer: URLResponse
        do {
            (file, answer) = try await session.download(for: request, delegate: watcher)
        } catch {
            if watcher.tooLarge { throw AppUpdateFailure.size }
            throw error
        }
        guard !watcher.tooLarge else {
            try? FileManager.default.removeItem(at: file)
            throw AppUpdateFailure.size
        }
        guard let http = answer as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: file)
            throw AppUpdateFailure.download((answer as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return file
    }

    /// The progress of one download, and the one rule the task itself enforces: a body larger than the manifest
    /// promised is stopped while it is arriving. Its `State` says which of the two ends a cancel of the task is: its
    /// own stop of a body that is too large, or any other (the owner's own task).
    final class DownloadWatcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        enum State: Equatable { case receiving, tooLarge }

        private let expected: Int
        private let report: @Sendable (Double) -> Void
        private let lock = NSLock()
        private var state = State.receiving

        init(expected: Int, report: @escaping @Sendable (Double) -> Void) {
            self.expected = expected
            self.report = report
        }

        /// The watcher stopped the task: the body passed what the manifest promised.
        var tooLarge: Bool { lock.withLock { state == .tooLarge } }

        /// One part written: `true` when it is the part that makes the body too large (the task is to be cancelled
        /// once).
        func wrote(_ done: Int64) -> Bool {
            lock.withLock {
                guard state == .receiving, done > Int64(expected) else { return false }
                state = .tooLarge
                return true
            }
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64,
                        totalBytesWritten done: Int64, totalBytesExpectedToWrite total: Int64) {
            if wrote(done) { downloadTask.cancel() }
            guard !tooLarge else { return }
            report(total > 0 ? min(1, Double(done) / Double(total)) : -1)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }
}

/// What stopped an update, in the owner's own words. Every one of them leaves this Mac as it was.
public enum AppUpdateFailure: LocalizedError, Equatable, Sendable {
    case manifest
    case translocated
    case readOnly(String)
    case download(Int)
    case size
    case checksum
    case cannotUnpack(String)
    case notOneApp(Int)
    case unreadableBundle
    case notFounderizer(String)
    case mismatch(said: String, found: String)
    case unsigned
    case wrongSignature(OSStatus)
    case cannotReplace(String)

    public var errorDescription: String? {
        switch self {
        case .manifest:
            return String(l10n: "The channel's answer did not name a download this app could fetch.")
        case .translocated:
            return String(l10n: "Founderizer is running from a copy macOS made for it, which cannot be replaced. Move Founderizer to your Applications folder and open it from there.")
        case .readOnly(let folder):
            return String(l10n: "Founderizer cannot write to \(folder), so it cannot replace itself there. Move it to your Applications folder, or download the new build yourself.")
        case .download(let status):
            return String(l10n: "The download did not start (\(status)). Nothing on this Mac changed.")
        case .size:
            return String(l10n: "The download is not the size the signed manifest promised. Nothing was unpacked.")
        case .checksum:
            return String(l10n: "The download does not match the checksum our channel signed. It was thrown away and nothing on this Mac changed.")
        case .cannotUnpack(let says):
            return String(l10n: "The download could not be unpacked: \(says)")
        case .notOneApp(let count):
            return count == 0 ? String(l10n: "The download holds no application.")
                : String(l10n: "The download holds \(count) applications, and an update is one.")
        case .unreadableBundle:
            return String(l10n: "The application in the download does not say which version it is.")
        case .notFounderizer(let identifier):
            return String(l10n: "The download holds \(identifier), which is not Founderizer. Nothing was installed.")
        case .mismatch(let said, let found):
            return String(l10n: "Our channel signed \(said) and the download holds \(found). Nothing was installed.")
        case .unsigned:
            return String(l10n: "The application in the download carries no code signature this Mac can read.")
        case .wrongSignature(let status):
            return String(l10n: "The application in the download is not signed by whoever signed the Founderizer you are running (\(Int(status))). Nothing was installed.")
        case .cannotReplace(let says):
            return String(l10n: "Founderizer could not be replaced: \(says). The build you were using is back in its place.")
        }
    }
}

/// **The start of the new build after an install** (`AppAutoUpdate.relaunch`). Until 20 November 2026 the app opened
/// the new build as a second instance while it still ran, and quit after. The new instance took the old one as its
/// parent, so LaunchServices kept the old entry ("exited-with-subordinates"), and the Dock showed two Founderizer
/// icons: the pinned one on the old entry, with no window, and a second one with the window (seen after 0.1.384). Now
/// the app starts a waiter and quits. The waiter waits until the app's process is gone, then opens the new build with
/// `/usr/bin/open`, behind the app in front (`-g`) when the new build does not come to the front. A quit that the app
/// refuses leaves the waiter waiting: the new build starts when the app ends.
public enum AppRelaunch {
    /// The program that opens the new build, as Finder opens an application.
    public static let opener = "/usr/bin/open"

    /// Starts the waiter of the process `pid`, which then opens `bundle`: in front, or behind (`-g`) when `front` is
    /// false. The waiter is a session of its own (`POSIX_SPAWN_SETSID`), with /dev/null and no other descriptor of
    /// this process, every signal at its default and none blocked: nothing that ends the app ends it, and it holds no
    /// pipe or socket of the app's. Its pid, or nil when it did not start; then nothing opens the new build, and the
    /// caller does it another way. `opener` is a test's own.
    public static func start(waitingFor pid: Int32, bundle: URL, front: Bool,
                             opener: String = AppRelaunch.opener) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            let mode = descriptor == STDIN_FILENO ? O_RDONLY : O_WRONLY
            guard posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", mode, 0) == 0 else { return nil }
        }
        var defaults = sigset_t(), unblocked = sigset_t()
        sigfillset(&defaults); sigemptyset(&unblocked)
        guard posix_spawnattr_setsigdefault(&attributes, &defaults) == 0,
              posix_spawnattr_setsigmask(&attributes, &unblocked) == 0,
              posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                           | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)) == 0
        else { return nil }
        var argv = (["/bin/sh", "-c", script, "founderizer-relaunch", String(pid), opener] + (front ? [] : ["-g"])
                    + [bundle.path]).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var waiter: pid_t = 0
        return posix_spawn(&waiter, "/bin/sh", &actions, &attributes, &argv, environ) == 0 ? waiter : nil
    }

    /// The waiter: it asks every fifth of a second whether the app's process is there. When the process is gone, it
    /// waits one more second, in which LaunchServices lets go of the app's entry: else `open` could bring that entry
    /// forward and start nothing. Then it opens the new build.
    static let script = """
        pid=$1; opener=$2; shift 2
        while /bin/kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.2; done
        /bin/sleep 1
        exec "$opener" "$@"
        """
}

#endif
