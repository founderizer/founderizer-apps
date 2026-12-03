using System;
using System.Diagnostics;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The time limits of a request that moves a file's bytes (the Mac's Attachments.swift fileWhole, fileIdle and
/// uploadIdle): a file has 10 minutes in all and its own limit with no data; every other request keeps its own. The
/// tests set the limits small through <see cref="HubClientOptions"/>, so none waits 30 seconds.</summary>
[TestClass]
public sealed class FileLimitTests
{
    private const string Key = "k", Db = "gen";

    /// <summary>The bytes of a file of <paramref name="size"/>, and how the hub describes them.</summary>
    private static (byte[] Data, MessageAttachment File) Made(int size)
    {
        var data = new byte[size];
        for (var i = 0; i < size; i++) data[i] = (byte)('a' + i % 26);
        var hash = Convert.ToHexStringLower(SHA256.HashData(data));
        return (data, new MessageAttachment(8, "note.txt", "text/plain", size, hash, 1.0));
    }

    /// <summary>The hub's receipt of an upload of <paramref name="file"/>, and that answer as the loopback hub writes it.</summary>
    private static string ReceiptJson(MessageAttachment file) =>
        $$"""{"id":{{file.Id}},"name":"{{file.Name}}","mime":"{{file.Mime}}","size":{{file.Size}},"sha256":"{{file.Sha256}}","created":1.0}""";

    private static byte[] Receipt(MessageAttachment file) => LoopbackHub.Json(200, ReceiptJson(file));

    private static Task Upload(HubClient client, Uri hub, byte[] data) =>
        client.UploadAsync(hub, Key, Db, data, "note.txt", "text/plain", Guid.NewGuid(), "pc-test");

    /// <summary>How long <paramref name="call"/> took, and what it threw (null when it gave an answer).</summary>
    private static async Task<(double Seconds, Exception? Error)> Timed(Func<Task> call)
    {
        var clock = Stopwatch.StartNew();
        try
        {
            await call();
            return (clock.Elapsed.TotalSeconds, null);
        }
        catch (Exception e)
        {
            return (clock.Elapsed.TotalSeconds, e);
        }
    }

    /// <summary>Bug that this catches: an upload or a download keeps a knowledge file's limit (90 s in all) or a read's
    /// (15 s), so a file of 25 MiB fails below about 2.3 Mbit/s, and each Try again fails the same way. So a file request
    /// waits for a hub that answers after longer than a read's and a knowledge file's limits, but within its own: an
    /// upload, whose limit with no data grows with its size, and a download.</summary>
    [TestMethod]
    public async Task A_file_request_waits_longer_than_a_read_and_a_knowledge_file()
    {
        var (data, file) = Made(100_000);
        using var hub = new LoopbackHub(async (_, stream, stop) =>
        {
            await Task.Delay(TimeSpan.FromSeconds(2.5), stop);
            await stream.WriteAsync(Receipt(file), stop);
        });
        using var client = new HubClient(new HubClientOptions
        {
            RequestTimeout = TimeSpan.FromMilliseconds(500), KnowledgeTimeout = TimeSpan.FromSeconds(1),
            FileIdle = TimeSpan.FromSeconds(1), FileWhole = TimeSpan.FromSeconds(20),
        });
        // The upload's limit with no data: 1 s, and its 100 000 bytes at 0.2 Mbit/s, 4 s: 5 s.
        var (took, failed) = await Timed(() => Upload(client, hub.Address, data));
        Assert.IsNull(failed, $"the upload waits 2.5 s with no data, within its 5 s; it ended after {took:0.0} s: {failed?.Message}");
        var (part, described) = Made(10_000);
        using var slow = new LoopbackHub(async (_, stream, stop) =>
        {
            await Task.Delay(TimeSpan.FromSeconds(2), stop);
            await stream.WriteAsync(LoopbackHub.Raw(200, part), stop);
        });
        using var download = new HubClient(new HubClientOptions
        {
            RequestTimeout = TimeSpan.FromMilliseconds(500), KnowledgeTimeout = TimeSpan.FromSeconds(1),
            FileIdle = TimeSpan.FromSeconds(4), FileWhole = TimeSpan.FromSeconds(20),
        });
        CollectionAssert.AreEqual(part, await download.AttachmentAsync(slow.Address, Key, Db, described),
                                  "the download waits 2 s for the answer's head, within its 4 s");
    }

