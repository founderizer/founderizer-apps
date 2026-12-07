import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The read of the hub's state: its cursor's cache, its freshness, the connect, Start again and the read itself.
extension FleetStore {
    /// The old-reading notice shows: the reading is old with no failed read before the notice stood — the launch's
    /// first read is slow, or the hub left the app one whole break (`StateReading.limit`) and no read failed.
    var staleNoticeShows: Bool { !isFresh && state != nil && connectionError == nil && (!readsFail || staleNoticeStood) }
    /// A notice of the window says that the hub does not answer or that the reading is old: a page says it no more
    /// (fix round 3, item 33: Servers said one outage three times).
    var hubNoticeShows: Bool { connectionError != nil || staleNoticeShows }
    var storageCause: String? { storageCauses.flatMap { $0.words == storageError ? $0.cause : nil } }
    /// **The cache of this reading**, found once for it, for its heads of the blocks and its open cache
    /// (`clientStateKept`): the board, the asks, the chats' waits and the card Work ask for it many times at each draw.
    /// A delta that a read writes into the cache meanwhile moves its cursor past the reading, and ends it, as before.
    var clientStateDB: ClientStateDB? {
        guard let state, let window = lastWindow, window.db == state.db, let seq = window.seq, seq == state.seq else {
            return nil
        }
        let open = cursorCache.store.map { ObjectIdentifier($0) }
        if let kept = clientStateKept, kept.reading == readingCount, kept.heads == indexedHeadsVersion, kept.store == open {
            guard let cache = kept.cache, (try? cache.cursor()) == .init(db: window.db, seq: seq) else { return nil }
            return cache
        }
        let cache = indexedCache(for: window)
        clientStateKept = (readingCount, indexedHeadsVersion, open, cache)
        return cache
    }

    func indexedCache(for window: HubState) -> ClientStateDB? {
        guard let cache = cursorCache.current, cache.hub == hub, let seq = window.seq,
              (try? cache.store.cursor()) == .init(db: window.db, seq: seq) else { return nil }
        if let head = window.older_tasks, indexedHeads["tasks"] != head.mark { return nil }
        if let heads = window.older_rows {
            for list in OlderRowsList.allCases {
                if let head = heads[list], indexedHeads[list.rawValue] != head.mark { return nil }
            }
        }
        return cache.store
    }

    func cache(at hub: URL) throws -> ClientStateDB { try cursorCache.open(hub) }

    /// The cache of `address` for a read, or nil while one failed in the last ten minutes (`dropCache`).
    func readCache(at address: URL) async -> ClientStateDB? {
        let now = ProcessInfo.processInfo.systemUptime
        guard !StateChanges.paused(failedAt: cacheFailedAt, now: now) else { return nil }
        do { return try cache(at: address) } catch {
            await dropCache(address)
            return nil
        }
    }

    /// **A cache that cannot be read or written never stops the reading** (a full disk, a damaged page; the second
    /// reader of R24, round 5): it goes with its folder, the read takes the plain state, and no cache opens for ten
    /// minutes (`StateChanges.pause`), in which each pass would read the whole window up to three times and keep none
    /// of it. The next one starts from an empty file, as the iPhone's does.
    func dropCache(_ address: URL) async {
        cursorCache.drop(address); indexedHeads = [:]
        cacheFailedAt = ProcessInfo.processInfo.systemUptime
        await engine.dropFrames()
    }

