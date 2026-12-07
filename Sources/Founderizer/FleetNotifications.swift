import AppKit
import CryptoKit
import FleetCore
import Observation
import UserNotifications

/// **The switch "Tell me when I am needed", in one value** (`FleetNotifications`): off or on, each with what is wrong
/// with it now, or asking macOS for its permission. What is wrong is one value too: the line's words with the system's
/// own words behind them. They were four values (on, the line, the cause, asking), and the cause of a failure that was
/// over stayed behind the next line, which had another cause or none.
enum NotifySwitch: Equatable {
    /// What is wrong: the line under the switch, and the system's own words for it, behind the line, never in it.
    struct Problem: Equatable {
        let words: String
        var cause: String?
    }

    case off(Problem?)
    /// macOS is asked for its permission, or the notifications are taken away: the switch takes no second press.
    case asking(wasOn: Bool)
    case on(Problem?)

    /// The switch as it draws: while macOS is asked, as it was before the press.
    var enabled: Bool {
        switch self {
        case .on: true
        case .asking(let wasOn): wasOn
        case .off: false
        }
    }

    var problem: Problem? {
        switch self {
        case .off(let problem), .on(let problem): problem
        case .asking: nil
        }
    }

    var asking: Bool { if case .asking = self { true } else { false } }

    /// His press: true when it began, false while an earlier press is still asked.
    mutating func pressed() -> Bool {
        guard !asking else { return false }
        self = .asking(wasOn: enabled)
        return true
    }

    /// The press ended: off, or on, with what is wrong now. What was wrong before the press went with the press.
    mutating func settled(on: Bool, problem: Problem? = nil) { self = on ? .on(problem) : .off(problem) }

    /// A notification did not go while the switch is on: its line. The switch stays as it is while it is off or asked.
    mutating func undelivered(_ words: String) {
        if case .on = self { self = .on(Problem(words: words)) }
    }
}

@MainActor @Observable
final class FleetNotifications: NSObject, UNUserNotificationCenterDelegate {
    /// The switch (`NotifySwitch`): the one value that `enabled`, `status`, `cause` and `requestingPermission` read.
    private(set) var phase: NotifySwitch = AppDefaults.store.bool(forKey: "notifyNeedsYou") ? .on(nil) : .off(nil)
    var enabled: Bool { phase.enabled }
    var status: String? { phase.problem?.words }
    /// The system's own words for why notifications are unavailable: behind the line, never in it.
    var cause: String? { phase.problem?.cause }
    var requestingPermission: Bool { phase.asking }
    private var lastSnapshot = ""
    private var ledger: NotificationLedger
    /// **The deliveries of the readings, one after the other** (`update`): the end of the newest one. Each waits for the
    /// one before it, so a reading's delivery never takes away what a newer reading's delivery just showed.
    @ObservationIgnored private var delivering: Task<Void, Never>?
    /// The system's notification center, or none in a process that is no app's bundle (a test of the app's views, or
    /// the program run from its build folder): the system has no center for such a process, and stops it at the call.
    private let center: UNUserNotificationCenter? = Bundle.main.bundleURL.pathExtension.lowercased() == "app"
        ? UNUserNotificationCenter.current() : nil
    var openRequest: ((String, Int?) -> Void)?
    var showWindow: (() -> Void)?

    override init() {
        ledger = AppDefaults.store.data(forKey: "notificationLedger").flatMap { try? JSONDecoder().decode(NotificationLedger.self, from: $0) } ?? NotificationLedger()
        super.init()
        center?.delegate = self
    }

    func toggle() async {
        guard let center else { return }
        let wasOn = enabled
        guard phase.pressed() else { return }
        let allow = NotifySwitch.Problem(words: String(l10n: "Allow Founderizer notifications in System Settings."))
        if wasOn {
            phase.settled(on: false)
            center.removeAllPendingNotificationRequests(); center.removeAllDeliveredNotifications()
        } else {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus != .denied else {
                phase.settled(on: false, problem: allow)
                return
            }
            do {
                let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                phase.settled(on: granted, problem: granted ? nil : allow)
            } catch {
                phase.settled(on: false, problem: NotifySwitch.Problem(words: String(l10n: "Notifications are unavailable."),
                                                                       cause: error.localizedDescription))
            }
        }
        AppDefaults.store.set(enabled, forKey: "notifyNeedsYou")
    }

