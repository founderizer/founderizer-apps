using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;

namespace Founderizer.Owner.Agents;

/// <summary>The source-generated JSON context for profiles, agent memory, working notes, behaviour triggers, and
/// default models (zero reflection, AOT/trim safe).</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(ProfileList))]
[JsonSerializable(typeof(AgentProfile))]
[JsonSerializable(typeof(ProfileSection))]
[JsonSerializable(typeof(ProfileInput))]
[JsonSerializable(typeof(ProfileSaveAsk))]
[JsonSerializable(typeof(ProfileReceipt))]
[JsonSerializable(typeof(AgentMemory))]
[JsonSerializable(typeof(MemoryLesson))]
[JsonSerializable(typeof(AgentNotes))]
[JsonSerializable(typeof(NoteVersion))]
[JsonSerializable(typeof(TriggerList))]
[JsonSerializable(typeof(TriggerLimits))]
[JsonSerializable(typeof(FleetTrigger))]
[JsonSerializable(typeof(TriggerArmed))]
[JsonSerializable(typeof(TriggerSchedule))]
[JsonSerializable(typeof(TriggerTask))]
[JsonSerializable(typeof(TriggerSend))]
[JsonSerializable(typeof(TriggerCheck))]
[JsonSerializable(typeof(TriggerCheckCondition))]
[JsonSerializable(typeof(TriggerCheckApproval))]
[JsonSerializable(typeof(TriggerRun))]
[JsonSerializable(typeof(DefaultModelsPage))]
[JsonSerializable(typeof(ModelDefaultSetting))]
[JsonSerializable(typeof(DefaultModelOption))]
[JsonSerializable(typeof(RuntimeDefaultModelFact))]
[JsonSerializable(typeof(DefaultModelsSaveAsk))]
[JsonSerializable(typeof(SettingsReceipt))]
internal sealed partial class ProfilesJson : JsonSerializerContext;

/// <summary>What <see cref="ProfilesClient"/> needs of the store: owner GET and POST calls bound to the hub and
/// database generation. Production code passes <see cref="ProfilesClient.On(OwnerStore)"/>; tests pass a stand-in.</summary>
public interface IProfilesCalls
{
    string? Database { get; }

    Task<OwnerAnswer<T>> GetAsync<T>(string route, string database, JsonTypeInfo<T> type, int limit, CancellationToken ct)
        where T : class;

    Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
        string route,
        TBody body,
        JsonTypeInfo<TBody> bodyType,
        JsonTypeInfo<TAnswer> answerType,
        Guid? requestId,
        CancellationToken ct)
        where TAnswer : class;
}

/// <summary>The owner's reads and writes for agent Behaviour (profiles, memory, working notes, wake-up rules) and
/// Settings &gt; Default models, through the store's owner calls.</summary>
public sealed partial class ProfilesClient
{
    /// <summary>Response byte caps matching FleetCore's <c>HubClient.swift</c>.</summary>
    public const int ProfilesLimit = 2_097_152;
    public const int NotesLimit = 1_048_576;
    public const int MemoryLimit = 4_194_304;
    public const int TriggersLimit = 2_097_152;
    public const int SettingsLimit = 1_048_576;

    private readonly IProfilesCalls calls;

    private ProfilesClient(IProfilesCalls calls) => this.calls = calls;

    /// <summary>Creates a client backed by <paramref name="store"/> as the owner's computer.</summary>
    public static ProfilesClient On(OwnerStore store) => new(new StoreCalls(store));

    /// <summary>Creates a client backed by a custom <see cref="IProfilesCalls"/> implementation.</summary>
    public static ProfilesClient On(IProfilesCalls calls) => new(calls);

    /// <summary><c>GET /ui/profiles?db=...</c> (owner feature `profiles`).</summary>
    public Task<OwnerAnswer<ProfileList>> ProfilesAsync(CancellationToken ct = default) =>
        ProfilesAsync(CurrentDatabase(), ct);

    /// <summary><c>GET /ui/profiles?db=...</c> (owner feature `profiles`), validated against <paramref name="db"/>.</summary>
    public async Task<OwnerAnswer<ProfileList>> ProfilesAsync(string db, CancellationToken ct = default)
    {
        RequireDatabase(db);
        var answer = await calls.GetAsync(HubWireRoutes.PageProfiles, db, ProfilesJson.Default.ProfileList, ProfilesLimit, ct)
            .ConfigureAwait(false);
        answer.Value?.Validate(db);
        return answer;
    }

