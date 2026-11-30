import AppKit
import FleetCore
import SwiftUI

/// The answer of one secret request (owner feature `secret_requests`), where the request is: its secure form, which
/// saves the value in the vault, gives it to the agents that the owner chose, sends a sealed copy to each machine's
/// vault and then answers the request with the secret's name and reference. It takes no answer in words: the hub
/// refuses one, because a key typed into an answer is in the agent's conversation before anything can mask it.
struct SecretRequestForm: View {
    @Bindable var store: FleetStore
    let need: OwnerNeed
    /// A request's card in a chat, or the request at hand on Needs you, draws his save (`KeySaveLook`); nil where the
    /// form draws it.
    var onLook: ((KeySaveLook?) -> Void)? = nil
    /// The form's end: Done after a step that failed or left words for him, a decline, his words.
    var onDone: () -> Void = {}

    /// **A key request in a job's card keeps its form here** (`FleetStore.keptKeyForm`): `fleetModal` builds that card
    /// two times. Nil everywhere else.
    @Environment(\.keptKeyForm) private var kept

    var body: some View {
        if SecretEntryView.isOffered(by: store) {
            SecretEntryView(store: store, preset: SecretPreset(need: need), compact: true, onLook: onLook, kept: kept) { _ in onDone() }
                .id("\(store.hub)/\(store.state?.db ?? "")/secret-\(need.id)")
        } else {
            Text("Update the hub to answer this request here. It takes no answer in words.")
                .font(FormMetrics.detail).foregroundStyle(.orange)
        }
    }
}

extension EnvironmentValues {
    /// **The form of a key request in a job's card** (`JobDetail`, `FleetStore.keptKeyForm`), which both of the card's
    /// builds draw from (`SecretValueKept`); nil everywhere else.
    @Entry var keptKeyForm: SecretValueKept? = nil
}

extension FleetStore {
    /// **The form of a key request in the job level of the detail card**, by the request (`SecretValueKept`): `fleetModal`
    /// builds that card two times, as it is and in a scroll, and both builds draw from this one. It goes when the card
    /// closes or shows another level (`detail`), and when the request is open no more. While the reading left out an
    /// item that does not decode, a request that it does not show at all keeps its form: it can be that one
    /// (`leavesNeedsOut`).
    func keptKeyForm(for need: Int) -> SecretValueKept {
        let open = Set(openNeeds.map(\.id)), shown = Set((state?.needs ?? []).map(\.id))
        let leftOut = state?.leavesNeedsOut == true
        func stays(_ id: Int) -> Bool { open.contains(id) || leftOut && !shown.contains(id) }
        if detailKeyForms.keys.contains(where: { !stays($0) }) { detailKeyForms = detailKeyForms.filter { stays($0.key) } }
        if let kept = detailKeyForms[need] { return kept }
        let kept = SecretValueKept()
        detailKeyForms[need] = kept
        return kept
    }
}

/// Add secret over the window: from a chat's key button, or from the guard of a key that the owner pasted. The chat's
/// agent gets the secret's name, its reference and who holds it in a message of the owner's, never its value.
struct SecretFormCard: View {
    @Bindable var store: FleetStore
    let preset: SecretPreset

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Save a secret").font(FormMetrics.title).accessibilityAddTraits(.isHeader)
                Text(preset.tell.map { "It goes straight into the vault. \($0.agentLabel) gets its name and who holds it, never its value." }
                     ?? "It goes straight into the vault. No agent sees its value.")
                    .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
            }
            if SecretEntryView.isOffered(by: store) {
                // its form in the card's item: `fleetModal` builds this card two times (`SecretPreset.kept`)
                SecretEntryView(store: store, preset: preset, kept: preset.kept) { _ in store.secretForm = nil }
            } else {
                Text("Update the hub to save secrets from here.").font(FormMetrics.text).foregroundStyle(FleetStyle.muted)
                HStack {
                    Spacer()
                    Button("Close") { store.secretForm = nil }.buttonStyle(FleetOutlineButtonStyle()).keyboardShortcut(.cancelAction)
                }
            }
        }
        // The width of every card over the page that holds an item (a secret's, an MCP server's, a file's): 560 points,
        // and the form fills its inside. At 600 its form stood 556 wide, a third width beside those cards' and the
        // 680 of the same form in Settings.
        .padding(22).frame(width: 560, alignment: .leading)
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text)
        .accessibilityIdentifier("secret-form-card")
    }
}

