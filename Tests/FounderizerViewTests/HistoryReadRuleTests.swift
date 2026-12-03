import Foundation
import Testing

/// **No view of the Mac or the iPhone, no work of the store at each reading, and no rule of FleetCore that they read
/// there, reads a whole list of the history** (R24b; the agent avatars' reader, 2 December 2026). `HubState.tasks`,
/// `notes`, `permissions`, `messages` and `reports` are `CursorList`s: the first read of one on a reading of the cache
/// decodes its whole history from SQLite (`ClientStateDB.Version.complete`), and each update of the hub is a new reading.
/// So such a read in a view's body, in the store's work at each reading, or in a rule of `HubState` or `FleetSummary`
/// that one of them reads (the sidebar's count of Needs you, of round 1), decoded every task of the fleet (25,000 on a
/// large one) at each update. The bug that this catches: a view, the store or such a rule reads `state.tasks` (or
/// another of those lists, or a bare `tasks` inside `HubState` or `FleetSummary`) again, where `windowTasks` (every open
/// task is in it), `openTasksByAgent`, `task(id:)`, `hasTask(owner:)`, `subtasks(of:)`, `notes(ofTask:)`,
/// `answers(to:)`, `message(requestID:)` or the board's reading (`ClientStateDB.boardReading`) answers. The test reads
/// each Swift file of both apps and of FleetCore, and names each such read by its file, its type and its member; each
/// one below needs its whole list, with its why. (`needs` is no `CursorList`: its rows are in memory.) The scan sees no
/// read through a call, so the why of a rule of FleetCore names each caller, and the reading that it gives the rule
/// (round 3: the agent's table of tasks read `jobs(of:)` on the store's reading).
struct HistoryReadRuleTests {
    static let approved: [(read: String, count: Int, why: String)] = [
        ("SearchPalette.swift: SearchPalette.matchingTasks: state?.tasks", 1,
         "the search finds any task of the history, while the palette shows"),
        ("FleetStore.swift: FleetStore.state: state?.reports", 1,
         "the newest replies of a reading with no cache, whose lists are in memory"),
        ("FleetStore.swift: FleetStore.init: shown.messages", 1, "the chats' timeline of a reading with no cache"),
        ("FleetStore.swift: FleetStore.init: shown.reports", 1, "the chats' timeline of a reading with no cache"),
        ("FleetStore+History.swift: FleetStore.updateTimeline: fresh.messages", 1, "the chats' timeline of a reading with no cache"),
        ("FleetStore+History.swift: FleetStore.updateTimeline: fresh.reports", 1, "the chats' timeline of a reading with no cache"),
        ("FleetStore+Chat.swift: FleetStore.newestMessage: state.messages", 1, "his newest message, where no cache answers it"),
        // FleetCore: rules over the reading that they are given, which is never a reading of the cache at each update
        ("Activity.swift: FleetSummary.activity: tasks", 1, "the columns of every task, which only tests read"),
        ("Activity.swift: FleetSummary.ownerWaits: tasks", 1,
         "the board's reading (`jobs(of:)`, `asks`, `AskedByMe`), the Needs board's (`needsTaskReading`), the Agents page's `work`"),
        ("Activity.swift: FleetSummary.subtaskWaits: tasks", 2,
         "the board's reading (`FleetStore.subtaskWaits`, which each `ChatAskRow` of the Mac is given, `ActivityBoard`)"),
        ("Activity.swift: FleetSummary.taskColumns: tasks", 1, "the board's reading (`jobs(of:)`, a card's job levels)"),
        ("TaskFacts.swift: FleetSummary.limitedTasks: tasks", 1, "the board's reading (`jobs(of:)`, `ActivityBoard`)"),
        ("Activity.swift: HubState.activityAgents: tasks", 1,
         "the agent filter of Tasks where the cache cannot list the owners (`boardOwners`): a reading with no cache"),
        ("AgentWork.swift: HubState.work: tasks", 5, "the Agents page's counts of each agent's finished work, while it shows"),
        ("Asks.swift: FleetSummary.asks: tasks", 1, "the board's reading (`FleetStore.asks`), or the iPhone's in memory"),
        ("Asks.swift: FleetSummary.asks: messages", 2, "the board's reading (`FleetStore.asks`), or the iPhone's in memory"),
        ("Asks.swift: AskedByMe.init: state.tasks", 1, "the board's reading (`FleetStore.askedByMe`)"),
        ("Asks.swift: AskedByMe.init: state.messages", 2, "the board's reading (`FleetStore.askedByMe`)"),
        ("Asks.swift: FleetSummary.askFirsts: messages", 2, "the messages that it is given, its parameter"),
        ("Asks.swift: HubState.askFirsts: messages", 1, "only a reading that no decode made (a test's) has no `keptAskFirsts`"),
        ("FleetSummary.swift: FleetSummary.askFirsts: messages", 1, "the iPhone's reading in memory: the Mac's keeps its own"),
        ("FleetSummary.swift: FleetSummary.task: tasks", 1, "the iPhone's reading in memory: the Mac's reads one row"),
        ("ChatWaiting.swift: FleetAgent.pendingChat: state.messages", 1,
         "the narrow reading of one chat (`ClientStateDB.waitingReading`), or a reading with no cache"),
        ("ChatWaiting.swift: FleetAgent.pendingChat: state.reports", 1,
         "the narrow reading of one chat (`ClientStateDB.waitingReading`), or a reading with no cache"),
        ("CursorWindow.swift: HubState.replacingWindow: tasks", 1, "the new window's own rows, in memory"),
        ("CursorWindow.swift: HubState.replacingWindow: notes", 1, "the new window's own rows, in memory"),
        ("CursorWindow.swift: HubState.replacingWindow: permissions", 1, "the new window's own rows, in memory"),
        ("CursorWindow.swift: HubState.replacingWindow: reports", 1, "the new window's own rows, in memory"),
        ("CursorWindow.swift: HubState.replacingWindow: shown.tasks", 1,
         "only where no reading of the cache can be made for the window: the shown reading's lists, once (its comment)"),
        ("CursorWindow.swift: HubState.replacingWindow: shown.notes", 1, "as `shown.tasks` there"),
        ("CursorWindow.swift: HubState.replacingWindow: shown.permissions", 1, "as `shown.tasks` there"),
        ("CursorWindow.swift: HubState.replacingWindow: shown.reports", 1, "as `shown.tasks` there"),
        ("CursorWindow.swift: HubState.replacingWindow: shown.messages", 1, "as `shown.tasks` there"),
        ("HubModels.swift: HubState.decode: state.tasks", 2, "a decoded window, before any reading of the cache"),
        ("HubModels.swift: HubState.decode: state.notes", 2, "a decoded window, before any reading of the cache"),
        ("HubModels.swift: HubState.decode: state.permissions", 2, "a decoded window, before any reading of the cache"),
        ("HubModels.swift: HubState.decode: state.messages", 3, "a decoded window, before any reading of the cache"),
        ("HubModels.swift: HubState.decode: state.reports", 2, "a decoded window, before any reading of the cache"),
        ("HubModels.swift: HubState.messages: messages", 1, "the list's `didSet`: a list that was set, in memory"),
        ("HubModels.swift: HubState.taskCount: tasks", 1, "the summary of a hub that holds work, at a restore (`FleetHolds`)"),
        ("HubModels.swift: HubState.reportCount: reports", 1, "the summary of a hub that holds work, at a restore (`FleetHolds`)"),
        ("Jobs.swift: HubState.jobKeys: tasks", 2, "as `jobs(of:)`"),
        ("Jobs.swift: HubState.jobs: tasks", 4,
         "the board's reading (`ActivityBoard`, `JobColumns`, `FleetStore.jobsByTask`, a card's job levels, `AgentTaskTable.entries`)"),
        ("Jobs.swift: HubState.jobs: messages", 1, "as its tasks"),
        ("Jobs.swift: ColumnTimes.note: state.tasks", 1, "the board's reading (`JobColumns.note`), or a reading with no cache"),
        ("NeedsLane.swift: HubState.needWaits: tasks", 1, "the Needs board's narrow reading (`needsTaskReading`)"),
        ("OlderRows.swift: OlderRows.join: window.messages", 2, "the blocks on this Mac's disk, for a reading with no cache"),
        ("OlderRows.swift: OlderRows.join: window.reports", 2, "the blocks on this Mac's disk, for a reading with no cache"),
        ("OlderTasks.swift: OlderTasks.join: window.tasks", 2, "the blocks on this Mac's disk, for a reading with no cache"),
        ("OlderTasks.swift: OlderTasks.join: window.notes", 1, "the blocks on this Mac's disk, for a reading with no cache"),
        ("OlderTasks.swift: OlderTasks.join: window.permissions", 1, "the blocks on this Mac's disk, for a reading with no cache"),
        ("OlderTasks.swift: OlderTasks.join: shown.tasks", 2, "a reading with no cache, whose lists are in memory"),
        ("OlderTasks.swift: OlderTasks.join: shown.notes", 1, "a reading with no cache, whose lists are in memory"),
        ("OlderTasks.swift: OlderTasks.join: shown.permissions", 1, "a reading with no cache, whose lists are in memory"),
        ("WorkCard.swift: WorkCard.init: state.tasks", 2,
         "the board's reading with the agent's recent results (`FleetStore.workCard`), or a reading with no cache"),
        ("WorkItems.swift: HubState.workItems: tasks", 1, "as `workReading`"),
        ("WorkItems.swift: HubState.workReading: tasks", 2,
         "the board's reading (`FleetStore.workCard`, a card's job levels), or one press on a row of Work (`detail(of:agent:)`)"),
    ]

