import FleetCore
import SwiftUI

/// **Identifies the shared agent task-cost drilldown modal** (`FleetStore.agentTasks`, `AgentTasksModal`), opened by
/// clicking an agent row on either `Agents` or `Settings › Stats`.
struct AgentTasksCard: Identifiable, Equatable {
    let agent: String
    let initialPeriod: Int
    var id: String { agent }
}

/// **Shared fleet-wide task token reader** (`GET /ui/costs?by=day,agent,task,model` for 90 days and
/// `by=hour,agent,task,model` for the rolling 24-hour window), prefetched in `PagePrefetch.fleet` and cached in
/// `FleetStore` under `costs.tasks.fleet` and `costs.tasks.fleet.24h`. Sharing one fleet-wide reading means:
/// 1. Every delegated worker subtask inside a lead's multi-task job shows its actual tokens, calls, and list price.
/// 2. Opening any agent's drilldown modal, `Agent › Tasks`, or `TaskPanel` draws on its first frame with zero wait.
enum AgentTaskCostsReader {
    static let fleetName = "costs.tasks.fleet"
    static let fleetHourlyName = "costs.tasks.fleet.24h"
    static func name(for agent: String) -> String { "costs.tasks.\(agent)" }
    static func hourlyName(for agent: String) -> String { "costs.tasks.24h.\(agent)" }

    /// **How old the fleet's cost reading may be before an open task's card reads it again** (`TaskPanel`, which looks
    /// when it opens and then every minute): the cost pages' own poll reads every 60 seconds (`poll`). A test sets it to
    /// zero, so that a reading kept a moment ago counts as old.
    @MainActor static var panelAge: Duration = .seconds(60)

    /// A task's card reads the costs again: the store holds no reading of them, or one older than `panelAge`.
    @MainActor static func panelReadsAgain(store: FleetStore) -> Bool {
        store.readingKept(fleetName).map { ContinuousClock.now - $0 >= panelAge } ?? true
    }

    /// Prefetched before any agent modal, Agent › Tasks, or TaskPanel opens (`PagePrefetch.fleet`).
    static let prefetch = PagePrefetch(fleetName, feature: TaskTokenSeries.feature) {
        try await HubClient().fleetTaskTokenSeries(hub: $0, database: $1, from: StatsPage.from(zone: .current))
    }

    /// Prefetched rolling 24-hour hourly fleet task series (`PagePrefetch.fleet`).
    static let hourlyPrefetch = PagePrefetch(fleetHourlyName, feature: TaskTokenSeries.hourlyFeature) {
        try await HubClient().hourlyFleetTaskTokenSeries(hub: $0, database: $1, from: StatsPage.from24h(zone: .current))
    }

    /// Fetches the fleet-wide last 90 days once (if the hub offers `costs_by_task` and the store has a fresh state).
    @MainActor static func readFleetOnce(store: FleetStore) async throws -> TaskTokenSeries? {
        guard store.state?.ui_features?.contains(TaskTokenSeries.feature) == true,
              store.isFresh, let database = store.state?.db else { return nil }
        let hub = store.hub
        let asked = (store.reading(fleetName) as TaskTokenSeries?)?.zone ?? TimeZone.current.identifier
        let answer = try await HubClient().fleetTaskTokenSeries(
            hub: hub, database: database,
            from: StatsPage.from(zone: TimeZone(identifier: asked) ?? .current)
        )
        guard !Task.isCancelled else { return nil }
        guard store.hub == hub, store.state?.db == database else { return nil }
        store.keep(answer, as: fleetName)
        if answer.zone != asked && TimeZone(identifier: answer.zone) != nil {
            let aligned = try await HubClient().fleetTaskTokenSeries(
                hub: hub, database: database,
                from: StatsPage.from(zone: TimeZone(identifier: answer.zone) ?? .current)
            )
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return nil }
            store.keep(aligned, as: fleetName)
            return aligned
        }
        return answer
    }

    /// Fetches the rolling 24-hour fleet-wide hourly series once (when the hub offers `costs_by_task` & `costs_by_hour`).
    @MainActor static func readFleetHourlyOnce(store: FleetStore,
                                               zoneIdentifier: String? = nil) async throws -> TaskTokenSeries? {
        let features = store.state?.ui_features ?? []
        guard features.contains(TaskTokenSeries.feature),
              features.contains(TaskTokenSeries.hourlyFeature),
              store.isFresh, let database = store.state?.db else { return nil }
        let hub = store.hub
        let asked = zoneIdentifier
            ?? (store.reading(fleetHourlyName) as TaskTokenSeries?)?.zone
            ?? (store.reading(fleetName) as TaskTokenSeries?)?.zone
            ?? TimeZone.current.identifier
        let answer = try await HubClient().hourlyFleetTaskTokenSeries(
            hub: hub, database: database,
            from: StatsPage.from24h(zone: TimeZone(identifier: asked) ?? .current)
        )
        guard !Task.isCancelled else { return nil }
        guard store.hub == hub, store.state?.db == database else { return nil }
        store.keep(answer, as: fleetHourlyName)
        if answer.zone != asked && TimeZone(identifier: answer.zone) != nil {
            let aligned = try await HubClient().hourlyFleetTaskTokenSeries(
                hub: hub, database: database,
                from: StatsPage.from24h(zone: TimeZone(identifier: answer.zone) ?? .current)
            )
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return nil }
            store.keep(aligned, as: fleetHourlyName)
            return aligned
        }
        return answer
    }

    /// Polls every minute while an agent task-cost view is open (matching `StatsPage.poll`).
    @MainActor static func poll(store: FleetStore, onResult: @escaping @MainActor (String?) -> Void) async {
        let clock = ContinuousClock()
        while !Task.isCancelled {
            var wait: Double = 60
            if store.state?.ui_features?.contains(TaskTokenSeries.feature) == true,
               store.isFresh, store.state?.db != nil {
                do {
                    let daily = try await readFleetOnce(store: store)
                    guard !Task.isCancelled else { return }
                    _ = try await readFleetHourlyOnce(store: store, zoneIdentifier: daily?.zone)
                    guard !Task.isCancelled else { return }
                    onResult(nil)
                } catch {
                    guard !Task.isCancelled else { return }
                    onResult(HubError.said(error) ?? String(l10n: "The task costs could not be read."))
                }
            } else {
                wait = 3
            }
            do { try await clock.sleep(for: .seconds(wait)) } catch { return }
        }
    }
}

