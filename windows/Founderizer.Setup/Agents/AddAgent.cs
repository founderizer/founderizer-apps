using System;
using System.Collections.Generic;
using System.Linq;
using System.Net.Http;
using System.Text.Json;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Servers;
using Founderizer.Owner.Vault;

namespace Founderizer.Setup.Agents;

/// <summary>**What Add agent shows** (the Mac's <c>AddAgentView.Mode</c>): one answer for every part of the flow,
/// derived from <see cref="AddAgentModel"/> state alone.</summary>
public enum AddAgentMode
{
    /// <summary>The hub does not serve <see cref="ServerRules.Feature"/>.</summary>
    Unsupported,
    /// <summary>The install's rows of an agent that was added and not handed over to its setup page.</summary>
    Progress,
    /// <summary>The pages after Other models (provider choices, sellers, API key, seller model, model server address).</summary>
    OtherModels,
    /// <summary>"Adding &lt;Name&gt;": a request is on its way, or the agent's setup page is taking over.</summary>
    Adding,
    /// <summary>First step: the agent's name and its AI choice.</summary>
    Naming,
    /// <summary>Second step: pick a server (or New server).</summary>
    Servers,
}

/// <summary>**What the owner pressed on the AI step** (the Mac's <c>AddAgentModel.Choice</c>): an AI on a paid plan
/// (<c>"claude"</c> or <c>"codex"</c>), or a provider after Other models whose key, address and model the flow keeps.</summary>
public abstract record AddAgentChoice
{
    private AddAgentChoice() { }

    /// <summary>An AI on a paid plan (<c>"claude"</c> or <c>"codex"</c>).</summary>
    public sealed record Plan(string Runtime) : AddAgentChoice;

    /// <summary>A provider after Other models (API key provider or the owner's own model server).</summary>
    public sealed record Account(ModelProvider Provider) : AddAgentChoice;

    /// <summary>True when this choice uses an account with a kind (<see cref="Account"/>).</summary>
    public bool IsAccount => this is Account;

    /// <summary>The underlying runtime name of this choice.</summary>
    public string RuntimeName => this switch
    {
        Plan p => p.Runtime,
        Account a => a.Provider.Runtime(),
        _ => "codex",
    };
}

/// <summary>The page inside the Other models sub-flow (the Mac's <c>OtherModels.Page</c>).</summary>
public enum OtherModelsPageKind
{
    Choices,
    Sellers,
    Address,
    Key,
    Model,
}

/// <summary>One page on the Other models stack, with its provider for key and model pages.</summary>
public sealed record OtherModelsPage(OtherModelsPageKind Kind, ModelProvider? Provider = null)
{
    public static readonly OtherModelsPage Choices = new(OtherModelsPageKind.Choices);
    public static readonly OtherModelsPage Sellers = new(OtherModelsPageKind.Sellers);
    public static readonly OtherModelsPage Address = new(OtherModelsPageKind.Address);
    public static OtherModelsPage Key(ModelProvider provider) => new(OtherModelsPageKind.Key, provider);
    public static OtherModelsPage Model(ModelProvider provider) => new(OtherModelsPageKind.Model, provider);
}

/// <summary>Where an add press stands (the Mac's <c>AddAgentModel.Press</c>).</summary>
public enum AddAgentPressKind
{
    None,
    Adding,
    HandedOff,
}

/// <summary>Tracks a press that adds an agent from press until hand-off so a rebuilt view keeps "Adding &lt;Name&gt;"
/// and double presses never add twice.</summary>
public sealed record AddAgentPress(AddAgentPressKind Kind, bool HandsOff = false)
{
    public static readonly AddAgentPress None = new(AddAgentPressKind.None);
    public static readonly AddAgentPress HandedOff = new(AddAgentPressKind.HandedOff, true);
    public static AddAgentPress Adding(bool handsOff) => new(AddAgentPressKind.Adding, handsOff);

    /// <summary>True while "Adding &lt;Name&gt;" stays up waiting for the agent's setup page to take over.</summary>
    public bool IsHandingOff => Kind switch
    {
        AddAgentPressKind.None => false,
        AddAgentPressKind.Adding => HandsOff,
        AddAgentPressKind.HandedOff => true,
        _ => false,
    };
}

/// <summary>Outcome kind of adding an agent on a model account (the Mac's <c>AddAgentModel.AccountAdd</c>).</summary>
public enum AddAccountOutcomeKind
{
    Added,
    RefusedHere,
    RefusedOnPage,
    GenerationChanged,
}

/// <summary>Where the result of adding an agent on a key or model-server account lands: added, refused on the
/// server/name form line (<see cref="AddAccountOutcomeKind.RefusedHere"/>, including <see
/// cref="ModelProviderCatalog.IsOpenServer"/>), refused on the last Other models page (<see
/// cref="AddAccountOutcomeKind.RefusedOnPage"/>), or hub generation changed.</summary>
public sealed record AddAccountOutcome(AddAccountOutcomeKind Kind, string? Line = null)
{
    public static readonly AddAccountOutcome Added = new(AddAccountOutcomeKind.Added);
    public static readonly AddAccountOutcome RefusedHere = new(AddAccountOutcomeKind.RefusedHere);
    public static readonly AddAccountOutcome GenerationChanged = new(AddAccountOutcomeKind.GenerationChanged);
    public static AddAccountOutcome RefusedOnPage(string line) => new(AddAccountOutcomeKind.RefusedOnPage, line);
}

/// <summary>What the key page passes to the vault save callback: the provider, its variable name, its provider site
/// (empty for <see cref="ModelProvider.Own"/>), and the raw API key characters. <see cref="AddAgentModel.SaveKeyAsync"/>
/// always wipes <see cref="ApiKey"/> in a <c>finally</c> block on every exit path and on <see
/// cref="AddAgentModel.Dispose"/>.</summary>
public sealed class AddAgentKeySaveRequest(ModelProvider provider, string variable, string site, char[] apiKey)
{
    public ModelProvider Provider { get; } = provider;
    public string Variable { get; } = variable;
    public string Site { get; } = site;
    public char[] ApiKey { get; } = apiKey;

    /// <summary>Never prints the API key characters.</summary>
    public override string ToString() => $"AddAgentKeySaveRequest {{ Provider = {Provider}, Variable = {Variable} }}";
}

/// <summary>The result of saving an API key to the central vault: either its <c>bws://&lt;uuid&gt;</c> reference or the
/// orange refusal line for the key page.</summary>
public sealed record AddAgentKeySaveResult(string? Reference, string? Error = null)
{
    public bool IsSaved => Reference is not null && VaultIds.IsReference(Reference);
    public static AddAgentKeySaveResult Saved(string reference) => new(reference);
    public static AddAgentKeySaveResult Failed(string error) => new(null, error);
}

/// <summary>Formatted job progress for the Progress mode, using <see cref="ServerRules.JobWords"/>,
/// <see cref="ServerRules.Steps"/>, and <see cref="ServerRules.ProviderLabel"/>.</summary>
public sealed record AddAgentJobProgress(
    string Title,
    string Words,
    string ProviderWords,
    IReadOnlyList<ServerStep> Steps,
    string? CurrentStep,
    string State,
    bool IsOpen,
    bool CanRetry,
    bool IsDone);

/// <summary>Dependencies injected into <see cref="AddAgentModel"/>: hub calls, vault save/grant callbacks, seller model
/// lookup, and refresh/pause hooks. Tests supply purely in-process stand-ins with zero network access.</summary>
public sealed class AddAgentSettings
{
    /// <summary>The hub's owner reads and server-agent writes (<see cref="OwnerReads.Of"/>).</summary>
    public required OwnerReads.ICalls Calls { get; init; }

    /// <summary>Optional dedicated calls for <see cref="ModelAccountsClient"/> (<c>POST /ui/team/accounts</c>).
    /// When null, <see cref="AddAgentModel"/> adapts <see cref="Calls"/> automatically.</summary>
    public IModelAccountsCalls? AccountCalls { get; init; }

    /// <summary>Returns the hub's current <c>ui_features</c>, or null to assume full support
    /// (<see cref="ServerRules.Feature"/>, <see cref="ModelProviders.Feature"/>, and
    /// <see cref="AgentBook.SpellingFeature"/>).</summary>
    public Func<IReadOnlyList<string>>? Features { get; init; }

    /// <summary>Returns whether the owner's store can currently send writes (the Mac's <c>store.canWrite</c>).
    /// Null: always true.</summary>
    public Func<bool>? CanWrite { get; init; }

    /// <summary>True when the agent's setup page takes over after an add (the Mac's <c>configure != nil</c>).
    /// False shows the install progress directly.</summary>
    public bool HandsOffToSetup { get; init; }

    /// <summary>Saves an API key to the vault from the key page and returns its <c>bws://&lt;uuid&gt;</c> reference or
    /// an error line.</summary>
    public Func<AddAgentKeySaveRequest, CancellationToken, Task<AddAgentKeySaveResult>>? SaveKey { get; init; }

    /// <summary>Grants Read access on a saved model-account key to the newly created agent (wrapping
    /// <see cref="ModelKeyGrant.GiveAsync"/> for key providers and <see cref="SecretAccess.ChangeAsync"/> for a
    /// model-server key saved by this form). Returning false leaves the agent added so its setup check can retry.</summary>
    public Func<ModelAccount, string, string, CancellationToken, Task<bool>>? GrantKey { get; init; }

