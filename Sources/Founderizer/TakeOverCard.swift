import AppKit
import FleetCore
import SwiftUI

/// **The take-over card** (the owner's "Yes, build it" of 21 November 2026 to the pictures of
/// `superbot-ideas/09-take-over-modal-design.md`; his words: "a card that requires taking over should be MUCH easier
/// and I should be able to take over from that card directly! in a modal where I do that"): Take over on a request
/// opens the asking agent's screen in a card over the window, with ✓ Done, and no other window. The screen comes
/// straight from this Mac through the SSH tunnel that Take over opened before (`ScreenSharingSession.openTunnel`),
/// never through the hub.
struct TakeOverItem: Identifiable {
    /// The request's number.
    let id: Int
    /// The hub and fleet of the request: a card of another hub or fleet is no card of this one (`closeAnsweredTakeOvers`).
    let hub: URL
    let database: String?
    let agent: String
    let title: String
    let way: ScreenSharingConnection
    /// The request's own window, which steps aside while the card stands; nil for a press on Needs you or in a chat.
    let window: NeedWindowLink?
    /// The task's or job's card that stood over the window at the press, and the page under it: that card comes back
    /// when this card closes, on that page only.
    let detailUnder: DetailCard?
    let page: Destination
}

/// The newest whole screen of the session, waiting for the main thread: a screen that changes 60 times a second never
/// queues 60 pictures, and no screen is copied while one waits (`RFBSession.run`'s `wanted`).
final class TakeOverFrameSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var frame: RFBFrame?

    /// Whether the session may give a screen: none waits now.
    var wanted: Bool { lock.withLock { frame == nil } }

    /// Keeps the frame; true when the main thread has no call on its way to take one.
    func put(_ frame: RFBFrame) -> Bool {
        lock.withLock {
            let first = self.frame == nil
            self.frame = frame
            return first
        }
    }

    func take() -> RFBFrame? {
        lock.withLock {
            defer { frame = nil }
            return frame
        }
    }
}

/// **What the card does**: the tunnel, the sign-in, the pictures, his input and his answer. The store holds it for
/// as long as the card stands (`FleetStore.takeOverScreen`), and stops it at the card's close, however it closes.
///
/// **Two closed machines, one for the screen and one for his Done** (`Stage`, `Answer`), each with its own line, and
/// the card shows the newer of the two (`problem`): the screen's work and his answer no longer write over each other's
/// words, the card's close is one stage that nothing leaves (it was a flag beside the phase that the screen's failure
/// also set), and each task that runs is held by the stage that it belongs to, so the stage that ends it ends its task.
@MainActor @Observable final class TakeOverScreen {
    enum Phase: Equatable { case connecting, password, live, stopped }

    /// **Where the screen stands**:
    /// - `idle` → `opening` (`start`): the tunnel opens.
    /// - `opening` → `connecting` (a password that this Mac keeps, or the Linux screen's one-time one), `password` (a
    ///   Mac's screen with none kept), or `failed`.
    /// - `password` → `connecting` (`signIn`).
    /// - `connecting` → `live`, `password` (a Mac's screen refused his password), or `failed`.
    /// - `live` → `failed` (the connection ended).
    /// - every stage → `closed` (`stop`): its task is cancelled and the session stops; nothing leaves `closed`.
    private enum Stage {
        case idle
        case opening(work: Task<Void, Never>)
        case password(port: Int, problem: String?)
        case connecting(port: Int, work: Task<Void, Never>)
        case live(work: Task<Void, Never>)
        case failed(String?)
        case closed

        var work: Task<Void, Never>? {
            switch self {
            case .opening(let work), .connecting(_, let work), .live(let work): work
            case .idle, .password, .failed, .closed: nil
            }
        }
    }

    /// **His ✓ Done**: none, on its way (`waits`: the hub cannot take it yet, which the card says at once), or refused
    /// with the words of the card's line. A Done that went closes the card.
    private enum Answer {
        case none
        case sending(Task<Void, Never>, waits: Bool)
        case refused(String)
    }

    let item: TakeOverItem
    /// Written only by `move(to:)`, so that each line of the screen takes the place of his answer's older line.
    private var stage: Stage = .idle
    private var answer: Answer = .none
    private(set) var image: CGImage?
    @ObservationIgnored let input = RemoteInput()
    @ObservationIgnored private weak var store: FleetStore?
    /// The connection while one is open (from its transport to the card's close or its failure): the one resource that
    /// a stage does not hold, because it is made inside `connecting`'s own task.
    @ObservationIgnored private var session: RFBSession?
    @ObservationIgnored private let slot = TakeOverFrameSlot()

    init(item: TakeOverItem, store: FleetStore) {
        self.item = item
        self.store = store
    }

    var phase: Phase {
        switch stage {
        case .idle, .opening, .connecting: .connecting
        case .password: .password
        case .live: .live
        case .failed, .closed: .stopped
        }
    }

