import AppKit
import FleetCore
import FleetOwnerAPI
import Foundation

struct TaskChild: Identifiable, Equatable {
    let id: RuntimeToolKey
    let name: String
    let status: String?
}

enum Destination: Hashable {
    /// `activity` is the task board, which the sidebar names Tasks. One agent's page is `agent`, its chat with its
    /// status panel; `agentDetail`, a part of its details; and `agentRule`, the editor of one rule of its Behaviour,
    /// or of a new rule (nil). The servers and the owner's own devices are Settings › Servers (`settings(.servers)`);
    /// `server` is one server's page there (by its name, or the name of an agent on it), and `addServer` its wizard.
    /// People, their conversations and an agent's duties belong to one agent, so they are parts of `agentDetail` and
    /// have no case of their own. **A task and a job are no pages** (the owner, 21 November 2026: "task details to open
    /// as a modal ... even for the tasks page!"): they open as the detail card over the page that shows
    /// (`FleetStore.detail`), and the page under it stays as it is.
    ///
    /// **No Dashboard and no Agents table** (the owner's yes of 28 October 2026 to D-4, "the whole map"): the agents'
    /// rows of the sidebar are the one list of the agents, and the app opens on Needs you while a request waits, else on
    /// the manager's chat (`FleetStore.home`). `agents` is every agent with its role, server, account and usage, from the
    /// sidebar's row under Tasks (`AgentsPage`). `app` is one app's own page of Settings › Apps (the owner's yes of 10
    /// November 2026 to its split), as `server` is one server's page of Settings › Servers. `connectKey` is his Tailscale
    /// key page of Turn on for the connected apps (`ConnectAppKeyStep`), a page of Settings › Servers too.
    case needs, activity, agents, addAgent, server(String), addServer, agent(String),
         agentDetail(String, AgentTab),
         /// The sign-in page of an agent's server (`SignInWizard`). Its second value is the provider that the page was
         /// opened for, from "Sign in again" on the error row of a task's thread (`RuntimeErrorLine`; the owner's "Yes,
         /// build it" of 18 November 2026): the provider of that task's attempt, which can be another one than the
         /// server's own choice (`MachineStatus.signInRuntime`, the agent's own provider), such as Codex of the screen
         /// tasks of an agent on Claude Code. It is a part of the page, so a step of Back or Forward opens the page for
         /// the provider that it was opened for, and the page's Back and Done go to the page that he came from. Nil for
         /// every other opening (`signIn(_:)`), which signs in the server's own choice.
         signIn(String, String?), agentRule(String, ProfileSectionID?), settings(SettingsTab),
         app(AppsGroup), connectKey

    /// **Tasks, opened from an agent's chat panel** (View all of its card Asked): the board of `activity`, with that
    /// agent's back link over its title, which goes back to its chat (the owner's "Yes, build both" of 17 November 2026
    /// to "when you open Tasks from an agent's panel, '‹ Fleet Manager' (the agent's name) shows at the top left, as on
    /// the agent's other pages"). The sidebar's Tasks row opens `activity`, with no back link. The page is Tasks, so the
    /// sidebar selects Tasks on it, it has no `agentName`, and Back opens it also when the hub lists that agent no more
    /// (renamed or deleted elsewhere): then it is Tasks with no back link (`ActivityBoard`).
    case activityFrom(String)

    /// The agent whose chat panel opened Tasks (`activityFrom`), for the board's back link; nil on every other page.
    var tasksFrom: String? { if case .activityFrom(let name) = self { name } else { nil } }

    /// The sign-in page of an agent's server for the server's own choice of provider.
    static func signIn(_ agent: String) -> Destination { .signIn(agent, nil) }

    /// The agent whose page shows, or nil on every other page.
    var agentName: String? {
        switch self {
        case .agent(let name), .agentDetail(let name, _), .agentRule(let name, _), .signIn(let name, _): name
        default: nil
        }
    }

    /// The section of Settings that shows: a server's page and Add server are pages of Settings › Servers.
    var settingsTab: SettingsTab? {
        switch self {
        case .settings(let tab): tab
        case .server, .addServer, .connectKey: .servers
        case .app: .apps
        default: nil
        }
    }

    /// **This page draws a sidebar of its own**, so it draws the window's notices too, beside that sidebar and not
    /// over it (`pageNotices`).
    var ownsSidebar: Bool {
        switch self {
        case .agentDetail, .agentRule, .settings, .server, .addServer, .app, .connectKey: true
        default: false
        }
    }

    /// The section of the agent that shows, or nil. A rule's editor is in Behaviour.
    var agentTab: AgentTab? {
        switch self {
        case .agent: .chat
        case .agentDetail(_, let tab): tab
        case .agentRule: .behaviour
        default: nil
        }
    }
}

/// One entry of an agent's chat to show: its `ChatEntry.id`, or `need-<n>` for a request's card, and its time, which
/// says how far back the chat must draw to hold it.
struct ChatFocus: Equatable {
    let agent: String
    let entry: String
    let at: Double
}

