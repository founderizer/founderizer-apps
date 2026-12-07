import AppKit
import FleetCore
import Foundation
import os

/// **A GitHub App of the owner's own, made from a Needs-you item** (DevOps plan 13, item 4, and plan 2.20; the
/// customer's path of PRODUCT.md 4.6; the coordinator, 6 November 2026: "no new element in our app; the manager raises
/// one Needs-you item ...; the key goes straight to the door with the app's own signed grant, and the App ID goes to the
/// hub; nothing else from him").
///
/// The hub tells the manager about an account where agents hold repositories and that no App of the door reaches, and
/// the manager raises one item that names it (`OwnerNeed.github_app`). His press of its first option on this Mac opens
/// GitHub's own page that makes a private App there with its permissions filled in (`GitHubManifest`). GitHub returns
/// to this Mac's loopback page with a one-time code, this Mac trades it for the App and its key, and the browser goes
/// on to GitHub's page that installs the App, where he chooses the account's repositories. The key goes to the door as
/// the GitHub App rows' Save gives one (`DoorKeys.putGitHubApp`, with the grant that this Mac signs), the door's file names it
/// for that account, and the hub gets the App's ID. Nothing of Founderizer's shows, and the key is in memory only.
@MainActor
enum GitHubManifestFlow {
    private nonisolated static let log = Logger(subsystem: "com.founderizer.app", category: "github-app")
    /// One flow for each account at a time (`GitHubManifestFlows`): a second press takes a listening one's place, and
    /// none starts while a made App's key goes to the door. A flow leaves the table when it ends.
    private static var flows = GitHubManifestFlows<GitHubManifestListener>()

