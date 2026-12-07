import AppKit
import FleetCore
import SwiftUI

/// The connected apps of Settings › Servers (hub feature `connected_apps`; the owner's yes of 12 November 2026 to the
/// picture): under "Your devices", two groups of the page. "Connected apps": one row for each open connection, with its
/// mark, its name, its level and its last use, and Revoke behind one confirmation in the same row. "Connect an app":
/// the hub's public MCP address with a copy mark, a choice of Read or Act with Read chosen, and a one-time code.
///
/// **Nothing else**, apart from Turn off on the heading of "Connect an app", with its confirmation and its failure row in
/// that card (the owner's yes of 13 November 2026 to the pictures 2e and 2f; the run is `ConnectSwitchModel`). While a
/// read fails or no app is connected, the group draws nothing: no heading, no empty card, no failure row and no line. A
/// hub without the feature, or one that refuses `/ui/connect`, shows no group at all. Turn on, its wait and its failure
/// row are the group of `ConnectAppOffer`, while the hub names `connect_offer`.
///
/// **One code for each time that the group comes on screen** (the decision of the review, 12 November 2026): the page
/// makes it when it opens, and keeps it until it is used or ends; then it makes a new one while the app is in front, and
/// also when the owner changes the choice (`keepCode`). The code is in this page's state only: never in a note, a file,
/// a log or the pasteboard.
@MainActor @Observable final class ConnectedAppsModel {
    /// A code of this page, with the connections that were open when the hub made it: a connection that is not one of
    /// them came with this code, so the code is used.
    struct MadeConnectCode: Equatable {
        let code: String
        let level: String
        let expires: Double
        let known: Set<Int>
    }

    /// The visit: what the page read, its code, its confirmations and its choice (`ConnectVisit`).
    private(set) var visit = ConnectVisit()
    /// A write of this page is on its way: its buttons go until it is answered.
    private(set) var busy = false
    /// The hub and the generation that this page reads. A change of either starts the visit again.
    private var reads: (hub: URL, database: String)?
    private static let mostShortRounds = 10

    /// The last answer of `GET /ui/connect`, or nil while none came or after a read that the hub refused. After a read
    /// that got no answer it stays, as the last reading (`isOld`).
    var state: ConnectState? { visit.state }
    /// **The last reading** (the owner's yes of 13 November 2026, "Yes, add it"): a read got no answer since `state`
    /// came, so the groups keep their rows under the line "Last reading …", as "Your devices" does, with no button and
    /// no code, and this page asks the hub for no code. A read that answers ends it.
    var isOld: Bool { visit.isOld }
    /// The hub's time when `state` came.
    var readAt: Double? { visit.readAt }
    /// The level of the next code. Read when the page opens.
    var level: String { visit.level }
    /// The code that this page made, while it works.
    var made: MadeConnectCode? { visit.made }
    /// The code of this visit ended or was used, or a new one was refused: the group stays, its box shows nothing, and
    /// a new code comes when the app is active (in front) again.
    var waits: Bool { if case .waits = visit.code { true } else { false } }
    /// The connection whose Revoke waits for the second click. Turn off's confirmation stays open beside it.
    var confirming: Int? {
        get { visit.confirmingRevoke }
        set { update { visit in if let id = newValue { visit.confirm(.revoke(id)) } else { visit.closeRevoke() } } }
    }
    /// Turn off waits for its second click, in the card of "Connect an app". A Revoke's confirmation stays open beside it.
    var confirmingOff: Bool {
        get { visit.confirmingOff }
        set { update { visit in if newValue { visit.confirm(.turnOff) } else { visit.closeTurnOff() } } }
    }

    var connections: [AppConnection] { state?.connections ?? [] }
    /// The group "Connected apps" has rows.
    var showsConnected: Bool { !connections.isEmpty }
    /// The group "Connect an app": the feature is on, the hub knows its address, and a code works or waits for the app
    /// to come to the front.
    func showsConnect(now: Double) -> Bool {
        state?.on == true && state?.address != nil && (code(now: now) != nil || waits || (isOld && made != nil))
    }
    /// The code to show: one that works on the hub's clock. None on a last reading: the hub's clock stands still
    /// then, and a code that the hub ended meanwhile would show as one that works.
    func code(now: Double) -> MadeConnectCode? { isOld ? nil : made.flatMap { $0.expires > now ? $0 : nil } }
    func draws(now: Double) -> Bool { showsConnected || showsConnect(now: now) }

