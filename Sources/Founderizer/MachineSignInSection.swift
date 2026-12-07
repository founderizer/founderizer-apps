import AppKit
import FleetCore
import SwiftUI

/// The owner signs one machine's runtime in, from here (`machine_signin`).
///
/// Two clicks and one paste: **Sign in** starts the provider's own login on that machine, **Open the sign-in page**
/// opens the link the provider printed in the owner's own browser, and the code the provider gives back goes in the
/// field. The hub types it into the sign-in waiting on that machine, where the provider's own client writes the
/// credential.
///
/// What this view must never do, because the whole product rests on it: ask for a long-lived token, keep the code, or
/// send the owner anywhere but the provider's own page. It holds no code at all: the steps and the code are the
/// wizard's (`SignInWizard`), and `MachineLogin.signInURL` is nil for any host that is not the provider's own, and then
/// no link is offered at all. Grok has no sign-in here or anywhere else in Fleet.
struct MachineSignInSection: View {
    @Bindable var store: FleetStore
    let agent: String
    let reading: MachineStatus?
    let fresh: Bool
    let refresh: () async -> Void
    /// Draw the card around the rows. False where another card hosts them: the provider and account card of an
    /// agent puts them under its own account row, so a sign-in is never a card inside a card.
    var card = true
    /// The card's title, or nil on the face of a server's page: there the state row above it already names the
    /// sign-in, and the card reads as what follows that row. A server with two agents waiting names each one.
    var title: String? = String(l10n: "Sign-in")
    /// The page said already that this machine is not signed in, so this card says only what is new.
    var alreadySaid = false
    /// The provider that this card signs in when it is not the server's own choice: Codex of the screen tasks of an
    /// agent on another provider, on the face of a Mac's page (`ScreenSignIn`; the owner's "Yes, both rows" of 19
    /// November 2026). nil: the server's own choice, as before.
    var provider: String? = nil

    /// The server's sign-in of this row's provider (`MachineStatus.ownLogin` for the server's own choice): one of
    /// another provider of the server is not this row's.
    private var login: MachineLogin? { runtime.flatMap { reading?.login(of: $0) } }
    private var runtime: String? { provider ?? reading?.signInRuntime }
    /// One line, or none: a sign-in that failed goes stale against the machine's own reading of it.
    private var line: SignInLine? { reading?.signInLine(working: false, alreadySaid: alreadySaid, of: provider) }

    var body: some View {
        if store.state?.ui_features?.contains(MachineLogin.feature) == true, let runtime {
            Group {
                if card { FormSection(title) { rows(runtime) } } else { rows(runtime) }
            }
            .animation(.easeInOut(duration: 0.18), value: shown)
        }
    }

    /// **Where the sign-in has got to, as one value**, which the row's changes animate by. The steps themselves and the
    /// code are the wizard's (`SignInWizard`; 21 October 2026: "I want like a wizard, it has to be super smooth, one step
    /// at a time!"), so this card holds no step, no code and no press of its own: only what the machine's reading says.
    private enum Shown: Equatable {
        /// No sign-in is going on.
        case idle
        /// It goes on by itself and says where it is.
        case going(String)
        /// It waits on the provider's own page, with the code that the provider printed when it printed one.
        case open(URL, String?)
        case failed(String)
    }

    private var shown: Shown {
        guard let login, login.isOpen else {
            if let line, line.warn { return .failed(login?.reason ?? line.says) }
            return .idle
        }
        if let link = login.signInURL { return .open(link, login.deviceCode) }
        return .going(login.summary)
    }

    /// **One row, and the wizard does the rest.** The link, the code and the steps between them are a screen of
    /// their own (`SignInWizard`), as adding a machine is: this row says where that sign-in has got to and opens
    /// it (the owner, 21 October 2026: "wizard should be a modal like some other wizards we've created").
    @ViewBuilder private func rows(_ runtime: String) -> some View {
        if card || login?.isOpen == true || line?.warn == true {
            FormRow(card ? providerName(runtime) : String(l10n: "Sign-in"),
                    detail: line?.warn == false ? line?.says : nil,
                    warning: line?.warn == true ? line?.says : nil) {
                // The page of a named provider signs that one in; with none it signs in the server's own choice.
                Button(button) { store.destination = .signIn(agent, provider) }
                    .buttonStyle(FleetOutlineButtonStyle())
                    .disabled(!store.canWrite || !fresh || reading?.stale == true)
                    .help(String(l10n: "Opens the sign-in: you authenticate on \(providerName(runtime))'s own page, in your own browser, and nothing of your login is stored by Founderizer."))
                    .accessibilityIdentifier("sign-in-\(agent)\(mark)")
            }.accessibilityIdentifier("sign-in-row-\(agent)\(mark)")
        }
    }

    /// What that one button says: it opens the same screen either way, so it says what opening it is for.
    private var button: String {
        if login?.isOpen == true { return String(l10n: "Open") }
        if login?.isFailure == true { return String(l10n: "Try again") }
        return runtime.map { reading?.signedOut($0) == true } == true ? String(l10n: "Sign in") : String(l10n: "Sign in again")
    }
    /// The end of this card's identifiers: an agent can have the card of its own provider and that of a named one.
    private var mark: String { provider.map { "-\($0)" } ?? "" }
}