    /// **The state is current** (`StateReading.isCurrent`). A reading this Mac kept from an earlier launch is current
    /// while the launch's first read is on its way, and old as soon as that read fails or has taken eight seconds: a
    /// reading that is being read again is not old yet (the loading contract's rule, D-1). It was current for one second
    /// at most, and a launch whose first read took 1.4 s had the old-reading notice over its page from 1.2 to 1.6 s (10
    /// November 2026). **While the app runs, one break of the hub says nothing** (`StateReading.limit`; the owner, 27
    /// October 2026: "never for one short break", and 17 November 2026): a reading is old once the hub has left the app
    /// for 30 seconds with no answer, whatever its reads did meanwhile, and the hub's own notice comes at that moment
    /// (`watchBreak`, `HubReach.tells`). A control writes only within 12 seconds of the last answer (`writesNow`).
    var isFresh: Bool { freshness.isFresh }
    /// **The seconds since the hub's last answer of this launch**, or nil before the first one. They are counted on the
    /// Mac's uptime, which stops while the Mac sleeps: a Mac that wakes up starts no break, its first read comes at
    /// once, and the reading on the screen is old only when the hub then leaves it one whole break with no answer. Its
    /// agents' work rests until the hub's first answer after the wake (`marksMove`).
    var sinceAnswer: TimeInterval? { answeredUptime.map { max(0, ProcessInfo.processInfo.systemUptime - $0) } }
    /// **An agent's work moves on the screen** (`StateReading.workMoves`): the reading is current, and the hub answered
    /// to a read that began after the Mac's last wake. Only the motion of an agent's work reads it: its glyph, the line
    /// of its sidebar row, the chat's "Thinking" and the marks of its work, which rest in their colour, with no dot,
    /// while it is false. Every look follows `isFresh`, so a wake shows nothing new.
    var marksMove: Bool { freshness.marksMove }
    /// The hub answered this launch, within the last 12 seconds on the continuous clock (`answeredAt`), and no connection notice stands. A
    /// read that is slow or failed once leaves a write as it was (fix round 3b): the old look is the reading's, and a
    /// write has its own answer. **Not one break** (`StateReading.limit`): a write waits quietly for the hub's next
    /// answer, and never goes on a reading that is 25 seconds old, or one from before the Mac slept.
    var answersWrites: Bool { freshness.answersWrites }
    /// **A control may write now** (its `canChange`, `canWrite`, its `.disabled`): the reading is current, and while
    /// the app runs the hub answered within the last 12 seconds. A reading is current for one break of the hub
    /// (`StateReading.limit`, 30 s), and a write never went on one more than 12 seconds old: 12 to 30 seconds into a
    /// break, a control waits greyed, as it does while a change of it is on its way, and says nothing. Before the
    /// launch's first answer it follows the reading, as before: no control greys out for the moment of that read.
    var writesNow: Bool { freshness.writesNow }
    /// The hub's answer at `answered` is within `writesWithin`, on the clock that counts the Mac's sleep and never goes
    /// back (`answeredAt`): the wall clock let a write go on an old reading once it was set back.
    func writesWithin(_ answered: ContinuousClock.Instant) -> Bool {
        ContinuousClock.now - answered < .seconds(Self.writesWithin)
    }

    /// **The marks of freshness, by their rules, at each change of what they read** (`freshness`): of the state, of the
    /// connection's notice, of the reads (their end, their hold, the first one's end, the hub's answers) and of the
    /// Mac's wake, and at the end of the 12 seconds of writes (`watchWrites`) and of a break (`watchBreak`). The rules
    /// are the ones the marks read at each draw before; a view now draws again only when one of them changes.
    func syncFreshness() {
        let shown = state != nil && connectionError == nil
        let fresh = shown && StateReading.isCurrent(held: readHeld, sinceAnswer: sinceAnswer, firstReadEnded: firstReadEnded)
        let recent = answeredAt.map { writesWithin($0) }
        let next = FreshnessState(isFresh: fresh,
                                  marksMove: StateReading.workMoves(stateIsCurrent: fresh, readBegan: lastAnswer, wokeAt: wokeAt),
                                  answersWrites: shown && recent == true,
                                  writesNow: fresh && recent ?? true,
                                  hasAnswered: lastSuccess != nil,
                                  connecting: !fresh && lastSuccess == nil && refreshing)
        if freshness != next { freshness = next }
    }

    /// **The 12 seconds of writes end at their moment** (`answersWrites`, `writesNow`), with no read of the hub to
    /// mark it: a hub that stops answering greys the controls 12 seconds after its last answer, as each draw found it.
    /// At each change of `answeredAt`, on its clock.
    func watchWrites() {
        writesEnd?.cancel()
        guard let answered = answeredAt else { writesEnd = nil; return }
        let left: Duration = .seconds(Self.writesWithin) - (ContinuousClock.now - answered)
        guard left > .zero else { writesEnd = nil; return }
        writesEnd = Task { [weak self] in
            // (a twentieth of a second past the moment, so the rule finds the 12 seconds gone)
            do { try await Task.sleep(for: left + .milliseconds(50)) } catch { return }
            guard let self, self.answeredAt == answered else { return }
            self.syncFreshness()
        }
    }
    /// Whether a write in `scope` may proceed now without waiting for unrelated scopes.
    func canWrite(in scope: OutboxScope) -> Bool {
        answersWrites && storageError == nil && outboxQueue.canWrite(in: scope)
    }
    /// Nothing is written on a kept reading alone: a write waits for the hub's own answer of this launch, and up to
    /// `Outbox.maxConcurrentScopes` independent scopes may transmit concurrently.
    var canWrite: Bool { answersWrites && storageError == nil && outboxQueue.hasAvailableSlot }
    /// The task of the card's task level, for its thread's reading (`taskFiles` and its kin).
    var currentTask: FleetTask? {
        guard let id = detail?.shown.task else { return nil }
        return state?.task(id: id)
    }
    var canRetry: Bool { pending.map { canRetry($0) } ?? false }
    var connectionLabel: String {
        if freshness.isFresh { return String(l10n: "Connected") }
        if freshness.hasAnswered { return String(l10n: "Disconnected · last state") }
        return freshness.connecting ? String(l10n: "Connecting") : String(l10n: "Disconnected")
    }

