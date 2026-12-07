import Foundation

/// **Per-task tokens by day/hour, agent, task and model** (`GET /ui/costs?by=day,agent,task,model` or
/// `by=day,task,model&agent=...`, owner feature `costs_by_task`): powers the shared agent task-cost drilldown modal
/// (opened from `Agents` and `Settings › Stats`), the agent's own `Tasks` table, and the `Cost` row in `TaskPanel`.
public struct TaskTokenSeries: Decodable, Sendable, Equatable {
    public struct Row: Decodable, Sendable, Equatable {
        /// A date (`2026-12-02`) or wall-clock hour (`2026-12-02T14:00`) of the fleet's time zone.
        public let day: String
        /// The agent's name (present for fleet-wide `by=day,agent,task,model` readings; nil for single-agent queries).
        public let agent: String?
        /// When a deleted agent left the team; nil for current team members.
        public let deleted: Double?
        /// The task id, or nil for owner chat and standing sessions outside any task.
        public let task: Int?
        /// The model as its runtime named it, `own/<model>` for a local model, or nil when unnamed.
        public let model: String?
        public let input: Int
        public let cache_read: Int
        public let cache_write: Int
        public let output: Int
        public let calls: Int
        /// List dollars of the group's priced tokens; nil when none has a price.
        public let cost: Double?

        public init(day: String, agent: String? = nil, deleted: Double? = nil, task: Int?, model: String?,
                    input: Int, cache_read: Int, cache_write: Int, output: Int, calls: Int, cost: Double?) {
            self.day = day; self.agent = agent; self.deleted = deleted; self.task = task; self.model = model
            self.input = input; self.cache_read = cache_read; self.cache_write = cache_write
            self.output = output; self.calls = calls; self.cost = cost
        }

        private enum CodingKeys: String, CodingKey {
            case day, hour, agent, deleted, task, model, input, cache_read, cache_write, output, calls, cost
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            day = try c.decodeIfPresent(String.self, forKey: .day) ?? c.decode(String.self, forKey: .hour)
            agent = try c.decodeIfPresent(String.self, forKey: .agent)
            deleted = try c.decodeIfPresent(Double.self, forKey: .deleted)
            task = try c.decodeIfPresent(Int.self, forKey: .task)
            model = try c.decodeIfPresent(String.self, forKey: .model)
            input = try c.decode(Int.self, forKey: .input)
            cache_read = try c.decode(Int.self, forKey: .cache_read)
            cache_write = try c.decode(Int.self, forKey: .cache_write)
            output = try c.decode(Int.self, forKey: .output)
            calls = try c.decode(Int.self, forKey: .calls)
            cost = try c.decodeIfPresent(Double.self, forKey: .cost)
        }
    }

    public let db: String
    public let by: [String]
    public let zone: String
    public let rows: [Row]

    public static let parts = ["day", "task", "model"]
    public static let hourlyParts = ["hour", "task", "model"]
    public static let fleetParts = ["day", "agent", "task", "model"]
    public static let fleetHourlyParts = ["hour", "agent", "task", "model"]
    public static let feature = "costs_by_task"
    public static let hourlyFeature = "costs_by_hour"

    public init(db: String, by: [String] = parts, zone: String, rows: [Row]) {
        self.db = db; self.by = by; self.zone = zone; self.rows = rows
    }

    /// The validated answer for `database`, dropping any row with negative counts, non-finite cost, or malformed date.
    public func checked(database: String) -> TaskTokenSeries? {
        validated(database: database, expectedParts: Self.parts, isValidBucket: TokenStats.isDate)
    }

    /// The validated answer for `by=hour,task,model`, keeping rows with valid counts and `YYYY-MM-DDTHH:00` hours.
    public func checkedHourly(database: String) -> TaskTokenSeries? {
        validated(database: database, expectedParts: Self.hourlyParts, isValidBucket: TokenStats.isHour)
    }

    /// The validated answer for fleet-wide `by=day,agent,task,model`.
    public func checkedFleet(database: String) -> TaskTokenSeries? {
        validated(database: database, expectedParts: Self.fleetParts, isValidBucket: TokenStats.isDate)
    }

