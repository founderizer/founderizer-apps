using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Text.Json.Serialization.Metadata;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Vault;

namespace Founderizer.Windows.Fleet;

/// <summary>**The key card in the sample fleet, for the pictures only** (PC piece U5d): FOUNDERIZER_SAMPLE_STATE names a
/// state of the key card, the sample adds the manager's key request of that state, and its forms take calls that answer
/// from the sample's own vault: a central vault whose key this PC pinned, a list of secrets, and writes that are taken.
/// Nothing leaves the PC. A state of a save (the ring, the check, a step that failed) types an example key and presses
/// Save by itself once the form has read its vault. The words of the request are the Mac's sample request
/// ("Enter the API key EXAMPLE_REPORT_READ_KEY"), so that each picture stands beside the Mac's card of the same state.
///
/// The states: <c>key</c> (a key whose site the request names: Variable name and Key), <c>key-no-site</c> (and Service
/// address), <c>key-note</c> (a request with a note, which Details open as its Note row), <c>key-two-logins</c> (two login
/// requests, for a view that shows another form and comes back), <c>key-login</c> (User name and Password), <c>key-long</c> (a long variable name, which puts the rows under
/// their titles in a narrow window), <c>key-access</c> and <c>key-access-open</c> (Who can use it, closed and open),
/// <c>key-fits</c> (In the vault already), <c>key-replace</c> (a new value of a key of the list), <c>key-novault</c> (Founderizer Vault does not answer), <c>key-clarify</c>
/// (Needs clarification with his words), <c>key-saving</c> (the ring), <c>key-saved</c> (the check), <c>key-failed</c> (a
/// step that failed, with Try again and Done), <c>key-answered</c> (the folded card of a request that a saved key
/// answered) and <c>key-hold</c> (a key in the chat's box: its hold with "Save it as a secret").</summary>
public sealed partial class SampleSource : IKeyForms
{
    private const long KeyNeed = 7;
    private const string KeyVariable = "EXAMPLE_REPORT_READ_KEY", LongVariable = "EXAMPLE_REPORTS_APP_TICKET_REPORT_READ_KEY";
    private const string SampleFleetId = "0123456789abcdef";
    /// <summary>The example key that a state of a save types: no real key's shape of a provider.</summary>
    private const string ExampleKey = "example-report-key-0123456789";
    /// <summary>The sample vault's key: one of the vault vectors' fixed recipients (<c>app/vectors/vault-seal.json</c>).</summary>
    private const string SampleVaultKey = "age194arjh9lqnf08ndstx4rk5td4vvuya9wtn79dyaueter3xdmqujqkvcnz3";

    private KeyFormShelf? keyShelf;
    private readonly KeyClarifyDrafts keyDrafts = new();
    private SoftwareOwnerKey? sampleOwnerKey;

    private bool KeyPicture => pictureState?.StartsWith("key", StringComparison.Ordinal) == true;

    public KeyFormShelf Shelf
    {
        get
        {
            if (keyShelf is not null) return keyShelf;
            keyShelf = new KeyFormShelf();
            keyShelf.Made += hold =>
            {
                if (pictureState == "key-access-open") hold.State.Managing = true;
            };
            if (pictureState == "key-clarify" && State.Hub is { } hub)
                keyDrafts.Keep(hub, State.Fleet?.Db, KeyNeed, "Which report is it for? The ticket report or the sales report?", holdsKey: false);
            return keyShelf;
        }
    }

    public KeyClarifyDrafts Drafts => keyDrafts;

    /// <summary>The sample fleet gives no grant (PC piece U5f): its agents have no setup of a key.</summary>
    public Task<bool> GrantReadAsync(Founderizer.Owner.Reads.ModelAccount account, string agent, CancellationToken cancel = default) =>
        Task.FromResult(false);

    /// <summary>A form of the sample's vault. A state of a save presses Save by itself once the form has read the vault.</summary>
    public SecretForm? Make(SecretPreset preset)
    {
        if (!SecretForm.IsOffered(State.Fleet?.UiFeatures ?? [])) return null;
        var calls = new SampleVault(this, pictureState ?? "");
        sampleOwnerKey ??= SoftwareOwnerKey.Create();
        var key = sampleOwnerKey;
        var form = new SecretForm(preset, calls, new SamplePins(pictureState == "key-novault"),
                                  new VaultSigning(calls, fleet => fleet == SampleFleetId ? key : null, new SampleClock()),
                                  KeyInText.Contains, name => State.Names.Label(name), (_, _) => Task.FromResult(true));
        if (pictureState is "key-saving" or "key-saved" or "key-failed" && preset.Need is not null) _ = SaveByItselfAsync(form);
        return form;
    }