// MARK: - Pre-formatted virtualized row models (built off the main thread)

/// Fixed column widths shared by the header and every virtualized row so columns align cleanly without SwiftUI `Grid`.
private enum TaskTableMetrics {
    static let columnSpacing: CGFloat = 12
    static let tookWidth: CGFloat = 68
    static let whenWidth: CGFloat = 78
    static let tokensWidth: CGFloat = 64
    static let callsWidth: CGFloat = 52
    static let costWidth: CGFloat = 82
}

/// Fast thread-safe timestamp formatter used when pre-formatting task table tooltips off the main thread.
private final class FastDateFormat: @unchecked Sendable {
    static let shared = FastDateFormat()
    private let lock = NSLock()
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    func string(from timestamp: Double) -> String {
        let date = Date(timeIntervalSince1970: timestamp)
        return lock.withLock { formatter.string(from: date) }
    }
}

/// Pre-formatted top-level row (zero formatting or store reads during SwiftUI layout/scrolling).
struct EntryDisplay: Sendable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let tint: FleetTask.MarkTint
    let statusWords: String
    let needsWords: String?
    let failedWords: String?
    let isExpandable: Bool
    let isExpanded: Bool
    let taskCount: Int
    let tookText: String
    let tookLive: Bool
    let tookHelp: String
    let whenText: String
    let whenHelp: String
    let tokensText: String
    let tokensMuted: Bool
    let tokensHelp: String
    let callsText: String
    let costText: String
    let costMuted: Bool
    let costHelp: String
    let place: DetailPlace?

    func withExpanded(_ expanded: Bool) -> EntryDisplay {
        EntryDisplay(
            id: id, title: title, symbol: symbol, tint: tint, statusWords: statusWords,
            needsWords: needsWords, failedWords: failedWords, isExpandable: isExpandable,
            isExpanded: expanded, taskCount: taskCount, tookText: tookText, tookLive: tookLive,
            tookHelp: tookHelp, whenText: whenText, whenHelp: whenHelp, tokensText: tokensText,
            tokensMuted: tokensMuted, tokensHelp: tokensHelp, callsText: callsText,
            costText: costText, costMuted: costMuted, costHelp: costHelp, place: place
        )
    }
}

/// Pre-formatted subtask row inside an expanded multi-task job.
struct SubtaskDisplay: Sendable, Equatable {
    let id: Int
    let title: String
    let symbol: String
    let tint: FleetTask.MarkTint
    let statusWords: String
    let failedWords: String?
    let tookText: String
    let tookLive: Bool
    let tookHelp: String
    let whenText: String
    let whenHelp: String
    let tokensText: String
    let tokensMuted: Bool
    let tokensHelp: String
    let callsText: String
    let costText: String
    let costMuted: Bool
    let costHelp: String
}

/// Pre-formatted `Chat & standing` reconciliation row at the bottom of the modal table.
struct StandingDisplay: Sendable, Equatable {
    let subtitle: String
    let periodLabel: String
    let tokensText: String
    let tokensHelp: String
    let callsText: String
    let costText: String
    let costHelp: String
}

/// Flat union of all rows rendered inside `LazyVStack(spacing: 0)` for O(1) virtualized scrolling and instant expansion.
enum TaskTableRow: Identifiable, Equatable, Sendable {
    case entry(EntryDisplay)
    case subtask(SubtaskDisplay)
    case standing(StandingDisplay)

    var id: String {
        switch self {
        case .entry(let e): "e:\(e.id)"
        case .subtask(let s): "s:\(s.id)"
        case .standing: "standing"
        }
    }
}

/// One pre-computed, pre-formatted entry kept in memory so status filtering, sorting, and expanding take microseconds.
struct PreparedEntry: Sendable {
    let entry: AgentTaskTable.Entry
    let display: EntryDisplay
    let subtasks: [SubtaskDisplay]
}

/// Background-built snapshot for one `(agent, period, state, series)` combination.
struct PreparedTable: Sendable {
    let entries: [PreparedEntry]
    let standingTotals: TaskCostTotals?
    let standingHasRows: StandingDisplay?
    let standingNoRows: StandingDisplay?
    let summaryTotal: TaskCostTotals
    let hasCosts: Bool

