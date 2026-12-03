import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// What the Mac notes of an agent's first setup: its server, its provider and the manager's name.
extension FleetStore {
    func placingKey(_ agent: String, database: String) -> String { "\(hub.absoluteString)|\(database)|\(agent)" }
    /// This Mac saw the agent with no server on this hub generation, and has not seen it run since.
    func placing(_ agent: String) -> Bool { state.map { unplaced.contains(placingKey(agent, database: $0.db)) } ?? false }
    /// **The first setup of a manager that the installer placed** (a fleet on one server, which this Mac's first run
    /// just installed): the hub never showed it with no server, so this Mac puts it on the same list itself. Its setup
    /// then fills the window and shows its steps until it runs, as for a manager that gets its first server.
    func noteFirstSetup(of agent: String) {
        guard let database = state?.db else { return }
        unplaced.insert(placingKey(agent, database: database))
    }
    var managerNamed: Bool { state.map { namedManagers.contains("\(hub.absoluteString)|\($0.db)") } ?? false }
    func noteManagerNamed(_ named: Bool) {
        guard let database = state?.db else { return }
        let key = "\(hub.absoluteString)|\(database)"
        if named { namedManagers.insert(key) } else { namedManagers.remove(key) }
    }
    func noteRename(of was: String) {
        guard let database = state?.db else { return }
        renamedManager = ManagerRenameNote(hub: hub, database: database, was: was)
    }
    /// This window asked to rename this manager, and no reading has shown it under another name since.
    func renameNoted(of was: String) -> Bool {
        guard let database = state?.db else { return false }
        return renamedManager == ManagerRenameNote(hub: hub, database: database, was: was)
    }
    /// The same page of the agent under its new name: its chat, a part of its details, its sign-in, a rule's editor.
    static func renamed(_ page: Destination, was: String, now: String) -> Destination? {
        switch page {
        case .agent(was): .agent(now)
        case .agentDetail(was, let tab): .agentDetail(now, tab)
        case .signIn(was, let runtime): .signIn(now, runtime)
        case .agentRule(was, let rule): .agentRule(now, rule)
        default: nil
        }
    }
    /// **The setup takes the place of this agent's chat and of its Runs on** (`AgentSetupFlow.shows`).
    func setupShows(_ agent: String) -> Bool {
        AgentSetupFlow.shows(state?.agents.first { $0.name == agent }, features: state?.ui_features ?? [], placing: placing(agent))
    }
    /// **This agent's chat place shows as its detail page**: it is on a key or a model server, which has no chat in
    /// version 1 (review M2), and its setup does not show there. The window moves there (`standIn`), and the detail page
    /// has no "Back to chat", which would lead to the same page (the live test's finding F4; the owner's "Yes, hide it"
    /// of 16 November 2026).
    func chatShowsDetail(_ agent: String) -> Bool {
        state?.agents.first { $0.name == agent }?.modelProvider != nil && !setupShows(agent)
    }
    func joinedServer(_ agent: String) -> String? { state.flatMap { joinedFor[placingKey(agent, database: $0.db)] } }
    func noteJoined(_ server: String, for agent: String) {
        guard let database = state?.db else { return }
        joinedFor[placingKey(agent, database: database)] = server
    }
    func chosenProvider(_ agent: String) -> String? { state.flatMap { providerFor[placingKey(agent, database: $0.db)] } }
    /// nil takes the choice away: Back from the page after it.
    func noteProvider(_ provider: String?, for agent: String) {
        guard let database = state?.db else { return }
        providerFor[placingKey(agent, database: database)] = provider
    }
    /// **The server that the first run made for an agent with no server yet** (slice 2 of the one wizard: one press
    /// makes every server of the fleet), by the same key: its name and its address on the private network. The agent's
    /// setup installs it by itself and takes the note away as that install starts (`AddServerView`). This Mac keeps
    /// it, so an app that starts again before that install still has it.
    struct MadeServer: Equatable {
        let name: String
        let address: String
    }
    func madeServer(_ agent: String) -> MadeServer? {
        guard let kept = state.flatMap({ madeFor[placingKey(agent, database: $0.db)] }), kept.count == 2 else { return nil }
        return MadeServer(name: kept[0], address: kept[1])
    }
    /// nil takes the note away: the install that it was for starts.
    func noteMadeServer(_ server: MadeServer?, for agent: String) {
        guard let database = state?.db else { return }
        madeFor[placingKey(agent, database: database)] = server.map { [$0.name, $0.address] }
    }
    /// An agent with no server goes on the list, and one that runs leaves it. One that has its server needs no joined
    /// server, no chosen provider and no made server any more.
    func notePlacing(_ fresh: HubState) {
        // The reading that has the manager under its new name, and no more under its old one (`noteRename`).
        if let renamed = renamedManager, let now = renamed.follow(hub: hub, reading: fresh) {
            shown.renamed(from: renamed.was, to: now)       // a chat that `setup_show` opened stays not read
            if let page = Self.renamed(destination, was: renamed.was, now: now) {
                keepsDetail = true; destination = page; keepsDetail = false
            }
            renamedManager = nil
        }
        guard fresh.ui_features?.contains(AgentSetupFlow.serverFeature) == true else { return }
        for agent in fresh.agents {
            let key = placingKey(agent.name, database: fresh.db)
            if !agent.placed, !unplaced.contains(key) { unplaced.insert(key) }
            if AgentSetupFlow.runs(agent), unplaced.contains(key) { unplaced.remove(key) }
            if agent.placed, joinedFor[key] != nil { joinedFor[key] = nil }
            if agent.placed, providerFor[key] != nil { providerFor[key] = nil }
            if agent.placed, madeFor[key] != nil { madeFor[key] = nil }
        }
    }
}
