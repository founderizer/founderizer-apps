using System;
using System.Collections.Generic;
using System.Globalization;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using Founderizer.Core;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;

namespace Founderizer.Owner.Agents;

/// <summary>**The catalog of AI providers and model accounts** (the Mac's FleetCore <c>ModelAccounts.swift</c>, the AI
/// providers build): every provider's pages, steps, model prefixes, logos, account-id and vault-variable naming, and
/// account display words. Keeps <see cref="ModelProviders"/> untouched and extends <see cref="ModelProvider"/> and
/// <see cref="ModelAccount"/> with full Swift parity.</summary>
public static partial class ModelProviderCatalog
{
    private static readonly Uri GeminiKeyPage = new("https://aistudio.google.com/api-keys");
    private static readonly Uri GrokKeyPage = new("https://console.x.ai/team/default/api-keys");
    private static readonly Uri OpenCodeGoKeyPage = new("https://opencode.ai/auth");
    private static readonly Uri OpenRouterKeyPage = new("https://openrouter.ai/keys");
    private static readonly Uri OllamaCloudKeyPage = new("https://ollama.com/settings/keys");

    private static readonly Uri OpenCodeGoModelsPage = new("https://opencode.ai/docs/console/go/#endpoints");
    private static readonly Uri OpenRouterModelsPage = new("https://openrouter.ai/models");
    private static readonly Uri OllamaCloudModelsPage = new("https://ollama.com/search?c=cloud");

    private static readonly Uri OpenCodeGoModelsList = new("https://opencode.ai/inference/go/v1/models");
    private static readonly Uri OpenRouterModelsList = new("https://openrouter.ai/api/v1/models");
    private static readonly Uri OllamaCloudModelsList = new("https://ollama.com/api/tags");

    private static readonly string[] GeminiKeySteps =
        [$"Open [Google AI Studio]({GeminiKeyPage.AbsoluteUri})", "Create API key, then copy it"];
    private static readonly string[] GrokKeySteps =
        [$"Open [API Keys]({GrokKeyPage.AbsoluteUri}) in SpaceXAI Console", "Create API key, then copy it"];
    private static readonly string[] OpenCodeGoKeySteps =
        [$"Open [Personal API keys]({OpenCodeGoKeyPage.AbsoluteUri}) in OpenCode", "Add API key, then copy it"];
    private static readonly string[] OpenRouterKeySteps =
        [$"Open [API keys]({OpenRouterKeyPage.AbsoluteUri}) in OpenRouter", "Create API Key, then copy it"];
    private static readonly string[] OllamaCloudKeySteps =
        [$"Open [API keys]({OllamaCloudKeyPage.AbsoluteUri}) in Ollama", "Create a key, then copy it"];

    private static readonly string[] OpenCodeGoModelSteps =
        [$"Open [Models]({OpenCodeGoModelsPage.AbsoluteUri}) in OpenCode", "Copy the name of a model"];
    private static readonly string[] OpenRouterModelSteps =
        [$"Open [Models]({OpenRouterModelsPage.AbsoluteUri}) in OpenRouter", "Copy the name of a model"];
    private static readonly string[] OllamaCloudModelSteps =
        [$"Open [Models]({OllamaCloudModelsPage.AbsoluteUri}) in Ollama", "Copy the name of a model"];

    /// <summary>Every provider of Other models, in the Mac's <c>ModelProvider.allCases</c> order.</summary>
    public static IReadOnlyList<ModelProvider> All { get; } =
    [
        ModelProvider.Gemini,
        ModelProvider.Grok,
        ModelProvider.OpenCodeGo,
        ModelProvider.OpenRouter,
        ModelProvider.OllamaCloud,
        ModelProvider.Own,
    ];

    /// <summary>The sellers of open models, in the order of their page (picture 5; the Mac's <c>ModelProvider.sellers</c>).</summary>
    public static IReadOnlyList<ModelProvider> Sellers { get; } =
    [
        ModelProvider.OpenCodeGo,
        ModelProvider.OpenRouter,
        ModelProvider.OllamaCloud,
    ];

    /// <summary>The account's title in team.json: the hub's own label, in English as team.json keeps it.</summary>
    public static string Title(this ModelProvider provider) =>
        provider == ModelProvider.Own ? "Model server" : provider.Label();

