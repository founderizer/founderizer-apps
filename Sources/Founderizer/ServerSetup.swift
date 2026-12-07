import AppKit
import FleetCore
import FleetSetupIPC
import Observation
import SwiftUI

@MainActor @Observable
final class ServerSetupSession {
    /// **What the local setup helper said of itself**, at its last answer (`check`).
    enum Availability: Equatable {
        case unchecked, unavailable, available
    }

    /// **Where one run of the helper stands, as one value**: no run, a start that waits for the helper's answer, a run
    /// that this session reads, and an answer to the run's prompt that waits for the helper. A start and an answer are
    /// the two waits (`busy`), and a run with an answer that waits still runs (`running`): no other mix of the two
    /// exists.
    enum Phase: Equatable {
        case idle, starting, running, answering

        var runs: Bool { self == .running || self == .answering }
        var waits: Bool { self == .starting || self == .answering }

        /// The helper's own word in a read of its events: a run that it says has ended ends here too, also while an
        /// answer waits. A session with no run never takes one up again by itself.
        mutating func helper(running: Bool) {
            if !running, runs { self = .idle }
        }

        /// The helper took or refused an answer: the run goes on, unless it ended meanwhile.
        mutating func answerEnded() {
            if self == .answering { self = .running }
        }
    }

    var configuration = ServerConfiguration()
    private(set) var timeline = SetupTimeline()
    private(set) var phase = Phase.idle
    private(set) var availability = Availability.unchecked
    var running: Bool { phase.runs }
    var busy: Bool { phase.waits }
    var available: Bool { availability == .available }
    private(set) var error: String?
    /// The bundled executor, from `onboard.py version`: whether it prepares a runtime (`ProviderView`).
    private(set) var executor: SetupExecutor?
    var hubReady = false
    private var connection: NSXPCConnection?
    /// The read of the run's events (`follow`), and its number: a read that a newer one replaced, or that `cancel`
    /// ended, changes nothing when it ends.
    private var poll: Task<Void, Never>?
    private var polls = 0

    private func service(onError: @escaping @Sendable (Error) -> Void) -> FleetSetupServiceProtocol? {
        if connection == nil {
            let connection = NSXPCConnection(serviceName: SetupServiceID.name)
            connection.remoteObjectInterface = NSXPCInterface(with: FleetSetupServiceProtocol.self)
            // A connection that ended takes no message again: the next call makes a new one.
            let ended = ObjectIdentifier(connection)
            connection.invalidationHandler = { @Sendable [weak self] in Task { @MainActor in self?.dropConnection(ended) } }
            connection.resume()
            self.connection = connection
        }
        return connection?.remoteObjectProxyWithErrorHandler(onError) as? FleetSetupServiceProtocol
    }

    private func dropConnection(_ ended: ObjectIdentifier) {
        if let connection, ObjectIdentifier(connection) == ended { self.connection = nil }
    }

    func check() async {
        let status: (Bool, String) = await withCheckedContinuation { continuation in
            guard let service = service(onError: { _ in continuation.resume(returning: (false, String(l10n: "The local setup helper is unavailable."))) }) else {
                continuation.resume(returning: (false, String(l10n: "The local setup helper is unavailable."))); return
            }
            service.availability { available, detail in continuation.resume(returning: (available, detail)) }
        }
        availability = status.0 ? .available : .unavailable
        // The words of a run that starts or goes on stand: the helper's word about itself is not the run's.
        guard phase == .idle else { return }
        error = status.1.isEmpty ? nil : status.1
    }

    /// The bundled executor does not change while the app runs, so one good reading is enough.
    func checkExecutor() async {
        guard executor == nil else { return }
        let data: Data = await withCheckedContinuation { continuation in
            guard let service = service(onError: { _ in continuation.resume(returning: Data()) }) else {
                continuation.resume(returning: Data()); return
            }
            service.executorVersion { continuation.resume(returning: $0) }
        }
        executor = try? JSONDecoder().decode(SetupExecutor.self, from: data)
    }

    func resetIfComplete() {
        if timeline.result?.status == "ok" { reset() }
    }

    func reset() {
        guard phase == .idle else { return }
        stopFollowing()
        let hub = configuration.hub
        configuration = ServerConfiguration(); configuration.hub = hub
        timeline = SetupTimeline(); error = nil
    }

    func start() async {
        guard phase == .idle, available, hubReady else { return }
        do { try configuration.validate() } catch { self.error = error.localizedDescription; return }
        poll?.cancel(); poll = nil; polls += 1
        phase = .starting; error = nil; timeline = SetupTimeline()
        let data = try! JSONEncoder().encode(configuration)
        let result: (Bool, String) = await withCheckedContinuation { continuation in
            guard let service = service(onError: { _ in continuation.resume(returning: (false, String(l10n: "The local setup helper disconnected."))) }) else {
                continuation.resume(returning: (false, String(l10n: "The local setup helper is unavailable."))); return
            }
            service.start(configuration: data) { ok, message in continuation.resume(returning: (ok, message)) }
        }
        phase = result.0 ? .running : .idle
        error = result.1.isEmpty ? nil : result.1
        if result.0 { follow() }
    }

    /// **The one read of a run's events**: a read before it ends first, so two never write one timeline. When the read
    /// ends by itself (the helper said that the run ended, or it could not be read), the session runs no more: a run
    /// whose helper went away no longer stands as running for good.
    private func follow() {
        poll?.cancel()
        polls += 1
        let mine = polls
        poll = Task { [weak self] in
            await self?.read()
            guard let self, polls == mine else { return }
            poll = nil
            phase = .idle
        }
    }