    /// The card's one orange line, or nil while all is well: **the newer of his answer's line and the screen's**. His
    /// answer's line stands while it is there, and a line that the screen says after it takes its place (`move(to:)`).
    var problem: String? {
        switch answer {
        case .sending(_, waits: true): return String(l10n: "The answer waits until the hub can take it.")
        case .refused(let words): return words
        case .none, .sending: break
        }
        return Self.line(of: stage)
    }

    /// The screen's own line in this stage, if it has one.
    private static func line(of stage: Stage) -> String? {
        switch stage {
        case .password(_, let problem), .failed(let problem): problem
        default: nil
        }
    }

    /// **The one write of the stage: the screen's newer line takes the place of his answer's older line** (the two
    /// reviews of the card's machines, 4 December 2026): a refused Done stood until his next press, so the card kept
    /// that line over a connection that had ended ("The connection to the agent's screen ended.") and over the password
    /// form that came back for a wrong password, with no reason. A refused Done goes; a Done that waits for the hub
    /// still waits, with no line, and the card still closes when the hub takes it. A Done that he presses after the
    /// screen's line is newer again, and its line stands over that line. A stage with no line leaves his answer as it
    /// is.
    private func move(to next: Stage) {
        stage = next
        guard Self.line(of: next) != nil else { return }
        switch answer {
        case .refused: answer = .none
        case .sending(let task, waits: true): answer = .sending(task, waits: false)
        case .none, .sending: break
        }
    }

    /// His Done is on its way.
    var answering: Bool {
        if case .sending = answer { true } else { false }
    }

    /// The card closed (`stop`).
    private var closed: Bool {
        if case .closed = stage { true } else { false }
    }

    /// A Mac's own screen signs in with that Mac's account; a Linux agent's screen with the one-time password that
    /// its server made for this card.
    private var isMac: Bool { item.way.agent == nil }

    func start() {
        guard case .idle = stage else { return }
        move(to: .opening(work: Task { [weak self] in await self?.open() }))
    }

    private func open() async {
        guard let store else { return }
        let result = await store.openTakeOverScreen(item)
        guard !Task.isCancelled, case .opening(let work) = stage else { return }
        switch result {
        case .failure(let words):
            move(to: .failed(words.text.isEmpty ? nil : words.text))
        case .success(let opened):
            let secret: Secret
            if isMac {
                guard let password = TakeOverPasswords.read(item.way) else {
                    move(to: .password(port: opened.port, problem: nil))
                    return
                }
                secret = Secret(.account(user: item.way.user, password: password), keep: nil)
            } else if let password = opened.password {
                secret = Secret(.password(password), keep: nil)
            } else {
                move(to: .failed(String(l10n: "The agent's screen cannot be reached.")))
                return
            }
            // the same task goes on to the connection: `connecting` holds it now
            move(to: .connecting(port: opened.port, work: work))
            await connectAndRun(secret, port: opened.port)
        }
    }

    /// His Mac password, from the card's one field: kept only once it opened the screen.
    func signIn(password: String) {
        guard case .password(let port, _) = stage, !password.isEmpty else { return }
        let secret = Secret(.account(user: item.way.user, password: password), keep: password)
        move(to: .connecting(port: port, work: Task { [weak self] in await self?.connectAndRun(secret, port: port) }))
    }

    /// The sign-in's secret, for as long as the sign-in needs it: emptied after it, so that the password does not
    /// live on through the whole session.
    private final class Secret {
        var credentials: RFBCredentials?
        var keep: String?
        init(_ credentials: RFBCredentials, keep: String?) { self.credentials = credentials; self.keep = keep }
    }

    /// The stage is still the connection that this task makes: no Esc, no close and no other sign-in came meanwhile.
    private var stillConnecting: Bool {
        guard !Task.isCancelled, case .connecting = stage else { return false }
        return true
    }

    private func connectAndRun(_ secret: Secret, port: Int) async {
        guard let session = await connect(secret, port: port) else { return }
        await run(session)
    }