    /// <summary>The account's kind: <c>"key"</c> for a provider key, or <c>"server"</c> for the owner's model server.</summary>
    public static string Kind(this ModelProvider provider) =>
        provider == ModelProvider.Own ? "server" : "key";

    /// <summary>True for the owner's own model server (<see cref="ModelProvider.Own"/>).</summary>
    public static bool IsServer(this ModelProvider provider) => provider == ModelProvider.Own;

    /// <summary>True for a key provider whose account always requires an API key in the vault (false for
    /// <see cref="ModelProvider.Own"/>, whose loopback server may run with no key when alone on its server).</summary>
    public static bool UsesKey(this ModelProvider provider) => provider != ModelProvider.Own;

    /// <summary>True for a seller of several makers' models: the account names its model, which the owner pastes on the
    /// model page.</summary>
    public static bool SellsManyMakers(this ModelProvider provider) =>
        provider is ModelProvider.OpenCodeGo or ModelProvider.OpenRouter or ModelProvider.OllamaCloud;

    /// <summary>The name of the provider inside the program, which the app puts before a model's name (round 2, item 19).
    /// Null for Grok, whose model has no part before it.</summary>
    public static string? Prefix(this ModelProvider provider) =>
        provider == ModelProvider.Grok ? null : provider.Raw();

    /// <summary>The first part of the key's variable name (<see cref="Variable"/>).</summary>
    internal static string VariableStem(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "GEMINI",
        ModelProvider.Grok => "GROK",
        ModelProvider.OpenCodeGo => "OPENCODE_GO",
        ModelProvider.OpenRouter => "OPENROUTER",
        ModelProvider.OllamaCloud => "OLLAMA",
        _ => "MODEL_SERVER",
    };

    /// <summary>The last part of the account's id (<see cref="AccountId"/>).</summary>
    internal static string AccountStem(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "gemini",
        ModelProvider.Grok => "grok",
        ModelProvider.OpenCodeGo => "opencode-go",
        ModelProvider.OpenRouter => "openrouter",
        ModelProvider.OllamaCloud => "ollama",
        _ => "model-server",
    };

    /// <summary>The logo name of the provider, or null for the model server, whose mark is the server symbol.</summary>
    public static string? Logo(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "gemini",
        ModelProvider.Grok => "grok",
        ModelProvider.OpenCodeGo => "opencode",
        ModelProvider.OpenRouter => "openrouter",
        ModelProvider.OllamaCloud => "ollama",
        _ => null,
    };

    /// <summary>The provider of a hub account entry with a kind (<c>"key"</c> or <c>"server"</c>), or null for a plan
    /// label (no kind) and for a provider that this app does not know.</summary>
    public static ModelProvider? ProviderOfAccount(string? kind, string? provider) =>
        kind is "key" or "server" ? ModelProviders.Of(provider) : null;

    /// <summary>**The title of its key page** (picture 3): "Your Gemini key". Ollama Cloud's is "Your Ollama key".</summary>
    public static string KeyTitle(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "Your Gemini key",
        ModelProvider.Grok => "Your Grok key",
        ModelProvider.OpenCodeGo => "Your OpenCode Go key",
        ModelProvider.OpenRouter => "Your OpenRouter key",
        ModelProvider.OllamaCloud => "Your Ollama key",
        _ => "Your model server's key",
    };

    /// <summary>The provider's own page where an API key is made, or null for the owner's model server.</summary>
    public static Uri? KeyPage(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => GeminiKeyPage,
        ModelProvider.Grok => GrokKeyPage,
        ModelProvider.OpenCodeGo => OpenCodeGoKeyPage,
        ModelProvider.OpenRouter => OpenRouterKeyPage,
        ModelProvider.OllamaCloud => OllamaCloudKeyPage,
        _ => null,
    };

    /// <summary>**The steps of its key page, over the vault's Key field** (picture 3's table), the first with the
    /// provider's own page as its link. The model server's key page has no steps.</summary>
    public static IReadOnlyList<string> KeySteps(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => GeminiKeySteps,
        ModelProvider.Grok => GrokKeySteps,
        ModelProvider.OpenCodeGo => OpenCodeGoKeySteps,
        ModelProvider.OpenRouter => OpenRouterKeySteps,
        ModelProvider.OllamaCloud => OllamaCloudKeySteps,
        _ => [],
    };

