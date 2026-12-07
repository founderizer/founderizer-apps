import CoreGraphics
import FleetCore
import Foundation
import Observation
import UIKit
import UserNotifications

// This device: its hub address, its key, its enrolment and the Mac's code.
extension MobileStore {
    /// **This phone has no hub yet** (the owner's yes of 11 November 2026 to its picture): no address was ever set, and
    /// the sample is not open. It reads nothing and says nothing about a hub, and Chats says how to add one.
    var hasNoHub: Bool { !sample && hub == Self.noHub }
    /// **This phone is in no fleet**: it has no hub, or only the sample open, which a phone with no hub opens and which
    /// saves no address (`connect` saves the first one).
    var inNoFleet: Bool { hasNoHub || (sample && Self.savedHub() == Self.noHub) }
    /// **Gives the share extension the hub, this installation's label and the agents** as this app reads them now:
    /// at the launch, after each read that brought a new body, and when the owner chose another hub. A roster that did
    /// not change is not written again, and the app that hosts the unit tests writes none. **The sample fleet gives it
    /// nothing**: a share never goes to an agent of the sample.
    func shareRoster() {
        guard !Self.hostsTests, !sample else { return }
        let roster = SharedRoster(hub: hub, installation: installation, snapshot: snapshot, features: features)
        guard roster != sharedRoster else { return }
        if SharedPlace.keep(roster) { sharedRoster = roster }
    }

    /// The client label of this installation, made once and kept. A press on a notification sends it too, from a
    /// launch that may have no store (`PushNotifications.swift`), so it is made here and not inside the store.
    nonisolated static func installationLabel() -> String {
        let installationID = UserDefaults.standard.string(forKey: "installationID") ?? UUID().uuidString.lowercased()
        UserDefaults.standard.set(installationID, forKey: "installationID")
        return "founderizer-ios/1/\(installationID)"
    }

    /// The hub that the owner chose, or the default one. A press on a notification answers there too.
    nonisolated static func savedHub() -> URL {
        let address = UserDefaults.standard.string(forKey: "hubAddress") ?? HubClient.defaultAddress
        return (try? MobileClient.address(address)) ?? (try! MobileClient.address(HubClient.defaultAddress))
    }

    // MARK: Saved hubs & legacy key tracking

    nonisolated static let savedHubsKey = "savedHubAddresses"
    nonisolated static let savedHubNamesKey = "savedHubNames"
    nonisolated static let legacyKeyHubKey = "legacyKeyHub"

    /// True when the legacy single-hub Keychain item (if still pending Face ID migration) belongs to `hub`.
    nonisolated static func legacyKeyMatches(_ hub: URL) -> Bool {
        UserDefaults.standard.string(forKey: legacyKeyHubKey) == DeviceKey.normalizedHubKey(hub)
    }

    /// Records the one pre-upgrade hub that owns an unmigrated legacy Keychain item (only if none is recorded yet).
    nonisolated static func recordLegacyKeyHubIfUnset(_ hub: URL) {
        guard UserDefaults.standard.string(forKey: legacyKeyHubKey) == nil else { return }
        UserDefaults.standard.set(DeviceKey.normalizedHubKey(hub), forKey: legacyKeyHubKey)
    }

    nonisolated static func clearLegacyKeyHub() {
        UserDefaults.standard.removeObject(forKey: legacyKeyHubKey)
    }

    /// Loads normalized saved hub addresses from UserDefaults, preserving backward compatibility with a single
    /// `hubAddress` from earlier versions.
    static func loadSavedHubs(activeAddress: String?) -> [String] {
        guard let activeAddress else { return [] }
        var seen = Set<String>()
        var result: [String] = []
        func appendIfValid(_ raw: String) {
            guard let url = try? MobileClient.address(raw),
                  url != Self.noHub,
                  url.host?.lowercased() != SampleHub.host else { return }
            let key = DeviceKey.normalizedHubKey(url)
            if seen.insert(key).inserted { result.append(key) }
        }
        let stored = UserDefaults.standard.stringArray(forKey: savedHubsKey) ?? []
        for entry in stored { appendIfValid(entry) }
        if let activeURL = try? MobileClient.address(activeAddress),
           activeURL != Self.noHub,
           activeURL.host?.lowercased() != SampleHub.host {
            let activeKey = DeviceKey.normalizedHubKey(activeURL)
            if seen.insert(activeKey).inserted { result.insert(activeKey, at: 0) }
        }
        return result
    }

