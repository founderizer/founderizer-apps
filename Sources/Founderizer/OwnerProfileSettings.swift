import AppKit
import FleetCore
import FleetOwnerAPI
import SwiftUI
import UniformTypeIdentifiers

/// **Settings › General › Your profile** (owner feature `owner_profile`, owner API 1.200): the row Name, the name that
/// the agents call the owner by. The owner, 16 November 2026: "Probably during onboarding and as a setting in general, we
/// should have something like your profile with the user name so the fleet can address them properly?", and to the
/// picture of this section above Notifications, "Mac account + Settings row": no page in the first run, because the Mac
/// gives the fleet its account's first name by itself (`FleetStore.ownerProfileTick`); this row shows the fleet's name
/// and changes it.
///
/// **Under it, while the hub lists `company`** (Founderizer for Teams, owner API 1.349; the owner's "Yes, there" of 25
/// November 2026 to the picture of the two rows, decision D88), the rows Company and Logo: the company's name and logo,
/// which a member's app shows over the company's agents. `company` is the page of `GET /ui/company`, nil while the hub
/// does not list the feature (`SettingsPage`), and then the section is Name alone.
struct OwnerProfileSection: View {
    @Bindable var store: FleetStore
    let page: OwnerProfilePage
    let company: CompanyPage?
    /// The page's count of company writes, which keeps a reading from before a write off the rows.
    let writes: CompanyWrites
    let reloaded: (OwnerProfilePage) -> Void
    let companyReloaded: (CompanyPage) -> Void

    var body: some View {
        FormSection("Your profile") {
            SavedTextRow(store: store, title: String(l10n: "Name"), symbol: "person", identifier: "owner-name",
                         kept: page.name?.value ?? "", reading: page.db, check: OwnerProfile.keptName,
                         refused: String(l10n: "Use letters and spaces only, at most 40 characters.")) { name, hub, db, client in
                let profiles = OwnerProfileClient()
                _ = try await profiles.save([OwnerProfile.name: name], hub: hub, database: db, client: client)
                if let fresh = try? await profiles.read(hub: hub, database: db), store.hub == hub { reloaded(fresh) }
            }
            if let company {
                // One line of at most 60 code points: the field holds no more (`CompanyProfile.fieldText`), and the hub
                // says why it refuses anything else, as a failed save of the row.
                SavedTextRow(store: store, title: String(l10n: "Company"), symbol: "building.2", identifier: "company-name",
                             kept: company.name ?? "", reading: company.db, check: { CompanyProfile.sentName($0) },
                             refused: "", shape: { CompanyProfile.fieldText($1, was: $0) }) { name, hub, db, client in
                    let companies = CompanyProfileClient()
                    writes.begin()
                    do {
                        _ = try await companies.save(name: name, hub: hub, database: db, client: client)
                    } catch {
                        writes.end()
                        throw error
                    }
                    writes.end()
                    let mark = writes.mark
                    if let fresh = try? await companies.read(hub: hub, database: db), store.hub == hub, writes.accepts(mark) {
                        companyReloaded(fresh)
                    }
                }
                CompanyLogoRow(store: store, page: company, writes: writes, reloaded: companyReloaded)
            }
        }
    }
}

/// **One row of a text field that saves itself**, as a role's Name does: on Return, when it loses focus and when the
/// page goes away. **Only a change that he typed is saved**: the field keeps the value that it showed when he began
/// (`base`), so a value that the Mac, his own agent or another of his devices gives the fleet while the field has the
/// cursor is never taken back by a click in and out. Saves reach the hub in the order he typed them, and only the
/// newest changes the row. A failed save is the row's warning and `SaveMark`'s Try again, and the field keeps what he
/// typed. The rows Name and Company of Your profile.
struct SavedTextRow: View {
    @Bindable var store: FleetStore
    let title: String
    let symbol: String
    let identifier: String
    /// The value now, as the hub keeps it.
    let kept: String
    /// The generation of the reading that `kept` comes from.
    let reading: String
    /// The value as the hub keeps it, or nil for one that it would refuse (the row then says `refused`).
    let check: (String) -> String?
    let refused: String
    /// What the field holds of what he typed or pasted (`now`), from what it held (`was`): Name holds all of it.
    var shape: (_ was: String, _ now: String) -> String = { $1 }
    /// One save of a checked value to `hub` at generation `db` for `client`, with the reading of it again.
    let save: @MainActor (_ value: String, _ hub: URL, _ db: String, _ client: String) async throws -> Void

