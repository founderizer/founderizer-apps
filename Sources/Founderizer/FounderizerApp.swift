import AppKit
import FleetCore
import SwiftUI

/// **The first lines of a start.** An app that was opened on its disk image puts itself in Applications, and that
/// copy opens in its place (`AppHome`): this happens before the app makes its store or a window, so the copy on the
/// disk image reads nothing and shows nothing. Every other start goes on at once.
@main
enum FounderizerStart {
    @MainActor static func main() {
        let started = Date()
        // A development build opened with --connect-live-fleet hands the word on to each program that it starts (its
        // command line program, the steps of its setup), so that they read the live state with it.
        if CommandLine.arguments.contains(AppFolders.Build.liveArgument) {
            setenv(AppFolders.Build.liveVariable, "1", 1)
        }
        #if !DEBUG
        // Only a signed release on the distribution disk image can put a copy in Applications.
        if Bundle.main.bundleURL.path.hasPrefix("/Volumes/"), FleetKeychainItem.developerIDSigned,
           AppHome.settle(runsThere: { runs(at: $0) }) { exit(0) }
        #endif
        // The folders of copies that an earlier process of this app left in the temporary folder, off the main thread
        // (`FleetCopy.leftoversGone`): no copy arrives before this start has a store.
        DispatchQueue.global(qos: .utility).async { FleetCopy.leftoversGone(before: started) }
        // The ledger of the accounts of the app's own SSH key: its folder only, nothing is read or written here.
        SSHKeyLedger.shared.open()
        // The link `~/.founderizer/cli` to this app's program for the owner's AI agent, off the main thread (`ProgramLink`).
        ProgramLink.keep()
        // The link on which that program asks the running app (`SetupChannel`), off the main thread too.
        SetupChannel.listen()
        FounderizerApp.main()
    }

    /// Whether an instance of this app runs from the bundle at this place: the app in Applications, asked by the
    /// copy on the disk image, which is another process with the same identifier.
    private static func runs(at place: URL) -> Bool {
        guard let identifier = Bundle.main.bundleIdentifier else { return false }
        let path = place.resolvingSymlinksInPath().path
        return NSRunningApplication.runningApplications(withBundleIdentifier: identifier).contains {
            $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
                && $0.bundleURL?.resolvingSymlinksInPath().path == path
        }
    }
}

struct FounderizerApp: App {
    @NSApplicationDelegateAdaptor(FleetAppDelegate.self) private var delegate
    @State private var store = FleetStore()

    var body: some Scene {
        Window("Founderizer", id: "fleet") {
            // The window at the zoom he chose in View (D-8): laid out in its size divided by the zoom, drawn at the zoom.
            FleetView(store: store)
                .checksLinks(store: store)
                .viewZoomed()
                .preferredColorScheme(.dark)
                .frame(minWidth: 960, minHeight: 560)
                .task {
                    store.start()
                    store.copies.scheduleMirror(store: store)
                    store.ownerSigning.start(store: store)
                }
                // The website's Open Founderizer button: `founderizer://claim?key=…` (ClaimFromLink).
                .onOpenURL { url in store.openLink(url) }
        }
        // The window opens over the whole visible screen at each start, also after a smaller window was closed.
        .defaultWindowPlacement { _, context in
            WindowPlacement(context.defaultDisplay.visibleRect.origin, size: context.defaultDisplay.visibleRect.size)
        }
        .restorationBehavior(.disabled)
        // **The app's own content runs to the top edge, with the traffic lights over it.** A hidden title bar
        // alone does that; `.windowToolbarStyle(.unifiedCompact)` beside it kept a compact toolbar area reserved,
        // and this app puts nothing in a toolbar, so the reserved strip was an empty band with the three lights
        // in it and the owner's desktop above (20 October 2026: "remove the top bar, it does not look good").
        .windowStyle(.hiddenTitleBar)
        .commands {
            // **About Founderizer**, where every Mac app has it: the system's own window, with the credit under the
            // version (`AboutPanel`; the owner's yes of 10 November 2026). **Check for Updates…** under it (`UpdateCheck`;
            // the owner's yes of 14 November 2026).
            AboutCommand(store: store)
            // **File holds Close Window ⌘W and nothing else** (the owner's yes of 30 October 2026, to the polish that named
            // the missing File menu): every Mac app has it, and nothing closed the window from the keyboard. The system's
            // group of new items stays as it is, empty for this window: emptied here, it put a line over Close Window.
            CloseWindowCommand()
            // **Help holds the system's search field and Report a problem…, and nothing else** (the polish of 30 October
            // 2026): the system's own group held two dead items, Founderizer Help, which only said "Help isn't available
            // for Founderizer." (the app has no help book), and a hidden "Toggle Sidebar ⌥⌘S".
            CommandGroup(replacing: .help) {}
            // **Settings… ⌘,** in the Founderizer menu, where every Mac app has it (the owner's yes of 28 October 2026
            // to D-4). It opens Settings › General in the window.
            SettingsCommand(store: store)
            CommandGroup(after: .toolbar) {
                Button("Refresh Founderizer") { Task { await store.refresh() } }
                    .keyboardShortcut("r", modifiers: .command)
            }
            // View › Bigger ⌘+, Smaller ⌘− and Actual Size ⌘0, under Refresh Founderizer (D-8).
            ViewZoomCommands()
            // Help is where a Mac has always kept this, and it is reachable from every screen, which is what a
            // report needs: the customer presses it while the thing that broke is still in front of him.
            ReportProblemCommand()
        }

        // Its own window, beside the page it is about, rather than a card over it.
        Window("Report a problem", id: Self.reportWindow) {
            ReportProblemView(store: store).preferredColorScheme(.dark).checksLinks(store: store)
        }
        // About the height of its form with a clear fleet, so its first frame is near the height that the form then
        // gives it (`FormHeightWindow`); it stood at 780, with nearly 200 points empty under Send.
        .defaultSize(width: 620, height: 600)
        // No bar of any kind at the top, as the main window (margins row 11).
        .windowStyle(.hiddenTitleBar)
        .restorationBehavior(.disabled)
    }

