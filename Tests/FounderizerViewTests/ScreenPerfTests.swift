import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **The screens' work once, with what they show as it was** (slice 4 of the speed work, 3 December 2026).
@Suite(.serialized, .timeLimit(.minutes(10))) struct ScreenPerfTests {
    /// **A card as high as its content is built once, at its own size in the middle of the window where it has the
    /// room, and in a scroll as high as the room where it has less** (`FleetModalCard`, `ModalContentFit`). The bugs
    /// that this catches: the card built twice, as it is and in a scroll (`ViewThatFits`), which runs its reads and its
    /// layout two times at each update and loses its fields' state when it grows past the room; and a short card in one
    /// scroll that takes the whole room's width or height, where its edge and its ground hug the card. The card stands
    /// at its page's first draw, before SwiftUI puts the modal's holder in the window: a card that never shows then,
    /// as when the holder tried once more at the next turn of the main queue (`ModalHolder`), is the third bug.
    @Test func aModalCardAsHighAsItsContentIsBuiltOnceAtItsOwnSize() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> [ProbeShown] in
            [400.0, 1200.0].map { height in
                let seen = ProbeSeen()
                ProbeBuild.count = 0
                let host = NSHostingView(rootView: Color.clear.frame(width: 900, height: 700)
                    .fleetModal(item: .constant(Optional(ProbeItem()))) { _ in ProbeCard(height: height, seen: seen) })
                host.sizingOptions = []
                let window = ViewHost.window(showing: host, size: NSSize(width: 900, height: 700))
                defer { ViewHost.close(window) }
                // the card's window stands on no screen, as the test's own: it is laid out as `ViewHost.middle` lays
                // out each window that it reads, until the card and its scroll read the same in two turns in a row.
                // Their first frame is not the last: the card grows from 97% (`arrived`), and a scroll bar that comes
                // in the scroll's own layout moves the scroll.
                var last: ProbeShown?
                ViewHost.turn(5) {
                    window.childWindows?.forEach { $0.contentView?.layoutSubtreeIfNeeded() }
                    let now = ProbeShown(builds: ProbeBuild.count, frame: seen.frame,
                                         scroll: window.childWindows?.first?.contentView.flatMap(Self.scrollRoom))
                    defer { last = now }
                    return now.frame != nil && now.scroll != nil && now == last
                }
                return last ?? ProbeShown(builds: ProbeBuild.count, frame: nil, scroll: nil)
            }
        }
        #expect(screen.stayedHis)
        let (short, tall) = (seen[0], seen[1])
        #expect(short.builds == 1 && tall.builds == 1, "a card was built \(short.builds) and \(tall.builds) times")
        let shortFrame = try #require(short.frame, "the short card never showed")
        let tallFrame = try #require(tall.frame, "the tall card never showed")
        let shortScroll = try #require(short.scroll, "the short card's scroll never showed")
        let tallScroll = try #require(tall.scroll, "the tall card's scroll never showed")
        // 300 by 400 in a window of 900 by 700: in its middle, at its own size, never at the room's leading edge or top
        #expect(abs(shortFrame.midX - 450) < 2 && abs(shortFrame.midY - 350) < 2, "the short card stands at \(shortFrame)")
        #expect(abs(shortScroll.width - 300) < 2 && abs(shortScroll.height - 400) < 2,
                "the short card's scroll did not hug the card: \(shortScroll)")
        // 300 by 1200 in a window of 900 by 700 (32 pt padding top and bottom = 636 pt room): scroll fills the room's
        // height and keeps the card's width, and starts near the top (never centred at -250)
        #expect(abs(tallScroll.width - 300) < 2 && abs(tallScroll.height - 636) < 2,
                "the tall card's scroll did not fit the room: \(tallScroll)")
        #expect(tallFrame.minY > 0 && tallFrame.minY < 64,
                "the tall card's scroll does not start at the room's top: \(tallFrame)")
    }

    /// **The room that the first `NSScrollView` inside `view` gives the card**: its size, less the width of a legacy
    /// scroll bar that shows. A Mac with no trackpad, as a Mac mini of the test line, has legacy bars
    /// (`NSScroller.preferredScrollerStyle`): the bar of the tall card's scroll stands beside the card, inside the
    /// card's edge, and the scroll is that much wider than the card, as the card's scroll of `ViewThatFits` was. An
    /// overlay bar, as on a Mac with a trackpad, stands over the card and takes no room.
    @MainActor private static func scrollRoom(in view: NSView) -> CGSize? {
        if let scroll = view as? NSScrollView {
            var room = scroll.bounds.size
            if scroll.scrollerStyle == .legacy, scroll.hasVerticalScroller, let bar = scroll.verticalScroller,
               !bar.isHiddenOrHasHiddenAncestor {
                room.width -= bar.frame.width
            }
            return room
        }
        for sub in view.subviews { if let found = scrollRoom(in: sub) { return found } }
        return nil
    }

    /// **The search card shows each task as the newest reading has it, for the words that stand in its field**
    /// (`SearchFinds`, which keeps what matches for each reading and each change of the words, so that ↑ and ↓ read and
    /// sort no history). The bug that this catches: the card keeps the list of the reading before, because what it kept
    /// is found by the words alone, so a title that the hub changed (a removed person's words leave a task's title)
    /// keeps its old words in the card.
    @Test func theSearchCardShowsATaskAsTheNewReadingHasIt() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> (before: Bool, after: Bool) in
            let database = "view-test-\(UUID().uuidString)"
            let store = ViewHost.store(try Self.reading(["Probe alpha"], database: database))
            let host = NSHostingView(rootView: SearchPalette(store: store) {}.preferredColorScheme(.dark))
            host.sizingOptions = []
            let window = ViewHost.window(showing: host, size: NSSize(width: 460, height: 370))
            defer { ViewHost.close(window) }
            let before = try ViewHost.middle(of: "Probe alpha", in: window) != nil
            // the hub's next reading has the same task with another title: its row changes in its place
            store.state = try Self.reading(["Probe bravo"], database: database)
            return (before, try ViewHost.middle(of: "Probe bravo", in: window) != nil)
        }
        #expect(screen.stayedHis)
        #expect(seen.before, "the search card did not list the reading's task")
        #expect(seen.after, "the search card kept the tasks of the reading before")
    }

    /// A reading with the manager and one ended task for each title, the last one the newest.
    static func reading(_ titles: [String], database: String) throws -> HubState {
        let now = Date().timeIntervalSince1970
        let tasks: [[String: Any]] = titles.enumerated().map { index, title in
            ["id": index + 1, "title": title, "details": "", "done_when": "Checked", "needs": "none", "goal": "",
             "owner": "manager", "requester": "owner", "state": "completed", "created": now - 900 + Double(index),
             "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0, "started": now - 890,
             "last_activity": now - 800 + Double(index)]
        }
        let agents: [[String: Any]] = [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]]
        let state: [String: Any] = ["schema_version": 1, "db": database, "time": Int(now), "agents": agents, "tasks": tasks,
                                    "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [],
                                    "messages": [], "reports": []]
        return try HubState.decode(JSONSerialization.data(withJSONObject: state))
    }
}

private struct ProbeItem: Identifiable { let id = 1 }

/// Each build of the probe card: a new identity of it in the view graph makes its object once.
@MainActor private final class ProbeBuild: ObservableObject {
    static var count = 0
    init() { Self.count += 1 }
}

/// Where the probe card stands in its window, as its layout gives it.
@MainActor private final class ProbeSeen {
    var frame: CGRect?
}

/// What one showing of the probe card gave: its builds, its frame and its scroll's room (`scrollRoom`).
private struct ProbeShown: Equatable, Sendable {
    let builds: Int
    let frame: CGRect?
    let scroll: CGSize?
}

/// A card 300 points wide and `height` high, which counts its builds and tells where it stands.
private struct ProbeCard: View {
    let height: CGFloat
    let seen: ProbeSeen
    @StateObject private var build = ProbeBuild()

    var body: some View {
        Color.gray.frame(width: 300, height: height)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { seen.frame = $0 }
    }
}
