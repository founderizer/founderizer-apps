import CryptoKit
import Foundation

/// Founderizer updating **itself**, the way a Mac app updates (the owner's requirement 10).
///
/// The fleet already updates itself from our signed release channel (PRODUCT.md 4.3, `Releases.swift`). The app
/// that drives the fleet had no delivery at all: no download, no check, no way to receive a fix. This is that way,
/// and it is deliberately the *same* way.
///
/// **Why not Sparkle.** Sparkle is what a Mac user's muscle memory expects and it is a good framework, but it
/// brings a second Ed25519 key, made on a different machine, kept in a different place, with its own appcast
/// format and its own trust root. This product sells one promise — that we hold nothing of the customer's and that
/// what we do send them can be checked — and one key the customer can read on one page is worth more than a
/// framework. Sparkle also names a fleet to a feed only by query parameters on the appcast URL. So the app checks a
/// release the way the hub checks one: our release key, a line format that no other message of ours can be read as,
/// and the signature deciding.
///
/// **The signature decides, never a URL and never a version string.** A manifest that does not verify against the
/// release key is not read, not recorded and not offered. This build carries those keys (`shippedKeys`), the lines
/// of the fleet repository's `release-key.pub`, which the website serves at `/.well-known/founderizer-keys`, and the
/// Mac's early key, the first key line of its `early-key.pub` (`earlyKeys`), which it trusts only while the fleet it
/// drives takes releases early (PRODUCT.md 4.3, "Who signs a release, and the two tracks"). The second key line of
/// that file, the release server's early key, signs fleet releases only and never a build, so no build carries it. A
/// build that carries none refuses every manifest and the screen says so, which is the safe state and not a gap: an
/// app that cannot check an update takes none.
///
/// **Only our side can refuse, never the Mac.** Founderizer has no subscription since 10 November 2026. Today's
/// channel still answers `401` or `402` to a fleet whose hub holds no token of the old subscription (PRODUCT.md 4.2),
/// and this app says that plainly, as what the channel answered. The open channel answers every fleet. Nothing here
/// refuses to work, nothing here expires, and the app that a person already has stays exactly as useful as it was.
public enum AppUpdate {
    /// Our channel, which is the hub's channel too: the platform's own address. founderizer.com is the marketing
    /// site (the owner, 21 November 2026), and no client reads from it. The hub's own `channel` overrides this when
    /// they differ, so a fleet pointed at another host needs no change here.
    public static let defaultChannel = "https://platform.founderizer.com"

    /// Where the channel answers with the newest Mac build.
    public static let path = "releases/app"

    /// The fleet this Mac drives, sent because today's channel answers by fleet. It is the sixteen hex characters of
    /// PRODUCT.md 4.2 and says nothing about its owner. It is a header and never a query parameter. It goes when the
    /// open channel, which needs no fleet, is the only one.
    public static let fleetHeader = "Founderizer-Fleet"

    /// The release public keys of this build: the lines of `release-key.pub` in the fleet repository, the keys that
    /// sign a build for every Mac. Every key of the set is trusted, so a key is replaced the way the hub replaces one
    /// (PRODUCT.md 4.3, "How a signing key is replaced").
    ///
    /// No private half is on any server: the approve key is in the Secure Enclave of the owner's Mac and signs only
    /// after the owner's Touch ID, and the spare is in the owner's own password manager. The website's own key signed
    /// every build up to 0.1.105, which brought these two, and is no longer here.
    public static let shippedKeys = """
        8Gc80zgZcWqA7nX3+lChW09v2cOSi0lfjf4OzFiY2Ao=
        pQ2RwJ1nL5KXI7dv6Pt71GHMqk61hMA0NQmPUwlSFiY=
        """

    /// The early keys of a build: the Mac's early key, the first key line of `early-key.pub`, which signs each build
    /// as it is published. The file's second key line, the release server's key, signs no build and is not here.
    /// This app trusts them only while the fleet it drives takes releases early (`ReleaseState.early`): the owner's
    /// own fleet and Macs, which take each build before any customer does.
    public static let earlyKeys = "VxNkV9MNGrcPp62dGE9/mQjXsfgq7WAfWfnNzWSGZe4="

    /// Whether this build can check a manifest at all. A build with no key offers nothing — which is the same
    /// answer the hub gives about a fleet with no key, so the screen says it once.
    public static var carriesKey: Bool { !keys(shippedKeys).isEmpty }

    /// The keys one read of the channel checks with: the shipped ones, and the early ones too for a Mac whose fleet
    /// takes releases early.
    public static func trusted(early: Bool) -> [Data] { keys(shippedKeys) + (early ? keys(earlyKeys) : []) }

    /// The 32-byte keys of one key file's text, as the hub's `releases.parse_keys` reads it: lines that start with `#`
    /// are for the reader, at most four keys, and one line that is not a 32-byte key makes the whole text carry none,
    /// because a key file that is half read is a mistake. So the owner pastes the same lines into both places and
    /// neither can drift into a different format.
    public static func keys(_ text: String?) -> [Data] {
        guard let text else { return [] }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard (1...4).contains(lines.count) else { return [] }
        var found: [Data] = []
        for line in lines {
            guard let key = Data(base64Encoded: line), key.count == 32 else { return [] }
            found.append(key)
        }
        return found
    }
}

// ---------------------------------------------------------------- the manifest