    /// <summary><c>POST /ui/profiles/&lt;agent&gt;</c> (owner feature `profiles`): saves every section against
    /// <paramref name="baseSha256"/> after validating <paramref name="agent"/>, <paramref name="baseSha256"/> and
    /// <paramref name="input"/>.</summary>
    public async Task<OwnerAnswer<ProfileReceipt>> SaveProfileAsync(
        string agent,
        string baseSha256,
        ProfileInput input,
        Guid? requestId = null,
        CancellationToken ct = default)
    {
        if (!IsAgentName(agent))
            throw new ArgumentException("the agent name is of no valid shape", nameof(agent));
        if (!IsSha256(baseSha256))
            throw new ArgumentException("base_sha256 must be a 64-character lowercase hex digest", nameof(baseSha256));
        if (input is null || !input.IsValid)
            throw new ArgumentException("the profile input breaks a hub rule", nameof(input));

        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/profiles/{agent}";
        var answer = await calls.PostAsync(
                route,
                new ProfileSaveAsk(baseSha256, input.Sections),
                ProfilesJson.Default.ProfileSaveAsk,
                ProfilesJson.Default.ProfileReceipt,
                id,
                ct)
            .ConfigureAwait(false);
        if (answer.Value is { } receipt && !receipt.Matches(agent, id))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the profile save of this request");
        return answer;
    }

    /// <summary>Saves or deletes one edited section via <c>POST /ui/profiles/&lt;agent&gt;</c>, rebasing on a newer
    /// profile version (via <see cref="ProfileSectionEdit.Rebase"/>) when the hub answers HTTP 409 because another
    /// section changed meanwhile (up to 3 attempts, matching the Mac's <c>TeamPage.swift</c>).</summary>
    public async Task<ProfileSaveOutcome> SaveSectionEditWithRebaseAsync(
        ProfileSectionEdit edit,
        bool deleting = false,
        IReadOnlySet<string>? catalog = null,
        CancellationToken ct = default)
    {
        ArgumentNullException.ThrowIfNull(edit);
        if (!IsAgentName(edit.Agent))
            throw new ArgumentException("the agent name is of no valid shape", nameof(edit));
        if (!IsSha256(edit.BaseSha256))
            throw new ArgumentException("base_sha256 must be a 64-character lowercase hex digest", nameof(edit));

        var lastWords = "Not saved.";
        for (var attempt = 0; attempt < 3; attempt++)
        {
            if (edit.Problem(deleting, catalog) is { } problem)
                return ProfileSaveOutcome.Refused(problem);

            var sent = edit.Clone();
            var input = edit.Input(deleting);
            try
            {
                var answer = await SaveProfileAsync(edit.Agent, edit.BaseSha256, input, ct: ct).ConfigureAwait(false);
                if (answer.IsGenerationChanged)
                    return ProfileSaveOutcome.GenerationChanged();
                var receipt = answer.Value!;
                if (!deleting)
                    edit.Update(sent, receipt.Sha256);
                return ProfileSaveOutcome.Saved(receipt);
            }
            catch (HubException ex) when (ex.IsGenerationChanged)
            {
                return ProfileSaveOutcome.GenerationChanged();
            }
            catch (HubException ex) when (ex.Kind == HubErrorKind.Refusal && ex.Status == 409)
            {
                lastWords = ex.HubWords ?? ex.Message;
                if (calls.Database is not { Length: > 0 } db)
                    return ProfileSaveOutcome.GenerationChanged();

                OwnerAnswer<ProfileList> reloaded;
                try
                {
                    reloaded = await ProfilesAsync(db, ct).ConfigureAwait(false);
                }
                catch (HubException reloadEx)
                {
                    if (reloadEx.IsGenerationChanged)
                        return ProfileSaveOutcome.GenerationChanged();
                    if (reloadEx.Kind is HubErrorKind.NoAnswer or HubErrorKind.InvalidResponse)
                        return ProfileSaveOutcome.Waiting(reloadEx.Message);
                    return ProfileSaveOutcome.ChangedMeanwhile(lastWords);
                }

                if (reloaded.IsGenerationChanged)
                    return ProfileSaveOutcome.GenerationChanged();

                var latest = reloaded.Value?.Of(edit.Agent);
                if (latest is null || latest.Sha256 == edit.BaseSha256)
                    return ProfileSaveOutcome.ChangedMeanwhile(lastWords);

                switch (edit.Rebase(latest))
                {
                    case ProfileRebase.Gone:
                        return deleting
                            ? ProfileSaveOutcome.Saved()
                            : ProfileSaveOutcome.Gone("Another change removed this rule, so this text was not saved.");
                    case ProfileRebase.SectionChanged:
                        if (!deleting && !edit.IsChanged)
                            return ProfileSaveOutcome.Saved();
                        return ProfileSaveOutcome.ChangedElsewhere(latest, lastWords);
                    case ProfileRebase.Unchanged:
                        break;
                }
            }
            catch (HubException ex)
            {
                return ProfileSaveOutcome.FromException(ex);
            }
        }
        return ProfileSaveOutcome.ChangedMeanwhile(lastWords);
    }

