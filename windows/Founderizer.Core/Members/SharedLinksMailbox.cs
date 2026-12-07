using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core.Members;

/// <summary>One answer of the mailbox: its status, its Retry-After as the server wrote it, and at most the call's bytes of
/// its body (one byte more tells the client that the body was too long).</summary>
public sealed record MailboxAnswer(int Status, string? RetryAfter, byte[] Body);

/// <summary>**One POST to the mailbox.** The app's transport is <see cref="HttpMailboxTransport"/>; a test gives a stand-in.
/// It throws when no whole answer came within <c>time</c>.</summary>
public interface ISharedLinksMailboxTransport
{
    Task<MailboxAnswer> PostAsync(Uri address, byte[] body, int most, TimeSpan time, CancellationToken cancel);
}

/// <summary>Why a call of the mailbox gave nothing to use.</summary>
public enum MailboxFailureKind
{
    /// <summary><c>404 closed</c>: no box that the wait named exists now.</summary>
    Closed,
    /// <summary><c>404 no_reader</c>: nobody waited on the box of the put in the last 60 seconds.</summary>
    NoReader,
    /// <summary><c>429</c>, or a <c>503</c> with a Retry-After: no call before <see cref="SharedLinksMailboxFailure.Seconds"/>.</summary>
    Held,
    /// <summary>Any other answer (a redirect too, which is never followed).</summary>
    Refused,
    /// <summary>No whole answer in time, no connection, or more bytes than the call reads.</summary>
    NoAnswer,
}

/// <summary>A call of the mailbox that gave nothing to use. Its words hold no box id and no byte of a message.</summary>
public sealed class SharedLinksMailboxFailure(MailboxFailureKind kind, int seconds = 0, int status = 0, string? word = null)
    : Exception($"the mailbox gave no answer to use: {kind}")
{
    public MailboxFailureKind Kind { get; } = kind;
    public int Seconds { get; } = seconds;
    public int Status { get; } = status;
    public string? Word { get; } = word;
}

/// <summary>One message of a wait's answer: its box, its <c>n</c>, its sealed bytes, and <c>own</c> only when the
/// mailbox says JSON <c>true</c> (the put carried the put secret of the box's code).</summary>
public sealed record MailboxMessage(string Box, long N, byte[] Data, bool Own = false);

/// <summary>One wait's answer: the mailbox's <c>start</c>, the messages of the named boxes, the highest <c>n</c> named for
/// each box (also of a message dropped for its shape), and the named boxes that the mailbox does not hold now.</summary>
public sealed record MailboxWait(string Start, IReadOnlyList<MailboxMessage> Messages, IReadOnlyDictionary<string, long> Newest,
                                 IReadOnlySet<string> Closed);

/// <summary>**The mailbox's calls, on the member's side** (agent-sharing-spec.md 4.1 and 4.2; a-join-wire.md section 4;
/// the Mac's <c>SharedLinkMailbox</c>): <c>POST /api/link/wait</c>, <c>/api/link/put</c> and <c>/api/link/find</c>.
///
/// - **No bearer, no account, no fleet id and no device id**: a box id and sealed bytes, or a code's lookup.
/// - **Only HTTPS to the platform.** The address is the app's own release channel
///   (<see cref="WindowsUpdate.DefaultChannel"/>). Plain HTTP goes only to a loopback stand-in that a test makes with
///   <see cref="Loopback"/>; never to an address of the app.
/// - **Bounded**: 1.25 MiB of a wait's answer, 64 KiB of a put's or a find's, and each call ends at its wait plus 10
///   seconds. A <c>429</c>, and a <c>503</c> with a Retry-After, are a hold; a <c>503</c> with none is a refusal, never
///   kept as a code's end.</summary>
public sealed class SharedLinksMailboxClient
{
    /// <summary>Seconds that the mailbox holds one wait at most.</summary>
    public const int WaitLongest = 25;
    /// <summary>Seconds after its wait at which a call ends with no answer.</summary>
    public const int ExtraSeconds = 10;
    /// <summary>Bytes of a wait's answer at most: 1 MiB of base64 data and the frame of its messages.</summary>
    public const int WaitReadMost = 1024 * 1024 + 256 * 1024;
    /// <summary>Bytes of a put's answer, a find's, and each refusal, at most.</summary>
    public const int PutReadMost = 64 * 1024;
    /// <summary>Boxes that one wait names at most.</summary>
    public const int BoxesMost = 256;
    /// <summary>The hold of a Retry-After that names no whole number of seconds.</summary>
    public const int RetryDefault = 60;
    /// <summary>The longest hold of a call.</summary>
    public const int RetryMost = 1200;
    /// <summary>The longest hold of a <c>find</c> (a-join-wire.md limit 15): an address that many people share can be over
    /// its count of misses for up to a day.</summary>
    public const int FindHoldMost = 86_400;

