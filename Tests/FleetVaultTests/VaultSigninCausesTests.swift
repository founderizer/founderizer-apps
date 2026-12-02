import AppKit
import Foundation
import Testing
@testable import FleetVaultCore

/// **A sign-in names its cause** (`~/dev/founderizer-plans/vault-signin-causes-spec.md`, 20 November 2026): each try of
/// the Browser Agent on the fleet's Mac Studio ended in one sentence, "Chrome did not confirm the sign-in", while Chrome's
/// menu item "Allow JavaScript from Apple Events" had no tick, and nothing said so.
struct VaultSigninCausesTests {
    /// Of an AppleScript error only its number is read: its message can hold the script, and so the password. A bug
    /// that passes the message on, or reads a cause from it, fails here.
    @Test func anAppleScriptErrorIsItsNumberOnly() {
        let secret = "hunter2-not-a-real-password"
        func error(_ number: Int?) -> NSDictionary {
            var fields: [String: Any] = [NSAppleScript.errorMessage: "execute javascript \"set('\(secret)')\" failed",
                                         NSAppleScript.errorBriefMessage: secret]
            if let number { fields[NSAppleScript.errorNumber] = number }
            return fields as NSDictionary
        }
        #expect(VaultBrowser.failure(error(12)) as? VaultFailure == .chromeJavaScriptOff)
        #expect(VaultBrowser.failure(error(-1743)) as? VaultFailure == .chromeRefused)
        #expect(VaultBrowser.failure(error(-1744)) as? VaultFailure == .chromeNotAsked)
        #expect(VaultBrowser.failure(error(-600)) as? VaultFailure == .chromeNotRunning)
        #expect(VaultBrowser.failure(error(-1712)) as? VaultChromeError == VaultChromeError(number: -1712))
        #expect(VaultBrowser.failure(error(nil)) as? VaultFailure == .chromeError)
        for number in [12, -1743, -1744, -600, -1712, nil] {
            let said = String(describing: VaultBrowser.failure(error(number)))
            #expect(!said.contains(secret), "\(said)")
        }
    }