    /// <summary>Optional override for reading a seller's public model list; defaults to
    /// <see cref="SellerModels.ReadAsync"/> with <see cref="SellerHttp"/>.</summary>
    public Func<ModelProvider, CancellationToken, Task<IReadOnlySet<string>?>>? ReadSellerModels { get; init; }

    /// <summary>Optional <see cref="HttpClient"/> passed to <see cref="SellerModels.ReadAsync"/> when
    /// <see cref="ReadSellerModels"/> is null (tests pass a client with an in-process fake handler).</summary>
    public HttpClient? SellerHttp { get; init; }

    /// <summary>Optional supplier of vault API-key variable names already taken in the team catalog so generated
    /// variable names (<see cref="ModelProviderCatalog.Variable"/>) never collide.</summary>
    public Func<IReadOnlySet<string>>? TakenKeyVariables { get; init; }

    /// <summary>Optional supplier of the fleet's current agent names for name suggestion and duplicate checks.</summary>
    public Func<IReadOnlyList<string>>? ListedAgents { get; init; }

    /// <summary>Optional <see cref="AgentBook"/> supplier for agent display labels in job progress and grants.</summary>
    public Func<AgentBook>? Book { get; init; }

    /// <summary>Optional callback to persist a non-lowercase spelling when <see cref="AgentBook.SpellingFeature"/> is
    /// served.</summary>
    public Action<string, string>? NoteSpelling { get; init; }

    /// <summary>Refreshes the owner's store after an add or completed job (the Mac's <c>store.refresh</c>).</summary>
    public Func<Task>? Refresh { get; init; }

    /// <summary>Pause function for job polling (defaults to <see cref="Task.Delay(TimeSpan, CancellationToken)"/>).</summary>
    public Func<TimeSpan, CancellationToken, Task> Pause { get; init; } = Task.Delay;

    /// <summary>Builds a <see cref="GrantKey"/> callback backed by <see cref="ModelKeyGrant.GiveAsync"/> for key
    /// providers and <see cref="SecretAccess.ChangeAsync"/> for a model-server key created in this flow (matching the
    /// Mac's <c>ModelAccountGrant.give(..., key: .madeByTheForm)</c>).</summary>
    public static Func<ModelAccount, string, string, CancellationToken, Task<bool>> GrantKeyWith(
        IVaultCalls vaultCalls, VaultSigning signing)
    {
        ArgumentNullException.ThrowIfNull(vaultCalls);
        ArgumentNullException.ThrowIfNull(signing);
        return async (account, agent, agentLabel, cancel) =>
        {
            if (account.Secret is not { } reference) return false;
            if (account.Provider != ModelProvider.Own)
                return await ModelKeyGrant.GiveAsync(vaultCalls, signing, account, agent, agentLabel, cancel).ConfigureAwait(false);
            try
            {
                await SecretAccess.ChangeAsync(vaultCalls, signing, reference, agent, agentLabel, SecretGrant.Read, cancel)
                    .ConfigureAwait(false);
                return true;
            }
            catch (Exception e) when (e is not (OperationCanceledException or OutOfMemoryException))
            {
                return false;
            }
        };
    }
}

/// <summary>**Immutable snapshot of <see cref="AddAgentModel"/>** for UI binding and testing. Holds no raw API key
/// characters anywhere.</summary>
public sealed record AddAgentView
{
    public AddAgentMode Mode { get; init; }
    public string Name { get; init; } = "";
    /// <summary>The normalized lowercase agent key sent to the hub.</summary>
    public string Key { get; init; } = "";
    /// <summary>The owner's capitals when <c>agent_spelling</c> is served and they differ from <see cref="Key"/>.</summary>
    public string? Spelling { get; init; }
    public string? NameProblem { get; init; }
    public string? Problem { get; init; }
    public AddAgentChoice? Choice { get; init; }
    public string Runtime { get; init; } = "codex";
    public string Role { get; init; } = "worker";
    public string? ReportsTo { get; init; }
    public string? Server { get; init; }
    public bool Given { get; init; }
    public string? StartsOn { get; init; }
    public bool OnAccount { get; init; }
    /// <summary>True for the owner's own model server at a loopback address with no key: only servers with no agents are
    /// offered (<see cref="ServerRules.Offered"/>).</summary>
    public bool Alone { get; init; }
    public bool OffersOtherModels { get; init; }
    public bool CanWrite { get; init; } = true;
    public ServerEntry? Selected { get; init; }
    public IReadOnlyList<ServerEntry> OpenServers { get; init; } = [];
    public IReadOnlyList<ServerEntry> OfferedServers { get; init; } = [];
    public ServerList? Servers { get; init; }
    public TeamReading? Team { get; init; }
    public ServerAgentReceipt? Receipt { get; init; }
    public ServerJob? Job { get; init; }
    public AddAgentJobProgress? JobProgress { get; init; }
    public bool Running { get; init; }
    public bool Busy { get; init; }
    public bool CheckingModel { get; init; }
    public bool HandingOff { get; init; }
    public AddAgentPress Press { get; init; } = AddAgentPress.None;
    public string? Error { get; init; }
    public bool GenerationChanged { get; init; }
    public OtherModelsPage? OtherPage { get; init; }
    public IReadOnlyList<OtherModelsPage> OtherPages { get; init; } = [];
    public string? KeyVariable { get; init; }
    public ModelProvider? SavedKeyProvider { get; init; }
    public bool HasSavedKey { get; init; }
    public string Address { get; init; } = "";
    public string? CheckedAddress { get; init; }
    public string ModelName { get; init; } = "";
    public string? OtherLine { get; init; }
    public bool IsDisposed { get; init; }
}

/// <summary>**Add agent engine** (Wave C L7d-2; the Mac's <c>AddAgentModel</c> and <c>OtherModels</c> in
/// <c>AddAgentView.swift</c> and <c>OtherModelsPages.swift</c>): pure WinUI-independent state machine covering agent
/// naming and live validation, plan providers (<c>claude</c>, <c>codex</c>) and Other models (API key providers, open
/// model sellers with public list checks, and the owner's own model server with loopback keyless rules), server
/// filtering, placement, read grant, retry, and install job progress.
///
/// **Concurrency and secret hygiene**: all state is protected by an internal lock never held across <c>await</c>;
/// <see cref="Changed"/> dispatch is serialized against <see cref="Dispose"/> so zero post-disposal events or mutations
/// can occur; a throwing <see cref="Changed"/> handler rolls back <see cref="AddAgentView.Busy"/> so the model never
/// wedges; and every <c>char[]</c> API key passed to <see cref="SaveKeyAsync"/> is wiped to <c>'\0'</c> in a
/// <c>finally</c> block on every exit path and on <see cref="Dispose"/>.</summary>
public sealed class AddAgentModel : IDisposable
{
    private static readonly IReadOnlyList<string> DefaultFeatures =
        [ServerRules.Feature, ModelProviders.Feature, AgentBook.SpellingFeature];

    /// <summary>The suggested agent names, in the Mac's exact order (<c>AddAgentModel.names</c>).</summary>
    public static readonly IReadOnlyList<string> SuggestedNames =
    [
        "juno", "iris", "otto", "remy", "sage", "luna", "milo", "ezra", "nora", "theo",
        "vera", "kai", "lena", "orion", "ada", "felix", "hugo", "ines", "elio", "maya",
    ];

    /// <summary>The paid-plan runtimes offered on the first step.</summary>
    public static readonly IReadOnlyList<string> PlanChoices = ["claude", "codex"];

    /// <summary>Error shown when an add request gets no answer from the hub (the Mac's exact wording).</summary>
    public const string NoAnswerLookAtServer = "The hub has not answered. Look at the server's page before you try again.";

    /// <summary>Error shown when a retry gets no answer from the hub (the Mac's exact wording).</summary>
    public const string NoAnswerTryAgain = "The hub has not answered. Try again.";

    private sealed record SavedKeyState(ModelProvider Provider, string Variable, string? SecretReference, string? AgentKey = null);
    private sealed record SavedAccountState(ModelProvider Provider, string Id);

    private readonly AddAgentSettings settings;
    private readonly ModelAccountsClient modelAccounts;
    private readonly object gate = new();
    private readonly object notifyGate = new();
    private readonly CancellationTokenSource lifetime = new();
    private readonly List<char[]> activeSecrets = [];

    private bool disposed;
    private bool lifetimeDisposed;
    private int inFlightOps;

    // Form state (protected by gate)
    private string? server;
    private bool given;
    private string? startsOn;
    private AddAgentChoice? choice;
    private string name = "";
    private string runtime = "codex";
    private string role = "worker";
    private string? reportsTo;
    private ServerList? servers;
    private TeamReading? team;
    private ServerAgentReceipt? receipt;
    private ServerJob? job;
    private bool busy;
    private string? error;
    private bool generationChanged;
    private AddAgentPress press = AddAgentPress.None;

    // Other models sub-flow state (protected by gate)
    private readonly List<OtherModelsPage> otherPages = [];
    private SavedKeyState? otherKey;
    private SavedAccountState? otherAccount;
    private string address = "";
    private string? checkedAddress;
    private string modelName = "";
    private string? otherLine;
    private (OtherModelsPage Page, Guid Id)? modelCheck;