    private readonly ISharedLinksMailboxTransport transport;
    private readonly Uri channel;

    /// <summary>The client of the platform at <paramref name="channel"/>, which must be an HTTPS address of a host with no
    /// user, query or fragment; <see cref="ArgumentException"/> for any other.</summary>
    public SharedLinksMailboxClient(ISharedLinksMailboxTransport transport, string channel = WindowsUpdate.DefaultChannel)
        : this(transport, Channel(channel, loopback: false)) { }

    private SharedLinksMailboxClient(ISharedLinksMailboxTransport transport, Uri channel)
    {
        this.transport = transport;
        this.channel = channel;
    }

    /// <summary>A test's client of a stand-in on this machine's loopback address, which may be plain HTTP.</summary>
    internal static SharedLinksMailboxClient Loopback(ISharedLinksMailboxTransport transport, string channel) =>
        new(transport, Channel(channel, loopback: true));

    /// <summary>The checked address of a channel: HTTPS with a host and no user, query or fragment; with
    /// <paramref name="loopback"/>, also plain HTTP to 127.0.0.1, ::1 or localhost. No <c>@</c> anywhere: <c>https://@host</c>
    /// has an empty user that <see cref="Uri.UserInfo"/> does not show.</summary>
    internal static Uri Channel(string text, bool loopback)
    {
        if (!Uri.TryCreate(text, UriKind.Absolute, out var uri) || uri.Host.Length == 0 || uri.UserInfo.Length > 0 ||
            uri.Query.Length > 0 || uri.Fragment.Length > 0 || text.Contains('?') || text.Contains('#') || text.Contains('@') ||
            !(uri.Scheme == Uri.UriSchemeHttps || loopback && uri.Scheme == Uri.UriSchemeHttp && uri.IsLoopback))
            throw new ArgumentException("the mailbox's address is an https address of a host", nameof(text));
        return uri;
    }

