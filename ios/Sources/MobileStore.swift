import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

/// The three items of the bottom bar.
enum MobileTab: String, Hashable, CaseIterable { case chats, needs, tasks }

/// Where this phone's own key for the hub stands now.
enum KeyState: Equatable {
    /// This phone has no key. It sends no bearer token, which is right from the owner's own Mac address.
    case none
    /// A key is in the keychain and is not unlocked yet.
    case locked
    /// The key is in memory for as long as the app is in front.
    case ready
    /// The keychain did not give the key, in its own words.
    case failed(String)
}

/// The age of the last read that worked, as the pages need it (`MobileStore.freshness`): it has a value of its own only
/// when the reading turns current or old, so a page that asks whether it is current draws again only then.
enum ReadFreshness: Equatable, Sendable {
    /// No read of this hub worked yet.
    case never
    /// The last read that worked is younger than the slowest read cadence and the client's own timeout.
    case recent
    /// It is older.
    case old
}

/// Why the last read of the hub failed (`MobileStore.readFailure`): it got no answer, or the hub answered and said no
/// for good, in its own words.
enum ReadFailure: Equatable {
    case noAnswer(String)
    case refused(String)

    init(_ error: Error) {
        let words = error.localizedDescription
        self = (error as? MobileError)?.isDefinitive == true ? .refused(words) : .noAnswer(words)
    }

    var words: String {
        switch self { case .noAnswer(let words), .refused(let words): words }
    }

    var refused: Bool { if case .refused = self { true } else { false } }
}

/// Where the app stands, as `MobileStore.setForeground` heard it. `reads`: the read loop runs, which it never does in
/// the app that hosts the unit tests.
enum AppPresence: Equatable {
    /// In front.
    case front(reads: Bool)
    /// Behind, while a live talk keeps the key and the reads (`MobileStore.talkKeeps`).
    case behindTalking(reads: Bool)
    /// Behind: nothing reads, and the key goes (`lockKeyAtTheLeave`).
    case behind

    var inFront: Bool { if case .front = self { true } else { false } }
    var behindTalking: Bool { if case .behindTalking = self { true } else { false } }
    var reads: Bool {
        switch self {
        case .front(let reads), .behindTalking(let reads): reads
        case .behind: false
        }
    }
}

/// What a leave of the front still holds for the answers that wait to go (`MobileStore.lockKeyAtTheLeave`). Each hold
/// has iOS's time in the background, its own mark and the watch that ends it: a watch or an expiry of an earlier leave
/// never ends a later one.
enum LeaveHold {
    case none
    /// The key stays in memory until each answer that waits has started with it.
    case keepsKey(time: UIBackgroundTaskIdentifier, mark: UUID, watch: Task<Void, Never>)
    /// The key went; iOS's time lasts until the last send of the leave has its answer.
    case awaitsReceipts(time: UIBackgroundTaskIdentifier, mark: UUID, watch: Task<Void, Never>)

    var keepsKey: Bool { if case .keepsKey = self { true } else { false } }
    var mark: UUID? {
        switch self {
        case .none: nil
        case .keepsKey(_, let mark, _), .awaitsReceipts(_, let mark, _): mark
        }
    }
    var time: UIBackgroundTaskIdentifier {
        switch self {
        case .none: .invalid
        case .keepsKey(let time, _, _), .awaitsReceipts(let time, _, _): time
        }
    }
}

/// One staged file's upload (`MobileStore.uploads`): it waits for this phone's key, or its send is on its way.
enum UploadPhase {
    case waitsForKey
    case sending(Task<MessageAttachment, Error>)
}

/// **The callers that wait for one kind of event** (`MobileStore.keySignal`, `fileReadSignal`, `laneSignal`), each until
/// an event after its mark, its own cancellation, or the end of this holder. **No wake is ever lost**: each event moves
/// the holder's version under its lock, and a caller takes its mark (`mark()`) on its own actor *before* it looks at
/// its condition, then waits from that mark (`wait(for:since:)`); an event that came anywhere in between — while the
/// call hops off the caller's actor, before its continuation is kept — moved the version, and the wait returns at once.
/// A lock and not an actor: a cancellation resumes its caller at once, from any thread. Every event wakes the callers
/// of its key, and a caller looks at its condition again after each wake (a mark is of the holder, not of a key).
final class WaitSignal<Key: Hashable & Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var version: UInt64 = 0
    private var waiters: [Key: [UUID: CheckedContinuation<Void, Never>]] = [:]

    init() {}
    /// (A caller's frame holds this holder while it waits, so none is left here at its end; this resumes any all the
    /// same.)
    deinit { fireAll() }

    /// The version now: take it before the condition that decides whether to wait.
    func mark() -> UInt64 { lock.withLock { version } }

    /// Waits until an event after `mark` (`fire(key)` or `fireAll()`), or until this task is cancelled. It returns at
    /// once when one came since the mark.
    func wait(for key: Key, since mark: UInt64) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // (under the lock, so an event or a cancellation either finds this caller or came before it and is seen
                // here)
                let goesOn = lock.withLock { () -> Bool in
                    guard version == mark, !Task.isCancelled else { return true }
                    waiters[key, default: [:]][id] = continuation
                    return false
                }
                if goesOn { continuation.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                let waiter = waiters[key]?.removeValue(forKey: id)
                if waiters[key]?.isEmpty == true { waiters[key] = nil }
                return waiter
            }
            waiter?.resume()
        }
    }

    /// Every caller that waits for `key` goes on, and a wait from an earlier mark does not begin.
    func fire(_ key: Key) {
        let woken = lock.withLock { () -> [UUID: CheckedContinuation<Void, Never>]? in
            version &+= 1
            return waiters.removeValue(forKey: key)
        }
        guard let woken else { return }
        for waiter in woken.values { waiter.resume() }
    }

    /// Every caller that waits goes on, and a wait from an earlier mark does not begin.
    func fireAll() {
        let woken = lock.withLock { () -> [Key: [UUID: CheckedContinuation<Void, Never>]] in
            version &+= 1
            let all = waiters
            waiters = [:]
            return all
        }
        for group in woken.values { for waiter in group.values { waiter.resume() } }
    }
}

/// **The store's tasks that end with the store** (`MobileStore.ownTasks`): each in its slot, where a new task cancels the
/// one before it, and the holder's end cancels every one that is left. They hold the store weakly while they sleep, so
/// a store that a check lets go cancels its timers and watches (a timer of 60 seconds, a watch of 250 ms) through this
/// holder; a send again holds the store while it waits for a lane, and ends at that wait's end or at the change of its
/// generation (`cancelAll`). A task that removes itself from its slot names its own token (`start`, `forget(_:token:)`),
/// so an old task that ends never removes the newer task of its slot.
final class TaskSlots: @unchecked Sendable {
    enum Slot: Hashable, Sendable {
        /// The first read's one-second hold after a return (`holdFirstRead`).
        case firstRead
        /// The watch of a leave's hold (`lockKeyAtTheLeave`).
        case leave
        /// The timer or the watch of an item's answer (`AnswerStage`).
        case answer(Int)
        /// A send again of a message under a card or a Pause (`goesAgainWhenFree`).
        case replay(UUID)
        /// A send again by itself of an answer that got no answer (`resendUnanswered`).
        case resend(UUID)
    }

