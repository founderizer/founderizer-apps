using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;

namespace Founderizer.Owner.Agents;

/// <summary>Source-generated JSON metadata context for the Agents owner family (reporting lines, agent settings,
/// identity, vault access, login creation, move targets, move, rename, remove and runtime switch/prepare).</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(JsonDocument))]
[JsonSerializable(typeof(TeamReading))]
[JsonSerializable(typeof(TeamLinesAsk))]
[JsonSerializable(typeof(TeamLinesReceipt))]
[JsonSerializable(typeof(AgentSettingsAsk))]
[JsonSerializable(typeof(AgentIdentityAsk))]
[JsonSerializable(typeof(AgentActiveAsk))]
[JsonSerializable(typeof(AgentVaultAsk))]
[JsonSerializable(typeof(AgentVaultCreateAsk))]
[JsonSerializable(typeof(AgentRuntimeAsk))]
[JsonSerializable(typeof(TeamSettingsReceipt))]
[JsonSerializable(typeof(MoveTargets))]
[JsonSerializable(typeof(AgentMoveAsk))]
[JsonSerializable(typeof(AgentMoveReceipt))]
[JsonSerializable(typeof(HubShareReceipt))]
[JsonSerializable(typeof(AgentRenameAsk))]
[JsonSerializable(typeof(AgentRenameReceipt))]
[JsonSerializable(typeof(AgentRemovalAsk))]
[JsonSerializable(typeof(AgentRemovalReceipt))]
[JsonSerializable(typeof(ServerPrepareAsk))]
[JsonSerializable(typeof(ServerPrepareReceipt))]
[JsonSerializable(typeof(RuntimeModels))]
[JsonSerializable(typeof(TeamAccount))]
[JsonSerializable(typeof(TeamLine))]
[JsonSerializable(typeof(TeamLinesInput))]
[JsonSerializable(typeof(AgentSettingsInput))]
[JsonSerializable(typeof(AgentIdentityInput))]
[JsonSerializable(typeof(ScreenSettingsInput))]
[JsonSerializable(typeof(RuntimeSwitch))]
[JsonSerializable(typeof(AgentBoxes))]
[JsonSerializable(typeof(VaultGrant))]
[JsonSerializable(typeof(ReportedModel))]
[JsonSerializable(typeof(MoveTarget))]
internal sealed partial class AgentsJson : JsonSerializerContext;

internal sealed record TeamLinesAsk(string BaseSha256, IReadOnlyList<ReportingLinePosition> Lines);

internal sealed record AgentSettingsAsk(
    string BaseSha256,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Model,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Effort,
    IReadOnlyList<string> Can,
    ScreenSettingsInput? Screen = null);

internal sealed record AgentIdentityAsk(
    string BaseSha256,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Title,
    IReadOnlyList<string> Expertise,
    [property: JsonIgnore(Condition = JsonIgnoreCondition.Never)] string? Account);

internal sealed record AgentActiveAsk(string BaseSha256, bool Active);

internal sealed record AgentVaultAsk(string BaseSha256, string Vault);

internal sealed record AgentVaultCreateAsk(string BaseSha256, bool VaultCreate);

internal sealed record AgentRuntimeAsk(string BaseSha256, string Runtime);

internal sealed record AgentRenameAsk(string BaseSha256, string Name, string? Spelling = null);

internal sealed record AgentRemovalAsk(string BaseSha256);

internal sealed record ServerPrepareAsk(string Agent, string Runtime);

/// <summary>The store's owner calls needed by <see cref="AgentsClient"/>: backed by <see cref="OwnerStore"/> in the
/// app (<see cref="AgentsClient.On"/>) and by a stand-in in tests.</summary>
public interface IAgentsCalls
{
    string? Database { get; }

    Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type, IReadOnlyList<(string Name, string Value)>? query,
                                     int limit, CancellationToken cancel) where T : class;

    Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body, JsonTypeInfo<TBody> bodyType,
                                                         JsonTypeInfo<TAnswer> answerType, Guid? requestId,
                                                         CancellationToken cancel) where TAnswer : class;
}