    /// <summary>**One wait** on <paramref name="boxes"/> (box → the highest <c>n</c> read) for at most
    /// <paramref name="seconds"/>.</summary>
    public async Task<MailboxWait> WaitAsync(IReadOnlyDictionary<string, long> boxes, int seconds = WaitLongest, CancellationToken cancel = default)
    {
        if (boxes.Count is < 1 or > BoxesMost || !boxes.Keys.All(SharedLinkWire.IsBox) ||
            boxes.Values.Any(after => after is < 0 or > SharedLinkWire.NMost) || seconds is < 0 or > WaitLongest)
            throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, word: "invalid");
        var named = boxes.Keys.OrderBy(box => box, StringComparer.Ordinal).Select(box => (box, SharedLinkJson.Number(boxes[box])));
        var body = SharedLinkJson.Object([("boxes", SharedLinkJson.Object(named)), ("wait", SharedLinkJson.Number(seconds))]);
        var answer = await Call("api/link/wait", body, seconds + ExtraSeconds, WaitReadMost, cancel);
        if (SharedLinkMessage.Parse(answer) is not { } got || got.Text("start") is not { } start || !IsStart(start))
            throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, status: 200); // a 204 of a proxy hides a restart
        var messages = new List<MailboxMessage>();
        var newest = new Dictionary<string, long>(StringComparer.Ordinal);
        foreach (var one in got.Objects("messages") ?? [])
        {
            if (one.Text("box") is not { } box || !boxes.ContainsKey(box) || one.Whole("n") is not { } n || n < 1) continue;
            newest[box] = Math.Max(n, newest.GetValueOrDefault(box));
            if (one.Text("data") is not { } text || SharedLinkWire.Unbase64(text) is not { Length: >= 1 and <= SharedLinkWire.SealedMost } data) continue;
            messages.Add(new MailboxMessage(box, n, data, one.Flag("own") == true));
        }
        var closed = (got.Texts("closed") ?? []).Where(boxes.ContainsKey).ToHashSet(StringComparer.Ordinal);
        return new MailboxWait(start, messages, newest, closed);
    }

    /// <summary>**One put** of sealed bytes into a box: the mailbox's <c>start</c> and the message's <c>n</c>.</summary>
    public async Task<(string Start, long N)> PutAsync(string box, byte[] data, CancellationToken cancel = default)
    {
        if (!SharedLinkWire.IsBox(box) || data.Length is < 1 or > SharedLinkWire.SealedMost)
            throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, word: "invalid");
        var body = SharedLinkJson.Object([("box", SharedLinkJson.Text(box)), ("data", SharedLinkJson.Text(Convert.ToBase64String(data)))]);
        var answer = await Call("api/link/put", body, ExtraSeconds, PutReadMost, cancel);
        if (SharedLinkMessage.Parse(answer) is not { } got || got.Text("start") is not { } start || !IsStart(start) ||
            got.Whole("n") is not { } n || n < 1)
            throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, status: 200);
        return (start, n);
    }

    /// <summary>**<c>find</c>** (a-join-wire.md section 4): the box of the code whose lookup is <paramref name="lookup"/>,
    /// or null for a <c>404</c> (no such code, ended, or resting: one answer for each). A <c>429</c>, and a <c>503</c> with
    /// a Retry-After, are a hold of up to a day (<see cref="FindHoldMost"/>); a <c>503</c> with none is a refusal.</summary>
    public async Task<string?> FindAsync(string lookup, CancellationToken cancel = default)
    {
        if (!SharedLinkWire.IsBox(lookup)) throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, word: "invalid");
        var answer = await Post("api/link/find", SharedLinkJson.Object([("lookup", SharedLinkJson.Text(lookup))]), ExtraSeconds, PutReadMost, cancel);
        switch (answer.Status)
        {
            case 200:
                return SharedLinkMessage.Parse(answer.Body)?.Text("box") is { } box && SharedLinkWire.IsBox(box)
                    ? box : throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, status: 200);
            case 404:
                return null;
            case 429:
            case 503 when answer.RetryAfter is not null:
                throw new SharedLinksMailboxFailure(MailboxFailureKind.Held, Hold(answer.RetryAfter, FindHoldMost), answer.Status);
            default:
                throw new SharedLinksMailboxFailure(MailboxFailureKind.Refused, status: answer.Status, word: Word(answer.Body));
        }
    }

    /// <summary>The bytes of a 200, or the call's failure.</summary>
    private async Task<byte[]> Call(string path, SharedLinkJson body, int seconds, int most, CancellationToken cancel)
    {
        var answer = await Post(path, body, seconds, most, cancel);
        if (answer.Status == 200) return answer.Body;
        var said = Word(answer.Body);
        throw answer.Status switch
        {
            404 when said == "closed" => new SharedLinksMailboxFailure(MailboxFailureKind.Closed, status: 404, word: said),
            404 when said == "no_reader" => new SharedLinksMailboxFailure(MailboxFailureKind.NoReader, status: 404, word: said),
            429 => new SharedLinksMailboxFailure(MailboxFailureKind.Held, Hold(answer.RetryAfter), 429),
            503 when answer.RetryAfter is not null => new SharedLinksMailboxFailure(MailboxFailureKind.Held, Hold(answer.RetryAfter), 503),
            _ => new SharedLinksMailboxFailure(MailboxFailureKind.Refused, status: answer.Status, word: said),
        };
    }

    /// <summary>One call. The caller's own cancel (the app's end) throws <see cref="OperationCanceledException"/>, which is
    /// no answer of the mailbox and counts no fault; the call's time running out, and a transport that the app's end
    /// disposed, are no answer.</summary>
    private async Task<MailboxAnswer> Post(string path, SharedLinkJson body, int seconds, int most, CancellationToken cancel)
    {
        var address = new Uri(channel.GetLeftPart(UriPartial.Path).TrimEnd('/') + "/" + path);
        MailboxAnswer answer;
        try
        {
            answer = await transport.PostAsync(address, Encoding.UTF8.GetBytes(body.Written), most, TimeSpan.FromSeconds(seconds), cancel);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            throw;
        }
        catch (Exception e) when (e is HttpRequestException or IOException or OperationCanceledException or TimeoutException or ObjectDisposedException)
        {
            throw new SharedLinksMailboxFailure(MailboxFailureKind.NoAnswer);
        }
        if (answer.Body.Length > most) throw new SharedLinksMailboxFailure(MailboxFailureKind.NoAnswer);
        return answer;
    }

    /// <summary>The seconds of a Retry-After, from 1 to <paramref name="most"/>; <see cref="RetryDefault"/> when it names
    /// no whole number.</summary>
    internal static int Hold(string? text, int most = RetryMost) =>
        int.TryParse((text ?? "").Trim(), NumberStyles.AllowLeadingSign, CultureInfo.InvariantCulture, out var seconds)
            ? Math.Clamp(seconds, 1, most) : RetryDefault;

    private static string? Word(byte[] body) => SharedLinkMessage.Parse(body)?.Text("error");

    /// <summary>The id of the mailbox's process: 1 to 64 characters of printable ASCII with no space.</summary>
    private static bool IsStart(string text) => text.Length is >= 1 and <= 64 && text.All(c => c is >= '!' and <= '~');
}