    private let lock = NSLock()
    private var tasks: [Slot: (token: UUID, task: Task<Void, Never>)] = [:]

    init() {}
    deinit { for held in tasks.values { held.task.cancel() } }

    /// The task of this slot now; the one before it, if any, is cancelled.
    func replace(_ slot: Slot, with task: Task<Void, Never>) { put(slot, UUID(), task) }

    /// The task that `make` makes with its own token, in this slot now; the one before it, if any, is cancelled.
    func start(_ slot: Slot, _ make: (UUID) -> Task<Void, Never>) {
        let token = UUID()
        put(slot, token, make(token))
    }

    private func put(_ slot: Slot, _ token: UUID, _ task: Task<Void, Never>) {
        lock.withLock { tasks.updateValue((token, task), forKey: slot) }?.task.cancel()
    }

    /// The slot's task is cancelled and leaves it.
    func cancel(_ slot: Slot) { lock.withLock { tasks.removeValue(forKey: slot) }?.task.cancel() }

    /// The slot's task leaves it, not cancelled: its owner ended it, or its own end runs.
    func forget(_ slot: Slot) { lock.withLock { _ = tasks.removeValue(forKey: slot) } }

    /// The slot's task leaves it, only while it is the task of `token`: a task's own end.
    func forget(_ slot: Slot, token: UUID) {
        lock.withLock { if tasks[slot]?.token == token { tasks[slot] = nil } }
    }

    func contains(_ slot: Slot) -> Bool { lock.withLock { tasks[slot] != nil } }

    /// Every task of the slots that `matches` names is cancelled and leaves its slot.
    func cancelAll(where matches: (Slot) -> Bool) {
        let gone = lock.withLock { () -> [Task<Void, Never>] in
            let slots = tasks.keys.filter(matches)
            return slots.compactMap { tasks.removeValue(forKey: $0)?.task }
        }
        for task in gone { task.cancel() }
    }
}

/// Where the pages read their fleet from (`MobileStore.source`). The sample keeps what it set aside when it opened —
/// the drafts that look like a key, which are in memory only, and the composers' files — and only its end gives them
/// back; outside the sample there is nothing set aside to give back or to lose.
enum FleetSource {
    /// The phone's own hub, or none yet (`hasNoHub`).
    case own
    case sample(BeforeSample)

    struct BeforeSample {
        /// The chats' drafts and the answers' drafts that look like a key (`keepChatDrafts`, `keepAnswerDrafts`).
        let keyDrafts: [String: String]
        let keyAnswers: [String: String]
        let staged: [String: [FleetCore.StagedFile]]
    }

    var isSample: Bool { if case .sample = self { true } else { false } }
}

/// **Where the read of one task's page stands, while the phone holds no page of it** (#199). The task's page drew
/// "This task is not here" for a task with no head while its read was on its way, and a task that the hub does not have
/// (404) failed the whole read of the fleet at each pass.
enum TaskRead: Equatable, Sendable {
    /// Its first read is awaited since then: the loading line's second counts from it (`MobileStore.settle`).
    case awaited(since: ContinuousClock.Instant)
    /// The hub has no task of that number.
    case missing

    /// Since when its first read is awaited, or nil.
    var since: ContinuousClock.Instant? { if case .awaited(let since) = self { since } else { nil } }
}

/// **The correction that the chat's composer writes** (#188): the message of this phone that he corrects, the chat
/// that it stands in, and the words of the correction. One value: the message and its words were two fields, and the
/// chat was none, so the composer of every other chat with a message to correct wrote this correction too.
struct ChatCorrection: Equatable, Sendable {
    /// The chat of the message; nil only for one that the old two fields began (`MobileStore.correcting`).
    let agent: String?
    let item: MobileChatItem
    var text: String
}

/// The one state of Fleet Mobile: where the owner is, what the hub last said, this phone's key, and the request that
/// waits for its receipt.
///
/// It reads the phone's own routes (UI-API.md, "The owner's phone"): `GET /ui/mobile` for the heads of the whole
/// fleet with an `ETag`, and one page at a time for a conversation and for a task. It reads only while the app is in
/// front, every 10 seconds with a chat or a task open and every 30 seconds otherwise, so an unchanged fleet costs six
/// empty answers in a quiet minute. On a hub with the change signal (`live_changes`, UI-API.md 1.47) it also waits on
/// `GET /ui/wait` while it is in front, and reads the moment the hub says that something changed.
///
/// It writes as the Mac app writes, with the same four rules (MOBILE-APP.md 5.4 and 10): the request goes into the
/// Outbox **before** the send and keeps its number across launches; one request waits at a time; a refusal that is
/// not definitive keeps the request for Retry; and a 422 takes the refused text off the phone at once.
@MainActor @Observable
final class MobileStore {
    // MARK: Where the owner is

    var tab: MobileTab = .chats
    /// The Chats stack: an agent's chat and its own page over it, or Settings and Add this phone under it.
    var chatRoute: [ChatsRoute] = []
    /// The Tasks stack: the task whose page is open.
    var taskRoute: [Int] = []
    /// The chat on screen: the last page of the Chats stack, when that page is a chat **and Chats is the tab on
    /// screen**. A chat left open under another tab is not on screen: its replies are not seen, and it reads at the
    /// resting cadence.
    var openChat: String? {
        guard tab == .chats, case .chat(let name) = chatRoute.last else { return nil }
        return name
    }
    /// The task whose page is on screen, by the tab on screen: on Chats the last page of its stack, when a row of a
    /// chat opened a task (`ChatsRoute.task`); on Tasks the last page of its stack; on Needs you none. A task left open
    /// in the other stack is not on screen.
    var openTask: Int? {
        switch tab {
        case .chats:
            if case .task(let id) = chatRoute.last { return id }
            return nil
        case .tasks: return taskRoute.last
        case .needs: return nil
        }
    }
    /// A chat or a task is open, so the app reads more often.
    var detailIsOpen: Bool { openChat != nil || openTask != nil }
    /// Seconds between two reads. A waiting request reads often too, so its receipt shows soon.
    var readSeconds: Int { detailIsOpen || pending != nil ? 10 : Self.restingSeconds }
    /// The cadence of a tab with nothing waiting: the slowest one.
    static let restingSeconds = 30

    // MARK: What the hub said

    var snapshot: MobileSnapshot? {
        // Each agent's role, for every line of the app that names an agent (`AgentNames`), as on the Mac.
        didSet {
            AgentNames.shared.read((snapshot?.agents ?? []).map { ($0.name, $0.title) })
            // Siri learns the agents' names of a new reading, once for each change (`SiriApp.agentsRead`)
            SiriApp.agentsRead(snapshot?.agents ?? [])
            // The heads that carry an ask as FleetCore's tasks, once for each reading: a chat reads them at every
            // frame (`asks(in:)`). A reading with no ask costs nothing.
            readAskTasks()
        }
    }
    @ObservationIgnored var endedAsks: [String: EndedAsks] = [:]
    /// When a read of the ended heads last failed: the next one waits a minute.
    @ObservationIgnored var endedFailed: Date?

