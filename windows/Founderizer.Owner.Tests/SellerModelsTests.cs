using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Net.Http;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Owner.Agents;
using Founderizer.Owner.Reads;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Owner.Tests;

/// <summary>**<see cref="SellerModels"/> parsing, prefix stripping, and bounded secret-free HTTP reads** (Wave C L7d-1;
/// the Mac's <c>SellerModels.swift</c>, round 2 item 18). All HTTP tests run strictly in-process with a fake
/// <see cref="HttpMessageHandler"/> — zero network access.</summary>
[TestClass]
public sealed class SellerModelsTests
{
    private sealed record SentRequest(HttpMethod Method, Uri? RequestUri, string[] Accept, string? Authorization, bool HasCookie);

    private sealed class FakeHandler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> respond) : HttpMessageHandler
    {
        public List<SentRequest> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(new SentRequest(
                request.Method,
                request.RequestUri,
                request.Headers.Accept.Select(a => a.MediaType ?? "").ToArray(),
                request.Headers.Authorization?.ToString(),
                request.Headers.Contains("Cookie")));
            return respond(request, cancellationToken);
        }
    }

    /// <summary>A stream with unknown length that counts how many bytes were read so tests can verify the 4 MiB response
    /// cap aborts without buffering an unbounded body.</summary>
    private sealed class RepeatingStream(int totalBytes) : Stream
    {
        private int remaining = totalBytes;
        public int BytesRead { get; private set; }
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override int Read(byte[] buffer, int offset, int count)
        {
            var n = Math.Min(count, remaining);
            if (n == 0) return 0;
            Array.Fill(buffer, (byte)'a', offset, n);
            remaining -= n;
            BytesRead += n;
            return n;
        }

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var n = Math.Min(buffer.Length, remaining);
            if (n == 0) return ValueTask.FromResult(0);
            buffer.Span[..n].Fill((byte)'a');
            remaining -= n;
            BytesRead += n;
            return ValueTask.FromResult(n);
        }
    }

    /// <summary>A non-seekable stream over an exact byte array so <see cref="StreamContent"/> omits Content-Length.</summary>
    private sealed class UnboundedBytesStream(byte[] data) : Stream
    {
        private int position;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        public override int Read(Span<byte> buffer)
        {
            var n = Math.Min(buffer.Length, data.Length - position);
            if (n == 0) return 0;
            data.AsSpan(position, n).CopyTo(buffer);
            position += n;
            return n;
        }

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default)
        {
            cancellationToken.ThrowIfCancellationRequested();
            return ValueTask.FromResult(Read(buffer.Span));
        }
    }

    /// <summary>A stream that yields one partial JSON chunk and throws <see cref="IOException"/> on the next read.</summary>
    private sealed class FailingMidStream : Stream
    {
        private bool sentFirst;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        public override int Read(byte[] buffer, int offset, int count)
        {
            if (sentFirst) throw new IOException("connection reset mid-stream");
            sentFirst = true;
            var prefix = "{\"data\":[{\"id\":"u8;
            var n = Math.Min(count, prefix.Length);
            prefix[..n].CopyTo(buffer.AsSpan(offset, n));
            return n;
        }

        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) =>
            ValueTask.FromResult(Read(buffer.Span));

        public override int Read(Span<byte> buffer)
        {
            if (sentFirst) throw new IOException("connection reset mid-stream");
            sentFirst = true;
            var prefix = "{\"data\":[{\"id\":"u8;
            var n = Math.Min(buffer.Length, prefix.Length);
            prefix[..n].CopyTo(buffer);
            return n;
        }
    }

    /// <summary>**<see cref="SellerModels.Names(string, ModelProvider)"/> decodes each seller's schema and rejects
    /// corrupt or null-element payloads**. Bugs caught: crashing with <see cref="NullReferenceException"/> on
    /// <c>{"data": [null]}</c> or <c>{"models": [null]}</c> under .NET 10 STJ, reading OpenRouter's schema for Ollama
    /// Cloud, or accepting a list for a non-seller provider like Gemini.</summary>
    [TestMethod]
    public void Names_parses_each_seller_schema_and_rejects_null_entries_or_corrupt_json()
    {
        var openRouter = SellerModels.Names("""{"data": [{"id": "qwen/qwen3.8-max", "extra": 1}, {"id": "google/gemini-4-carbon"}]}""",
                                            ModelProvider.OpenRouter);
        Assert.IsNotNull(openRouter);
        CollectionAssert.AreEquivalent(new[] { "qwen/qwen3.8-max", "google/gemini-4-carbon" }, openRouter.ToList());

        var openCodeGo = SellerModels.Names(Encoding.UTF8.GetBytes("""{"data": [{"id": "kimi-k3"}]}"""), ModelProvider.OpenCodeGo);
        Assert.IsNotNull(openCodeGo);
        CollectionAssert.AreEquivalent(new[] { "kimi-k3" }, openCodeGo.ToList());

        var ollama = SellerModels.Names("""{"models": [{"name": "glm-5.2", "model": "glm-5.2"}]}""", ModelProvider.OllamaCloud);
        Assert.IsNotNull(ollama);
        CollectionAssert.AreEquivalent(new[] { "glm-5.2" }, ollama.ToList());

        var empty = SellerModels.Names("""{"data": []}""", ModelProvider.OpenRouter);
        Assert.IsNotNull(empty);
        Assert.AreEqual(0, empty.Count, "an empty list is valid and distinct from an unread failure");

        // Unsupported providers always return null
        Assert.IsNull(SellerModels.Names("""{"data": [{"id": "gemini-3.1-pro"}]}""", ModelProvider.Gemini));
        Assert.IsNull(SellerModels.Names("""{"data": [{"id": "grok-4.7"}]}""", ModelProvider.Grok));
        Assert.IsNull(SellerModels.Names("""{"data": [{"id": "local-7b"}]}""", ModelProvider.Own));

        // Corrupt JSON, wrong shape, missing required fields, and [null] array elements return null cleanly
        foreach (var bad in new[]
                 {
                     "",
                     "not json",
                     "null",
                     "{}",
                     """{"data": null}""",
                     """{"data": [null]}""",
                     """{"data": [{}]}""",
                     """{"data": [{"id": null}]}""",
                     """{"data": [{"id": 123}]}""",
                     """{"models": [{"name": "glm-5.2"}]}""",
                 })
            Assert.IsNull(SellerModels.Names(bad, ModelProvider.OpenRouter), "OpenRouter bad: " + bad);

        foreach (var bad in new[]
                 {
                     "",
                     "not json",
                     """{"models": null}""",
                     """{"models": [null]}""",
                     """{"models": [{}]}""",
                     """{"models": [{"name": null}]}""",
                     """{"data": [{"id": "glm-5.2"}]}""",
                 })
            Assert.IsNull(SellerModels.Names(bad, ModelProvider.OllamaCloud), "OllamaCloud bad: " + bad);
    }

    /// <summary>**<see cref="SellerModels.SellerName"/> strips the provider prefix once and trims whitespace including
    /// zero-width spaces**. Bugs caught: leaving <c>openrouter/</c> attached so every pasted name fails the seller's list
    /// check, stripping an unrelated prefix like <c>qwen/</c>, or leaving U+200B from a web copy.</summary>
    [TestMethod]
    public void SellerName_strips_only_the_providers_prefix_and_trims()
    {
        Assert.AreEqual("qwen/qwen3.8-max", SellerModels.SellerName("openrouter/qwen/qwen3.8-max", ModelProvider.OpenRouter));
        Assert.AreEqual("qwen/qwen3.8-max", SellerModels.SellerName("  qwen/qwen3.8-max\u200B\n", ModelProvider.OpenRouter));
        Assert.AreEqual("glm-5.2", SellerModels.SellerName(" ollama-cloud/glm-5.2 ", ModelProvider.OllamaCloud));
        Assert.AreEqual("kimi-k3", SellerModels.SellerName("opencode-go/kimi-k3", ModelProvider.OpenCodeGo));
        Assert.AreEqual("grok-4.7", SellerModels.SellerName(" grok-4.7 ", ModelProvider.Grok));
        Assert.AreEqual("local-7b", SellerModels.SellerName("own/local-7b", ModelProvider.Own));
        Assert.AreEqual("openrouter/qwen/qwen3.8-max", SellerModels.SellerName("openrouter/qwen/qwen3.8-max", ModelProvider.OllamaCloud),
                        "never strips another provider's prefix");
    }

    /// <summary>**<see cref="SellerModels.ReadAsync"/> sends only <c>Accept: application/json</c> with no credentials,
    /// makes zero requests for non-sellers, returns null on non-200 / network error / oversized body, and honors caller
    /// cancellation**. Bugs caught: leaking an Authorization header to a third-party seller, OOMing on a huge response,
    /// calling HTTP for Gemini/Grok/Own, or swallowing caller cancellation so a stale check overwrites a new page.</summary>
    [TestMethod]
    public async Task ReadAsync_sends_no_auth_bounds_response_and_handles_errors_and_cancellation()
    {
        // 1. 200 OK sends Accept: application/json, no Authorization header, exact ModelsList URL
        using var okHandler = new FakeHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StringContent("""{"data": [{"id": "qwen/qwen3.8-max"}]}""", Encoding.UTF8, "application/json"),
        }));
        using var okHttp = new HttpClient(okHandler);
        var models = await SellerModels.ReadAsync(ModelProvider.OpenRouter, okHttp);
        Assert.IsNotNull(models);
        Assert.IsTrue(models.Contains("qwen/qwen3.8-max"));
        Assert.AreEqual(1, okHandler.Requests.Count);
        var sent = okHandler.Requests[0];
        Assert.AreEqual(HttpMethod.Get, sent.Method);
        Assert.AreEqual(ModelProvider.OpenRouter.ModelsList(), sent.RequestUri);
        Assert.IsTrue(sent.Accept.Contains("application/json"), "Accept: application/json");
        Assert.IsNull(sent.Authorization, "no Authorization header may ever be sent");
        Assert.IsFalse(sent.HasCookie, "no Cookie header may ever be sent");

        // 2. Providers without ModelsList make zero HTTP calls
        using var zeroHandler = new FakeHandler((_, _) => throw new AssertFailedException("must not make HTTP call"));
        using var zeroHttp = new HttpClient(zeroHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.Gemini, zeroHttp));
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.Grok, zeroHttp));
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.Own, zeroHttp));
        Assert.AreEqual(0, zeroHandler.Requests.Count);

        // 3. Non-200 status returns null
        using var errHandler = new FakeHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.ServiceUnavailable)
        {
            Content = new StringContent("""{"data": [{"id": "qwen/qwen3.8-max"}]}""", Encoding.UTF8, "application/json"),
        }));
        using var errHttp = new HttpClient(errHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenRouter, errHttp));

        // 4. Network failure returns null
        using var netHandler = new FakeHandler((_, _) => Task.FromException<HttpResponseMessage>(new HttpRequestException("offline")));
        using var netHttp = new HttpClient(netHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OllamaCloud, netHttp));

        // 5. Oversized Content-Length returns null without reading body
        var headerStream = new RepeatingStream(SellerModels.ResponseLimit + 1024);
        using var bigHeaderHandler = new FakeHandler((_, _) =>
        {
            var resp = new HttpResponseMessage(HttpStatusCode.OK) { Content = new StreamContent(headerStream) };
            resp.Content.Headers.ContentLength = SellerModels.ResponseLimit + 1;
            return Task.FromResult(resp);
        });
        using var bigHeaderHttp = new HttpClient(bigHeaderHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenCodeGo, bigHeaderHttp));
        Assert.AreEqual(0, headerStream.BytesRead, "oversized Content-Length rejects before reading stream");

        // 6. Oversized chunked stream (no Content-Length) aborts as soon as ResponseLimit is crossed
        var chunkedStream = new RepeatingStream(SellerModels.ResponseLimit + 1024 * 1024);
        using var bigStreamHandler = new FakeHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StreamContent(chunkedStream),
        }));
        using var bigStreamHttp = new HttpClient(bigStreamHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenCodeGo, bigStreamHttp));
        Assert.IsLessThan(SellerModels.ResponseLimit + 64 * 1024, chunkedStream.BytesRead,
                          "stream reading stops immediately upon crossing ResponseLimit");

        // 7. Lying Content-Length (claims small body, actually streams > ResponseLimit) still enforces streaming cap
        var lyingStream = new RepeatingStream(SellerModels.ResponseLimit + 1024 * 1024);
        using var lyingHandler = new FakeHandler((_, _) =>
        {
            var resp = new HttpResponseMessage(HttpStatusCode.OK) { Content = new StreamContent(lyingStream) };
            resp.Content.Headers.ContentLength = 64;
            return Task.FromResult(resp);
        });
        using var lyingHttp = new HttpClient(lyingHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenRouter, lyingHttp));
        Assert.IsLessThan(SellerModels.ResponseLimit + 64 * 1024, lyingStream.BytesRead,
                          "lying Content-Length cannot bypass the 4 MiB streaming cap");

        // 8. Exact ResponseLimit boundary: exact 4 MiB body succeeds, 4 MiB + 1 byte is rejected
        const string head = """{"data":[{"id":"qwen/qwen3.8-max"}]""";
        var exactBody = new byte[SellerModels.ResponseLimit];
        Encoding.UTF8.GetBytes(head, exactBody);
        exactBody.AsSpan(head.Length, exactBody.Length - head.Length - 1).Fill((byte)' ');
        exactBody[^1] = (byte)'}';
        using var exactHandler = new FakeHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new ByteArrayContent(exactBody),
        }));
        using var exactHttp = new HttpClient(exactHandler);
        var exactModels = await SellerModels.ReadAsync(ModelProvider.OpenRouter, exactHttp);
        Assert.IsNotNull(exactModels, "body of exact ResponseLimit bytes must be accepted");
        Assert.IsTrue(exactModels.Contains("qwen/qwen3.8-max"));

        var overByOne = new byte[SellerModels.ResponseLimit + 1];
        Encoding.UTF8.GetBytes(head, overByOne);
        overByOne.AsSpan(head.Length, overByOne.Length - head.Length - 1).Fill((byte)' ');
        overByOne[^1] = (byte)'}';
        using var overByOneHandler = new FakeHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StreamContent(new UnboundedBytesStream(overByOne)),
        }));
        using var overByOneHttp = new HttpClient(overByOneHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenRouter, overByOneHttp),
                      "streamed body of ResponseLimit + 1 bytes must be rejected");

        // 9. Mid-stream IOException returns null cleanly
        using var ioHandler = new FakeHandler((_, _) => Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new StreamContent(new FailingMidStream()),
        }));
        using var ioHttp = new HttpClient(ioHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenRouter, ioHttp));

        // 10. Request timeout (TaskCanceledException when caller did not cancel) returns null
        using var timeoutHandler = new FakeHandler((_, _) => Task.FromException<HttpResponseMessage>(new TaskCanceledException("timed out")));
        using var timeoutHttp = new HttpClient(timeoutHandler);
        Assert.IsNull(await SellerModels.ReadAsync(ModelProvider.OpenRouter, timeoutHttp));

        // 11. Caller cancellation propagates OperationCanceledException (not mistaken for seller offline)
        using var cts = new CancellationTokenSource();
        cts.Cancel();
        using var cancelHandler = new FakeHandler((_, token) =>
        {
            token.ThrowIfCancellationRequested();
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK));
        });
        using var cancelHttp = new HttpClient(cancelHandler);
        await Assert.ThrowsAsync<OperationCanceledException>(
            () => SellerModels.ReadAsync(ModelProvider.OpenRouter, cancelHttp, cts.Token));
    }
}
