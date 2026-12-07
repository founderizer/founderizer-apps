import FleetCore
import SwiftUI

/// Your devices (hub feature `mobile`, MOBILE-APP.md 6.5): the owner's own devices beside this Mac — today his phone,
/// which reaches the hub over the private network with its own address **and** its own key. This Mac needs no key.
///
/// The second group of Settings › Servers, with Add device on its heading (the owner's map of 28 October 2026, D-4:
/// it was a page of the main sidebar). One row for each device: what it is now in one line of words, Make a code, and
/// Remove behind one confirmation in the same row. Add device shows a code and its QR at once on a hub with
/// `device_by_code` (the owner, 3 November 2026): the phone that scans it is added with its own address, and its row
/// takes the place of the code. On an older hub Add device is two fields: the name you call it and its address;
/// Fleet makes the name that `team.json` holds. A code shows in its row and nowhere else: the hub keeps only a
/// fingerprint of it, so a repeat of the command answers with none and the row offers a new one. No code goes in a
/// note, a file or a log.
struct DevicesSection: View {
    @Bindable var store: FleetStore
    private let hub: URL
    private let database: String?

    /// The readings are the store's (`FleetStore.reading`): the devices he saw last show in the first frame when he
    /// comes back, and the read that starts then changes only what changed.
    private var kept: DeviceReading {
        get { store.reading("devices.reading") ?? .loading } nonmutating set { store.keep(newValue, as: "devices.reading") }
    }
    /// The reading as the page draws it: one break of failed reads says nothing (`DeviceReading.shown`).
    private var reading: DeviceReading { kept.shown(store) }
    /// `team.json` with its version: every save of a device goes against the version that this page read.
    private var team: TeamSnapshot? {
        get { store.reading("team.snapshot") } nonmutating set { store.keep(newValue, as: "team.snapshot") }
    }
    /// When this visit began: a kept reading that its read has not answered for a second is marked as the last one.
    @State private var opened = ContinuousClock.now
    /// What the group has open, and its one write on its way (`DevicesFlow`): the form, a code, a confirmation. A code
    /// is in the page's own state only.
    @State private var flow = DevicesFlow.idle
    @State private var problem: String?
    /// The system's own words for the last read that failed: behind the row that says so, never in it.
    @State private var cause: String?

    /// The page draws this group as nothing for now (Servers, until its list's first read): its loading line waits too.
    private let held: Bool

    init(store: FleetStore, held: Bool = false) { self.store = store; self.held = held; hub = store.hub; database = store.state?.db }

    /// The devices, read before the page first opens (`PagePrefetch`).
    static let prefetch = PagePrefetch("devices.reading", feature: OwnerDevices.feature) { hub, database in
        DeviceReading.current(try await HubClient().ownerDevices(hub: hub, database: database), at: Date().timeIntervalSince1970)
    }

    private typealias MadeCode = DevicesFlow.Code

    /// The code for a new phone that this page made, while it shows.
    private var newCode: MadeCode? { flow.newPhone }
    /// The new device, while the form is open.
    private var draft: OwnerDeviceInput? { flow.draft }
    /// A write of the group is on its way: its buttons go until it is answered.
    private var busy: Bool { flow.busy }
    /// The device a code is being made for or that is being removed, and the words of that wait.
    private var working: (device: String, words: String)? {
        if case .makingCode(let device) = flow { return (device: device, words: String(l10n: "Making a code…")) }
        guard let device = flow.removingDevice else { return nil }
        return (device: device, words: String(l10n: "Removing \(devices.first { $0.device == device }?.label ?? device)…"))
    }
    /// The hub adds a phone that brings a code alone, so Add device needs no fields.
    private var codeAlone: Bool { store.state?.ui_features?.contains(OwnerDevices.codeAlone) == true }

    private var now: Double { store.state?.time ?? Date().timeIntervalSince1970 }
    private var sameHub: Bool { store.hub == hub && store.state?.db == database }
    /// Not the team's version: Add device is there and pressable while the page reads, and a save reads the version
    /// first when it has none yet.
    private var canWrite: Bool { store.canWrite && sameHub && !busy }
    private var devices: [OwnerDevice] { reading.list?.devices ?? [] }
    private var limit: Int { reading.list?.limit ?? 4 }
    private var full: Bool { devices.count >= limit }

