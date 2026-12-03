import FleetCore
import SwiftUI

/// **Identifies the shared agent task-cost drilldown modal** (`FleetStore.agentTasks`, `AgentTasksModal`), opened by
/// clicking an agent row on either `Agents` or `Settings › Stats`.
struct AgentTasksCard: Identifiable, Equatable {
    let agent: String
    let initialPeriod: Int
    var id: String { agent }
}

/// **Shared per-agent task token reader** (`GET /ui/costs?by=day,task,model&agent=...` for 90 days and
/// `by=hour,task,model` for the rolling 24-hour window), cached in `FleetStore` under `costs.tasks.<agent>` and
/// `costs.tasks.24h.<agent>` so `AgentTasksModal`, `AgentTasksPage`, and `TaskPanel` all share one reading and draw on
/// their first frame.
enum AgentTaskCostsReader {
    static func name(for agent: String) -> String { "costs.tasks.\(agent)" }
    static func hourlyName(for agent: String) -> String { "costs.tasks.24h.\(agent)" }

    /// Fetches the last 90 days once (if the hub offers `costs_by_task` and the store has a fresh state).
    @MainActor static func readOnce(store: FleetStore, agent: String) async throws -> TaskTokenSeries? {
        guard store.state?.ui_features?.contains(TaskTokenSeries.feature) == true,
              store.isFresh, let database = store.state?.db else { return nil }
        let hub = store.hub
        let key = name(for: agent)
        let asked = (store.reading(key) as TaskTokenSeries?)?.zone ?? TimeZone.current.identifier
        let answer = try await HubClient().taskTokenSeries(
            hub: hub, database: database, agent: agent,
            from: StatsPage.from(zone: TimeZone(identifier: asked) ?? .current)
        )
        guard !Task.isCancelled else { return nil }
        guard store.hub == hub, store.state?.db == database else { return nil }
        store.keep(answer, as: key)
        if answer.zone != asked && TimeZone(identifier: answer.zone) != nil {
            let aligned = try await HubClient().taskTokenSeries(
                hub: hub, database: database, agent: agent,
                from: StatsPage.from(zone: TimeZone(identifier: answer.zone) ?? .current)
            )
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return nil }
            store.keep(aligned, as: key)
            return aligned
        }
        return answer
    }

    /// Fetches the rolling 24-hour hourly series once (when the hub offers both `costs_by_task` and `costs_by_hour`).
    @MainActor static func readHourlyOnce(store: FleetStore, agent: String,
                                          zoneIdentifier: String? = nil) async throws -> TaskTokenSeries? {
        let features = store.state?.ui_features ?? []
        guard features.contains(TaskTokenSeries.feature),
              features.contains(TaskTokenSeries.hourlyFeature),
              store.isFresh, let database = store.state?.db else { return nil }
        let hub = store.hub
        let key = hourlyName(for: agent)
        let asked = zoneIdentifier
            ?? (store.reading(key) as TaskTokenSeries?)?.zone
            ?? (store.reading(name(for: agent)) as TaskTokenSeries?)?.zone
            ?? TimeZone.current.identifier
        let answer = try await HubClient().hourlyTaskTokenSeries(
            hub: hub, database: database, agent: agent,
            from: StatsPage.from24h(zone: TimeZone(identifier: asked) ?? .current)
        )
        guard !Task.isCancelled else { return nil }
        guard store.hub == hub, store.state?.db == database else { return nil }
        store.keep(answer, as: key)
        if answer.zone != asked && TimeZone(identifier: answer.zone) != nil {
            let aligned = try await HubClient().hourlyTaskTokenSeries(
                hub: hub, database: database, agent: agent,
                from: StatsPage.from24h(zone: TimeZone(identifier: answer.zone) ?? .current)
            )
            guard !Task.isCancelled, store.hub == hub, store.state?.db == database else { return nil }
            store.keep(aligned, as: key)
            return aligned
        }
        return answer
    }

    /// Polls every minute while an agent task-cost view is open (matching `StatsPage.poll`).
    @MainActor static func poll(store: FleetStore, agent: String,
                                onResult: @escaping @MainActor (String?) -> Void) async {
        let clock = ContinuousClock()
        while !Task.isCancelled {
            var wait: Double = 60
            if store.state?.ui_features?.contains(TaskTokenSeries.feature) == true,
               store.isFresh, store.state?.db != nil {
                do {
                    let daily = try await readOnce(store: store, agent: agent)
                    guard !Task.isCancelled else { return }
                    _ = try await readHourlyOnce(store: store, agent: agent, zoneIdentifier: daily?.zone)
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

/// **Shared compact task-cost table** (the owner's yes of 2 December 2026):
/// `Task · Took · When · Tokens · Calls · List price`, with clickable sortable headers, inline expansion for multi-task
/// jobs (`▸ N tasks`), flat rows for single tasks, 4-way token breakdown + models on hover, start/end times on `Took`
/// hover, optional bottom `Chat & standing` reconciliation row, and row press opening `DetailCardView`.
struct AgentTaskCostTable: View {
    @Bindable var store: FleetStore
    let agent: String
    let entries: [AgentTaskTable.Entry]
    let standing: TaskCostTotals?
    let includeStanding: Bool
    let periodDays: Int
    let hasCosts: Bool
    let fresh: Bool
    @Binding var sort: AgentTaskTable.SortColumn
    @Binding var ascending: Bool
    @State private var expanded: Set<String> = []
    @State private var hoveredRow: String?

    private var now: Double { store.state?.time ?? Date().timeIntervalSince1970 }

    var body: some View {
        let showStanding = includeStanding && hasCosts && ((standing?.isEmpty == false) || entries.isEmpty)
        if entries.isEmpty && !showStanding {
            FormEmpty(String(l10n: "No tasks"), symbol: "checklist")
        } else {
            Grid(alignment: .trailing, horizontalSpacing: 0, verticalSpacing: 0) {
                headerRow
                ForEach(entries) { entry in
                    Divider().overlay(FleetStyle.line).gridCellUnsizedAxes(.horizontal)
                    entryRow(entry)
                    if entry.isExpandable && expanded.contains(entry.id) {
                        ForEach(entry.subtasks) { sub in
                            Divider().overlay(FleetStyle.line.opacity(0.6)).gridCellUnsizedAxes(.horizontal)
                            subtaskRow(sub)
                        }
                    }
                }
                if showStanding {
                    Divider().overlay(FleetStyle.line).gridCellUnsizedAxes(.horizontal)
                    standingRow(standing ?? TaskCostTotals())
                }
            }
            .padding(.top, FormMetrics.rowInset).padding(.bottom, 4)
        }
    }

    private var headerRow: some View {
        GridRow {
            Text(verbatim: String(l10n: "Task")).padding(.leading, FormMetrics.rowInset).gridColumnAlignment(.leading)
            sortHeader(String(l10n: "Took"), .took).padding(.leading, 14)
            sortHeader(String(l10n: "When"), .when).padding(.leading, 14)
            sortHeader(String(l10n: "Tokens"), .tokens).padding(.leading, 14)
            sortHeader(String(l10n: "Calls"), .calls).padding(.leading, 14)
            sortHeader(String(l10n: "List price"), .cost).padding(.leading, 14).padding(.trailing, FormMetrics.rowInset)
        }
        .font(FormMetrics.detail).foregroundStyle(FleetStyle.muted)
        .padding(.bottom, 6)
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

    private func entryRow(_ entry: AgentTaskTable.Entry) -> some View {
        let isOpen = expanded.contains(entry.id)
        let rowKey = "e-\(entry.id)"
        let clickable = entry.job != nil || entry.task != nil
        return GridRow {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: entry.symbol)
                    .font(IconMetrics.symbol(13))
                    .foregroundStyle(entry.tint.color)
                    .frame(width: 15, height: 18, alignment: .center)
                    .help(entry.statusWords)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: entry.title)
                        .font(entry.isExpandable ? FormMetrics.title : FormMetrics.text)
                        .foregroundStyle(FleetStyle.text)
                        .lineLimit(2).multilineTextAlignment(.leading)
                    if entry.isExpandable || entry.needsWords != nil || entry.failedWords != nil {
                        HStack(spacing: 8) {
                            if entry.isExpandable {
                                Button {
                                    if isOpen { expanded.remove(entry.id) } else { expanded.insert(entry.id) }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.right")
                                            .font(IconMetrics.symbol(9, weight: .semibold))
                                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                                        Text(String(l10n: "\(entry.taskCount) tasks"))
                                    }
                                    .font(FormMetrics.detail)
                                    .foregroundStyle(FleetStyle.muted)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(0.06)))
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("job-expand-\(entry.id)")
                            }
                            if let needs = entry.needsWords {
                                Text(verbatim: needs).font(FormMetrics.detail).foregroundStyle(.orange).lineLimit(1)
                            }
                            if let failed = entry.failedWords {
                                Text(verbatim: failed).font(FormMetrics.detail).foregroundStyle(.red).lineLimit(1)
                            }
                        }
                    }
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, FormMetrics.rowInset).padding(.vertical, 8)
            .gridColumnAlignment(.leading)

            durationCell(entry.duration).padding(.leading, 14)
            whenCell(entry.whenTime).padding(.leading, 14)
            tokensCell(entry.totals).padding(.leading, 14)
            callsCell(entry.totals).padding(.leading, 14)
            costCell(entry.totals).padding(.leading, 14).padding(.trailing, FormMetrics.rowInset)
        }
        .frame(maxHeight: .infinity)
        .font(FormMetrics.text).monospacedDigit()
        .foregroundStyle(fresh ? FleetStyle.text : FleetStyle.muted)
        .background(hoveredRow == rowKey && clickable ? FleetStyle.lifted : Color.clear)
        .contentShape(Rectangle())
        .onHover { inside in hoveredRow = inside ? rowKey : (hoveredRow == rowKey ? nil : hoveredRow) }
        .onTapGesture {
            guard clickable else { return }
            openEntry(entry)
        }
        .accessibilityIdentifier("task-row-\(entry.id)")
    }

    private func subtaskRow(_ sub: AgentTaskTable.SubtaskRow) -> some View {
        let rowKey = "s-\(sub.id)"
        return GridRow {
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
            .padding(.leading, FormMetrics.rowInset + 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .gridColumnAlignment(.leading)

            durationCell(sub.duration).padding(.leading, 14)
            whenCell(sub.whenTime).padding(.leading, 14)
            tokensCell(sub.totals).padding(.leading, 14)
            callsCell(sub.totals).padding(.leading, 14)
            costCell(sub.totals).padding(.leading, 14).padding(.trailing, FormMetrics.rowInset)
        }
        .frame(maxHeight: .infinity)
        .font(FormMetrics.detail).monospacedDigit()
        .foregroundStyle(fresh ? FleetStyle.text : FleetStyle.muted)
        .background(hoveredRow == rowKey ? FleetStyle.lifted : Color.black.opacity(0.14))
        .contentShape(Rectangle())
        .onHover { inside in hoveredRow = inside ? rowKey : (hoveredRow == rowKey ? nil : hoveredRow) }
        .onTapGesture { store.show(.task(sub.id)) }
        .accessibilityIdentifier("subtask-row-\(sub.id)")
    }

    private func standingRow(_ totals: TaskCostTotals) -> some View {
        let subtitle = entries.isEmpty
            ? String(l10n: "Owner chat and standing sessions (no tasks in this period)")
            : String(l10n: "Owner chat and standing sessions outside tasks")
        return GridRow {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "bubble.left.and.bubble.right")
                    .font(IconMetrics.symbol(12))
                    .foregroundStyle(FleetStyle.muted)
                    .frame(width: 15, height: 18, alignment: .center)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: String(l10n: "Chat & standing"))
                        .foregroundStyle(FleetStyle.muted)
                    Text(verbatim: subtitle).font(FormMetrics.detail).foregroundStyle(FleetStyle.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, FormMetrics.rowInset).padding(.vertical, 8)
            .gridColumnAlignment(.leading)

            Text(verbatim: "–").foregroundStyle(FleetStyle.muted).padding(.leading, 14)
            Text(verbatim: periodDays == 1 ? String(l10n: "24h") : String(l10n: "\(periodDays)d")).foregroundStyle(FleetStyle.muted).padding(.leading, 14)
            tokensCell(totals, muted: true).padding(.leading, 14)
            callsCell(totals, muted: true).padding(.leading, 14)
            costCell(totals, muted: true).padding(.leading, 14).padding(.trailing, FormMetrics.rowInset)
        }
        .font(FormMetrics.text).monospacedDigit()
        .accessibilityIdentifier("standing-cost-row")
    }

    private func durationCell(_ measure: TaskDuration.Measure?) -> some View {
        Group {
            if let measure {
                Text(verbatim: measure.text)
                    .foregroundStyle(measure.live ? AgentPresence.working.color : FleetStyle.muted)
                    .lineLimit(1)
                    .help(durationHelp(measure))
            } else {
                Text(verbatim: "–").foregroundStyle(FleetStyle.muted)
            }
        }
    }

    private func whenCell(_ time: Double?) -> some View {
        Group {
            if let time {
                Text(verbatim: activityAge(time, now: now))
                    .foregroundStyle(FleetStyle.muted)
                    .lineLimit(1)
                    .help(fleetDate(time))
            } else {
                Text(verbatim: "–").foregroundStyle(FleetStyle.muted)
            }
        }
    }

    private func tokensCell(_ totals: TaskCostTotals, muted: Bool = false) -> some View {
        let shown = hasCosts && totals.tokens > 0 ? TokenFormat.tokens(totals.tokens) : "—"
        return Text(verbatim: shown)
            .foregroundStyle(muted || !fresh || !hasCosts || totals.tokens == 0 ? FleetStyle.muted : FleetStyle.text)
            .lineLimit(1)
            .help(hasCosts && totals.tokens > 0 ? totals.breakdownWords() : "")
    }

    private func callsCell(_ totals: TaskCostTotals, muted: Bool = false) -> some View {
        let shown = hasCosts && (totals.calls > 0 || totals.tokens > 0) ? TokenFormat.count(totals.calls) : "—"
        return Text(verbatim: shown)
            .foregroundStyle(FleetStyle.muted)
            .lineLimit(1)
    }

    private func costCell(_ totals: TaskCostTotals, muted: Bool = false) -> some View {
        let shown = hasCosts ? TokenFormat.money(totals.cost, cents: true) : "—"
        return Text(verbatim: shown)
            .foregroundStyle(muted || !fresh || !hasCosts || totals.cost == nil ? FleetStyle.muted : FleetStyle.text)
            .lineLimit(1)
            .help(hasCosts && !totals.models.isEmpty ? totals.breakdownWords() : "")
    }

    private func durationHelp(_ m: TaskDuration.Measure) -> String {
        let start = String(l10n: "Started \(fleetDate(m.started))")
        if let end = m.ended {
            return "\(start)\n\(String(l10n: "Finished \(fleetDate(end))"))"
        }
        return start
    }

    private func openEntry(_ entry: AgentTaskTable.Entry) {
        if let job = entry.job, let place = job.detail(board: agent) {
            store.show(place)
        } else if let task = entry.task {
            store.show(.task(task.id))
        }
    }
}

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
    @State private var failure: String?
    @State private var failedSince: ContinuousClock.Instant?

    /// Modal card size: generous table width with room for 6 compact columns, shrinking cleanly to fit smaller windows.
    static let size = CGSize(width: 960, height: 760)

    init(store: FleetStore, agent: String, initialPeriod: Int, openChat: @escaping () -> Void, done: @escaping () -> Void) {
        self.store = store; self.agent = agent; self.initialPeriod = initialPeriod
        self.openChat = openChat; self.done = done
        _period = State(initialValue: [1, 7, 30, 90].contains(initialPeriod) ? initialPeriod : 30)
    }

    private var now: Double { store.state?.time ?? Date().timeIntervalSince1970 }
    private var features: [String] { store.state?.ui_features ?? [] }
    private var series: TaskTokenSeries? { store.reading(AgentTaskCostsReader.name(for: agent)) }
    private var hourlySeries: TaskTokenSeries? { store.reading(AgentTaskCostsReader.hourlyName(for: agent)) }
    private var fresh: Bool { store.isFresh && !store.pageReadingIsOld(failedSince: failedSince) }

    var body: some View {
        let activeHourly = period == 1 ? hourlySeries : nil
        let activeZone = (activeHourly ?? series).flatMap { TimeZone(identifier: $0.zone) } ?? .current
        let breakdown = activeHourly.map { TaskCostBreakdown(series: $0, days: TokenStats.hours(count: 24, at: now, zone: activeZone)) }
            ?? series.map { TaskCostBreakdown(series: $0, days: TokenStats.days(count: period, at: now, zone: activeZone)) }
        let entries = AgentTaskTable.entries(
            agent: agent, state: store.state, cache: store.clientStateDB, breakdown: breakdown, periodDays: period,
            status: .all, sort: sort, ascending: ascending, includeOrphanSpend: true, zone: activeZone, now: now
        )
        let taskCount = entries.reduce(0) { $0 + $1.taskCount }
        let summaryTotals = breakdown?.total ?? TaskCostTotals()
        let hasCosts = breakdown != nil

        VStack(spacing: 0) {
            header
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    FormSection {
                        AgentTaskSummaryStrip(tasks: taskCount, totals: summaryTotals, hasCosts: hasCosts, fresh: fresh)
                    }.id(period)

                    if let failure, series == nil, !store.hubNoticeShows {
                        FormSection { FormRow(failure, symbol: "exclamationmark.triangle") }
                    } else if series == nil && features.contains(TaskTokenSeries.feature) {
                        LoadingLine(String(l10n: "Reading task costs…"))
                    }

                    FormSection {
                        AgentTaskCostTable(
                            store: store, agent: agent, entries: entries, standing: breakdown?.standing,
                            includeStanding: true, periodDays: period, hasCosts: hasCosts, fresh: fresh,
                            sort: $sort, ascending: $ascending
                        )
                    }.id(period)
                }
                .padding(20)
            }
            .background(FleetStyle.canvas)
        }
        .font(FleetStyle.body).foregroundStyle(FleetStyle.text).tint(FleetStyle.accent)
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(agent)") {
            await AgentTaskCostsReader.poll(store: store, agent: agent) { err in
                failure = err
                failedSince = err == nil ? nil : (failedSince ?? .now)
            }
        }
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

