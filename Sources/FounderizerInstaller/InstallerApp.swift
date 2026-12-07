import AppKit
import Darwin
import FleetCore
import FleetMark
import Observation
import SwiftUI

/// The Founderizer installer for **a Mac that stays on** (PRODUCT.md 2 and P3).
///
/// The customer downloads it, opens it on the Mac mini or Mac Studio that will run their agents, and types the one
/// link code it shows into Founderizer on their own Mac. Their app then sends the order — their hub's address, the
/// one-time join line, the first agent's name and, when this Mac is not on their private network yet, their Tailscale
/// key — and from there this installer leads one sitting at this Mac (`MacSittingPage`), to the last press.
///
/// A bare Mac needs nothing first: macOS's own password dialog opens one root step (`Installer/setup.sh`), which
/// installs the rest. The password never reaches this app, the link code is the whole authorization of the order, and
/// three wrong codes stop the listener.
@main
struct FounderizerInstallerApp: App {
    @State private var model = InstallerModel()

    var body: some Scene {
        WindowGroup("Founderizer installer") {
            InstallerView(model: model)
                .frame(minWidth: model.page.isSmallWindow ? InstallerModel.smallWidth : 520,
                       minHeight: model.page.isSmallWindow ? InstallerModel.smallHeight : 440)
                .task { model.begin() }
        }
        .windowResizability(.contentMinSize)
    }
}

@MainActor @Observable
final class InstallerModel {
    private(set) var code = ""
    private(set) var port = UInt16(MacInstallerClient.port)
    private(set) var addresses: [String] = []
    private(set) var page = MacSittingPage.link
    /// The one word over the bar while the root step runs: nil before its first word.
    private(set) var word: String?
    /// What stopped the page, in the owner's words. Try again goes on from there.
    private(set) var failure: String?
    private(set) var laptop = false
    /// The owner came to this page with Back: it waits for him, with a Next, and opens nothing by itself.
    private(set) var cameBack = false
    /// **Whether this Mac is at it**, in one state: `idle`, `working` (a spinner takes the button's place, as on the
    /// setup page, and the owner has nothing to do) or `finishing` (the last press is on its way to the hub: no Back and
    /// no second press). Finishing is working too, so the two can never disagree.
    enum Busy: Equatable { case idle, working, finishing }
    private(set) var busy = Busy.idle
    var working: Bool { busy != .idle }
    var finishing: Bool { busy == .finishing }
    /// **Which sitting this is.** `first`: the whole sitting, page after page, with Back. `later`: an opening on a Mac
    /// that has joined, which leads only the pages that are missing, and `left` holds the ones still to come.
    enum Sitting: Equatable {
        case first
        case later(left: [MacSittingPage])
    }
    private(set) var sitting = Sitting.first
    var isLater: Bool { sitting != .first }
    /// The AI that this Mac runs without: the buttons of "Nothing is missing".
    private(set) var addable: [ServerAI] = []
    /// A later opening's reading has just asked for a screenshot, so the page does not ask a second time.
    @ObservationIgnored private var screenAsked = false
    /// What the hub says that this Mac needs, and the AI that the owner adds at this opening.
    @ObservationIgnored private var needs: MacNeeds?
    @ObservationIgnored private var plan = MacSittingPlan.both
    @ObservationIgnored private var adding: Set<ServerAI> = []
    @ObservationIgnored private var placed = false
    /// The one reading of Chrome that the Claude page's button or arrival runs now: nil when none runs.
    @ObservationIgnored private var chromeOpening: Task<Void, Never>?
    private var opening: Bool { chromeOpening != nil }
    /// **What the Claude page has done in Chrome so far**, with its own resets (`arrived`, `again`).
    private struct ClaudePage {
        /// Chrome has had its one start for the extension: it fetches the extension from there. Add Claude and Try
        /// again give it one more.
        var chromeStarted = false
        /// Once Claude Code is signed in or the proof has failed, the extension here is what the button goes to. It is
        /// a fact of this Mac, so no arrival takes it back.
        var toExtension = false
        /// The extension's own Authorize has come forward once at this arrival.
        var reconnected = false
        /// The browser tasks that proved nothing at this arrival.
        var tries = 0

        /// A new arrival at the page (no Back): its Authorize comes forward again, and its tries count from 0.
        mutating func arrived() {
            reconnected = false
            tries = 0
        }

        /// Try again: an arrival, and one more start of Chrome for an extension that it has not fetched.
        mutating func again() {
            arrived()
            chromeStarted = false
        }
    }
    @ObservationIgnored private var claudePage = ClaudePage()
    /// **What this Mac says at `/state`** to the owner's app, in one closed state: `report(_:)` is the one change of
    /// it, and it tells the listener.
    private enum Report {
        case waiting
        case running
        case done(verify: [VerifyCheck]?)
        case failed(String)

        var state: MacInstallState {
            switch self {
            case .waiting: MacInstallState(state: "waiting", says: "Waiting for your app.")
            case .running: MacInstallState(state: "running", says: "Setting up this Mac")
            case .done(let verify): MacInstallState(state: "done", says: "This Mac is in your fleet.", verify: verify)
            case .failed(let says): MacInstallState(state: "failed", says: says)
            }
        }
    }
    @ObservationIgnored private var reported = Report.waiting
    @ObservationIgnored private var listener: MacInstallerListener?
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var order: MacInstallOrder?
    /// The read of this Mac's own checks after the join, for the owner's app: a second join cancels the first one's.
    @ObservationIgnored private var checks: Task<Void, Never>?
    /// The path of a Mac with FileVault on: no restart and no page for automatic login. Until `fdesetup` says Off.
    private(set) var fileVault = true
    @ObservationIgnored private var run = ""
    /// Claude Code's own sign-in, which runs until the owner signs in: nil when none runs. Its id tells its own end from
    /// the end of one that came after it.
    @ObservationIgnored private var signIn: (id: UUID, task: Task<Void, Never>)?
    private var signingIn: Bool { signIn != nil }

