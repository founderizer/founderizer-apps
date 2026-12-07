using System;
using System.Linq;
using System.Text.Json.Serialization;
using System.Text.Json.Serialization.Metadata;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;

namespace Founderizer.Owner.Agents;

/// <summary>The metadata-only JSON context for <c>POST /ui/team/accounts</c> (zero reflection). Omits null optional
/// fields when writing so the hub receives only the fields of each account shape.</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(SaveAccountAsk))]
[JsonSerializable(typeof(DeleteAccountAsk))]
[JsonSerializable(typeof(ModelAccountReceipt))]
internal sealed partial class ModelAccountsJson : JsonSerializerContext;

internal sealed record SaveAccountAsk(
    string BaseSha256,
    string Account,
    string Provider,
    string Title,
    string? Kind = null,
    string? Secret = null,
    string? Address = null,
    string? Model = null);

internal sealed record DeleteAccountAsk(
    string BaseSha256,
    string Account,
    bool Delete);

/// <summary>An account entry to create or replace via <c>POST /ui/team/accounts</c> (owner API 1.6 and 1.165; the Mac's
/// <c>TeamAccount</c>). An entry with <see cref="Kind"/> <c>"key"</c> or <c>"server"</c> is an agent's AI on an API key
/// or on the owner's own model server; an entry with null <see cref="Kind"/> is a plain owner label of a paid plan.</summary>
public sealed record ModelAccountWrite(
    string Provider,
    string Title,
    string? Kind = null,
    string? Secret = null,
    string? Address = null,
    string? Model = null)
{
    /// <summary>Builds a key-account entry (<c>kind: "key"</c>) for one of the key providers (not
    /// <see cref="ModelProvider.Own"/>).</summary>
    public static ModelAccountWrite ForKey(ModelProvider provider, string secret, string? model = null, string? title = null) =>
        new(provider.Raw(), title ?? provider.Title(), "key", secret, null, model);

    /// <summary>Builds a model-server entry (<c>kind: "server"</c>, <c>provider: "own"</c>) for the owner's own model
    /// server.</summary>
    public static ModelAccountWrite ForServer(string address, string? secret = null, string? model = null, string? title = null) =>
        new(ModelProvider.Own.Raw(), title ?? ModelProvider.Own.Title(), "server", secret, address, model);

    /// <summary>Builds a model-account entry from <paramref name="provider"/> with its canonical <c>provider</c>,
    /// <c>kind</c>, and default <c>title</c> (matching the Mac's <c>AddAgentModel.start</c>).</summary>
    public static ModelAccountWrite ForProvider(ModelProvider provider, string? secret = null, string? address = null,
                                                string? model = null, string? title = null) =>
        new(provider.Raw(), title ?? provider.Title(), provider.Kind(), secret, address, model);

    /// <summary>Builds a plain owner label entry (no <c>kind</c>) for a paid-plan account.</summary>
    public static ModelAccountWrite ForLabel(string provider, string title) =>
        new(provider, title);
}

/// <summary>The receipt of <c>POST /ui/team/accounts</c> (owner API 1.6 and 1.165; the Mac's <c>ModelAccountReceipt</c>
/// and <c>ControlReceipt</c> for <c>teamAccount</c>).</summary>
public sealed record ModelAccountReceipt(
    bool Ok,
    string RequestId,
    string Account,
    string Revision,
    string Sha256,
    bool Changed,
    bool Deleted,
    bool? Replayed = null);

/// <summary>The owner write call that <see cref="ModelAccountsClient"/> needs: the store in the app
/// (<see cref="StoreModelAccountsCalls"/>), and a stand-in in tests.</summary>
public interface IModelAccountsCalls
{
    Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
        string route,
        TBody body,
        JsonTypeInfo<TBody> bodyType,
        JsonTypeInfo<TAnswer> answerType,
        Guid? requestId,
        CancellationToken cancel) where TAnswer : class;
}

/// <summary>An <see cref="OwnerStore"/>'s owner write calls for <see cref="ModelAccountsClient"/>.</summary>
public sealed class StoreModelAccountsCalls(OwnerStore store) : IModelAccountsCalls
{
    private readonly OwnerStore store = store ?? throw new ArgumentNullException(nameof(store));

    public Task<OwnerAnswer<TAnswer>> PostAsync<TBody, TAnswer>(
        string route,
        TBody body,
        JsonTypeInfo<TBody> bodyType,
        JsonTypeInfo<TAnswer> answerType,
        Guid? requestId,
        CancellationToken cancel) where TAnswer : class =>
        store.OwnerPostAsync(route, body, bodyType, answerType, requestId, cancel);
}