    static func build(
        agent: String,
        state: HubState?,
        cache: ClientStateDB?,
        dailySeries: TaskTokenSeries?,
        hourlySeries: TaskTokenSeries?,
        period: Int,
        includeOrphanSpend: Bool,
        includeJobSubtaskSpend: Bool,
        now: Double
    ) -> PreparedTable {
        let activeHourly = period == 1 ? hourlySeries : nil
        let activeSeries = activeHourly ?? dailySeries
        let activeZone = activeSeries.flatMap { TimeZone(identifier: $0.zone) } ?? .current
        let buckets = activeHourly != nil
            ? TokenStats.hours(count: 24, at: now, zone: activeZone)
            : TokenStats.days(count: period, at: now, zone: activeZone)
        let breakdown: TaskCostBreakdown? = activeSeries.map { series in
            let isFleet = series.by.contains("agent")
            return TaskCostBreakdown(series: series, days: buckets, agent: isFleet ? agent : nil)
        }
        let entries = AgentTaskTable.entries(
            agent: agent, state: state, cache: cache, breakdown: breakdown, periodDays: period,
            status: .all, sort: .when, ascending: false,
            includeOrphanSpend: includeOrphanSpend, includeJobSubtaskSpend: includeJobSubtaskSpend,
            zone: activeZone, now: now
        )
        let hasCosts = breakdown != nil
        let locale = TokenFormat.language
        let calendar = Calendar.current

        let prepared = entries.map { entry -> PreparedEntry in
            let place: DetailPlace? = if let job = entry.job {
                job.detail(board: agent)
            } else if let task = entry.task {
                .task(task.id)
            } else {
                nil
            }
            let display = formatEntry(entry, hasCosts: hasCosts, now: now, place: place,
                                      calendar: calendar, locale: locale)
            let subtasks = entry.subtasks.map { sub in
                formatSubtask(sub, agent: agent, hasCosts: hasCosts, now: now,
                              calendar: calendar, locale: locale)
            }
            return PreparedEntry(entry: entry, display: display, subtasks: subtasks)
        }

        let standing = breakdown?.standing
        let periodLabel = period == 1 ? String(l10n: "24h") : String(l10n: "\(period)d")
        let standingHasRows = standing.map {
            formatStanding($0, subtitle: String(l10n: "Owner chat and standing sessions outside tasks"),
                           periodLabel: periodLabel, hasCosts: hasCosts, locale: locale)
        }
        let standingNoRows = standing.map {
            formatStanding($0, subtitle: String(l10n: "Owner chat and standing sessions (no tasks in this period)"),
                           periodLabel: periodLabel, hasCosts: hasCosts, locale: locale)
        }

        return PreparedTable(
            entries: prepared,
            standingTotals: standing,
            standingHasRows: standingHasRows,
            standingNoRows: standingNoRows,
            summaryTotal: breakdown?.total ?? TaskCostTotals(),
            hasCosts: hasCosts
        )
    }

    func visible(
        status: AgentTaskTable.StatusFilter,
        sort: AgentTaskTable.SortColumn,
        ascending: Bool,
        expanded: Set<String>,
        includeStanding: Bool
    ) -> (rows: [TaskTableRow], taskCount: Int, filteredTotals: TaskCostTotals) {
        let filtered: [PreparedEntry] = switch status {
        case .all: entries
        case .open: entries.filter { $0.entry.column != .done }
        case .done: entries.filter { $0.entry.column == .done && !$0.entry.isFailed }
        case .failed: entries.filter { $0.entry.isFailed }
        }
        let sorted = Self.sortPrepared(filtered, by: sort, ascending: ascending)

        var rows: [TaskTableRow] = []
        rows.reserveCapacity(sorted.count + 8)
        var taskCount = 0
        var totals = TaskCostTotals()
        for item in sorted {
            taskCount += item.entry.taskCount
            // the agent's own spend (`Entry.ownTotals`): a job row of the Tasks tab also shows its workers' spend, and
            // a strip of those rows gave a lead its workers' spend too, which also counted on each worker's page
            totals.add(item.entry.ownTotals)
            let isOpen = item.display.isExpandable && expanded.contains(item.display.id)
            rows.append(.entry(isOpen ? item.display.withExpanded(true) : item.display))
            if isOpen {
                for sub in item.subtasks {
                    rows.append(.subtask(sub))
                }
            }
        }
        let showStanding = includeStanding && hasCosts
            && ((standingTotals?.isEmpty == false) || sorted.isEmpty)
        if showStanding, let standingDisplay = sorted.isEmpty ? standingNoRows : standingHasRows {
            rows.append(.standing(standingDisplay))
        }
        return (rows, taskCount, totals)
    }

    private static func sortPrepared(_ items: [PreparedEntry], by col: AgentTaskTable.SortColumn,
                                     ascending: Bool) -> [PreparedEntry] {
        let dir: (Double, Double) -> Bool = ascending ? (<) : (>)
        return items.sorted { lhs, rhs in
            let a = lhs.entry, b = rhs.entry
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
            let wa = a.whenTime ?? -1, wb = b.whenTime ?? -1
            if wa != wb { return wa > wb }
            return a.id < b.id
        }
    }

    private static func durationHelp(_ m: TaskDuration.Measure) -> String {
        let start = String(l10n: "Started \(FastDateFormat.shared.string(from: m.started))")
        if let end = m.ended {
            return "\(start)\n\(String(l10n: "Finished \(FastDateFormat.shared.string(from: end))"))"
        }
        return start
    }