    /// <summary>**The title of a seller's model page** (picture 5): "Your OpenRouter model", or empty for non-sellers.</summary>
    public static string ModelTitle(this ModelProvider provider) => provider switch
    {
        ModelProvider.OpenCodeGo => "Your OpenCode Go model",
        ModelProvider.OpenRouter => "Your OpenRouter model",
        ModelProvider.OllamaCloud => "Your Ollama model",
        _ => "",
    };

    /// <summary>The seller's own page of its models, with the names that its model page takes, or null for non-sellers.</summary>
    public static Uri? ModelsPage(this ModelProvider provider) => provider switch
    {
        ModelProvider.OpenCodeGo => OpenCodeGoModelsPage,
        ModelProvider.OpenRouter => OpenRouterModelsPage,
        ModelProvider.OllamaCloud => OllamaCloudModelsPage,
        _ => null,
    };

    /// <summary>The two steps of a seller's model page (picture 5): the seller's list of models, then the copy of a name.
    /// Empty for non-sellers.</summary>
    public static IReadOnlyList<string> ModelSteps(this ModelProvider provider) => provider switch
    {
        ModelProvider.OpenCodeGo => OpenCodeGoModelSteps,
        ModelProvider.OpenRouter => OpenRouterModelSteps,
        ModelProvider.OllamaCloud => OllamaCloudModelSteps,
        _ => [],
    };

    /// <summary>**The seller's own public list of its models, which answers with no key** (round 2, item 18), or null for
    /// non-sellers.</summary>
    public static Uri? ModelsList(this ModelProvider provider) => provider switch
    {
        ModelProvider.OpenCodeGo => OpenCodeGoModelsList,
        ModelProvider.OpenRouter => OpenRouterModelsList,
        ModelProvider.OllamaCloud => OllamaCloudModelsList,
        _ => null,
    };

    /// <summary>**The model as the account names it**: the seller's part, then the name pasted as the seller writes it
    /// (round 2, item 19). A name that has the part already keeps it once. Null for an empty, malformed, bare-prefix, or
    /// over-length name.</summary>
    public static string? AccountModel(this ModelProvider provider, string pasted)
    {
        var name = FoundationText.Trim(pasted);
        if (name.Length is 0 or > 120 || !ModelNameShape().IsMatch(name)) return null;
        if (provider.Prefix() is not { } prefix) return name;
        var withPrefix = prefix + "/";
        var full = name.StartsWith(withPrefix, StringComparison.Ordinal) ? name : withPrefix + name;
        return full.Length > withPrefix.Length && full.Length <= 120 ? full : null;
    }

    /// <summary>**The id of the new agent's account**: the agent's name and the provider (<c>"iris-gemini"</c>), one that
    /// <paramref name="taken"/> does not hold, in team.json's form of an account id (<c>^[a-z][a-z0-9-]{1,30}$</c>).</summary>
    public static string AccountId(this ModelProvider provider, string agent, IReadOnlySet<string>? taken = null)
    {
        var stem = "-" + provider.AccountStem();
        var head = SanitizeHead(agent, 31 - stem.Length - 2);
        var first = head + stem;
        if (taken is null || !taken.Contains(first)) return first;
        for (var number = 2; ; number++)
        {
            var suffix = "-" + number.ToString(CultureInfo.InvariantCulture);
            var candidateHead = head.Length + stem.Length + suffix.Length <= 31
                ? head
                : SanitizeHead(head, 31 - stem.Length - suffix.Length);
            var next = candidateHead + stem + suffix;
            if (!taken.Contains(next)) return next;
        }
    }