    /// No read goes on, and no run stands: the end of a run that nothing can read any more.
    private func stopFollowing() {
        poll?.cancel(); poll = nil
        polls += 1
        phase = .idle
    }

    private func read() async {
        while !Task.isCancelled {
            let reply: (Data, Bool, String) = await withCheckedContinuation { continuation in
                guard let service = service(onError: { _ in continuation.resume(returning: (Data(), false, String(l10n: "Setup disconnected. Resume to check the server."))) }) else {
                    continuation.resume(returning: (Data(), false, String(l10n: "Setup disconnected."))); return
                }
                service.readEvents(after: timeline.sequence) { data, running, detail in continuation.resume(returning: (data, running, detail)) }
            }
            guard !Task.isCancelled else { return }
            do {
                let events = try JSONDecoder().decode([SetupEvent].self, from: reply.0)
                for event in events { try timeline.append(event) }
                phase.helper(running: reply.1)
                if !reply.2.isEmpty { error = reply.2 }
                if !reply.1 {
                    // The helper returns at most 100 events. Drain its final batch before stopping.
                    if events.count == 100 { continue }
                    return
                }
            } catch {
                self.error = reply.2.isEmpty ? String(l10n: "Setup returned an invalid status.") : reply.2
                await cancel(); return
            }
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        }
    }

    func answer(_ value: Any) async {
        guard phase == .running, let id = timeline.prompt?.id,
              let data = try? JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed) else { return }
        phase = .answering
        let ok: Bool = await withCheckedContinuation { continuation in
            guard let service = service(onError: { _ in continuation.resume(returning: false) }) else { continuation.resume(returning: false); return }
            service.answer(prompt: id, value: data) { continuation.resume(returning: $0) }
        }
        phase.answerEnded()
        if ok { timeline.answered(id); error = nil }
        else { error = String(l10n: "The answer was not accepted. Check the setup connection.") }
    }

    /// Asks the helper to stop the run. A helper that took it says the run's end in its next events, which the read
    /// takes in; one that cannot be reached sends none, so nothing reads it any more and the session runs no more.
    func cancel() async {
        let reached: Bool = await withCheckedContinuation { continuation in
            guard let service = service(onError: { _ in continuation.resume(returning: false) }) else {
                continuation.resume(returning: false); return
            }
            service.cancel { continuation.resume(returning: true) }
        }
        if !reached || poll == nil { stopFollowing() }
    }
}

/// The mark of a provider setup that goes on while its form does not show (the local installer, or the preparation by
/// a joined server): a spinner while it runs, an orange mark while it waits for the owner. The words are in the hover
/// text.
struct SetupMark: View {
    let setup: ProviderSetup
    let subject: String
    let place: String

    /// The state in words, or nil when no setup runs.
    static func words(_ setup: ProviderSetup, subject: String) -> String? {
        guard setup.running else { return nil }
        return setup.waits ? String(l10n: "\(subject) waits for your answer") : String(l10n: "\(subject) runs")
    }

    var body: some View {
        if let words = Self.words(setup, subject: subject) {
            Group {
                if setup.waits {
                    Image(systemName: "exclamationmark.circle").font(IconMetrics.symbol(12)).foregroundStyle(.orange)
                } else { ProgressView().controlSize(.mini) }
            }.help("\(words). \(place)").accessibilityLabel(words)
        }
    }
}

/// **The one thing a setup stops to ask**: the provider's own sign-in page, or a command to paste: the session's own
/// open prompt. It stands with nothing else around it on the provider and account card of one agent (`ProviderView`),
/// where the steps of a setup are not his business and the question is.
struct SetupPromptView: View {
    @Bindable var session: ServerSetupSession

    var body: some View {
        if let shown = session.timeline.prompt ?? session.timeline.signIn { ask(shown) }
    }

    @ViewBuilder private func ask(_ prompt: SetupEvent) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            switch prompt.kind {
            case "open_url":
                if let code = prompt.data?.code {
                    // The code's own Copy, as on every sign-in (the owner, 20 November 2026: "add a button to copy the
                    // code"); Sign in copies it too, as the first step's link of the other sign-ins does.
                    HStack(spacing: 12) {
                        Text(code).font(FormMetrics.oneTimeCode).textSelection(.enabled)
                        CopyButton(text: code).accessibilityIdentifier("setup-code-copy")
                    }
                }
                if let url = prompt.loginURL {
                    Button("Sign in", systemImage: "arrow.up.right") {
                        if let code = prompt.data?.code { copyMessage(code) }
                        if NSWorkspace.shared.open(url) { Task { await session.answer("opened") } }
                    }.buttonStyle(FleetOutlineButtonStyle())
                    Text(url.host ?? "").font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                } else { Text("The installer returned an unsupported sign-in link.").foregroundStyle(.orange) }
            case "terminal":
                if let command = prompt.terminalCommand {
                    Text("Sign in to Claude Code").fontWeight(.medium)
                    Text("Paste the command into Terminal to sign in. Setup continues automatically.")
                        .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
                    // Copying only starts the wait; only the server's status ends it.
                    Button("Copy command", systemImage: "square.on.square") { copyMessage(command); Task { await session.answer("copied") } }
                        .buttonStyle(FleetOutlineButtonStyle()).accessibilityIdentifier("setup-copy-command")
                    DisclosureGroup("Command") {
                        Text(command).font(FormMetrics.code).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
                } else { Text("The installer returned an unsupported command.").foregroundStyle(.orange) }
            default: Text("This setup prompt is not supported.").foregroundStyle(.orange)
            }
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(FleetStyle.surface, in: RoundedRectangle(cornerRadius: FormMetrics.inner)).disabled(session.busy)
    }
}