/// <summary>**The calls through the system**, as the Mac's ephemeral session: no cookie, no cache, no stored credential,
/// no redirect followed (the 3xx is the answer, which the client refuses), and at most the call's bytes read. The whole
/// call ends at its time, also when each step is slow.</summary>
public sealed class HttpMailboxTransport : ISharedLinksMailboxTransport, IDisposable
{
    private readonly HttpClient http = new(new SocketsHttpHandler
    {
        AllowAutoRedirect = false,
        UseCookies = false,
        Credentials = null,
        PreAuthenticate = false,
        ConnectTimeout = TimeSpan.FromSeconds(10),
        PooledConnectionIdleTimeout = TimeSpan.FromSeconds(60),
        MaxResponseHeadersLength = 64,
    }, disposeHandler: true) { Timeout = Timeout.InfiniteTimeSpan };

    public async Task<MailboxAnswer> PostAsync(Uri address, byte[] body, int most, TimeSpan time, CancellationToken cancel)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(time);
        using var request = new HttpRequestMessage(HttpMethod.Post, address) { Content = new ByteArrayContent(body) };
        request.Content.Headers.ContentType = new MediaTypeHeaderValue("application/json");
        request.Headers.Accept.Add(new MediaTypeWithQualityHeaderValue("application/json"));
        request.Headers.UserAgent.ParseAdd("Founderizer");
        request.Headers.CacheControl = new CacheControlHeaderValue { NoCache = true, NoStore = true };
        using var response = await http.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, limit.Token);
        var retryAfter = response.Headers.TryGetValues("Retry-After", out var values) ? values.FirstOrDefault() : null;
        await using var stream = await response.Content.ReadAsStreamAsync(limit.Token);
        var read = new MemoryStream();
        var chunk = new byte[16_384];
        while (read.Length <= most)
        {
            var count = await stream.ReadAsync(chunk, limit.Token);
            if (count == 0) break;
            read.Write(chunk, 0, count);
        }
        return new MailboxAnswer((int)response.StatusCode, retryAfter, read.ToArray());
    }

    public void Dispose() => http.Dispose();
}