    var body: some View {
        // A group of the page, never a page: the heading, then the card, the wait or the failed row, then its one line.
        VStack(alignment: .leading, spacing: FleetSpace.block) {
            FormSection("Your devices") {
                // Before the first reading, the card waits too: no empty card and no row that blinks away.
                if reading.list != nil || draft != nil || newCode != nil {
                    ForEach(devices) { device in row(device) }
                    if draft != nil { form }
                    if let newCode { newPhone(newCode) }
                    if devices.isEmpty, draft == nil, newCode == nil, reading.list != nil {
                        FormEmpty("No devices yet", symbol: "iphone")
                    }
                } else if (reading.failure != nil || store.connectionError != nil) && !store.hubNoticeShows {
                    // While the hub does not answer nothing is read: the failed row, never "Reading the
                    // devices…"; not while the window's notice says the outage (`FleetStore.hubNoticeShows`; fix
                    // round 3, item 33), where the group keeps its heading alone.
                    FormRow("The devices are unavailable", symbol: "exclamationmark.circle",
                            warning: reading.failure.flatMap { $0.isEmpty ? nil : $0 })
                        .help(cause ?? "").accessibilityValue(cause ?? "")
                        .accessibilityIdentifier("devices-failed")
                }
            } accessory: {
                // With its plus, as Add server, Add agent and Add secret have theirs, and on the group's heading as an
                // outline capsule: the page's one white button is Add server. Only while it can act, never grey: not
                // while its form is open, not with every place taken, not while the hub cannot take a write.
                // Not while a write of the group is on its way (`canWrite`): a second press made a second code.
                if canWrite && !full && draft == nil && newCode == nil {
                    Button {
                        if codeAlone { Task { await makeNewCode() } } else if flow.openForm() { problem = nil }
                    } label: {
                        Label("Add device", systemImage: "plus")
                    }
                        .buttonStyle(FleetOutlineButtonStyle())
                        .help("Add a device of your own.")
                        .accessibilityIdentifier("devices-add")
                }
            }
            if !held, reading.list == nil && draft == nil && reading.failure == nil && store.connectionError == nil {
                LoadingLine(String(l10n: "Reading the devices…"))
            }
            statusLine
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        // A new visit counts its own break; the loop reads this hub generation, and starts again with the next one: a
        // loop of the generation before read nothing, for ever, once a write had given the fleet a new one.
        .onAppear(perform: visited)
        .onChange(of: store.hub) { flow = .idle; problem = nil }
        .task(id: "\(store.hub)\n\(store.state?.db ?? "")") { await loop() }
        // also when a write of the group ends, so that an ask during it is not lost
        .onChange(of: store.addDeviceAsked && !busy, initial: true) { _, asked in
            // A Needs-you item for his phone asked for the picture: the same step as Add device, once.
            guard asked, codeAlone, canWrite, !full, draft == nil, newCode == nil else { return }
            store.addDeviceAsked = false
            Task { await makeNewCode() }
        }
    }

    // MARK: one device

    /// One device: its name, one mark for what it is now, and its two actions. Its code and its confirmation open in the
    /// row itself.
    ///
    /// **One line** (the owner's yes of 13 November 2026 to the clean Servers page): the name, with its address on hover,
    /// as a server's card has no address line either. Whether the phone reaches the hub is a yes-or-no fact, so it is
    /// the mark, and the sentence this row used to print is behind it.
    private func row(_ device: OwnerDevice) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 12) {
                IconTile(symbol: device.symbol)
                Text(device.label).font(FormMetrics.title).foregroundStyle(FleetStyle.text).lineLimit(1)
                    .help(device.address)
                Spacer(minLength: 12)
                actions(device)
            }
            if flow.confirming == device.device { confirmation(device) } else if let code = shown(device) { codeBlock(code) }
        }
        // The height of a server card's first line: its mark, its name and its actions (fix round 2).
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 10)
        .accessibilityElement(children: .contain).accessibilityIdentifier("device-\(device.device)")
    }

    private func actions(_ device: OwnerDevice) -> some View {
        let mark = device.mark(now: now)
        let canCode = canWrite && draft == nil
        // A cross is never a dead end: the one thing to press is the same Make a code this row carries, and when
        // the hub is out of reach the mark says so instead of offering a button that would do nothing.
        let act: (words: String, run: () -> Void)? = mark.state == .bad && canCode
            ? (String(l10n: "New code"), { Task { await makeCode(device) } }) : nil
        let whoActs: String? = switch mark.state {
        case .warn: String(l10n: "Nothing to do: the hub refused that one request, and the phone itself is fine.")
        case .bad where !canCode: String(l10n: "Founderizer cannot reach your hub now, so it can make no code.")
        default: nil
        }
        return HStack(spacing: 8) {
            // **The one loading look** (B-ONB-5, fix round 2): nothing for a second, then the moving words, in the row
            // that waits; it was a spinner in every row.
            if let working, working.device == device.device { LoadingLine(working.words).fixedSize() }
            // Only while it can act: not while the add form is open or a write is on its way, and never grey.
            if canCode {
                Button("New code") { Task { await makeCode(device) } }
                    .buttonStyle(FleetOutlineButtonStyle())
                    .help("One code, ten minutes, once. It gives \(device.label) its key.")
                    .accessibilityIdentifier("device-code-\(device.device)")
            }
            // Beside the one control of fixed width: that button says Make a code in one row and New code in the
            // row that is showing a code, so a mark further left would not line up with the row above it.
            StateMark(state: mark.state, words: mark.words, detail: mark.detail, act: act, whoActs: whoActs)
                .accessibilityIdentifier("device-state-\(device.device)")
            // The quiet mark asks first, in the row; the confirmation carries the red button. Hidden as Make a code is.
            if canCode {
                IconButton(symbol: "trash", words: String(l10n: "Remove \(device.label)")) {
                    if flow.askRemove(device.device) { problem = nil }
                }
                .accessibilityIdentifier("device-remove-\(device.device)")
            }
        }
    }

    /// Remove, behind one confirmation in the row: no dialog, and the words say what it does to the key.
    private func confirmation(_ device: OwnerDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(IconMetrics.symbol(13)).foregroundStyle(.orange)
            Text("Its key stops working at once. \(device.label) comes back only with a new code.")
                .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Cancel") { flow.cancelRemove() }.buttonStyle(FleetOutlineButtonStyle())
                .accessibilityIdentifier("device-remove-cancel")
            // Only while it can act: never grey (the owner: "dont show the send button if it's not clickable").
            if canWrite {
                Button("Remove device") { Task { await remove(device) } }.buttonStyle(FleetDangerButtonStyle())
                    .accessibilityIdentifier("device-remove-confirm")
            }
        }
    }

    /// The code of this row: the code in large text, its picture for the phone's camera, and how long it still works
    /// on the hub's clock. A code that Fleet did not get says so, because the hub cannot show it again.
    @ViewBuilder private func codeBlock(_ made: MadeCode,
                                        words: [String] = [String(l10n: "Type it in Founderizer on your phone: Settings, Add this phone.")])
        -> some View {
        if let value = made.code, made.expires > now {
            CodeAndPicture {
                VStack(alignment: .leading, spacing: 8) {
                    Text(value).font(FormMetrics.oneTimeCode)
                        .foregroundStyle(FleetStyle.text).textSelection(.enabled).accessibilityIdentifier("device-code")
                        // **On one line at every width** (fix round 2, item 101): "6PNY–" over "MTCU" at 960 points.
                        .fixedSize()
                    // How long it works is in the row's own line above, from the hub's time.
                    ForEach(words, id: \.self) { line in
                        Text(line).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                QRCodeView(text: OwnerDevices.enrollPayload(hub: hub, code: value, bind: made.bind),
                           size: OwnerDevices.pictureSize)
                    .accessibilityIdentifier("device-code-qr")
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(FleetStyle.canvas, in: RoundedRectangle(cornerRadius: FormMetrics.inner))
            .overlay(RoundedRectangle(cornerRadius: FormMetrics.inner).strokeBorder(FleetStyle.line, lineWidth: 0.5))
        } else {
            Text(made.code == nil ? "The hub made a code and keeps no copy of it, so Founderizer cannot show this one. Make a new code."
                 : "This code expired. A code works for ten minutes.")
                .font(FormMetrics.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("device-code-gone")
        }
    }

    /// A code for a phone that `team.json` does not hold yet, in the card where the form was: the code, the words to
    /// scan it, how long it still works and its picture, then Cancel. The phone that brings it is added with its own
    /// address, and its new row takes the place of this block (`read`). A phone that is a device already takes the
    /// same code for its own row, and the block goes too.
    private func newPhone(_ made: MadeCode) -> some View {
        VStack(alignment: .trailing, spacing: 9) {
            codeBlock(made, words: [String(l10n: "Scan with your phone."), OwnerDevices.left(made.expires, now: now)])
            Button("Cancel") { flow.cancelNewPhone() }.buttonStyle(FleetOutlineButtonStyle())
                .accessibilityIdentifier("device-new-cancel")
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 12)
    }

    /// The code that this page has for this device, or nil.
    private func shown(_ device: OwnerDevice) -> MadeCode? { flow.code(for: device.device) }

    // MARK: add

    /// The new device, in the card: the name you call it and its own address. Fleet makes the `team.json` name from
    /// the label, so the owner types two things and not three.
    private var form: some View {
        let value = (draft ?? OwnerDeviceInput()).named(taken: devices.map(\.device))
        let reason = value.problem(existing: devices, limit: limit)
        let typed = !(draft?.label ?? "").isEmpty || !(draft?.address ?? "").isEmpty
        let fields = HStack(spacing: 8) {
            // Their placeholders in the muted words that read, with or without the cursor (`fieldPlaceholder`; fix
            // round 3, item 55): AppKit's own grey read 2.1–2.3:1.
            TextField(text: Binding(get: { draft?.label ?? "" }, set: { label in flow.editDraft { $0.label = label } }), prompt: Text(verbatim: "")) { Text("iPhone") }
                .fieldPlaceholder("iPhone", shows: (draft?.label ?? "").isEmpty)
                .fleetField().frame(width: 150).accessibilityIdentifier("device-new-label")
            TextField(text: Binding(get: { draft?.address ?? "" }, set: { address in flow.editDraft { $0.address = address } }), prompt: Text(verbatim: "")) { Text("100.84.1.20") }
                .fieldPlaceholder("100.84.1.20", shows: (draft?.address ?? "").isEmpty)
                .fleetField().frame(width: 170).accessibilityIdentifier("device-new-address")
                .onSubmit { Task { await add() } }
        }
        let buttons = HStack(spacing: 8) {
            if flow.saving { LoadingLine(String(l10n: "Adding \(value.label.isEmpty ? String(l10n: "the device") : value.label)…")).fixedSize() }
            Button("Cancel") { flow.cancelForm(); problem = nil }.buttonStyle(FleetOutlineButtonStyle())
            // Once the two fields make a device the hub takes: no grey button.
            if canWrite && reason == nil {
                Button("Add device") { Task { await add() } }.buttonStyle(FleetPrimaryButtonStyle())
                    .accessibilityIdentifier("device-new-save")
            }
        }
        return VStack(alignment: .leading, spacing: 9) {
            // **The fields and the buttons wrap below the card's width** (T-17, fix round 2): on one line they were
            // wider than the window at 960 pt, which cut "Cancel" and pushed the whole card past the window's edge.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { fields; Spacer(minLength: 8); buttons }
                VStack(alignment: .trailing, spacing: 9) { fields.frame(maxWidth: .infinity, alignment: .leading); buttons }
                VStack(alignment: .leading, spacing: 9) {
                    TextField(text: Binding(get: { draft?.label ?? "" }, set: { label in flow.editDraft { $0.label = label } }), prompt: Text(verbatim: "")) { Text("iPhone") }
                        .fieldPlaceholder("iPhone", shows: (draft?.label ?? "").isEmpty)
                        .fleetField().accessibilityIdentifier("device-new-label")
                    TextField(text: Binding(get: { draft?.address ?? "" }, set: { address in flow.editDraft { $0.address = address } }), prompt: Text(verbatim: "")) { Text("100.84.1.20") }
                        .fieldPlaceholder("100.84.1.20", shows: (draft?.address ?? "").isEmpty)
                        .fleetField().accessibilityIdentifier("device-new-address")
                        .onSubmit { Task { await add() } }
                    buttons.frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            // Only what is wrong with what he typed (D-2): the two fields' own words say what goes in them.
            if typed, let reason {
                Text(reason).font(FormMetrics.detail).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("device-new-note")
            }
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 12)
    }

    // MARK: state

    /// The devices are a reading from before this visit that the visit has not read again, **and no round of the
    /// store's has read it either** (`FleetStore.keepLive`): one that is two rounds old. A reading of the last round
    /// is no last reading, however long this visit's own read takes (10 November 2026: under load that read took more
    /// than its second, and the orange line came and went under a list that was 12 seconds old).
    ///
    /// **One break of the hub says nothing** (17 November 2026): the rounds that did not read it again failed from one
    /// round after it, so it is the last reading only once they have failed one whole break, counted from the Mac's last
    /// wake when it is older, or while the fleet's state is old (`FleetStore.pageReadingIsOld`).
    private var waitsOld: Bool {
        guard store.readingWaits("devices.reading", since: opened), let kept = store.readingKept("devices.reading"),
              ContinuousClock.now - kept > .seconds(LiveReadings.every * 2) else { return false }
        return store.pageReadingIsOld(failedSince: kept + .seconds(LiveReadings.every))
    }

    /// One line at a time: the hub's own words about this page's last write first, then an old reading.
    @ViewBuilder private var statusLine: some View {
        if let problem {
            Text(problem).font(FormMetrics.detail).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).accessibilityIdentifier("devices-problem")
        } else if !sameHub {
            Text("The hub connection changed. Open Servers again.").font(FormMetrics.detail).foregroundStyle(.orange)
        } else if (reading.isOld || waitsOld) && !store.hubNoticeShows {
            // Not before this visit's read has had a second: it takes the line away when it answers in time.
            Held(since: opened) {
                Text("Last reading \(Servers.age(reading.at, now: now)). Founderizer reads again every 15 seconds.")
                    .font(FormMetrics.detail).foregroundStyle(.orange).accessibilityIdentifier("devices-stale")
            }
        }
    }

    // MARK: the hub

    /// A failure was the last visit's: this visit reads again before it says so. An old reading counts its break from
    /// this visit (`PageReading.visited`).
    private func visited() {
        if case .failed = kept { kept = .loading } else if kept.failedSince != nil { kept = kept.visited() }
    }

    private func loop() async {
        while !Task.isCancelled {
            await read()
            // Every three seconds while a new phone's code shows, so its row takes the code's place at once.
            do { try await store.nap(newCode == nil ? 15 : 3) } catch { return }
        }
    }

    private func read() async {
        guard sameHub, let database else { return }
        let client = HubClient()
        let first = kept.list == nil
        do {
            let fresh = try await client.ownerDevices(hub: hub, database: database)
            let snapshot = try await client.team(hub: hub, database: database)
            if first { await store.settle(since: opened) }
            guard sameHub else { return }
            kept = .current(fresh, at: now)
            flow.phoneAdded(fresh.devices)
            team = snapshot
            await DoorCallSigning.certify(fresh.devices, store: store, hub: hub, database: database)
        } catch {
            if first { await store.settle(since: opened) }
            guard sameHub else { return }
            // The row says that the devices are unavailable; the hub's own words are its line, and the system's
            // own words for a request that got no answer are behind it.
            cause = error.localizedDescription
            kept = kept.failed(HubError.said(error) ?? "")
        }
    }

    /// Each write below starts only while the group can write and no other write of it is on its way, and its end
    /// changes the group only while what it opened is still open (`DevicesFlow`). The group stays busy through the read
    /// after the write, so the row that it changed comes with its end.
    private func add() async {
        guard canWrite, flow.beginSave() else { return }
        if team == nil { await read() }
        let value = (draft ?? OwnerDeviceInput()).named(taken: devices.map(\.device))
        guard let sha = team?.sha256, let payload = try? value.payload(),
              value.problem(existing: devices, limit: limit) == nil else {
            flow.endSave(saved: false)
            problem = String(l10n: "Check the name and the address before you save.")
            return
        }
        let saved = await store.submitCommand(.ownerDevice(device: value.device, sha256: sha, delete: false), note: payload)
        problem = saved.confirmed ? nil : refusal(saved, String(l10n: "Founderizer did not save the device."))
        await read()
        flow.endSave(saved: saved.confirmed)
    }

    private func remove(_ device: OwnerDevice) async {
        guard canWrite, flow.beginRemove(device.device) else { return }
        if team == nil { await read() }
        guard let sha = team?.sha256 else {
            flow.endRemove(device.device, removed: false)
            problem = String(l10n: "Founderizer has no current team.json. Try again.")
            return
        }
        let removed = await store.submitCommand(.ownerDevice(device: device.device, sha256: sha, delete: true), note: "")
        problem = removed.confirmed ? nil : refusal(removed, String(l10n: "Founderizer did not remove the device."))
        await read()
        flow.endRemove(device.device, removed: removed.confirmed)
    }

    /// Add device on a hub with `device_by_code`: one code for a new phone, shown at once in the card.
    private func makeNewCode() async {
        guard canWrite, flow.beginNewCode() else { return }
        let known = devices.map(\.device)
        // the receipt of this request, never another command's that went meanwhile (R23)
        let sent = await store.submitCommand(.newDeviceCode)
        if sent.confirmed {
            let receipt = sent.receipt
            let made = MadeCode(code: receipt?.code, expires: receipt?.expires ?? 0, known: known)
            DeviceBinds.remember(made.bind, until: made.expires + 3600)
            flow.endNewCode(made)
            problem = nil
        } else {
            flow.endNewCode(nil)
            problem = refusal(sent, String(l10n: "The hub made no code."))
        }
    }

    private func makeCode(_ device: OwnerDevice) async {
        guard canWrite, flow.beginCode(device.device) else { return }
        let sent = await store.submitCommand(.ownerDeviceCode(device: device.device))
        var made: MadeCode?
        if sent.confirmed {
            let receipt = sent.receipt
            if receipt?.device == device.device {
                made = MadeCode(code: receipt?.code, expires: receipt?.expires ?? 0)
                if let made { DeviceBinds.remember(made.bind, until: made.expires + 3600) }
            }
            problem = nil
        } else {
            problem = refusal(sent, String(l10n: "The hub made no code."))
        }
        await read()
        flow.endCode(device.device, made)
    }

    /// The hub's own words about a refused write, and the refused request leaves the outbox, so the window's request
    /// line does not repeat it. A request without an answer stays there, with its Retry.
    private func refusal(_ result: FleetStore.Submission, _ fallback: String) -> String {
        guard let id = result.id, let request = store.outboxRequests.first(where: { $0.requestID == id && $0.refusal != nil })
        else { return result.failure ?? store.storageError ?? fallback }
        let words = request.refusalLine ?? fallback
        store.discard(request)
        return words
    }
}

/// **What the group "Your devices" has open, and its one write on its way**: one case at a time, so a form, a code and a
/// confirmation never stand together, and no second write starts beside the first (a second press of Add device made a
/// second code). A write starts only from a case that offers it (`begin…`), and its end changes the group only while
/// that write's case still stands (`end…`): a Cancel meanwhile keeps what he chose. A Cancel closes its form or its
/// confirmation at once, also while its write is on its way: that write goes on, and the group stays busy until it ends
/// (`adding`, `removing`), so no second write starts beside it and its end opens nothing.
enum DevicesFlow: Equatable {
    /// A code that the page made. A nil `code` means that the hub made one and Fleet did not get it.
    struct Code: Equatable {
        let code: String?
        let expires: Double
        /// The devices when a code for a new phone was made: a device that is not one of them is that phone, and so is
        /// one of them whose key is newer than the code (`OwnerDevices.codeTaken`).
        var known: [String] = []
        /// The QR's one-time value (owner feature `door_calls`), which this Mac keeps to certify the phone's key.
        var bind = DeviceBinding.newBind()
    }

    case idle
    /// Add device's two fields (a hub without `device_by_code`), and the device on its way to the hub while `saving`.
    case form(OwnerDeviceInput, saving: Bool)
    /// Add device on a hub with `device_by_code`: the code for a new phone is on its way.
    case makingNewCode
    /// The code for a new phone, in the card where the form was.
    case newPhone(Code)
    /// A row's New code is on its way.
    case makingCode(device: String)
    /// A row's code.
    case code(device: String, Code)
    /// A row's Remove waits for its second click, and the removal is on its way while `removing`.
    case confirming(device: String, removing: Bool)
    /// Cancel closed the form while its device was on its way: nothing is open, and the group waits for that write.
    case adding
    /// Cancel closed the confirmation while its removal was on its way: the row still says "Removing…", and the group
    /// waits for that removal.
    case removing(device: String)

    /// A write of the group is on its way.
    var busy: Bool {
        switch self {
        case .form(_, let saving): saving
        case .confirming(_, let removing): removing
        case .makingNewCode, .makingCode, .adding, .removing: true
        case .idle, .newPhone, .code: false
        }
    }

    var draft: OwnerDeviceInput? { if case .form(let draft, _) = self { draft } else { nil } }
    var saving: Bool { if case .form(_, true) = self { true } else { false } }
    var newPhone: Code? { if case .newPhone(let code) = self { code } else { nil } }
    var confirming: String? { if case .confirming(let device, _) = self { device } else { nil } }
    /// The device whose removal is on its way, with its confirmation open or closed: its row says "Removing…".
    var removingDevice: String? {
        switch self {
        case .confirming(let device, removing: true), .removing(let device): device
        default: nil
        }
    }
    func code(for device: String) -> Code? {
        if case .code(let shown, let code) = self, shown == device { code } else { nil }
    }

    /// Add device on an older hub: the empty form. Not while a write is on its way or the form is open.
    mutating func openForm() -> Bool {
        guard !busy, draft == nil else { return false }
        self = .form(OwnerDeviceInput(), saving: false)
        return true
    }

    mutating func editDraft(_ change: (inout OwnerDeviceInput) -> Void) {
        guard case .form(var draft, let saving) = self else { return }
        change(&draft)
        self = .form(draft, saving: saving)
    }

    /// Cancel of the form. While its device is on its way, that write goes on, and the group waits for it (`adding`).
    mutating func cancelForm() {
        switch self {
        case .form(_, saving: false): self = .idle
        case .form(_, saving: true): self = .adding
        default: break
        }
    }

    mutating func beginSave() -> Bool {
        guard case .form(let draft, saving: false) = self else { return false }
        self = .form(draft, saving: true)
        return true
    }

    /// The device went (the form shuts) or did not (the form stays, with what he typed). After a Cancel, the group
    /// is free again, and the form stays shut.
    mutating func endSave(saved: Bool) {
        switch self {
        case .form(let draft, saving: true): self = saved ? .idle : .form(draft, saving: false)
        case .adding: self = .idle
        default: break
        }
    }

    /// Add device on a hub with `device_by_code`. Not while a write is on its way or the form is open.
    mutating func beginNewCode() -> Bool {
        guard !busy, draft == nil else { return false }
        self = .makingNewCode
        return true
    }

    /// The hub's answer: its code, or none (a refusal, or a receipt with no code).
    mutating func endNewCode(_ code: Code?) {
        guard self == .makingNewCode else { return }
        self = code.map { .newPhone($0) } ?? .idle
    }

    /// Cancel under a new phone's code.
    mutating func cancelNewPhone() { if newPhone != nil { self = .idle } }

    /// The phone that brought the new phone's code is in the list: its row takes the code's place.
    mutating func phoneAdded(_ devices: [OwnerDevice]) {
        guard let code = newPhone, OwnerDevices.codeTaken(by: devices, known: code.known, expires: code.expires) else { return }
        self = .idle
    }

    /// A row's New code: the code of another row, a new phone's or a confirmation goes. Not while a write is on its way
    /// or the form is open.
    mutating func beginCode(_ device: String) -> Bool {
        guard !busy, draft == nil else { return false }
        self = .makingCode(device: device)
        return true
    }

    mutating func endCode(_ device: String, _ code: Code?) {
        guard self == .makingCode(device: device) else { return }
        self = code.map { .code(device: device, $0) } ?? .idle
    }

    /// A row's Remove: its confirmation. Not while a write is on its way or the form is open.
    mutating func askRemove(_ device: String) -> Bool {
        guard !busy, draft == nil else { return false }
        self = .confirming(device: device, removing: false)
        return true
    }

    /// Cancel of a confirmation: it closes. A removal on its way cannot be called back: it goes on, its row keeps its
    /// wait, and the group waits for it (`removing`).
    mutating func cancelRemove() {
        switch self {
        case .confirming(_, removing: false): self = .idle
        case .confirming(let device, removing: true): self = .removing(device: device)
        default: break
        }
    }

    mutating func beginRemove(_ device: String) -> Bool {
        guard self == .confirming(device: device, removing: false) else { return false }
        self = .confirming(device: device, removing: true)
        return true
    }

    /// The device went (the confirmation goes with its row) or did not (the confirmation stays for another try). After
    /// a Cancel, the group is free again, and the confirmation stays shut.
    mutating func endRemove(_ device: String, removed: Bool) {
        if self == .removing(device: device) {
            self = .idle
        } else if self == .confirming(device: device, removing: true) {
            self = removed ? .idle : .confirming(device: device, removing: false)
        }
    }
}

/// The devices' reading (`PageReading` in FleetCore): loading, current, an old one, and a failed read.
private typealias DeviceReading = PageReading<OwnerDeviceList>

private extension PageReading where Value == OwnerDeviceList {
    var list: OwnerDeviceList? { value }
}

/// **A device's code and its picture**: side by side where the row holds both, as before, and the picture under the
/// code where it does not (fix round 2, item 101). At 960 points the row left the code too little room, and it broke
/// in two, "6PNY–" over "MTCU". The first view is the code with its words, never narrower than the code; the second is
/// the picture.
private struct CodeAndPicture: Layout {
    /// The least room between the two side by side (the stack's 18 points either side of its 8-point spacer), and the
    /// room between them one under the other.
    private let beside: CGFloat = 44, under: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2, let words = subviews.first, let picture = subviews.last else { return .zero }
        let shape = picture.sizeThatFits(.unspecified)
        let width = proposal.width ?? words.sizeThatFits(.unspecified).width + beside + shape.width
        if fitsBeside(width, words, shape) {
            let text = words.sizeThatFits(ProposedViewSize(width: width - beside - shape.width, height: nil))
            return CGSize(width: width, height: max(text.height, shape.height))
        }
        let text = words.sizeThatFits(ProposedViewSize(width: width, height: nil))
        return CGSize(width: width, height: text.height + under + shape.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2, let words = subviews.first, let picture = subviews.last else { return }
        let shape = picture.sizeThatFits(.unspecified)
        if fitsBeside(bounds.width, words, shape) {
            let room = ProposedViewSize(width: bounds.width - beside - shape.width, height: nil)
            words.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: room)
            picture.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(shape))
        } else {
            let room = ProposedViewSize(width: bounds.width, height: nil)
            let text = words.sizeThatFits(room)
            words.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: room)
            picture.place(at: CGPoint(x: bounds.minX, y: bounds.minY + text.height + under), anchor: .topLeading,
                          proposal: ProposedViewSize(shape))
        }
    }

    /// Side by side, the words need the code's own width at least, and wrap in what the picture leaves.
    private func fitsBeside(_ width: CGFloat, _ words: LayoutSubview, _ picture: CGSize) -> Bool {
        words.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width + beside + picture.width <= width
    }
}
