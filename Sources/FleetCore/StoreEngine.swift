import Foundation

/// **The one sync engine of the Mac's and the iPhone's stores** (R25: `FleetStore` and `MobileStore` each kept a copy
/// of it). It follows the hub's changes for the hub address and generation that its store reads: the stream of
/// `/ui/stream` from the cursor of the store's cache while the hub offers it (feature `ui_state_stream`), else one wait
/// on `/ui/wait` after another (feature `live_changes`). It keeps the stream's frames, in their order, until the store's
/// next read takes them (`takeFrames`), and **at most one wake goes to the store in two seconds**: the wakes inside them
/// fold into one at their end, which carries the newest token (`WakeCap`). Nothing of it is ever on the screen: a wait or
/// a stream that failed sets no error, and the next one waits 1 to 30 seconds.
///
/// The store keeps what is its own: its reading, its cursor's cache (`CursorCache`), its client and its key, which the
/// engine reaches through `Links`, on the main actor. **The store's calls take effect in the order in which it made
/// them** (`order`): a `stop` that the store made before a `follow` and that reaches the engine after it changes nothing,
/// so a store can stop from code that does not wait.
public actor StoreEngine {
    /// One follow: one hub address and generation, by the stream or by the wait.
    public struct Watch: Equatable, Sendable {
        public let hub: URL
        public let database: String
        public let stream: Bool
        public let id: Int
    }

    /// **What the engine asks of its store**, each on the main actor, where the store reads its own state.
    public struct Links: Sendable {
        /// The cursor that the stream of `watch` reads from (the cache's, else the reading's), or nil once the store
        /// streams no more: the hub stopped offering the cursor (a release that went back), and the next read starts
        /// the wait.
        let cursor: @MainActor @Sendable (_ watch: Watch) -> ClientStateDB.Cursor?
        /// One stream of the hub from `cursor`, which gives each frame to `receive` until the hub ends it.
        let stream: @MainActor @Sendable (_ watch: Watch, _ cursor: ClientStateDB.Cursor,
                                          _ receive: @Sendable (Data) async throws -> Void) async throws -> Void
        /// One wait on `/ui/wait` from `since`.
        let wait: @MainActor @Sendable (_ watch: Watch, _ since: LiveToken) async throws -> LiveAnswer
        /// The store takes a frame now (the iPhone: only while the app is in front).
        let takesFrames: @MainActor @Sendable () -> Bool
        /// A wake that the cap let go: the store reads again. `token`: the hub's newest change, or nil for a frame or for
        /// a generation that the hub no longer has.
        let wake: @MainActor @Sendable (_ token: LiveToken?) -> Void

        public init(cursor: @escaping @MainActor @Sendable (_ watch: Watch) -> ClientStateDB.Cursor?,
                    stream: @escaping @MainActor @Sendable (_ watch: Watch, _ cursor: ClientStateDB.Cursor,
                                                            _ receive: @Sendable (Data) async throws -> Void) async throws -> Void,
                    wait: @escaping @MainActor @Sendable (_ watch: Watch, _ since: LiveToken) async throws -> LiveAnswer,
                    takesFrames: @escaping @MainActor @Sendable () -> Bool = { true },
                    wake: @escaping @MainActor @Sendable (_ token: LiveToken?) -> Void) {
            self.cursor = cursor
            self.stream = stream
            self.wait = wait
            self.takesFrames = takesFrames
            self.wake = wake
        }
    }

    /// More frames than this wait only while reads fail: they go, and the next read takes the changes from the cache's
    /// cursor, which is the same.
    public static let framesHeld = 256

    private var watch: Watch?
    private var links: Links?
    private var watcher: Task<Void, Never>?
    private var watches = 0
    /// The order of the store's last call that took effect (`follow`, `stop`).
    private var lastOrder = 0
    /// The stream's frames that the next read applies, oldest first: every one, in its order.
    private var frames: [Data] = []
    /// Sticky flag set once `frames` overflows `framesHeld` so subsequent deltas are dropped until `takeFrames`/`dropFrames`/`end` (CLI-06).
    private var framesOverflowed = false
    private var cap = WakeCap()
    /// The wake that the cap holds for the end of its two seconds, while it waits.
    private var heldWake: Task<Void, Never>?
    /// The newest change that a held wake carries.
    private var wakeToken: LiveToken?

    /// `wakeEvery`: the cap's time, two seconds (`LiveChanges.cap`); a check shortens it.
    public init(wakeEvery interval: TimeInterval = LiveChanges.cap) { cap = WakeCap(interval: interval) }

    /// The follow that runs now, or nil.
    public var current: Watch? { watch }
    /// The frames that wait for the next read.
    public var framesWaiting: Int { frames.count }

    /// **Follows the hub of this reading**: its stream when `stream`, else the wait from `token`, for `hub` and
    /// `database`; nothing while `token` is nil (the hub does not offer the feature, or the iPhone's app is not in
    /// front). A follow of the same hub, generation and kind goes on as it is; any other ends the one before, its
    /// frames and its held wake. `order`: the store's count of its calls, which only grows.
    public func follow(hub: URL, database: String?, token: LiveToken?, stream: Bool, order: Int, links: Links) {
        guard order > lastOrder else { return }
        lastOrder = order
        if let watch, watch.hub == hub, watch.database == database, watch.stream == stream, token != nil {
            self.links = links
            return
        }
        guard watch != nil || token != nil else { return }
        end()
        guard let token, let database else { return }
        watches += 1
        let next = Watch(hub: hub, database: database, stream: stream, id: watches)
        watch = next
        self.links = links
        watcher = Task { [weak self] in
            if stream { await self?.runStream(next) } else { await self?.runWait(next, from: token) }
        }
    }

    /// **Ends the follow**, its frames and its held wake: another hub or generation, a forgotten fleet, or the
    /// iPhone's move to the back. A stop that the store made before its last `follow` changes nothing.
    public func stop(order: Int) {
        guard order > lastOrder else { return }
        lastOrder = order
        end()
    }

    /// **The frames that the next read applies**, oldest first, each one once: only those of the stream of `hub` and
    /// `database`, which the store reads now. A frame of a follow that ended never reaches another hub's cache.
    public func takeFrames(hub: URL, database: String?) -> [Data] {
        let taken = frames
        frames = []
        framesOverflowed = false
        guard let watch, watch.stream, watch.hub == hub, watch.database == database else { return [] }
        return taken
    }

    /// The frames that wait go: the cache that they would change went (`CursorCache.drop`).
    public func dropFrames() { frames = []; framesOverflowed = false }

    private func end() {
        frames = []
        framesOverflowed = false
        watcher?.cancel(); watcher = nil; watch = nil
        heldWake?.cancel(); heldWake = nil
        cap.reset(); wakeToken = nil
    }

    /// The stream, from the cursor that the store's cache holds at each connect. It ends when the store has no cursor to
    /// give (the hub no longer offers it), and then the store's next read starts the wait.
    private func runStream(_ watching: Watch) async {
        var delay = 1
        while !Task.isCancelled, watch == watching, let links,
              let cursor = await links.cursor(watching), cursor.db == watching.database, watch == watching {
            do {
                try await links.stream(watching, cursor) { [weak self] bytes in
                    guard let self else { throw CancellationError() }
                    try await self.take(bytes, from: watching)
                }
                delay = 1
            } catch {}
            guard !Task.isCancelled, watch == watching else { return }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(30, delay * 2)
        }
        if !Task.isCancelled, watch == watching { watcher = nil; watch = nil }
    }

    /// One frame of the stream: it waits for the store's next read, which applies every waiting frame in its order, and
    /// that read goes as any change of the hub's does: at most one in two seconds (`woke`).
    private func take(_ bytes: Data, from watching: Watch) async throws {
        guard watch == watching, !Task.isCancelled, let links, await links.takesFrames(), watch == watching else {
            throw CancellationError()
        }
        if framesOverflowed || frames.count >= Self.framesHeld {
            // Overflow: clear buffered frames and drop subsequent deltas until the next poll/takeFrames
            // so the store never applies a gapped tail frame (CLI-06).
            frames = []
            framesOverflowed = true
        } else {
            frames.append(bytes)
        }
        woke(nil)
    }

    /// One wait after another, each from the newest token, and a wake for each change. A changed generation ends it,
    /// because only the store's next read learns the new one, and that read starts the next follow.
    private func runWait(_ watching: Watch, from token: LiveToken) async {
        var live = LiveWatch(from: token)
        while !Task.isCancelled, watch == watching, let links {
            do {
                let started = ProcessInfo.processInfo.systemUptime
                let answer = try await links.wait(watching, live.since)
                guard !Task.isCancelled, watch == watching else { return }
                switch answer {
                case .token(let next):
                    switch live.answered(next, took: ProcessInfo.processInfo.systemUptime - started,
                                         jitter: .random(in: 0...1)) {
                    case .wake: woke(next)
                    case .wait: break
                    case .pause(let delay): do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    }
                case .generationChanged:
                    watcher = nil; watch = nil
                    woke(nil)
                    return
                }
            } catch {
                guard !Task.isCancelled, watch == watching else { return }
                do { try await Task.sleep(for: .seconds(live.failed(jitter: .random(in: 0...1)))) } catch { return }
            }
        }
    }

    /// A change that the hub announced, a frame, or a generation that it no longer has (nil). **At most one wake goes
    /// out in two seconds**: the ones inside them fold into one at their end, which carries the newest token.
    private func woke(_ token: LiveToken?) {
        wakeToken = token
        let now = ProcessInfo.processInfo.systemUptime
        switch cap.wake(at: now) {
        case .now: wakeStore()
        case .at(let time):
            heldWake = Task { [weak self] in
                try? await Task.sleep(for: .seconds(max(0, time - now)))
                guard !Task.isCancelled else { return }
                await self?.heldWakeEnds()
            }
        case .folded: break
        }
    }

    /// The held wake goes, unless the follow ended meanwhile (`end` stops its task).
    private func heldWakeEnds() {
        guard !Task.isCancelled else { return }
        heldWake = nil
        cap.fired(at: ProcessInfo.processInfo.systemUptime)
        wakeStore()
    }

    private func wakeStore() {
        guard let links else { return }
        let token = wakeToken
        Task { @MainActor in links.wake(token) }
    }
}