    /// **An update waits for his press** (D-4): a release of the fleet that the hub offers to take, or a build of this
    /// app that installs itself or waits for its press. Nothing else marks it.
    var updateWaits: Bool {
        // A release that waits only for running work, with automatic updates on, waits for nothing of his: the hub
        // takes it at the first moment no turn runs (fix round 3, item 20; `ReleaseState.waitsForPress`).
        // Until this launch reads the releases, the reading kept with the fleet's, while it is of this hub generation.
        let releases = reading("releases") as ReleaseState? ?? keptReleases.reading(of: state?.db)
        let fleet = releases?.waitsForPress != nil
        // Until this launch's own read of our channel decides, the build of this app kept with the fleet's (`buildWaits`).
        return fleet || updates.buildWaits
    }

    /// **The sidebar's Update stands** (`UpdateBanner`; the owner, 15 November 2026: "if I had an update available I
    /// wanted to see a button above the settings one"): while an update waits for his press, while his press goes on —
    /// this Mac's build going in, the fleet's run that a press started. A press that stopped leaves its update waiting,
    /// so the Update stands with Try again.
    var updateShows: Bool { updateWaits || updates.pressed != nil || fleetUpdateWords != nil }

    /// **What the sidebar's Update says of the fleet's update while a press of it goes on**, or nil: what a press that
    /// waits for running work waits for, then Updating… until the run ends. A run that a press started — his, or one
    /// of this Mac's before the app started again for its own build — goes on in the hub, so the releases reading says
    /// it after a restart of the app too: its row is `updating` and not automatic.
    var fleetUpdateWords: String? {
        if let words = UpdatesModel.of(self).working { return words }
        guard let run = (reading("releases") as ReleaseState?)?.newestRun, run.isRunning, !run.automatic else { return nil }
        return String(l10n: "Updating…")
    }

    /// The fleet's release, read every five minutes under the hood for the Update row, into the reading the Updates
    /// page and System status draw. Nothing of it is on the screen: a read that fails keeps the last one of this launch,
    /// and takes away the one kept from the last launch (`keptReadingFailed`).
    func releasesTick() {
        guard isFresh, let database = state?.db, state?.ui_features?.contains(ReleaseState.feature) == true,
              releasesRead.map({ Date().timeIntervalSince($0) >= 300 }) ?? true else { return }
        releasesRead = Date()
        let hub = hub
        Task { [weak self] in
            let read = try? await HubClient().releases(hub: hub, database: database)
            guard let self, self.hub == hub, self.state?.db == database else { return }
            if let read { self.keep(read, as: "releases") } else { self.keptReadingFailed("releases") }
        }
    }

    /// **The Mac's language and name for the agents** (owner feature `owner_profile`; the owner, 16 November 2026: "when
    /// the fleet is setup on an app with spanish language, bots should talk in Spanish", and "Mac account + Settings
    /// row" to the picture of his name): once for each hub generation in a launch, a setting that the fleet has not set
    /// gets the Mac's own value — the first of its preferred languages, the first name of its account (`OwnerProfile`).
    /// Under the hood: nothing of it is on a page, and a read or a write that fails goes again at the next launch. His
    /// Name row is in Settings › General › Your profile.
    func ownerProfileTick() {
        guard isFresh, let database = state?.db, state?.ui_features?.contains(OwnerProfile.feature) == true else { return }
        let looked = "\(hub.absoluteString)|\(database)"
        guard profileLooked != looked else { return }
        profileLooked = looked
        let language = OwnerProfile.languageTag(), name = OwnerProfile.accountName()
        guard language != nil || name != nil else { return }
        let hub = hub, client = installation
        Task {
            _ = try? await OwnerProfileClient().fill(hub: hub, database: database, client: client, language: language,
                                                     name: name)
        }
    }

    /// How long the read on the clock waits now.
    var untilRead: TimeInterval {
        LiveChanges.untilRead(after: lastRead, now: ProcessInfo.processInfo.systemUptime)
    }