    private static func formatEntry(_ entry: AgentTaskTable.Entry, hasCosts: Bool, now: Double,
                                    place: DetailPlace?, calendar: Calendar, locale: Locale) -> EntryDisplay {
        let hasTokens = hasCosts && entry.totals.tokens > 0
        let hasCalls = hasCosts && (entry.totals.calls > 0 || entry.totals.tokens > 0)
        let breakdownText = hasTokens ? entry.totals.breakdownWords(in: locale) : ""
        let costHelpText = hasCosts && !entry.totals.models.isEmpty ? breakdownText : ""
        return EntryDisplay(
            id: entry.id,
            title: entry.title,
            symbol: entry.symbol,
            tint: entry.tint,
            statusWords: entry.statusWords,
            needsWords: entry.needsWords,
            failedWords: entry.failedWords,
            isExpandable: entry.isExpandable,
            isExpanded: false,
            taskCount: entry.taskCount,
            tookText: entry.duration?.text ?? "–",
            tookLive: entry.duration?.live ?? false,
            tookHelp: entry.duration.map(durationHelp) ?? "",
            whenText: entry.whenTime.map { activityAge($0, now: now, calendar: calendar, locale: locale) } ?? "–",
            whenHelp: entry.whenTime.map { FastDateFormat.shared.string(from: $0) } ?? "",
            tokensText: hasTokens ? TokenFormat.tokens(entry.totals.tokens, in: locale) : "—",
            tokensMuted: !hasTokens,
            tokensHelp: breakdownText,
            callsText: hasCalls ? TokenFormat.count(entry.totals.calls, in: locale) : "—",
            costText: hasCosts ? TokenFormat.money(entry.totals.cost, cents: true, in: locale) : "—",
            costMuted: !hasCosts || entry.totals.cost == nil,
            costHelp: costHelpText,
            place: place
        )
    }

    private static func formatSubtask(_ sub: AgentTaskTable.SubtaskRow, agent: String, hasCosts: Bool, now: Double,
                                      calendar: Calendar, locale: Locale) -> SubtaskDisplay {
        let hasTokens = hasCosts && sub.totals.tokens > 0
        let hasCalls = hasCosts && (sub.totals.calls > 0 || sub.totals.tokens > 0)
        var breakdownText = hasTokens ? sub.totals.breakdownWords(in: locale) : ""
        if !breakdownText.isEmpty && sub.owner != agent {
            breakdownText = "\(sub.owner.agentLabel)\n\(breakdownText)"
        }
        let costHelpText = hasCosts && !sub.totals.models.isEmpty ? breakdownText : ""
        return SubtaskDisplay(
            id: sub.id,
            title: sub.title,
            symbol: sub.symbol,
            tint: sub.tint,
            statusWords: sub.statusWords,
            failedWords: sub.failedWords,
            tookText: sub.duration.text,
            tookLive: sub.duration.live,
            tookHelp: durationHelp(sub.duration),
            whenText: activityAge(sub.whenTime, now: now, calendar: calendar, locale: locale),
            whenHelp: FastDateFormat.shared.string(from: sub.whenTime),
            tokensText: hasTokens ? TokenFormat.tokens(sub.totals.tokens, in: locale) : "—",
            tokensMuted: !hasTokens,
            tokensHelp: breakdownText,
            callsText: hasCalls ? TokenFormat.count(sub.totals.calls, in: locale) : "—",
            costText: hasCosts ? TokenFormat.money(sub.totals.cost, cents: true, in: locale) : "—",
            costMuted: !hasCosts || sub.totals.cost == nil,
            costHelp: costHelpText
        )
    }

    private static func formatStanding(_ totals: TaskCostTotals, subtitle: String, periodLabel: String,
                                       hasCosts: Bool, locale: Locale) -> StandingDisplay {
        let hasTokens = hasCosts && totals.tokens > 0
        let hasCalls = hasCosts && (totals.calls > 0 || totals.tokens > 0)
        let breakdownText = hasTokens ? totals.breakdownWords(in: locale) : ""
        return StandingDisplay(
            subtitle: subtitle,
            periodLabel: periodLabel,
            tokensText: hasTokens ? TokenFormat.tokens(totals.tokens, in: locale) : "—",
            tokensHelp: breakdownText,
            callsText: hasCalls ? TokenFormat.count(totals.calls, in: locale) : "—",
            costText: hasCosts ? TokenFormat.money(totals.cost, cents: true, in: locale) : "—",
            costHelp: hasCosts && !totals.models.isEmpty ? breakdownText : ""
        )
    }
}

/// A key of the task series, so that `.task(id:)` builds the table again only when a cost row changes.
func seriesFingerprint(_ daily: TaskTokenSeries?, _ hourly: TaskTokenSeries?) -> String {
    "\(seriesCounts(daily))|\(seriesCounts(hourly))"
}

/// **Every row's counts and list dollars, summed in one pass**: the hub sorts the rows by day, agent, task and model,
/// so the last row is the standing row of the last agent of the newest day. A key of the row count and the last row
/// alone missed the tokens that a running task adds to its own row, and the table and the modal kept a lower cost than
/// Stats and the task's card until another update of the hub came.
private func seriesCounts(_ series: TaskTokenSeries?) -> String {
    guard let series else { return "-" }
    var counts = 0, cost = 0.0
    for row in series.rows {
        counts &+= row.input &+ row.cache_read &+ row.cache_write &+ row.output &+ row.calls
        cost += row.cost ?? 0
    }
    return "\(series.zone):\(series.rows.count):\(counts):\(cost)"
}