    /// One change of the visit, kept only when it changes something: a round that changes nothing draws nothing again.
    @discardableResult private func update<T>(_ change: (inout ConnectVisit) -> T) -> T {
        var next = visit
        let result = change(&next)
        if next != visit { visit = next }
        return result
    }

    /// The page's loop while it shows: the state every 15 seconds (sooner when the hub's live changes wake the store),
    /// and a new code when the old one was used or ended. Nothing runs on a hub that names neither `connected_apps` nor
    /// `connect_offer`; a hub that names only `connect_offer` is read for Turn on and its wait (`ConnectGate.show`), and
    /// gets no code.
    func run(store: FleetStore) async {
        let features = store.state?.ui_features ?? []
        guard features.contains(ConnectedApps.feature) || features.contains(ConnectedApps.offer),
              let database = store.state?.db else {
            reset(); return
        }
        if reads?.hub != store.hub || reads?.database != database { reset() }
        reads = (store.hub, database)
        while !Task.isCancelled {
            await read(store: store)
            let serves = store.state?.ui_features?.contains(ConnectedApps.feature) == true
            if state?.on == false {
                // A Turn off ends each open code on the hub: the code of this visit is none any more, and a Turn on
                // in the same visit asks for a new one, at Read again, as a page that opens does (a real window, 13
                // November 2026: after Act, a Turn off and a Turn on, each new code was an Act code). And a
                // confirmation of Turn off that stood open has nothing left to confirm.
                update { $0.turnedOff() }
            } else if serves, !isOld {
                await keepCode(store: store, active: NSApplication.shared.isActive)
            }
            // The first code of this visit is still owed, because the hub took no write in this round (a start on a
            // saved reading): the round comes again soon while he is here, and nothing wakes it for that.
            // At most `mostShortRounds` such rounds in a visit: a write of his that the hub refused, or a storage
            // error, can keep the hub from taking a write for as long as he does nothing about it.
            let owed = serves && !isOld && state?.on == true && state?.address != nil && visit.code == .unasked
                && NSApplication.shared.isActive && visit.shortRounds < Self.mostShortRounds
            if owed { update { $0.shortRound() } }
            do { _ = try await store.nap(owed ? 2 : 15) } catch { return }
        }
    }

    /// The app came to the front: a code that ended meanwhile is replaced now, and a visit whose group came while the
    /// app was in the background gets its first code.
    func activated(store: FleetStore) async {
        guard reads != nil, isFor(store), !isOld else { return }
        await keepCode(store: store, active: true, activation: true)
    }

    /// He changed the choice: a new code at that level replaces the open one.
    func choose(_ level: String, store: FleetStore) async {
        // Not while the hub takes no write: the choice stays at the level of the code that shows.
        guard ConnectedApps.levels.contains(level), level != self.level, isFor(store), store.canWrite, !isOld else { return }
        update { $0.choose(level) }
        await makeCode(store: store)
    }