    func connect() async {
        do {
            let next = try HubClient.address(addressText)
            guard AppFolders.build.permitsHub(next) else { throw HubError.invalidAddress }
            guard !sending else { return }
            // a read that began before this connect comes in no more, also one of the same hub (`readState`)
            hubGeneration &+= 1
            forceWholeRead = true
            if next != hub { closeWorkOfAnotherFleet(); state = nil; changesFailedAt = nil; chatTimeline = ChatTimeline(); timelineMark = nil; forgetAnswers(); lastReceipt = nil; sendReceiptsByScope = [:]; controlReceipts = [:]; stopWatching(); stateToken = nil; forgetOlder(); forgetPlacingNotes() }
            // Another hub is not the fleet that this start of the app opened on (`welcomeCovers`), and its error
            // reports go on no answer of the hub before it (W17).
            if next != hub { passWelcome(); ErrorReportsDay.forget() }
            hub = next
            restore.hubMoved(store: self)       // the way back of the first hub ends here, and its upload with it
            // A connect is the owner's own ask (the first run's own search never asks for a hub that "Start again"
            // left): that hub is passed over no more.
            StartAgain.LeftHubs.forget(next)
            hubAnsweredBefore = Self.answeredHubs.contains(next.absoluteString)
            AppDefaults.store.set(next.absoluteString, forKey: "hubAddress")
            reachStartsOver(forgettingError: false)
            await refresh()
            guard hub == next else { return }
            ownerSigning.connected(store: self)
            serverStatements.forHub(next).submit(store: self)
        } catch { lastReadError = error; connectionError = HubReach.words(error, hub: nil).line }
        syncFreshness()
    }

    /// **The app forgets this fleet** (the last step of "Start again", `StartAgain.run`; the owner's "Yes, build it"
    /// of 15 November 2026): what it keeps by this hub's address goes, in memory, in its settings and in its own
    /// folder, and the store is as on a Mac that was never given a hub, so the window is the first run on its welcome
    /// page. It asks the hub nothing. `hubServerDeleted`: the run deleted the hub's own server, so this Mac's key for
    /// that hub goes too; a hub that stays alive keeps it, and the first run passes over that hub's address until the
    /// owner connects to it himself (`StartAgain.LeftHubs`).
    ///
    /// **Never touched here**: a provider's token, the key of the private network, the app's own SSH key, the owner's
    /// own key, the backup's folder and its settings, the installation id and the app's own settings.
    ///
    /// `fleet` is the hub that the page of "Start again" read: when the store is at another hub by now, nothing is
    /// forgotten.
    func forgetFleet(_ fleet: URL, hubServerDeleted: Bool) {
        guard fleet == hub else { return }
        let old = hub, address = old.absoluteString
        // In memory first: a value that this store writes itself would come back with its next write. No read that is on
        // its way comes in after this, also when he connects to the same hub again before it ends (`readState`).
        hubGeneration &+= 1
        forceWholeRead = true
        closeWorkOfAnotherFleet(); stopWatching()
        stagedQuotes = [:]
        state = nil; chatTimeline = ChatTimeline(); timelineMark = nil; forgetAnswers(); lastReceipt = nil
        sendReceiptsByScope = [:]; controlReceipts = [:]
        stateToken = nil
        forgetOlder()
        unwrittenReading = nil; unwrittenKept = [:]
        keptHealth = KeptReading(); keptReleases = KeptReading()
        let bar = "\(address)|"
        forgetPlacing(of: address)
        pins[address] = nil
        keptPages[address] = nil
        if seenContext.hasPrefix("\(address)\n") { seenContext = ""; seenReplies = [:] }
        // This hub's install model, also under the address of no hub: a first run's install is kept under both
        // (`keepInstall`), and the address of no hub is this store's address again after this step. None runs now.
        installModels[old] = nil
        if let none = try? HubClient.address(HubClient.defaultAddress) { installModels[none] = nil }
        firstRunBuild = nil; addServerBuild = nil
        // The models that this store keeps for this hub: none of them writes for it again.
        vaultModels[old] = nil; connectSwitches[old] = nil; keyModels[old] = nil
        // What this Mac signed, and would sign, of the servers that it made for this fleet (F17's SP1).
        serverStatements.forget(old)
        ownerSigning.forget(old)
        ServerMade.forget(hub: old)
        checksModels = checksModels.filter { !$0.key.hasPrefix(bar) }
        // Every request of this hub leaves, in every lane, also one on its way: its send finds that it holds its lane no
        // more, and its late answer changes nothing of the next fleet (`transmitHead`). Their callers learn that they
        // were not sent.
        let gone = Set(outboxQueue.allRequests.filter { $0.hub == old }.map(\.requestID))
        if (try? outbox.clear(matching: gone)) != nil {
            for id in gone { outboxQueue.remove(matching: id); takenWords[id] = nil }
        }
        outboxQueue.endAllSending()
        wakeEveryWaiter()
        // In the app's own folder: the kept readings of this hub, and its records of installs and builds.
        let readings = StartAgain.readingFiles(of: old, in: readingsFolder) + [ClientStateDB.file(for: old, in: readingsFolder).deletingLastPathComponent()]
        readingWrites.sync {
            for file in readings { try? FileManager.default.removeItem(at: file) }
        }
        // A block on its own writer can still land. Remove its folders after that write and before a later reconnect.
        if olderWrite != nil {
            afterOlderWrites {
                for folder in readings where folder.hasDirectoryPath { try? FileManager.default.removeItem(at: folder) }
            }
        }
        BuildRecords.shared.remove { $0.hub == address }
        InstallRecords.shared.remove { $0.hub == address }
        // The files that he picked on this hub, with their bytes: no chip and no X shows them again (`fleet`).
        for composer in Array(staged.keys) {
            let kept = (staged[composer] ?? []).filter { file in
                guard file.fleet?.hasPrefix(address + "\n") == true else { return true }
                try? FileManager.default.removeItem(at: stagedURL(file))
                return false
            }
            staged[composer] = kept.isEmpty ? nil : kept
        }
        keepStaged()
        // In the app's settings: every value under this hub's address.
        StartAgain.forgetKept(hub: old, hubServerDeleted: hubServerDeleted)
        if hubServerDeleted { StartAgain.forgetMacKey(hub: old) } else { StartAgain.LeftHubs.note(old) }
        // As on a Mac that was never given a hub.
        hub = (try? HubClient.address(HubClient.defaultAddress)) ?? old
        restore.hubMoved(store: self)
        addressText = ""
        hubAnsweredBefore = false; welcomeGate = .none; firstRunHolds = false
        // The next first run opens on its welcome page, with none of an earlier one's work (`FirstRunWork`).
        FirstRunWork.drop()
        reachStartsOver(forgettingError: true)
        history = PageHistory(); homeChosen = false
        syncFreshness()
    }