    /// <summary><c>GET /ui/memory/&lt;agent&gt;?db=...</c> (owner feature `agent_memory`).</summary>
    public Task<OwnerAnswer<AgentMemory>> MemoryAsync(string agent, CancellationToken ct = default) =>
        MemoryAsync(CurrentDatabase(), agent, ct);

    /// <summary><c>GET /ui/memory/&lt;agent&gt;?db=...</c> (owner feature `agent_memory`), validated against
    /// <paramref name="db"/> and <paramref name="agent"/>.</summary>
    public async Task<OwnerAnswer<AgentMemory>> MemoryAsync(string db, string agent, CancellationToken ct = default)
    {
        RequireDatabase(db);
        if (!IsAgentName(agent))
            throw new ArgumentException("the agent name is of no valid shape", nameof(agent));
        var answer = await calls.GetAsync($"ui/memory/{agent}", db, ProfilesJson.Default.AgentMemory, MemoryLimit, ct)
            .ConfigureAwait(false);
        answer.Value?.Validate(db, agent);
        return answer;
    }

    /// <summary><c>GET /ui/notes/&lt;agent&gt;?db=...</c> (owner feature `agent_notes`).</summary>
    public Task<OwnerAnswer<AgentNotes>> NotesAsync(string agent, CancellationToken ct = default) =>
        NotesAsync(CurrentDatabase(), agent, ct);

    /// <summary><c>GET /ui/notes/&lt;agent&gt;?db=...</c> (owner feature `agent_notes`), validated against
    /// <paramref name="db"/> and <paramref name="agent"/>.</summary>
    public async Task<OwnerAnswer<AgentNotes>> NotesAsync(string db, string agent, CancellationToken ct = default)
    {
        RequireDatabase(db);
        if (!IsAgentName(agent))
            throw new ArgumentException("the agent name is of no valid shape", nameof(agent));
        var answer = await calls.GetAsync($"ui/notes/{agent}", db, ProfilesJson.Default.AgentNotes, NotesLimit, ct)
            .ConfigureAwait(false);
        answer.Value?.Validate(db, agent);
        return answer;
    }

    /// <summary><c>GET /ui/triggers?db=...</c> (owner feature `triggers`).</summary>
    public Task<OwnerAnswer<TriggerList>> TriggersAsync(CancellationToken ct = default) =>
        TriggersAsync(CurrentDatabase(), ct);

    /// <summary><c>GET /ui/triggers?db=...</c> (owner feature `triggers`), validated against <paramref name="db"/>.</summary>
    public async Task<OwnerAnswer<TriggerList>> TriggersAsync(string db, CancellationToken ct = default)
    {
        RequireDatabase(db);
        var answer = await calls.GetAsync(HubWireRoutes.PageTriggers, db, ProfilesJson.Default.TriggerList, TriggersLimit, ct)
            .ConfigureAwait(false);
        answer.Value?.Validate(db);
        return answer;
    }

    /// <summary><c>GET /ui/settings?db=...</c> (owner feature `settings`, owner feature `default_models`).</summary>
    public Task<OwnerAnswer<DefaultModelsPage>> SettingsAsync(CancellationToken ct = default) =>
        SettingsAsync(CurrentDatabase(), ct);

    /// <summary><c>GET /ui/settings?db=...</c> (owner feature `settings`, owner feature `default_models`), validated
    /// against <paramref name="db"/>.</summary>
    public async Task<OwnerAnswer<DefaultModelsPage>> SettingsAsync(string db, CancellationToken ct = default)
    {
        RequireDatabase(db);
        var answer = await calls.GetAsync(HubWireRoutes.PageSettings, db, ProfilesJson.Default.DefaultModelsPage, SettingsLimit, ct)
            .ConfigureAwait(false);
        answer.Value?.Validate(db);
        return answer;
    }