    /// Revoke, after its confirmation in the row.
    func revoke(_ connection: AppConnection, store: FleetStore) async {
        guard let reads, isFor(store), store.canWrite, !busy, !isOld else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await HubClient().connectRevoke(hub: reads.hub, database: reads.database, client: store.installation,
                                                    id: connection.id)
        } catch {
            // No line for a refusal (it is not in what he approved): the row stays while the hub keeps it open.
        }
        if confirming == connection.id { confirming = nil }
        await read(store: store)
    }

    func isFor(_ store: FleetStore) -> Bool { reads?.hub == store.hub && reads?.database == store.state?.db }

    /// **A turn of this Mac ended**: what a last reading says of the feature is no longer what the hub holds, so it
    /// goes, and the page shows nothing of the connected apps until a read answers, as a new visit does: its code and its
    /// choice too, which the turn ended on the hub. After a Turn off that ended while the read got no answer, the reading
    /// still said on, and the page said "Turning on…" for as long as the route gave no answer (a real window, 13 November
    /// 2026).
    func turnEnded() {
        guard isOld else { return }
        update { $0.restart() }
    }

    private func reset() {
        reads = nil
        update { $0.restart() }
    }

    private func read(store: FleetStore) async {
        guard let reads, isFor(store) else { return }
        do {
            let fresh = try await HubClient().connectState(hub: reads.hub, database: reads.database)
            guard isFor(store) else { return }
            update { $0.answered(fresh, at: store.state?.time ?? Date().timeIntervalSince1970) }
        } catch {
            // The page's task ended with the read on its way: that says nothing about the hub, and the task that
            // comes after it reads again. Taking the state away here made the groups go for a moment.
            if Task.isCancelled { return }
            guard isFor(store) else { return }
            // No answer: what was read stays as the last reading, with its line and no button, and no confirmation
            // stays open on it. A hub without the route, a 409, an answer that this app cannot read, or no answer
            // before a first reading: nothing of it shows, and no confirmation either. The next round reads again.
            update { $0.unanswered(keepsReading: ConnectedApps.keepsReading(after: error)) }
        }
    }

    /// **No new code while he is not there** (the review, 12 November 2026): a code only when the group comes on
    /// screen while the app is active, when he changes the choice (`choose`), and when a code ended or was used while
    /// the app is active. A code that ended while the app is in the background goes from the box, and the next one
    /// comes when the app is active again (`activated`); so does the first code of a group that came in the
    /// background, and one that the hub refused. A box that waits because no request could go (`unsent`: the hub took
    /// no write at that moment) asks in the next round while he is here, so that it is not empty for the rest of the
    /// visit. Each code is a write to the hub.
    private func keepCode(store: FleetStore, active: Bool, activation: Bool = false) async {
        guard let state, state.on, state.address != nil else { return }
        let now = store.state?.time ?? Date().timeIntervalSince1970
        switch visit.code {
        case .shows(let made):
            if made.expires > now, Set(state.connections.map(\.id)).isSubset(of: made.known) { return }
            update { $0.codeEnded() }
            if active { await makeCode(store: store) }
        case .unasked:
            // Not while the hub takes no write (the store's first reading of a start is a saved one): the request would
            // go nowhere, and this visit would get no code and so no group at all. The next round asks. And not while
            // the app is in the background: the first code is a write too.
            guard store.canWrite, active else { return }
            update { $0.askFirst() }
            await makeCode(store: store)
        case .waits(let unsent):
            if activation || (active && unsent) { await makeCode(store: store) }
        case .asking:
            return
        }
    }

    /// One code at a time: a choice that changes while a code is on its way makes one more after it. **A request is its
    /// visit's** (`ConnectVisit.Request`): a request of a visit before (another hub, a turn that ended) that still waits
    /// for its answer holds no new visit back, and its answer changes nothing of it.
    private func makeCode(store: FleetStore) async {
        guard !isOld else { update { $0.abandonFirst() }; return }      // no code is asked for on a last reading
        guard let mine = update({ $0.beginRequest() }) else { return }
        defer { update { $0.endRequest(mine) } }
        repeat {
            guard mine == visit.number, let reads, isFor(store), let state, state.on else { return }
            // The hub takes no write now: the box waits, so that this visit never stays with no code and no wait.
            guard store.canWrite else {
                update { $0.unsent() }
                return
            }
            update { $0.sending() }
            let level = self.level
            let known = Set(state.connections.map(\.id))
            // The hub and the generation that this request is for: its answer counts only while the page reads them.
            let hub = reads.hub, database = reads.database, client = store.installation
            do {
                // In a task of its own: the page's task starts again when the hub begins to serve the feature and
                // when a turn ends, and a request that ended with it left the box empty until the app came to the
                // front again, with a code on the hub that no page showed (a real window, 13 November 2026). The
                // write is sent either way, so its answer is kept.
                let answer = try await Task {
                    try await HubClient().connectCode(hub: hub, database: database, client: client, level: level)
                }.value
                // The page reads another hub or generation since (the request does not end with the page's task):
                // this answer is not for it.
                guard mine == visit.number, isFor(store) else { return }
                let made = answer.code.map { code in
                    MadeConnectCode(code: code, level: answer.level, expires: answer.expires, known: known)
                }
                update { $0.received(made) }
            } catch {
                // The open code on the hub is the one that this page shows, so the choice goes back to its level.
                // With no code, the box waits for the app's next return to the front.
                guard mine == visit.number, isFor(store) else { return }
                update { $0.failed(level: level) }
            }
        } while update({ $0.again(mine) })
    }
}