    /// The open and the recent task heads as FleetCore's tasks, when one of them carries an ask, else none.
    @ObservationIgnored var askTasks: [FleetTask] = []
    /// The asks that those heads name, by request_id in lower case.
    @ObservationIgnored var askIDs: Set<String> = []
    /// Each chat's rows of its asks, with what they were made of: a chat draws again at each key that he types.
    @ObservationIgnored var askRowsKept: [String: (made: String, rows: [String: [ChatAskRow]])] = [:]

    /// The tag of the body that `snapshot` came from. The next read sends it, and an unchanged fleet answers 304.
    @ObservationIgnored var etag: String?
    /// When that body arrived, so that the ages on screen keep moving while the hub answers 304.
    @ObservationIgnored var snapshotAt: Date?
    /// The hub's feature names, which say what the owner may write. They come with the compact read.
    var features: Set<String> = []
    /// When the last read that worked ended. **No page follows it** (slice 5): it changes at every read, so each page
    /// that asked whether it is current drew again at every read, also when nothing changed. The pages follow
    /// `freshness`, which this judges again at each change, and Settings' "Last reading" follows `ageClock`.
    @ObservationIgnored var lastRead: Date? { didSet { judgeFreshness() } }
    /// **Whether the last read that worked is recent** (`answersWrites`): it changes only when the reading turns current
    /// or old — at a read that worked, at the one wake when its age passes the slowest cadence and the client's timeout
    /// (`freshnessWake`), and at a change of hub — and never at a read that changed nothing.
    var freshness = ReadFreshness.never
    @ObservationIgnored var freshnessWake: Task<Void, Never>?
    /// **The clock of the ages on screen** (`hubNow`): the time of a read's end, at most once in each read cadence
    /// (`readTimeMoves`), so the ages move as the reads come and an unchanged fleet's quicker reads draw nothing again.
    var ageClock = Date()
    /// **The day of the times that name a day** (`hubNowOfTheDay`, a chat row's `ChatList.time`): it moves at the first
    /// read's end of a new day.
    var ageDay = Calendar.current.startOfDay(for: Date())
    /// **Why the last read failed** (`ReadFailure`), or nil after a read that worked: one value, so a failure's words
    /// and whether the hub itself refused it never disagree. `readError` and `readWasRefused` read it.
    var readFailure: ReadFailure?
    /// Why the last read failed, in the hub's words or the system's; nil after a read that worked.
    var readError: String? { readFailure?.words }
    /// The hub itself refused the read, so reading again changes nothing until something else does. Then its own
    /// reason is what the owner needs: "unavailable" would be wrong, because the hub answered.
    var readWasRefused: Bool { readFailure?.refused == true }
    /// The hub's `auth` reason when it refused this device, so that Settings can offer the right next step. A read sets
    /// and clears it; any other route only sets it (`learnAuth`): a write that failed for another reason never takes
    /// away what a read learned.
    var authProblem: String?
    var refreshing = false
    /// **The first read of this launch is on its way and younger than a second.** Until it answers, the pages show
    /// the fleet this phone kept from its last launch as it was, or nothing of it when none was kept — no empty list,
    /// no line about the hub — so the fleet comes in one frame. The phone said "Reading the hub…" in orange over "No
    /// agents read" for 163 ms at every cold start.
    var firstReadWaits = true
    /// The time of the last read attempt. **No page follows it** (slice 5): every read set it, so each page that read it
    /// drew again with nothing changed. The ages on screen follow `ageClock`, which a read's end moves once in a cadence.
    @ObservationIgnored var clock = Date()
    /// **A request of a read has taken more than its hold, and no read has answered since** (D-1 rule 2; fix round 3d,
    /// as the Mac's `readHeld`): the reading it reads again is old from then on, and looks old until a read answers.
    /// After a return, a read that took longer than its first second left the old reading looking current until it
    /// answered: up to its 10-second limit on a hub that holds it. It outlives a read that failed: the old look never
    /// goes before an answer.
    var readHeld = false
    /// How long the slowest request of the last read that answered took, and of the read on its way (`readHold`).
    @ObservationIgnored var lastRequestTook: Duration = .zero
    @ObservationIgnored var slowestRequest: Duration = .zero

    /// One agent's conversation, oldest first, and the cursor of its last page.
    var chatItems: [String: [MobileChatItem]] = [:]
    /// In-memory edited draft email bodies for hub-executed `draft` proposals (`need_proposal`, API 1.429).
    var proposalDrafts: [Int: String] = [:]
    /// **The agent's words that came into its chat while he had it open**, by agent, with when they came: they fade in
    /// from then, as the Mac's reply does (fix round 2, item 75; fix round 3d). The items a chat opened with, and its
    /// first read, draw at once.
    var arrivals: [String: [String: Date]] = [:]
    @ObservationIgnored var chatCursor: [String: Double] = [:]
    /// The hub generation of the chats that this phone kept from its last launch, until a read names the generation.
    @ObservationIgnored var keptDatabase: String?
    /// Where the chats are kept between launches (`keepChats`).
    let chatsFile: URL
    /// Where the last compact read is kept between launches (`keepSnapshot`).
    let snapshotFile: URL
    /// The writes of those two files, off the main actor and at most once in `keptWait` each (`KeptWrites`).
    let keptWrites = KeptWrites()
    /// How long a kept file's next write may wait after its last one: 5 seconds while the app is in front, and the app's
    /// leave writes what waits at once (`flushKept`). The app that hosts the checks writes at once, as before, so that
    /// no write of one check lands after the next check put its files back; a check of the waits sets its own.
    @ObservationIgnored var keptWait: TimeInterval = MobileStore.hostsTests ? 0 : 5
    /// The hub's cursor read-model of one hub (`mobileReading`; `CursorCache`), beside the kept compact read.
    @ObservationIgnored lazy var cursorCache = CursorCache(folder: snapshotFile.deletingLastPathComponent(),
                                                                   view: .mobile)
    /// The uptime of the last whole read of the cursor's view (`mobileReading`).
    @ObservationIgnored var cursorWhole: TimeInterval?
    /// The chats whose changes come with the cursor's deltas (`takeChatChanges`) after their first page.
    @ObservationIgnored var indexedChats = Set<String>()
    /// The newest line of each chat that a read in the background already took, so that one change is one read.
    @ObservationIgnored var chatsReadAt: [String: Double] = [:]
    @ObservationIgnored var chatsReading: Task<Void, Never>?
    /// One task with its notes, and the number of the last note that the phone has.
    var taskPages: [Int: MobileTaskPage] = [:]
    @ObservationIgnored var taskCursor: [Int: Int] = [:]

    // MARK: This device