    @State private var typed = ""
    /// His edit and his saves (`SavedTextEdit`): the value the field showed when he began, and the newest save's mark.
    @State private var edit = SavedTextEdit()
    /// The save on its way: the next one waits for it, so two values reach the hub in the order he typed them.
    @State private var sending: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var canWrite: Bool { store.writesNow && store.state?.db != nil }

    var body: some View {
        FormRow(title, symbol: symbol, warning: edit.mark?.failure) {
            HStack(spacing: 8) {
                SaveMark(state: edit.mark, retry: keep)
                TextField(text: $typed, prompt: Text(verbatim: "")) { Text(title) }
                    .fieldPlaceholder(title, shows: typed.isEmpty).fleetField(focus: $focused)
                    .frame(width: 190)
                    .disabled(!canWrite)
                    .onSubmit(keep)
                    .accessibilityIdentifier(identifier)
            }
        }
        // The hub's value, while he does not type: a value that the fleet got meanwhile shows at once.
        .task(id: kept) { if edit.base == nil { typed = kept } }
        // what he types or pastes takes the field's shape; the hub's own value shows as it is
        .onChange(of: typed) { was, now in
            guard now != kept else { return }
            let shaped = shape(was, now)
            if shaped != now { typed = shaped }
        }
        .onChange(of: focused) { was, now in
            if now { edit.begin(typed) }
            if was { keep() }
        }
        // Saved for 3 seconds, of that save alone: a later save's mark is its own, and the wait ends with the row.
        .task(id: edit.save) {
            guard case .saved(let number) = edit.save else { return }
            try? await Task.sleep(for: .seconds(SavedTextEdit.markSeconds))
            if !Task.isCancelled { edit.fade(number) }
        }
        .onDisappear(perform: keep)
    }

    /// Saves the value as he typed it, as the hub keeps it, when it is not the one that the field showed when he began.
    /// It is read here, with the hub and its generation, before anything waits: the page going away loses none of it,
    /// and a save that waits behind another goes to the hub where he typed it.
    private func keep() {
        guard let began = edit.base else { return }
        guard let value = check(typed) else {
            edit.refuse(refused)
            return
        }
        guard value != check(began) else {
            // nothing new of his: once no save of his is on its way, the hub's value shows again
            if edit.unchanged(focused: focused) { typed = kept }
            return
        }
        // the generation of this page's own reading too: a section that goes after a switch of hub saves nothing there
        guard canWrite, let db = store.state?.db, reading == db else {
            edit.refuse(String(l10n: "This reading of your fleet is old. Refresh it before you send."))
            return
        }
        let number = edit.send(value), hub = store.hub, client = store.installation, before = sending
        sending = Task {
            await before?.value
            await send(value, number: number, hub: hub, database: db, client: client)
        }
    }

    /// One save. Only the newest of his saves changes the row: an older one that ends after it says nothing.
    private func send(_ value: String, number: Int, hub: URL, database: String, client: String) async {
        do {
            try await save(value, hub, database, client)
            if edit.succeeded(number, focused: focused) { typed = value }
        } catch {
            // the hub keeps the value that it had: his stays in the field (what he types meanwhile stays as it is), and
            // Try again, or the field's next focus loss, sends it once more
            if edit.failed(number, People.reason(error), kept: kept, focused: focused) { typed = value }
        }
    }
}