    /// The scroll view of a chat, a thread or a knowledge file began to move, or came to rest (`scrollsAsAChat`).
    func scroll(_ view: ObjectIdentifier, moving: Bool) { scrollHold.scroll(view, moving: moving) }

    /// **A new reading waits while a chat, a thread or a knowledge file scrolls** (`ScrollHold`): a reading draws again
    /// every view that reads it, and a scroll lost frames to it every three seconds. It comes in when the scroll rests,
    /// and at the latest nine seconds after the hub's last answer (`StateReading.scrollWaitMost`).
    func readingsRest() async {
        await scrollHold.rest(sinceAnswer: sinceAnswer)
    }

    /// Reads the fleet's state. **A call while a read is on its way is never dropped**: that read runs once more when
    /// it ends, and this call comes back after that one, so what the caller just did is in the state it sees.
    func refresh() async {
        await reads.run { [self] in await readState() }
    }

    func readState() async {
        refreshing = true
        let requestedHub = hub, requestedGeneration = hubGeneration
        // **This read is still the store's after each wait**: the same hub, and no connect, other hub or "Start again"
        // since it began (`hubGeneration`), so a read of a fleet that he left never comes in after he connects to the
        // same hub's address again.
        func mine() -> Bool { requestedHub == hub && requestedGeneration == hubGeneration }
        // Eight seconds into this read, it is held until a read answers (`readPatience`; fix round 3b, item 17).
        readCount += 1
        let count = readCount, began = ContinuousClock.now
        let held = Task { [weak self, lastReadTook] in
            do { try await Task.sleep(for: max(Self.readPatience, lastReadTook * 2)) } catch { return }
            guard let self, self.readCount == count, self.refreshing, self.hub == requestedHub,
                  self.hubGeneration == requestedGeneration else { return }
            self.readHeld = true
        }
        defer {
            held.cancel()
            refreshing = false; clock = Date(); lastRead = ProcessInfo.processInfo.systemUptime
            firstReadHasEnded()
        }
        do {
            // Owner API 1.370: only the changes from the window that this Mac holds; the whole window when it holds none
            // of this hub and generation, and once a minute, the resync that bounds a silent error of an apply or of the
            // hub's changes to that minute; nothing of it for ten minutes after changes that did not apply. `data` is
            // always the whole window, applied or not, which keepReading writes as before.
            let uptime = ProcessInfo.processInfo.systemUptime
            let ask = StateChanges.ask(features: state?.ui_features, held: stateWindow, hub: requestedHub, db: state?.db,
                                       wholeDue: StateChanges.wholeDue(lastWhole: lastWholeRead, now: uptime),
                                       paused: StateChanges.paused(failedAt: changesFailedAt, now: uptime))
            let read: HubClient.StateRead
            let present = OwnerPresenceProbe.now()
            if state?.ui_features?.contains(HubClient.streamFeature) == true, let model = await readCache(at: requestedHub) {
                // The whole window at least once in ten minutes (`StateChanges.cursorWholeDue`), and otherwise the
                // changes from the cursor that the cache holds: the frames of the stream (`StoreEngine`), or a poll.
                let resync = forceWholeRead || StateChanges.cursorWholeDue(lastWhole: lastWholeRead, now: uptime)
                let waiting = await engine.takeFrames(hub: requestedHub, database: state?.db)
                let frames = resync ? [] : waiting
                let result: HubClient.StateRead?
                do {
                    result = try await client.cursorReading(at: requestedHub, present: present, cache: model,
                                                            from: resync ? nil : (try? model.cursor()) ?? nil,
                                                            previous: lastWindow, frames: frames)
                } catch is ClientStateDB.Failure {
                    // a fault of the cache itself, which the reads again of `cursorReading` did not cure (`dropCache`)
                    guard mine() else { return }
                    await dropCache(requestedHub)
                    result = try await client.stateReading(at: requestedHub, present: present, asking: ask)
                }
                guard mine() else { return }
                if lastWholeRead == nil { lastWholeRead = ProcessInfo.processInfo.systemUptime }
                guard let result else {
                    // A healthy empty poll advances the connection clock without joining any history.
                    readAnswered(at: Date(), uptime: ProcessInfo.processInfo.systemUptime, instant: .now, began: began)
                    readOlder(); readOlderRows()
                    // The state of the last read stands, a frame's message too that came while its send ran: R23's
                    // receipt check runs against it (B6 of R24's round-8 second reader), and the stream of a launch
                    // whose first poll finds no change starts (`follow`).
                    if let current = state {
                        follow(current)
                        try confirmReceipts(in: current)
                    }
                    return
                }
                read = result
            } else {
                read = try await client.stateReading(at: requestedHub, present: present, asking: ask)
                if read.state.seq != nil, read.state.ui_features?.contains(HubClient.streamFeature) == true,
                   mine(), let model = await readCache(at: requestedHub) {
                    do { try model.applySnapshot(read.data) } catch { await dropCache(requestedHub) }
                }
            }
            let window = read.state, data = read.data
            guard mine() else { return }
            if read.whole { indexedHeads = (try? cursorCache.store?.indexedHeads()) ?? [:] }
            stateWindow = read.window
            if read.whole { lastWholeRead = ProcessInfo.processInfo.systemUptime; forceWholeRead = false }
            if read.fellBack { changesFailedAt = ProcessInfo.processInfo.systemUptime }
            // The hub answered, so this read is not slow, whatever waits now (`readPatience`), and the reading's age
            // counts from this answer (`lastSuccess`, `sinceAnswer`). A read that is slow already comes in at once.
            let answered = ContinuousClock.now, answeredAt = Date(), answeredUp = ProcessInfo.processInfo.systemUptime
            held.cancel()
            if !readHeld { await readingsRest() }
            guard mine() else { return }
            // The window of the tasks, joined with the blocks of older tasks that this Mac holds (`OlderTasks`): at
            // the first read of a fleet in this start (a connect, a launch that kept no reading), the ones on its disk.
            let generation = olderReads
            if let loading = launchHistory {
                if window.db == lastWindow?.db {
                    let all = await loading.value
                    guard mine(), generation == olderReads else { return }
                    (older, olderRows) = all
                }
                launchHistory = nil
            }
            let legacyBlocks = window.seq == nil || cursorCache.hub != requestedHub
            let needsTasks = legacyBlocks && window.older_tasks?.isValid == true && older.db != window.db
            let needsRows = legacyBlocks && window.older_rows?.isValid == true && olderRows.db != window.db
            if needsTasks || needsRows {
                let folder = readingsFolder
                let blocks = await Task.detached(priority: .userInitiated) {
                    let files = KeptHistory(window: window, hub: requestedHub, folder: folder,
                                            tasks: needsTasks, rows: needsRows)
                    return KeptHistory.read(files.needed + files.later)
                }.value
                guard mine(), generation == olderReads else { return }
                if needsTasks { older = OlderTasks(kept: blocks.tasks, db: window.db) }
                if needsRows { olderRows = OlderRows(kept: blocks.rows, db: window.db) }
            }
            // **The reading's work with the cache, away from the main thread** (`ReadingPrep`): its version and history,
            // each agent's newest reply, the board's reading and each agent's open tasks, which held the main thread at
            // each update of the hub. It counts only while the cache is still this window's when it comes back; else the
            // main thread reads as before.
            var prep: ReadingPrep?, versionRead = false
            if window.seq != nil, let model = indexedCache(for: window) {
                let sameArchive = window.older_tasks == lastWindow?.older_tasks && window.older_rows == lastWindow?.older_rows
                let previous = sameArchive ? state : nil, changed = read.changedKeys
                // **The chats too, when this read makes their timeline again** (`timelineStands`): each one's page, its
                // count and the blocks of its newest rows, so the chat that he opens next reads nothing on the main
                // thread. A chat that did not change keeps its decoded rows (`timelineCarries`).
                let chats = timelineStands(window, cache: model, changedKeys: changed, whole: read.whole) ? nil
                    : ReadingPrep.Chats(previous: timelineCarries(window, cache: model))
                let made = await Task.detached(priority: .userInitiated) {
                    ReadingPrep.make(window: window, model: model, previous: previous, changed: changed, chats: chats)
                }.value
                guard mine() else { return }
                if indexedCache(for: window) === model { prep = made; versionRead = true }
            }
            let fresh: HubState
            if let prep {
                fresh = prep.fresh
            } else if !versionRead, let version = try? readVersion(window) {
                let sameArchive = window.older_tasks == lastWindow?.older_tasks && window.older_rows == lastWindow?.older_rows
                fresh = window.withHistory(version, previous: sameArchive ? state : nil, changed: read.changedKeys)
            } else if let keys = read.changedKeys, let shown = state, let previous = lastWindow,
               blocksDrawn == blocksTaken, let next = window.replacingWindow(of: shown, previous: previous, changed: keys) {
                fresh = next
            } else {
                fresh = joined(window, shown: state)
            }
            lastWindow = window
            if let state, state.db != fresh.db {
                closeWorkOfAnotherFleet()
                lastReceipt = nil; sendReceiptsByScope = [:]
                outboxQueue.endAllSending()
                wakeEveryWaiter()
            }
            // The outbox survives without a cached state. A failed cleanup stays in memory for the next read.
            pruneOtherGenerations(for: fresh.db)
            updateTimeline(fresh, window: window, changedKeys: read.changedKeys, whole: read.whole,
                           warmed: prep?.chats?.timeline)
            notePlacing(fresh)
            // A manager that has its server is no setup that an earlier start left unfinished: the welcome page in
            // front of it is passed for this start, whatever a later reading says.
            if welcomeGate == .stands, fresh.agents.first(where: { $0.role == "manager" })?.placed == true {
                passWelcome()
            }
            noteAdded(fresh)
            pendingPrep = prep
            state = fresh
            // with the reading and its timeline in place, and before any view draws them: the words of other logins
            // out of the cache of blocks, then the blocks that the read made ahead in (`settleWords`)
            settleWords(db: fresh.db, whole: read.whole, ahead: prep?.chats)
            restore.hubRead(fresh.db, at: requestedHub)     // a generation that moved is the landing of a restore
            chooseHome()
            follow(fresh)
            markRepliesSeen()
            readAnswered(at: answeredAt, uptime: answeredUp, instant: answered, began: began)
            // SQLite has already committed every delta. The last full window is the migration
            // and disk-failure fallback for the next launch.
            if !data.isEmpty { keepReading(data) }
            settleCache()
            readOlder()
            readOlderRows()
            claimFromLink.tryNow(store: self)
            // A fresh reading: the owner-key work whose facts it changed, and none when it changed none of them.
            ownerSigning.read(self)
            if !hubAnsweredBefore {
                hubAnsweredBefore = true
                Self.answeredHubs = Self.answeredHubs.filter { $0 != requestedHub.absoluteString } + [requestedHub.absoluteString]
            }
            prefetch(fleet: PagePrefetch.fleet, agent: PagePrefetch.agent)
            try confirmReceipts(in: fresh)
            await notifications.update(hub: requestedHub, state: fresh)
        } catch {
            guard mine() else { return }
            // A read of the address of no hub always fails, and that is no news: it does not take away the line about
            // an address that the owner typed in Settings and that was refused (`quietAboutNoHub`).
            if hubIsUnset, case .invalidAddress? = lastReadError as? HubError { return }
            readFailed(error, at: requestedHub)
        }
    }

