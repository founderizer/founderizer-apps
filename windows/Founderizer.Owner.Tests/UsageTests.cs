using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>Break-first parity tests for usage readings, <see cref="UsageBar"/>, <see cref="ProviderAccountFacts"/>,
/// <see cref="OwnerStateSnapshot"/>, <see cref="AccountShares"/>, and <see cref="UsageClient"/> (Wave C L7c).</summary>
[TestClass]
public sealed class UsageTests
{
    private const string Db = "db-1";
    private const double Now = 10_000.0;

    private sealed class FakeUsageCalls(
        Func<string, IReadOnlyList<(string Name, string Value)>?, int, string?> answer,
        string? database = Db) : IUsageCalls
    {
        public List<(string Route, IReadOnlyList<(string Name, string Value)>? Query, int Limit)> Requests { get; } = [];
        public string? Database => database;

        public Task<OwnerAnswer<T>> GetAsync<T>(
            string route,
            JsonTypeInfo<T> type,
            IReadOnlyList<(string Name, string Value)>? query,
            int limit,
            CancellationToken cancel) where T : class
        {
            Requests.Add((route, query, limit));
            var body = answer(route, query, limit);
            if (body is null) return Task.FromResult(OwnerAnswer<T>.GenerationChanged);
            try
            {
                var value = JsonSerializer.Deserialize(body, type)
                    ?? throw HubException.InvalidResponse("GET /" + route, "the answer is null");
                return Task.FromResult(new OwnerAnswer<T>(value));
            }
            catch (JsonException e)
            {
                throw HubException.InvalidResponse("GET /" + route, e.Message, e);
            }
        }
    }

    private static string TokenJson(
        long input = 100,
        long output = 20,
        long cacheRead = 70,
        long cacheWrite = 10,
        long total = 200,
        long sessions = 3,
        double? since = 1000,
        double? lastActivity = 1900,
        double collectedAt = 2000,
        string source = "Recorded runtime sessions",
        string scope = "Fleet workspace only",
        string? error = null) =>
        $$"""
        {"input": {{input}}, "output": {{output}}, "cache_read": {{cacheRead}}, "cache_write": {{cacheWrite}},
         "total": {{total}}, "sessions": {{sessions}},
         "since": {{Num(since)}}, "last_activity": {{Num(lastActivity)}}, "collected_at": {{Num(collectedAt)}},
         "source": {{Json(source)}}, "scope": {{Json(scope)}}, "error": {{Json(error)}}}
        """;

    private static string WindowJson(
        string id,
        string label,
        double used,
        long? minutes = null,
        double? resets = null) =>
        $$"""
        {"id": {{Json(id)}}, "label": {{Json(label)}}, "used_percent": {{Num(used)}},
         "resets_at": {{Num(resets)}}, "window_minutes": {{Int(minutes)}}}
        """;

    private static string LimitsJson(
        string? key = "anthropic:one",
        double? at = Now - 60,
        string source = "Claude Code /usage cache",
        string? plan = null,
        string? email = null,
        string? error = null,
        params string[] windows) =>
        $$"""
        {"collected_at": {{Num(at)}}, "source": {{Json(source)}}, "plan": {{Json(plan)}},
         "account_key": {{Json(key)}}, "account_email": {{Json(email)}}, "error": {{Json(error)}},
         "windows": [{{string.Join(", ", windows)}}]}
        """;

    private static OwnerAgentState DecodeAgent(
        string name,
        string role = "worker",
        string runtime = "claude",
        string? usageJson = null,
        string? limitJson = null,
        bool? localModel = null,
        double? lastSeen = null) =>
        UsageClient.DecodeAgent($$"""
        {"name": {{Json(name)}}, "role": {{Json(role)}}, "runtime": {{Json(runtime)}}, "can": [],
         "local_model": {{Bool(localModel)}}, "last_seen": {{Num(lastSeen)}},
         "usage": {{usageJson ?? "null"}}, "limit": {{limitJson ?? "null"}}}
        """);

    private static string LimitHoldJson(double until, bool resetKnown, double since = Now - 300) =>
        $$"""{"since": {{Num(since)}}, "until": {{Num(until)}}, "reset_known": {{(resetKnown ? "true" : "false")}}}""";

    private static string Num(double? value) =>
        value is { } v ? v.ToString("R", CultureInfo.InvariantCulture) : "null";

    private static string Int(long? value) =>
        value is { } v ? v.ToString(CultureInfo.InvariantCulture) : "null";

    private static string Bool(bool? value) =>
        value is { } v ? (v ? "true" : "false") : "null";

    private static string Json(string? value) =>
        value is null ? "null" : JsonEncodedText.Encode(value) is var encoded ? $"\"{encoded}\"" : "null";

    private static string ShortTime(double t) => $"T{(long)t}";
    private static string FullDate(double t) => $"D{(long)t}";

    // ---------------------------------------------------------------- Usage.cs

