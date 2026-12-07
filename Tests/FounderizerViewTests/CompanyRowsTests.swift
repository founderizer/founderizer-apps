import AppKit
import FleetCore
import FleetOwnerAPI
import ImageIO
import Testing
import Vision
@testable import Founderizer

/// **The rows Company and Logo of Settings › General › Your profile** (Founderizer for Teams, owner API 1.349; the
/// owner's "Yes, there" of 25 November 2026 to their picture, decision D88), on the real page, with a stand-in hub that
/// answers `GET /ui/settings`, `GET /ui/company` and the two writes. The rows show only while the hub lists `company`;
/// the Company field shows what it keeps, and Return sends it; Name keeps its rules through the row type that it shares
/// with Company (`SavedTextRow`); the trash removes the logo and the tile shows the hub's truth; a picture goes once.
///
/// **Each body holds the main loop for a short time** (`ViewHost.onMainLoop` runs one body at a time for every suite,
/// and each test's time limit counts its wait for that turn): it waits for events (a request that the stand-in hub
/// records, a reading of the store, a state of the view), never for a time; it reads the screen once for a word that
/// must not be there; and it prints the seconds that it held the loop ("CompanyRowsTests held:"). Example names only.
@Suite(.serialized, .timeLimit(.minutes(10)))
struct CompanyRowsTests {
    /// The answer of a `GET` of the test's hub (`/ui/company`, `/ui/settings`), which a write can change, and which
    /// fails while `failing` is set.
    final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var fields: [String: Any]
        private var fails = false
        init(_ fields: [String: Any]) { self.fields = fields }
        var page: Data { lock.withLock { (try? JSONSerialization.data(withJSONObject: fields)) ?? Data() } }
        func set(_ key: String, _ value: Any) { lock.withLock { fields[key] = value } }
        var failing: Bool {
            get { lock.withLock { fails } }
            set { lock.withLock { fails = newValue } }
        }
        /// The answer of a `GET`: the page, or a 503 while it fails.
        var answer: (status: Int, body: Data) {
            failing ? (status: 503, body: Data(#"{"error": "starting"}"#.utf8)) : (status: 200, body: page)
        }
    }

    /// A count of the requests of a route, as the test's hub answers them.
    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        /// The number of this request: 1 for the first.
        func next() -> Int { lock.withLock { count += 1; return count } }
    }

    /// The test's hub, its store, General's window and the answers of its two reads.
    @MainActor struct Room {
        let db: String
        let hub: LoopbackHub
        let store: FleetStore
        let window: NSWindow
        let company: Answer
        let settings: Answer
        let access: Bool

        /// The requests of `path` with this method, in their order.
        func requests(_ method: String, _ path: String) -> [LoopbackHub.Request] {
            hub.requests.filter { $0.method == method && $0.path == path }
        }

        /// The bodies of the writes of `path`, in their order.
        func posts(_ path: String) -> [[String: Any]] {
            requests("POST", path).map { (try? JSONSerialization.jsonObject(with: Data($0.body.utf8))) as? [String: Any] ?? [:] }
        }

        func close() {
            ViewHost.close(window)
            if access { NSApp.accessibilitySetValue(false, forAttribute: CompanyRowsTests.enhanced) }
            hub.stop()
        }
    }

    /// The seconds that a body holds the main loop, printed at its end for the run's log.
    @MainActor final class Held {
        let name: String, began = Date()
        init(_ name: String) { self.name = name }
        func end() { print(String(format: "CompanyRowsTests held: %@ %.1f", name, Date().timeIntervalSince(began))) }
    }