    /// The validated answer for fleet-wide `by=hour,agent,task,model`.
    public func checkedFleetHourly(database: String) -> TaskTokenSeries? {
        validated(database: database, expectedParts: Self.fleetHourlyParts, isValidBucket: TokenStats.isHour)
    }

    private func validated(database: String, expectedParts: [String], isValidBucket: (String) -> Bool) -> TaskTokenSeries? {
        guard db == database, by == expectedParts, rows.count <= 1_000_000 else { return nil }
        let kept = rows.filter { row in
            row.input >= 0 && row.cache_read >= 0 && row.cache_write >= 0 && row.output >= 0 && row.calls >= 0
                && (row.cost.map { $0.isFinite && $0 >= 0 } ?? true)
                && isValidBucket(row.day)
        }
        return TaskTokenSeries(db: db, by: by, zone: zone, rows: kept)
    }
}

/// **Summed tokens, calls, list price, and models for one task, job, or standing bucket.**
public struct TaskCostTotals: Sendable, Equatable {
    private struct Spend: Sendable, Equatable {
        var cost: Double
        var tokens: Int
    }

    public var input = 0
    public var cacheRead = 0
    public var cacheWrite = 0
    public var output = 0
    public var calls = 0
    public var cost: Double?
    private var modelSpend: [String: Spend] = [:]

    public init() {}

    public init(input: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, output: Int = 0, calls: Int = 0,
                cost: Double? = nil, models: [String] = []) {
        self.input = input; self.cacheRead = cacheRead; self.cacheWrite = cacheWrite; self.output = output
        self.calls = calls; self.cost = cost
        for name in models where !name.isEmpty {
            modelSpend[name] = Spend(cost: cost ?? 0, tokens: input + cacheRead + cacheWrite + output)
        }
    }

    public var tokens: Int { input + cacheRead + cacheWrite + output }
    public var isEmpty: Bool { tokens == 0 && calls == 0 && cost == nil }

    /// Distinct model names ordered by highest list-price spend, then tokens, then name.
    public var models: [String] {
        modelSpend.sorted { a, b in
            if a.value.cost != b.value.cost { return a.value.cost > b.value.cost }
            if a.value.tokens != b.value.tokens { return a.value.tokens > b.value.tokens }
            return a.key < b.key
        }.map(\.key)
    }

    public mutating func add(_ row: TaskTokenSeries.Row) {
        input += row.input
        cacheRead += row.cache_read
        cacheWrite += row.cache_write
        output += row.output
        calls += row.calls
        if let more = row.cost { cost = (cost ?? 0) + more }
        if let model = row.model, !model.isEmpty {
            let rowTokens = row.input + row.cache_read + row.cache_write + row.output
            let prev = modelSpend[model] ?? Spend(cost: 0, tokens: 0)
            modelSpend[model] = Spend(cost: prev.cost + (row.cost ?? 0), tokens: prev.tokens + rowTokens)
        }
    }

    public mutating func add(_ other: TaskCostTotals) {
        input += other.input
        cacheRead += other.cacheRead
        cacheWrite += other.cacheWrite
        output += other.output
        calls += other.calls
        if let more = other.cost { cost = (cost ?? 0) + more }
        for (model, val) in other.modelSpend {
            let prev = modelSpend[model] ?? Spend(cost: 0, tokens: 0)
            modelSpend[model] = Spend(cost: prev.cost + val.cost, tokens: prev.tokens + val.tokens)
        }
    }

