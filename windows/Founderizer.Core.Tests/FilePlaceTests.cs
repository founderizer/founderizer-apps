using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>A staged file's number names its file on the hub and the database that gave it only (the Mac's
/// forgetFilesOfAnotherFleet and freshFiles): a file that went up to hub A, then Use of hub B, goes up again to B before
/// its message, and the message names B's number, never A's.</summary>
[TestClass]
public sealed class FilePlaceTests
{
    private string folder = "";
    private FakeHub a = null!;
    private FakeHub b = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-file-place-").FullName;
        a = new FakeHub();
        b = new FakeHub();
        // Hub B gives its uploads the number 9, and hub A the number 7: the numbers say which hub a message names.
        b.Gate = seen => seen.Method == "POST" && seen.Target.StartsWith("/ui/attachments", StringComparison.Ordinal)
            ? LoopbackHub.Json(200, $$"""{"id":9,"name":"{{seen.Header("X-Fleet-Name")}}","mime":"{{seen.Header("Content-Type")}}","size":{{seen.Body.Length}},"sha256":"{{Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(seen.Body))}}","created":{{b.TimeText}}}""")
            : null;
    }

    [TestCleanup]
    public void Remove()
    {
        a.Dispose();
        b.Dispose();
        Directory.Delete(folder, recursive: true);
    }

    private OwnerStore Launch() => new(new StoreSettings
    {
        Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1",
        Client = new HubClientOptions(),
    });

    private static long[] Files(JsonElement body) =>
        body.TryGetProperty("attachments", out var files) ? files.EnumerateArray().Select(f => f.GetInt64()).ToArray() : [];

    /// <summary>A file staged for a message and one for an answer go up to hub A (number 7); then Use of hub B, whose
    /// database has the same name: Send and the answer each upload their file to B first, under its own request number,
    /// and name B's number (9), never A's; hub A gets no write. The same after a start of the app between the upload
    /// and Use (staged.json keeps each file's place), and for a file kept before its place was kept (no place: it goes
    /// up again). The bugs that this catches: a message that names the number of another hub, which there is no file
    /// or another one; the place told by the database alone; a file with no place taken as one of the hub of now; and
    /// the place lost between starts.</summary>
    [TestMethod]
    [DataRow(false, false)]
    [DataRow(true, false)]
    [DataRow(true, true)]
    public async Task AFileOfHubAGoesUpToHubBBeforeItsMessageAndNeverNamesAsNumber(bool restart, bool older)
    {
        var note = "a note for the manager"u8.ToArray();
        var plan = "# The plan"u8.ToArray();
        var here = StoreState.FilePlace(a.Address, a.Db);
        OwnerStore? open = Launch();
        try
        {
            var store = open;
            await store.ConnectAsync(a.Address.ToString());
            store.Unlock();
            await store.RefreshAsync();
            Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", note));
            Assert.IsNull(await store.AddFileAsync("need:2", "plan.md", plan));
            var ids = new[] { "agent:manager", "need:2" }.Select(c => store.State.Staged[c].Single()).ToList();
            foreach (var file in ids) Assert.AreEqual(((long?)7, (string?)here), (file.Id, file.Place), file.Name);
            if (restart)
            {
                await store.DisposeAsync();
                open = null;
                if (older)
                {
                    // staged.json as a release before the place wrote it: no "place".
                    var path = Path.Combine(folder, "staged.json");
                    var kept = JsonNode.Parse(File.ReadAllBytes(path))!;
                    foreach (var files in kept["composers"]!.AsObject())
                        foreach (var file in files.Value!.AsArray()) Assert.IsTrue(file!.AsObject().Remove("place"), "the kept file has a place");
                    File.WriteAllText(path, kept.ToJsonString());
                }
                open = store = Launch();
                store.Unlock();
                await store.RefreshAsync();
                foreach (var composer in new[] { "agent:manager", "need:2" })
                    Assert.AreEqual(older ? null : here, store.State.Staged[composer].Single().Place, "staged.json keeps the place");
            }
            Assert.AreEqual(0, b.Server.Received.Count, "hub B saw nothing before Use");
            Assert.IsNull(await store.ConnectAsync(b.Address.ToString()));
            Assert.AreEqual((b.Address, a.Db), (store.State.Hub, store.State.Fleet?.Db), "hub B's reading, of a database of the same name");
            Assert.IsNull(await store.SendMessageAsync("manager", "Here it is"));
            Assert.IsNull(await store.AnswerAsync(2, "Here is the plan"));
            Assert.IsFalse(a.Writes.Concat(b.Writes).Any(w => Files(w.Body).Contains(7)), "no message names hub A's number");
            Assert.IsTrue(a.Writes.IsEmpty, "hub A gets no write");
            var received = b.Server.Received.ToList();
            foreach (var (composer, path, file) in new[] { ("agent:manager", "/ui/messages", ids[0]), ("need:2", "/ui/needs/2", ids[1]) })
            {
                var upload = received.FindIndex(r => r.Method == "POST" && r.Target.StartsWith("/ui/attachments", StringComparison.Ordinal)
                                                     && r.Header("X-Fleet-Request-Id") == file.RequestId.ToString());
                var write = received.FindIndex(r => r.Method == "POST" && r.Target == path);
                Assert.IsTrue(upload >= 0 && upload < write, $"{composer}: its file goes up to hub B before its write ({upload}, {write})");
                CollectionAssert.AreEqual(new long[] { 9 }, Files(b.Writes.Single(w => w.Path == path).Body), composer);
            }
        }
        finally
        {
            if (open is not null) await open.DisposeAsync();
        }
    }

    /// <summary>A store at <paramref name="hub"/>, read and open.</summary>
    private async Task<OwnerStore> At(FakeHub hub)
    {
        var store = Launch();
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        return store;
    }

    private static string? Recipient(JsonElement body) => body.TryGetProperty("recipient", out var r) ? r.GetString() : null;

    private static bool IsUpload(Seen seen) =>
        seen.Method == "POST" && seen.Target.StartsWith("/ui/attachments", StringComparison.Ordinal);

    /// <summary>On one hub, a file that went up more than 45 minutes before by the hub's clock goes up again before its
    /// message (the Mac's uploadStaysFor): the hub deletes an upload that no message carries after an hour and gives its
    /// number to a later upload. A file in the manager's chat went up as number 7; an hour later the hub's sweep took it,
    /// and a file in Theo's chat got the number 7 again. Send in the manager's chat sends its file up again (the hub
    /// gives it 8) and names 8, never 7; Send in Theo's chat names its fresh 7 with no second upload. The bugs that this
    /// catches: a message that carries another chat's file under a number given again, or that names a deleted one
    /// (each Send fails the same, and the chip keeps the dead number with no words).</summary>
    [TestMethod]
    public async Task AFileThatWentUpOver45MinutesBeforeGoesUpAgainBeforeItsMessage()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        var note = store.State.Staged["agent:manager"].Single();
        Assert.AreEqual((long?)7, note.Id);
        a.Snapshot["time"] = a.Time + 61 * 60.0;
        a.Gate = seen => IsUpload(seen)
            ? LoopbackHub.Json(200, $$"""{"id":{{(seen.Header("X-Fleet-Request-Id") == note.RequestId.ToString() ? 8 : 7)}},"name":"{{seen.Header("X-Fleet-Name")}}","mime":"{{seen.Header("Content-Type")}}","size":{{seen.Body.Length}},"sha256":"{{Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(seen.Body))}}","created":{{a.TimeText}}}""")
            : null;
        await store.RefreshAsync();
        Assert.IsNull(await store.AddFileAsync("agent:theo", "plan.md", "# The plan"u8.ToArray()));
        var plan = store.State.Staged["agent:theo"].Single();
        Assert.AreEqual((long?)7, plan.Id, "the hub gave the swept number again");
        Assert.IsNull(await store.SendMessageAsync("manager", "Here it is"));
        Assert.IsNull(await store.SendMessageAsync("theo", "And the plan"));
        var messages = a.Writes.Where(w => w.Path == "/ui/messages").ToList();
        CollectionAssert.AreEqual(new long[] { 8 }, Files(messages.Single(w => Recipient(w.Body) == "manager").Body),
                                  "the manager's file went up again, and its message names its new number");
        CollectionAssert.AreEqual(new long[] { 7 }, Files(messages.Single(w => Recipient(w.Body) == "theo").Body));
        int Uploads(StagedFile file) => a.Server.Received.Count(r => IsUpload(r) && r.Header("X-Fleet-Request-Id") == file.RequestId.ToString());
        Assert.AreEqual((2, 1), (Uploads(note), Uploads(plan)), "the old file goes up again, the fresh one does not");
    }

    /// <summary>A write whose files went up to another place than the one that it goes to is not sent: Use of hub B,
    /// and Send before B's first reading (no file can go up again then), with the window in front so that the write
    /// waits for that reading. When B's reading comes, the write ends with "Not sent. The hub connection changed.", and
    /// no write names hub A's number. The bug that this catches: a press in the moment after a change of hub that sends
    /// a message with another hub's numbers.</summary>
    [TestMethod]
    public async Task AWriteWhoseFilesAreOfAnotherPlaceIsNotSent()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        store.SetFront(true);
        using var reads = new System.Threading.ManualResetEventSlim(false);
        b.HoldReads = reads;
        Task<string?> connecting, sending;
        try
        {
            connecting = store.ConnectAsync(b.Address.ToString());
            Assert.AreEqual((b.Address, (MobileSnapshot?)null), (store.State.Hub, store.State.Fleet), "hub B, before its first reading");
            sending = store.SendMessageAsync("manager", "Here it is");
        }
        finally
        {
            reads.Set();
        }
        Assert.IsNull(await connecting);
        Assert.AreEqual(StoreState.ConnectionChanged, await sending);
        Assert.IsFalse(a.Writes.Concat(b.Writes).Any(w => Files(w.Body).Contains(7)), "no write names hub A's number");
        Assert.IsFalse(b.Writes.Any(w => w.Path == "/ui/messages"));
    }

    /// <summary>**His words stay in the chat's draft until the outbox has his message** (the Mac's takeWords; the window's
    /// box keeps them as long): a file of hub A, Use of hub B, whose upload fails, and Send stops with the failure's
    /// words, nothing goes, and his words stay in the draft. Then the file goes up to B, Use of hub C, and Send takes it
    /// up to C; while it goes up he types more; the message carries the words of the draft as they are after the upload,
    /// and the draft is empty once the outbox has them. The bugs that this catches: a store that empties the draft at the
    /// press or at a stop (the first half held on the store of before this piece too: the words were lost in the window's
    /// box then, BoxDraftTests and WindowRulesTests hold that part); and words read before the file went up again, so the
    /// message carries the old words, and the box keeps all of them for a second Send that sends the old ones twice.</summary>
    [TestMethod]
    public async Task AStoppedSendKeepsHisWordsAndASentOneTakesThem()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        Assert.IsNull(await store.ConnectAsync(b.Address.ToString()));
        var answer = b.Gate!;
        b.Gate = seen => IsUpload(seen) ? LoopbackHub.Json(413, """{"error":"the example file is too large for this hub"}""") : answer(seen);
        store.SetDraft("manager", "Here it is");
        Assert.IsNotNull(await store.SendMessageAsync("manager"), "the file did not go up again: the Send stops");
        Assert.AreEqual("Here it is", store.State.Drafts.GetValueOrDefault("manager"), "his words stay in the draft");
        Assert.IsFalse(b.Writes.Any(w => w.Path == "/ui/messages"), "nothing goes");

        b.Gate = answer;
        Assert.IsNull(await store.UploadAsync("agent:manager", store.State.Staged["agent:manager"].Single().RequestId), "the file goes up to B");
        using var c = new FakeHub();
        using var arrived = new System.Threading.ManualResetEventSlim(false);
        using var goOn = new System.Threading.ManualResetEventSlim(false);
        c.Gate = seen =>
        {
            if (!IsUpload(seen)) return null;
            arrived.Set();
            goOn.Wait(TimeSpan.FromSeconds(20));
            return LoopbackHub.Json(200, $$"""{"id":11,"name":"{{seen.Header("X-Fleet-Name")}}","mime":"{{seen.Header("Content-Type")}}","size":{{seen.Body.Length}},"sha256":"{{Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(seen.Body))}}","created":{{c.TimeText}}}""");
        };
        Assert.IsNull(await store.ConnectAsync(c.Address.ToString()));
        Task<string?> sending;
        try
        {
            sending = store.SendMessageAsync("manager");
            Assert.IsTrue(arrived.Wait(TimeSpan.FromSeconds(20)), "the file goes up again to hub C");
            store.SetDraft("manager", "Here it is, with the plan");
        }
        finally
        {
            goOn.Set();
        }
        Assert.IsNull(await sending);
        var message = c.Writes.Single(w => w.Path == "/ui/messages").Body;
        Assert.AreEqual("Here it is, with the plan", message.GetProperty("text").GetString(), "the words of the draft after the upload");
        CollectionAssert.AreEqual(new long[] { 11 }, Files(message));
        Assert.IsFalse(store.State.Drafts.ContainsKey("manager"), "the outbox has his words: the draft is empty");
    }

    /// <summary>**Words of a key that he typed while a file went up again do not go** (the hold is read in the turn that
    /// puts the message in the outbox): a file of hub A, Use of hub B, Send with plain words; while the file goes up to B
    /// he types words with an example key: no message goes, and his words stay in the draft for his choice. The bug that
    /// this catches: the hold asked only at the press, so the key goes with the message.</summary>
    [TestMethod]
    public async Task AKeyTypedWhileAFileGoesUpAgainDoesNotGo()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        Assert.IsNull(await store.ConnectAsync(b.Address.ToString()));
        using var arrived = new System.Threading.ManualResetEventSlim(false);
        using var goOn = new System.Threading.ManualResetEventSlim(false);
        var answer = b.Gate!;
        b.Gate = seen =>
        {
            if (IsUpload(seen)) { arrived.Set(); goOn.Wait(TimeSpan.FromSeconds(20)); }
            return answer(seen);
        };
        const string withKey = "Here it is, the key is sk-proj-EXAMPLEexampleEXAMPLE0123456789ab";
        store.SetDraft("manager", "Here it is");
        Task<string?> sending;
        try
        {
            sending = store.SendMessageAsync("manager");
            Assert.IsTrue(arrived.Wait(TimeSpan.FromSeconds(20)), "the file goes up again to hub B");
            store.SetDraft("manager", withKey);
        }
        finally
        {
            goOn.Set();
        }
        Assert.IsNull(await sending, "no write");
        Assert.IsFalse(b.Writes.Any(w => w.Path == "/ui/messages"), "nothing goes");
        Assert.AreEqual(withKey, store.State.Drafts.GetValueOrDefault("manager"), "his words stay for his choice");
    }

    /// <summary>The place of now is read again before each file that goes up again: two files of hub A, Use of hub B,
    /// and Send; while the first file goes up to B, Use of hub C, before C's first reading. The Send ends with "Not sent.
    /// The hub connection changed.", and no file is left with no number and no words (a chip with no Send it up again);
    /// once C is read, Send takes both files up to C and names C's numbers only. The bug that this catches: the next file
    /// taken off its hub when there is no reading to send it up with, so it waits with no way to go.</summary>
    [TestMethod]
    public async Task AChangeOfHubWhileAFileGoesUpAgainLeavesNoFileWithNoWayUp()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "plan.md", "# The plan"u8.ToArray()));
        Assert.IsNull(await store.ConnectAsync(b.Address.ToString()));
        using var c = new FakeHub();
        c.Gate = seen => IsUpload(seen)
            ? LoopbackHub.Json(200, $$"""{"id":11,"name":"{{seen.Header("X-Fleet-Name")}}","mime":"{{seen.Header("Content-Type")}}","size":{{seen.Body.Length}},"sha256":"{{Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(seen.Body))}}","created":{{c.TimeText}}}""")
            : null;
        using var arrived = new System.Threading.ManualResetEventSlim(false);
        using var goOn = new System.Threading.ManualResetEventSlim(false);
        using var reads = new System.Threading.ManualResetEventSlim(false);
        var answer = b.Gate!;
        b.Gate = seen =>
        {
            if (IsUpload(seen)) { arrived.Set(); goOn.Wait(TimeSpan.FromSeconds(20)); }
            return answer(seen);
        };
        Task<string?> sending, connecting;
        try
        {
            sending = store.SendMessageAsync("manager", "Here it is");
            Assert.IsTrue(arrived.Wait(TimeSpan.FromSeconds(20)), "the first file goes up to hub B");
            c.HoldReads = reads;
            connecting = store.ConnectAsync(c.Address.ToString());
            Assert.AreEqual((c.Address, (MobileSnapshot?)null), (store.State.Hub, store.State.Fleet), "hub C, before its first reading");
        }
        finally
        {
            goOn.Set();
        }
        Assert.AreEqual(StoreState.ConnectionChanged, await sending);
        Assert.IsTrue(store.State.Staged["agent:manager"].All(f => f.IsOnHub || f.Failure is not null),
                      "each file is on a hub, or says why it did not go up");
        reads.Set();
        Assert.IsNull(await connecting);
        Assert.IsNull(await store.SendMessageAsync("manager", "Here it is"));
        CollectionAssert.AreEqual(new long[] { 11, 11 }, Files(c.Writes.Single(w => w.Path == "/ui/messages").Body));
        Assert.IsFalse(a.Writes.Concat(b.Writes).Any(w => w.Path == "/ui/messages"), "the message went to hub C only");
    }

    /// <summary>**A Send reads each file of its box as it is now** (a direct call of the store): a file whose upload a change
    /// of hub stopped, and whose own Send again took it up to the hub of now while the Send's first file went up, keeps
    /// that number. The bug that this catches: the Send's rule for a stopped file reads the file as the Send found it,
    /// takes its fresh number away, and sends it up a second time.</summary>
    [TestMethod]
    public async Task ASendKeepsTheNumberThatAFilesOwnSendAgainGotMeanwhile()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        a.SilentUploads = true;
        var adding = store.AddFileAsync("agent:manager", "plan.md", "# The plan"u8.ToArray());
        for (var i = 0; i < 500 && store.State.Uploading.IsEmpty; i++) await Task.Delay(10);
        Assert.IsNull(await store.ConnectAsync(b.Address.ToString()));
        Assert.AreEqual(StoreState.ConnectionChanged, await adding, "the change of hub stopped the plan's upload");
        var plan = store.State.Staged["agent:manager"].Last().RequestId;
        using var arrived = new System.Threading.ManualResetEventSlim(false);
        using var goOn = new System.Threading.ManualResetEventSlim(false);
        var answer = b.Gate!;
        var uploads = 0;
        b.Gate = seen =>
        {
            if (IsUpload(seen) && System.Threading.Interlocked.Increment(ref uploads) == 1) { arrived.Set(); goOn.Wait(TimeSpan.FromSeconds(20)); }
            return answer(seen);
        };
        Task<string?> sending;
        try
        {
            sending = store.SendMessageAsync("manager", "Here it is");
            Assert.IsTrue(arrived.Wait(TimeSpan.FromSeconds(20)), "the note goes up to hub B");
            Assert.IsNull(await store.UploadAsync("agent:manager", plan), "the plan's Send again, while the note goes up");
        }
        finally
        {
            goOn.Set();
        }
        Assert.IsNull(await sending);
        Assert.AreEqual(2, uploads, "the plan went up once, at its Send again");
        CollectionAssert.AreEqual(new long[] { 9, 9 }, Files(b.Writes.Single(w => w.Path == "/ui/messages").Body));
    }

    /// <summary>**A Send stops when a file of its box goes while another goes up again** (the Mac's freshFiles gives nil):
    /// two files of hub A, Use of hub B, and Send; while the first goes up to B, the X takes the second out (the X shows
    /// while a Send runs). No message goes. The bug that this catches: the Send goes on, and sends a message that is no
    /// longer the one in the box, without the file that he took out.</summary>
    [TestMethod]
    public async Task TheXOfAFileWhileItsSendTakesAnotherUpStopsTheSend()
    {
        await using var store = await At(a);
        Assert.IsNull(await store.AddFileAsync("agent:manager", "note.txt", "a note for the manager"u8.ToArray()));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "plan.md", "# The plan"u8.ToArray()));
        Assert.IsNull(await store.ConnectAsync(b.Address.ToString()));
        using var arrived = new System.Threading.ManualResetEventSlim(false);
        using var goOn = new System.Threading.ManualResetEventSlim(false);
        var answer = b.Gate!;
        b.Gate = seen =>
        {
            if (IsUpload(seen)) { arrived.Set(); goOn.Wait(TimeSpan.FromSeconds(20)); }
            return answer(seen);
        };
        Task<string?> sending;
        try
        {
            sending = store.SendMessageAsync("manager", "Here it is");
            Assert.IsTrue(arrived.Wait(TimeSpan.FromSeconds(20)), "the first file goes up to hub B");
            store.RemoveFile("agent:manager", store.State.Staged["agent:manager"].Last().RequestId);
        }
        finally
        {
            goOn.Set();
        }
        Assert.IsNotNull(await sending, "the Send stops");
        Assert.IsFalse(b.Writes.Any(w => w.Path == "/ui/messages"), "no message went");
        Assert.AreEqual("note.txt", store.State.Staged["agent:manager"].Single().Name);
    }
}
