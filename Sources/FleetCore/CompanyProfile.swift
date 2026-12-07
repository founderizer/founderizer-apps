import Foundation
import ImageIO

/// **The company's name and logo, for Settings › General › Your profile** (Founderizer for Teams; owner API 1.349,
/// feature `company`; the owner's yes of 25 November 2026 to the rows Company and Logo, decisions D87, D88 and D90).
/// The hub lists the feature only while the fleet has Teams and the hub has loaded the part (`hub.teams_features`), so
/// the app shows the two rows only while `ui_features` holds it. The logo's picture is made by `CompanyLogo`
/// (FleetOwnerAPI), the one rule of the owner's Mac; this file holds the page, the name's field and the route.
public enum CompanyProfile {
    public static let feature = "company"
    /// The hub's feature for the logo's large picture (owner API 1.398, decision D149): its `POST /ui/company` takes
    /// `png128`, which a hub of before refuses as an unknown field. The name of `CompanyLogo.feature` (FleetOwnerAPI,
    /// which FleetCore does not import).
    public static let largeFeature = "company_large"
    /// The longest name that the hub keeps, in Unicode code points (`teams_links`' rule of a name).
    public static let nameMost = 60
    /// The most bytes and pixels of a logo that a member's app shows (decision D87 f): the owner's app shows no other.
    /// These are the small picture's: the owner's app never shows the large one.
    public static let logoMost = 12_288
    public static let logoSideMost = 128

    /// The white space that the app trims at both ends of a name. The hub trims with Python's `str.strip`, whose
    /// `isspace` takes the separators U+001C to U+001F too, as this set does. Apple's set also holds U+200B, which
    /// `str.strip` keeps: a name that he sends with it at an end reaches the hub without it, a shorter name that the hub
    /// takes (the field leaves U+200B out anyway, `fieldText`).
    static let hubSpace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{1C}\u{1D}\u{1E}\u{1F}"))
    /// The ends of a line and the tab: a run of them goes into the field as one space.
    static let lineEnds = CharacterSet(charactersIn: "\t\n\r\u{0B}\u{0C}\u{85}\u{2028}\u{2029}")

    /// **What the Company field holds of what he typed or pasted**, so that it shows what the hub keeps and he never
    /// meets the hub's own words for a character that he cannot see:
    /// - one line: each run of tabs and line ends is one space;
    /// - no character that the hub refuses (`refused`): a joiner inside an emoji goes, and the emoji's parts stay;
    /// - no white space before the name (the space after it stays while he types, and the save trims it);
    /// - at most `nameMost` code points, as the hub counts them, in whole characters: a flag of two code points is kept
    ///   whole or left out, never cut in two.
    ///
    /// **Over that, the characters that he did not touch stay** (`was`, the text that the field held: the characters
    /// that it and the new text have in common at their end, counted first, and then at their start), and of what he
    /// typed or pasted the field takes the whole characters that fit between them, from its start. So a paste at the
    /// end of the name or over the whole of it takes what fits, a paste over a word in the middle takes what fits there
    /// and keeps the name's end, a paste before the name that begins as the name does keeps the whole name, and a full
    /// field takes nothing more. When nothing of his fits, or the edit would leave the field shorter than it was (a mark
    /// typed after a full field's last letter, which joins that letter), the text stays as it was. **A last check makes
    /// the rule safe by construction**: the result must hold, code point by code point, what the two texts share at
    /// their end and at their start; an edit that joins a character that he did not touch into one of his (a half flag
    /// typed before a flag, a letter that joins the next one) leaves the text as it was, and no character of his is
    /// lost.
    public static func fieldText(_ typed: String, was old: String = "") -> String {
        let line = oneLine(typed)
        guard line.unicodeScalars.count > nameMost else { return line }
        let was = Array(old), now = Array(line)
        let (front, back) = sharedEnds(was, now)
        let start = String(was[..<front]), end = String(was[(was.count - back)...])
        var room = nameMost - start.unicodeScalars.count - end.unicodeScalars.count
        var taken = ""
        for character in now[front..<(now.count - back)] {
            let size = character.unicodeScalars.count
            guard size <= room else { break }
            taken.append(character)
            room -= size
        }
        let result = start + taken + end
        guard result.unicodeScalars.count >= old.unicodeScalars.count else { return old }
        // the last check: what the two texts share at their end and at their start stays whole, code point by code
        // point and character by character (an edit can join the first character that he did not touch into its own)
        let (scalarFront, scalarBack) = sharedEnds(Array(old.unicodeScalars), Array(line.unicodeScalars))
        let scalars = Array(result.unicodeScalars), oldScalars = Array(old.unicodeScalars), characters = Array(result)
        guard scalars.starts(with: oldScalars[..<scalarFront]),
              scalars.reversed().starts(with: oldScalars[(oldScalars.count - scalarBack)...].reversed()),
              characters.starts(with: was[..<front]),
              characters.reversed().starts(with: was[(was.count - back)...].reversed()) else { return old }
        return result
    }

