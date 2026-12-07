import AppKit
import FleetCore
import Foundation
import SwiftUI
import Testing
@testable import Founderizer

/// **A press of a link in a request's words, a thread's message or the owner's feedback opens outside the app only as a
/// web page of https** (the Door area's finding of 1 December 2026): the card's handler (`FleetStore.openCardLink`,
/// which the needs' board, a request's card, the threads and the feedback use) gave the system every link that is not
/// one of the app's own, so an agent's words "[open the screen](vnc://203.0.113.5)" opened Screen Sharing at that
/// address, which asks for the owner's name and password. The bug: a handler that gives a link of another scheme to the
/// system again. A result of SwiftUI's `OpenURLAction` is compared by its description, which names what it does.
@Test(.timeLimit(.minutes(10))) func aCardLinkOpensOutsideOnlyAsAWebPage() async throws {
    let shut = ["vnc://203.0.113.5", "ssh://root@203.0.113.5", "file:///etc/hosts", "made-up-scheme://anything",
                "x-apple.systempreferences:com.apple.preference.security", "http://example.com/",
                "https://someone@example.com/", "https://192.168.1.1/"]
    let urls = try (shut + ["https://github.com/acme/web"]).map { try #require(URL(string: $0)) }
    // in the test turn: a store empties the tests' shared settings (`ViewHost.store`), which a body of another test
    // that runs the main loop at the same time reads
    let (results, _) = try await ViewHost.onMainLoop { () -> [String] in
        let state = try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "card-links-\(UUID().uuidString)", "time": Int(Date().timeIntervalSince1970),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]],
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": []] as [String: Any])
        let store = ViewHost.store(try HubState.decode(state))
        return urls.map { String(describing: store.openCardLink($0)) }
    }
    let nothing = String(describing: OpenURLAction.Result.discarded)
    let system = String(describing: OpenURLAction.Result.systemAction)
    #expect(nothing != system)      // the compare below can tell the two apart
    for (link, result) in zip(shut, results.dropLast()) {
        #expect(result == nothing, "\(link)")
    }
    #expect(results.last == system)
}

/// **A press on a link of an agent's words opens outside the app only a web page of https, or a place of the app**
/// (Chat and files' yes of 2 December 2026 to the check in `LinkPresses`): where the words can be selected, a press
/// lies over each link and calls the view's `openURL`, and a view with no handler of its own has SwiftUI's, which gives
/// any scheme to the system. The bug: a press that calls `openURL` with no check of the link, so that "[the
/// screen](vnc://203.0.113.5)" in a chat opens Screen Sharing. The test calls the action of each press, as a click on
/// it does (`BadgePress.PressView.mouseUp`), and reads which links reached the view's handler. Last, a card's words
/// (`CardBadgeText.text`) with a vnc link and a web page have one press: the cut there takes the vnc link's away, for
/// the keyboard and VoiceOver too, where a view sets no handler of its own.
@Test(.timeLimit(.minutes(10))) func aPressOfALinkOpensOnlyAWebPageOrAPlaceOfTheApp() async throws {
    let links = ["vnc://203.0.113.5", "ssh://root@203.0.113.5", "http://example.com/", "mailto:someone@example.com",
                 "file:///etc/hosts", "https://someone:secret@example.com/", "https://github.com/acme/web",
                 "founderizer-card://agent/nova"]
    let urls = try links.map { try #require(URL(string: $0)) }
    let (seen, _) = try await ViewHost.onMainLoop { () -> (presses: Int, opened: [String]) in
        let opened = OpenedLinks()
        let card = MessageBlock.inline("[the screen](vnc://203.0.113.5) and [the page](https://example.com/)")
        let words = VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                Text(AttributedString("link \(index)")).customAttribute(LinkRun(index: 0, url: url))
            }
            CardBadgeText.text(card, names: nil, size: 13)
        }
        let host = NSHostingView(rootView: words
            .linkPresses(true, always: true)
            .environment(\.openURL, OpenURLAction { opened.links.append($0.absoluteString); return .handled })
            .frame(width: 420, alignment: .leading))
        let window = NSWindow(contentRect: NSRect(x: -40000, y: -40000, width: 420, height: 400),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        func presses(_ view: NSView) -> [BadgePress.PressView] {
            ((view as? BadgePress.PressView).map { [$0] } ?? []) + view.subviews.flatMap(presses)
        }
        ViewHost.turn(20) { presses(host).count >= urls.count + 1 }
        let found = presses(host)
        for press in found { press.open() }
        // a handler that runs late still counts
        ViewHost.turn(0.5)
        return (found.count, opened.links)
    }
    #expect(seen.presses == links.count + 1)
    #expect(seen.opened.sorted() == ["founderizer-card://agent/nova", "https://example.com/",
                                     "https://github.com/acme/web"])
}

