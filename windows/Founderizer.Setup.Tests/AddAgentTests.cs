using System;
using System.Collections.Generic;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Servers;
using Founderizer.Owner.Vault;
using Founderizer.Setup.Agents;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Setup.Tests;

/// <summary>**AddAgentModel, Start.Prepare, SignIn(replace: true), and ModelAccountWords.Check** (Wave C L7d-2; the
/// Mac's <c>AddAgentView.swift</c>, <c>OtherModelsPages.swift</c>, <c>AgentSetupWizard.swift</c>,
/// <c>MachineSignInSection.swift</c>, and <c>AgentSetupFlow.swift</c>): purely in-process tests with zero network
/// access, break-first assertions, and strict secret-wiping and disposal checks.</summary>
[TestClass]
public sealed class AddAgentTests
{
    private static readonly Uri HubUri = new("http://100.64.0.9:8765/");
    private static readonly string Sha1 = new('a', 64);
    private static readonly string Sha2 = new('b', 64);
    private static readonly string Sha3 = new('c', 64);
    private static readonly string Rev1 = new('1', 40);
    private const string KeyRef1 = "bws://00000011-0000-4000-8000-000000000011";
    private const string KeyRef2 = "bws://00000012-0000-4000-8000-000000000012";
    private const string FleetId = "0123456789abcdef";

    // ---------------------------------------------------------------- test doubles (all in-process, zero network)

