import AppKit
import ObjectiveC
import Testing

/// **No window of a view test goes with AppKit's animation** (`ViewHost`'s registration of
/// `NSAutomaticWindowAnimationsEnabled`). The bug that this catches: AppKit animates the going of the window that each
/// view test makes (`ViewHost.window`, then `ViewHost.close`): its `orderOut` starts a window transform animation
/// (`_NSWindowTransformAnimation`, 0.25 s, on a thread of the system's pool), and a card's window gets two more.
/// Each one most likely ends only with a display's frames. A run of the view group on 27 November 2026 (03:50 to 03:56 UTC,
/// while the Mac's display was off, from 01:23 to 07:22 UTC by its power log) held 79 of them and 80 threads that
/// waited in them for ever: the pool was full, a picture's reading (Vision) waited for a thread for ever, and the run
/// stood until its silence ended it. With the display on, each animation ends (85 of 85 in a run of the group without
/// the registration, 28 November 2026); so this test does not wait for a stall. It reads, at once after the window's
/// `orderOut`, whether AppKit runs a transform animation for it: none may run.
///
/// The window is the one that `ViewHost.window` makes (borderless, clear, off every screen, key by its own word, so it
/// takes no keyboard from the app in front), and it goes as `ViewHost.close` makes it go. AppKit gives no public way to
/// read a window's animation: the test reads `-[NSWindow _runningWindowTransformAnimation]`, and fails with its own
/// words when AppKit no longer has it.
@Suite(.timeLimit(.minutes(10))) struct WindowAnimationTests {
    /// Whether AppKit runs a window transform animation for `window` now; nil when AppKit has no way to say it here.
    @MainActor private static func animating(_ window: NSWindow) -> Bool? {
        let selector = NSSelectorFromString("_runningWindowTransformAnimation")
        guard let method = class_getInstanceMethod(type(of: window), selector),
              let types = method_getTypeEncoding(method).map({ String(cString: $0) }) else { return nil }
        switch types.first {
        case "@":
            return window.perform(selector)?.takeUnretainedValue() != nil
        case "B", "c":
            typealias Call = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(method_getImplementation(method), to: Call.self)(window, selector)
        default:
            return nil
        }
    }

    @Test func aTestsWindowGoesWithNoAnimation() async throws {
        let (going, _) = try await ViewHost.onMainLoop { () -> Bool? in
            let window = ViewHost.window(showing: NSView(), size: NSSize(width: 400, height: 300))
            // the steps of `ViewHost.close`, with the reading right after the window leaves the screen
            window.identifier = nil
            window.orderOut(nil)
            let going = Self.animating(window)
            window.contentView = nil
            window.close()
            return going
        }
        let read = try #require(going, "AppKit has no _runningWindowTransformAnimation: find another way to read it")
        #expect(!read, "a test's window goes with AppKit's animation, which never ends while the display is off")
    }
}
