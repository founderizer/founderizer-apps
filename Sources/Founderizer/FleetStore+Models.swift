import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The models that the Mac's store keeps for each hub and agent: setups, checks, installs, the vault, keys and Settings.
extension FleetStore {
    /// A `founderizer://` link that macOS opened in this app.
    func openLink(_ url: URL) { claimFromLink.take(url, store: self) }

    /// **This Mac was never given a hub address**: the store reads the address of no hub (`HubClient.defaultAddress`),
    /// which never answers. A read of it fails as every read of a lost hub does, and the window says nothing about
    /// that failure (`FleetView.notices`): there is no hub to find yet.
    var hubIsUnset: Bool { HubClient.isUnset(hub) }
    /// The window's notice has nothing to say: the read that failed was a read of the address of no hub. An address
    /// that the owner typed in Settings and that is no hub address still gets its line.
    var quietAboutNoHub: Bool {
        guard hubIsUnset else { return false }
        if case .invalidAddress? = lastReadError as? HubError { return false }
        return true
    }
    struct AgentKey: Hashable { let hub: URL; let database: String?; let agent: String }
    func providerSetup(hub: URL, database: String?, agent: String) -> ProviderSetup {
        let key = AgentKey(hub: hub, database: database, agent: agent)
        if let setup = providerSetups[key] { return setup }
        let setup = ProviderSetup(); providerSetups[key] = setup
        return setup
    }
    func checksModel(machine: String, kind: MachineCheckout, linux: Bool = false) -> MachineChecksModel {
        let key = checksKey(machine)
        // The kind is the hub's own answer about that machine, and a later reading can settle it (a server whose
        // system no reading had yet). A kept model takes the newer answer; nothing else about it changes. So does
        // `linux` (`ServerEntry.reportsLinux`), which says whether a first host key at port 22 may be kept.
        if let model = checksModels[key] {
            if model.kind != kind { model.kind = kind }
            if model.linux != linux { model.linux = linux }
            return model
        }
        let model = MachineChecksModel(machine: machine, hub: hub, kind: kind, linux: linux)
        checksModels[key] = model
        return model
    }

    /// What one machine's checks hold in this launch, for Report a problem: the checklist its page shows, and whether
    /// a closer look of this launch read it (`MachineChecksModel.lookedNow`). A machine whose page made no model in
    /// this launch has neither.
    func look(machine: String) -> (checklist: VerifyChecklist?, lookedNow: Bool) {
        guard let model = checksModels[checksKey(machine)] else { return (nil, false) }
        return (model.checklist, model.lookedNow)
    }

    func checksKey(_ machine: String) -> String { "\(hub.absoluteString)|\(machine)" }

    /// **A server renamed in Tailscale keeps what this Mac knows of it** (`server_names`: the hub renames it in Fleet by
    /// itself, and its private address stays). The connection and the checks kept under its old name go to the name
    /// that a servers reading gives that address now, and its page, while it shows, follows it. A name's address is the
    /// one the reading before gave it, else the address its kept connection reaches: a checklist kept with no
    /// connection, for a name this launch did not read, stays under the old name, where nothing shows it.
    func followRenames(from before: ServerList?, to list: ServerList) {
        var known = InstallTargets.hosts(hub: hub)
        for server in before?.servers ?? [] { known[server.name] = server.address ?? "" }
        let after = Dictionary(list.servers.map { ($0.name, $0.address ?? "") }) { first, _ in first }
        let moves = Servers.renames(before: known, after: after)
        guard !moves.isEmpty else { return }
        for (old, new) in moves {
            InstallTargets.move(old, to: new, hub: hub)
            MachineChecks.move(old, to: new, hub: hub)
        }
        // A page of a server that took a new name: under its new name, in Back and Forward too, and no step of its own.
        history.rename { page in if case .server(let name) = page, let new = moves[name] { .server(new) } else { page } }
        if case .server(let shown) = destination, let new = moves[shown] {
            stepping = true; destination = .server(new); stepping = false
        }
    }

    func installModel() -> MachineInstallModel {
        if let model = installModels[hub] { return model }
        let model = MachineInstallModel()
        installModels[hub] = model
        return model
    }

    /// **A hub's install stays the install at the address it claimed** (the proof run of 5 November 2026). The claim
    /// moves this store to the new hub, where no install was kept, so the first run read an empty one there: "Your
    /// server" again, and it never went on. The install is kept under that address before the store goes to it, so no
    /// frame of the first run reads another one.
    func keepInstall(_ model: MachineInstallModel, at address: String) {
        guard let claimed = try? HubClient.address(address) else { return }
        installModels[claimed] = model
    }

    func vaultModel() -> CentralVaultModel {
        if let model = vaultModels[hub] { return model }
        let model = CentralVaultModel(hub: hub)
        vaultModels[hub] = model
        return model
    }

    func connectSwitch() -> ConnectSwitchModel {
        if let model = connectSwitches[hub] { return model }
        let model = ConnectSwitchModel(hub: hub)
        connectSwitches[hub] = model
        return model
    }

    func hubShare() -> HubShareModel {
        let database = state?.db ?? ""
        let key = "\(hub.absoluteString)|\(database)"
        if let model = hubShares[key] { return model }
        let model = HubShareModel(hub: hub, database: database)
        hubShares[key] = model
        return model
    }

    func keyModel() -> OwnerKeyModel {
        if let model = keyModels[hub] { return model }
        let model = OwnerKeyModel(hub: hub)
        keyModels[hub] = model
        return model
    }

    func settingsModel(agent: String) -> AgentSettingsModel {
        let key = AgentKey(hub: hub, database: state?.db, agent: agent)
        if let model = settingsModels[key] { return model }
        let model = AgentSettingsModel(agent: agent, hub: hub, database: state?.db ?? "")
        settingsModels[key] = model
        return model
    }
    /// After the connection goes to another hub or hub generation, no page has the Stop setup control of a provider
    /// setup, so its local installer stops, as it did when its view closed. Set up continues from its saved steps.
    /// The Settings of that generation go too.
    func endProviderSetups() {
        for setup in providerSetups.values where setup.session.running { Task { await setup.session.cancel() } }
        providerSetups = [:]
        settingsModels = [:]
    }
}
