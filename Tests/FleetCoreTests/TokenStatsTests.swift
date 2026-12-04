import Foundation
import Testing
@testable import FleetCore

// Explicit test data only: the numbers of Settings › Stats (`TokenSeries`, `TokenStats`) out of the hub's answer of
// `GET /ui/costs?by=day,agent,model` (UI-API.md 1.260).
struct TokenStatsTests {
    private func row(_ day: String, _ agent: String, _ model: String?, input: Int, cost: Double?, deleted: Double? = nil,
                     calls: Int = 1) -> TokenSeries.Row {
        TokenSeries.Row(day: day, agent: agent, model: model, deleted: deleted, input: input, cache_read: 10 * input,
                        cache_write: 0, output: input / 10, calls: calls, cost: cost)
    }

    /// **The hub's answer, as it writes it, and only its rows that are counts and dates**: a row with a negative count
    /// or a day that is no date goes, and an answer of another database or of other parts is no answer at all.
    @Test func theAnswerDecodesAndOnlyItsRowsOfCountsAndDatesStay() throws {
        let json = """
        {"db": "g1", "from": 1.0, "to": 2.0, "by": ["day", "agent", "model"], "unit": "list dollars",
         "zone": "Europe/Madrid", "slot_seconds": 900, "exact_from": 1795178564.6,
         "rows": [{"day": "2026-11-19", "agent": "dev", "model": "claude-opus-5-5", "input": 5, "cache_read": 50,
                   "cache_write": 0, "output": 1, "calls": 2, "cost": 0.25},
                  {"day": "2026-11-19", "agent": "gone", "deleted": 1700000000.0, "model": null, "input": 1,
                   "cache_read": 0, "cache_write": 0, "output": 0, "calls": 1, "cost": null},
                  {"day": "yesterday", "agent": "dev", "model": "x", "input": 1, "cache_read": 0, "cache_write": 0,
                   "output": 0, "calls": 1, "cost": 0.1},
                  {"day": "2026-11-19", "agent": "dev", "model": "y", "input": -1, "cache_read": 0, "cache_write": 0,
                   "output": 0, "calls": 1, "cost": 0.1}],
         "total": {"input": 6, "cache_read": 50, "cache_write": 0, "output": 1, "calls": 3, "cost": 0.25}}
        """
        let series = try JSONDecoder().decode(TokenSeries.self, from: Data(json.utf8))
        let checked = try #require(series.checked(database: "g1"))
        #expect(checked.rows.map(\.agent) == ["dev", "gone"])
        #expect(checked.rows[1].deleted == 1_700_000_000 && checked.rows[1].model == nil && checked.rows[1].cost == nil)
        #expect(checked.zone == "Europe/Madrid")
        #expect(series.checked(database: "g2") == nil)
        #expect(TokenSeries(db: "g1", by: ["day", "agent"], zone: "UTC", rows: []).checked(database: "g1") == nil)
    }

