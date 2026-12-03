import AppKit
import FleetCore
import SwiftUI
import Testing
@testable import Founderizer

/// **A Do it icon shows only while its app is on this Mac, after the copy icon, and its press opens the prompt in that
/// app** (`PromptIcons`; the owner, 27 November 2026: "we can detect if installed and only show if they are", and his
/// "Yes, build it" of 28 November 2026 to the picture: the copy icon, then Claude, then Codex). The bug that this
/// catches: an icon for an app that the Mac does not have, whose press opens nothing; a copy icon that goes when neither
/// app is there; the icons in another order than the picture's; or a press that opens nothing, or that opens the link
/// by its scheme alone, where another app that takes the scheme gets the prompt. Which apps the Mac has, and what
/// opens, are the test's own (`AgentApps`), so the result does not depend on this Mac and no app opens.
@Suite(.serialized, .timeLimit(.minutes(10))) struct PromptIconsTests {
    struct Seen: Sendable {
        let icons: [[String]]
        let opened: [String]
    }

    /// What the icons opened, as "<link> in <the app's path>".
    @MainActor private final class Opens {
        var seen: [String] = []
    }

    @Test func aDoItIconShowsOnlyForAnAppThatThisMacHasAndOpensItsLinkThere() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop { () -> Seen in
            let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
            NSApp.accessibilitySetValue(true, forAttribute: enhanced)
            defer { NSApp.accessibilitySetValue(false, forAttribute: enhanced) }
            let place = URL(fileURLWithPath: "/Applications/Example.app")
            let opens = Opens()
            @MainActor func icons(_ found: [DoItApp: URL], count: Int, press: String? = nil) -> [String] {
                let apps = AgentApps(find: { found }, open: { link, app in
                    opens.seen.append("\(link?.absoluteString ?? "no link") in \(app.path)")
                })
                let size = NSSize(width: 200, height: 60)
                let view = NSHostingView(rootView: PromptIcons(identifier: "prompt", apps: apps) { "Do the step." }
                    .frame(width: size.width, height: size.height).background(Color.black))
                let window = ViewHost.window(showing: view, size: size)
                defer { ViewHost.close(window) }
                var shown: [String] = []
                ViewHost.turn(10) { shown = Self.icons(in: window).map(\.name); return shown.count == count }
                // VoiceOver's press, as AppKit sends an `AXPress` to SwiftUI's element
                let action = NSSelectorFromString("accessibilityPerformPress")
                if let press, let icon = Self.icons(in: window).first(where: { $0.name == press })?.element,
                   icon.responds(to: action) {
                    typealias Press = @convention(c) (AnyObject, Selector) -> Bool
                    _ = unsafeBitCast(icon.method(for: action), to: Press.self)(icon, action)
                    ViewHost.turn(10) { !opens.seen.isEmpty }
                }
                return shown
            }
            let shown = [icons([:], count: 1),
                         icons([.claude: place, .codex: place], count: 3, press: "prompt-claude"),
                         icons([.codex: place], count: 2)]
            return Seen(icons: shown, opened: opens.seen)
        }
        #expect(seen.icons[0] == ["prompt"], "neither app: the copy icon alone")
        #expect(seen.icons[1] == ["prompt", "prompt-claude", "prompt-codex"], "both: copy, Claude, Codex")
        #expect(seen.icons[2] == ["prompt", "prompt-codex"], "Codex alone: no Claude icon")
        #expect(seen.opened == ["claude://code/new?q=Do%20the%20step. in /Applications/Example.app"],
                "a press of Claude opens its link in the app that was found")
        #expect(screen.stayedHis)
    }

    /// The icons that the window draws, from left to right, by the accessibility tree: each one's identifier and its
    /// element.
    @MainActor private static func icons(in window: NSWindow) -> [(name: String, element: NSObject)] {
        func get(_ object: NSObject, _ name: String) -> Any? {
            object.responds(to: NSSelectorFromString(name))
                ? object.perform(NSSelectorFromString(name))?.takeUnretainedValue() : nil
        }
        var queue: [NSObject] = window.contentView.map { [$0] } ?? []
        var found: [(name: String, x: CGFloat, element: NSObject)] = []
        while !queue.isEmpty {
            let object = queue.removeFirst()
            if let name = get(object, "accessibilityIdentifier") as? String, name.hasPrefix("prompt"),
               object.responds(to: NSSelectorFromString("accessibilityFrame")),
               let frame = (object.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue {
                found.append((name, frame.minX, object))
            }
            queue += (get(object, "accessibilityChildren") as? [Any] ?? []).compactMap { $0 as? NSObject }
        }
        return found.sorted { $0.x < $1.x }.map { ($0.name, $0.element) }
    }
}