    /// <summary><c>POST /ui/settings</c> (owner feature `default_models`): updates <c>runtime_facts.&lt;runtime&gt;.default_model</c>
    /// for one provider. An empty <paramref name="value"/> sends <c>null</c> to clear the provider's default.</summary>
    public Task<OwnerAnswer<SettingsReceipt>> SaveDefaultModelAsync(
        string runtime,
        ModelDefaultSetting value,
        Guid? requestId = null,
        CancellationToken ct = default) =>
        SaveDefaultModelsAsync(new Dictionary<string, ModelDefaultSetting>(StringComparer.Ordinal) { [runtime] = value }, requestId, ct);

    /// <summary><c>POST /ui/settings</c> (owner feature `default_models`): updates <c>runtime_facts.&lt;runtime&gt;.default_model</c>
    /// for each runtime in <paramref name="defaults"/>. Per <c>hub.py</c> <c>ui_settings_save</c>, <c>POST /ui/settings</c>
    /// takes only <c>runtime_facts</c> (beside envelope <c>db</c> and <c>request_id</c>) and no <c>base_sha256</c>.</summary>
    public async Task<OwnerAnswer<SettingsReceipt>> SaveDefaultModelsAsync(
        IReadOnlyDictionary<string, ModelDefaultSetting> defaults,
        Guid? requestId = null,
        CancellationToken ct = default)
    {
        if (defaults is null || defaults.Count == 0)
            throw new ArgumentException("defaults must name at least one runtime", nameof(defaults));

        var facts = new Dictionary<string, RuntimeDefaultModelFact>(defaults.Count, StringComparer.Ordinal);
        foreach (var (runtime, setting) in defaults)
        {
            if (!IsRuntimeName(runtime))
                throw new ArgumentException($"invalid runtime name '{runtime}'", nameof(defaults));
            if (setting is null || !setting.IsValid)
                throw new ArgumentException($"invalid default model setting for '{runtime}'", nameof(defaults));
            facts[runtime] = new RuntimeDefaultModelFact(setting.IsEmpty ? null : setting);
        }

        var id = requestId ?? Guid.NewGuid();
        var answer = await calls.PostAsync(
                HubWireRoutes.SaveSettings,
                new DefaultModelsSaveAsk(facts),
                ProfilesJson.Default.DefaultModelsSaveAsk,
                ProfilesJson.Default.SettingsReceipt,
                id,
                ct)
            .ConfigureAwait(false);
        if (answer.Value is { } receipt &&
            !(receipt.Ok &&
              string.Equals(receipt.RequestId, id.ToString("D"), StringComparison.OrdinalIgnoreCase) &&
              receipt.Client.Length > 0 &&
              receipt.Changed.All(c => c is not null)))
        {
            throw HubException.InvalidResponse("POST /ui/settings", "the answer is not the settings receipt of this request");
        }
        return answer;
    }

    private string CurrentDatabase() =>
        calls.Database ?? throw new InvalidOperationException("no generation of the hub is read yet");

    private static void RequireDatabase(string db)
    {
        if (string.IsNullOrEmpty(db))
            throw new ArgumentException("database must not be empty", nameof(db));
    }

    private static bool IsAgentName(string name) =>
        !string.IsNullOrEmpty(name) && AgentNameShape().IsMatch(name);

    private static bool IsRuntimeName(string name) =>
        !string.IsNullOrEmpty(name) && RuntimeNameShape().IsMatch(name);

    private static bool IsSha256(string hash) =>
        !string.IsNullOrEmpty(hash) && ShaShape().IsMatch(hash);

    [GeneratedRegex(@"\A[a-z][a-z0-9_-]{0,63}\z", RegexOptions.CultureInvariant)]
    private static partial Regex AgentNameShape();

    [GeneratedRegex(@"\A[a-z][a-z0-9_-]{0,31}\z", RegexOptions.CultureInvariant)]
    private static partial Regex RuntimeNameShape();

    [GeneratedRegex(@"\A[a-f0-9]{64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ShaShape();

    private sealed class StoreCalls(OwnerStore store) : IProfilesCalls
    {
        public string? Database => store.State.Fleet?.Db;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, string database, JsonTypeInfo<T> type, int limit, CancellationToken ct)
            where T : class
        {
            var call = store.Call() ?? throw new InvalidOperationException("this PC is not the owner's computer of a hub that it read");
            return call.Database == database
                ? store.OwnerGetAsync(call, route, type, null, limit, ct)
                : Task.FromResult(OwnerAnswer<T>.GenerationChanged);
        }

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route,
            TBody body,
            JsonTypeInfo<TBody> bodyType,
            JsonTypeInfo<TAnswer> answerType,
            Guid? requestId,
            CancellationToken ct)
            where TAnswer : class =>
            store.OwnerPostAsync(route, body, bodyType, answerType, requestId, ct);
    }
}
