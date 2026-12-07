using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>The rules of the live changes, case for case as Tests/FleetCoreTests/LiveChangesTests.swift holds them.</summary>
[TestClass]
public sealed class LiveChangesTests
{
    private static LiveToken T(string text) => LiveToken.Parse(text) ?? throw new AssertFailedException(text);

    [TestMethod]
    public void ATokenIsItsBootAndItsTwoCounts()
    {
        var read = T("b7f3.12.940");
        Assert.AreEqual(("b7f3", 12UL, 940UL, "b7f3.12.940"), (read.Boot, read.State, read.Activity, read.Text));
        var dotted = T("1729.5.7.9");
        Assert.AreEqual(("1729.5", 7UL, 9UL), (dotted.Boot, dotted.State, dotted.Activity));
        foreach (var text in new string?[] { null, "", "b7f3", "b7f3.12", ".12.9", "b7f3..9", "b7f3.12.", "b7f3.x.9",
                                             "b7f3.-1.9", "b7f3.+1.9", "b 7.1.2", "b+7.1.2", "b7f3.1.2\n",
                                             new string('b', 200) + ".1.2", "b.18446744073709551616.1" })
            Assert.IsNull(LiveToken.Parse(text), text);
    }

    [TestMethod]
    public void OnlyTheBootOrTheStateCountWakes()
    {
        var since = T("boot.5.100");
        Assert.IsTrue(T("boot.6.100").Wakes(since));
        Assert.IsTrue(T("other.5.100").Wakes(since));
        Assert.IsFalse(T("boot.5.180").Wakes(since));
        Assert.IsFalse(T("boot.5.100").Wakes(since));
    }

    [TestMethod]
    public void AStateReadCoversAChangeOfItsOwnBootAndCount()
    {
        var change = T("boot.6.5");
        Assert.IsTrue(T("boot.6.0").Covers(change));
        Assert.IsTrue(T("boot.9.0").Covers(change));
        Assert.IsFalse(T("boot.5.9").Covers(change));
        Assert.IsFalse(T("other.9.9").Covers(change));
    }

    [TestMethod]
    public void TheCapLetsOneWakeThroughEveryTwoSecondsAndFoldsTheRest()
    {
        var cap = new WakeCap(2);
        CollectionAssert.AreEqual(new[] { WakeAnswer.Now, WakeAnswer.Later(102), WakeAnswer.Folded, WakeAnswer.Folded },
                                  new[] { cap.Wake(100), cap.Wake(100.5), cap.Wake(101), cap.Wake(101.9) });
        cap.Fired(102);
        var first = cap.Wake(103);
        cap.Fired(104);
        CollectionAssert.AreEqual(new[] { WakeAnswer.Later(104), WakeAnswer.Now, WakeAnswer.Later(108.5) },
                                  new[] { first, cap.Wake(106.5), cap.Wake(107) });
        cap.Reset();
        Assert.AreEqual(WakeAnswer.Now, cap.Wake(107.1));
    }

    [TestMethod]
    public void AFailedWaitWaitsLongerEachTimeFromOneToThirtySeconds()
    {
        foreach (var jitter in new[] { 0.0, 0.5, 1.0 })
        {
            var delays = Enumerable.Range(1, 9).Select(f => WakeBackoff.Delay(f, jitter)).ToArray();
            Assert.IsTrue(delays.All(d => d is >= 1 and <= 30));
            Assert.IsTrue(delays.Zip(delays.Skip(1)).All(p => p.First <= p.Second));
            Assert.IsTrue(delays[^1] >= 24);
        }
        Assert.AreEqual(1, WakeBackoff.Delay(1, 0), 1e-9);
        Assert.AreEqual(1.2, WakeBackoff.Delay(1, 1), 1e-9);
        Assert.AreEqual(4, WakeBackoff.Delay(3, 0.5), 1e-9);
        Assert.AreEqual(12.8, WakeBackoff.Delay(5, 0), 1e-9);
        Assert.AreEqual(30, WakeBackoff.Delay(40, 1), 1e-9);
        Assert.AreEqual(0, WakeBackoff.Delay(0, 1));
    }