    /// The connection and the sign-in; nil with the stage that says why. The far end of the tunnel can still be
    /// starting (a Linux agent's screen that the hub opened for this card): a connection that ends before any sign-in
    /// is tried again, a few times; a screen that waits for its one sign-in keeps waiting through them
    /// (`05-probe-2-results.md`, section 9).
    private func connect(_ secret: Secret, port: Int) async -> RFBSession? {
        defer { secret.credentials = nil; secret.keep = nil }
        guard let credentials = secret.credentials else { return nil }
        var tries = 0
        while true {
            tries += 1
            do {
                let session = RFBSession(transport: try await RFBLocalConnection.open(port: port))
                self.session = session
                guard stillConnecting else { await stopSession(); return nil }    // Esc while it opened
                _ = try await session.start(credentials: credentials)
                guard stillConnecting else { await stopSession(); return nil }
                if let keep = secret.keep { TakeOverPasswords.save(keep, for: item.way) }
                return session
            } catch RFBError.signInRefused {
                await stopSession()
                guard stillConnecting else { return nil }
                if isMac {
                    TakeOverPasswords.forget(item.way)
                    move(to: .password(port: port,
                                       problem: String(l10n: "That password does not open this Mac's screen.")))
                } else {
                    move(to: .failed(String(l10n: "The agent's screen refused the sign-in.")))
                }
                return nil
            } catch {
                await stopSession()
                guard stillConnecting else { return nil }
                if tries < 5, (error as? RFBError) == .closed {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return nil }
                    continue
                }
                move(to: .failed(String(l10n: "The agent's screen cannot be reached.")))
                return nil
            }
        }
    }

    private func run(_ session: RFBSession) async {
        guard case .connecting(_, let work) = stage else { await stopSession(); return }
        input.attach(session)
        move(to: .live(work: work))
        let slot = slot
        do {
            try await session.run(frames: { [weak self] frame in
                guard slot.put(frame) else { return }
                Task { @MainActor in self?.showNewest() }
            }, wanted: { slot.wanted })
        } catch {}
        input.detach()
        guard !Task.isCancelled, case .live = stage else { return }
        await stopSession()
        guard case .live = stage else { return }
        move(to: .failed(String(l10n: "The connection to the agent's screen ended.")))
    }

    private func stopSession() async {
        let session = session
        self.session = nil
        await session?.stop()
    }

    private func showNewest() {
        guard case .live = stage, let frame = slot.take() else { return }
        image = Self.picture(frame)
        if let session { Task { await session.catchUp() } }
    }

    static func picture(_ frame: RFBFrame) -> CGImage? {
        guard frame.width > 0, frame.height > 0, frame.pixels.count == frame.width * frame.height * 4,
              let provider = CGDataProvider(data: frame.pixels as CFData),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        return CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: frame.width * 4, space: space, bitmapInfo: info, provider: provider, decode: nil,
                       shouldInterpolate: true, intent: .defaultIntent)
    }

    /// ✓ Done: the request's quick reply "Done", by the path of every answer (`FleetStore.answerTakeOver`). The card
    /// closes when the hub has it; it says at once when the answer must wait for the hub, and stays with its words
    /// when the answer does not go. A press clears only the line of his last Done, never the screen's.
    func done() {
        guard !answering, !closed, let store else { return }
        let id = item.id
        let task = Task { [weak self] in
            let refusal = await store.answerTakeOver(id) { self?.answerWaits() }
            guard !Task.isCancelled, let self, !self.closed else { return }
            if let refusal {
                self.answer = .refused(refusal)
            } else {
                self.answer = .none
                store.closeTakeOverCard(id)
            }
        }
        answer = .sending(task, waits: false)
    }

    /// The answer waits until the hub can take it: the card says so at once.
    private func answerWaits() {
        if case .sending(let task, _) = answer { answer = .sending(task, waits: true) }
    }

    /// The card's end, however it closes (`FleetStore.takeOverCardClosed`): the work and the answer that waits stop,
    /// and the connection ends; the store closes the tunnel.
    func stop() {
        stage.work?.cancel()
        move(to: .closed)
        if case .sending(let task, _) = answer { task.cancel() }
        answer = .none
        input.detach()
        let session = session
        self.session = nil
        Task { await session?.stop() }
    }
}

struct TakeOverCard: View {
    let store: FleetStore
    let screen: TakeOverScreen
    @State private var password = ""

    private var item: TakeOverItem { screen.item }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            ZStack {
                Color.black
                if screen.phase == .password {
                    passwordForm
                } else {
                    RemoteScreenView(image: screen.image, input: screen.input)
                    if screen.image == nil, screen.phase == .connecting {
                        ProgressView().controlSize(.regular).accessibilityLabel(Text("Connecting…"))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(FleetStyle.hairline(0.16), lineWidth: 1))
            if let problem = screen.problem {
                Text(verbatim: problem).font(FormMetrics.detail).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .onAppear { screen.start() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            AgentGlyph(name: item.agent, presence: .online, size: GlyphSize.inline, dot: false)
            Text(verbatim: item.agent.agentLabel).foregroundStyle(FleetStyle.muted).lineLimit(1).fixedSize()
            Text(verbatim: item.title).font(FormMetrics.title).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 8)
            Button { screen.done() } label: { Label("Done", systemImage: "checkmark") }
                .buttonStyle(FleetPrimaryButtonStyle())
                .disabled(screen.answering)
                .accessibilityIdentifier("takeover-done-\(item.id)")
        }
        .font(FormMetrics.text)
    }

    /// A Mac's screen, the first time: that Mac's account password, once (the design's section 3.3).
    private var passwordForm: some View {
        VStack(spacing: 12) {
            Image(systemName: "desktopcomputer").font(IconMetrics.symbol(22)).foregroundStyle(FleetStyle.muted)
            Text(verbatim: machineLine).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
            SetupSecureField(placeholder: String(l10n: "Password"), text: $password) { submit() }
                .frame(width: 240)
            Button("Continue") { submit() }
                .buttonStyle(FleetPrimaryButtonStyle())
                .disabled(password.isEmpty)
        }
        .padding(20)
    }

    private var machineLine: String {
        let machine = store.runMachines?.first(where: { $0.agent == item.agent })?.machine
        return [machine, item.way.user].compactMap { $0 }.joined(separator: " · ")
    }

    private func submit() {
        let typed = password
        password = ""
        screen.signIn(password: typed)
    }
}