/// What the channel says the newest Mac build is (`GET /releases/app`), after its signature was checked.
///
/// Every field is checked before the signature is computed over it, because the signed text is built from these
/// bytes: a field with a newline in it could otherwise be split into two fields on the way. So nothing here is
/// read loosely, exactly as `releases.read_manifest` reads nothing loosely.
public struct AppManifest: Equatable, Sendable {
    /// What the owner reads: `CFBundleShortVersionString` of the build, "2026.11.1".
    public let version: String
    /// What the comparison uses: `CFBundleVersion`, which only ever grows.
    public let build: Int
    /// The zip of the application bundle, on our own host over HTTPS.
    public let url: String
    /// The SHA-256 of that zip, lower-case hex. The bytes are checked against it before anything is unpacked.
    public let sha256: String
    /// Its size in bytes, checked before and after the download.
    public let size: Int
    /// The oldest macOS this build runs on, "15.0", or nil when it does not say.
    public let minimumSystem: String?
    /// The release notes page, on our own host over HTTPS, or nil.
    public let notes: String?
    /// We stopped this build. A held build is never offered, and the hold is inside the signed bytes so it cannot
    /// be stripped on the way.
    public let hold: Bool
    /// Base64 of the 64 raw Ed25519 bytes over `signedText`.
    public let signature: String

    public init(version: String, build: Int, url: String, sha256: String, size: Int,
                minimumSystem: String?, notes: String?, hold: Bool, signature: String) {
        self.version = version
        self.build = build
        self.url = url
        self.sha256 = sha256
        self.size = size
        self.minimumSystem = minimumSystem
        self.notes = notes
        self.hold = hold
        self.signature = signature
    }

    /// The notes page, when it is one of our own addresses over HTTPS. A manifest comes from the network, so the
    /// app opens no link of another host (the rule `ReleaseRow.notesLink` already follows).
    public func notesLink(channel: String) -> URL? {
        guard let notes, let link = URL(string: notes), AppManifest.isOurs(link, channel: channel) else { return nil }
        return link
    }

    /// An address of ours: HTTPS, the channel's own host, and no credentials in it.
    static func isOurs(_ link: URL, channel: String) -> Bool {
        guard link.scheme == "https", let host = link.host?.lowercased(),
              let site = URL(string: channel)?.host?.lowercased(), host == site,
              link.user == nil, link.password == nil else { return false }
        return true
    }
}

/// A manifest this app will not act on, with the one line it says to the owner.
public struct AppUpdateUntrusted: LocalizedError, Equatable, Sendable {
    public let says: String
    public init(_ says: String) { self.says = says }
    public var errorDescription: String? { says }
}

extension AppUpdate {
    /// What a Mac build's signature covers. One line for each field, in this order, then a closing newline — the
    /// same discipline as `releases.signed_text` (PRODUCT.md 4.3, what P6 settled), so a signer in any language
    /// produces the same bytes and no field can be dropped on the way.
    ///
    /// The first line is `founderizer-app-1` and not `founderizer-release-1`: a fleet release and a Mac build are
    /// different messages signed by the same key, and neither can ever be replayed as the other. A later version
    /// numbers itself here and is refused by this one instead of guessed at.
    public static let signedPrefix = "founderizer-app-1"

    /// The exact bytes a Mac build's signature covers.
    public static func signedText(_ manifest: AppManifest) -> Data {
        let lines = [signedPrefix,
                     manifest.version,
                     String(manifest.build),
                     manifest.url,
                     manifest.sha256,
                     String(manifest.size),
                     manifest.minimumSystem ?? "",
                     manifest.notes ?? "",
                     manifest.hold ? "true" : "false"]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    /// The manifest of the channel's answer, field by field, before anything is done with it.
    ///
    /// This runs **before** the signature check, so it trusts not one character of what it reads. A field that
    /// does not match its shape ends the read, and so does a field that could change the signed text by carrying a
    /// newline — which is why each shape forbids one.
    public static func readManifest(_ data: Data, channel: String) throws -> AppManifest {
        guard data.count <= 64 * 1024,
              let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AppUpdateUntrusted(String(l10n: "The channel did not answer with a build this app could read."))
        }
        guard let version = raw["version"] as? String,
              version.range(of: "^[A-Za-z0-9][A-Za-z0-9 ._+-]{0,40}$", options: .regularExpression) != nil else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer has no version name."))
        }
        guard let build = whole(raw["build"]), (1...2_000_000_000).contains(build) else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer has no build number."))
        }
        guard let address = raw["url"] as? String, address.utf8.count <= 400, let url = URL(string: address),
              AppManifest.isOurs(url, channel: channel), url.pathExtension.lowercased() == "zip" else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer points the download somewhere that is not ours."))
        }
        guard let sha256 = raw["sha256"] as? String,
              sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer carries no checksum for the download."))
        }
        guard let size = whole(raw["size"]), (1...maximumDownload).contains(size) else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer gives the download no believable size."))
        }
        let minimum = raw["minimum"] as? String
        if let minimum, !minimum.isEmpty,
           minimum.range(of: "^[0-9]{1,3}(\\.[0-9]{1,3}){0,2}$", options: .regularExpression) == nil {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer names a macOS version this app cannot read."))
        }
        let notes = raw["notes"] as? String
        if let notes, !notes.isEmpty,
           !(URL(string: notes).map { AppManifest.isOurs($0, channel: channel) } ?? false) {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer points its notes somewhere that is not ours."))
        }
        let hold = raw["hold"] ?? false
        guard let held = hold as? Bool else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer does not say whether this build is held."))
        }
        guard let signature = raw["signature"] as? String, (1...200).contains(signature.utf8.count) else {
            throw AppUpdateUntrusted(String(l10n: "The channel's answer carries no signature."))
        }
        return AppManifest(version: version, build: build, url: address, sha256: sha256, size: size,
                           minimumSystem: (minimum?.isEmpty ?? true) ? nil : minimum,
                           notes: (notes?.isEmpty ?? true) ? nil : notes, hold: held, signature: signature)
    }

    /// The manifest this app may act on, or `AppUpdateUntrusted`. Nothing else here reads an unchecked manifest.
    public static func check(_ data: Data, keys: [Data], channel: String) throws -> AppManifest {
        let manifest = try readManifest(data, channel: channel)
        guard !keys.isEmpty else {
            throw AppUpdateUntrusted(String(l10n: "This build of Founderizer carries no release key, so it refuses every update. That is the safe state: an app that cannot check an update takes none."))
        }
        guard let signature = Data(base64Encoded: manifest.signature), signature.count == 64 else {
            throw AppUpdateUntrusted(String(l10n: "The channel's signature is not a signature."))
        }
        let text = signedText(manifest)
        guard keys.contains(where: { key in
            (try? Curve25519.Signing.PublicKey(rawRepresentation: key))?.isValidSignature(signature, for: text) == true
        }) else {
            throw AppUpdateUntrusted(String(l10n: "This build is not signed by the release key Founderizer ships with. Nothing was downloaded."))
        }
        return manifest
    }

    /// 600 MB. The app is a tenth of that; this is the line past which an answer is not believed at all.
    static let maximumDownload = 600 * 1024 * 1024

    /// A JSON whole number, and nothing that merely looks like one. A string is refused: the signed text renders
    /// the number itself, and two renderings of one value would be two different messages.
    private static func whole(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFNumberIsFloatType(number) == false else { return nil }
        return number.intValue
    }
}

