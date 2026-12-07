import AppKit
import FleetCore
import Testing
@testable import Founderizer

/// **A Google account joins the hub where he pressed Continue** (Settings › Apps › Google Drive, Connect account), also
/// when the app shows another hub when the browser answers: the browser then says "Founderizer is connected", so the code
/// must reach the hub of his consent. A stand-in hub answers `POST /ui/google/connect` and `/ui/google/finish`, and a
/// stand-in browser (`GoogleConnecting.openBrowser`) moves the app to another hub, then brings Google's answer to the
/// Connect's own listener on 127.0.0.1. Example values only. The bug that it catches: a check of the app's hub before the
/// code goes dropped the code after the browser said "connected", so the account joined no hub, and the app said
/// nothing on either hub.
@Suite(.serialized, .timeLimit(.minutes(10)))
struct GoogleConnectHubTests {
    /// What the stand-in browser got from the Connect's listener.
    final class Browser: @unchecked Sendable {
        private let lock = NSLock()
        private var page: String?
        var said: String? { lock.withLock { page } }
        func got(_ text: String) { lock.withLock { page = text } }
    }

    struct Seen: Sendable {
        let browser: String?
        let finished: String?
        let note: String?
        let warning: Bool?
    }

    @Test func theAccountJoinsTheHubOfHisContinueAfterASwitchOfHub() async throws {
        let (seen, screen) = try await ViewHost.onMainLoop(limit: 30) { () -> Seen in
            let state: [String: Any] = [
                "schema_version": 1, "db": "google-\(UUID().uuidString)", "time": Int(Date().timeIntervalSince1970),
                "agents": [["name": "manager", "role": "manager", "runtime": "claude", "can": [], "placed": true]],
                "tasks": [], "holds": [], "outcomes": [], "notes": [], "needs": [], "permissions": [], "messages": [],
                "reports": [], "ui_features": [Google.feature]]
            let reading = try JSONSerialization.data(withJSONObject: state)
            let hub = try LoopbackHub(state: reading)
            defer { hub.stop() }
            _ = ViewHost.store(try HubState.decode(reading))       // the test's own defaults and folder
            AppDefaults.store.set(hub.address, forKey: "hubAddress")
            let store = FleetStore()
            CompanyRowsTests.fresh(store)
            let client = store.installation
            hub.answer("POST", "/ui/google/connect") { request in
                let body = (try? JSONSerialization.jsonObject(with: Data(request.body.utf8))) as? [String: Any] ?? [:]
                var consent = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
                consent.queryItems = [.init(name: "redirect_uri", value: body["redirect_uri"] as? String),
                                      .init(name: "state", value: "example-state")]
                return (status: 200, body: CompanyRowsTests.receipt(request, client: client,
                                                                    ["url": consent.url!.absoluteString, "state": "example-state"]))
            }
            hub.answer("POST", "/ui/google/finish") { request in
                (status: 200, body: CompanyRowsTests.receipt(request, client: client,
                                                             ["connected": true, "email": "ada@example.com", "replaced": false]))
            }
            let browser = Browser()
            let connect = GoogleConnecting()
            connect.openBrowser = { consent in
                // he opens another hub while he signs in; then Google sends the browser back to the listener
                store.hub = URL(string: "http://127.0.0.1:9")!
                let query = URLComponents(url: consent, resolvingAgainstBaseURL: false)?.queryItems ?? []
                guard let back = query.first(where: { $0.name == "redirect_uri" })?.value,
                      var answer = URLComponents(string: back) else { return }
                answer.queryItems = [.init(name: "state", value: "example-state"), .init(name: "code", value: "example-code")]
                guard let url = answer.url else { return }
                Task.detached {
                    let page = try? await URLSession.shared.data(from: url).0
                    browser.got(page.map { String(decoding: $0, as: UTF8.self) } ?? "")
                }
            }
            connect.ask()
            connect.start(store: store, service: .drive) {}
            ViewHost.turn(20) { connect.note != nil && browser.said != nil }
            let finish = hub.requests.first { $0.method == "POST" && $0.path == "/ui/google/finish" }
            let fields = finish.flatMap { (try? JSONSerialization.jsonObject(with: Data($0.body.utf8))) as? [String: Any] }
            return Seen(browser: browser.said, finished: fields?["code"] as? String, note: connect.note?.text,
                        warning: connect.note?.warning)
        }
        #expect(seen.browser?.contains("Founderizer is connected") == true, "the browser said that the account is connected")
        #expect(seen.finished == "example-code", "so its code went to the hub of his Continue")
        #expect(seen.note?.contains("ada@example.com") == true && seen.warning == false,
                "and the Connect ended with the account; it said: \(seen.note ?? "nothing")")
        #expect(screen.stayedHis)
    }
}