    private static let home = FileManager.default.homeDirectoryForCurrentUser
    /// The root step's input. Only this Mac's user can open it.
    private static let work = home.appendingPathComponent(".founderizer-setup")
    /// What the root step writes: its one word, its log and its end. Only root can write here.
    private static let state = URL(fileURLWithPath: "/var/run/founderizer-setup")
    private static let record = home.appendingPathComponent(".fleet/sitting.json")
    /// This installer's build, kept with the root step that it starts (MacSittingRecord.resumes).
    private static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    private static let loginItem = home.appendingPathComponent("Library/LaunchAgents/com.founderizer.installer.plist")
    private static let installed = "/Applications/Founderizer Installer.app"
    private static let restartMark = "/Users/Shared/.founderizer-restart"
    /// The daemon that the root step arms in a first sitting alone (`setup.sh` `restart_once`), which the mark starts.
    private static let restartDaemon = "/Library/LaunchDaemons/com.founderizer.restart-once.plist"
    /// The file in the root step's folder that says that its run is a first sitting's, whose last press restarts this Mac.
    private static let firstSitting = "first-sitting"
    private static let chatGPT = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex"
    /// By path: macOS's list of app names can take minutes to learn an app that has just arrived.
    private static let chromeApp = "/Applications/Google Chrome.app"
    private static let chatGPTApp = "/Applications/ChatGPT.app"
    private static let systemSettingsApp = "/System/Applications/System Settings.app"
    static let smallWidth: CGFloat = 340, smallHeight: CGFloat = 360
    private static let reconnect = "https://clau.de/chrome/reconnect"
    private static let extensionPage = "chrome://extensions/?id=fcoeoabgfenejglbffodgkkbkcdhcgfn"
    private static let extensionStore = "https://chromewebstore.google.com/detail/claude/fcoeoabgfenejglbffodgkkbkcdhcgfn"
    /// The extension's own page: one Log in button while it is signed out, which always starts a sign-in of its own.
    private static let extensionLogin = "chrome-extension://fcoeoabgfenejglbffodgkkbkcdhcgfn/options.html"
    /// The last address that the runtime's own sign-in opened in Chrome: the button opens it again.
    private static let signInAddress = work.appendingPathComponent("sign-in-address")
    private static let extensionSignInQuery = "select url from urls where url like 'https://claude.ai/oauth/authorize?%' "
        + "and url like '%fcoeoabgfenejglbffodgkkbkcdhcgfn%' order by last_visit_time desc limit 1"
    /// The real browser task of the sitting: Claude Code in Chrome, with the owner there for what Chrome may ask.
    private static func proof(_ address: URL) -> String {
        "Open \(address.absoluteString) in Chrome with your browser tools, and wait until the page says Done. Use no other tool."
    }
    /// The sentence of macOS's own password dialog: what this Mac becomes, said once.
    private static let prompt = "This Mac stays signed in. Anyone who touches it acts as your agents."
    /// Looks at the Mac for its runtime, two seconds apart, before the page says that it did not come.
    private static let claudeWaits = 300
    /// Looks at a signed-in Mac for a Codex agent's own copy, three seconds apart.
    private static let codexWaits = 200
    /// Readings with Claude Code signed in and no browser, before the page says so: an extension on another account
    /// never answers, and nothing else would tell the owner.
    private static let browserWaits = 70
    private static let noScreen = "Computer Use cannot see this Mac's screen yet."
    /// The calls on arrival at Computer Use while OpenAI's window has not come.
    private static let windowCalls = 3
    private static let noHub = "Your hub did not answer. Try again."
    private static let vault = home.appendingPathComponent("Library/Application Support/AgentFleet/vault.sock")