// ---------------------------------------------------------------- what an update changed

/// **What changed in an update** (app-train-2026-11-28/DESIGN.md, (c); the owner's answer of 28 November 2026: "the
/// newest change, then and N more, the list on a press"). The release job serves the list beside the build as
/// `Founderizer-<version>.changes.json`, and the manifest's signed `notes` is its address with its SHA-256,
/// `<channel>/downloads/Founderizer-<version>.changes.json?sha256=<hex>` (release-host.py), so the list is as signed as
/// the build. The Update row shows `lines[0]` and "and N more" (N = `count` - 1); its window shows all of `lines`.
///
/// **Every value keeps these rules, so a view needs no check of its own:** `lines` holds 1 to 50 lines, each one line
/// of 1 to 140 characters with no control character, and `count` is at least `lines.count`. The `init` gives nil for
/// anything else, and a read of the file or of a kept file gives nil too; a nil is no list, and the row says "Update"
/// alone.
public struct AppUpdateChanges: Codable, Equatable, Sendable {
    /// The version name of the build that the list is for (`AppManifest.version`, "0.1.500").
    public let version: String
    /// That build's number (`AppManifest.build`). A list goes only with the build that it was read for
    /// (`WaitingBuild.changes`).
    public let build: Int
    /// The changes, newest first: at most the newest `linesMost`, each one line in plain words for customers, as the
    /// session that shipped the change wrote it (in English). Never empty.
    public let lines: [String]
    /// How many changes the update holds: `lines.count` or more, since `lines` keeps only the newest `linesMost`. The
    /// row's "and N more" is `count - 1`.
    public let count: Int

    /// The most lines of a list: `count` holds all the changes.
    public static let linesMost = 50
    /// The most characters of one line, counted as Unicode scalars, as release-host.py counts them.
    public static let lineMost = 140
    /// The most bytes of the file: 16 KB.
    public static let fileMost = 16 * 1024

    /// The list, or nil when it breaks a rule of this type: no line, more than `linesMost`, a line that is not one line
    /// of 1 to `lineMost` characters with no control character, or a count below the lines.
    public init?(version: String, build: Int, lines: [String], count: Int) {
        guard (1...AppUpdateChanges.linesMost).contains(lines.count), (lines.count...2_000_000_000).contains(count),
              lines.allSatisfy(AppUpdateChanges.isLine) else { return nil }
        self.version = version
        self.build = build
        self.lines = lines
        self.count = count
    }

    /// A kept list is read by the same rules: a file of the disk can be damaged or come from another build of the app.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard let list = AppUpdateChanges(version: try fields.decode(String.self, forKey: .version),
                                          build: try fields.decode(Int.self, forKey: .build),
                                          lines: try fields.decode([String].self, forKey: .lines),
                                          count: try fields.decode(Int.self, forKey: .count)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "not a list of changes"))
        }
        self = list
    }

    /// One line of a list: 1 to `lineMost` characters, and none of them a control character (C0, DEL, C1), a line end
    /// (U+2028, U+2029), a mark that turns the order of the text (U+202A to U+202E, U+2066 to U+2069) or a character
    /// with no width (U+200B to U+200F, U+2060, U+FEFF): the characters of release-host.py's NOT_IN_A_LINE that a Swift
    /// string can hold. The vectors' `taken_lines` and `refused_lines` hold both rules to the same lines.
    static func isLine(_ line: String) -> Bool {
        let scalars = line.unicodeScalars
        return (1...lineMost).contains(scalars.count) && !scalars.contains { scalar in
            switch scalar.value {
            case 0x00...0x1F, 0x7F...0x9F, 0x200B...0x200F, 0x2028...0x202E, 0x2060, 0x2066...0x2069, 0xFEFF: true
            default: false
            }
        }
    }
}

