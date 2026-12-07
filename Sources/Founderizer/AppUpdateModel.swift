import AppKit
import FleetCore
import Observation
import SwiftUI
import notify

/// **Founderizer updates itself, without a press** (the owner, 22 October 2026: "do they get the latest updates,
/// improvements and bug fixes automatically? it must be like that!").
///
/// The fleet's own poll calls `tick` every few seconds, as it calls the copy keeper's. It reads the channel at the
/// start and every five minutes, one minute after a read that failed, when the owner comes back to the app, and at
/// once after the signal of a new build that the Mac that publishes the app posts (`AppUpdatePolicy`), and only while
/// the fleet's Automatic updates switch is on: one switch for the fleet and the Mac
/// that drives it. A read that fails changes nothing it knew: the build that waits still waits. An
/// offered build is put in place exactly as the sidebar's Update puts it — downloaded, checked against the signed manifest
/// and against Apple's signature of the running app, swapped — and the app then starts again, but only after the owner
/// has been away from it for two minutes with no request of his on its way (`AppUpdatePolicy`). Only a Developer ID
/// build updates itself: a development build made on this Mac is never swapped for a published one.
///
/// **Before any hub answered this Mac** (the first run; the owner's yes of 14 November 2026) it reads our channel as a
/// Mac that has just downloaded the app does, and a build goes in only while the setup's first page shows with no
/// install begun; from the claim of an install until he leaves the setup, none goes in (`AppUpdatePolicy.setupHolds`).
@MainActor @Observable
final class AppAutoUpdate {
    /// The build that installs itself the next time he is away from the app, or nil.
    private(set) var waiting: AppManifest?
    /// Why the last attempt stopped, for Settings › General › Updates. The next read tries again.
    private(set) var failure: String?
    /// The last read that reached the channel.
    private(set) var known: AppUpdateReading?
    /// The reads of the channel in a row (`Reads`): General says that they fail only after long.
    private(set) var reads = Reads.reaching
    /// Since when every read has failed, or nil while they reach the channel.
    var failingSince: Date? { reads.since }
    @ObservationIgnored private var awaySince: Date?
    /// **What asks for the next read at once** (`Nudge`), since the last read began.
    @ObservationIgnored private var nudges: Set<Nudge> = []
    /// When the last timed read began, and the place that it asked (`Schedule`).
    @ObservationIgnored private(set) var schedule = Schedule()
    /// What runs now (`Work`): one read or one install at a time.
    @ObservationIgnored private(set) var work = Work.idle
    /// The presses and reads that wait for their turn (`take`), resumed when the work that runs ends (`give`).
    @ObservationIgnored private var turns: [CheckedContinuation<Void, Never>] = []
    /// How many of them have not begun yet: the timed path begins nothing before them (`tick`).
    @ObservationIgnored private var takers = 0
    @ObservationIgnored private let signal = Signal()
    @ObservationIgnored private var automatic = false
    @ObservationIgnored private let running = AppVersion.running
    @ObservationIgnored private let installer = AppUpdateInstaller()
    /// **The build that waited when the app last quit** (`WaitingBuild`, kept with the fleet's reading; review B, round 3
    /// of 30 October 2026): the Update row draws from it in the launch's first frame, while it is newer than the build
    /// that runs, until this launch's own read decides what waits. **A read that fails takes it away** (`KeptReading`,
    /// as the kept health and releases; review B, round 5): the Updates page that the row opened drew only this
    /// launch's reading (`known`), so the row stood for a build that the page did not show.
    private(set) var keptWaiting = KeptReading<WaitingBuild>()
    /// **The setup's first page shows, and no install of it began** (`FirstRunView`, `AppUpdatePolicy.setupHolds`): before
    /// any hub answered, the only time a build goes in by itself.
    @ObservationIgnored var setupAtRest = false
    /// **Each read of our channel, for the day's error report** (W17, `AppHealth.update`): what the last one that reached
    /// it said, and since when reads fail. A failed install is kept apart, with its build (`AppUpdateTries`).
    @ObservationIgnored private(set) var facts = AppUpdateFacts()

