using System;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Owner.Reads;
using Founderizer.Owner.Vault;

namespace Founderizer.Owner.Agents;

/// <summary>The metadata-only JSON context for <see cref="SellerModels"/> (zero reflection).</summary>
[JsonSourceGenerationOptions(
    PropertyNamingPolicy = JsonKnownNamingPolicy.SnakeCaseLower,
    RespectNullableAnnotations = true,
    RespectRequiredConstructorParameters = true,
    NumberHandling = JsonNumberHandling.Strict,
    UnmappedMemberHandling = JsonUnmappedMemberHandling.Skip,
    GenerationMode = JsonSourceGenerationMode.Metadata)]
[JsonSerializable(typeof(SellerDataList))]
[JsonSerializable(typeof(SellerOllamaList))]
internal sealed partial class SellerModelsJson : JsonSerializerContext;

internal sealed record SellerDataEntry(string Id);
internal sealed record SellerDataList(IReadOnlyList<SellerDataEntry> Data);
internal sealed record SellerOllamaEntry(string Name);
internal sealed record SellerOllamaList(IReadOnlyList<SellerOllamaEntry> Models);

/// <summary>**A seller's public list of its models**, read with no key and never sent to the hub (the Mac's
/// <c>SellerModels.swift</c>, round 2 item 18): OpenCode Go and OpenRouter as <c>{data: [{id}]}</c>, Ollama Cloud as
/// <c>{models: [{name}]}</c>.</summary>
public static class SellerModels
{
    /// <summary>Maximum bytes read from a seller's public model list (4 MiB) so an oversized response cannot exhaust memory.</summary>
    public const int ResponseLimit = 4 * 1024 * 1024;

    /// <summary>Timeout for reading a seller's public model list (10 seconds, matching the Mac's <c>URLRequest</c>).</summary>
    public static readonly TimeSpan RequestTimeout = TimeSpan.FromSeconds(10);

    private static readonly Lazy<HttpClient> SharedClient = new(() => new HttpClient(new SocketsHttpHandler
    {
        UseCookies = false,
        AutomaticDecompression = DecompressionMethods.GZip | DecompressionMethods.Deflate,
        PooledConnectionLifetime = TimeSpan.FromMinutes(2),
    }));

    /// <summary>Parses the model names from a seller's UTF-8 JSON payload, or returns null for an unsupported provider,
    /// invalid JSON, missing array, or null array entry.</summary>
    public static IReadOnlySet<string>? Names(ReadOnlySpan<byte> utf8Json, ModelProvider provider)
    {
        if (utf8Json.IsEmpty) return null;
        try
        {
            switch (provider)
            {
                case ModelProvider.OllamaCloud:
                {
                    var list = JsonSerializer.Deserialize(utf8Json, SellerModelsJson.Default.SellerOllamaList);
                    if (list?.Models is null) return null;
                    var result = new HashSet<string>(StringComparer.Ordinal);
                    foreach (var entry in list.Models)
                    {
                        if (entry is null || entry.Name is null) return null;
                        result.Add(entry.Name);
                    }
                    return result;
                }
                case ModelProvider.OpenCodeGo:
                case ModelProvider.OpenRouter:
                {
                    var list = JsonSerializer.Deserialize(utf8Json, SellerModelsJson.Default.SellerDataList);
                    if (list?.Data is null) return null;
                    var result = new HashSet<string>(StringComparer.Ordinal);
                    foreach (var entry in list.Data)
                    {
                        if (entry is null || entry.Id is null) return null;
                        result.Add(entry.Id);
                    }
                    return result;
                }
                default:
                    return null;
            }
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>Parses the model names from a seller's JSON text, or returns null for an unsupported provider or invalid
    /// payload.</summary>
    public static IReadOnlySet<string>? Names(string json, ModelProvider provider) =>
        string.IsNullOrEmpty(json) ? null : Names(Encoding.UTF8.GetBytes(json), provider);

    /// <summary>Reads the seller's public model list with no key (sending only <c>Accept: application/json</c>), or returns
    /// null when the provider has no public list, answers non-200, exceeds <see cref="ResponseLimit"/>, times out, fails on
    /// the network, or returns an invalid payload. Propagates <see cref="OperationCanceledException"/> when
    /// <paramref name="cancel"/> itself is cancelled.</summary>
    public static async Task<IReadOnlySet<string>?> ReadAsync(ModelProvider provider, HttpClient? http = null,
                                                              CancellationToken cancel = default)
    {
        if (provider.ModelsList() is not { } url) return null;
        var client = http ?? SharedClient.Value;
        using var request = new HttpRequestMessage(HttpMethod.Get, url);
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        timeout.CancelAfter(RequestTimeout);
        try
        {
            using var response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, timeout.Token)
                .ConfigureAwait(false);
            if (response.StatusCode != HttpStatusCode.OK) return null;
            if (response.Content.Headers.ContentLength is > ResponseLimit) return null;
            await using var stream = await response.Content.ReadAsStreamAsync(timeout.Token).ConfigureAwait(false);
            using var body = new MemoryStream();
            var chunk = new byte[16 * 1024];
            while (true)
            {
                var read = await stream.ReadAsync(chunk, timeout.Token).ConfigureAwait(false);
                if (read == 0) break;
                if (body.Length + read > ResponseLimit) return null;
                body.Write(chunk, 0, read);
            }
            return body.TryGetBuffer(out var segment)
                ? Names(segment.AsSpan(), provider)
                : Names(body.ToArray(), provider);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException)
        {
            return null;
        }
    }

    /// <summary>The pasted model name as the seller writes it, trimmed and without its provider prefix in the program.</summary>
    public static string SellerName(string pasted, ModelProvider provider)
    {
        var name = FoundationText.Trim(pasted);
        if (provider.Prefix() is { } prefix && name.StartsWith(prefix + "/", StringComparison.Ordinal))
            return name[(prefix.Length + 1)..];
        return name;
    }
}