    private sealed class FakeAddHub : OwnerReads.ICalls, IModelAccountsCalls, IAgentsCalls
    {
        public string? Database { get; set; } = "db-1";
        public string ServersJson { get; set; } = DefaultServersJson();
        public string TeamJson { get; set; } = DefaultTeamJson();
        public string MachinesJson { get; set; } = "{\"db\":\"db-1\",\"machines\":[]}";
        public Queue<string> TeamQueue { get; } = new();
        public Queue<string> ServersQueue { get; } = new();
        public Func<string, string, CancellationToken, Task<HubException?>>? OnPostAsync { get; set; }
        public Func<string, bool>? GenerationChangedOn { get; set; }
        public List<(string Route, string Body)> Posts { get; } = [];
        public List<string> Gets { get; } = [];
        public long NextJobId { get; set; } = 41;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, int limit, CancellationToken cancel) where T : class =>
            GetAsync(route, type, null, limit, cancel);

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type,
                                                IReadOnlyList<(string Name, string Value)>? query, int limit,
                                                CancellationToken cancel) where T : class
        {
            cancel.ThrowIfCancellationRequested();
            lock (Gets) Gets.Add(route);
            if (GenerationChangedOn?.Invoke(route) == true)
                return Task.FromResult(OwnerAnswer<T>.GenerationChanged);
            var json = route switch
            {
                "ui/servers" => ServersQueue.Count > 0 ? ServersQueue.Dequeue() : ServersJson,
                "ui/team" => TeamQueue.Count > 0 ? TeamQueue.Dequeue() : TeamJson,
                "ui/machines" => MachinesJson,
                _ => throw new InvalidOperationException("Unexpected GET route: " + route),
            };
            return Task.FromResult(new OwnerAnswer<T>(JsonSerializer.Deserialize(json, type)));
        }

        public async Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route, TBody body, JsonTypeInfo<TBody> bodyType, JsonTypeInfo<TAnswer> answerType,
            Guid? requestId, CancellationToken cancel) where TAnswer : class
        {
            var payload = JsonSerializer.Serialize(body, bodyType);
            lock (Posts) Posts.Add((route, payload));
            if (OnPostAsync is not null)
            {
                var err = await OnPostAsync(route, payload, cancel).ConfigureAwait(false);
                if (err is not null) throw err;
            }
            cancel.ThrowIfCancellationRequested();
            if (GenerationChangedOn?.Invoke(route) == true)
                return OwnerAnswer<TAnswer>.GenerationChanged;

            var id = (requestId ?? Guid.NewGuid()).ToString("D");
            using var doc = JsonDocument.Parse(payload);
            var root = doc.RootElement;
            string response;
            if (route == HubWireRoutes.SaveAccount)
            {
                var account = root.GetProperty("account").GetString()!;
                var deleted = root.TryGetProperty("delete", out var d) && d.ValueKind == JsonValueKind.True;
                response = $"{{\"ok\":true,\"request_id\":\"{id}\",\"account\":\"{account}\",\"revision\":\"{Rev1}\"," +
                           $"\"sha256\":\"{Sha2}\",\"changed\":true,\"deleted\":{(deleted ? "true" : "false")}}}";
            }
            else if (route.StartsWith("ui/servers/", StringComparison.Ordinal) && route.EndsWith("/agents", StringComparison.Ordinal))
            {
                var server = route.Split('/')[2];
                var agent = root.GetProperty("agent").GetString()!;
                var runtime = root.TryGetProperty("runtime", out var rt) ? rt.GetString()! : "opencode";
                var jobId = NextJobId++;
                response = $"{{\"ok\":true,\"request_id\":\"{id}\",\"agent\":\"{agent}\",\"server\":\"{server}\"," +
                           $"\"runtime\":\"{runtime}\",\"job\":{jobId},\"revision\":\"{Rev1}\",\"sha256\":\"{Sha3}\"}}";
            }
            else if (route.StartsWith("ui/servers/", StringComparison.Ordinal) && route.EndsWith("/prepare", StringComparison.Ordinal))
            {
                var server = route.Split('/')[2];
                var agent = root.GetProperty("agent").GetString()!;
                var runtime = root.GetProperty("runtime").GetString()!;
                var jobId = NextJobId++;
                response = $"{{\"ok\":true,\"request_id\":\"{id}\",\"agent\":\"{agent}\",\"server\":\"{server}\"," +
                           $"\"runtime\":\"{runtime}\",\"job\":{jobId}}}";
            }
            else if (route.StartsWith("ui/machines/", StringComparison.Ordinal) && route.EndsWith("/signin", StringComparison.Ordinal))
            {
                var agent = route.Split('/')[2];
                response = $"{{\"ok\":true,\"request_id\":\"{id}\",\"agent\":\"{agent}\"}}";
            }
            else
            {
                response = $"{{\"ok\":true,\"request_id\":\"{id}\"}}";
            }
            return new OwnerAnswer<TAnswer>(JsonSerializer.Deserialize(response, answerType));
        }
    }

    private sealed class FakeSellerHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> respond)
        : HttpMessageHandler
    {
        public List<Uri?> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request.RequestUri);
            return respond(request, cancellationToken);
        }
    }

    private sealed class FakeVaultCalls(string agent, string machine) : IVaultCalls
    {
        public Uri? Hub => HubUri;
        public string? Database => "db-1";
        public bool WritesNow => true;
        public IReadOnlyList<string> Features => ["central_vault", "signed_grants", "secrets", "secret_grants"];
        public IReadOnlyList<OwnerNeed> Needs => [];
        public IReadOnlyList<string> Holders => [agent];
        public DateTimeOffset Now => DateTimeOffset.FromUnixTimeSeconds(1763700100);
        public List<(string Route, string Body)> Posts { get; } = [];

        public Task<OwnerAnswer<JsonDocument>> GetAsync(string route, IReadOnlyList<(string Name, string Value)>? query,
                                                        int limit, CancellationToken cancel)
        {
            var json = route switch
            {
                "ui/state" => "{\"db\":\"db-1\",\"time\":1763700100}",
                "ui/vault" => $"{{\"db\":\"db-1\",\"fleet\":\"{FleetId}\",\"central\":{{\"ok\":true,\"recipient\":\"age1examplekey\"}}}}",
                "ui/team" => $"{{\"db\":\"db-1\",\"revision\":\"{Rev1}\",\"sha256\":\"{Sha3}\"," +
                             $"\"lines\":[{{\"agent\":\"juno\",\"role\":\"manager\"}},{{\"agent\":\"{agent}\",\"role\":\"worker\",\"reports_to\":\"juno\",\"placement\":{{\"machine\":\"{machine}\"}}}}]," +
                             "\"open_tasks\":{}}",
                _ => throw new InvalidOperationException("Unexpected vault GET: " + route),
            };
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(json)));
        }

        public Task<OwnerAnswer<JsonDocument>> PostAsync<TBody>(string route, TBody body, JsonTypeInfo<TBody> type,
                                                                Guid requestId, CancellationToken cancel)
        {
            var payload = JsonSerializer.Serialize(body, type);
            Posts.Add((route, payload));
            var id = requestId.ToString("D");
            string response;
            if (route == "ui/secrets/grant")
            {
                using var doc = JsonDocument.Parse(payload);
                var login = doc.RootElement.GetProperty("login").GetString()!;
                var target = doc.RootElement.GetProperty("agent").GetString()!;
                var grant = doc.RootElement.GetProperty("grant").GetString()!;
                response = $"{{\"ok\":true,\"request_id\":\"{id}\",\"login\":\"{login}\",\"agent\":\"{target}\",\"grant\":\"{grant}\",\"changed\":true}}";
            }
            else
            {
                response = $"{{\"ok\":true,\"request_id\":\"{id}\"}}";
            }
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(response)));
        }

        public Task RefreshAsync() => Task.CompletedTask;
    }

    private sealed class MemoryGrantClock : IGrantClockRecord
    {
        private readonly Dictionary<string, long> values = [];
        public long? Last(string fleet) => values.TryGetValue(fleet, out var at) ? at : null;
        public void Keep(string fleet, long at) => values[fleet] = at;
    }

    private static string DefaultServersJson(string? worker2Job = null) =>
        "{\"db\":\"db-1\",\"time\":1763700100,\"servers\":[" +
        "{\"name\":\"hub-1\",\"hub\":true,\"joined\":true,\"agents\":[\"juno\"],\"available\":false,\"why\":[\"manager_alone\"],\"kind\":\"linux\"}," +
        "{\"name\":\"worker-1\",\"hub\":false,\"joined\":true,\"agents\":[\"bob\"],\"available\":true,\"why\":[],\"kind\":\"linux\",\"model_providers\":[\"google\",\"xai\",\"opencode-go\",\"openrouter\",\"ollama-cloud\",\"own\"]}," +
        $"{{\"name\":\"worker-2\",\"hub\":false,\"joined\":true,\"agents\":[],\"available\":true,\"why\":[],\"kind\":\"linux\",\"model_providers\":[\"google\",\"xai\",\"opencode-go\",\"openrouter\",\"ollama-cloud\",\"own\"]{(worker2Job is null ? "" : ",\"job\":" + worker2Job)}}}," +
        "{\"name\":\"worker-old\",\"hub\":false,\"joined\":true,\"agents\":[],\"available\":true,\"why\":[],\"kind\":\"linux\"}," +
        "{\"name\":\"mac-1\",\"hub\":false,\"joined\":true,\"agents\":[],\"available\":true,\"why\":[],\"kind\":\"mac\"}" +
        "]}";

    private static string DefaultTeamJson(string? extraLines = null, string? accounts = null, string? sha = null) =>
        $"{{\"db\":\"db-1\",\"revision\":\"{Rev1}\",\"sha256\":\"{sha ?? Sha1}\"," +
        $"\"lines\":[{{\"agent\":\"juno\",\"role\":\"manager\"}},{{\"agent\":\"bob\",\"role\":\"worker\",\"reports_to\":\"juno\"}}{(extraLines is null ? "" : "," + extraLines)}]," +
        $"\"open_tasks\":{{}}{(accounts is null ? "" : ",\"accounts\":" + accounts)}}}";

    private static HttpClient SellerHttp(HttpStatusCode status, string body, out FakeSellerHandler handler)
    {
        handler = new FakeSellerHandler((_, _) => Task.FromResult(new HttpResponseMessage(status)
        {
            Content = new StringContent(body, Encoding.UTF8, "application/json"),
        }));
        return new HttpClient(handler);
    }

    // ---------------------------------------------------------------- 1. Name & server validation

    /// <summary>**Name normalization, spelling, live AgentNameProblem, Offered server filtering (manager_alone /
    /// onAccount / alone), and AgentProblem** match <c>AddAgentView.swift</c> and <c>ServerRules</c>. The bugs this
    /// catches: accepting reserved <c>"owner"</c> or duplicate names, offering Macs or busy servers to model-account
    /// agents, offering shared servers to a loopback keyless model server, or losing <c>manager_alone</c> reason text.</summary>
    [TestMethod]
    public async Task Name_validation_server_offering_and_placement_problem_enforce_all_rules()
    {
        var hub = new FakeAddHub();
        using var model = new AddAgentModel(new AddAgentSettings { Calls = hub });
        await model.ReadAsync();

        // ReadAsync suggests the first free name after juno (bob is not in the suggested list, so iris comes second).
        Assert.AreEqual("Iris", model.View.Name);
        Assert.AreEqual("iris", model.View.Key);
        Assert.AreEqual("Iris", model.View.Spelling);
        Assert.IsNull(model.View.NameProblem);
        Assert.AreEqual(AddAgentMode.Naming, model.View.Mode);
        Assert.IsTrue(model.View.OffersOtherModels);

        // Invalid names and duplicates report ServerRules.AgentNameProblem.
        model.SetName("a");
        Assert.AreEqual("Use a name of 2 to 31 characters: a-z, 0-9 and -, starting with a letter.", model.View.NameProblem);
        model.SetName("Owner");
        Assert.AreEqual("owner", model.View.Key);
        Assert.AreEqual("Use a name of 2 to 31 characters: a-z, 0-9 and -, starting with a letter.", model.View.NameProblem);
        model.SetName("  Bob  ");
        Assert.AreEqual("bob", model.View.Key);
        Assert.AreEqual("An agent with this name exists.", model.View.NameProblem);

        // Mixed-case valid name preserves spelling when agent_spelling is served.
        model.SetName(" DevOps ");
        Assert.AreEqual("devops", model.View.Key);
        Assert.AreEqual("DevOps", model.View.Spelling);
        Assert.IsNull(model.View.NameProblem);

        // Plan choice offers all available servers sorted fewest-agents-first (hub-1 excluded for manager_alone).
        model.ChoosePlan("claude");
        Assert.AreEqual(AddAgentMode.Servers, model.View.Mode);
        CollectionAssert.AreEqual(
            new[] { "worker-2", "worker-old", "mac-1", "worker-1" },
            model.View.OfferedServers.Select(s => s.Name).ToArray(),
            "fewest agents first, preserving hub order on ties, excluding unavailable manager_alone server");

        // Key-account choice filters out Mac and older Linux servers without model_providers.
        model.Choose(new AddAgentChoice.Account(ModelProvider.Gemini));
        CollectionAssert.AreEqual(
            new[] { "worker-2", "worker-1" },
            model.View.OfferedServers.Select(s => s.Name).ToArray(),
            "only Linux servers that take model accounts");

        // Loopback keyless own model server sets Alone=true and filters out worker-1 (which already hosts bob).
        model.Unchoose();
        model.OpenOtherModels();
        model.OpenAddress();
        model.SetAddress("http://127.0.0.1:11434");
        Assert.IsTrue(model.SubmitAddress());
        Assert.IsTrue(model.View.Alone);
        CollectionAssert.AreEqual(
            new[] { "worker-2" },
            model.View.OfferedServers.Select(s => s.Name).ToArray(),
            "loopback keyless server requires an empty Linux server");

        // AgentProblem on null server and manager_alone server.
        Assert.AreEqual("Select a server.", model.View.Problem);
        model.SelectServer("hub-1");
        Assert.AreEqual("The fleet manager runs there, and it runs alone.", model.View.Problem);
        model.SelectServer("worker-2");
        Assert.IsNull(model.View.Problem);
    }

    // ---------------------------------------------------------------- 2. Plan agent creation, 409, generation change, retry, progress

    /// <summary>**Plan agent creation (<c>claude</c> and <c>codex</c>), 409 <c>team_changed</c> rebase,
    /// <c>IsGenerationChanged</c>, refusal mapping, job progress, and lead-preserving retry.** The bugs this catches:
    /// failing on a transient 409 <c>team_changed</c> instead of retrying once, retrying after <c>hub_changed</c>,
    /// showing raw runtime names instead of <see cref="ServerRules"/> progress, or downgrading a lead to worker on retry.</summary>
    [TestMethod]
    public async Task Plan_agent_creation_handles_claude_codex_conflicts_generation_changes_progress_and_retry()
    {
        var hub = new FakeAddHub();
        var notedSpellings = new List<(string Key, string Spelling)>();
        var refreshes = 0;
        using var model = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            NoteSpelling = (k, s) => notedSpellings.Add((k, s)),
            Refresh = () => { refreshes++; return Task.CompletedTask; },
            Pause = (_, _) => Task.CompletedTask,
        });
        await model.ReadAsync();
        model.SetName("Ada");
        model.ChoosePlan("claude");

        // First attempt hits 409 team_changed; model re-reads team and retries once with fresh sha256.
        hub.TeamQueue.Enqueue(DefaultTeamJson(sha: Sha1));
        hub.TeamQueue.Enqueue(DefaultTeamJson(sha: Sha2));
        var attempts = 0;
        hub.OnPostAsync = (route, _, _) =>
        {
            if (route == "ui/servers/worker-2/agents" && attempts++ == 0)
                return Task.FromResult<HubException?>(HubException.Refusal(409, null, "The team changed.", ManagerRename.TeamChanged));
            return Task.FromResult<HubException?>(null);
        };

        Assert.IsTrue(await model.PlaceAsync("worker-2"));
        Assert.AreEqual(2, hub.Posts.Count, "retried once on team_changed");
        StringAssert.Contains(hub.Posts[0].Body, $"\"base_sha256\":\"{Sha1}\"");
        StringAssert.Contains(hub.Posts[1].Body, $"\"base_sha256\":\"{Sha2}\"");
        StringAssert.Contains(hub.Posts[1].Body, "\"agent\":\"ada\",\"runtime\":\"claude\",\"role\":\"worker\"");
        Assert.AreEqual(AddAgentMode.Progress, model.View.Mode);
        Assert.IsNotNull(model.View.Receipt);
        Assert.AreEqual("ada", model.View.Receipt.Agent);
        Assert.AreEqual(1, refreshes);
        CollectionAssert.AreEqual(new[] { ("ada", "Ada") }, notedSpellings);

        // WatchJobAsync polls until job finishes and builds JobProgress via ServerRules.
        var jobId = model.View.Receipt.Job;
        hub.ServersQueue.Enqueue(DefaultServersJson(
            $"{{\"id\":{jobId},\"kind\":\"install\",\"state\":\"running\",\"created\":1763700000,\"updated\":1763700090,\"agent\":\"ada\",\"runtime\":\"claude\",\"step\":\"checkout\"}}"));
        hub.ServersQueue.Enqueue(DefaultServersJson(
            $"{{\"id\":{jobId},\"kind\":\"install\",\"state\":\"failed\",\"created\":1763700000,\"updated\":1763700095,\"agent\":\"ada\",\"runtime\":\"claude\",\"step\":\"runtime\",\"detail\":\"Claude Code did not install.\"}}"));

        var seenRunningTitle = "";
        model.Changed += (_, v) =>
        {
            if (v.JobProgress is { State: "running" } p) seenRunningTitle = p.Title;
        };
        await model.WatchJobAsync();
        Assert.AreEqual("Installing Ada on worker-2", seenRunningTitle);
        Assert.IsNotNull(model.View.JobProgress);
        Assert.AreEqual("The install of Ada stopped", model.View.JobProgress.Title);
        Assert.AreEqual("Claude Code did not install.", model.View.JobProgress.Words);
        Assert.AreEqual("Claude Code", model.View.JobProgress.ProviderWords);
        Assert.AreEqual(5, model.View.JobProgress.Steps.Count, "Linux plan install has 5 steps");
        Assert.IsTrue(model.View.JobProgress.CanRetry);
        Assert.IsFalse(model.View.JobProgress.IsDone);

        // RetryAsync preserves lead role from team.json.
        hub.OnPostAsync = null;
        hub.TeamJson = DefaultTeamJson(extraLines: "{\"agent\":\"ada\",\"role\":\"lead\",\"reports_to\":\"juno\"}", sha: Sha3);
        Assert.IsTrue(await model.RetryAsync());
        StringAssert.Contains(hub.Posts[^1].Body, "\"agent\":\"ada\",\"runtime\":\"claude\",\"role\":\"lead\"");

        // Codex + IsGenerationChanged sets GenerationChanged without retrying.
        using var codexModel = new AddAgentModel(new AddAgentSettings { Calls = hub });
        await codexModel.ReadAsync();
        codexModel.SetName("vera");
        codexModel.ChoosePlan("codex");
        hub.OnPostAsync = (_, _, _) => Task.FromResult<HubException?>(HubException.Refusal(409, null, "hub generation changed", "hub_changed"));
        var postsBefore = hub.Posts.Count;
        Assert.IsFalse(await codexModel.PlaceAsync("worker-2"));
        Assert.AreEqual(postsBefore + 1, hub.Posts.Count, "never retries on hub_changed");
        Assert.IsTrue(codexModel.View.GenerationChanged);

        // Domain refusal surfaces words on Error cleanly.
        hub.OnPostAsync = (_, _, _) => Task.FromResult<HubException?>(HubException.Refusal(409, null, "worker-2 is busy.", "busy"));
        Assert.IsFalse(await codexModel.PlaceAsync("worker-2"));
        Assert.AreEqual("worker-2 is busy.", codexModel.View.Error);
        Assert.IsFalse(codexModel.View.GenerationChanged);
    }

    // ---------------------------------------------------------------- 3. Key-provider creation (Gemini, Grok, OpenRouter + SellerModels + ModelKeyGrant)

    /// <summary>**Key-provider flow (<c>Gemini</c>, <c>Grok</c>, <c>OpenRouter</c>): vault save with guaranteed
    /// <c>char[]</c> wiping, <see cref="SellerModels"/> list validation and unreachable fallback,
    /// <see cref="ModelAccountsClient.SaveAsync"/>, <see cref="OwnerReads.AddAgentOnAccountAsync"/>, and
    /// <see cref="ModelKeyGrant.GiveAsync"/>.** The bugs this catches: raw API key left in memory after save or throw,
    /// unknown OpenRouter model silently sent to hub, unreachable seller API blocking agent creation, wrong order of
    /// account/agent/grant calls, or skipping re-grant on account retry.</summary>
    [TestMethod]
    public async Task Key_provider_flow_saves_and_wipes_key_checks_seller_models_writes_account_adds_agent_and_grants()
    {
        var hub = new FakeAddHub();
        var events = new List<string>();
        var vaultCalls = new FakeVaultCalls("iris", "worker-2");
        using var ownerKey = SoftwareOwnerKey.Create();
        var signing = new VaultSigning(vaultCalls, fleet => fleet == FleetId ? ownerKey : null, new MemoryGrantClock());
        var realGrant = AddAgentSettings.GrantKeyWith(vaultCalls, signing);

        using var openRouterHttp = SellerHttp(HttpStatusCode.OK, "{\"data\":[{\"id\":\"qwen/qwen3-coder\"}]}", out var sellerHandler);
        var takenVars = new HashSet<string>(StringComparer.Ordinal) { "OPENROUTER_IRIS_API_KEY" };

        AddAgentKeySaveRequest? capturedKeyReq = null;
        string? capturedKeySnapshot = null;

        using var model = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            AccountCalls = hub,
            SellerHttp = openRouterHttp,
            TakenKeyVariables = () => takenVars,
            SaveKey = (req, _) =>
            {
                capturedKeyReq = req;
                capturedKeySnapshot = new string(req.ApiKey);
                events.Add($"vault-save:{req.Variable}:{req.Site}");
                return Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef1));
            },
            GrantKey = async (account, agent, label, cancel) =>
            {
                events.Add($"grant:{account.Id}:{agent}");
                return await realGrant(account, agent, label, cancel).ConfigureAwait(false);
            },
        });
        hub.OnPostAsync = (route, _, _) =>
        {
            events.Add("post:" + route);
            return Task.FromResult<HubException?>(null);
        };

        await model.ReadAsync();
        Assert.AreEqual("iris", model.View.Key);

        // Navigate Other models -> Sellers -> OpenRouter key page.
        model.OpenOtherModels();
        Assert.AreEqual(AddAgentMode.OtherModels, model.View.Mode);
        Assert.AreEqual(OtherModelsPageKind.Choices, model.View.OtherPage?.Kind);
        model.OpenSellers();
        Assert.AreEqual(OtherModelsPageKind.Sellers, model.View.OtherPage?.Kind);
        model.OpenKey(ModelProvider.OpenRouter);
        Assert.AreEqual(OtherModelsPage.Key(ModelProvider.OpenRouter), model.View.OtherPage);
        Assert.AreEqual("OPENROUTER_IRIS_2_API_KEY", model.View.KeyVariable, "avoids colliding variable name");

        // SaveKeyAsync passes char[] to callback, advances to Model page, and wipes char[] to '\0'.
        var secretChars = "sk-or-v1-example-secret-key".ToCharArray();
        Assert.IsTrue(await model.SaveKeyAsync(secretChars));
        Assert.IsTrue(secretChars.All(c => c == '\0'), "API key buffer must be wiped after SaveKeyAsync");
        Assert.AreEqual("sk-or-v1-example-secret-key", capturedKeySnapshot);
        Assert.AreEqual("https://openrouter.ai", capturedKeyReq!.Site);
        Assert.AreEqual(OtherModelsPage.Model(ModelProvider.OpenRouter), model.View.OtherPage);
        Assert.IsTrue(model.View.HasSavedKey);
        Assert.AreEqual(ModelProvider.OpenRouter, model.View.SavedKeyProvider);

        // Model not in seller list shows ModelAccountWords.NoSuchModel and does not advance.
        model.SetModelName("openrouter/madeup/model-99");
        Assert.IsFalse(await model.SubmitModelAsync());
        Assert.AreEqual(ModelAccountWords.NoSuchModel("madeup/model-99", ModelProvider.OpenRouter), model.View.OtherLine);
        Assert.IsNull(model.View.Choice);
        Assert.AreEqual(1, sellerHandler.Requests.Count);

        // Valid model in seller list advances to Servers step.
        model.SetModelName("  qwen/qwen3-coder  ");
        Assert.IsTrue(await model.SubmitModelAsync());
        Assert.IsNull(model.View.OtherLine);
        Assert.AreEqual(AddAgentMode.Servers, model.View.Mode);
        Assert.AreEqual(new AddAgentChoice.Account(ModelProvider.OpenRouter), model.View.Choice);

        // Place on worker-2: verifies exact order (vault save -> team/accounts -> servers/worker-2/agents -> real ModelKeyGrant.GiveAsync).
        Assert.IsTrue(await model.PlaceAsync("worker-2"));
        CollectionAssert.AreEqual(
            new[] { "vault-save:OPENROUTER_IRIS_2_API_KEY:https://openrouter.ai", "post:ui/team/accounts", "post:ui/servers/worker-2/agents", "grant:iris-openrouter:iris" },
            events);

        StringAssert.Contains(hub.Posts[0].Body, "\"account\":\"iris-openrouter\"");
        StringAssert.Contains(hub.Posts[0].Body, "\"provider\":\"openrouter\"");
        StringAssert.Contains(hub.Posts[0].Body, "\"kind\":\"key\"");
        StringAssert.Contains(hub.Posts[0].Body, $"\"secret\":\"{KeyRef1}\"");
        StringAssert.Contains(hub.Posts[0].Body, "\"model\":\"openrouter/qwen/qwen3-coder\"");
        StringAssert.Contains(hub.Posts[1].Body, $"\"base_sha256\":\"{Sha2}\"");
        StringAssert.Contains(hub.Posts[1].Body, "\"agent\":\"iris\",\"account\":\"iris-openrouter\",\"role\":\"worker\"");

        // Real ModelKeyGrant.GiveAsync signed a model_grant with openrouter's table site, then posted POST /ui/secrets/grant read.
        CollectionAssert.AreEqual(new[] { "ui/vault/grant", "ui/secrets/grant" }, vaultCalls.Posts.Select(p => p.Route).ToArray());
        using (var grantDoc = JsonDocument.Parse(vaultCalls.Posts[0].Body))
        using (var stmtDoc = JsonDocument.Parse(grantDoc.RootElement.GetProperty("statement").GetString()!))
        {
            Assert.AreEqual("model_grant", stmtDoc.RootElement.GetProperty("kind").GetString());
            Assert.AreEqual("https://openrouter.ai", stmtDoc.RootElement.GetProperty("site").GetString());
            Assert.AreEqual(KeyRef1, stmtDoc.RootElement.GetProperty("login").GetString());
        }

        // Retry on a failed account install re-adds on the account and re-grants via ModelKeyGrant.
        hub.TeamJson = DefaultTeamJson(
            extraLines: "{\"agent\":\"iris\",\"role\":\"worker\",\"reports_to\":\"juno\",\"account\":\"iris-openrouter\"}",
            accounts: $"{{\"iris-openrouter\":{{\"provider\":\"openrouter\",\"title\":\"OpenRouter\",\"kind\":\"key\",\"secret\":\"{KeyRef1}\",\"model\":\"openrouter/qwen/qwen3-coder\"}}}}",
            sha: Sha3);
        var failedJob = new ServerJob(41, "install", "failed", 1763700000, 1763700090, Agent: "iris", Runtime: "opencode",
                                      SignIn: JsonDocument.Parse("\"none\"").RootElement.Clone());
        var grantsBeforeRetry = vaultCalls.Posts.Count;
        Assert.IsTrue(await model.RetryAsync("worker-2", failedJob));
        Assert.AreEqual(grantsBeforeRetry + 2, vaultCalls.Posts.Count, "retry re-grants via ModelKeyGrant");

        // Unreachable seller list (HTTP 503 -> SellerModels.ReadAsync returns null) allows forward cleanly.
        using var downHttp = SellerHttp(HttpStatusCode.ServiceUnavailable, "unavailable", out _);
        using var fallbackModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SellerHttp = downHttp,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef2)),
        });
        await fallbackModel.ReadAsync();
        fallbackModel.SetName("sage");
        fallbackModel.OpenOtherModels();
        fallbackModel.OpenKey(ModelProvider.OpenCodeGo);
        var key2 = "sk-opencode-example".ToCharArray();
        Assert.IsTrue(await fallbackModel.SaveKeyAsync(key2));
        Assert.IsTrue(key2.All(c => c == '\0'));
        fallbackModel.SetModelName("glm-4.7");
        Assert.IsTrue(await fallbackModel.SubmitModelAsync(), "unreachable seller list lets model proceed");
        Assert.AreEqual(new AddAgentChoice.Account(ModelProvider.OpenCodeGo), fallbackModel.View.Choice);

        // SaveKey throwing an unexpected exception still wipes apiKey and does not wedge Busy.
        using var throwingModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => throw new InvalidOperationException("vault sealed error"),
        });
        await throwingModel.ReadAsync();
        throwingModel.SetName("nora");
        throwingModel.OpenOtherModels();
        throwingModel.OpenKey(ModelProvider.Gemini);
        var doomedKey = "AIza-example-doomed-secret".ToCharArray();
        await Assert.ThrowsExactlyAsync<InvalidOperationException>(() => throwingModel.SaveKeyAsync(doomedKey));
        Assert.IsTrue(doomedKey.All(c => c == '\0'), "secret wiped even when SaveKey throws");
        Assert.IsFalse(throwingModel.View.Busy, "Busy rolled back after SaveKey throw");

        // Grok non-seller key provider skips Model page and goes straight to Servers step, using runtime "grok".
        using var grokModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef2)),
        });
        await grokModel.ReadAsync();
        grokModel.SetName("milo");
        grokModel.OpenOtherModels();
        grokModel.OpenKey(ModelProvider.Grok);
        var grokKey = "xai-example-key-value".ToCharArray();
        Assert.IsTrue(await grokModel.SaveKeyAsync(grokKey));
        Assert.IsTrue(grokKey.All(c => c == '\0'));
        Assert.AreEqual(AddAgentMode.Servers, grokModel.View.Mode);
        Assert.AreEqual("grok", grokModel.View.Choice!.RuntimeName);

        // Hub refusal with model-account code "pooled" maps via ModelAccountRefusal.Words back to the OtherModels page.
        hub.OnPostAsync = (route, _, _) => route == HubWireRoutes.SaveAccount
            ? Task.FromResult<HubException?>(HubException.Refusal(409, null, "raw hub pooled text", "pooled"))
            : Task.FromResult<HubException?>(null);
        Assert.IsFalse(await grokModel.PlaceAsync("worker-2"));
        Assert.AreEqual(AddAgentMode.OtherModels, grokModel.View.Mode, "account refusal returns to last OtherModels page");
        Assert.AreEqual(ModelAccountRefusal.Sentence("pooled"), grokModel.View.OtherLine);
        Assert.IsNull(grokModel.View.Choice);
        hub.OnPostAsync = null;

        // BackOtherModels during an in-flight SubmitModelAsync discards the stale seller response cleanly.
        var sellerWait = new TaskCompletionSource<HttpResponseMessage>(TaskCreationOptions.RunContinuationsAsynchronously);
        var sellerEntered = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        using var slowHttp = new HttpClient(new FakeSellerHandler((_, _) =>
        {
            sellerEntered.TrySetResult();
            return sellerWait.Task;
        }));
        using var staleModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SellerHttp = slowHttp,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef2)),
        });
        await staleModel.ReadAsync();
        staleModel.SetName("remy");
        staleModel.OpenOtherModels();
        staleModel.OpenSellers();
        staleModel.OpenKey(ModelProvider.OpenRouter);
        Assert.IsTrue(await staleModel.SaveKeyAsync("sk-or-v1-stale-check".ToCharArray()));
        staleModel.SetModelName("qwen/qwen3-coder");
        var checkTask = staleModel.SubmitModelAsync();
        await sellerEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));
        staleModel.BackOtherModels();
        sellerWait.SetResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StringContent("{\"data\":[{\"id\":\"qwen/qwen3-coder\"}]}", Encoding.UTF8, "application/json"),
        });
        Assert.IsFalse(await checkTask.WaitAsync(TimeSpan.FromSeconds(10)), "stale seller reply ignored after Back");
        Assert.IsNull(staleModel.View.Choice);
        Assert.IsFalse(staleModel.View.CheckingModel);
    }

    // ---------------------------------------------------------------- 4. Own model server (address, loopback keyless, own/<model>, IsOpenServer)

    /// <summary>**Own model server: <see cref="ModelServerAddress.Check"/> (<c>plain_http</c>, invalid, normalized),
    /// loopback keyless vs non-loopback key requirement, <c>own/&lt;model&gt;</c> formatting, and
    /// <see cref="ModelProviderCatalog.IsOpenServer"/> refusal surfaced on the form/server line.** The bugs this
    /// catches: letting plain HTTP to a public host pass, letting a non-loopback model server skip the key page,
    /// forgetting the <c>own/</c> prefix on a model name, or trapping an <c>open</c> server refusal on the address page.</summary>
    [TestMethod]
    public async Task Own_model_server_enforces_address_loopback_keyless_own_model_prefix_and_open_server_refusal()
    {
        var hub = new FakeAddHub();
        var grantCalls = 0;
        using var model = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef1)),
            GrantKey = (_, _, _, _) => { grantCalls++; return Task.FromResult(true); },
        });
        await model.ReadAsync();
        model.SetName("luna");
        model.OpenOtherModels();

        // Stale seller model name must not leak into ModelProvider.Own when switching to OpenAddress().
        model.OpenSellers();
        model.OpenKey(ModelProvider.OpenRouter);
        Assert.IsTrue(await model.SaveKeyAsync("sk-or-v1-stale-model-leak".ToCharArray()));
        model.SetModelName("qwen/qwen3-coder");
        Assert.AreEqual("qwen/qwen3-coder", model.View.ModelName);
        model.BackOtherModels();
        model.BackOtherModels();
        model.BackOtherModels();
        model.OpenAddress();
        Assert.AreEqual("", model.View.ModelName, "OpenAddress must clear stale seller model name");

        // Plain HTTP on non-loopback, non-Tailscale host refused with plain_http sentence.
        model.SetAddress("http://models.example.com:8080");
        Assert.IsFalse(model.SubmitAddress());
        Assert.AreEqual(ModelAccountRefusal.Sentence("plain_http"), model.View.OtherLine);

        // Invalid address refused with address sentence.
        model.SetAddress("ftp://models.example.com");
        Assert.IsFalse(model.SubmitAddress());
        Assert.AreEqual(ModelAccountRefusal.Sentence("address"), model.View.OtherLine);

        // Non-loopback HTTPS normalizes and REQUIRES a key page.
        model.SetAddress("https://models.example.com:8443/");
        Assert.IsTrue(model.SubmitAddress());
        Assert.AreEqual("https://models.example.com:8443/v1", model.View.CheckedAddress);
        Assert.AreEqual(OtherModelsPage.Key(ModelProvider.Own), model.View.OtherPage);
        Assert.IsNull(model.View.Choice);

        // Back to Address -> loopback address allows keyless, sets Alone=true, formats own/<model>, and skips GrantKey.
        model.BackOtherModels();
        model.SetAddress("http://127.0.0.1:11434/");
        model.SetModelName("qwen3-coder-30b");
        Assert.IsTrue(model.SubmitAddress());
        Assert.AreEqual("http://127.0.0.1:11434/v1", model.View.CheckedAddress);
        Assert.AreEqual(AddAgentMode.Servers, model.View.Mode);
        Assert.IsTrue(model.View.Alone);
        Assert.IsFalse(model.View.HasSavedKey);

        Assert.IsTrue(await model.PlaceAsync("worker-2"));
        Assert.AreEqual(0, grantCalls, "keyless loopback model server sends no key grant");
        StringAssert.Contains(hub.Posts[0].Body, "\"provider\":\"own\"");
        StringAssert.Contains(hub.Posts[0].Body, "\"kind\":\"server\"");
        StringAssert.Contains(hub.Posts[0].Body, "\"address\":\"http://127.0.0.1:11434/v1\"");
        StringAssert.Contains(hub.Posts[0].Body, "\"model\":\"own/qwen3-coder-30b\"");
        Assert.IsFalse(hub.Posts[0].Body.Contains("\"secret\"", StringComparison.Ordinal), "no secret field for keyless server");

        // Pre-bound form on a server that ALREADY has an agent requires a key even for loopback, and surfaces
        // IsOpenServer (code="open") directly on the Naming form line!
        using var bound = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef2)),
            GrantKey = (_, _, _, _) => { grantCalls++; return Task.FromResult(true); },
        });
        await bound.ReadAsync();
        bound.Prepare("worker-1");
        bound.SetName("theo");
        bound.OpenOtherModels();
        bound.OpenAddress();
        bound.SetAddress("http://localhost:11434");
        Assert.IsTrue(bound.SubmitAddress());
        Assert.AreEqual(OtherModelsPage.Key(ModelProvider.Own), bound.View.OtherPage,
                        "loopback on a shared pre-bound server still requires a key");

        var serverKey = "own-server-bearer-token".ToCharArray();
        Assert.IsTrue(await bound.SaveKeyAsync(serverKey));
        Assert.IsTrue(serverKey.All(c => c == '\0'));
        Assert.AreEqual(new AddAgentChoice.Account(ModelProvider.Own), bound.View.Choice);

        const string openMsg = "worker-1 has an agent on a model server with no key, so it takes no other agent. Choose another server.";
        hub.OnPostAsync = (route, _, _) => route == "ui/servers/worker-1/agents"
            ? Task.FromResult<HubException?>(HubException.Refusal(409, null, openMsg, "open"))
            : Task.FromResult<HubException?>(null);

        var boundModes = new List<AddAgentMode>();
        bound.Changed += (_, v) => boundModes.Add(v.Mode);
        Assert.IsFalse(await bound.StartAsync());
        Assert.IsFalse(boundModes.Contains(AddAgentMode.Servers), "StartAsync must not emit a phantom Servers frame");
        Assert.AreEqual(AddAgentMode.Naming, bound.View.Mode, "Given form returns to Naming with open-server refusal on form line");
        Assert.AreEqual(openMsg, bound.View.Error);
        Assert.IsNull(bound.View.OtherPage);
        Assert.IsNull(bound.View.Choice);

        // Cancellation during StartAsync on a server-bound (given == true) form clears Choice so it is never stranded in Servers.
        using var cancelBound = new CancellationTokenSource();
        hub.OnPostAsync = (route, _, _) =>
        {
            if (route == HubWireRoutes.SaveAccount) cancelBound.Cancel();
            return Task.FromResult<HubException?>(null);
        };
        bound.OpenOtherModels();
        bound.OpenAddress();
        bound.SetAddress("https://models.example.com/v1");
        Assert.IsTrue(bound.SubmitAddress());
        Assert.IsTrue(await bound.SaveKeyAsync("own-server-cancel-key".ToCharArray()));
        await Assert.ThrowsAsync<OperationCanceledException>(() => bound.StartAsync(cancelBound.Token));
        Assert.IsNull(bound.View.Choice, "given form clears choice on cancel instead of stranding in Servers");
        Assert.AreEqual(AddAgentMode.OtherModels, bound.View.Mode, "returns to OtherModels page rather than stranding in Servers");
        Assert.IsFalse(bound.View.Busy);
        Assert.AreEqual(AddAgentPress.None, bound.View.Press);
        bound.LeaveOtherModels();
        Assert.AreEqual(AddAgentMode.Naming, bound.View.Mode);

        // When hub accepts keyed own-server agent, GrantKey runs.
        hub.OnPostAsync = null;
        bound.OpenOtherModels();
        bound.OpenAddress();
        bound.SetAddress("https://models.example.com/v1");
        Assert.IsTrue(bound.SubmitAddress());
        var serverKey2 = "own-server-bearer-token-2".ToCharArray();
        Assert.IsTrue(await bound.SaveKeyAsync(serverKey2));
        Assert.IsTrue(serverKey2.All(c => c == '\0'));
        Assert.IsTrue(await bound.StartAsync());
        Assert.AreEqual(1, grantCalls, "keyed own model server grants its key");
    }

    // ---------------------------------------------------------------- 5. AgentSetupModel Start.Prepare & SignIn(replace: true)

    /// <summary>**<see cref="AgentSetupModel"/> wires <see cref="AgentSetupFlow.Start.Prepare"/> to
    /// <c>POST /ui/servers/&lt;server&gt;/prepare</c> and supports <c>SignIn(replace: true)</c>.** The bugs this
    /// catches: pressing the other provider silently doing nothing (Wave C placeholder), failing to surface prepare
    /// refusals or clear <c>SwitchingTo</c>, calling prepare redundantly when <c>runtime_switch.ready</c> is already
    /// true, or omitting <c>replace: true</c> on account switch.</summary>
    [TestMethod]
    public async Task AgentSetupModel_wires_Start_Prepare_and_SignIn_replace_true()
    {
        var hub = new FakeAddHub
        {
            ServersJson = "{\"db\":\"db-1\",\"time\":1763700100,\"servers\":[" +
                          "{\"name\":\"worker-3\",\"hub\":false,\"joined\":true,\"agents\":[\"iris\"],\"available\":false,\"why\":[]}]}",
            MachinesJson = "{\"db\":\"db-1\",\"machines\":[{\"agent\":\"iris\",\"machine\":\"worker-3\",\"role\":\"worker\"," +
                           "\"update\":{\"state\":\"current\"},\"security\":{},\"os\":{},\"reported_at\":1763700090,\"stale\":false," +
                           "\"runtime\":{\"name\":\"claude\",\"signed_in\":false}}]}",
        };
        var fleet = new MobileSnapshot(
            1, "db-1", 1763700100,
            [new MobileAgent("iris", "worker", "claude", 0, [], Active: false)],
            [], [], [], [], [],
            UiFeatures: ["servers", "machines", "machine_signin", "agent_setup", "server_prepare"]);

        var setup = new AgentSetupModel(hub, "iris", placing: false);
        var reading = await setup.ReadAsync(fleet);

        // Choosing codex on a claude agent triggers Start.Prepare -> POST /ui/servers/worker-3/prepare.
        await setup.ChooseAsync(reading, "codex");
        Assert.AreEqual(1, hub.Posts.Count);
        Assert.AreEqual("ui/servers/worker-3/prepare", hub.Posts[0].Route);
        Assert.AreEqual("{\"agent\":\"iris\",\"runtime\":\"codex\"}", hub.Posts[0].Body);
        Assert.AreEqual("codex", setup.SwitchingTo);
        Assert.IsTrue(setup.AskedSignIn);
        Assert.IsNull(setup.Refusal);
        Assert.AreEqual(AgentPage.Switching("codex"), setup.Page(reading));

        // Refusal clears SwitchingTo and AskedSignIn and surfaces refusal words.
        hub.OnPostAsync = (route, _, _) => route == "ui/servers/worker-3/prepare"
            ? Task.FromResult<HubException?>(HubException.Refusal(409, null, "worker-3 is busy with another job.", "busy"))
            : Task.FromResult<HubException?>(null);
        await setup.ChooseAsync(reading, "codex");
        Assert.AreEqual("worker-3 is busy with another job.", setup.Refusal);
        Assert.IsNull(setup.SwitchingTo);
        Assert.IsFalse(setup.AskedSignIn);

        // Missing server sets CannotReadServer and clears SwitchingTo.
        hub.OnPostAsync = null;
        var noServerReading = reading with { Servers = new ServerList("db-1", 1763700100, []) };
        await setup.ChooseAsync(noServerReading, "codex");
        Assert.AreEqual(AgentSetupModel.CannotReadServer("Iris"), setup.Refusal);
        Assert.IsNull(setup.SwitchingTo);
        Assert.IsFalse(setup.AskedSignIn);

        // Already ready in team.runtime_switch (pre-populated) skips POST /prepare while still setting SwitchingTo and AskedSignIn.
        var readyTeam = new TeamReading(
            "db-1", Rev1, Sha1,
            [new TeamLine("juno", "manager"), new TeamLine("iris", "worker", "juno", RuntimeSwitch: new RuntimeSwitch("codex", true, []))],
            new Dictionary<string, long>());
        var readyReading = reading with { Team = readyTeam };
        var postsBeforeReady = hub.Posts.Count;
        await setup.ChooseAsync(readyReading, "codex");
        Assert.AreEqual(postsBeforeReady, hub.Posts.Count, "no redundant /prepare when target runtime is already ready");
        Assert.AreEqual("codex", setup.SwitchingTo);
        Assert.IsTrue(setup.AskedSignIn);

        // Already ready discovered via GET /ui/team when reading.Team is null ALSO skips POST /prepare.
        setup.NewVisit();
        hub.TeamJson = DefaultTeamJson(
            extraLines: "{\"agent\":\"iris\",\"role\":\"worker\",\"reports_to\":\"juno\",\"runtime_switch\":{\"to\":\"codex\",\"ready\":true,\"missing\":[]}}");
        var postsBeforeTeamLookup = hub.Posts.Count;
        await setup.ChooseAsync(reading, "codex");
        Assert.AreEqual(postsBeforeTeamLookup, hub.Posts.Count, "discovers ready runtime_switch from GET /ui/team when reading.Team is null");
        Assert.AreEqual("codex", setup.SwitchingTo);
        Assert.IsTrue(setup.AskedSignIn);

        // ReadAsync clears SwitchingTo once the agent runs the target runtime with settings_pending == false.
        hub.MachinesJson = "{\"db\":\"db-1\",\"machines\":[{\"agent\":\"iris\",\"machine\":\"worker-3\",\"role\":\"worker\"," +
                           "\"update\":{\"state\":\"current\"},\"security\":{},\"os\":{},\"reported_at\":1763700095,\"stale\":false," +
                           "\"settings_pending\":false,\"runtime\":{\"name\":\"codex\",\"signed_in\":true}}]}";
        var switchedFleet = new MobileSnapshot(
            1, "db-1", 1763700100,
            [new MobileAgent("iris", "worker", "codex", 0, [], Active: false)],
            [], [], [], [], [],
            UiFeatures: ["servers", "machines", "machine_signin", "agent_setup", "server_prepare"]);
        await setup.ReadAsync(switchedFleet);
        Assert.IsNull(setup.SwitchingTo, "ReadAsync clears SwitchingTo once target runtime is loaded and settled");

        // SignIn(replace: true) via ReplaceSignInAsync resets Opened/SentFrom so OpensByItself works on a repeat sign-in on the same visit.
        setup.OpenedSignIn();
        Assert.IsTrue(setup.Opened);
        Assert.IsTrue(await setup.ReplaceSignInAsync("claude"));
        Assert.AreEqual("ui/machines/iris/signin", hub.Posts[^1].Route);
        Assert.AreEqual("{\"runtime\":\"claude\",\"replace\":true}", hub.Posts[^1].Body);
        Assert.IsTrue(setup.AskedSignIn);
        Assert.IsFalse(setup.Opened, "ReplaceSignInAsync resets Opened for the new sign-in");
        Assert.IsNull(setup.SentFrom);
        Assert.IsTrue(setup.OpensByItself(new SignInPage("Sign in to Claude Code", false, new Uri("https://claude.ai/oauth/authorize"), [], true, null, null)));
        Assert.IsNull(setup.Refusal);
        Assert.IsNull(setup.SwitchingTo);

        // SignIn(replace: false) sends replace: false.
        Assert.IsTrue(await setup.SignInAsync("codex", replace: false));
        Assert.AreEqual("{\"runtime\":\"codex\",\"replace\":false}", hub.Posts[^1].Body);

        // Refusal on ReplaceSignInAsync returns false, clears AskedSignIn, and records Refusal.
        hub.OnPostAsync = (_, _, _) => Task.FromResult<HubException?>(HubException.Refusal(409, null, "Sign-in already running.", "busy"));
        Assert.IsFalse(await setup.ReplaceSignInAsync("claude"));
        Assert.AreEqual("Sign-in already running.", setup.Refusal);
        Assert.IsFalse(setup.AskedSignIn);
    }

    // ---------------------------------------------------------------- 6. AgentSetupFlow.Blocker via ModelAccountWords.Check

    /// <summary>**<see cref="AgentSetupFlow.Blocker"/> resolves account check codes through
    /// <see cref="ModelAccountWords.Check"/>** (matching <c>AgentSetupFlow.swift:277</c>). The bugs this catches:
    /// displaying empty or raw hub text instead of the owner's approved sentences for <c>not_offered</c>,
    /// <c>open_server</c>, <c>no_key</c>, etc., or breaking fallback for unknown codes.</summary>
    [TestMethod]
    public void AgentSetupFlow_Blocker_maps_account_check_codes_via_ModelAccountWords_Check()
    {
        static MachineVerification VerifyAccount(string? code, string detail, string? namesJson = null)
        {
            var codeEl = code is null ? (JsonElement?)null : JsonDocument.Parse($"\"{code}\"").RootElement.Clone();
            var namesEl = namesJson is null ? (JsonElement?)null : JsonDocument.Parse(namesJson).RootElement.Clone();
            return new MachineVerification(5, 1763700098, Rev1, [new VerificationItem("account", "iris-openrouter", "fail", detail, Required: true, Code: codeEl, Names: namesEl)], Holds: true);
        }

        Assert.AreEqual(
            "OpenRouter has no model named bad/model. Delete Iris, then add it again with another model.",
            AgentSetupFlow.Blocker(VerifyAccount("not_offered", "raw hub text", "{\"provider\":\"OpenRouter\",\"model\":\"bad/model\",\"agent\":\"Iris\"}")));
        Assert.AreEqual(
            "This server answers with no key, and more than one agent can reach it.",
            AgentSetupFlow.Blocker(VerifyAccount("open_server", "")));
        Assert.AreEqual(
            "The vault gave no key for this account.",
            AgentSetupFlow.Blocker(VerifyAccount("no_key", "raw text")));
        Assert.AreEqual(
            "The provider refused the key.",
            AgentSetupFlow.Blocker(VerifyAccount("key_refused", "")));
        Assert.AreEqual(
            "This server does not answer.",
            AgentSetupFlow.Blocker(VerifyAccount("no_answer", "")));
        Assert.AreEqual(
            "No model here passed a tool call.",
            AgentSetupFlow.Blocker(VerifyAccount("no_tool_call", "")));
        Assert.AreEqual(
            "Its context is smaller than 64,000 tokens.",
            AgentSetupFlow.Blocker(VerifyAccount("small_context", "")));

        // Unknown code or missing required names falls back to trimmed hub detail (or null when empty).
        Assert.AreEqual("Custom hub explanation.", AgentSetupFlow.Blocker(VerifyAccount("future_code", "  Custom hub explanation.  ")));
        Assert.AreEqual("Fallback detail.", AgentSetupFlow.Blocker(VerifyAccount("not_offered", "Fallback detail.", "{\"provider\":\"OpenRouter\"}")));
        Assert.IsNull(AgentSetupFlow.Blocker(VerifyAccount("future_code", "   ")));
    }

    // ---------------------------------------------------------------- 7. Throwing Changed subscriber & Dispose() hygiene

    /// <summary>**A throwing <see cref="AddAgentModel.Changed"/> subscriber never wedges <c>Busy</c> and still wipes
    /// every API key buffer; <see cref="AddAgentModel.Dispose"/> during an in-flight add or key save cancels cleanly
    /// with zero post-disposal <c>Changed</c> events, zero post-disposal mutations, and zero leaked secrets.** The bugs
    /// this catches: <c>Busy</c> stuck at <c>true</c> forever when UI notification throws, plaintext key left in memory
    /// on handler throw or disposal, or late background tasks firing <c>Changed</c> after <c>Dispose()</c>.</summary>
    [TestMethod]
    public async Task Throwing_Changed_never_wedges_Busy_and_Dispose_during_in_flight_work_suppresses_events_and_wipes_secrets()
    {
        var hub = new FakeAddHub();
        using var model = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef1)),
        });
        await model.ReadAsync();
        model.SetName("kai");
        model.OpenOtherModels();
        model.OpenKey(ModelProvider.Gemini);

        // Throwing Changed subscriber during SaveKeyAsync must roll back Busy AND wipe the key buffer.
        var shouldThrow = true;
        model.Changed += (_, _) =>
        {
            if (shouldThrow) throw new InvalidOperationException("subscriber blew up");
        };
        var key1 = "AIza-secret-must-be-wiped".ToCharArray();
        await Assert.ThrowsExactlyAsync<InvalidOperationException>(() => model.SaveKeyAsync(key1));
        Assert.IsFalse(model.View.Busy, "Busy must not be wedged after Changed threw");
        Assert.IsTrue(key1.All(c => c == '\0'), "API key must be wiped even when Changed threw");

        // Subsequent operations still work cleanly once subscriber stops throwing.
        shouldThrow = false;
        var key2 = "AIza-second-attempt-secret".ToCharArray();
        Assert.IsTrue(await model.SaveKeyAsync(key2));
        Assert.IsTrue(key2.All(c => c == '\0'));
        Assert.IsFalse(model.View.Busy);

        // Throwing Changed subscriber during StartAsync/PlaceAsync also rolls back Press and Busy.
        model.SelectServer("worker-2");
        shouldThrow = true;
        await Assert.ThrowsExactlyAsync<InvalidOperationException>(() => model.StartAsync());
        Assert.IsFalse(model.View.Busy, "Busy rolled back after StartAsync Changed threw");
        Assert.AreEqual(AddAgentPress.None, model.View.Press, "Press rolled back after StartAsync Changed threw");

        // Dispose() during in-flight add: cancels cleanly with 0 post-disposal Changed events and 0 mutations.
        var addStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var addHub = new FakeAddHub
        {
            OnPostAsync = async (route, _, cancel) =>
            {
                if (route == "ui/servers/worker-2/agents")
                {
                    addStarted.TrySetResult();
                    await Task.Delay(TimeSpan.FromSeconds(30), cancel).ConfigureAwait(false);
                }
                return null;
            },
        };
        var disposedModel = new AddAgentModel(new AddAgentSettings { Calls = addHub, HandsOffToSetup = true });
        await disposedModel.ReadAsync();
        disposedModel.SetName("ezra");
        disposedModel.ChoosePlan("claude");

        var disposedFlag = 0;
        var postDisposeEvents = 0;
        disposedModel.Changed += (_, _) =>
        {
            if (Volatile.Read(ref disposedFlag) != 0) Interlocked.Increment(ref postDisposeEvents);
        };

        var inFlightAdd = disposedModel.PlaceAsync("worker-2");
        await addStarted.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Volatile.Write(ref disposedFlag, 1);
        disposedModel.Dispose();
        Assert.AreEqual(AddAgentPress.None, disposedModel.View.Press, "Dispose() resets Press to None");
        Assert.IsFalse(disposedModel.View.HandingOff, "Dispose() clears HandingOff");
        var addResult = await inFlightAdd.WaitAsync(TimeSpan.FromSeconds(10));
        Assert.IsFalse(addResult, "disposed add cancels cleanly without throwing");
        Assert.IsTrue(disposedModel.IsDisposed);
        Assert.AreEqual(0, Volatile.Read(ref postDisposeEvents), "zero Changed events after Dispose()");

        // Post-disposal mutators are strict no-ops.
        var nameBefore = disposedModel.View.Name;
        disposedModel.SetName("other");
        disposedModel.ChoosePlan("codex");
        disposedModel.OpenOtherModels();
        Assert.AreEqual(nameBefore, disposedModel.View.Name, "zero mutations after Dispose()");
        Assert.AreEqual(0, Volatile.Read(ref postDisposeEvents));

        // Dispose() during in-flight SaveKeyAsync cancels cleanly, fires 0 post-disposal events, and wipes key immediately.
        var saveStarted = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var keyModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = async (_, cancel) =>
            {
                saveStarted.TrySetResult();
                await Task.Delay(TimeSpan.FromSeconds(30), cancel).ConfigureAwait(false);
                return AddAgentKeySaveResult.Saved(KeyRef1);
            },
        });
        await keyModel.ReadAsync();
        keyModel.SetName("felix");
        keyModel.OpenOtherModels();
        keyModel.OpenKey(ModelProvider.Gemini);

        var keyDisposedFlag = 0;
        var keyPostDisposeEvents = 0;
        keyModel.Changed += (_, _) =>
        {
            if (Volatile.Read(ref keyDisposedFlag) != 0) Interlocked.Increment(ref keyPostDisposeEvents);
        };

        var inFlightSecret = "AIza-in-flight-secret-key".ToCharArray();
        var inFlightSave = keyModel.SaveKeyAsync(inFlightSecret);
        await saveStarted.Task.WaitAsync(TimeSpan.FromSeconds(10));
        Volatile.Write(ref keyDisposedFlag, 1);
        keyModel.Dispose();
        Assert.IsTrue(inFlightSecret.All(c => c == '\0'), "Dispose() wipes in-flight secret buffer immediately");
        Assert.IsFalse(await inFlightSave.WaitAsync(TimeSpan.FromSeconds(10)));
        Assert.AreEqual(0, Volatile.Read(ref keyPostDisposeEvents), "zero Changed events after Dispose() during SaveKeyAsync");

        // Calling SaveKeyAsync on an already-disposed model still wipes the caller's secret array.
        var lateSecret = "AIza-late-secret-key".ToCharArray();
        Assert.IsFalse(await keyModel.SaveKeyAsync(lateSecret));
        Assert.IsTrue(lateSecret.All(c => c == '\0'), "secret wiped even when called after Dispose()");
    }

    // ---------------------------------------------------------------- 8. Security & adversarial resilience (MUST FIX 1-4, SHOULD FIX 1, 4, 6)

    /// <summary>**<see cref="AddAgentModel.RetryAsync(string, ServerJob, CancellationToken)"/> never signs an
    /// unrestricted plain grant for a hub-named <see cref="ModelProvider.Own"/> secret** (matching
    /// <c>GrantSigning.swift</c> <c>KeySource.namedByTheHub</c>): only an Own secret reference saved by this very form
    /// for that same agent may be re-granted. The bug this catches: a compromised hub substituting any vault reference
    /// into <c>GET /ui/team</c> for an Own account and tricking Retry into signing an unrestricted plain grant.</summary>
    [TestMethod]
    public async Task RetryAsync_never_signs_plain_grant_for_hub_named_own_model_server_secret()
    {
        var hub = new FakeAddHub();
        var vaultCalls = new FakeVaultCalls("theo", "worker-2");
        using var ownerKey = SoftwareOwnerKey.Create();
        var signing = new VaultSigning(vaultCalls, fleet => fleet == FleetId ? ownerKey : null, new MemoryGrantClock());
        var grantKey = AddAgentSettings.GrantKeyWith(vaultCalls, signing);

        hub.TeamJson = DefaultTeamJson(
            extraLines: "{\"agent\":\"theo\",\"role\":\"worker\",\"reports_to\":\"juno\",\"account\":\"theo-model-server\"}",
            accounts: $"{{\"theo-model-server\":{{\"provider\":\"own\",\"title\":\"Model server\",\"kind\":\"server\",\"address\":\"https://models.example.com/v1\",\"secret\":\"{KeyRef1}\"}}}}",
            sha: Sha3);
        var failedTheoJob = new ServerJob(51, "install", "failed", 1763700000, 1763700090, Agent: "theo", Runtime: "opencode",
                                          SignIn: JsonDocument.Parse("\"none\"").RootElement.Clone());

        // Case A: Fresh model never saved KeyRef1 -> RetryAsync re-adds the agent but NEVER signs a plain grant.
        using (var fresh = new AddAgentModel(new AddAgentSettings { Calls = hub, GrantKey = grantKey }))
        {
            Assert.IsTrue(await fresh.RetryAsync("worker-2", failedTheoJob));
            Assert.AreEqual(0, vaultCalls.Posts.Count, "must never sign a plain grant for a hub-named Own secret");
        }

        // Case B: Model saved KeyRef2 for "theo", then hub substitutes KeyRef1 -> still NEVER signs a plain grant.
        using var form = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef2)),
            GrantKey = grantKey,
        });
        await form.ReadAsync();
        form.SetName("theo");
        form.OpenOtherModels();
        form.OpenAddress();
        form.SetAddress("https://models.example.com/v1");
        Assert.IsTrue(form.SubmitAddress());
        Assert.IsTrue(await form.SaveKeyAsync("own-form-secret".ToCharArray()));

        Assert.IsTrue(await form.RetryAsync("worker-2", failedTheoJob));
        Assert.AreEqual(0, vaultCalls.Posts.Count, "must never sign a plain grant when hub names a different secret ref");

        // Case C: Hub names KeyRef2 on a DIFFERENT agent ("bob") -> still NEVER signs a plain grant across agents.
        hub.TeamJson = DefaultTeamJson(
            extraLines: "{\"agent\":\"theo\",\"role\":\"worker\",\"reports_to\":\"juno\",\"account\":\"theo-model-server\"}",
            accounts: $"{{\"theo-model-server\":{{\"provider\":\"own\",\"title\":\"Model server\",\"kind\":\"server\",\"address\":\"https://models.example.com/v1\",\"secret\":\"{KeyRef2}\"}}}}",
            sha: Sha3).Replace("\"agent\":\"bob\",\"role\":\"worker\",\"reports_to\":\"juno\"",
                               "\"agent\":\"bob\",\"role\":\"worker\",\"reports_to\":\"juno\",\"account\":\"theo-model-server\"");
        var failedBobJob = new ServerJob(52, "install", "failed", 1763700000, 1763700090, Agent: "bob", Runtime: "opencode",
                                         SignIn: JsonDocument.Parse("\"none\"").RootElement.Clone());
        Assert.IsTrue(await form.RetryAsync("worker-2", failedBobJob));
        Assert.AreEqual(0, vaultCalls.Posts.Count, "must never sign a plain grant for a different agent");

        // Case D: Same form retrying "theo" with the exact KeyRef2 it created DOES re-grant cleanly.
        Assert.IsTrue(await form.RetryAsync("worker-2", failedTheoJob));
        CollectionAssert.AreEqual(new[] { "ui/vault/grant", "ui/secrets/grant" }, vaultCalls.Posts.Select(p => p.Route).ToArray());
    }

    /// <summary>**Disposed <see cref="CancellationToken"/>, throwing <c>NoteSpelling</c> / <c>Changed</c> during
    /// <see cref="AddAgentModel.SubmitModelAsync"/> cleanup, atomic <see cref="AddAgentModel.PlaceAsync"/>, and
    /// <see cref="AddAgentModel.SaveKeyAsync"/> <c>IsGenerationChanged</c> never wedge or leak.** The bugs this
    /// catches: permanent <c>Busy</c>/<c>CheckingModel</c> wedge or <c>inFlightOps</c> leak when passed a disposed
    /// token or throwing subscriber in <c>finally</c>, <c>NoteSpelling</c> throw hiding a successful hub add or
    /// skipping <c>GrantKey</c>, <c>PlaceAsync</c> mutating <c>Server</c> with no choice, or <c>SaveKeyAsync</c>
    /// showing a generic refusal instead of <c>GenerationChanged</c>.</summary>
    [TestMethod]
    public async Task Disposed_tokens_throwing_callbacks_atomic_PlaceAsync_and_SaveKey_generation_changed_stay_healthy()
    {
        var hub = new FakeAddHub();
        var deadCts = new CancellationTokenSource();
        var deadToken = deadCts.Token;
        deadCts.Dispose();

        // 1. Atomic PlaceAsync: calling PlaceAsync with no Choice must not mutate Server or fire Changed.
        var changeCount = 0;
        using var atomicModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, ct) =>
            {
                ct.ThrowIfCancellationRequested();
                return Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef1));
            },
            ReadSellerModels = (_, ct) =>
            {
                ct.ThrowIfCancellationRequested();
                return Task.FromResult<IReadOnlySet<string>?>(new HashSet<string>(StringComparer.Ordinal) { "qwen/qwen3-coder" });
            },
        });
        await atomicModel.ReadAsync();
        atomicModel.Changed += (_, _) => changeCount++;
        Assert.IsFalse(await atomicModel.PlaceAsync("worker-2"));
        Assert.IsNull(atomicModel.View.Server, "PlaceAsync with no choice must not mutate Server");
        Assert.AreEqual(0, changeCount, "PlaceAsync with no choice must not emit Changed");

        // 2. Pre-canceled and disposed-CTS CancellationTokens across SaveKeyAsync, SubmitModelAsync, PlaceAsync, RetryAsync:
        //    never wedge Busy/CheckingModel/Press, never leak inFlightOps, and still wipe key buffers.
        var canceledToken = new CancellationToken(canceled: true);
        atomicModel.SetName("vera");
        atomicModel.OpenOtherModels();
        atomicModel.OpenSellers();
        atomicModel.OpenKey(ModelProvider.OpenRouter);

        var deadSecret = "sk-or-v1-dead-token-secret".ToCharArray();
        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => atomicModel.SaveKeyAsync(deadSecret, canceledToken));
        Assert.IsTrue(deadSecret.All(c => c == '\0'), "secret wiped even on pre-canceled CancellationToken");
        Assert.IsFalse(atomicModel.View.Busy);
        var disposedTokenSecret = "sk-or-v1-live-secret".ToCharArray();
        Assert.IsTrue(await atomicModel.SaveKeyAsync(disposedTokenSecret, deadToken), "disposed-CTS token completes cleanly without wedging");
        Assert.IsTrue(disposedTokenSecret.All(c => c == '\0'), "secret wiped after disposed-CTS token SaveKeyAsync");

        atomicModel.SetModelName("qwen/qwen3-coder");
        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => atomicModel.SubmitModelAsync(canceledToken));
        Assert.IsFalse(atomicModel.View.CheckingModel, "CheckingModel not wedged by pre-canceled token");
        Assert.IsTrue(await atomicModel.SubmitModelAsync(deadToken), "SubmitModelAsync still works with disposed-CTS token");

        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => atomicModel.PlaceAsync("worker-2", canceledToken));
        Assert.IsFalse(atomicModel.View.Busy);
        Assert.AreEqual(AddAgentPress.None, atomicModel.View.Press);

        var retryJob = new ServerJob(61, "install", "failed", 1763700000, 1763700090, Agent: "vera", Runtime: "claude");
        await Assert.ThrowsExactlyAsync<OperationCanceledException>(() => atomicModel.RetryAsync("worker-2", retryJob, canceledToken));
        Assert.IsFalse(atomicModel.View.Busy);
        Assert.IsTrue(await atomicModel.PlaceAsync("worker-2", deadToken), "PlaceAsync still succeeds after pre-canceled/disposed tokens");

        // 3. Throwing Changed subscriber during SubmitModelAsync finally cleanup still exits inFlightOps cleanly and Dispose() works.
        var throwOnChanged = false;
        var submitModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef1)),
            ReadSellerModels = (_, _) =>
            {
                throwOnChanged = true;
                throw new InvalidOperationException("seller boom");
            },
        });
        await submitModel.ReadAsync();
        submitModel.SetName("lena");
        submitModel.OpenOtherModels();
        submitModel.OpenSellers();
        submitModel.OpenKey(ModelProvider.OpenRouter);
        Assert.IsTrue(await submitModel.SaveKeyAsync("sk-or-v1-submit-cleanup".ToCharArray()));
        submitModel.SetModelName("qwen/qwen3-coder");
        submitModel.Changed += (_, _) =>
        {
            if (throwOnChanged) throw new InvalidOperationException("cleanup subscriber boom");
        };
        await Assert.ThrowsExactlyAsync<InvalidOperationException>(() => submitModel.SubmitModelAsync());
        Assert.IsFalse(submitModel.View.CheckingModel, "CheckingModel cleared before throwing Publish in finally");
        submitModel.Dispose();
        Assert.IsTrue(submitModel.IsDisposed);

        // 4. NoteSpelling throwing never hides a created receipt, never sets Error, and never skips GrantKey or Refresh.
        var grantRan = false;
        var refreshRan = 0;
        using var spellingModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => Task.FromResult(AddAgentKeySaveResult.Saved(KeyRef2)),
            GrantKey = (_, _, _, _) => { grantRan = true; return Task.FromResult(true); },
            NoteSpelling = (_, _) => throw new InvalidOperationException("spelling store offline"),
            Refresh = () => { refreshRan++; return Task.CompletedTask; },
        });
        await spellingModel.ReadAsync();
        spellingModel.SetName("DevOps");
        spellingModel.ChoosePlan("claude");
        Assert.IsTrue(await spellingModel.PlaceAsync("worker-2"), "plan add succeeds despite NoteSpelling throw");
        Assert.IsNotNull(spellingModel.View.Receipt);
        Assert.IsNull(spellingModel.View.Error);
        Assert.AreEqual(1, refreshRan);

        spellingModel.Prepare(null, listed: []);
        spellingModel.SetName("OpenBot");
        spellingModel.OpenOtherModels();
        spellingModel.OpenKey(ModelProvider.Grok);
        Assert.IsTrue(await spellingModel.SaveKeyAsync("xai-spelling-test".ToCharArray()));
        Assert.IsTrue(await spellingModel.PlaceAsync("worker-2"), "account add succeeds despite NoteSpelling throw");
        Assert.IsTrue(grantRan, "GrantKey still runs even when NoteSpelling throws");
        Assert.AreEqual(2, refreshRan);
        Assert.IsNull(spellingModel.View.Error);

        // 5. SaveKeyAsync catching HubException.IsGenerationChanged sets GenerationChanged and wipes the key buffer.
        using var genModel = new AddAgentModel(new AddAgentSettings
        {
            Calls = hub,
            SaveKey = (_, _) => throw HubException.Refusal(409, null, "hub generation changed", "hub_changed"),
        });
        await genModel.ReadAsync();
        genModel.SetName("maya");
        genModel.OpenOtherModels();
        genModel.OpenKey(ModelProvider.Gemini);
        var genKey = "AIza-gen-changed-secret".ToCharArray();
        Assert.IsFalse(await genModel.SaveKeyAsync(genKey));
        Assert.IsTrue(genKey.All(c => c == '\0'), "secret wiped on IsGenerationChanged");
        Assert.IsTrue(genModel.View.GenerationChanged);
        Assert.IsNull(genModel.View.OtherLine);
    }
}