/// Fast state key avoiding any direct `.tasks` list scan (compliant with `HistoryReadRuleTests`) and immune to 1s clock ticks.
private func stateRevisionKey(_ state: HubState?) -> String {
    guard let state else { return "none" }
    if let seq = state.seq { return "\(state.db):\(seq)" }
    return "\(state.db):t\(Int(state.time / 10))"
}

// MARK: - Shared summary strip & virtualized table views

/// **Shared 4-tile summary card** (`Tasks · Tokens · Calls · List price`) used by `AgentTasksModal` and `AgentTasksPage`.
struct AgentTaskSummaryStrip: View {
    let tasks: Int
    let totals: TaskCostTotals
    let hasCosts: Bool
    let fresh: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            tile(String(l10n: "Tasks"), TokenFormat.count(tasks))
            tile(String(l10n: "Tokens"), hasCosts ? TokenFormat.tokens(totals.tokens) : "—")
            tile(String(l10n: "Calls"), hasCosts ? TokenFormat.count(totals.calls) : "—")
            tile(String(l10n: "List price"), hasCosts ? TokenFormat.money(totals.cost) : "—")
        }
        .padding(FormMetrics.rowInset)
    }

    private func tile(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
            Text(verbatim: value).font(FormMetrics.pageTitle).monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                .rolls(words: value)
                .foregroundStyle(fresh ? FleetStyle.text : FleetStyle.muted)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

/// **Shared virtualized compact task-cost table** (`Task · Took · When · Tokens · Calls · List price`):
/// renders a pinned column header over a direct `ScrollView { LazyVStack(spacing: 0) }` of flat pre-formatted
/// `Equatable` rows inside a standard card container (no `Grid`, no `.fixedSize`, no `@Bindable` store coupling, and
/// no hover state) so expanding 60+ subtasks and scrolling stay locked at 120fps.
struct AgentTaskCostTable: View {
    let rows: [TaskTableRow]
    let fresh: Bool
    @Binding var sort: AgentTaskTable.SortColumn
    @Binding var ascending: Bool
    let onToggleExpand: (String) -> Void
    let onOpen: (DetailPlace) -> Void

    @Environment(\.cardFill) private var cardFill
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let firstID = rows.first?.id
        Group {
            if rows.isEmpty {
                FormEmpty(String(l10n: "No tasks"), symbol: "checklist")
                    .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 0) {
                    headerRow
                    Divider().overlay(FleetStyle.line)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                switch row {
                                case .entry(let display):
                                    if row.id != firstID { Divider().overlay(FleetStyle.line) }
                                    EntryRowView(display: display, fresh: fresh,
                                                 onToggleExpand: onToggleExpand, onOpen: onOpen)
                                        .equatable()
                                case .subtask(let sub):
                                    if row.id != firstID { Divider().overlay(FleetStyle.line.opacity(0.6)) }
                                    SubtaskRowView(sub: sub, fresh: fresh, onOpen: onOpen)
                                        .equatable()
                                case .standing(let standing):
                                    if row.id != firstID { Divider().overlay(FleetStyle.line) }
                                    StandingRowView(standing: standing)
                                        .equatable()
                                }
                            }
                        }
                        .padding(.bottom, 4)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: rows.isEmpty ? nil : .infinity, alignment: .topLeading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: FormMetrics.radius))
        .clipShape(RoundedRectangle(cornerRadius: FormMetrics.radius))
        .overlay(RoundedRectangle(cornerRadius: FormMetrics.radius)
            .strokeBorder(FleetStyle.hairline(0.08), lineWidth: FleetStyle.edgeWidth(contrast)))
        .environment(\.onCard, true)
    }

    private var headerRow: some View {
        HStack(spacing: TaskTableMetrics.columnSpacing) {
            Text(verbatim: String(l10n: "Task"))
                .frame(maxWidth: .infinity, alignment: .leading)
            sortHeader(String(l10n: "Took"), .took)
                .frame(width: TaskTableMetrics.tookWidth, alignment: .trailing)
            sortHeader(String(l10n: "When"), .when)
                .frame(width: TaskTableMetrics.whenWidth, alignment: .trailing)
            sortHeader(String(l10n: "Tokens"), .tokens)
                .frame(width: TaskTableMetrics.tokensWidth, alignment: .trailing)
            sortHeader(String(l10n: "Calls"), .calls)
                .frame(width: TaskTableMetrics.callsWidth, alignment: .trailing)
            sortHeader(String(l10n: "List price"), .cost)
                .frame(width: TaskTableMetrics.costWidth, alignment: .trailing)
        }
        .padding(.horizontal, FormMetrics.rowInset)
        .padding(.top, FormMetrics.rowInset).padding(.bottom, 8)
        .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
    }

    private func sortHeader(_ title: String, _ col: AgentTaskTable.SortColumn) -> some View {
        let active = sort == col
        let arrow = active ? (ascending ? " ↑" : " ↓") : ""
        return Button {
            if sort == col { ascending.toggle() } else { sort = col; ascending = false }
        } label: {
            Text(verbatim: title + arrow)
                .foregroundStyle(active ? FleetStyle.text : FleetStyle.muted)
                .fontWeight(active ? .medium : .regular)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("task-sort-\(col.rawValue)")
    }
}