    func persistSavedHubs() {
        if savedHubs.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.savedHubsKey)
        } else {
            UserDefaults.standard.set(savedHubs, forKey: Self.savedHubsKey)
        }
    }

    func addSavedHub(_ url: URL) {
        guard url != Self.noHub, url.host?.lowercased() != SampleHub.host else { return }
        let normalized = DeviceKey.normalizedHubKey(url)
        if !savedHubs.contains(normalized) {
            savedHubs.append(normalized)
            persistSavedHubs()
        }
    }

    /// Loads friendly hub names from UserDefaults, normalized by canonical hub URL key.
    static func loadSavedHubNames() -> [String: String] {
        guard let stored = UserDefaults.standard.dictionary(forKey: savedHubNamesKey) as? [String: String] else {
            return [:]
        }
        var result: [String: String] = [:]
        for (rawKey, rawName) in stored {
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if let url = try? MobileClient.normalizedAddress(rawKey) {
                result[DeviceKey.normalizedHubKey(url)] = trimmed
            } else {
                result[rawKey] = trimmed
            }
        }
        return result
    }

    func persistSavedHubNames() {
        if savedHubNames.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.savedHubNamesKey)
        } else {
            UserDefaults.standard.set(savedHubNames, forKey: Self.savedHubNamesKey)
        }
    }

    /// True when `host` is a raw IPv4/IPv6 address or loopback name rather than a friendly hostname.
    nonisolated static func isRawIPOrLoopbackHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower.contains(":") { return true }
        let parts = lower.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { UInt8($0) != nil }
    }

    /// Friendly display name for a saved hub address — never exposes raw `http://100.x.x.x:8765` URLs as the
    /// primary label in Settings.
    func hubDisplayName(for address: String) -> String {
        let url = try? MobileClient.normalizedAddress(address)
        let key = url.map(DeviceKey.normalizedHubKey) ?? address
        if let saved = savedHubNames[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            return saved
        }
        if isActiveHub(address) && hubUnclaimed {
            return String(l10n: "New hub")
        }
        if let host = url?.host, !host.isEmpty, !Self.isRawIPOrLoopbackHost(host) {
            return host
        }
        return String(l10n: "New hub")
    }

    /// Records a friendly name for `hubURL` whenever a snapshot loads (preferring the snapshot's company/fleet name,
    /// otherwise keeping any saved name or assigning `"My fleet"` / `"My fleet 2"`).
    func updateFriendlyHubName(for hubURL: URL, snapshot: MobileSnapshot) {
        guard !sample, hubURL != Self.noHub, hubURL.host?.lowercased() != SampleHub.host else { return }
        let key = DeviceKey.normalizedHubKey(hubURL)
        if let reported = snapshot.friendlyName {
            if savedHubNames[key] != reported {
                savedHubNames[key] = reported
                persistSavedHubNames()
            }
            return
        }
        if let existing = savedHubNames[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !existing.isEmpty {
            return
        }
        let base = String(l10n: "My fleet")
        let otherNames = Set(savedHubNames.filter { $0.key != key }.values)
        var chosen = base
        if otherNames.contains(chosen) {
            var number = 2
            while otherNames.contains("\(base) \(number)") { number += 1 }
            chosen = "\(base) \(number)"
        }
        savedHubNames[key] = chosen
        persistSavedHubNames()
    }

    /// Whether `address` matches the active hub.
    func isActiveHub(_ address: String) -> Bool {
        guard !hasNoHub, !sample, let url = try? MobileClient.address(address) else { return false }
        return DeviceKey.normalizedHubKey(url) == DeviceKey.normalizedHubKey(hub)
    }

    /// Whether this phone has a stored Keychain key for the active hub (including an unmigrated legacy key for it).
    var hasStoredKey: Bool {
        if deviceKey.has { return true }
        return !hasNoHub && !sample && Self.legacyKeyMatches(hub) && baseDeviceKey.legacy.has
    }

    /// **This phone holds a key for the active hub, as its state says** (`keyState`): locked, in hand or not given
    /// (`failed`: the keychain holds the item and did not give it). The state is set from `hasStoredKey` at each start
    /// and each move to a hub — the active hub's own item, or an unmigrated legacy item of this hub — and by every
    /// change of the key since (an unlock that finds none sets `.none`, Forget the key sets `.none`, an enrolment or a
    /// claim sets `.ready`), so a page reads it and asks the keychain nothing at each draw.
    var holdsKey: Bool { keyState != .none }

    /// Reads the press copy of the active hub's key (falling back to a pending legacy key for this hub only).
    func activePressKey() throws -> String? {
        if let found = try deviceKey.pressKey() { return found }
        if !hasNoHub && !sample && Self.legacyKeyMatches(hub) {
            return try baseDeviceKey.legacy.pressKey()
        }
        return nil
    }

    // MARK: This phone's key

    /// Takes the key out of the keychain, behind the owner's presence, for as long as the app is in front. A phone
    /// with no key sends no token, which is what the owner's own Mac address needs.
    /// The read itself is the authority: a question that only asks whether an item is there answers differently on
    /// different iOS versions, and a phone that holds a key must never conclude from one that it holds none.
    func unlock() async {
        guard key == nil, !unlocking else { return }
        unlocking = true
        defer { unlocking = false }
        let keptBefore = enrolmentsKept, takenBefore = enrolmentsTaken
        let requested = hub
        let holder = deviceKey
        let reason = String(l10n: "Founderizer uses this phone's own key to reach the hub.")
        do {
            var read = try await holder.key(reason: reason)
            var fromLegacy = false
            if read == nil, !hasNoHub, !sample, Self.legacyKeyMatches(requested) {
                if let migrated = try await baseDeviceKey.legacy.key(reason: reason) {
                    read = migrated
                    fromLegacy = true
                }
            }
            // **A key that an enrolment kept while Face ID waited stays** (the second reader's round 4, item 3, and
            // round 5, N3): the late read of the old key set it back, and wrote the old key into the copy for a press,
            // so the phone read the hub with a key that the hub no longer takes; also after the leave of the front had
            // taken the new one out of memory again. Only a code whose keys the phone kept counts (round 6): after one
            // that it could not keep, the read's key goes on, and the hub's refusal of it asks for a new code.
            guard requested == hub, key == nil, enrolmentsKept == keptBefore else { return }
            key = read
            keyState = read == nil ? .none : .ready
            if read == nil { pressCopyOwed = false }
            // the lanes that a lock held in line go now (`drainAllReadyLanes`)
            drainAllReadyLanes()
            // A phone that enrolled before the pings has no copy for a press on a notification yet. Not after a code
            // that the hub took while Face ID waited (the second reader's round 7): the read's key is then one that
            // the hub refuses, and a copy of it was all that the keychain held.
            if let read, enrolmentsTaken == takenBefore {
                if fromLegacy {
                    let target = DeviceKey(account: baseDeviceKey.baseAccount, hub: requested)
                    if (try? target.save(read)) != nil {
                        try? baseDeviceKey.legacy.remove()
                        Self.clearLegacyKeyHub()
                    }
                } else if (try? holder.keepForPress(read)) != nil {
                    pressCopyOwed = false
                }
            }
        } catch {
            guard requested == hub, key == nil, enrolmentsKept == keptBefore else { return }
            keyState = .failed(error.localizedDescription)
        }
    }

    /// The keychain's own words for a key that did not open, as a value for VoiceOver, or nil.
    var keyDetail: String? {
        if case .failed(let reason) = keyState { return reason }
        return nil
    }

    /// **The copy of the key for a press on a notification, which a save could not write** (`pressCopyOwed`,
    /// `DeviceKey.KeyStays`): written with the key in hand, after a read that worked. A press on a notification found
    /// no copy until the next return to the app.
    func writeOwedPressCopy() {
        guard pressCopyOwed, let key, !hasNoHub, !sample else { return }
        if (try? deviceKey.keepForPress(key)) != nil { pressCopyOwed = false }
    }

    /// **What a refusal of any route says of this device** (`authProblem`): a refusal that names one sets it, and one
    /// that names none changes nothing. Only a read clears it (`readOnce`): an upload or a send that failed for another
    /// reason took away the reason that the read had, and the line over the page said "unavailable" in its place.
    /// **Only a refusal of the whole device** (`deviceWideAuth`): `device_not_allowed` refuses one route that stays on
    /// the Mac, and over a current page it sent the owner to Settings, where nothing puts it right.
    func learnAuth(from error: Error) {
        if let auth = (error as? MobileError)?.auth, Self.deviceWideAuth.contains(auth) { authProblem = auth }
    }

    /// The hub's `auth` reasons that refuse this device on every route: no route of it answers until the owner acts.
    nonisolated static let deviceWideAuth: Set<String> = ["device_not_enrolled", "device_key_required",
                                                         "device_key_mismatch", "key_not_expected"]

    /// A read of the hub can answer now: none failed, and nothing that only the owner can give (his key in hand, a new
    /// code) stands before it. A page shows its loading line only then: during an outage nothing is on its way, and
    /// the line over the page says why.
    var readCanCome: Bool { readError == nil && !keyIsHeldBack && authProblem == nil }

    /// This phone holds a key that is not in hand, so a read now would go without it and the hub would refuse it.
    /// Reading anyway would blame the hub for something only the owner's presence can give.
    var keyIsHeldBack: Bool {
        // A phone with no hub, or in the sample fleet, has no hub to reach with a key (a key outlives a reinstall).
        guard !hasNoHub, !sample else { return false }
        return switch keyState {
        case .locked, .failed: true
        case .none, .ready: false
        }
    }

    /// What the owner must know about the key, or nil while it is in hand or not wanted.
    var keyWords: String? {
        guard !hasNoHub, !sample else { return nil }
        return switch keyState {
        case .none, .ready: nil
        case .locked: String(l10n: "This phone's key is locked. Unlock it in Settings to read the hub.")
        // The keychain's own words go to VoiceOver (`keyDetail`), not on the screen.
        case .failed: String(l10n: "This phone's key did not open. Unlock it in Settings to read the hub.")
        }
    }

    /// The hub refused this phone, so the owner must enroll it again. The Settings page offers the step.
    var needsEnrollment: Bool {
        ["device_not_enrolled", "device_key_required", "device_key_mismatch"].contains(authProblem ?? "")
    }

    /// Takes the one-time code that the owner read in the Mac app and keeps the key that the hub gives for it. The
    /// hub gives that key once: if this phone cannot keep it, the code is spent and the owner makes a new one.
    /// Gives nil when the phone is enrolled, else what went wrong in the owner's words. With `read` false, the hub is
    /// not read after it: the Mac's code link reads when its join has ended (`openLink`).
    func enroll(code: String, bind: String? = nil, read: Bool = true) async -> String? {
        // **One enrolment at a time** (the second reader's round 4, items 6 and 7): a second scan while the first
        // waits, or a scan and a typed code at once, ran side by side, and the last answer's keys moved in, not the
        // keys of the hub's last yes. Now each waits for the one before it, and one that waited behind a code that the
        // hub took does not go: the phone is in its fleet, and its refusal would say "This code did not work" on a
        // phone that just joined. **It gives back the result of that one** (the second reader's round 5, N1), also
        // when the phone could not keep its keys: the second code was the same, and the hub had used it.
        // **The hub is the one of the call** (the validator's round 4): one that waited read the phone's hub at its
        // turn, so a code went to another hub when the phone had moved meanwhile.
        let before = enrolment, takenBefore = enrolmentsTaken, requested = hub
        let mine = Task { [weak self] () -> String? in
            _ = await before?.value
            guard let self else { return nil }
            if self.enrolmentsTaken != takenBefore { return self.takenResult }
            return await self.enrollAlone(code: code, bind: bind, read: read, at: requested)
        }
        enrolment = mine
        return await mine.value
    }

    func enrollAlone(code: String, bind: String?, read: Bool, at requested: URL) async -> String? {
        enrollDetail = nil
        // **A phone with no hub sends no code** (F7, piece A4): the only address that it had was the built-in one, which
        // names no hub, and after the request's 10 seconds it said "Your hub did not answer. Check that its server is
        // on." about a server that was on. Only the Mac's picture gives this phone its fleet (`openLink`).
        guard !hasNoHub else {
            return String(l10n: "This phone has no fleet yet. Point its camera at the picture on your Mac.")
        }
        guard MobileClient.normalizedCode(code) != nil else {
            return String(l10n: "A code is eight characters, as the Mac app shows it (XXXX-XXXX).")
        }
        // The phone went to another hub while this enrolment waited: its code goes nowhere.
        guard requested == hub else { return String(l10n: "The hub did not take the code.") }
        do {
            // owner feature door_calls: the QR's one-time value binds a new signing key of this phone, which the Mac
            // then certifies. A typed code carries none: the hub then drops the phone's signing key, and so does the
            // phone (below), so its yes to a door call goes unsigned, which the hub refuses. Before, the phone kept
            // its old key and signed with it, and the hub refused that key.
            // **The new keys stay in this call until the hub has taken the code** (the read of F9 piece 3, finding 2,
            // and the validator's finding 1 of its fix): they went into this phone's own items before the hub
            // answered, so any link with a wrong code took away the key that signs the owner's yes to a door call and
            // the recovery copy that the hub's record still named; then into one pending item, which a second
            // enrolment while the first waited took over. Now a refusal or an error changes nothing of the phone's.
            let signing = bind.flatMap { bind -> (key: NewDeviceKey, binding: String)? in
                guard let key = try? signingKey.new(),
                      let binding = DeviceBinding.binding(bind: bind, key: key.publicKey) else { return nil }
                return (key, binding)
            }
            // owner feature recovery_copy (UI-API 1.95): a second key of this phone's, bound to the same value, that
            // the Mac seals the recovery code to.
            let recovery = signing == nil ? nil : bind.flatMap { bind -> (key: NewDeviceKey, binding: String)? in
                guard let key = try? recoveryKey.new(),
                      let binding = DeviceBinding.binding(bind: bind, key: key.publicKey) else { return nil }
                return (key, binding)
            }
            let enrollment = try await client.enroll(
                at: requested, code: code, signing: signing.map { (key: $0.key.publicKey, binding: $0.binding) },
                recovery: recovery.map { (key: $0.key.publicKey, binding: $0.binding) })
            // The phone went to another hub while this one answered: nothing of that hub's moves in.
            guard requested == hub else { return String(l10n: "This phone could not keep its key. Make a new code.") }
            // The hub took the code: one that waits behind this enrolment does not go, and gives this one's result.
            enrolmentsTaken += 1
            takenResult = String(l10n: "This phone could not keep its key. Make a new code.")
            // The hub took the code. The phone keeps what the hub keeps now (the second reader's round 4, items 1 and
            // 2): the keys that went with it, no key where none went, and no recovery copy, whose record the hub drops
            // at each enrolment. They and the hub's key move in all together or not at all, and a failure says so
            // (the validator's finding 2): a key that could not move in went with no word, and the phone signed its
            // yes to a door call with a key that the hub no longer named.
            var pressCopyMissing = false
            do {
                let undo = try EnrolmentKeys.moveIn(signing: (holder: signingKey, bytes: signing?.key.bytes),
                                                    recovery: (holder: recoveryKey, bytes: recovery?.key.bytes))
                do { try deviceKey.save(enrollment.key) }
                catch is DeviceKey.KeyStays {
                    // The hub's key stays (item 5), so the keys that go with it stay too. Its copy for a press is
                    // written again now, else after the next read that works (`writeOwedPressCopy`).
                    pressCopyMissing = (try? deviceKey.keepForPress(enrollment.key)) == nil
                } catch {
                    undo()
                    throw error
                }
            } catch {
                enrollDetail = error.localizedDescription
                return takenResult
            }
            recoveryCopy.remove()
            recoveryTaken = false
            // **The hub's new record of this phone** (bug 33): it may name the phone anew, and it holds no push token,
            // so its recovery box, its device and its push token are looked for and given again at the next read, not a
            // minute or a launch later.
            recoveryLooked = 0
            device = nil
            pushGiven = nil
            takenResult = nil
            enrolmentsKept += 1
            pressCopyOwed = pressCopyMissing
            key = enrollment.key
            keyState = .ready
            authProblem = nil
            readFailure = nil
            // the lanes that a locked or failed key held in line go now, as at an unlock (`drainAllReadyLanes`)
            drainAllReadyLanes()
            if read { await refresh() }
            return nil
        } catch let error as MobileError {
            return MobileError.enrollWords(error)
        } catch {
            enrollDetail = error.localizedDescription
            return String(l10n: "The hub did not take the code.")
        }
    }

    func showEnrollment(_ code: String, problem: String, otherHub: Bool = false) {
        linkedCode = (code, problem, otherHub)
        linkedCodeID += 1
        tab = .chats
        chatRoute = [.settings, .enroll]
    }

    /// Add this phone takes the code that a link brought, once.
    func takeLinkedCode() -> (code: String, problem: String, otherHub: Bool)? {
        defer { linkedCode = nil }
        return linkedCode
    }

    /// Checks whether the active hub is waiting for an initial owner claim (`GET /claim`).
    func checkUnclaimed() async {
        guard !hasNoHub, !sample else {
            hubUnclaimed = false
            return
        }
        let requested = hub
        let unclaimed = await client.isUnclaimed(at: requested)
        guard requested == hub else { return }
        hubUnclaimed = unclaimed
    }

    /// Claims an unclaimed hub (`POST /claim`) with a 12-character claim code from `hubsetup.py`.
    /// Generates a random secret key, sends only its SHA-256, and stores the raw key in Keychain for the active hub
    /// when the server confirms `X-Fleet-Owner-Key: kept`. Returns nil on success, else concise error wording.
    func claim(code: String, read: Bool = true) async -> String? {
        let before = enrolment, takenBefore = enrolmentsTaken, requested = hub
        let mine = Task { [weak self] () -> String? in
            _ = await before?.value
            guard let self else { return nil }
            if self.enrolmentsTaken != takenBefore { return self.takenResult }
            return await self.claimAlone(code: code, read: read, at: requested)
        }
        enrolment = mine
        return await mine.value
    }

    func claimAlone(code: String, read: Bool, at requested: URL) async -> String? {
        enrollDetail = nil
        guard !hasNoHub else {
            return String(l10n: "This phone has no fleet yet. Point its camera at the picture on your Mac.")
        }
        guard MobileClient.normalizedClaimCode(code) != nil else {
            return String(l10n: "A claim code is twelve characters (XXXX-XXXX-XXXX).")
        }
        guard requested == hub else { return String(l10n: "The hub did not take the code.") }
        do {
            let keptKey = try await client.claim(at: requested, code: code)
            guard requested == hub else {
                return String(l10n: "This phone could not keep its key. Make a new code.")
            }
            enrolmentsTaken += 1
            takenResult = String(l10n: "This phone could not keep its key. Make a new code.")
            if let keptKey {
                do {
                    try deviceKey.save(keptKey)
                    pressCopyOwed = false
                } catch is DeviceKey.KeyStays {
                    // The key itself stayed in the keychain; its copy for a press is written again now, else after the
                    // next read that works (`writeOwedPressCopy`) or the next unlock.
                    pressCopyOwed = (try? deviceKey.keepForPress(keptKey)) == nil
                } catch {
                    enrollDetail = error.localizedDescription
                    return takenResult
                }
                enrolmentsKept += 1
                key = keptKey
                keyState = .ready
            } else {
                key = nil
                keyState = deviceKey.has ? .locked : .none
            }
            takenResult = nil
            device = nil
            pushGiven = nil
            recoveryTaken = false
            recoveryLooked = 0
            hubUnclaimed = false
            authProblem = nil
            readFailure = nil
            drainAllReadyLanes()
            if read {
                _ = await waitForClaimedHub(at: requested)
            }
            return nil
        } catch let error as MobileError {
            return MobileError.claimWords(error)
        } catch {
            enrollDetail = error.localizedDescription
            return String(l10n: "The hub did not take the code.")
        }
    }

    /// Polls `/ui/mobile` gently after a successful `POST /claim` while `hub.sh` finishes setting up the vault
    /// broker and starting `fleet-hub.service` (~25–45 s). Suppresses disconnect banners (`hubStarting = true`)
    /// throughout the boot window and returns `true` once the hub answers `200` and refreshes.
    func waitForClaimedHub(at requested: URL, pollInterval: Duration? = nil, timeout: Duration? = nil) async -> Bool {
        let interval = pollInterval ?? claimBootPollInterval
        let limit = timeout ?? claimBootTimeout
        guard requested == hub, !hasNoHub, !sample else { return false }
        claimRefreshTask?.cancel()
        claimRefreshTask = nil
        hubStarting = true
        readFailure = nil
        authProblem = nil
        defer {
            if self.hub == requested {
                self.hubStarting = false
            }
        }
        let deadline = ContinuousClock.now + limit
        while !Task.isCancelled && self.hub == requested {
            if (try? await client.snapshot(at: requested, key: key, database: nil, etag: nil)) != nil {
                guard !Task.isCancelled && self.hub == requested else { return false }
                await refresh()
                if self.hub == requested && self.snapshot != nil && self.readError == nil {
                    return true
                }
            }
            let now = ContinuousClock.now
            guard now < deadline else { return false }
            let remaining = deadline - now
            let step = interval < remaining ? interval : remaining
            do { try await Task.sleep(for: step) } catch { return false }
        }
        return false
    }

    /// Takes this phone's key for the active hub off the phone (never wipes other hubs' keys). The hub keeps its own
    /// record until the owner removes the device there, so enrolling again needs a new code.
    /// Gives nil when the key is gone, else the plain words and the keychain's own words for VoiceOver.
    func forgetKey() -> (words: String, detail: String)? {
        do {
            try deviceKey.remove()
            if hasNoHub || Self.legacyKeyMatches(hub) {
                try baseDeviceKey.legacy.remove()
                Self.clearLegacyKeyHub()
            }
            // **The recovery key and the copy stay** (the second reader's round 6): they are the phone's only copy of
            // the vault's recovery code, which the hub's record still names, and A1's drop of a kept key runs before
            // the hub answers, so a link that then failed lost it. The next code that the hub takes replaces or removes
            // them, as the hub replaces or drops its records (`EnrolmentKeys.moveIn`).
            try? signingKey.remove()
            key = nil
            keyState = .none
            pressCopyOwed = false
            device = nil
            // the next key's enrolment gives the token again, and looks for its box (bug 33)
            pushGiven = nil
            recoveryTaken = false
            recoveryLooked = 0
            // no wait or stream goes on with no key (`stopWatching`)
            stopWatching()
            Self.setIconCount(0)
            return nil
        } catch { return (String(l10n: "Cannot take the key off this phone."), error.localizedDescription) }
    }
}