/// **An agent's own `Tasks` tab (`AgentTab.tasks`) as a compact table** (replacing the 3-column board inside an agent's
/// details; the main sidebar `Tasks` keeps `ActivityBoard`). Defaults to sorting by newest first (`When ↓`), with
/// `Period` and `Status` filters and the 4-tile summary strip.
struct AgentTasksPage: View {
    @Bindable var store: FleetStore
    let agent: String

    @State private var period = 30
    @State private var status: AgentTaskTable.StatusFilter = .all
    @State private var sort: AgentTaskTable.SortColumn = .when
    @State private var ascending = false
    @State private var failure: String?
    @State private var failedSince: ContinuousClock.Instant?

    private var now: Double { store.state?.time ?? Date().timeIntervalSince1970 }
    private var features: [String] { store.state?.ui_features ?? [] }
    private var series: TaskTokenSeries? { store.reading(AgentTaskCostsReader.name(for: agent)) }
    private var hourlySeries: TaskTokenSeries? { store.reading(AgentTaskCostsReader.hourlyName(for: agent)) }
    private var fresh: Bool { store.isFresh && !store.pageReadingIsOld(failedSince: failedSince) }

    var body: some View {
        let activeHourly = period == 1 ? hourlySeries : nil
        let activeZone = (activeHourly ?? series).flatMap { TimeZone(identifier: $0.zone) } ?? .current
        let breakdown = activeHourly.map { TaskCostBreakdown(series: $0, days: TokenStats.hours(count: 24, at: now, zone: activeZone)) }
            ?? series.map { TaskCostBreakdown(series: $0, days: TokenStats.days(count: period, at: now, zone: activeZone)) }
        let entries = AgentTaskTable.entries(
            agent: agent, state: store.state, cache: store.clientStateDB, breakdown: breakdown, periodDays: period,
            status: status, sort: sort, ascending: ascending, includeOrphanSpend: false, zone: activeZone, now: now
        )
        let taskCount = entries.reduce(0) { $0 + $1.taskCount }
        let filteredTotals = entries.reduce(into: TaskCostTotals()) { $0.add($1.totals) }
        let hasCosts = breakdown != nil

        FleetPage(AgentTab.tasks.heading, board: true) {
            FormSection {
                AgentTaskSummaryStrip(tasks: taskCount, totals: filteredTotals, hasCosts: hasCosts, fresh: fresh)
            }.id("\(period)-\(status.rawValue)")

            if let failure, series == nil, !store.hubNoticeShows {
                FormSection { FormRow(failure, symbol: "exclamationmark.triangle") }
            }

            FormSection {
                AgentTaskCostTable(
                    store: store, agent: agent, entries: entries, standing: nil,
                    includeStanding: false, periodDays: period, hasCosts: hasCosts, fresh: fresh,
                    sort: $sort, ascending: $ascending
                )
            }.id("\(period)-\(status.rawValue)")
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
        .task(id: "\(store.hub)/\(store.state?.db ?? "")/\(agent)") {
            await AgentTaskCostsReader.poll(store: store, agent: agent) { err in
                failure = err
                failedSince = err == nil ? nil : (failedSince ?? .now)
            }
        }
    }
}