private struct EntryRowView: View, Equatable {
    let display: EntryDisplay
    let fresh: Bool
    let onToggleExpand: (String) -> Void
    let onOpen: (DetailPlace) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.display == rhs.display && lhs.fresh == rhs.fresh
    }

    var body: some View {
        HStack(alignment: .center, spacing: TaskTableMetrics.columnSpacing) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: display.symbol)
                    .font(IconMetrics.symbol(13))
                    .foregroundStyle(display.tint.color)
                    .frame(width: 15, height: 18, alignment: .center)
                    .help(display.statusWords)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: display.title)
                        .font(display.isExpandable ? FormMetrics.title : FormMetrics.text)
                        .foregroundStyle(FleetStyle.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    if display.isExpandable || display.needsWords != nil || display.failedWords != nil {
                        HStack(spacing: 8) {
                            if display.isExpandable {
                                Button { onToggleExpand(display.id) } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.right")
                                            .font(IconMetrics.symbol(9, weight: .semibold))
                                            .rotationEffect(.degrees(display.isExpanded ? 90 : 0))
                                        Text(String(l10n: "\(display.taskCount) tasks"))
                                    }
                                    .font(FormMetrics.detail)
                                    .foregroundStyle(FleetStyle.muted)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("job-expand-\(display.id)")
                            }
                            if let needs = display.needsWords {
                                Text(verbatim: needs).font(FormMetrics.detail).foregroundStyle(.orange).lineLimit(1)
                            }
                            if let failed = display.failedWords {
                                Text(verbatim: failed).font(FormMetrics.detail).foregroundStyle(.red).lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: display.tookText)
                .foregroundStyle(display.tookLive ? AgentPresence.working.color : FleetStyle.muted)
                .lineLimit(1)
                .help(display.tookHelp)
                .frame(width: TaskTableMetrics.tookWidth, alignment: .trailing)

            Text(verbatim: display.whenText)
                .foregroundStyle(FleetStyle.muted)
                .lineLimit(1)
                .help(display.whenHelp)
                .frame(width: TaskTableMetrics.whenWidth, alignment: .trailing)

            Text(verbatim: display.tokensText)
                .foregroundStyle(!fresh || display.tokensMuted ? FleetStyle.muted : FleetStyle.text)
                .lineLimit(1)
                .help(display.tokensHelp)
                .frame(width: TaskTableMetrics.tokensWidth, alignment: .trailing)

            Text(verbatim: display.callsText)
                .foregroundStyle(FleetStyle.muted)
                .lineLimit(1)
                .frame(width: TaskTableMetrics.callsWidth, alignment: .trailing)

            Text(verbatim: display.costText)
                .foregroundStyle(!fresh || display.costMuted ? FleetStyle.muted : FleetStyle.text)
                .lineLimit(1)
                .help(display.costHelp)
                .frame(width: TaskTableMetrics.costWidth, alignment: .trailing)
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 8)
        .font(FormMetrics.text).monospacedDigit()
        .foregroundStyle(fresh ? FleetStyle.text : FleetStyle.muted)
        .contentShape(Rectangle())
        .onTapGesture {
            if let place = display.place { onOpen(place) }
        }
        .accessibilityIdentifier("task-row-\(display.id)")
    }
}

private struct SubtaskRowView: View, Equatable {
    let sub: SubtaskDisplay
    let fresh: Bool
    let onOpen: (DetailPlace) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sub == rhs.sub && lhs.fresh == rhs.fresh
    }

    var body: some View {
        HStack(alignment: .center, spacing: TaskTableMetrics.columnSpacing) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: sub.symbol)
                    .font(IconMetrics.symbol(12))
                    .foregroundStyle(sub.tint.color)
                    .frame(width: 15, height: 17, alignment: .center)
                    .help(sub.statusWords)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: sub.title)
                        .font(FormMetrics.detail)
                        .foregroundStyle(FleetStyle.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    if let failed = sub.failedWords {
                        Text(verbatim: failed).font(FormMetrics.detail).foregroundStyle(.red).lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
            }
            .padding(.leading, 24)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: sub.tookText)
                .foregroundStyle(sub.tookLive ? AgentPresence.working.color : FleetStyle.muted)
                .lineLimit(1)
                .help(sub.tookHelp)
                .frame(width: TaskTableMetrics.tookWidth, alignment: .trailing)

            Text(verbatim: sub.whenText)
                .foregroundStyle(FleetStyle.muted)
                .lineLimit(1)
                .help(sub.whenHelp)
                .frame(width: TaskTableMetrics.whenWidth, alignment: .trailing)

            Text(verbatim: sub.tokensText)
                .foregroundStyle(!fresh || sub.tokensMuted ? FleetStyle.muted : FleetStyle.text)
                .lineLimit(1)
                .help(sub.tokensHelp)
                .frame(width: TaskTableMetrics.tokensWidth, alignment: .trailing)

            Text(verbatim: sub.callsText)
                .foregroundStyle(FleetStyle.muted)
                .lineLimit(1)
                .frame(width: TaskTableMetrics.callsWidth, alignment: .trailing)

            Text(verbatim: sub.costText)
                .foregroundStyle(!fresh || sub.costMuted ? FleetStyle.muted : FleetStyle.text)
                .lineLimit(1)
                .help(sub.costHelp)
                .frame(width: TaskTableMetrics.costWidth, alignment: .trailing)
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 6)
        .font(FormMetrics.detail).monospacedDigit()
        .foregroundStyle(fresh ? FleetStyle.text : FleetStyle.muted)
        .background(Color.black.opacity(0.14))
        .contentShape(Rectangle())
        .onTapGesture { onOpen(.task(sub.id)) }
        .accessibilityIdentifier("subtask-row-\(sub.id)")
    }
}

private struct StandingRowView: View, Equatable {
    let standing: StandingDisplay