    /// Each read of one Swift file, as "<file>: <type>.<member>: <read>", by the braces that the heads of its types and
    /// members open: a read of a reading's list by its name (`state.tasks`), and a bare one inside `HubState` or
    /// `FleetSummary`; never a write (`tasks = ...`), a label (`tasks:`) or a call. The lines of a multi-line string
    /// (SQL), a line's comment and its words in quotes are no code.
    static func reads(of text: String, file: String, into found: inout [String: Int]) throws {
        let lists = "tasks|notes|permissions|messages|reports"
        let dotted = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9_])([A-Za-z_]*[sS]tate|fresh|shown|window)\??\.("#
            + lists + #")(?![A-Za-z0-9_(:])(?!\s*=[^=])"#)
        let bare = try NSRegularExpression(pattern: #"(?<![A-Za-z0-9_.$])(self\.)?("# + lists + #")(?![A-Za-z0-9_(:])(?!\s*=[^=])"#)
        // the head of a type (group 1), or of a member: a function, an init, a computed property or a subscript
        let heads = try NSRegularExpression(pattern: #"\b(?:extension|struct|class|enum|protocol|actor)\s+([A-Za-z0-9_.]+)"#
            + #"|\bfunc\s+([^\s(<]+)|(?<![.\w])(init)\s*[?(<]|\bvar\s+(\w+)\s*:[^{]*\{|\b(subscript)\b"#)
        let comment = try NSRegularExpression(pattern: #"(?<!:)//.*$"#)
        let quoted = try NSRegularExpression(pattern: #""(\\.|[^"\\])*""#)
        let fence = String(repeating: "\"", count: 3)
        enum Mark { case head(type: Bool, name: String), open, close, read(String, bare: Bool) }
        var scopes: [(type: Bool, name: String)] = [], pending: (type: Bool, name: String)?, inString = false
        for line in text.components(separatedBy: "\n") {
            var code = Substring(line)
            if inString {
                guard let end = code.range(of: fence) else { continue }
                code = code[end.upperBound...]
                inString = false
            }
            if let start = code.range(of: fence) { code = code[..<start.lowerBound]; inString = true }
            var plain = String(code)
            for pattern in [quoted, comment] {
                plain = pattern.stringByReplacingMatches(in: plain, range: NSRange(plain.startIndex..., in: plain), withTemplate: "\"\"")
            }
            let all = NSRange(plain.startIndex..., in: plain)
            var marks: [(at: Int, order: Int, mark: Mark)] = []
            for match in heads.matches(in: plain, range: all) {
                let name = (1...5).lazy.compactMap { Range(match.range(at: $0), in: plain) }.first.map { String(plain[$0]) } ?? ""
                let type = match.range(at: 1).location != NSNotFound
                marks.append((at: match.range.location, order: 0, mark: Mark.head(type: type, name: name)))
            }
            for (at, unit) in plain.utf16.enumerated() where unit == 123 || unit == 125 {
                marks.append((at: at, order: 1, mark: unit == 123 ? Mark.open : Mark.close))
            }
            for (pattern, isBare) in [(bare, true), (dotted, false)] {
                for match in pattern.matches(in: plain, range: all) {
                    let words = String(plain[Range(match.range, in: plain)!])
                    marks.append((at: match.range.location, order: 1, mark: Mark.read(words, bare: isBare)))
                }
            }
            for (_, _, mark) in marks.sorted(by: { ($0.at, $0.order) < ($1.at, $1.order) }) {
                switch mark {
                case .head(let type, let name): pending = (type, name)
                case .open: scopes.append(pending ?? (false, "")); pending = nil
                case .close: _ = scopes.popLast()
                case .read(let words, let isBare):
                    let type = scopes.last { $0.type }?.name ?? "-"
                    guard !isBare || type == "HubState" || type == "FleetSummary" else { continue }
                    let member = scopes.last { !$0.type && !$0.name.isEmpty }?.name ?? "-"
                    found["\(file): \(type).\(member): \(words)", default: 0] += 1
                }
            }
        }
    }

    @Test func noViewAndNoRuleOfItsReadsAWholeListOfTheHistoryAtEachUpdate() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        var found: [String: Int] = [:]
        var files = 0
        for folder in ["Sources/Founderizer", "ios/Sources", "Sources/FleetCore"] {
            let all = try #require(FileManager.default.enumerator(at: app.appendingPathComponent(folder),
                                                                  includingPropertiesForKeys: nil))
            for case let file as URL in all where file.pathExtension == "swift" {
                files += 1
                let text = try String(contentsOf: file, encoding: .utf8)
                try Self.reads(of: text, file: file.lastPathComponent, into: &found)
            }
        }
        #expect(files > 450, "the apps' and FleetCore's folders were not read: \(files) files")
        let approved = Dictionary(uniqueKeysWithValues: Self.approved.map { ($0.read, $0.count) })
        let new = found.filter { approved[$0.key] != $0.value }.map { "\($0.key) (\($0.value))" }.sorted()
        #expect(new.isEmpty, """
            a read of a whole list of the history at each update: \(new.joined(separator: "; ")). Read the window \
            (`windowTasks`: every open task), one row (`task(id:)`, `hasTask(owner:)`, `subtasks(of:)` and their kin) or the \
            board's reading (`ClientStateDB.boardReading`)
            """)
        let gone = approved.keys.filter { found[$0] == nil }.sorted()
        #expect(gone.isEmpty, "an approval that no read needs any more: \(gone.joined(separator: "; "))")
    }
}