    /// Multi-line hover breakdown: Input, Cache read, Cache write, Output, and model(s).
    public func breakdownWords(in locale: Locale = TokenFormat.language) -> String {
        var lines = [
            String(l10n: "Input: \(TokenFormat.tokens(input, in: locale))"),
            String(l10n: "Cache read: \(TokenFormat.tokens(cacheRead, in: locale))"),
            String(l10n: "Cache write: \(TokenFormat.tokens(cacheWrite, in: locale))"),
            String(l10n: "Output: \(TokenFormat.tokens(output, in: locale))")
        ]
        if !models.isEmpty { lines.append(models.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }
}

/// **Per-task and standing spend within a set of days or hours**:
/// - `byTask` + `standing` == `total` for the focused agent (or all rows when `agent == nil`).
/// - `allTasks` holds every task's spend across the whole fleet (so delegated worker subtasks inside a lead's job
///   always show their real tokens, calls, and list price instead of dashes).
public struct TaskCostBreakdown: Sendable, Equatable {
    public let days: [String]
    public let byTask: [Int: TaskCostTotals]
    public let allTasks: [Int: TaskCostTotals]
    public let standing: TaskCostTotals
    public let total: TaskCostTotals

    public init(series: TaskTokenSeries, days: [String], agent: String? = nil) {
        let shown = Set(days)
        self.days = days
        var ownTasks: [Int: TaskCostTotals] = [:]
        var fleetTasks: [Int: TaskCostTotals] = [:]
        var standing = TaskCostTotals()
        var total = TaskCostTotals()
        for row in series.rows where shown.contains(row.day) {
            if let id = row.task {
                fleetTasks[id, default: TaskCostTotals()].add(row)
            }
            if let agent {
                guard row.agent == agent && row.deleted == nil else { continue }
            }
            total.add(row)
            if let id = row.task {
                ownTasks[id, default: TaskCostTotals()].add(row)
            } else {
                standing.add(row)
            }
        }
        self.byTask = ownTasks
        self.allTasks = fleetTasks
        self.standing = standing
        self.total = total
    }

    /// Summed totals for one task across every day held in `series` (for `TaskPanel`).
    public static func taskLifetime(_ id: Int, in series: TaskTokenSeries) -> TaskCostTotals {
        var totals = TaskCostTotals()
        for row in series.rows where row.task == id { totals.add(row) }
        return totals
    }
}

/// **Completion duration for finished tasks/jobs, and live elapsed duration for open work.**
public enum TaskDuration {
    public struct Measure: Sendable, Equatable {
        public let seconds: Double
        public let text: String
        public let live: Bool
        public let started: Double
        public let ended: Double?
    }

    /// Compact elapsed duration: `42s`, `18m 40s`, `1h 12m`, `2d 3h`.
    public static func format(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        if total < 60 { return total == 0 ? "<1s" : "\(total)s" }
        let minutes = total / 60, remSec = total % 60
        if minutes < 60 { return remSec == 0 ? "\(minutes)m" : "\(minutes)m \(remSec)s" }
        let hours = minutes / 60, remMin = minutes % 60
        if hours < 24 { return remMin == 0 ? "\(hours)h" : "\(hours)h \(remMin)m" }
        let days = hours / 24, remHours = hours % 24
        return remHours == 0 ? "\(days)d" : "\(days)d \(remHours)h"
    }

    public static func of(_ task: FleetTask, now: Double) -> Measure {
        let start = task.started ?? task.created
        if task.isTerminal {
            let end = max(start, task.delivered ?? task.last_activity ?? task.checked_at ?? start)
            let secs = max(0, end - start)
            return Measure(seconds: secs, text: format(secs), live: false, started: start, ended: end)
        }
        let secs = max(0, now - start)
        let live = task.state == "working" && task.parked_until == nil
        return Measure(seconds: secs, text: activityFor(start, now: now), live: live, started: start, ended: nil)
    }

    public static func of(_ job: Job, now: Double) -> Measure {
        if job.isOver {
            let start = job.tasks.compactMap(\.started).min() ?? job.began
            let end = max(start, job.endedAt)
            let secs = max(0, end - start)
            return Measure(seconds: secs, text: format(secs), live: false, started: start, ended: end)
        }
        let start = job.columnSince
        let secs = max(0, now - start)
        return Measure(seconds: secs, text: activityFor(start, now: now), live: job.column == .inProgress,
                       started: start, ended: nil)
    }
}

/// **Rows, filtering, and sorting shared by `AgentTasksModal` and `AgentTasksPage`.**
public enum AgentTaskTable {
    public enum SortColumn: String, CaseIterable, Sendable, Hashable {
        case took, when, tokens, calls, cost
    }

    public enum StatusFilter: String, CaseIterable, Identifiable, Sendable, Hashable {
        case all, open, done, failed
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .all: String(l10n: "All statuses")
            case .open: String(l10n: "Working & waiting")
            case .done: String(l10n: "Done")
            case .failed: String(l10n: "Failed")
            }
        }
    }