/// What the guard of a chat's text holds back. The hub masks only the values that it already knows, so a key in a
/// message is in the agent's conversation, its runtime's own transcript and the hub's records before anything can
/// mask it (`KeyInText`).
enum KeyHold: Equatable {
    /// Cmd+V with what looks like a key on the clipboard: nothing was pasted.
    case paste
    /// The text holds what looks like a key: typed, pasted from the menu, or about to be sent.
    case text
}

/// One question of the guard, for one composer (`FleetStore.stageKey`). It holds no part of the key: the clipboard
/// and the draft do, and they are read again at the owner's choice.
struct HeldKey: Equatable {
    let composer: String
    let hold: KeyHold
    /// **The clipboard's text that the guard of a paste checked at Cmd+V** (`KeyPasteGuard`), until his choice: what
    /// "Paste it anyway" pastes and keeps in the knowledge box, also when the clipboard changed meanwhile. nil for
    /// words.
    var checked: String? = nil
}

/// What the box of a key's question holds, which its words name: a message (the chat's box, a request's answer, Needs
/// clarification, a task's guidance, feedback, a correction), a rule of an agent's profile (`RuleEditor`), or a
/// knowledge file, which every agent that reads it has (`KnowledgePage`; the owner's words of 22 November 2026).
enum KeyHoldText { case message, rule, file }

/// The question of the guard, over the box that the owner writes in: save it in the vault instead, or go on.
struct KeyHoldBanner: View {
    let hold: KeyHold
    /// The agent whose chat this is, which gets the secret's name after the save.
    let agent: String
    /// A second agent that gets a copy of the words: the agent that gave a task gets a copy of each guidance of it
    /// (the owner, 22 November 2026, "Name both" to the words of a guidance's question). Nil: only `agent` gets them.
    var copyTo: String? = nil
    /// **What the box holds** (`KeyHoldText`): a rule is no message, so its question says "rule" (22 November 2026).
    var holds = KeyHoldText.message
    /// **A narrow place** (a request card in its own window, `NeedWindows`): the two buttons stand on a line of their
    /// own under the words, at the right. On one line there, the buttons took the width and the words stood as a column
    /// of one or two letters to a line (a guest's check, 21 November 2026). A chat and a chat's card keep one line.
    var narrow = false
    let save: () -> Void
    let goOn: () -> Void

    var body: some View {
        Group {
            if narrow {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) { mark; words }
                    HStack(spacing: 10) { Spacer(minLength: 0); buttons }
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    mark
                    words
                    Spacer(minLength: 8)
                    buttons
                }
            }
        }
        .padding(10).background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: FormMetrics.radius))
        .overlay(RoundedRectangle(cornerRadius: FormMetrics.radius).strokeBorder(Color.orange.opacity(0.35), lineWidth: 0.5))
        .accessibilityElement(children: .contain).accessibilityIdentifier("key-hold")
    }

    private var mark: some View {
        Image(systemName: "key.horizontal").font(IconMetrics.symbol(13)).foregroundStyle(.orange).accessibilityHidden(true)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if hold == .paste { Text("That looks like a key, so it was not pasted.") }
                else if holds == .rule { Text("This rule holds what looks like a key.") }
                else if holds == .file { Text("This file holds what looks like a key.") }
                else { Text("This message holds what looks like a key.") }
            }
                .font(FormMetrics.detailTitle).foregroundStyle(FleetStyle.text)
            Group {
                if holds == .file {
                    Text("In this file, every agent that reads it would have it. Saved as a secret, it goes straight into the vault, and agents get only its name.")
                } else if holds == .rule {
                    Text("In a rule, \(agent.agentLabel) and its transcripts would have it. Saved as a secret, it goes straight into the vault, and \(agent.agentLabel) gets only its name.")
                } else if let copyTo, copyTo != agent {
                    Text("In a guidance, \(agent.agentLabel) and \(copyTo.agentLabel) and their transcripts would have it. Saved as a secret, it goes straight into the vault, and \(agent.agentLabel) gets only its name.")
                } else {
                    Text("In a message, \(agent.agentLabel) and its transcripts would have it. Saved as a secret, it goes straight into the vault, and \(agent.agentLabel) gets only its name.")
                }
            }
            .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button(hold == .paste ? "Paste it anyway" : "Keep it", action: goOn).buttonStyle(FleetOutlineButtonStyle())
            .accessibilityIdentifier("key-hold-go-on")
        Button("Save it as a secret", action: save).buttonStyle(FleetPrimaryButtonStyle())
            .accessibilityIdentifier("key-hold-save")
    }
}