    /// **The reads of the channel in a row**: they reach it, or they fail since the first failure of the row, so many
    /// times (the next one comes sooner, `AppUpdatePolicy.shouldAsk`). One value: a count never stands without its time.
    enum Reads: Equatable {
        case reaching
        case failing(since: Date, count: Int)

        var since: Date? { if case .failing(let since, _) = self { since } else { nil } }
        var failures: Int { if case .failing(_, let count) = self { count } else { 0 } }

        mutating func failed(now: Date = Date()) { self = .failing(since: since ?? now, count: failures + 1) }
    }

    /// **What asks for the next read at once.** `cameBack`: he came back to the app (`AppUpdatePolicy.back`; the owner,
    /// 16 November 2026: "I always have to go to the topbar to check for updates!"), so the sidebar's Update stands for a
    /// build that came while he was away. `signal`: the Mac that publishes the app posted that a build has ended
    /// (`AppUpdatePolicy.signal`), so the sidebar's Update stands within seconds of the build.
    enum Nudge: Hashable { case cameBack, signal }

    /// **The place that a read of the channel asks**: our channel before any hub answered this Mac, or one hub's records,
    /// with its fleet's channel, track and switch.
    enum Source: Equatable {
        case beforeHub
        case hub(URL, database: String)

        /// Where `store` reads now, or nil while a hub that answered before does not answer.
        @MainActor static func of(_ store: FleetStore) -> Source? {
            if let database = store.state?.db { return .hub(store.hub, database: database) }
            return store.hubAnsweredBefore ? nil : .beforeHub
        }
    }

    /// **When the last timed read began, and the place that it asked.** A read of another place makes what the last one
    /// found meaningless (`moved`): two hubs, or a hub's records rebuilt, have two fleets' channels, tracks and switches.
    struct Schedule: Equatable {
        private(set) var askedAt: Date?
        private(set) var source: Source?

        mutating func asked(_ source: Source, at now: Date) { askedAt = now; self.source = source }

        /// The store reads `now`: true when the last read asked another place, whose findings then go; the next read
        /// comes at once.
        mutating func moved(to now: Source) -> Bool {
            guard let source, source != now else { return false }
            self = Schedule()
            return true
        }
    }

    /// **What runs now, one at a time**: a read of our channel (the timed one, or Founderizer › Check for Updates…), or
    /// an install (by itself, or his press). A press that comes while one runs waits for its turn (`take`): it polled
    /// every 250 ms, and Check for Updates… read beside a timed read.
    enum Work: Equatable { case idle, reading, installing }

    /// The registration of the signal of a new build, cancelled with this model: each store of a test makes one.
    private final class Signal: @unchecked Sendable {
        var token: Int32 = 0
        var listens = false
        deinit { if listens { notify_cancel(token) } }
    }