    /// <summary>Token totals must equal input + output + cache_read + cache_write and hold 64-bit counters without
    /// overflowing 32-bit integers. Bug: double-counting cache tokens or truncating fleet token totals to 32-bit
    /// <c>int</c> (wrapping negative past 2.1 billion tokens).</summary>
    [TestMethod]
    public void Token_total_counts_input_output_and_cache_once_and_supports_64bit_counts()
    {
        var valid = UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson()}}}""");
        Assert.IsTrue(valid.IsValid);
        Assert.AreEqual(200L, valid.Tokens!.Total);
        Assert.AreEqual(100L, valid.Tokens.Input);

        // Double-counting cached input fails validation.
        var doubleCounted = UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(total: 280)}}}""");
        Assert.IsFalse(doubleCounted.IsValid);

        // Negative counts, unbounded sessions (> MaxTokenCount), empty source/scope, and out-of-range timestamps fail validation.
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(cacheRead: -1, total: 129)}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(sessions: -1)}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(sessions: TokenUsage.MaxTokenCount + 1)}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(source: "")}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(scope: "")}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(collectedAt: 0)}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(collectedAt: 32_503_680_000)}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"tokens": {{TokenJson(since: -5)}} }""").IsValid);

        // Sessions above MaxTokenCount becomes UsageError on agent decode rather than slipping through.
        var tooManySessions = DecodeAgent("worker-1", usageJson: $$"""{"tokens": {{TokenJson(sessions: TokenUsage.MaxTokenCount + 1)}} }""");
        Assert.IsNull(tooManySessions.Usage);
        Assert.AreEqual(OwnerAgentState.InvalidUsageMessage, tooManySessions.UsageError);

        // 64-bit token counts above int.MaxValue decode and combine without 32-bit overflow.
        const long huge = 2_500_000_000L;
        var bigJson = TokenJson(input: huge, output: huge, cacheRead: huge, cacheWrite: huge, total: huge * 4, sessions: 3_000_000_000L);
        var big = UsageClient.DecodeUsage($$"""{"tokens": {{bigJson}}, "screen": {"tokens": {{bigJson}} } }""");
        Assert.IsTrue(big.IsValid);
        Assert.AreEqual(10_000_000_000L, big.Tokens!.Total);
        Assert.AreEqual(20_000_000_000L, big.CombinedTokens!.Total);
        Assert.AreEqual(6_000_000_000L, big.CombinedTokens.Sessions);

        // Manually constructed out-of-range totals throw OverflowException rather than wrapping silently negative.
        var maxPart = new TokenUsage(long.MaxValue, 0, 0, 0, long.MaxValue, long.MaxValue, 2000, "src", "scope");
        var overflow = new AgentUsage(Tokens: maxPart, Screen: new ScreenUsage(Tokens: maxPart));
        Assert.ThrowsExactly<OverflowException>(() => _ = overflow.CombinedTokens);
    }

    /// <summary>Missing telemetry never turns into zero usage, while invalid windows (including <c>[null]</c> elements,
    /// duplicate ids, negative percentages, and more than 24 windows) are rejected. Bug: STJ's
    /// <c>RespectNullableAnnotations</c> letting <c>[null]</c> inside <c>windows</c> crash later or hide an invalid
    /// reading.</summary>
    [TestMethod]
    public void Missing_telemetry_never_becomes_zero_usage_and_null_windows_are_rejected()
    {
        var empty = UsageClient.DecodeUsage("{}");
        Assert.IsTrue(empty.IsValid);
        Assert.IsNull(empty.Tokens);
        Assert.IsNull(empty.Limits);

        // Windows without collected_at are invalid; empty windows with an error and no collected_at stay valid and stale.
        var untimedWithWindow = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: null, windows: [WindowJson("w", "5 hours", 42.5, 300, 4000)])}}}""");
        Assert.IsFalse(untimedWithWindow.IsValid);
        var untimedError = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: null, error: "Account reading failed")}}}""");
        Assert.IsTrue(untimedError.IsValid);
        Assert.IsTrue(untimedError.Limits!.IsStale(2000));

        // [null] inside primary or screen windows must fail IsValid without throwing NullReferenceException.
        var nullWindow = UsageClient.DecodeUsage("""{"limits": {"collected_at": 2000, "source": "Provider", "windows": [null]}}""");
        Assert.IsFalse(nullWindow.IsValid);
        var nullScreenWindow = UsageClient.DecodeUsage("""{"screen": {"limits": {"collected_at": 2000, "source": "Provider", "windows": [null]}}}""");
        Assert.IsFalse(nullScreenWindow.IsValid);

        // Duplicate window ids, out-of-range used_percent, negative resets_at, non-positive window_minutes, empty id/label, >24 windows.
        var w = WindowJson("five_hour", "5 hours", 42.5, 300, 4000);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [w, w])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", -1, 300, 4000)])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", 1_000_000.1, 300, 4000)])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", 50, 300, -1)])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", 50, 0, 4000)])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", 50, -10, 4000)])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("", "5 hours", 50, 300, 4000)])}} }""").IsValid);
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "", 50, 300, 4000)])}} }""").IsValid);
        var twentyFive = Enumerable.Range(0, 25).Select(i => WindowJson($"w{i}", "5 hours", 1, 300)).ToArray();
        Assert.IsFalse(UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: twentyFive)}} }""").IsValid);

        // Over 100% is valid and clamps remainingPercent to 0.
        var over = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", 105.5, 300, 4000)])}}}""");
        Assert.IsTrue(over.IsValid);
        Assert.AreEqual(105.5, over.Limits!.Windows[0].UsedPercent);
        Assert.AreEqual(0.0, over.Limits.Windows[0].RemainingPercent);
    }

    /// <summary>Staleness windows (-60s to +600s), error retention, reset checks, and minute rounding match Swift. Bug:
    /// treating a future-skewed or NaN clock as fresh, or disagreeing on reset boundary <c>resets_at == time</c>.</summary>
    [TestMethod]
    public void Readings_keep_their_age_and_reset_meaning()
    {
        var usage = UsageClient.DecodeUsage($$"""
        {"tokens": {{TokenJson(collectedAt: 2000)}},
         "limits": {{LimitsJson(at: 2000, windows: [WindowJson("five_hour", "5 hours", 42.5, 300, 4000)])}}}
        """);
        var limits = usage.Limits!;
        var tokens = usage.Tokens!;
        Assert.IsFalse(limits.IsStale(2500));
        Assert.IsFalse(limits.IsStale(2600));
        Assert.IsFalse(limits.IsStale(1940));
        Assert.IsTrue(limits.IsStale(2601));
        Assert.IsTrue(tokens.IsStale(2601));
        Assert.IsTrue(limits.IsStale(1939));
        Assert.IsTrue(limits.IsStale(double.NaN));
        Assert.IsTrue(tokens.IsStale(double.PositiveInfinity));

        var window = limits.Windows[0];
        Assert.AreEqual(57.5, window.RemainingPercent);
        Assert.IsFalse(window.ResetIsPast(3999));
        Assert.IsTrue(window.ResetIsPast(4000));
        Assert.AreEqual(9000.0, UsageWindow.RoundResetMinute(8999.9));
        Assert.AreEqual(9000.0, UsageWindow.RoundResetMinute(9000.2));
        Assert.AreEqual(9000.0, UsageWindow.RoundResetMinute(8970.0), "exact .5-minute midpoint rounds away from zero");

        var failed = UsageClient.DecodeUsage($$"""
        {"limits": {{LimitsJson(at: 2000, error: "Provider refresh failed", windows: [WindowJson("w", "5 hours", 42.5, 300, 4000)])}}}
        """).Limits!;
        Assert.AreEqual(42.5, failed.Windows[0].UsedPercent);
        Assert.AreEqual(2000.0, failed.CollectedAt);
        Assert.IsTrue(failed.IsStale(2001));
    }

    /// <summary>Combining tokens sums primary, screen, and previous runtimes while taking freshness and errors from live
    /// readings only, and silently drops an unreadable <c>previous</c> block. Bug: old <c>previous.tokens.collected_at</c>
    /// making a live reading look stale, or a broken <c>previous</c> field hiding live telemetry.</summary>
    [TestMethod]
    public void Combined_tokens_keeps_live_clock_and_drops_corrupt_previous_reading()
    {
        var previous = $$"""{"runtime": "codex", "tokens": {{TokenJson(input: 400, output: 100, cacheRead: 0, cacheWrite: 0, total: 500, sessions: 1, since: 500, lastActivity: 2400, collectedAt: 2600, error: "old error")}}, "until": 2500}""";
        var live = TokenJson(input: 60, output: 20, cacheRead: 10, cacheWrite: 10, total: 100, sessions: 1, since: 3000, lastActivity: Now - 10, collectedAt: Now - 30);

        var withPrevious = UsageClient.DecodeUsage($$"""{"tokens": {{live}}, "previous": {{previous}}}""");
        var combined = withPrevious.CombinedTokens!;
        Assert.AreEqual(600L, combined.Total);
        Assert.AreEqual(2L, combined.Sessions);
        Assert.AreEqual(Now - 30, combined.CollectedAt);
        Assert.IsFalse(combined.IsStale(Now), "the old previous reading must not make the live reading look old");
        Assert.IsNull(combined.Error);
        Assert.AreEqual(500.0, combined.Since);
        Assert.AreEqual(Now - 10, combined.LastActivity);
        Assert.AreEqual("Recorded runtime sessions, with the earlier runtime's total", combined.Source);
        Assert.AreEqual("Work recorded by Founderizer", combined.Scope);
        Assert.AreEqual("codex", withPrevious.Previous!.Runtime);

        // Previous alone still surfaces its total and its own reading time.
        var alone = UsageClient.DecodeUsage($$"""{"previous": {{previous}}}""");
        Assert.AreEqual(500L, alone.CombinedTokens!.Total);
        Assert.AreEqual(2600.0, alone.CombinedTokens.CollectedAt);

        // Primary + screen combines source name and sums without adding percentages.
        var primaryAndScreen = UsageClient.DecodeUsage($$"""{"tokens": {{live}}, "screen": {"tokens": {{TokenJson(input: 10, output: 20, cacheRead: 30, cacheWrite: 0, total: 60, sessions: 2, collectedAt: Now - 100)}} } }""");
        Assert.AreEqual(160L, primaryAndScreen.CombinedTokens!.Total);
        Assert.AreEqual(3L, primaryAndScreen.CombinedTokens.Sessions);
        Assert.AreEqual(Now - 100, primaryAndScreen.CombinedTokens.CollectedAt);
        Assert.AreEqual("Workspace sessions and Codex screen events", primaryAndScreen.CombinedTokens.Source);

        // Unreadable or invalid previous never hides the live reading.
        foreach (var badPrevious in new[]
                 {
                     """{"runtime": "codex", "until": "later"}""",
                     """{"runtime": "", "until": 2500}""",
                     """{"runtime": "codex", "until": -1}""",
                 })
        {
            var kept = UsageClient.DecodeUsage($$"""{"tokens": {{live}}, "previous": {{badPrevious}}}""");
            Assert.IsTrue(kept.IsValid);
            Assert.IsNull(kept.Previous);
            Assert.AreEqual(100L, kept.CombinedTokens!.Total);
        }
    }

    /// <summary>Account email validation enforces the 254-scalar limit, single <c>@</c>, and rejects whitespace,
    /// control characters, BiDi overrides (<c>U+202E</c>), and zero-width spaces (<c>U+200B</c>) without hiding the
    /// allowance reading. Bug: using <c>char.IsControl</c> alone (which misses Unicode format character U+202E) or
    /// counting UTF-16 code units instead of Unicode scalars.</summary>
    [TestMethod]
    public void Account_email_validates_format_unicode_scalars_and_freshness_without_hiding_reading()
    {
        var none = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, windows: [WindowJson("w", "5 hours", 42.5, 300)])}}}""").Limits!;
        Assert.IsNull(none.AccountEmail);

        var named = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(key: "test-account", at: 2000, email: "owner@example.test", windows: [WindowJson("w", "5 hours", 42.5, 300)])}}}""").Limits!;
        Assert.AreEqual("owner@example.test", named.AccountEmail);
        Assert.AreEqual("owner@example.test", named.CurrentEmail(2500));
        Assert.IsNull(named.CurrentEmail(2601));
        Assert.IsNull(named.CurrentEmail(1000));

        // Allowance error + empty windows still reports current email; untimed reading reports none.
        var errored = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, email: "owner@example.test", error: "Account reading failed")}}}""").Limits!;
        Assert.IsTrue(errored.IsValid);
        Assert.IsTrue(errored.IsStale(2001));
        Assert.AreEqual("owner@example.test", errored.CurrentEmail(2001));

        var untimed = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: null, email: "owner@example.test", error: "Account reading failed")}}}""").Limits!;
        Assert.IsTrue(untimed.IsValid);
        Assert.IsNull(untimed.AccountEmail);
        Assert.IsNull(untimed.CurrentEmail(2001));

        // 254 Unicode scalars is accepted (including an astral rune whose UTF-16 length is 2).
        var longestAscii = new string('a', 241) + "@example.test";
        Assert.AreEqual(longestAscii, UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, email: longestAscii)}}}""").Limits!.AccountEmail);
        var astral254 = "\U0001F600" + new string('a', 240) + "@example.test";
        Assert.AreEqual(astral254, UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: 2000, email: astral254)}}}""").Limits!.AccountEmail);

        foreach (var bad in new[]
                 {
                     "codex-team", "", "@example.test", "owner@", "a@b@c", "owner@@example.test",
                     "owner @example.test", "owner@example.test\n", "owner\u202E@example.test",
                     "owner\u200B@example.test", "a" + longestAscii,
                 })
        {
            var limits = new AccountLimits("Provider", [new UsageWindow("w", "5 hours", 42.5, null, 300)], 2000, RawAccountEmail: bad);
            Assert.IsTrue(limits.IsValid, bad);
            Assert.IsNull(limits.AccountEmail, bad);
            Assert.AreEqual(42.5, limits.Windows[0].UsedPercent, bad);
        }
    }

    /// <summary>A local model keeps its token totals and desktop screen route, but never exposes cached vendor primary
    /// limits or primary account email. Bug: showing stale Claude/Codex plan quotas on an agent switched to a local
    /// model.</summary>
    [TestMethod]
    public void Local_model_keeps_tokens_and_screen_route_but_hides_cached_primary_limits()
    {
        var primary = LimitsJson(key: "primary-key", at: 2000, email: "primary@example.test", windows: [WindowJson("w", "5 hours", 42.5, 300)]);
        var screen = LimitsJson(key: "screen-key", at: 2000, email: "screen@example.test", windows: [WindowJson("w", "5 hours", 15, 300)]);
        var usage = $$"""{"tokens": {{TokenJson()}}, "limits": {{primary}}, "screen": {"tokens": {{TokenJson()}}, "limits": {{screen}} } }""";

        var local = DecodeAgent("studio", usageJson: usage, localModel: true);
        Assert.IsNull(local.AccountLimits);
        Assert.IsNull(local.AccountEmail(2500));
        Assert.AreEqual(200L, local.Usage!.Tokens!.Total);
        Assert.AreEqual(400L, local.Usage.CombinedTokens!.Total);
        Assert.AreEqual("screen@example.test", local.Usage.Screen!.Limits!.CurrentEmail(2500));

        var cloud = DecodeAgent("studio", usageJson: usage, localModel: false);
        Assert.AreEqual(42.5, cloud.AccountLimits!.Windows[0].UsedPercent);
        Assert.AreEqual("primary@example.test", cloud.AccountEmail(2500));
    }

    /// <summary>Invalid usage telemetry and malformed optional fields (<c>model_account</c>, <c>account_problem</c>,
    /// <c>kpis</c>, <c>spelling</c>) never block decoding an agent's status. Bug: one corrupt telemetry payload causing
    /// the whole <c>GET /ui/state</c> read to fail.</summary>
    [TestMethod]
    public void Invalid_usage_never_blocks_agent_status_or_lenient_fields()
    {
        foreach (var invalidUsage in new[]
                 {
                     """{"tokens": {"input": "wrong type"}}""",
                     $$"""{"tokens": {{TokenJson(total: 999)}} }""",
                     """{"limits": {"collected_at": 2000, "source": "x", "windows": [null]}}""",
                     """{"limits": {"collected_at": 1e999, "source": "x", "windows": []}}""",
                     """{"screen": {"limits": {"collected_at": 2000, "source": "x", "windows": [null]}}}""",
                     "\"bad\"",
                     "[]",
                 })
        {
            var agent = UsageClient.DecodeAgent($$"""
            {"name": "worker-1", "role": "worker", "runtime": "codex", "can": ["shell"], "last_seen": 2000,
             "title": "  \n\t ", "spelling": 42, "kpis": "bad",
             "model_account": {"kind": 3}, "account_problem": {"code": 7}, "usage": {{invalidUsage}} }
            """);
            Assert.IsTrue(agent.HelperIsRecent(2001), invalidUsage);
            Assert.IsTrue(agent.Placed, "absent placed defaults to true");
            Assert.IsNull(agent.Title, "whitespace-only title becomes null");
            Assert.IsNull(agent.Spelling);
            Assert.IsNull(agent.ModelAccount);
            Assert.IsNull(agent.AccountProblem);
            Assert.IsNull(agent.Kpis);
            Assert.IsNull(agent.Usage);
            Assert.AreEqual("The usage reading is invalid. Waiting for a new reading.", agent.UsageError);
        }

        // Negative kpis degrades to null while non-negative kpis is preserved.
        var negativeKpis = UsageClient.DecodeAgent("""{"name": "worker-1", "role": "worker", "runtime": "codex", "can": [], "kpis": -5}""");
        Assert.IsNull(negativeKpis.Kpis);
        var validKpis = UsageClient.DecodeAgent("""{"name": "worker-1", "role": "worker", "runtime": "codex", "can": [], "kpis": 3}""");
        Assert.AreEqual(3L, validKpis.Kpis);
    }

    // ---------------------------------------------------------------- UsageBar.cs

    /// <summary><see cref="UsageBar"/> picks the highest used window, keeps the first window on equal shares, formats
    /// compact lengths, and writes the Mac's exact words and hover text. Bug: tie-breaking to the last window or showing
    /// raw provider labels when minutes are reported.</summary>
    [TestMethod]
    public void Bar_picks_highest_window_breaks_ties_first_and_formats_short_lengths()
    {
        var studio = DecodeAgent("studio", usageJson: $$"""
        {"limits": {{LimitsJson(windows: [
            WindowJson("five_hour", "5 hours", 40, 300, Now + 3600),
            WindowJson("seven_day", "7 days (Fable)", 62.4, 10_080, Now + 86_400),
            WindowJson("other", "Account limit", 12)])}}}
        """);
        var bar = UsageBar.Bars([studio], Now, isFresh: true)["studio"];
        Assert.AreEqual("seven_day", bar.Window!.Id);
        Assert.AreEqual(62, bar.Percent);
        Assert.AreEqual("7 d · 62%", bar.Words(ShortTime));
        Assert.AreEqual("7 days (Fable): 62% used · resets D96400", bar.Help(FullDate));

        var tieAgent = DecodeAgent("vps", usageJson: $$"""
        {"limits": {{LimitsJson(windows: [
            WindowJson("a", "5 hours", 0, 300),
            WindowJson("b", "7 days", 0, 10_080)])}}}
        """);
        var tie = UsageBar.Bars([tieAgent], Now, isFresh: true)["vps"];
        Assert.AreEqual("a", tie.Window!.Id);
        Assert.AreEqual("5 h · 0%", tie.Words(ShortTime));
        Assert.AreEqual("5 hours: 0% used · reset not reported", tie.Help(FullDate));

        var codex = DecodeAgent("vps", runtime: "codex", usageJson: $$"""
        {"limits": {{LimitsJson(windows: [
            WindowJson("month", "codex / 43200 minutes", 27, 43_200),
            WindowJson("hour", "codex / 90 minutes", 3, 90),
            WindowJson("primary", "codex / primary", 1)])}}}
        """);
        var labels = UsageBar.Bars([codex], Now, isFresh: true)["vps"].Reading!.Windows.Select(w => w.ShortLabel).ToList();
        CollectionAssert.AreEqual(new[] { "30 d", "90 min", "codex / primary" }, labels);
    }

    /// <summary>Bar color and fill follow away-from-zero rounded percent (matching Swift's <c>Double.rounded()</c>), and
    /// non-finite or negative percentages degrade safely without throwing or wrapping. Bug: banker's rounding leaving
    /// 79.5% or 0.5% on the wrong side, or casting <c>double.NaN</c> to <c>int</c> producing
    /// <c>int.MinValue</c>.</summary>
    [TestMethod]
    public void Bar_color_and_fill_follow_away_from_zero_percent_and_handle_edge_values()
    {
        Assert.AreEqual(UsageBar.Level.Low, UsageBar.LevelOf(0));
        Assert.AreEqual(UsageBar.Level.Low, UsageBar.LevelOf(79));
        Assert.AreEqual(UsageBar.Level.High, UsageBar.LevelOf(80));
        Assert.AreEqual(UsageBar.Level.High, UsageBar.LevelOf(99));
        Assert.AreEqual(UsageBar.Level.Full, UsageBar.LevelOf(100));
        Assert.AreEqual(UsageBar.Level.Full, UsageBar.LevelOf(140));

        UsageBar BarWith(double used)
        {
            var agent = DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(windows: [WindowJson("w", "5 hours", used, 300)])}}}""");
            return UsageBar.Bars([agent], Now, isFresh: true)["studio"];
        }

        Assert.AreEqual(UsageBar.Level.Low, BarWith(79.4).BarLevel);
        Assert.AreEqual("5 h · 80%", BarWith(79.5).Words(ShortTime));
        Assert.AreEqual(UsageBar.Level.High, BarWith(79.5).BarLevel);
        Assert.AreEqual(UsageBar.Level.High, BarWith(99.4).BarLevel);
        Assert.AreEqual(UsageBar.Level.Full, BarWith(99.5).BarLevel);
        Assert.AreEqual(0.4, BarWith(40).Fill);
        Assert.AreEqual(0.0, BarWith(0.4).Fill);
        Assert.AreEqual(1, BarWith(0.5).Percent, "0.5 rounds away from zero to 1, matching Swift");
        Assert.AreEqual("5 h · 120%", BarWith(120).Words(ShortTime));
        Assert.AreEqual(1.0, BarWith(120).Fill);

        // Directly constructed non-finite or negative windows must never throw, wrap to int.MinValue, or claim IsStale when Percent is null.
        var staleReading = new AccountLimits("Provider", [new UsageWindow("w", "5 hours", 50, null, 300)], Now - 900);
        foreach (var bad in new[] { double.NaN, double.PositiveInfinity, double.NegativeInfinity })
        {
            var bar = new UsageBar(new UsageWindow("w", "5 hours", bad, null, 300), staleReading, null, [], false, null, isFresh: false, Now);
            Assert.IsNull(bar.Percent);
            Assert.IsNull(bar.BarLevel);
            Assert.AreEqual(0.0, bar.Fill);
            Assert.IsFalse(bar.IsStale, "a bar showing 'Not reported' for a non-finite share must not report IsStale");
            Assert.AreEqual("Not reported", bar.Words(ShortTime));
        }
        var negative = new UsageBar(new UsageWindow("w", "5 hours", -5, null, 300), null, null, [], false, null, true, Now);
        Assert.AreEqual(0.0, negative.Fill);
        Assert.AreEqual(UsageBar.Level.Low, negative.BarLevel);
    }

    /// <summary>Missing, invalid, local, and stale readings keep distinct labels and staleness flags. Bug: showing
    /// <c>0%</c> for a missing/invalid reading, hiding stale markers after a passed reset, or showing cached vendor
    /// limits on a local model.</summary>
    [TestMethod]
    public void Missing_invalid_old_and_local_readings_never_pretend_to_be_current_or_zero()
    {
        var unread = UsageBar.Bars([DecodeAgent("mini")], Now, isFresh: true)["mini"];
        var emptyWithError = UsageBar.Bars([DecodeAgent("mini", usageJson: $$"""{"limits": {{LimitsJson(error: "No account limits were reported.")}}}""")], Now, isFresh: true)["mini"];
        foreach (var unknown in new[] { unread, emptyWithError })
        {
            Assert.AreEqual("Not reported", unknown.Words(ShortTime));
            Assert.IsNull(unknown.Window);
            Assert.IsNull(unknown.Percent);
            Assert.IsNull(unknown.BarLevel);
            Assert.AreEqual(0.0, unknown.Fill);
            Assert.IsFalse(unknown.IsStale);
            Assert.IsFalse(unknown.WordsAreOld);
        }
        Assert.AreEqual("No usage reading yet.", unread.Help(FullDate));
        Assert.AreEqual("No account limits were reported.", emptyWithError.Help(FullDate));

        var invalid = UsageBar.Bars([DecodeAgent("mini", usageJson: $$"""{"limits": {{LimitsJson(windows: [WindowJson("w", "5 hours", -1, 300)])}}}""")], Now, isFresh: true)["mini"];
        Assert.AreEqual("Not reported", invalid.Words(ShortTime));
        Assert.AreEqual("The usage reading is invalid. Waiting for a new reading.", invalid.Help(FullDate));

        var local = UsageBar.Bars([DecodeAgent("local", runtime: "codex", usageJson: $$"""{"limits": {{LimitsJson(windows: [WindowJson("w", "5 hours", 50, 300)])}}}""", localModel: true)], Now, isFresh: true)["local"];
        Assert.AreEqual("Local model", local.Words(ShortTime));
        Assert.IsNull(local.BarLevel);
        Assert.AreEqual("A local model has no account limits.", local.Help(FullDate));

        var current = UsageBar.Bars([DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(at: Now - 600, windows: [WindowJson("w", "5 hours", 40, 300, Now + 60)])}}}""")], Now, isFresh: true)["studio"];
        Assert.IsFalse(current.IsStale);
        Assert.IsFalse(current.WordsAreOld);

        var old = UsageBar.Bars([DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(at: Now - 601, windows: [WindowJson("w", "5 hours", 40, 300, Now + 60)])}}}""")], Now, isFresh: true)["studio"];
        Assert.IsTrue(old.IsStale);
        Assert.IsTrue(old.WordsAreOld);
        Assert.AreEqual("5 h · 40%", old.Words(ShortTime));
        Assert.AreEqual("5 hours: 40% used · resets D10060\nLast reading: D9399", old.Help(FullDate));

        var failed = UsageBar.Bars([DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(error: "Account limits could not be refreshed.", windows: [WindowJson("w", "5 hours", 40, 300)])}}}""")], Now, isFresh: true)["studio"];
        Assert.IsTrue(failed.IsStale);
        Assert.AreEqual("5 hours: 40% used · reset not reported\nLast reading: D9940\nAccount limits could not be refreshed.", failed.Help(FullDate));

        // Reset time reached -> stale; hub state not fresh -> stale.
        Assert.IsTrue(UsageBar.Bars([DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(windows: [WindowJson("w", "5 hours", 95, 300, Now)])}}}""")], Now, isFresh: true)["studio"].IsStale);
        Assert.IsTrue(UsageBar.Bars([DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(windows: [WindowJson("w", "5 hours", 40, 300)])}}}""")], Now, isFresh: false)["studio"].IsStale);
    }

    /// <summary>A usage-limit hold takes precedence in <see cref="UsageBar.Words"/>, stays current while hub state is
    /// fresh even when the usage reading is old, and distinguishes known vs estimated reset times. Bug: dimming a live
    /// hold because the quota reading is stale, or claiming an estimated hold reset is exact.</summary>
    [TestMethod]
    public void Usage_limit_hold_replaces_window_words_and_distinguishes_known_vs_estimated_reset()
    {
        var held = UsageBar.Bars([DecodeAgent(
            "studio",
            usageJson: $$"""{"limits": {{LimitsJson(at: Now - 900, windows: [WindowJson("w", "5 hours", 100, 300, Now + 2700)])}}}""",
            limitJson: LimitHoldJson(Now + 2700, resetKnown: true))], Now, isFresh: true)["studio"];
        Assert.AreEqual("Usage limit until T12700", held.Words(ShortTime));
        Assert.AreEqual(UsageBar.Level.Full, held.BarLevel);
        Assert.IsTrue(held.IsStale);
        Assert.IsFalse(held.WordsAreOld, "a hold is a current fact of a fresh hub state even if the reading is old");
        Assert.AreEqual("Usage limit reached. The hub holds this agent's work until D12700.\n5 hours: 100% used · resets D12700\nLast reading: D9100", held.Help(FullDate));

        var staleHold = UsageBar.Bars([DecodeAgent("studio", limitJson: LimitHoldJson(Now + 2700, resetKnown: true))], Now, isFresh: false)["studio"];
        Assert.IsTrue(staleHold.WordsAreOld);

        var estimated = UsageBar.Bars([DecodeAgent("mini", limitJson: LimitHoldJson(Now + 3600, resetKnown: false))], Now, isFresh: true)["mini"];
        Assert.AreEqual("Usage limit until T13600", estimated.Words(ShortTime));
        Assert.IsNull(estimated.BarLevel);
        Assert.AreEqual("Usage limit reached. The hub holds this agent's work until about D13600. The provider gave no reset time.\nNo usage reading yet.", estimated.Help(FullDate));
    }

    /// <summary>Agents sharing an <c>account_key</c> show the newest reading across primary and screen routes (never
    /// summing percentages), while identity errors isolate an agent's last reading as history. Bug: a signed-out agent
    /// overwriting an active peer's bar or pulling a peer's bar after signing out.</summary>
    [TestMethod]
    public void Agents_on_one_account_share_newest_reading_respecting_screen_route_and_identity_errors()
    {
        var manager = DecodeAgent("manager", usageJson: $$"""{"limits": {{LimitsJson(at: Now - 30, windows: [WindowJson("w", "5 hours", 40, 300)])}}}""");
        var studio = DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(at: Now - 200, windows: [WindowJson("w", "5 hours", 35, 300)])}}}""");
        var vps = DecodeAgent("vps", runtime: "codex", usageJson: $$"""{"limits": {{LimitsJson(key: "openai:two", windows: [WindowJson("w", "codex / 7 days", 75, 10_080)])}}}""");

        var bars = UsageBar.Bars([manager, studio, vps], Now, isFresh: true);
        Assert.IsTrue(UsageBar.HasSharedAccount(bars));
        Assert.AreEqual("5 h · 40%", bars["manager"].Words(ShortTime));
        Assert.AreEqual("5 h · 40%", bars["studio"].Words(ShortTime));
        CollectionAssert.AreEqual(new[] { "manager" }, bars["studio"].SharedWith.ToArray());
        Assert.AreEqual("5 hours: 40% used · reset not reported\nSame account as Studio.", bars["manager"].Help(FullDate));
        Assert.AreEqual("7 d · 75%", bars["vps"].Words(ShortTime));
        Assert.AreEqual(0, bars["vps"].SharedWith.Count);

        // A desktop screen route can contribute the newest reading of another agent's primary account.
        var desktop = DecodeAgent("studio", usageJson: $$"""
        {"limits": {{LimitsJson(at: Now - 200, windows: [WindowJson("w", "5 hours", 35, 300)])}},
         "screen": {"limits": {{LimitsJson(key: "openai:two", at: Now - 10, windows: [WindowJson("w", "codex / 7 days", 81, 10_080)])}} } }
        """);
        Assert.AreEqual("7 d · 81%", UsageBar.Bars([manager, desktop, vps], Now, isFresh: true)["vps"].Words(ShortTime));

        // A local model's cached primary limits must never contaminate a cloud agent sharing the same account_key.
        var localCached = DecodeAgent(
            "local",
            usageJson: $$"""{"limits": {{LimitsJson(at: Now - 1, windows: [WindowJson("w", "5 hours", 95, 300)])}} }""",
            localModel: true);
        var withLocal = UsageBar.Bars([manager, localCached], Now, isFresh: true);
        Assert.IsFalse(UsageBar.HasSharedAccount(withLocal));
        Assert.AreEqual("5 h · 40%", withLocal["manager"].Words(ShortTime));
        Assert.AreEqual(0, withLocal["manager"].SharedWith.Count);
        Assert.AreEqual("Local model", withLocal["local"].Words(ShortTime));

        // Identity errors isolate both directions of sharing.
        foreach (var identityError in new[] { "CLI sign-in is required.", "The signed-in account changed." })
        {
            var signedOut = DecodeAgent("studio", usageJson: $$"""{"limits": {{LimitsJson(at: Now - 5, error: identityError, windows: [WindowJson("w", "5 hours", 90, 300)])}}}""");
            var split = UsageBar.Bars([manager, signedOut], Now, isFresh: true);
            Assert.IsFalse(UsageBar.HasSharedAccount(split));
            Assert.AreEqual("5 h · 40%", split["manager"].Words(ShortTime));
            Assert.AreEqual(0, split["manager"].SharedWith.Count);
            Assert.AreEqual("5 h · 90%", split["studio"].Words(ShortTime));
            Assert.IsTrue(split["studio"].IsStale);
            Assert.AreEqual($"5 hours: 90% used · reset not reported\nLast reading: D9995\n{identityError}", split["studio"].Help(FullDate));
        }
    }

    /// <summary>Usage table columns sort by window length, preserve first-seen order within equal lengths, omit
    /// untouched model-scoped windows, and place windows without a length last. Bug: showing empty scoped columns or
    /// misordering <c>7 d</c> before <c>5 h</c>.</summary>
    [TestMethod]
    public void Columns_sorts_by_window_length_skips_untouched_scoped_windows_and_puts_lengthless_last()
    {
        var codex = DecodeAgent("vps", runtime: "codex", usageJson: $$"""{"limits": {{LimitsJson(key: "openai:two", windows: [WindowJson("w", "codex / 7 days", 75, 10_080)])}}}""");
        var claude = DecodeAgent("manager", usageJson: $$"""
        {"limits": {{LimitsJson(windows: [
            WindowJson("session", "5 hours", 11, 300),
            WindowJson("weekly_all", "7 days", 3, 10_080),
            WindowJson("weekly_scoped", "7 days (Fable)", 0, 10_080)])}}}
        """);
        var local = DecodeAgent("mini", localModel: true);
        var unread = DecodeAgent("scout");
        var bars = UsageBar.Bars([codex, claude, local, unread], Now, isFresh: true);
        CollectionAssert.AreEqual(
            new[] { "5 h", "7 d" },
            UsageBar.Columns([bars["vps"], bars["manager"], bars["mini"], bars["scout"]], Now).ToArray());

        // Scoped window with >= 0.5% spent appears after whole-week column that came first.
        var fable = DecodeAgent("studio", usageJson: $$"""
        {"limits": {{LimitsJson(key: "anthropic:two", windows: [
            WindowJson("weekly_scoped", "7 days (Fable)", 0.5, 10_080),
            WindowJson("session", "5 hours", 1, 300)])}}}
        """);
        var more = UsageBar.Bars([claude, fable, codex], Now, isFresh: true);
        CollectionAssert.AreEqual(
            new[] { "5 h", "7 d", "7 d (Fable)" },
            UsageBar.Columns([more["manager"], more["studio"], more["vps"]], Now).ToArray());

        // Window with no length comes last.
        var odd = DecodeAgent("odd", usageJson: $$"""
        {"limits": {{LimitsJson(key: "x:three", windows: [
            WindowJson("a", "Account limit", 12),
            WindowJson("b", "5 hours", 4, 300)])}}}
        """);
        var oddBars = UsageBar.Bars([odd], Now, isFresh: true);
        CollectionAssert.AreEqual(new[] { "5 h", "Account limit" }, UsageBar.Columns(oddBars.Values.ToList(), Now).ToArray());
        Assert.AreEqual(0, UsageBar.Columns([], Now).Count);
    }

    // ---------------------------------------------------------------- ProviderAccount.cs

    /// <summary><see cref="AccountEmail"/> returns null when <c>account_email</c> is not offered by the hub, and
    /// distinguishes current, old, and unknown emails otherwise. Bug: showing an old email as current when the hub
    /// state is stale or when the hub does not advertise the feature.</summary>
    [TestMethod]
    public void Account_email_requires_feature_and_distinguishes_current_old_and_unknown()
    {
        var features = new[] { AccountLimits.EmailFeature };
        var limits = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: Now - 60, email: "team@example.com")}}}""").Limits!;

        Assert.IsNull(AccountEmail.Of(limits, Now, fresh: true, features: []));
        Assert.IsNull(AccountEmail.Of(limits, Now, fresh: true, features: null));

        var current = AccountEmail.Of(limits, Now, fresh: true, features);
        Assert.AreEqual(new AccountEmail.Current("team@example.com"), current);
        Assert.AreEqual("team@example.com", current!.Words);
        Assert.AreEqual("team@example.com", current.Address);

        var staleState = AccountEmail.Of(limits, Now, fresh: false, features);
        Assert.AreEqual(new AccountEmail.Old("team@example.com"), staleState);
        Assert.AreEqual("Email reading is old", staleState!.Words);
        Assert.AreEqual("team@example.com", staleState.Address);
        Assert.IsTrue(staleState.IsOld);

        var oldReading = AccountEmail.Of(limits, Now + 1000, fresh: true, features);
        Assert.AreEqual(new AccountEmail.Old("team@example.com"), oldReading);

        var unknown = AccountEmail.Of(null, Now, fresh: true, features);
        Assert.AreEqual(AccountEmail.Unknown.Instance, unknown);
        Assert.AreEqual("Email not reported", unknown!.Words);
        Assert.IsNull(unknown.Address);
        Assert.IsTrue(unknown.IsUnknown);
    }

    /// <summary><see cref="ProviderAccountFacts"/> produces the Mac's exact title, muted detail lines, Account row
    /// words, and help lines across Claude, Codex, local models, signed-out machines, shared accounts, desktop routes,
    /// and model-account rows. Bug: repeating <c>Claude Code · Claude</c>, turning <c>5x</c> into <c>5X</c>, showing
    /// stale address while signed out, or emitting <c>last reading</c> when no address is reported.</summary>
    [TestMethod]
    public void Provider_account_facts_formats_title_detail_account_row_and_help_matching_Mac()
    {
        var features = new[] { AccountLimits.EmailFeature };
        ProviderAccountFacts MakeFacts(
            AccountLimits? reading,
            string runtime = "claude",
            bool fresh = true,
            bool? signedIn = true,
            IReadOnlyList<string>? sharedWith = null,
            long? tokens = null,
            bool local = false) =>
            new(
                runtime: runtime,
                email: AccountEmail.Of(reading, Now, fresh, features),
                plan: reading?.Plan,
                localModel: local,
                weekMissing: reading?.WeekMissing == true,
                signedIn: signedIn,
                stale: !fresh || reading?.IsStale(Now) == true,
                collectedAt: reading?.CollectedAt,
                sharedWith: sharedWith,
                tokens: tokens,
                error: reading?.Error);

        var managerLimits = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(key: "anthropic:1", at: Now - 60, plan: "Claude", email: "team@example.com")}}}""").Limits!;
        var managerRow = MakeFacts(managerLimits);
        Assert.AreEqual("team@example.com", managerRow.Title);
        Assert.AreEqual("Claude Code", managerRow.Detail, "plan 'Claude' already carried by 'Claude Code' is not repeated");
        Assert.AreEqual("team@example.com", managerRow.AccountWords);
        Assert.IsNull(managerRow.AccountDetail);

        // Lowercase plan capitalizes ("plus" -> "Plus"), mixed-case keeps its own casing ("Claude Max 5x").
        var codexLimits = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: Now - 60, source: "Codex account/rateLimits/read", plan: "plus", email: "team@example.com")}}}""").Limits!;
        Assert.AreEqual("Codex · Plus", MakeFacts(codexLimits, runtime: "codex").Detail);
        Assert.AreEqual("Codex · Plus · shared with Worker4", MakeFacts(codexLimits, runtime: "codex", sharedWith: ["worker4"]).Detail);
        Assert.AreEqual("Plus · shared with Mia", MakeFacts(codexLimits, runtime: "codex", sharedWith: ["mia"]).AccountDetail);

        var studioLimits = UsageClient.DecodeUsage($$"""
        {"limits": {{LimitsJson(at: Now - 60, plan: "Claude Max 5x", email: "owner@example.com", windows: [
            WindowJson("session:0", "5 hours", 0, 300),
            WindowJson("weekly_scoped:1", "7 days (Fable)", 0, 10_080, Now + 196_000)])}}}
        """).Limits!;
        Assert.IsTrue(studioLimits.WeekMissing);
        CollectionAssert.AreEqual(new[] { "session:0" }, studioLimits.OwnWindows(Now).Select(w => w.Id).ToArray());
        Assert.AreEqual("Claude Code · Claude Max 5x · week not reported", MakeFacts(studioLimits).Detail);
        Assert.AreEqual("Claude Max 5x", MakeFacts(studioLimits).AccountDetail);

        // Whole week or month window -> weekMissing is false.
        var desktopLimits = UsageClient.DecodeUsage($$"""
        {"limits": {{LimitsJson(at: Now - 60, source: "Codex account/rateLimits/read", plan: "free", email: "billing@example.com",
            windows: [WindowJson("codex:primary", "codex / 43200 minutes", 0, 43_200, Now + 2_400_000)])}}}
        """).Limits!;
        Assert.IsFalse(desktopLimits.WeekMissing);
        Assert.AreEqual("Codex · Free", MakeFacts(desktopLimits, runtime: "codex").DetailWithoutAge);

        // Old reading shows "last reading" in Detail and AccountDetail (when email present), omitted in DetailWithoutAge.
        var oldLimits = UsageClient.DecodeUsage($$"""{"limits": {{LimitsJson(at: Now - 4000, plan: "Claude", email: "team@example.com")}}}""").Limits!;
        var oldRow = MakeFacts(oldLimits);
        Assert.AreEqual("team@example.com", oldRow.Title);
        Assert.AreEqual("Claude Code · last reading", oldRow.Detail);
        Assert.AreEqual("Claude Code", oldRow.DetailWithoutAge);
        Assert.AreEqual("team@example.com", oldRow.AccountWords);
        Assert.AreEqual("last reading", oldRow.AccountDetail);
        StringAssert.Contains(oldRow.Help(FullDate), "Last reading: D6000");

        // Signed out overrides AccountWords and clears AccountDetail; unknown email has no "last reading" in AccountDetail.
        var signedOut = MakeFacts(managerLimits, signedIn: false);
        Assert.AreEqual("Claude Code · not signed in", signedOut.Detail);
        Assert.AreEqual("Not signed in", signedOut.AccountWords);
        Assert.IsNull(signedOut.AccountDetail);
        Assert.AreEqual("Claude Code", MakeFacts(managerLimits, signedIn: null).Detail);

        var noAddress = MakeFacts(null, runtime: "codex", fresh: false, signedIn: null);
        Assert.AreEqual("Account not reported", noAddress.Title);
        Assert.AreEqual("Not reported", noAddress.AccountWords);
        Assert.IsNull(noAddress.AccountDetail, "last reading is not shown when no address is reported");

        // Local model.
        var local = MakeFacts(null, local: true);
        Assert.AreEqual("Local model", local.Title);
        Assert.AreEqual("No account of a provider", local.Detail);
        Assert.AreEqual("Local model", local.AccountWords);
        Assert.IsNull(local.AccountDetail);
        Assert.AreEqual("A local model has no provider account and no allowance.", local.Help(FullDate));

        // Help formats tokens, shared agents with AgentBook, and stays empty when nothing to say.
        var withTokens = MakeFacts(managerLimits, sharedWith: ["alice", "bob"], tokens: 9_471_087);
        var names = new AgentBook([("alice", "Alice"), ("bob", "DevOps")], new Dictionary<string, string> { ["bob"] = "Bob" });
        var help = withTokens.Help(FullDate, names);
        StringAssert.Contains(help, "Read: D9940");
        StringAssert.Contains(help, "Same account as Alice and Bob: one allowance between them.");
        StringAssert.Contains(help, "9,471,087 tokens recorded");
        Assert.AreEqual("", new ProviderAccountFacts("claude", AccountEmail.Unknown.Instance, null).Help(FullDate));

        // DesktopOf detects Codex screen route and skips unknown screen emails.
        var desktopAgent = DecodeAgent("studio", usageJson: $$"""{"screen": {"limits": {{LimitsJson(at: Now - 60, source: "Codex account/rateLimits/read", plan: "plus", email: "screen@example.test")}} } }""");
        var desktopFacts = ProviderAccountFacts.DesktopOf(desktopAgent, Now, isFresh: true, features);
        Assert.IsNotNull(desktopFacts);
        Assert.AreEqual("codex", desktopFacts.Runtime);
        Assert.AreEqual("screen@example.test", desktopFacts.Title);
        Assert.AreEqual("Codex · Plus", desktopFacts.DetailWithoutAge);

        var unknownDesktop = DecodeAgent("studio", usageJson: $$"""{"screen": {"limits": {{LimitsJson(at: Now - 60, source: "Codex account/rateLimits/read")}} } }""");
        Assert.IsNull(ProviderAccountFacts.DesktopOf(unknownDesktop, Now, isFresh: true, features));

        // AgentModelAccount and AccountProblem wording.
        var keyAccount = new AgentModelAccount("key", "google", "Gemini");
        Assert.AreEqual("Key", keyAccount.AccountWords);
        Assert.AreEqual("Paid per use", keyAccount.UsageWords);
        Assert.AreEqual(ModelProvider.Gemini, keyAccount.ModelProvider);

        var serverAccount = new AgentModelAccount("server", "own", "Spark", "http://127.0.0.1:11434/v1");
        Assert.AreEqual("http://127.0.0.1:11434/v1", serverAccount.AccountWords);
        Assert.AreEqual("Local model", serverAccount.UsageWords);
        Assert.AreEqual(ModelProvider.Own, serverAccount.ModelProvider);

        Assert.AreEqual("The key has no credit.", new AccountProblem("key_no_credit", "raw").Words);
        Assert.AreEqual("Its model server does not answer.", new AccountProblem("server_no_answer", "raw").Words);
        Assert.AreEqual("Provider rejected request.", new AccountProblem("other", "Provider rejected request.").Words);
    }

    // ---------------------------------------------------------------- AccountShares & UsageClient

    /// <summary><see cref="AccountShares"/> returns an agent's share only for a shared account's main window, filters
    /// by hub generation, ignores negative/non-finite shares, and clamps <see cref="AccountShares.OwnFill"/> to the
    /// total fill. Bug: showing a solo agent's share as a partial bar, applying main-window shares to the 5-hour
    /// window, or letting <c>own</c> exceed total bar width.</summary>
    [TestMethod]
    public void Account_shares_returns_own_share_only_for_shared_main_window_and_computes_own_fill()
    {
        var shares = JsonSerializer.Deserialize("""
        {"db": "db-1", "accounts": [
          {"account": "a:1", "agents": ["dev", "ops"], "shares": {"dev": 12.5, "ops": 28.5, "bad": -3.0},
           "windows": [{"label": "5 hours", "main": false}, {"label": "7 days", "main": true}]},
          {"account": "a:2", "agents": ["solo"], "shares": {"solo": 16},
           "windows": [{"label": "7 days", "main": true}]}]}
        """, UsageJson.Default.AccountShares)!;

        Assert.AreEqual(12.5, shares.Share("dev", "a:1", "7 days"));
        Assert.IsNull(shares.Share("dev", "a:1", "5 hours"));
        Assert.IsNull(shares.Share("solo", "a:2", "7 days"));
        Assert.IsNull(shares.Share("dev", null, "7 days"));
        Assert.IsNull(shares.Share("other", "a:1", "7 days"));
        Assert.IsNull(shares.Share("bad", "a:1", "7 days"));

        var ranked = shares.AgentSharesOf("a:1", "7 days");
        CollectionAssert.AreEqual(new[] { new AgentShare("ops", 28.5), new AgentShare("dev", 12.5) }, ranked.ToArray());
        Assert.AreEqual(0, shares.AgentSharesOf("a:2", "7 days").Count);

        Assert.AreSame(shares, shares.ForDatabase("db-1"));
        Assert.IsNull(shares.ForDatabase("db-2"));

        Assert.AreEqual(0.125, AccountShares.OwnFill(41.0, 12.5));
        Assert.AreEqual(0.41, AccountShares.OwnFill(41.0, 55.0));
        Assert.AreEqual(0.0, AccountShares.OwnFill(41.0, -5.0));
        Assert.IsNull(AccountShares.OwnFill(41.0, null));
        Assert.IsNull(AccountShares.OwnFill(double.NaN, 12.5));
        Assert.IsNull(AccountShares.OwnFill(41.0, double.PositiveInfinity));
    }

    /// <summary><see cref="UsageClient"/> calls <c>ui/state</c> and <c>ui/costs</c> with the Mac's byte caps, sends
    /// <c>from</c>/<c>to</c> as UTC ISO-8601 without duplicating <c>db</c>, and propagates
    /// <see cref="OwnerAnswer{T}.IsGenerationChanged"/>. Bug: duplicating <c>db</c> in <c>query</c>, formatting local
    /// time instead of UTC ISO-8601, or swallowing a generation change.</summary>
    [TestMethod]
    public async Task Usage_client_reads_state_and_costs_with_expected_routes_query_and_limits()
    {
        var stateBody = $$"""
        {"schema_version": 1, "db": "db-1", "time": 1763564400.5,
         "ui_features": ["account_email", "costs", "agent_spelling"],
         "agents": [
           {"name": "manager", "role": "manager", "runtime": "claude", "title": "Fleet Manager", "can": [], "active": true, "placed": true,
            "usage": {"tokens": {{TokenJson()}}, "limits": {{LimitsJson(key: "anthropic:1", at: 1763564340, plan: "Claude", email: "team@example.com", windows: [WindowJson("w", "7 days", 42, 10_080)])}} } },
           {"name": "devops", "role": "worker", "runtime": "opencode", "spelling": "DevOps", "can": ["shell"], "active": true, "placed": true,
            "model_account": {"kind": "key", "provider": "google", "label": "Gemini"},
            "account_problem": {"code": "key_no_credit", "error": "Out of credit"} } ]}
        """;
        var costsBody = """
        {"db": "db-1", "accounts": [
          {"account": "anthropic:1", "shares": {"manager": 15.5, "alice": 26.5},
           "windows": [{"label": "7 days", "main": true}]}]}
        """;

        var calls = new FakeUsageCalls((route, _, _) => route switch
        {
            "ui/state" => stateBody,
            "ui/costs" => costsBody,
            _ => throw new InvalidOperationException(route),
        });
        var client = new UsageClient(calls);

        var stateAnswer = await client.StateAsync();
        Assert.IsFalse(stateAnswer.IsGenerationChanged);
        var state = stateAnswer.Value!;
        Assert.AreEqual("db-1", state.Db);
        Assert.AreEqual("manager", state.ManagerName);
        Assert.IsTrue(state.Offers(AccountLimits.EmailFeature));
        Assert.IsTrue(state.Offers(AccountShares.CostsFeature));
        Assert.AreEqual("Fleet Manager", state.Names().Label("manager"));
        Assert.AreEqual("DevOps", state.Names().Label("devops"));
        Assert.AreEqual("Key", state.Agent("devops")!.ModelAccount!.AccountWords);
        Assert.AreEqual("The key has no credit.", state.Agent("devops")!.AccountProblem!.Words);

        var bars = UsageBar.Bars(state.Agents, state.Time, isFresh: true);
        var facts = ProviderAccountFacts.Of(state.Agent("manager")!, bars["manager"], state.Time, isFresh: true, state.UiFeatures, signedIn: true);
        Assert.AreEqual("team@example.com", facts.AccountWords);

        // 2025-11-19T15:00:00Z = 1763564400
        var sharesAnswer = await client.AccountSharesAsync(1763564400.75);
        Assert.IsFalse(sharesAnswer.IsGenerationChanged);
        Assert.AreEqual(15.5, sharesAnswer.Value!.Share("manager", "anthropic:1", "7 days"));

        Assert.AreEqual(2, calls.Requests.Count);
        Assert.AreEqual("ui/state", calls.Requests[0].Route);
        CollectionAssert.AreEqual(
            new[] { ("tasks", "window"), ("rest", "window") },
            calls.Requests[0].Query!.ToArray(),
            "StateAsync requests windowed tasks and rest so mature fleets stay under StateLimit");
        Assert.AreEqual(16_000_000, calls.Requests[0].Limit);

        Assert.AreEqual("ui/costs", calls.Requests[1].Route);
        Assert.AreEqual(4_194_304, calls.Requests[1].Limit);
        var query = calls.Requests[1].Query!;
        CollectionAssert.AreEqual(
            new[] { ("from", "2025-11-19T14:59:00Z"), ("to", "2025-11-19T15:00:00Z") },
            query.ToArray(),
            "query must carry ISO-8601 from/to only, because OwnerGetAsync prepends db");

        // Generation changed propagates cleanly.
        var changed = new UsageClient(new FakeUsageCalls((_, _, _) => null));
        Assert.IsTrue((await changed.StateAsync()).IsGenerationChanged);
        Assert.IsTrue((await changed.AccountSharesAsync(1763564400)).IsGenerationChanged);

        // No database held yet throws InvalidOperationException.
        var unready = new UsageClient(new FakeUsageCalls((_, _, _) => stateBody, database: null));
        await Assert.ThrowsExactlyAsync<InvalidOperationException>(() => unready.StateAsync());
        await Assert.ThrowsExactlyAsync<InvalidOperationException>(() => unready.AccountSharesAsync(1763564400));
    }

    /// <summary><see cref="UsageClient"/> rejects mismatched generations, wrong schema versions, non-finite timestamps,
    /// duplicate agents, and <c>[null]</c> elements in every decoded array. Bug: STJ's
    /// <c>RespectNullableAnnotations</c> silently accepting <c>[null]</c> elements inside decoded lists or accepting a
    /// response from another hub generation.</summary>
    [TestMethod]
    public async Task Usage_client_rejects_bad_generation_schema_non_finite_values_duplicates_and_null_array_elements()
    {
        const string validState = """
        {"schema_version": 1, "db": "db-1", "time": 1763564400, "ui_features": ["costs"],
         "agents": [{"name": "alice", "role": "worker", "runtime": "claude", "can": ["shell"]}]}
        """;

        foreach (var (why, expectedReason, payload) in new[]
                 {
                     ("another generation", "another generation", validState.Replace("\"db-1\"", "\"db-2\"")),
                     ("schema_version 2", "schema_version is not 1", validState.Replace("\"schema_version\": 1", "\"schema_version\": 2")),
                     ("non-finite time", "time is not finite", validState.Replace("1763564400", "1e999")),
                     ("null agent element", "agents contains a null entry", validState.Replace("{\"name\": \"alice\"", "null, {\"name\": \"alice\"")),
                     ("duplicate agent name", "two agents have one name",
                      validState.Replace("\"can\": [\"shell\"]}", "\"can\": [\"shell\"]}, {\"name\": \"alice\", \"role\": \"worker\", \"runtime\": \"claude\", \"can\": []}")),
                     ("null ui_features element", "ui_features contains a null entry", validState.Replace("[\"costs\"]", "[\"costs\", null]")),
                     ("null can element", "capabilities list contains a null entry", validState.Replace("[\"shell\"]", "[\"shell\", null]")),
                     ("non-finite last_seen", "agent timestamp is not finite", validState.Replace("\"can\": [\"shell\"]", "\"can\": [\"shell\"], \"last_seen\": 1e999")),
                     ("non-finite limit until", "usage limit timestamp is not finite", validState.Replace("\"can\": [\"shell\"]", "\"can\": [\"shell\"], \"limit\": {\"since\": 1, \"until\": 1e999, \"reset_known\": true}")),
                 })
        {
            var client = new UsageClient(new FakeUsageCalls((_, _, _) => payload));
            var ex = await Assert.ThrowsExactlyAsync<HubException>(() => client.StateAsync(), why);
            Assert.AreEqual(HubErrorKind.InvalidResponse, ex.Kind, why);
            StringAssert.Contains(ex.HubWords ?? "", expectedReason, why);
        }

        // AccountSharesAsync rejects non-finite or out-of-range atUnixTime before calling the hub.
        var calls = new FakeUsageCalls((_, _, _) => """{"db": "db-1", "accounts": []}""");
        var costsClient = new UsageClient(calls);
        foreach (var badTime in new[] { double.NaN, double.PositiveInfinity, double.NegativeInfinity, -10.0, 0.0, 59.9, 300_000_000_000.0 })
            await Assert.ThrowsExactlyAsync<ArgumentOutOfRangeException>(() => costsClient.AccountSharesAsync(badTime));
        Assert.AreEqual(0, calls.Requests.Count, "invalid timestamps must be rejected before issuing any request");

        // AccountSharesAsync rejects wrong db, non-finite shares, and [null] in accounts or windows.
        foreach (var (why, expectedReason, payload) in new[]
                 {
                     ("another generation", "another generation", """{"db": "db-2", "accounts": []}"""),
                     ("null account entry", "accounts contains a null entry", """{"db": "db-1", "accounts": [null]}"""),
                     ("null window entry", "windows contain a null entry", """{"db": "db-1", "accounts": [{"account": "a:1", "shares": {}, "windows": [null]}]}"""),
                     ("positive infinity share", "non-finite", """{"db": "db-1", "accounts": [{"account": "a:1", "shares": {"alice": 10, "bob": 1e999}, "windows": [{"label": "7 days", "main": true}]}]}"""),
                     ("negative infinity share", "non-finite", """{"db": "db-1", "accounts": [{"account": "a:1", "shares": {"alice": -1e999}, "windows": [{"label": "7 days", "main": true}]}]}"""),
                 })
        {
            var client = new UsageClient(new FakeUsageCalls((_, _, _) => payload));
            var ex = await Assert.ThrowsExactlyAsync<HubException>(() => client.AccountSharesAsync(1763564400), why);
            Assert.AreEqual(HubErrorKind.InvalidResponse, ex.Kind, why);
            StringAssert.Contains(ex.HubWords ?? "", expectedReason, why);
        }
    }
}