    /// <summary>**The variable name of the agent's key** in the vault (<c>"GEMINI_IRIS_API_KEY"</c>), one that
    /// <paramref name="taken"/> does not hold, so that the vault's form never replaces another agent's key. The provider
    /// comes first: a name that starts with <c>FLEET_</c>, <c>CLAUDE_</c>, <c>CODEX_</c>, <c>XAI_</c> or another reserved
    /// part never reaches a session.</summary>
    public static string Variable(this ModelProvider provider, string agent, IReadOnlySet<string>? taken = null)
    {
        var stem = provider.VariableStem() + "_";
        var middle = SanitizeMiddle(agent, 60 - stem.Length - 10);
        var first = (middle.Length == 0 ? stem : stem + middle + "_") + "API_KEY";
        if (taken is null || !taken.Contains(first)) return first;
        for (var number = 2; ; number++)
        {
            var tail = number.ToString(CultureInfo.InvariantCulture) + "_API_KEY";
            var candidateMiddle = middle;
            if (stem.Length + (candidateMiddle.Length == 0 ? 0 : candidateMiddle.Length + 1) + tail.Length > 60)
                candidateMiddle = SanitizeMiddle(middle, Math.Max(0, 60 - stem.Length - tail.Length - 1));
            var candidateBase = candidateMiddle.Length == 0 ? stem : stem + candidateMiddle + "_";
            var next = candidateBase + tail;
            if (!taken.Contains(next)) return next;
        }
    }

    /// <summary>The model as the owner named it, without the provider's part (<c>"qwen/qwen3.8-max"</c> for
    /// <c>"openrouter/qwen/qwen3.8-max"</c>; <c>"qwen3-coder-30b"</c> for <c>"own/qwen3-coder-30b"</c>). Null for null or
    /// empty <paramref name="model"/>.</summary>
    public static string? ShownModel(this ModelProvider provider, string? model)
    {
        if (string.IsNullOrEmpty(model)) return null;
        var part = provider == ModelProvider.Own ? "own" : provider.Prefix();
        if (part is not null && model.StartsWith(part + "/", StringComparison.Ordinal))
            return model[(part.Length + 1)..];
        return model;
    }

    /// <summary>True when <paramref name="account"/> is the owner's own model server.</summary>
    public static bool IsServer(this ModelAccount account) => account.Provider == ModelProvider.Own;

    /// <summary>**The Account row's words** (picture 6): <c>"Key"</c> for a key, or the server's address for a model
    /// server.</summary>
    public static string AccountWords(this ModelAccount account) => account.IsServer() ? (account.Address ?? "") : "Key";

    /// <summary>**The Usage row's words** (picture 6): a key and a model server have no allowance.</summary>
    public static string UsageWords(this ModelAccount account) => account.IsServer() ? "Local model" : "Paid per use";

    /// <summary>The model as the owner named it, without <paramref name="provider"/>'s part (the Mac's
    /// <c>ModelAccount.shownModel(_:provider:)</c>).</summary>
    public static string? ShownModel(string? model, ModelProvider provider) => provider.ShownModel(model);

    /// <summary>**Sentence 3** (round 2, item 14): the server has an agent on a model server with no key. Add agent reads
    /// the refusal code (<c>"open"</c>), never the words.</summary>
    public static bool IsOpenServer(this HubException exception) =>
        exception.Kind == HubErrorKind.Refusal && exception.Code == "open";

    /// <summary>The <see cref="ModelAccountRefusal"/> for a hub refusal that carries a code, else null.</summary>
    public static ModelAccountRefusal? AccountRefusal(this HubException exception) =>
        exception.Kind == HubErrorKind.Refusal && exception.Code is { } code ? new ModelAccountRefusal(code) : null;

    /// <summary>The app's own words for a hub refusal whose code needs no names, falling back to the hub's own
    /// <see cref="HubException.HubWords"/>; null when <paramref name="exception"/> is not a hub refusal.</summary>
    public static string? AccountRefusalWords(this HubException exception) =>
        exception.Kind == HubErrorKind.Refusal
            ? (exception.Code is { } code ? new ModelAccountRefusal(code).Words : null) ?? exception.HubWords
            : null;

    private static string SanitizeHead(string raw, int maxLength)
    {
        var limit = Math.Max(0, maxLength);
        var sb = new StringBuilder(Math.Min(raw.Length, limit));
        foreach (var ch in raw.ToLowerInvariant())
        {
            if (sb.Length >= limit) break;
            sb.Append(char.IsAsciiLetterOrDigit(ch) ? ch : '-');
        }
        while (sb.Length > 0 && sb[^1] == '-') sb.Length--;
        if (sb.Length == 0 || !char.IsAsciiLetter(sb[0]))
            return limit >= 5 ? "agent" : "a";
        return sb.ToString();
    }