/// Cmd+V in a box that the owner writes in, while it has the keyboard: a text on the clipboard that looks like a key
/// is not pasted, and the store's `heldKey` asks him what to do with it. Every other paste goes on as before
/// (`PasteAttachments` takes a picture or a file). The clipboard is read here and nothing of it is kept.
struct KeyPasteGuard: ViewModifier {
    @Bindable var store: FleetStore
    /// The composer that the guard watches, or nil while its box does not have the keyboard.
    let composer: String?
    @State private var watch: Any?
    /// Its window: a key of another window is not its key (`OwnWindow`; a request card can stand in two at once).
    @State private var own = OwnWindow()

    func body(content: Content) -> some View {
        content
            .ownWindow(own)
            .onAppear { start() }
            .onDisappear { stop() }
            .onChange(of: composer) { _, _ in stop(); start() }
    }

    private func start() {
        guard watch == nil, let composer else { return }
        let store = store, own = own
        watch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // The monitor runs on the main thread, before the menu and the field see the key.
            let held = MainActor.assumeIsolated { () -> Bool in
                guard !AppFront.holdsKeys else { return false }     // no key after a front from outside (`AppFront`)
                guard own.takes(event) else { return false }        // a key of another window of the app
                guard !event.inPreviewWindow else { return false }  // Cmd+V there is the preview window's
                let keys = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .function, .numericPad])
                guard keys == .command, !event.isARepeat, event.charactersIgnoringModifiers?.lowercased() == "v",
                      let text = KeyCut.board.string(forType: .string), text.count <= 100_000,
                      KeyInText.contains(text) else { return false }
                store.heldKey = HeldKey(composer: composer, hold: .paste, checked: text)
                KeyCut.target = event.window?.firstResponder as? NSTextView
                return true
            }
            return held ? nil : event
        }
    }

    private func stop() {
        if let watch { NSEvent.removeMonitor(watch) }
        watch = nil
    }
}

extension View {
    /// The guard of a pasted key (`KeyPasteGuard`) for one composer; nil watches nothing.
    func keyPasteGuard(store: FleetStore, composer: String?) -> some View {
        modifier(KeyPasteGuard(store: store, composer: composer))
    }
}

/// The text with what looks like a key taken out of it, and that key: the two parts of "Save it as a secret".
enum KeyCut {
    static func split(_ text: String) -> (rest: String, key: String)? {
        guard let range = KeyInText.first(in: text) else { return nil }
        var rest = text
        rest.removeSubrange(range)
        return (rest.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces), String(text[range]))
    }

    /// The clipboard's key, read at the moment of the owner's choice: nothing of it was kept before.
    @MainActor static func onClipboard() -> String? {
        guard let text = board.string(forType: .string), text.count <= 100_000 else { return nil }
        return split(text)?.key
    }

    /// **The clipboard that the guard of a pasted key reads**: the Mac's own. A test gives one of its own
    /// (`NSPasteboard(withUniqueName:)`), so that no run reads or replaces the owner's clipboard.
    @MainActor static var board = NSPasteboard.general

    /// **The text view that had the cursor when the guard of a paste held a key** (`KeyPasteGuard`): where "Paste it
    /// anyway" of the knowledge box puts the text, and nowhere else. It goes with its view.
    @MainActor static weak var target: NSTextView?
}