    private AddAgentView view;

    /// <summary>Raised whenever <see cref="View"/> changes. Guaranteed never to fire after <see cref="Dispose"/> returns.</summary>
    public event EventHandler<AddAgentView>? Changed;

    public AddAgentModel(AddAgentSettings settings)
    {
        this.settings = settings ?? throw new ArgumentNullException(nameof(settings));
        if (settings.Calls is null) throw new ArgumentException("Calls must not be null.", nameof(settings));
        modelAccounts = new ModelAccountsClient(settings.AccountCalls ?? new OwnerAccountsCalls(settings.Calls));
        view = BuildViewLocked();
    }

    /// <summary>Current immutable snapshot of this model.</summary>
    public AddAgentView View { get { lock (gate) return view; } }

    /// <summary>True once <see cref="Dispose"/> has been called.</summary>
    public bool IsDisposed { get { lock (gate) return disposed; } }

    /// <summary>Normalizes a typed agent name to the lowercase key kept by the hub (the Mac's <c>AddAgentModel.key</c>).</summary>
    public static string NormalizeKey(string typed) => (typed ?? "").Trim().ToLowerInvariant();

    /// <summary>First suggested name not in <paramref name="taken"/>, else <c>"agent-&lt;count + 1&gt;"</c>.</summary>
    public static string FreeName(IReadOnlyCollection<string> taken)
    {
        var set = taken is IReadOnlySet<string> existing ? existing : new HashSet<string>(taken, StringComparer.Ordinal);
        foreach (var candidate in SuggestedNames)
        {
            if (!set.Contains(candidate)) return candidate;
        }
        return $"agent-{set.Count + 1}";
    }