    var body: some View {
        HStack(alignment: .center, spacing: TaskTableMetrics.columnSpacing) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(IconMetrics.symbol(12))
                    .foregroundStyle(FleetStyle.muted)
                    .frame(width: 15, height: 18, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: String(l10n: "Chat & standing"))
                        .foregroundStyle(FleetStyle.muted)
                    Text(verbatim: standing.subtitle).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(verbatim: "–").foregroundStyle(FleetStyle.muted)
                .frame(width: TaskTableMetrics.tookWidth, alignment: .trailing)
            Text(verbatim: standing.periodLabel).foregroundStyle(FleetStyle.muted)
                .frame(width: TaskTableMetrics.whenWidth, alignment: .trailing)
            Text(verbatim: standing.tokensText).foregroundStyle(FleetStyle.muted).lineLimit(1)
                .help(standing.tokensHelp)
                .frame(width: TaskTableMetrics.tokensWidth, alignment: .trailing)
            Text(verbatim: standing.callsText).foregroundStyle(FleetStyle.muted).lineLimit(1)
                .frame(width: TaskTableMetrics.callsWidth, alignment: .trailing)
            Text(verbatim: standing.costText).foregroundStyle(FleetStyle.muted).lineLimit(1)
                .help(standing.costHelp)
                .frame(width: TaskTableMetrics.costWidth, alignment: .trailing)
        }
        .padding(.horizontal, FormMetrics.rowInset).padding(.vertical, 8)
        .font(FormMetrics.text).monospacedDigit()
        .accessibilityIdentifier("standing-cost-row")
    }
}

// MARK: - Shared Modal & Agent › Tasks Page

/// **Shared `fleetModal` showing an agent's tasks and list-price spend** (opened by clicking an agent row on `Agents`
/// or `Settings › Stats`; the owner's approval of 2 December 2026). Defaults to sorting by List price descending,
/// includes `Chat & standing` so rows reconcile to the agent's total, and provides `Open chat` + `Done`.
struct AgentTasksModal: View {
    @Bindable var store: FleetStore
    let agent: String
    let initialPeriod: Int
    let openChat: () -> Void
    let done: () -> Void

    @State private var period: Int
    @State private var sort: AgentTaskTable.SortColumn = .cost
    @State private var ascending = false
    @State private var expanded: Set<String> = []
    @State private var prepared: PreparedTable?
    @State private var failure: String?
    @State private var failedSince: ContinuousClock.Instant?

    /// Modal card size: generous table width with room for 6 compact columns, shrinking cleanly to fit smaller windows.
    static let size = CGSize(width: 960, height: 760)

    init(store: FleetStore, agent: String, initialPeriod: Int, openChat: @escaping () -> Void, done: @escaping () -> Void) {
        self.store = store; self.agent = agent; self.initialPeriod = initialPeriod
        self.openChat = openChat; self.done = done
        _period = State(initialValue: [1, 7, 30, 90].contains(initialPeriod) ? initialPeriod : 30)
    }

    private var features: [String] { store.state?.ui_features ?? [] }
    private var fleetSeries: TaskTokenSeries? { store.reading(AgentTaskCostsReader.fleetName) }
    private var fleetHourlySeries: TaskTokenSeries? { store.reading(AgentTaskCostsReader.fleetHourlyName) }
    private var fresh: Bool { store.isFresh && !store.pageReadingIsOld(failedSince: failedSince) }
    private var buildKey: String {
        "\(agent)|\(period)|\(stateRevisionKey(store.state))|\(seriesFingerprint(fleetSeries, period == 1 ? fleetHourlySeries : nil))"
    }