/// <summary>**<c>POST /ui/team/accounts</c>** (owner API 1.6 and 1.165; the Mac's <c>HubClient.saveModelAccount</c> and
/// <c>teamAccount</c>): creates, replaces, or deletes one entry of team.json <c>accounts</c> against the team.json
/// SHA-256 that the app read. Maps hub generation changes to <see cref="OwnerAnswer{T}.IsGenerationChanged"/> and lets
/// every other hub refusal propagate as <see cref="HubException"/> with its <see cref="HubException.Code"/> and
/// <see cref="HubException.HubWords"/> intact.</summary>
public sealed partial class ModelAccountsClient(IModelAccountsCalls calls)
{
    /// <summary>The hub route (<c>"ui/team/accounts"</c>).</summary>
    public const string Route = HubWireRoutes.SaveAccount;

    private const string WriteName = "POST /ui/team/accounts";
    private readonly IModelAccountsCalls calls = calls ?? throw new ArgumentNullException(nameof(calls));

    /// <summary>Creates a client backed by <paramref name="store"/>.</summary>
    public ModelAccountsClient(OwnerStore store) : this(new StoreModelAccountsCalls(store)) { }

    /// <summary>True when <paramref name="id"/> matches team.json's account ID shape (<c>^[a-z][a-z0-9-]{1,30}$</c>).</summary>
    public static bool IsAccountId(string? id) => id is not null && AccountIdShape().IsMatch(id);

    /// <summary>True when <paramref name="provider"/> matches the hub's provider tag shape (<c>^[a-z0-9-]{1,30}$</c>).</summary>
    public static bool IsProviderTag(string? provider) => provider is not null && ProviderTagShape().IsMatch(provider);

    /// <summary>True when <paramref name="model"/> matches the hub's model name shape
    /// (<c>^[A-Za-z0-9._:/\[\]-]{1,120}$</c>).</summary>
    public static bool IsModelName(string? model) => model is not null && ModelNameShape().IsMatch(model);

    /// <summary>Creates or replaces account <paramref name="accountId"/> against <paramref name="baseSha256"/>.</summary>
    public async Task<OwnerAnswer<ModelAccountReceipt>> SaveAsync(
        string baseSha256,
        string accountId,
        ModelAccountWrite entry,
        Guid? requestId = null,
        CancellationToken cancel = default)
    {
        ArgumentNullException.ThrowIfNull(entry);
        var ask = ValidatedSave(baseSha256, accountId, entry);
        var id = requestId ?? Guid.NewGuid();
        OwnerAnswer<ModelAccountReceipt> answer;
        try
        {
            answer = await calls.PostAsync(
                Route, ask, ModelAccountsJson.Default.SaveAccountAsk, ModelAccountsJson.Default.ModelAccountReceipt,
                id, cancel).ConfigureAwait(false);
        }
        catch (HubException e) when (e.IsGenerationChanged)
        {
            return OwnerAnswer<ModelAccountReceipt>.GenerationChanged;
        }
        if (answer.Value is { } receipt && !IsReceiptValid(receipt, id, accountId, expectedDeleted: false))
            throw HubException.InvalidResponse(WriteName, "the answer is not the account save receipt of this request");
        return answer;
    }

    /// <summary>Deletes account <paramref name="accountId"/> against <paramref name="baseSha256"/>.</summary>
    public async Task<OwnerAnswer<ModelAccountReceipt>> DeleteAsync(
        string baseSha256,
        string accountId,
        Guid? requestId = null,
        CancellationToken cancel = default)
    {
        if (baseSha256 is null || !ShaShape().IsMatch(baseSha256))
            throw new ArgumentException("base_sha256 must be 64 lowercase hex characters", nameof(baseSha256));
        if (!IsAccountId(accountId))
            throw new ArgumentException("account must be 2 to 31 characters a-z 0-9 - starting with a letter", nameof(accountId));
        var id = requestId ?? Guid.NewGuid();
        OwnerAnswer<ModelAccountReceipt> answer;
        try
        {
            answer = await calls.PostAsync(
                Route, new DeleteAccountAsk(baseSha256, accountId, true), ModelAccountsJson.Default.DeleteAccountAsk,
                ModelAccountsJson.Default.ModelAccountReceipt, id, cancel).ConfigureAwait(false);
        }
        catch (HubException e) when (e.IsGenerationChanged)
        {
            return OwnerAnswer<ModelAccountReceipt>.GenerationChanged;
        }
        if (answer.Value is { } receipt && !IsReceiptValid(receipt, id, accountId, expectedDeleted: true))
            throw HubException.InvalidResponse(WriteName, "the answer is not the account delete receipt of this request");
        return answer;
    }