extension AppUpdate {
    /// The address of a manifest's list of changes and the SHA-256 that its signed `notes` gives for it, or nil, and
    /// then nothing is asked: notes that are not one of our addresses (the rule of `AppManifest.notesLink`), or whose
    /// query is not exactly `sha256=<64 lower-case hex>`. An old manifest's `<channel>/download` gives nil.
    static func changesAddress(_ manifest: AppManifest, channel: String) -> (url: URL, sha256: String)? {
        guard let link = manifest.notesLink(channel: channel), let query = link.query,
              query.range(of: "^sha256=[0-9a-f]{64}$", options: .regularExpression) != nil else { return nil }
        return (link, String(query.dropFirst("sha256=".count)))
    }

    /// The list of changes in `body`, the bytes served at the address of `manifest`'s notes, or nil: more than
    /// `AppUpdateChanges.fileMost` bytes, a SHA-256 other than `sha256`, no JSON object of exactly version, build, count
    /// and lines, a version or build other than the manifest's, or a list that breaks a rule of `AppUpdateChanges`.
    static func readChanges(_ body: Data, sha256: String, manifest: AppManifest) -> AppUpdateChanges? {
        guard body.count <= AppUpdateChanges.fileMost,
              SHA256.hash(data: body).map({ String(format: "%02x", $0) }).joined() == sha256,
              let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              Set(raw.keys) == ["version", "build", "count", "lines"],
              let version = raw["version"] as? String, version == manifest.version,
              let build = whole(raw["build"]), build == manifest.build,
              let count = whole(raw["count"]), let lines = raw["lines"] as? [String] else { return nil }
        return AppUpdateChanges(version: version, build: build, lines: lines, count: count)
    }
}

// ---------------------------------------------------------------- this app, and what the channel offers it

/// The build of Founderizer that is running.
public struct AppVersion: Equatable, Sendable, Comparable {
    /// `CFBundleShortVersionString`: what the owner reads.
    public let name: String
    /// `CFBundleVersion`: what decides which build is newer.
    public let build: Int

    public init(name: String, build: Int) {
        self.name = name
        self.build = build
    }

    public static func < (one: AppVersion, other: AppVersion) -> Bool { one.build < other.build }

    /// This app's own version, or nil when the bundle does not say — in which case nothing is offered, because an
    /// app that cannot tell which build it is cannot tell whether another one is newer.
    public static var running: AppVersion? {
        guard let info = Bundle.main.infoDictionary,
              let name = info["CFBundleShortVersionString"] as? String,
              let build = Int((info["CFBundleVersion"] as? String) ?? "") else { return nil }
        return AppVersion(name: name, build: build)
    }

    public var line: String { "\(name) (build \(build))" }
}

/// **The Mac build that waited when the app last quit** (review B, round 3, 30 October 2026): kept with the fleet's
/// reading, so the sidebar's Update row draws in the next launch's first frame, where it came after the launch's reads
/// and its read of our channel. Only its version: it draws the row and nothing else, and the launch's own read of the
/// channel replaces it.
public struct WaitingBuild: Codable, Equatable, Sendable {
    public let version: String
    public let build: Int
    /// **The list of changes of this build** (`AppUpdateReading.changes`), kept with it, so that the row's words draw in
    /// the next launch's first frame too. It is only ever the list of this version and build: a list of another one is
    /// not kept, and gives nil. A nil is no list, and the row says "Update" alone: a build with no list, a list that broke
    /// a rule of `AppUpdateChanges`, and a file kept before lists came.
    public let changes: AppUpdateChanges?

    public init(_ manifest: AppManifest) { self.init(manifest, changes: nil) }

    /// **The build that a reading offers, with its list** (what the app keeps for the next launch's first frame), or nil
    /// when the reading offers no build.
    public init?(reading: AppUpdateReading) {
        guard reading.offered, let manifest = reading.manifest else { return nil }
        self.init(manifest, changes: reading.changes)
    }

    /// `manifest`'s build, with `changes` when that list is the one of this version and build.
    public init(_ manifest: AppManifest, changes: AppUpdateChanges?) {
        version = manifest.version
        build = manifest.build
        self.changes = WaitingBuild.bound(changes, version: version, build: build)
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        version = try fields.decode(String.self, forKey: .version)
        build = try fields.decode(Int.self, forKey: .build)
        // A list that does not read is no list: the build it came with still waits.
        let kept = try? fields.decodeIfPresent(AppUpdateChanges.self, forKey: .changes)
        changes = WaitingBuild.bound(kept, version: version, build: build)
    }

    private static func bound(_ changes: AppUpdateChanges?, version: String, build: Int) -> AppUpdateChanges? {
        changes.flatMap { $0.version == version && $0.build == build ? $0 : nil }
    }

    /// It still waits for this Mac only while it is newer than the build that runs: an update that was put in place
    /// meanwhile never shows the row. A build that does not say which one it is waits for nothing.
    public func waits(over running: AppVersion?) -> Bool { running.map { $0.build < build } ?? false }

