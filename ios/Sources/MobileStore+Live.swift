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

    func takeRecoveryCopy() async {
        guard features.contains("recovery_copy"), !recoveryTaken, let key, let database = snapshot?.db,
              ProcessInfo.processInfo.systemUptime - recoveryLooked >= 60,
              recoveryKey.exists, !recoveryCopy.held else { return }
        recoveryLooked = ProcessInfo.processInfo.systemUptime
        if device == nil { await readDevice() }
        guard let name = device?.device else { return }
        do {
            guard let box = try await client.recoveryBox(device: name, hub: hub, key: key, database: database),
                  let code = try recoveryKey.open(box, device: name) else { return }
            try recoveryCopy.keep(code)
            try await client.recoveryHeld(device: name, hub: hub, key: key, database: database, label: installation)
            recoveryTaken = true
        } catch {
            // No box yet, no answer, or a box this key does not open: the next read tries again.
        }
    }

    func givePushToken() async {
        guard supportsPush, let token = pushToken, let key, let database = snapshot?.db else { return }
        if device == nil { await readDevice() }
        guard let name = device?.device else { return }
        // A hub that seals what a ping says gets this phone's own key with the token (UI-API.md 1.76).
        let seal = features.contains("sealed_push") ? SealKey().current() : nil
        let given = [hub.absoluteString, database, name, token, seal == nil ? "" : "sealed"].joined(separator: "|")
        guard pushGiven != given else { return }
        do {
            try await client.givePushToken(token, environment: PushRegistration.environment, seal: seal, device: name,
                                           hub: hub, key: key, database: database, label: installation)
            pushGiven = given
        } catch let error as MobileError where error.isDefinitive {
            pushGiven = given           // the hub said no: asking again at every read changes nothing
        } catch {
            // No answer: the next read tries again. The app works without pings.
        }
    }
}