    [TestMethod]
    public void AnAnswerEndsTheBackoffAndTheNextWaitAsksFromTheNewestToken()
    {
        var watch = new LiveWatch(T("boot.5.1"));
        CollectionAssert.AreEqual(new double[] { 1, 2, 4 },
                                  new[] { watch.Failed(0.5), watch.Failed(0.5), watch.Failed(0.5) });
        var quiet = T("boot.5.9");
        Assert.AreEqual(WatchStep.Wait, watch.Answered(quiet, 20, 0.5));
        Assert.AreEqual(0, watch.Failures);
        Assert.AreEqual(quiet, watch.Since);
        Assert.AreEqual(1, watch.Failed(0.5));
        var change = T("boot.6.9");
        Assert.AreEqual(WatchStep.Wake, watch.Answered(change, 0.1, 0.5));
        Assert.AreEqual(WatchStep.Wait, watch.Answered(change, 20, 0.5));
        Assert.AreEqual(0, watch.Failures);
        Assert.AreEqual(WatchStep.Wake, watch.Answered(T("again.0.0"), 0.2, 0.5));
    }

    [TestMethod]
    public void AnAnswerThatDidNotWaitIsNotAskedAgainAtOnce()
    {
        var watch = new LiveWatch(T("boot.5.1"));
        var same = T("boot.5.1");
        CollectionAssert.AreEqual(new[] { WatchStep.PauseFor(1), WatchStep.PauseFor(2), WatchStep.PauseFor(4) },
                                  new[] { watch.Answered(same, 0.01, 0.5), watch.Answered(same, 0.01, 0.5),
                                          watch.Answered(same, 0.5, 0.5) });
        Assert.AreEqual(WatchStep.Wake, watch.Answered(T("boot.6.1"), 0.01, 0.5));
        Assert.AreEqual(0, watch.Failures);
    }

    [TestMethod]
    public void TheReadOnTheClockCountsFromTheLastReadWhoeverRanIt()
    {
        Assert.AreEqual(0, LiveChanges.UntilRead(null, 50));
        Assert.AreEqual(2, LiveChanges.UntilRead(49, 50));
        Assert.AreEqual(0, LiveChanges.UntilRead(47, 50));
        Assert.AreEqual(0, LiveChanges.UntilRead(46, 50));
        Assert.AreEqual(3, LiveChanges.UntilRead(50, 50));
    }
}

/// <summary>The outbox and the requests it keeps (FleetCore's Outbox and PendingRequest).</summary>
[TestClass]
public sealed class OutboxTests
{
    private static readonly Uri Hub = new("http://192.0.2.10:8765/");
    private string folder = "";

    [TestInitialize]
    public void Make() => folder = Directory.CreateTempSubdirectory("founderizer-outbox-").FullName;

    [TestCleanup]
    public void Remove() => Directory.Delete(folder, recursive: true);

    private static JsonElement Body(PendingRequest request) => JsonDocument.Parse(request.Body()).RootElement.Clone();

