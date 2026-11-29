using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace Founderizer.Core.Tests;

/// <summary>A file of any name goes up from the PC to a hub with the feature `text_files` (owner API 1.361, the rule of
/// Chat and files, 28 November 2026; owner API 1.399, "For the apps"), decided before the upload: a type of the app's
/// table as that type when its bytes pass the hub's check of it, else text as text/plain under its own name, else, to a
/// hub that also names `zip_files`, a ZIP of the app's own; never application/octet-stream. The hub's answer names the file. A hub before the feature keeps the rule of before, to send
/// (<see cref="StoreTests"/>' AFileGoesUpBeforeItsMessageAndComesBackFromThePcsOwnCopy) and to read.</summary>
[TestClass]
public sealed class TextFilesTests
{
    private string folder = "";
    private FakeHub hub = null!;

    [TestInitialize]
    public void Make()
    {
        folder = Directory.CreateTempSubdirectory("founderizer-text-files-").FullName;
        hub = new FakeHub();
    }

    [TestCleanup]
    public void Remove()
    {
        hub.Dispose();
        Directory.Delete(folder, recursive: true);
    }

    /// <summary>The store on the hub, which names text_files unless <paramref name="textFiles"/> is false, zip_files
    /// (owner API 1.399) unless <paramref name="zipFiles"/> is false, and office_files with <paramref name="office"/>.</summary>
    private async Task<OwnerStore> Store(bool textFiles = true, bool office = false, bool zipFiles = true)
    {
        var features = hub.Snapshot["ui_features"]!.AsArray();
        if (textFiles) features.Add((System.Text.Json.Nodes.JsonNode)MessageAttachment.TextFilesFeature);
        if (office) features.Add((System.Text.Json.Nodes.JsonNode)MessageAttachment.OfficeFeature);
        if (zipFiles) features.Add((System.Text.Json.Nodes.JsonNode)MessageAttachment.ZipFilesFeature);
        var store = Launch();
        await store.ConnectAsync(hub.Address.ToString());
        store.Unlock();
        await store.RefreshAsync();
        return store;
    }

    /// <summary>A store on the test's folder, as the app starts: what an earlier store kept there (its hub, its staged
    /// files) is read.</summary>
    private OwnerStore Launch() => new(new StoreSettings
    {
        Folder = folder, Keys = new MemoryKeyStore("device-key-1"), ClientLabel = "founderizer-windows/1",
        Client = new HubClientOptions(),
    });

    private List<Seen> Uploads() => hub.Server.Received
        .Where(r => r.Method == "POST" && r.Target.StartsWith("/ui/attachments", StringComparison.Ordinal)).ToList();