/// **One visit of the connected apps' groups**: what the page read, the visit's one-time code, the confirmations that are
/// open, the choice of level and the code request on its way, as one value with its transitions. Every way to
/// start again (another hub or generation, a turn that ended on a last reading) is one `restart`, and a Turn off one
/// `turnedOff`, so no path keeps a part of a visit before.
struct ConnectVisit: Equatable {
    typealias MadeCode = ConnectedAppsModel.MadeConnectCode

    enum Reading: Equatable {
        case none
        /// The last answer of `GET /ui/connect`, and the hub's time when it came. `old`: a read got no answer since.
        case read(ConnectState, at: Double, old: Bool)
    }

    enum Code: Equatable {
        /// The first code of this visit is not asked yet.
        case unasked
        /// The first code of this visit is on its way: no group until it comes.
        case asking
        case shows(MadeCode)
        /// The code ended or was used, or a new one was refused: the box shows nothing, and a new code comes when the
        /// app is active again. `unsent`: no request could go (the hub took no write), so the next round asks while he
        /// is here.
        case waits(unsent: Bool)
    }

    enum Confirmation: Equatable {
        case revoke(Int)
        case turnOff
    }

    /// The code request on its way: of which visit, and whether one more goes after it (a choice changed meanwhile).
    struct Request: Equatable {
        let visit: Int
        var again: Bool
    }

    private(set) var reading = Reading.none
    private(set) var code = Code.unasked
    /// The connection whose Revoke waits for its second click, in its row of "Connected apps".
    private(set) var confirmingRevoke: Int?
    /// Turn off waits for its second click, in the card of "Connect an app". Each group has its own confirmation, so the
    /// two can be open at the same time.
    private(set) var confirmingOff = false
    private(set) var level = "read"
    /// The short rounds of this visit while its first code was owed: a count, so that a hub that takes no write for long
    /// is read at the usual pace again.
    private(set) var shortRounds = 0
    /// The number of this visit: each `restart` gives a new one.
    private(set) var number = 0
    private(set) var request: Request?

    var state: ConnectState? { if case .read(let state, _, _) = reading { state } else { nil } }
    var isOld: Bool { if case .read(_, _, true) = reading { true } else { false } }
    var readAt: Double? { if case .read(_, let at, _) = reading { at } else { nil } }
    var made: MadeCode? { if case .shows(let made) = code { made } else { nil } }

    /// A new visit: nothing read, no code, no confirmation, Read; a request of the visit before answers into nothing.
    mutating func restart() {
        self = ConnectVisit(number: number + 1)
    }

    private init(number: Int) { self.number = number }
    init() {}

    /// A read answered: the reading is current, and a Revoke whose connection is gone has nothing left to confirm.
    mutating func answered(_ state: ConnectState, at: Double) {
        reading = .read(state, at: at, old: false)
        if let id = confirmingRevoke, !state.connections.contains(where: { $0.id == id }) { confirmingRevoke = nil }
    }

    /// A read failed: with no answer, what was read stays as the last reading; else nothing of it shows. No
    /// confirmation stays open either way.
    mutating func unanswered(keepsReading: Bool) {
        confirmingRevoke = nil
        confirmingOff = false
        if keepsReading, case .read(let state, let at, _) = reading {
            reading = .read(state, at: at, old: true)
        } else {
            reading = .none
        }
    }

    /// The hub says off: each open code ended there, the next Turn on asks for a new one at Read, and Turn off has
    /// nothing left to confirm.
    mutating func turnedOff() {
        code = .unasked
        level = "read"
        confirmingOff = false
    }

    /// Opens `confirmation`: a Revoke's in the place of another Revoke's; the other group's confirmation stays.
    mutating func confirm(_ confirmation: Confirmation) {
        switch confirmation {
        case .revoke(let id): confirmingRevoke = id
        case .turnOff: confirmingOff = true
        }
    }
    /// Cancel of a Revoke's confirmation.
    mutating func closeRevoke() { confirmingRevoke = nil }
    /// Cancel of Turn off's confirmation.
    mutating func closeTurnOff() { confirmingOff = false }

