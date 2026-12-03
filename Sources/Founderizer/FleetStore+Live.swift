import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation
import Observation
import OSLog

// The hub's live changes, which the shared engine follows (`StoreEngine`), and the page loops' naps.
extension FleetStore {
    // MARK: Live changes

    /// **A page loop that reads the hub naps here between two reads**, in place of a sleep. The nap ends after
    /// `seconds`, or as soon as a wake comes after it began: a change that the hub announced (at most one in two
    /// seconds) or the answer to a write of this Mac. True for a wake. It throws when its loop is cancelled, as a
    /// sleep does.
    @discardableResult
    func nap(_ seconds: Double) async throws -> Bool { try await wakes.nap(seconds) }

    /// **Follows the hub's changes from this read** (`StoreEngine`): its stream while the hub offers the cursor and this
    /// Mac holds the cache of this hub, else the wait on `/ui/wait` from the token of this read, and it stops when the
    /// feature goes away or the generation changes. A hub without it is read on the clocks, as before.
    func follow(_ fresh: HubState) {
        stateToken = fresh.liveToken
        let token = fresh.offersLiveChanges ? fresh.liveToken : nil
        let streams = fresh.ui_features?.contains(HubClient.streamFeature) == true && fresh.seq != nil && cursorCache.hub == hub
        let engine = engine, hub = hub, database = fresh.db, order = nextEngineOrder(), links = engineLinks()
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

    /// What the engine asks of this Mac: the cursor that its cache holds (else the window's), the stream of
    /// `/ui/stream`, the wait of `/ui/wait`, and the wake.
    func engineLinks() -> StoreEngine.Links {
        let client = client
        return StoreEngine.Links(
            cursor: { [weak self] watch in
                guard let self, self.state?.ui_features?.contains(HubClient.streamFeature) == true else { return nil }
                return ((try? self.cursorCache.store?.cursor()) ?? nil)
                    ?? self.lastWindow?.seq.map { ClientStateDB.Cursor(db: watch.database, seq: $0) }
            },
            stream: { watch, cursor, receive in
                try await client.stream(at: watch.hub, cursor: cursor, view: .desktop, receive: receive)
            },
            wait: { watch, since in
                try await LiveChangesClient().wait(hub: watch.hub, database: watch.database, since: since)
            },
            wake: { [weak self] token in self?.wake(token) })
    }

    /// One wake of the engine: the state is read, unless its newest read already shows the change (`token`), and every
    /// page loop that naps reads its own part now.
    func wake(_ token: LiveToken?) {
        let covered = token.flatMap { change in stateToken.map { $0.covers(change) } } ?? false
        if !covered { Task { await refresh() } }
        wakes.wake()
    }
}