    [TestMethod]
    public void AMessageAnAnswerAndAPressGoAsTheMacSendsThem()
    {
        var message = PendingRequest.New(Hub, "db", "pc", "hello", recipient: "vps", attachments: [3, 4]);
        Assert.AreEqual("ui/messages", message.Route);
        var body = Body(message);
        Assert.AreEqual("hello", body.GetProperty("text").GetString());
        Assert.AreEqual("vps", body.GetProperty("recipient").GetString());
        Assert.AreEqual("db", body.GetProperty("db").GetString());
        Assert.AreEqual(message.RequestIdText, body.GetProperty("request_id").GetString());
        Assert.AreEqual(2, body.GetProperty("attachments").GetArrayLength());
        // The keys are sorted, as the Mac's JSONSerialization sorts them.
        var keys = body.EnumerateObject().Select(p => p.Name).ToArray();
        CollectionAssert.AreEqual(keys.Order(StringComparer.Ordinal).ToArray(), keys);

        var answer = PendingRequest.New(Hub, "db", "pc", "yes", needId: 7);
        Assert.AreEqual("ui/needs/7", answer.Route);
        Assert.AreEqual("yes", Body(answer).GetProperty("answer").GetString());
        var press = PendingRequest.New(Hub, "db", "pc", "Option two", needId: 7, choice: 1);
        Assert.AreEqual(1, Body(press).GetProperty("choice").GetInt64());
        Assert.IsFalse(Body(press).TryGetProperty("answer", out _));
        var ticks = PendingRequest.New(Hub, "db", "pc", "A, B", needId: 7, choices: [2, 0, 2]);
        CollectionAssert.AreEqual(new long[] { 0, 2 }, Body(ticks).GetProperty("choices").EnumerateArray()
                                                                        .Select(e => e.GetInt64()).ToArray());
        // A message carries no signed yes; an answer carries it only with both halves.
        Assert.IsNull(PendingRequest.New(Hub, "db", "pc", "x", statement: "s", signature: "g").Statement);
        Assert.IsFalse(Body(PendingRequest.New(Hub, "db", "pc", "x", needId: 1, statement: "s")).TryGetProperty("statement", out _));
        Assert.AreEqual("s", Body(PendingRequest.New(Hub, "db", "pc", "x", needId: 1, statement: "s", signature: "g"))
                             .GetProperty("statement").GetString());
    }

    [TestMethod]
    public void TheCommandsOfADeviceGoToTheirRoutes()
    {
        var steer = PendingRequest.New(Hub, "db", "pc", "  look at the logs\r\nfirst ", command: OwnerCommand.Steer(5, 2));
        Assert.AreEqual("ui/tasks/5/steer", steer.Route);
        Assert.AreEqual("look at the logs\nfirst", Body(steer).GetProperty("text").GetString());
        Assert.AreEqual(2, Body(steer).GetProperty("expected_attempt").GetInt64());
        var pause = PendingRequest.New(Hub, "db", "pc", "", command: OwnerCommand.Control(5, TaskControl.ResumeCheck));
        Assert.AreEqual("ui/tasks/5/control", pause.Route);
        Assert.AreEqual("resume_check", Body(pause).GetProperty("action").GetString());
        Assert.AreEqual("", Body(pause).GetProperty("note").GetString());
        Assert.ThrowsExactly<OutboxException>(() => PendingRequest.New(Hub, "db", "pc", " ", command: OwnerCommand.Steer(5, 2)).Body());
    }

    [TestMethod]
    public void TheOutboxKeepsOneRequestUntilItsReceipt()
    {
        var outbox = new Outbox(Path.Combine(folder, "deep", "outbox.json"));
        Assert.IsNull(outbox.Load());
        var first = PendingRequest.New(Hub, "db", "pc", "hello \u2028 \u00e9", recipient: "vps",
                                       command: null, attachments: [1]);
        outbox.Save(first);
        outbox.Save(first);                         // the same request again is kept again
        var loaded = outbox.Load()!;
        Assert.IsTrue(loaded.SameRequest(first));
        Assert.AreEqual(first.CreatedAt.ToUnixTimeMilliseconds(), loaded.CreatedAt.ToUnixTimeMilliseconds());
        var second = PendingRequest.New(Hub, "db", "pc", "another", recipient: "vps");
        Assert.AreEqual(OutboxException.Problem.PendingRequest, Assert.ThrowsExactly<OutboxException>(() => outbox.Save(second)).Kind);
        Assert.ThrowsExactly<OutboxException>(() => outbox.Clear(second.RequestId));
        outbox.Clear(first.RequestId);
        Assert.IsNull(outbox.Load());
        outbox.Save(second);
        var command = PendingRequest.New(Hub, "db", "pc", "", command: OwnerCommand.Control(3, TaskControl.Stop));
        outbox.Clear(second.RequestId);
        outbox.Save(command);
        Assert.AreEqual(OwnerCommand.Control(3, TaskControl.Stop), outbox.Load()!.Command);
        if (!OperatingSystem.IsWindows())
            Assert.AreEqual(UnixFileMode.UserRead | UnixFileMode.UserWrite, File.GetUnixFileMode(outbox.File));
    }