    var addressText: String
    var hub: URL
    var addressError: String?
    /// Saved hub addresses (normalized URL strings) in display order.
    var savedHubs: [String] = []
    /// Friendly display names for saved hubs, keyed by normalized hub URL (`DeviceKey.normalizedHubKey`).
    var savedHubNames: [String: String] = [:]
    /// Whether the active hub answered `GET /claim` with 200 (waiting for an initial owner claim).
    var hubUnclaimed = false
    /// Whether a freshly claimed hub is currently booting (`hub.sh` starting `fleet-hub.service`), suppressing
    /// false disconnect banners while polling `/ui/mobile`.
    var hubStarting = false
    /// Poll interval while waiting for a freshly claimed hub to come online (2 s in the app).
    @ObservationIgnored var claimBootPollInterval: Duration = .seconds(2)
    /// Maximum wait window for a freshly claimed hub to come online (60 s in the app).
    @ObservationIgnored var claimBootTimeout: Duration = .seconds(60)
    /// Brief post-claim refresh retry while `hubsetup.py` finishes starting `fleet-hub.service`.
    @ObservationIgnored var claimRefreshTask: Task<Void, Never>?
    /// **Where the pages read their fleet from** (`FleetSource`): the phone's own hub (or none yet), or the sample fleet
    /// with what it set aside when it opened, which only its end gives back.
    var source: FleetSource = .own
    /// **The sample fleet is open** (`SampleFleet.swift`): the pages read it in place of a hub, until the owner leaves
    /// it or adds this phone. It lasts one launch: at its next start, a phone with no hub offers it again.
    var sample: Bool { source.isSample }
    /// The built-in address, which names no hub (`HubClient.defaultAddress`).
    static let noHub = try! MobileClient.address(defaultAddress)
    /// The client label of every write of this installation, as the plan asks (MOBILE-APP.md 6.3).
    let installation: String
    /// The base keychain holder (default `"device-key"`). A check gives a holder of its own (`DeviceKey(account:)`),
    /// so that it never touches the key of an enrolled phone. Each real hub gets its own scoped item via `forHub(_:)`.
    let baseDeviceKey: DeviceKey
    /// The keychain holder for the active hub (or the legacy unscoped holder when this phone has no hub yet).
    var deviceKey: DeviceKey {
        if hasNoHub { return baseDeviceKey }
        if sample {
            let saved = Self.savedHub()
            return saved == Self.noHub ? baseDeviceKey : baseDeviceKey.forHub(saved)
        }
        return baseDeviceKey.forHub(hub)
    }
    /// This phone's signing key, its recovery key and its copy of the recovery code, in the keychain. A check gives
    /// items of its own, as it does for the key.
    let signingKey: DeviceSigningKey
    let recoveryKey: DeviceRecoveryKey
    let recoveryCopy: RecoveryCodeCopy
    var keyState: KeyState = .locked {
        // a file that waits for the key goes up once it is in hand, or stops when it can never be (`wait(on:while:)`)
        didSet { if keyState != oldValue { keyMoved() } }
    }
    /// The key while the app is in front. The keychain gives it once, behind the owner's presence; it is dropped when
    /// the app leaves the front and it is written nowhere else.
    @ObservationIgnored var key: String?
    /// This phone as the hub names it, from `GET /ui/owner/devices`.
    var device: MobileDevice?

    // MARK: What the owner writes

    /// Partitioned outbox lanes read at each start, so interrupted writes across scopes are never lost or duplicated.
    var outboxQueue = OutboxQueue()
    @ObservationIgnored var laneWaiters = LaneWaiters()
    /// The reads that the sends of each lane make as they end, while they run (`drain`).
    var endingReads: [OutboxScope: Int] = [:]
    /// **What came of a request whose caller waits for it** (R23), by its number: the hub's own receipt or a read that
    /// holds it confirmed it (`finish`). A request that leaves without it (refused, left behind a refusal of login text,
    /// gone with its hub or generation) was not sent, and its caller hears so (`dispatch`).
    @ObservationIgnored var awaited: Set<UUID> = []
    @ObservationIgnored var confirmedIDs: Set<UUID> = []
    /// A message that the hub confirmed and that its chat has not read back yet. Its bubble stays until the message
    /// itself takes its place, in one frame: it went from the screen at the receipt and came back with the next read,
    /// one or two round trips later.
    var delivered: PendingRequest?
    /// **His answers in words that the hub confirmed and that their chat has not read back yet** (the owner, 14
    /// November 2026: "When I reply to a card, the conversation should follow!"): each is his message in the chat of
    /// the agent that asked, so its bubble stays from the send until that chat's read brings the message itself. A
    /// list of their own, beside `delivered`: one slot for both let a message that he sent next take an answer's
    /// bubble away, and an answer a message's (the review of that day).
    var deliveredAnswers: [PendingRequest] = []
    /// The request numbers of the answers in words that the hub took from this phone, until the hub or its generation
    /// changes: the chat knows by them that an answer's words are his own and not a pressed option's, also when they
    /// are an option's own words and the reading still has the request open (`ChatPage.entries`).
    var writtenAnswers: Set<String> = []
    /// Why the Outbox cannot be used. While it is set, nothing is sent: a request that cannot be saved could be sent
    /// twice.
    var storageError: String?
    /// The system's own words for that failure. VoiceOver reads them as the line's value; the line says in plain words
    /// what failed and what stays safe, and never carries the system's text.
    var storageErrorDetail: String?
    /// What the owner must know about the last send, or nil after one that the hub confirmed.
    var sendError: String?
    /// How often the hub refused registered login text (422). A view that holds text of its own watches it.
    var secretRefusals = 0
    /// **The hold that the line of each card's box stands for** (`NeedKeyHold`, #194), by the item and the box: his Send
    /// held back words that look like a key. Here and not in the card's view, so every card of a request (on Needs you
    /// and in its agent's chat) shows the same line; a box shows it only for its words now, on the hub and generation
    /// that the store reads (`isCurrent`).
    var needKeyHolds: [NeedKeyBox: NeedKeyHold] = [:]
    struct NeedKeyBox: Hashable, Sendable {
        let need: Int
        let box: NeedKeyHold.Box
    }
    func needKeyHold(_ need: Int, _ box: NeedKeyHold.Box) -> NeedKeyHold? { needKeyHolds[NeedKeyBox(need: need, box: box)] }
    func setNeedKeyHold(_ hold: NeedKeyHold?, _ need: Int, _ box: NeedKeyHold.Box) {
        let key = NeedKeyBox(need: need, box: box)
        if needKeyHolds[key] != hold { needKeyHolds[key] = hold }
    }
    /// One draft for each agent's chat, by its name (`drafts`), and one for the answer of each open item of Needs you,
    /// by its number (`answers`). Both are kept across a force quit, **but not a draft whose words look like a key**, a
    /// chat's (`keepChatDrafts`) or an answer's (`keepAnswerDrafts`): it stays in memory only, so a force quit loses
    /// it, the price of no key on the phone's disk. Each follows its generation (`composersPlace`, `answersPlace`).
    /// The keys are the Mac app's, because `Outbox.rejectSecret` removes exactly these on a 422; this app has its own
    /// `UserDefaults`, so the two apps never share a draft.
    var drafts: [String: String]
    /// Compact quoted reply chips staged in each agent's chat composer, in memory only (`chat-quote-reply-2026-12-02`).
    var stagedQuotes: [String: [ChatQuote]] = [:]
    var answers: [String: String]
    /// The generation that the answers' drafts belong to (`readSnapshot`), kept with them: an item's number names
    /// another item in another generation. The generation alone, not the hub's address: the hub's database id is
    /// random for each database, so two hubs never share one, and the same fleet at another address (a new link, a
    /// restore to a new server, the address written another way) keeps its drafts.
    @ObservationIgnored var answersPlace: String?
    /// **The correction that he writes now** (`ChatCorrection`), or nil. The correction is not a draft: it stands for one
    /// message of one chat, so it ends with the send or with Cancel.
    var correction: ChatCorrection?
    /// The message of this phone that the owner corrects now, and the text of the correction: the two fields of
    /// before, over `correction`.
    var correcting: MobileChatItem? {
        get { correction?.item }
        set {
            guard let newValue else { correction = nil; return }
            if correction?.item.key != newValue.key { correction = ChatCorrection(agent: nil, item: newValue, text: "") }
        }
    }
    var correctionText: String {
        get { correction?.text ?? "" }
        set { correction?.text = newValue }
    }

