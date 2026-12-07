using System.Text.Json;

namespace Founderizer.Owner.Reads;

/// <summary>**The AI of an agent on a key or on the owner's own model server** (PC piece U5f; the Mac's FleetCore
/// <c>ModelProvider</c>, the AI providers build): Gemini, Grok, OpenCode Go, OpenRouter, Ollama Cloud, or the owner's
/// own model server. The program that runs such an agent is its account's (OpenCode, or Grok Build for Grok), and the
/// app never names that program where it names the agent's AI (the owner's answer 12 of 14 November 2026: "The name I
/// picked").</summary>
public enum ModelProvider
{
    Gemini,
    Grok,
    OpenCodeGo,
    OpenRouter,
    OllamaCloud,
    Own,
}

/// <summary>The hub's names and the app's words of each <see cref="ModelProvider"/>, as the Mac's.</summary>
public static class ModelProviders
{
    /// <summary>The hub's feature word for agents on a key or a model server (the Mac's <c>ModelProvider.feature</c>).</summary>
    public const string Feature = "model_accounts";

    /// <summary>The provider of the hub's own name (<c>lifecycle.KEY_PROVIDERS</c>, and <c>own</c> for the owner's model
    /// server), or null for a name that this app does not know.</summary>
    public static ModelProvider? Of(string? raw) => raw switch
    {
        "google" => ModelProvider.Gemini,
        "xai" => ModelProvider.Grok,
        "opencode-go" => ModelProvider.OpenCodeGo,
        "openrouter" => ModelProvider.OpenRouter,
        "ollama-cloud" => ModelProvider.OllamaCloud,
        "own" => ModelProvider.Own,
        _ => null,
    };

    /// <summary>The hub's own name of the provider.</summary>
    public static string Raw(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "google",
        ModelProvider.Grok => "xai",
        ModelProvider.OpenCodeGo => "opencode-go",
        ModelProvider.OpenRouter => "openrouter",
        ModelProvider.OllamaCloud => "ollama-cloud",
        _ => "own",
    };

    /// <summary>**The name that the owner picked, where the app names such an agent's AI** (the Mac's <c>label</c>): the
    /// providers' names are names, and only the model server's words are the app's own.</summary>
    public static string Label(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "Gemini",
        ModelProvider.Grok => "Grok",
        ModelProvider.OpenCodeGo => "OpenCode Go",
        ModelProvider.OpenRouter => "OpenRouter",
        ModelProvider.OllamaCloud => "Ollama Cloud",
        _ => "Model server",
    };

    /// <summary>**The provider's key site** (the Mac's <c>keySite</c>, <c>lifecycle.KEY_PROVIDERS[...]["site"]</c>, the central
    /// vault's <c>MODEL_SITES</c>): the site that a <c>model_grant</c> of its key names, from this table and never from the
    /// hub (owner API 1.430). Empty for the owner's own model server, which has no provider site: its key gets no
    /// <c>model_grant</c>.</summary>
    public static string KeySite(this ModelProvider provider) => provider switch
    {
        ModelProvider.Gemini => "https://generativelanguage.googleapis.com",
        ModelProvider.Grok => "https://api.x.ai",
        ModelProvider.OpenCodeGo => "https://opencode.ai",
        ModelProvider.OpenRouter => "https://openrouter.ai",
        ModelProvider.OllamaCloud => "https://ollama.com",
        _ => "",
    };

    /// <summary>The program that runs an agent of this provider (<c>lifecycle.ACCOUNT_PROGRAMS</c>): Grok Build for Grok,
    /// OpenCode for each other one. Never shown where the agent's AI is named.</summary>
    public static string Runtime(this ModelProvider provider) => provider == ModelProvider.Grok ? "grok" : "opencode";

    /// <summary>**A program that can run an agent on an account with a kind**: an agent of Claude Code or Codex never runs
    /// on one, so only an agent of these programs needs the team's accounts to say which AI it has.</summary>
    public static bool IsAccountProgram(string runtime) => runtime is "opencode" or "grok";
}

/// <summary>**An agent's account with a kind**, from GET /ui/team (the Mac's <c>ModelAccount</c> of
/// <c>TeamSnapshot.modelAccount(of:)</c>): its id in team.json <c>accounts</c>, its AI, its kind (<c>key</c> or
/// <c>server</c>), the reference of its key (<c>bws://…</c>, never the key), and a model server's address. Read as the
/// hub's <c>lifecycle.model_account</c> reads it: a kind of the hub's two and a provider that this app knows, else none;
/// a field of another type is none, and never fails the team's read.</summary>
public sealed record ModelAccount(string Id, ModelProvider Provider, string Kind, string? Secret = null, string? Address = null)
{
    internal static ModelAccount? Of(string id, JsonElement entry)
    {
        if (entry.ValueKind != JsonValueKind.Object) return null;
        string? Text(string name) => entry.TryGetProperty(name, out var value) ? Lenient.Text(value) : null;
        if (Text("kind") is not ("key" or "server") || ModelProviders.Of(Text("provider")) is not { } provider) return null;
        // the key's reference only in the vault's one spelling (bws://<uuid>, the Vault area's VaultIds): no grant of another
        return new ModelAccount(id, provider, Text("kind")!, Text("secret") is { } secret && Vault.VaultIds.IsReference(secret) ? secret : null,
                                Text("address"));
    }
}