    /// <summary>An outbox file of the version before the scopes (one request) opens with every field of its request, and
    /// the file is that same record again whenever one request is left in it, so that the version before still opens it
    /// after a downgrade. The lanes keep each scope's order, and a 422 takes the refused request's words and its scope's
    /// later requests, which never went, but never a request of another scope, which waits for its own receipt.</summary>
    [TestMethod]
    public void LegacySingleRecordUpgradesAndPartitionedScopesPreserveFifoAndScrubSecrets()
    {
        var path = Path.Combine(folder, "upgrade-outbox.json");
        var legacy = PendingRequest.New(Hub, "db", "pc", "legacy answer", needId: 7, choices: [0, 2]);
        File.WriteAllBytes(path, JsonSerializer.SerializeToUtf8Bytes(legacy.ToRecord(), CoreJson.Default.PendingRequestRecord));

        var outbox = new Outbox(path);
        CollectionAssert.AreEqual(legacy.Body(), outbox.Load()!.Body(), "the same request goes, its ticked options too");
        Assert.AreEqual(OutboxScope.Need(7), outbox.Load()!.Scope);

        var nova1 = PendingRequest.New(Hub, "db", "pc", "first hunter2", recipient: "nova");
        var nova2 = PendingRequest.New(Hub, "db", "pc", "second hunter2", recipient: "nova");
        var atlas = PendingRequest.New(Hub, "db", "pc", "safe atlas message", recipient: "atlas");
        outbox.Enqueue(nova1);
        outbox.Enqueue(nova2);
        outbox.Enqueue(atlas);
        CollectionAssert.AreEqual(new[] { nova1.RequestId, nova2.RequestId },
                                  outbox.Load(OutboxScope.Chat("nova")).Select(r => r.RequestId).ToArray());

        var draftsCleared = false;
        var rejected = outbox.RejectSecret(nova1.RequestId, () => draftsCleared = true);
        Assert.IsTrue(draftsCleared);
        Assert.AreEqual("", rejected.Text);
        Assert.IsFalse(File.ReadAllText(path).Contains("hunter2"));
        var remaining = outbox.LoadAll();
        CollectionAssert.AreEqual(new[] { legacy.RequestId, nova1.RequestId, atlas.RequestId },
                                  remaining.Select(r => r.RequestId).ToArray(), "Nova's second message, which never went, left");
        CollectionAssert.AreEqual(legacy.Body(), remaining[0].Body(), "another scope's request stays as it was");
        CollectionAssert.AreEqual(atlas.Body(), remaining[2].Body(), "another scope's request stays as it was");
        Assert.IsNull(remaining[0].Refusal ?? remaining[2].Refusal, "and is not refused: its receipt can still come");

        outbox.Clear(nova1.RequestId);
        outbox.Clear(atlas.RequestId);
        var left = JsonSerializer.Deserialize(File.ReadAllBytes(path), CoreJson.Default.PendingRequestRecord)!;
        CollectionAssert.AreEqual(legacy.Body(), PendingRequest.FromRecord(left).Body(), "one request left is the old record");
    }