    /// <summary>Bug that this catches: a file request has no limit with no data (HttpClient has none), so a hub or a link
    /// that stalls holds the request for its whole limit, 10 minutes, before the owner can press Try again. So a stall
    /// ends at the limit with no data, well before the whole one, with the words of a hub that did not answer: a download
    /// whose answer sends its head and then nothing, and an upload whose hub takes the bytes and answers nothing. A cancel
    /// of the caller still ends a file request at once, as itself.</summary>
    [TestMethod]
    public async Task A_stall_ends_at_the_limit_with_no_data()
    {
        var (data, file) = Made(1_000);
        using var hub = new LoopbackHub(async (seen, stream, stop) =>
        {
            if (seen.Method == "GET")
            {
                var head = LoopbackHub.Raw(200, data);
                await stream.WriteAsync(head.AsMemory(0, head.Length - data.Length + 10), stop);     // the head, and 10 bytes
            }
            await Task.Delay(Timeout.Infinite, stop);
        });
        using var client = new HubClient(new HubClientOptions { FileIdle = TimeSpan.FromSeconds(1), FileWhole = TimeSpan.FromSeconds(8) });
        foreach (var (name, call) in new (string, Func<Task>)[]
                 {
                     ("a download", () => client.AttachmentAsync(hub.Address, Key, Db, file)),
                     ("an upload", () => Upload(client, hub.Address, data)),
                 })
        {
            var (seconds, error) = await Timed(call);
            Assert.AreEqual(HubErrorKind.NoAnswer, (error as HubException)?.Kind, name);
            Assert.AreEqual("Your hub did not answer. Check that its server is on.", error!.Message, name);
            Assert.IsTrue(seconds is >= 0.9 and < 5, $"{name} ended after {seconds:0.0} s");
        }
        using var waits = new HubClient(new HubClientOptions { FileIdle = TimeSpan.FromSeconds(6), FileWhole = TimeSpan.FromSeconds(8) });
        using var caller = new CancellationTokenSource(TimeSpan.FromMilliseconds(300));
        var (cancelled, why) = await Timed(() => waits.AttachmentAsync(hub.Address, Key, Db, file, cancel: caller.Token));
        Assert.IsInstanceOfType<OperationCanceledException>(why, "the caller's cancel is its own");
        Assert.IsTrue(cancelled < 3, $"the cancel ended it after {cancelled:0.0} s");
    }

    /// <summary>Bug that this catches: the limit with no data counts from the start and not from the last data, so a slow
    /// file that moves all the time ends after it (30 s) and never arrives. So a download whose bytes come in parts, with
    /// waits shorter than the limit and in all longer than it, arrives whole.</summary>
    [TestMethod]
    public async Task A_slow_file_that_always_moves_does_not_end_at_the_limit_with_no_data()
    {
        var (data, file) = Made(5_000);
        using var hub = new LoopbackHub(async (_, stream, stop) =>
        {
            var whole = LoopbackHub.Raw(200, data);
            var head = whole.Length - data.Length;
            await stream.WriteAsync(whole.AsMemory(0, head), stop);
            for (var at = 0; at < data.Length; at += 1_000)
            {
                await Task.Delay(TimeSpan.FromSeconds(1), stop);
                await stream.WriteAsync(whole.AsMemory(head + at, 1_000), stop);
                await stream.FlushAsync(stop);
            }
        });
        using var client = new HubClient(new HubClientOptions { FileIdle = TimeSpan.FromSeconds(3), FileWhole = TimeSpan.FromSeconds(20) });
        var (seconds, error) = await Timed(async () => CollectionAssert.AreEqual(data, await client.AttachmentAsync(hub.Address, Key, Db, file)));
        Assert.IsNull(error, $"the slow file ended after {seconds:0.0} s: {error?.Message}");
        Assert.IsTrue(seconds > 4, $"it took {seconds:0.0} s, longer than the limit with no data");
    }

    /// <summary>A slow link for an upload's bytes: it takes 0.25 s for each 64 KiB that one write gives it, and it stops at
    /// the request's stop.</summary>
    private sealed class SlowLink : Stream
    {
        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override async ValueTask WriteAsync(ReadOnlyMemory<byte> buffer, CancellationToken cancel = default) =>
            await Task.Delay(TimeSpan.FromSeconds(0.25 * buffer.Length / 65_536), cancel);