    /// <summary>Cancels any in-flight operations, immediately wipes any tracked API key buffers, suppresses all future
    /// mutations and <see cref="Changed"/> events, and waits for any in-flight event callback to finish before returning.</summary>
    public void Dispose()
    {
        var shouldDisposeLifetime = false;
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            inFlightOps++;
            busy = false;
            press = AddAgentPress.None;
            modelCheck = null;
            foreach (var secret in activeSecrets) Array.Clear(secret);
            activeSecrets.Clear();
            view = BuildViewLocked();
        }
        try { lifetime.Cancel(); }
        catch (ObjectDisposedException) { }
        lock (gate)
        {
            inFlightOps--;
            if (inFlightOps == 0 && !lifetimeDisposed)
            {
                lifetimeDisposed = true;
                shouldDisposeLifetime = true;
            }
        }
        // Serializes with Publish() so no Changed callback can run after Dispose() returns.
        lock (notifyGate)
        {
            Changed = null;
        }
        if (shouldDisposeLifetime) lifetime.Dispose();
    }

    // ---------------------------------------------------------------- form navigation and state

    /// <summary>Prepares a fresh form (optionally pre-bound to <paramref name="serverName"/>) unless an add press is
    /// running or a failed install still stands for retry (the Mac's <c>AddAgentModel.prepare</c>).</summary>
    public void Prepare(string? serverName, IReadOnlyCollection<string>? listed = null)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            if (press.Kind == AddAgentPressKind.HandedOff) press = AddAgentPress.None;
            if (receipt is not null && listed is not null && !listed.Contains(receipt.Agent)) ForgetLocked();
            if (job?.State is "done" or "canceled") ResetLocked();
            if (receipt is null)
            {
                server = serverName;
                given = serverName is not null;
                choice = null;
                startsOn = null;
                error = null;
                generationChanged = false;
                if (listed is not null && listed.Contains(KeyLocked())) name = "";
                LeaveOtherLocked();
            }
        }
        Publish();
    }

    /// <summary>Continues with a newly created server for the name and AI already chosen (the Mac's
    /// <c>AddAgentModel.goOn</c>).</summary>
    public void GoOn(string serverName, IReadOnlyCollection<string>? listed = null)
    {
        bool shouldPrepare;
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            shouldPrepare = receipt is not null || choice is null;
            if (!shouldPrepare)
            {
                server = serverName;
                given = true;
                error = null;
                generationChanged = false;
                startsOn = serverName;
            }
        }
        if (shouldPrepare)
        {
            Prepare(serverName, listed);
            return;
        }
        Publish();
    }

    /// <summary>Resets the form when no install or press is running (the Mac's <c>AddAgentModel.reset</c>).</summary>
    public void Reset()
    {
        lock (gate)
        {
            if (disposed || RunningLocked() || PressGoesLocked()) return;
            ForgetLocked();
        }
        Publish();
    }

    /// <summary>Updates the agent name field and re-evaluates live validation (<see cref="ServerRules.AgentNameProblem"/>).</summary>
    public void SetName(string typed)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            name = typed ?? "";
            error = null;
        }
        Publish();
    }

    /// <summary>Fills the name field with a free suggested name when empty and no install stands.</summary>
    public void SuggestName(IReadOnlyCollection<string>? extraTaken = null)
    {
        lock (gate)
        {
            if (disposed || name.Length > 0 || receipt is not null) return;
            SuggestNameLocked(extraTaken);
        }
        Publish();
    }

    /// <summary>Records the chosen AI (<see cref="AddAgentChoice.Plan"/> or <see cref="AddAgentChoice.Account"/>).</summary>
    public void Choose(AddAgentChoice chosen)
    {
        ArgumentNullException.ThrowIfNull(chosen);
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            choice = chosen;
            error = null;
        }
        Publish();
    }

    /// <summary>Selects a paid-plan runtime (<c>"claude"</c> or <c>"codex"</c>).</summary>
    public void ChoosePlan(string planRuntime) => Choose(new AddAgentChoice.Plan(planRuntime));

    /// <summary>Returns from the server step to the first step or the last Other models page (the Mac's
    /// <c>AddAgentModel.unchoose</c>).</summary>
    public void Unchoose()
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            UnchooseLocked();
        }
        Publish();
    }

    /// <summary>Selects a target server on the server step without yet sending the add request.</summary>
    public void SelectServer(string? serverName)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            server = serverName;
            error = null;
        }
        Publish();
    }

    /// <summary>Begins a guarded add press; returns false while another press or request is running.</summary>
    public bool BeginPress(bool handsOff)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return false;
            press = AddAgentPress.Adding(handsOff);
        }
        Publish();
        return true;
    }

    /// <summary>Ends an in-flight add press, transitioning to hand-off or returning to idle.</summary>
    public void EndPress(bool handedOff)
    {
        lock (gate)
        {
            if (disposed || press.Kind != AddAgentPressKind.Adding) return;
            press = handedOff ? AddAgentPress.HandedOff : AddAgentPress.None;
        }
        Publish();
    }

    /// <summary>Clears a handed-off press when the Add agent page leaves.</summary>
    public void PageWent()
    {
        lock (gate)
        {
            if (disposed || press.Kind != AddAgentPressKind.HandedOff) return;
            press = AddAgentPress.None;
        }
        Publish();
    }

    // ---------------------------------------------------------------- Other models sub-flow

    /// <summary>Opens the Other models choices page.</summary>
    public void OpenOtherModels() => OpenOtherPage(OtherModelsPage.Choices);

    /// <summary>Opens the Open models sellers page (OpenCode Go, OpenRouter, Ollama Cloud).</summary>
    public void OpenSellers() => OpenOtherPage(OtherModelsPage.Sellers);

    /// <summary>Opens the "Your model server" address page and clears any previous seller model name.</summary>
    public void OpenAddress()
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            modelName = "";
            otherPages.Add(OtherModelsPage.Address);
            otherLine = null;
            modelCheck = null;
        }
        Publish();
    }

    /// <summary>Opens the API key page for <paramref name="provider"/>, choosing a non-colliding vault variable name
    /// once unless this provider already saved a key on this form.</summary>
    public void OpenKey(ModelProvider provider)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            OpenKeyLocked(provider);
        }
        Publish();
    }

    /// <summary>Goes back one page inside Other models, cancelling any in-flight seller model list read.</summary>
    public void BackOtherModels()
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            if (otherPages.Count > 0) otherPages.RemoveAt(otherPages.Count - 1);
            otherLine = null;
            modelCheck = null;
        }
        Publish();
    }

    /// <summary>Leaves the Other models sub-flow and clears its state.</summary>
    public void LeaveOtherModels()
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            LeaveOtherLocked();
        }
        Publish();
    }

    /// <summary>Updates the typed model-server address and clears its orange line.</summary>
    public void SetAddress(string typed)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            address = typed ?? "";
            otherLine = null;
        }
        Publish();
    }

    /// <summary>Updates the typed model name (seller model or optional own-server model) and clears its orange line.</summary>
    public void SetModelName(string typed)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            modelName = typed ?? "";
            otherLine = null;
        }
        Publish();
    }

    /// <summary>Validates the typed model-server address via <see cref="ModelServerAddress.Check"/>. Allows keyless
    /// placement ONLY when <see cref="ModelServerAddress.Host"/> is loopback (<see cref="ModelServerAddress.IsLoopback"/>)
    /// and (when pre-bound to a server) that server has no agents; otherwise opens the model server's key page.</summary>
    public bool SubmitAddress()
    {
        var accepted = false;
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return false;
            var check = ModelServerAddress.Check(address);
            if (!check.IsSuccess || check.Address is not { } normalized)
            {
                otherLine = check.Refusal?.Words ?? ModelAccountRefusal.Sentence("address");
            }
            else
            {
                checkedAddress = normalized;
                otherLine = null;
                var isLoopback = ModelServerAddress.Host(normalized) is { } host && ModelServerAddress.IsLoopback(host);
                var serverAlone = !given || SelectedLocked()?.Agents.Count == 0;
                if (isLoopback && serverAlone)
                {
                    otherKey = null;
                    choice = new AddAgentChoice.Account(ModelProvider.Own);
                    error = null;
                }
                else
                {
                    OpenKeyLocked(ModelProvider.Own);
                }
                accepted = true;
            }
        }
        Publish();
        return accepted;
    }

    /// <summary>Records a vault key reference (<c>bws://&lt;uuid&gt;</c>) already saved by an external vault form
    /// (matching the Mac's <c>OtherModels.saved(_:of:)</c>) and advances to the model page or server step.</summary>
    public bool NoteSavedKey(string secretReference, ModelProvider provider)
    {
        if (!VaultIds.IsReference(secretReference)) return false;
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return false;
            var variable = otherKey is { } current && current.Provider == provider
                ? current.Variable
                : provider.Variable(KeyLocked(), TakenVariablesLocked());
            otherKey = new SavedKeyState(provider, variable, secretReference, KeyLocked());
            otherLine = null;
            if (otherPages.Count > 0 && otherPages[^1] == OtherModelsPage.Key(provider))
                AdvanceAfterKeyLocked(provider);
        }
        Publish();
        return true;
    }

    /// <summary>Advances from a key page that already holds a saved key for its provider without saving a second key.</summary>
    public bool ContinueWithSavedKey()
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return false;
            if (otherPages.Count == 0 || otherPages[^1] is not { Kind: OtherModelsPageKind.Key, Provider: { } provider })
                return false;
            if (otherKey is null || otherKey.Provider != provider || otherKey.SecretReference is null)
                return false;
            otherLine = null;
            AdvanceAfterKeyLocked(provider);
        }
        Publish();
        return true;
    }

    /// <summary>Saves <paramref name="apiKey"/> through <see cref="AddAgentSettings.SaveKey"/> and advances to the
    /// seller's model page or server step. Always wipes <paramref name="apiKey"/> to <c>'\0'</c> in a <c>finally</c>
    /// block on every exit path (including validation failure, refusal, exception, cancellation, throwing
    /// <see cref="Changed"/> subscriber, or <see cref="Dispose"/>).</summary>
    public async Task<bool> SaveKeyAsync(char[] apiKey, CancellationToken cancel = default)
    {
        ArgumentNullException.ThrowIfNull(apiKey);
        CancellationTokenSource? linked = null;
        var registeredSecret = false;
        var startedBusy = false;
        try
        {
            ModelProvider provider = default;
            string variable = "";
            var earlyPublish = false;
            Func<AddAgentKeySaveRequest, CancellationToken, Task<AddAgentKeySaveResult>>? saveKey = null;
            lock (gate)
            {
                if (disposed || PressGoesLocked()) return false;
                if (otherPages.Count == 0 || otherPages[^1] is not { Kind: OtherModelsPageKind.Key, Provider: { } pageProvider })
                    return false;
                if (apiKey.Length == 0 || apiKey.All(char.IsWhiteSpace))
                {
                    otherLine = LoginSecret.NoKey;
                    earlyPublish = true;
                }
                else if (settings.SaveKey is not { } configuredSaveKey)
                {
                    otherLine = "Founderizer cannot save this key now.";
                    earlyPublish = true;
                }
                else
                {
                    linked = EnterOpLocked(cancel);
                    saveKey = configuredSaveKey;
                    provider = pageProvider;
                    if (otherKey is null || otherKey.Provider != provider)
                        otherKey = new SavedKeyState(provider, provider.Variable(KeyLocked(), TakenVariablesLocked()), null);
                    variable = otherKey.Variable;
                    otherLine = null;
                    generationChanged = false;
                    busy = true;
                    startedBusy = true;
                    activeSecrets.Add(apiKey);
                    registeredSecret = true;
                }
            }
            if (earlyPublish)
            {
                Publish();
                return false;
            }

            try
            {
                Publish();
            }
            catch
            {
                RollbackBusyAfterPublishThrow();
                startedBusy = false;
                throw;
            }

            AddAgentKeySaveResult? result;
            try
            {
                var request = new AddAgentKeySaveRequest(provider, variable, provider.KeySite(), apiKey);
                result = await saveKey!(request, linked!.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (cancel.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException) when (IsDisposed)
            {
                return false;
            }
            catch (HubException e) when (e.IsGenerationChanged)
            {
                SetGenerationChanged();
                return false;
            }
            catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
            {
                lock (gate)
                {
                    if (disposed) return false;
                    otherLine = refused.AccountRefusalWords() ?? refused.HubWords ?? refused.Message;
                }
                return false;
            }
            catch (HubException)
            {
                lock (gate)
                {
                    if (disposed) return false;
                    otherLine = NoAnswerTryAgain;
                }
                return false;
            }

            lock (gate)
            {
                if (disposed) return false;
                if (result is null || !result.IsSaved)
                {
                    otherLine = result?.Error ?? "The key was not saved.";
                    return false;
                }
                otherKey = new SavedKeyState(provider, variable, result.Reference, KeyLocked());
                otherLine = null;
                if (otherPages.Count > 0 && otherPages[^1] == OtherModelsPage.Key(provider))
                    AdvanceAfterKeyLocked(provider);
                return true;
            }
        }
        finally
        {
            if (registeredSecret)
            {
                lock (gate) activeSecrets.Remove(apiKey);
            }
            Array.Clear(apiKey);
            if (linked is not null) ExitOp(linked);
            if (startedBusy) EndBusy();
        }
    }

    /// <summary>Validates the pasted seller model name via <see cref="SellerModels.SellerName"/> and
    /// <see cref="SellerModels.ReadAsync"/>: shows <see cref="ModelAccountWords.NoSuchModel"/> when the seller's list
    /// answers and does not contain the name, and allows forward when <see cref="SellerModels.ReadAsync"/> returns null
    /// (list unreachable). Stale responses after Back or <see cref="Dispose"/> are ignored.</summary>
    public async Task<bool> SubmitModelAsync(CancellationToken cancel = default)
    {
        ModelProvider provider = default;
        string sellerName = "";
        OtherModelsPage currentPage = OtherModelsPage.Choices;
        Guid checkId = Guid.Empty;
        CancellationTokenSource? linked = null;
        var startedCheck = false;
        var earlyReject = false;

        lock (gate)
        {
            if (disposed || PressGoesLocked() || modelCheck is not null) return false;
            if (otherPages.Count == 0 || otherPages[^1] is not { Kind: OtherModelsPageKind.Model, Provider: { } pageProvider } page)
                return false;
            var pasted = modelName;
            if (string.IsNullOrWhiteSpace(pasted)) return false;
            provider = pageProvider;
            sellerName = SellerModels.SellerName(pasted, provider);
            if (provider.AccountModel(pasted) is null)
            {
                otherLine = ModelAccountWords.NoSuchModel(sellerName, provider);
                earlyReject = true;
            }
            else
            {
                linked = EnterOpLocked(cancel);
                currentPage = page;
                checkId = Guid.NewGuid();
                modelCheck = (currentPage, checkId);
                otherLine = null;
                startedCheck = true;
            }
        }
        if (earlyReject)
        {
            Publish();
            return false;
        }

        try
        {
            try
            {
                Publish();
            }
            catch
            {
                lock (gate)
                {
                    if (modelCheck?.Id == checkId) modelCheck = null;
                    view = BuildViewLocked();
                }
                startedCheck = false;
                throw;
            }

            IReadOnlySet<string>? names;
            try
            {
                names = settings.ReadSellerModels is { } reader
                    ? await reader(provider, linked!.Token).ConfigureAwait(false)
                    : await SellerModels.ReadAsync(provider, settings.SellerHttp, linked!.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (cancel.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException) when (IsDisposed)
            {
                return false;
            }

            var accepted = false;
            lock (gate)
            {
                if (disposed || modelCheck?.Id != checkId) return false;
                var stillOnPage = otherPages.Count > 0 && otherPages[^1] == currentPage;
                modelCheck = null;
                if (!stillOnPage)
                {
                    view = BuildViewLocked();
                    return false;
                }
                if (names is not null && !names.Contains(sellerName))
                {
                    otherLine = ModelAccountWords.NoSuchModel(sellerName, provider);
                }
                else
                {
                    choice = new AddAgentChoice.Account(provider);
                    error = null;
                    otherLine = null;
                    accepted = true;
                }
            }
            Publish();
            return accepted;
        }
        finally
        {
            if (linked is not null) ExitOp(linked);
            if (startedCheck)
            {
                var cleared = false;
                lock (gate)
                {
                    if (!disposed && modelCheck?.Id == checkId)
                    {
                        modelCheck = null;
                        view = BuildViewLocked();
                        cleared = true;
                    }
                }
                if (cleared) Publish();
            }
        }
    }

    // ---------------------------------------------------------------- reads and placement

    /// <summary>Reads <c>GET /ui/servers</c> and <c>GET /ui/team</c> independently (matching the Mac's
    /// <c>AddAgentModel.read</c>), updates job progress if an install receipt exists, and suggests a free name when the
    /// name field is empty.</summary>
    public async Task ReadAsync(CancellationToken cancel = default)
    {
        CancellationTokenSource? linked;
        lock (gate)
        {
            if (disposed) return;
            linked = EnterOpLocked(cancel);
        }
        try
        {
            var token = linked.Token;
            var serversTask = ReadServersSafeAsync(token);
            var teamTask = ReadTeamSafeAsync(token);
            await Task.WhenAll(serversTask, teamTask).ConfigureAwait(false);
            var readServers = await serversTask.ConfigureAwait(false);
            var readTeam = await teamTask.ConfigureAwait(false);
            lock (gate)
            {
                if (disposed) return;
                if (readServers is not null)
                {
                    servers = readServers;
                    FollowLocked();
                }
                if (readTeam is not null) team = readTeam;
                if (name.Length == 0 && receipt is null) SuggestNameLocked(null);
            }
            Publish();
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException) when (IsDisposed)
        {
            // Disposed while reading: exit silently with zero post-disposal mutations or events.
        }
        finally
        {
            ExitOp(linked);
        }
    }

    /// <summary>Consumes <see cref="AddAgentView.StartsOn"/> once, reading servers first if the new server is not yet
    /// in the cached server list (matching the Mac's <c>AddAgentModel.takeStartsOn</c>).</summary>
    public async Task<bool> TakeStartsOnAsync(CancellationToken cancel = default)
    {
        string? target;
        bool needsRead;
        lock (gate)
        {
            if (disposed || startsOn is null) return false;
            target = startsOn;
            needsRead = servers?.Servers.Any(s => s.Name == target) != true;
        }
        if (needsRead) await ReadAsync(cancel).ConfigureAwait(false);
        if (cancel.IsCancellationRequested) return false;
        bool ready;
        lock (gate)
        {
            if (disposed || startsOn != target) return false;
            startsOn = null;
            ready = receipt is null && choice is not null && server == target;
        }
        Publish();
        return ready;
    }

    /// <summary>Atomically selects <paramref name="serverName"/> and starts adding the agent with the current choice.
    /// Does not mutate <see cref="AddAgentView.Server"/> when no choice is set, a press is running, or the model is
    /// disposed.</summary>
    public Task<bool> PlaceAsync(string serverName, CancellationToken cancel = default) =>
        StartCoreAsync(serverName, cancel);

    /// <summary>Starts adding the agent using the current <see cref="AddAgentView.Choice"/> and
    /// <see cref="AddAgentView.Server"/>, routing refusals to the server/form line or last Other models page (matching
    /// the Mac's <c>AddAgentView.add</c>).</summary>
    public Task<bool> StartAsync(CancellationToken cancel = default) =>
        StartCoreAsync(null, cancel);

    private async Task<bool> StartCoreAsync(string? overrideServer, CancellationToken cancel)
    {
        AddAgentChoice? currentChoice;
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return false;
            currentChoice = choice;
            if (currentChoice is null) return false;
            if (overrideServer is not null)
            {
                server = overrideServer;
                error = null;
            }
            press = AddAgentPress.Adding(settings.HandsOffToSetup);
        }
        if (settings.HandsOffToSetup)
        {
            try
            {
                Publish();
            }
            catch
            {
                lock (gate)
                {
                    if (!disposed)
                    {
                        if (receipt is null && given) choice = null;
                        if (press.Kind == AddAgentPressKind.Adding) press = AddAgentPress.None;
                        view = BuildViewLocked();
                    }
                }
                throw;
            }
        }

        var added = false;
        try
        {
            switch (currentChoice)
            {
                case AddAgentChoice.Plan plan:
                    added = await StartPlanCoreAsync(plan.Runtime, publishOnEnd: false, cancel).ConfigureAwait(false);
                    break;
                case AddAgentChoice.Account account:
                    var outcome = await StartAccountCoreAsync(account.Provider, publishOnEnd: false, cancel).ConfigureAwait(false);
                    added = outcome.Kind == AddAccountOutcomeKind.Added;
                    if (!added && outcome.Kind == AddAccountOutcomeKind.RefusedOnPage)
                    {
                        lock (gate)
                        {
                            if (!disposed)
                            {
                                otherLine = outcome.Line;
                                UnchooseLocked();
                            }
                        }
                    }
                    break;
            }
            return added;
        }
        finally
        {
            lock (gate)
            {
                if (!disposed)
                {
                    if (!added && receipt is null && given) choice = null;
                    if (press.Kind == AddAgentPressKind.Adding)
                        press = added && settings.HandsOffToSetup ? AddAgentPress.HandedOff : AddAgentPress.None;
                    view = BuildViewLocked();
                }
            }
            Publish();
        }
    }

    /// <summary>Adds the agent on the selected server with a paid-plan runtime (<c>"claude"</c> or <c>"codex"</c>),
    /// retrying once on a 409 <c>team_changed</c> conflict (the Mac's <c>AddAgentModel.start(store:runtime:)</c>).</summary>
    public Task<bool> StartPlanAsync(string chosenRuntime, CancellationToken cancel = default) =>
        StartPlanCoreAsync(chosenRuntime, publishOnEnd: true, cancel);

    private async Task<bool> StartPlanCoreAsync(string chosenRuntime, bool publishOnEnd, CancellationToken cancel)
    {
        string targetServer = "";
        string agentKey = "";
        string? agentSpelling = null;
        CancellationTokenSource? linked = null;
        var startedBusy = false;
        var earlyProblem = false;

        lock (gate)
        {
            if (disposed || busy || server is null) return false;
            if (ProblemLocked() is { } problem)
            {
                error = problem;
                earlyProblem = true;
            }
            else
            {
                linked = EnterOpLocked(cancel);
                targetServer = server;
                agentKey = KeyLocked();
                agentSpelling = SpellingLocked(agentKey);
                runtime = chosenRuntime;
                role = "worker";
                reportsTo = null;
                busy = true;
                error = null;
                generationChanged = false;
                startedBusy = true;
            }
        }
        if (earlyProblem)
        {
            if (publishOnEnd) Publish();
            return false;
        }

        try
        {
            try
            {
                Publish();
            }
            catch
            {
                RollbackBusyAfterPublishThrow();
                startedBusy = false;
                throw;
            }

            var token = linked!.Token;
            for (var attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    var teamAnswer = await OwnerReads.TeamAsync(settings.Calls, token).ConfigureAwait(false);
                    if (teamAnswer.IsGenerationChanged || teamAnswer.Value is not { } readTeam)
                    {
                        SetGenerationChanged();
                        return false;
                    }
                    lock (gate)
                    {
                        if (disposed) return false;
                        team = readTeam;
                    }
                    var addAnswer = await OwnerReads.AddAgentAsync(
                        settings.Calls, targetServer, readTeam.Sha256, agentKey, chosenRuntime, "worker",
                        reportsTo: null, cancel: token).ConfigureAwait(false);
                    if (addAnswer.IsGenerationChanged || addAnswer.Value is not { } created)
                    {
                        SetGenerationChanged();
                        return false;
                    }
                    lock (gate)
                    {
                        if (disposed) return false;
                        receipt = created;
                        job = null;
                    }
                    NoteSpellingSafe(agentKey, agentSpelling);
                    await RefreshSafeAsync(token).ConfigureAwait(false);
                    return true;
                }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested)
                {
                    throw;
                }
                catch (OperationCanceledException) when (IsDisposed)
                {
                    return false;
                }
                catch (HubException e) when (e.IsGenerationChanged)
                {
                    SetGenerationChanged();
                    return false;
                }
                catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
                {
                    if (refused is { Status: 409, Code: ManagerRename.TeamChanged } && attempt == 0) continue;
                    SetError(RefusalWords(refused));
                    return false;
                }
                catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or JsonException)
                {
                    SetError(NoAnswerLookAtServer);
                    return false;
                }
            }
            return false;
        }
        finally
        {
            if (linked is not null) ExitOp(linked);
            if (startedBusy) EndBusy(publish: publishOnEnd);
        }
    }

    /// <summary>**Adds the agent on a model account with a kind (spec 3.1 order)**: saves the account via
    /// <see cref="ModelAccountsClient.SaveAsync"/>, adds the agent via <see cref="OwnerReads.AddAgentOnAccountAsync"/>,
    /// then grants Read access on the saved key via <see cref="AddAgentSettings.GrantKey"/> (wrapping
    /// <see cref="ModelKeyGrant.GiveAsync"/>). Surfaces <see cref="ModelProviderCatalog.IsOpenServer"/> refusals on the
    /// server/name form line (<see cref="AddAccountOutcomeKind.RefusedHere"/>).</summary>
    public Task<AddAccountOutcome> StartAccountAsync(ModelProvider provider, CancellationToken cancel = default) =>
        StartAccountCoreAsync(provider, publishOnEnd: true, cancel);

    private async Task<AddAccountOutcome> StartAccountCoreAsync(ModelProvider provider, bool publishOnEnd, CancellationToken cancel)
    {
        string targetServer = "";
        string agentKey = "";
        string? agentSpelling = null;
        string? secretRef = null;
        string? serverAddress = null;
        string? accountModel = null;
        CancellationTokenSource? linked = null;
        var startedBusy = false;
        var earlyRefusedHere = false;

        lock (gate)
        {
            if (disposed || busy || server is null) return AddAccountOutcome.RefusedHere;
            if (ProblemLocked() is { } problem)
            {
                if (given)
                {
                    LeaveOtherLocked();
                    choice = null;
                }
                error = problem;
                earlyRefusedHere = true;
            }
            else
            {
                secretRef = otherKey is { } saved && saved.Provider == provider ? saved.SecretReference : null;
                if (provider.UsesKey() && secretRef is null)
                    return AddAccountOutcome.RefusedOnPage(LoginSecret.NoKey);
                if (provider == ModelProvider.Own)
                {
                    var rawAddr = checkedAddress ?? address;
                    var addrCheck = ModelServerAddress.Check(rawAddr);
                    if (!addrCheck.IsSuccess || addrCheck.Address is not { } normalized)
                        return AddAccountOutcome.RefusedOnPage(addrCheck.Refusal?.Words ?? ModelAccountRefusal.Sentence("address")!);
                    serverAddress = normalized;
                    checkedAddress = normalized;
                    if (secretRef is null && !(ModelServerAddress.Host(normalized) is { } host && ModelServerAddress.IsLoopback(host)))
                        return AddAccountOutcome.RefusedOnPage(LoginSecret.NoKey);
                    if (!string.IsNullOrWhiteSpace(modelName))
                    {
                        accountModel = ModelProvider.Own.AccountModel(modelName);
                        if (accountModel is null)
                            return AddAccountOutcome.RefusedOnPage(
                                ModelAccountWords.NoSuchModel(SellerModels.SellerName(modelName, ModelProvider.Own), ModelProvider.Own));
                    }
                }
                else if (provider.SellsManyMakers())
                {
                    accountModel = provider.AccountModel(modelName);
                    if (accountModel is null)
                        return AddAccountOutcome.RefusedOnPage(
                            ModelAccountWords.NoSuchModel(SellerModels.SellerName(modelName, provider), provider));
                }

                linked = EnterOpLocked(cancel);
                targetServer = server;
                agentKey = KeyLocked();
                agentSpelling = SpellingLocked(agentKey);
                runtime = provider.Runtime();
                role = "worker";
                reportsTo = null;
                busy = true;
                error = null;
                generationChanged = false;
                startedBusy = true;
            }
        }
        if (earlyRefusedHere)
        {
            if (publishOnEnd) Publish();
            return AddAccountOutcome.RefusedHere;
        }

        try
        {
            try
            {
                Publish();
            }
            catch
            {
                RollbackBusyAfterPublishThrow();
                startedBusy = false;
                throw;
            }

            var token = linked!.Token;
            for (var attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    var teamAnswer = await OwnerReads.TeamAsync(settings.Calls, token).ConfigureAwait(false);
                    if (teamAnswer.IsGenerationChanged || teamAnswer.Value is not { } readTeam)
                    {
                        SetGenerationChanged();
                        return AddAccountOutcome.GenerationChanged;
                    }
                    string accountId;
                    lock (gate)
                    {
                        if (disposed) return AddAccountOutcome.RefusedHere;
                        team = readTeam;
                        accountId = otherAccount is { } prior && prior.Provider == provider
                            ? prior.Id
                            : provider.AccountId(agentKey, AccountKeysOf(readTeam));
                        otherAccount = new SavedAccountState(provider, accountId);
                    }

                    var entry = ModelAccountWrite.ForProvider(provider, secret: secretRef, address: serverAddress, model: accountModel);
                    var savedAnswer = await modelAccounts.SaveAsync(readTeam.Sha256, accountId, entry, cancel: token)
                        .ConfigureAwait(false);
                    if (savedAnswer.IsGenerationChanged || savedAnswer.Value is not { } savedReceipt)
                    {
                        SetGenerationChanged();
                        return AddAccountOutcome.GenerationChanged;
                    }

                    var addAnswer = await OwnerReads.AddAgentOnAccountAsync(
                        settings.Calls, targetServer, savedReceipt.Sha256, agentKey, accountId, role: "worker", cancel: token)
                        .ConfigureAwait(false);
                    if (addAnswer.IsGenerationChanged || addAnswer.Value is not { } created)
                    {
                        SetGenerationChanged();
                        return AddAccountOutcome.GenerationChanged;
                    }

                    lock (gate)
                    {
                        if (disposed) return AddAccountOutcome.RefusedHere;
                        receipt = created;
                        job = null;
                        if (otherKey is { } savedKey && savedKey.Provider == provider && savedKey.SecretReference == secretRef)
                            otherKey = savedKey with { AgentKey = agentKey };
                    }
                    NoteSpellingSafe(agentKey, agentSpelling);

                    // Spec 3.1 step 4: the grant requires the agent to exist in team.json on its server, so it runs
                    // right after AddAgentOnAccountAsync. A grant failure leaves the agent added so setup Try again
                    // can re-grant (matching AddAgentView.swift:300-306).
                    if (secretRef is not null && settings.GrantKey is { } grantKey)
                    {
                        var modelAccount = new ModelAccount(accountId, provider, provider.Kind(), secretRef, serverAddress);
                        var label = agentSpelling ?? (settings.Book?.Invoke() ?? AgentBook.Empty).Label(agentKey);
                        try
                        {
                            await grantKey(modelAccount, agentKey, label, token).ConfigureAwait(false);
                        }
                        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
                        {
                            throw;
                        }
                        catch (OperationCanceledException) when (IsDisposed)
                        {
                            return AddAccountOutcome.RefusedHere;
                        }
                        catch (Exception e) when (e is not OutOfMemoryException)
                        {
                            // Non-fatal: the agent's setup check reports no_key and Try again re-grants.
                        }
                    }

                    await RefreshSafeAsync(token).ConfigureAwait(false);
                    return AddAccountOutcome.Added;
                }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested)
                {
                    throw;
                }
                catch (OperationCanceledException) when (IsDisposed)
                {
                    return AddAccountOutcome.RefusedHere;
                }
                catch (HubException e) when (e.IsGenerationChanged)
                {
                    SetGenerationChanged();
                    return AddAccountOutcome.GenerationChanged;
                }
                catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
                {
                    if (refused is { Status: 409, Code: ManagerRename.TeamChanged } && attempt == 0) continue;
                    var words = RefusalWords(refused);
                    if (refused.IsOpenServer())
                    {
                        lock (gate)
                        {
                            if (!disposed)
                            {
                                if (given)
                                {
                                    LeaveOtherLocked();
                                    choice = null;
                                }
                                error = words;
                            }
                        }
                        return AddAccountOutcome.RefusedHere;
                    }
                    return AddAccountOutcome.RefusedOnPage(words);
                }
                catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or JsonException)
                {
                    return AddAccountOutcome.RefusedOnPage(NoAnswerLookAtServer);
                }
            }
            return AddAccountOutcome.RefusedHere;
        }
        finally
        {
            if (linked is not null) ExitOp(linked);
            if (startedBusy) EndBusy(publish: publishOnEnd);
        }
    }

    /// <summary>Retries the current failed install job on its server.</summary>
    public Task<bool> RetryAsync(CancellationToken cancel = default)
    {
        string? serverName;
        ServerJob? currentJob;
        lock (gate)
        {
            if (disposed || receipt is null || job is not { State: "failed" }) return Task.FromResult(false);
            serverName = receipt.Server;
            currentJob = job;
        }
        return RetryAsync(serverName, currentJob, cancel);
    }

    /// <summary>Retries a failed install job for the same agent and server (the Mac's <c>AddAgentModel.retry</c>),
    /// preserving the agent's role and re-granting its model account key via <see cref="AddAgentSettings.GrantKey"/>
    /// (wrapping <see cref="ModelKeyGrant.GiveAsync"/>) when retrying a key-provider install, or a
    /// <see cref="ModelProvider.Own"/> install ONLY when this form itself saved that exact key reference (never
    /// signing an unrestricted plain grant for a hub-named secret).</summary>
    public async Task<bool> RetryAsync(string serverName, ServerJob failedJob, CancellationToken cancel = default)
    {
        ArgumentNullException.ThrowIfNull(serverName);
        ArgumentNullException.ThrowIfNull(failedJob);
        if (failedJob.Agent is not { } agent) return false;

        CancellationTokenSource? linked = null;
        var startedBusy = false;
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return false;
            linked = EnterOpLocked(cancel);
            server = serverName;
            given = true;
            name = agent;
            if (failedJob.Runtime is { } jobRuntime) runtime = jobRuntime;
            receipt = null;
            job = null;
            error = null;
            generationChanged = false;
            busy = true;
            startedBusy = true;
        }

        try
        {
            try
            {
                Publish();
            }
            catch
            {
                RollbackBusyAfterPublishThrow();
                startedBusy = false;
                throw;
            }

            var token = linked!.Token;
            for (var attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    var teamAnswer = await OwnerReads.TeamAsync(settings.Calls, token).ConfigureAwait(false);
                    if (teamAnswer.IsGenerationChanged || teamAnswer.Value is not { } readTeam)
                    {
                        SetGenerationChanged();
                        return false;
                    }
                    var line = readTeam.LineOf(agent);
                    var agentRole = line?.Role == "lead" ? "lead" : "worker";
                    var accountId = line?.AccountId;
                    var modelAccount = readTeam.ModelAccountOf(agent);
                    var isAccount = accountId is not null && (failedJob.HasNoSignIn || modelAccount is not null);

                    OwnerAnswer<ServerAgentReceipt> addAnswer;
                    if (isAccount)
                    {
                        lock (gate)
                        {
                            if (disposed) return false;
                            team = readTeam;
                            role = agentRole;
                            if (modelAccount is not null)
                            {
                                choice = new AddAgentChoice.Account(modelAccount.Provider);
                                runtime = modelAccount.Provider.Runtime();
                            }
                        }
                        addAnswer = await OwnerReads.AddAgentOnAccountAsync(
                            settings.Calls, serverName, readTeam.Sha256, agent, accountId!, agentRole, cancel: token)
                            .ConfigureAwait(false);
                    }
                    else
                    {
                        var targetRuntime = failedJob.Runtime ?? line?.Placement?.Runtime;
                        if (targetRuntime is not ("claude" or "codex"))
                        {
                            SetError(NoAnswerTryAgain);
                            return false;
                        }
                        lock (gate)
                        {
                            if (disposed) return false;
                            team = readTeam;
                            role = agentRole;
                            runtime = targetRuntime;
                            choice = new AddAgentChoice.Plan(targetRuntime);
                        }
                        addAnswer = await OwnerReads.AddAgentAsync(
                            settings.Calls, serverName, readTeam.Sha256, agent, targetRuntime, agentRole,
                            reportsTo: null, cancel: token).ConfigureAwait(false);
                    }

                    if (addAnswer.IsGenerationChanged || addAnswer.Value is not { } created)
                    {
                        SetGenerationChanged();
                        return false;
                    }

                    bool canGrant;
                    lock (gate)
                    {
                        if (disposed) return false;
                        receipt = created;
                        job = null;
                        runtime = created.Runtime;
                        // Security invariant (GrantSigning.swift KeySource.namedByTheHub): never sign an unrestricted
                        // plain grant for a hub-named ModelProvider.Own secret; only key providers (site-bound
                        // model_grant) or an Own secret reference created by this form itself may be re-granted.
                        canGrant = isAccount && modelAccount is { Secret: not null } &&
                                   (modelAccount.Provider != ModelProvider.Own ||
                                    (otherKey is { Provider: ModelProvider.Own } savedOwn &&
                                     string.Equals(savedOwn.AgentKey, agent, StringComparison.Ordinal) &&
                                     string.Equals(savedOwn.SecretReference, modelAccount.Secret, StringComparison.Ordinal)));
                    }

                    if (canGrant && modelAccount is not null && settings.GrantKey is { } grantKey)
                    {
                        var label = (settings.Book?.Invoke() ?? AgentBook.Empty).Label(agent);
                        try
                        {
                            await grantKey(modelAccount, agent, label, token).ConfigureAwait(false);
                        }
                        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
                        {
                            throw;
                        }
                        catch (OperationCanceledException) when (IsDisposed)
                        {
                            return false;
                        }
                        catch (Exception e) when (e is not OutOfMemoryException)
                        {
                            // Non-fatal: the agent's setup check reports no_key and Try again re-grants.
                        }
                    }

                    await RefreshSafeAsync(token).ConfigureAwait(false);
                    return true;
                }
                catch (OperationCanceledException) when (cancel.IsCancellationRequested)
                {
                    throw;
                }
                catch (OperationCanceledException) when (IsDisposed)
                {
                    return false;
                }
                catch (HubException e) when (e.IsGenerationChanged)
                {
                    SetGenerationChanged();
                    return false;
                }
                catch (HubException refused) when (refused.Kind == HubErrorKind.Refusal)
                {
                    if (refused is { Status: 409, Code: ManagerRename.TeamChanged } && attempt == 0) continue;
                    SetError(RefusalWords(refused));
                    return false;
                }
                catch (Exception e) when (e is HubException or InvalidOperationException or ArgumentException or JsonException)
                {
                    SetError(NoAnswerTryAgain);
                    return false;
                }
            }
            return false;
        }
        finally
        {
            if (linked is not null) ExitOp(linked);
            if (startedBusy) EndBusy();
        }
    }

    /// <summary>Polls <c>GET /ui/servers</c> every 2 seconds until the current install job finishes (the Mac's
    /// <c>AddAgentModel.watchJob</c>), then refreshes the owner's store.</summary>
    public async Task WatchJobAsync(CancellationToken cancel = default)
    {
        CancellationTokenSource? linked;
        lock (gate)
        {
            if (disposed || receipt is null) return;
            linked = EnterOpLocked(cancel);
        }
        try
        {
            var token = linked.Token;
            while (!token.IsCancellationRequested)
            {
                var readServers = await ReadServersSafeAsync(token).ConfigureAwait(false);
                var finished = false;
                var hasReceipt = false;
                lock (gate)
                {
                    if (disposed) return;
                    hasReceipt = receipt is not null;
                    if (readServers is not null)
                    {
                        servers = readServers;
                        FollowLocked();
                    }
                    finished = job is { IsOpen: false };
                }
                Publish();
                if (!hasReceipt) return;
                if (finished)
                {
                    await RefreshSafeAsync(token).ConfigureAwait(false);
                    return;
                }
                await settings.Pause(TimeSpan.FromSeconds(2), token).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            throw;
        }
        catch (OperationCanceledException) when (IsDisposed)
        {
            // Disposed while watching: exit cleanly.
        }
        finally
        {
            ExitOp(linked);
        }
    }

    // ---------------------------------------------------------------- internal helpers

    private void OpenOtherPage(OtherModelsPage page)
    {
        lock (gate)
        {
            if (disposed || PressGoesLocked()) return;
            otherPages.Add(page);
            otherLine = null;
            modelCheck = null;
        }
        Publish();
    }

    private void OpenKeyLocked(ModelProvider provider)
    {
        var differentProvider = otherKey is null || otherKey.Provider != provider;
        if (differentProvider || otherKey!.SecretReference is null)
            otherKey = new SavedKeyState(provider, provider.Variable(KeyLocked(), TakenVariablesLocked()), null);
        if (differentProvider && provider != ModelProvider.Own)
            modelName = "";
        otherPages.Add(OtherModelsPage.Key(provider));
        otherLine = null;
        modelCheck = null;
    }

    private void AdvanceAfterKeyLocked(ModelProvider provider)
    {
        if (provider.SellsManyMakers() && (otherPages.Count == 0 || otherPages[^1] != OtherModelsPage.Model(provider)))
        {
            otherPages.Add(OtherModelsPage.Model(provider));
            modelCheck = null;
        }
        else
        {
            choice = new AddAgentChoice.Account(provider);
            error = null;
        }
    }

    private void UnchooseLocked()
    {
        choice = null;
        error = null;
        if (!given) server = null;
    }

    private void ResetLocked()
    {
        if (!RunningLocked() && !PressGoesLocked()) ForgetLocked();
    }

    private void ForgetLocked()
    {
        press = AddAgentPress.None;
        receipt = null;
        job = null;
        error = null;
        generationChanged = false;
        name = "";
        server = null;
        given = false;
        choice = null;
        startsOn = null;
        role = "worker";
        reportsTo = null;
        LeaveOtherLocked();
    }

    private void LeaveOtherLocked()
    {
        otherPages.Clear();
        otherKey = null;
        otherAccount = null;
        address = "";
        checkedAddress = null;
        modelName = "";
        otherLine = null;
        modelCheck = null;
    }

    private void SuggestNameLocked(IReadOnlyCollection<string>? extraTaken)
    {
        var taken = new HashSet<string>(StringComparer.Ordinal);
        if (team is not null)
        {
            foreach (var line in team.Lines) taken.Add(line.Agent);
        }
        if (settings.ListedAgents?.Invoke() is { } listed)
        {
            foreach (var item in listed) taken.Add(item);
        }
        if (extraTaken is not null)
        {
            foreach (var item in extraTaken) taken.Add(item);
        }
        name = AgentBook.Capitalized(FreeName(taken));
    }

    private void FollowLocked()
    {
        if (receipt is not { } current) return;
        var found = servers?.Servers.FirstOrDefault(s => s.Name == current.Server)?.Job;
        if (found is not null && found.Id == current.Job) job = found;
    }

    private bool RunningLocked() => receipt is not null && (job is null || job.IsOpen);
    private bool PressGoesLocked() => busy || press.Kind == AddAgentPressKind.Adding;
    private string KeyLocked() => NormalizeKey(name);
    private ServerEntry? SelectedLocked() => server is null ? null : servers?.Servers.FirstOrDefault(s => s.Name == server);

    private IReadOnlyList<string> FeaturesLocked() => settings.Features?.Invoke() ?? DefaultFeatures;
    private string? SpellingLocked(string agentKey) =>
        AgentBook.Spelling(name, agentKey, served: FeaturesLocked().Contains(AgentBook.SpellingFeature));

    private IReadOnlyCollection<string> ExistingAgentsLocked()
    {
        if (team is not null) return team.Lines.Select(l => l.Agent).ToList();
        return settings.ListedAgents?.Invoke() ?? [];
    }

    private string? ProblemLocked() => ServerRules.AgentProblem(KeyLocked(), SelectedLocked(), ExistingAgentsLocked());

    private IReadOnlySet<string> TakenVariablesLocked() =>
        settings.TakenKeyVariables?.Invoke() ?? (IReadOnlySet<string>)new HashSet<string>(StringComparer.Ordinal);

    private static HashSet<string> AccountKeysOf(TeamReading snapshot)
    {
        var keys = new HashSet<string>(StringComparer.Ordinal);
        if (snapshot.Accounts is { ValueKind: JsonValueKind.Object } accounts)
        {
            foreach (var prop in accounts.EnumerateObject()) keys.Add(prop.Name);
        }
        return keys;
    }

    private static string RefusalWords(HubException refused) =>
        refused.AccountRefusalWords() ?? refused.HubWords ?? refused.Message;

    private CancellationTokenSource EnterOpLocked(CancellationToken cancel)
    {
        var linked = CancellationTokenSource.CreateLinkedTokenSource(cancel, lifetime.Token);
        inFlightOps++;
        return linked;
    }

    private void ExitOp(CancellationTokenSource linked)
    {
        linked.Dispose();
        var shouldDisposeLifetime = false;
        lock (gate)
        {
            inFlightOps--;
            if (disposed && inFlightOps == 0 && !lifetimeDisposed)
            {
                lifetimeDisposed = true;
                shouldDisposeLifetime = true;
            }
        }
        if (shouldDisposeLifetime) lifetime.Dispose();
    }

    private void SetError(string words)
    {
        lock (gate)
        {
            if (!disposed) error = words;
        }
    }

    private void SetGenerationChanged()
    {
        lock (gate)
        {
            if (!disposed) generationChanged = true;
        }
    }

    private void RollbackBusyAfterPublishThrow()
    {
        lock (gate)
        {
            busy = false;
            view = BuildViewLocked();
        }
    }

    private void EndBusy(bool publish = true)
    {
        lock (gate)
        {
            if (disposed) return;
            busy = false;
            view = BuildViewLocked();
        }
        if (publish) Publish();
    }

    private void Publish()
    {
        lock (notifyGate)
        {
            AddAgentView snapshot;
            lock (gate)
            {
                if (disposed) return;
                snapshot = view = BuildViewLocked();
            }
            Changed?.Invoke(this, snapshot);
        }
    }

    private async Task<ServerList?> ReadServersSafeAsync(CancellationToken token)
    {
        try
        {
            return (await OwnerReads.ServersAsync(settings.Calls, token).ConfigureAwait(false)).Value;
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception e) when (e is HubException or InvalidOperationException or JsonException)
        {
            return null;
        }
    }

    private async Task<TeamReading?> ReadTeamSafeAsync(CancellationToken token)
    {
        try
        {
            return (await OwnerReads.TeamAsync(settings.Calls, token).ConfigureAwait(false)).Value;
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception e) when (e is HubException or InvalidOperationException or JsonException)
        {
            return null;
        }
    }

    private void NoteSpellingSafe(string agentKey, string? agentSpelling)
    {
        if (agentSpelling is null || settings.NoteSpelling is not { } note) return;
        try
        {
            note(agentKey, agentSpelling);
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            // Agent is already registered; a spelling-note failure never hides its receipt or skips GrantKey/Refresh.
        }
    }

    private async Task RefreshSafeAsync(CancellationToken token)
    {
        if (settings.Refresh is not { } refresh) return;
        try
        {
            await refresh().ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (token.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            // Agent is already registered; refresh failure never hides its receipt.
        }
    }

    private AddAgentView BuildViewLocked()
    {
        var features = FeaturesLocked();
        var agentKey = KeyLocked();
        var existing = ExistingAgentsLocked();
        var selected = SelectedLocked();
        var open = (servers?.Available ?? [])
            .Select((entry, index) => (Entry: entry, Index: index))
            .OrderBy(item => item.Entry.Agents.Count)
            .ThenBy(item => item.Index)
            .Select(item => item.Entry)
            .ToList();
        var onAccount = choice is AddAgentChoice.Account;
        var alone = choice is AddAgentChoice.Account { Provider: ModelProvider.Own } &&
                    !(otherKey is { Provider: ModelProvider.Own, SecretReference: not null });
        var offered = ServerRules.Offered(open, onAccount: onAccount, alone: alone);
        var handingOff = press.IsHandingOff;
        var mode = ModeLocked(features, handingOff);
        var progress = BuildJobProgressLocked();

        return new AddAgentView
        {
            Mode = mode,
            Name = name,
            Key = agentKey,
            Spelling = SpellingLocked(agentKey),
            NameProblem = ServerRules.AgentNameProblem(agentKey, existing),
            Problem = ServerRules.AgentProblem(agentKey, selected, existing),
            Choice = choice,
            Runtime = runtime,
            Role = role,
            ReportsTo = reportsTo,
            Server = server,
            Given = given,
            StartsOn = startsOn,
            OnAccount = onAccount,
            Alone = alone,
            OffersOtherModels = (!given || selected?.TakesModelAccounts == true) && features.Contains(ModelProviders.Feature),
            CanWrite = settings.CanWrite?.Invoke() != false,
            Selected = selected,
            OpenServers = open,
            OfferedServers = offered,
            Servers = servers,
            Team = team,
            Receipt = receipt,
            Job = job,
            JobProgress = progress,
            Running = RunningLocked(),
            Busy = busy,
            CheckingModel = modelCheck is not null,
            HandingOff = handingOff,
            Press = press,
            Error = error,
            GenerationChanged = generationChanged,
            OtherPage = otherPages.Count > 0 ? otherPages[^1] : null,
            OtherPages = otherPages.ToList(),
            KeyVariable = otherKey?.Variable,
            SavedKeyProvider = otherKey?.SecretReference is not null ? otherKey.Provider : null,
            HasSavedKey = otherKey?.SecretReference is not null,
            Address = address,
            CheckedAddress = checkedAddress,
            ModelName = modelName,
            OtherLine = otherLine,
            IsDisposed = disposed,
        };
    }

    private AddAgentMode ModeLocked(IReadOnlyList<string> features, bool handingOff)
    {
        if (!features.Contains(ServerRules.Feature)) return AddAgentMode.Unsupported;
        if (receipt is not null && !handingOff) return AddAgentMode.Progress;
        if (choice is null && otherPages.Count > 0) return AddAgentMode.OtherModels;
        if (busy || handingOff) return AddAgentMode.Adding;
        return choice is null ? AddAgentMode.Naming : AddAgentMode.Servers;
    }

    private AddAgentJobProgress? BuildJobProgressLocked()
    {
        if (receipt is null || job is null) return null;
        var book = settings.Book?.Invoke() ?? AgentBook.Empty;
        var onMac = servers?.Servers.FirstOrDefault(s => s.Name == receipt.Server)?.IsMac == true;
        var providerWords = job.ProviderLabelText is { } label
            ? ServerRules.ProviderLabel(label)
            : ServerRules.ProviderName(job.Runtime ?? "");
        var agentLabel = job.Agent is not null ? book.Label(job.Agent) : "The agent";
        var serverName = receipt.Server;
        string title;
        if (job.Kind == "prepare")
        {
            title = job.State == "done" ? $"{providerWords} is ready on {serverName}"
                : job.State == "failed" ? $"The preparation of {providerWords} stopped"
                : $"Preparing {providerWords} on {serverName}";
        }
        else if (job.Kind == "remove")
        {
            title = job.State == "done" ? $"{agentLabel} is removed from {serverName}"
                : job.State == "failed" ? $"The removal of {agentLabel} stopped"
                : $"Removing {agentLabel} from {serverName}";
        }
        else
        {
            title = job.State == "done" ? $"{agentLabel} is installed on {serverName}"
                : job.State == "failed" ? $"The install of {agentLabel} stopped"
                : $"Installing {agentLabel} on {serverName}";
        }
        return new AddAgentJobProgress(
            Title: title,
            Words: ServerRules.JobWords(job, book),
            ProviderWords: providerWords,
            Steps: ServerRules.Steps(job, onMac),
            CurrentStep: job.Step,
            State: job.State,
            IsOpen: job.IsOpen,
            CanRetry: job.State == "failed",
            IsDone: job.State == "done");
    }

    /// <summary>Adapts <see cref="OwnerReads.ICalls"/> to <see cref="IModelAccountsCalls"/> so
    /// <see cref="ModelAccountsClient"/> runs cleanly over the same hub calls without extra wiring.</summary>
    private sealed class OwnerAccountsCalls(OwnerReads.ICalls inner) : IModelAccountsCalls
    {
        public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
            string route,
            TBody body,
            JsonTypeInfo<TBody> bodyType,
            JsonTypeInfo<TAnswer> answerType,
            Guid? requestId,
            CancellationToken cancel) where TAnswer : class =>
            inner.PostAsync(route, body, bodyType, answerType, requestId, cancel);
    }
}