    /// **The correction that the composer of this chat writes**: the one that he opened in this chat, while its message
    /// is still the one that the phone offers to correct there (`canCorrect`).
    func correction(in name: String) -> ChatCorrection? {
        guard let correction, correction.agent ?? name == name, canCorrect(correction.item, in: name) else { return nil }
        return correction
    }
    /// The hub takes 1 to 16,000 characters in a message or an answer. A message that carries a file may have none.
    nonisolated static let textLimit = 16_000
    /// Owner feature `attachments`: the files that the owner picked for each chat and each open item, by the key of
    /// that composer. They are kept across a force quit, as the drafts are; the bytes of one that is not on the hub
    /// yet wait beside the Outbox, so a crash in the middle loses nothing and sends nothing twice.
    var staged: [String: [StagedFile]] = [:]
    /// **The generation that the chats' drafts and the staged files belong to** (`readSnapshot`; the hub's `db`, random for
    /// each database), kept with them as "composersPlace": a file's number, and an item's, name another one in another
    /// generation. The hub's address is not part of it: the same generation at another form of the address (a new code
    /// link, a restore to a new server that keeps the database, the address typed another way) is the same fleet.
    @ObservationIgnored var composersPlace: String?
    /// **The voice notes of the sample fleet**, by number: once a recording ends, its sound is on this phone in memory
    /// only. It goes when nothing holds it any more (`dropLooseSampleSounds`), and all of them go with the sample
    /// (`stageInSample`).
    var sampleSounds: [Int: MessageAttachment] = [:]
    /// The number of the sample's newest sound. It only goes down, so no number is given twice.
    @ObservationIgnored var lastSampleSound = 0
    /// **Each upload that runs now, by the file's own number, and where it stands** (`UploadPhase`): it waits for this
    /// phone's key, or its send is on its way. One entry for each file, so no file goes up twice at once.
    var uploads: [UUID: UploadPhase] = [:]
    /// The uploads that run now, by their own number: those that wait for the key too, whose chip shows the same mark.
    var uploading: Set<UUID> { Set(uploads.keys) }
    /// The send of each upload that runs now, by the file's own number: the X of a file that goes up stops it
    /// (`removeStaged`).
    var uploadSends: [UUID: Task<MessageAttachment, Error>] {
        uploads.compactMapValues { if case .sending(let send) = $0 { send } else { nil } }
    }
    /// The calls that wait for the key, a staged file's removal or a move to another hub (`wait(on:while:)`).
    let keySignal = WaitSignal<Int>()
    /// iOS's time in the background for each upload that runs now, by the file's own number (`holdFileTime`).
    @ObservationIgnored var fileTime: [UUID: UIBackgroundTaskIdentifier] = [:]
    /// The composers whose files go up now, one after the other (`sendStaged`).
    @ObservationIgnored var stagedSenders: Set<String> = []
    /// The bytes of the 12 files that the pages read last, by attachment number (`AttachmentCache`). A page reads them
    /// through `heldBytes(of:)`: a number can name another file.
    var fileBytes = AttachmentCache(limit: 12)
    var fileReads: Set<FileKey> = []
    /// The callers that wait for the end of a read of a file that runs (`untilReadEnds`).
    let fileReadSignal = WaitSignal<FileKey>()
    /// One more at each new hub or hub generation (`forgetGeneration`): a read that one overtook keeps nothing, and a
    /// picture's tile that SwiftUI kept reads its file again.
    var filesGeneration = 0
    /// The pictures of the chats, drawn once from their bytes, by attachment number, each with the SHA-256 of its
    /// file: a chat draws them in its first frame, and its body never decodes an image.
    var pictures: [Int: (sha256: String, image: CGImage)] = [:]
    @ObservationIgnored var pictureOrder: [Int] = []
    /// The pictures that the background reads (`readPictures`) still have to bring, and the ones that did not come.
    @ObservationIgnored var picturesWaiting: [MessageAttachment] = []
    @ObservationIgnored var picturesFailed: Set<FileKey> = []
    /// The pictures whose bytes did not come, which their tile says, with its ↻ (D-7).
    var notLoaded: Set<FileKey> = []
    @ObservationIgnored var picturesReading: Task<Void, Never>?
    @ObservationIgnored var stagedThumbs: [UUID: CGImage] = [:]
    /// What went wrong with a file that the owner picked or opened, in plain words; nil when nothing did.
    var fileError: String?
    /// The system's own words for it, when it gave some, as the line's value for VoiceOver.
    var fileErrorDetail: String?
    /// The system's own words for an enrollment that failed on this phone, as the problem line's value for VoiceOver.
    var enrollDetail: String?

    /// The one client of every read and write. It answers the sample fleet's address itself (`SampleHub`), and only
    /// that address, so a request to the sample never leaves the phone, also when it was on its way at Leave. A check
    /// gives a client of its own, which counts what would leave the phone.
    let client: MobileClient
    let outbox: Outbox
    /// Where the bytes of a file that is not on the hub yet wait, beside the Outbox.
    let stagedDirectory: URL
    var reading: Task<Void, Never>?
    /// The reads: one that is asked for while one is on its way runs once more, and none is dropped.
    let reads = RunAgain()
    /// **The engine that follows the hub's changes** (`StoreEngine`, the Mac's too): the stream or the wait, its frames
    /// for the next read, and at most one read in two seconds for them.
    let engine = StoreEngine()
    /// This store's count of its calls to the engine, which only grows (`StoreEngine.follow`, `stop`).
    @ObservationIgnored var engineOrder = 0
    /// When the last read ended, on a clock that only goes forward. The read on the clock counts from it.
    @ObservationIgnored var lastReadUptime: TimeInterval?
    /// One keychain read at a time. Asking twice puts two prompts on the screen and the owner answers neither. The line
    /// over the page reads it (`unavailableWords`), so a change draws it again.
    var unlocking = false
    /// **Where the app stands, as `setForeground` heard it** (`AppPresence`): in front, behind, or behind while a talk
    /// keeps the key. `isForeground`, `inFront` and `leftWhileTalking` read it.
    var presence: AppPresence = .front(reads: false)
    /// The read loop runs: the app is in front, or behind while a talk keeps the reads (never in the test host).
    var isForeground: Bool { presence.reads }
    /// The time of the newest reply that the owner has seen from each agent, for one hub and one hub generation.
    var seenReplies: [String: Double] = [:]
    @ObservationIgnored var seenContext = ""
    /// **Where the record of the replies that he saw is kept**: the app's settings, or a check's own suite of them, so
    /// that no check writes the app's real record while other suites read it.
    let seenDefaults: UserDefaults