/// **His edit of a `SavedTextRow` and its saves**: the value that the field showed when he began (`base`, until that
/// edit ends), and one mark for the newest save: on its way, saved for a moment, or failed. Each save has a number, and
/// only the newest one's end changes the row; a Saved mark goes after its 3 seconds only while it is still that save's.
/// A check that refuses a newer value while a save is on its way keeps that save's number (`refusedWhileSending`): its
/// failure still shows, and its success leaves his refused value and the check's words, with no Saved.
struct SavedTextEdit: Equatable {
    enum Save: Equatable {
        case none
        /// Save `number` is the newest, and on its way.
        case sending(Int)
        /// Save `number` was taken: Saved shows for `markSeconds`.
        case saved(Int)
        /// A save or a check failed, in these words: Try again sends his value once more.
        case failed(String)
        /// Save `number` is the newest, and on its way, and the check refused a newer value of his: the check's words
        /// show (no mark once he typed back a value with nothing new). The failure of that save still shows; its
        /// success leaves the check's words, and Saved shows only after he typed back a value with nothing new.
        case refusedWhileSending(Int, words: String?)
    }

    static let markSeconds: Double = 3

    /// The value that the field showed when he began to type, until that edit ends.
    private(set) var base: String?
    private(set) var save = Save.none
    /// The number of the last save.
    private(set) var count = 0

    var mark: SaveState? {
        switch save {
        case .none: nil
        case .sending: .saving
        case .saved: .saved
        case .failed(let words): .failed(words)
        case .refusedWhileSending(_, let words): words.map { .failed($0) }
        }
    }

    /// The newest save is on its way.
    var pending: Bool { onItsWay != nil }
    /// The number of the newest save while it is on its way.
    private var onItsWay: Int? {
        switch save {
        case .sending(let number), .refusedWhileSending(let number, _): number
        case .none, .saved, .failed: nil
        }
    }

    /// The field took the cursor: his edit begins from what it shows, unless one is open.
    mutating func begin(_ shown: String) { if base == nil { base = shown } }

    /// The value cannot go (the check refused it, or the reading is old). A save on its way stays on its way.
    mutating func refuse(_ words: String) {
        if let number = onItsWay { save = .refusedWhileSending(number, words: words) } else { save = .failed(words) }
    }

    /// Nothing new of his. True when the field shows the hub's value again: no cursor, and no save of his on its way.
    mutating func unchanged(focused: Bool) -> Bool {
        switch save {
        case .failed: save = .none
        case .refusedWhileSending(let number, _?): save = .refusedWhileSending(number, words: nil)
        case .none, .sending, .saved, .refusedWhileSending(_, nil): break
        }
        guard !focused, !pending else { return false }
        base = nil
        return true
    }

    /// A save of `value` goes: its number.
    mutating func send(_ value: String) -> Int {
        base = value
        count += 1
        save = .sending(count)
        return count
    }

    /// Save `number` was taken. True when the row takes it (it is the newest) and the field, with no cursor, shows it.
    /// A newer value of his that the check refused stays in the field, with the check's words and its edit: the saved
    /// value does not write over it, and Saved does not show beside a value that cannot go.
    mutating func succeeded(_ number: Int, focused: Bool) -> Bool {
        guard onItsWay == number else { return false }
        if case .refusedWhileSending(_, let words?) = save {
            save = .failed(words)
            return false
        }
        save = .saved(number)
        guard !focused else { return false }
        base = nil
        return true
    }

    /// Save `number` failed: the newest one's words; the edit begins again from the hub's value, so the field's next
    /// focus loss sends his once more. True when the field, with no cursor, shows his value.
    mutating func failed(_ number: Int, _ words: String, kept: String, focused: Bool) -> Bool {
        guard onItsWay == number else { return false }
        save = .failed(words)
        base = kept
        return !focused
    }

    /// Save `number`'s Saved ends, while it is still that save's.
    mutating func fade(_ number: Int) { if save == .saved(number) { save = .none } }
}

/// **The row Logo** (D88): the logo's tile while there is a logo (`LogoTile`), Choose…, which opens the Mac's file
/// panel for one picture, and the trash, which removes the logo at once. The picture goes as `picked` makes it: the
/// small one, which the tile shows, and the large one beside it to a hub that takes it (owner API 1.398).
///
/// **The tile shows the hub's truth**: the hub keeps only a picture's own chunks, so the row never shows the bytes that
/// went. While a save is on its way, after one that failed, and after one that the hub took until the read that follows
/// it answers (or, when that read fails, until a reading has the receipt's `logo`), the tile shows his choice (a
/// picture, or none after the trash); "Saved" comes with a reading that has the receipt's logo. After a failed save, Try
/// again sends his choice once more; the hub's logo comes back when he leaves the page. While a picture is made or a
/// write runs, and until the read after it answers (`busy`), Choose…, the trash and Try again are dimmed, so no two
/// writes go out in no order.
struct CompanyLogoRow: View {
    @Bindable var store: FleetStore
    let page: CompanyPage
    let writes: CompanyWrites
    let reloaded: (CompanyPage) -> Void