    /// <summary>**A full disk never costs the other scopes their requests, nor leaves a refused word on it** (R23's readers
    /// of round 4: a scrub whose new files all failed deleted the only file, and a restart found an empty outbox). No new
    /// file can be written here; after a restart every request of another scope is there with its number and its body,
    /// the refused scope's words are gone from the disk, and its follow-up that never went stays gone. A refused request
    /// whose refusal does not fit in the bytes that its scope had leaves the file.</summary>
    [TestMethod]
    public void AScrubOnAFullDiskKeepsTheOtherScopesAcrossARestart()
    {
        const string secret = "hunter2-secret";
        var atlas = PendingRequest.New(Hub, "db", "pc", "safe status ping", recipient: "atlas");
        var cases = new[]
        {
            (Lane: new[] { PendingRequest.New(Hub, "db", "pc", "use " + secret + " now", recipient: "nova"),
                           PendingRequest.New(Hub, "db", "pc", "and again " + secret, recipient: "nova") },
             Others: new[] { PendingRequest.New(Hub, "db", "pc", "stalled answer", needId: 42), atlas }, KeepsRow: true),
            (Lane: new[] { PendingRequest.New(Hub, "db", "pc", "pw " + secret, recipient: "orla") },
             Others: new[] { atlas }, KeepsRow: false),
        };
        foreach (var (lane, others, keepsRow) in cases)
        {
            var path = Path.Combine(folder, Guid.NewGuid() + ".json");
            var outbox = new Outbox(path);
            foreach (var item in lane.Concat(others)) outbox.Enqueue(item);
            Directory.CreateDirectory(path + ".new"); // no new file can be written
            outbox.RejectSecret(lane[0].RequestId, () => { }, out var written);
            var kept = new Outbox(path).LoadAll();
            CollectionAssert.AreEqual(written.Select(r => r.RequestId).ToArray(), kept.Select(r => r.RequestId).ToArray());
            var unrefused = kept.Where(r => r.Refusal is null).ToList();
            CollectionAssert.AreEqual(others.Select(r => r.RequestId).ToArray(), unrefused.Select(r => r.RequestId).ToArray(),
                                      "a request of another scope was lost");
            for (var i = 0; i < others.Length; i++) CollectionAssert.AreEqual(others[i].Body(), unrefused[i].Body());
            Assert.AreEqual(keepsRow, kept.Any(r => r.RequestId == lane[0].RequestId));
            Assert.IsFalse(File.ReadAllText(path).Contains(secret), "a refused word stayed on the disk");
        }
    }

    /// <summary>**A scrubbed queue that an earlier R23 build left beside the file joins it, and never takes its place**
    /// (the second reader of round 4): after a rollback, a version before the scopes read no file and saved a new request;
    /// the upgrade keeps it with the scrubbed queue. When the file beside it is the queue of before the scrub, the refused
    /// scope's follow-up and its words never come back.</summary>
    [TestMethod]
    public void AScrubbedQueueBesideTheFileJoinsItAfterARollback()
    {
        var path = Path.Combine(folder, "pending.json");
        var outbox = new Outbox(path);
        var recovery = new Outbox(path + ".scrubbed");
        var refused = PendingRequest.New(Hub, "db", "pc", "private hunter2", recipient: "nova");
        var behind = PendingRequest.New(Hub, "db", "pc", "behind hunter2", recipient: "nova");
        var atlas = PendingRequest.New(Hub, "db", "pc", "still waiting", recipient: "atlas");
        var scrubbed = Outbox.WithoutSecret([refused, behind, atlas], refused.RequestId, out _);
        foreach (var item in scrubbed) recovery.Enqueue(item);
        // the version of before the scopes saved its own request alone, after the scrub
        var later = PendingRequest.New(Hub, "db", "pc", "after the rollback", recipient: "nova");
        File.WriteAllBytes(path, JsonSerializer.SerializeToUtf8Bytes(later.ToRecord(), CoreJson.Default.PendingRequestRecord));
        var joined = outbox.LoadAll().Select(r => r.RequestId).ToArray();
        CollectionAssert.AreEquivalent(scrubbed.Append(later).Select(r => r.RequestId).ToArray(), joined, "the later request was lost");
        CollectionAssert.AreEqual(joined, new Outbox(path).LoadAll().Select(r => r.RequestId).ToArray());
        Assert.IsFalse(File.Exists(recovery.File));

        // a stop before the scrub's rename: the file of before it is beside the scrubbed queue
        File.Delete(path);
        foreach (var item in new[] { refused, behind, atlas }) outbox.Enqueue(item);
        foreach (var item in scrubbed) recovery.Enqueue(item);
        CollectionAssert.AreEqual(scrubbed.Select(r => r.RequestId).ToArray(), outbox.LoadAll().Select(r => r.RequestId).ToArray());
        Assert.IsFalse(File.ReadAllText(path).Contains("hunter2"));
    }