    init(deviceKey: DeviceKey = DeviceKey(), signingKey: DeviceSigningKey = DeviceSigningKey(),
         recoveryKey: DeviceRecoveryKey = DeviceRecoveryKey(), recoveryCopy: RecoveryCodeCopy = RecoveryCodeCopy(),
         client: MobileClient = MobileClient(answering: SampleHub.host, with: SampleHub.self),
         seenDefaults: UserDefaults = .standard) {
        self.baseDeviceKey = deviceKey
        self.seenDefaults = seenDefaults
        self.signingKey = signingKey
        self.recoveryKey = recoveryKey
        self.recoveryCopy = recoveryCopy
        self.client = client
        let savedAddress = UserDefaults.standard.string(forKey: "hubAddress")
        let address = savedAddress ?? MobileStore.defaultAddress
        // A phone with no hub shows an empty field with its example: the built-in address names no hub.
        addressText = savedAddress ?? ""
        hub = (try? MobileClient.address(address)) ?? (try! MobileClient.address(MobileStore.defaultAddress))
        savedHubs = Self.loadSavedHubs(activeAddress: savedAddress)
        savedHubNames = Self.loadSavedHubNames()
        installation = Self.installationLabel()
        if let seen = seenDefaults.dictionary(forKey: "mobileRepliesSeen"), let context = seen["context"] as? String,
           let replies = seen["seen"] as? [String: Double] {
            seenContext = context; seenReplies = replies
        }
        drafts = UserDefaults.standard.dictionary(forKey: "agentDrafts") as? [String: String] ?? [:]
        let answers = UserDefaults.standard.dictionary(forKey: "answerDrafts") as? [String: String] ?? [:]
        self.answers = answers
        answersPlace = UserDefaults.standard.string(forKey: "answerDraftsPlace")
        // (drafts that an earlier build kept with words that look like a key leave the disk now)
        Self.writeAnswerDrafts(answers)
        if let kept = UserDefaults.standard.data(forKey: "stagedFiles"),
           let files = try? JSONDecoder().decode([String: [StagedFile]].self, from: kept) {
            staged = files
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        outbox = Outbox(file: support.appendingPathComponent("FleetMobile/pending.json"))
        stagedDirectory = support.appendingPathComponent("FleetMobile/staged")
        chatsFile = support.appendingPathComponent("FleetMobile/chats.json")
        snapshotFile = support.appendingPathComponent("FleetMobile/snapshot.json")
        // The fleet as the last launch read it, so the first frame is the Chats list and not an empty page.
        if let kept = Self.keptSnapshot(snapshotFile, hub: hub) {
            snapshot = kept.snapshot
            etag = kept.etag
            snapshotAt = kept.at
            features = Set(kept.snapshot.ui_features ?? [])
            keptDatabase = kept.snapshot.db
            if !hasNoHub { updateFriendlyHubName(for: hub, snapshot: kept.snapshot) }
        }
        if let kept = Self.keptChats(chatsFile, hub: hub), keptDatabase == nil || kept.db == keptDatabase {
            chatItems = kept.chats
            keptDatabase = kept.db
        }
        do { outboxQueue = OutboxQueue(loaded: try outbox.loadAll()) }
        catch {
            storageError = String(l10n: "Cannot read the saved request. Sending is blocked.")
            storageErrorDetail = error.localizedDescription
        }
        if !hasNoHub {
            switch baseDeviceKey.migrateLegacy(to: hub) {
            case .migrated:
                Self.clearLegacyKeyHub()
            case .pendingUnlock:
                Self.recordLegacyKeyHubIfUnset(hub)
            case .none:
                if Self.legacyKeyMatches(hub), !baseDeviceKey.legacy.has { Self.clearLegacyKeyHub() }
            }
        }
        keyState = hasStoredKey ? .locked : .none
        // (chat drafts that an earlier build kept with words that look like a key leave the disk now)
        if drafts.values.contains(where: { KeyInText.contains($0) }) { Self.writeChatDrafts(drafts) }
        composersPlace = UserDefaults.standard.string(forKey: "composersPlace")
        shareRoster()
        // A refused write of the sample fleet, which a launch that ended in the sample left: the sample is not kept.
        dropRequests { $0.hub == SampleHub.address }
        // a file that waited while the phone was locked goes up at the unlock (`upload`)
        unlockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeStaged() }
        }
    }

    /// The observer of the unlock (`resumeStaged`), which goes with the store.
    @ObservationIgnored nonisolated(unsafe) var unlockObserver: NSObjectProtocol?

    deinit {
        if let unlockObserver { NotificationCenter.default.removeObserver(unlockObserver) }
    }

    /// What the share extension last got from this app (`SharedPlace`), so that an unchanged roster is not written
    /// again at every read.
    @ObservationIgnored var sharedRoster: SharedRoster?

    /// The hub inside the owner's tailnet, as the Mac app knows it.
    static let defaultAddress = HubClient.defaultAddress

    /// The enrolment on its way, which the next one waits for (`enroll`), how many codes the hub took, and what the
    /// last one of them gave: nil when the phone kept its keys, else the line that says it could not.
    @ObservationIgnored var enrolment: Task<String?, Never>?
    @ObservationIgnored var enrolmentsTaken = 0
    @ObservationIgnored var takenResult: String?
    /// How many codes the hub took whose keys this phone kept: a read of Face ID that one of them passed keeps nothing.
    @ObservationIgnored var enrolmentsKept = 0

    // MARK: The Mac's picture of a code

    /// A code that a link brought and that did not go, with what went wrong: Add this phone shows it in its field.
    /// `otherHub`: the link names another hub, which this phone, holding a key, does not follow.
    var linkedCode: (code: String, problem: String, otherHub: Bool)?
    /// One more at each code that a link brings (`showEnrollment`): Add this phone takes each one, also one that comes
    /// while it is open, where the route stays the same and the page took only the code of its first appearance.
    var linkedCodeID = 0

    /// **The Mac's code link is joining this phone to its hub, so nothing reads the hub until the enrolment has
    /// answered** (`openLink`). A read before it goes with no key, and the hub refuses it: a recording on an iPhone 18
    /// Pro (11 November 2026) showed "The hub wants this phone's key and the phone sent none" over Chats for the
    /// quarter second of the enrolment. The first read goes after it, with the key that it gave. **Each link's own
    /// join, by its number** (`joins`), and the number of the newest link (`linkTurns`): a second link while the first
    /// one joins keeps its own hold until its end, reads wait until no link still joins, and only the newest link opens
    /// a page or sends a code after a hub move.
    var joining: Bool { !joins.isEmpty }
    @ObservationIgnored var joins: Set<UUID> = []
    @ObservationIgnored var linkTurns = 0

    /// The Mac draws a code as the link `fleet://enroll?hub=…&code=…` (`OwnerDevices.enrollPayload`), and the
    /// phone's camera opens it here: the phone joins its fleet with nothing typed, and Chats opens. It did not open
    /// anything: the app registered no address of its own, and the eight characters were typed by hand.
    ///
    /// A phone that holds a key keeps its hub: a link to another hub would take the phone there and its key with it.
    /// That link opens Add this phone with its code and the reason, as a refusal of the hub does.
    ///
    /// **A phone in no fleet has no hub to keep** (F7, piece A1): a key that it holds is one that an earlier install
    /// left, because iOS keeps a keychain item when the app is deleted and the hub's address goes with the app. That
    /// key goes, with its signing key, as Forget the key takes them (`forgetKey`), and the phone joins as a new phone.
    /// After a reinstall every link was "another hub", and the phone could join no fleet at all. A key with no hub
    /// reaches nothing, so nothing is lost, and the old key never reaches the link's hub: it is gone before anything
    /// goes there, and the enrolment carries no key.
    func openLink(_ url: URL) async {
        guard let query = Self.enrollItems(url) else { return }
        let code = query.first { $0.name == "code" }?.value ?? ""
        let bind = query.first { $0.name == "bind" }?.value
        // No read of the hub until the enrolment has answered (`joining`): the move to the hub reads nothing. This
        // link's own join, which only its own end lets go: a second link meanwhile keeps its hold.
        linkTurns += 1
        let turn = linkTurns
        let join = UUID()
        joins.insert(join)
        defer { joins.remove(join) }
        if let text = query.first(where: { $0.name == "hub" })?.value, let address = try? MobileClient.address(text),
           address != hub {
            if hasStoredKey {
                guard inNoFleet else {
                    showEnrollment(code, problem: String(l10n: "This code is for another hub. Forget this phone's key in Settings first."),
                                   otherHub: true)
                    return
                }
                // The key stays when the keychain refuses to let it go: the phone then follows no link, and the
                // field says why, as Forget the key in Settings does.
                if let failed = forgetKey() {
                    enrollDetail = failed.detail
                    showEnrollment(code, problem: failed.words, otherHub: true)
                    return
                }
            }
            addressText = text
            await connect()
            // A newer link came while the phone moved: that one joins, and this code does not go.
            guard turn == linkTurns else { return }
        }
        let problem = await enroll(code: code, bind: bind, read: false)
        // The enrolment answered: the first read goes now, with the key that it gave, or after a refused code with
        // none, as it went before the enrolment. Not while another link still joins: the end of that one reads.
        joins.remove(join)
        if !joining { await refresh() }
        // A newer link came while this one joined: its own end says what came of it, and opens its page.
        guard turn == linkTurns else { return }
        if let problem {
            showEnrollment(code, problem: problem)
        } else {
            chatRoute = []
            tab = .chats
        }
    }

    /// **The two forms of the Mac's code link** (the owner's choice of 13 November 2026: one picture that opens this app
    /// on a phone that has it, and the App Store on a phone that does not). `fleet://enroll?hub=…&code=…` is the form
    /// of every Mac until then, and stays. `https://platform.founderizer.com/enroll#hub=…&code=…` is the new one: the
    /// phone's camera opens it here through the app's associated domain, and on a phone without the app in Safari,
    /// where the platform's `/enroll` sends it to the App Store. Its values ride in the fragment, which a browser never
    /// sends, so a phone without the app gives the website no code and no hub address. founderizer.com is the marketing
    /// site (the owner, 21 November 2026): the Macs make that form of the link until most phones have this build, so
    /// it opens here too until founderizer.com's /enroll goes, and the build after that takes it out. nil for any other
    /// link.
    nonisolated static func enrollItems(_ url: URL) -> [URLQueryItem]? {
        let scheme = url.scheme?.lowercased(), host = url.host()?.lowercased()
        if scheme == "fleet", host == "enroll" {
            return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        }
        guard scheme == "https", host == "platform.founderizer.com" || host == "founderizer.com",
              url.path() == "/enroll",
              let fragment = url.fragment(percentEncoded: true), !fragment.isEmpty else { return nil }
        // The fragment carries what the query carries in the first form; `URLComponents(string:)` refuses a bad
        // one with nil, where its `percentEncodedQuery` setter would stop the app.
        return URLComponents(string: "fleet://enroll?" + fragment)?.queryItems
    }

    /// **What the leave of the front still holds for the answers that wait to go** (`LeaveHold`, `lockKeyAtTheLeave`):
    /// nothing, the key and iOS's time, or iOS's time alone until the last send has its answer. Each leave's own,
    /// with its watch, which the return and the next leave end.
    @ObservationIgnored var leaveHold: LeaveHold = .none
    /// The key stays in memory past the leave only for the answers that wait to go (`lockKeyAtTheLeave`).
    var keyKeptForSends: Bool { leaveHold.keepsKey }

    @ObservationIgnored weak var talking: TalkSession?
    /// The app is in the back while a talk keeps the key (the screen is locked, or another app is in front).
    var leftWhileTalking: Bool { presence.behindTalking }

    /// iOS's time in the background for the answers of a leave (`lockKeyAtTheLeave`), or `.invalid`.
    var leaveTime: UIBackgroundTaskIdentifier { leaveHold.time }
    /// **The press copy of this phone's key was not written** (`DeviceKey.KeyStays`): the key itself stayed, and the
    /// copy for a press on a notification is written at the next read that worked or the next unlock.
    @ObservationIgnored var pressCopyOwed = false
    /// iOS gives no time in the background: a check sets it, as iOS does when it has none to give.
    @ObservationIgnored var backgroundTimeRefused = false

    /// When a page that had nothing to draw began to wait for its first reading: the fleet's, a chat's, a task's. A new
    /// generation starts them again (`forgetGeneration`).
    @ObservationIgnored var fleetSince: ContinuousClock.Instant?
    @ObservationIgnored var chatSince: [String: ContinuousClock.Instant] = [:]
    /// **Where the read of each task whose page is not here stands** (`TaskRead`, #199): its first read is awaited, or
    /// the hub said that it has no task of that number. A task's page reads it (`TaskPage.mode`), so it is observed.
    var taskReads: [Int: TaskRead] = [:]

    /// The token that Apple gave this phone, and what the hub last took from it: the hub, its generation, this
    /// device and the token. The phone gives it once at each start, and again when one of them changes.
    @ObservationIgnored var pushToken: String?
    @ObservationIgnored var pushGiven: String?
    /// The record of the token's send on its way: a second call meanwhile sends nothing (`givePushToken`).
    @ObservationIgnored var pushGiving: String?
    @ObservationIgnored var pushAsked = false

    /// The phone's copy of the recovery code (owner feature `recovery_copy`, DevOps plan V12): after a read that worked,
    /// when this phone has a recovery key. It opens the box that the Mac sealed to that key, keeps the code on this
    /// phone alone, and tells the hub, which then deletes the box. Nothing shows. True once the hub heard it in this
    /// launch, or holds no box for a phone that keeps its copy: a phone that kept the code and whose word the hub did
    /// not hear looks again at each launch, so the box never stays on the hub (`takeRecoveryCopy`).
    @ObservationIgnored var recoveryTaken = false
    /// One look for the box a minute at most: reads come every few seconds while the app is open.
    @ObservationIgnored var recoveryLooked: TimeInterval = 0

    /// **The Needs you tab's count is the Mac's Needs you row's** (the owner's yes of 28 October 2026 to D-4: "the same
    /// count as the iPhone tab"): the open requests, and each task that only he can move, once, as
    /// `HubState.ownerTasks` counts them. The page lists both, so the count is what it opens (fix round 1).
    /// The number on the app's icon is this count too (`showCountOnIcon`), and the hub's twin of the rule is
    /// `owner_count` in hub.py, which puts it in each ping.
    var needsYouCount: Int { activeOpenNeeds.count + ownerTasks.count }

    /// `ui_features` of a hub that takes a task's Pause, Stop and Resume (`POST /ui/tasks/<id>/control`).
    static let taskControls = "task_controls"

    var pauseRefusals: [Int: PauseRefusal] = [:]

    /// **The tasks whose Pause the hub took**, with the count of reads begun at its receipt, until a read that began
    /// after it worked (`decideTaken`): the card's Pause does not come back before the reading has the hold. A read
    /// that failed left the card's Pause back on a task that the hub had paused.
    var pausesTakenAt: [Int: Int] = [:]
    var pausesTaken: Set<Int> { Set(pausesTakenAt.keys) }

    @ObservationIgnored var pauseReplayed: UUID?
    /// The calls that wait for a lane's send to end (`wait(on:while:)`).
    let laneSignal = WaitSignal<Int>()
    /// **The store's own tasks, which end with it** (`TaskSlots`): the first read's hold (`holdFirstRead`), a leave's
    /// watch, each item's answer timer or watch, the sends again of a message under a card or a Pause that the hub took
    /// (`goesAgainWhenFree`), and the sends again by themselves (`resendUnanswered`). The change of hub or generation
    /// ends the sends again.
    let ownTasks = TaskSlots()
    /// **The Outbox's disk still holds words that the hub refused as registered login text** (`rejectSecret` could not
    /// write): it is never read again into memory (`recoverStorage`), and sending stays blocked.
    @ObservationIgnored var storageKeepsRefusedText = false

    // MARK: A send that got no answer goes again by itself (F10, C1)

    /// **An answer whose send got no answer of the hub goes again by itself, at most two more times** (F10, C1: the
    /// owner's "Yes" of 22 November 2026 to "May the phone send an answer again by itself after a send that got no
    /// answer, at most two more times and only while the app stays open?"): after the next read that worked, with its
    /// own number, which the hub answers with its first result, so nothing counts twice. Only while the app stayed in
    /// front since that send: a leave of the front ends it, and so does a start of the app (it lives in memory only).
    /// **Only an answer to a request** (`goesAgain`): a chat message, his words about a key, a Pause and his message
    /// under a card wait for his Try again, as before. Never without this phone's key, never an answer whose item the
    /// reading no longer lists as open (the next read confirms or clears it, `confirmAnswer`). Meanwhile its card has
    /// the ring (`onItsWay`). After that, as before: "Not sent" with Try again, which only his press moves.
    /// **Each answer keeps its own count** (R23): two answers that got no answer each go again by themselves, and a send
    /// of another request, in any lane, never ends this one's count. By request: the sends that may still go by itself.
    var resendsLeft: [UUID: Int] = [:]
    /// How many more times a send that got no answer goes by itself: two (his yes). A check sets it.
    @ObservationIgnored var resends = 2
    /// The app is in front (`setForeground`): also in the app that hosts the unit tests, which reads no hub for it.
    var inFront: Bool { presence.inFront }

    /// **The words about a key request that stand in its field, in memory only.** They are the field's own words: the
    /// card on Needs you and the card in the agent's chat read and write the same ones, and the store empties them, so
    /// no view keeps a copy that a refusal for registered login text would leave on the screen. The drafts of an answer
    /// are kept across a restart (`answers`, in the app's settings file); these are never written to a file, because a
    /// key that he pasted into that field by mistake must not stay on the phone's disk. They go when they are sent,
    /// when the hub refuses registered login text, with the generation, and at each read for a request that is no
    /// longer open (`readSnapshot`).
    var clarifyDrafts: [Int: String] = [:]
    // MARK: His message under a card (Needs clarification on every card)

    /// **The talk of each card as the hub's receipt of his last message gave it**, by item, until a reading has as
    /// many lines: his message stands in the card from the frame the hub took it, where it went from the field at the
    /// receipt and came back one read later.
    var talkTaken: [Int: [NeedMessage]] = [:]
    /// **How many of his messages under each card the hub took on this phone**, by item: a card's field goes back to
    /// its link at each one. It only grows while the generation lasts, so a read that drops `talkTaken` closes no
    /// field that he opened again since.
    var talkReceipts: [Int: Int] = [:]
    /// The message under a card that a read sent again because its card's talk had it (`replayTakenTalk`): once.
    @ObservationIgnored var talkReplayed: UUID?
    /// How many of his lines with a message's words its card showed when he sent it, by request: only a reading with
    /// more of them has it (`replayTakenTalk`). A start of the app forgets it, and then only his Try again sends it.
    @ObservationIgnored var talkLinesAtSend: [UUID: Int] = [:]

    /// How long an upload stays the file that its number names, as on the Mac (`StagedFile.uploadStaysFor`).
    static let uploadStaysFor = StagedFile.uploadStaysFor

    /// **Whether this phone can read its own protected files now** (`isProtectedDataAvailable`): the staged files have
    /// complete protection, so a locked phone reads none. A check gives its own.
    @ObservationIgnored var protectedData: @MainActor () -> Bool = { UIApplication.shared.isProtectedDataAvailable }

    /// **Where each item's answer stands before it reaches the Outbox** (`AnswerStage`), by item: it waits its 5 seconds
    /// with Undo, or it waits until the hub can take it. One stage for each item, with its one timer or watch, so a
    /// press never stands in both, and an end of either stage ends its task. The newest press of an item wins (fix round
    /// 2, item 51).
    var answerStages: [Int: AnswerStage] = [:]
    /// **The presses on an item's answers that wait until the hub can take them**, by item.
    var waitingPresses: [Int: WaitingPress] { answerStages.compactMapValues(\.waitingPress) }

    /// **The answers that the hub took, by item, until the item folds away** (polish pass: the receipt's jump): from
    /// the receipt to the read that folds the item, it keeps its look — his words in its field and "Sending…" under
    /// it, where that line showed — so nothing in it moves before its fold. "Sending…" and its room went at the
    /// receipt, one read before the fold. An item that the read after the receipt still lists as open does not fold,
    /// and it leaves this list then; a folded item draws none of it.
    var answersTaken: [Int: TakenAnswer] = [:]

    /// How long an answer waits: 5 seconds (his "Yes, 5 seconds"). A check shortens it.
    @ObservationIgnored var answerWait: Duration = .seconds(5)
    /// The answers that wait their 5 seconds with Undo, by item (`answerStages`).
    var heldAnswers: [Int: HeldAnswer] { answerStages.compactMapValues(\.held) }
    /// The options to tick again on a card whose answer he took back, with the tabs whose copy of the card took them
    /// (`restoredTicks`): the copy of each tab takes them once, until his next answer to it or the end of its generation.
    @ObservationIgnored var ticksBack: [Int: (indexes: [Int], takenOn: Set<MobileTab>)] = [:]

    /// The reads that began, and for each answer that the hub took the count at its receipt, until a read that began
    /// after it worked (`decideTaken`).
    @ObservationIgnored var readsBegun = 0
    @ObservationIgnored var takenAtRead: [Int: Int] = [:]
}