    /// The build kept in `data`, or nil: a launch that kept none (`null`), or a file that is no build.
    public static func kept(_ data: Data) -> WaitingBuild? {
        (try? JSONDecoder().decode(WaitingBuild?.self, from: data)) ?? nil
    }
}

/// What one read of the channel came to: the line the owner reads, and the build to offer when there is one.
public struct AppUpdateReading: Equatable, Sendable {
    /// The HTTP status, or 0 when the channel was not reached at all.
    public let status: Int
    /// One line, always, in the owner's own words.
    public let says: String
    /// The build the channel offers, when its signature verified. Present even when it is not offered — a held
    /// build and an up-to-date build both have a manifest and neither is installed.
    public let manifest: AppManifest?
    /// **What the read came to, as one closed value**: at most one of offered, refused, current and unreachable. Two of
    /// them at once (an offered build from a channel that refused) cannot be written down.
    public enum Outcome: Equatable, Sendable {
        /// This build can be installed now: checked, newer than the one running, not held, and this Mac is new enough.
        case offered
        /// Our channel refused this fleet (`401` or `402`). Nothing on the Mac stopped.
        case refused
        /// This Mac runs the newest build the channel offers.
        case current
        /// The channel did not answer, or answered with a server error (as while our site deploys), so this read knows
        /// nothing new: the last state known stands.
        case unreachable
        /// Any other end: a held build, a build this Mac is too old for, a manifest that did not check.
        case other
    }

    public let outcome: Outcome
    /// This build can be installed now (`outcome`).
    public var offered: Bool { outcome == .offered }
    /// Our channel refused this fleet (`outcome`).
    public var refused: Bool { outcome == .refused }
    /// This Mac runs the newest build the channel offers (`outcome`).
    public var current: Bool { outcome == .current }
    /// The channel did not answer, or had a server error (`outcome`).
    public var unreachable: Bool { outcome == .unreachable }
    /// **The `URLError` code of a read that got no answer** (status 0), for the day's error report, which names the
    /// network's cause by its fixed word (`AppHealth.update`, W17); nil for every other read and every other error.
    public let urlError: Int?
    /// **What the offered build changed, for the Update row** (`AppUpdateChanges`: 1 to 50 `lines`, newest first, each
    /// one line of 1 to 140 characters, and `count` ≥ `lines.count`): the row shows `lines[0]` and "and N more" (N =
    /// `count` - 1), its window the whole list. **A nil means no list, and the row says "Update" alone:** a read that
    /// offers no build, a manifest whose signed notes name no list (each build before lists came, whose notes are
    /// `<channel>/download`), and a list that failed a check: its host, its SHA-256, its size, its version and build,
    /// or its form, and a list that the site no longer serves (404 or another 4xx: it is gone). A read of the list that
    /// fails itself (no answer in `AppUpdateChannel.listWait`, or a 5xx) keeps the `earlier` list that
    /// `AppUpdateChannel.read` was given, when it is one of the same version and build.
    public let changes: AppUpdateChanges?

    public init(status: Int, says: String, manifest: AppManifest? = nil, offered: Bool = false,
                refused: Bool = false, current: Bool = false, unreachable: Bool = false, urlError: Int? = nil,
                changes: AppUpdateChanges? = nil) {
        self.status = status
        self.says = says
        self.manifest = manifest
        // One of them at most: a read that knows nothing new, or that was refused, never offers a build.
        outcome = unreachable ? .unreachable : refused ? .refused : offered ? .offered : current ? .current : .other
        self.urlError = urlError
        self.changes = changes
    }

    /// This reading with the list of changes of its build.
    func with(changes: AppUpdateChanges?) -> AppUpdateReading {
        AppUpdateReading(status: status, says: says, manifest: manifest, offered: outcome == .offered,
                         refused: outcome == .refused, current: outcome == .current, unreachable: outcome == .unreachable,
                         urlError: urlError, changes: changes)
    }
}

/// One read of the channel for the newest Mac build.
///
/// It reaches the network and decides nothing else: the download, the checks and the replacement are
/// `AppUpdateInstaller`'s, and they run only on a manifest that came back from here as `offered`.
public struct AppUpdateChannel: Sendable {
    /// A read of one address with its headers, answering the status and the body. Injected so that every path
    /// through this file is proved without a network.
    public typealias Fetch = @Sendable (URL, [String: String]) async throws -> (Int, Data)

    public let channel: String
    public let fleet: String?
    /// The fleet this Mac drives takes releases early, so this read asks for the early track and trusts its keys too.
    public let early: Bool
    private let keys: [Data]
    private let fetch: Fetch
    /// The read of a build's list of changes: `fetch` when a test names one, else `listNetwork`.
    private let listFetch: Fetch
    /// The longest time that the read of a list may take (`listWait`, or a test's own).
    private let listTime: TimeInterval

    /// **The longest time that the read of a build's list of changes takes**, so that it never holds the update: the read
    /// of the channel waits for it, and an Update and Restart, or the install of a build, waits for that read.
    public static let listWait: TimeInterval = 5

