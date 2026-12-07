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