    /// The build kept with the fleet's last reading, as the store starts. Only a build that reads the channel draws
    /// from it: a development build never asks, so nothing would ever replace it.
    func start(kept: WaitingBuild?) {
        keptWaiting = KeptReading(installer.team != nil ? kept : nil)
        guard !signal.listens else { return }
        signal.listens = notify_register_dispatch(AppUpdatePolicy.signal, &signal.token, .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.nudges.insert(.signal) }
        } == NOTIFY_STATUS_OK
    }

    /// Why this app cannot replace itself where it stands, or nil.
    var cannotReplace: String? { installer.cannotReplace }

    /// **A build of this app waits** (the sidebar's Update row, `FleetStore.updateWaits`): one that installs itself,
    /// one the channel offers, or the one that waited when the app last quit, while it is newer than this one.
    var buildWaits: Bool { waiting != nil || known?.offered == true || keptWaiting.reading?.waits(over: running) == true }

    /// **His press of Update and Restart** (`pressInstall`): at rest, going with the step that it is at, or stopped with
    /// why. One value: the sidebar's Update never says a step and Try again at once.
    enum Press: Equatable {
        case atRest
        case going(AppUpdateInstaller.Step)
        case stopped(String)
    }
    private(set) var press = Press.atRest
    /// **What his press of Update and Restart does now** (`pressInstall`), or nil at rest: the download, then its check
    /// and swap. The sidebar's Update says it.
    var pressed: AppUpdateInstaller.Step? { if case .going(let step) = press { step } else { nil } }
    /// Why his last press of Update and Restart stopped. The sidebar's Update then says Try again, with this under the
    /// pointer.
    var pressFailure: String? { if case .stopped(let words) = press { words } else { nil } }

    /// **Update and Restart of the window that the sidebar's Update opens** (`UpdateDialog`; the owner, 15 November 2026:
    /// "a small confirmation modal to update, and be able to do it from there"): the build that the window named goes in
    /// as the path with no press puts it in, and the app starts again at once, because he pressed it. Meanwhile the
    /// sidebar's Update says the download and then Restarting…; a press that stopped says Try again, with the reason
    /// under the pointer. Until that day one press of the banner did this with no question.
    func pressInstall(_ build: AppManifest) async {
        guard pressed == nil else { return }
        press = .going(.downloading(-1))
        let failure = await installNow(build) { step in
            Task { @MainActor [weak self] in self?.stepped(step) }
        }
        guard let failure else { return }
        press = .stopped(failure)
    }

    /// A step that arrives after a failure was said must not bring the steps back.
    private func stepped(_ step: AppUpdateInstaller.Step) {
        if case .going = press { press = .going(step) }
    }

    func tick(store: FleetStore) {
        let now = Date()
        let active = NSApplication.shared.isActive
        if active, awaySince != nil { nudges.insert(.cameBack) }
        awaySince = active ? nil : (awaySince ?? now)
        let published = installer.team != nil
        // A press or a read of Check for Updates… that waits for its turn goes first.
        guard work == .idle, takers == 0, published, !AppFolders.build.isolated else { return }
        // **Before any hub answered this Mac** (the first run): the read goes to our channel, as for a Mac that has just
        // downloaded the app (the owner's yes of 14 November 2026). When a hub answers, what that read found waits for the
        // hub's own read, which has the fleet's channel, its track and its switch.
        let source = Source.of(store)
        let beforeHub = source == .beforeHub
        // **Another place than the last read asked** (a hub after the first run's read, another hub, or a hub's records
        // rebuilt): what that read found was that place's, so it goes, and the next read comes at once. Nothing installs
        // until the new place's read answered.
        if let source, schedule.moved(to: source) {
            waiting = nil
            automatic = false
        }
        if AppUpdatePolicy.shouldAsk(lastAsked: schedule.askedAt, failures: reads.failures,
                                     cameBack: nudges.contains(.cameBack), signalled: nudges.contains(.signal), now: now) {
            switch source {
            case .beforeHub?:
                read(.beforeHub, at: now)
                Task { await askBeforeHub(store: store) }
            case .hub(let hub, let database)?:
                guard store.isFresh, store.state?.ui_features?.contains(ReleaseState.feature) == true else { return }
                read(.hub(hub, database: database), at: now)
                Task { await ask(hub: hub, database: database, store: store) }
            case nil:
                return
            }
            return
        }
        let setup = AppUpdatePolicy.setupHolds(beforeHub: beforeHub, setupAtRest: setupAtRest,
                                               wizardHolds: store.firstRunHolds)
        guard let build = waiting,
              AppUpdatePolicy.shouldInstall(automatic: automatic, published: published, offered: true,
                                            awaySince: awaySince,
                                            busy: Self.busy(store: store, setup: setup), now: now) else { return }
        work = .installing
        Task { await install(build) }
    }

    /// A timed read of `source` begins: what asked for it at once is answered.
    private func read(_ source: Source, at now: Date) {
        schedule.asked(source, at: now)
        nudges = []
        work = .reading
    }

    /// **Waits for the turn, then begins `next`**: the read or the install that runs ends first (`give`). No naps.
    func take(_ next: Work) async {
        takers += 1
        defer { takers -= 1 }
        while work != .idle { await withCheckedContinuation { turns.append($0) } }
        work = next
    }

    /// The work that ran ends: the next that waits for its turn begins.
    func give() {
        work = .idle
        let waiting = turns
        turns = []
        for turn in waiting { turn.resume() }
    }

    /// **What holds the app's own restart** (`tick`): a request of his that is on its way or waits, the setup, and what
    /// the restart would take away or cut. His own Update and Restart asks none of it.
    static func busy(store: FleetStore, setup: Bool) -> Bool {
        store.sending || store.pending != nil || setup
            // a card in its own window: the restart would take it away (`NeedWindows.anyOpen`)
            || NeedWindows.anyOpen
            // an answer that waits with Undo (`AnswerHolds`)
            || AnswerHolds.shared.busy
            // and a restore that runs: the restart would cut its upload or its wait (`RestoreModel.running`). Nothing
            // holds it once that wait ends: a build that waited goes in while he is away, and the app starts with the
            // restore at rest, so he does not see the landing ("Your fleet is back" and its reconnect steps) nor a wait
            // that stands (.lost or .staged), with no press of his (a known limit; no data is lost)
            || store.restore.running
    }

    /// The store still reads the place that a read asked, so its answer is that place's: a hub that does not answer for
    /// a moment is still that place.
    private func still(_ source: Source, _ store: FleetStore) -> Bool {
        guard let now = Source.of(store) else {
            if case .hub(let hub, _) = source { return store.hub == hub }
            return false
        }
        return now == source
    }

    /// The read before any hub answered: our channel, with no fleet id and not the early track. There is no fleet yet,
    /// so no switch of one: a new fleet takes its releases by itself until he turns that off (`releases_automatic` of the
    /// hub), and so does this app until then.
    private func askBeforeHub(store: FleetStore) async {
        defer { give() }
        let reading = await AppUpdateChannel().read(installed: running, earlier: listed)
        facts.read(reading)
        // A hub that answered meanwhile decides with its own read (`tick`).
        guard still(.beforeHub, store) else { return }
        guard !reading.unreachable else { failed(); return }
        automatic = true
        reached(reading)
        waiting = reading.offered ? reading.manifest : nil
        decided(store, reading)
    }

    /// **Founderizer › Check for Updates…** (`UpdateCheck`): one read of our channel now, as the timed read asks it —
    /// with the fleet's channel, id and track from the hub, or from its last reading when the hub does not answer, and
    /// our channel's defaults before any hub answered. It decides nothing about what installs by itself. It takes its
    /// turn (`take`): never beside a timed read, whose answer it would cross.
    func readNow(store: FleetStore) async -> AppUpdateReading {
        await take(.reading)
        defer { give() }
        var releases: ReleaseState?
        if let database = store.state?.db {
            releases = try? await HubClient().releases(hub: store.hub, database: database)
        }
        releases = releases ?? store.reading("releases") ?? store.keptReleases.reading(of: store.state?.db)
        let reading = await AppUpdateChannel(channel: releases?.channel ?? AppUpdate.defaultChannel,
                                             fleet: releases?.entitlement.fleet, early: releases?.early ?? false)
            .read(installed: running, earlier: listed)
        facts.read(reading)
        if !reading.unreachable { reached(reading) }
        return reading
    }

    /// **Update and Restart** of that window: the build goes in as the path with no press puts it in, and the app
    /// starts again at once, because he pressed it. One install at a time: it takes its turn after a read or an install
    /// of that path that runs (`take`). The words of a failure, or nil when the app restarts.
    func installNow(_ build: AppManifest,
                    progress: @escaping @Sendable (AppUpdateInstaller.Step) -> Void) async -> String? {
        await take(.installing)
        defer { give() }
        // A press whose task ended while it waited puts nothing in, and says so: nil is the restart.
        guard !Task.isCancelled else { return Self.stopped }
        do {
            try await installer.install(build, progress: progress)
            AppAutoUpdate.relaunch(installer.bundle)
            return nil
        } catch {
            AppUpdateTries.failed(build: build.build, error: error)
            return (error as? LocalizedError)?.errorDescription ?? Self.stopped
        }
    }

    private static var stopped: String { String(l10n: "The update stopped, and nothing on this Mac changed.") }

    private func ask(hub: URL, database: String, store: FleetStore) async {
        defer { give() }
        let source = Source.hub(hub, database: database)
        let releases = try? await HubClient().releases(hub: hub, database: database)
        // The answer of a hub that the app left is not this hub's (`tick` asks the new one at once).
        guard still(source, store) else { return }
        guard let releases else { failed(); return }
        automatic = releases.automatic
        guard automatic else { waiting = nil; reached(nil); decided(store, nil); return }
        let reading = await AppUpdateChannel(channel: releases.channel, fleet: releases.entitlement.fleet,
                                             early: releases.early ?? false)
            .read(installed: running, earlier: listed)
        facts.read(reading)
        guard still(source, store) else { return }
        guard !reading.unreachable else { failed(); return }
        reached(reading)
        waiting = reading.offered ? reading.manifest : nil
        decided(store, reading)
    }

    /// The list of changes that the app holds already, for a read whose read of the list fails
    /// (`AppUpdateChannel.read`'s `earlier`): this launch's, or the one kept from the last launch.
    private var listed: AppUpdateChanges? { known?.changes ?? keptWaiting.reading?.changes }

    /// This launch's own read decided what waits: it replaces the build kept from the last launch, and goes to disk with
    /// the fleet's reading for the next launch's first frame (`WaitingBuild(reading:)`: the build that `reading` offers,
    /// with its list of changes).
    private func decided(_ store: FleetStore, _ reading: AppUpdateReading?) {
        keptWaiting = KeptReading()
        store.keepForNextLaunch(reading.flatMap(WaitingBuild.init(reading:)), as: "app-update")
    }

    /// A read that failed: the next one comes sooner, nothing this launch knows changes, and the build kept from the last
    /// launch goes (`keptWaiting`).
    private func failed() {
        reads.failed()
        keptWaiting.readFailed()
    }

    /// A read that answered: the usual pace again, and the channel's answer kept.
    private func reached(_ reading: AppUpdateReading?) {
        reads = .reaching
        if let reading { known = reading }
    }

    private func install(_ build: AppManifest) async {
        defer { give() }
        do {
            try await installer.install(build)
            failure = nil
            // He was away from the app as the install began: the new build starts behind the app he works in, which
            // keeps his keys; in front when he came back to this app during the install.
            AppAutoUpdate.relaunch(installer.bundle, front: NSApp.isActive)
        } catch {
            AppUpdateTries.failed(build: build.build, error: error)
            failure = (error as? LocalizedError)?.errorDescription ?? Self.stopped
            waiting = nil
        }
    }

    /// Start the new build and leave. `front`: the new build comes to the front, as after his press. **An install of
    /// its own, while he is away, starts it behind the app he works in** (the review of the owner's "Build ideas 1–5" of
    /// 16 November 2026): it came to the front, so the keys that he typed there went to its chat's box, which takes them.
    /// **The new build starts only after this process is gone** (`AppRelaunch`): opened while this one still ran, it
    /// was a second instance under this one's entry, and the Dock showed two icons (20 November 2026).
    static func relaunch(_ bundle: URL, front: Bool = true) {
        guard AppRelaunch.start(waitingFor: ProcessInfo.processInfo.processIdentifier, bundle: bundle,
                                front: front) != nil else {
            // No waiter started: the way of before, which starts the new build at once (two Dock icons).
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.activates = front
            NSWorkspace.shared.openApplication(at: bundle, configuration: configuration) { _, _ in
                Task { @MainActor in NSApplication.shared.terminate(nil) }
            }
            return
        }
        NSApplication.shared.terminate(nil)
    }
}