    /// The owner pressed the first option of an item that names this account. A fleet with no door, a hub without
    /// `door_setup`, or an account whose App the door holds already, starts nothing.
    static func start(owner: String, store: FleetStore) async {
        guard GitHubManifest.isLogin(owner), store.state?.ui_features?.contains(DoorSetupClient.feature) == true,
              let database = store.state?.db, await DoorKeys.hasDoor(store) else {
            log.notice("No GitHub App flow: this fleet has no door, or its hub does not take one.")
            return
        }
        // GitHub gives the App's key once, and the give to the door waits for the clock (DoorKeys.put): a clock that
        // the hub does not agree with stops the flow before GitHub makes a key that could not reach the door.
        if GrantSigning.offered(store), (try? GrantSigning.checkClock(store)) == nil {
            log.error("No GitHub App flow: this Mac's clock and the hub's clock differ by more than an hour.")
            return
        }
        let key = owner.lowercased(), hub = store.hub
        guard !flows.keeps(key) else {
            log.notice("The new GitHub App of \(owner, privacy: .public) goes to the door now: no second App.")
            return
        }
        if let view = try? await DoorSetupClient().view(hub: hub, database: database), view.github_apps?[key] != nil {
            log.notice("The door holds the GitHub App of \(owner, privacy: .public) already.")
            return
        }
        let account: GitHubManifest.Account
        do {
            account = try await GitHubManifest.account(owner)
        } catch {
            log.error("GitHub did not name the account \(owner, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        // The hub, its generation, or a key that went to the door meanwhile: this press is no longer the one to act on.
        guard store.hub == hub, store.state?.db == database, !flows.keeps(key) else { return }
        let state = GitHubManifest.random(bytes: 24)
        let fallback = GitHubManifest.appsPage(owner: account.login, organization: account.isOrganization)
        let id = UUID()
        let flow = GitHubManifestListener(state: state) { code in
            do {
                let app = try await GitHubManifest.convert(code: code)
                await Self.made(app, account: key, flow: id, store: store, hub: hub, database: database)
                return GitHubManifest.installPage(slug: app.slug) ?? fallback
            } catch {
                Self.log.error("GitHub did not give the new App: \(error.localizedDescription, privacy: .public)")
                await Self.ended(key, flow: id)
                return fallback
            }
        }
        let port: UInt16
        do {
            port = try flow.start()
        } catch {
            log.error("The GitHub App flow could not listen on this Mac's loopback address.")
            return
        }
        guard let redirect = URL(string: "http://127.0.0.1:\(port)/done"),
              let manifest = try? GitHubManifest.manifest(owner: account.login, redirect: redirect,
                                                          suffix: GitHubManifest.random(bytes: 2)),
              let open = URL(string: "http://127.0.0.1:\(port)/start") else {
            flow.stop()
            return
        }
        flow.serve(GitHubManifest.startPage(action: GitHubManifest.newAppPage(owner: account.login,
                                                                              organization: account.isOrganization,
                                                                              state: state), manifest: manifest))
        flows.listen(key, flow: id, listener: flow)?.stop()
        NSWorkspace.shared.open(open)
    }

    /// GitHub made the App of the flow `id`: its key goes to the door, unless a later press took this flow's place.
    private static func made(_ app: GitHubManifest.Made, account: String, flow id: UUID, store: FleetStore, hub: URL,
                             database: String) async {
        guard flows.made(account, flow: id) else {
            log.notice("A later press took the place of the flow that made GitHub App \(app.id, privacy: .public).")
            return
        }
        // The listener answers GitHub's return now, and the key goes on its own: GitHub gives it once.
        Task { @MainActor in
            await Self.keep(app, store: store, hub: hub, database: database)
            flows.ended(account, flow: id)
        }
    }

    private static func ended(_ account: String, flow id: UUID) { flows.ended(account, flow: id) }

    /// The key to the door, its name in the door's file for the account, and the App's ID to the hub: each step tried
    /// three times, because GitHub gives the key once. **Each step only while the page shows the hub and generation that
    /// the flow began on**: the door and the hub of another fleet are not this key's.
    private static func keep(_ app: GitHubManifest.Made, store: FleetStore, hub: URL, database: String) async {
        let owner = app.owner.login, appID = String(app.id)
        let same = { store.hub == hub && store.state?.db == database }
        let made = DoorKeyReference.make()      // one for the three tries: a failed try leaves no second catalog entry
        guard let reference = await tries(while: same, { () async throws -> String in
            _ = try await GitHubAppKey.app(appID: appID, pem: app.pem)
            return try await DoorKeys.putGitHubApp(app.pem, owner: owner, store: store, reference: made)
        }) else {
            log.error("The new GitHub App \(appID, privacy: .public) of \(owner, privacy: .public) did not go to the door.")
            return
        }
        guard await tries(while: same, { () async throws -> Bool in
            if let problem = await DoorSyncModel.forActions(in: store).addGitHubApp(owner: owner, login: reference, appID: appID) {
                throw DoorKeys.Stop(problem)
            }
            return true
        }) != nil, await tries(while: same, { () async throws -> Bool in
            try await DoorSetupClient().recordApp(hub: hub, database: database, client: store.installation,
                                                  owner: owner, appID: appID)
            return true
        }) != nil else {
            log.error("The door's file or the hub did not take the new GitHub App \(appID, privacy: .public).")
            return
        }
        log.notice("The door holds the new GitHub App \(appID, privacy: .public) of \(owner, privacy: .public).")
    }

    /// One step, up to three times, each try only while `still` holds.
    private static func tries<T>(while still: () -> Bool, _ step: () async throws -> T) async -> T? {
        for attempt in 1...3 {
            guard still(), !Task.isCancelled else {
                log.error("A GitHub App step stopped: the page shows another hub or generation now.")
                return nil
            }
            do { return try await step() } catch {
                log.error("Attempt \(attempt) of a GitHub App step: \(error.localizedDescription, privacy: .public)")
                if attempt < 3 { try? await Task.sleep(nanoseconds: 5_000_000_000) }
            }
        }
        return nil
    }
}

/// **The GitHub App flows, one for each account** (`GitHubManifestFlow`): an account has none, a flow whose loopback
/// listener waits for GitHub's return, or a flow whose made App's key goes to the door. A flow leaves the table when it
/// ends, so neither its listener nor the store that its answer holds stays for the life of the app, as they did in a
/// table that only ever added. Each flow has its id: the end of a flow that a later press replaced changes nothing of
/// the later one. Generic over the listener, so its steps are read with no port.
struct GitHubManifestFlows<Listener: AnyObject> {
    enum Flow {
        case listening(id: UUID, listener: Listener)
        case keeping(id: UUID)

        var id: UUID {
            switch self {
            case .listening(let id, _), .keeping(let id): id
            }
        }
    }

    private(set) var flows: [String: Flow] = [:]

    /// A made App's key goes to the door for this account: no second flow starts, or it would make a second App.
    func keeps(_ account: String) -> Bool {
        if case .keeping? = flows[account] { true } else { false }
    }

    /// A new flow listens for this account. Returns the listener whose place it takes, for its stop; while a key goes to
    /// the door the table keeps that flow, and the new listener is the one to stop.
    mutating func listen(_ account: String, flow id: UUID, listener: Listener) -> Listener? {
        switch flows[account] {
        case .keeping?: return listener
        case .listening(_, let old)?:
            flows[account] = .listening(id: id, listener: listener)
            return old
        case nil:
            flows[account] = .listening(id: id, listener: listener)
            return nil
        }
    }

    /// GitHub made the App of the listening flow `id`: true when it is still the account's flow, which now keeps the key.
    mutating func made(_ account: String, flow id: UUID) -> Bool {
        guard case .listening(id, _)? = flows[account] else { return false }
        flows[account] = .keeping(id: id)
        return true
    }

    /// The flow `id` ended (its key went, or GitHub gave no App): it leaves the table, and no later flow does.
    mutating func ended(_ account: String, flow id: UUID) {
        if flows[account]?.id == id { flows[account] = nil }
    }
}