    /// **The totals, the rows of each agent or model and the columns of each day add up to the same tokens**: the most
    /// list dollars first and a group with no price after the priced ones; the agents no longer in the team as one
    /// group; the chart's five of the most, then all the other priced tokens in one part; every day of the period a
    /// column, also one with nothing; a model of the owner's own (cost 0) and one with no price in no part of a column.
    @Test func theTotalsTheGroupsAndTheColumnsAddUp() throws {
        let days = ["2026-11-18", "2026-11-19", "2026-11-20"]
        var rows = ["a", "b", "c", "d", "e", "f"].enumerated().map { at, agent in
            row("2026-11-19", agent, "claude-opus-5-5", input: 100 * (at + 1), cost: Double(at + 1))
        }
        rows += [row("2026-11-20", "a", "gpt-6.2-sol", input: 50, cost: 0.5),
                 row("2026-11-20", "old", nil, input: 70, cost: 10, deleted: 1_700_000_000),
                 row("2026-11-20", "local", "own/qwen3:32b", input: 900, cost: 0),
                 row("2026-11-20", "nopr", "mystery-1", input: 40, cost: nil),
                 row("2026-10-01", "a", "claude-opus-5-5", input: 1_000_000, cost: 1_000)]       // not of the period
        // "nopr" and "local" are of the team; "gone" left it before the hub kept a time of a delete
        rows.append(row("2026-11-20", "gone", "claude-opus-5-5", input: 30, cost: 3))
        let team: Set<String> = ["a", "b", "c", "d", "e", "f", "local", "nopr"]
        let stats = TokenStats(series: TokenSeries(db: "g1", zone: "UTC", rows: rows), days: days, team: team)
        #expect(stats.totals.input == 2_100 + 50 + 70 + 900 + 40 + 30)
        #expect(stats.totals.cost == 21 + 0.5 + 10 + 3)
        let agents = stats.groups(.agents)
        #expect(agents.map(\.key) == [nil, "f", "e", "d", "c", "b", "a", "local", "nopr"])
        #expect(agents.first?.totals.cost == 13 && agents.last?.totals.cost == nil)
        #expect(agents.first { $0.key == "a" }?.totals.input == 150)

        let (series, columns) = stats.chart(.agents)
        #expect(series == [.group("f"), .group("e"), .group("d"), .group("c"), .group("b"), .others])
        #expect(columns.map(\.day) == days)
        #expect(columns[0].costs == [0, 0, 0, 0, 0, 0] && columns[0].totals.tokens == 0)
        #expect(columns[1].costs == [6, 5, 4, 3, 2, 1])
        #expect(columns[2].costs == [0, 0, 0, 0, 0, 13.5])         // a's other model and the two agents that left
        #expect(columns[2].totals.input == 50 + 70 + 900 + 40 + 30)
        // each row's own small columns: its list dollars of each day, none for a group with no priced token
        let rowDays = stats.dayCosts(.agents)
        #expect(rowDays["=f"] == [0, 6, 0] && rowDays["=a"] == [0, 1, 0.5] && rowDays["gone"] == [0, 0, 13])
        #expect(rowDays["=local"] == nil && rowDays["=nopr"] == nil)

        let models = stats.groups(.models)
        #expect(models.map(\.key) == ["claude-opus-5-5", "", "gpt-6.2-sol", "own/qwen3:32b", "mystery-1"])
        #expect(models.first?.totals.cost == 24)
        #expect(models.first { $0.key == "own/qwen3:32b" }?.totals.cost == 0)
        let (named, modelColumns) = stats.chart(.models)
        #expect(named == [.group("claude-opus-5-5"), .group(""), .group("gpt-6.2-sol")])
        #expect(modelColumns[2].costs == [3, 10, 0.5])
        // the colours' names: each model of the whole reading, the most list dollars of all its days first (so the nine
        // hues go to the models that the chart draws), the same in a period that lacks one of them
        let week = TokenStats(series: TokenSeries(db: "g1", zone: "UTC", rows: rows), days: ["2026-11-19"], team: team)
        #expect(stats.models == ["claude-opus-5-5", "", "gpt-6.2-sol", "mystery-1", "own/qwen3:32b"])
        #expect(week.models == stats.models && !week.groups(.models).contains { $0.key == "gpt-6.2-sol" })
    }