    /// One child task row inside an expanded multi-task job.
    public struct SubtaskRow: Identifiable, Sendable {
        public let id: Int
        public let owner: String
        public let task: FleetTask
        public let title: String
        public let symbol: String
        public let tint: FleetTask.MarkTint
        public let statusWords: String
        public let duration: TaskDuration.Measure
        public let whenTime: Double
        public let totals: TaskCostTotals
        public let failedWords: String?
    }

    /// One top-level row: a multi-task job (expandable), a single-task job (flat), or a fallback task id with spend.
    public struct Entry: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let job: Job?
        public let task: FleetTask?
        public let subtasks: [SubtaskRow]
        public let column: ActivityColumn
        public let isFailed: Bool
        public let symbol: String
        public let tint: FleetTask.MarkTint
        public let statusWords: String
        public let needsWords: String?
        public let failedWords: String?
        public let duration: TaskDuration.Measure?
        public let whenTime: Double?
        public let totals: TaskCostTotals
        /// The agent's own spend in this row: `totals` without the spend of its workers' tasks that a job row of the
        /// `Tasks` tab adds (`includeJobSubtaskSpend`). The tab's strip sums these, so its list price is the agent's own
        /// task spend, and a worker's spend counts on the worker's page alone.
        public let ownTotals: TaskCostTotals