    /// Each answer of a page names its own cause; an answer that is no page's is Chrome's. A bug that folds two causes
    /// into one sentence again fails here (the looks' causes: `theFlowTypesThePasswordOnce`), and so does one that keeps
    /// Chrome's own words for a timeout during a step, after which Chrome can still type.
    @Test func eachAnswerOfThePageNamesItsCause() {
        let fills: [(String, VaultFailure)] = [("no-tab", .signinNoTab), ("wrong-origin", .signinNoTab),
                                               ("no-form", .signinNoForm), ("wrong-action", .signinWrongAction),
                                               ("bad-field", .signinBadField), ("moved", .signinMoved),
                                               ("not-sent", .signinUnknown), ("", .signinUnknown),
                                               ("something new", .signinUnknown)]
        for (answer, failure) in fills { #expect(VaultBrowser.fillFailure(answer) == failure, "\(answer)") }
        // After the login went, a code page that the vault cannot fill wants a person; nothing asks for the page again.
        #expect(VaultBrowser.codeFailure("no-form") == .signinCode)
        for answer in ["no-tab", "wrong-origin", "bad-field", ""] { #expect(VaultBrowser.codeFailure(answer) == .signinUnknown, "\(answer)") }
        // An end after the fill keeps only the site's refusal and a code; a Chrome error in a look, Chrome's own words and
        // a stop are unknown: words that send the agent back to the sign-in page would invite a second typing.
        #expect(VaultBrowser.afterFillFailure(VaultFailure.signinCode) == .signinCode)
        #expect(VaultBrowser.afterFillFailure(VaultFailure.signinRefused) == .signinRefused)
        for error: Error in [VaultChromeError(number: -1712), VaultFailure.chromeError, VaultFailure.signinNoTab,
                             VaultFailure.signinNoForm, CancellationError()] {
            #expect(VaultBrowser.afterFillFailure(error) == .signinUnknown, "\(error)")
        }
        // Before the password went, a timeout during a step is unknown: Chrome can still run the script after it, and
        // type. Chrome's causes that ran nothing stay, and so does a timeout outside a step.
        let timeout = VaultChromeError(number: -1712)
        #expect(VaultBrowser.endFailure(timeout, typed: false, stepping: true) as? VaultFailure == .signinUnknown)
        #expect(VaultBrowser.endFailure(timeout, typed: false, stepping: false) as? VaultChromeError == timeout)
        #expect(VaultBrowser.endFailure(timeout, typed: true, stepping: false) as? VaultFailure == .signinUnknown)
        for cause in [VaultFailure.chromeJavaScriptOff, .chromeRefused, .chromeNotRunning] {
            #expect(VaultBrowser.endFailure(cause, typed: false, stepping: true) as? VaultFailure == cause, "\(cause)")
        }
        // Each cause has words of its own.
        let words = Set(fills.map(\.1.rawValue) + [VaultFailure.signinRefused, .signinCode, .signinChallenge].map(\.rawValue))
        #expect(words.count == 9)
    }

    /// The Mac's reading looks at every Chrome window, not only the front one: a profile with no tick in any window is
    /// `javascript_off` (on the Mac Studio the front window's profile had the tick and the agent's had none), and `ok`
    /// needs each window that can run the script to pass. A check of the front window alone fails the first line.
    @Test func theChromeReadingAsksEachWindowAndAnyProfileWithNoTickIsOff() {
        #expect(VaultBrowser.probeSource.contains("repeat with w in windows"))
        #expect(VaultBrowser.probeSource.contains("execute active tab of w"))
        #expect(!VaultBrowser.probeSource.contains("front window"))
        #expect(VaultBrowser.probeSource.contains("if n is -1712 then return -1712"))     // no 10 seconds for each dead tab
        #expect(VaultBrowser.probeCause(0) == ("ok", nil))
        #expect(VaultBrowser.probeCause(12) == ("javascript_off", nil))
        #expect(VaultBrowser.probeCause(-1728) == ("no_window", nil) && VaultBrowser.probeCause(-1719) == ("no_window", nil))
        let other = VaultBrowser.probeCause(-1712)
        #expect(other.cause == "error" && other.number == -1712)
    }

    /// Chrome may reuse a numeric context id after navigation. A page script must receive no credential when its
    /// context takes that id, even when its address still matches the login.
    @Test func aFillBelongsToTheUniqueIsolatedWorldInTheTopFrame() async throws {
        for kind in ["isolated", "default", "other-frame", "old-id"] {
            var name = "", expressions: [String] = [], creations = 0
            var saved: VaultBrowser.SignInBrowser.World?
            do {
                func run(_ loader: String) async throws -> String {
                    try await VaultBrowser.SignInBrowser.isolated("https://example.test", "synthetic fill", saved: &saved) { method, params, event in
                        switch method {
                        case "Page.getFrameTree":
                            return ["frameTree": ["frame": ["id": "top", "url": "https://example.test/login", "loaderId": loader]]]
                        case "Page.createIsolatedWorld":
                            creations += 1
                            #expect(params["frameId"] as? String == "top")
                            name = try #require(params["worldName"] as? String)
                            return ["executionContextId": 7]
                        case "Runtime.disable": return [:]
                        case "Runtime.enable":
                            let aux: [String: Any] = ["type": kind == "default" ? "default" : "isolated",
                                                       "isDefault": kind == "default", "frameId": kind == "other-frame" ? "child" : "top"]
                            let world: [String: Any] = ["id": kind == "old-id" ? 9 : 7, "name": name, "uniqueId": "world-A", "auxData": aux]
                            event?(["method": "Runtime.executionContextCreated", "params": ["context": world]])
                            return [:]
                        case "Runtime.evaluate":
                            #expect(params["uniqueContextId"] as? String == "world-A")
                            expressions.append(try #require(params["expression"] as? String))
                            return ["result": ["value": "filled"]]
                        default: throw VaultFailure.chromeError
                        }
                    }
                }
                let answer = try await run("document-1")
                #expect(kind == "isolated" && answer == "filled")
                _ = try await run("document-1")
                #expect(creations == 1)
                _ = try await run("document-2")
                #expect(creations == 2)
            } catch {
                #expect(kind != "isolated" && error as? VaultFailure == .chromeError)
            }
            #expect(expressions == (kind == "isolated" ? Array(repeating: "synthetic fill", count: 3) : []))
        }
    }

    /// A DevTools fill goes only to the process that holds the bundle's default profile, which its singleton lock
    /// names as `<host name>-<pid>`: a browser that an agent's shell starts with a profile of its own and a debugging
    /// port holds no such lock. A bug that takes another part of the lock's text as the process, or a lock that does
    /// not read as one, fails here. An approval-only browser refuses HTTP discovery, so the vault sends no WebSocket
    /// upgrade request.
    @Test func signInTakesOnlyTheDefaultProfilesOwnDebugger() {
        typealias Browser = VaultBrowser.SignInBrowser
        let profile = URL(fileURLWithPath: "/tmp/example profile", isDirectory: true)
        var read: [String] = []
        let owner = Browser.profileOwner(profile) { path in
            read.append(path)
            return "mac-mini-of-example.local-4242"
        }
        #expect(owner == 4242 && read == ["/tmp/example profile/SingletonLock"])
        for text in ["mac-mini", "mac-mini-0", "4242-mac", ""] {
            let none = Browser.profileOwner(profile) { _ in text }
            #expect(none == nil, "\(text)")
        }
        let unreadable = Browser.profileOwner(profile) { _ in throw VaultFailure.chromeError }
        #expect(unreadable == nil)
        #expect(Browser.defaultProfile("com.google.Chrome")?.path.hasSuffix("Library/Application Support/Google/Chrome") == true)
        #expect(Browser.defaultProfile("com.example.Other") == nil)
        let reply = Data(#"{"webSocketDebuggerUrl":"ws://127.0.0.1:9223/devtools/browser/example"}"#.utf8)
        #expect(Browser.advertisedURL(reply, status: 404, port: 9223) == nil)
        #expect(Browser.advertisedURL(reply, status: 200, port: 9224) == nil)
        #expect(Browser.advertisedURL(reply, status: 200, port: 9223)?.lastPathComponent == "example")
    }

    /// Arc, Brave or Edge as the default browser, running with no DevTools endpoint, takes no Apple Events: macOS asks
    /// only about Chrome. The setup check and a sign-in then read Chrome and say what Chrome needs (it does not run,
    /// macOS asks now), never that macOS refused a browser that it was never asked about. A DevTools endpoint of a
    /// running browser comes first, the default one's first, and then Chrome is not touched. A fill by Apple Events
    /// goes only to the one running Chrome that the default profile's lock names, not to a second copy that an agent's
    /// shell started with a profile and a debugging port of its own. A bug that runs Apple Events on the default
    /// browser, or fills any copy of Chrome, fails here.
    @Test func anotherDefaultBrowserLeavesAppleEventsToTheOwnersChrome() async throws {
        let brave = "com.brave.Browser", arc = "company.thebrowser.Browser", chrome = VaultBrowser.chromeID
        var looked: [String] = [], asked = 0
        let cause = await VaultBrowser.chooseBrowser([brave, arc], devTools: { id -> (cause: String, number: Int?)? in
            looked.append(id)
            return nil
        }, chrome: { () -> (cause: String, number: Int?) in
            asked += 1
            return ("not_asked", nil)
        })
        #expect(cause.cause == "not_asked" && looked == [brave, arc] && asked == 1)
        do {
            _ = try await VaultBrowser.chooseBrowser([brave], devTools: { _ -> String? in nil },
                                                     chrome: { () throws -> String in throw VaultFailure.chromeNotRunning })
            Issue.record("Brave with no DevTools endpoint took the sign-in")
        } catch {
            #expect(error as? VaultFailure == .chromeNotRunning)
        }
        asked = 0
        let found = await VaultBrowser.chooseBrowser([arc, chrome], devTools: { id -> String? in id == arc ? "Arc's endpoint" : nil },
                                                     chrome: { () -> String in
            asked += 1
            return "Chrome's Apple Events"
        })
        #expect(found == "Arc's endpoint" && asked == 0)
        #expect(VaultBrowser.ownersChrome(running: [4242], lockOwner: 4242))
        for (running, lock) in [([4242], 77), ([4242], nil), ([77, 4242], 4242), ([], nil)] as [([pid_t], pid_t?)] {
            #expect(!VaultBrowser.ownersChrome(running: running, lockOwner: lock), "\(running) \(String(describing: lock))")
        }
    }

    /// The tab's id and the page's words come back together: the looks after the fill go only to the tab that took
    /// it. Chrome's id is a 32-bit integer, also one of 2^30 or more; Arc's is text, which the next script compares as
    /// a quoted string. A bug that reads Chrome's id as text, loses Arc's, or takes an answer of another shape as a tab
    /// fails here.
    @Test func theTabAnswerIsItsIdAndItsWords() throws {
        typealias Tabs = VaultBrowser.AppleEventTabs
        func list(_ items: NSAppleEventDescriptor...) -> NSAppleEventDescriptor {
            let answer = NSAppleEventDescriptor.list()
            for (at, item) in items.enumerated() { answer.insert(item, at: at + 1) }
            return answer
        }
        let big = Int32(1 << 30) + 7
        let chrome = try Tabs.tabAnswer(list(NSAppleEventDescriptor(int32: big), NSAppleEventDescriptor(string: "filled")),
                                        textID: false)
        #expect(chrome.key == String(big) && chrome.answer == "filled")
        let arc = try Tabs.tabAnswer(list(NSAppleEventDescriptor(string: "A1B2-tab\"x"), NSAppleEventDescriptor(string: "filled")),
                                     textID: true)
        #expect(arc.key == #""A1B2-tab\"x""# && arc.answer == "filled")
        let none = try Tabs.tabAnswer(list(NSAppleEventDescriptor.null(), NSAppleEventDescriptor(string: "no-tab")), textID: false)
        #expect(none.key == nil && none.answer == "no-tab")
        for shape in [NSAppleEventDescriptor(string: "filled"), list(NSAppleEventDescriptor(int32: 0), NSAppleEventDescriptor(string: "filled")),
                      list(NSAppleEventDescriptor(int32: 5), NSAppleEventDescriptor(string: "filled"), NSAppleEventDescriptor(string: "x"))] {
            #expect(throws: VaultFailure.signinUnknown) { try Tabs.tabAnswer(shape, textID: false) }
        }
        #expect(throws: VaultFailure.signinUnknown) {
            try Tabs.tabAnswer(list(NSAppleEventDescriptor(string: ""), NSAppleEventDescriptor(string: "filled")), textID: true)
        }
        let look = try Tabs.lookAnswer(list(NSAppleEventDescriptor(string: "none"), NSAppleEventDescriptor(string: "https://example.test/home")))
        #expect(look.answer == "none" && look.address == "https://example.test/home")
        #expect(throws: VaultFailure.signinUnknown) { try Tabs.lookAnswer(NSAppleEventDescriptor(string: "none")) }
    }

    @Test func theChromeProfileCanNameOnlyALoopbackBrowserEndpoint() throws {
        let (url, port) = try VaultBrowser.SignInBrowser.endpoint("9222\n/devtools/browser/abc-123\n")
        #expect(url.absoluteString == "ws://127.0.0.1:9222/devtools/browser/abc-123" && port == 9222)
        for text in ["0\n/devtools/browser", "9222\n//example.test/page", "9222\n/devtools/page/123",
                     "9222\n/devtools/browser/123?bad=true", "9222\n/devtools/browser\nextra"] {
            #expect(throws: VaultFailure.chromeError) { try VaultBrowser.SignInBrowser.endpoint(text) }
        }
    }
}
