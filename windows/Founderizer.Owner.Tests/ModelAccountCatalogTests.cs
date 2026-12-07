using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**The full model-account catalog, model server address validator, refusal and check words, and
/// <c>POST /ui/team/accounts</c> client** (Wave C L7d-1), held directly against the Mac's <c>ModelAccounts.swift</c> and
/// <c>HubClient.swift</c>.</summary>
[TestClass]
public sealed class ModelAccountCatalogTests
{
    private const string Sha = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
    private const string NewSha = "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
    private const string Revision = "0123456789abcdef0123456789abcdef01234567";
    private const string KeyRef = "bws://00000003-0000-4000-8000-000000000003";

    private sealed class FakeAccountCalls(Func<string, string, Guid, OwnerAnswer<ModelAccountReceipt>> handler) : IModelAccountsCalls
    {
        public List<(string Route, string Body, Guid RequestId)> Posts { get; } = [];

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route,
            TBody body,
            JsonTypeInfo<TBody> bodyType,
            JsonTypeInfo<TAnswer> answerType,
            Guid? requestId,
            CancellationToken cancel) where TAnswer : class
        {
            var json = JsonSerializer.Serialize(body, bodyType);
            var id = requestId!.Value;
            Posts.Add((route, json, id));
            var answer = handler(route, json, id);
            if (answer.IsGenerationChanged)
                return Task.FromResult(OwnerAnswer<TAnswer>.GenerationChanged);
            var raw = JsonSerializer.Serialize(answer.Value!, ModelAccountsJson.Default.ModelAccountReceipt);
            return Task.FromResult(new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(raw, answerType)));
        }
    }

    private static string Source(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "sources", file));

    private static string Slice(string text, string startMarker, string endMarker)
    {
        var start = text.IndexOf(startMarker, StringComparison.Ordinal);
        Assert.IsGreaterThanOrEqualTo(0, start, "missing marker: " + startMarker);
        var end = text.IndexOf(endMarker, start, StringComparison.Ordinal);
        Assert.IsGreaterThan(start, end, "missing end marker: " + endMarker);
        return text[start..end];
    }

    private static ModelProvider ProviderBySwiftCase(string swiftCase) => swiftCase switch
    {
        "gemini" => ModelProvider.Gemini,
        "grok" => ModelProvider.Grok,
        "openCodeGo" => ModelProvider.OpenCodeGo,
        "openRouter" => ModelProvider.OpenRouter,
        "ollamaCloud" => ModelProvider.OllamaCloud,
        "own" => ModelProvider.Own,
        _ => throw new AssertFailedException("unknown Swift case: " + swiftCase),
    };

    /// <summary>**Every provider's catalog properties match <c>ModelAccounts.swift</c> byte for byte**: sellers order,
    /// title, kind, prefix, logo, key title, key page URL, key steps, model title, models page URL, model steps, and
    /// public models list URL. Bugs caught: stale provider URL after a site move, wrong capitalization in a provider's key
    /// steps, Grok given a model prefix that Grok Build rejects, or a seller missing its public models list.</summary>
    [TestMethod]
    public void Every_provider_catalog_entry_matches_ModelAccounts_swift()
    {
        var swift = Source("ModelAccounts.swift");

        // All providers and sellers order
        CollectionAssert.AreEqual(
            new[] { ModelProvider.Gemini, ModelProvider.Grok, ModelProvider.OpenCodeGo, ModelProvider.OpenRouter, ModelProvider.OllamaCloud, ModelProvider.Own },
            ModelProviderCatalog.All.ToList());
        var sellersLine = Regex.Match(swift, @"public static let sellers: \[ModelProvider\] = \[([^\]]+)\]").Groups[1].Value;
        var swiftSellers = Regex.Matches(sellersLine, @"\.(\w+)").Select(m => ProviderBySwiftCase(m.Groups[1].Value)).ToList();
        CollectionAssert.AreEqual(swiftSellers, ModelProviderCatalog.Sellers.ToList());

        // Key page URLs
        var keyPageBlock = Slice(swift, "public var keyPage: URL?", "public var modelTitle: String");
        var swiftKeyPages = Regex.Matches(keyPageBlock, @"case \.(\w+): (?:URL\(string: ""([^""]+)""\)|nil)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Success ? m.Groups[2].Value : null);
        Assert.AreEqual(6, swiftKeyPages.Count);
        foreach (var (provider, expectedUrl) in swiftKeyPages)
            Assert.AreEqual(expectedUrl, provider.KeyPage()?.AbsoluteUri, provider + " keyPage");

        // Key titles
        var keyTitleBlock = Slice(swift, "public var keyTitle: String", "public var keySteps: [String]");
        var swiftKeyTitles = Regex.Matches(keyTitleBlock, @"case \.(\w+): String\(l10n: ""([^""]+)""\)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Value);
        Assert.AreEqual(6, swiftKeyTitles.Count);
        foreach (var (provider, expectedTitle) in swiftKeyTitles)
            Assert.AreEqual(expectedTitle, provider.KeyTitle(), provider + " keyTitle");

        // Key steps (with \(page) substituted from keyPage)
        var keyStepsBlock = Slice(swift, "public var keySteps: [String]", "public var keyPage: URL?");
        foreach (var provider in ModelProviderCatalog.All)
        {
            if (provider == ModelProvider.Own)
            {
                Assert.AreEqual(0, provider.KeySteps().Count, "own server has no key steps");
                continue;
            }
            var swiftCase = provider switch
            {
                ModelProvider.Gemini => "gemini",
                ModelProvider.Grok => "grok",
                ModelProvider.OpenCodeGo => "openCodeGo",
                ModelProvider.OpenRouter => "openRouter",
                ModelProvider.OllamaCloud => "ollamaCloud",
                _ => throw new AssertFailedException("unexpected provider"),
            };
            var match = Regex.Match(keyStepsBlock, $@"case \.{swiftCase}: return \[String\(l10n: ""([^""]+)""\), String\(l10n: ""([^""]+)""\)\]");
            Assert.IsTrue(match.Success, swiftCase + " keySteps line");
            var step1 = match.Groups[1].Value.Replace(@"\(page)", provider.KeyPage()!.AbsoluteUri);
            var step2 = match.Groups[2].Value;
            CollectionAssert.AreEqual(new[] { step1, step2 }, provider.KeySteps().ToList(), provider + " keySteps");
        }

        // Logos
        var logoBlock = Slice(swift, "public var logo: String?", "public init?(account:");
        var swiftLogos = Regex.Matches(logoBlock, @"case \.(\w+): (?:""([^""]+)""|nil)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Success ? m.Groups[2].Value : null);
        Assert.AreEqual(6, swiftLogos.Count);
        foreach (var (provider, expectedLogo) in swiftLogos)
            Assert.AreEqual(expectedLogo, provider.Logo(), provider + " logo");

        // Model titles, modelSteps, modelsPage, modelsList
        var modelTitleBlock = Slice(swift, "public var modelTitle: String", "public var modelSteps: [String]");
        var swiftModelTitles = Regex.Matches(modelTitleBlock, @"case \.(\w+): String\(l10n: ""([^""]+)""\)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Value);
        var modelStepsBlock = Slice(swift, "public var modelSteps: [String]", "public var modelsPage: URL?");
        var swiftModelStepsFirst = Regex.Matches(modelStepsBlock, @"case \.(\w+): first = String\(l10n: ""([^""]+)""\)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Value);
        Assert.AreEqual(3, swiftModelStepsFirst.Count);
        var modelsPageBlock = Slice(swift, "public var modelsPage: URL?", "public var modelsList: URL?");
        var swiftModelsPages = Regex.Matches(modelsPageBlock, @"case \.(\w+): URL\(string: ""([^""]+)""\)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Value);
        var modelsListBlock = Slice(swift, "public var modelsList: URL?", "// MARK: what the add writes");
        var swiftModelsLists = Regex.Matches(modelsListBlock, @"case \.(\w+): URL\(string: ""([^""]+)""\)")
            .ToDictionary(m => ProviderBySwiftCase(m.Groups[1].Value), m => m.Groups[2].Value);

        foreach (var provider in ModelProviderCatalog.All)
        {
            var isSeller = ModelProviderCatalog.Sellers.Contains(provider);
            Assert.AreEqual(isSeller, provider.SellsManyMakers(), provider + " sellsManyMakers");
            Assert.AreEqual(provider == ModelProvider.Own, provider.IsServer(), provider + " isServer");
            Assert.AreEqual(provider != ModelProvider.Own, provider.UsesKey(), provider + " usesKey");
            Assert.AreEqual(provider == ModelProvider.Own ? "server" : "key", provider.Kind(), provider + " kind");
            Assert.AreEqual(provider == ModelProvider.Own ? "Model server" : provider.Label(), provider.Title(), provider + " title");
            Assert.AreEqual(provider == ModelProvider.Grok ? null : provider.Raw(), provider.Prefix(), provider + " prefix");

            if (isSeller)
            {
                Assert.AreEqual(swiftModelTitles[provider], provider.ModelTitle(), provider + " modelTitle");
                Assert.AreEqual(swiftModelsPages[provider], provider.ModelsPage()?.AbsoluteUri, provider + " modelsPage");
                Assert.AreEqual(swiftModelsLists[provider], provider.ModelsList()?.AbsoluteUri, provider + " modelsList");
                var expectedFirstStep = swiftModelStepsFirst[provider].Replace(@"\(page)", provider.ModelsPage()!.AbsoluteUri);
                CollectionAssert.AreEqual(new[] { expectedFirstStep, "Copy the name of a model" },
                                          provider.ModelSteps().ToList(), provider + " modelSteps");
            }
            else
            {
                Assert.AreEqual("", provider.ModelTitle(), provider + " non-seller modelTitle");
                Assert.IsNull(provider.ModelsPage(), provider + " non-seller modelsPage");
                Assert.IsNull(provider.ModelsList(), provider + " non-seller modelsList");
                Assert.AreEqual(0, provider.ModelSteps().Count, provider + " non-seller modelSteps");
            }
        }

        // ModelAccount display helpers and ProviderOfAccount
        var keyAccount = new ModelAccount("iris-gemini", ModelProvider.Gemini, "key", KeyRef);
        Assert.IsFalse(keyAccount.IsServer());
        Assert.AreEqual("Key", keyAccount.AccountWords());
        Assert.AreEqual("Paid per use", keyAccount.UsageWords());

        var serverAccount = new ModelAccount("iris-model-server", ModelProvider.Own, "server", null, "http://100.64.0.7:8000/v1");
        Assert.IsTrue(serverAccount.IsServer());
        Assert.AreEqual("http://100.64.0.7:8000/v1", serverAccount.AccountWords());
        Assert.AreEqual("Local model", serverAccount.UsageWords());

        var addresslessServer = new ModelAccount("iris-model-server", ModelProvider.Own, "server");
        Assert.AreEqual("", addresslessServer.AccountWords());

        Assert.AreEqual(ModelProvider.Gemini, ModelProviderCatalog.ProviderOfAccount("key", "google"));
        Assert.AreEqual(ModelProvider.Own, ModelProviderCatalog.ProviderOfAccount("server", "own"));
        Assert.IsNull(ModelProviderCatalog.ProviderOfAccount(null, "openai"), "plan label has no kind");
        Assert.IsNull(ModelProviderCatalog.ProviderOfAccount("plan", "google"), "unknown kind");
        Assert.IsNull(ModelProviderCatalog.ProviderOfAccount("key", "unknown"), "unknown provider");
    }

    /// <summary>**Account model prefixing, display stripping, account IDs, and vault variable names** obey the hub's
    /// strict shape rules and never collide with reserved env prefixes. Bugs caught: double-prefixing an already prefixed
    /// model, accepting a bare <c>"openrouter/"</c> prefix with no model name, emitting an account ID over 31 chars on
    /// collision number 10, or emitting a variable name starting with a reserved prefix like <c>XAI_</c> or <c>FLEET_</c>.</summary>
    [TestMethod]
    public void Account_model_names_IDs_and_vault_variables_obey_hub_rules()
    {
        Assert.AreEqual("openrouter/qwen/qwen3.8-max", ModelProvider.OpenRouter.AccountModel("qwen/qwen3.8-max"));
        Assert.AreEqual("openrouter/qwen/qwen3.8-max", ModelProvider.OpenRouter.AccountModel(" openrouter/qwen/qwen3.8-max\u200B "));
        Assert.AreEqual("ollama-cloud/glm-5.2", ModelProvider.OllamaCloud.AccountModel("glm-5.2"));
        Assert.AreEqual("grok-4.7", ModelProvider.Grok.AccountModel("grok-4.7"));
        Assert.AreEqual("own/qwen3-coder-30b", ModelProvider.Own.AccountModel("qwen3-coder-30b"));
        Assert.AreEqual("openrouter/" + new string('a', 109), ModelProvider.OpenRouter.AccountModel(new string('a', 109)));
        Assert.IsNull(ModelProvider.OpenRouter.AccountModel(new string('a', 110)), "prefixed model exceeds 120 chars");
        Assert.IsNull(ModelProvider.OpenRouter.AccountModel("openrouter/"), "bare prefix without model name");
        Assert.IsNull(ModelProvider.OpenRouter.AccountModel(""));
        Assert.IsNull(ModelProvider.OpenRouter.AccountModel("a name with spaces"));

        Assert.AreEqual("qwen/qwen3.8-max", ModelProviderCatalog.ShownModel("openrouter/qwen/qwen3.8-max", ModelProvider.OpenRouter));
        Assert.AreEqual("qwen3-coder-30b", ModelProvider.Own.ShownModel("own/qwen3-coder-30b"));
        Assert.AreEqual("grok-4.7", ModelProvider.Grok.ShownModel("grok-4.7"));
        Assert.AreEqual("qwen/qwen3.8-max", ModelProvider.OpenRouter.ShownModel("qwen/qwen3.8-max"));
        Assert.IsNull(ModelProvider.Gemini.ShownModel(""));
        Assert.IsNull(ModelProvider.Gemini.ShownModel(null));

        // AccountId
        Assert.AreEqual("iris-gemini", ModelProvider.Gemini.AccountId("iris"));
        Assert.AreEqual("iris-gemini-2", ModelProvider.Gemini.AccountId("iris", new HashSet<string> { "iris-gemini" }));
        Assert.AreEqual("agent-gemini", ModelProvider.Gemini.AccountId("123"));
        Assert.AreEqual("agent-gemini", ModelProvider.Gemini.AccountId("---"));
        var longAgent = "a_very_long_agent_name_of_many_words";
        var longFirst = ModelProvider.Own.AccountId(longAgent);
        Assert.IsTrue(ModelAccountsClient.IsAccountId(longFirst), longFirst);
        var takenMany = new HashSet<string> { longFirst };
        for (var i = 2; i <= 9; i++) takenMany.Add($"{longFirst}-{i}");
        var tenth = ModelProvider.Own.AccountId(longAgent, takenMany);
        Assert.IsTrue(ModelAccountsClient.IsAccountId(tenth), "collision #10 stays within 31 chars: " + tenth);
        Assert.IsFalse(takenMany.Contains(tenth));

        // Variable names
        Assert.AreEqual("GEMINI_IRIS_API_KEY", ModelProvider.Gemini.Variable("iris"));
        Assert.AreEqual("GEMINI_IRIS_2_API_KEY", ModelProvider.Gemini.Variable("iris", new HashSet<string> { "GEMINI_IRIS_API_KEY" }));
        Assert.AreEqual("GROK_CODEX_API_KEY", ModelProvider.Grok.Variable("codex"));
        Assert.AreEqual("GEMINI_API_KEY", ModelProvider.Gemini.Variable("---"));
        var reservedPrefixes = new[] { "FLEET_", "CODEX_", "CLAUDE_", "ANTHROPIC_", "XAI_", "BWS_" };
        foreach (var provider in ModelProviderCatalog.All)
        {
            var variable = provider.Variable("fleet-lead");
            Assert.IsTrue(LoginSecret.IsVariable(variable), variable);
            Assert.IsFalse(LoginSecret.IsReserved(variable), variable);
            Assert.IsTrue(variable.EndsWith("_API_KEY", StringComparison.Ordinal), variable);
            foreach (var bad in reservedPrefixes)
                Assert.IsFalse(variable.StartsWith(bad, StringComparison.Ordinal), $"{provider}: {variable} starts with {bad}");
        }
        var longVarBase = ModelProvider.Own.Variable(new string('a', 80));
        var takenVars = new HashSet<string> { longVarBase };
        for (var i = 2; i <= 9; i++) takenVars.Add(ModelProvider.Own.Variable(new string('a', 80), takenVars));
        var tenthVar = ModelProvider.Own.Variable(new string('a', 80), takenVars);
        Assert.IsTrue(LoginSecret.IsVariable(tenthVar), "variable #10 stays within 60 chars: " + tenthVar);
    }

    /// <summary>**<see cref="ModelServerAddress"/> enforces <c>hub.account_address</c> and <c>ModelAccounts.swift</c>**:
    /// canonicalization, plain-HTTP restrictions to loopback / Tailscale CGNAT / <c>.ts.net</c>, strict ASCII / port /
    /// path / IPv4 / IPv6 validation, and 200-char limit. Bugs caught: <see cref="Uri"/> collapsing <c>/v1/..</c> or
    /// accepting IPv4 shorthand <c>127.1</c>, allowing plain HTTP on LAN or <c>100.128.0.1</c> or <c>ts.net.example.com</c>,
    /// accepting IPv4-mapped IPv6 <c>::ffff:127.0.0.1</c> as loopback, or allowing port 0 / 65536 / credentials / query /
    /// fragment.</summary>
    [TestMethod]
    public void ModelServerAddress_enforces_the_hubs_exact_rules()
    {
        var swift = Source("ModelAccounts.swift");
        var swiftMost = int.Parse(Regex.Match(swift, @"public static let most = (\d+)").Groups[1].Value,
                                  System.Globalization.CultureInfo.InvariantCulture);
        Assert.AreEqual(ModelServerAddress.Most, swiftMost);

        foreach (var (typed, expected) in new[]
                 {
                     ("HTTP://LocalHost:11434", "http://localhost:11434/v1"),
                     ("  http://127.0.0.1:8080/v1/  \n", "http://127.0.0.1:8080/v1"),
                     ("http://127.8.0.1:1234/", "http://127.8.0.1:1234/v1"),
                     ("http://[::1]:8000", "http://[::1]:8000/v1"),
                     ("http://[0:0:0:0:0:0:0:1]:8000/", "http://[0:0:0:0:0:0:0:1]:8000/v1"),
                     ("http://100.64.0.0:8000", "http://100.64.0.0:8000/v1"),
                     ("http://100.64.0.7:8000/v1", "http://100.64.0.7:8000/v1"),
                     ("http://100.127.255.254/v1", "http://100.127.255.254/v1"),
                     ("http://100.127.255.255/v1", "http://100.127.255.255/v1"),
                     ("HTTP://Box.Example.ts.net:11434/", "http://box.example.ts.net:11434/v1"),
                     ("https://models.example.com/api/v1/", "https://models.example.com/api/v1"),
                     ("https://models.example.com/custom~path_1.2-a", "https://models.example.com/custom~path_1.2-a"),
                     ("https://203.0.113.5:8443", "https://203.0.113.5:8443/v1"),
                     ("https://[2001:DB8::1]:65535/v2/", "https://[2001:db8::1]:65535/v2"),
                     ("http://127.0.0.1:/v1", "http://127.0.0.1/v1"),
                     ("http://127.0.0.1:08080/v1", "http://127.0.0.1:8080/v1"),
                     ("http://[::1]:/v1", "http://[::1]/v1"),
                     ("https://" + new string('a', 63) + ".example.com", "https://" + new string('a', 63) + ".example.com/v1"),
                 })
        {
            var res = ModelServerAddress.Check(typed);
            Assert.IsTrue(res.IsSuccess, $"{typed}: expected ok, got {res.Refusal?.Code}");
            Assert.AreEqual(expected, res.Address, typed);
            Assert.IsNull(res.Refusal, typed);
            var again = ModelServerAddress.Check(res.Address!);
            Assert.IsTrue(again.IsSuccess, typed + " idempotency");
            Assert.AreEqual(res.Address, again.Address, typed + " idempotency");
        }

        // Exact 200-char boundary, including implicit "/v1" expansion and idempotency
        var exact200 = "https://models.example.com/" + new string('a', 200 - "https://models.example.com/".Length);
        Assert.AreEqual(200, exact200.Length);
        var exact200Res = ModelServerAddress.Check(exact200);
        Assert.IsTrue(exact200Res.IsSuccess, "200 chars with path is allowed");
        Assert.AreEqual(exact200, ModelServerAddress.Check(exact200Res.Address!).Address, "200-char idempotency");
        Assert.AreEqual("address", ModelServerAddress.Check(exact200 + "a").Refusal?.Code, "201 chars is refused");

        // 197-char no-path -> +"/v1" = 200 (allowed & idempotent); 198-char no-path & 199-char trailing-"/" -> 201 (refused)
        var host197 = "https://" + new string('a', 60) + "." + new string('b', 60) + "." + new string('c', 55) + ".example.com";
        Assert.AreEqual(197, host197.Length);
        var res197 = ModelServerAddress.Check(host197);
        Assert.IsTrue(res197.IsSuccess, "197-char no-path expands to 200 chars");
        Assert.AreEqual(200, res197.Address!.Length);
        Assert.AreEqual(res197.Address, ModelServerAddress.Check(res197.Address).Address, "expanded 200-char address is idempotent");

        var host198 = "https://" + new string('a', 60) + "." + new string('b', 60) + "." + new string('c', 56) + ".example.com";
        Assert.AreEqual(198, host198.Length);
        Assert.AreEqual("address", ModelServerAddress.Check(host198).Refusal?.Code,
                        "198-char no-path would expand to 201 chars and break hub.account_address");
        Assert.AreEqual("address", ModelServerAddress.Check(host198 + "/").Refusal?.Code,
                        "199-char trailing-slash would expand to 201 chars and break hub.account_address");

        // Plain-HTTP refusals (syntax valid, non-loopback non-Tailscale host)
        foreach (var plainHttp in new[]
                 {
                     "http://192.168.1.50:11434",
                     "http://models.example.com",
                     "http://models.example.com/v1",
                     "http://100.63.255.255:8000/v1",
                     "http://100.128.0.0/v1",
                     "http://100.128.0.1/v1",
                     "http://100.064.0.1/v1",
                     "http://127.0.0.256/v1",
                     "http://100.64.0.256/v1",
                     "http://ts.net/v1",
                     "http://evilts.net/v1",
                     "http://ts.net.example.com/v1",
                     "http://localhost.evil.com/v1",
                     "http://127.0.0.1.evil.com/v1",
                     "http://[2001:db8::1]:8000",
                     "http://[::ffff:127.0.0.1]:8000",
                     "http://[::ffff:7f00:1]:8000",
                     "http://[0:0:0:0:0:ffff:127.0.0.1]:8000",
                     "http://127.1:8080",
                     "http://127.00.0.1:8080",
                 })
        {
            var res = ModelServerAddress.Check(plainHttp);
            Assert.IsFalse(res.IsSuccess, plainHttp);
            Assert.AreEqual("plain_http", res.Refusal?.Code, plainHttp);
            Assert.AreEqual(
                "Plain http works only over Tailscale or on the agent's own server. Use that machine's Tailscale address, or https.",
                res.Refusal?.Words, plainHttp);
        }

        // Malformed address refusals
        foreach (var bad in new[]
                 {
                     "",
                     "   \t\n",
                     "models.example.com:8000",
                     "ftp://models.example.com/v1",
                     "http:127.0.0.1:8080",
                     "https://",
                     "https:///v1",
                     "http://.ts.net/v1",
                     "https://user@models.example.com",
                     "https://user:pass@models.example.com/v1",
                     "https://models.example.com/v1?key=1",
                     "https://models.example.com/v1#frag",
                     "https://models.example.com\\v1",
                     "https://models.example.com/v1/%2e%2e",
                     "https://models.example.com//v1",
                     "https://models.example.com/v1//",
                     "https://exa mple.com/v1",
                     "https://ex_ample.com/v1",
                     "https://-bad.example.com/v1",
                     "https://bad-.example.com/v1",
                     "https://models.example.com./v1",
                     "https://" + new string('a', 64) + ".example.com/v1",
                     "http://100.64.0.7:0/v1",
                     "http://127.0.0.1:00000/v1",
                     "http://100.64.0.7:65536/v1",
                     "http://100.64.0.7:-1/v1",
                     "http://100.64.0.7:abc/v1",
                     "http://::1:8000",
                     "http://[127.0.0.1]:8000",
                     "http://[::1%eth0]:8000",
                     "https://[fe80::1%25eth0]:8443/v1",
                     "http://[not:ipv6]:8000",
                     "https://[::ffff:127.1]:8443",
                     "https://models.example.com/v1\x7f",
                     "https://m\u00f6dels.example.com/v1",
                 })
        {
            var res = ModelServerAddress.Check(bad);
            Assert.IsFalse(res.IsSuccess, bad);
            Assert.AreEqual("address", res.Refusal?.Code, bad);
            Assert.AreEqual(
                "Write the address as http:// or https://, then the host, and a port and a path if it has them.",
                res.Refusal?.Words, bad);
        }

        // IsLoopback (single outer brackets allowed ONLY for IPv6 literals)
        Assert.IsTrue(ModelServerAddress.IsLoopback("localhost"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("LOCALHOST"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("127.0.0.1"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("127.255.255.254"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("::1"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("[::1]"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("0:0:0:0:0:0:0:1"));
        Assert.IsTrue(ModelServerAddress.IsLoopback("[0:0:0:0:0:0:0:1]"));
        Assert.IsFalse(ModelServerAddress.IsLoopback("[localhost]"), "brackets are IPv6-only");
        Assert.IsFalse(ModelServerAddress.IsLoopback("[127.0.0.1]"), "brackets are IPv6-only");
        Assert.IsFalse(ModelServerAddress.IsLoopback("[[::1]]"), "double brackets are invalid");
        Assert.IsFalse(ModelServerAddress.IsLoopback("[::1"), "unbalanced bracket");
        Assert.IsFalse(ModelServerAddress.IsLoopback("::1]"), "unbalanced bracket");
        Assert.IsFalse(ModelServerAddress.IsLoopback("100.64.0.7"));
        Assert.IsFalse(ModelServerAddress.IsLoopback("::ffff:127.0.0.1"));
        Assert.IsFalse(ModelServerAddress.IsLoopback("::ffff:7f00:1"));
        Assert.IsFalse(ModelServerAddress.IsLoopback("0:0:0:0:0:ffff:127.0.0.1"));
        Assert.IsFalse(ModelServerAddress.IsLoopback("127.1"));
        Assert.IsFalse(ModelServerAddress.IsLoopback(""));

        // Host (rejects parser-confusion authorities cleanly)
        Assert.AreEqual("127.0.0.1", ModelServerAddress.Host("http://127.0.0.1:8080/v1"));
        Assert.AreEqual("127.0.0.1", ModelServerAddress.Host("http://127.0.0.1:/v1"));
        Assert.AreEqual("::1", ModelServerAddress.Host("http://[::1]:8000/v1"));
        Assert.AreEqual("::1", ModelServerAddress.Host("http://[::1]:/v1"));
        Assert.AreEqual("box.example.ts.net", ModelServerAddress.Host("HTTP://Box.Example.ts.net:11434/v1"));
        foreach (var malformed in new[]
                 {
                     "models.example.com:8000",
                     "http://",
                     "http://[]/v1",
                     "http://[::1]evil.com/v1",
                     "http://[[::1]]:8000/v1",
                     "http://[::1]]:8000/v1",
                     "http://[127.0.0.1]:8000/v1",
                     "http://[localhost]:8000/v1",
                     "http://[not:ipv6]:8000/v1",
                     "http://127.0.0.1:80:90/v1",
                     "http://127.0.0.1:abc/v1",
                     "http://[::1]:bad/v1",
                     "http://127.0.0.1:0/v1",
                     "http://127.0.0.1:65536/v1",
                     "http://127.0.0.1\\@evil.com/v1",
                     "http://127.0.0.1 evil.com/v1",
                 })
            Assert.IsNull(ModelServerAddress.Host(malformed), "malformed authority must return null: " + malformed);
    }

    /// <summary>**<see cref="ModelAccountWords"/>, <see cref="ModelAccountRefusal"/>, and <c>IsOpenServer</c>** match
    /// every check sentence in <c>ModelAccounts.swift</c> and every model-account refusal code in <c>RefusalWords.swift</c>.
    /// Bugs caught: wrong check wording on setup page, missing-name crash or placeholder leak in <c>not_offered</c> /
    /// <c>open</c> / <c>change</c> / <c>mac</c> / <c>older</c>, or reading refusal words instead of <c>code == "open"</c>.</summary>
    [TestMethod]
    public void Refusal_and_check_words_match_Swift_and_reject_missing_names()
    {
        var swift = Source("ModelAccounts.swift");
        var checkBlock = Slice(swift, "public static func check(", "default: nil");
        var simpleChecks = Regex.Matches(checkBlock, @"case ""(\w+)"": String\(l10n: ""([^""]+)""\)")
            .ToDictionary(m => m.Groups[1].Value, m => m.Groups[2].Value);
        Assert.AreEqual(6, simpleChecks.Count);
        foreach (var (code, expected) in simpleChecks)
            Assert.AreEqual(expected, ModelAccountWords.Check(code), code);

        Assert.AreEqual(
            "OpenRouter has no model named qwen/qwen3.9. Delete Writer, then add it again with another model.",
            ModelAccountWords.Check("not_offered", new Dictionary<string, string>
            {
                ["provider"] = "OpenRouter",
                ["model"] = "qwen/qwen3.9",
                ["agent"] = "Writer",
            }));
        Assert.IsNull(ModelAccountWords.Check("not_offered", null), "not_offered with null names");
        Assert.IsNull(ModelAccountWords.Check("not_offered", new Dictionary<string, string> { ["provider"] = "OpenRouter", ["model"] = "m" }),
                      "not_offered missing agent");
        Assert.IsNull(ModelAccountWords.Check("path_names"), "unapproved code returns null");

        Assert.AreEqual("OpenRouter has no model named qwen/qwen3.9.",
                        ModelAccountWords.NoSuchModel("qwen/qwen3.9", ModelProvider.OpenRouter));
        Assert.AreEqual("Your model server has no model named local-7b.",
                        ModelAccountWords.NoSuchModel("local-7b", ModelProvider.Own));

        // All 9 approved refusal codes from RefusalWords.swift / hub.ACCOUNT_WORDS
        var refusals = new (string Code, Dictionary<string, string> Names, string Expected)[]
        {
            ("plain_http", new(), "Plain http works only over Tailscale or on the agent's own server. Use that machine's Tailscale address, or https."),
            ("address", new(), "Write the address as http:// or https://, then the host, and a port and a path if it has them."),
            ("pooled", new(), "The fleet manager may give this key. Set it to You alone in Settings \u203a Secrets, then save again."),
            ("placement", new(), "Founderizer no longer has this key or address. Start again from Add agent."),
            ("open", new() { ["server"] = "app-1" }, "app-1 has an agent on a model server with no key, so it takes no other agent. Choose another server."),
            ("change", new() { ["agent"] = "Writer", ["provider"] = "Gemini" }, "Writer stays on Gemini. For another AI, add a new agent."),
            ("change_server", new() { ["agent"] = "Writer" }, "Writer stays on its model server. For another AI, add a new agent."),
            ("mac", new() { ["server"] = "mac-1", ["provider"] = "Gemini" }, "mac-1 is a Mac. An agent on Gemini needs a Linux server: choose another one."),
            ("older", new() { ["server"] = "app-1" }, "app-1 runs an older Founderizer that cannot do this yet. It updates itself when it has no job; then try again."),
        };
        foreach (var (code, names, expected) in refusals)
        {
            var refusal = new ModelAccountRefusal(code, names);
            Assert.AreEqual(expected, refusal.Words, code);
            Assert.AreEqual(refusal, new ModelAccountRefusal(code, new Dictionary<string, string>(names)), code + " structural equality");
            Assert.AreEqual(refusal.GetHashCode(), new ModelAccountRefusal(code, new Dictionary<string, string>(names)).GetHashCode(), code + " hash code");
            foreach (var missingKey in names.Keys)
            {
                var incomplete = new Dictionary<string, string>(names);
                incomplete.Remove(missingKey);
                Assert.IsNull(new ModelAccountRefusal(code, incomplete).Words, $"{code} without {missingKey}");
            }
        }
        foreach (var unmapped in new[] { "no_sign_in", "kind_kept", "in_use", "model_prefix", "path_names", "kind" })
            Assert.IsNull(new ModelAccountRefusal(unmapped).Words, unmapped);

        // HubException helpers: IsOpenServer decides by code == "open", never by words
        var openRefusal = HubException.Refusal(400, null, "app-1 has an agent on a model server with no key", "open");
        Assert.IsTrue(openRefusal.IsOpenServer());
        Assert.AreEqual(new ModelAccountRefusal("open"), openRefusal.AccountRefusal());
        Assert.AreEqual("app-1 has an agent on a model server with no key", openRefusal.AccountRefusalWords());

        var pooledRefusal = HubException.Refusal(409, null, "raw hub text", "pooled");
        Assert.IsFalse(pooledRefusal.IsOpenServer());
        Assert.AreEqual("The fleet manager may give this key. Set it to You alone in Settings \u203a Secrets, then save again.",
                        pooledRefusal.AccountRefusalWords());

        var noAnswer = HubException.NoAnswer();
        Assert.IsFalse(noAnswer.IsOpenServer());
        Assert.IsNull(noAnswer.AccountRefusal());
        Assert.IsNull(noAnswer.AccountRefusalWords());
    }

    /// <summary>**<see cref="ModelAccountsClient"/> sends the exact <c>POST /ui/team/accounts</c> wire bodies of
    /// <c>HubClient.swift</c> and <c>hub.py</c>**, omits null fields, validates inputs before sending, validates receipts,
    /// maps generation changes cleanly, and preserves hub refusal codes/words. Bugs caught: serializing null optional
    /// fields that <c>hub.py</c> rejects on owner labels, sending unnormalized model server addresses, accepting a forged
    /// receipt for another account or wrong delete flag, swallowing a 409 <c>pooled</c> refusal as generation changed, or
    /// sending an invalid <c>base_sha256</c> / account ID / seller without model to the hub.</summary>
    [TestMethod]
    public async Task ModelAccountsClient_saves_deletes_validates_and_propagates_refusals()
    {
        var calls = new FakeAccountCalls((route, body, id) =>
        {
            using var doc = JsonDocument.Parse(body);
            var account = doc.RootElement.GetProperty("account").GetString()!;
            var deleting = doc.RootElement.TryGetProperty("delete", out var d) && d.GetBoolean();
            return new OwnerAnswer<ModelAccountReceipt>(
                new ModelAccountReceipt(true, id.ToString("D"), account, Revision, NewSha, true, deleting, false));
        });
        var client = new ModelAccountsClient(calls);

        // 1. Save key account (Gemini) — matches HubClient.swift saveModelAccount fields (no null address/model keys)
        var reqId = Guid.Parse("11111111-2222-4333-8444-555555555555");
        var keyResult = await client.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef), reqId);
        Assert.IsFalse(keyResult.IsGenerationChanged);
        Assert.AreEqual("iris-gemini", keyResult.Value!.Account);
        Assert.AreEqual(NewSha, keyResult.Value.Sha256);
        Assert.AreEqual("ui/team/accounts", calls.Posts[0].Route);
        using (var sent = JsonDocument.Parse(calls.Posts[0].Body))
        {
            var props = sent.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetRawText());
            CollectionAssert.AreEquivalent(
                new[] { "base_sha256", "account", "provider", "title", "kind", "secret" },
                props.Keys.ToList());
            Assert.AreEqual($"\"{Sha}\"", props["base_sha256"]);
            Assert.AreEqual("\"iris-gemini\"", props["account"]);
            Assert.AreEqual("\"google\"", props["provider"]);
            Assert.AreEqual("\"Gemini\"", props["title"]);
            Assert.AreEqual("\"key\"", props["kind"]);
            Assert.AreEqual($"\"{KeyRef}\"", props["secret"]);
        }

        // Verify field names match HubClient.swift saveModelAccount directly
        var hubSwift = Source("HubClient.swift");
        var saveFn = Slice(hubSwift, "public func saveModelAccount(", "public func prepareServerRuntime(");
        foreach (var field in new[] { "base_sha256", "account", "provider", "title", "kind", "secret", "address", "model" })
            Assert.Contains($"\"{field}\"", saveFn, "HubClient.swift saveModelAccount field " + field);

        // 2. Save seller key account (OpenRouter with model)
        var sellerResult = await client.SaveAsync(
            Sha, "iris-openrouter", ModelAccountWrite.ForKey(ModelProvider.OpenRouter, KeyRef, "openrouter/qwen/qwen3.8-max"));
        Assert.AreEqual("iris-openrouter", sellerResult.Value!.Account);
        using (var sent = JsonDocument.Parse(calls.Posts[1].Body))
        {
            Assert.AreEqual("openrouter/qwen/qwen3.8-max", sent.RootElement.GetProperty("model").GetString());
            Assert.IsFalse(sent.RootElement.TryGetProperty("address", out _));
        }

        // 3. Save loopback model server (normalizes address, omits null secret and model)
        var serverResult = await client.SaveAsync(
            Sha, "iris-model-server", ModelAccountWrite.ForServer("HTTP://LocalHost:11434"));
        Assert.AreEqual("iris-model-server", serverResult.Value!.Account);
        using (var sent = JsonDocument.Parse(calls.Posts[2].Body))
        {
            var props = sent.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetRawText());
            CollectionAssert.AreEquivalent(
                new[] { "base_sha256", "account", "provider", "title", "kind", "address" },
                props.Keys.ToList());
            Assert.AreEqual("\"http://localhost:11434/v1\"", props["address"]);
            Assert.AreEqual("\"own\"", props["provider"]);
            Assert.AreEqual("\"server\"", props["kind"]);
        }

        // 4. Save model server with key + own/ model, https loopback without key, Grok unprefixed model, and ForProvider
        var keyedServer = await client.SaveAsync(
            Sha, "iris-remote", ModelAccountWrite.ForServer("https://models.example.com/api/", KeyRef, "own/qwen3-coder-30b"));
        Assert.AreEqual("iris-remote", keyedServer.Value!.Account);
        using (var sent = JsonDocument.Parse(calls.Posts[3].Body))
        {
            Assert.AreEqual(KeyRef, sent.RootElement.GetProperty("secret").GetString());
            Assert.AreEqual("https://models.example.com/api", sent.RootElement.GetProperty("address").GetString());
            Assert.AreEqual("own/qwen3-coder-30b", sent.RootElement.GetProperty("model").GetString());
        }

        var httpsLoopback = await client.SaveAsync(Sha, "iris-tls-local", ModelAccountWrite.ForServer("https://127.0.0.1:8443"));
        Assert.AreEqual("iris-tls-local", httpsLoopback.Value!.Account);

        var grokWithModel = await client.SaveAsync(Sha, "iris-grok", ModelAccountWrite.ForKey(ModelProvider.Grok, KeyRef, "grok-4.7"));
        Assert.AreEqual("iris-grok", grokWithModel.Value!.Account);
        using (var sent = JsonDocument.Parse(calls.Posts[5].Body))
            Assert.AreEqual("grok-4.7", sent.RootElement.GetProperty("model").GetString());

        var viaProvider = await client.SaveAsync(
            Sha, "iris-via-provider", ModelAccountWrite.ForProvider(ModelProvider.Gemini, secret: KeyRef));
        Assert.AreEqual("iris-via-provider", viaProvider.Value!.Account);
        using (var sent = JsonDocument.Parse(calls.Posts[6].Body))
        {
            Assert.AreEqual("google", sent.RootElement.GetProperty("provider").GetString());
            Assert.AreEqual("key", sent.RootElement.GetProperty("kind").GetString());
            Assert.AreEqual("Gemini", sent.RootElement.GetProperty("title").GetString());
        }

        // 5. Save plain owner label (no kind, no secret/address/model keys)
        var labelResult = await client.SaveAsync(Sha, "codex-main", ModelAccountWrite.ForLabel("openai", "Codex Pro"));
        Assert.AreEqual("codex-main", labelResult.Value!.Account);
        using (var sent = JsonDocument.Parse(calls.Posts[7].Body))
        {
            var props = sent.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetRawText());
            CollectionAssert.AreEquivalent(new[] { "base_sha256", "account", "provider", "title" }, props.Keys.ToList());
        }

        // 6. Delete account sends exactly {base_sha256, account, delete: true}
        var deleteResult = await client.DeleteAsync(Sha, "iris-gemini");
        Assert.IsTrue(deleteResult.Value!.Deleted);
        using (var sent = JsonDocument.Parse(calls.Posts[8].Body))
        {
            var props = sent.RootElement.EnumerateObject().ToDictionary(p => p.Name, p => p.Value.GetRawText());
            CollectionAssert.AreEquivalent(new[] { "base_sha256", "account", "delete" }, props.Keys.ToList());
            Assert.AreEqual("true", props["delete"]);
        }

        // 7. Client-side validation rejects malformed inputs before touching the wire
        var postCountBefore = calls.Posts.Count;
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync("bad-sha", "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "Iris-Gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "a", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, "not-a-ref")));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Own, KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-router", ModelAccountWrite.ForKey(ModelProvider.OpenRouter, KeyRef, model: null)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-router", ModelAccountWrite.ForKey(ModelProvider.OpenRouter, KeyRef, model: "qwen/qwen3.8-max")));
        var badGeminiModel = await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef, model: "gemini-3.1-pro")));
        Assert.AreEqual("entry", badGeminiModel.ParamName, "ValidateModel uses entry as ParamName");
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-gemini", new ModelAccountWrite("google", "Gemini", "key", KeyRef, Address: "https://models.example.com/v1")));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-own", ModelAccountWrite.ForServer("http://192.168.1.50:11434")));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-own", ModelAccountWrite.ForServer("https://models.example.com/v1", secret: null)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-own", ModelAccountWrite.ForServer("http://127.0.0.1:8080/v1", model: "qwen3-30b")));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-bad", new ModelAccountWrite("google", "Line 1\nLine 2", "key", KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-bad", new ModelAccountWrite("google", new string('t', 61), "key", KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-bad", new ModelAccountWrite("openai", "Plan", null, Secret: KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.SaveAsync(Sha, "iris-bad", new ModelAccountWrite("google", "Gemini", "plan", KeyRef)));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.DeleteAsync("not-a-sha", "iris-gemini"));
        await Assert.ThrowsExactlyAsync<ArgumentException>(() => client.DeleteAsync(Sha, "Bad_Id"));
        Assert.AreEqual(postCountBefore, calls.Posts.Count, "rejected inputs must never hit the wire");

        // 8. Generation change maps cleanly (both returned and thrown, for save and delete)
        var genChangedClient = new ModelAccountsClient(new FakeAccountCalls((_, _, _) => OwnerAnswer<ModelAccountReceipt>.GenerationChanged));
        Assert.IsTrue((await genChangedClient.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef))).IsGenerationChanged);
        Assert.IsTrue((await genChangedClient.DeleteAsync(Sha, "iris-gemini")).IsGenerationChanged);

        var thrownGenClient = new ModelAccountsClient(new FakeAccountCalls((_, _, _) =>
            throw HubException.Refusal(409, null, "hub generation changed; refresh state", "hub_changed")));
        Assert.IsTrue((await thrownGenClient.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef))).IsGenerationChanged);
        Assert.IsTrue((await thrownGenClient.DeleteAsync(Sha, "iris-gemini")).IsGenerationChanged);

        // 9. Non-generation 409 refusal preserves Code and HubWords intact
        var pooledClient = new ModelAccountsClient(new FakeAccountCalls((_, _, _) =>
            throw HubException.Refusal(409, null, "The fleet manager may give this key.", "pooled")));
        var ex = await Assert.ThrowsExactlyAsync<HubException>(() =>
            pooledClient.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef)));
        Assert.AreEqual(409, ex.Status);
        Assert.AreEqual("pooled", ex.Code);
        Assert.AreEqual("The fleet manager may give this key.", ex.HubWords);

        // 10. Bad receipt (ok=false, wrong request_id, wrong account, wrong deleted flag, bad sha256, bad revision) throws InvalidResponse
        foreach (var (why, makeReceipt) in new (string Why, Func<Guid, ModelAccountReceipt> Make)[]
                 {
                     ("ok is false", id => new ModelAccountReceipt(false, id.ToString("D"), "iris-gemini", Revision, NewSha, true, false)),
                     ("wrong request_id", _ => new ModelAccountReceipt(true, Guid.NewGuid().ToString("D"), "iris-gemini", Revision, NewSha, true, false)),
                     ("wrong account", id => new ModelAccountReceipt(true, id.ToString("D"), "other-account", Revision, NewSha, true, false)),
                     ("wrong deleted flag on save", id => new ModelAccountReceipt(true, id.ToString("D"), "iris-gemini", Revision, NewSha, true, true)),
                     ("invalid sha256", id => new ModelAccountReceipt(true, id.ToString("D"), "iris-gemini", Revision, "not-a-sha", true, false)),
                     ("invalid revision", id => new ModelAccountReceipt(true, id.ToString("D"), "iris-gemini", "not-a-rev", NewSha, true, false)),
                 })
        {
            var badClient = new ModelAccountsClient(new FakeAccountCalls((_, _, id) => new OwnerAnswer<ModelAccountReceipt>(makeReceipt(id))));
            var invalid = await Assert.ThrowsExactlyAsync<HubException>(() =>
                badClient.SaveAsync(Sha, "iris-gemini", ModelAccountWrite.ForKey(ModelProvider.Gemini, KeyRef)), why);
            Assert.AreEqual(HubErrorKind.InvalidResponse, invalid.Kind, why);
        }

        var wrongDeletedClient = new ModelAccountsClient(new FakeAccountCalls((_, _, id) =>
            new OwnerAnswer<ModelAccountReceipt>(new ModelAccountReceipt(true, id.ToString("D"), "iris-gemini", Revision, NewSha, true, false))));
        var invalidDel = await Assert.ThrowsExactlyAsync<HubException>(() => wrongDeletedClient.DeleteAsync(Sha, "iris-gemini"));
        Assert.AreEqual(HubErrorKind.InvalidResponse, invalidDel.Kind);
    }
}
