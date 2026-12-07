import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **Shift+Return makes a new line in the chat's box and in the correction of a message, and Return sends** (the
/// owner, 3 December 2026: "textarea on agent chats should support SHIFT + ENTER for new lines (up to a max resize the
/// textarea)"). The box grows with the new line (`composerField`, ten lines, then it scrolls). The real views and store,
/// on a stand-in hub (`LoopbackHub`), which keeps what the app sends. Example names only.
@Suite(.serialized, .timeLimit(.minutes(10))) struct ComposerNewLineTests {
    private static let message = "bbbbbbbb-0000-4000-8000-000000000011"

    /// A reading with the manager, and one message of this Mac's to it, which he can correct.
    private static func reading() throws -> Data {
        let now = Int(Date().timeIntervalSince1970)
        let agents: [[String: Any]] = [
            ["name": "manager", "role": "manager", "title": "Fleet Manager", "runtime": "claude", "can": [], "placed": true]]
        let sent: [String: Any] = [
            "request_id": message, "recipient": "manager", "kind": "message", "text": "Plan the week.",
            "event_id": 1, "created": now - 60, "client": "founderizer-swift/1/example-installation"]
        return try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "composer-newline-\(UUID().uuidString)", "time": now, "agents": agents,
            "tasks": [], "messages": [sent], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [],
            "reports": [], "ui_features": ["direct_chat", "corrections"]] as [String: Any])
    }

    /// A store of the app that reads `hub`, after the hub's first answer: it can write, and it is this Mac's
    /// installation, which sent the message.
    @MainActor private static func store(on hub: LoopbackHub, _ reading: Data) throws -> FleetStore {
        _ = ViewHost.store(try HubState.decode(reading))         // the test's own defaults and folder
        AppDefaults.store.set(hub.address, forKey: "hubAddress")
        AppDefaults.store.set("example-installation", forKey: "installationID")
        let store = FleetStore()
        Task { await store.refresh() }
        guard ViewHost.turn(10, until: { store.canWrite && store.state?.messages.count == 1 }) else {
            throw ViewHost.Missing(description: "the stand-in hub's reading did not reach the store")
        }
        store.destination = .agent("manager")
        return store
    }

    /// One key as the keyboard sends it: its code, its characters (`plain`: with no modifier key) and the modifier keys
    /// held; its down, the repeats of a key that he holds (`isARepeat`), and its up.
    @MainActor private static func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [],
                                       repeats: Int = 0, plain: String? = nil, in window: NSWindow) -> [NSEvent] {
        func event(_ type: NSEvent.EventType, again: Bool) -> NSEvent? {
            NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                             context: nil, characters: characters, charactersIgnoringModifiers: plain ?? characters,
                             isARepeat: again, keyCode: code)
        }
        return ([event(.keyDown, again: false)] + (0..<repeats).map { _ in event(.keyDown, again: true) }
                + [event(.keyUp, again: false)]).compactMap { $0 }
    }

    /// An accent in the making at the end of the words of `field`, as a keyboard layout's dead key leaves it: Option+E,
    /// as the keyboard sends it, where the Mac's layout makes it a dead key (ABC, U.S.); else the field editor's own
    /// marked text, as such a key leaves it there (a key that the layout wrote is taken out first). What made it.
    @MainActor private static func accent(in field: NSTextView, window: NSWindow) -> String {
        let before = (field.string as NSString).length
        ViewHost.atOnce(key(14, "", .option, plain: "e", in: window))
        ViewHost.turn(0.5)
        if field.hasMarkedText() { return "Option+E" }
        let gave = field.string
        let written = (gave as NSString).length - before
        if written > 0 { field.insertText("", replacementRange: NSRange(location: before, length: written)) }
        field.setMarkedText("\u{B4}", selectedRange: NSRange(location: 1, length: 0),
                            replacementRange: NSRange(location: NSNotFound, length: 0))
        return "marked text (Option+E gave \(gave.debugDescription))"
    }

    /// The events of a key, or of a click, as a person makes them: each after a turn of the app, which draws and takes
    /// the last one before the next comes (a held key repeats every 30 to 80 ms or so after its first press).
    @MainActor private static func press(_ events: [NSEvent]) {
        for event in events {
            ViewHost.atOnce([event])
            ViewHost.turn(0.08)
        }
    }

    /// The hub takes each message with its receipt, as a hub does: the chat's lane is then free for the next one (with
    /// no receipt, the message waits in it, and the chat takes no other).
    private static func takeMessages(on hub: LoopbackHub, from client: String) {
        hub.answer("POST", "/ui/messages") { [unowned hub] request in
            let sent = ((try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any]) ?? [:]
            let receipt: [String: Any] = [
                "ok": true, "request_id": sent["request_id"] ?? "", "event_id": 1 + Self.sent(hub).count,
                "created": Date().timeIntervalSince1970, "read_at": NSNull(), "replayed": false, "client": client,
                "recipient": sent["recipient"] ?? NSNull(), "replaces_request_id": NSNull(), "attachments": [Int]()]
            return (200, (try? JSONSerialization.data(withJSONObject: receipt)) ?? Data())
        }
    }

    /// The messages that the app sent to the hub.
    private static func sent(_ hub: LoopbackHub) -> [[String: Any]] {
        hub.requests.filter { $0.method == "POST" && $0.path == "/ui/messages" }.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.body.utf8))) as? [String: Any]
        }
    }

    /// The height of the field that has the keys: the text field whose field editor has them.
    @MainActor private static func fieldHeight(in window: NSWindow) -> CGFloat? {
        guard let editor = window.firstResponder as? NSTextView else { return nil }
        return (editor.delegate as? NSView)?.frame.height ?? editor.frame.height
    }

    struct Seen: Sendable {
        var words: String?, draft: String?, sentOnShift = true, oneLine: CGFloat?, twoLines: CGFloat?
        var sentText: String?, sends = 0, afterSend: String?
        var accentFrom: String?, afterAccent: String?, accentDraft: String?, sentOnAccent = true, accentSent: String?
        var accentAgainFrom: String?
    }

    /// He types "a", holds Shift+Return for one repeat, and types "b" in the chat's box: the box holds "a", two new lines
    /// and "b", has grown, and nothing went; Return, held for two repeats, then sends those words once, with no new line
    /// after them. After a keyboard layout's dead key (Option+E: an accent in the making), Shift+Return makes the new
    /// line and Return sends: the accent stays as he typed it. The bugs that this catches: Shift+Return sends the
    /// half-written message, or ends the field's editing and selects all his words (the field editor reads it as a plain
    /// Return: so it was until 3 December 2026), so "b" takes the place of "a"; a held Shift+Return whose repeats do the
    /// same (the readers of round 1, MUST 1); a held Return that sends twice; Return adds a new line to what it sends;
    /// a Return after a dead key that goes to the field editor, which no input method takes there, so it ends the
    /// editing and selects his words (MUST 2: what the first run of this test found); and a Return or Shift+Return
    /// after a dead key that drops the accent, where the test makes the accent as the field editor's own marked text,
    /// which no source holds (for example, a discard with no unmark leaves it marked, and the new line replaces it).
    @Test func shiftReturnMakesANewLineInTheChatBoxAndReturnSends() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Seen in
            var seen = Seen()
            let reading = try Self.reading()
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            let store = try Self.store(on: hub, reading)
            Self.takeMessages(on: hub, from: store.installation)
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            @MainActor func words() -> String? { ViewHost.fieldWords(in: window) }
            @MainActor func chatWrites() -> Bool { store.canWrite(in: store.chatScope(for: store.chatAgent)) }
            // a key typed while no field has the keys goes to the box (`AgentKeys`), else the box has them already
            ViewHost.turn(2)
            ViewHost.atOnce(Self.key(0, "a", in: window))
            guard ViewHost.turn(5, until: { words() == "a" && store.composerText(for: "manager") == "a" }) else {
                throw ViewHost.Missing(description: "the chat's box did not take the keys: \(String(describing: words()))")
            }
            seen.oneLine = Self.fieldHeight(in: window)
            // the store can write, so a Shift+Return that went to the send would send
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            Self.press(Self.key(36, "\r", .shift, repeats: 1, in: window))
            ViewHost.turn(0.5)
            ViewHost.atOnce(Self.key(11, "b", in: window))
            ViewHost.turn(5) { words() == "a\n\nb" }
            seen.words = words()
            seen.draft = store.composerText(for: "manager")
            seen.sentOnShift = !Self.sent(hub).isEmpty
            ViewHost.turn(2) { (Self.fieldHeight(in: window) ?? 0) > (seen.oneLine ?? .infinity) }
            seen.twoLines = Self.fieldHeight(in: window)
            // plain Return, held, sends his lines as they stand, once
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            Self.press(Self.key(36, "\r", repeats: 2, in: window))
            ViewHost.turn(10) { !Self.sent(hub).isEmpty }
            ViewHost.turn(3) { Self.sent(hub).count > 1 }
            seen.sends = Self.sent(hub).count
            seen.sentText = Self.sent(hub).first?["text"] as? String
            seen.afterSend = words()
            // (words that a Return did not send leave the box, so the steps below still run: the expectations above
            // tell what that Return did)
            if let left = words(), !left.isEmpty, let field = window.firstResponder as? NSTextView {
                field.selectAll(nil)
                field.insertText("", replacementRange: field.selectedRange())
                ViewHost.turn(2) { words() == "" }
            }
            // a new word, then a dead key's accent after it, on a store that can write
            ViewHost.atOnce(Self.key(8, "c", in: window))
            guard ViewHost.turn(5, until: { words() == "c" && store.composerText(for: "manager") == "c" }) else {
                throw ViewHost.Missing(description: "the box did not take \"c\": \(String(describing: words()))")
            }
            Task { await store.refresh() }
            guard ViewHost.turn(10, until: { chatWrites() }) else {
                throw ViewHost.Missing(description: "the chat cannot write: a Return would send nothing")
            }
            guard let field = window.firstResponder as? NSTextView else {
                throw ViewHost.Missing(description: "no field has the keys")
            }
            seen.accentFrom = Self.accent(in: field, window: window)
            guard ComposerReturn.making(in: field) == .deadKey else {
                let source = field.inputContext?.selectedKeyboardInputSource ?? "none"
                throw ViewHost.Missing(description: "no dead key's accent in the making (\(seen.accentFrom ?? "")): the Mac's "
                                       + "input source \(source) is not a keyboard layout, or the box has no marked text")
            }
            ViewHost.atOnce(Self.key(36, "\r", .shift, in: window))
            ViewHost.turn(0.5)
            ViewHost.atOnce(Self.key(2, "d", in: window))
            ViewHost.turn(5) { words()?.hasSuffix("\nd") == true }
            seen.afterAccent = words()
            seen.accentDraft = store.composerText(for: "manager")
            seen.sentOnAccent = Self.sent(hub).count > 1
            seen.accentAgainFrom = Self.accent(in: field, window: window)
            Task { await store.refresh() }
            ViewHost.turn(10, until: { chatWrites() })
            ViewHost.atOnce(Self.key(36, "\r", in: window))
            ViewHost.turn(10) { Self.sent(hub).count > 1 }
            seen.accentSent = Self.sent(hub).dropFirst().first?["text"] as? String
            return seen
        }
        #expect(seen.words == "a\n\nb" && seen.draft == "a\n\nb",
                "Shift+Return, held, makes a new line at each press: \(String(describing: seen.words)) \(String(describing: seen.draft))")
        #expect(!seen.sentOnShift, "Shift+Return sends nothing")
        #expect((seen.twoLines ?? 0) > (seen.oneLine ?? .infinity),
                "the box grows: \(String(describing: seen.oneLine)) to \(String(describing: seen.twoLines))")
        #expect(seen.sentText == "a\n\nb" && seen.sends == 1,
                "Return, held, sends his words as they stand, once: \(String(describing: seen.sentText)), \(seen.sends) sends")
        #expect(seen.afterSend?.hasSuffix("\n") != true, "Return makes no new line: \(String(describing: seen.afterSend))")
        // The field editor's own marked text (no source has it) stays as he typed it, once. A real dead key's accent
        // stays once, or goes, as the Mac's layout ends its dead key. His words stay, with one line.
        let accent = "\u{B4}"
        let standIn: Bool = seen.accentFrom?.hasPrefix("marked text") == true
        let standInAgain: Bool = standIn && seen.accentAgainFrom?.hasPrefix("marked text") == true
        let accents: Int = seen.afterAccent?.filter { String($0) == accent }.count ?? 3
        let sentAccents: Int = seen.accentSent?.filter { String($0) == accent }.count ?? 3
        let wordsStay: Bool = seen.afterAccent?.replacingOccurrences(of: accent, with: "") == "c\nd"
        #expect(wordsStay && (standIn ? accents == 1 : accents <= 1) && seen.accentDraft == seen.afterAccent,
                "after a dead key (\(seen.accentFrom ?? "")), Shift+Return makes a new line in his words: \(String(describing: seen.afterAccent)) \(String(describing: seen.accentDraft))")
        #expect(!seen.sentOnAccent, "and sends nothing")
        let sentStay: Bool = seen.accentSent?.replacingOccurrences(of: accent, with: "") == "c\nd"
        #expect(sentStay && (standInAgain ? sentAccents == 2 : sentAccents <= 2),
                "after a dead key (\(seen.accentAgainFrom ?? "")), Return sends his words, each accent once: \(String(describing: seen.accentSent))")
        #expect(screen.stayedHis)
    }

    /// **A Japanese or Chinese input method's Return is the method's; after a keyboard layout's dead key, or with a Korean
    /// or Vietnamese syllable, it is the box's** (the readers of round 1, MUST 2, and of round 3, MUST 2): a Japanese or
    /// Pinyin word in the making takes its Return, with Shift or not, to confirm the word, so the box neither sends nor
    /// writes a line (the chat's test has no input method, so it shows the dead key's side); the Korean method commits its
    /// syllable and lets the Return go on, so the box takes it; and a held plain Return does nothing after its first
    /// press. The rule is tested on source descriptions that the test gives, and on the system's descriptions, which it
    /// only reads: **no test selects an input source**, because a ship run's Mac step can run on the owner's Mac, and a
    /// change of source changes his keyboard. The bugs that this catches: the box that takes a Japanese word's Return, so
    /// the word is cut and his half-written message goes, or a line comes in the middle of the word; a rule that takes an
    /// input method for a keyboard layout, or the reverse (the dead key's Return then ends the editing and selects his
    /// words); a Korean syllable's Return left to the field editor, which ends the editing, selects all his words and
    /// sends nothing (round 3: new in the seven boxes that sent at once before the piece); and a held Return that sends
    /// at each repeat.
    @Test @MainActor func anInputMethodsReturnIsTheMethodsAndADeadKeysIsTheBoxs() {
        typealias Source = ComposerReturn.Source
        #expect(ComposerReturn.making(of: Source(layout: true, languages: ["en"])) == .deadKey,
                "a keyboard layout's dead key: the box's")
        for languages in [["ko"], ["vi"]] {
            #expect(ComposerReturn.making(of: Source(layout: false, languages: languages)) == .deadKey,
                    "the syllable of an input method of \(languages): the box's")
        }
        for languages in [["ja"], ["zh-Hans"]] {
            #expect(ComposerReturn.making(of: Source(layout: false, languages: languages)) == .inputMethod,
                    "the word of an input method of \(languages): the method's")
        }
        #expect(ComposerReturn.making(of: nil) == .inputMethod, "a source that the system does not name: the method's")
        // the system's own descriptions, only read
        let abc = ComposerReturn.source("com.apple.keylayout.ABC")
        #expect(abc?.layout == true, "ABC is a keyboard layout: \(String(describing: abc))")
        let korean = ComposerReturn.source("com.apple.inputmethod.Korean.2SetKorean")
        #expect(korean?.languages.contains("ko") == true && ComposerReturn.making(of: korean) == .deadKey,
                "Korean 2-Set, an input method of Korean: the box's: \(String(describing: korean))")
        let pinyin = ComposerReturn.source("com.apple.inputmethod.SCIM.ITABC")
        #expect(pinyin?.layout == false && ComposerReturn.making(of: pinyin) == .inputMethod,
                "Pinyin, an input method of Chinese: the method's: \(String(describing: pinyin))")
        for shift in [false, true] {
            let result = ComposerReturn.keeps(shift: shift, held: false, making: .inputMethod, editor: nil)
            #expect(Self.ignored(result), "an input method's Return, Shift \(shift): the method's")
        }
        #expect(Self.handled(ComposerReturn.keeps(shift: false, held: true, making: .nothing, editor: nil)),
                "a held Return's repeat does nothing")
        #expect(ComposerReturn.keeps(shift: false, held: false, making: .nothing, editor: nil) == nil, "a Return sends")
    }

    private static func ignored(_ result: KeyPress.Result?) -> Bool {
        if case .ignored? = result { return true }
        return false
    }

    private static func handled(_ result: KeyPress.Result?) -> Bool {
        if case .handled? = result { return true }
        return false
    }

    /// **The text in the making ends once, whatever its source does at the end** (both readers of b29d94cddf,
    /// SHOULD 1): a Korean syllable in the making ("녕" after "안"), alone and with the same syllable after it, and
    /// Shift+Return: the box has the syllable once, as ordinary text, and then the new line, for each answer of a
    /// source to the box's `discardMarkedText()`: it forgets its word (the marked text stays); it writes its word into
    /// the box (Input Method Kit's answer at the end of a composition is a call of the box's `insertText`); or it
    /// clears the box's marked text; and a source that writes another form of the word (the reader 2 of e471fc9703,
    /// COULD 2): "녕" in the making and the conjoining jamo written (3 UTF-16 units for 1), and the reverse. No real
    /// source's answer is measured: the test's own source (`StandInSource`) gives each one, and the real
    /// `ComposerReturn.keeps` takes the Shift+Return. The text is compared by its UTF-16 units, as Swift's `==` takes
    /// the two forms as the same. The bugs that this catches: a box that unmarks first, so a source that writes its
    /// word writes it a second time at the caret ("안녕녕": the order of b29d94cddf); a box that discards first and
    /// writes nothing back, so a source that clears loses the syllable ("안": the order of 72d22d4759); a box that looks
    /// for the word at its range to find a clear, which the same syllable after the range fools; and a box that takes
    /// any change of the length (or a shorter text) for a clear, so it writes its kept word back after a source that
    /// wrote another form: the syllable twice.
    @Test @MainActor func theTextInTheMakingEndsOnceWhateverItsSourceDoes() {
        let jamo = "\u{1102}\u{1167}\u{11BC}"  // "녕" in conjoining jamo
        // the source's answer, the word in the making, and the form that the box must have after the end
        var cases = StandInSource.Answer.allCases.filter { $0 != .writesAnotherForm }.map { ($0, "녕", "녕") }
        cases += [(.writesAnotherForm, "녕", jamo), (.writesAnotherForm, jamo, "녕")]
        var discards: [String] = []
        for (answer, making, kept) in cases {
            for after in ["", "녕"] {
                let editor = StandInEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
                let source = StandInSource(client: editor)
                (source.answer, source.form, editor.source) = (answer, kept, source)
                editor.string = "안" + after
                editor.setSelectedRange(NSRange(location: 1, length: 0))
                editor.setMarkedText(making, selectedRange: NSRange(location: making.utf16.count, length: 0),
                                     replacementRange: NSRange(location: NSNotFound, length: 0))
                guard editor.hasMarkedText(), editor.string.utf16.elementsEqual(("안" + making + after).utf16) else {
                    Issue.record("the made box has no syllable in the making: \(editor.string.debugDescription)")
                    continue
                }
                source.composition = making
                let result = ComposerReturn.keeps(shift: true, held: false, making: .deadKey, editor: editor)
                let words = editor.string, marked = editor.hasMarkedText()
                let units = words.utf16.map { String($0, radix: 16) }.joined(separator: " ")
                discards.append("\(answer) \(making.utf16.count) \(after.debugDescription): \(source.discards)")
                #expect(words.utf16.elementsEqual(("안" + kept + "\n" + after).utf16) && !marked && Self.handled(result),
                        "a source that \(answer) at the end (\(making.utf16.count) units in the making), with \(after.debugDescription) after the syllable: the syllable once, then the new line: \(words.debugDescription) (\(units)), marked \(marked), \(source.discards) discards")
            }
        }
        // how many times AppKit and the box told the source to end its word, for each answer: a measure, not a rule
        print("the stand-in source's discards: " + discards.joined(separator: ", "))
    }

    struct Corrected: Sendable {
        var atEnd: String?, inMiddle: String?, edit: String?, sentOnShift = true, sentText: String?, replaces: String?
    }

    /// In the correction of his message, Shift+Return makes a new line at the caret, at the end of his words and in
    /// their middle, and Return sends the correction. The bug that this catches: Shift+Return sends the correction,
    /// takes his words away, or puts its new line at the end of the words and not where the caret stands.
    @Test func shiftReturnMakesANewLineAtTheCaretInTheCorrection() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Corrected in
            var seen = Corrected()
            let reading = try Self.reading()
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            let store = try Self.store(on: hub, reading)
            let window = ViewHost.window(store)
            defer { ViewHost.close(window) }
            @MainActor func words() -> String? { ViewHost.fieldWords(in: window) }
            guard let message = store.state?.messages.first else { throw ViewHost.Missing(description: "no message") }
            store.beginEdit(message)
            // the correction takes the keyboard as it shows, with his words in its box and the caret at their end
            guard ViewHost.turn(10, until: { words() == "Plan the week." }) else {
                throw ViewHost.Missing(description: "the correction's box did not take the keyboard")
            }
            ViewHost.turn(1)
            // on a store that can write, so a Shift+Return that went to the send would send
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            // the caret at the end of his words (where the correction puts it, `ComposerCaret`; set here, so this test
            // does not depend on that turn)
            (window.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 14, length: 0))
            ViewHost.atOnce(Self.key(36, "\r", .shift, in: window))
            ViewHost.turn(0.5)
            ViewHost.atOnce(Self.key(11, "b", in: window))
            ViewHost.turn(5) { words() == "Plan the week.\nb" }
            seen.atEnd = words()
            // the caret after "Plan"
            (window.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: 4, length: 0))
            ViewHost.atOnce(Self.key(36, "\r", .shift, in: window))
            ViewHost.turn(5) { words() == "Plan\n the week.\nb" }
            seen.inMiddle = words()
            seen.edit = store.editText
            seen.sentOnShift = !Self.sent(hub).isEmpty
            Task { await store.refresh() }
            ViewHost.turn(10) { store.canWrite }
            ViewHost.atOnce(Self.key(36, "\r", in: window))
            ViewHost.turn(10) { !Self.sent(hub).isEmpty }
            seen.sentText = Self.sent(hub).first?["text"] as? String
            seen.replaces = Self.sent(hub).first?["replaces_request_id"] as? String
            return seen
        }
        #expect(seen.atEnd == "Plan the week.\nb", "Shift+Return at the end: \(String(describing: seen.atEnd))")
        #expect(seen.inMiddle == "Plan\n the week.\nb" && seen.edit == "Plan\n the week.\nb",
                "Shift+Return at the caret: \(String(describing: seen.inMiddle)) \(String(describing: seen.edit))")
        #expect(!seen.sentOnShift, "Shift+Return sends nothing")
        #expect(seen.sentText == "Plan\n the week.\nb" && seen.replaces == Self.message,
                "Return sends the correction: \(String(describing: seen.sentText))")
        #expect(screen.stayedHis)
    }

    struct Replied: Sendable {
        var line: CGFloat = 0, one: CGFloat?, four: CGFloat?, five: CGFloat?, fieldOne: CGFloat?, fieldFour: CGFloat?
        var words: String?, committed: String?, fifthInView: Bool?, sixthInView: Bool?
        var fifthEmptyInView: Bool?, sixthEmptyInView: Bool?
    }

    /// Whether the foot of the text of the field that has the keys is in view, where a new empty line at its end stands
    /// with the caret (it has no character whose place the field gives): inside what its scroll view shows.
    @MainActor private static func footInView(in window: NSWindow) -> Bool? {
        guard let editor = window.firstResponder as? NSTextView else { return nil }
        let shown = editor.visibleRect
        return shown.height > 0 && shown.maxY >= editor.bounds.maxY - 2
    }

    /// Whether the line of the caret of the field that has the keys is in view: inside what its scroll view shows.
    @MainActor private static func caretInView(in window: NSWindow) -> Bool? {
        guard let editor = window.firstResponder as? NSTextView else { return nil }
        return inView(editor.selectedRange(), in: window)
    }

    /// Whether the line of these characters of the field that has the keys is in view: its middle inside what the
    /// field's scroll view shows.
    @MainActor private static func inView(_ range: NSRange, in window: NSWindow) -> Bool? {
        guard let editor = window.firstResponder as? NSTextView else { return nil }
        let line = window.convertFromScreen(editor.firstRect(forCharacterRange: range, actualRange: nil))
        let shown = editor.convert(editor.visibleRect, to: nil)
        return line.height > 0 && line.midY >= shown.minY && line.midY <= shown.maxY
    }

    /// **A quote's reply grows with its lines to 4, then they scroll, and its panel follows its card** (the readers of
    /// round 1, S2): the reply's card, with a reply of one line, then 4 lines (Shift+Return), then 5 and 6; Return adds
    /// the reply with its lines. The 5th and the 6th line are in view right after their Shift+Return, still empty with
    /// the caret, and after their letter. A picture of the 4 lines, the empty 5th and 6th, and the 5 and the 6
    /// (`FOUNDERIZER_PICTURES`). The bugs that this catches: a box whose 4th line is cut, or that grows past 4 lines
    /// over the card's foot; a 5th line, with the caret, out of view under the box's foot (the scroll stays at the top:
    /// so it was until round 3), or a 6th (a box that goes to its foot only as the text passes its 4 lines), also while
    /// the new line is empty (round 3: the field gives no place for a caret there); a reply whose lines Return loses;
    /// and a panel that grows off the screen, at its foot or at its top (from the wrong edge, over the words that he
    /// quoted: the test below).
    @Test func aQuotesReplyGrowsToFourLinesThenScrollsAndItsPanelKeepsItsEdge() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Replied in
            var seen = Replied()
            seen.line = QuoteReplyPopoverView.line
            let heard = Heard()
            let card = QuoteReplyPopoverView(excerpt: "Plan the week.", width: 440, onHeight: { heard.heights.append($0) },
                                             onCommit: { heard.committed = $0 }, onCancel: {})
            let window = ViewHost.window(showing: NSHostingView(rootView: card.preferredColorScheme(.dark)),
                                         size: NSSize(width: 440, height: 320))
            defer { ViewHost.close(window) }
            @MainActor func words() -> String? { ViewHost.fieldWords(in: window) }
            guard ViewHost.turn(5, until: { window.firstResponder is NSTextView }) else {
                throw ViewHost.Missing(description: "the reply's box did not take the keys")
            }
            ViewHost.atOnce(Self.key(0, "a", in: window))
            guard ViewHost.turn(5, until: { words() == "a" }) else {
                throw ViewHost.Missing(description: "the reply's box did not take \"a\": \(String(describing: words()))")
            }
            ViewHost.turn(0.5)
            seen.one = heard.heights.last
            seen.fieldOne = Self.fieldHeight(in: window)
            for (code, letter) in [(UInt16(11), "b"), (8, "c"), (2, "d")] {
                ViewHost.atOnce(Self.key(36, "\r", .shift, in: window))
                ViewHost.turn(0.3)
                ViewHost.atOnce(Self.key(code, letter, in: window))
                ViewHost.turn(0.3)
            }
            ViewHost.turn(5) { words() == "a\nb\nc\nd" }
            ViewHost.turn(1)
            seen.four = heard.heights.last
            seen.fieldFour = Self.fieldHeight(in: window)
            try ViewHost.picture(of: window, as: "quote-reply-4-lines.png")
            ViewHost.atOnce(Self.key(36, "\r", .shift, in: window))
            ViewHost.turn(5) { words() == "a\nb\nc\nd\n" }
            ViewHost.turn(1)
            seen.fifthEmptyInView = Self.footInView(in: window)
            try ViewHost.picture(of: window, as: "quote-reply-5th-line-empty.png")
            ViewHost.atOnce(Self.key(14, "e", in: window))
            ViewHost.turn(5) { words() == "a\nb\nc\nd\ne" }
            ViewHost.turn(1)
            seen.five = heard.heights.last
            seen.fifthInView = Self.caretInView(in: window)
            try ViewHost.picture(of: window, as: "quote-reply-5-lines.png")
            ViewHost.atOnce(Self.key(36, "\r", .shift, in: window))
            ViewHost.turn(5) { words() == "a\nb\nc\nd\ne\n" }
            ViewHost.turn(1)
            seen.sixthEmptyInView = Self.footInView(in: window)
            try ViewHost.picture(of: window, as: "quote-reply-6th-line-empty.png")
            ViewHost.atOnce(Self.key(3, "f", in: window))
            ViewHost.turn(5) { words() == "a\nb\nc\nd\ne\nf" }
            ViewHost.turn(1)
            seen.words = words()
            seen.sixthInView = Self.caretInView(in: window)
            try ViewHost.picture(of: window, as: "quote-reply-6-lines.png")
            ViewHost.atOnce(Self.key(36, "\r", in: window))
            ViewHost.turn(3) { heard.committed != nil }
            seen.committed = heard.committed
            return seen
        }
        let (one, four, five) = (seen.one ?? 0, seen.four ?? 0, seen.five ?? 0)
        let grown = (seen.fieldFour ?? 0) - (seen.fieldOne ?? 0)
        // (at one line the Add button is a little higher than the box, so the card grows a little less than the box)
        #expect(grown > 2.75 * seen.line && four - one > 2 * seen.line,
                "the card grows with its 4 lines, each whole: the card \(one) to \(four), the words by \(grown), lines of \(seen.line)")
        #expect(four - one <= 3 * seen.line + 1, "by 3 lines of \(seen.line): \(one) to \(four)")
        #expect(abs(five - four) <= 0.5, "a 5th line scrolls in the box, which stays: \(four) to \(five)")
        #expect(seen.fifthEmptyInView == true,
                "right after its Shift+Return, the empty 5th line, with the caret, is in view: \(String(describing: seen.fifthEmptyInView))")
        #expect(seen.fifthInView == true, "the 5th line, with the caret, is in view: \(String(describing: seen.fifthInView))")
        #expect(seen.sixthEmptyInView == true,
                "right after its Shift+Return, the empty 6th line, with the caret, is in view: \(String(describing: seen.sixthEmptyInView))")
        #expect(seen.sixthInView == true, "the 6th line, with the caret, is in view: \(String(describing: seen.sixthInView))")
        #expect(seen.words == "a\nb\nc\nd\ne\nf" && seen.committed == "a\nb\nc\nd\ne\nf",
                "Return adds his reply with its lines: \(String(describing: seen.committed))")
        // the panel at a new height, beside a selection on a screen of 1440 x 900, near its foot and near its top (its
        // edge at the selection: the test below)
        let screenBounds = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let foot = QuoteController.replyFrame(NSRect(x: 100, y: 20, width: 440, height: 126), height: 180,
                                              selection: NSRect(x: 100, y: 154, width: 200, height: 20), bounds: screenBounds)
        #expect(foot.minY >= 12 && foot.height == 180, "at the screen's foot it stays on the screen: \(foot)")
        let top = QuoteController.replyFrame(NSRect(x: 100, y: 760, width: 440, height: 126), height: 180,
                                             selection: NSRect(x: 100, y: 732, width: 200, height: 20),
                                             bounds: screenBounds)
        #expect(top.maxY <= 888 && top.height == 180, "at the screen's top it stays on the screen: \(top)")
        #expect(screen.stayedHis)
    }

    /// **The panel of a quote's reply grows from the edge that it opened with, at every zoom** (the readers of the
    /// rebase onto the Quote pill's fix, S1): the panel that the app opens (`QuoteController.popoverPanel`), below and
    /// above a selection, at 100 % and 150 %. AppKit makes it taller first from its other edge, as it can (the panel's
    /// content view takes the card's size), and then the card's new height comes, as the card's `onHeight` gives it
    /// (the panel's `cardHeight`): its edge at the selection is where it opened, and its height is the card's at the
    /// zoom. No key is typed (a test's keys reach only the windows of `ViewHost`): the test above types his reply and
    /// checks the card as it grows. The bugs that this catches: a panel that grows from the frame it has, over the
    /// words that he quoted; a height without the zoom, which cuts the card's foot over 100 %; a panel whose
    /// `cardHeight` does not follow its card (the card's call of it, `made?.cardHeight` in `popoverPanel`, has no test:
    /// the card can give its first height before the panel is there, so a count of the calls would not be sure).
    @Test func aQuotesReplyPanelGrowsFromTheEdgeThatItOpenedWith() async throws {
        let (wrong, screen) = try await ViewHost.onMainLoop(limit: 60) { () -> [String] in
            var wrong: [String] = []
            let bounds = NSRect(x: -42000, y: -42000, width: 4000, height: 4000)
            let selection = NSRect(x: -40000, y: -40000, width: 200, height: 20)
            for zoom in [CGFloat(1), 1.5] {
                for below in [true, false] {
                    let name = "at \(Int(zoom * 100)) %, \(below ? "below" : "above") the selection"
                    let panel = QuoteController.popoverPanel(
                        excerpt: "Plan the week.", width: 440, zoom: zoom, store: nil, follows: (selection, bounds),
                        onCommit: { _ in }, onCancel: {},
                        place: { size in
                            NSPoint(x: selection.minX, y: below ? selection.minY - 8 - size.height : selection.maxY + 8)
                        })
                    panel.isReleasedWhenClosed = false
                    panel.alphaValue = 0
                    panel.orderFront(nil)
                    defer {
                        panel.orderOut(nil)
                        panel.contentView = nil
                        panel.close()
                    }
                    ViewHost.turn(0.2)
                    let opened = panel.frame
                    // AppKit first, from the other edge: the top up over the words for a panel below them, the foot
                    // down over them for a panel above them
                    var grown = opened
                    grown.size.height += 60
                    if !below { grown.origin.y -= 60 }
                    panel.setFrame(grown, display: false)
                    panel.cardHeight(140)
                    let now = panel.frame
                    let tall = ceil(140 * zoom)
                    if now.height != tall { wrong.append("\(name): \(now.height) tall, not \(tall)") }
                    if now.width != opened.width { wrong.append("\(name): \(now.width) wide, not \(opened.width)") }
                    if below, now.maxY != opened.maxY {
                        wrong.append("\(name): its top at \(now.maxY), not \(opened.maxY)")
                    }
                    if !below, now.minY != opened.minY || now.minY < selection.maxY {
                        wrong.append("\(name): its foot at \(now.minY), not \(opened.minY)")
                    }
                }
            }
            return wrong
        }
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(screen.stayedHis)
    }

    /// The scroll view of the box whose field editor is `editor`: the first one around it that has more to show.
    @MainActor private static func scroller(of editor: NSTextView) -> NSScrollView? {
        var view = editor.superview
        while let current = view {
            if let scroll = current as? NSScrollView, let document = scroll.documentView,
               document.frame.height > scroll.contentView.bounds.height + 1 { return scroll }
            view = current.superview
        }
        return nil
    }

    /// How far down its text `scroll` shows: the top of what it shows, from the top of its text.
    @MainActor private static func top(of scroll: NSScrollView) -> CGFloat? {
        guard let document = scroll.documentView else { return nil }
        let clip = scroll.contentView.bounds
        return document.isFlipped ? clip.minY : document.frame.height - clip.maxY
    }

    /// How far down its text the box of `editor` shows.
    @MainActor private static func shownTop(of editor: NSTextView) -> CGFloat? {
        scroller(of: editor).flatMap { top(of: $0) }
    }

    /// `scroll` at its top by a scroll that AppKit makes in the code, as GrowingField's own scroll: its top half a
    /// second after it (nothing pulls it back). A made wheel turn moves no box (T6's open fault), so the cases start
    /// from this scroll.
    @MainActor private static func scrollToTop(_ scroll: NSScrollView) -> CGFloat? {
        guard let document = scroll.documentView else { return nil }
        let clip = scroll.contentView.bounds
        let y = document.isFlipped ? 0 : max(document.frame.height - clip.height, 0)
        scroll.contentView.scroll(to: NSPoint(x: clip.minX, y: y))
        scroll.reflectScrolledClipView(scroll.contentView)
        ViewHost.turn(0.5)
        return top(of: scroll)
    }

    struct Middle: Sendable {
        var before: Bool?, after: Bool?, firstShown: Bool?, words: String?
        /// The box's top after its own scroll to the caret at the end of the text (`foot`), and half a second after a
        /// scroll to its top that AppKit makes in the code (`scrolled`): nothing holds the box at the place of its own
        /// scroll.
        var foot: CGFloat?, scrolled: CGFloat?
        /// Where the box's top stood before and after his keys or paste, the field's height, and the caret's line by
        /// `GrowingField.caretLine` after them: what a failure needs to say why.
        var tops: (CGFloat?, CGFloat?) = (nil, nil), field: CGFloat?, caret: ClosedRange<CGFloat>?
        /// Whether the field editor had a TextKit 2 layout before the case and after it.
        var kit: (Bool?, Bool?) = (nil, nil)
        var atTop: Bool { (scrolled ?? 1) < 0.5 }
    }

    /// He writes `text` (one letter on each line) in the box that has the keys, as a paste: the box goes to its foot
    /// with the caret at the end; a scroll that AppKit makes in the code takes it to its top; the caret goes to the end
    /// of line `line`; then Shift+Return and "x", or with `paste`, that paste at the caret. The box's top after its own
    /// scroll and after the scroll to its top, whether the caret's line is in view before and after, whether the 1st
    /// line is in view after, and the box's words. Nothing after that where the box did not come to its top.
    @MainActor private static func middle(of text: String, endOf line: Int, paste: String? = nil,
                                          in window: NSWindow) throws -> Middle {
        guard let editor = window.firstResponder as? NSTextView else {
            throw ViewHost.Missing(description: "no field has the keys")
        }
        let kit = editor.textLayoutManager != nil
        editor.insertText(text, replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        guard ViewHost.turn(5, until: { editor.string == text }) else {
            throw ViewHost.Missing(description: "the box did not take the long text: \(editor.string.debugDescription)")
        }
        ViewHost.turn(1)
        guard let scroll = Self.scroller(of: editor) else {
            throw ViewHost.Missing(description: "the box of \(text.split(separator: "\n").count) lines does not scroll")
        }
        var seen = Middle()
        seen.kit.0 = kit
        seen.foot = Self.top(of: scroll)
        seen.scrolled = Self.scrollToTop(scroll)
        guard seen.atTop else { return seen }
        ViewHost.turn(0.5)
        let at = 2 * line - 1                       // each line before it: a letter and its line's end
        editor.setSelectedRange(NSRange(location: at, length: 0))
        ViewHost.turn(0.3)
        seen.before = Self.caretInView(in: window)
        seen.tops.0 = Self.shownTop(of: editor)
        if let paste {
            editor.insertText(paste, replacementRange: editor.selectedRange())
        } else {
            Self.press(Self.key(36, "\r", .shift, in: window))
            Self.press(Self.key(7, "x", in: window))
        }
        let words = String(text.prefix(at)) + (paste ?? "\nx") + String(text.dropFirst(at))
        ViewHost.turn(5) { editor.string == words }
        ViewHost.turn(1)
        seen.after = Self.caretInView(in: window)
        seen.firstShown = Self.inView(NSRange(location: 0, length: 1), in: window)
        seen.words = editor.string
        seen.tops.1 = Self.shownTop(of: editor)
        seen.field = Self.fieldHeight(in: window)
        if let field = seen.field { seen.caret = GrowingField.caretLine(in: field, or: field) }
        seen.kit.1 = editor.textLayoutManager != nil
        return seen
    }

    struct Middled: Sendable {
        var reply: [Middle] = [], chat: [Middle] = []
    }

    /// A paste of 3 paragraphs, each of which wraps over several lines in the reply's box and in the chat's.
    static let paragraphs = "\n" + [String](repeating: [String](repeating: "Plan the week with the team, write each step down, "
        + "and give every step a person and a day.", count: 4).joined(separator: " "), count: 3).joined(separator: "\n")

    /// **A new line in the middle of a long text keeps the caret in view** (the coordinator of round 2, at the box's
    /// scroll that follows a new line at the end; the readers of round 3, S3): in the quote's reply past its 4 lines and
    /// in the chat's box past its 10, at the box's top: a Shift+Return at the end of the 2nd line and a letter (the
    /// caret's line, the 3rd, stays in view); a Shift+Return at the end of the last line shown (the reply's 4th, the
    /// chat's 10th) and a letter, a paste of 3 lines there, and a paste of 3 long paragraphs there, each of them over
    /// several lines (the box scrolls: the caret's line in view, and the 1st line out of view). The reply's field editor
    /// must stay TextKit 2, so the TextKit 2 route runs here (the readers of round 4, S1); the chat's was TextKit 1 at
    /// round 4's break 17, and nothing here pins it (`theCaretsLineOfALongTextIsMeasuredAtItsRealPlace` runs each
    /// route). Before each case, a scroll that AppKit makes in the code takes the box from its own scroll to the caret
    /// at the end to its top, and it stays there. The bugs that this catches: a box that goes to its foot at
    /// each change of its height (a scroll to the end), so the line that he writes in the middle goes out of view; a box
    /// that does not scroll for a caret in the middle (no place of the caret, or its place measured from the wrong edge),
    /// so the new line stays under the box's foot; a box held at the place of its own scroll, or pulled back to it
    /// (SwiftUI's `scrollPosition`: so it was until round 4); a measure of the caret's line that turns a TextKit 2
    /// field editor to TextKit 1 for good (a read of its `layoutManager`): the field editor keeps its TextKit; and a
    /// measure of the caret's line that does not count the wraps of a long paragraph (the first line of the caret's
    /// paragraph, such as `textLineFragments.first`, or a count of the line ends), so after the paste of 3 long
    /// paragraphs the box scrolls too little and the caret's line stays under its foot: the 3 short lines of the paste
    /// before it do not show this. That paste passes also with a TextKit 2 measure of only the caret's own paragraph
    /// (the follow-up's break 18; the change of the box's height that starts the scroll probably lays out the whole
    /// text first): `theCaretsLineOfALongTextIsMeasuredAtItsRealPlace` catches that measure.
    /// **An open fault, not of this piece: a made wheel turn moves no box.** Given straight to the box's own
    /// NSScrollView (`scrollWheel(with:)`) with the place of its middle, it left the reply's top at 32.0 and the chat's
    /// at 34.0, also after one more turn of the run loop, while the same turn took a plain NSScrollView from its foot to
    /// its top, and the scroll above took the same box to its top, where it stayed (round 4, 78195d3258). So nothing
    /// holds the box's clip view: SwiftUI's scroll view does not take the made event, which comes with no window. Its
    /// route of a wheel is the same as before this piece; whether a person's wheel moves a box is not measured here.
    @Test func aNewLineInTheMiddleOfALongTextKeepsTheCaretInView() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Middled in
            var seen = Middled()
            let paste = "\np\nq\nr"
            do {
                let card = QuoteReplyPopoverView(excerpt: "Plan the week.", width: 440, onCommit: { _ in }, onCancel: {})
                let window = ViewHost.window(showing: NSHostingView(rootView: card.preferredColorScheme(.dark)),
                                             size: NSSize(width: 440, height: 320))
                defer { ViewHost.close(window) }
                guard ViewHost.turn(5, until: { window.firstResponder is NSTextView }) else {
                    throw ViewHost.Missing(description: "the reply's box did not take the keys")
                }
                let text = "a\nb\nc\nd\ne\nf"
                seen.reply = [try Self.middle(of: text, endOf: 2, in: window), try Self.middle(of: text, endOf: 4, in: window),
                              try Self.middle(of: text, endOf: 4, paste: paste, in: window),
                              try Self.middle(of: text, endOf: 4, paste: Self.paragraphs, in: window)]
            }
            do {
                let reading = try Self.reading()
                let hub = try LoopbackHub(state: reading)
                defer { hub.stop() }
                let store = try Self.store(on: hub, reading)
                let window = ViewHost.window(store)
                defer { ViewHost.close(window) }
                ViewHost.turn(2)
                ViewHost.atOnce(Self.key(0, "a", in: window))
                guard ViewHost.turn(5, until: { ViewHost.fieldWords(in: window) == "a" }) else {
                    throw ViewHost.Missing(description: "the chat's box did not take the keys")
                }
                let text = "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl"
                seen.chat = [try Self.middle(of: text, endOf: 2, in: window), try Self.middle(of: text, endOf: 10, in: window),
                             try Self.middle(of: text, endOf: 10, paste: paste, in: window),
                             try Self.middle(of: text, endOf: 10, paste: Self.paragraphs, in: window)]
            }
            return seen
        }
        for (box, cases, last) in [("reply", seen.reply, 4), ("chat", seen.chat, 10)] {
            guard cases.count == 4 else { Issue.record("the \(box)'s four cases did not run"); continue }
            guard cases.allSatisfy(\.atTop) else {
                Issue.record("the \(box) did not come to its top and stay there by AppKit's scroll: from \(cases.map(\.foot)) to \(cases.map(\.scrolled))")
                continue
            }
            #expect(cases.allSatisfy { $0.kit.0 == $0.kit.1 },
                    "the \(box)'s field editor keeps its TextKit: TextKit 2 before \(cases.map { $0.kit.0 }), after \(cases.map { $0.kit.1 })")
            if box == "reply" {
                #expect(cases.allSatisfy { $0.kit.0 == true }, "the reply's field editor is TextKit 2, so its route stays tested: \(cases.map { $0.kit.0 })")
            }
            let (second, end, pasted, long) = (cases[0], cases[1], cases[2], cases[3])
            #expect(second.before == true, "the \(box)'s 2nd line is in view at its top: \(second)")
            #expect(second.after == true && second.words?.hasPrefix("a\nb\nx\nc\n") == true,
                    "the \(box)'s new 3rd line is in view: \(second)")
            #expect(end.after == true && end.firstShown == false && end.words?.contains("\nx\n") == true,
                    "a new line after the \(box)'s \(last)th, the last shown: the box scrolls to it, and the 1st line goes out of view: \(end)")
            #expect(pasted.after == true && pasted.firstShown == false && pasted.words?.contains("\np\nq\nr\n") == true,
                    "a paste of 3 lines after the \(box)'s \(last)th: the box scrolls to its last line, and the 1st line goes out of view: \(pasted)")
            let line = ((pasted.field ?? 0) - (end.field ?? 0)) / 2  // the paste of 3 lines is 2 lines more than one line
            #expect(line > 0 && (long.field ?? 0) >= (pasted.field ?? .infinity) + 3 * line - 1,
                    "the \(box)'s 3 long paragraphs take more lines than 3 short ones (each one wraps): \(String(describing: long.field)) and \(String(describing: pasted.field)), a line of \(line)")
            #expect(long.after == true && long.firstShown == false && long.words?.contains(Self.paragraphs + "\n") == true,
                    "a paste of 3 long paragraphs after the \(box)'s \(last)th: the box scrolls to the caret's line, at the end of the last one: \(long)")
        }
        #expect(screen.stayedHis)
    }

    /// **The caret's line of a long text is measured at its real place, also before a layout of the whole text** (the
    /// readers of round 4, S1 and C2), with TextKit 2 and with TextKit 1 (the readers of b29d94cddf: each route of
    /// `lineRect` has its own test, whichever TextKit a window's field editor has): `GrowingField.lineRect` of an
    /// editor whose text is not laid out yet (a narrow editor with no window, 3 long paragraphs that each wrap over
    /// many lines, and a short last line that starts with an emoji, a character of two UTF-16 units) gives the last
    /// line the place that a layout of the whole text gives it. The bugs that this catches: a layout of only the
    /// caret's own paragraph (an empty range at the caret) leaves the paragraphs before it at the heights that
    /// TextKit 2 estimated, so the caret's line is put at an estimated place and the box's scroll misses it, in any
    /// flow that does not lay out the whole text first; and a measure of another line than the caret's (TextKit 1:
    /// the line of the first glyph). For a caret before the emoji, TextKit 2 gave a location after it on the test Mac
    /// (lineRect without its fallback passed here): the location is nil only past the end of the text.
    /// (`aNewLineInTheMiddleOfALongTextKeepsTheCaretInView` passes also with the first bug: in the box, the change of
    /// its height that starts the scroll probably lays out the whole text first.)
    @Test(arguments: [true, false]) @MainActor func theCaretsLineOfALongTextIsMeasuredAtItsRealPlace(textKit2: Bool) throws {
        let editor = NSTextView(usingTextLayoutManager: textKit2)
        editor.frame = NSRect(x: 0, y: 0, width: 160, height: 60)
        editor.isVerticallyResizable = false
        let words = String(Self.paragraphs.dropFirst()) + "\n\u{1F44D} end"
        editor.string = words
        // TextKit 2: never `layoutManager`, whose read turns the editor to TextKit 1
        #expect((editor.textLayoutManager != nil) == textKit2, "the editor's TextKit: 2 is \(textKit2)")
        let last = (words as NSString).length - 6  // the emoji (two UTF-16 units) at the start of the last line
        let measured = try #require(GrowingField.lineRect(at: last, of: editor), "no place of the last line before a layout of the whole text")
        if let layout = editor.textLayoutManager {
            layout.ensureLayout(for: layout.documentRange)
        } else if let layout = editor.layoutManager, let container = editor.textContainer {
            layout.ensureLayout(for: container)
        }
        let real = try #require(GrowingField.lineRect(at: last, of: editor), "no place of the last line after a layout of the whole text")
        let first = try #require(GrowingField.lineRect(at: 0, of: editor), "no place of the first line")
        #expect(first.height > 0 && real.minY - first.minY > 12 * first.height,
                "the 3 paragraphs wrap over many lines in the narrow editor: the first line at \(first), the last at \(real)")
        #expect(abs(measured.minY - real.minY) <= 0.5 && abs(measured.height - real.height) <= 0.5,
                "the last line's place before a layout of the whole text is its real place: \(measured), after that layout \(real)")
    }

    struct Chipped: Sendable {
        var line: CGFloat = 0, oneWords: String?, oneField: CGFloat?, typedBeforeEsc: String?, cancels = 0
        var savedAtEsc: [String] = [], editingAfterEsc = true, replyAfterEsc: String?
        var twoWords: String?, twoField: CGFloat?, threeWords: String?, threeField: CGFloat?, threeCapsule: CGFloat?
        var saved: [String] = [], editingAfterReturn = true, replyAfterReturn: String?
        var fiveWords: String?, fiveCapsule: CGFloat?, fiveInView: Bool?
    }

    /// **A quote chip's edit box keeps the lines of his reply** (the readers of round 3, MUST 1: the box was one line
    /// before this piece, and up to 4 lines now): the chip in the composer's capsule, with its editing turned on as a
    /// click on the chip turns it on (`QuotedChipsStrip`; a click does not reach a window of the test's app, which is
    /// never in front, and the chip has no accessibility press). A reply of 1 line, and of "a" and "b", shows its lines;
    /// Shift+Return and "c" add a line; Return saves "a", "b" and "c"; at 5 lines the box shows 4, with the caret's line
    /// in view; Esc takes back what he typed. Pictures at 1 and 5 lines (`FOUNDERIZER_PICTURES`). The bugs that this
    /// catches: a box of one line, whose lines he cannot see (so it was before this piece); a box that grows past 4
    /// lines over the capsule; a Shift+Return that saves the half-written reply; a Return that loses his lines; and an
    /// Esc that saves.
    @Test func aQuoteChipsEditBoxGrowsToFourLinesReturnSavesAndEscCancels() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 120) { () -> Chipped in
            var seen = Chipped()
            seen.line = QuotedChipView.line
            let chip = ChipModel()
            let window = ViewHost.window(showing: NSHostingView(rootView: ChipHost(chip: chip).preferredColorScheme(.dark)),
                                         size: NSSize(width: 640, height: 300))
            defer { ViewHost.close(window) }
            @MainActor func words() -> String? { ViewHost.fieldWords(in: window) }
            /// The chip's editing turns on with `reply`, after a turn of the chip without it.
            @MainActor func edit(_ reply: String) throws {
                chip.item.reply = reply
                ViewHost.turn(0.3)
                chip.editing = true
                guard ViewHost.turn(5, until: { words() == reply }) else {
                    throw ViewHost.Missing(description: "the chip's edit box did not take the keys with \(reply.debugDescription): "
                                           + "\(String(describing: words()))")
                }
                ViewHost.turn(0.5)
                // the caret at the end of his reply: AppKit selects all the words of a field that takes the keys from the
                // code, so his first key would take the place of his reply (the first run of this test)
                (window.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: (reply as NSString).length, length: 0))
                ViewHost.turn(0.3)
            }
            @MainActor func newLine(_ code: UInt16, _ letter: String) {
                Self.press(Self.key(36, "\r", .shift, in: window))
                Self.press(Self.key(code, letter, in: window))
            }
            try edit("a")
            seen.oneWords = words()
            seen.oneField = Self.fieldHeight(in: window)
            try ViewHost.picture(of: window, as: "quote-chip-1-line.png")
            newLine(6, "z")
            ViewHost.turn(3) { words() == "a\nz" }
            seen.typedBeforeEsc = words()
            Self.press(Self.key(53, "\u{1b}", in: window))
            ViewHost.turn(3) { !chip.editing }
            ViewHost.turn(0.5)
            seen.cancels = chip.cancels
            seen.savedAtEsc = chip.saved
            seen.editingAfterEsc = chip.editing
            seen.replyAfterEsc = chip.item.reply
            chip.editing = false
            try edit("a\nb")
            seen.twoWords = words()
            seen.twoField = Self.fieldHeight(in: window)
            newLine(8, "c")
            ViewHost.turn(3) { words() == "a\nb\nc" }
            ViewHost.turn(0.5)
            seen.threeWords = words()
            seen.threeField = Self.fieldHeight(in: window)
            seen.threeCapsule = chip.height
            Self.press(Self.key(36, "\r", in: window))
            ViewHost.turn(3) { !chip.editing }
            ViewHost.turn(0.5)
            seen.saved = chip.saved
            seen.editingAfterReturn = chip.editing
            seen.replyAfterReturn = chip.item.reply
            chip.editing = false
            try edit("a\nb\nc")
            newLine(2, "d")
            newLine(14, "e")
            ViewHost.turn(3) { words() == "a\nb\nc\nd\ne" }
            ViewHost.turn(1)
            seen.fiveWords = words()
            seen.fiveCapsule = chip.height
            seen.fiveInView = Self.caretInView(in: window)
            try ViewHost.picture(of: window, as: "quote-chip-5-lines.png")
            return seen
        }
        let lines = { (from: CGFloat?, to: CGFloat?) in ((to ?? 0) - (from ?? 0)) / seen.line }
        #expect(seen.oneWords == "a", "the chip's reply of one line: \(String(describing: seen.oneWords))")
        #expect(seen.typedBeforeEsc == "a\nz", "Shift+Return makes a line: \(String(describing: seen.typedBeforeEsc))")
        #expect(seen.cancels == 1 && seen.savedAtEsc.isEmpty && !seen.editingAfterEsc && seen.replyAfterEsc == "a",
                "Esc takes back what he typed: \(seen.cancels) cancels, saved \(seen.savedAtEsc), the reply \(String(describing: seen.replyAfterEsc))")
        #expect(seen.twoWords == "a\nb" && abs(lines(seen.oneField, seen.twoField) - 1) < 0.3,
                "a reply of 2 lines shows 2 lines: \(String(describing: seen.oneField)) to \(String(describing: seen.twoField)), lines of \(seen.line)")
        #expect(seen.threeWords == "a\nb\nc" && abs(lines(seen.twoField, seen.threeField) - 1) < 0.3,
                "Shift+Return and \"c\" add a line: \(String(describing: seen.threeWords)), \(String(describing: seen.twoField)) to \(String(describing: seen.threeField))")
        #expect(!seen.saved.isEmpty && seen.saved.allSatisfy { $0 == "a\nb\nc" } && !seen.editingAfterReturn
                    && seen.replyAfterReturn == "a\nb\nc", "Return saves his reply with its lines: \(seen.saved)")
        #expect(seen.fiveWords == "a\nb\nc\nd\ne" && abs(lines(seen.threeCapsule, seen.fiveCapsule) - 1) < 0.3,
                "at 5 lines the box shows 4: the capsule \(String(describing: seen.threeCapsule)) at 3 lines, \(String(describing: seen.fiveCapsule)) at 5")
        #expect(seen.fiveInView == true, "the 5th line, with the caret, is in view: \(String(describing: seen.fiveInView))")
        #expect(screen.stayedHis)
    }
}