    mutating func choose(_ level: String) { self.level = level }
    mutating func shortRound() { shortRounds += 1 }

    /// The code that showed ended or was used: the box waits.
    mutating func codeEnded() { if case .shows = code { code = .waits(unsent: false) } }
    /// The first code goes.
    mutating func askFirst() { if code == .unasked { code = .asking } }
    /// The first code did not go: the next round asks again.
    mutating func abandonFirst() { if code == .asking { code = .unasked } }

    /// A code request of this visit: its visit's number, or nil when one is on its way already (one more goes after it).
    mutating func beginRequest() -> Int? {
        if request?.visit == number {
            request?.again = true
            return nil
        }
        request = Request(visit: number, again: false)
        return number
    }

    /// One more request of visit `mine` goes after the one that ended.
    mutating func again(_ mine: Int) -> Bool {
        guard request?.visit == mine, request?.again == true else { return false }
        request?.again = false
        return true
    }

    /// Visit `mine`'s request ended: a first code that it did not bring is asked again.
    mutating func endRequest(_ mine: Int) {
        guard request?.visit == mine else { return }
        request = nil
        abandonFirst()
    }

    /// The hub takes no write: no request went, and the box waits for the next round.
    mutating func unsent() { if made == nil { code = .waits(unsent: true) } }
    /// A request goes.
    mutating func sending() { if code == .waits(unsent: true) { code = .waits(unsent: false) } }

    /// The hub's answer: its code, or none.
    mutating func received(_ made: MadeCode?) { code = made.map { .shows($0) } ?? .waits(unsent: false) }

    /// The request of `level` failed: the code that shows stays, and the choice goes back to its level unless one more
    /// request goes; with no code, the box waits.
    mutating func failed(level: String) {
        if let made {
            if made.level != level, request?.again != true { self.level = made.level }
        } else {
            code = .waits(unsent: false)
        }
    }
}