    /// Where the agent's install puts it, or where its owner has it from before.
    private var claude: String {
        let own = Self.home.appendingPathComponent(".local/bin/claude").path
        return [own, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? own
    }
    /// The Codex agent's own copy, which its install job brings, beside the one in the ChatGPT app.
    private var agentCodex: String {
        let own = Self.home.appendingPathComponent(".local/bin/codex").path
        return [own, "/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
            .first { FileManager.default.isExecutableFile(atPath: $0) } ?? own
    }
    private var user: String { NSUserName() }

    /// Back stands in a first sitting: a later opening shows only what is missing, and goes on by itself.
    var canGoBack: Bool { !finishing && !isLater && page.previous(fileVault: fileVault, plan: plan) != nil }

    /// The page's logo: the app's own icon on this Mac. Claude Code has no app here, so Founderizer carries its logo.
    var logo: Image? {
        switch page.logo {
        case .claude: ProviderLogo.image("claude")
        case .systemSettings: Self.icon(Self.systemSettingsApp)
        case .chrome: Self.icon(Self.chromeApp)
        case .chatGPT: Self.icon(Self.chatGPTApp)
        case nil: nil
        }
    }

    private static func icon(_ app: String) -> Image { Image(nsImage: NSWorkspace.shared.icon(forFile: app)) }

    /// Comes back to the page of a sitting that a power cut stopped. Else: makes the link code and waits for the
    /// owner's own app.
    func begin() {
        guard listener == nil else { return }
        NSApplication.shared.disableRelaunchOnLogin()       // macOS would bring it back after Finish's restart
        guard moveToApplications() else { return }
        laptop = InstallerModel.modelName().localizedCaseInsensitiveContains("book")
        code = (0..<12).map { _ in String(ClaimCode.alphabet.randomElement() ?? "A") }.joined()
        addresses = InstallerModel.ownAddresses()
        reported = .waiting
        let listener = MacInstallerListener(code: code, state: reported.state) { [weak self] order in
            Task { @MainActor in self?.take(order) }
        }
        do { port = try listener.start() } catch {
            failure = "This Mac could not listen on port \(MacInstallerClient.port): \(error.localizedDescription)"
            return
        }
        self.listener = listener
        resume()
    }

    /// The sitting a quit or a power cut left: the root step, which goes on by itself, or the page it stood on. A Mac
    /// that has left its fleet has no sitting any more.
    private func resume() {
        for name in ["line", "authkey"] where !rootStepRuns {
            try? FileManager.default.removeItem(at: Self.work.appendingPathComponent(name))
        }
        let kept = MacSittingRecord.read(Self.record)
        let status = kept?.run.flatMap { run in file("exit").flatMap { MacSittingRead.status($0, run: run) } }
        if let kept, let run = kept.run, kept.resumes(runs: rootStepRuns, status: status, build: Self.build) {
            self.run = run
            page = .setup
            return watchRootStep()
        }
        guard joinedBefore else { return }
        if kept?.page == .setup { return startRootStep() }  // a power cut in its last part: it goes on, with no order
        watching { model in                                 // an order cancels it
            await model.readFileVault()
            guard !Task.isCancelled, model.page == .link else { return }   // an order came meanwhile
            await model.goOn(from: kept?.page)
        }
    }

    /// A start on a Mac that has joined. The hub says whether a sitting runs, never a file here: a page on the disk can
    /// be what a later opening left.
    private func goOn(from kept: MacSittingPage?) async {
        let reading = await readNeeds()
        guard order == nil, !Task.isCancelled else { return }   // an order or another page came meanwhile
        switch reading {
        case .left: break                                   // the link code stands: this Mac left its fleet
        case .older:
            if let kept, kept != .link { show(kept) }       // a hub from before the choice: as it was, with both
        case .unread:
            if let kept, kept != .link { page = .checking } // else the link code stands under the line, for a new hub
            failure = Self.noHub
        case .needs(let needs):
            self.needs = needs
            plan = needs.plan
            guard needs.inSitting else { return show(.checking) }
            let pages = plan.pages(fileVault: fileVault)
            show(kept.flatMap { pages.contains($0) ? $0 : nil } ?? MacSittingPage.setup.next(fileVault: fileVault, plan: plan) ?? .finish)
        }
    }

    private func readNeeds() async -> MacNeeds.Reading {
        MacNeeds.read((try? await LocalShell.sh("python3 \"$HOME/fleet-server/server.py\" needs", timeout: 40))?.output ?? "")
    }

    private var joinedBefore: Bool {
        FileManager.default.fileExists(atPath: Self.home.appendingPathComponent(".fleet/server.json").path)
    }

    /// The root step's process is alive: a process of root answers "not permitted", and a dead one "no such process".
    private var rootStepRuns: Bool {
        guard let pid = file("pid").flatMap({ pid_t($0) }) else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: The way into the sitting

    /// The download stands on a disk image that goes away. The login item needs a place that stays, so the installer
    /// copies itself once, and goes on from the copy. The copy is the app the owner just opened: no second question.
    private func moveToApplications() -> Bool {
        let here = Bundle.main.bundlePath, manager = FileManager.default
        guard here != Self.installed else { return true }
        try? manager.removeItem(atPath: Self.installed)
        guard !manager.fileExists(atPath: Self.installed), (try? manager.copyItem(atPath: here, toPath: Self.installed)) != nil else {
            return true         // this user cannot write there: the installer goes on from where it stands
        }
        Task {
            _ = try? await LocalShell.run("/usr/bin/xattr", ["-cr", Self.installed])
            _ = try? await LocalShell.run("/usr/bin/open", ["-n", Self.installed])
            NSApplication.shared.terminate(nil)
        }
        return false
    }

    /// A power cut in the sitting must not lose the owner's place: this agent opens the installer at login, until
    /// Finish takes it away.
    private func addLoginItem() {
        let plist: [String: Any] = ["Label": "com.founderizer.installer", "RunAtLoad": true,
                                    "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath]]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return }
        try? FileManager.default.createDirectory(at: Self.loginItem.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.loginItem, options: .atomic)
    }

    private func take(_ order: MacInstallOrder) {
        guard !rootStepRuns else { return }     // the app's Try again: this Mac is at it already, and says so at /state
        self.order = order
        addLoginItem()
        // The watch's own task: a second order cancels the first one's, so one root step starts, for the last order.
        watching { model in
            var reached = order.authKey != nil
            if !reached { reached = await InstallerModel.onTheNetwork() }
            guard !Task.isCancelled else { return }
            guard reached else {
                return model.stop("This Mac is not on your private network.")   // the app's answer is a key, in a new order
            }
            model.startRootStep()
        }
    }

    /// Everything that needs root, in one step behind macOS's own dialog. It goes on by itself once it has started,
    /// so a quit of this app does not stop it, and the app reads how it stands from its folder. **Only an order's run
    /// is a first sitting's**, whose last press restarts this Mac: a later opening (`laterOpening`) takes that word
    /// away, and the root step then takes away a restart that an earlier run left armed. A run that goes on after a
    /// power cut or a Try again keeps the word of the run before it.
    private func startRootStep(laterOpening: Bool = false) {
        guard order != nil || joinedBefore, let script = Bundle.main.path(forResource: "setup", ofType: "sh") else {
            return stop("This installer has no setup step. Download it again.")
        }
        failure = nil
        word = nil
        run = UUID().uuidString
        show(.setup)
        report(.running)
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: Self.work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Self.work.path)
            try? manager.removeItem(at: Self.work.appendingPathComponent("authkey"))
            if let order {
                try secret(order.line + "\n", "line")
                if let key = order.authKey { try secret(key + "\n", "authkey") }
                try secret("", Self.firstSitting)
            } else if laterOpening {
                try? manager.removeItem(at: Self.work.appendingPathComponent(Self.firstSitting))
            }
        } catch { return stop("This Mac could not save the order: \(error.localizedDescription)") }
        // In a moment, so that the page shows behind macOS's dialog: the dialog holds the main thread. The moment is the
        // watch's own task, so a second order or start in it cancels this one before its dialog, and no two root steps
        // start.
        let run = run
        watching { model in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            // Not nohup: as root behind this dialog it stops at once, with its one line of why in /dev/null.
            let command = "/bin/sh " + InstallerModel.quoted(script) + " " + InstallerModel.quoted(Self.work.path) + " "
                + run + " >/dev/null 2>&1 </dev/null &"
            guard InstallerModel.asAdministrator(command, prompt: Self.prompt) else {
                for name in ["line", "authkey"] { try? FileManager.default.removeItem(at: Self.work.appendingPathComponent(name)) }
                return model.stop("This Mac needs your password to go on.")
            }
            model.watchRootStep()
        }
    }

    private func secret(_ text: String, _ name: String) throws {
        let file = Self.work.appendingPathComponent(name)
        try Data(text.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func watchRootStep() {
        watching { model in
            var gone = 0
            while !Task.isCancelled {
                if let said = model.file("word") { model.word = said }
                if let status = model.file("exit").flatMap({ MacSittingRead.status($0, run: model.run) }) {
                    guard status == 0 else { return model.stop(MacSittingRead.stopped(model.file("log") ?? "")) }
                    model.word = ""         // every part has ended, also when the step's last word came after this read
                    return await model.joined()
                }
                // A step that a kill ended writes no end. Some seconds pass before a new one has written its number.
                gone = model.rootStepRuns ? 0 : gone + 1
                if gone >= 15 { return model.stop(MacSittingRead.stopped(model.file("log") ?? "")) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func file(_ name: String) -> String? {
        (try? String(contentsOf: Self.state.appendingPathComponent(name), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The Mac has joined: the owner's own app can stop waiting, and the pages that need a person begin.
    private func joined() async {
        await readFileVault()
        order = nil
        checks?.cancel()
        checks = Task { await reportChecks() }
        // The hub says what comes now: a first sitting, or a later opening whose root step brought an app. A hub from
        // before the choice has nothing to read, and has both.
        for _ in 0..<30 {       // a question of macOS can hold this Mac's first call for as long as nobody answers it
            let reading = await readNeeds()
            guard !Task.isCancelled else { return }
            switch reading {
            case .needs(let needs):
                self.needs = needs
                plan = needs.plan
                return needs.inSitting ? advance() : show(.checking)
            case .older: return advance()
            case .left, .unread: try? await Task.sleep(for: .seconds(2))
            }
        }
        stop(Self.noHub)
    }

    /// A FileVault that is not known takes the path of FileVault on: only a read that says Off lets this Mac restart.
    private func readFileVault() async {
        let said = try? await LocalShell.run("/usr/bin/fdesetup", ["status"], timeout: 20)
        fileVault = MacSittingRead.fileVault(said.flatMap { $0.ok ? $0.output : nil }).takesOnPath
    }

    /// The owner's app takes this Mac's own checks and goes on: the rest of the sitting needs it no more.
    private func reportChecks() async {
        let checked = try? await LocalShell.sh(InstallPlan.verifyCommand(.macWorker), timeout: 600)
        guard !Task.isCancelled else { return }             // a later join reports its own
        let checklist = checked.flatMap { VerifyChecklist.read(output: $0.output, readAt: Date().timeIntervalSince1970) }
        report(.done(verify: checklist?.checks))
    }

    /// **The one change of what this Mac says at `/state`**, and the listener's call for it: a wait or a stop lets the
    /// owner's app send a new order, the root step's start keeps that order, and the end is an update.
    private func report(_ new: Report) {
        reported = new
        switch new {
        case .waiting, .failed: listener?.takeAgain(new.state)
        case .running: listener?.workAgain(new.state)
        case .done: listener?.update(new.state)
        }
    }

    // MARK: One page at a time

    private func advance() {
        if case .later(var left) = sitting {
            guard !left.isEmpty else { return show(needs?.state == "stopped" ? .finish : .nothingMissing) }
            let next = left.removeFirst()
            sitting = .later(left: left)
            return show(next)
        }
        if let next = page.next(fileVault: fileVault, plan: plan) { show(next) }
    }

    private func show(_ next: MacSittingPage, cameBack: Bool = false) {
        page = next
        failure = nil
        setWorking(false)
        self.cameBack = cameBack
        watch?.cancel()
        // The sitting has left the Claude page for good: Claude Code's sign-in ends with it. Back keeps it, for Next.
        if next != .claude, !cameBack { endSignIn() }
        if next == .claude, !cameBack { claudePage.arrived() }
        // A screenshot that the later opening's reading has just asked for serves this arrival only.
        let shotAsked = next == .computerUse && screenAsked
        if next == .computerUse { screenAsked = false }
        // The owner was in Chrome or in Settings: the next step comes to him. macOS no longer lets an app take the
        // keyboard from another one, so the window comes over them.
        NSApplication.shared.activate()
        NSApplication.shared.windows.forEach { $0.orderFrontRegardless() }
        if next.isSmallWindow { keepInView() }
        try? MacSittingRecord(page: next, run: next == .setup ? run : nil, build: next == .setup ? Self.build : nil)
            .write(Self.record)
        guard !cameBack else { return }
        switch next {
        case .automaticLogin: watchAutomaticLogin()
        case .claude: watchClaude()
        case .appleEvents: watchAppleEvents()
        case .chatGPT: watchChatGPT()
        case .computerUse: watchComputerUse(shotAsked: shotAsked)
        case .checking: check()
        case .nothingMissing:
            addable = ServerAI.linuxChoices.filter { !adding.contains($0) && ($0 == .claude ? needs?.browser : needs?.chatgpt) != true }
        case .lockScreen, .finish, .link, .setup: break
        }
        // A Chrome that an agent may work in restarts only at his press, in a later opening.
        if !isLater || next != .claude || adding.contains(.claude) { open() }
    }

    /// From the first page of the sitting the window is small and stays above Chrome and System Settings, so the owner
    /// never closes them to reach it. It moves to the bottom left once, and from there he can drag it: macOS's own
    /// notices and Chrome's prompt for the extension stand at the top right, and would cover it or be covered.
    private func keepInView() {
        NSApplication.shared.windows.forEach { $0.level = .floating }
        guard !placed, let window = NSApplication.shared.windows.first(where: \.canBecomeMain),
              let area = (window.screen ?? NSScreen.main)?.visibleFrame else { return }
        placed = true
        // In a moment: the window's smaller limits reach it with the next drawing of the page.
        DispatchQueue.main.async {
            let size = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: Self.smallWidth, height: Self.smallHeight)).size
            window.setFrame(NSRect(x: area.minX + 16, y: area.minY + 16, width: size.width, height: size.height), display: true)
        }
    }

    /// The spinner, for what this Mac does now. The last press keeps its own state until it ends.
    private func setWorking(_ on: Bool) {
        guard busy != .finishing else { return }
        busy = on ? .working : .idle
    }

    /// **The one task that works for the page now.** A new one cancels the one before it, and every task of the sitting
    /// that changes the page runs here: an order, the root step's start, a page's readings.
    private func watching(_ work: @escaping @MainActor (InstallerModel) async -> Void) {
        watch?.cancel()
        watch = Task { [weak self] in
            guard let self else { return }
            await work(self)
        }
    }

    private func watchAutomaticLogin() {
        let user = user
        watching { model in
            while !Task.isCancelled {
                let said = try? await LocalShell.run("/usr/bin/defaults", ["read", "/Library/Preferences/com.apple.loginwindow",
                                                                           "autoLoginUser"], timeout: 20)
                guard !Task.isCancelled else { return }
                if MacSittingRead.automaticLogin(said?.output ?? "", user: user) { return model.advance() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    /// One sign-in in Chrome serves the extension and Claude Code, and each then asks its own Authorize. The extension
    /// comes first, because Chrome offers it once at its start. Then Claude Code's own sign-in opens in the same Chrome,
    /// and its callback stays on this Mac: no code crosses the hub. The extension's own page comes after it. The page
    /// goes on when this Mac's Chrome has opened a page that only this Mac can reach (`LocalProofPage`): a browser in
    /// the runtime's list may stand on another Mac of the same account.
    private func watchClaude() {
        watching { model in
            var absent = 0, unanswered = 0
            while !Task.isCancelled {
                guard FileManager.default.isExecutableFile(atPath: model.claude) else {
                    absent += 1
                    if absent >= Self.claudeWaits { return model.stop("Claude Code did not install. Look at this server in Founderizer.") }
                    try? await Task.sleep(for: .seconds(2))
                    continue
                }
                let desktop = await model.readDesktop()
                let signedIn = await model.claudeCodeSignedIn()
                guard !Task.isCancelled else { return }
                // After the one restart of Chrome that the page's arrival makes for a hidden extension too (openChrome),
                // so that its tab stays: also when that restart has not run yet, because its reading failed.
                let restarting = model.opening
                    || desktop?.hidden == true && model.arrivalRestarts && !model.claudePage.chromeStarted
                if desktop?.extensionReady == true, !restarting, !signedIn { model.signInClaudeCode() }
                if signedIn { model.claudePage.toExtension = true }
                if signedIn, desktop?.browser != true {
                    await model.bringExtensionSignIn()
                    unanswered += 1
                    if unanswered >= Self.browserWaits { return model.stop(MacDesktop.noAnswer(desktop)) }
                }
                if signedIn, desktop?.browser == true {
                    // A later opening pays for no model of its own: Chrome was closed, and it answers again.
                    if model.isLater, !model.adding.contains(.claude) { return model.advance() }
                    let passed = await model.browserTaskPassed()
                    guard !Task.isCancelled else { return }
                    if passed { return model.advance() }
                    model.claudePage.tries += 1
                    if model.claudePage.tries >= 3 { return model.stop(MacDesktop.noAnswer(desktop)) }
                }
                try? await Task.sleep(for: .seconds(signedIn ? 1 : 3))
            }
        }
    }

    private func claudeCodeSignedIn() async -> Bool {
        MacSittingRead.claudeSignedIn((try? await LocalShell.run(claude, ["auth", "status"], timeout: 30))?.output ?? "")
    }

    /// The extension's own Authorize comes forward, once.
    private func bringExtensionSignIn() async {
        guard !claudePage.reconnected else { return }
        claudePage.reconnected = true
        openInChrome([Self.reconnect, await extensionSignIn() ?? Self.extensionLogin])
    }

    // MARK: A later opening

    /// The installer opened on a Mac that has joined: free readings find what is missing for what this Mac needs, and it
    /// leads those pages alone. Nothing here pays for a model or restarts Chrome, and a reading that fails says so: it
    /// never reads as nothing missing.
    private func check() {
        setWorking(true)
        watching { model in
            let reading = await model.readNeeds()
            guard !Task.isCancelled else { return }
            switch reading {
            case .left, .older: model.show(.link)
            case .unread: model.stop(Self.noHub)
            case .needs(let needs):
                model.needs = needs
                model.plan = needs.plan
                if needs.inSitting { return await model.goOn(from: nil) }
                let wanted = [Self.chromeApp] + (needs.chatgpt == true || model.adding.contains(.chatGPT) ? [Self.chatGPTApp] : [])
                if wanted.contains(where: { !FileManager.default.fileExists(atPath: $0) }) {
                    return model.startRootStep(laterOpening: true)
                }
                let pages = await model.missingPages(needs)
                guard !Task.isCancelled else { return }
                model.sitting = .later(left: pages)
                model.advance()
            }
        }
    }

    private func missingPages(_ needs: MacNeeds) async -> [MacSittingPage] {
        var pages: [MacSittingPage] = []
        screenAsked = false                                 // only this reading's own screenshot counts
        if !fileVault {
            let said = try? await LocalShell.run("/usr/bin/defaults", ["read", "/Library/Preferences/com.apple.loginwindow",
                                                                       "autoLoginUser"], timeout: 20)
            if !MacSittingRead.automaticLogin(said?.output ?? "", user: user) { pages.append(.automaticLogin) }
        }
        if needs.locked == true { pages.append(.lockScreen) }           // macOS gives no other reading of this setting
        let vault = FileManager.default.fileExists(atPath: Self.vault.path)
        var desktop: MacDesktop?
        if needs.browser == true || vault { desktop = await readDesktop() }
        if needs.browser == true {
            let signedIn = await claudeCodeSignedIn()
            // A Chrome that answers Claude Code has the extension on, or one that macOS hides from this reading.
            if !signedIn || desktop?.browser != true { pages.append(.claude) }
        }
        if MacDesktop.appleEventsMissing(vault: vault, desktop) { pages.append(.appleEvents) }
        if needs.chatgpt == true || adding.contains(.chatGPT) {
            if !(await chatGPTSignedIn(Self.chatGPT)) {
                pages += [.chatGPT, .computerUse]
            } else if needs.screen_task != true, !(await ComputerUseProof.screenshot(codex: Self.chatGPT)) {
                screenAsked = true
                pages.append(.computerUse)
            }
        }
        return pages
    }

    /// Add ChatGPT or Add Claude, at this Mac: that AI's pages, and the hub reads the rest from this Mac's next report.
    func add(_ ai: ServerAI) {
        guard !secondClick else { return }
        setWorking(true)
        adding.insert(ai)
        watching { model in
            if ai == .claude {
                let said = try? await LocalShell.sh("python3 \"$HOME/fleet-server/server.py\" add-claude", timeout: 960)
                guard !Task.isCancelled else { return }
                guard said?.ok == true else {
                    model.adding.remove(ai)
                    return model.stop(said?.lines.last ?? "Claude Code did not install. Try again.")
                }
                model.claudePage.chromeStarted = false
                model.sitting = .later(left: [.claude])
                return model.advance()
            }
            guard FileManager.default.fileExists(atPath: Self.chatGPTApp) else { return model.startRootStep(laterOpening: true) }
            model.sitting = .later(left: [.chatGPT, .computerUse])
            model.advance()
        }
    }

    /// The page and its button take the owner to what the sign-in needs now, whatever became of Chrome's window. Chrome
    /// reads its extension file at its start alone, so a Chrome that has not read it starts once more, and its tabs
    /// come back with it. Chrome offers the extension once: a prompt that went never comes back, also after a restart,
    /// so an extension that is off gets Chrome's own page with its switch, which opens the same sign-in. One that the
    /// owner removed gets its page in the Web Store: Chrome does not take its file again. A reading that did not
    /// answer, or a page he has left, never closes his Chrome.
    private func openChrome() {
        guard chromeOpening == nil else { return }
        chromeOpening = Task {
            defer { chromeOpening = nil }
            let desktop = await readDesktop()
            guard page == .claude else { return }
            // Null: no profile has the extension yet, which also holds while Chrome fetches it after its start. One that
            // macOS hides (`hidden`) restarts Chrome only where the page's arrival opens it (a first sitting, Add
            // Claude), before Claude Code's sign-in: in a later opening that sign-in can run already, an agent works in
            // that Chrome, and the Mac's service opens it again at once, without the tabs that a restart brings back
            // (server.py keep_chrome).
            if let desktop, desktop.extension == nil, !claudePage.chromeStarted, desktop.hidden != true || arrivalRestarts {
                claudePage.chromeStarted = true
                return await restartChrome()
            }
            var tabs: [String] = []
            if let desktop, desktop.extension != true, desktop.hidden != true {
                tabs.append(desktop.extension == false ? Self.extensionPage : Self.extensionStore)
            } else {
                // Hidden: no reading says whether it is on, and a prompt that went leaves it off. Chrome's own page of
                // it shows that, with its switch.
                if desktop?.hidden == true { tabs.append(Self.extensionPage) }
                if claudePage.toExtension {
                    tabs.append(Self.extensionLogin)
                } else {
                    if desktop?.browser != true, let address = await extensionSignIn() { tabs.append(address) }
                    if signingIn, let address = try? String(contentsOf: Self.signInAddress, encoding: .utf8) { tabs.append(address) }
                }
            }
            _ = try? await LocalShell.run("/usr/bin/open", ["-a", Self.chromeApp] + tabs)
        }
    }

    /// The Claude page's arrival opens Chrome (a first sitting, Add Claude), and only there does an extension that macOS
    /// hides restart it (openChrome).
    private var arrivalRestarts: Bool { !isLater || adding.contains(.claude) }

    private func restartChrome() async {
        let chrome = InstallerModel.quoted(Self.chromeApp)
        _ = try? await LocalShell.sh("""
            if pkill -TERM -x 'Google Chrome'; then
                i=0
                while pgrep -x 'Google Chrome' >/dev/null && [ "$i" -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
                exec /usr/bin/open -a \(chrome) --args --restore-last-session
            fi
            exec /usr/bin/open -a \(chrome)
            """)
    }

    /// The extension's own sign-in holds a code that the extension made, so a new one would need a new start of its
    /// flow. Chrome's history names the one that it opened. The address carries no credential and stays on this Mac.
    private func extensionSignIn() async -> String? {
        let history = Self.home.appendingPathComponent("Library/Application Support/Google/Chrome/Default/History")
        let copy = Self.work.appendingPathComponent("history")
        defer { try? FileManager.default.removeItem(at: copy) }
        try? FileManager.default.removeItem(at: copy)
        guard (try? FileManager.default.copyItem(at: history, to: copy)) != nil else { return nil }
        let said = try? await LocalShell.run("/usr/bin/sqlite3", ["-readonly", copy.path, Self.extensionSignInQuery], timeout: 20)
        guard said?.ok == true, let address = said?.output.trimmingCharacters(in: .whitespacesAndNewlines),
              address.hasPrefix("https://claude.ai/oauth/authorize?") else { return nil }
        return address
    }

    /// This Mac's own reading (`server.py desktop`), which the fleet's status report sends too.
    private func readDesktop() async -> MacDesktop? {
        let said = try? await LocalShell.sh("python3 \"$HOME/fleet-server/server.py\" desktop", timeout: 60)
        return (said?.output).flatMap(MacDesktop.read)
    }

    /// The runtime in the same Chrome: a new Mac's default browser is Safari, where nothing is signed in.
    private func inChrome() -> String {
        let opener = Self.work.appendingPathComponent("chrome-open")
        try? FileManager.default.createDirectory(at: Self.work, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let keep = InstallerModel.quoted(Self.signInAddress.path)
        try? Data("#!/bin/sh\nprintf '%s' \"$1\" > \(keep)\nexec /usr/bin/open -a \(InstallerModel.quoted(Self.chromeApp)) \"$1\"\n".utf8)
            .write(to: opener, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: opener.path)
        return "BROWSER=" + InstallerModel.quoted(opener.path) + " " + InstallerModel.quoted(claude)
    }

    private func signInClaudeCode() {
        guard !signingIn else { return }
        try? FileManager.default.removeItem(at: Self.signInAddress)
        let command = inChrome(), hold = InstallerModel.quoted(Self.work.appendingPathComponent("hold").path)
        let id = UUID()
        signIn = (id, Task {
            // Its standing input stays open, in a pipe that this shell holds: it also waits there for a code that
            // nobody types, and it ends when the runtime ends. No clock ends it: each new sign-in would be one more
            // tab, and this one stays good for as long as the owner is away. The sitting's end of the page ends it
            // (`endSignIn`).
            _ = await InstallerModel.owned("rm -f \(hold); mkfifo \(hold); exec 3<>\(hold); rm -f \(hold); "
                                           + "exec env " + command + " auth login <&3")
            guard !Task.isCancelled else { return }         // `endSignIn` took it away already
            // After the reading: the loop must not start a second sign-in on what it read just before this one ended.
            let signedIn = await claudeCodeSignedIn()
            guard signIn?.id == id else { return }
            signIn = nil
            // He has just pressed Authorize, so the next one comes to him now and not at the next reading.
            guard signedIn, page == .claude, !cameBack else { return }
            claudePage.toExtension = true
            await bringExtensionSignIn()
        })
    }

    /// Ends Claude Code's sign-in, and its process with it.
    private func endSignIn() {
        signIn?.task.cancel()
        signIn = nil
    }

    private func openInChrome(_ addresses: [String]) {
        Task { _ = try? await LocalShell.run("/usr/bin/open", ["-a", Self.chromeApp] + addresses) }
    }

    /// The page's script answers, or the task proved nothing, whatever its words say. Its answer is all the proof, so
    /// the next page comes with it, and the task ends by itself behind it.
    private func browserTaskPassed() async -> Bool {
        let page = LocalProofPage()
        guard let address = try? page.start() else { return false }
        defer { page.stop() }
        setWorking(true)
        // A cancel is a new page or a new watch, which has set its own spinner: this one leaves it as it is.
        defer { if !Task.isCancelled { setWorking(false) } }
        let task = "exec env " + inChrome() + " -p --chrome --model haiku --permission-mode dontAsk "
            + "--allowedTools 'mcp__claude-in-chrome__*'"
        let proof = Data(Self.proof(address).utf8)
        var ended = false
        // After a pass the task ends by itself, in its 180 seconds. A cancel of the watch ends it at once.
        let runs = Task {
            _ = await InstallerModel.owned(task, stdin: proof, timeout: 180)
            ended = true
        }
        await withTaskCancellationHandler {
            while !ended, !page.seen, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        } onCancel: {
            runs.cancel()
        }
        return page.seen
    }

    /// Chrome takes this menu item only from this Mac's own keyboard, mouse or trackpad, so nothing here can press it,
    /// and it keeps the item for each profile. The page reads it where the vault's sign-ins need it, with the vault's own
    /// check of each Chrome window (`MacVaultChrome`), whose profiles the page's line asks for: the first check asks
    /// macOS its one question with a person here, and the checks after it are quiet (`MacAppleEventsWatch`).
    private func watchAppleEvents() {
        watching { model in
            var watch = MacAppleEventsWatch()
            while !Task.isCancelled {
                let said = try? await LocalShell.sh("python3 \"$HOME/fleet-server/server.py\" chrome-script"
                                                    + (watch.loud ? "" : " --quiet"), timeout: 300)
                guard !Task.isCancelled else { return }
                switch watch.take(MacVaultChrome.read(said?.output ?? "")) {
                case .next: return model.advance()
                case .stop(let words): return model.stop(words)
                case .wait: try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    /// The page goes on when the app is signed in, and a Codex agent's own copy, which its install job brings, reads
    /// the same sign-in: a fault there would show only when the monitor is gone.
    private func watchChatGPT() {
        watching { model in
            var absent = 0
            while !Task.isCancelled {
                let signedIn = await model.chatGPTSignedIn(Self.chatGPT)
                guard !Task.isCancelled else { return }
                if signedIn {
                    guard model.needs?.own_copy == true else { return model.advance() }
                    if await model.chatGPTSignedIn(model.agentCodex) { return model.advance() }
                    guard !Task.isCancelled else { return }
                    model.setWorking(true)
                    absent += 1
                    if absent >= Self.codexWaits { return model.stop("Codex did not install. Look at this server in Founderizer.") }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    /// **Known and left** (19 November 2026): `login status` reads the sign-in that this Mac keeps, so one that the
    /// provider ended reads as signed in here, and the installer shows no fault for it. Its repair needs no hands at
    /// this Mac: the page of this Mac in the owner's app has the sign-in of Codex (`ScreenSignIn` in FleetCore).
    private func chatGPTSignedIn(_ codex: String) async -> Bool {
        MacSittingRead.chatGPTSignedIn((try? await LocalShell.run(codex, ["login", "status"], timeout: 20))?.output ?? "")
    }

    /// One real screenshot opens OpenAI's own window, which leads both permissions: macOS lists its helper on Screen
    /// Recording only through that window. The window lives as long as its helper, and only the helper of the ChatGPT
    /// app outlives this call, so the call waits for that one. ChatGPT starts it at its sign-in, and a call in its first
    /// seconds opened no window (4 November 2026), so a call that ends with no window comes again. No call comes while
    /// the window stands: it would take the keyboard from a password that the owner types there. The spinner stands
    /// until the window does, and the line and Next come with it.
    private func watchComputerUse(shotAsked: Bool) {
        guard !shotAsked else { return }
        setWorking(true)
        watching { model in
            await model.waitForChatGPTHelper()
            for _ in 0..<Self.windowCalls {
                guard !Task.isCancelled else { return }
                let passed = await model.screenshotTillTheWindow()
                guard !Task.isCancelled else { return }
                if passed { return model.advance() }
                if !model.working { return }        // the window came: its steps are the owner's, and so is Next
            }
            model.setWorking(false)
        }
    }

    /// One call of the proof. The spinner goes as soon as OpenAI's window is on the screen, and the call goes on.
    private func screenshotTillTheWindow() async -> Bool {
        let codex = Self.chatGPT
        return await withTaskGroup(of: Bool?.self) { group in
            group.addTask { await ComputerUseProof.screenshot(codex: codex) }
            group.addTask {                     // nil: OpenAI's window is on the screen
                while !Task.isCancelled, !ComputerUseProof.windowShows() { try? await Task.sleep(for: .seconds(1)) }
                return nil
            }
            for await answer in group {
                guard let answer else {
                    if !Task.isCancelled { setWorking(false) }  // a page that came meanwhile keeps its own spinner
                    continue
                }
                group.cancelAll()
                return answer
            }
            return false
        }
    }

    private func waitForChatGPTHelper() async {
        var looks = 0
        while looks < 30, !Task.isCancelled {
            let said = try? await LocalShell.sh("pgrep -P \"$(pgrep -x ChatGPT | head -n 1)\" -f SkyComputerUseService", timeout: 10)
            if said?.ok == true { return }
            looks += 1
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// Next's proof. One that fails while OpenAI's window still stands leaves the page as it was, with no orange line:
    /// the owner is at that window's steps (his words of 4 November 2026: "it showed this while I was doing the
    /// accessibility steps").
    private func proveComputerUse() {
        setWorking(true)
        watching { model in
            await model.waitForChatGPTHelper()
            let passed = await ComputerUseProof.screenshot(codex: Self.chatGPT)
            guard !Task.isCancelled else { return }
            if passed { return model.advance() }
            if ComputerUseProof.windowShows() { model.setWorking(false) } else { model.stop(Self.noScreen) }
        }
    }

    // MARK: What the owner presses

    /// Each page opens what it is about when it appears, and its button opens it again.
    private func open() {
        if let address = page.settings { NSWorkspace.shared.open(address); return }
        switch page {
        case .claude: openChrome()
        case .appleEvents: Task { _ = try? await LocalShell.run("/usr/bin/open", ["-a", Self.chromeApp]) }
        case .chatGPT: Task { _ = try? await LocalShell.run("/usr/bin/open", ["-a", Self.chatGPTApp]) }
        case .computerUse: Task { _ = try? await LocalShell.run("/usr/bin/open", ["-g", "-a", Self.chatGPTApp]) }
        default: break
        }
    }

    /// The page's one button.
    func act() {
        switch page {
        case .finish: finish()
        case .nothingMissing: done()
        default: open()
        }
    }

    /// The end of a later opening: nothing stays of it.
    private func done() {
        endWork()
        try? FileManager.default.removeItem(at: Self.record)
        NSApplication.shared.terminate(nil)
    }

    /// The page before. It undoes nothing that the owner did in macOS or Chrome.
    func back() {
        guard canGoBack, !secondClick, let before = page.previous(fileVault: fileVault, plan: plan) else { return }
        show(before, cameBack: true)
    }

    /// The second click of a double click is not a press on the page that the first one brought.
    private var secondClick: Bool {
        guard let event = NSApplication.shared.currentEvent, event.type == .leftMouseUp else { return false }
        return event.clickCount > 1
    }

    /// macOS hides what the owner set on this page, so his word goes on. Computer Use can show that it works.
    func next() {
        guard !secondClick else { return }
        if page == .computerUse, !cameBack { proveComputerUse() } else { advance() }
    }

    func tryAgain() {
        failure = nil
        claudePage.again()
        if page == .setup, order != nil || joinedBefore {
            startRootStep()
        } else if page == .setup {
            show(.link)         // no order is left after a restart of this app: the owner's app sends a new one
            report(.waiting)
        } else {
            show(page)
        }
    }

    /// The last press: the hub goes on with this Mac's proof, and this Mac restarts once. A Mac with FileVault on does
    /// not, because a person would have to unlock it, and nor does one whose FileVault is not known. The rest happens
    /// with nobody here.
    private func finish() {
        guard !finishing else { return }
        busy = .finishing
        Task {
            // A stop has made it idle already; after a hub that took it, the spinner stands until the app quits.
            defer { if busy == .finishing { busy = .working } }
            // A later opening never restarts a Mac that works, and the hub waits for no restart that nothing armed.
            let restart = !fileVault && !isLater && FileManager.default.fileExists(atPath: Self.restartDaemon)
            let said = try? await LocalShell.sh("python3 \"$HOME/fleet-server/server.py\" finish" + (restart ? "" : " --no-restart"),
                                                timeout: 60)
            guard said?.ok == true else { return stop(said?.lines.last ?? "Your hub did not answer. Try again.") }
            try? FileManager.default.removeItem(at: Self.loginItem)
            try? FileManager.default.removeItem(at: Self.record)
            try? FileManager.default.removeItem(at: Self.work)
            if restart { FileManager.default.createFile(atPath: Self.restartMark, contents: nil) }
            endWork()
            NSApplication.shared.terminate(nil)
        }
    }

    /// What stopped this page. Before the join the owner's app may send a new order: its Try again makes a new join
    /// code, so the order that this Mac holds may be dead.
    private func stop(_ says: String) {
        failure = says
        busy = .idle
        if case .done = reported { return }
        report(.failed(says))
    }

    /// Before the app quits: no watch, no sign-in and no read of checks outlives it.
    private func endWork() {
        watch?.cancel()
        watch = nil
        endSignIn()
        checks?.cancel()
    }

    // MARK: What this Mac is

    /// One shell word, for a command inside another one.
    nonisolated private static func quoted(_ value: String) -> String { "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// **One shell program that a task owns**: a cancel of the task that waits for it ends it (SIGTERM, then SIGKILL 5
    /// seconds later), and so does `timeout`, in seconds, when there is one. `LocalShell` keeps its program to its
    /// timeout alone, and these two programs (a sign-in that waits for the owner, and a browser task) must end with
    /// their page. Its output goes nowhere: neither one is read. The status, or nil for a program that did not start.
    nonisolated private static func owned(_ program: String, stdin: Data? = nil, timeout: Double? = nil) async -> Int32? {
        let child = OwnedChild(program)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Int32?, Never>) in
                guard child.start(stdin: stdin, ended: { done.resume(returning: $0) }) else {
                    return done.resume(returning: nil)
                }
                if let timeout { DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { child.end() } }
            }
        } onCancel: {
            child.end()
        }
    }

    /// The process of `owned`, with its four states: waiting, running, stopping, ended. An end that comes before the
    /// start keeps it from starting, SIGTERM goes once, and SIGKILL only while the same child is still stopping and
    /// running, so no signal reaches another process that took its number.
    private final class OwnedChild: @unchecked Sendable {
        private enum Phase { case waiting, running, stopping, ended }
        private let lock = NSLock()
        private var phase = Phase.waiting
        private let child = Process()

        init(_ program: String) {
            child.executableURL = URL(fileURLWithPath: "/bin/sh")
            child.arguments = ["-c", "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; export PATH; " + program]
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            var environment = ProcessInfo.processInfo.environment
            environment["SSH_ASKPASS"] = "/usr/bin/false"
            environment["DISPLAY"] = nil
            child.environment = environment
        }

        /// False when an end came first or the process cannot start: `ended` is then never called.
        func start(stdin: Data?, ended: @escaping @Sendable (Int32) -> Void) -> Bool {
            let input = Pipe()
            child.standardInput = stdin == nil ? FileHandle.nullDevice : input
            child.terminationHandler = { [weak self] process in
                self?.lock.withLock { self?.phase = .ended }
                ended(process.terminationStatus)
            }
            let started: Bool = lock.withLock {
                guard phase == .waiting, (try? child.run()) != nil else {
                    phase = .ended
                    return false
                }
                phase = .running
                return true
            }
            guard started else { return false }
            if let stdin {
                // As `LocalShell`: a program that does not read its input gives EPIPE here, and no SIGPIPE.
                _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? input.fileHandleForWriting.write(contentsOf: stdin)
            }
            try? input.fileHandleForWriting.close()
            return true
        }

        func end() {
            let pid: pid_t? = lock.withLock {
                switch phase {
                case .waiting:
                    phase = .ended
                    return nil
                case .running:
                    phase = .stopping
                    child.terminate()
                    return child.processIdentifier
                case .stopping, .ended:
                    return nil
                }
            }
            guard let pid else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { [self] in
                lock.withLock { if phase == .stopping, child.isRunning { _ = kill(pid, SIGKILL) } }
            }
        }
    }

    /// Runs one command as root behind macOS's own password dialog. The password goes to macOS alone. This blocks the
    /// main thread while the dialog stands, and the command leaves itself in the background, so it ends at once.
    private static func asAdministrator(_ command: String, prompt: String) -> Bool {
        func text(_ value: String) -> String {
            "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var error: NSDictionary?
        NSAppleScript(source: "do shell script \(text(command)) with prompt \(text(prompt)) with administrator privileges")?
            .executeAndReturnError(&error)
        return error == nil
    }

    /// The Tailscale command line of this Mac, wherever it came from.
    nonisolated static func tailscale() -> String? {
        ["/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale",
         "/Applications/Tailscale.app/Contents/MacOS/Tailscale"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    nonisolated static func onTheNetwork() async -> Bool {
        guard let cli = tailscale() else { return false }
        return (try? await LocalShell.run(cli, ["status"], timeout: 30))?.ok == true
    }

    /// This Mac's own model, for the one warning that matters: never a laptop.
    nonisolated static func modelName() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0, size < 256 else { return "This Mac" }
        var bytes = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &bytes, &size, nil, 0)
        return String(cString: bytes)
    }

    /// The addresses of this Mac on its own networks, which the owner reads off this screen and types once.
    nonisolated static func ownAddresses() -> [String] {
        var found: [String] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return found }
        defer { freeifaddrs(first) }
        var each = first
        while let one = each {
            let flags = Int32(one.pointee.ifa_flags)
            let name = String(cString: one.pointee.ifa_name)
            if let address = one.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
               flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    let text = String(cString: host)
                    if !text.isEmpty, !found.contains(text), !name.hasPrefix("utun") || text.hasPrefix("100.") {
                        found.append(text)
                    }
                }
            }
            each = one.pointee.ifa_next
        }
        return found
    }
}