    /// His choice, until a reading of the hub shows it: a picture (both of its sizes), or no logo.
    private enum Choice: Equatable {
        case picture(CompanyLogo.Pair)
        case removed
        var png: Data? { if case .picture(let pair) = self { pair.small } else { nil } }
        var png128: Data? { if case .picture(let pair) = self { pair.large } else { nil } }
    }

    /// The `logo` of the receipt of his last write that the hub took, until a reading has it.
    private struct Awaited: Equatable { let logo: String? }

    @State private var choice: Choice?
    @State private var awaited: Awaited?
    @State private var saving: SaveState?
    @State private var busy = false

    /// The Mac's file panel for one picture: a modal panel, which a test cannot press, so a test gives the file here.
    static var pickFile: @MainActor () -> URL? = {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        return panel.runModal() == .OK ? panel.url : nil
    }
    /// The logo of the file that he picked, made away from the main thread (`picked`); a test puts a gate before it.
    static var make: @Sendable (URL) throws -> CompanyLogo.Pair = { try picked($0) }

    /// **The logo of a picture file**, as `CompanyLogo` makes it, always drawn again (`remake`): a PNG of 64 x 64 pixels
    /// and one of 128 x 128, each scaled from the file, in sRGB with no colour profile, so that no profile's name or text
    /// leaves the owner's Mac (decisions D115 and D149). Both, whatever the hub: each send gives the hub's features of
    /// that moment to the client, which sends the large one only to a hub that takes it (`logoFields`), so Try again
    /// after a change of the hub's release sends what that hub takes.
    nonisolated static func picked(_ file: URL) throws -> CompanyLogo.Pair {
        try CompanyLogo.pngs(from: file, remake: true, large: true)
    }

    private var canWrite: Bool { store.writesNow && store.state?.db != nil }
    /// The logo that the row shows: his choice while it stands, else the hub's.
    private var shown: Data? { choice.map(\.png) ?? page.png }
    private var hasLogo: Bool { choice.map { $0 != .removed } ?? (page.logo != nil) }

    var body: some View {
        FormRow(String(l10n: "Logo"), symbol: "photo", warning: saving?.failure) {
            HStack(spacing: 8) {
                // Try again sends his choice once more; after a picture that did not open, it opens the panel again. While
                // a picture is made or a write runs, it is dimmed as Choose… and the trash are: no two writes in no order.
                SaveMark(state: saving, retry: { if let choice { send(choice) } else { choose() } })
                    .disabled(busy)
                if let shown, let image = CompanyProfile.logoImage(shown) {
                    LogoTile(image: image, side: LogoTile.settingsSide).accessibilityIdentifier("company-logo-tile")
                }
                Button(String(l10n: "Choose…"), action: choose)
                    .buttonStyle(FleetOutlineButtonStyle()).disabled(!canWrite || busy)
                    .accessibilityIdentifier("company-logo-choose")
                if hasLogo {
                    IconButton(symbol: "trash", words: String(l10n: "Remove logo")) { send(.removed) }
                        .disabled(!canWrite || busy)
                        .accessibilityIdentifier("company-logo-remove")
                }
            }
        }
        // a reading of the page after his write: the page keeps none that started before it (`CompanyWrites`)
        .onChange(of: page) { _, now in settle(now) }
        // Saved for 3 seconds from its own moment: a later save that ends meanwhile starts its own 3 seconds, which the
        // earlier one's end does not cut short.
        .task(id: saving) {
            guard saving == .saved else { return }
            try? await Task.sleep(for: .seconds(SavedTextEdit.markSeconds))
            if !Task.isCancelled, saving == .saved { saving = nil }
        }
    }