    /// - Parameters:
    ///   - channel: our channel, or the one this fleet's own hub names.
    ///   - fleet: the sixteen hex characters of PRODUCT.md 4.2, when this Mac knows them. Today's channel answers
    ///     by it. A Mac with no fleet yet sends none.
    ///   - early: the fleet takes releases early (`ReleaseState.early`), as the owner's own fleet does.
    ///   - keys: the release keys this read checks with: `AppUpdate.trusted(early:)` unless a test names its own. With
    ///     none, every manifest is refused with one line.
    public init(channel: String = AppUpdate.defaultChannel, fleet: String? = nil, early: Bool = false,
                keys: [Data]? = nil, listWait: TimeInterval = AppUpdateChannel.listWait, fetch: Fetch? = nil) {
        self.channel = channel
        self.fleet = (fleet.map { FleetID.isValid($0) } ?? false) ? fleet : nil
        self.early = early
        self.keys = keys ?? AppUpdate.trusted(early: early)
        self.fetch = fetch ?? AppUpdateChannel.network
        listFetch = fetch ?? AppUpdateChannel.listNetwork
        listTime = listWait
    }

    /// Ask the channel what the newest Mac build is, and say what it means for this Mac. `earlier` is the list of changes
    /// that the app holds already (from its last read, or kept from the last launch): a read of the list that fails keeps
    /// it, when it is the list of the same version and build, so one failed read does not take the row's words away.
    public func read(installed: AppVersion?,
                     system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                     earlier: AppUpdateChanges? = nil) async -> AppUpdateReading {
        guard let site = URL(string: channel), site.scheme == "https", site.host != nil else {
            return AppUpdateReading(status: 0, says: String(l10n: "Your team names a release channel that is not an HTTPS address, so Founderizer asked nothing."))
        }
        guard !keys.isEmpty else {
            return AppUpdateReading(status: 0, says: String(l10n: "This build of Founderizer carries no release key, so it refuses every update. That is the safe state: an app that cannot check an update takes none."))
        }
        var headers = ["Accept": "application/json"]
        if let fleet { headers[AppUpdate.fleetHeader] = fleet }
        let answer: (status: Int, body: Data)
        let path = site.appendingPathComponent(AppUpdate.path)
        let address = early ? URL(string: path.absoluteString + "?track=early") ?? path : path
        do { answer = try await fetch(address, headers) } catch {
            // The page's button is Check for updates (24 October 2026); it was a refresh mark, which is what
            // this line used to point at.
            return AppUpdateReading(status: 0, says: String(l10n: "Founderizer could not reach our channel. Nothing changed on this Mac, and it asks again by itself."), unreachable: true, urlError: (error as? URLError)?.code.rawValue)
        }
        guard answer.status == 200 else { return refusal(answer.status) }
        let manifest: AppManifest
        do { manifest = try AppUpdate.check(answer.body, keys: keys, channel: channel) }
        catch let refused as AppUpdateUntrusted { return AppUpdateReading(status: answer.status, says: refused.says) }
        catch { return AppUpdateReading(status: answer.status, says: String(l10n: "The channel answered something this app could not read.")) }
        let found = reading(manifest, status: answer.status, installed: installed, system: system)
        guard found.offered else { return found }
        return found.with(changes: await changes(of: manifest, earlier: earlier))
    }

    /// **The list of changes of an offered build** (`AppUpdateReading.changes`): one read of the address that the
    /// manifest's signed notes name, only when `AppUpdate.changesAddress` gives one, with no fleet id, for at most
    /// `listTime`. A read that fails itself (no answer, none in time, or a 5xx) gives `earlier` when it is the list of
    /// this version and build, else nil. Any other answer but 200 is a list that is gone (a list taken down, as one with
    /// a private value would be), and gives nil, as a file that `AppUpdate.readChanges` refuses does.
    func changes(of manifest: AppManifest, earlier: AppUpdateChanges?) async -> AppUpdateChanges? {
        guard let address = AppUpdate.changesAddress(manifest, channel: channel) else { return nil }
        let same = earlier.flatMap { $0.version == manifest.version && $0.build == manifest.build ? $0 : nil }
        let read = listFetch
        guard let answer = await AppUpdateChannel.within(listTime, { try await read(address.url, ["Accept": "application/json"]) }),
              !(500...599).contains(answer.0) else { return same }
        guard answer.0 == 200 else { return nil }
        return AppUpdate.readChanges(answer.1, sha256: address.sha256, manifest: manifest)
    }