    /// How many items the two have in common at their end, counted first, and then at their start, the two not
    /// overlapping in either.
    static func sharedEnds<Item: Equatable>(_ was: [Item], _ now: [Item]) -> (front: Int, back: Int) {
        var back = 0
        while back < was.count, back < now.count, was[was.count - 1 - back] == now[now.count - 1 - back] { back += 1 }
        var front = 0
        while front < was.count - back, front < now.count - back, was[front] == now[front] { front += 1 }
        return (front, back)
    }

    /// The newest Unicode that every hub's Python knows: 13.0, of Python 3.10, which Ubuntu 22.04 has, the oldest
    /// Python of a hub that the installers take (HUB-INSTALL.md). Such a hub takes a character of a newer Unicode as
    /// unassigned, and refuses it in a name. It moves when the oldest Python of a hub moves.
    static let hubUnicode = (major: 13, minor: 0)

    /// The characters that the hub refuses in a name (`teams_links`' rule): the categories control, format, line and
    /// paragraph separators, surrogates, private use and unassigned, by the Mac's Unicode, and each character that a
    /// Unicode newer than `hubUnicode` added, which an older hub takes as unassigned.
    static func refused(_ scalar: Unicode.Scalar) -> Bool {
        if let age = scalar.properties.age, (age.major, age.minor) > (hubUnicode.major, hubUnicode.minor) { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: return true
        default: return false
        }
    }

    /// The text on one line, with no refused character and no white space before it.
    static func oneLine(_ typed: String) -> String {
        var line = String.UnicodeScalarView()
        var spaced = false
        for scalar in typed.unicodeScalars {
            if lineEnds.contains(scalar) {
                if !spaced { line.append(" ") }
                spaced = true
            } else if !refused(scalar) {
                line.append(scalar)
                spaced = false
            }
        }
        return String(String(line).drop { $0.unicodeScalars.allSatisfy(hubSpace.contains) })
    }

    /// The name as the app sends it: trimmed at both ends (`hubSpace`); "" is no name. The hub checks the rest (its 400
    /// shows as a failed save of the row).
    public static func sentName(_ typed: String) -> String {
        typed.trimmingCharacters(in: hubSpace)
    }

