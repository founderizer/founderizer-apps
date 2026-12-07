import AppKit
import FleetCore
import Testing
@testable import Founderizer

/// **An agent's name and role are rows of its Runs on at all times: a value with a pencil, which opens its field in the
/// same place, and nothing moves** (the owner, 25 November 2026: "why is changing name and role of an agent HIDDEN in
/// the agent menu? it should be always available! remove it from the right click context menu only! also check input
/// sizes when chanign the name etc, they move and the experience is very bad!", and the same day: "dont show textboxes
/// directly fro name and role!! show them as a label like other fields, and a pencil next to them to edit..."). The real
/// page in the window of a test, on a stand-in hub. Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct AgentIdentityRowsTests {
    struct Seen: Sendable {
        var canWrite = false, rowRename = true, pageRename = false, rowDeactivate = false, managerRename = true
        /// At rest: the words of the two values, the pencils' labels, and whether a field showed.
        var values: [String?] = [], pencils: [String?] = [], fieldAtRest = true
        var keysBefore: String?, keysAfterPencil: String?, rule = false, escBack = false
        var roleKeys: String?, roleRule = false, roleSaved = false, keysAtName: String?, renaming = false
        /// Done stood in the open field's pencil's place; a rule's line came while he typed (it must not).
        var done = false, lineWhileTyping = false
        /// The frames of the two pencils and the place of the AI provider row's title under them, at each step (nil where
        /// the window does not hold it), and the Name field's frame while it shows.
        var namePencil: [NSRect?] = [], rolePencil: [NSRect?] = [], below: [NSPoint?] = [], nameField: [NSRect?] = []
    }

    private static let now = Int(Date().timeIntervalSince1970)

    private static func reading(db: String, features: [String] = [AgentRename.feature]) throws -> Data {
        let agents: [[String: Any]] = [
            ["name": "manager", "role": "manager", "title": "Fleet Manager", "runtime": "claude", "can": [], "placed": true,
             "active": true],
            ["name": "nova", "role": "worker", "title": "Customer Support", "runtime": "claude", "can": [], "placed": true,
             "active": true]]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": db, "time": now, "agents": agents, "tasks": [], "holds": [], "outcomes": [],
            "notes": [], "needs": [], "permissions": [], "messages": [], "reports": [],
            "ui_features": features] as [String: Any])
    }

    /// A store that reads `hub`, after its first answer: it can write, so every item of a menu that can act is in it.
    @MainActor private static func store(on hub: LoopbackHub, _ state: Data) throws -> FleetStore {
        _ = ViewHost.store(try HubState.decode(state))         // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        let store = FleetStore()
        Task { await store.refresh() }
        ViewHost.turn(10) { store.canWrite }
        return store
    }

    /// The bug that this catches: Rename… is back on the right-click of an agent's row; it left the "…" of the agent's
    /// Runs on too, where it opens the Name field; the manager, which keeps its name, has it on either. The store can
    /// write, so a Rename… on the row is not left out only because nothing can act.
    @Test func theRightClickOfAnAgentsRowHasNoRenameAndItsRunsOnKeepsIt() async throws {
        let (seen, _) = try await ViewHost.onMainLoop { () -> Seen in
            var seen = Seen()
            let state = try Self.reading(db: "identity-\(UUID().uuidString)")
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            let store = try Self.store(on: hub, state)
            @MainActor func renames(_ items: [AgentMenu.Item]) -> Bool { items.contains { $0.action == .rename } }
            seen.canWrite = store.canWrite
            seen.rowRename = renames(AgentMenu.items("nova", store: store))
            seen.rowDeactivate = AgentMenu.items("nova", store: store).contains { $0.action == .deactivate }
            seen.pageRename = renames(AgentMenu.pageItems("nova", store: store))
            seen.managerRename = renames(AgentMenu.items("manager", store: store))
                || renames(AgentMenu.pageItems("manager", store: store))
            return seen
        }
        #expect(seen.canWrite, "the stand-in hub answered")
        #expect(!seen.rowRename, "the right-click of the agent's row has no Rename…")
        #expect(seen.rowDeactivate, "the right-click keeps the agent's other items")
        #expect(seen.pageRename, "the \"…\" of its Runs on keeps Rename…")
        #expect(!seen.managerRename, "the manager keeps its name")
    }

    /// The bug that this catches: the Name and Role rows show text boxes at rest, or no pencil; a pencil opens no field,
    /// or a field without the keys (or the Name field had them before); Esc leaves the field open; Rename… of the "…"
    /// leaves the keys where they were; the role does not save when its field lets go; a pencil, the Name field or the
    /// rows under them move when the field opens, when a capital letter brings the name rule's line, when the role's
    /// rule or its refusal comes, or while the agent's server renames it.
    @Test func theRowsShowValuesWithPencilsAndNothingMoves() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 200) { () -> Seen in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            var seen = Seen()
            let db = "identity-\(UUID().uuidString)"
            let state = try Self.reading(db: db)
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            let store = try Self.store(on: hub, state)
            store.destination = .agentDetail("nova", .settings)
            let window = ViewHost.window(store, size: NSSize(width: 1440, height: 900))
            defer { ViewHost.close(window) }
            ViewHost.turn(20) { Self.element("settings-role-value", in: window) != nil }
            seen.values = ["settings-name-value", "settings-role-value"].map { Self.words(of: Self.element($0, in: window)) }
            seen.pencils = ["settings-name-edit", "settings-role-edit"].map {
                Self.text("accessibilityLabel", of: Self.element($0, in: window))
            }
            seen.fieldAtRest = Self.field(in: window) != nil
            @MainActor func look() throws {
                // the pencil, or Done in its place while its field is open
                seen.namePencil.append(Self.frame(of: Self.element("settings-name-edit", in: window)
                                                     ?? Self.element("settings-name-done", in: window), in: window))
                seen.rolePencil.append(Self.frame(of: Self.element("settings-role-edit", in: window)
                                                     ?? Self.element("settings-role-done", in: window), in: window))
                // the title's second word: Vision found "AI provider" in none of the window's pictures
                seen.below.append(try ViewHost.middle(of: "provider", in: window, seconds: 5))
            }
            try look()

            // the Name row's pencil: its field, with the keys, where the value was. The window's draw and the picture's
            // read above can take longer than the 12 seconds in which a control may write (`FleetStore.writesWithin`),
            // so the pencil waits greyed for the page's next reading first, as the Role pencil does below
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            seen.keysBefore = ViewHost.fieldWords(in: window)
            Self.press("settings-name-edit", in: window)
            ViewHost.turn(5) { ViewHost.fieldWords(in: window) == "nova" }
            seen.keysAfterPencil = ViewHost.fieldWords(in: window)
            seen.nameField.append(Self.field(in: window).map { $0.convert($0.bounds, to: nil) })
            try look()

            seen.done = Self.element("settings-name-done", in: window) != nil && Self.element("settings-name-edit", in: window) == nil
            Self.type("Nova", in: window)
            // while he types, no line comes: the field's edge alone says that the rule refuses it
            seen.lineWhileTyping = try ViewHost.middle(of: "a letter first", in: window) != nil
            seen.nameField.append(Self.field(in: window).map { $0.convert($0.bounds, to: nil) })
            try look()
            Self.submit(in: window)                                     // Return: the rule's line, as its answer
            seen.rule = try ViewHost.middle(of: "a letter first", in: window) != nil

            Self.escape(in: window)
            ViewHost.turn(5) { Self.field(in: window) == nil && Self.element("settings-name-value", in: window) != nil }
            seen.escBack = Self.field(in: window) == nil && Self.words(of: Self.element("settings-name-value", in: window)) == "Nova"
            try look()

            // the Role row's pencil, a role longer than its rule, then one that the rule takes, which saves when the
            // field lets go: the stand-in hub has no team.json to give, so the save stops with its words
            // The stand-in hub answers only when the page asks, and the pictures' reads above take longer than the 12
            // seconds in which a control may write (`FleetStore.writesWithin`), so the pencils wait greyed: the page's
            // next reading, as the app's own reading of the hub brings it
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            Self.press("settings-role-edit", in: window)
            ViewHost.turn(5) { ViewHost.fieldWords(in: window) == "Customer Support" }
            seen.roleKeys = ViewHost.fieldWords(in: window)
            Self.type(String(repeating: "Support ", count: 8), in: window)
            seen.lineWhileTyping = try seen.lineWhileTyping || ViewHost.middle(of: "up to 60 characters", in: window) != nil
            try look()
            Self.submit(in: window)
            seen.roleRule = try ViewHost.middle(of: "up to 60 characters", in: window) != nil
            Self.type("Support Lead", in: window)
            window.makeFirstResponder(nil)
            seen.roleSaved = try ViewHost.middle(of: "Look at the role", in: window) != nil

            // Rename… of the page's "…" (the page does what its "…" asks through the same act)
            store.agentAction = AgentActionRequest(agent: "nova", action: .rename)
            ViewHost.turn(5) { ViewHost.fieldWords(in: window) == "nova" }
            seen.keysAtName = ViewHost.fieldWords(in: window)

            // the agent's server renames it now
            guard var list = try JSONSerialization.jsonObject(with: Data(Self.renameJob.utf8)) as? [String: Any] else {
                throw ViewHost.Missing(description: "the servers' reading")
            }
            list["db"] = db
            store.keep(try JSONDecoder().decode(ServerList.self, from: JSONSerialization.data(withJSONObject: list)),
                       as: "servers.list")
            seen.renaming = try ViewHost.middle(of: "Renaming", in: window) != nil      // Vision may read "…" as dots
            return seen
        }
        #expect(screen.stayedHis)
        #expect(seen.values == ["Nova", "Customer Support"] && !seen.fieldAtRest, "values, not text boxes, at rest, the name as the page head writes it")
        #expect(seen.done, "the open field's pencil is Done")
        #expect(!seen.lineWhileTyping, "no line comes while he types")
        #expect(seen.pencils == [String(l10n: "Edit name"), String(l10n: "Edit role")], "a pencil beside each value")
        #expect(seen.keysBefore != "nova" && seen.keysAfterPencil == "nova", "the pencil opens the field with the keys")
        #expect(seen.escBack, "Esc gives the value back")
        #expect(seen.roleKeys == "Customer Support", "the role's pencil opens its field with the keys")
        #expect(seen.keysAtName == "nova", "Rename… of the \"…\" opens the Name field with the keys")
        #expect(seen.rule && seen.roleRule && seen.renaming, "each step showed what it brings")
        #expect(seen.roleSaved, "the role saves when its field lets go")
        for (pencil, frames) in [("name", seen.namePencil), ("role", seen.rolePencil)] {
            #expect(frames.count == 5 && frames[0] != nil && Set(frames.map { $0.map(NSStringFromRect) }).count == 1,
                    "the \(pencil) pencil kept its place: \(frames)")
        }
        #expect(seen.nameField.count == 2 && seen.nameField[0] != nil && seen.nameField[0] == seen.nameField[1],
                "the Name field kept its place and its size: \(seen.nameField)")
        let first = seen.below.first ?? nil
        #expect(first != nil && seen.below.count == 5 && seen.below.allSatisfy { point in
            point.map { abs($0.y - first!.y) < 1.5 } ?? false
        }, "the rows under them stayed: \(seen.below)")
    }

    /// The bugs that this catches: a rename that the hub answers after he went to another page takes him from there to the
    /// agent's page; the agent's own page keeps its old name after the rename, or its move is a step of Back that leads
    /// to a page of the old name; Done of the name, pressed while the role's field is open, renames the agent and loses
    /// the role that he typed. The hub answers each rename only when the test lets it go, and it refuses the role.
    @Test func aRenameMovesThePageOnlyWhileItStillShowsTheAgent() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> (stayed: Bool, followed: Bool, noStep: Bool, renames: Int, role: Bool) in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            let db = "identity-\(UUID().uuidString)"
            let state = try Self.reading(db: db, features: [AgentRename.feature, "agent_setup"])     // it takes a role too
            let hub = try LoopbackHub(state: state)
            defer { hub.stop() }
            let sum = String(repeating: "a", count: 64), revision = String(repeating: "b", count: 40)
            let team = try JSONSerialization.data(withJSONObject: [
                "db": db, "revision": revision, "sha256": sum, "open_tasks": [:] as [String: Int],
                "lines": [["agent": "manager", "role": "manager", "reports_to": NSNull(), "machine": "hub",
                           "runtime": "claude"]]] as [String: Any])
            hub.give(team, at: "/ui/team")
            let rename = "/ui/team/agents/nova/rename"
            hub.answer("POST", rename) { request in
                let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
                let receipt: [String: Any] = ["ok": true, "request_id": body["request_id"] ?? "", "agent": body["name"] ?? "",
                                              "was": "nova", "server": "box", "job": 7, "revision": revision, "sha256": sum]
                return (status: 200, body: (try? JSONSerialization.data(withJSONObject: receipt)) ?? Data())
            }
            hub.hold("POST", rename)
            let store = try Self.store(on: hub, state)
            var stayed = false, followed = false, noStep = false
            func count(_ path: String) -> Int { hub.requests.filter { $0.path == path }.count }
            @MainActor func editName(in window: NSWindow) {
                Task { await store.refresh() }                          // the pencils wait while the hub takes no write
                ViewHost.turn(10) { store.canWrite }
                Self.press("settings-name-edit", in: window)
                ViewHost.turn(5) { ViewHost.fieldWords(in: window) == "nova" }
                Self.type("juno", in: window)
            }
            for leaves in [true, false] {
                store.destination = .agentDetail("nova", .settings)
                let window = ViewHost.window(store, size: NSSize(width: 1440, height: 900))
                defer { ViewHost.close(window) }
                editName(in: window)
                Self.submit(in: window)
                guard ViewHost.turn(10, until: { count(rename) == (leaves ? 1 : 2) }) else {
                    throw ViewHost.Missing(description: "the rename did not go to the hub")
                }
                if leaves { store.destination = .agents }
                let reads = count("/ui/state"), back = store.history.back.count
                hub.letOneGo("POST", rename)
                // the page reads the fleet after the hub's answer, and then it moves or stays
                ViewHost.turn(10) { count("/ui/state") > reads }
                ViewHost.turn(leaves ? 2 : 10) { store.destination.agentName == "juno" }
                if leaves { stayed = store.destination == .agents }
                else {
                    followed = store.destination == .agentDetail("juno", .settings)
                    // no step of its own: Back holds its pages under the new name, and none more
                    noStep = store.history.back.count == back && !store.history.back.contains(.agentDetail("nova", .settings))
                }
            }
            store.destination = .agentDetail("nova", .settings)
            let window = ViewHost.window(store, size: NSSize(width: 1440, height: 900))
            defer { ViewHost.close(window) }
            editName(in: window)
            Self.press("settings-role-edit", in: window)
            ViewHost.turn(5) { ViewHost.fieldWords(in: window) == "Customer Support" }
            Self.type("Support Lead", in: window)
            Self.press("settings-name-done", in: window)
            let role = ViewHost.turn(10) { hub.requests.contains { $0.method == "POST" && $0.body.contains("Support Lead") } }
            ViewHost.turn(1)
            return (stayed, followed, noStep, count(rename), role)
        }
        #expect(screen.stayedHis)
        #expect(seen.role && seen.renames == 2, "the role that he typed goes first, and the rename waits for a role that saved")
        #expect(seen.stayed, "he stays on the page where he went")
        #expect(seen.followed, "the agent's own page goes to its new name")
        #expect(seen.noStep, "the new name is no step of Back, and Back keeps no page of the old name")
    }

    /// The servers' reading in which the agent's server renames it now.
    private static let renameJob = #"""
    {"db": "", "time": 1030.0, "desired_revision": null, "servers": [{"name": "box", "kind": "linux",
     "address": "100.70.1.21", "user": "fleet", "hub": false, "joined": true, "agents": ["nova"], "reading": null,
     "available": false, "why": ["has_agent"], "job": {"id": 7, "kind": "rename", "agent": "nova", "runtime": "claude",
     "state": "running", "step": "service", "detail": null, "prompt": null, "created": 900.0, "updated": 990.0}}]}
    """#

    /// The element of this identifier in the window, as an assistive app walks it, or nil.
    @MainActor private static func element(_ identifier: String, in window: NSWindow) -> NSObject? {
        var queue: [NSObject] = [window.contentView].compactMap { $0 }
        while !queue.isEmpty {
            let object = queue.removeFirst()
            if text("accessibilityIdentifier", of: object) == identifier { return object }
            let children = NSSelectorFromString("accessibilityChildren")
            if object.responds(to: children), let kids = object.perform(children)?.takeUnretainedValue() as? [Any] {
                queue += kids.compactMap { $0 as? NSObject }
            }
        }
        return nil
    }

    /// An element's text attribute (`accessibilityIdentifier`, `accessibilityLabel`, `accessibilityValue`), or nil.
    @MainActor private static func text(_ name: String, of object: NSObject?) -> String? {
        let selector = NSSelectorFromString(name)
        guard let object, object.responds(to: selector) else { return nil }
        return object.perform(selector)?.takeUnretainedValue() as? String
    }

    /// The words that an element of text shows.
    @MainActor private static func words(of object: NSObject?) -> String? {
        let value = text("accessibilityValue", of: object), label = text("accessibilityLabel", of: object)
        return value?.isEmpty == false ? value : label
    }

    /// Where an element stands in the window, or nil for none.
    @MainActor private static func frame(of object: NSObject?, in window: NSWindow) -> NSRect? {
        guard let object else { return nil }
        let selector = NSSelectorFromString("accessibilityFrame")
        guard object.responds(to: selector) else { return nil }
        typealias Frame = @convention(c) (AnyObject, Selector) -> NSRect
        window.contentView?.layoutSubtreeIfNeeded()
        return window.convertFromScreen(unsafeBitCast(object.method(for: selector), to: Frame.self)(object, selector))
    }

    /// A click in the middle of the element of this identifier, as the pointer gives it.
    @MainActor private static func press(_ identifier: String, in window: NSWindow) {
        ViewHost.turn(10) { element(identifier, in: window) != nil }
        guard let place = frame(of: element(identifier, in: window), in: window) else { return }
        ViewHost.atOnce(ViewHost.click(NSPoint(x: place.midX, y: place.midY), in: window))
        ViewHost.turn(0.5)
    }

    /// The window's one-line field that takes words, or nil.
    @MainActor private static func field(in window: NSWindow) -> NSTextField? {
        var queue: [NSView] = [window.contentView].compactMap { $0 }
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if let field = view as? NSTextField, field.isEditable, !field.isHidden { return field }
            queue += view.subviews
        }
        return nil
    }

    /// His words in place of all of the field that has the keys, as an input method gives them.
    @MainActor private static func type(_ words: String, in window: NSWindow) {
        guard let editor = window.firstResponder as? NSTextView else { return }
        editor.selectAll(nil)
        editor.insertText(words, replacementRange: NSRange(location: NSNotFound, length: 0))
        ViewHost.turn(0.6)
    }

    /// Return, down and up, as the keyboard sends it.
    @MainActor private static func submit(in window: NSWindow) {
        ViewHost.atOnce([NSEvent.EventType.keyDown, .keyUp].compactMap { type in
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: "\r",
                             charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
        })
        ViewHost.turn(0.6)
    }

    /// Esc, down and up, as the keyboard sends it.
    @MainActor private static func escape(in window: NSWindow) {
        ViewHost.atOnce([NSEvent.EventType.keyDown, .keyUp].compactMap { type in
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                             windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                             charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
        })
        ViewHost.turn(0.6)
    }
}