    private static async Task SaveByItselfAsync(SecretForm form)
    {
        await form.StartAsync();
        form.Edit(login => login.Password = ExampleKey);
        await form.SaveAsync();
    }

    /// <summary>The key request of the state, in the hub's answer to GET /ui/mobile, with the features of the key card.</summary>
    private void KeyPictureMobile(JsonObject mobile)
    {
        if (!KeyPicture) return;
        var features = mobile["ui_features"]!.AsArray();
        foreach (var feature in new[] { "central_vault", "secret_clarify", "secret_notes", "secret_replace", "key_table" })
            features.Add((JsonNode)feature);
        var needs = mobile["needs"]!.AsArray();
        needs.Clear();
        if (pictureState == "key-hold")
        {
            drafts = drafts.SetItem("manager", "The report key is sk-proj-EXAMPLEexampleEXAMPLE0123456789ab, use it for the checks.");
            return;
        }
        var secret = new JsonObject { ["kind"] = "api_key", ["env"] = pictureState == "key-long" ? LongVariable : KeyVariable };
        string title = "Enter the API key " + (string)secret["env"]!;
        switch (pictureState)
        {
            case "key-login" or "key-two-logins":
                secret = new JsonObject { ["kind"] = "login", ["site"] = "https://shop.example.com/login" };
                title = "Sign in to the example shop";
                break;
            case "key-no-site":
                break;
            case "key-note":
                // a request with a note: Details open its Note row (the lane's case of a set of rows that changes while the
                // key is half typed, the readers of U5d)
                secret["site"] = "https://reports.example.com";
                secret["note"] = "Read only, for the ticket report.";
                break;
            case "key-replace":
                // a new value of a key of the list: its Key field alone and Replace (the Mac's replace card)
                secret["replaces"] = "bws://00000003-0000-4000-8000-000000000003";
                title = "New value for " + KeyVariable;
                break;
            default:
                secret["site"] = "https://reports.example.com";
                break;
        }
        secret["give"] = pictureState is "key-access" or "key-access-open"
            ? new JsonObject { ["wren"] = "use", ["theo"] = "read", ["pax"] = "use" }
            : new JsonObject { ["wren"] = "use" };
        var need = new JsonObject
        {
            ["id"] = KeyNeed, ["by"] = "manager", ["kind"] = "secret", ["title"] = title,
            ["why"] = pictureState == "key-login" ? "So Customer Support can read the orders of the example shop." : "So the reports app can read the ticket report.",
            ["todo"] = "Open this request in Founderizer on your Mac and type it into its secure form: it goes straight into the vault, and no agent sees it. Never type the key or the password in a message.",
            ["details"] = pictureState == "key-login" ? null
                : "1. Paste the same value that the report's checks use.\n2. If you no longer have that value, make a new random one, paste it here, and also replace it where the checks read it, so both places hold the same key.",
            ["raised"] = now - 120, ["options"] = new JsonArray(), ["multi"] = false, ["talk"] = new JsonArray(), ["clarify"] = false,
            ["secret"] = secret,
        };
        if (pictureState == "key-answered")
        {
            secret["saved"] = "bws://00000007-0000-4000-8000-000000000007";
            need["answer"] = "Saved as bws://00000007-0000-4000-8000-000000000007";
            need["answered"] = now - 30;
            need["answered_by"] = "owner";
            mobile["answered_needs"]!.AsArray().Add(need);
            return;
        }
        needs.Add(need);
        if (pictureState == "key-two-logins")
        {
            // a second login request on Needs you: the lane's case of a view that shows another form and comes back
            var other = need.DeepClone().AsObject();
            other["id"] = KeyNeed + 1;
            other["title"] = "Sign in to the example blog";
            other["raised"] = now - 300;
            other["secret"]!["site"] = "https://blog.example.com/login";
            needs.Add(other);
        }
    }

    /// <summary>The central vault's key as this PC pinned it: the sample vault's, or none (Founderizer Vault does not answer).</summary>
    private sealed class SamplePins(bool none) : ICentralVaultPins
    {
        public string? Recipient(Uri hub, string fleet) => none ? null : SampleVaultKey;
        public string? Pin(string recipient, Uri hub, string fleet, bool setUp) => throw new InvalidOperationException("the sample pins nothing");
    }

    /// <summary>The clock of the owner's signatures, in memory.</summary>
    private sealed class SampleClock : IGrantClockRecord
    {
        private readonly Dictionary<string, long> kept = [];
        public long? Last(string fleet) => kept.TryGetValue(fleet, out var at) ? at : null;
        public void Keep(string fleet, long at) => kept[fleet] = at;
    }