    /// A reading of a hub that knows the owner's name, and lists `company` while the fleet has Teams, and `more`.
    static func reading(db: String, teams: Bool, more: [String] = []) throws -> Data {
        let state: [String: Any] = [
            "schema_version": 1, "db": db, "time": Int(Date().timeIntervalSince1970),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]],
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": [], "ui_features": (teams ? [OwnerProfile.feature, CompanyProfile.feature] : [OwnerProfile.feature]) + more]
        return try JSONSerialization.data(withJSONObject: state)
    }

    /// The answer of an owner command to `request`, with the hub's values.
    static func receipt(_ request: LoopbackHub.Request, client: String, _ values: [String: Any]) -> Data {
        let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
        let fields: [String: Any] = ["ok": true, "request_id": body["request_id"] ?? "", "client": client, "replayed": false]
        return (try? JSONSerialization.data(withJSONObject: fields.merging(values) { _, new in new })) ?? Data()
    }

    /// SwiftUI makes its elements only in a process that an assistive app reads, so a test that looks for an element
    /// says that one reads it, from `open` to `Room.close`, as such an app sets it.
    static let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")

    /// The stand-in hub with the owner's name Alex and the company's answer, the app's store on it, and General, until
    /// the page has read what it shows (the event of its first frame of Your profile). `pageWrites` is where the store's
    /// page readings count the answered writes of this Mac (`FleetStore(pageWrites:)`).
    @MainActor static func open(teams: Bool, company fields: [String: Any], access: Bool = true,
                                pageWrites: NotificationCenter = .default) throws -> Room {
        let db = "company-\(UUID().uuidString)"
        let hub = try LoopbackHub(state: reading(db: db, teams: teams))
        _ = ViewHost.store(try HubState.decode(reading(db: db, teams: teams)))     // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let settings = Answer(["db": db, "settings": Self.owner("Alex")])
        hub.answer("GET", "/ui/settings") { _ in (status: 200, body: settings.page) }
        let company = Answer(["db": db, "name": NSNull(), "logo": NSNull(), "png": NSNull()]
            .merging(fields) { _, new in new })
        hub.answer("GET", "/ui/company") { _ in company.answer }
        let store = FleetStore(pageWrites: pageWrites)
        Self.fresh(store)
        store.destination = .settings(.general)
        // on after each call that can throw: `Room.close` puts it back
        if access { NSApp.accessibilitySetValue(true, forAttribute: Self.enhanced) }
        let room = Room(db: db, hub: hub, store: store, window: ViewHost.window(store), company: company,
                        settings: settings, access: access)
        ViewHost.turn(10) {
            (store.reading("profile.page") as OwnerProfilePage?) != nil
                && (!teams || (store.reading("company.page") as CompanyPage?) != nil)
        }
        return room
    }

    /// The settings of `GET /ui/settings` with the owner's name.
    static func owner(_ name: String) -> [String: Any] {
        [OwnerProfile.name: ["value": name, "default": "", "set": true, "about": "…"]]
    }

    /// A new answer of the hub: the app writes only within 12 seconds of the last one (`FleetStore.writesNow`), and a
    /// test's store reads the hub only when the test asks it.
    @MainActor static func fresh(_ store: FleetStore) {
        let done = Flag()
        Task { await store.refresh(); done.on = true }
        ViewHost.turn(10) { done.on && store.writesNow }
    }

    /// A mark that a task of the main actor sets.
    @MainActor final class Flag { var on = false }

    /// Until `done`, looking every tenth of a second: for a look that draws the window's picture or walks its elements.
    @MainActor @discardableResult static func waitFor(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            if done() { return true }
            ViewHost.turn(0.1)
        } while Date() < end
        return done()
    }

    /// **The words of Your profile's card as a person reads them**, once: the content column from the page's title to
    /// below the card, in the window's picture (Vision, English, as the views draw it here), one line for each.
    @MainActor static func screen(_ window: NSWindow) throws -> String {
        guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return ""
        }
        view.layoutSubtreeIfNeeded()
        view.display()
        view.cacheDisplay(in: view.bounds, to: picture)
        guard let image = picture.cgImage else { return "" }
        let scale = CGFloat(image.width) / view.bounds.width
        let column = CGRect(x: 540 * scale, y: 0, width: CGFloat(image.width) - 540 * scale,
                            height: min(CGFloat(image.height), 420 * scale))
        let reading = VNRecognizeTextRequest()
        reading.recognitionLevel = .accurate
        reading.recognitionLanguages = ["en-US"]
        reading.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image.cropping(to: column) ?? image).perform([reading])
        return (reading.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }

    /// Until the card shows these words, reading it every few tenths of a second: the card's words of that read, or
    /// nil when they did not come.
    @MainActor static func read(until words: String, in window: NSWindow, seconds: Double = 10) throws -> String? {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            let seen = try Self.screen(window)
            if seen.contains(words) { return seen }
            ViewHost.turn(0.1)
        } while Date() < end
        return nil
    }

    /// Until the card shows these words.
    @MainActor static func shows(_ words: String, in window: NSWindow, seconds: Double = 10) throws -> Bool {
        try Self.read(until: words, in: window, seconds: seconds) != nil
    }

    /// The element of this identifier in the window, or nil while the window does not show it.
    @MainActor static func element(_ identifier: String, in window: NSWindow) -> NSObject? {
        var queue: [NSObject] = [window.contentView].compactMap { $0 }
        while !queue.isEmpty {
            let object = queue.removeFirst()
            let named = NSSelectorFromString("accessibilityIdentifier")
            if object.responds(to: named), object.perform(named)?.takeUnretainedValue() as? String == identifier {
                return object
            }
            let children = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: children), let kids = object.perform(children)?.takeUnretainedValue() as? [Any] {
                queue += kids.compactMap { $0 as? NSObject }
            }
        }
        return nil
    }

    /// The frame of the element of this identifier, in the window's points, once the window shows it.
    @MainActor static func frame(of identifier: String, in window: NSWindow) -> NSRect? {
        var found: NSObject?
        Self.waitFor(5) { found = Self.element(identifier, in: window); return found != nil }
        guard let element = found else { return nil }
        let frame = NSSelectorFromString("accessibilityFrame")
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return window.convertFromScreen(unsafeBitCast(element.method(for: frame), to: Frame.self)(element, frame))
    }

    /// A click in the middle of the element of this identifier, where its frame says that it stands.
    @MainActor static func press(_ identifier: String, in window: NSWindow) throws {
        guard let place = Self.frame(of: identifier, in: window) else {
            throw ViewHost.Missing(description: "the window has no element \(identifier)")
        }
        ViewHost.atOnce(ViewHost.click(NSPoint(x: place.midX, y: place.midY), in: window))
    }

    /// **SwiftUI's own sign that a field has the cursor**: the violet edge of its box (`FleetFieldBox`, `FleetStyle.accent`),
    /// drawn from the field's `FocusState`, which the rows read (`SavedTextRow.base`), at the left of its words.
    @MainActor static func ring(around field: NSRect, in window: NSWindow) -> Bool {
        guard let view = window.contentView, let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return false
        }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / view.bounds.width
        for x in stride(from: field.minX - 14, through: field.minX + 4, by: 0.5) {
            guard let color = picture.colorAt(x: Int(x * scale), y: Int((view.bounds.height - field.midY) * scale))?
                .usingColorSpace(.deviceRGB) else { continue }
            if color.blueComponent > 0.8, color.redComponent < 0.6, color.greenComponent < 0.55 { return true }
        }
        return false
    }

    /// **The cursor in the field of this identifier, as SwiftUI counts it**: a click on its words, then the event of
    /// SwiftUI's focus, the violet edge of the box, with the field's words in its editor. Focus by accessibility gave
    /// the editor and no SwiftUI focus (the run of 985bad848), and a click on the box's edge gave neither (the run of
    /// 7d41c74fc); a click on the words gave both each time.
    @MainActor static func focus(_ identifier: String, showing words: String, in room: Room) throws {
        let window = room.window
        Self.fresh(room.store)
        guard let field = Self.frame(of: identifier, in: window) else {
            throw ViewHost.Missing(description: "General has no field \(identifier)")
        }
        ViewHost.atOnce(ViewHost.click(NSPoint(x: field.midX, y: field.midY), in: window))
        guard Self.waitFor(5, { ViewHost.fieldWords(in: window) == words && Self.ring(around: field, in: window) }) else {
            throw ViewHost.Missing(description: "the field \(identifier) did not take SwiftUI's cursor (frame \(field), "
                + "editor \(ViewHost.fieldWords(in: window) ?? "none"))")
        }
    }

    /// His words in the field that has the cursor, in place of what it holds, until the field shows `shown`.
    @MainActor static func put(_ words: String, shown: String, in window: NSWindow) throws {
        let field = window.firstResponder as? NSTextView
        field?.selectAll(nil)
        field?.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
        guard ViewHost.turn(5, until: { ViewHost.fieldWords(in: window) == shown }) else {
            throw ViewHost.Missing(description: "the field shows \(ViewHost.fieldWords(in: window) ?? "nothing"), not \(shown)")
        }
    }

    /// His words, then Return on a store that the hub answered a moment ago, so that a save would go now.
    @MainActor static func type(_ words: String, shown: String, in room: Room) throws {
        try Self.put(words, shown: shown, in: room.window)
        Self.fresh(room.store)
        ViewHost.atOnce(ViewHost.keys("\r", in: room.window))
    }

    /// A picture file in the test's own folder, which the test removes.
    static func file(_ png: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("company-logo-\(UUID().uuidString).png")
        try png.write(to: url)
        return url
    }

    /// A PNG of `width` x `height` pixels in `space`: a violet left half and a green right half.
    static func picture(width: Int, height: Int, space: CFString = CGColorSpace.sRGB) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                             bytesPerRow: width * 4, space: CGColorSpace(name: space)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.42, green: 0.36, blue: 0.95, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        context.setFillColor(red: 0.2, green: 0.8, blue: 0.4, alpha: 1)
        context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
        let image = try #require(context.makeImage())
        let made = NSMutableData()
        let out = try #require(CGImageDestinationCreateWithData(made, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw ViewHost.Missing(description: "no PNG") }
        return made as Data
    }

    /// A logo as the hub keeps one: a PNG of 64 x 64, a violet disc on a clear ground, or a red one.
    static func logo(red: Bool = false) throws -> Data {
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        if red {
            context.setFillColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
        } else {
            context.setFillColor(red: 0.42, green: 0.36, blue: 0.95, alpha: 1)
        }
        context.fillEllipse(in: CGRect(x: 8, y: 8, width: 48, height: 48))
        let image = try #require(context.makeImage())
        let made = NSMutableData()
        let out = try #require(CGImageDestinationCreateWithData(made, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(out, image, nil)
        guard CGImageDestinationFinalize(out) else { throw ViewHost.Missing(description: "no PNG of the logo") }
        return made as Data
    }

    /// The names of a PNG's chunks, in their order.
    static func chunks(_ png: Data) -> [String] {
        let bytes = [UInt8](png)
        var names: [String] = [], at = 8
        while at + 8 <= bytes.count {
            let length = bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) }
            names.append(String(decoding: bytes[(at + 4)..<(at + 8)], as: UTF8.self))
            at += 12 + length
        }
        return names
    }

    /// The window's whole picture, for a person's look, where the run names a folder for pictures.
    @MainActor static func keepPicture(of window: NSWindow, as name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["FOUNDERIZER_PICTURES"], let view = window.contentView,
              let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: picture)
        guard let png = picture.representation(using: .png, properties: [:]) else { return }
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name))
    }

    /// The rows show only while the hub lists `company`, under Name, and go when the hub stops listing it while the
    /// page is open; a hub that does not list it is never asked for the company. The bugs that it catches: the rows on
    /// a fleet without Teams, where each save fails; rows that a kept reading keeps on the page after Teams ended; and a
    /// read of the company that sits in a view that is not drawn yet, so that the rows never come.
    @Test func theRowsCompanyAndLogoShowOnlyWhileTheHubListsCompany() async throws {
        struct Seen: Sendable {
            let nameWithout: Bool, companyWithout: Bool, readWithout: Bool, rows: Bool, companyAfter: Bool, nameAfter: Bool
        }
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let held = Held("theRowsCompanyAndLogoShowOnlyWhileTheHubListsCompany")
            defer { held.end() }
            let room = try Self.open(teams: false, company: ["name": "Example Labs"], access: false)
            defer { room.close() }
            let window = room.window
            // the page has read Name: the look that shows it says what else the card shows
            let without = try Self.read(until: "Alex", in: window)
            let readWithout = !room.requests("GET", "/ui/company").isEmpty
            // the fleet gets Teams: the company's reading, then its rows
            room.hub.give(try Self.reading(db: room.db, teams: true))
            Self.fresh(room.store)
            ViewHost.turn(10) { (room.store.reading("company.page") as CompanyPage?) != nil }
            let with = try Self.read(until: "Example Labs", in: window) ?? ""
            // its Teams ends while the page is open
            room.hub.give(try Self.reading(db: room.db, teams: false))
            Self.fresh(room.store)
            ViewHost.turn(10) { room.store.state?.ui_features?.contains(CompanyProfile.feature) == false }
            var after = ""
            Self.waitFor(2) {
                after = (try? Self.screen(window)) ?? ""
                return !after.contains("Example Labs")
            }
            return Seen(nameWithout: without != nil, companyWithout: without?.contains("Example Labs") == true,
                        readWithout: readWithout, rows: with.contains("Logo") && with.contains("Choose"),
                        companyAfter: after.contains("Example Labs"), nameAfter: after.contains("Alex"))
        }
        #expect(seen.nameWithout, "without Teams, Your profile shows Name")
        #expect(!seen.companyWithout, "and no row Company")
        #expect(!seen.readWithout, "and the app does not ask the hub for the company")
        #expect(seen.rows, "with Teams, the rows Company and Logo show")
        #expect(!seen.companyAfter, "the rows go when Teams ends while the page is open")
        #expect(seen.nameAfter, "and Name stays")
        #expect(screen.stayedHis)
    }

    /// **The Company field shows what it keeps, and Return sends that**, once: the hub's own name shows as it is; while
    /// the field has the cursor, 70 letters are 60, a letter more at the end or in the middle of a full field changes
    /// nothing, and a pasted line end is a space with no white space before the name; on Return the name goes trimmed,
    /// with no field for the logo; a refusal of the hub shows as Name shows a failed save, with Try again, and the field
    /// keeps his words. The bugs that it catches: the field shapes the hub's name and hides a character that a newer hub
    /// holds; the field shows 70 letters while the row keeps 60 (he saves a name that he did not see); a full field drops
    /// its last letter, out of his sight, for a letter put into its middle; no save, a save for each key, a write that
    /// takes the logo away too; and a refusal with no mark that takes his words out of the field.
    @Test func theCompanyFieldShowsWhatItKeepsAndReturnSendsIt() async throws {
        struct Seen: Sendable {
            let pasted: String?, more: String?, middle: String?, posts: Int, name: String?, png: Bool, mark: Bool,
                words: String?
        }
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let held = Held("theCompanyFieldShowsWhatItKeepsAndReturnSendsIt")
            defer { held.end() }
            // the hub's own name, with a character of Unicode 15.0 that a newer hub holds: the field shows it as it is
            let room = try Self.open(teams: true, company: ["name": "Example Labs \u{1FA77}"])
            defer { room.close() }
            let window = room.window
            room.hub.answer("POST", "/ui/company") { _ in
                (status: 409, body: Data(#"{"error": "This needs Founderizer for Teams, which this fleet does not have.", "code": "teams_off"}"#.utf8))
            }
            try Self.focus("company-name", showing: "Example Labs \u{1FA77}", in: room)
            let field = { window.firstResponder as? NSTextView }
            let none = NSRange(location: NSNotFound, length: 0)
            field()?.selectAll(nil)
            let sixty = String(repeating: "b", count: 60)
            // each edit, until the field shows what it keeps: a field that shows more is read when the wait ends
            field()?.insertText(String(repeating: "b", count: 70), replacementRange: none)
            ViewHost.turn(1) { ViewHost.fieldWords(in: window) == sixty }
            let pasted = ViewHost.fieldWords(in: window)
            field()?.insertText("c", replacementRange: none)
            ViewHost.turn(1) { ViewHost.fieldWords(in: window) == sixty }
            let more = ViewHost.fieldWords(in: window)
            field()?.setSelectedRange(NSRange(location: 10, length: 0))
            field()?.insertText("c", replacementRange: none)
            ViewHost.turn(1) { ViewHost.fieldWords(in: window) == sixty }
            let middle = ViewHost.fieldWords(in: window)
            // a paste with a line end, then Return
            try Self.type("  Acme\nWorks  ", shown: "Acme Works  ", in: room)
            let went = ViewHost.turn(5) { !room.posts("/ui/company").isEmpty }
            let mark = went ? try Self.shows("Try again", in: window, seconds: 5) : false
            let posts = room.posts("/ui/company")
            return Seen(pasted: pasted, more: more, middle: middle, posts: posts.count,
                        name: posts.first?["name"] as? String, png: posts.first?["png"] != nil, mark: mark,
                        words: ViewHost.fieldWords(in: window))
        }
        let sixty = String(repeating: "b", count: 60)
        #expect(seen.pasted == sixty, "70 letters are 60 in the field")
        #expect(seen.more == sixty, "a letter more at the end of a full field changes nothing")
        #expect(seen.middle == sixty, "nor one in its middle")
        #expect(seen.posts == 1, "one save on Return")
        #expect(seen.name == "Acme Works", "one line, trimmed at its ends")
        #expect(!seen.png, "a name alone keeps the logo")
        #expect(seen.mark, "the refusal shows as a failed save, with Try again")
        #expect(seen.words == "Acme Works  ", "and the field keeps his words, as one line with no space before them")
        #expect(screen.stayedHis)
    }

    /// **The trash removes the logo at once, and the tile shows the hub's truth after a write**: one write with `png`
    /// null and no name, and no question; when the read after it fails, the row keeps his removal with no "Saved" until
    /// a reading has the receipt's logo, and "Saved" comes with it; when the row's own read after his next write answers
    /// another logo (another device wrote between the two), his choice ends, and the tile shows that logo with no mark.
    /// General's loop also reads after each write (a write's answer wakes it), and its reading ends his choice as well:
    /// here the loop's first round after the trash waits on its read of the settings until the test ends, so the row's
    /// own read is the only one. The bugs that it catches: a trash that does nothing, asks first, or sends the name too
    /// (which could take the company's name away); a removed logo that comes back with an older reading, and "Saved"
    /// beside a logo that he replaced; and his picture with "Saving…" until the loop's next read after another device's
    /// write, or "Saving…" for ever beside that device's logo.
    @Test func theTrashRemovesTheLogoAndTheTileShowsTheHubsTruthAfterAWrite() async throws {
        struct Seen: Sendable {
            var shownBefore = false, posts = 0, pngNull = false, name = false, noPanel = false, keptOld = false,
                trashGone = false, savedEarly = false, savedLater = false, trashStaysGone = false,
                otherShown = false, otherRead = false, savedOther = false, savingOther = false, card = ""
        }
        let logo = try Self.logo()
        let other = try Self.logo(red: true)
        let file = try Self.file(Self.picture(width: 200, height: 100))
        defer { try? FileManager.default.removeItem(at: file) }
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let held = Held("theTrashRemovesTheLogoAndTheTileShowsTheHubsTruthAfterAWrite")
            defer { held.end() }
            let pick = CompanyLogoRow.pickFile
            defer { CompanyLogoRow.pickFile = pick }
            CompanyLogoRow.pickFile = { file }
            let room = try Self.open(teams: true, company: ["name": "Example Labs", "logo": "0123456789abcdef",
                                                           "png": logo.base64EncodedString()])
            defer { room.close() }
            let window = room.window, client = room.store.installation, company = room.company, settings = room.settings
            // the loop's first read of the settings from here on waits until the test ends, and its round with it
            let loop = HeldRead()
            defer { loop.release() }
            Self.answerEachRequestOnItsOwnThread(room.hub)
            room.hub.answer("GET", "/ui/settings") { _ in
                if loop.takes() { loop.hold() }
                return (status: 200, body: settings.page)
            }
            loop.arm()
            // the first write: the hub takes the removal, and each read after it fails
            let writes = Counter()
            room.hub.answer("POST", "/ui/company") { request in
                if writes.next() == 1 {
                    company.failing = true
                    return (status: 200, body: Self.receipt(request, client: client, ["name": "Example Labs",
                                                                                      "logo": NSNull()]))
                }
                // the second: another device writes its logo between his write and the read after it
                company.set("logo", "2222222222222222")
                company.set("png", other.base64EncodedString())
                return (status: 200, body: Self.receipt(request, client: client, ["name": "Example Labs",
                                                                                  "logo": "1111111111111111"]))
            }
            var seen = Seen()
            seen.shownBefore = (room.store.reading("company.page") as CompanyPage?)?.png == logo
            guard Self.frame(of: "company-logo-remove", in: window) != nil else {
                throw ViewHost.Missing(description: "the row Logo has no trash")
            }
            try Self.keepPicture(of: window, as: "company-rows.png")
            Self.fresh(room.store)
            try Self.press("company-logo-remove", in: window)
            // each wait ends on its event, with a short limit; with no write, nothing that follows one can come
            guard ViewHost.turn(3, until: { !room.posts("/ui/company").isEmpty }),
                  let wrote = room.requests("POST", "/ui/company").first?.at else { return seen }
            seen.noPanel = NSApp.modalWindow == nil && window.attachedSheet == nil
            // the read after the write fails: the row keeps his removal; one look at the card
            ViewHost.turn(3) { room.requests("GET", "/ui/company").contains { $0.at > wrote } }
            seen.trashGone = Self.waitFor(2) { Self.element("company-logo-remove", in: window) == nil }
            seen.keptOld = (room.store.reading("company.page") as CompanyPage?)?.logo == "0123456789abcdef"
            seen.savedEarly = try Self.screen(window).contains("Saved")
            // the next reading of General's loop has the receipt's logo
            company.failing = false
            company.set("logo", NSNull())
            company.set("png", NSNull())
            room.store.keep(CompanyPage(db: room.db, name: "Example Labs", logo: nil, png: nil), as: "company.page")
            seen.savedLater = try Self.shows("Saved", in: window, seconds: 2)
            seen.trashStaysGone = Self.element("company-logo-remove", in: window) == nil
            let removal = room.posts("/ui/company")
            seen.posts = removal.count
            seen.pngNull = removal.first?["png"] is NSNull
            seen.name = removal.first?["name"] != nil
            // the next write: a picture; the row's read after it answers another device's logo, which the tile shows
            Self.fresh(room.store)
            _ = Self.element("company-logo-choose", in: window)?.perform(NSSelectorFromString("accessibilityPerformPress"))
            guard ViewHost.turn(3, until: { room.posts("/ui/company").count >= 2 }),
                  let second = room.requests("POST", "/ui/company").last?.at else { return seen }
            ViewHost.turn(3) { room.requests("GET", "/ui/company").contains { $0.at > second } }
            seen.otherShown = Self.waitFor(2) { Self.tileIsRed(in: window) }
            seen.otherRead = (room.store.reading("company.page") as CompanyPage?)?.logo == "2222222222222222"
            // one look at the card once "Saving…" would show for a save that still ran (`LoadingLine.quiet` after it)
            let quiet = Double(LoadingLine.quiet.components.seconds) + 0.4
            ViewHost.turn(second.addingTimeInterval(quiet).timeIntervalSinceNow)
            seen.card = try Self.screen(window)
            seen.savedOther = seen.card.contains("Saved")
            seen.savingOther = seen.card.contains("Saving")
            return seen
        }
        #expect(seen.shownBefore, "the row shows the hub's logo")
        #expect(seen.posts == 1, "one write")
        #expect(seen.pngNull, "with png null")
        #expect(!seen.name, "and no name")
        #expect(seen.noPanel, "and no question")
        #expect(seen.keptOld && seen.trashGone, "the read after the write failed, and the row kept his removal")
        #expect(!seen.savedEarly, "with no Saved beside it")
        #expect(seen.savedLater && seen.trashStaysGone, "Saved comes with the reading that has the receipt's logo")
        #expect(seen.otherRead && seen.otherShown, "the row's read after the receipt is the truth: the tile shows another device's logo")
        #expect(!seen.savedOther && !seen.savingOther, "with no mark, neither Saved nor Saving…; the card read: \(seen.card)")
        #expect(screen.stayedHis)
    }

    /// **A reading from before his write is never shown**: a company write does not change the hub's generation, so a
    /// read of General's loop that started before his write could answer after it. In the stand-in hub's order: the
    /// loop's read of the company goes and waits; he saves a new name and removes the logo, and the read after each
    /// answers; then the loop's read answers with the old name and logo, last. The row keeps the new values: the reading,
    /// the field when he leaves it, and no trash. The bug that it catches: the old logo, also a removed one, back beside
    /// "Saved", and the old name in the field, until General's next read. His new name is one that the text reader reads
    /// letter for letter in the field: it reads the "Acme" of "Acme Works" there as three Cyrillic letters (a look at the
    /// card's picture with those words in the field), so a look for "Acme Works" never found them.
    @Test func aReadingFromBeforeHisWriteIsNeverShown() async throws {
        struct Seen: Sendable {
            let held: Bool, posts: Int, roundEnded: Bool, name: String?, logo: String?, trash: Bool, field: Bool,
                card: String
        }
        let logo = try Self.logo()
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let heldLoop = Held("aReadingFromBeforeHisWriteIsNeverShown")
            defer { heldLoop.end() }
            // the store's page readings count none of his writes: General's loop keeps the owner's name only from a
            // read that no write of this Mac followed, so his two writes would take the round's Ana away too, and its
            // end would never show; the company's rule (`CompanyWrites`) counts the page's own writes, not these
            let room = try Self.open(teams: true, company: ["name": "Example Labs", "logo": "0123456789abcdef",
                                                           "png": logo.base64EncodedString()], pageWrites: NotificationCenter())
            defer { room.close() }
            let window = room.window, client = room.store.installation, company = room.company
            let stale = HeldRead()
            defer { stale.release() }
            Self.answerEachRequestOnItsOwnThread(room.hub)
            room.hub.answer("GET", "/ui/company") { _ in
                guard stale.takes() else { return company.answer }
                let before = company.page                   // the round's answer, as the hub held it when the read came
                stale.hold()
                return (status: 200, body: before)
            }
            room.hub.answer("POST", "/ui/company") { request in
                let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
                if let name = body["name"] { company.set("name", name) }
                if body["png"] != nil { company.set("logo", NSNull()); company.set("png", NSNull()) }
                return (status: 200, body: Self.receipt(request, client: client, ["name": body["name"] ?? "Example Labs",
                                                                                  "logo": NSNull()]))
            }
            // a round of General's loop: its settings say Ana, so its end shows; its read of the company waits
            room.settings.set("settings", Self.owner("Ana"))
            stale.arm()
            var state = (try JSONSerialization.jsonObject(with: Self.reading(db: room.db, teams: true))) as? [String: Any] ?? [:]
            state["ui_features"] = [OwnerProfile.feature, CompanyProfile.feature, DefaultModels.feature]
            room.hub.give(try JSONSerialization.data(withJSONObject: state))
            Self.fresh(room.store)
            let held = ViewHost.turn(5) { stale.arrived }
            // his writes, while it waits: a name on Return, then the trash
            try Self.focus("company-name", showing: "Example Labs", in: room)
            try Self.type("Example Works", shown: "Example Works", in: room)
            ViewHost.turn(5) { (room.store.reading("company.page") as CompanyPage?)?.name == "Example Works" }
            Self.fresh(room.store)
            try Self.press("company-logo-remove", in: window)
            ViewHost.turn(5) { (room.store.reading("company.page") as CompanyPage?)?.logo == nil }
            // the old round answers last, and ends: its settings show Ana
            stale.release()
            let roundEnded = ViewHost.turn(5) {
                (room.store.reading("profile.page") as OwnerProfilePage?)?.name?.value == "Ana"
            }
            let reading: CompanyPage? = room.store.reading("company.page")
            // the field, once he leaves it, shows the row's value: the card's words of the last look, for the log too
            try Self.focus("owner-name", showing: "Ana", in: room)
            var card = ""
            let shown = Self.waitFor(2) {
                card = (try? Self.screen(window)) ?? ""
                return card.contains("Example Works")
            }
            return Seen(held: held, posts: room.posts("/ui/company").count, roundEnded: roundEnded, name: reading?.name,
                        logo: reading?.logo, trash: Self.element("company-logo-remove", in: window) != nil,
                        field: shown && !card.contains("Example Labs"), card: card)
        }
        #expect(seen.held && seen.posts == 2 && seen.roundEnded, "the loop's read waited through his two writes, then ended")
        #expect(seen.name == "Example Works" && seen.logo == nil, "the reading keeps his new name and no logo")
        #expect(!seen.trash, "the removed logo does not come back")
        #expect(seen.field, "the field shows his new name when he leaves it; the card read: \(seen.card)")
        #expect(screen.stayedHis)
    }

    /// A read of the test's hub that waits, once armed, until the test lets it answer.
    final class HeldRead: @unchecked Sendable {
        private let lock = NSLock(), gate = DispatchSemaphore(value: 0)
        private var armed = false, came = false, released = false
        func arm() { lock.withLock { armed = true } }
        /// True once, for the first read after `arm`.
        func takes() -> Bool { lock.withLock { guard armed else { return false }; armed = false; came = true; return true } }
        func hold() { _ = gate.wait(timeout: .now() + 20) }
        /// Lets the held read answer (once; again does nothing).
        func release() { if lock.withLock({ let first = !released; released = true; return first }) { gate.signal() } }
        var arrived: Bool { lock.withLock { came } }
    }

    /// **Each request of the test's hub on a thread of its own**, so that a read that a test holds (`HeldRead`) holds
    /// no other request. The stand-in hub does that while it holds a route (`LoopbackHub.holdRestores`), and these tests
    /// send no restore, so holding the restores changes nothing else.
    static func answerEachRequestOnItsOwnThread(_ hub: LoopbackHub) { hub.holdRestores() }

    /// The logo's tile shows red: the middle of the tile, at the left of Choose….
    @MainActor static func tileIsRed(in window: NSWindow) -> Bool {
        guard let choose = Self.frame(of: "company-logo-choose", in: window), let view = window.contentView,
              let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return false }
        view.layoutSubtreeIfNeeded()
        view.cacheDisplay(in: view.bounds, to: picture)
        let scale = CGFloat(picture.pixelsWide) / view.bounds.width
        let middle = NSPoint(x: choose.minX - 8 - LogoTile.settingsSide / 2, y: choose.midY)
        guard let color = picture.colorAt(x: Int(middle.x * scale), y: Int((view.bounds.height - middle.y) * scale))?
            .usingColorSpace(.deviceRGB) else { return false }
        return color.redComponent > 0.7 && color.greenComponent < 0.35 && color.blueComponent < 0.35
    }

    /// **Name keeps its rules through the row type that it shares with Company** (the area's condition: no change of
    /// its behaviour), in one walk of its field: a click into it and out of it sends nothing, and a name that he typed
    /// goes as the cursor leaves (so the click had SwiftUI's cursor); a reading that the hub begins to offer while he types
    /// (`default_models`) keeps his words and the cursor in the field and sends nothing; a name that the hub would refuse
    /// is the row's own warning and goes nowhere; a good one goes on Return to `POST /ui/settings` as `owner.name`, and
    /// the row reads `/ui/settings` again at once; nothing goes to the company. The bugs that it catches: each focus loss
    /// sends the name that the field shows, which takes back a name that the Mac or his agent gave the fleet meanwhile;
    /// a new reading of the hub blanks General and builds its sections again, so a half-typed name goes and the field
    /// loses the cursor; the shared row takes Company's rule for Name (a name with a digit goes to the hub), or sends a
    /// name to the other route; the row keeps the reading from before the save until General's next read.
    @Test func nameKeepsItsRulesThroughTheSharedRow() async throws {
        struct Seen: Sendable {
            let typing: Bool, first: String?, warned: Bool, refused: Int, saved: String?, readAgain: Bool, shown: String?,
                companyPosts: Int
        }
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let held = Held("nameKeepsItsRulesThroughTheSharedRow")
            defer { held.end() }
            let room = try Self.open(teams: true, company: ["name": "Example Labs"])
            defer { room.close() }
            let window = room.window, client = room.store.installation, settings = room.settings
            room.hub.answer("POST", "/ui/settings") { request in
                let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any]
                let name = (body?["settings"] as? [String: Any])?[OwnerProfile.name] as? String ?? ""
                settings.set("settings", Self.owner(name))
                return (status: 200, body: Self.receipt(request, client: client, ["changed": [OwnerProfile.name]]))
            }
            let names = { room.posts("/ui/settings").map { ($0["settings"] as? [String: Any])?[OwnerProfile.name] as? String } }
            // in and out, then a typed name that goes as the cursor leaves: the first write is that name
            try Self.focus("owner-name", showing: "Alex", in: room)
            try Self.focus("company-name", showing: "Example Labs", in: room)
            try Self.focus("owner-name", showing: "Alex", in: room)
            try Self.put("Ana", shown: "Ana", in: window)
            // while he types, the hub offers the default models, which General reads from `/ui/settings` too: the round
            // that reads them ends with his words and the cursor still in the field, and nothing sent
            let name = Self.frame(of: "owner-name", in: window)
            room.hub.give(try Self.reading(db: room.db, teams: true, more: [DefaultModels.feature]))
            Self.fresh(room.store)
            ViewHost.turn(5) { (room.store.reading("defaults.page") as DefaultModelsPage?) != nil }
            let kept = Self.waitFor(2) {
                ViewHost.fieldWords(in: window) == "Ana" && name.map { Self.ring(around: $0, in: window) } == true
            }
            let typing = kept && names().isEmpty
            room.hub.give(try Self.reading(db: room.db, teams: true))
            try Self.focus("company-name", showing: "Example Labs", in: room)
            ViewHost.turn(5) { !names().isEmpty }
            let first = names().first ?? nil
            // a name that the hub would refuse, then a good one on Return
            ViewHost.turn(5) { (room.store.reading("profile.page") as OwnerProfilePage?)?.name?.value == "Ana" }
            try Self.focus("owner-name", showing: "Ana", in: room)
            try Self.type("Ana 2", shown: "Ana 2", in: room)
            let warned = try Self.shows("Use letters and spaces only", in: window, seconds: 5)
            let refused = names().count - 1
            try Self.type("Sam", shown: "Sam", in: room)
            ViewHost.turn(5) { names().count >= 2 + refused }
            // General's loop reads the settings and the company together; the read after a save reads the settings alone,
            // so after the save the settings are read more often than the company
            let readsAgain = {
                let saved = room.requests("POST", "/ui/settings").last?.at ?? .distantFuture
                let reads = { (path: String) in room.requests("GET", path).filter { $0.at >= saved }.count }
                return reads("/ui/settings") > reads("/ui/company")
            }
            let shown = { (room.store.reading("profile.page") as OwnerProfilePage?)?.name?.value }
            ViewHost.turn(5) { readsAgain() && shown() == "Sam" }
            return Seen(typing: typing, first: first, warned: warned, refused: refused, saved: names().last ?? nil,
                        readAgain: readsAgain(), shown: shown(), companyPosts: room.posts("/ui/company").count)
        }
        #expect(seen.typing, "a reading that the hub begins to offer keeps his words and the cursor, and sends nothing")
        #expect(seen.first == "Ana", "a click in and out sent nothing, and a typed name went as the cursor left")
        #expect(seen.warned, "Name's own words for a name that the hub would refuse")
        #expect(seen.refused == 0, "and nothing goes")
        #expect(seen.saved == "Sam", "a good name goes to the settings as owner.name")
        #expect(seen.readAgain && seen.shown == "Sam", "the save reads the settings again at once")
        #expect(seen.companyPosts == 0, "and nothing goes to the company")
        #expect(screen.stayedHis)
    }

    /// A picture that he chose goes once, as the logo that the row's own `make` makes of it, and while a picture is made
    /// Try again, Choose… and the trash are dimmed and do nothing: no two writes go out in no order. The making waits
    /// for a gate that the test opens, so the three are pressed while the second picture is made. To a hub that takes
    /// the large logo (`company_large`), each write, Try again's after the second one failed too, carries both pictures,
    /// each drawn from the file (owner API 1.398). The bugs that it catches: after a failed save he chooses another
    /// picture and presses Try again, Choose… or the trash while it is made, and the old picture, a third one or a
    /// removal goes too, so the hub can end with the wrong logo beside "Saved"; a `make` that sends no logo of the
    /// picture; and a large picture that does not go, that Try again leaves out, or that is drawn from the small one.
    @Test func aChosenPictureGoesOnceAndNothingElseGoesWhileItIsMade() async throws {
        struct Seen: Sendable {
            let firstFailed: Bool, pressedWhileMade: Bool, started: Int, posts: Int, retried: Bool, sent: [String?],
                sent128: [String?]
        }
        let file = try Self.file(Self.picture(width: 200, height: 100))
        defer { try? FileManager.default.removeItem(at: file) }
        // both pictures of the file, as the owner's Mac draws them, apart from the row's own `picked`
        let made = try CompanyLogo.pngs(from: file, remake: true, large: true)
        let large = try #require(made.large, "a large picture of the file")
        let making = Making()
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let held = Held("aChosenPictureGoesOnceAndNothingElseGoesWhileItIsMade")
            defer { held.end() }
            let pick = CompanyLogoRow.pickFile, make = CompanyLogoRow.make
            defer { CompanyLogoRow.pickFile = pick; CompanyLogoRow.make = make; making.releaseAll() }
            CompanyLogoRow.pickFile = { file }
            // the row's own making, behind the test's gate
            CompanyLogoRow.make = { url in
                making.begins()
                defer { making.ends() }
                return try make(url)
            }
            let room = try Self.open(teams: true, company: ["name": "Example Labs"])
            defer { room.close() }
            let window = room.window, client = room.store.installation, company = room.company
            // the hub takes the large logo: it names `company_large`, its own word
            var state = (try JSONSerialization.jsonObject(with: Self.reading(db: room.db, teams: true))) as? [String: Any] ?? [:]
            state["ui_features"] = [OwnerProfile.feature, CompanyProfile.feature, "company_large"]
            room.hub.give(try JSONSerialization.data(withJSONObject: state))
            let writes = Counter()
            room.hub.answer("POST", "/ui/company") { request in
                // the first two writes are refused: the first picture's, and the second picture's, which Try again sends again
                if writes.next() <= 2 {
                    return (status: 409, body: Data(#"{"error": "Another write is on its way.", "code": "busy"}"#.utf8))
                }
                let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any]
                company.set("png", body?["png"] ?? NSNull())
                company.set("logo", "0123456789abcdef")
                return (status: 200, body: Self.receipt(request, client: client, ["name": "Example Labs",
                                                                                  "logo": "0123456789abcdef"]))
            }
            // Choose…, as VoiceOver presses it: the button wherever the row draws it
            guard Self.frame(of: "company-logo-choose", in: window) != nil else {
                throw ViewHost.Missing(description: "the row Logo has no Choose…")
            }
            let choose = { _ = Self.element("company-logo-choose", in: window)?.perform(NSSelectorFromString("accessibilityPerformPress")) }
            Self.fresh(room.store)
            choose()
            ViewHost.turn(5) { making.started == 1 }
            making.open()
            ViewHost.turn(5) { !room.posts("/ui/company").isEmpty }
            let firstFailed = try Self.shows("Try again", in: window, seconds: 5)
            // another picture, and Try again, Choose… and the trash while it is made
            Self.fresh(room.store)
            choose()
            ViewHost.turn(5) { making.started == 2 }
            var pressedWhileMade = false
            if let again = try ViewHost.middle(of: "Try again", in: window, seconds: 2) {
                pressedWhileMade = making.now
                ViewHost.atOnce(ViewHost.click(again, in: window))
            }
            choose()
            try Self.press("company-logo-remove", in: window)
            making.open()
            // the write of the second picture, after its making ended, which the hub refuses too
            ViewHost.turn(5) {
                making.finished >= 2 && room.requests("POST", "/ui/company").contains { $0.at > making.lastEnd }
            }
            // Try again, once the row has that refusal: his kept picture goes again; then the read after it
            var retried = false
            if let again = try ViewHost.middle(of: "Try again", in: window, seconds: 2) {
                let pressed = Date()
                ViewHost.atOnce(ViewHost.click(again, in: window))
                retried = ViewHost.turn(5) { room.requests("POST", "/ui/company").contains { $0.at > pressed } }
            }
            let wrote = room.requests("POST", "/ui/company").last?.at ?? .distantFuture
            ViewHost.turn(5) { room.requests("GET", "/ui/company").contains { $0.at > wrote } }
            let posts = room.posts("/ui/company")
            return Seen(firstFailed: firstFailed, pressedWhileMade: pressedWhileMade, started: making.started,
                        posts: posts.count, retried: retried, sent: posts.map { $0["png"] as? String },
                        sent128: posts.map { $0["png128"] as? String })
        }
        #expect(seen.firstFailed, "the first write failed, with Try again")
        #expect(seen.pressedWhileMade, "Try again, Choose… and the trash were pressed while the second picture was made")
        #expect(seen.started == 2, "Choose… made no third picture")
        #expect(seen.retried, "Try again after the second refusal sends his kept picture again")
        #expect(seen.posts == 3, "one write for each picture and one for Try again, and none while a picture was made")
        #expect(seen.sent.allSatisfy { $0 == made.small.base64EncodedString() }, "each the logo of the picture")
        #expect(seen.sent128.allSatisfy { $0 == large.base64EncodedString() },
                "each with the large logo of the picture, Try again's too")
        #expect(screen.stayedHis)
    }

    /// The pictures that the test's `make` began and finished, and the gate that each making waits for until the test
    /// opens it.
    final class Making: @unchecked Sendable {
        private let lock = NSLock()
        private var begun = 0, done = 0, waiting = 0, ended = Date.distantFuture
        private let gate = DispatchSemaphore(value: 0)
        func begins() {
            lock.withLock { begun += 1; waiting += 1 }
            _ = gate.wait(timeout: .now() + 20)        // the test's own end opens it too
            lock.withLock { waiting -= 1 }
        }
        func ends() { lock.withLock { done += 1; ended = Date() } }
        /// Lets one making that waits go on.
        func open() { if lock.withLock({ waiting }) > 0 { gate.signal() } }
        /// Lets each making that waits go on.
        func releaseAll() { for _ in 0..<lock.withLock({ waiting }) { gate.signal() } }
        var now: Bool { lock.withLock { begun > done } }
        var started: Int { lock.withLock { begun } }
        var finished: Int { lock.withLock { done } }
        /// When the last making ended.
        var lastEnd: Date { lock.withLock { ended } }
    }

    /// A picked picture goes as the owner's Mac writes a logo: drawn again in sRGB with no colour profile, also when it is
    /// a PNG of 64 x 64 already (decision D115), and its large picture of 128 x 128 the same way (D149). The bug that it
    /// catches: `remake` lost, so a ready PNG goes as it is, and its profile, with the profile's own name and words,
    /// leaves the owner's Mac.
    @Test func aPickedPictureGoesInSRGBWithNoColourProfile() throws {
        let ready = try Self.picture(width: 64, height: 64, space: CGColorSpace.displayP3)
        try #require(Self.chunks(ready).contains("iCCP") && ready.count <= CompanyProfile.logoMost,
                     "the test's picture is a ready logo with a colour profile")
        let file = try Self.file(ready)
        defer { try? FileManager.default.removeItem(at: file) }
        let made = try CompanyLogoRow.picked(file)
        #expect(Self.chunks(made.small) == ["IHDR", "sRGB", "IDAT", "IEND"])
        #expect(CompanyProfile.logoImage(made.small)?.width == 64)
        let large = try #require(made.large, "the large picture too")
        #expect(Self.chunks(large) == ["IHDR", "sRGB", "IDAT", "IEND"])
        #expect(CGImageSourceCreateWithData(large as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }?
                    .width == 128)
    }

    /// The client sends the logo's PNG as standard base64 with its padding and no line end, and null to remove it,
    /// each with no name; and a write of the name carries no picture. The bugs that it catches: bytes in the body that
    /// are no JSON (the app stops), base64 cut into lines or in the URL alphabet, which the hub's strict read refuses, a
    /// write of the logo that takes the name, and a write of the name that takes the logo or its large picture.
    @Test func theClientSendsThePNGAsStandardBase64AndNullRemovesIt() async throws {
        let hub = try LoopbackHub(state: Self.reading(db: "g-1", teams: true))
        defer { hub.stop() }
        hub.answer("POST", "/ui/company") { request in
            (status: 200, body: Self.receipt(request, client: "example-mac", ["name": NSNull(), "logo": NSNull()]))
        }
        let bytes = Data([0xFB, 0xFF, 0xBF] + (0..<97).map { UInt8(truncatingIfNeeded: $0 &* 37) })     // 100 bytes
        let address = try #require(URL(string: hub.address))
        _ = try await CompanyProfileClient().save(png: bytes, hub: address, database: "g-1", client: "example-mac")
        _ = try await CompanyProfileClient().save(png: nil, hub: address, database: "g-1", client: "example-mac")
        _ = try await CompanyProfileClient().save(name: "Example Labs", hub: address, database: "g-1", client: "example-mac")
        let raw = hub.requests.filter { $0.method == "POST" && $0.path == "/ui/company" }.map(\.body)
        try #require(raw.count == 3)
        let bodies = raw.map { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] ?? [:] }
        let sent = bodies[0]["png"] as? String
        #expect(sent == bytes.base64EncodedString())
        #expect(sent?.hasPrefix("+/+/") == true && sent?.hasSuffix("==") == true, "the standard alphabet, padded")
        #expect(!raw[0].contains("\\n") && !raw[0].contains("\\r") && !raw[0].contains("\n"), "no line end")
        #expect(bodies[1]["png"] is NSNull, "null removes the logo")
        #expect(bodies[0]["name"] == nil && bodies[1]["name"] == nil, "and no name goes with it")
        #expect(bodies[2]["name"] as? String == "Example Labs" && bodies[2]["png"] == nil && bodies[2]["png128"] == nil,
                "the name alone carries neither picture")
    }
}