/// **A chat's words keep a link only to a place of the app or a web page of https** (Chat and files' yes of 2 December
/// 2026 for `ChatBadgeText`): a block with a name's badge draws its words from `ChatBadgeText.drawn`, and each link
/// that it keeps gets a press (`LinkRun`) and stays a link for the keyboard and VoiceOver, which call the view's
/// `openURL` with no press. The bug: a chat's "[the screen](vnc://203.0.113.5)" beside a name stays a link there.
@MainActor @Test func aChatsWordsKeepOnlyTheLinksThatOpen() throws {
    let words = MessageBlock.inline("[Nova](founderizer-card://agent/nova): [the screen](vnc://203.0.113.5), "
                                    + "[the page](https://example.com/) and [mail](mailto:someone@example.com)")
    let drawn = ChatBadgeText.drawn(words)
    #expect(String(drawn.characters) == String(words.characters))
    #expect(drawn.runs[\.link].compactMap { $0.0?.absoluteString }
            == ["founderizer-card://agent/nova", "https://example.com/"])
}

/// **A link that the app does not open is cut where a message's words are read** (Chat and files' yes of 2 December
/// 2026 for `MessageText`): a block "Open [`203.0.113.5`](vnc://203.0.113.5)" has no link and keeps its words, "Open
/// 203.0.113.5". The bug: the cut only where the words are drawn, while the block's `links` and its values read the
/// words before it. The block then keeps a link's press layer over words with no link, and on a macOS whose Markdown
/// reader gives a link's words a code mark, the code gets a chip's icon room with no chip (the macOS of the Mac
/// measured on 3 December 2026 gives none).
@MainActor @Test func aLinkThatDoesNotOpenIsCutWhereTheWordsAreRead() throws {
    for chat in [false, true] {
        let block = try #require(MessageText(text: "Open [`203.0.113.5`](vnc://203.0.113.5)", chat: chat, card: true,
                                             values: true).blocks.first)
        #expect(!block.links, "chat: \(chat)")
        #expect(block.formatted.runs[\.link].allSatisfy { $0.0 == nil }, "chat: \(chat)")
        #expect(String(block.formatted.characters) == "Open 203.0.113.5", "chat: \(chat)")
    }
    let kept = try #require(MessageText(text: "Open [`the page`](https://example.com/)", card: true).blocks.first)
    #expect(kept.links)
}