/// The state of a control that saves itself, for the small mark beside it.
enum SaveState: Equatable {
    case saving
    case saved
    /// Not saved, with the reason. Retry sends it again.
    case failed(String)
    /// Another save changed the same value meanwhile: the control shows that value now.
    case changedElsewhere
    /// Not sent, because another request waits in the window's request line and is not on its way (refused, or
    /// without an answer). Only Retry shows, with the reason on hover, and the row says nothing (the owner's choice,
    /// 26 October 2026: "No line, only Retry"). It used to say Saving… for as long as that request waited.
    case behind

    /// The row's warning: a failed save only.
    var failure: String? { if case .failed(let reason) = self { reason } else { nil } }
    /// The value did not go and stays for Retry.
    var retries: Bool { failure != nil || self == .behind }
}

/// What one save of a control that saves itself did.
enum SaveResult: Equatable {
    /// The hub took it. `sha256` is the new version of the file that it changed.
    case saved(sha256: String?)
    /// 409, in the hub's words: the base changed elsewhere, or the hub cannot take a change now.
    case conflict(String)
    /// Another refusal in the hub's words, or a save that could not go.
    case refused(String)
    /// The request waits in the outbox for its answer. Retry sends it again.
    case unconfirmed(UUID)
    /// Not sent: another request waits in the outbox and is not on its way (`save(_:note:queue:)` with queue false).
    case behind
}

/// **Where one launch of the app is** (`FleetStore.launchPhase`): it only moves forward. `.starting`: the window draws
/// its background only; `.drawn`: the quiet second went by before the first read ended; `.firstReadEnded`: that read
/// ended, with an answer or without one, and the reading kept from the last launch is current no more.
enum LaunchPhase: Int, Comparable {
    case starting, drawn, firstReadEnded
    static func < (a: LaunchPhase, b: LaunchPhase) -> Bool { a.rawValue < b.rawValue }
}

/// **The welcome page in front of an unfinished setup, for one start of the app** (`FleetStore.welcomeGate`).
enum WelcomeGate {
    /// The start opened on no hub that had answered this Mac: no setup can be one that an earlier start left.
    case none
    /// The page can still stand in front of the manager's setup (`FleetStore.welcomeCovers`).
    case stands
    /// It was passed, and never comes back in this start.
    case passed

    /// The one way it is passed: only a page that stands is.
    mutating func pass() { if self == .stands { self = .passed } }
}

/// **Why the window's page changes** (`FleetStore.go(to:as:)`), for the side effects of `destination`.
enum PageCause {
    /// He opened it: a step of the history, and the card over the window closes.
    case opened
    /// Back, Forward, a stand-in, or a server's or an agent's new name: no step of the history, and the card stays.
    case stepped
    /// The manager's new name: a step of the history, and the card stays.
    case renamed
}

/// **A card or a form that stands over the window and covers the open chat** (`FleetStore.chatCover`): while one does,
/// that chat's new replies are not read; they are at its close.
enum ChatCover {
    case takeOver, detail, secretCard, secretForm, deleting, agentTasks
}

/// **Where one file that the owner picked is** (`FleetStore.phase(of:)`).
enum StagedPhase: Equatable {
    /// On this Mac only, with no failure and no upload: it goes up at the next `sendStaged`.
    case waiting
    /// It goes up now (`FleetStore.uploading`).
    case uploading
    /// It did not go up, with the words of its chip; Retry sends it.
    case failed(String)
    /// On the hub under this number: a message can carry it.
    case onHub(Int)
    /// On the hub under this number, but the hub refused its gift as a skill (`FleetStore.skillRefused`), with its
    /// words: Send waits until he takes it out.
    case refused(Int, String)

    /// Only a file that is on the hub as it is lets Send go (`FleetStore.filesAreWaiting`).
    var holdsSend: Bool { !isOnHub }
    var isOnHub: Bool { if case .onHub = self { true } else { false } }
}

/// **One read of blocks at a time, with its number** (`FleetStore.readOlder`, `readOlderRows`): idle or running, and
/// each read that starts or ends takes a new number, so a read that was ended (`cancel`) or overtaken takes no block and
/// clears no handle of a later read (`ended`).
struct BlockFlight {
    private(set) var task: Task<Void, Never>?
    private(set) var number = 0
    var running: Bool { task != nil }

    /// A read starts under the next number, which `make` gives to its task.
    mutating func begin(_ make: (Int) -> Task<Void, Never>) {
        number += 1
        task = make(number)
    }

    /// The read under `ended` is over: only that read clears the handle.
    mutating func ended(_ ended: Int) { if number == ended { task = nil } }

    /// The read that runs ends, and no read before this takes a block after it.
    mutating func cancel() {
        task?.cancel(); task = nil
        number += 1
    }
}