    private static SaveAccountAsk ValidatedSave(string baseSha256, string accountId, ModelAccountWrite entry)
    {
        if (baseSha256 is null || !ShaShape().IsMatch(baseSha256))
            throw new ArgumentException("base_sha256 must be 64 lowercase hex characters", nameof(baseSha256));
        if (!IsAccountId(accountId))
            throw new ArgumentException("account must be 2 to 31 characters a-z 0-9 - starting with a letter", nameof(accountId));
        if (!IsProviderTag(entry.Provider))
            throw new ArgumentException("provider must be 1 to 30 characters a-z 0-9 -", nameof(entry));
        if (entry.Title is null || entry.Title.Length > 60 || entry.Title.Any(FoundationText.IsNewline))
            throw new ArgumentException("title must be one line of at most 60 characters", nameof(entry));

        if (entry.Kind is null)
        {
            if (entry.Secret is not null || entry.Address is not null || entry.Model is not null)
                throw new ArgumentException("secret, address and model are only for an account with a kind", nameof(entry));
            return new SaveAccountAsk(baseSha256, accountId, entry.Provider, entry.Title);
        }

        if (entry.Kind == "key")
        {
            if (ModelProviders.Of(entry.Provider) is not { } provider || provider == ModelProvider.Own)
                throw new ArgumentException("a key account must use a known key provider", nameof(entry));
            if (entry.Address is not null)
                throw new ArgumentException("only a model server account has an address", nameof(entry));
            if (!VaultIds.IsReference(entry.Secret))
                throw new ArgumentException("a key account requires a bws://<uuid> secret reference", nameof(entry));
            if (provider.SellsManyMakers() && entry.Model is null)
                throw new ArgumentException("a seller of several makers requires a model", nameof(entry));
            if (entry.Model is not null)
                ValidateModel(entry.Model, provider.Prefix(), nameof(entry));
            return new SaveAccountAsk(baseSha256, accountId, entry.Provider, entry.Title, "key", entry.Secret, null, entry.Model);
        }

        if (entry.Kind == "server")
        {
            if (entry.Provider != ModelProvider.Own.Raw())
                throw new ArgumentException("the provider of a model server must be \"own\"", nameof(entry));
            if (entry.Address is null)
                throw new ArgumentException("a model server account requires an address", nameof(entry));
            var checkedAddress = ModelServerAddress.Check(entry.Address);
            if (!checkedAddress.IsSuccess || checkedAddress.Address is not { } normalizedAddress)
                throw new ArgumentException(checkedAddress.Refusal?.Words ?? "invalid model server address", nameof(entry));
            if (entry.Secret is not null)
            {
                if (!VaultIds.IsReference(entry.Secret))
                    throw new ArgumentException("secret must be a bws://<uuid> reference", nameof(entry));
            }
            else if (ModelServerAddress.Host(normalizedAddress) is not { } host || !ModelServerAddress.IsLoopback(host))
            {
                throw new ArgumentException("a model server without a key must be on a loopback address", nameof(entry));
            }
            if (entry.Model is not null)
                ValidateModel(entry.Model, ModelProvider.Own.Prefix(), nameof(entry));
            return new SaveAccountAsk(baseSha256, accountId, entry.Provider, entry.Title, "server", entry.Secret, normalizedAddress, entry.Model);
        }

        throw new ArgumentException("kind must be \"key\", \"server\", or null", nameof(entry));
    }

    private static void ValidateModel(string model, string? prefix, string paramName)
    {
        if (!IsModelName(model))
            throw new ArgumentException("model must be 1 to 120 characters of A-Z a-z 0-9 . _ : / - [ ]", paramName);
        if (prefix is not null && !(model.StartsWith(prefix + "/", StringComparison.Ordinal) && model.Length > prefix.Length + 1))
            throw new ArgumentException($"model must start with {prefix}/ followed by a model name", paramName);
    }

    private static bool IsReceiptValid(ModelAccountReceipt receipt, Guid requestId, string accountId, bool expectedDeleted) =>
        receipt.Ok &&
        string.Equals(receipt.RequestId, requestId.ToString("D"), StringComparison.OrdinalIgnoreCase) &&
        string.Equals(receipt.Account, accountId, StringComparison.Ordinal) &&
        receipt.Deleted == expectedDeleted &&
        receipt.Sha256 is not null && ShaShape().IsMatch(receipt.Sha256) &&
        receipt.Revision is not null && RevisionShape().IsMatch(receipt.Revision);

    [GeneratedRegex(@"\A[a-f0-9]{64}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ShaShape();

    [GeneratedRegex(@"\A[a-f0-9]{40}\z", RegexOptions.CultureInvariant)]
    private static partial Regex RevisionShape();

    [GeneratedRegex(@"\A[a-z][a-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex AccountIdShape();

    [GeneratedRegex(@"\A[a-z0-9-]{1,30}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ProviderTagShape();

    [GeneratedRegex(@"\A[A-Za-z0-9._:/\[\]-]{1,120}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ModelNameShape();
}