    static let reportWindow = "report"
}

/// Founderizer › About Founderizer, in the place of the system's own item: the same window, with the credit
/// (`AboutPanel`); and Check for Updates… under it, the system's small window of `UpdateCheck`.
private struct AboutCommand: Commands {
    let store: FleetStore
    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Founderizer") { AboutPanel.show() }
            Button("Check for Updates…") { UpdateCheck.shared.press(store: store) }
        }
    }
}

/// File › Close Window ⌘W, **on only while it can close a window** (`ClosableWindow`; the review of 30 October 2026: with
/// no window open it stood on and did nothing). Its own `Commands` type for the object it watches.
private struct CloseWindowCommand: Commands {
    @ObservedObject private var windows = ClosableWindow.shared
    var body: some Commands {
        CommandGroup(replacing: .saveItem) {
            Button("Close Window") { (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil) }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(!windows.canClose)
        }
    }
}

/// **Whether File › Close Window can act**: the window that has the keyboard has a close button, or, while none has the
/// keyboard, a window of the app is open. A card over the page has the keyboard in a window with no close button (Esc
/// closes it), and turns it off.
@MainActor final class ClosableWindow: ObservableObject {
    static let shared = ClosableWindow()
    @Published private(set) var canClose = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification,
                     NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                // A window that closes still shows when its notice comes: look once it has gone.
                DispatchQueue.main.async { MainActor.assumeIsolated { ClosableWindow.shared.look() } }
            })
        }
        look()
    }

    private func look() {
        let open = NSApp.windows.contains { $0.isVisible && !$0.isMiniaturized && $0.styleMask.contains(.closable) }
        let can = NSApp.keyWindow.map { $0.styleMask.contains(.closable) } ?? open
        if canClose != can { canClose = can }
    }
}

/// Founderizer → Settings…, with ⌘,: the window comes to the front on Settings › General. Its own `Commands` type, for
/// the same reason as Report a problem's: `openWindow` belongs to a dynamic property.
private struct SettingsCommand: Commands {
    let store: FleetStore
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                openWindow(id: "fleet")
                store.destination = .settings(.general)
            }.keyboardShortcut(",", modifiers: .command)
        }
    }
}

/// Help → Report a problem. It is its own `Commands` type because the environment's `openWindow` belongs to a
/// dynamic property, which a command group's own body cannot hold.
private struct ReportProblemCommand: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(after: .help) {
            Button("Report a problem…") { openWindow(id: FounderizerApp.reportWindow) }
        }
    }
}

@MainActor
final class FleetAppDelegate: NSObject, NSApplicationDelegate {
    /// Every right-click menu opens in the app's own menu (`FleetContextMenus`), and the crashes of earlier runs come
    /// from MetricKit (`CrashSubscriber`).
    func applicationDidFinishLaunching(_ notification: Notification) {
        FleetContextMenus.start()
        CrashSubscriber.start()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) { ScreenSharingSession.shared.shutdown() }

    /// **An answer that waits with Undo goes before the app ends** (`AnswerHolds`): a quit and an update's restart send
    /// it at once, and the app ends once it is in the outbox, or once it can go no further in this run (`settle`).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Self.ends(after: AnswerHolds.shared) { sender.reply(toApplicationShouldTerminate: true) }
    }

    /// The quit's rule, with its reply to AppKit given (a test gives its own): at once with nothing held, else once the
    /// held answers went.
    static func ends(after holds: AnswerHolds, reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        guard holds.busy else { return .terminateNow }
        holds.releaseAll()
        Task { @MainActor in
            await holds.settle()
            reply()
        }
        return .terminateLater
    }
}