    // MARK: The hub's answers and failures: one step for each

    /// **The hub answered a read** (a reading, or an empty poll of the cursor): the reading's age, the writes' window
    /// and the watch of the break count from this answer, and no failure, held read or notice of the hub stands. The
    /// one place that writes them for an answer, so the two ways of an answer cannot say two things.
    func readAnswered(at wallClock: Date, uptime: TimeInterval, instant: ContinuousClock.Instant,
                      began: ContinuousClock.Instant) {
        lastSuccess = wallClock
        answeredUptime = uptime
        answeredAt = instant
        lastAnswer = began
        watchBreak()
        lastReadTook = instant - began
        if readHeld { readHeld = false }
        if connectionError != nil { connectionError = nil }
        lastReadError = nil
        if staleNoticeStood { staleNoticeStood = false }
        failedReads = 0
        if readsFail { readsFail = false }
    }

    /// **A read of the hub failed**. The old-reading notice that stands as the first read of a row fails stays
    /// (`staleNoticeStood`): the store decides it here, on its own state, and no view writes it as it draws.
    func readFailed(_ error: Error, at requestedHub: URL) {
        lastReadError = error
        failedReads += 1
        if !readsFail {
            if staleNoticeShows { staleNoticeStood = true }
            readsFail = true
        }
        ownerSigning.readFailed(store: self)
        if HubReach.tells(failedReads: failedReads, answeredBefore: state != nil, sinceAnswer: sinceAnswer) {
            connectionError = HubReach.words(error, hub: requestedHub).line
        }
    }