    /// <summary>The sample's hub for the vault's routes: it answers from the sample's own vault and takes each write. In
    /// <c>key-saving</c> the sealed copy's intake never answers (the ring), and in <c>key-failed</c> the grant is refused
    /// (a step that failed).</summary>
    private sealed class SampleVault(SampleSource source, string state) : IVaultCalls
    {
        public Uri? Hub => source.State.Hub;
        public string? Database => source.State.Fleet?.Db;
        public bool WritesNow => true;
        public IReadOnlyList<string> Features => source.State.Fleet?.UiFeatures ?? [];
        public IReadOnlyList<OwnerNeed> Needs => source.State.Fleet?.Needs ?? [];
        public IReadOnlyList<string> Holders =>
            source.State.Fleet?.Agents.Where(a => a.Role is "worker" or "lead").Select(a => a.Name).ToList() ?? [];
        public DateTimeOffset Now => DateTimeOffset.UtcNow;

        public Task<OwnerAnswer<JsonDocument>> GetAsync(string route, IReadOnlyList<(string Name, string Value)>? query, int limit, CancellationToken cancel)
        {
            static string Text(string value) => "\"" + JsonEncodedText.Encode(value) + "\"";
            var db = Text(Database ?? "");
            var logins = state == "key-fits"
                ? "{\"bws://00000003-0000-4000-8000-000000000003\": {\"title\": " + Text(KeyVariable) + ", \"kind\": \"api_key\", \"env\": " + Text(KeyVariable) + "}}"
                : "{}";
            var lines = string.Join(", ", new[] { "wren", "theo", "pax", "orla" }.Select(a =>
                "{\"agent\": " + Text(a) + ", \"role\": \"worker\", \"reports_to\": \"manager\", \"placement\": {\"machine\": \"worker-1\"}}"));
            var answer = route switch
            {
                "ui/vault" => "{\"db\": " + db + ", \"fleet\": " + Text(SampleFleetId) + ", \"machines\": [], \"held\": {}, " +
                              "\"central\": {\"ok\": true, \"recipient\": " + Text(SampleVaultKey) + "}}",
                "ui/secrets/salts" => "{\"login\": " + Text(query?.FirstOrDefault(q => q.Name == "login").Value ?? "") +
                                      ", \"password\": " + Text(new string('a', 32)) + ", \"totp\": " + Text(new string('b', 32)) + "}",
                "ui/state" => "{\"db\": " + db + ", \"time\": " + DateTimeOffset.UtcNow.ToUnixTimeSeconds() + ", \"head\": true}",
                "ui/team" => "{\"db\": " + db + ", \"revision\": " + Text(new string('a', 40)) + ", \"sha256\": " + Text(new string('b', 64)) +
                             ", \"open_tasks\": {}, \"logins\": " + logins + ", \"lines\": [{\"agent\": \"manager\", \"role\": \"manager\"}, " + lines + "]}",
                _ => throw HubException.NoAnswer(),
            };
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(answer)));
        }

        public Task<OwnerAnswer<JsonDocument>> PostAsync<TBody>(string route, TBody body, JsonTypeInfo<TBody> type, Guid requestId, CancellationToken cancel)
        {
            if (state == "key-saving" && route == "ui/vault/intake") return new TaskCompletionSource<OwnerAnswer<JsonDocument>>().Task;
            if (state == "key-failed" && route == "ui/secrets/grant")
                throw HubException.Refusal(503, null, "the agent's server does not answer now");
            using var sent = JsonDocument.Parse(JsonSerializer.Serialize(body, type));
            string Quoted(string name) => sent.RootElement.TryGetProperty(name, out var value) ? value.GetRawText() : "null";
            var need = route.StartsWith("ui/needs/", StringComparison.Ordinal) ? route.Split('/')[2] : "0";
            var prints = sent.RootElement.TryGetProperty("fingerprints", out var list) ? list.GetArrayLength() : 0;
            return Task.FromResult(new OwnerAnswer<JsonDocument>(JsonDocument.Parse(
                "{\"ok\": true, \"request_id\": \"" + requestId.ToString("D") + "\", \"client\": \"sample\", \"login\": " + Quoted("login") +
                ", \"agent\": " + Quoted("agent") + ", \"grant\": " + Quoted("grant") + ", \"changed\": true, \"stored\": " + prints +
                ", \"known\": 0, \"need\": " + need + ", \"answer\": \"x\", \"saved\": \"new\"}")));
        }

        public Task RefreshAsync() => Task.CompletedTask;
    }
}