    private static string SanitizeMiddle(string raw, int maxLength)
    {
        var limit = Math.Max(0, maxLength);
        var sb = new StringBuilder(Math.Min(raw.Length, limit));
        foreach (var ch in raw.ToUpperInvariant())
        {
            if (sb.Length >= limit) break;
            sb.Append(char.IsAsciiLetterOrDigit(ch) ? ch : '_');
        }
        while (sb.Length > 0 && sb[^1] == '_') sb.Length--;
        return sb.ToString();
    }

    [GeneratedRegex(@"\A[A-Za-z0-9._:/\[\]-]{1,120}\z", RegexOptions.CultureInvariant)]
    private static partial Regex ModelNameShape();
}

/// <summary>The result of <see cref="ModelServerAddress.Check"/>: either the normalized address in the hub's one form, or
/// a <see cref="ModelAccountRefusal"/> (<c>"address"</c> or <c>"plain_http"</c>).</summary>
public sealed record ModelServerAddressResult(string? Address, ModelAccountRefusal? Refusal)
{
    public bool IsSuccess => Address is not null && Refusal is null;
    public static ModelServerAddressResult Ok(string address) => new(address, null);
    public static ModelServerAddressResult Fail(ModelAccountRefusal refusal) => new(null, refusal);
}

/// <summary>**The address of the owner's model server, by the hub's own rule** (<c>hub.account_address</c>, spec 3.8; the
/// Mac's <c>ModelServerAddress</c>), so that "Your model server" says what is wrong after Return, under the hood and with
/// no write (round 2, item 13). Pure BCL parser with exact parity to Swift <c>URLComponents</c> and Python
/// <c>urllib.parse.urlsplit</c> (avoids <see cref="Uri"/> path collapsing and IPv4 shorthand quirks).</summary>
public static partial class ModelServerAddress
{
    /// <summary>The maximum number of characters allowed in a model server's address (<c>hub.ACCOUNT_ADDRESS_MOST</c>).</summary>
    public const int Most = 200;

    /// <summary>Checks <paramref name="typed"/> and returns it in the hub's one canonical form, or a refusal with code
    /// <c>"address"</c> or <c>"plain_http"</c>.</summary>
    public static ModelServerAddressResult Check(string typed)
    {
        var value = FoundationText.Trim(typed);
        var wrong = ModelServerAddressResult.Fail(new ModelAccountRefusal("address"));
        if (value.Length is 0 or > Most) return wrong;
        foreach (var c in value)
        {
            if (c <= 32 || c >= 127 || c is '?' or '#' or '@' or '\\') return wrong;
        }

        var sep = value.IndexOf("://", StringComparison.Ordinal);
        if (sep <= 0) return wrong;
        var scheme = value[..sep].ToLowerInvariant();
        if (scheme is not ("http" or "https")) return wrong;

        var rest = value[(sep + 3)..];
        var slash = rest.IndexOf('/');
        var authority = slash < 0 ? rest : rest[..slash];
        var path = slash < 0 ? "" : rest[slash..];
        if (authority.Length == 0 || !PathShape().IsMatch(path)) return wrong;

        string host;
        string? portText;
        bool isV6;
        if (authority[0] == '[')
        {
            var close = authority.IndexOf(']');
            if (close < 0) return wrong;
            host = authority[1..close].ToLowerInvariant();
            if (host.Length == 0 || !host.Contains(':')) return wrong;
            var after = authority[(close + 1)..];
            if (after.Length == 0) portText = null;
            else if (after[0] == ':') portText = after[1..];
            else return wrong;
            isV6 = true;
        }
        else
        {
            if (authority.IndexOfAny(['[', ']']) >= 0) return wrong;
            var colon = authority.IndexOf(':');
            if (colon < 0)
            {
                host = authority.ToLowerInvariant();
                portText = null;
            }
            else
            {
                if (authority.IndexOf(':', colon + 1) >= 0) return wrong;
                host = authority[..colon].ToLowerInvariant();
                portText = authority[(colon + 1)..];
            }
            if (host.Length == 0) return wrong;
            isV6 = false;
        }

        int? port = null;
        if (portText is { Length: > 0 })
        {
            if (portText.AsSpan().IndexOfAnyExcept("0123456789") >= 0 ||
                !int.TryParse(portText, NumberStyles.None, CultureInfo.InvariantCulture, out var parsed) ||
                parsed is <= 0 or > 65535)
                return wrong;
            port = parsed;
        }

        var v4 = TryParseIPv4(host);
        if (isV6)
        {
            if (!TryParseIPv6(host, out _)) return wrong;
        }
        else if (v4 is null)
        {
            if (!HostShape().IsMatch(host)) return wrong;
        }

        if (scheme == "http" && !(IsLoopbackHost(host, v4) || host.EndsWith(".ts.net", StringComparison.Ordinal) ||
                                  (v4 is { } ip4 && IsTailscale(ip4))))
            return ModelServerAddressResult.Fail(new ModelAccountRefusal("plain_http"));

        var place = (isV6 ? $"[{host}]" : host) + (port is { } p ? ":" + p.ToString(CultureInfo.InvariantCulture) : "");
        var tail = path.TrimEnd('/');
        var normalized = $"{scheme}://{place}{(tail.Length == 0 ? "/v1" : tail)}";
        return normalized.Length > Most ? wrong : ModelServerAddressResult.Ok(normalized);
    }