    /// <summary>The owner's own file of any name whose bytes are text goes up as text/plain under its own name, with no
    /// ".txt" after it (his `check.py` of 26 November 2026, a Makefile, a long name cut as the hub cuts it), and a name
    /// of the app's table as its type. The bugs that this catches: a file sent as application/octet-stream, and ".txt"
    /// or ".bin" added to his name.</summary>
    [TestMethod]
    public async Task AFileOfAnyNameWhoseBytesAreTextGoesUpAsTextUnderItsOwnName()
    {
        await using var store = await Store();
        var script = "print('an example check')\n"u8.ToArray();
        Assert.IsNull(await store.AddFileAsync("agent:manager", "check.py", script, "text/x-python"));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "Makefile", "all:\n\techo example\n"u8.ToArray()));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "plan.md", "# Plan"u8.ToArray()));
        Assert.IsNull(await store.AddFileAsync("agent:manager", new string('a', 90) + ".py", script));
        var uploads = Uploads();
        CollectionAssert.AreEqual(new[] { ("check.py", "text/plain"), ("Makefile", "text/plain"), ("plan.md", "text/markdown"),
                                          (new string('a', 77) + ".py", "text/plain") },
                                  uploads.Select(u => (u.Header("X-Fleet-Name"), u.Header("Content-Type"))).ToArray());
        CollectionAssert.AreEqual(script, uploads[0].Body);
        Assert.IsFalse(uploads.Any(u => u.Header("Content-Type")!.Contains("octet-stream", StringComparison.Ordinal)));
        CollectionAssert.AreEqual(new[] { "check.py", "Makefile", "plan.md", new string('a', 77) + ".py" },
                                  store.State.Staged["agent:manager"].Select(f => f.Name).ToArray());
    }

    /// <summary>A file whose bytes are not text, of a type whose bytes the hub does not check (which the hub refuses
    /// with 415), goes to a hub with zip_files as a ZIP of the app's own: named its name and ".zip", as application/zip,
    /// with one deflated entry, the file under its own name, dated 1 January 2026, the one date of every app's ZIP of one
    /// file. A UTF-16 text is no UTF-8 text either. The bugs that this catches: a ZIP with a second entry, an entry under
    /// another name, a ZIP that is not deflated, the clock's date (each ZIP of one file would have other bytes), and no
    /// ZIP to a hub that names zip_files.</summary>
    [TestMethod]
    public async Task ABinaryFileOfAnUncheckedTypeGoesAsAZipOfTheAppsOwn()
    {
        await using var store = await Store();
        var tool = new byte[4096];
        new Random(7).NextBytes(tool);
        tool[0] = (byte)'M';
        tool[1] = (byte)'Z';
        tool[2] = 0;
        Assert.IsNull(await store.AddFileAsync("agent:manager", "tool.exe", tool, "application/x-msdownload"));
        var upload = Uploads().Single();
        Assert.AreEqual(("tool.exe.zip", "application/zip"), (upload.Header("X-Fleet-Name"), upload.Header("Content-Type")));
        Assert.AreEqual(8, BitConverter.ToUInt16(upload.Body, 8), "the entry is deflated");
        using (var zip = new ZipArchive(new MemoryStream(upload.Body), ZipArchiveMode.Read))
        {
            var entry = zip.Entries.Single();
            Assert.AreEqual("tool.exe", entry.FullName);
            Assert.AreEqual(new DateTime(2026, 1, 1), entry.LastWriteTime.DateTime, "the apps' one date, never a date of the clock");
            using var inside = new MemoryStream();
            using (var read = entry.Open()) read.CopyTo(inside);
            CollectionAssert.AreEqual(tool, inside.ToArray());
        }
        var staged = store.State.Staged["agent:manager"].Single();
        Assert.AreEqual(("tool.exe.zip", "application/zip", true), (staged.Name, staged.Mime, staged.IsOnHub));

        var reg = Encoding.Unicode.GetPreamble().Concat(Encoding.Unicode.GetBytes("Windows Registry Editor Version 5.00\r\n")).ToArray();
        Assert.IsNull(await store.AddFileAsync("agent:manager", "settings.reg", reg));
        Assert.AreEqual(("settings.reg.zip", "application/zip"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
    }

    /// <summary>A hub with text_files and without zip_files (before owner API 1.399) reads a ZIP only as its packed
    /// bytes, so the PC makes it no ZIP of its own (the rule of before for such a file): a program, which passes no check
    /// of the hub's and is no text, is refused with the words of a type that the hub does not take, and so are JPEG bytes
    /// named x.png; nothing of them goes up and nothing is staged. Text still goes as text under its own name, and a PNG
    /// as itself. The bug that this catches: the ZIP of the app's own on every hub with text_files, so a login in the
    /// zipped file reaches an agent unsearched.</summary>
    [TestMethod]
    public async Task AHubWithoutZipFilesGetsNoZipOfTheAppsOwn()
    {
        await using var store = await Store(zipFiles: false);
        var tool = new byte[4096];
        new Random(7).NextBytes(tool);
        tool[0] = (byte)'M';
        tool[1] = (byte)'Z';
        tool[2] = 0;
        byte[] jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00];
        Assert.AreEqual("This hub takes images, PDF, ZIP, text, Markdown, CSV and JSON.",
                        await store.AddFileAsync("agent:manager", "tool.exe", tool, "application/x-msdownload"));
        Assert.AreEqual("This hub takes images, PDF, ZIP, text, Markdown, CSV and JSON.",
                        await store.AddFileAsync("agent:manager", "x.png", jpeg));
        Assert.AreEqual(0, Uploads().Count, "no ZIP of the app's own goes to this hub");
        Assert.IsFalse(store.State.Staged.ContainsKey("agent:manager"));
        byte[] png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D];
        Assert.IsNull(await store.AddFileAsync("agent:manager", "check.py", "print('an example check')\n"u8.ToArray()));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "y.png", png));
        CollectionAssert.AreEqual(new[] { ("check.py", "text/plain"), ("y.png", "image/png") },
                                  Uploads().Select(u => (u.Header("X-Fleet-Name"), u.Header("Content-Type"))).ToArray());
    }

    /// <summary>A ZIP of the app's own that waits on this PC goes up only to a hub of now that names zip_files. It was
    /// made for a hub with zip_files, and its upload did not go (the hub was busy); then a reading of the hub has no
    /// zip_files (a release before owner API 1.399, or another hub after Use: a staged file stays across both). Its Try
    /// again sends nothing and gives the words of a type that the hub does not take, also after a start of the app again
    /// (staged.json keeps that the file is a ZIP of the app's own); once the hub names zip_files again, the same file
    /// goes. The bugs that this catches: zip_files checked only when the file is picked, so a staged ZIP reaches a hub
    /// that does not search its file, and the mark of a ZIP of the app's own lost between starts.</summary>
    [TestMethod]
    public async Task AStagedZipOfTheAppsOwnGoesOnlyToAHubOfNowWithZipFiles()
    {
        const string typeWords = "This hub takes images, PDF, ZIP, text, Markdown, CSV and JSON.";
        var tool = new byte[4096];
        new Random(13).NextBytes(tool);
        tool[0] = (byte)'M';
        tool[1] = (byte)'Z';
        tool[2] = 0;
        var features = hub.Snapshot["ui_features"]!.AsArray();
        Guid id;
        await using (var store = await Store())
        {
            hub.RefuseUpload = (503, """{"error":"the hub is busy"}""");
            Assert.AreEqual("Not sent: The hub is busy.", await store.AddFileAsync("agent:manager", "tool.exe", tool));
            var staged = store.State.Staged["agent:manager"].Single();
            Assert.AreEqual(("tool.exe.zip", "application/zip", true, false), (staged.Name, staged.Mime, staged.AppZip, staged.IsOnHub));
            id = staged.RequestId;
            hub.RefuseUpload = null;
            features.Remove(features.First(f => f!.GetValue<string>() == MessageAttachment.ZipFilesFeature));
            await store.RefreshAsync();
            Assert.IsFalse(store.State.Offers(MessageAttachment.ZipFilesFeature), "the reading of now has no zip_files");
            var before = Uploads().Count;
            Assert.AreEqual(typeWords, await store.UploadAsync("agent:manager", id));
            Assert.AreEqual(before, Uploads().Count, "no ZIP of the app's own goes to a hub without zip_files");
            var waiting = store.State.Staged["agent:manager"].Single();
            Assert.AreEqual((false, typeWords), (waiting.IsOnHub, waiting.Failure));
        }
        await using (var again = Launch())
        {
            again.Unlock();
            await again.RefreshAsync();
            Assert.IsTrue(again.State.Staged["agent:manager"].Single().AppZip, "staged.json keeps that it is a ZIP of the app's own");
            var before = Uploads().Count;
            Assert.AreEqual(typeWords, await again.UploadAsync("agent:manager", id));
            Assert.AreEqual(before, Uploads().Count, "no ZIP of the app's own goes to a hub without zip_files after a start again");
            features.Add((System.Text.Json.Nodes.JsonNode)MessageAttachment.ZipFilesFeature);
            await again.RefreshAsync();
            Assert.IsNull(await again.UploadAsync("agent:manager", id));
            Assert.AreEqual(("tool.exe.zip", "application/zip", id.ToString()),
                            (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type"), Uploads().Last().Header("X-Fleet-Request-Id")));
            Assert.IsTrue(again.State.Staged["agent:manager"].Single().IsOnHub);
        }
    }

    /// <summary>A file of a type of the app's table goes as its type only when its bytes pass the hub's check of that
    /// type: a .csv in Latin-1, a .txt in UTF-16 with its byte order mark and a .json with a NUL byte go as the ZIP of
    /// the app's own, with their bytes as they are, and a .md in UTF-8 goes as itself; JPEG bytes named x.png go in the
    /// ZIP, text named x.png as text, a PNG as itself. The bug that this catches: a type of the table that skips the
    /// hub's check, so the hub refuses the file with 415.</summary>
    [TestMethod]
    public async Task ATypeOfTheTableGoesAsItselfOnlyWhenItsBytesPassTheHubsCheck()
    {
        await using var store = await Store();
        var latin1 = Encoding.Latin1.GetBytes("name;city\nJos\u00e9;M\u00e1laga\n");
        var utf16 = Encoding.Unicode.GetPreamble().Concat(Encoding.Unicode.GetBytes("example notes\r\n")).ToArray();
        var withNul = "{\"a\": 1}\0"u8.ToArray();
        foreach (var (name, bytes) in new[] { ("prices.csv", latin1), ("notes.txt", utf16), ("data.json", withNul) })
        {
            Assert.IsNull(await store.AddFileAsync("need:2", name, bytes), name);
            var upload = Uploads().Last();
            Assert.AreEqual((name + ".zip", "application/zip"), (upload.Header("X-Fleet-Name"), upload.Header("Content-Type")), name);
            using var zip = new ZipArchive(new MemoryStream(upload.Body), ZipArchiveMode.Read);
            var entry = zip.Entries.Single();
            Assert.AreEqual(name, entry.FullName);
            using var inside = new MemoryStream();
            using (var read = entry.Open()) read.CopyTo(inside);
            CollectionAssert.AreEqual(bytes, inside.ToArray(), name);
        }
        Assert.IsNull(await store.AddFileAsync("agent:manager", "notes.md", "# Notes \u00e9t\u00e9\n"u8.ToArray()));
        Assert.AreEqual(("notes.md", "text/markdown"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
        // Each type of the table has the hub's check of its bytes: JPEG bytes named x.png are no PNG, and go in the ZIP;
        // text named x.png goes as text under its name; a PNG goes as itself.
        byte[] jpeg = [0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00];
        byte[] png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D];
        Assert.IsNull(await store.AddFileAsync("agent:manager", "x.png", jpeg));
        Assert.AreEqual(("x.png.zip", "application/zip"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "y.png", png));
        Assert.AreEqual(("y.png", "image/png"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
        Assert.IsNull(await store.AddFileAsync("agent:theo", "z.png", "not a picture\n"u8.ToArray()));
        Assert.AreEqual(("z.png", "text/plain"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
    }

    /// <summary>The limit of 25 MB (hub.py ATTACH_MAX, the PC's SizeLimit) is on the file itself (the rule of Chat and
    /// files, 28 November 2026; the hub reads each entry of a ZIP whole): a file one byte over it gets the words of
    /// today and no ZIP, also when it would pack small; a file at the limit goes in the ZIP; and a ZIP over the limit,
    /// which the hub takes in no upload, does not go either. The bug that this catches: the limit on the ZIP alone, so
    /// a large file that packs well goes up.</summary>
    [TestMethod]
    public async Task TheLimitIsOnTheFileItself()
    {
        await using var store = await Store();
        Assert.AreEqual("A file is at most 25 MB.",
                        await store.AddFileAsync("agent:manager", "disk.img", new byte[(int)MessageAttachment.SizeLimit + 1]));
        Assert.AreEqual(0, Uploads().Count, "no ZIP of a file over the limit");
        Assert.IsFalse(store.State.Staged.ContainsKey("agent:manager"));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "disk.img", new byte[(int)MessageAttachment.SizeLimit]));
        var upload = Uploads().Single();
        Assert.AreEqual("disk.img.zip", upload.Header("X-Fleet-Name"));
        Assert.IsTrue(upload.Body.LongLength < MessageAttachment.SizeLimit / 100, upload.Body.LongLength.ToString(System.Globalization.CultureInfo.InvariantCulture));
        var noise = new byte[(int)MessageAttachment.SizeLimit];
        new Random(9).NextBytes(noise);
        Assert.AreEqual("A file is at most 25 MB.", await store.AddFileAsync("agent:manager", "noise.bin", noise));
        Assert.AreEqual(1, Uploads().Count, "a ZIP over the limit does not go");
    }

    /// <summary>The check of text and the ZIP run off the window's thread: while a large file packs, the window's thread
    /// draws. The bug that this catches: the work on the window's thread, which stops the window for the time of a
    /// 25 MB file.</summary>
    [TestMethod]
    public async Task TheZipIsMadeOffTheWindowsThread()
    {
        await using var store = await Store();
        var big = new byte[8 * 1024 * 1024];
        new Random(3).NextBytes(big);
        using var window = new OneThread();
        Task<string?>? adding = null;
        var stagedAtTheNextPost = new TaskCompletionSource<bool>();
        window.Post(_ => adding = store.AddFileAsync("agent:manager", "big.bin", big), null);
        window.Post(_ => stagedAtTheNextPost.SetResult(store.State.Staged.ContainsKey("agent:manager")), null);
        Assert.IsFalse(await stagedAtTheNextPost.Task, "the window's thread was free while the file packed");
        Assert.IsNull(await adding!);
        Assert.AreEqual("big.bin.zip", Uploads().Single().Header("X-Fleet-Name"));
        Assert.IsTrue(window.Faults.IsEmpty, string.Join(" | ", window.Faults));
    }

    /// <summary>The count of a composer's files is the count after the file packed: files that he added while a large
    /// file packed off the window's thread count. The bug that this catches: the count of before the wait, so a
    /// message holds five files, and the hub refuses it.</summary>
    [TestMethod]
    public async Task TheCountOfFilesIsTheComposersAfterTheFilePacks()
    {
        await using var store = await Store();
        var big = new byte[8 * 1024 * 1024];
        new Random(5).NextBytes(big);
        // The hold before the window: the window's thread ends (and its wait with it) before the hold goes.
        using var hold = new System.Threading.ManualResetEventSlim();
        using var window = new OneThread();
        Task<string?>? adding = null;
        var waiting = new TaskCompletionSource();
        try
        {
            // The window's thread starts the large file, then waits: the rest of that file waits behind it.
            window.Post(_ =>
            {
                adding = store.AddFileAsync("agent:manager", "big.bin", big);
                waiting.SetResult();
                hold.Wait();
            }, null);
            await waiting.Task;
            foreach (var name in new[] { "a.txt", "b.txt", "c.txt", "d.txt" })
                Assert.IsNull(await store.AddFileAsync("agent:manager", name, "a note"u8.ToArray()), name);
        }
        finally
        {
            hold.Set();
        }
        Assert.AreEqual("A message carries at most 4 files.", await adding!);
        Assert.AreEqual(4, store.State.Staged["agent:manager"].Count);
        Assert.IsTrue(window.Faults.IsEmpty, string.Join(" | ", window.Faults));
    }

    /// <summary>A thread of its own with a queue of posts, as the window's thread. Nothing of it ever throws: a fault
    /// of a post is kept in <see cref="Faults"/> (a test asserts that there is none), and a post after the end (a
    /// continuation of the store's that comes late) runs on the pool, with its fault kept too, and is counted in
    /// <see cref="Late"/>. Before 29 November 2026 a late post threw on a thread of the pool, and the test host
    /// crashed.</summary>
    private sealed class OneThread : System.Threading.SynchronizationContext, IDisposable
    {
        private readonly object gate = new();
        private readonly Queue<(System.Threading.SendOrPostCallback Callback, object? State)> queue = new();
        private readonly System.Threading.Thread thread;
        private bool closed;
        private int late;

        public System.Collections.Concurrent.ConcurrentQueue<Exception> Faults { get; } = new();

        public int Late => System.Threading.Volatile.Read(ref late);

        public OneThread()
        {
            thread = new System.Threading.Thread(Run) { IsBackground = true };
            thread.Start();
        }

        private void Run()
        {
            SetSynchronizationContext(this);
            while (true)
            {
                (System.Threading.SendOrPostCallback Callback, object? State) next;
                lock (gate)
                {
                    while (queue.Count == 0 && !closed) System.Threading.Monitor.Wait(gate);
                    if (queue.Count == 0) return;
                    next = queue.Dequeue();
                }
                Call(next.Callback, next.State);
            }
        }

        private void Call(System.Threading.SendOrPostCallback callback, object? state)
        {
            try
            {
                callback(state);
            }
            catch (Exception e)
            {
                Faults.Enqueue(e);
            }
        }

        public override void Post(System.Threading.SendOrPostCallback d, object? state)
        {
            lock (gate)
            {
                if (!closed)
                {
                    queue.Enqueue((d, state));
                    System.Threading.Monitor.Pulse(gate);
                    return;
                }
            }
            System.Threading.Interlocked.Increment(ref late);
            System.Threading.ThreadPool.UnsafeQueueUserWorkItem(_ => Call(d, state), null);
        }

        public void Dispose()
        {
            lock (gate)
            {
                closed = true;
                System.Threading.Monitor.Pulse(gate);
            }
            // The posts that came before the end run first; a post that holds the thread for good does not hold the
            // test (the thread is a background one).
            thread.Join(TimeSpan.FromMinutes(1));
        }
    }

    /// <summary>A ZIP of these names, each holding a few bytes of XML: a package as Word, Excel or PowerPoint writes
    /// one, when the names are an Office type's.</summary>
    private static byte[] Package(params string[] names)
    {
        using var stream = new MemoryStream();
        using (var zip = new ZipArchive(stream, ZipArchiveMode.Create, leaveOpen: true))
            foreach (var name in names)
            {
                using var part = new StreamWriter(zip.CreateEntry(name).Open());
                part.Write("<example/>");
            }
        return stream.ToArray();
    }

    /// <summary>On a hub with office_files, the owner's own Word, Excel and PowerPoint files go as their types (the
    /// Mac's sendable(office:)) when their bytes pass the hub's check of an Office package: a ZIP that opens, with its
    /// content types and its type's main part. Else they go in the app's ZIP: an old .doc named .docx, a plain ZIP
    /// named .docx, an .xlsb named .xlsx (its main part is xl/workbook.bin), and a .docx cut short by a download that
    /// stopped, which the hub would each refuse as its type. On a hub without office_files, a .docx goes in the ZIP. The
    /// bugs that this catches: an Office type sent with no check of its bytes, or with the ZIP's first bytes as the
    /// whole check, and an Office type sent to a hub that does not take it.</summary>
    [TestMethod]
    public async Task AnOfficeFileGoesAsItselfOnAHubWithOfficeFiles()
    {
        await using var store = await Store(office: true);
        var package = Package("[Content_Types].xml", "_rels/.rels", "word/document.xml");
        byte[] other = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, 0x00];
        Assert.IsNull(await store.AddFileAsync("agent:manager", "plan.docx", package));
        Assert.AreEqual(("plan.docx", MessageAttachment.OfficeTypes.Single(t => t.Value == "docx").Key),
                        (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
        Assert.IsNull(await store.AddFileAsync("agent:manager", "old.docx", other));
        Assert.AreEqual(("old.docx.zip", "application/zip"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
        foreach (var (name, bytes) in new[] { ("plain.docx", Package("notes.txt")), ("book.xlsx", Package("[Content_Types].xml", "xl/workbook.bin")),
                                              ("cut.docx", package[..(package.Length / 2)]) })
        {
            Assert.IsNull(await store.AddFileAsync("need:2", name, bytes), name);
            Assert.AreEqual((name + ".zip", "application/zip"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")), name);
        }
        var features = hub.Snapshot["ui_features"]!.AsArray();
        features.Remove(features.First(f => f!.GetValue<string>() == MessageAttachment.OfficeFeature));
        await store.RefreshAsync();
        Assert.IsNull(await store.AddFileAsync("agent:theo", "plan.docx", package));
        Assert.AreEqual(("plan.docx.zip", "application/zip"), (Uploads().Last().Header("X-Fleet-Name"), Uploads().Last().Header("Content-Type")));
    }

    /// <summary>The hub's answer names the file: its name (the hub's safe form of a name, cut to 80 characters) and its
    /// type are the file's from then on, also when they are not what went; the size and the SHA-256 of the bytes must
    /// still be the file's. The bugs that this catches: the app's own name kept in place of the answer's, the answer of
    /// another type refused, and an answer of other bytes taken.</summary>
    [TestMethod]
    public async Task TheAnswersNameAndTypeAreTheFiles()
    {
        await using var store = await Store();
        var text = "x = 1\n"u8.ToArray();
        var hash = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(text));
        var answerHash = hash;
        hub.Gate = seen => seen.Method == "POST" && seen.Target.StartsWith("/ui/attachments", StringComparison.Ordinal)
            ? LoopbackHub.Json(200, $$"""{"id":8,"name":"the hub's name.py","mime":"text/plain","size":{{text.Length}},"sha256":"{{answerHash}}","created":1.0}""")
            : null;
        Assert.IsNull(await store.AddFileAsync("agent:manager", "my script.md", text));
        var staged = store.State.Staged["agent:manager"].Single();
        Assert.AreEqual("text/markdown", Uploads().Single().Header("Content-Type"));
        Assert.AreEqual(("the hub's name.py", "text/plain", "the hub's name.py", "text/plain"),
                        (staged.Name, staged.Mime, staged.File!.Name, staged.File.Mime));
        answerHash = new string('0', 64);
        Assert.AreEqual("The file that came back is not the file that the hub named.",
                        await store.AddFileAsync("agent:manager", "other.py", text));
        Assert.IsFalse(store.State.Staged["agent:manager"].Last().IsOnHub);
    }

    /// <summary>A file of each type that the hub keeps and serves is one that the PC reads, shows, saves and opens: a
    /// chat app's sound, video or picture, a file kept as application/octet-stream, an Office file; a type that is not a
    /// lower-case type token is not. The PC draws only the four pictures whose bytes the hub checks: a stranger's HEIC
    /// or TIFF is a file row, which opens through its marked copy. The bugs that this catches: the valid types held to
    /// the table of what the PC sends, so such a file never loads, and a picture of an unchecked type decoded in the
    /// app.</summary>
    [TestMethod]
    public void AFileOfEachTypeThatTheHubServesIsValidAndOnlyFourPicturesAreDrawn()
    {
        static MessageAttachment Of(string mime) => new(7, "check.py", mime, 10, new string('a', 64), 1);
        foreach (var mime in new[] { "application/octet-stream", "text/plain", "audio/ogg", "video/mp4", "image/heic", "image/tiff",
                                     "text/x-python", "application/vnd.openxmlformats-officedocument.wordprocessingml.document" })
            Assert.IsTrue(Of(mime).IsValidOn(textFiles: true), mime);
        foreach (var mime in new[] { "", "text", "Text/Plain", "a/b/c", "/plain", "text/", ".x/y", "text/pl ain", "text/plain; charset=utf-8" })
            Assert.IsFalse(Of(mime).IsValidOn(textFiles: true), mime);
        var all = new[] { "image/png", "image/jpeg", "image/gif", "image/webp", "image/heic", "image/tiff", "image/svg+xml", "audio/ogg" };
        CollectionAssert.AreEqual(new[] { "image/png", "image/jpeg", "image/gif", "image/webp" }, all.Where(m => Of(m).IsImage).ToArray());
        Assert.AreEqual(FileSymbol.Picture, Of("image/heic").Symbol);
    }

    /// <summary>A hub before text_files keeps the rule of before when the PC reads a file: only a type of the table is
    /// read (a hub before owner API 1.361 keeps a stranger's Word file or page under its own name and type, and the PC
    /// would open it in Word or show it in Explorer); a hub with the feature serves the same file under a name that runs
    /// nothing, and the PC reads it. The bug that this catches: any type taken on every hub.</summary>
    [TestMethod]
    public async Task AnOlderHubKeepsTheRuleOfBeforeWhenThePcReadsAFile()
    {
        var bytes = "PK example bytes"u8.ToArray();
        var hash = Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(bytes));
        var budget = new MessageAttachment(41, "Budget.docx", MessageAttachment.OfficeTypes.Single(t => t.Value == "docx").Key,
                                           bytes.Length, hash, 1);
        var page = budget with { Id = 42, Name = "invoice.html", Mime = "text/html" };
        hub.Gate = seen => seen.Method == "GET" && seen.Target.StartsWith("/ui/attachments/", StringComparison.Ordinal)
            ? LoopbackHub.Raw(200, bytes, ("Content-Type", "application/octet-stream"))
            : null;
        await using (var older = await Store(textFiles: false, zipFiles: false))
        {
            foreach (var file in new[] { budget, page })
                await Assert.ThrowsExactlyAsync<AttachmentException>(() => older.FileAsync(file), file.Name);
            Assert.IsFalse(hub.Server.Received.Any(r => r.Method == "GET" && r.Target.StartsWith("/ui/attachments/", StringComparison.Ordinal)),
                           "an older hub's file of another type is not read");
        }
        await using var newer = await Store();
        CollectionAssert.AreEqual(bytes, await newer.FileAsync(budget with { Name = "Budget.docx.txt" }));
    }
}