/// A quote chip's reply as the strip holds it (`QuotedChipsStrip`), whether it edits, what it gave back, and the height
/// of the capsule.
@MainActor @Observable private final class ChipModel {
    var item = ChatQuote(quote: "Plan the week.", reply: "a")
    var editing = false
    var saved: [String] = []
    var cancels = 0
    var height: CGFloat = 0
}

/// A source of text in the making that a test makes: it answers the box's `discardMarkedText()` as `answer` says (as a
/// source that forgets its word, one that writes it into the box, one that writes another form of it, or one that
/// clears the box's marked text). It empties its word before it acts, so the second discard that NSTextView sends
/// inside the source's own insertText finds no word: that is the test's assumption, not a measure. Input Method Kit
/// says the other order (insertText, then clean up): a source that does so and takes that second discard while it
/// still holds its word writes the word twice, which no test here shows and no order of the box prevents. The area's
/// lane file holds this hole and an open hand check. It counts the discards.
private final class StandInSource: NSTextInputContext {
    enum Answer: CaseIterable { case forgets, writes, writesAnotherForm, clears }
    var answer = Answer.forgets, composition: String?, form = "", discards = 0

    override func discardMarkedText() {
        discards += 1
        guard let editor = client as? NSTextView, let word = composition else { return }
        composition = nil
        let (answer, form) = (answer, form)
        // the box and AppKit call the discard on the main thread, where the editor is
        MainActor.assumeIsolated {
            switch answer {
            case .forgets: break
            case .writes: editor.insertText(word, replacementRange: NSRange(location: NSNotFound, length: 0))
            case .writesAnotherForm: editor.insertText(form, replacementRange: NSRange(location: NSNotFound, length: 0))
            case .clears: editor.setMarkedText("", selectedRange: NSRange(location: 0, length: 0),
                                               replacementRange: NSRange(location: NSNotFound, length: 0))
            }
        }
    }
}

/// A text view whose input source is a test's (`StandInSource`).
@MainActor private final class StandInEditor: NSTextView {
    var source: NSTextInputContext?
    override var inputContext: NSTextInputContext? { source }
}

/// A quote chip in the composer's capsule, as the chat's box shows it: the strip over the line of the box. The test
/// turns its editing on, as the strip does at a click.
private struct ChipHost: View {
    let chip: ChipModel

    var body: some View {
        ComposerCapsule {
            QuotedChipView(item: chip.item, editing: chip.editing, onBeginEdit: { chip.editing = true },
                           onSave: { chip.saved.append($0); chip.item.reply = $0; chip.editing = false },
                           onCancel: { chip.cancels += 1; chip.editing = false }, onRemove: {})
        } line: {
            Text(verbatim: "Message Manager").font(ChatStyle.font).foregroundStyle(FleetStyle.muted)
                .frame(maxWidth: .infinity, minHeight: IconMetrics.side, alignment: .leading)
                .padding(.leading, 10)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chip.height = $0 }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(FleetStyle.canvas)
    }
}

/// What the reply's card gave its controller: its heights, and his reply at Return.
@MainActor private final class Heard {
    var heights: [CGFloat] = []
    var committed: String?
}