    /// **The reach of a hub starts over** (`connect`, `forgetFleet`): no failed read, no notice and no held read of
    /// the hub before. `forgettingError`: the cause of the last failure goes too.
    func reachStartsOver(forgettingError: Bool) {
        connectionError = nil; failedReads = 0; readsFail = false; staleNoticeStood = false; readHeld = false
        if forgettingError { lastReadError = nil }
    }

    /// **No answer of the hub before counts any more** (another hub, Start again): the reading's age, the writes'
    /// window and the watch of the break start again at the next answer. The watches of the break and of the writes of
    /// the hub before end.
    func forgetAnswers() {
        lastSuccess = nil; answeredUptime = nil; answeredAt = nil; lastAnswer = nil
        breakEnds?.cancel(); breakEnds = nil
        writesEnd?.cancel(); writesEnd = nil
    }

    /// **What the window holds open for one hub generation closes with it** (another hub, Start again, a new
    /// database): a form, a card, a question or an ask of the owner's would act on the next fleet, where the same
    /// name or number is another thing (a Delete… of an agent, an Add secret with a pasted key). The card over the
    /// window and the take-over card close by the reading itself (`state`, `closeAnsweredTakeOvers`).
    func closeWorkOfAnotherFleet() {
        childThreadRequest = nil; cancelEdit(); endProviderSetups()
        secretForm = nil; secretCard = nil; heldKey = nil; clarifying = nil
        deleting = nil; agentAction = nil; agentTasks = nil; knowledgeRead = nil; addDeviceAsked = false
        selectedNeed = nil; chatFocus = nil
    }