        public var taskCount: Int { subtasks.isEmpty ? 1 : subtasks.count }
        public var isExpandable: Bool { subtasks.count > 1 }
    }

    /// Builds the agent's table rows for `periodDays`, combining `HubState.jobs(of: agent)` with `breakdown`.
    /// When `includeOrphanSpend` is true (the drilldown modal), any task id with spend in `breakdown` that is not
    /// represented by a job in `state` still appears as a fallback row so all rows + `standing` add up to `total`.
    /// When `includeJobSubtaskSpend` is true (the agent's `Tasks` tab), each multi-task job's top-level totals sum
    /// every task in the job across all delegated agents (`breakdown.allTasks`), matching the expanded subtask rows.
    /// Expanded subtask rows always show their own task's actual spend (`breakdown.allTasks[t.id]`).
    /// `cache`: the cache of `state`, a reading of the store. The rows then read the board's reading of `agent`
    /// (`ClientStateDB.boardReading`, R24b): every task but the routine results, and of those the ones that a task links
    /// to or that wait for him, the agent's own of the period and each one with spend in `breakdown`. Each other task is
    /// a job of its own that ended, waits for nothing and has no spend, of another agent or before the period, which no
    /// row shows. Never the whole history, which `jobs(of:)` and `ownerWaits` read at each update of the hub while the
    /// table showed. nil, or no board's reading of `state`: `state` itself.
    public static func entries(
        agent: String,
        state: HubState?,
        cache: ClientStateDB? = nil,
        breakdown: TaskCostBreakdown?,
        periodDays: Int,
        status: StatusFilter = .all,
        sort: SortColumn,
        ascending: Bool,
        includeOrphanSpend: Bool,
        includeJobSubtaskSpend: Bool = false,
        zone: TimeZone = .current,
        now: Double
    ) -> [Entry] {
        let cutoff: Double
        if periodDays <= 1 {
            cutoff = now - 86_400
        } else {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let today = calendar.startOfDay(for: Date(timeIntervalSince1970: now))
            cutoff = calendar.date(byAdding: .day, value: -(periodDays - 1), to: today)?.timeIntervalSince1970
                ?? (now - Double(periodDays) * 86_400)
        }

        let byTask = breakdown?.byTask ?? [:]
        let allTasks = breakdown?.allTasks ?? byTask
        var coveredTasks: Set<Int> = []
        var rows: [Entry] = []

        if let whole = state {
            // A second early: the cache reads the cutoff from its text, and a routine result before it is in no row.
            let state = (try? cache?.boardReading(whole, since: cutoff - 1, agent: agent, includeFolded: true,
                                                  including: Set(byTask.keys)))?.state ?? whole
            let jobs = state.jobs(of: agent)
            let waits = state.ownerWaits
            // Pre-index holds, limits, and unknown outcomes once so per-subtask mark/tint lookups are O(1).
            let holdsByTask = Dictionary(grouping: (state.holds ?? []).filter { $0.state != "released" }, by: \.task)
            let limitedTasks = state.limitedTasks
            let unknownOutcomeTasks = Set((state.outcomes ?? []).filter { $0.state == "unknown" }.map(\.task))

            func taskMarkAndTint(_ t: FleetTask) -> (symbol: String, words: String, tint: FleetTask.MarkTint) {
                let tHolds = holdsByTask[t.id] ?? []
                let tLimited = limitedTasks.contains(t.id)
                let tUnknown = unknownOutcomeTasks.contains(t.id) && state.outcomeUnknown(of: t)
                let mark = t.mark(holds: tHolds, limited: tLimited, outcomeUnknown: tUnknown)
                let tint: FleetTask.MarkTint = if tUnknown { .attention }
                    else if tHolds.isEmpty, t.isTerminal {
                        t.accepted == 1 && t.state == "completed" ? .checked : t.failedResult != nil ? .failed : .quiet
                    } else {
                        mark.inWork ? .work : mark.attention ? .attention : .quiet
                    }
                return (mark.symbol, mark.words, tint)
            }

            for job in jobs {
                let ownSpendIds = job.tasks.compactMap { $0.owner == agent ? $0.id : nil }
                var ownTotals = TaskCostTotals()
                for tid in ownSpendIds {
                    if let t = byTask[tid] { ownTotals.add(t) }
                }
                var jobTotals = ownTotals
                if includeJobSubtaskSpend {
                    jobTotals = TaskCostTotals()
                    for task in job.tasks {
                        if let t = allTasks[task.id] { jobTotals.add(t) }
                    }
                }
                let inPeriod = !job.isOver || job.activityTime >= cutoff || job.wait != nil || !jobTotals.isEmpty
                guard inPeriod else { continue }
                coveredTasks.formUnion(ownSpendIds)

                let lines = job.lines
                let subtasks: [SubtaskRow] = lines.count > 1 ? lines.map { t in
                    let mt = taskMarkAndTint(t)
                    let totals = allTasks[t.id] ?? TaskCostTotals()
                    return SubtaskRow(
                        id: t.id, owner: t.owner, task: t, title: t.title, symbol: mt.symbol, tint: mt.tint,
                        statusWords: mt.words, duration: TaskDuration.of(t, now: now),
                        whenTime: t.activityTime, totals: totals, failedWords: t.failedResult
                    )
                } : []

                let lead = job.lead
                let (symbol, tint, statusWords) = jobMark(job: job, lead: lead, waits: waits,
                                                          markOf: taskMarkAndTint)
                let needsWords: String? = job.wait.map { wait in
                    if case .request(_, let title) = wait { return String(l10n: "Needs you: \(title)") }
                    return wait.words
                }
                let failedWords = job.isOver ? job.failed?.failedResult : nil
                let isFailed = job.isOver && job.failed != nil

                rows.append(Entry(
                    id: job.id,
                    title: job.title,
                    job: job,
                    task: lines.count == 1 ? lines.first : lead,
                    subtasks: subtasks,
                    column: job.column,
                    isFailed: isFailed,
                    symbol: symbol,
                    tint: tint,
                    statusWords: statusWords,
                    needsWords: needsWords,
                    failedWords: failedWords,
                    duration: TaskDuration.of(job, now: now),
                    whenTime: job.isOver ? job.endedAt : job.activityTime,
                    totals: jobTotals,
                    ownTotals: ownTotals
                ))
            }
        }

        if includeOrphanSpend {
            for (tid, totals) in byTask where !coveredTasks.contains(tid) {
                rows.append(Entry(
                    id: "task-\(tid)",
                    title: String(l10n: "Task #\(tid)"),
                    job: nil,
                    task: nil,
                    subtasks: [],
                    column: .done,
                    isFailed: false,
                    symbol: "checkmark.circle",
                    tint: .quiet,
                    statusWords: String(l10n: "Done"),
                    needsWords: nil,
                    failedWords: nil,
                    duration: nil,
                    whenTime: nil,
                    totals: totals,
                    ownTotals: totals
                ))
            }
        }

        return Self.sort(Self.filter(rows, status: status), by: sort, ascending: ascending)
    }

    /// In-memory status filter over already-computed entries (instant, zero SQLite/job work).
    public static func filter(_ entries: [Entry], status: StatusFilter) -> [Entry] {
        switch status {
        case .all: entries
        case .open: entries.filter { $0.column != .done }
        case .done: entries.filter { $0.column == .done && !$0.isFailed }
        case .failed: entries.filter(\.isFailed)
        }
    }

    /// In-memory sort over already-computed entries (instant, zero SQLite/job work).
    public static func sort(_ entries: [Entry], by col: SortColumn, ascending: Bool) -> [Entry] {
        entries.sorted { a, b in compare(a, b, by: col, ascending: ascending) }
    }

    private static func jobMark(job: Job, lead: FleetTask?, waits: [Int: OwnerWait],
                                markOf: (FleetTask) -> (symbol: String, words: String, tint: FleetTask.MarkTint))
        -> (String, FleetTask.MarkTint, String) {
        if job.wait != nil {
            return ("hand.raised.fill", .attention, job.wait?.words ?? String(l10n: "Needs you"))
        }
        if job.column == .inProgress {
            return ("arrow.trianglehead.2.clockwise", .work, String(l10n: "Working"))
        }
        if job.isOver {
            if let failed = job.failed {
                return ("xmark.circle.fill", .failed, failed.failedResult ?? String(l10n: "Failed"))
            }
            if job.canceled {
                return ("minus.circle", .quiet, String(l10n: "Canceled"))
            }
            return ("checkmark.circle.fill", .checked, String(l10n: "Done"))
        }
        if let lead {
            let mt = markOf(lead)
            let tint: FleetTask.MarkTint = waits[lead.id] != nil ? .attention : mt.tint
            return (mt.symbol, tint, mt.words)
        }
        return ("clock", .quiet, String(l10n: "Waiting"))
    }

    private static func compare(_ a: Entry, _ b: Entry, by col: SortColumn, ascending: Bool) -> Bool {
        let dir: (Double, Double) -> Bool = ascending ? (<) : (>)
        switch col {
        case .cost:
            switch (a.totals.cost, b.totals.cost) {
            case let (x?, y?) where x != y: return dir(x, y)
            case (_?, nil): return !ascending
            case (nil, _?): return ascending
            default:
                if a.totals.tokens != b.totals.tokens { return dir(Double(a.totals.tokens), Double(b.totals.tokens)) }
            }
        case .tokens:
            if a.totals.tokens != b.totals.tokens { return dir(Double(a.totals.tokens), Double(b.totals.tokens)) }
        case .calls:
            if a.totals.calls != b.totals.calls { return dir(Double(a.totals.calls), Double(b.totals.calls)) }
        case .took:
            let sa = a.duration?.seconds ?? -1, sb = b.duration?.seconds ?? -1
            if sa != sb { return dir(sa, sb) }
        case .when:
            let wa = a.whenTime ?? -1, wb = b.whenTime ?? -1
            if wa != wb { return dir(wa, wb) }
        }
        // Stable tiebreaker: newest first, then id
        let wa = a.whenTime ?? -1, wb = b.whenTime ?? -1
        if wa != wb { return wa > wb }
        return a.id < b.id
    }
}