/// <summary>**What the app knows of the mailbox**, for its waits on all boxes (design 4, 3.3): its <c>start</c>, the
/// highest <c>n</c> read of each box, and the boxes that it says are <c>closed</c>, each named again after 5, then 10,
/// 20, 40, and then each 60 seconds.</summary>
public sealed class SharedLinkBoxes
{
    public static readonly IReadOnlyList<TimeSpan> ClosedWaits =
        [TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(20), TimeSpan.FromSeconds(40), TimeSpan.FromSeconds(60)];

    private sealed record ClosedBox(DateTimeOffset Since, int Tries, DateTimeOffset Next);

    private readonly Dictionary<string, long> after = new(StringComparer.Ordinal);
    private readonly Dictionary<string, ClosedBox> closed = new(StringComparer.Ordinal);

    /// <summary>The mailbox's <c>start</c> as the last wait gave it, or null.</summary>
    public string? Start { get; private set; }

    /// <summary>The boxes of the next wait, with their <c>after</c>: each wanted box but a closed one before its next try.</summary>
    public Dictionary<string, long> ToWait(IEnumerable<string> wanted, DateTimeOffset now) =>
        wanted.Where(box => !closed.TryGetValue(box, out var shut) || shut.Next <= now)
              .ToDictionary(box => box, box => after.GetValueOrDefault(box), StringComparer.Ordinal);

    /// <summary>The soonest time that a closed box of <paramref name="wanted"/> is named again.</summary>
    public DateTimeOffset? NextTry(IEnumerable<string> wanted) =>
        wanted.Select(box => closed.TryGetValue(box, out var shut) ? shut.Next : (DateTimeOffset?)null).Where(time => time is not null).Min();

    /// <summary>Since when the box is closed, or null.</summary>
    public DateTimeOffset? ClosedSince(string box) => closed.TryGetValue(box, out var shut) ? shut.Since : null;

    /// <summary>The boxes that this holds an <c>after</c> or a closed state of.</summary>
    public IEnumerable<string> Known => after.Keys.Union(closed.Keys, StringComparer.Ordinal);

    /// <summary>A box that no link and no code reads any more: what this held of it goes, so a long run keeps no state of
    /// each box it ever read. A box read again starts at <c>after</c> 0, as after a new <c>start</c>.</summary>
    public void Forget(string box)
    {
        after.Remove(box);
        closed.Remove(box);
    }

    /// <summary>A wait's answer: a new <c>start</c> sets each <c>after</c> to 0 (spec 4.2) before the answer's own
    /// <c>n</c> count; each named box that is not closed is held again.</summary>
    public void Took(MailboxWait answer, IEnumerable<string> named, DateTimeOffset now)
    {
        if (answer.Start != Start)
        {
            Start = answer.Start;
            after.Clear();
        }
        foreach (var (box, n) in answer.Newest) after[box] = Math.Max(n, after.GetValueOrDefault(box));
        foreach (var box in named)
        {
            if (answer.Closed.Contains(box)) Close(box, now);
            else closed.Remove(box);
        }
    }

    /// <summary><c>404 closed</c>: no named box exists now.</summary>
    public void AllClosed(IEnumerable<string> named, DateTimeOffset now)
    {
        foreach (var box in named) Close(box, now);
    }

    private void Close(string box, DateTimeOffset now)
    {
        var tries = closed.TryGetValue(box, out var shut) ? shut.Tries : 0;
        closed[box] = new ClosedBox(shut?.Since ?? now, tries + 1, now + ClosedWaits[Math.Min(tries, ClosedWaits.Count - 1)]);
    }
}