    /// What `work` gives, or nil when it fails or takes longer than `seconds`: then it is cancelled.
    static func within<Value: Sendable>(_ seconds: TimeInterval,
                                        _ work: @escaping @Sendable () async throws -> Value) async -> Value? {
        await withTaskGroup(of: Value?.self) { group in
            group.addTask { try? await work() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    /// The first `most` bytes of `bytes`, and no byte after them is read: a longer answer is never loaded whole.
    static func capped<Bytes: AsyncSequence>(_ bytes: Bytes, most: Int) async throws -> Data where Bytes.Element == UInt8 {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= most { break }
        }
        return data
    }

    /// What a checked manifest means for the Mac that is running.
    func reading(_ manifest: AppManifest, status: Int, installed: AppVersion?,
                 system: OperatingSystemVersion) -> AppUpdateReading {
        if manifest.hold {
            return AppUpdateReading(status: status,
                                    says: String(l10n: "Founderizer \(manifest.version) is held by us. No Mac takes a held build."),
                                    manifest: manifest)
        }
        guard let installed else {
            return AppUpdateReading(status: status,
                                    says: String(l10n: "Founderizer cannot tell which build it is, so it offers none. Download the app again from our download page."), manifest: manifest)
        }
        guard manifest.build > installed.build else {
            return AppUpdateReading(status: status,
                                    says: String(l10n: "Founderizer \(installed.name) is the newest build. Nothing to install."),
                                    manifest: manifest, current: true)
        }
        if let needed = manifest.minimumSystem, !AppUpdateChannel.meets(needed, system: system) {
            return AppUpdateReading(status: status,
                                    says: String(l10n: "Founderizer \(manifest.version) needs macOS \(needed), and this Mac runs \(AppUpdateChannel.systemLine(system)). Update macOS first."),
                                    manifest: manifest)
        }
        return AppUpdateReading(status: status,
                                says: String(l10n: "Founderizer \(manifest.version) is ready to install. This Mac runs \(installed.name)."), manifest: manifest, offered: true)
    }

    /// What our side refusing means, in the owner's own words. A refusal of our channel is not a broken app and must
    /// never read as one: what stopped is ours, and the fleet keeps running.
    private func refusal(_ status: Int) -> AppUpdateReading {
        switch status {
        case 401, 402:
            guard fleet != nil else {
                // Not a lapse: this Mac has not been told which fleet it drives, so our side has nothing to look
                // up. A Mac that has just downloaded the app is in exactly this state, and has nothing to update.
                return AppUpdateReading(status: status,
                                        says: String(l10n: "Founderizer does not know your team yet, so our channel has nothing to answer about. Link your team, or take the newest build from our download page."))
            }
            // What the channel answered, in a few plain words (T-35, fix round 2), and no word of a subscription:
            // Founderizer has none. Only today's channel answers this, to a fleet whose hub holds no token.
            return AppUpdateReading(status: status, says: String(l10n: "Our channel refused your team (\(status)). Nothing changed on this Mac."), refused: true)
        case 404:
            return AppUpdateReading(status: status, says: String(l10n: "No build of Founderizer is published yet."))
        case 503:
            return AppUpdateReading(status: status, says: String(l10n: "Our channel could not answer with a build it had checked itself, so it sent none. Nothing was downloaded."), unreachable: true)
        case 500...599:
            return AppUpdateReading(status: status, says: String(l10n: "Our channel had an error (\(status)). Nothing changed on this Mac, and it asks again by itself."), unreachable: true)
        default:
            return AppUpdateReading(status: status, says: String(l10n: "Our channel refused this Mac (\(status)). Nothing changed here."))
        }
    }

    /// Whether this Mac is at least `needed` ("15.0", "15.4.1").
    static func meets(_ needed: String, system: OperatingSystemVersion) -> Bool {
        let wanted = needed.split(separator: ".").map { Int($0) ?? 0 }
        let here = [system.majorVersion, system.minorVersion, system.patchVersion]
        for (want, have) in zip(wanted, here) {
            if have != want { return have > want }
        }
        return true
    }

    static func systemLine(_ system: OperatingSystemVersion) -> String {
        system.patchVersion == 0 ? "\(system.majorVersion).\(system.minorVersion)"
            : "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
    }

    /// The real read. Nothing of the owner's is sent: no email, no address, no name, no token — only the fleet id,
    /// and only when there is one.
    private static let network: Fetch = { url, headers in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, answer) = try await URLSession(configuration: configuration).data(for: request)
        guard let http = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (http.statusCode, data)
    }

    /// The real read of a list of changes, as `network` reads, with `listWait` for the whole read and at most one byte
    /// more than `AppUpdateChanges.fileMost`, which `AppUpdate.readChanges` then refuses.
    private static let listNetwork: Fetch = { url, headers in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = AppUpdateChannel.listWait
        configuration.timeoutIntervalForResource = AppUpdateChannel.listWait
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (bytes, answer) = try await URLSession(configuration: configuration).bytes(for: request)
        guard let http = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (http.statusCode, try await AppUpdateChannel.capped(bytes, most: AppUpdateChanges.fileMost + 1))
    }
}

// ---------------------------------------------------------------- the update nobody presses

/// When Founderizer updates itself without a press (the owner, 22 October 2026: "do they get the latest updates,
/// improvements and bug fixes automatically? it must be like that!").
///
/// It asks the channel when it starts, every five minutes after, sooner after a read that failed, and when the owner
/// comes back to the app, and it puts a new build in place only while the owner is away from the app, because the
/// restart that follows would take away what he was typing. One switch decides it, and it is the fleet's own Automatic
/// updates: the fleet and the Mac that drives it take a release the same way. A build that is not a Developer ID build
/// is never replaced, so a development build made on this Mac is never swapped for a published one under the person
/// working on it.
public enum AppUpdatePolicy {
    /// Between two reads of the channel, so that the sidebar's Update stands within minutes of a build (the owner,
    /// 16 November 2026: "the UPDATE button on the left sidebar takes too long to show when there is an update! I
    /// always have to go to the topbar to check for updates!"). It was one hour, and four hours until 28 October 2026.
    /// A read is one small answer of our site, as the app's own Check for Updates… asks it.
    public static let every: TimeInterval = 300
    /// After one read that failed, the next one comes this much sooner; then `every` again. A release makes our site
    /// restart, and a read in those minutes fails.
    public static let retries: [TimeInterval] = [60]
    /// **When the owner comes back to the app**, it reads the channel again once its last read is this old: he comes
    /// to the app to look, so the sidebar's Update stands for a build that came while he was away, and he need not
    /// ask with Founderizer › Check for Updates….
    public static let back: TimeInterval = 60
    /// How long reads may fail before Settings › General says so. A failure shorter than this is not news.
    public static let long: TimeInterval = 24 * 3600
    /// How long the app is in the background before it restarts itself onto a new build.
    public static let away: TimeInterval = 120
    /// **The signal of a new build** (16 November 2026): a Darwin notification that the Mac that publishes the app
    /// posts when a build that its push hook started has ended. The app then reads the channel at once, and the
    /// sidebar's Update stands within seconds of the build and not within `every`. Nothing posts it on another Mac.
    public static let signal = "com.founderizer.app.read-updates"
    /// The least time between a read and the read that a signal starts: a burst of signals reads once.
    public static let signalGap: TimeInterval = 10

