import AppIntents
import FleetCore
import Foundation
import SwiftUI

// **Siri's phrases** (element 9; the owner's yes of 25 November 2026, D5 and D6): Apple's App Shortcuts, in English and
// in Spanish (`AppShortcuts.xcstrings`), each with the app's name and at most one value in it, which is an agent. Siri
// asks for his own words next. They run in this app's process, and what each one does is `SiriTurn`'s: these types only
// hand it the fleet and Siri's questions. **Each one asks iOS to unlock this phone itself first**
// (`.requiresLocalDeviceAuthentication`, Face ID or the passcode, D6): `.requiresAuthentication` would take an
// unlocked Apple Watch or another device while the phone stays locked, and for some seconds after a lock this phone's
// key copy still opens. The Shortcuts app lists the phrases by itself; the app shows nothing new.

/// Words as Siri says them: they are in the app's language already (`SiriWords`).
private func dialog(_ words: String) -> IntentDialog { IntentDialog("\(words)") }

/// Why a phrase did nothing, which Siri says as its answer.
struct SiriRefusal: Error, CustomLocalizedStringResourceConvertible {
    let words: String
    var localizedStringResource: LocalizedStringResource { "\(words)" }
}

/// **Siri's questions as Apple's dialog asks them**: each question fills one value of the phrase, and the read-back is
/// Apple's confirmation, whose no ends with nothing sent.
@MainActor struct SiriDialogAsks: SiriAsks {
    var askWhich: (String) async throws -> String = { _ in throw SiriRefusal(words: SiriWords.notSent) }
    var askWords: (String) async throws -> String = { _ in throw SiriRefusal(words: SiriWords.notSent) }
    var askAgent: (String) async throws -> String = { _ in throw SiriRefusal(words: SiriWords.notSent) }
    let confirm: (String) async throws -> Void

    func which(_ question: String) async throws -> String { try await askWhich(question) }
    func words(_ question: String) async throws -> String { try await askWords(question) }
    func agent(_ question: String) async throws -> String { try await askAgent(question) }
    func yes(_ question: String) async -> Bool {
        do {
            try await confirm(question)
            return true
        } catch {
            return false
        }
    }
}

/// "What needs me in Founderizer?": the open items, read one by one, and Siri's card with one line for each (as drawn).
struct SiriNeedsIntent: AppIntent {
    static let title: LocalizedStringResource = "What needs me"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView {
        let said = await SiriTurn.needs(SiriApp.fleet())
        return .result(dialog: IntentDialog(full: "\(said.words)", supporting: "\(said.shown ?? said.words)"),
                       view: SiriNeedsCard(lines: said.lines))
    }
}

/// "Answer Founderizer": which item, his answer, the read-back and his yes.
struct SiriAnswerIntent: AppIntent {
    static let title: LocalizedStringResource = "Answer"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Request") var which: String?
    @Parameter(title: "Your answer") var answer: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let which = $which, answer = $answer
        let asks = SiriDialogAsks(askWhich: { try await which.requestValue(dialog($0)) },
                                  askWords: { try await answer.requestValue(dialog($0)) },
                                  confirm: { try await self.requestConfirmation(actionName: .send, dialog: dialog($0)) })
        return .result(dialog: dialog(try await SiriTurn.answer(SiriApp.fleet(), asks: asks).words))
    }
}

/// "Message an agent in Founderizer", or "Message Nova in Founderizer": which agent, his words, the read-back, his yes.
struct SiriMessageIntent: AppIntent {
    static let title: LocalizedStringResource = "Message an agent"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Agent") var agent: SiriAgentEntity?
    @Parameter(title: "Message") var words: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let agent = $agent, words = $words
        let asks = SiriDialogAsks(askWords: { try await words.requestValue(dialog($0)) },
                                  askAgent: { try await agent.requestValue(dialog($0)).id },
                                  confirm: { try await self.requestConfirmation(actionName: .send, dialog: dialog($0)) })
        let said = try await SiriTurn.message(to: self.agent?.id, words: self.words, SiriApp.fleet(), asks: asks)
        return .result(dialog: dialog(said.words))
    }
}

/// "New work in Founderizer": the work, the read-back, his yes; it goes to the Manager.
struct SiriWorkIntent: AppIntent {
    static let title: LocalizedStringResource = "New work"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Work") var work: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let work = $work
        let asks = SiriDialogAsks(askWords: { try await work.requestValue(dialog($0)) },
                                  confirm: { try await self.requestConfirmation(actionName: .send, dialog: dialog($0)) })
        return .result(dialog: dialog(try await SiriTurn.work(words: self.work, SiriApp.fleet(), asks: asks).words))
    }
}