    static func context(hub: URL, database: String) -> String {
        SHA256.hash(data: Data("\(hub.absoluteString)\n\(database)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// One reading of the fleet: what is new in it for the ledger and the Dock's badge at once, in the order of the
    /// calls, and then its delivery, after the delivery of each reading before it (`delivering`). Two readings whose
    /// deliveries ran side by side took each other's notifications away: the one of the older reading, which woke
    /// last, removed the notification of a request that only the newer reading has.
    func update(hub: URL, state: HubState) async {
        let context = Self.context(hub: hub, database: state.db)
        let warning = state.manager_warning?.episode
        let signature = context + "|" + (warning ?? "") + "|" + state.needs.map { "\($0.id):\($0.isOpen):\($0.by)" }.joined(separator: ",")
        guard signature != lastSnapshot else { return }
        lastSnapshot = signature
        let new = ledger.observe(context: context, needs: state.needs, manager: state.managerName)
        let newWarning = ledger.observeWarning(context: context, warning: state.manager_warning)
        if let data = try? JSONEncoder().encode(ledger) { AppDefaults.store.set(data, forKey: "notificationLedger") }
        var open = Set(state.needs.filter(\.isOpen).map { "\(context)/\($0.id)" })
        if let warning { open.insert("\(context)/warning/\(warning)") }
        NSApplication.shared.dockTile.badgeLabel = open.isEmpty ? nil : String(open.count)
        guard let center else { return }
        let before = delivering
        let delivery = Task { [weak self] in
            await before?.value
            await self?.deliver(context: context, state: state, open: open, new: new, newWarning: newWarning, to: center)
        }
        delivering = delivery
        await delivery.value
        if delivering == delivery { delivering = nil }
    }

    /// The delivery of one reading: the notifications of what it shows answered go, and what is new in it is shown,
    /// each only while the switch is on at that moment (he can turn it off while a notification is on its way).
    private func deliver(context: String, state: HubState, open: Set<String>, new: [Int], newWarning: String?,
                         to center: UNUserNotificationCenter) async {
        let delivered = await center.deliveredNotifications()
        // While the reading left out an item that does not decode (`leavesNeedsOut`), the notification of an item that it
        // does not show at all stays: it can be that item, and then it is the only sign of the question. An item that
        // it shows answered, and a warning, go as before.
        let shown = Set(state.needs.map { "\(context)/\($0.id)" })
        let answered = delivered.map(\.request.identifier).filter {
            $0.hasPrefix(context + "/") && !open.contains($0)
                && (!state.leavesNeedsOut || shown.contains($0) || $0.hasPrefix(context + "/warning/"))
        }
        center.removeDeliveredNotifications(withIdentifiers: answered)
        for id in new {
            guard enabled else { return }
            let content = UNMutableNotificationContent()
            // **The agent that asks, and its question** (T-39, fix round 2): its name as the sidebar writes it over the
            // request's own title, as a chat app names who writes. It said "Founderizer needs you" over "The manager
            // needs your answer." for every request.
            if let need = state.needs.first(where: { $0.id == id }) {
                content.title = need.by.agentLabel
                content.body = need.title.isEmpty ? need.why : need.shownTitle
            } else {
                content.title = String(l10n: "Founderizer needs you")
                content.body = String(l10n: "The manager needs your answer.")
            }
            content.sound = .default
            content.threadIdentifier = context
            content.userInfo = ["context": context, "need": id]
            do { try await center.add(UNNotificationRequest(identifier: "\(context)/\(id)", content: content, trigger: nil)) }
            catch { phase.undelivered(String(l10n: "A notification could not be delivered. Check Needs you in Founderizer.")) }
        }
        if let newWarning, enabled {
            let content = UNMutableNotificationContent()
            content.title = String(l10n: "Check the Founderizer manager")
            content.body = String(l10n: "The manager needs your attention.")
            content.sound = .default
            content.threadIdentifier = context
            content.userInfo = ["context": context]
            do { try await center.add(UNNotificationRequest(identifier: "\(context)/warning/\(newWarning)", content: content, trigger: nil)) }
            catch { phase.undelivered(String(l10n: "A notification could not be delivered. Check the manager in Founderizer.")) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let context = response.notification.request.content.userInfo["context"] as? String
        let need = response.notification.request.content.userInfo["need"] as? Int
        Task { @MainActor in
            if let context { openRequest?(context, need) }
            showWindow?()
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        completionHandler()
    }
}