    /// Whether to read the channel now: at the first chance after the app starts, then once in each `every`, after
    /// `failures` reads in a row that failed once each of `retries` has passed, once the owner `cameBack` to the
    /// app when the last read is at least `back` old, and once a `signal` came when it is at least `signalGap` old.
    public static func shouldAsk(lastAsked: Date?, failures: Int = 0, cameBack: Bool = false, signalled: Bool = false,
                                 now: Date) -> Bool {
        guard let lastAsked else { return true }
        let wait = (1...retries.count).contains(failures) ? retries[failures - 1] : every
        let since = now.timeIntervalSince(lastAsked)
        return since >= wait || (cameBack && since >= back) || (signalled && since >= signalGap) || now < lastAsked
    }

    /// Whether to install the offered build now: the switch is on, this is a published build, the owner has been
    /// away from the app for `away`, and no request of his is on its way to the hub.
    public static func shouldInstall(automatic: Bool, published: Bool, offered: Bool, awaySince: Date?, busy: Bool,
                                     now: Date) -> Bool {
        guard automatic, published, offered, !busy, let awaySince else { return false }
        return now.timeIntervalSince(awaySince) >= away
    }

    /// **Whether the first run holds a build that waits** (the owner's yes of 14 November 2026: a fix reaches a Mac in
    /// the setup without a press, and never stops an install). Before any hub answered this Mac, a build goes in only
    /// while the setup's first page shows with no install begun (`setupAtRest`). From the claim of an install until he
    /// leaves the setup's last screens (`wizardHolds`), none goes in: the restart would take those screens away.
    public static func setupHolds(beforeHub: Bool, setupAtRest: Bool, wizardHolds: Bool) -> Bool {
        wizardHolds || (beforeHub && !setupAtRest)
    }
}

/// **The words of the "Founderizer for Mac" row** (General's Updates; the Updates page until 15 November 2026), as few
/// as the facts allow (the owner, 28 October 2026: "instead of showing this, it should say 'Update available'. Also
/// build number is not needed"). A read that did
/// not reach the channel is not news: the row keeps the last state it knew, and says that reads fail only once they
/// have failed for `AppUpdatePolicy.long`.
public enum AppUpdateWords {
    /// What the row says about the newest build: Update available, Up to date, or why neither, in the channel's words.
    /// With no reading at all yet, nothing: the version at the row's right is all there is to say.
    public static func state(_ reading: AppUpdateReading?) -> String? {
        guard let reading else { return nil }
        if reading.offered, let manifest = reading.manifest { return String(l10n: "Update available: \(manifest.version)") }
        if reading.current { return String(l10n: "Up to date") }
        return reading.says
    }

    /// The version at the row's right: the name, and no build number.
    public static func version(_ running: AppVersion?) -> String { running?.name ?? String(l10n: "Unknown build") }

    /// **The window of Founderizer › Check for Updates…** (the owner's yes of 14 November 2026 to its picture): the
    /// system's small window, with a title, one line, and Update and Restart only while there is a build to take.
    public struct Check: Equatable, Sendable {
        public let title: String
        public let line: String
        /// It offers Update and Restart and Later; otherwise OK alone.
        public let offers: Bool

        public init(title: String, line: String, offers: Bool) {
            self.title = title
            self.line = line
            self.offers = offers
        }
    }

    /// What that window says about one read of the channel. A build that this Mac cannot put in place is named with the
    /// reason and no button; every read that offers nothing and is not the newest says the channel's own line, under the
    /// version that runs.
    public static func check(_ reading: AppUpdateReading, running: AppVersion?, cannotReplace: String?) -> Check {
        let have = version(running)
        if reading.offered, let manifest = reading.manifest {
            let title = String(l10n: "Founderizer \(manifest.version) is ready")
            if let cannotReplace { return Check(title: title, line: cannotReplace, offers: false) }
            return Check(title: title, line: String(l10n: "You have \(have)."), offers: true)
        }
        if reading.current {
            return Check(title: String(l10n: "Founderizer is up to date"), line: String(l10n: "You have \(have)."), offers: false)
        }
        return Check(title: running.map { String(l10n: "You have Founderizer \($0.name)") } ?? "Founderizer",
                     line: reading.says, offers: false)
    }

    /// The row's warning when reads have failed for long, or nil.
    public static func failing(since: Date?, now: Date) -> String? {
        guard let since, now.timeIntervalSince(since) >= AppUpdatePolicy.long else { return nil }
        return String(l10n: "Our channel has not answered since \(since.formatted(date: .abbreviated, time: .omitted)).")
    }
}
