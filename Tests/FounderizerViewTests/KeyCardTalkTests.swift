import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **A key request's card shows his talk with the manager over its form** (owner feature `need_clarify`): a key
/// request that took another's place carries his question about it (the area Needs-you and the manager, 21 November
/// 2026), and a chat's card drew the talk only inside the answer box, which a key card does not have. Needs you draws it
/// over every request's answers already.
@Suite(.serialized, .timeLimit(.minutes(10))) struct KeyCardTalkTests {
    @Test func anOpenKeyCardInAChatShowsHisTalkOverItsForm() async throws {
        let (shown, screen) = try await ViewHost.onMainLoop { () -> Bool in
            let now = Int(Date().timeIntervalSince1970)
            let store = ViewHost.store(try ViewHost.reading(
                needs: [["id": 71, "title": "Enter the API key for the logs", "why": "", "todo": "",
                         "raised": now - 300, "by": "manager", "answered": NSNull(), "kind": "secret",
                         "secret": ["kind": "api_key", "env": "ACME_LOGS_KEY"],
                         "talk": [["who": "owner", "text": "Which account is this for?", "ts": now - 200],
                                  ["who": "manager", "text": "The shared one of the support team.", "ts": now - 100]]]],
                features: [NeedTalk.feature, NeedClarify.feature]))
            store.destination = .agent("manager")
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            return try ViewHost.middle(of: "Which account is this for", in: window) != nil
        }
        #expect(shown, "his question stands on the key card")
        #expect(screen.stayedHis)
    }

    /// **His bubble over a login's form ends where the form ends**, in a chat's card and on Needs you (the owner's "not
    /// aligned, please fix" of 22 November 2026, with a picture of each). The bug that this catches: the talk takes the
    /// card's whole width, and the column's on Needs you, while the form stops at its own width in a chat and is a
    /// step's field wide on Needs you, so his bubble stands past the form's right edge.
    @Test func hisBubbleOverALoginsFormEndsWhereTheFormEnds() async throws {
        typealias Edges = (bubble: CGFloat, form: CGFloat)
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (chat: Edges?, step: Edges?) in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            let database = "view-test-\(UUID().uuidString)"
            let state = try Self.loginReading(database)
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            // the central vault answers with the key that this Mac pinned, so the form shows its fields and keeps them
            hub.give(try JSONSerialization.data(withJSONObject: [
                "db": database, "fleet": Self.fleet, "machines": [], "held": [:],
                "central": ["ok": true, "recipient": Self.recipient, "fleet": Self.fleet, "pins": [:], "grants": [],
                            "pool": []],
            ]), at: "/ui/vault")
            _ = ViewHost.store(try HubState.decode(state))         // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            CentralVaultPins.pin(Self.recipient, hub: store.hub, fleet: Self.fleet)
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            store.destination = .agent("manager")
            // wider than a chat's card with a form of its full width, as on his Mac
            let window = ViewHost.window(store, size: NSSize(width: 1500, height: 900))
            defer { ViewHost.close(window) }
            let bubble = "You: \(Self.question)"
            @MainActor func edges(_ form: String, box: Bool) -> Edges? {
                guard let talk = Self.element(in: window, { $0.label == bubble }),
                      let field = Self.element(in: window, { $0.identifier == form }) else { return nil }
                let place = Self.frame(of: field)
                guard let edge = box ? Self.boxEdge(of: place, in: window) : place.maxX else { return nil }
                return (Self.frame(of: talk).maxX, edge)
            }
            // The edges once two reads 0.2 s apart agree: a layout that still moves gives none.
            @MainActor func steady(_ form: String, box: Bool) -> Edges? {
                for _ in 0..<40 {
                    let first = edges(form, box: box)
                    ViewHost.turn(0.2)
                    if let first, let second = edges(form, box: box), first == second { return second }
                }
                return nil
            }
            // In a chat, the form's right edge is its Save's, at the end of its row.
            ViewHost.turn(20) { hub.requests.contains(where: { $0.path == "/ui/vault" }) }
            let chat = steady("secret-save", box: false)
            // On Needs you, the request at hand is its two fields alone, in the middle: the edge of a field's box.
            store.destination = .needs
            let step = steady("secret-password", box: true)
            return (chat, step)
        }
        let chat = try #require(seen.chat, "the chat's card shows his bubble and the form")
        let step = try #require(seen.step, "Needs you shows his bubble and the form's fields")
        #expect(abs(chat.bubble - chat.form) <= 1,
                "in a chat, his bubble ends at \(chat.bubble), the form at \(chat.form)")
        #expect(abs(step.bubble - step.form) <= 1,
                "on Needs you, his bubble ends at \(step.bubble), the fields' boxes at \(step.form)")
        #expect(screen.stayedHis)
    }

    /// **A key card's parts end at one right edge, and its values start at one place** (the owner, 26 November 2026, of
    /// a key request's card in a chat: "also on a card, alignment is very important and this does not look good at
    /// all"). The bugs that this catches: the form stops at a width of its own while the prompt icons and the steps run
    /// to the card's edge, so the card has two right edges; or the variable name stands right-aligned over a Key field
    /// of a fixed width, so the name and the field start at two places.
    @Test func aKeyCardsPartsEndAtOneRightEdgeAndItsValuesStartAtOnePlace() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> [CGFloat]? in
            try Self.keyStore([Self.keyNeed(73, env: "EXAMPLE_REPORT_READ_KEY", site: "https://reports.example.com")]) { store in
                store.destination = .agent("manager")
                // as wide as his Mac's chat, where the card is wider than a form page's cards
                let window = ViewHost.window(store, size: NSSize(width: 1500, height: 900))
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element(in: window, { $0.identifier == "secret-password" }) != nil }
                // the steps under Details, open, as in his picture
                if let details = Self.element(in: window, { $0.identifier == "need-more-73" }) { Self.press(details) }
                // the right edges of the row of prompt icons, of Save and of the Key field, then where the variable
                // name and the Key field start
                let edges = Self.steady(window) {
                    guard let copy = Self.element(in: window, { $0.identifier == "need-prompt-73" }),
                          let save = Self.element(in: window, { $0.identifier == "secret-save" }),
                          let name = Self.element(in: window, { $0.identifier == "secret-env" }),
                          let key = Self.box(of: "secret-password", in: window) else { return nil }
                    // the row is the copy icon, then a Do it icon for each agent app that the Mac has (`PromptIcons`;
                    // the host's are both): its right end is the right-most of the icons that the card shows
                    let row = DoItApp.allCases
                        .compactMap { app in
                            Self.element(in: window, { $0.identifier == "need-prompt-73-\(app.rawValue)" })
                        }
                        .reduce(Self.frame(of: copy).maxX) { max($0, Self.frame(of: $1).maxX) }
                    return [row, Self.frame(of: save).maxX, key.right, Self.frame(of: name).minX, key.left]
                }
                try ViewHost.picture(of: window, as: "key-card.png")
                return edges
            }
        }
        let edges = try #require(seen, "the chat's card shows the copy icon, the variable name, the Key field and Save")
        let (row, save, key, name, field) = (edges[0], edges[1], edges[2], edges[3], edges[4])
        // each prompt icon is the app's icon button (main, 27 November 2026): its circle, `IconMetrics.small` wide,
        // stands in the middle of its frame, `IconMetrics.side` wide, so the row's last circle ends 3 points before the
        // last icon's frame
        let circle = row - (IconMetrics.side - IconMetrics.small) / 2
        #expect(abs(circle - save) <= 1, "the prompt icons' last circle ends at \(circle), Save at \(save)")
        // the form's card ends where Save ends, and the Key field 16 points inside it, as every row of a card
        #expect(abs(key + FormMetrics.rowInset - save) <= 1.5, "the Key field ends at \(key), Save at \(save)")
        #expect(abs(name - field) <= 1, "the variable name starts at \(name), the Key field at \(field)")
        #expect(screen.stayedHis)
    }

    /// **A variable name that does not fit beside the column of the titles stands under its title, on one line, and so
    /// does every value of its card** (the validator's read of 27 November 2026 of the card's own window, 420 points
    /// wide at first: a long name broke inside the name, with "Variable name" between its two lines). The bugs: the rows
    /// keep the column in a card too narrow for its widest value, or only the long value's row goes under its title, so
    /// the card's values start at two places. The card stands as its own window draws it, at that window's width; the
    /// pictures also show it at the window's least width, 340 points, and a login request with no known site.
    @Test func aLongVariableNameStandsUnderItsTitleOnOneLineInTheCardsOwnWindow() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> [CGFloat]? in
            try Self.keyStore([Self.keyNeed(75, env: "EXAMPLE_CRM_REPORT_READ_KEY_FOR_ACME_INC", site: "https://crm.example.com"),
                               Self.loginNeed(77)]) { store in
                var seen: [CGFloat]?
                for width in [420, 340] as [CGFloat] {
                    for need in store.state?.needs ?? [] {
                        let view = NSHostingView(rootView: NeedRequestCard(store: store, need: need)
                            .environment(\.glyphTeam, ["manager"])
                            .frame(width: width).frame(maxHeight: .infinity, alignment: .top)
                            .background(FleetStyle.surface).preferredColorScheme(.dark))
                        view.sizingOptions = []
                        let window = ViewHost.window(showing: view, size: NSSize(width: width, height: 560))
                        defer { ViewHost.close(window) }
                        ViewHost.turn(20) { Self.element(in: window, { $0.identifier == "secret-password" }) != nil }
                        // the variable name's height and where it starts, and where the Key field starts
                        let read = Self.steady(window) { () -> [CGFloat]? in
                            guard let key = Self.box(of: "secret-password", in: window) else { return nil }
                            guard need.id == 75 else { return [key.left] }
                            guard let name = Self.element(in: window, { $0.identifier == "secret-env" }) else { return nil }
                            return [Self.frame(of: name).height, Self.frame(of: name).minX, key.left]
                        }
                        try ViewHost.picture(of: window, as: "key-card-window-\(Int(width))\(need.id == 77 ? "-login" : "").png")
                        if width == 420, need.id == 75 { seen = read }
                    }
                }
                return seen
            }
        }
        let read = try #require(seen, "the card shows the variable name and the Key field")
        #expect(read[0] < 24, "the name stands on one line: \(read[0]) points high")
        #expect(abs(read[1] - read[2]) <= 1, "the name starts at \(read[1]), the Key field at \(read[2])")
        #expect(screen.stayedHis)
    }

    /// **A key request with no site starts its three values at one place in its card, and the request at hand on Needs
    /// you keeps its rows** (the validator's read of 27 November 2026). The bugs: the column of the titles counts other
    /// rows than the card draws, so "Service address", the widest title, pushes its field past the others (the rows'
    /// conditions stood in two places); or the request at hand on Needs you takes the card's column and its fields,
    /// which stand 260 points wide at each row's end there.
    @Test func aKeyRequestWithNoSiteStartsItsValuesAtOnePlaceAndKeepsItsRowsOnNeedsYou() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> [CGFloat]? in
            try Self.keyStore([Self.keyNeed(76, env: "EXAMPLE_REPORT_READ_KEY", site: nil)]) { store in
                store.destination = .agent("manager")
                let window = ViewHost.window(store, size: NSSize(width: 1500, height: 900))
                defer { ViewHost.close(window) }
                ViewHost.turn(20) { Self.element(in: window, { $0.identifier == "secret-url" }) != nil }
                // in the chat's card: where the variable name, the Key field and the Service address field start
                let card = Self.steady(window) { () -> [CGFloat]? in
                    guard let name = Self.element(in: window, { $0.identifier == "secret-env" }),
                          let key = Self.box(of: "secret-password", in: window),
                          let address = Self.box(of: "secret-url", in: window) else { return nil }
                    return [Self.frame(of: name).minX, key.left, address.left]
                }
                try ViewHost.picture(of: window, as: "key-card-no-site.png")
                // on Needs you, the request at hand: the widths of the two fields' boxes
                store.destination = .needs
                ViewHost.turn(20) { Self.element(in: window, { $0.identifier == "secret-url" }) != nil }
                let step = Self.steady(window) { () -> [CGFloat]? in
                    guard let key = Self.box(of: "secret-password", in: window),
                          let address = Self.box(of: "secret-url", in: window) else { return nil }
                    return [key.right - key.left, address.right - address.left]
                }
                try ViewHost.picture(of: window, as: "key-request-at-hand-no-site.png")
                guard let card, let step else { return nil }
                return card + step
            }
        }
        let read = try #require(seen, "the card and the request at hand show the variable name and the two fields")
        #expect(abs(read[0] - read[1]) <= 1 && abs(read[2] - read[1]) <= 1,
                "in the card, the name starts at \(read[0]), the Key field at \(read[1]), the Service address at \(read[2])")
        #expect(abs(read[3] - 260) <= 1.5 && abs(read[4] - 260) <= 1.5,
                "on Needs you, the Key field is \(read[3]) points wide and the Service address \(read[4]), as before")
        #expect(screen.stayedHis)
    }

    /// **A store of the app on a stand-in hub with these open requests of the manager**, whose central vault answers
    /// with the key that this Mac pinned, so each key form shows its fields; with the app read as an assistive app reads
    /// it (`AXEnhancedUserInterface`).
    @MainActor private static func keyStore<Seen>(_ needs: [[String: Any]], _ body: (FleetStore) throws -> Seen) throws -> Seen {
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
        let database = "view-test-\(UUID().uuidString)"
        let state = try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": database, "time": Int(Date().timeIntervalSince1970),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]],
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": needs, "permissions": [], "messages": [],
            "reports": [],
            "ui_features": [SecretEntryView.feature, "secret_grants", CentralVault.feature, "secret_clarify"]] as [String: Any])
        let hub = try LoopbackHub(state: state)
        defer { hub.stop() }
        hub.give(try JSONSerialization.data(withJSONObject: [
            "db": database, "fleet": Self.fleet, "machines": [], "held": [:],
            "central": ["ok": true, "recipient": Self.recipient, "fleet": Self.fleet, "pins": [:], "grants": [], "pool": []],
        ]), at: "/ui/vault")
        _ = ViewHost.store(try HubState.decode(state))         // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let store = FleetStore()
        CentralVaultPins.pin(Self.recipient, hub: store.hub, fleet: Self.fleet)
        Task { await store.refresh() }
        guard ViewHost.turn(10, until: { store.canWrite }) else {
            throw ViewHost.Missing(description: "the stand-in hub's reading did not come")
        }
        return try body(store)
    }

    /// An open API key request of the manager for this variable, with its steps behind Details, for a site or none.
    private static func keyNeed(_ id: Int, env: String, site: String?) -> [String: Any] {
        var secret: [String: Any] = ["kind": "api_key", "env": env]
        if let site { secret["site"] = site }
        return ["id": id, "title": "Enter the API key \(env)", "why": "So the reports app can read the ticket report.",
                "details": "1. Paste the same value that the report's checks use.\n2. If you no longer have that value, make a "
                    + "new random one, paste it here, and also replace it where the checks read it, so both places hold the same key.",
                "todo": "", "raised": Date().timeIntervalSince1970 - 300, "by": "manager", "answered": NSNull(), "kind": "secret",
                "secret": secret]
    }

    /// An open login request of the manager with no site: its card asks for the address too.
    private static func loginNeed(_ id: Int) -> [String: Any] {
        ["id": id, "title": "Enter a login for the reports app", "why": "The agent reads the ticket report.", "todo": "",
         "raised": Date().timeIntervalSince1970 - 300, "by": "manager", "answered": NSNull(), "kind": "secret",
         "secret": ["kind": "login"]]
    }

    /// What `read` gives once two reads 0.2 s apart agree: a layout that still moves gives nil, after 8 seconds.
    @MainActor private static func steady(_ window: NSWindow, _ read: () -> [CGFloat]?) -> [CGFloat]? {
        for _ in 0..<40 {
            let first = read()
            ViewHost.turn(0.2)
            if let first, first == read() { return first }
        }
        return nil
    }

    /// The left and right edges of the box of the field with this identifier, on the screen (`boxSides`).
    @MainActor private static func box(of identifier: String, in window: NSWindow) -> (left: CGFloat, right: CGFloat)? {
        element(in: window, { $0.identifier == identifier }).flatMap { boxSides(of: frame(of: $0), in: window) }
    }

    /// VoiceOver's press, as AppKit makes it for an `AXPress`.
    @MainActor private static func press(_ element: NSObject) {
        let press = NSSelectorFromString("accessibilityPerformPress")
        typealias Press = @convention(c) (AnyObject, Selector) -> Bool
        _ = unsafeBitCast(element.method(for: press), to: Press.self)(element, press)
    }

    /// **The left and right edges of a field's box as he sees it**, on the screen, read in the window's picture: on the
    /// field's middle 13 points, from 24 points left of its frame to 24 points right of it, the columns that stand out of
    /// the card's ground on 90 % of those lines or more. The box's edge line is straight over 12 of its 28 points; the
    /// letters of a title or of the field's words are 10 points high at most, and stand out on fewer lines. The left edge
    /// is the first such column, and the right edge the first one right of the field's middle, so the edge of the card
    /// that holds the field, 16 points further, never counts.
    @MainActor private static func boxSides(of field: NSRect, in window: NSWindow) -> (left: CGFloat, right: CGFloat)? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let local = view.convert(window.convertFromScreen(field), from: nil)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let middle = (view.isFlipped ? local.midY : view.bounds.height - local.midY) * scale
        let rows = Int(middle - 6.5 * scale)..<Int(middle + 6.5 * scale)
        let first = max(0, Int((local.minX - 24) * scale)), end = min(rep.pixelsWide, Int((local.maxX + 24) * scale))
        guard first < end, rows.lowerBound >= 0, rows.upperBound <= rep.pixelsHigh else { return nil }
        func light(_ x: Int, _ y: Int) -> CGFloat {
            guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return 0 }
            return color.redComponent + color.greenComponent + color.blueComponent
        }
        guard let darkest = (first..<end).map({ light($0, Int(middle)) }).min() else { return nil }
        let lines = (first..<end).filter { x in
            Double(rows.filter { light(x, $0) > darkest + 0.3 }.count) >= 0.9 * Double(rows.count)
        }
        let half = Int(local.midX * scale)
        guard let left = lines.first, let right = lines.first(where: { $0 > half }) else { return nil }
        @MainActor func back(_ x: Int) -> CGFloat {
            window.convertToScreen(view.convert(NSRect(x: CGFloat(x) / scale, y: local.midY, width: 0, height: 0), to: nil)).minX
        }
        // the right edge line ends at the column after its last lit one
        let last = lines.drop { $0 < right }.reduce(right) { $1 == $0 + 1 ? $1 : $0 }
        return (back(left), back(last + 1))
    }

    private static let question = "We no longer use this account, it can be removed"
    private static let fleet = "0123456789abcdef"
    private static let recipient = "age1aahjzcwvvmrhch43mhx4w5pld4uwqvcv5wsyrf6k493ggmm3wqus7rxumd"

    /// A hub's reading with one open login request of the manager for a named site, with his question about it, of a
    /// hub that takes secrets into its central vault.
    @MainActor private static func loginReading(_ database: String) throws -> Data {
        let now = Date().timeIntervalSince1970
        let need: [String: Any] = [
            "id": 72, "title": "Enter a login for platform.example.com",
            "why": "The agent submits the app's new tools.",
            "todo": "", "raised": now - 300, "by": "manager", "answered": NSNull(), "kind": "secret",
            "secret": ["kind": "login", "site": "https://platform.example.com"],
            "talk": [["who": "owner", "text": question, "ts": now - 200]]]
        let state: [String: Any] = [
            "schema_version": 1, "db": database, "time": Int(now),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]],
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [need], "permissions": [], "messages": [],
            "reports": [],
            "ui_features": [SecretEntryView.feature, "secret_grants", CentralVault.feature, NeedTalk.feature,
                            NeedClarify.feature]]
        return try JSONSerialization.data(withJSONObject: state)
    }

    /// The first element of the window's accessibility tree whose label and identifier pass `matches`. SwiftUI makes
    /// its elements once the app says that an assistive app reads it (`AXEnhancedUserInterface`). The elements of a
    /// text's links (SwiftUI's link rotor) are passed over: the label of one throws an exception out of SwiftUI.
    @MainActor private static func element(in window: NSWindow,
                                           _ matches: ((label: String?, identifier: String?)) -> Bool) -> NSObject? {
        func text(_ object: NSObject, _ name: String) -> String? {
            guard object.responds(to: NSSelectorFromString(name)) else { return nil }
            return object.perform(NSSelectorFromString(name))?.takeUnretainedValue() as? String
        }
        var queue: [NSObject] = window.contentView.map { [$0] } ?? []
        while !queue.isEmpty {
            let object = queue.removeFirst()
            if NSStringFromClass(type(of: object)).contains("LinkRotor") { continue }
            if matches((text(object, "accessibilityLabel"), text(object, "accessibilityIdentifier"))) { return object }
            if object.responds(to: NSSelectorFromString("accessibilityChildren")),
               let kids = object.perform(NSSelectorFromString("accessibilityChildren"))?
                   .takeUnretainedValue() as? [Any] {
                queue += kids.compactMap { $0 as? NSObject }
            }
        }
        return nil
    }

    /// **The right edge of a field's box as he sees it**, on the screen: the field's accessibility frame is its box, or
    /// only its line of words, 16 points inside the box that pads it (`FleetFieldBox`); both were read. So this
    /// finds the box's edge line in the window's picture: on the field's middle line, from 24 points left of the
    /// frame's right end to 40 points right of it, the last column as light as the lightest. Nil where no column stands
    /// out: a page with no edge line has no box's edge.
    @MainActor private static func boxEdge(of field: NSRect, in window: NSWindow) -> CGFloat? {
        guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            return nil
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let local = view.convert(window.convertFromScreen(field), from: nil)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        let row = Int((view.isFlipped ? local.midY : view.bounds.height - local.midY) * scale)
        let first = max(0, Int((local.maxX - 24) * scale)), end = min(rep.pixelsWide, Int((local.maxX + 40) * scale))
        guard first < end else { return nil }
        let columns = first..<end
        let light = columns.map { x -> CGFloat in
            guard let color = rep.colorAt(x: x, y: row)?.usingColorSpace(.deviceRGB) else { return 0 }
            return color.redComponent + color.greenComponent + color.blueComponent
        }
        guard let lightest = light.max(), let darkest = light.min(), lightest - darkest > 0.3,
              let last = light.lastIndex(where: { $0 >= lightest - 0.05 }) else { return nil }
        // the column after the edge line's last one, back on the screen
        let edge = CGFloat(columns.lowerBound + last + 1) / scale
        return window.convertToScreen(view.convert(NSRect(x: edge, y: local.midY, width: 0, height: 0), to: nil)).minX
    }

    /// Where an element says that it stands, on the screen.
    @MainActor private static func frame(of element: NSObject) -> NSRect {
        let frame = NSSelectorFromString("accessibilityFrame")
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        return unsafeBitCast(element.method(for: frame), to: Frame.self)(element, frame)
    }
}
