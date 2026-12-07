using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**An agent on a key or a model server, as the owner's reads see it** (PC piece U5f): its account in GET /ui/team,
/// its AI by the Mac's names, and the second body of its install, held to the Mac's own sources (HubClient.swift and
/// ModelAccounts.swift, copied beside the tests).</summary>
[TestClass]
public sealed class ModelAccountTests
{
    private const string Sha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

    private sealed class Calls(Func<string, string> answer) : OwnerReads.ICalls
    {
        public List<(string Route, string Body)> Posts { get; } = [];
        public string? Database => "db-1";

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, System.Text.Json.Serialization.Metadata.JsonTypeInfo<T> type, int limit,
                                                CancellationToken cancel) where T : class =>
            Task.FromResult(new OwnerAnswer<T>(JsonSerializer.Deserialize(answer(route), type)));

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body,
            System.Text.Json.Serialization.Metadata.JsonTypeInfo<TBody> bodyType,
            System.Text.Json.Serialization.Metadata.JsonTypeInfo<TAnswer> answerType, Guid? requestId,
            CancellationToken cancel) where TAnswer : class
        {
            Posts.Add((route, JsonSerializer.Serialize(body, bodyType)));
            return Task.FromResult(new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(answer(route).Replace("REQUEST", requestId!.Value.ToString("D")), answerType)));
        }
    }

    private static string Source(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", file));

    /// <summary>The team with Iris on a key, and the entry of her account as <paramref name="entry"/> gives it.</summary>
    private static string Team(string entry, string account = "\"iris-gemini\"") => $$"""
        {"db": "db-1", "revision": "0123456789abcdef0123456789abcdef01234567", "sha256": "{{Sha}}", "open_tasks": {},
         "lines": [{"agent": "juno", "role": "manager"},
                   {"agent": "iris", "role": "lead", "reports_to": "juno", "account": {{account}}},
                   {"agent": "ada", "role": "worker", "reports_to": "juno", "account": "plan-max"}],
         "accounts": {"iris-gemini": {{entry}}, "plan-max": {"provider": "anthropic", "title": "Max"} } }
        """;

    private const string Key = """{"provider": "google", "title": "Gemini", "kind": "key", "secret": "bws://00000003-0000-4000-8000-000000000003"}""";

    /// <summary>**An agent's AI is read from its account as the hub reads it** (<c>lifecycle.model_account</c>): a kind of
    /// the hub's two and a provider that the app knows, else none; and a field of another type is none and never fails the
    /// team. The bugs that this catches: a plan's label taken for an AI (the setup of a Claude Code agent would show no
    /// sign-in), an account of an unknown kind or provider taken for one, and a later hub's field of another type that
    /// fails the team's read, so that no setup of the PC reads it.</summary>
    [TestMethod]
    public async Task An_agents_AI_is_read_from_its_account_as_the_hub_reads_it()
    {
        async Task<TeamReading> Read(string json) => (await OwnerReads.TeamAsync(new Calls(_ => json))).Value!;
        var team = await Read(Team(Key));
        Assert.AreEqual(new ModelAccount("iris-gemini", ModelProvider.Gemini, "key", "bws://00000003-0000-4000-8000-000000000003"),
                        team.ModelAccountOf("iris"));
        Assert.IsNull(team.ModelAccountOf("ada"), "a plan's label has no kind");
        Assert.IsNull(team.ModelAccountOf("juno"), "no account");
        Assert.AreEqual(new ModelAccount("iris-gemini", ModelProvider.Own, "server", null, "http://10.0.0.5:11434"),
                        (await Read(Team("""{"provider": "own", "title": "Model server", "kind": "server", "address": "http://10.0.0.5:11434"}"""))).ModelAccountOf("iris"));
        foreach (var (why, entry, account) in new[]
                 {
                     ("a kind that the hub does not have", Key.Replace("\"key\"", "\"plan\""), "\"iris-gemini\""),
                     ("a provider that the app does not know", Key.Replace("\"google\"", "\"mistral\""), "\"iris-gemini\""),
                     ("a kind of another type", Key.Replace("\"key\"", "1"), "\"iris-gemini\""),
                     ("an account id of another type", Key, "7"),
                     ("an account that team.json does not have", Key, "\"iris-other\""),
                 })
            Assert.IsNull((await Read(Team(entry, account))).ModelAccountOf("iris"), why);
        Assert.IsNull((await Read(Team(Key.Replace("\"bws://00000003-0000-4000-8000-000000000003\"", "3")))).ModelAccountOf("iris")!.Secret,
                      "a key's reference of another type is none");
        foreach (var other in new[] { "bws://not-a-key", "BWS://00000003-0000-4000-8000-000000000003", "https://vault.example.com/k" })
            Assert.IsNull((await Read(Team(Key.Replace("bws://00000003-0000-4000-8000-000000000003", other)))).ModelAccountOf("iris")!.Secret,
                          other + ": only the vault's one spelling of a reference");
    }

    /// <summary>**The install of an agent on an account sends the Mac's own body, field for field**, read from the Mac's
    /// <c>addServerAgent</c> with <c>account</c> in HubClient.swift: the base, the agent, the account, the role, and
    /// <c>reports_to</c> null. Its receipt is checked as the Mac checks it. The bugs that this catches: a provider sent in
    /// place of the account (the hub refuses an install with no program it can take), a <c>reports_to</c> left out (the
    /// hub reads it as the body's own field), a Mac body that changes while the PC keeps the old one, and a receipt of
    /// another server taken as this install.</summary>
    [TestMethod]
    public async Task The_install_of_an_agent_on_an_account_sends_the_Macs_own_body()
    {
        var calls = new Calls(route => route == "ui/servers/worker-3/agents"
            ? """{"ok": true, "request_id": "REQUEST", "agent": "iris", "server": "worker-3", "runtime": "opencode", "job": 10, "revision": "r", "sha256": "s"}"""
            : """{"ok": true, "request_id": "REQUEST", "agent": "iris", "server": "worker-9", "runtime": "opencode", "job": 10, "revision": "r", "sha256": "s"}""");
        await OwnerReads.AddAgentOnAccountAsync(calls, "worker-3", Sha, "iris", "iris-gemini", "lead");
        Assert.AreEqual("ui/servers/worker-3/agents", calls.Posts[0].Route);

        // The Mac's own fields, from its function of the account: each name with the value of its argument.
        var swift = Source("HubClient.swift");
        var function = swift[swift.IndexOf("agent: String, account: String, role: String = \"worker\")", StringComparison.Ordinal)..];
        var fields = Regex.Match(function, @"let fields: \[String: Any\] = \[(.*?)\]\n").Groups[1].Value;
        Assert.AreNotEqual("", fields, "the Mac's body of an agent on an account");
        // each argument's value as JSON: no JSON by reflection here, as in the app
        var arguments = new Dictionary<string, string>
        {
            ["sha256"] = "\"" + Sha + "\"", ["agent"] = "\"iris\"", ["account"] = "\"iris-gemini\"", ["role"] = "\"lead\"", ["NSNull()"] = "null",
        };
        var mac = Regex.Matches(fields, @"""([a-z_0-9]+)"": ([A-Za-z0-9()]+)").ToDictionary(m => m.Groups[1].Value, m => arguments[m.Groups[2].Value]);
        using var sent = JsonDocument.Parse(calls.Posts[0].Body);
        var pc = sent.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetRawText());
        CollectionAssert.AreEquivalent(mac.Keys.ToList(), pc.Keys.ToList(), "the same fields as the Mac's body");
        foreach (var (name, value) in mac)
            Assert.AreEqual(value, pc[name], name);
        Assert.AreEqual("{\"base_sha256\":\"" + Sha + "\",\"agent\":\"iris\",\"account\":\"iris-gemini\",\"role\":\"lead\",\"reports_to\":null}", calls.Posts[0].Body);

        await Assert.ThrowsExactlyAsync<HubException>(() => OwnerReads.AddAgentOnAccountAsync(calls, "worker-4", Sha, "iris", "iris-gemini"),
                                                      "an answer of another server");
        foreach (var (server, account, role) in new[] { ("worker-3", "Iris-Gemini", "worker"), ("worker-3", "i", "worker"), ("worker-3", "iris-gemini", "manager"),
                                                        ("worker 3", "iris-gemini", "worker") })
            await Assert.ThrowsExactlyAsync<ArgumentException>(() => OwnerReads.AddAgentOnAccountAsync(calls, server, Sha, "iris", account, role));
    }

    /// <summary>**The AIs have the Mac's names**: each of the hub's provider names gives the Mac's provider, with its
    /// label, as ModelProvider says in ModelAccounts.swift. The bugs that this catches: the program named where the agent's
    /// AI is (the owner's answer 12), and a provider that the Mac adds or renames while the PC keeps the old list.</summary>
    [TestMethod]
    public void The_AIs_have_the_Macs_names()
    {
        var swift = Source("ModelAccounts.swift");
        var cases = Regex.Matches(Regex.Match(swift, @"case gemini = .*").Value, @"(\w+) = ""([a-z-]+)""")
                         .Select(m => (Case: m.Groups[1].Value, Raw: m.Groups[2].Value)).Append(("own", "own")).ToList();
        var labels = Regex.Matches(swift[swift.IndexOf("public var label: String", StringComparison.Ordinal)..swift.IndexOf("public static let feature", StringComparison.Ordinal)],
                                   @"case \.(\w+): (?:String\(l10n: )?""([^""]+)""").ToDictionary(m => m.Groups[1].Value, m => m.Groups[2].Value);
        Assert.AreEqual(6, cases.Count, "the Mac's providers");
        foreach (var (name, raw) in cases)
        {
            var provider = ModelProviders.Of(raw);
            Assert.IsNotNull(provider, raw);
            Assert.AreEqual(raw, provider.Value.Raw());
            Assert.AreEqual(labels[name], provider.Value.Label(), raw);
        }
        Assert.AreEqual(Enum.GetValues<ModelProvider>().Length, cases.Count, "no provider of the PC's own");
        Assert.AreEqual("grok", ModelProvider.Grok.Runtime());
        // the key site of each provider, which a model_grant names (owner API 1.430): the Mac's keySite, byte for byte
        var keySites = swift[swift.IndexOf("public var keySite: String", StringComparison.Ordinal)..];
        var sites = Regex.Matches(keySites, @"case \.(\w+): ""([^""]*)""").Take(cases.Count).ToDictionary(m => m.Groups[1].Value, m => m.Groups[2].Value);
        foreach (var (name, raw) in cases)
            Assert.AreEqual(sites[name], ModelProviders.Of(raw)!.Value.KeySite(), raw + ": its key site");
        Assert.IsTrue(Enum.GetValues<ModelProvider>().Where(p => p != ModelProvider.Grok).All(p => p.Runtime() == "opencode"));
        Assert.Contains("public static let feature = \"" + ModelProviders.Feature + "\"", swift);
    }
}