    [TestMethod]
    public void ARefusedSecretRemovesTheTextAndTheDrafts()
    {
        var outbox = new Outbox(Path.Combine(folder, "outbox.json"));
        var request = PendingRequest.New(Hub, "db", "pc", "my password is hunter2");
        outbox.Save(request);
        var cleared = false;
        var refused = outbox.RejectSecret(request.RequestId, () => cleared = true);
        Assert.IsTrue(cleared);
        Assert.AreEqual("", refused.Text);
        Assert.AreEqual("", outbox.Load()!.Text);
        Assert.IsNotNull(outbox.Load()!.Refusal);
        Assert.IsFalse(File.ReadAllText(outbox.File).Contains("hunter2"));
    }

    [TestMethod]
    public void ARecordThatDoesNotReadOrIsTooLargeBlocksTheSend()
    {
        var outbox = new Outbox(Path.Combine(folder, "outbox.json"));
        File.WriteAllText(outbox.File, "{\"request_id\": 5}");
        Assert.AreEqual(OutboxException.Problem.InvalidRecord, Assert.ThrowsExactly<OutboxException>(() => outbox.Load()).Kind);
        File.WriteAllBytes(outbox.File, new byte[Outbox.RecordLimit + 1]);
        Assert.ThrowsExactly<OutboxException>(() => outbox.Load());
        File.Delete(outbox.File);
        Assert.ThrowsExactly<OutboxException>(() => outbox.Save(PendingRequest.New(Hub, "db", "pc", new string('x', 70_000))));
    }

    /// <summary>A full outbox refuses the new request alone (R23, both readers of round 2): the requests that wait fill
    /// the file to <see cref="Outbox.QueuedLimit"/>, and a new one throws QueueFull, which the store takes as no fault
    /// of the outbox: the file keeps each request that waits, and each still leaves with its receipt. Before, the same
    /// write threw InvalidRecord, and the store blocked every scope until the app started again.</summary>
    [TestMethod]
    public void AFullOutboxRefusesOnlyTheNewRequest()
    {
        var outbox = new Outbox(Path.Combine(folder, "outbox.json"));
        var words = new string('x', 15_000);
        var kept = new System.Collections.Generic.List<PendingRequest>();
        while (true)
        {
            var next = PendingRequest.New(Hub, "db", "pc", words, recipient: "agent-" + kept.Count);
            try { outbox.Enqueue(next); }
            catch (OutboxException full) when (full.Kind == OutboxException.Problem.QueueFull) { break; }
            kept.Add(next);
            Assert.IsTrue(kept.Count < 64, "the outbox never fills");
        }
        Assert.IsTrue(kept.Count > 1);
        CollectionAssert.AreEqual(kept.Select(r => r.RequestId).ToArray(), outbox.LoadAll().Select(r => r.RequestId).ToArray(),
                                  "a refused request changed the requests that wait");
        // each one that waits still leaves, and then a new request has room again
        outbox.Clear(kept[0].RequestId);
        outbox.Enqueue(PendingRequest.New(Hub, "db", "pc", words, recipient: "nova"));
    }