/// "What is running in Founderizer?"
struct SiriRunningIntent: AppIntent {
    static let title: LocalizedStringResource = "What is running"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: dialog(await SiriTurn.running(SiriApp.fleet()).words))
    }
}

/// "Read Founderizer": the newest replies that he has not read.
struct SiriRepliesIntent: AppIntent {
    static let title: LocalizedStringResource = "Read the replies"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: dialog(await SiriTurn.replies(SiriApp.fleet()).words))
    }
}

/// "Talk to Founderizer": the app opens at the talk with the Manager (element 7), or at the Manager's chat.
struct SiriTalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        if let words = SiriApp.openTalk() { throw SiriRefusal(words: words) }
        return .result()
    }
}

/// **The phrases**: at most ten App Shortcuts, each with the app's name. The Spanish ones are in `AppShortcuts.xcstrings`.
struct SiriShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SiriNeedsIntent(),
                    phrases: ["What needs me in \(.applicationName)?", "What is waiting for me in \(.applicationName)?"],
                    shortTitle: "What needs me", systemImageName: "exclamationmark.bubble")
        AppShortcut(intent: SiriAnswerIntent(), phrases: ["Answer \(.applicationName)", "Answer in \(.applicationName)"],
                    shortTitle: "Answer", systemImageName: "arrowshape.turn.up.left")
        AppShortcut(intent: SiriMessageIntent(),
                    phrases: ["Message an agent in \(.applicationName)", "Message \(\.$agent) in \(.applicationName)"],
                    shortTitle: "Message an agent", systemImageName: "message")
        AppShortcut(intent: SiriWorkIntent(), phrases: ["New work in \(.applicationName)"],
                    shortTitle: "New work", systemImageName: "plus.bubble")
        AppShortcut(intent: SiriRunningIntent(),
                    phrases: ["What is running in \(.applicationName)?", "What's running in \(.applicationName)?"],
                    shortTitle: "What is running", systemImageName: "checklist")
        AppShortcut(intent: SiriRepliesIntent(),
                    phrases: ["Read \(.applicationName)", "Read the replies in \(.applicationName)"],
                    shortTitle: "Read the replies", systemImageName: "text.bubble")
        AppShortcut(intent: SiriTalkIntent(), phrases: ["Talk to \(.applicationName)"], shortTitle: "Talk",
                    systemImageName: "waveform")
    }
}

/// **An agent, as Siri's "Which agent?" knows it**: its name, the label that the app shows, and its role.
struct SiriAgentEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Agent"
    static let defaultQuery = SiriAgentQuery()

    let id: String
    let label: String
    let role: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(label)", subtitle: role.map { "\($0)" },
                              synonyms: [id.capitalized, role].compactMap { $0 }.map { "\($0)" })
    }

    /// The agents of the reading that the app holds, as it names them.
    @MainActor static func all() -> [SiriAgentEntity] {
        let agents = SiriApp.agents, roles = AgentNames.roles(agents)
        return agents.map {
            SiriAgentEntity(id: $0.name, label: AgentNames.label($0.name, roles: roles),
                            role: AgentNames.role($0.name, roles: roles))
        }
    }
}

/// The agents for Siri: those of the app's reading, found by the label, the name or the role that he says.
struct SiriAgentQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [SiriAgentEntity] {
        let known = SiriAgentEntity.all()
        return identifiers.map { id in known.first { $0.id == id } ?? SiriAgentEntity(id: id, label: id.capitalized, role: nil) }
    }

    @MainActor func entities(matching string: String) async throws -> [SiriAgentEntity] {
        let roles = AgentNames.roles(SiriApp.agents)
        return SiriAgentEntity.all().filter { AgentNames.matches($0.id, string, roles: roles) }
    }

    @MainActor func suggestedEntities() async throws -> [SiriAgentEntity] { SiriAgentEntity.all() }
}

/// **Siri's card for "What needs me"** (element 9, as drawn): under Siri's own line with the app's name and the count,
/// one line for each item, with its agent and the small line under it.
struct SiriNeedsCard: View {
    let lines: [SiriLine]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: line.title).font(.subheadline.weight(.semibold))
                    Text(verbatim: line.small).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
            }
        }
        .padding(.horizontal, 14)
    }
}