    /// The logo's picture, for the tile: only a PNG of at most `logoMost` bytes and `logoSideMost` pixels a side, as a
    /// member's app takes it (decision D87 f); nil for any other bytes, and the row then draws no tile.
    public static func logoImage(_ png: Data) -> CGImage? {
        guard png.count <= logoMost, png.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
              let source = CGImageSourceCreateWithData(png as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              (1...logoSideMost).contains(width), (1...logoSideMost).contains(height)
        else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// `GET /ui/company` as the hub gives it: the company's name, the logo's value and the logo's PNG.
public struct CompanyPage: Decodable, Equatable, Sendable {
    public let db: String
    /// The company's name, or nil for none.
    public let name: String?
    /// The logo's value (16 hex characters of the SHA-256 of the PNG that the hub keeps), or nil for no logo.
    public let logo: String?
    /// The logo's PNG as the hub keeps it, when its base64 reads; nil for no logo, and for a `png` that does not read.
    public let png: Data?

    enum CodingKeys: String, CodingKey { case db, name, logo, png }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        db = try values.decode(String.self, forKey: .db)
        name = try? values.decodeIfPresent(String.self, forKey: .name)
        logo = try? values.decodeIfPresent(String.self, forKey: .logo)
        png = (try? values.decodeIfPresent(String.self, forKey: .png)).flatMap { Data(base64Encoded: $0) }
    }

    public init(db: String, name: String?, logo: String?, png: Data?) {
        self.db = db; self.name = name; self.logo = logo; self.png = png
    }
}

/// The answer of `POST /ui/company`: the hub's two values now, with the fields of each owner command's answer.
public struct CompanyReceipt: Decodable, Sendable {
    public let ok: Bool
    public let request_id: String
    public let client: String
    public let name: String?
    public let logo: String?
}

/// `GET /ui/company` for the page, and `POST /ui/company` for a change of the name or of the logo.
public final class CompanyProfileClient: Sendable {
    private static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 45
        return HubSessions.session(configuration: configuration, redirects: .follow)
    }()

    public init() {}

    public func read(hub: URL, database: String) async throws -> CompanyPage {
        var parts = URLComponents(url: hub.appendingPathComponent("ui/company"), resolvingAgainstBaseURL: false)!
        parts.queryItems = [.init(name: "db", value: database)]
        var request = URLRequest(url: parts.url!)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let page = try JSONDecoder().decode(CompanyPage.self, from: await fetch(request))
        guard page.db == database else { throw HubError.invalidResponse }
        return page
    }

    /// The company's name as he typed it (`CompanyProfile.sentName`; "" is no name). The logo stays as it is.
    public func save(name: String, hub: URL, database: String, client: String) async throws -> CompanyReceipt {
        try await send(["name": name], hub: hub, database: database, client: client)
    }

    /// The logo's PNG, which `CompanyLogo` made, or nil to remove the logo; and its large PNG, which goes as
    /// `logoFields` says, by the hub's `features` of this send. The name stays as it is.
    public func save(png: Data?, png128: Data? = nil, features: [String] = [], hub: URL, database: String,
                     client: String) async throws -> CompanyReceipt {
        try await send(Self.logoFields(png: png, png128: png128, features: features), hub: hub, database: database,
                       client: client)
    }

    /// **The fields of a write of the logo**: `png`, the small picture or null to remove the logo, and `png128`, the
    /// large picture (owner API 1.398), only beside a small picture and only to a hub whose features of this send name
    /// `CompanyProfile.largeFeature`: a hub of before refuses the unknown field, and the hub refuses `png128` null (a
    /// removal takes both pictures away). The receipt does not change: a 200 means that the hub kept each picture that
    /// went.
    public static func logoFields(png: Data?, png128: Data?, features: [String]) -> [String: Any] {
        guard let png else { return ["png": NSNull()] }
        var fields: [String: Any] = ["png": png.base64EncodedString()]
        if let png128, features.contains(CompanyProfile.largeFeature) { fields["png128"] = png128.base64EncodedString() }
        return fields
    }

    private func send(_ fields: [String: Any], hub: URL, database: String, client: String) async throws -> CompanyReceipt {
        let requestID = UUID()
        let request = try HubClient().ownerRequest("ui/company", hub: hub, database: database, client: client,
                                                   requestID: requestID, fields: fields)
        let receipt = try JSONDecoder().decode(CompanyReceipt.self, from: await fetch(request))
        guard receipt.ok, receipt.request_id == requestID.uuidString.lowercased(), receipt.client == client else {
            throw HubError.invalidResponse
        }
        return receipt
    }

    private func fetch(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await Self.shared.hubData(for: request)
        HubWrites.note(request)
        guard let response = response as? HTTPURLResponse else { throw HubError.invalidResponse }
        guard response.statusCode == 200 else { throw HubError.refusal(.read(status: response.statusCode, body: data)) }
        return data
    }
}