    /// <summary><c>127.0.0.0/8</c>, <c>::1</c> or <c>localhost</c>: only such a model server may have no key (spec 3.8).</summary>
    public static bool IsLoopback(string host)
    {
        var normalized = host.ToLowerInvariant();
        if (normalized.Length >= 2 && normalized[0] == '[' && normalized[^1] == ']')
        {
            var inner = normalized[1..^1];
            if (!inner.Contains(':') || inner.IndexOfAny(['[', ']']) >= 0) return false;
            normalized = inner;
        }
        return IsLoopbackHost(normalized, TryParseIPv4(normalized));
    }

    /// <summary>The lowercased host of an address without brackets, as <see cref="Check"/> reads it, or null when
    /// <paramref name="address"/> has no valid scheme, authority, or port.</summary>
    public static string? Host(string address)
    {
        var sep = address.IndexOf("://", StringComparison.Ordinal);
        if (sep <= 0 || !SchemeShape().IsMatch(address[..sep])) return null;
        var rest = address[(sep + 3)..];
        var end = rest.AsSpan().IndexOfAny('/', '?', '#');
        var authority = end < 0 ? rest : rest[..end];
        foreach (var c in authority)
        {
            if (c <= 32 || c >= 127 || c == '\\') return null;
        }
        var at = authority.LastIndexOf('@');
        if (at >= 0) authority = authority[(at + 1)..];
        if (authority.Length == 0) return null;

        string host;
        string? portText;
        if (authority[0] == '[')
        {
            var close = authority.IndexOf(']');
            if (close <= 1) return null;
            host = authority[1..close].ToLowerInvariant();
            if (host.IndexOfAny(['[', ']']) >= 0 || !TryParseIPv6(host, out _)) return null;
            var after = authority[(close + 1)..];
            if (after.Length == 0) portText = null;
            else if (after[0] == ':') portText = after[1..];
            else return null;
        }
        else
        {
            if (authority.IndexOfAny(['[', ']']) >= 0) return null;
            var colon = authority.IndexOf(':');
            if (colon < 0)
            {
                host = authority.ToLowerInvariant();
                portText = null;
            }
            else
            {
                if (authority.IndexOf(':', colon + 1) >= 0) return null;
                host = authority[..colon].ToLowerInvariant();
                portText = authority[(colon + 1)..];
            }
        }

        if (host.Length == 0) return null;
        if (portText is { Length: > 0 } &&
            (portText.AsSpan().IndexOfAnyExcept("0123456789") >= 0 ||
             !int.TryParse(portText, NumberStyles.None, CultureInfo.InvariantCulture, out var port) ||
             port is <= 0 or > 65535))
            return null;

        return host;
    }

