import FleetCore
import Foundation

/// **The rules of Add server's press, out of the page** (F3 of the owner's feedback of 22 November 2026, piece 2). The
/// store holds it (`FleetStore.addServer`). Nothing of it shows on the screen.
///
/// The rules, each as the page had it:
///   - **One press asks the hub first, and then makes the server that was pressed, or nothing** (`press`, the one way to
///     the build). A hub that does not answer makes nothing: the install needs a join line from the hub right after the
///     build (the owner's report of 14 November 2026: a server was made and paid for, and its install could not start).
///     A model whose choice changed while the hub was asked makes nothing either. Whether the page still shows that
///     choice is the page's own answer (`goesOn`).
///   - **This Mac keeps the name of each server that it made for its hub** (`MadeServers`; the build keeps its own
///     `BuildRecord`), and its install starts only while the store still shows that hub (`make`).
///   - **An install names the agent that it is for** only when this call started it (`install`).
///   - **One build at a time** (`builds`, the one build model of Add server), whose stage goes to `setup_diagnosis` from
///     the app's start.
@MainActor
final class AddServerEngine {
    /// **The one model of Add server's build**: it goes on while other pages show, a second press waits for it, and
    /// Add server's page opens on it again (`AddServerView.opened`). One for the app, as the page's own was.
    static let cloud = FleetCloudModel()
    /// A provider makes a server for Add server now: nothing may cover that work as if the setup stood still.
    static var builds: Bool { cloud.stage == .making || cloud.stage == .joining }

    private weak var store: FleetStore?
    /// The build model of this engine: Add server's own, or a test's.
    private let model: FleetCloudModel

    init(store: FleetStore, model: FleetCloudModel? = nil) {
        self.store = store
        self.model = model ?? AddServerEngine.cloud
        // The facts of `setup_diagnosis` (`add_server_build`), at each change of the model's stage, from now on.
        self.model.onState = SetupChannel.reports(to: store, \.addServerBuild)
    }

    /// **One press of "Make the server"**, with the offer that the model's choice shows: the hub's answer first, and the
    /// build only after it.
    ///   - A hub that does not answer, and a store with no hub, make nothing. Why the hub did not answer stands over the
    ///     press, unless the press was ended meanwhile.
    ///   - `heard` gets the hub's list.
    ///   - The choice must still be the one that was pressed: the same list, provider and offer, and "New server".
    ///   - A press that was cancelled meanwhile makes nothing: the press is the page's own task, which ends when the page
    ///     closes.
    ///   - `goesOn`, asked last, is the page's own answer: no when it does not show the choice any more, and no when the
    ///     hub's list came only now and shows a server that the fleet can take again.
    func press(heard: (ServerList) -> Void, goesOn: () -> Bool, then install: @escaping (InstallTarget) -> Void) async {
        guard let provider = model.provider, let offer = model.offer, model.chosen == nil else { return }
        model.stop(nil)
        let listing = model.listing
        switch await askHub() {
        case .noHub:
            return
        case .silent(let words):
            if !Task.isCancelled { model.stop(words) }
        case .list(let list):
            heard(list)
            guard !Task.isCancelled, model.listing == listing, model.provider == provider, model.offer == offer,
                  model.chosen == nil, goesOn() else { return }
            make(then: install)
        }
    }

    /// What the hub said when it was asked before a server is made.
    private enum HubAnswer {
        case list(ServerList)
        /// The store has no database of a hub: nothing is asked and nothing is made.
        case noHub
        /// The hub did not answer, with the words of the window's own notice.
        case silent(String)
    }

    /// **The hub's list, read now**, before anything is made. A hub that took the owner's own write since the store's
    /// state has a new generation: one more read of the state, then the same question.
    private func askHub() async -> HubAnswer {
        guard let store else { return .noHub }
        for attempt in 0..<2 {
            guard let database = store.state?.db else { return .noHub }
            do {
                return .list(try await HubClient().servers(hub: store.hub, database: database))
            } catch let error as HubError where error.conflict && attempt == 0 {
                await store.refresh()
            } catch {
                return .silent(HubReach.words(error, hub: store.hub).says)
            }
        }
        return .noHub
    }

    /// **The build of the model's choice**, for the store's hub now: the install starts once the server is on the private
    /// network, and only while the store still shows that hub: a fleet that this Mac went to meanwhile gets no server of
    /// this one.
    private func make(then install: @escaping (InstallTarget) -> Void) {
        guard let store else { return }
        let fleet = store.hub
        model.makeNew(for: fleet, made: { [weak store] name, id in
            MadeServers.note(name, id: id, hub: fleet)
            // Signed on this Mac at once, for the hub that it was made for, also when the store went to another fleet
            // meanwhile; the round that sends it runs only while the store shows that hub.
            if id != nil, let store { store.serverStatements.forHub(fleet).keepFresh(store: store) }
        }, then: { [weak store] target in if store?.hub == fleet { install(target) } })
    }