/// **A link that reaches a window's root opens outside the app only as a web page of https, and the app's own link its
/// place** (the Door area's SHOULD of 2 December 2026 to the card links): under `checksLinks`, a plain `Text` of an
/// agent's words with "[the screen](vnc://203.0.113.5)" has the root's handler, not SwiftUI's, which gives a link of
/// any scheme to the system. The bugs: a root whose handler gives such a link to the system (this app's own claim link
/// `founderizer://` among them), a root that opens no place of the app, and a `checksLinks` that sets no handler. The
/// test calls no handler that can open anything: in a window, a probe beside that `Text` calls the root's handler with
/// the app's own link only, under a handler of the test that takes each link that reaches past the root (the `Text`'s
/// link is not pressed, so that a broken root opens nothing on the Mac); then it reads the root's answer for each link.
@Test(.timeLimit(.minutes(10))) func aLinkAtAWindowsRootOpensOnlyAWebPageOrAPlaceOfTheApp() async throws {
    let shut = ["vnc://203.0.113.5", "ssh://root@203.0.113.5", "file:///etc/hosts", "founderizer://claim?key=k-example",
                "x-apple.systempreferences:com.apple.preference.security", "http://example.com/", "https://nas/"]
    let urls = try shut.map { try #require(URL(string: $0)) }
    let web = try #require(URL(string: "https://example.com/"))
    let own = try #require(URL(string: "founderizer-card://agent/nova"))
    let (seen, _) = try await ViewHost.onMainLoop {
        () -> (pressed: Bool, place: Destination, past: [String], store: [String], none: [String], web: [String]) in
        let state = try JSONSerialization.data(withJSONObject: [
            "schema_version": 1, "db": "root-links-\(UUID().uuidString)", "time": Int(Date().timeIntervalSince1970),
            "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true],
                       ["name": "nova", "role": "designer", "runtime": "claude", "can": [], "placed": true]],
            "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
            "reports": []] as [String: Any])
        let store = ViewHost.store(try HubState.decode(state))
        store.destination = .needs          // a new store stands on the manager's page; the probe's link is nova's
        let past = OpenedLinks(), pressed = OpenedLinks()
        let host = NSHostingView(rootView: VStack(alignment: .leading) {
            Text(MessageBlock.inline("[the screen](vnc://203.0.113.5)"))
            RootLinkProbe(url: own, pressed: pressed)
        }
            .checksLinks(store: store)
            .environment(\.openURL, OpenURLAction { past.links.append($0.absoluteString); return .handled })
            .frame(width: 320, alignment: .leading))
        let window = NSWindow(contentRect: NSRect(x: -40000, y: -40000, width: 320, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        ViewHost.turn(20) { !pressed.links.isEmpty }
        // a handler that runs late still counts
        ViewHost.turn(0.5)
        let place = store.destination
        let answer = { (url: URL, store: FleetStore?) in
            String(describing: FleetStore.rootLink(url, store: store, card: nil))
        }
        return (!pressed.links.isEmpty, place, past.links, (urls + [own]).map { answer($0, store) },
                (urls + [own]).map { answer($0, nil) }, [answer(web, store), answer(web, nil)])
    }
    let nothing = String(describing: OpenURLAction.Result.discarded)
    let system = String(describing: OpenURLAction.Result.systemAction)
    let handled = String(describing: OpenURLAction.Result.handled)
    #expect(seen.pressed)
    #expect(seen.place == .agent("nova"))
    #expect(seen.past.isEmpty)
    for (link, result) in zip(shut, seen.store) { #expect(result == nothing, "with the store: \(link)") }
    #expect(seen.store.last == handled)
    for (link, result) in zip(shut + [own.absoluteString], seen.none) {
        #expect(result == nothing, "with none: \(link)")
    }
    #expect(seen.web == [system, system])
}

/// **Each window that the app makes checks each link at its root** (the Door area's SHOULD of 2 December 2026, which
/// App shell gave to the area Needs-you and the manager): each scene, each root of a hosting view and each root that a
/// view takes again has its own `.checksLinks(...)`: in its own words, in the view type that it makes, or in the value
/// that it is given. The bug: a new window, menu or panel whose root keeps SwiftUI's handler, which gives a link of any
/// scheme in agents' words to the system. A root that takes no press is in `free`, and each of those must still be
/// there.
@Test func aWindowsRootChecksEachLink() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Sources/Founderizer")
    // Roots that take no press: the measure of a tag's width, which is never on the screen, and the tag itself, a
    // panel that takes no mouse event and that VoiceOver does not read (`HoverTag`); and the empty first root of a
    // modal card's panel, which each card replaces with a checked one (`ModalPanel.content`).
    let free: Set = ["AnsweredMarkView.swift: CardBadgeText.text(words, names: names, size: FormMetrics.detailSize) "
                     + ".font(FormMetrics.detail).fixedSize()", "AnsweredMarkView.swift: tag",
                     "FormRows.swift: AnyView(EmptyView())"]
    // a call of any type whose first label is `rootView:`: NSHostingView, a subclass of it, `.init`
    let hosting = #"(?:\b[A-Z]\w*(?:<[^()]*>)?|\.init)\s*\(\s*rootView\s*:"#
    let again = #"(?<![A-Za-z_.])(?<!let )(?<!var )rootView\s*=(?!=)|\.rootView\s*=(?!=)"#
    let scene = #"(?:^[ \t]*|\{\s*)\b(?:Window|WindowGroup|MenuBarExtra|UtilityWindow|DocumentGroup|Settings)\s*[({]"#
    let rootPattern = try NSRegularExpression(pattern: "(\(hosting))|(\(again))|(\(scene))",
                                              options: [.anchorsMatchLines])
    // A line's code, with no comment at its end: the first "//" after a space that stands outside a string (an even
    // count of quotes before it); "https://" keeps its words, because a colon stands before its slashes.
    func codeOnly(_ line: Substring) -> String {
        var from = line.startIndex
        while let cut = line[from...].range(of: #"(^|\s)//"#, options: .regularExpression) {
            if line[..<cut.lowerBound].filter({ $0 == "\"" }).count.isMultiple(of: 2) {
                return String(line[..<cut.lowerBound])
            }
            from = cut.upperBound
        }
        return String(line)
    }
    var code: [String: String] = [:]
    let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
    while let file = files?.nextObject() as? URL {
        guard file.pathExtension == "swift" else { continue }
        // the code alone: a comment can name a root
        let text = try String(contentsOf: file, encoding: .utf8)
        // by its path under the folder: two files of one name in two subfolders stay apart
        let path = String(file.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1))
        code[path] = text.split(separator: "\n", omittingEmptySubsequences: false).map(codeOnly).joined(separator: "\n")
    }
    let all = code.values.joined(separator: "\n")
    // The words from `open`, the `(` or `{` at `start`, to the bracket that closes it.
    func closed(_ text: String, from start: String.Index) -> String {
        let open = text[start], shut: Character = open == "(" ? ")" : "}"
        var depth = 0, index = start
        while index < text.endIndex {
            if text[index] == open { depth += 1 } else if text[index] == shut { depth -= 1 }
            if depth == 0 { return String(text[start...index]) }
            index = text.index(after: index)
        }
        return String(text[start...])
    }
    // A view type `name` whose own words have the check.
    func typeChecks(_ name: String) -> Bool {
        guard let at = all.range(of: #"struct \#(name)\b[^{]*\{"#, options: .regularExpression) else { return false }
        return closed(all, from: all.index(before: at.upperBound)).contains(".checksLinks(")
    }
    var seen: [String] = [], freeSeen: Set<String> = []
    for (name, text) in code.sorted(by: { $0.key < $1.key }) {
        for match in rootPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let rest = text[range.upperBound...]
            let words: String, given: String
            if match.range(at: 1).location != NSNotFound {           // `Hosting(rootView: <given>)`
                let open = text[..<range.upperBound].lastIndex(of: "(")!
                words = closed(text, from: open)
                given = String(words.dropFirst().drop { $0 != ":" }.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if match.range(at: 2).location != NSNotFound {    // `rootView = <given>`, to its line's end
                let line = rest.prefix { $0 != "\n" }
                // a value on the next line: that line too
                let next = line.trimmingCharacters(in: .whitespaces).isEmpty
                    ? rest.dropFirst(line.count + 1).prefix { $0 != "\n" } : ""
                words = String(line + next)
                given = words.trimmingCharacters(in: .whitespaces)
            } else {                                                   // a scene and its content
                // `WindowGroup {` ends in its content's brace; `Window("...") {` has the brace after the match
                let last = text.index(before: range.upperBound)
                let open = text[last] == "{" ? last : rest.firstIndex(where: { $0 == "{" }) ?? range.upperBound
                words = closed(text, from: open)
                given = ""
            }
            // a free root by its file and all that it is given, with each run of spaces and line ends as one space
            let full = "\(name): " + given.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if let key = free.first(where: { full == $0 }) {
                freeSeen.insert(key)
                continue
            }
            seen.append(name)
            // checked in its own words; or the view type that it makes checks; or the value that it is given was made
            // with the check, in the words before it (`let content = ... .checksLinks(...)`)
            let typeName = String(given.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            let made = typeName.isEmpty ? nil : text[..<range.lowerBound].range(of: "let \(typeName) =",
                                                                                 options: .backwards)
            let checked = words.contains(".checksLinks(")
                || (given.dropFirst(typeName.count).first == "(" && typeChecks(typeName))
                || made.map { at in
                    // the value of this function's own `let`: no other function stands between the two
                    let between = text[at.lowerBound..<range.lowerBound]
                    return between.contains(".checksLinks(") && !between.contains("func ")
                        && between.range(of: #"\binit\s*[(<]"#, options: .regularExpression) == nil
                } == true
            #expect(checked, "\(name): a root with no check: \(words.prefix(120))")
        }
    }
    #expect(freeSeen == free, "a root that takes no press is gone or changed: \(free.subtracting(freeSeen))")
    // the files of today's roots: a pattern that finds none of them fails too
    #expect(Set(seen).isSuperset(of: ["FounderizerApp.swift", "NeedWindow.swift", "FleetMenu.swift",
                                      "ChatQuoteUI.swift", "FormRows.swift"]))
}

/// A view under a window's root that calls the root's `openURL` with one link once it is on the screen, as a press on
/// a link of a plain `Text` does, and then says that it did (`pressed`).
private struct RootLinkProbe: View {
    let url: URL
    let pressed: OpenedLinks
    @Environment(\.openURL) private var openURL
    var body: some View {
        Color.clear.frame(width: 1, height: 1).onAppear {
            openURL(url)
            pressed.links.append(url.absoluteString)
        }
    }
}

/// The links that reached the view's `openURL` handler in a test.
@MainActor private final class OpenedLinks {
    var links: [String] = []
}