    /// The file panel, then the logo that `make` makes of the file. A file that is no picture, or one that does not
    /// fit, sends nothing, and the row says so in the words of a picture that did not open.
    private func choose() {
        guard let url = Self.pickFile() else { return }
        busy = true
        let make = Self.make
        Task {
            let made = await Task.detached(priority: .userInitiated) { try make(url) }.result
            busy = false
            switch made {
            case .success(let pair): send(.picture(pair))
            case .failure:
                // a new choice of his that did not open takes the place of an earlier one that did not save
                choice = nil
                saving = .failed(String(l10n: "That picture did not open."))
            }
        }
    }

    /// One save of his choice. **A read that starts after the hub's receipt is the truth**: when it answers, his choice
    /// ends and the row shows what it read, with "Saved" when that is the receipt's logo, and with no mark when another
    /// device wrote meanwhile. When that read fails, his choice stays until the page's next reading, which started after
    /// the write (`settle`). The controls stay dimmed until the read has answered.
    private func send(_ chosen: Choice) {
        choice = chosen
        awaited = nil
        guard canWrite, let db = store.state?.db, page.db == db else {
            saving = .failed(String(l10n: "This reading of your fleet is old. Refresh it before you send."))
            return
        }
        // the hub's features of this send (a state that the hub gave within `FleetStore.writesWithin`): Try again reads
        // them again, so a hub that took or lost `company_large` meanwhile gets what it takes now
        let hub = store.hub, client = store.installation, features = store.state?.ui_features ?? []
        busy = true
        saving = .saving
        Task {
            let companies = CompanyProfileClient()
            writes.begin()
            do {
                let receipt = try await companies.save(png: chosen.png, png128: chosen.png128, features: features, hub: hub,
                                                       database: db, client: client)
                writes.end()
                awaited = Awaited(logo: receipt.logo)
                let mark = writes.mark
                if let fresh = try? await companies.read(hub: hub, database: db), store.hub == hub, writes.accepts(mark) {
                    reloaded(fresh)
                    finish(saved: fresh.logo == receipt.logo)
                }
                // a read that failed: his choice stays until the page's next reading
                busy = false
            } catch {
                writes.end()
                busy = false
                saving = .failed(People.reason(error))
            }
        }
    }

    /// The page's first reading after his write, when the read after it failed: it ends his choice, with "Saved" when it
    /// has the receipt's logo.
    private func settle(_ reading: CompanyPage) {
        guard let awaited else { return }
        finish(saved: reading.logo == awaited.logo)
    }

    /// His choice ends, and the tile shows the hub's reading: "Saved" for a moment when it has the receipt's logo.
    private func finish(saved: Bool) {
        awaited = nil
        choice = nil
        saving = saved ? .saved : nil
    }
}

/// **The company's writes of this page** (the rows Company and Logo), so that the page shows no reading from before a
/// write: a company write does not change the hub's generation (`db`), so a read of General's loop that started before
/// his write and answered after it would bring the old name or logo back. A write raises the count when it begins and
/// when it ends; a read takes a mark when it starts (none while a write runs, whose answer it may not have), and its
/// reading is kept only when the count has not moved since.
@MainActor final class CompanyWrites {
    private var count = 0, running = 0
    func begin() { count += 1; running += 1 }
    func end() { count += 1; running -= 1 }
    /// The mark of a read that starts now; nil while a write runs.
    var mark: Int? { running == 0 ? count : nil }
    /// A read that started at `mark` may be kept: no write began or ended since.
    func accepts(_ mark: Int?) -> Bool { mark == count }
}

/// **A company's logo on its tile**: the PNG on a white plate, its corners a quarter of its side, with no hairline (the
/// picture of Settings that the owner approved, decision D88). The member's tile over the company's agents (a later
/// piece, 18 points, D87) takes the same rule.
struct LogoTile: View {
    let image: CGImage
    let side: CGFloat
    /// The tile of the row Logo of Settings › General › Your profile.
    static let settingsSide: CGFloat = 28
    static let plate = Color.white
    static func corner(_ side: CGFloat) -> CGFloat { side / 4 }

    var body: some View {
        Image(decorative: image, scale: 1).resizable().interpolation(.high)
            .frame(width: side, height: side)
            .background(Self.plate)
            .clipShape(RoundedRectangle(cornerRadius: Self.corner(side), style: .continuous))
    }
}