    /// **One group past the five of the most keeps its own name in the chart**, where "Other" would hide a name that
    /// fits; two or more of them are Other.
    @Test func aSingleOtherGroupKeepsItsName() throws {
        let six = ["a", "b", "c", "d", "e", "f"].enumerated().map { at, agent in
            row("2026-11-19", agent, "m", input: 10, cost: Double(at + 1))
        }
        let team = Set(["a", "b", "c", "d", "e", "f", "g"])
        let chart = TokenStats(series: TokenSeries(db: "g1", zone: "UTC", rows: six), days: ["2026-11-19"], team: team)
            .chart(.agents)
        #expect(chart.series == ["f", "e", "d", "c", "b", "a"].map { TokenStats.Series.group($0) })
        let seven = six + [row("2026-11-19", "g", "m", input: 10, cost: 0.5)]
        #expect(TokenStats(series: TokenSeries(db: "g1", zone: "UTC", rows: seven), days: ["2026-11-19"], team: team)
                .chart(.agents).series.last == .others)
    }

    /// **The page's numbers in the form of the app's language, with its thousands separator** (the owner, 20 November
    /// 2026: "use thousands separators"), never in the form of the Mac's region: English groups with a comma and says
    /// B; Spanish groups with a point, also four digits as a sheet does (its own form groups only five), so a column
    /// lines up digit under digit, and says "mil" and "M", never B (a billón is a million million). A table's dollars
    /// always have their cents, so a column lines up at its decimal mark.
    @Test func theNumbersAreWrittenInTheFormOfTheLanguage() throws {
        let english = Locale(identifier: "en"), spanish = Locale(identifier: "es")
        #expect(TokenFormat.tokens(4_469_636_540, in: english) == "4.47B")
        #expect(TokenFormat.tokens(737_212, in: english) == "737K")
        #expect(!TokenFormat.tokens(4_469_636_540, in: spanish).contains("B"))
        #expect(TokenFormat.tokens(737_212, in: spanish) == "737\u{A0}mil")        // a no-break space, as Spanish writes it
        #expect(TokenFormat.count(57_007, in: english) == "57,007")
        #expect(TokenFormat.count(4_469_636_540, in: english) == "4,469,636,540")
        #expect(TokenFormat.money(2_544.97, in: english) == "$2,545" && TokenFormat.money(9.04, in: english) == "$9.04")
        #expect(TokenFormat.money(2_544.97, cents: true, in: english) == "$2,544.97")
        #expect(TokenFormat.money(0, cents: true, in: english) == "$0.00" && TokenFormat.money(0, in: english) == "$0")
        #expect(TokenFormat.money(nil, in: english) == "—" && TokenFormat.money(nil, cents: true, in: english) == "—")
        #expect(TokenFormat.count(57_007, in: spanish) == "57.007" && TokenFormat.count(4_470, in: spanish) == "4.470")
        #expect(TokenFormat.count(999, in: spanish) == "999" && TokenFormat.count(4_469_636_540, in: spanish) == "4.469.636.540")
        #expect(TokenFormat.money(12_544.5, cents: true, in: spanish) == "$12.544,50")
        #expect(TokenFormat.money(2_544.97, cents: true, in: spanish) == "$2.544,97" && TokenFormat.money(9.04, in: spanish) == "$9,04")
        // a table's count: whole under a million, short from a million on with two decimals ("for millions show 1.45M"),
        // so a column's decimal marks line up; a count that rounds up to the next unit takes it (1.00B, never 1,000.00M)
        #expect([999_999, 1_000_000, 1_450_000, 9_995_000, 30_643_673, 999_995_000, 1_185_354_514]
                    .map { TokenFormat.column($0, in: english) }
                == ["999,999", "1.00M", "1.45M", "10.00M", "30.64M", "1.00B", "1.19B"])
        #expect(TokenFormat.column(28_146, in: spanish) == "28.146" && TokenFormat.column(30_643_673, in: spanish) == "30,64\u{A0}M")
        // the page's own language, with no locale given: the Spanish of the app's words
        #expect(try SpanishTable.run { [TokenFormat.tokens(737_212), TokenFormat.count(57_007)] }
                == ["737\u{A0}mil", "57.007"])
    }

    /// **Each model's row and legend show the logo of its provider**: the seller that its name starts with, else the
    /// maker that its name says; the owner's own model server for own/; the generic mark for a name that says none.
    @Test func aModelsLogoIsItsProviders() {
        func of(_ model: String) -> String? {
            TokenStats.provider(of: model).map { $0.provider?.rawValue ?? $0.runtime }
        }
        #expect(of("claude-opus-5-5") == "claude" && of("anthropic/claude-haiku-5-5") == "claude")
        #expect(of("gpt-6.2-sol") == "codex" && of("o3-mini") == "codex" && of("gpt-5.3-codex") == "codex")
        #expect(of("grok-4.3") == "xai" && of("google/gemini-3.1-pro") == "google")
        #expect(of("openrouter/anthropic/claude-opus-5-5") == "openrouter" && of("ollama-cloud/qwen3.8") == "ollama-cloud")
        #expect(of("own/qwen3:32b") == "own" && of("own/claude-local") == "own")
        #expect(of("qwen3.8-max") == nil && of("") == nil && of("ollama") == nil)
        // on hover the maker's or the seller's own name, never the program's ("Claude Code" also ran other models)
        #expect(TokenStats.provider(of: "claude-opus-5-5")?.name == "Anthropic"
                && TokenStats.provider(of: "gpt-6.2-sol")?.name == "OpenAI")
        #expect(TokenStats.provider(of: "openrouter/x")?.name == "OpenRouter" && TokenStats.provider(of: "own/x")?.name == nil)
    }

    /// **The period's days are dates of the fleet's own time zone**: 23:30 in UTC on 19 November is 20 November in
    /// Madrid, so the last day of a Madrid fleet's three days is the 20th, and of a UTC fleet's the 19th.
    @Test func theDaysAreDatesOfTheFleetsTimeZone() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let time = try #require(utc.date(from: DateComponents(year: 2026, month: 11, day: 19, hour: 23, minute: 30)))
            .timeIntervalSince1970
        #expect(TokenStats.days(count: 3, at: time, zone: try #require(TimeZone(identifier: "Europe/Madrid")))
                == ["2026-11-18", "2026-11-19", "2026-11-20"])
        #expect(TokenStats.days(count: 3, at: time, zone: utc.timeZone) == ["2026-11-17", "2026-11-18", "2026-11-19"])
        #expect(TokenStats.days(count: 90, at: time, zone: utc.timeZone).count == 90)
    }

    /// **Per-task token series (`GET /ui/costs?by=day,task,model`)**: decodes, filters bad rows, sums multiple models
    /// per task, keeps standing/chat (`task == nil`) separate so `byTask + standing == total`, and formats durations.
    @Test func taskTokenSeriesReconcilesTasksAndStandingAndFormatsDuration() throws {
        let json = """
        {"db": "g1", "from": 1.0, "to": 2.0, "by": ["day", "task", "model"], "unit": "list dollars",
         "zone": "UTC", "slot_seconds": 900,
         "rows": [{"day": "2026-12-01", "task": 10, "model": "claude-opus-5-5", "input": 100, "cache_read": 900,
                   "cache_write": 50, "output": 20, "calls": 3, "cost": 1.50},
                  {"day": "2026-12-02", "task": 10, "model": "claude-haiku-5-5", "input": 50, "cache_read": 0,
                   "cache_write": 0, "output": 10, "calls": 1, "cost": 0.10},
                  {"day": "2026-12-02", "task": 11, "model": "own/qwen3:32b", "input": 500, "cache_read": 0,
                   "cache_write": 0, "output": 100, "calls": 2, "cost": 0.0},
                  {"day": "2026-12-02", "task": null, "model": "claude-opus-5-5", "input": 40, "cache_read": 200,
                   "cache_write": 0, "output": 15, "calls": 2, "cost": 0.40},
                  {"day": "2026-11-01", "task": 9, "model": "claude-opus-5-5", "input": 999, "cache_read": 0,
                   "cache_write": 0, "output": 0, "calls": 1, "cost": 9.99},
                  {"day": "2026-12-02", "task": 12, "model": "x", "input": -5, "cache_read": 0,
                   "cache_write": 0, "output": 0, "calls": 1, "cost": 0.1}]}
        """
        let decoded = try JSONDecoder().decode(TaskTokenSeries.self, from: Data(json.utf8))
        let checked = try #require(decoded.checked(database: "g1"))
        #expect(checked.rows.count == 5)
        #expect(decoded.checked(database: "g2") == nil)

        let breakdown = TaskCostBreakdown(series: checked, days: ["2026-12-01", "2026-12-02"])
        #expect(breakdown.byTask[10]?.tokens == 1_130 && breakdown.byTask[10]?.calls == 4)
        #expect(breakdown.byTask[10]?.models == ["claude-opus-5-5", "claude-haiku-5-5"])
        #expect(breakdown.byTask[11]?.cost == 0.0)
        #expect(breakdown.standing.tokens == 255 && breakdown.standing.cost == 0.40)
        let summedTokens = breakdown.byTask.values.reduce(0) { $0 + $1.tokens } + breakdown.standing.tokens
        #expect(summedTokens == breakdown.total.tokens)
        #expect(abs((breakdown.total.cost ?? 0) - 2.0) < 0.0001)
        #expect(TaskCostBreakdown.taskLifetime(9, in: checked).tokens == 999)

        #expect(TaskDuration.format(0) == "<1s")
        #expect(TaskDuration.format(42) == "42s")
        #expect(TaskDuration.format(1120) == "18m 40s")
        #expect(TaskDuration.format(7200) == "2h")
        #expect(TaskDuration.format(4320) == "1h 12m")
        #expect(TaskDuration.format(90000) == "1d 1h")

        // Orphan tasks from breakdown still appear in modal mode (sorted by cost desc) so rows reconcile with total.
        let orphanRows = AgentTaskTable.entries(
            agent: "dev", state: nil, breakdown: breakdown, periodDays: 7, status: .all,
            sort: .cost, ascending: false, includeOrphanSpend: true, now: 1_796_200_000
        )
        #expect(orphanRows.map(\.id) == ["task-10", "task-11"])
        let noOrphans = AgentTaskTable.entries(
            agent: "dev", state: nil, breakdown: breakdown, periodDays: 7, status: .all,
            sort: .when, ascending: false, includeOrphanSpend: false, now: 1_796_200_000
        )
        #expect(noOrphans.isEmpty)
    }

    /// **Rolling 24-hour stats (`GET /ui/costs?by=hour,...`, `costs_by_hour`)**: decodes `hour` rows for both
    /// `TokenSeries` and `TaskTokenSeries`, generates 24 wall-clock hour buckets in the fleet's time zone (including
    /// half-hour zones like `Asia/Kolkata`), and filters tasks in `AgentTaskTable.entries` to a true 24-hour cutoff.
    @Test func hourlyTokenSeriesBucketsRolling24HoursInFleetTimezone() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try #require(TimeZone(identifier: "UTC"))
        let kolkata = try #require(TimeZone(identifier: "Asia/Kolkata"))
        // 2026-12-02 10:15 UTC == 2026-12-02 15:45 IST (+05:30)
        let now = try #require(utc.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 10, minute: 15)))
            .timeIntervalSince1970
        let hours = TokenStats.hours(count: 24, at: now, zone: kolkata)
        #expect(hours.count == 24)
        #expect(hours.first == "2026-12-01T16:00")
        #expect(hours.last == "2026-12-02T15:00")

        let fleetJson = """
        {"db": "g1", "by": ["hour", "agent", "model"], "zone": "Asia/Kolkata",
         "rows": [{"hour": "2026-12-01T16:00", "agent": "lead", "model": "claude-opus-5-5",
                   "input": 200, "cache_read": 0, "cache_write": 0, "output": 50, "calls": 2, "cost": 1.25},
                  {"hour": "2026-12-02T15:00", "agent": "lead", "model": "claude-opus-5-5",
                   "input": 100, "cache_read": 0, "cache_write": 0, "output": 20, "calls": 1, "cost": 0.75},
                  {"hour": "2026-12-01T15:00", "agent": "lead", "model": "claude-opus-5-5",
                   "input": 999, "cache_read": 0, "cache_write": 0, "output": 0, "calls": 1, "cost": 9.99},
                  {"hour": "2026-12-02", "agent": "lead", "model": "claude-opus-5-5",
                   "input": 50, "cache_read": 0, "cache_write": 0, "output": 0, "calls": 1, "cost": 0.50}]}
        """
        let fleetSeries = try #require(JSONDecoder().decode(TokenSeries.self, from: Data(fleetJson.utf8)).checkedHourly(database: "g1"))
        #expect(fleetSeries.rows.count == 3) // date-only row rejected by isHour
        let stats = TokenStats(series: fleetSeries, days: hours, team: ["lead"])
        #expect(stats.totals.tokens == 370 && stats.totals.calls == 3)
        #expect(abs((stats.totals.cost ?? 0) - 2.0) < 0.0001)

        let taskJson = """
        {"db": "g1", "by": ["hour", "task", "model"], "zone": "Asia/Kolkata",
         "rows": [{"hour": "2026-12-02T14:00", "task": 42, "model": "claude-opus-5-5",
                   "input": 100, "cache_read": 0, "cache_write": 0, "output": 25, "calls": 1, "cost": 0.50},
                  {"hour": "2026-12-02T15:00", "task": null, "model": "claude-opus-5-5",
                   "input": 40, "cache_read": 0, "cache_write": 0, "output": 10, "calls": 1, "cost": 0.25}]}
        """
        let taskSeries = try #require(JSONDecoder().decode(TaskTokenSeries.self, from: Data(taskJson.utf8)).checkedHourly(database: "g1"))
        let breakdown = TaskCostBreakdown(series: taskSeries, days: hours)
        #expect(breakdown.byTask[42]?.tokens == 125 && breakdown.standing.tokens == 50)
        #expect(abs((breakdown.total.cost ?? 0) - 0.75) < 0.0001)
    }

    /// **Fleet-wide per-task series (`GET /ui/costs?by=day,agent,task,model`)**: keeps `byTask + standing == total`
    /// scoped to the focused active agent (excluding deleted agents of the same name) while populating `allTasks`
    /// across all agents so delegated worker subtasks inside a lead's multi-task job show their real cost.
    @Test func fleetTaskSeriesPopulatesDelegatedSubtasksWhileReconcilingFocusedAgent() throws {
        let json = """
        {"db": "g1", "by": ["day", "agent", "task", "model"], "zone": "UTC",
         "rows": [{"day": "2026-12-02", "agent": "lead", "task": 1, "model": "claude-opus-5-5",
                   "input": 200, "cache_read": 0, "cache_write": 0, "output": 50, "calls": 2, "cost": 2.00},
                  {"day": "2026-12-02", "agent": "lead", "task": null, "model": "claude-opus-5-5",
                   "input": 40, "cache_read": 0, "cache_write": 0, "output": 10, "calls": 1, "cost": 0.50},
                  {"day": "2026-12-02", "agent": "lead", "deleted": 1700000000.0, "task": 99, "model": "claude-opus-5-5",
                   "input": 900, "cache_read": 0, "cache_write": 0, "output": 0, "calls": 1, "cost": 9.00},
                  {"day": "2026-12-02", "agent": "worker", "task": 2, "model": "claude-sonnet-5-5",
                   "input": 300, "cache_read": 100, "cache_write": 0, "output": 50, "calls": 4, "cost": 1.25}]}
        """
        let series = try #require(JSONDecoder().decode(TaskTokenSeries.self, from: Data(json.utf8)).checkedFleet(database: "g1"))
        #expect(series.rows.count == 4)
        let breakdown = TaskCostBreakdown(series: series, days: ["2026-12-02"], agent: "lead")
        // Lead's own totals exclude deleted agent rows and worker rows so the modal reconciles with Settings › Stats.
        #expect(breakdown.byTask[1]?.tokens == 250 && breakdown.byTask[2] == nil && breakdown.byTask[99] == nil)
        #expect(breakdown.standing.tokens == 50)
        #expect(abs((breakdown.total.cost ?? 0) - 2.50) < 0.0001)
        // Fleet-wide allTasks holds worker subtask #2 so expanded job details show its real cost.
        #expect(breakdown.allTasks[2]?.tokens == 450 && breakdown.allTasks[2]?.calls == 4)
        #expect(abs((breakdown.allTasks[2]?.cost ?? 0) - 1.25) < 0.0001)

        // Multi-task job: root task #1 owned by lead, child task #2 delegated to worker.
        let stateJson = """
        {"schema_version": 1, "db": "g1", "time": 1796200000.0,
         "agents": [{"name": "lead", "role": "lead", "runtime": "claude", "can": []},
                    {"name": "worker", "role": "worker", "runtime": "claude", "can": []}],
         "tasks": [{"id": 1, "title": "Root task", "details": "", "done_when": "Done", "needs": "none", "goal": "",
                    "owner": "lead", "requester": "owner", "state": "completed", "accepted": 1,
                    "created": 1796190000.0, "started": 1796190000.0, "last_activity": 1796195000.0, "delivered": 1796195000.0,
                    "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0},
                   {"id": 2, "title": "Delegated subtask", "details": "", "done_when": "Done", "needs": "none", "goal": "",
                    "owner": "worker", "requester": "lead", "parent": 1, "job": 1, "state": "completed", "accepted": 1,
                    "created": 1796191000.0, "started": 1796191000.0, "last_activity": 1796194000.0, "delivered": 1796194000.0,
                    "attempt": 1, "restarts": 0, "nudge_level": 0, "stop_sent": 0}],
         "notes": [], "permissions": [], "needs": [], "messages": [], "reports": []}
        """
        let state = try HubState.decode(Data(stateJson.utf8))
        let pageEntries = AgentTaskTable.entries(
            agent: "lead", state: state, breakdown: breakdown, periodDays: 7, status: .all,
            sort: .when, ascending: false, includeOrphanSpend: false, includeJobSubtaskSpend: true, now: 1_796_200_000
        )
        #expect(pageEntries.count == 1)
        #expect(abs((pageEntries[0].totals.cost ?? 0) - 3.25) < 0.0001) // whole job = lead #1 ($2.00) + worker #2 ($1.25)
        let sub2 = try #require(pageEntries[0].subtasks.first { $0.id == 2 })
        #expect(sub2.owner == "worker" && sub2.totals.tokens == 450 && abs((sub2.totals.cost ?? 0) - 1.25) < 0.0001)

        let modalEntries = AgentTaskTable.entries(
            agent: "lead", state: state, breakdown: breakdown, periodDays: 7, status: .all,
            sort: .cost, ascending: false, includeOrphanSpend: true, includeJobSubtaskSpend: false, now: 1_796_200_000
        )
        #expect(modalEntries.count == 1)
        #expect(abs((modalEntries[0].totals.cost ?? 0) - 2.00) < 0.0001) // lead's own spend reconciles with Settings › Stats
        let modalSub2 = try #require(modalEntries[0].subtasks.first { $0.id == 2 })
        #expect(modalSub2.totals.tokens == 450 && abs((modalSub2.totals.cost ?? 0) - 1.25) < 0.0001) // subtask still shows real cost!
    }
}