    private static bool IsLoopbackHost(string lowerHost, (int A, int B, int C, int D)? v4)
    {
        if (lowerHost == "localhost") return true;
        if (v4 is { } ip4) return ip4.A == 127;
        return TryParseIPv6(lowerHost, out var ip6) && IPAddress.IPv6Loopback.Equals(ip6);
    }

    private static bool IsTailscale((int A, int B, int C, int D) v4) => v4.A == 100 && v4.B is >= 64 and <= 127;

    private static (int A, int B, int C, int D)? TryParseIPv4(string host)
    {
        var parts = host.Split('.');
        if (parts.Length != 4) return null;
        Span<int> octets = stackalloc int[4];
        for (var i = 0; i < 4; i++)
        {
            var part = parts[i];
            if (part.Length is 0 or > 3 || (part.Length > 1 && part[0] == '0') ||
                part.AsSpan().IndexOfAnyExcept("0123456789") >= 0 ||
                !int.TryParse(part, NumberStyles.None, CultureInfo.InvariantCulture, out var value) ||
                value > 255)
                return null;
            octets[i] = value;
        }
        return (octets[0], octets[1], octets[2], octets[3]);
    }

    private static bool TryParseIPv6(string lowerHost, out IPAddress? ip)
    {
        ip = null;
        if (lowerHost.Length == 0 || !lowerHost.Contains(':') ||
            lowerHost.AsSpan().IndexOfAnyExcept("0123456789abcdef:.") >= 0)
            return false;
        // Reject shorthand IPv4 inside IPv4-mapped IPv6 (e.g. ::ffff:127.1), which IPAddress.TryParse accepts.
        if (lowerHost.Contains('.'))
        {
            var lastColon = lowerHost.LastIndexOf(':');
            if (lastColon < 0 || TryParseIPv4(lowerHost[(lastColon + 1)..]) is null) return false;
        }
        return IPAddress.TryParse(lowerHost, out ip) && ip.AddressFamily == AddressFamily.InterNetworkV6;
    }

    [GeneratedRegex(@"\A[A-Za-z][A-Za-z0-9+\-.]*\z", RegexOptions.CultureInvariant)]
    private static partial Regex SchemeShape();

    [GeneratedRegex(@"\A(?:/[A-Za-z0-9._~-]+)*/?\z", RegexOptions.CultureInvariant)]
    private static partial Regex PathShape();

    [GeneratedRegex(@"\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z", RegexOptions.CultureInvariant)]
    private static partial Regex HostShape();
}

/// <summary>**A refusal of the hub about an account with a kind, by its code** (the coordinator's decision D7; the Mac's
/// <c>ModelAccountRefusal</c> and <c>RefusalWords</c>): maps each of the nine approved model-account codes to the owner's
/// approved English sentence, or null for an unknown code or missing required name.</summary>
public sealed class ModelAccountRefusal : IEquatable<ModelAccountRefusal>
{
    private static readonly IReadOnlyDictionary<string, string> EmptyNames =
        new Dictionary<string, string>(StringComparer.Ordinal);

    public string Code { get; }
    public IReadOnlyDictionary<string, string> Names { get; }

    public ModelAccountRefusal(string code, IReadOnlyDictionary<string, string>? names = null)
    {
        Code = code ?? throw new ArgumentNullException(nameof(code));
        Names = names is { Count: > 0 }
            ? new Dictionary<string, string>(names, StringComparer.Ordinal)
            : EmptyNames;
    }

    /// <summary>The app's own words for <see cref="Code"/> filled with <see cref="Names"/>, or null for a code that has
    /// none here or lacks a required name.</summary>
    public string? Words => Sentence(Code, Names);