    [TestMethod]
    public void AReceiptConfirmsOnlyItsOwnRequest()
    {
        var message = PendingRequest.New(Hub, "db", "pc", "hi", attachments: [2]);
        SendReceipt Receipt(string? id = null, string client = "pc", string? recipient = null, long[]? files = null) =>
            new(true, id ?? message.RequestIdText.ToUpperInvariant(), 1, 1, false, client, recipient,
                Attachments: files ?? [2]);
        Assert.IsTrue(message.IsConfirmedBy(Receipt()));                         // the id in any case
        Assert.IsTrue(message.IsConfirmedBy(Receipt(recipient: "manager")));    // no recipient is the manager
        Assert.IsFalse(message.IsConfirmedBy(Receipt(id: Guid.NewGuid().ToString())));
        Assert.IsFalse(message.IsConfirmedBy(Receipt(client: "other")));
        Assert.IsFalse(message.IsConfirmedBy(Receipt(recipient: "vps")));
        Assert.IsFalse(message.IsConfirmedBy(Receipt(files: [])));
        Assert.IsFalse(message.IsConfirmedBy(Receipt() with { Ok = false }));

        var steer = PendingRequest.New(Hub, "db", "pc", "go\r\n", command: OwnerCommand.Steer(4, 2));
        var steered = new ControlReceipt(true, steer.RequestIdText, "pc", false,
                                         Steer: new TaskSteer(1, 4, 2, "go", 1, steer.RequestIdText, "pc"));
        Assert.IsTrue(steer.IsConfirmedBy(steered));
        Assert.IsFalse(steer.IsConfirmedBy(steered with { Steer = steered.Steer! with { Attempt = 3 } }));
        Assert.IsFalse(steer.IsConfirmedBy(steered with { Steer = null }));

        var pause = PendingRequest.New(Hub, "db", "pc", "", command: OwnerCommand.Control(4, TaskControl.Pause));
        var held = new ControlReceipt(true, pause.RequestIdText, "pc", false, Hold: new TaskHold(9, 4, "pause", "requested", 2));
        Assert.IsTrue(pause.IsConfirmedBy(held));
        Assert.IsTrue(pause.IsConfirmedBy(held with { Hold = held.Hold! with { Kind = "stop" } }));
        Assert.IsFalse(pause.IsConfirmedBy(held with { Hold = held.Hold! with { State = "released" } }));
        var resume = PendingRequest.New(Hub, "db", "pc", "", command: OwnerCommand.Control(4, TaskControl.Resume));
        Assert.IsTrue(resume.IsConfirmedBy(held with { RequestId = resume.RequestIdText,
                                                       Hold = held.Hold! with { State = "released" } }));
    }

    [TestMethod]
    public async System.Threading.Tasks.Task AnOldOutboxWithAQuestionAboutARequestReadsAndItsQuestionIsDroppedWithNoWord()
    {
        // The record that a build before Discuss left the product (owner API 1.158) saved: a command of the kind
        // need_talk. It reads, its file goes, and nothing is sent, retried or said. This build's message under a card
        // (need_clarify) is a kind of its own, which reads back whole after a start, so that it can go again: a record
        // that no longer read blocked every write of the PC.
        var path = Path.Combine(folder, "outbox.json");
        var outbox = new Outbox(path);
        outbox.Save(PendingRequest.New(Hub, "db", "pc", "What does B cost?", command: OwnerCommand.Control(6, TaskControl.Pause)));
        var record = File.ReadAllText(path);
        Assert.IsTrue(record.Contains("\"command\":\"control\""), record);
        File.WriteAllText(path, record.Replace("\"command\":\"control\"", "\"command\":\"need_talk\"").Replace("\"action\":\"pause\"", "\"action\":null"));
        Assert.IsNull(outbox.Load());
        Assert.IsFalse(File.Exists(path), "the old question is dropped");
        var talk = PendingRequest.New(Hub, "db", "pc", "What does B cost?", command: OwnerCommand.Talk(6));
        outbox.Save(talk);
        var kept = outbox.Load()!;
        Assert.AreEqual((talk.RequestId, (long?)6, "ui/needs/6/talk"), (kept.RequestId, kept.TalkNeed, kept.Route));
        CollectionAssert.AreEqual(talk.Body(), kept.Body());
        outbox.Clear(talk.RequestId);
        File.WriteAllText(path, record.Replace("\"command\":\"control\"", "\"command\":\"need_talk\""));
        await using var store = new OwnerStore(new StoreSettings { Folder = folder, Keys = new MemoryKeyStore("device-key-1") });
        var s = store.State;
        Assert.AreEqual((null, null, null, (string?)null), (s.Pending, s.StorageError, s.SendError, Screens.PendingBar(s, DateTimeOffset.UtcNow)?.State),
                        "a store that starts with it holds no request and says nothing");
        Assert.IsFalse(File.Exists(path));
    }

