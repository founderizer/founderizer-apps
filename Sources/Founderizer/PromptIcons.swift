import AppKit
import FleetCore
import FleetMark
import SwiftUI

/// **The copy icon, then the Claude icon and the Codex icon, for a prompt that the owner's own agent does a step with**
/// (the owner, 27 November 2026: "Instead of copy prompt, just show a copy icon, and then we could also show some icons
/// for claude code or codex with "Do it" and send a do it prompt to teh codex/claude apps on the computer (we can detect
/// if installed and only show if they are)", and his answers of 28 November 2026 to their picture: "Yes, build it" and
/// "Yes, all of them"). Four places have them: a request card's last line (`NeedRequestCard`), the line of who asks on
/// Needs you (`NeedsBoard`), the row "Your AI agent can fix this" of a stopped install (`MachineInstallRun`) and a
/// finding of Report a problem that takes an agent (`ReportProblemView`). Each place gives its own prompt, which the
/// view makes only at a press: `NeedPrompt`, `InstallFixPrompt` and `TroublePrompt`, in one voice (`DoItVoice`).
///
/// **The copy icon** was Copy prompt (the owner, 21 November 2026: "Finally, a button to Copy Prompt that copies the
/// instructions in case the local user wants to use an llm to perform the task", and his "Yes, as drawn" to its
/// picture), and is **the copy icon alone** since his "just show a copy icon": an icon button of the app's one shape
/// (`IconButton`: the symbol muted, the grey circle under the pointer), with "Copy prompt" as its hover text and its
/// VoiceOver label. A press copies the prompt, the symbol is a check for 1.5 seconds, and VoiceOver says "Copied"; a
/// second press in that time copies again and starts the time again. The circle keeps one width for both symbols, so
/// the line does not move.
///
/// **A Do it icon** is the app's own logo (`ProviderLogo`) in the same circle, with "Do it in Claude Code" or "Do it in
/// Codex" as its hover text and its VoiceOver label, and no word beside it. A press opens that app with a new session
/// and the prompt in its box (`DoItLink`); nothing is sent, and the owner presses Send. A prompt too long for the link
/// is copied, as the copy icon copies it (its check shows), and the app opens with an empty box. The link opens in the
/// app that was found, never by its scheme alone: another app that takes the same scheme does not get the prompt, and
/// an app that went since the last reading gets nothing (the press copies the prompt). **An icon shows only while its
/// app is on this Mac** (`AgentApps`): with neither, the copy icon stands alone.
///
/// At the small size (`IconMetrics.small`) the icons stand in a line of words, at the size of the window's icon beside
/// them on Needs you and on the card's title line: they take no room over or under the line's words, and their middle
/// is on the capitals of the line. At the full size (`IconMetrics.side`) they stand at a row's end, as an icon button
/// that stands alone.
struct PromptIcons: View {
    /// The copy icon's accessibility identifier; a Do it icon has it with "-claude" or "-codex" after it.
    let identifier: String
    var side: CGFloat = IconMetrics.small
    /// Which of the apps this Mac has: a test gives its own.
    var apps: AgentApps = .shared
    /// Whether this copy reads the apps again when it appears: false for a copy that only keeps the room of the icons
    /// (`NeedStep.fromLine` draws the tools three times, two of them hidden).
    var reads = true
    /// The prompt, made at a press.
    let prompt: @MainActor () -> String
    /// The presses so far: each one starts the 1.5 seconds of the check again.
    @State private var presses = 0
    @State private var copied = false

    private var inLine: Bool { side < IconMetrics.side }

