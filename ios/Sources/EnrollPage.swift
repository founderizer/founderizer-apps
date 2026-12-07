import FleetCore
import SwiftUI

/// Add this phone: the owner enters a one-time pairing code from the Mac app (8 characters) or a claim code for a
/// freshly installed hub (12 characters), or scans the Mac's QR code (`MobileStore.openLink`).
///
/// The code field enforces strict uppercase and automatic hyphen grouping as the owner types or pastes, with a clear
/// explicit Connect button and calm animated progress (including the post-claim hub startup window).
///
/// The key goes straight into the keychain. It never shows on this screen, in a log or in a message, and this screen
/// never asks for a password: a code is the only thing the owner types.
struct EnrollPage: View {
    let store: MobileStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var code = ""
    @State private var connectState: HubConnectState = .idle
    /// Tracks linked other-hub codes (`EnrollFlow`, #197) so a code that a link brought for another hub is never sent
    /// to this phone's hub (fix round 2, item 47).
    @State private var flow = EnrollFlow()

    private var isClaim: Bool { store.hubUnclaimed }

    private func normalized(_ typed: String) -> String? {
        isClaim ? MobileClient.normalizedClaimCode(typed) : MobileClient.normalizedCode(typed)
    }

    private var canConnect: Bool {
        guard !connectState.isBusy, !store.hasNoHub, let whole = normalized(code) else { return false }
        if case .otherHub(let blocked, _) = flow.phase, blocked == whole { return false }
        return true
    }

    var body: some View {
        Group {
            if connectState.isBusy {
                VStack {
                    Spacer(minLength: 0)
                    HubConnectStatusView(state: connectState)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Brand.canvas)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96)))
            } else {
                Form {
                    HubCodeEntrySection(
                        code: $code,
                        isClaim: isClaim,
                        canConnect: canConnect,
                        problem: connectState.errorMessage,
                        problemDetail: store.enrollDetail,
                        onConnect: {
                            Task { await connect() }
                        }
                    )
                }
                .brandPage()
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.15), value: connectState)
        // A code that the Mac's picture brought and the hub refused: it stands in the field with the hub's words. Each
        // new one takes the place of the one before, also while the page is open (`linkedCodeID`).
        .task(id: store.linkedCodeID) {
            if let linked = store.takeLinkedCode() {
                let normalizedLinked = MobileClient.normalizedCode(linked.code)
                flow.linked(normalizedLinked, problem: linked.problem, otherHub: linked.otherHub)
                code = MobileClient.formatCodeInput(linked.code, length: isClaim ? 12 : 8)
                connectState = .failed(linked.problem)
            } else if !store.hasNoHub && !store.sample && !store.isFresh {
                await store.checkUnclaimed()
            }
        }
        .navigationTitle("Add this phone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func connect() async {
        guard !connectState.isBusy, let whole = normalized(code) else { return }
        if case .otherHub(let blocked, _) = flow.phase, blocked == whole { return }
        let claiming = isClaim
        let target = store.hub
        connectState = .connecting

        if claiming {
            let words = await store.claim(code: code, read: false)
            if let words {
                connectState = .failed(words)
                return
            }
            flow.joined()
            connectState = .startingHub
            let ready = await store.waitForClaimedHub(at: target)
            if ready {
                await finishConnected()
            } else {
                connectState = .failed(String(l10n: "Your hub is still starting. Try again in a moment."))
            }
        } else {
            let words = await store.enroll(code: code, read: false)
            if let words {
                connectState = .failed(words)
                return
            }
            flow.joined()
            await store.refresh()
            await finishConnected()
        }
    }

    private func finishConnected() async {
        await store.readDevice()
        code = ""
        connectState = .connected
        try? await Task.sleep(for: .milliseconds(900))
        store.chatRoute = []
        store.tab = .chats
        dismiss()
    }
}

/// **Where the code of Add this phone stands** (#197): he types it, it is on its way, or the phone did not join with
/// it. One value in the place of the page's `problem`, `working`, `sent` and `otherHub`, which could disagree: a whole
/// code typed while another one went was never sent, since the field's change came while `working` and nothing looked
/// at the field again, and "Try again" stood only for the code that went; two presses of "Try again" each started a
/// send, since `working` was set inside the send's own task. Every step is decided here, at the event.
struct EnrollFlow: Equatable {
    enum Phase: Equatable {
        /// Nothing went for the field's words.
        case typing
        /// This whole code is on its way to the hub.
        case sending(String)
        /// The phone did not join with this code (nil: a link's code that is no whole code), with why.
        case failed(String?, MobileError.CodeFailure)
        /// A link brought this code for another hub: nothing here sends it (fix round 2, item 47).
        case otherHub(String?, problem: String)
    }

    /// What the page does after an event.
    enum Step: Equatable {
        case nothing
        /// The field's code goes to the hub now.
        case send
    }

    private(set) var phase = Phase.typing

    /// A code is on its way.
    var working: Bool { if case .sending = phase { true } else { false } }

    /// The line under the field: why the last code did not join this phone.
    var problem: String? {
        switch phase {
        case .typing, .sending: nil
        case .failed(_, let failure): failure.words
        case .otherHub(_, let problem): problem
        }
    }

    /// The whole code that went last, or that a link brought: it goes only once by itself.
    private var last: String? {
        switch phase {
        case .typing: nil
        case .sending(let code): code
        case .failed(let code, _), .otherHub(let code, _): code
        }
    }

    /// **The field's words changed**: a whole code (`whole`) that did not go yet goes by itself, once. Not while
    /// another one is on its way: its answer looks at the field again (`failed`).
    mutating func typed(_ whole: String?) -> Step {
        guard let whole, !working, whole != last else { return .nothing }
        phase = .sending(whole)
        return .send
    }

    /// "Try again" stands: for the code that went and that may go again. Never for a code that the hub refused
    /// itself, nor for one of another hub, nor while one is on its way.
    func canRetry(_ whole: String?) -> Bool {
        guard let whole, case .failed(let code, let failure) = phase, code == whole else { return false }
        return !failure.spent
    }

    /// His press of "Try again": the same code goes again, once for each answer.
    mutating func retried(_ whole: String?) -> Step {
        guard let whole, canRetry(whole) else { return .nothing }
        phase = .sending(whole)
        return .send
    }

    /// The hub took the code that was on its way.
    mutating func joined() {
        if working { phase = .typing }
    }

    /// The code that was on its way did not join this phone. `field`: the whole code that the field holds now, which
    /// goes by itself when it is another one.
    mutating func failed(_ failure: MobileError.CodeFailure, field: String?) -> Step {
        guard case .sending(let code) = phase else { return .nothing }
        phase = .failed(code, failure)
        return typed(field)
    }

    /// A link brought a code that did not go, with what went wrong: it stands in the field, and nothing sends it by
    /// itself. One that the hub did not refuse itself may go again by "Try again".
    mutating func linked(_ whole: String?, problem: String, otherHub: Bool) {
        guard !working else { return }
        phase = otherHub ? .otherHub(whole, problem: problem) : .failed(whole, MobileError.codeFailure(problem))
    }
}