    [TestMethod]
    public void ProposalTextPersistsAcrossRestartComparesInSameRequestAndScrubsOn422()
    {
        // CLI-02: ProposalText must survive disk persistence, participate in SameRequest, and be scrubbed on 422.
        var path = Path.Combine(folder, "outbox.json");
        var outbox = new Outbox(path);
        var edited = PendingRequest.New(Hub, "db", "pc", "Send", needId: 7, choice: 0, proposalText: "Edited body");
        outbox.Save(edited);
        var reloaded = outbox.Load()!;
        Assert.AreEqual("Edited body", reloaded.ProposalText);
        CollectionAssert.AreEqual(edited.Body(), reloaded.Body());
        Assert.IsTrue(edited.SameRequest(reloaded));
        Assert.IsFalse(edited.SameRequest(edited with { ProposalText = "Other body" }));

        var scrubbed = Outbox.WithoutSecret([reloaded], reloaded.RequestId, out var refused);
        Assert.IsNull(refused.ProposalText);
        Assert.AreEqual("", refused.Text);
        Assert.IsNull(scrubbed.Single().ProposalText);

        // Single-pass IEnumerable<long> steps must not be enumerated twice in PendingRequest.New.
        var calls = 0;
        System.Collections.Generic.IEnumerable<long> Once() { calls++; yield return 1; }
        var stepped = PendingRequest.New(Hub, "db", "pc", "words", needId: 8, steps: Once(), stepsWithWords: true);
        Assert.AreEqual(1, calls);
        Assert.IsTrue(stepped.StepsWithWords);
        CollectionAssert.AreEqual(new[] { 1L }, stepped.Steps!.ToArray());

        // Empty proposalText normalizes to null so SameRequest aligns with Body().
        var emptyProposal = PendingRequest.New(Hub, "db", "pc", "Send", needId: 7, choice: 0, proposalText: "");
        Assert.IsNull(emptyProposal.ProposalText);

        // Legacy outbox JSON without "proposal_text" loads cleanly with ProposalText == null.
        var legacyPath = Path.Combine(folder, "legacy-outbox.json");
        var legacyId = Guid.NewGuid().ToString("D");
        File.WriteAllText(legacyPath, $$"""
            {"request_id":"{{legacyId}}","hub":"{{Hub}}","database":"db","need_id":7,"choice":0,"choices":null,
             "recipient":null,"command":null,"command_target":0,"command_attempt":0,"command_action":null,
             "replaces_request_id":null,"attachments":[],"statement":null,"signature":null,"text":"Send",
             "created_at":1000.0,"client":"pc"}
            """);
        var legacy = new Outbox(legacyPath).Load()!;
        Assert.AreEqual(legacyId, legacy.RequestIdText);
        Assert.IsNull(legacy.ProposalText);

        // When command != null, PendingRequest.New clears all answer-only fields.
        var cmd = PendingRequest.New(Hub, "db", "pc", "pause", needId: 7, choice: 0, proposalText: "x",
                                     choices: [0], steps: [0], stepsWithWords: true, statement: "s", signature: "g",
                                     command: OwnerCommand.Control(1, TaskControl.Pause));
        Assert.IsNull(cmd.NeedId);
        Assert.IsNull(cmd.Choice);
        Assert.IsNull(cmd.ProposalText);
        Assert.IsNull(cmd.Choices);
        Assert.IsNull(cmd.Steps);
        Assert.IsFalse(cmd.StepsWithWords);
        Assert.IsNull(cmd.Statement);
        Assert.IsNull(cmd.Signature);
    }
}
