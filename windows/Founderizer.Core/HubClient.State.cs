using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Runtime.CompilerServices;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core;

public sealed partial class HubClient
{
    private static HttpRequestMessage StateRequest(Uri hub, string? key, StateCursor cursor, bool stream)
    {
        var request = Request(HttpMethod.Get, hub, stream ? "ui/stream" : "ui/state", key,
            [("db", cursor.Database), ("since", cursor.Seq.ToString(CultureInfo.InvariantCulture)), ("view", "mobile")]);
        request.Headers.TryAddWithoutValidation(DrawsHeader, string.Join(",", Draws));
        if (stream)
        {
            request.Headers.Accept.Clear();
            request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("text/event-stream"));
        }
        return request;
    }

    internal async Task<byte[]> StateDeltaAsync(Uri hub, string? key, StateCursor cursor, CancellationToken cancel)
    {
        using var request = StateRequest(hub, key, cursor, false);
        return (await SendAsync(request, HubDecode.SnapshotLimit, options.RequestTimeout, cancel)).Body;
    }

    internal async IAsyncEnumerable<byte[]> StateStreamAsync(Uri hub, string? key, StateCursor cursor,
        [EnumeratorCancellation] CancellationToken cancel)
    {
        using var request = StateRequest(hub, key, cursor, true);
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        deadline.CancelAfter(options.WaitTimeout);
        using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, deadline.Token);
        if (!response.IsSuccessStatusCode)
        {
            var body = await ReadAsync(response.Content, 65_536, deadline.Token);
            var (error, auth, code) = HubDecode.Refusal(body ?? []);
            throw HubException.Refusal((int)response.StatusCode, auth, error ?? "The hub gave no reason.", code);
        }
        if (response.Content.Headers.ContentType?.MediaType != "text/event-stream")
            throw new InvalidDataException("Invalid state stream.");
        await using var stream = await response.Content.ReadAsStreamAsync(deadline.Token);
        using var line = new MemoryStream();
        using var data = new MemoryStream();
        var chunk = new byte[8192];
        bool delta = false;
        while (true)
        {
            deadline.CancelAfter(options.WaitTimeout);
            var count = await stream.ReadAsync(chunk, deadline.Token);
            if (count == 0) yield break;
            for (var start = 0; start < count;)
            {
                var end = Array.IndexOf(chunk, (byte)'\n', start, count - start);
                var length = (end < 0 ? count : end) - start;
                if (line.Length + data.Length + length > HubDecode.SnapshotLimit + 32)
                    throw new InvalidDataException("State frame exceeds the snapshot limit.");
                line.Write(chunk, start, length);
                if (end < 0) break;
                start = end + 1;
                var bytes = line.GetBuffer();
                var n = (int)line.Length;
                if (n > 0 && bytes[n - 1] == (byte)'\r') n--;
                if (n == 0)
                {
                    if (delta && data.Length != 0)
                    {
                        deadline.CancelAfter(Timeout.InfiniteTimeSpan);
                        yield return data.ToArray();
                    }
                    delta = false;
                    data.SetLength(0);
                }
                else if (bytes.AsSpan(0, n).StartsWith("event:"u8))
                    delta = bytes.AsSpan(6, n - 6).Trim((byte)' ').SequenceEqual("delta"u8);
                else if (bytes.AsSpan(0, n).StartsWith("data:"u8))
                {
                    int offset = n > 5 && bytes[5] == (byte)' ' ? 6 : 5;
                    if (data.Length > 0) data.WriteByte((byte)'\n');
                    data.Write(bytes, offset, n - offset);
                }
                line.SetLength(0);
            }
        }
    }
}