/// <summary>**The owner's team settings, vault controls, lifecycle and runtime-switch calls** (Wave C L7a):
/// reporting lines, per-agent settings and single-field 409 rebase, identity, activation, vault access, login creation,
/// runtime switch, server runtime prepare, move targets, move, rename and removal.</summary>
public sealed class AgentsClient(IAgentsCalls calls)
{
    /// <summary>The Mac's read cap for <c>GET /ui/team/agents/&lt;agent&gt;/move</c> (256 KiB).</summary>
    public const int MoveTargetsLimit = 262_144;

    /// <summary>Creates an <see cref="AgentsClient"/> backed by <paramref name="store"/> as the owner's computer.</summary>
    public static AgentsClient On(OwnerStore store) => new(new StoreCalls(store));

    /// <summary><c>GET /ui/team</c>: reads and validates the team snapshot against the store's current generation.</summary>
    public async Task<OwnerAnswer<TeamReading>> TeamAsync(CancellationToken cancel = default)
    {
        var database = RequireDatabase();
        var answer = await calls.GetAsync(HubWireRoutes.PageTeam, AgentsJson.Default.TeamReading, null,
                                          OwnerReads.TeamLimit, cancel).ConfigureAwait(false);
        if (answer.Value is { } team && team.Problem(database) is { } why)
            throw HubException.InvalidResponse("GET /ui/team", why);
        return answer;
    }