    /// **At the end of one break with no answer, the screen says it** (`StateReading.limit`): the reading turns old at
    /// that moment, and when reads failed meanwhile the hub's own notice stands at once, in the words of the last one
    /// ("Your hub did not answer.", "Your hub took too long to answer"). Without this, a hub whose reads hang (10
    /// seconds each) was said only at the next read that failed, up to 13 seconds after the break. The clock stops while
    /// the Mac sleeps, as `sinceAnswer` does.
    func watchBreak() {
        breakEnds?.cancel()
        defer { syncFreshness() }
        let answered = answeredUptime, watched = hub
        // From the answer itself: a scroll can hold the answer for some seconds before it comes in (`readingsRest`).
        let left = StateReading.limit - (sinceAnswer ?? 0)
        breakEnds = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, left)), clock: .suspending) } catch { return }
            guard let self, self.hub == watched, self.answeredUptime == answered else { return }
            self.clock = Date()
            if self.connectionError == nil, let error = self.lastReadError,
               HubReach.tells(failedReads: self.failedReads, answeredBefore: self.state != nil, sinceAnswer: self.sinceAnswer) {
                self.connectionError = HubReach.words(error, hub: watched).line
            }
        }
    }
}

/// **The marks of freshness that the views read** (`FleetStore.freshness`, `syncFreshness`), as one value: a view that
/// reads them draws again only when one of them changes, and not at each read of the hub.
struct FreshnessState: Equatable, Sendable {
    /// `FleetStore.isFresh`.
    var isFresh: Bool
    /// `FleetStore.marksMove`.
    var marksMove: Bool
    /// `FleetStore.answersWrites`.
    var answersWrites: Bool
    /// `FleetStore.writesNow`.
    var writesNow: Bool
    /// The hub answered in this launch (`connectionLabel`).
    var hasAnswered: Bool
    /// The first read of a hub that has not answered in this launch is on its way (`connectionLabel`).
    var connecting: Bool
}
