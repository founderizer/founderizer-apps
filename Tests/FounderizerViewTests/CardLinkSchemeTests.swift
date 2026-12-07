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