    /// <summary><c>POST /ui/team/lines</c> (owner feature <c>reporting_lines</c>): whole-form reporting-lines save
    /// against <paramref name="baseSha256"/>. Never auto-rebases on 409 so another writer's changes are never
    /// silently overwritten.</summary>
    public async Task<OwnerAnswer<TeamLinesReceipt>> SaveLinesAsync(TeamLinesInput input, string baseSha256,
                                                                    Guid? requestId = null, CancellationToken cancel = default)
    {
        if (!input.IsValid || !AgentPatterns.IsSha(baseSha256))
            throw new ArgumentException("the reporting lines or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var answer = await calls.PostAsync(HubWireRoutes.SetReportingLines, new TeamLinesAsk(baseSha256, input.Lines),
                                           AgentsJson.Default.TeamLinesAsk, AgentsJson.Default.TeamLinesReceipt, id, cancel)
                                .ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.Matches(input)))
            throw HubException.InvalidResponse("POST /ui/team/lines", "the answer is not the lines save of this request");
        return answer;
    }

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;</c> (owner feature <c>agent_setup</c>): whole-form settings save
    /// (model, effort, capabilities, optional screen) against <paramref name="baseSha256"/>. Never auto-rebases on 409.</summary>
    public async Task<OwnerAnswer<TeamSettingsReceipt>> SaveSettingsAsync(string agent, AgentSettingsInput input,
                                                                          string baseSha256, Guid? requestId = null,
                                                                          CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsAgent(agent) || !input.IsValid || !AgentPatterns.IsSha(baseSha256))
            throw new ArgumentException("the agent, settings or base SHA-256 is of no valid shape");
        var normalized = input.Normalized;
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}";
        var body = new AgentSettingsAsk(baseSha256, normalized.Model, normalized.Effort, normalized.Can, normalized.Screen);
        var answer = await calls.PostAsync(route, body, AgentsJson.Default.AgentSettingsAsk,
                                           AgentsJson.Default.TeamSettingsReceipt, id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.MatchesSettings(agent, normalized)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the settings save of this request");
        return answer;
    }

    /// <summary>Saves one <see cref="AgentSettingEdit"/> against the newest <c>team.json</c> (the Mac's
    /// <c>AgentSetupView.send(_:)</c> 409 rebase rule): on a 409 caused by another change, re-reads <c>/ui/team</c>
    /// (up to 3 attempts), succeeds if the target value is already saved, stops with
    /// <see cref="SettingSaveOutcomeKind.ChangedElsewhere"/> if the same field changed, and stops with
    /// <see cref="SettingSaveOutcomeKind.Refused"/> if the 409 came from the same <c>sha256</c> or a domain refusal.</summary>
    public async Task<SettingSaveOutcome> SaveEditAsync(string agent, AgentSettingEdit edit,
                                                        IReadOnlyList<string> fallbackCan, bool allowsLeads = true,
                                                        AgentBook? book = null, CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsAgent(agent))
            throw new ArgumentException("the agent is of no valid shape", nameof(agent));

        (string Sha256, TeamLine Line)? sent = null;
        var words = "Not saved.";
        for (var attempt = 0; attempt < 3; attempt++)
        {
            OwnerAnswer<TeamReading> teamAnswer;
            try
            {
                teamAnswer = await TeamAsync(cancel).ConfigureAwait(false);
            }
            catch (HubException e) when (e.IsGenerationChanged)
            {
                return new SettingSaveOutcome(SettingSaveOutcomeKind.GenerationChanged);
            }
            catch (HubException e)
            {
                return new SettingSaveOutcome(SettingSaveOutcomeKind.Refused, e.HubWords ?? e.Message);
            }
            if (teamAnswer.IsGenerationChanged)
                return new SettingSaveOutcome(SettingSaveOutcomeKind.GenerationChanged);
            var team = teamAnswer.Value!;
            if (team.LineOf(agent) is not { } line)
                return new SettingSaveOutcome(SettingSaveOutcomeKind.Refused,
                                              $"{(book ?? AgentBook.Empty).Label(agent)} is not in the team now.");

            // The same team.json after a 409: the refusal was for another reason, not a stale base.
            if (sent is { } previous && team.Sha256 == previous.Sha256)
                return new SettingSaveOutcome(SettingSaveOutcomeKind.Refused, words);
            if (edit.IsSaved(line, fallbackCan))
                return new SettingSaveOutcome(SettingSaveOutcomeKind.Saved);
            if (sent is { } prior && AgentSettingEdit.Changed(edit.Target, prior.Line, line))
                return new SettingSaveOutcome(SettingSaveOutcomeKind.ChangedElsewhere);

            AgentSettingRequest request;
            try
            {
                request = edit.BuildRequest(agent, team, fallbackCan, allowsLeads, book);
            }
            catch (SettingProblemException e)
            {
                return new SettingSaveOutcome(SettingSaveOutcomeKind.Refused, e.Words);
            }

            sent = (team.Sha256, line);
            try
            {
                switch (request)
                {
                    case AgentSettingRequest.Lines linesReq:
                        var linesAns = await SaveLinesAsync(linesReq.Input, linesReq.BaseSha256, null, cancel).ConfigureAwait(false);
                        if (linesAns.IsGenerationChanged)
                            return new SettingSaveOutcome(SettingSaveOutcomeKind.GenerationChanged);
                        return new SettingSaveOutcome(SettingSaveOutcomeKind.Saved, LinesReceipt: linesAns.Value);
                    case AgentSettingRequest.Settings settingsReq:
                        var settingsAns = await SaveSettingsAsync(settingsReq.Agent, settingsReq.Input, settingsReq.BaseSha256, null, cancel)
                            .ConfigureAwait(false);
                        if (settingsAns.IsGenerationChanged)
                            return new SettingSaveOutcome(SettingSaveOutcomeKind.GenerationChanged);
                        return new SettingSaveOutcome(SettingSaveOutcomeKind.Saved, SettingsReceipt: settingsAns.Value);
                }
            }
            catch (HubException e) when (e.IsGenerationChanged)
            {
                return new SettingSaveOutcome(SettingSaveOutcomeKind.GenerationChanged);
            }
            catch (HubException e) when (e is { Kind: HubErrorKind.Refusal, Status: 409 })
            {
                words = e.HubWords ?? e.Message;
            }
            catch (HubException e)
            {
                return new SettingSaveOutcome(SettingSaveOutcomeKind.Refused, e.HubWords ?? e.Message);
            }
        }
        return new SettingSaveOutcome(SettingSaveOutcomeKind.Refused, words);
    }

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;</c>: logical identity save (title, expertise, account label)
    /// against <paramref name="baseSha256"/>. Never auto-rebases on 409.</summary>
    public async Task<OwnerAnswer<TeamSettingsReceipt>> SaveIdentityAsync(string agent, AgentIdentityInput input,
                                                                          string baseSha256,
                                                                          IReadOnlySet<string>? knownAccounts = null,
                                                                          Guid? requestId = null,
                                                                          CancellationToken cancel = default)
    {
        var normalized = input.Normalized;
        var validTitle = normalized.Title is null || (normalized.Title.Length <= 60 && !normalized.Title.Contains('\n'));
        var validExpertise = normalized.Expertise.Count <= 8 && normalized.Expertise.All(AgentPatterns.IsTag);
        var validAccount = normalized.Account is null ||
                           (AgentPatterns.IsEntryId(normalized.Account) &&
                            (knownAccounts is null || knownAccounts.Contains(normalized.Account)));
        if (!AgentPatterns.IsAgent(agent) || !AgentPatterns.IsSha(baseSha256) || !validTitle || !validExpertise || !validAccount)
            throw new ArgumentException("the agent, identity or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}";
        var body = new AgentIdentityAsk(baseSha256, normalized.Title, normalized.Expertise, normalized.Account);
        var answer = await calls.PostAsync(route, body, AgentsJson.Default.AgentIdentityAsk,
                                           AgentsJson.Default.TeamSettingsReceipt, id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.MatchesIdentity(agent, normalized)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the identity save of this request");
        return answer;
    }

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;</c> with <c>active</c> alone (owner feature <c>agent_setup</c>).</summary>
    public async Task<OwnerAnswer<TeamSettingsReceipt>> SetActiveAsync(string agent, bool active, string baseSha256,
                                                                       Guid? requestId = null,
                                                                       CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsAgent(agent) || !AgentPatterns.IsSha(baseSha256))
            throw new ArgumentException("the agent or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}";
        var answer = await calls.PostAsync(route, new AgentActiveAsk(baseSha256, active),
                                           AgentsJson.Default.AgentActiveAsk, AgentsJson.Default.TeamSettingsReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.MatchesActivation(agent, active)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the activation of this request");
        return answer;
    }

    /// <summary>Activates or deactivates <paramref name="agent"/>, safely re-reading <c>/ui/team</c> and rebasing once
    /// on a 409 <c>team_changed</c> conflict.</summary>
    public Task<OwnerAnswer<TeamSettingsReceipt>> SetActiveWithRebaseAsync(string agent, bool active, string baseSha256,
                                                                           CancellationToken cancel = default) =>
        RebaseSingleFieldAsync(baseSha256, (sha, ct) => SetActiveAsync(agent, active, sha, null, ct), cancel);

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;</c> with <c>vault</c> alone (owner feature <c>vault_access</c>).</summary>
    public async Task<OwnerAnswer<TeamSettingsReceipt>> SetVaultAccessAsync(string agent, VaultAccess vault,
                                                                            string baseSha256, Guid? requestId = null,
                                                                            CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsAgent(agent) || !AgentPatterns.IsSha(baseSha256) || !Enum.IsDefined(vault))
            throw new ArgumentException("the agent, vault access or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}";
        var answer = await calls.PostAsync(route, new AgentVaultAsk(baseSha256, vault.Word()),
                                           AgentsJson.Default.AgentVaultAsk, AgentsJson.Default.TeamSettingsReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.MatchesVault(agent, vault)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the vault access change of this request");
        return answer;
    }

    /// <summary>Sets <paramref name="agent"/>'s vault access, safely re-reading <c>/ui/team</c> and rebasing once on a
    /// 409 <c>team_changed</c> conflict.</summary>
    public Task<OwnerAnswer<TeamSettingsReceipt>> SetVaultAccessWithRebaseAsync(string agent, VaultAccess vault,
                                                                                string baseSha256,
                                                                                CancellationToken cancel = default) =>
        RebaseSingleFieldAsync(baseSha256, (sha, ct) => SetVaultAccessAsync(agent, vault, sha, null, ct), cancel);

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;</c> with <c>vault_create</c> alone (owner feature
    /// <c>login_create</c>).</summary>
    public async Task<OwnerAnswer<TeamSettingsReceipt>> SetLoginCreateAsync(string agent, bool allow, string baseSha256,
                                                                            Guid? requestId = null,
                                                                            CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsAgent(agent) || !AgentPatterns.IsSha(baseSha256))
            throw new ArgumentException("the agent or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}";
        var answer = await calls.PostAsync(route, new AgentVaultCreateAsk(baseSha256, allow),
                                           AgentsJson.Default.AgentVaultCreateAsk, AgentsJson.Default.TeamSettingsReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.MatchesVaultCreate(agent, allow)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the login-create change of this request");
        return answer;
    }

    /// <summary>Sets <paramref name="agent"/>'s <c>create_login</c> permission, safely re-reading <c>/ui/team</c> and
    /// rebasing once on a 409 <c>team_changed</c> conflict.</summary>
    public Task<OwnerAnswer<TeamSettingsReceipt>> SetLoginCreateWithRebaseAsync(string agent, bool allow,
                                                                                string baseSha256,
                                                                                CancellationToken cancel = default) =>
        RebaseSingleFieldAsync(baseSha256, (sha, ct) => SetLoginCreateAsync(agent, allow, sha, null, ct), cancel);

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;</c> with <c>runtime</c> alone (owner feature
    /// <c>runtime_switch</c>): switches between the hub's switchable runtimes (<see cref="RuntimeSwitch.Runtimes"/>:
    /// <c>codex</c> and <c>claude</c>).</summary>
    public async Task<OwnerAnswer<TeamSettingsReceipt>> SwitchRuntimeAsync(string agent, string runtime,
                                                                           string baseSha256, Guid? requestId = null,
                                                                           CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsAgent(agent) || !AgentPatterns.IsSha(baseSha256) || !RuntimeSwitch.Runtimes.Contains(runtime))
            throw new ArgumentException("the agent, runtime or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}";
        var answer = await calls.PostAsync(route, new AgentRuntimeAsk(baseSha256, runtime),
                                           AgentsJson.Default.AgentRuntimeAsk, AgentsJson.Default.TeamSettingsReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(Same(r.RequestId, id) && r.MatchesRuntime(agent, runtime)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the runtime switch of this request");
        return answer;
    }

    /// <summary>Switches <paramref name="agent"/>'s runtime, safely re-reading <c>/ui/team</c> and rebasing once on a
    /// 409 <c>team_changed</c> conflict.</summary>
    public Task<OwnerAnswer<TeamSettingsReceipt>> SwitchRuntimeWithRebaseAsync(string agent, string runtime,
                                                                               string baseSha256,
                                                                               CancellationToken cancel = default) =>
        RebaseSingleFieldAsync(baseSha256, (sha, ct) => SwitchRuntimeAsync(agent, runtime, sha, null, ct), cancel);

    /// <summary><c>GET /ui/team/agents/&lt;agent&gt;/move</c> (owner feature <c>agent_move_targets</c>) for the store's
    /// current generation.</summary>
    public Task<OwnerAnswer<MoveTargets>> MoveTargetsAsync(string agent, CancellationToken cancel = default) =>
        MoveTargetsAsync(RequireDatabase(), agent, cancel);

    /// <summary><c>GET /ui/team/agents/&lt;agent&gt;/move</c> (owner feature <c>agent_move_targets</c>): validates
    /// <paramref name="db"/> and <paramref name="agent"/> and verifies the answer matches both.</summary>
    public async Task<OwnerAnswer<MoveTargets>> MoveTargetsAsync(string db, string agent, CancellationToken cancel = default)
    {
        if (string.IsNullOrWhiteSpace(db) || !AgentPatterns.IsPlacementAgent(agent))
            throw new ArgumentException("the database or agent is of no valid shape");
        if (calls.Database is { } current && current != db)
            throw new ArgumentException("the database does not match the current hub generation", nameof(db));
        var route = $"ui/team/agents/{agent}/move";
        var answer = await calls.GetAsync(route, AgentsJson.Default.MoveTargets, null, MoveTargetsLimit, cancel)
                                .ConfigureAwait(false);
        if (answer.Value is { } read && (read.Db != db || read.Agent != agent))
            throw HubException.InvalidResponse($"GET /{route}", "the move targets answer is of another agent or generation");
        return answer;
    }

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;/move</c> (owner feature <c>agent_move</c>, owner feature
    /// <c>agent_move_share_hub</c>): moves <paramref name="agent"/> onto <paramref name="server"/>, optionally with an
    /// explicit initial <paramref name="runtime"/> or <paramref name="shareHub"/> confirmation. Never accepts a
    /// <see cref="HubShareReceipt"/> unless <paramref name="shareHub"/> was explicitly true.</summary>
    public async Task<OwnerAnswer<MenuMoveResult>> MoveAgentAsync(string agent, string server, string baseSha256,
                                                                  string? runtime = null, bool shareHub = false,
                                                                  Guid? requestId = null,
                                                                  CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsPlacementAgent(agent) || !ServerNames.IsMachine(server) ||
            !AgentPatterns.IsSha(baseSha256) || (runtime is not null && !RuntimeSwitch.Runtimes.Contains(runtime)))
            throw new ArgumentException("the agent, server, base SHA-256 or runtime is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}/move";
        var body = new AgentMoveAsk(baseSha256, server, runtime, shareHub ? true : null);
        var answer = await calls.PostAsync(route, body, AgentsJson.Default.AgentMoveAsk,
                                           AgentsJson.Default.JsonDocument, id, cancel).ConfigureAwait(false);
        if (answer.IsGenerationChanged) return OwnerAnswer<MenuMoveResult>.GenerationChanged;
        using var doc = answer.Value!;
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object)
            throw HubException.InvalidResponse($"POST /{route}", "the move answer is not an object");
        try
        {
            if (root.TryGetProperty("job", out var jobEl) && jobEl.ValueKind == JsonValueKind.Number)
            {
                var receipt = root.Deserialize(AgentsJson.Default.AgentMoveReceipt);
                if (receipt is not null && receipt.Ok && Same(receipt.RequestId, id) && receipt.Agent == agent &&
                    receipt.Server == server && (runtime is null || receipt.Runtime == runtime) && receipt.Job > 0)
                    return new OwnerAnswer<MenuMoveResult>(new MenuMoveResult.Moved(receipt));
                throw HubException.InvalidResponse($"POST /{route}", "the answer is not the move of this request");
            }
            if (shareHub)
            {
                var word = root.Deserialize(AgentsJson.Default.HubShareReceipt);
                if (word is not null && word.Ok && Same(word.RequestId, id) && word.Agent == agent &&
                    word.Server == server && word.HubShared && word.RootStep)
                    return new OwnerAnswer<MenuMoveResult>(new MenuMoveResult.RootStep(word));
            }
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the move of this request");
        }
        catch (JsonException e)
        {
            throw HubException.InvalidResponse($"POST /{route}", e.Message, e);
        }
    }

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;/rename</c> (owner feature <c>agent_rename</c>, owner feature
    /// <c>agent_spelling</c>): renames <paramref name="agent"/> to <paramref name="name"/>, or updates its spelling
    /// when <paramref name="name"/> equals <paramref name="agent"/> and <paramref name="spelling"/> is given.</summary>
    public async Task<OwnerAnswer<AgentRenameReceipt>> RenameAgentAsync(string agent, string name, string baseSha256,
                                                                        string? spelling = null, Guid? requestId = null,
                                                                        CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsPlacementAgent(agent) || !AgentPatterns.IsPlacementAgent(name) ||
            name is "owner" or "hub" || !AgentPatterns.IsSha(baseSha256))
            throw new ArgumentException("the agent, new name or base SHA-256 is of no valid shape");
        if (spelling is not null &&
            (!string.Equals(spelling, name, StringComparison.OrdinalIgnoreCase) || !AgentPatterns.IsSpelling(spelling)))
            throw new ArgumentException("the spelling does not match the name", nameof(spelling));
        if (name == agent && spelling is null)
            throw new ArgumentException("give a new name or a new spelling");

        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}/rename";
        var answer = await calls.PostAsync(route, new AgentRenameAsk(baseSha256, name, spelling),
                                           AgentsJson.Default.AgentRenameAsk, AgentsJson.Default.AgentRenameReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r &&
            !(r.Ok && Same(r.RequestId, id) && r.Name == name && r.OldName == agent &&
              (r.Server is null ? r.Job is null : r.Job is > 0)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the rename of this request");
        return answer;
    }

    /// <summary><c>POST /ui/team/agents/&lt;agent&gt;/remove</c> (owner feature <c>agent_remove</c>): removes
    /// <paramref name="agent"/> from the fleet against <paramref name="baseSha256"/>.</summary>
    public async Task<OwnerAnswer<AgentRemovalReceipt>> RemoveAgentAsync(string agent, string baseSha256,
                                                                         Guid? requestId = null,
                                                                         CancellationToken cancel = default)
    {
        if (!AgentPatterns.IsPlacementAgent(agent) || !AgentPatterns.IsSha(baseSha256))
            throw new ArgumentException("the agent or base SHA-256 is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/team/agents/{agent}/remove";
        var answer = await calls.PostAsync(route, new AgentRemovalAsk(baseSha256),
                                           AgentsJson.Default.AgentRemovalAsk, AgentsJson.Default.AgentRemovalReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r && !(r.Ok && Same(r.RequestId, id) && r.Agent == agent && (r.Job is null || r.Job > 0)))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the removal of this request");
        return answer;
    }

    /// <summary><c>POST /ui/servers/&lt;server&gt;/prepare</c> (owner feature <c>server_prepare</c>): prepares the
    /// target <paramref name="runtime"/> for <paramref name="agent"/> on <paramref name="server"/> before a switch.</summary>
    public async Task<OwnerAnswer<ServerPrepareReceipt>> PrepareRuntimeAsync(string server, string agent, string runtime,
                                                                             Guid? requestId = null,
                                                                             CancellationToken cancel = default)
    {
        if (!ServerNames.IsMachine(server) || !AgentPatterns.IsPlacementAgent(agent) || agent is "owner" or "hub" ||
            !RuntimeSwitch.Runtimes.Contains(runtime))
            throw new ArgumentException("the server, agent or runtime is of no valid shape");
        var id = requestId ?? Guid.NewGuid();
        var route = $"ui/servers/{server}/prepare";
        var answer = await calls.PostAsync(route, new ServerPrepareAsk(agent, runtime),
                                           AgentsJson.Default.ServerPrepareAsk, AgentsJson.Default.ServerPrepareReceipt,
                                           id, cancel).ConfigureAwait(false);
        if (answer.Value is { } r &&
            !(r.Ok && Same(r.RequestId, id) && r.Agent == agent && r.Server == server && r.Runtime == runtime && r.Job > 0))
            throw HubException.InvalidResponse($"POST /{route}", "the answer is not the prepare of this request");
        return answer;
    }

    private async Task<OwnerAnswer<TeamSettingsReceipt>> RebaseSingleFieldAsync(
        string baseSha256,
        Func<string, CancellationToken, Task<OwnerAnswer<TeamSettingsReceipt>>> send,
        CancellationToken cancel)
    {
        try
        {
            return await send(baseSha256, cancel).ConfigureAwait(false);
        }
        catch (HubException e) when (e is { Kind: HubErrorKind.Refusal, Status: 409, Code: ManagerRename.TeamChanged })
        {
            var fresh = await TeamAsync(cancel).ConfigureAwait(false);
            if (fresh.IsGenerationChanged) return OwnerAnswer<TeamSettingsReceipt>.GenerationChanged;
            if (fresh.Value!.Sha256 == baseSha256) throw;
            return await send(fresh.Value.Sha256, cancel).ConfigureAwait(false);
        }
    }

    private string RequireDatabase() =>
        calls.Database ?? throw new InvalidOperationException("no generation of the hub is read yet");

    private static bool Same(string said, Guid id) =>
        string.Equals(said, id.ToString("D"), StringComparison.OrdinalIgnoreCase);

    private sealed class StoreCalls(OwnerStore store) : IAgentsCalls
    {
        public string? Database => store.State.Fleet?.Db;

        public Task<OwnerAnswer<T>> GetAsync<T>(string route, JsonTypeInfo<T> type,
                                                IReadOnlyList<(string Name, string Value)>? query, int limit,
                                                CancellationToken cancel) where T : class =>
            store.OwnerGetAsync(route, type, query, limit, cancel);

        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(string route, TBody body, JsonTypeInfo<TBody> bodyType,
                                                                    JsonTypeInfo<TAnswer> answerType, Guid? requestId,
                                                                    CancellationToken cancel) where TAnswer : class =>
            store.OwnerPostAsync(route, body, bodyType, answerType, requestId, cancel);
    }
}