        public override Task WriteAsync(byte[] buffer, int offset, int count, CancellationToken cancel) =>
            WriteAsync(buffer.AsMemory(offset, count), cancel).AsTask();
    }

    /// <summary>A hub behind a <see cref="SlowLink"/>, with no socket: it takes the upload's bytes through the link, then
    /// answers the receipt of <paramref name="file"/>.</summary>
    private sealed class SlowUpload(MessageAttachment file) : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancel)
        {
            await request.Content!.CopyToAsync(new SlowLink(), cancel);
            return new HttpResponseMessage(HttpStatusCode.OK) { Content = new StringContent(ReceiptJson(file), Encoding.UTF8, "application/json") };
        }
    }

    /// <summary>Bug that this catches: an upload counts its data only at its start (its bytes go in one write, or no chunk
    /// starts its limit with no data again), so a file whose bytes move all the time on a slow link ends at that limit
    /// and never goes, which is the fault that these limits fix. So an upload whose link takes each chunk of 64 KiB in
    /// 0.25 s, 4 s for its 1 MiB, goes with a limit with no data of 2 s (a floor so high that the held bytes add
    /// nothing).</summary>
    [TestMethod]
    public async Task An_upload_that_always_moves_does_not_end_at_the_limit_with_no_data()
    {
        var (data, file) = Made(16 * 65_536);
        using var client = new HubClient(new SlowUpload(file), new HubClientOptions
        {
            FileIdle = TimeSpan.FromSeconds(2), FileWhole = TimeSpan.FromSeconds(30), UploadFloor = 1e12,
        });
        var (seconds, error) = await Timed(() => Upload(client, new Uri("http://hub.invalid:8765/"), data));
        Assert.IsNull(error, $"the upload ended after {seconds:0.0} s: {error?.Message}");
        Assert.IsTrue(seconds > 3, $"it took {seconds:0.0} s, longer than the limit with no data");
    }

    /// <summary>Bug that this catches: an upload's limit with no data leaves out the bytes that the socket holds before
    /// they go out (at most 4 MiB), so a voice note of 3.6 MB on a slow link ends while it still goes; or it counts them
    /// as bits, or with no cap, so a stalled upload waits up to 10 minutes. The Mac's uploadIdle: 30 s, and those bytes at
    /// 0.2 Mbit/s, never more than the whole 600 s.</summary>
    [TestMethod]
    public void An_uploads_limit_with_no_data_is_the_Macs()
    {
        foreach (var (bytes, seconds) in new (long, double)[]
                 {
                     (0, 30), (-5, 30), (1_000_000, 70), (4L << 20, 197.77216), (25L << 20, 197.77216),
                 })
            Assert.AreEqual(seconds, MessageAttachment.UploadIdle(bytes).TotalSeconds, 0.001, $"{bytes} bytes");
        Assert.AreEqual(12.0, MessageAttachment.UploadIdle(25L << 20, TimeSpan.FromSeconds(1), TimeSpan.FromSeconds(12), MessageAttachment.UploadFloor)
                                               .TotalSeconds, 0.001, "never more than the whole limit");
    }

    /// <summary>Bug that this catches: the file limits reach every request, so a knowledge file waits 30 s, or 10 minutes,
    /// for a hub that does not answer, and the app's line that the hub did not answer comes late. So with a hub that never
    /// answers, a knowledge file ends at its own limit, before a file's. (A read's own limit: ClientTests'
    /// AHubThatDoesNotAnswerInTimeIsNoAnswer.)</summary>
    [TestMethod]
    public async Task A_knowledge_file_keeps_its_own_limit()
    {
        using var hub = new LoopbackHub(_ => null);
        using var client = new HubClient(new HubClientOptions
        {
            KnowledgeTimeout = TimeSpan.FromMilliseconds(800), FileIdle = TimeSpan.FromSeconds(4), FileWhole = TimeSpan.FromSeconds(8),
        });
        var (seconds, error) = await Timed(() => client.KnowledgeAsync(hub.Address, Key, Db, "people.md"));
        Assert.AreEqual(HubErrorKind.NoAnswer, (error as HubException)?.Kind);
        Assert.IsTrue(seconds < 2.5, $"the knowledge file ended after {seconds:0.0} s");
    }
}