    /// **The install of a server**, at the address, user, port and key that a check proved or that a build gave, with
    /// the password of its `sudo` when that asks for one: the model of the store's hub runs it. A hub from before
    /// `server_names` takes a name that the fleet does not have (`taken`). `proven`: the server of the provider's list
    /// that the install goes to ("Use this server"). `forAgent`: the agent that the install is for, named only for an
    /// install that this call started.
    func install(_ target: InstallTarget, sudo: PasswordOnce.Password? = nil, taken: [String], forAgent: String?,
                 proven: (provider: CloudProvider, id: String)?) {
        guard let store else { return }
        let model = store.installModel()
        if Servers.asksName(store.state?.ui_features), Servers.nameProblem(model.name, taken: taken) != nil {
            model.name = Servers.suggestedName(taken: taken)
        }
        model.use(target, sudo: sudo)
        model.provenServer = proven
        // Only a start that this call began names its agent: a start that the model refused keeps the earlier
        // install's end, and its agent with it.
        if model.installMachine(store: store) { model.forAgent = forAgent }
    }

    /// **Add agent's New server opened the wizard** (`AddServerView.fromAddAgent`): the page before it was Add agent,
    /// or the install that the wizard follows is the one that it started for the new agent that Add agent named
    /// (`MachineInstallModel.forAgent`). The page history is the store's and moves while an install runs, so a page
    /// that is made again during that install still goes on to Add agent at its end. An agent's own setup
    /// (`placing`) never does.
    static func fromAddAgent(placing: Bool, cameFromAddAgent: Bool, installFor: String?, newAgent: String?) -> Bool {
        guard !placing else { return false }
        return cameFromAddAgent || (newAgent != nil && installFor == newAgent)
    }

    /// **The fleet's servers whose install this Mac saw end**, by name in lower case: the address that the install
    /// reached is the address that the hub has for the server now (`InstallEnds`). A new server that took the name of
    /// a removed one has another address, and is not one of them. With the hub's mark of another client's install
    /// (F17's SP1), at the address that the hub has now too.
    static func finished(_ list: ServerList?, ended: [String: String]) -> Set<String> {
        InstallEnds.finished(list?.servers ?? [], ended: ended)
    }

    /// The servers of an account's list that this Mac made for this hub, by name in lower case (`MadeServers.holds`),
    /// and never the fleet's own VPS, which a first run keeps in the same record since "Start again".
    static func made(_ existing: [CloudExisting], kept: [String: String], hub: URL) -> Set<String> {
        Set(ours(existing, kept: kept, hub: hub).map { $0.name.lowercased() })
    }

    /// **The same servers by the provider's own id** (`CloudExisting.reuse`'s `madeIDs`): DigitalOcean, Vultr and Akamai
    /// let two servers of an account have one name, and another fleet's server of the name of one that this Mac made
    /// is no server of this fleet.
    static func madeIDs(_ existing: [CloudExisting], kept: [String: String], hub: URL) -> Set<String> {
        Set(ours(existing, kept: kept, hub: hub).map(\.id))
    }

    private static func ours(_ existing: [CloudExisting], kept: [String: String], hub: URL) -> [CloudExisting] {
        let hubs = MadeServers.hubsOwn(hub: hub, builds: BuildRecords.shared.all())
        return existing.filter { MadeServers.holds($0, in: kept) && !hubs.contains($0.id) }
    }
}

/// **Where Add server's wizard stands, as one value** (`AddServerView`): its page, the page that its install page came
/// from, and the join line of Install by hand, which only the install page holds. Its transitions are the only writes,
/// so Back from the install goes where the install began, and a line that its page left is read no more: the page's
/// reads go back to their slow pace (`AddServerView.poll`).
struct AddServerFlow {
    /// `machine` is the first run's three cards for a VPS, and `key`, `token` and `vps` are the first run's pages after
    /// them. `again` is "Start again", from the link under the two cards of the manager's server page
    /// (`StartAgainModel`).
    enum Page: Equatable { case ways, ai, opening, machine, install, key(CloudProvider), token(CloudProvider), vps, again }

    private(set) var page = Page.ways
    /// Where Back from the install page goes: the first page when the install began there (an agent's own server that
    /// the first run made, or an install that the wizard opened on), else the page of the machine.
    private(set) var installFrom = Page.machine
    /// The line that Install by hand made, while its install page shows.
    private(set) var line: JoinCode?
    /// The last line that Install by hand made on this page: kept after Back so the slow poll still sees that server
    /// join and clears its vault removal mark (`AddServerView.poll`), while `line` clears so the fast 3 s poll ends.
    private(set) var watching: JoinCode?
    /// The line's Copy was pressed.
    var copied = false

    /// To another page. The install page keeps where it came from; a page that leaves it clears the shown `line`
    /// (slowing the poll back to 15 s) while `watching` keeps following the line for its join.
    mutating func go(_ next: Page) {
        guard next != page else { return }
        if next == .install {
            installFrom = page == .ways ? .ways : .machine
        } else if page == .install {
            line = nil; copied = false
        }
        page = next
    }

    /// Install by hand made its line: the install page shows it.
    mutating func show(_ line: JoinCode) {
        self.line = line; self.watching = line; copied = false
        go(.install)
    }

    /// New line, under a line that expired or that a newer one replaced: its form again.
    mutating func newLine() {
        line = nil; copied = false
        go(.machine)
    }

    /// The page before this one. `mac`: the way is a Mac's; `asksAI`: its AI has a page of its own.
    func previous(mac: Bool, asksAI: Bool) -> Page {
        switch page {
        case .install: installFrom
        case .machine: mac ? .opening : .ways
        case .opening: asksAI ? .ai : .ways
        case .key, .token, .vps: .machine
        case .ways, .ai, .again: .ways
        }
    }
}