    var body: some View {
        // in a line of words, as the window's icon on the title's line: the middle on the capitals of the line's words
        // (12 points), and no room of its own over and under the line
        let lift: CGFloat = inLine ? 4 : 0
        HStack(spacing: 6) {
            IconButton(symbol: copied ? "checkmark" : "square.on.square", words: String(l10n: "Copy prompt"),
                       size: inLine ? 12 : 13, side: side) { copy(prompt()) }
                .accessibilityIdentifier(identifier)
            ForEach(DoItApp.allCases.filter { apps.found[$0] != nil }, id: \.self) { app in
                Button { doIt(app) } label: {
                    ProviderLogo.image(app.rawValue)?.resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .frame(width: inLine ? 16 : 18, height: inLine ? 16 : 18)
                        .accessibilityHidden(true)
                }
                .buttonStyle(FleetIconButtonStyle(side: side))
                .help(words(app))
                .accessibilityLabel(words(app))
                .accessibilityIdentifier("\(identifier)-\(app.rawValue)")
            }
        }
        .padding(.vertical, -lift)
        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + lift }
        .onAppear { if reads { apps.read() } }
        .task(id: presses) {
            guard presses > 0 else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = false
        }
    }

    private func words(_ app: DoItApp) -> String {
        switch app {
        case .claude: String(l10n: "Do it in Claude Code")
        case .codex: String(l10n: "Do it in Codex")
        }
    }

    private func copy(_ text: String) {
        copyMessage(text)
        copied = true
        presses += 1
        AccessibilityNotification.Announcement(String(l10n: "Copied")).post()
    }

    private func doIt(_ app: DoItApp) {
        let text = prompt()
        // an app that went since the last reading: no other handler of its scheme gets the prompt, which is copied
        guard let place = apps.found[app] else { copy(text); return }
        switch DoItLink.press(app, prompt: text) {
        case .open(let link):
            apps.open(link, place)
        case .copyThenOpen(let link):
            copy(text)
            apps.open(link, place)
        }
    }
}

/// **Which of the Do it apps this Mac has, and where** (`DoItApp`, by bundle identifier). One reading for every view:
/// it is read at its first use, when a view with the icons appears, and again each time the app becomes active, so an
/// app that he installs or removes while Founderizer runs shows or goes when he comes back. No timer, and no read on a
/// frame.
@MainActor @Observable final class AgentApps {
    /// The reading of every view that gives no apps of its own: this Mac's (`onThisMac`). The view tests' host gives
    /// its own once, before its first view (`use`), so that no picture depends on the apps of the Mac that runs the
    /// tests, and no press opens one.
    static var shared: AgentApps {
        sharedWasRead = true
        return chosen ?? ofThisMac
    }
    private static let ofThisMac = AgentApps(find: AgentApps.onThisMac, open: AgentApps.openOnThisMac(_:in:),
                                             watches: true)
    private static var chosen: AgentApps?
    private static var sharedWasRead = false

    /// A test's apps in place of this Mac's, set once before anything reads `shared`. A second set, or a set after a
    /// read, changes nothing and gives false (the first choice stays), so that no view keeps this Mac's apps beside
    /// the test's: the caller records the fault in its test, and the test process goes on. The app never calls it.
    static func use(_ apps: AgentApps) -> Bool {
        guard chosen == nil, !sharedWasRead else { return false }
        chosen = apps
        return true
    }

    private(set) var found: [DoItApp: URL]
    /// Opens a link (nil: no link, the app itself) in the app at a place.
    @ObservationIgnored let open: @MainActor (_ link: URL?, _ app: URL) -> Void
    @ObservationIgnored private let find: @MainActor () -> [DoItApp: URL]
    @ObservationIgnored private var watch: (any NSObjectProtocol)?

    /// `find`: where each app is; `open`: how a link opens in one. A test gives its own, and no watch.
    init(find: @escaping @MainActor () -> [DoItApp: URL], open: @escaping @MainActor (URL?, URL) -> Void,
         watches: Bool = false) {
        self.find = find
        self.open = open
        found = find()
        guard watches else { return }
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                       queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.read() }
        }
    }

    /// Reads again; the views draw again only when what it found changed.
    func read() {
        let now = find()
        if now != found { found = now }
    }

    /// The link in the app at `app`, never in another app that takes the same scheme; with no link, the app itself.
    static func openOnThisMac(_ link: URL?, in app: URL) {
        let configuration = NSWorkspace.OpenConfiguration()
        if let link {
            NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration) { _, _ in }
        } else {
            NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, _ in }
        }
    }

    /// The apps that LaunchServices knows on this Mac.
    static func onThisMac() -> [DoItApp: URL] {
        var found: [DoItApp: URL] = [:]
        for app in DoItApp.allCases {
            found[app] = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleIdentifier)
        }
        return found
    }
}