    var body: some View {
        let viewData = prepared?.visible(status: .all, sort: sort, ascending: ascending,
                                         expanded: expanded, includeStanding: true)
        let rows = viewData?.rows ?? []
        let taskCount = viewData?.taskCount ?? 0
        let summaryTotals = prepared?.summaryTotal ?? TaskCostTotals()
        let hasCosts = prepared?.hasCosts ?? false

        VStack(spacing: 0) {
            header
            Rule()
            VStack(alignment: .leading, spacing: 14) {
                FormSection {
                    AgentTaskSummaryStrip(tasks: taskCount, totals: summaryTotals, hasCosts: hasCosts, fresh: fresh)
                }.id(period)

                if let failure, fleetSeries == nil, !store.hubNoticeShows {
                    FormSection { FormRow(failure, symbol: "exclamationmark.triangle") }
                } else if fleetSeries == nil && features.contains(TaskTokenSeries.feature) {
                    LoadingLine(String(l10n: "Reading task costs…"))
                }

                if prepared != nil {
                    AgentTaskCostTable(
                        rows: rows, fresh: fresh, sort: $sort, ascending: $ascending,
                        onToggleExpand: toggleExpand, onOpen: { store.show($0) }
                    )
                    .frame(maxHeight: .infinity, alignment: .top)
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(FleetStyle.canvas)
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text).tint(FleetStyle.accent)
        .task(id: buildKey) { await rebuild() }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")") {
            await AgentTaskCostsReader.poll(store: store) { err in
                failure = err
                failedSince = err == nil ? nil : (failedSince ?? .now)
            }
        }
    }

    private func toggleExpand(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func rebuild() async {
        let state = store.state
        let cache = store.clientStateDB
        let daily = fleetSeries
        let hourly = period == 1 ? fleetHourlySeries : nil
        let now = state?.time ?? Date().timeIntervalSince1970
        let targetAgent = agent
        let targetPeriod = period
        let built = await Task.detached(priority: .userInitiated) {
            PreparedTable.build(
                agent: targetAgent, state: state, cache: cache,
                dailySeries: daily, hourlySeries: hourly, period: targetPeriod,
                includeOrphanSpend: true, includeJobSubtaskSpend: false, now: now
            )
        }.value
        guard !Task.isCancelled else { return }
        prepared = built
    }

    private var header: some View {
        HStack(spacing: 12) {
            AgentGlyph(name: agent, size: GlyphSize.row)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.agentLabel).font(FormMetrics.title).foregroundStyle(FleetStyle.text).lineLimit(1)
                if let role = AgentNames.shared.role(agent) {
                    Text(role).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            FleetSegmented(String(l10n: "Period"), selection: $period,
                           options: [1, 7, 30, 90].map {
                               FleetOption($0, $0 == 1 ? String(l10n: "24 hours") : String(l10n: "\($0) days"))
                           })
            Button(String(l10n: "Open chat"), action: openChat)
                .buttonStyle(FleetOutlineButtonStyle())
                .accessibilityIdentifier("agent-tasks-open-chat")
            Button(String(l10n: "Done"), action: done)
                .buttonStyle(FleetOutlineButtonStyle())
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("agent-tasks-done")
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .background(FleetStyle.surface)
    }
}

/// **An agent's own `Tasks` tab (`AgentTab.tasks`) as a compact virtualized table** (replacing the 3-column board inside
/// an agent's details; the main sidebar `Tasks` keeps `ActivityBoard`). Defaults to sorting by newest first (`When ↓`),
/// with `Period` and `Status` filters and the 4-tile summary strip.
struct AgentTasksPage: View {
    @Bindable var store: FleetStore
    let agent: String

    @State private var period = 30
    @State private var status: AgentTaskTable.StatusFilter = .all
    @State private var sort: AgentTaskTable.SortColumn = .when
    @State private var ascending = false
    @State private var expanded: Set<String> = []
    @State private var prepared: PreparedTable?
    @State private var failure: String?
    @State private var failedSince: ContinuousClock.Instant?

    private var fleetSeries: TaskTokenSeries? { store.reading(AgentTaskCostsReader.fleetName) }
    private var fleetHourlySeries: TaskTokenSeries? { store.reading(AgentTaskCostsReader.fleetHourlyName) }
    private var fresh: Bool { store.isFresh && !store.pageReadingIsOld(failedSince: failedSince) }
    private var buildKey: String {
        "\(agent)|\(period)|\(stateRevisionKey(store.state))|\(seriesFingerprint(fleetSeries, period == 1 ? fleetHourlySeries : nil))"
    }

    var body: some View {
        let viewData = prepared?.visible(status: status, sort: sort, ascending: ascending,
                                         expanded: expanded, includeStanding: false)
        let rows = viewData?.rows ?? []
        let taskCount = viewData?.taskCount ?? 0
        let filteredTotals = viewData?.filteredTotals ?? TaskCostTotals()
        let hasCosts = prepared?.hasCosts ?? false

        FleetPage(AgentTab.tasks.heading, fills: true, board: true) {
            FormSection {
                AgentTaskSummaryStrip(tasks: taskCount, totals: filteredTotals, hasCosts: hasCosts, fresh: fresh)
            }.id("\(period)-\(status.rawValue)")

            if let failure, fleetSeries == nil, !store.hubNoticeShows {
                FormSection { FormRow(failure, symbol: "exclamationmark.triangle") }
            }

            if prepared != nil {
                AgentTaskCostTable(
                    rows: rows, fresh: fresh, sort: $sort, ascending: $ascending,
                    onToggleExpand: toggleExpand, onOpen: { store.show($0) }
                )
                .frame(maxHeight: .infinity, alignment: .top)
            } else {
                Spacer(minLength: 0)
            }
        } actions: {
            HStack(spacing: 8) {
                FleetSelect(String(l10n: "Period"), selection: $period,
                            options: [1, 7, 30, 90].map {
                                FleetOption($0, $0 == 1 ? String(l10n: "Last 24 hours") : String(l10n: "Last \($0) days"),
                                            mark: .symbol("calendar"))
                            })
                    .accessibilityIdentifier("agent-tasks-period")
                FleetSelect(String(l10n: "Status"), selection: $status,
                            options: AgentTaskTable.StatusFilter.allCases.map { FleetOption($0, $0.title) })
                    .accessibilityIdentifier("agent-tasks-status")
            }
        }
        .task(id: buildKey) { await rebuild() }
        .task(id: "\(store.hub)/\(store.state?.db ?? "")") {
            await AgentTaskCostsReader.poll(store: store) { err in
                failure = err
                failedSince = err == nil ? nil : (failedSince ?? .now)
            }
        }
    }

    private func toggleExpand(_ id: String) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    private func rebuild() async {
        let state = store.state
        let cache = store.clientStateDB
        let daily = fleetSeries
        let hourly = period == 1 ? fleetHourlySeries : nil
        let now = state?.time ?? Date().timeIntervalSince1970
        let targetAgent = agent
        let targetPeriod = period
        let built = await Task.detached(priority: .userInitiated) {
            PreparedTable.build(
                agent: targetAgent, state: state, cache: cache,
                dailySeries: daily, hourlySeries: hourly, period: targetPeriod,
                includeOrphanSpend: false, includeJobSubtaskSpend: true, now: now
            )
        }.value
        guard !Task.isCancelled else { return }
        prepared = built
    }
}
