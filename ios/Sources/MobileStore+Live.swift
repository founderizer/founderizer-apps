import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// The hub's live changes, which the shared engine follows (`StoreEngine`), and the pings.
extension MobileStore {
    // MARK: Live changes (owner feature `live_changes`)

    /// Follows the hub's changes while the app is in front and the hub's compact read carries its token (`StoreEngine`,
    /// the Mac's too): the stream while the hub keeps a cursor for this phone, else the wait on `/ui/wait`; it stops
    /// when either goes away. A hub without it is read on the clock alone, as before.
    func follow() {
        let token = isForeground && features.contains(LiveChanges.feature) ? LiveToken(snapshot?.token) : nil
        let engine = engine, hub = hub, database = snapshot?.db, streams = followsCursor
        let order = nextEngineOrder(), links = engineLinks()
        Task { await engine.follow(hub: hub, database: database, token: token, stream: streams, order: order, links: links) }
    }

    /// The follow ends, with its frames and its held wake, in the order of this store's calls (`StoreEngine.stop`).
    func stopWatching() {
        let engine = engine, order = nextEngineOrder()
        Task { await engine.stop(order: order) }
    }

    func nextEngineOrder() -> Int {
        engineOrder += 1
        return engineOrder
    }

    /// What the engine asks of this phone: the cursor that its cache holds (else the reading's), the stream and the
    /// wait with this phone's key, a frame only while the app is in front, and a read for each wake.
    func engineLinks() -> StoreEngine.Links {
        StoreEngine.Links(
            cursor: { [weak self] watch in
                guard let self, self.followsCursor else { return nil }
                return ((try? self.cursorCache.store?.cursor()) ?? nil)
                    ?? self.snapshot?.seq.map { ClientStateDB.Cursor(db: watch.database, seq: $0) }
            },
            stream: { [weak self] watch, cursor, receive in
                guard let self else { throw CancellationError() }
                try await self.client.stream(at: watch.hub, key: self.key, from: cursor, receive: receive)
            },
            wait: { [weak self] watch, since in
                guard let self else { throw CancellationError() }
                return try await LiveChangesClient().wait(hub: watch.hub, database: watch.database, since: since,
                                                          key: self.key)
            },
            takesFrames: { [weak self] in self?.isForeground == true },
            wake: { [weak self] _ in
                guard let self else { return }
                Task { await self.refresh() }
            })
    }

    // MARK: Pings (owner feature push)

    /// This hub sends pings to its enrolled phones (UI-API.md, "Pings to the owner's phone").
    var supportsPush: Bool { features.contains("push") }
    /// Apple gave this phone its token (`PushDelegate`).
    func pushTokenArrived(_ token: String) {
        pushToken = token
        Task { await givePushToken() }
    }

    /// After a read that worked, so on an enrolled phone: a phone without its key reads nothing at all, and only the
    /// owner's own Mac address, where the simulator runs, reads without one. The question to the owner goes on its own
    /// task, so the read loop never waits for his answer, and the token goes to the hub only for a device.
    func preparePush() async {
        await takeRecoveryCopy()
        guard supportsPush else { return }
        if !pushAsked {
            pushAsked = true
            Task { await PushRegistration.ask() }
        }
        await givePushToken()
    }

    /// **The copy is kept first, and the hub hears it after** (`RecoveryCodeCopy.owed`, bug 32, #192): a hold that the
    /// hub did not hear — no answer, a temporary refusal, or the app ended between the two — is owed, and the next read
    /// looks at the box again. **Each look reads the box first, and the hold goes only with the box's own copy kept**:
    /// no box means that the hub heard the hold whose answer was lost, and nothing is owed any more; a box (also a
    /// newer one that the Mac sealed meanwhile) is opened and kept before the hub hears of it, so a hold never deletes
    /// a box whose code this phone does not keep. A copy that an earlier build kept with no `owed` record still looks
    /// once per launch and settles when the hub holds no box. Every refusal leaves what is owed alone, so the next
    /// look's GET decides and no temporary 409 (such as `hub_changed` or `hub_changed_sending`), 403, 404, 429 or 503
    /// leaves the sealed box on the hub for ever.
    func takeRecoveryCopy() async {
        guard features.contains("recovery_copy"), !recoveryTaken, let key, let database = snapshot?.db,
              ProcessInfo.processInfo.systemUptime - recoveryLooked >= 60, recoveryKey.exists else { return }
        recoveryLooked = ProcessInfo.processInfo.systemUptime
        let requested = hub
        if device == nil { await readDevice() }
        guard requested == hub, let name = device?.device else { return }
        let place = RecoveryCodeCopy.place(hub: requested, device: name)
        // (a hold owed to another hub or device is that one's: this one changes nothing of it)
        if recoveryCopy.held, let owed = recoveryCopy.owed, owed != place { return }
        func settled() {
            if recoveryCopy.owed == place { recoveryCopy.owe(nil) }
            if requested == hub { recoveryTaken = true }
        }
        do {
            guard let box = try await client.recoveryBox(device: name, hub: requested, key: key, database: database) else {
                // no box: the hub deleted it at the hold whose answer was lost, or it never sealed one yet
                if recoveryCopy.held || recoveryCopy.owed == place { settled() }
                return
            }
            guard let code = try recoveryKey.open(box, device: name), requested == hub else { return }
            let owedBefore = recoveryCopy.owed
            recoveryCopy.owe(place)
            do { try recoveryCopy.keep(code) } catch { recoveryCopy.owe(owedBefore); throw error }
            try await client.recoveryHeld(device: name, hub: requested, key: key, database: database,
                                          label: installation)
            settled()
        } catch {
            // No box yet, no answer, a refusal, or a box this key does not open: the next read looks again, and its
            // GET decides whether a box still stands.
        }
    }

    /// **One send of the same record at a time** (`pushGiving`, #192): Apple's token and a read that worked come at
    /// the same moment at a start, and both sent the token. A record of a hub that the phone left meanwhile is not kept.
    func givePushToken() async {
        guard supportsPush, let token = pushToken, let key, let database = snapshot?.db else { return }
        let requested = hub
        if device == nil { await readDevice() }
        guard requested == hub, let name = device?.device else { return }
        // A hub that seals what a ping says gets this phone's own key with the token (UI-API.md 1.76).
        let seal = features.contains("sealed_push") ? SealKey().current() : nil
        let given = [requested.absoluteString, database, name, token, seal == nil ? "" : "sealed"].joined(separator: "|")
        let inFlight = given + "|" + key
        guard pushGiven != given, pushGiving != inFlight else { return }
        pushGiving = inFlight
        defer { if pushGiving == inFlight { pushGiving = nil } }
        // An answer for a key that a new enrolment replaced meanwhile is not this phone's now: the token goes again
        // (`enrollAlone`).
        do {
            try await client.givePushToken(token, environment: PushRegistration.environment, seal: seal, device: name,
                                           hub: requested, key: key, database: database, label: installation)
            if requested == hub, self.key == key { pushGiven = given }
        } catch MobileError.refusal(let refusal, _) where refusal.status == 503 {
            // A hub that starts or is busy (bug 33): the next read tries again, as after no answer.
        } catch let error as MobileError where error.isDefinitive {
            // the hub said no: asking again at every read changes nothing
            if requested == hub, self.key == key { pushGiven = given }
        } catch {
            // No answer: the next read tries again. The app works without pings.
        }
    }
}