/// The two groups, drawn only while one of them has something to show (`ConnectedAppsModel.draws`), so that the page
/// gets no empty block.
struct ConnectedAppsGroups: View {
    @Bindable var model: ConnectedAppsModel
    /// The hub's time of the last state.
    let now: Double
    /// The hub takes a write now, and the page reads this hub: else no Revoke and no choice.
    let canAct: Bool
    let choose: (String) -> Void
    let revoke: (AppConnection) -> Void
    /// Turn off (the build specification of the MCP address, section 7, "Off"; the owner's yes of 13 November 2026 to
    /// the pictures 2e and 2f), behind one confirmation in the card. Nil: no Turn off now (a step runs).
    var turnOff: (() -> Void)?
    /// A Turn off runs and the hub still serves the feature: "Turning off…" stands where Turn off stood.
    var turningOff = false
    /// A Turn off that stopped while the hub still serves the feature: its row stands first in the card.
    var offStop: ConnectStop?
    /// Report a problem, for a Turn off that stopped on work that the machine needs.
    var report: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: FleetSpace.block) {
            if model.showsConnected {
                FormSection("Connected apps") {
                    ForEach(model.connections) { row($0) }
                }
            }
            if model.showsConnect(now: now), let address = model.state?.address {
                FormSection("Connect an app") {
                    // A Turn off that stopped, then the confirmation, under the heading's Turn off that opened it.
                    if let offStop, let turnOff {
                        ConnectStopRow(title: String(l10n: "Connected apps did not turn off"), stop: offStop,
                                       canAct: canAct && !model.busy, tryAgain: turnOff, report: report)
                    } else if model.confirmingOff, let turnOff {
                        ConnectAppTurnOff(canAct: canAct && !model.busy, cancel: { model.confirmingOff = false },
                                          turnOff: { model.confirmingOff = false; turnOff() })
                    }
                    addressRow(address)
                    levelRow
                    codeRow(model.code(now: now))
                } accessory: {
                    // On the group's own heading, as Add device is on its own: only while it can act, never grey.
                    if turningOff {
                        LoadingLine(String(l10n: "Turning off…"), waits: false).fixedSize()
                    } else if turnOff != nil, canAct, !model.busy, !model.confirmingOff, offStop == nil {
                        // No confirmation while no app is connected, and words that name what stops (the owner's two
                        // yeses of 13 November 2026: nothing would stop, and "Turn off" alone did not say what).
                        Button("Turn off connected apps") {
                            if !ConnectGate.asksBeforeTurnOff(model.state), let turnOff { turnOff() } else { model.confirmingOff = true }
                        }
                        .buttonStyle(FleetOutlineButtonStyle())
                        .accessibilityIdentifier("connect-turn-off")
                    }
                }
            }
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
    }

    // MARK: Connected apps

    /// One connection: its mark in the tile of a device's row, so that its name stands in a device name's column; its
    /// name over its level and its last use, and Revoke at the right. The confirmation opens in the row itself, as
    /// Remove of a device does.
    private func row(_ connection: AppConnection) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                IconTile(symbol: "powerplug")
                VStack(alignment: .leading, spacing: 3) {
                    Text(connection.name).font(FormMetrics.title).foregroundStyle(FleetStyle.text)
                    Text(ConnectedApps.detail(connection, now: now)).font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.muted)
                }
                Spacer(minLength: 12)
                // Only while it can act, never grey: not while the confirmation is open or a write is on its way.
                if canAct, !model.busy, model.confirming != connection.id {
                    Button("Revoke") { model.confirming = connection.id }
                        .buttonStyle(FleetOutlineButtonStyle())
                        .accessibilityIdentifier("connected-app-revoke-\(connection.id)")
                }
            }
            if model.confirming == connection.id { confirmation(connection) }
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 10).frame(minHeight: FormMetrics.twoLineRow)
        .accessibilityElement(children: .contain).accessibilityIdentifier("connected-app-\(connection.id)")
    }

    /// Revoke, behind one confirmation in the row, in the words of Remove's confirmation of a device.
    private func confirmation(_ connection: AppConnection) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(IconMetrics.symbol(13)).foregroundStyle(.orange)
            Text("Its key stops working at once. \(connection.name) comes back only with a new code.")
                .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Cancel") { model.confirming = nil }.buttonStyle(FleetOutlineButtonStyle())
                .accessibilityIdentifier("connected-app-revoke-cancel")
            if canAct, !model.busy {
                Button("Revoke") { revoke(connection) }.buttonStyle(FleetDangerButtonStyle())
                    .accessibilityIdentifier("connected-app-revoke-confirm")
            }
        }
    }

    // MARK: Connect an app

    /// The hub's public MCP address, monospaced as a name in code on a row, and its copy mark.
    private func addressRow(_ address: String) -> some View {
        HStack(spacing: 12) {
            Text(address).font(FormMetrics.text.monospaced()).foregroundStyle(FleetStyle.text)
                .textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("connect-address")
            Spacer(minLength: 12)
            IconButton(symbol: "doc.on.doc", words: String(l10n: "Copy")) { copyMessage(address) }
                .accessibilityIdentifier("connect-copy")
        }
        .padding(.horizontal, FormMetrics.rowInset).frame(minHeight: FormMetrics.row)
    }

    /// Read or Act, Read chosen when the page opens. A new choice makes a new code; while the hub takes no write, a
    /// click changes nothing.
    private var levelRow: some View {
        HStack {
            FleetSegmented("Level", selection: Binding(get: { model.level }, set: { choose($0) }),
                           options: ConnectedApps.levels.map { FleetOption($0, ConnectedApps.levelWord($0)) })
                .fixedSize()
                .accessibilityIdentifier("connect-level")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, FormMetrics.rowInset).frame(minHeight: FormMetrics.row)
    }

    /// The code in the style of a device's code: large, on one line, in its inner box, as the hub gives it. No words
    /// with it. While a new code waits for the app to come to the front, the box keeps its height and shows nothing.
    private func codeRow(_ made: ConnectedAppsModel.MadeConnectCode?) -> some View {
        Text(made?.code ?? "ABCD-EFGH-JKLM").font(FormMetrics.oneTimeCode).foregroundStyle(FleetStyle.text)
            .textSelection(.enabled).fixedSize().opacity(made == nil ? 0 : 1).accessibilityHidden(made == nil)
            .accessibilityIdentifier("connect-code")
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(FleetStyle.canvas, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
            .overlay(RoundedRectangle(cornerRadius: FormMetrics.inner).strokeBorder(FleetStyle.line, lineWidth: 0.5))
            .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 12)
    }
}