    /// <summary>Resolves one of the nine approved model-account refusal codes (from <c>RefusalWords.swift</c> and
    /// <c>hub.ACCOUNT_WORDS</c>) to its approved sentence, or null when <paramref name="code"/> has no approved sentence
    /// here or a required value in <paramref name="names"/> is missing.</summary>
    public static string? Sentence(string code, IReadOnlyDictionary<string, string>? names = null) => code switch
    {
        "plain_http" => "Plain http works only over Tailscale or on the agent's own server. Use that machine's Tailscale address, or https.",
        "address" => "Write the address as http:// or https://, then the host, and a port and a path if it has them.",
        "pooled" => "The fleet manager may give this key. Set it to You alone in Settings \u203a Secrets, then save again.",
        "placement" => "Founderizer no longer has this key or address. Start again from Add agent.",
        "open" => Name(names, "server") is { } openServer
            ? $"{openServer} has an agent on a model server with no key, so it takes no other agent. Choose another server."
            : null,
        "change" => Name(names, "agent") is { } changeAgent && Name(names, "provider") is { } changeProvider
            ? $"{changeAgent} stays on {changeProvider}. For another AI, add a new agent."
            : null,
        "change_server" => Name(names, "agent") is { } serverAgent
            ? $"{serverAgent} stays on its model server. For another AI, add a new agent."
            : null,
        "mac" => Name(names, "server") is { } macServer && Name(names, "provider") is { } macProvider
            ? $"{macServer} is a Mac. An agent on {macProvider} needs a Linux server: choose another one."
            : null,
        "older" => Name(names, "server") is { } olderServer
            ? $"{olderServer} runs an older Founderizer that cannot do this yet. It updates itself when it has no job; then try again."
            : null,
        _ => null,
    };

    private static string? Name(IReadOnlyDictionary<string, string>? names, string key) =>
        names is not null && names.TryGetValue(key, out var value) ? value : null;

    public bool Equals(ModelAccountRefusal? other)
    {
        if (other is null) return false;
        if (ReferenceEquals(this, other)) return true;
        if (!string.Equals(Code, other.Code, StringComparison.Ordinal) || Names.Count != other.Names.Count)
            return false;
        foreach (var (key, value) in Names)
        {
            if (!other.Names.TryGetValue(key, out var otherValue) ||
                !string.Equals(value, otherValue, StringComparison.Ordinal))
                return false;
        }
        return true;
    }

    public override bool Equals(object? obj) => obj is ModelAccountRefusal other && Equals(other);

    public override int GetHashCode()
    {
        var namesHash = 0;
        foreach (var (key, value) in Names)
            namesHash ^= HashCode.Combine(
                StringComparer.Ordinal.GetHashCode(key),
                value is null ? 0 : StringComparer.Ordinal.GetHashCode(value));
        return HashCode.Combine(StringComparer.Ordinal.GetHashCode(Code), Names.Count, namesHash);
    }

    public static bool operator ==(ModelAccountRefusal? left, ModelAccountRefusal? right) =>
        Equals(left, right);

    public static bool operator !=(ModelAccountRefusal? left, ModelAccountRefusal? right) =>
        !Equals(left, right);

    public override string ToString() => $"ModelAccountRefusal {{ Code = {Code}, NamesCount = {Names.Count} }}";
}

/// <summary>The owner's approved words for model-account checks and unknown seller models (the Mac's
/// <c>ModelAccountWords</c>).</summary>
public static class ModelAccountWords
{
    /// <summary>**Sentence 9 on the model page** (round 2, item 18): the name that the seller's list does not have.</summary>
    public static string NoSuchModel(string model, ModelProvider provider) =>
        provider == ModelProvider.Own
            ? $"Your model server has no model named {model}."
            : $"{provider.Label()} has no model named {model}.";

    /// <summary>**The words of a check's <c>account</c> item, by its code** (items 4 and 11, and round 2 sentence 9 on the
    /// setup page): the sentence alone, with no prefix. Null for a code that has no approved words here or lacks a required
    /// name.</summary>
    public static string? Check(string code, IReadOnlyDictionary<string, string>? names = null) => code switch
    {
        "no_answer" => "This server does not answer.",
        "open_server" => "This server answers with no key, and more than one agent can reach it.",
        "no_tool_call" => "No model here passed a tool call.",
        "small_context" => "Its context is smaller than 64,000 tokens.",
        "no_key" => "The vault gave no key for this account.",
        "key_refused" => "The provider refused the key.",
        "not_offered" =>
            names is not null &&
            names.TryGetValue("provider", out var provider) && provider is not null &&
            names.TryGetValue("model", out var model) && model is not null &&
            names.TryGetValue("agent", out var agent) && agent is not null
                ? $"{provider} has no model named {model}. Delete {agent}, then add it again with another model."
                : null,
        _ => null,
    };
}
