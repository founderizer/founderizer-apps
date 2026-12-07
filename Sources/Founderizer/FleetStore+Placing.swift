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
    /// **The hub took a new name for this agent, which its Runs on asked** (`AgentSetupView`): its pages take the name, in
    /// Back and Forward too, with no step of their own, and the page that shows goes there only when it is one of the
    /// agent's, so a rename that ends after the owner went to another page leaves them there.
    func followRename(of was: String, to now: String) {
        shown.renamed(from: was, to: now)               // told before the page takes the name
        history.rename { Self.renamed($0, was: was, now: now) ?? $0 }
        if let page = Self.renamed(destination, was: was, now: now) {
            go(to: page, as: .stepped)
        }
    }
    /// **The setup takes the place of this agent's chat and of its Runs on** (`AgentSetupFlow.shows`).
    func setupShows(_ agent: String) -> Bool {
        AgentSetupFlow.shows(state?.agents.first { $0.name == agent }, features: state?.ui_features ?? [], placing: placing(agent))
    }
    /// **This agent's chat place shows as its detail page**: it is on a key or a model server whose hub reports no
    /// owner chat (`direct_chat != true`), and its setup does not show there. Grok Build runs an owner chat on Linux
    /// with Landlock (`hub.owner_chat`, `direct_chat == true`), so it opens on its chat rather than its detail page,
    /// while Gemini / OpenCode and servers without Landlock (`direct_chat == false`, or older hubs with `nil`) keep
    /// their detail page with no "Back to chat" (the live test's finding F4; the owner's "Yes, hide it" of 16 November
    /// 2026).
    func chatShowsDetail(_ agent: String) -> Bool {
        guard let found = state?.agents.first(where: { $0.name == agent }),
              found.modelProvider != nil, !setupShows(agent) else { return false }
        return found.direct_chat != true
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
    /// **Every note of an agent's first setup on the hub at `address` goes** (`forgetFleet`): the five kept tables
    /// (`unplaced`, `adding`, `joinedFor`, `providerFor`, `madeFor`), the managers named in this run, and the notes of
    /// memory only (`renamedManager`, `addedAgent`). The kept ones are written by their own `didSet`, so a value left
    /// here would come back to the disk with the next write: a provider chosen before Start again skipped that choice
    /// in the next setup of the same hub address and generation.
    func forgetPlacing(of address: String) {
        let bar = "\(address)|"
        unplaced = unplaced.filter { !$0.hasPrefix(bar) }
        adding = adding.filter { !$0.hasPrefix(bar) }
        joinedFor = joinedFor.filter { !$0.key.hasPrefix(bar) }
        providerFor = providerFor.filter { !$0.key.hasPrefix(bar) }
        madeFor = madeFor.filter { !$0.key.hasPrefix(bar) }
        namedManagers = namedManagers.filter { !$0.hasPrefix(bar) }
        forgetPlacingNotes()
    }

    /// The notes of memory only, which name no hub in their key: they go with every change of hub.
    func forgetPlacingNotes() {
        renamedManager = nil
        addedAgent = nil
    }
    /// An agent with no server goes on the list, and one that runs leaves it. One that has its server needs no joined
    /// server, no chosen provider and no made server any more.
    func notePlacing(_ fresh: HubState) {
        // The reading that has the manager under its new name, and no more under its old one (`noteRename`).
        if let renamed = renamedManager, let now = renamed.follow(hub: hub, reading: fresh) {
            shown.renamed(from: renamed.was, to: now)       // a chat that `setup_show` opened stays not read
            if let page = Self.renamed(destination, was: renamed.was, now: now) {
                go(to: page, as: .renamed)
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
