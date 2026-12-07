using System;
using System.Collections.Generic;
using System.Collections.Immutable;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace Founderizer.Core;

/// <summary>Where the device's key lives. The screens give the Windows one (the user's protected storage, later the
/// TPM, slice 1.5); the tests give <see cref="MemoryKeyStore"/>. The key never goes into a file of the store, a log or an
/// address. <see cref="Read"/> may throw: the store then says that the key did not open.</summary>
public interface IDeviceKeyStore
{
    /// <summary>True unless the store knows that it holds no key.</summary>
    bool Has { get; }
    string? Read();
    void Write(string key);
    void Remove();
}

/// <summary>A key store in memory, for the tests and for a run that keeps nothing.</summary>
public sealed class MemoryKeyStore(string? key = null) : IDeviceKeyStore
{
    private string? key = key;
    public bool Has => key is not null;
    public string? Read() => key;
    public void Write(string key) => this.key = key;
    public void Remove() => key = null;
}

/// <summary>The protection of the device key at rest, which the screens give: Windows' own protection of the user's
/// data, later the TPM. <see cref="Protect"/> gives the bytes that the key's file holds, and <see cref="Unprotect"/>
/// gives the key's bytes back, or throws when they do not open. The library has no protection of its own, so that no
/// build keeps a key in the clear by mistake.</summary>
public interface IKeyProtection
{
    byte[] Protect(byte[] key);
    byte[] Unprotect(byte[] stored);
}

/// <summary>The device key in one file, through the screens' <see cref="IKeyProtection"/>: it stays between starts, so
/// that a start needs no new code (the iPhone keeps it in its keychain). The file is written whole or not at all, and
/// on a system with file modes only this user may read it. Keep it outside the store's folder, which holds no key.</summary>
public sealed class FileKeyStore(string path, IKeyProtection protection) : IDeviceKeyStore
{
    public string FilePath { get; } = path;

    public bool Has => File.Exists(FilePath);

    public string? Read()
    {
        if (!File.Exists(FilePath)) return null;
        var plain = protection.Unprotect(File.ReadAllBytes(FilePath));
        try { return Encoding.UTF8.GetString(plain); }
        finally { CryptographicOperations.ZeroMemory(plain); }
    }

    public void Write(string key)
    {
        var plain = Encoding.UTF8.GetBytes(key);
        byte[] stored;
        try { stored = protection.Protect(plain); }
        finally { CryptographicOperations.ZeroMemory(plain); }
        if (Path.GetDirectoryName(Path.GetFullPath(FilePath)) is { } folder) Directory.CreateDirectory(folder);
        var temporary = FilePath + ".new";
        var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
        if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        using (var stream = new FileStream(temporary, options))
        {
            stream.Write(stored);
            stream.Flush(flushToDisk: true);
        }
        File.Move(temporary, FilePath, overwrite: true);
    }

    /// <summary>Takes the key off this PC. A key file that is not there is no error.</summary>
    public void Remove()
    {
        File.Delete(FilePath + ".new");
        File.Delete(FilePath);
    }
}

/// <summary>The clocks of the store: this device's wall clock, a clock that only goes forward (uptime, for the cadence,
/// the cap and the holds), and a delay. The tests give their own.</summary>
public interface IStoreClock
{
    DateTimeOffset Now { get; }
    double Uptime { get; }
    System.Threading.Tasks.Task Delay(TimeSpan delay, System.Threading.CancellationToken cancel);
}

/// <summary>The real clocks.</summary>
public sealed class SystemClock : IStoreClock
{
    public static readonly SystemClock Shared = new();
    public DateTimeOffset Now => DateTimeOffset.UtcNow;
    public double Uptime => Environment.TickCount64 / 1000.0;
    public System.Threading.Tasks.Task Delay(TimeSpan delay, System.Threading.CancellationToken cancel) =>
        System.Threading.Tasks.Task.Delay(delay, cancel);
}

/// <summary>What one <see cref="OwnerStore"/> needs: the folder of its own files (the hub address, the last reading, the
/// newest items of each chat, the seen marks, the drafts and the outbox), the key store, and the client label of each
/// write.</summary>
public sealed record StoreSettings
{
    public required string Folder { get; init; }
    public required IDeviceKeyStore Keys { get; init; }
    /// <summary>The words of X-Fleet-Client: what the hub keeps as the client of each message ("founderizer-windows/1/…").</summary>
    public string ClientLabel { get; init; } = "founderizer-windows/1";
    public HubClientOptions Client { get; init; } = new();
    public IStoreClock Clock { get; init; } = SystemClock.Shared;
    /// <summary>This PC's Tailscale, so that a PC with no hub address finds its hub by itself (the Mac's findHub); null
    /// looks for none.</summary>
    public ITailscaleStatus? Tailscale { get; init; }
    /// <summary>The zone and culture of the models that a change compares; null is this PC's own at each change
    /// (<see cref="ScreenContext.Local"/>), as the screens draw them.</summary>
    public ScreenContext? Context { get; init; }
    /// <summary>For the tests: what asks one device whether it answers as a hub; null is its GET /health.</summary>
    internal Func<Uri, System.Threading.CancellationToken, System.Threading.Tasks.Task<bool>>? AnswersHealth { get; init; }
    /// <summary>The box of this PC's secrets at rest (<see cref="FileSecretBox"/> in the app's own folder), which holds the
    /// key of the owner's computer for each hub that this PC owns. Null: this PC can be no owner's computer.</summary>
    public ISecretBox? Box { get; init; }
    /// <summary>What this build of the owner's app can do, as the hub's names of <c>owner_computer.can</c> (the plan's
    /// rule 17): the window gives the names of the pages that it has. The hub asks the owner of a PC only for these.</summary>
    public IReadOnlyList<string> Can { get; init; } = [];
    /// <summary>The window has the welcome page of the first run (piece U1): a PC with no Tailscale, or with no hub on
    /// it, opens there (<see cref="Screens.FirstPage"/>). Without it such a PC opens on Add this PC, as in step 1.</summary>
    public bool Welcome { get; init; }
    /// <summary>**The log of a Needs-you item that a reading left out** (<see cref="MobileSnapshot.LeftOutLines"/>): each
    /// line once in a run of the app, with no text or value of the item; the window writes it to update.log. Null writes
    /// none.</summary>
    public Action<string>? LeftOut { get; init; }
}

/// <summary>What this PC is to a hub (the plan's rule 9: one role for each hub), kept with the hub's address: a device
/// of an owner who has a Mac, with its device key, or the owner's own computer, with the key of the owner's computer.</summary>
public enum HubRole { Device, Owner }

/// <summary>The hub's address as the store keeps it (hub.json), with this PC's role there: "owner", or none for a device,
/// so a kept hub of step 1, which has no role in its file, reads as a device.</summary>
internal sealed record KeptHub(string? Hub, string? Role = null)
{
    public const string OwnerRole = "owner";
    public static KeptHub Of(Uri hub, HubRole role) => new(hub.ToString(), role == HubRole.Owner ? OwnerRole : null);
    public HubRole RoleThere() => Role == OwnerRole ? HubRole.Owner : HubRole.Device;
}

/// <summary>Where this device's key stands (the iPhone's keyState): none, locked (it needs the owner before it opens),
/// in hand, or it did not open.</summary>
public enum KeyState { None, Locked, InHand, Failed }

/// <summary>A file that the owner picked for a message or an answer (the iPhone's StagedFile). Its bytes wait in the
/// store's folder from the moment it is picked, so it stays between starts; then it goes up with its own number, so a
/// repeat is one file on the hub and never a second one. <see cref="File"/> is what the hub holds of it once its upload
/// worked, and only then does a message carry it.</summary>
public sealed record StagedFile
{
    /// <summary>The number of its upload (X-Fleet-Request-Id), and the name of its bytes in the store's folder.</summary>
    public required Guid RequestId { get; init; }
    public required string Name { get; init; }
    public required string Mime { get; init; }
    public required long Size { get; init; }
    /// <summary>What the hub called it, once its upload worked. Until then its bytes wait on this PC.</summary>
    public MessageAttachment? File { get; init; }
    /// <summary>Why its last upload did not work, in the owner's words.</summary>
    public string? Failure { get; init; }
    /// <summary>The app made this ZIP itself (<see cref="MessageAttachment.ToSend"/>'s ZIP of a file that passes no check
    /// of the hub's, owner API 1.399): it goes up only to a hub that names `zip_files`, at its first upload and at each
    /// one after it (<see cref="OwnerStore.UploadAsync"/>), as the hub of the moment can change while it waits.</summary>
    public bool AppZip { get; init; }
    /// <summary>The hub and the database whose number <see cref="File"/> is (<see cref="StoreState.FilePlace"/>): a
    /// number names that file there only. Null for a file that is not on a hub, and for one that went up before this
    /// field came, whose place this PC did not keep: such a file goes up again before its message, as one of another
    /// place does (OwnerStore's FreshFilesAsync, the Mac's forgetFilesOfAnotherFleet).</summary>
    public string? Place { get; init; }

    /// <summary>The hub's id of it, or null while it waits on this PC.</summary>
    public long? Id => File?.Id;
    public bool IsOnHub => File is not null;
}

/// <summary>One chat that the store holds: its items, oldest first, as far as this device read it.</summary>
public sealed record ChatPageState
{
    public required string Agent { get; init; }
    public ValueList<MobileChatItem> Items { get; init; } = ValueList<MobileChatItem>.Empty;
    /// <summary>The items are the chat's whole history: its first read gave fewer than a page (StoreState.ChatFirstPage),
    /// and every read since joined on. A request raised before the oldest item stands at the chat's start only then.</summary>
    public bool Whole { get; init; }
}

/// <summary>One task's page that the store holds: the task in full, its notes so far, its holds and outcomes, the
/// permissions that its thread shows, and its record as far as this device read it.</summary>
public sealed record TaskPageState
{
    public required FleetTask Task { get; init; }
    public ValueList<ProgressNote> Notes { get; init; } = ValueList<ProgressNote>.Empty;
    public ValueList<TaskHold> Holds { get; init; } = ValueList<TaskHold>.Empty;
    public ValueList<TaskOutcome> Outcomes { get; init; } = ValueList<TaskOutcome>.Empty;
    /// <summary>The permissions that wait or were refused (owner API 1.161; empty from an older hub).</summary>
    public ValueList<TaskPermission> Permissions { get; init; } = ValueList<TaskPermission>.Empty;
    /// <summary>The owner's guidance of the task (owner API 1.162; empty from an older hub).</summary>
    public ValueList<TaskSteer> Steers { get; init; } = ValueList<TaskSteer>.Empty;
    /// <summary>The heads of its subtasks by id, and of its parent (owner API 1.163); null from an older hub, whose
    /// page takes them from the reading's heads.</summary>
    public ValueList<MobileTaskHead>? Subtasks { get; init; }
    public MobileTaskHead? ParentTask { get; init; }
    /// <summary>The task's record (GET /ui/tasks/&lt;id&gt;/events), once its first read has every page; null before.</summary>
    public TaskActivity? Activity { get; init; }
    /// <summary>Why the last read of the record failed: the hub's own sentence, else "Activity is unavailable.
    /// Retrying…"; null once a read answers.</summary>
    public string? ActivityError { get; init; }
}

/// <summary>The AI provider that one attempt of a task ran on (a top-level `session` event).</summary>
public sealed record AttemptRuntime(long Attempt, string Runtime);

/// <summary>What a task's record says, as the screens draw it (the Mac's TaskActivity): its top rows as they show, the AI
/// providers of each attempt, the files that completed tools changed, and the newest event read.</summary>
public sealed record TaskActivity
{
    public long Cursor { get; init; }
    public ValueList<ShownRow> TopRows { get; init; } = ValueList<ShownRow>.Empty;
    public ValueList<AttemptRuntime> Runtimes { get; init; } = ValueList<AttemptRuntime>.Empty;
    public ValueList<FileChange> ChangedFiles { get; init; } = ValueList<FileChange>.Empty;
    /// <summary>Every row, the child agents' too, for a child's thread and for the rows that a call's agent wrote.</summary>
    public ValueList<ActivityRow> Rows { get; init; } = ValueList<ActivityRow>.Empty;
    public ImmutableHashSet<long> KeptScripts { get; init; } = ImmutableHashSet<long>.Empty;
    public ValueList<ModelUse> Models { get; init; } = ValueList<ModelUse>.Empty;
    public ValueList<PlanEntry> Plan { get; init; } = ValueList<PlanEntry>.Empty;
    public ValueList<TaskChild> Children { get; init; } = ValueList<TaskChild>.Empty;

    public static TaskActivity Of(ActivityTimeline timeline, long cursor) => new()
    {
        Cursor = cursor,
        Rows = ValueList.Of(timeline.Rows),
        KeptScripts = timeline.KeptScripts.ToImmutableHashSet(),
        Models = ValueList.Of(timeline.Models),
        Plan = ValueList.Of(timeline.Plan),
        Children = ValueList.Of(ActivityTimeline.ChildAgents(timeline.Rows)),
        TopRows = ValueList.Of(timeline.TopRows),
        Runtimes = ValueList.Of(timeline.Runtimes.OrderBy(r => r.Key)
                                    .SelectMany(r => r.Value.Select(runtime => new AttemptRuntime(r.Key, runtime)))),
        ChangedFiles = ValueList.Of(timeline.ChangedFiles),
    };
}

/// <summary>The checked outputs of the open task's accepted result (the Mac's ArtifactPreview): the list once read, the
/// file opened and its verified content, the words while a read runs, and the last error.</summary>
public sealed record OutputsState
{
    public long Task { get; init; }
    public ValueList<ArtifactFile> Files { get; init; } = ValueList<ArtifactFile>.Empty;
    /// <summary>The list was read: "Reload outputs", and the line for a result with no file.</summary>
    public bool Listed { get; init; }
    public ArtifactContent? Opened { get; init; }
    /// <summary>"Loading checked outputs…" or "Loading and verifying output…", with Cancel.</summary>
    public string? Loading { get; init; }
    public string? Error { get; init; }
}

/// <summary>The store's whole state at one moment, immutable: what the screens draw from, through the models of
/// <see cref="Screens"/>. Each new state has a higher <see cref="Version"/>. The rules of the iPhone's MobileStore.</summary>
public sealed record StoreState
{
    /// <summary>The longest that a reading counts as current: the slowest cadence (30 s) and a request's whole time (15 s).</summary>
    public static readonly TimeSpan CurrentFor = TimeSpan.FromSeconds(45);
    /// <summary>The most characters of a message or an answer.</summary>
    public const int TextLimit = 16_000;

    internal ClientStateDB? ScreenDB { get; init; }
    internal PageKind? Screen { get; init; }
    internal ActivityPeriod BoardPeriod { get; init; } = ActivityPeriod.Week;
    internal string? BoardAgent { get; init; }
    internal int LaneLimit { get; init; } = 60;
    internal bool EndedOpen { get; init; }
    internal long? SelectedNeed { get; init; }

    public long Version { get; init; }
    /// <summary>The hub's address, or null on a PC that has none yet (no read, no words of an outage).</summary>
    public Uri? Hub { get; init; }
    /// <summary>What this PC is to that hub: a device (step 1), or the owner's computer, whose every call carries the
    /// key of the owner's computer in place of the device key.</summary>
    public HubRole Role { get; init; }
    /// <summary>The window has the welcome page of the first run (<see cref="StoreSettings.Welcome"/>).</summary>
    public bool HasWelcome { get; init; }
    public bool HasNoHub => Hub is null;
    /// <summary>The address error of the last Connect, in the owner's words.</summary>
    public string? AddressError { get; init; }
    public KeyState Key { get; init; }
    /// <summary>The key store's own words when the key did not open (for a screen reader).</summary>
    public string? KeyDetail { get; init; }
    /// <summary>This device as GET /ui/owner/devices names it.</summary>
    public MobileDevice? Device { get; init; }
    /// <summary>The newest reading of GET /ui/mobile, kept between launches.</summary>
    public MobileSnapshot? Fleet { get; init; }
    /// <summary>When that reading's body came (wall clock): a 304 does not move it.</summary>
    public DateTimeOffset? SnapshotAt { get; init; }
    /// <summary>When a read last answered (200 or 304): null at each launch until one does.</summary>
    public DateTimeOffset? LastRead { get; init; }
    /// <summary>The end of the last read attempt: every age counts from it.</summary>
    public DateTimeOffset? Clock { get; init; }
    /// <summary>The last read failed: the error, whether the hub decided (a definitive refusal), and its `auth`.</summary>
    public HubException? ReadError { get; init; }
    public bool ReadWasRefused { get; init; }
    public string? AuthProblem { get; init; }
    /// <summary>A request of the read now took longer than twice the slowest of the last good read.</summary>
    public bool ReadHeld { get; init; }
    /// <summary>The first read since the window came to the front runs, for its first second.</summary>
    public bool FirstReadWaits { get; init; }
    public bool Refreshing { get; init; }
    /// <summary>The chats as far as this device read them, by agent.</summary>
    public ImmutableDictionary<string, ChatPageState> Chats { get; init; } = ImmutableDictionary<string, ChatPageState>.Empty;
    public ImmutableDictionary<long, TaskPageState> TaskPages { get; init; } = ImmutableDictionary<long, TaskPageState>.Empty;
    /// <summary>The checked outputs of the open task, or null: nothing pressed, or another task.</summary>
    public OutputsState? Outputs { get; init; }
    /// <summary>Every ended task (GET /ui/mobile/ended, owner API 1.166), read again when the reading's `ended_mark` is
    /// not its mark: from a hub with `ended_blocks` (owner API 1.270), its window joined with the blocks of the older
    /// heads (EndedBlocks). Null before its first read and from a hub without `mobile_ended`.</summary>
    public EndedReading? Ended { get; init; }

    /// <summary>The ended heads to count and open beside the reading's own, from this generation only.</summary>
    public IReadOnlyList<MobileTaskHead>? EndedTasks => Ended is { } ended && Fleet is { } fleet && ended.Db == fleet.Db ? ended.Tasks : null;

    /// <summary>Every task head that the device holds (Activity.AllTasks with the ended read).</summary>
    public IReadOnlyList<MobileTaskHead> AllTasks() => Fleet is { } fleet ? Activity.AllTasks(fleet, EndedTasks) : [];
    /// <summary>The oldest stalled/waiting write (for PendingBar and Settings), or the oldest active write while sending.</summary>
    public PendingRequest? Pending { get; init; }
    /// <summary>Ordered non-empty outbox scopes (oldest first).</summary>
    public ValueList<OutboxScope> OutboxOrder { get; init; } = ValueList<OutboxScope>.Empty;
    /// <summary>FIFO request queues per causal scope.</summary>
    public ImmutableDictionary<OutboxScope, ValueList<PendingRequest>> OutboxLanes { get; init; } =
        ImmutableDictionary<OutboxScope, ValueList<PendingRequest>>.Empty;
    /// <summary>Scopes currently transmitting over HTTP (at most <see cref="Outbox.MaxConcurrentScopes"/>).</summary>
    public ImmutableHashSet<OutboxScope> SendingScopes { get; init; } = ImmutableHashSet<OutboxScope>.Empty;
    /// <summary>A confirmed message that its chat has not read back yet: its bubble stays until then.</summary>
    public PendingRequest? Delivered { get; init; }
    public bool Sending { get; init; }
    /// <summary>What the owner must know about the last write.</summary>
    public string? SendError { get; init; }
    /// <summary>The outbox cannot be used, so nothing is sent; its words, and the system's.</summary>
    public string? StorageError { get; init; }
    public string? StorageErrorDetail { get; init; }
    /// <summary>The answers that the hub took, by request, until the reading folds their request.</summary>
    public ImmutableDictionary<long, PendingRequest> AnswersTaken { get; init; } = ImmutableDictionary<long, PendingRequest>.Empty;
    /// <summary>The presses that wait for the store to write, by request: the option's index.</summary>
    public ImmutableDictionary<long, int> WaitingPresses { get; init; } = ImmutableDictionary<long, int>.Empty;
    /// <summary>**His answers that wait 5 seconds on their cards, with Undo, before they go** (<see cref="OwnerStore.Hold"/>),
    /// by request, in memory only: nothing of one is in the outbox or at the hub until its wait ends.</summary>
    public ImmutableDictionary<long, HeldAnswer> HeldAnswers { get; init; } = ImmutableDictionary<long, HeldAnswer>.Empty;
    /// <summary>What his last Undo gave back to each card (<see cref="OwnerStore.Undo"/>), in memory only.</summary>
    public ImmutableDictionary<long, UndoneAnswer> Undone { get; init; } = ImmutableDictionary<long, UndoneAnswer>.Empty;
    /// <summary>The time of the newest reply that the owner saw, by agent, for one hub and generation.</summary>
    public ImmutableDictionary<string, double> Seen { get; init; } = ImmutableDictionary<string, double>.Empty;
    public string? SeenContext { get; init; }
    /// <summary>One draft for each agent, and one for each open request.</summary>
    public ImmutableDictionary<string, string> Drafts { get; init; } = ImmutableDictionary<string, string>.Empty;
    /// <summary>**The words of each task's guidance box** (the Mac's guidanceDrafts), in memory only: they stay until the
    /// outbox has his guidance (OwnerStore's Queue takes them, with the box's quotes), so a guidance that does not go keeps
    /// its words and its quotes in the box.</summary>
    public ImmutableDictionary<long, string> GuidanceDrafts { get; init; } = ImmutableDictionary<long, string>.Empty;
    /// <summary>Compact quoted reply chips staged in each composer ("agent:&lt;name&gt;" or "task:&lt;id&gt;"), in memory only.</summary>
    public ImmutableDictionary<string, ValueList<ChatQuote>> Quotes { get; init; } = ImmutableDictionary<string, ValueList<ChatQuote>>.Empty;
    public ValueList<ChatQuote> QuotesFor(string composer) => Quotes.GetValueOrDefault(composer, ValueList<ChatQuote>.Empty);
    public ImmutableDictionary<long, string> AnswerDrafts { get; init; } = ImmutableDictionary<long, string>.Empty;
    /// <summary>**The field of Needs clarification of each card where it stands, with his words, in memory only**
    /// (owner feature `need_clarify`; the Mac's clarifyDrafts, the iPhone's clarifyDrafts): a press on the link puts the
    /// field there, and it stays while the card takes a message, also when he empties it; it goes back to its link when
    /// the outbox has his message. The same on Needs you and in the agent's chat. Never in a file, because a key pasted
    /// there by mistake must not stay on this PC's disk; they go when the hub refuses registered login text, with the
    /// generation, and at each read for a card that is no longer open.</summary>
    public ImmutableDictionary<long, string> ClarifyDrafts { get; init; } = ImmutableDictionary<long, string>.Empty;
    /// <summary>**The presses on each card with steps, in memory only** (owner feature `need_steps`; steps-build-design.md,
    /// section 5, "State"), as <see cref="ClarifyDrafts"/>: the card in a chat and the request at hand on Needs you show
    /// the same question. Each holds the hub and the database id (`db`) that it is of; never the hub's generation of its
    /// configuration, so his answer to another card or a saved key keeps them. They go when the card is no longer open in
    /// a reading, with the database id, and with the hub.</summary>
    public ImmutableDictionary<long, QuestionPresses> Presses { get; init; } = ImmutableDictionary<long, QuestionPresses>.Empty;

    /// <summary>The indexes that he pressed on card <paramref name="need"/> before the question at hand, on the hub and
    /// database that the store reads; none for a card with no presses there, and for presses of another hub or
    /// database.</summary>
    public ValueList<int> PressedOn(long need) =>
        Presses.TryGetValue(need, out var presses) && presses.Hub == Hub && Fleet is { } fleet && presses.Database == fleet.Db
            ? presses.Pressed : ValueList<int>.Empty;
    /// <summary>**The boxes whose words hold what looks like a key that he chose to send** ("Keep it" of the hold,
    /// <see cref="KeyHold"/>), by their names (<see cref="KeyHold.Chat"/>, <see cref="KeyHold.Answer"/>,
    /// <see cref="KeyHold.Talk"/>), in memory only, while their words still hold a key.</summary>
    public ImmutableHashSet<string> KeysKept { get; init; } = ImmutableHashSet<string>.Empty;
    /// <summary>**The drafts that held what looks like a key since their box was last empty**, by their boxes
    /// (<see cref="KeyHold.Chat"/>, <see cref="KeyHold.Answer"/>): the drafts' file keeps none of them, also once the
    /// words hold no key any more (one Backspace in a pasted key leaves 31 of its 32 characters), until the box is empty
    /// or its words went.</summary>
    public ImmutableHashSet<string> KeyDrafts { get; init; } = ImmutableHashSet<string>.Empty;

    /// <summary>**The words of <paramref name="box"/> wait for his choice**: they hold what looks like a key
    /// (<see cref="KeyInText"/>), and he did not choose to keep it. They do not go, and Send stands down.</summary>
    public bool HoldsKey(string box, string text) => !KeysKept.Contains(box) && KeyInText.Contains(text);
    /// <summary>How many times the store itself put words into the field of each card while it may stand (the Discard
    /// of a refused message gives its words back): the window loads the store's words then, and when the field comes to
    /// stand, never on another draw (<see cref="ClarifyField"/>).</summary>
    public ImmutableDictionary<long, int> ClarifyGiven { get; init; } = ImmutableDictionary<long, int>.Empty;
    /// <summary>**The talk of each card as the hub's receipt of his last message under it gave it**, by item, until a
    /// reading has as many lines (the iPhone's talkTaken): his message stands in the card from the receipt.</summary>
    public ImmutableDictionary<long, ValueList<NeedMessage>> TalkTaken { get; init; } = ImmutableDictionary<long, ValueList<NeedMessage>>.Empty;
    /// <summary>**The time of each card that the hub's receipt of a Later set aside** (owner feature `need_later`), by
    /// card, until a reading has the card's `later_until`, the card is no longer open, or the time passed: the card stays
    /// in "N later" from the receipt (<see cref="LaterOnTheirWay"/>), also when the write's wait ended at the receipt
    /// and its hold went before the reading after it (a write that could not take its card's line itself). A reading that
    /// still has no `later_until` keeps it aside until its time, also when another device brought the card back between
    /// the receipt and that reading: the next reading with the card's own `later_until`, or the time, ends it.</summary>
    public ImmutableDictionary<long, double> LaterTaken { get; init; } = ImmutableDictionary<long, double>.Empty;
    /// <summary>The files picked for a composer ("agent:&lt;name&gt;", "need:&lt;id&gt;"), in the order he picked them,
    /// kept between starts.</summary>
    public ImmutableDictionary<string, ValueList<StagedFile>> Staged { get; init; } = ImmutableDictionary<string, ValueList<StagedFile>>.Empty;
    /// <summary>The picked files whose upload runs now.</summary>
    public ImmutableHashSet<Guid> Uploading { get; init; } = ImmutableHashSet<Guid>.Empty;
    /// <summary>The files of messages whose bytes are read now, and those whose last read failed ("Not loaded").</summary>
    public ImmutableHashSet<long> FilesReading { get; init; } = ImmutableHashSet<long>.Empty;
    public ImmutableHashSet<long> FilesUnloaded { get; init; } = ImmutableHashSet<long>.Empty;
    /// <summary>Why the last file that he picked was not taken (its type, its size, the count), in his words, and the
    /// system's words when this PC could not keep it.</summary>
    public string? FileError { get; init; }
    public string? FileErrorDetail { get; init; }
    /// <summary>Where the search for a hub on this PC's Tailscale stands (a PC with no hub address looks for one).</summary>
    public HubSearch Search { get; init; }
    /// <summary>The chat and the task that a screen shows now: the store reads them first on each pass.</summary>
    public string? OpenChat { get; init; }
    public long? OpenTask { get; init; }
    /// <summary>The window is in front: the store reads only then.</summary>
    public bool Front { get; init; }

    // ---------------------------------------------------------------- the rules that the screens ask

    /// <summary>The hub serves this owner feature.</summary>
    public bool Offers(string feature) => Fleet?.Offers(feature) == true;

    /// <summary>A write may go: the reading is current (a slow read does not stop it), nothing is sending, no request
    /// waits, and the outbox can be used.</summary>
    public bool AnswersWrites(DateTimeOffset now) =>
        Fleet is not null && ReadError is null && LastRead is { } read && Max(Clock, now) - read < CurrentFor;

    public bool IsFresh(DateTimeOffset now) => AnswersWrites(now) && !ReadHeld;

    /// <summary>The screens draw the reading as current: it is fresh, or the first read of this return runs for its
    /// first second. Otherwise every page draws it as the last reading.</summary>
    public bool ShowsCurrent(DateTimeOffset now) => IsFresh(now) || (FirstReadWaits && Fleet is not null && ReadError is null);

    public bool ReadsAgain => Refreshing && Fleet is not null && ReadError is null;

    /// <summary>The items of a chat's first read (the hub's MOBILE_CHAT): the newest 30, then only newer ones.</summary>
    public const int ChatFirstPage = 30;

    public int ActiveScopeCount => !SendingScopes.IsEmpty ? SendingScopes.Count : (Sending ? Outbox.MaxConcurrentScopes : 0);

    public PendingRequest? PendingIn(OutboxScope scope) =>
        OutboxLanes.TryGetValue(scope, out var lane) && lane.Count > 0 ? lane[0]
        : OutboxLanes.IsEmpty && Pending?.Scope == scope ? Pending : null;

    public bool IsSendingIn(OutboxScope scope) =>
        SendingScopes.Contains(scope) || (SendingScopes.IsEmpty && Sending && (Pending is null || Pending.Scope == scope));

    public bool HasPendingAnswer(long needId) =>
        OutboxLanes.TryGetValue(OutboxScope.Need(needId), out var lane)
            ? lane.Any(r => r.NeedId == needId)
            : OutboxLanes.IsEmpty && Pending?.NeedId == needId;

    /// <summary>His answer to <paramref name="need"/> in the outbox that the hub did not refuse: on its way, or waiting for
    /// its receipt. Its card reads it, whatever another scope sends.</summary>
    public PendingRequest? AnswerOnItsWay(long need) =>
        OutboxLanes.TryGetValue(OutboxScope.Need(need), out var lane)
            ? lane.FirstOrDefault(r => r.NeedId == need && r.Refusal is null)
            : OutboxLanes.IsEmpty && Pending is { Refusal: null } p && p.NeedId == need ? p : null;

    /// <summary>Every request of the outbox, scope by scope in their order.</summary>
    public IEnumerable<PendingRequest> OutboxRequests =>
        OutboxLanes.IsEmpty ? Pending is { } p ? [p] : []
        : OutboxOrder.SelectMany(scope => OutboxLanes.GetValueOrDefault(scope) ?? ValueList<PendingRequest>.Empty);

    /// <summary>The scope of a message to <paramref name="agent"/>: its own chat on a hub with direct chat, else the
    /// manager's (<see cref="PendingRequest.Scope"/>).</summary>
    public OutboxScope ChatScope(string agent) =>
        OutboxScope.Chat(Offers("direct_chat") && !string.IsNullOrEmpty(agent) ? agent : "manager");

    public bool CanWrite(OutboxScope scope, DateTimeOffset now)
    {
        if (!AnswersWrites(now) || StorageError is not null) return false;
        if (OutboxLanes.TryGetValue(scope, out var lane) && lane.Count > 0)
        {
            if (!SendingScopes.Contains(scope)) return false;
            if (lane[0].Refusal is not null) return false;
            if (scope.Kind == "need" && lane.Any(r => r.NeedId == scope.Id)) return false;
            return lane.Count < Outbox.MaxPerScopeDepth;
        }
        // its send still holds the scope after its last request: the write joins it
        if (SendingScopes.Contains(scope)) return true;
        if (OutboxLanes.IsEmpty && Pending is { } single && single.Scope == scope)
        {
            return Sending && single.Refusal is null && single.NeedId != scope.Id;
        }
        // **a scope that no send holds takes a new write also while every slot is taken** (R23's first reader of round 5):
        // its head waits in line for a slot (OwnerStore.ClaimOrWaitLocked), and a send that gives its slot up gives it there
        return true;
    }

    public bool CanWrite(DateTimeOffset now) =>
        AnswersWrites(now) && StorageError is null && ActiveScopeCount < Outbox.MaxConcurrentScopes;

    public WriteHold? HoldsWrites(OutboxScope scope, DateTimeOffset now)
    {
        if (CanWrite(scope, now)) return null;
        if (StorageError is { } storage) return new WriteHold(false, storage);
        if (PendingIn(scope) is not null)
        {
            return IsSendingIn(scope) ? new WriteHold(true, null) : new WriteHold(false, SavedRequestWaits);
        }
        if (ActiveScopeCount >= Outbox.MaxConcurrentScopes) return new WriteHold(true, null);
        if (!HasNoHub && Front && ReadCanCome) return new WriteHold(true, null);
        return new WriteHold(false, UnavailableWords(now) ?? KeyWords ?? NoAnswer);
    }

    /// <summary>Why a write of the owner cannot go now, or null when it can. <c>Waits</c> when the cause ends by itself:
    /// all concurrency slots are on their way, or the reading is not answered yet while a read of the hub can come in front.</summary>
    public WriteHold? HoldsWrites(DateTimeOffset now)
    {
        if (CanWrite(now)) return null;
        if (StorageError is { } storage) return new WriteHold(false, storage);
        if (ActiveScopeCount >= Outbox.MaxConcurrentScopes) return new WriteHold(true, null);
        if (Pending is not null) return new WriteHold(false, SavedRequestWaits);
        if (!HasNoHub && Front && ReadCanCome) return new WriteHold(true, null);
        return new WriteHold(false, UnavailableWords(now) ?? KeyWords ?? NoAnswer);
    }

    /// <summary>A write that cannot go while a request waits in the outbox (the Mac's "A saved request waits. Check it
    /// below.", with the place where the PC shows that request, as the iPhone does).</summary>
    public const string SavedRequestWaits = "A saved request waits. Check it in Settings.";
    /// <summary>The iPhone's line for a hub that does not answer.</summary>
    public const string NoAnswer = "Your hub did not answer. Check that its server is on.";
    /// <summary>A write that waited while the hub or its generation changed (the Mac's "Not saved. The hub connection
    /// changed.").</summary>
    public const string ConnectionChanged = "Not sent. The hub connection changed.";

    /// <summary>**This card's own request waits in the outbox and no send carries it** (the iPhone's waitsUnsent): its
    /// answer, or his message under it, of this hub and generation, which an error stopped, the hub refused, or the app
    /// started with. Only Try again, or Discard of a refused one, moves it, so a press on the card's options is dropped
    /// and does not wait behind it with no end (OwnerStore.Press).</summary>
    public bool WaitsUnsent(long need)
    {
        var scope = OutboxScope.Need(need);
        return PendingIn(scope) is { } p && !IsSendingIn(scope) &&
               (p.NeedId == need || p.TalkNeed == need || p.LaterNeed == need) && p.Hub == Hub && p.Database == Fleet?.Db;
    }

    /// <summary>His answer that waits on <paramref name="need"/> (<see cref="HeldAnswers"/>), on the hub and generation
    /// that the store reads and while the request is open there; null where none does. A hold of another hub or
    /// generation, or of a request that closed meanwhile, shows nowhere, and its press finds that when it goes.</summary>
    public HeldAnswer? HeldOn(long need) =>
        HeldAnswers.TryGetValue(need, out var held) && held.Hub == Hub && Fleet is { } fleet && held.Database == fleet.Db &&
        fleet.Needs.Any(n => n.Id == need && n.IsOpen) ? held : null;

    /// <summary>His answer that waits on <paramref name="need"/> (<see cref="HeldOn"/>), but not a card that he set aside
    /// (<see cref="CardAnswerKind.Later"/>), which is no answer: its card stays open, at hand from the row "N later".</summary>
    public HeldAnswer? AnswerHeldOn(long need) => HeldOn(need) is { Answer.Kind: not CardAnswerKind.Later } held ? held : null;

    /// <summary>**The cards that he set aside a moment ago** (owner feature `need_later`; the Mac's AnswerHolds.laterPending):
    /// each with Undo for 5 seconds, on its way to the hub, or taken by the hub before a reading has it
    /// (<see cref="LaterTaken"/>), by its card, with the time that he chose. They are in the row "N later" with that time
    /// from his press, and in no count of what waits for him. On its way is in the outbox with no refusal, of this hub and
    /// generation, while the card is open here (<see cref="OwnerCommand.Later"/>): one that the hub refused brings its
    /// card back to the lane, and the request line shows the refusal. Each one only while its time is after the reading's
    /// (the verdict's should 1): after it the Mac and the iPhone show the card again, and so does the PC, also for one
    /// that did not go (OwnerStore.DropPastLaters takes it out of the outbox). His newest time wins.</summary>
    public IReadOnlyDictionary<long, double> LaterOnTheirWay()
    {
        var later = new Dictionary<long, double>();
        if (Fleet is not { } fleet) return later;
        foreach (var (card, until) in LaterTaken)
            if (until > fleet.Time && fleet.Needs.Any(n => n.Id == card && n.IsOpen)) later[card] = until;
        foreach (var request in OutboxRequests)
            if (request is { Refusal: null, Command: { Kind: OwnerCommand.LaterKind } command } && request.Hub == Hub &&
                request.Database == fleet.Db && command.Until > fleet.Time && fleet.Needs.Any(n => n.Id == command.Target && n.IsOpen))
                later[command.Target] = command.Until;
        foreach (var id in HeldAnswers.Keys)
            if (HeldOn(id) is { Answer.Kind: CardAnswerKind.Later } held && held.Answer.Until > fleet.Time) later[id] = held.Answer.Until;
        return later;
    }

    /// <summary>A card's title in the request line, from a reading of the hub and generation of <paramref name="p"/>
    /// only: open or answered (<see cref="PendingSummary"/>, Screens.RequestName).</summary>
    internal string? CardTitle(PendingRequest p, long card) =>
        p.Hub == Hub && Fleet is { } fleet && fleet.Db == p.Database
            ? fleet.Needs.Concat(fleet.AnsweredNeeds ?? []).FirstOrDefault(n => n.Id == card)?.Title : null;

    /// <summary>**The one answer that waits with Undo on a page of the window** (the Mac's AnswerHolds.onAnyPage; one held
    /// answer for the whole app, F12): its wait has not ended, it has a page, and <see cref="HeldOn"/> shows it; null where
    /// none does.</summary>
    public HeldAnswer? HeldOnAPage()
    {
        foreach (var need in HeldAnswers.Keys.Order())
            if (HeldOn(need) is { Leaving: false, Place: not null } held) return held;
        return null;
    }

    /// <summary>**The requests whose answer of his is on its way** (the Mac's onItsWay of NeedsBoard): held with Undo or
    /// leaving its hold, in the outbox with no refusal, or taken by the hub until the reading folds it. Each left Needs
    /// you at his answer (F12), and the pane's count is one less for it.</summary>
    public IReadOnlySet<long> AnswersOnTheirWay()
    {
        var sent = new HashSet<long>();
        foreach (var lane in OutboxLanes.Values)
            foreach (var item in lane)
                if (item is { NeedId: { } n, Refusal: null }) sent.Add(n);
        if (OutboxLanes.IsEmpty && Pending is { NeedId: { } pending, Refusal: null }) sent.Add(pending);
        foreach (var id in AnswersTaken.Keys) sent.Add(id);
        foreach (var id in HeldAnswers.Keys) if (AnswerHeldOn(id) is not null) sent.Add(id);
        return sent;
    }

    /// <summary>**The talk under a card, as the card shows it** (the iPhone's talk(of:)): his messages and the agent's
    /// replies, oldest first, open or answered, on a hub that names `need_clarify`; the receipt's while the reading does
    /// not have his last message yet (<see cref="TalkTaken"/>).</summary>
    public IReadOnlyList<NeedMessage> TalkOf(OwnerNeed need)
    {
        var read = need.ShownTalk(Fleet);
        return Offers(NeedClarify.Feature) && TalkTaken.TryGetValue(need.Id, out var taken) && taken.Count > read.Count
            ? taken : read;
    }

    public bool CanRetry(DateTimeOffset now) => Pending is { } p && CanRetry(p, now);

    /// <summary>Try again of <paramref name="p"/>, a request that waits with no send of its scope (R23: the one that a
    /// line shows, by its number, whatever another scope's request does meanwhile).</summary>
    public bool CanRetry(PendingRequest p, DateTimeOffset now) =>
        AnswersWrites(now) && !IsSendingIn(p.Scope) && ActiveScopeCount < Outbox.MaxConcurrentScopes &&
        StorageError is null && p.Refusal is null && p.Hub == Hub && p.Database == Fleet?.Db;

    /// <summary>**What stands between this PC and a reading of its hub, by the one ladder that every rule of the
    /// connection reads** (<see cref="KeyIsHeldBack"/>, <see cref="ReadCanCome"/>, <see cref="ReadsTheHub"/>,
    /// <see cref="KeyWords"/>, <see cref="UnavailableWords"/>, <see cref="OutageNeedsSettings"/>): the key first (only
    /// with a hub), then the hub's refusal of the key, then the hub's own refusal, then no answer. One value, so the line's
    /// words and its action can never come from two different causes.</summary>
    public ConnectionProblem Problem =>
        !HasNoHub && Key == KeyState.Locked ? ConnectionProblem.KeyLocked
        : !HasNoHub && Key == KeyState.Failed ? ConnectionProblem.KeyFailed
        : AuthProblem is not null ? ConnectionProblem.KeyRefused
        : ReadError is not null ? ReadWasRefused ? ConnectionProblem.HubRefused : ConnectionProblem.NoAnswer
        : ConnectionProblem.None;

    public bool KeyIsHeldBack => Problem is ConnectionProblem.KeyLocked or ConnectionProblem.KeyFailed;
    public bool ReadCanCome => Problem == ConnectionProblem.None;
    /// <summary>The PC waits for its first reading: the screens show their loading line.</summary>
    public bool ReadsTheHub => Fleet is null && ReadCanCome && !HasNoHub;

    /// <summary>**This PC has no key of its own at its hub yet** (the clean install of build 102, 3 December 2026): a
    /// device with no key and no reading of that hub, as a new install is after its search found the hub, or after an
    /// address typed in Settings. Add this PC gives it its first key, so the window opens there
    /// (<see cref="Screens.FirstPage"/>), and the hub's refusal of a PC that sent no key is that step, not a fault
    /// (<see cref="RefusedForNoKey"/>, the page's <c>Screens.Line</c>). A PC that had a key keeps the reading that its
    /// key read: a refusal and Forget the key keep snapshot.json, and only another hub drops it. So a PC that lost its
    /// key keeps the hub's words, "again" included.</summary>
    public bool WaitsForItsFirstKey => !HasNoHub && Role == HubRole.Device && Key == KeyState.None && Fleet is null;

    /// <summary>The hub refused this PC because it sent no key: its address is no device of the hub, or the hub wants the
    /// key of the device at that address.</summary>
    public bool RefusedForNoKey => AuthProblem is "device_not_enrolled" or "device_key_required";

    /// <summary>The hub's clock now: the last body's time and how long ago it came.</summary>
    public double HubNow(DateTimeOffset now)
    {
        if (Fleet is null) return now.ToUnixTimeMilliseconds() / 1000.0;
        if (SnapshotAt is not { } at) return Fleet.Time;
        return Fleet.Time + Math.Max(0, (Max(Clock, now) - at).TotalSeconds);
    }

    /// <summary>The key's words when it holds the reading back.</summary>
    public string? KeyWords => Problem switch
    {
        ConnectionProblem.KeyLocked => "This PC's key is locked. Unlock it in Settings to read the hub.",
        ConnectionProblem.KeyFailed => "This PC's key did not open. Unlock it in Settings to read the hub.",
        _ => null,
    };

    /// <summary>The connection line over every page, or null: the words of <see cref="Problem"/>. A read that runs now is
    /// no problem.</summary>
    public string? UnavailableWords(DateTimeOffset now)
    {
        if (HasNoHub || IsFresh(now) || FirstReadWaits) return null;
        return Problem switch
        {
            ConnectionProblem.KeyLocked or ConnectionProblem.KeyFailed => KeyWords,
            // A PC with no key of its own yet is not enrolled from its side, whatever the hub keeps for its address (an
            // older install on it, removed): the step is the same, and "again" would read as a fault of this install.
            ConnectionProblem.KeyRefused =>
                PcWords(HubException.AuthWords(WaitsForItsFirstKey && RefusedForNoKey ? "device_not_enrolled" : AuthProblem!)),
            ConnectionProblem.HubRefused => PcWords(ReadError!.Message),
            ConnectionProblem.NoAnswer => NoAnswer,
            _ => null,
        };
    }

    /// <summary>The connection line's one action takes the owner to Settings (the key, or the hub's refusal of it);
    /// otherwise it is "Try again".</summary>
    public bool OutageNeedsSettings => Problem is ConnectionProblem.KeyLocked or ConnectionProblem.KeyFailed or ConnectionProblem.KeyRefused;

    /// <summary>The roles of the agents of this reading.</summary>
    public AgentBook Names => Cached(ref names, fleet => AgentBook.Of(fleet));
    private Cache<AgentBook>? names;

    /// <summary>The marks of the agents of this reading, in the hub's order.</summary>
    public IReadOnlyDictionary<string, GlyphLook> Marks =>
        Cached(ref marks, fleet => GlyphLook.Team((fleet?.Agents ?? []).Select(a => a.Name)));
    private Cache<IReadOnlyDictionary<string, GlyphLook>>? marks;

    /// <summary>A value made from one reading, with the reading that it was made from. A record's `with` copies the
    /// private fields, so a state made with another <see cref="Fleet"/> holds a cache of the reading before: the cache
    /// counts only while its reading is this state's own, and is made again otherwise. One reference, so a read on
    /// another thread sees a whole cache or none.</summary>
    private sealed record Cache<T>(MobileSnapshot? Fleet, T Value);

    private T Cached<T>(ref Cache<T>? cache, Func<MobileSnapshot?, T> make)
    {
        var held = cache;
        if (held is null || !ReferenceEquals(held.Fleet, Fleet))
        {
            held = new Cache<T>(Fleet, make(Fleet));
            cache = held;
        }
        return held.Value;
    }

    /// <summary>The mark of one agent: its look in the team, or its own look when the reading does not hold it.</summary>
    public GlyphLook MarkOf(string agent) => Marks.TryGetValue(agent, out var look) ? look : new GlyphLook(agent);

    public MobileAgent? Agent(string name) => Fleet?.Agents.FirstOrDefault(a => a.Name == name);

    /// <summary>A chat's items as far as this device read them; empty before its first read.</summary>
    public IReadOnlyList<MobileChatItem> Items(string agent) =>
        Chats.TryGetValue(agent, out var chat) ? chat.Items : [];

    public bool HasRead(string agent) => Chats.ContainsKey(agent);

    /// <summary>A reply came in this agent's chat after the owner last had that chat open.</summary>
    public bool HasNewReply(string agent) =>
        Agent(agent)?.Last is { Side: "agent" } last && last.Ts > Seen.GetValueOrDefault(agent);

    /// <summary>The agent works on his newest chat message now (MobileStore.thinks).</summary>
    public bool Thinks(string agent, DateTimeOffset now) =>
        Fleet is not null && Agent(agent) is { } entry &&
        ChatWaiting.Thinks(entry, Items(agent), Fleet.Time, Offers("chat_waits"), ShowsCurrent(now),
                           ChatWaiting.WaitsOnAnswers(entry.Role, Offers(ChatWaiting.AnswersFeature)));

    /// <summary>The agent's state as its row, its pill and its panel show it.</summary>
    public AgentStatus StatusOf(string agent, DateTimeOffset now)
    {
        if (Fleet is not { } fleet || Agent(agent) is not { } entry) return new AgentStatus(AgentState.Unknown);
        var summary = ScreenDB?.SidebarAgent(this, agent);
        if (summary is not null) fleet = fleet with { Tasks = summary.StatusHeads };
        return AgentStatus.Of(entry, fleet, ShowsCurrent(now), Thinks(agent, now));
    }

    /// <summary>The ids of the files of a composer that the hub holds, in the order he picked them.</summary>
    public IReadOnlyList<long> ReadyFiles(string composer) =>
        Staged.TryGetValue(composer, out var files) ? files.Where(f => f.IsOnHub).Select(f => f.Id!.Value).ToList() : [];

    /// <summary>The most time, by the hub's clock (the reading's <c>time</c> less the file's <c>created</c>), that a
    /// staged file's number still names its file at a send (the Mac's uploadStaysFor, 45 minutes): the hub deletes an
    /// upload that no message carries after an hour (hub.py ATTACH_WAIT), and a later upload can get its number, so an
    /// older file goes up again before its message (OwnerStore's FreshFilesAsync).</summary>
    public const double UploadStaysFor = 45 * 60;

    /// <summary>The place of a staged file's number: the hub and the database that gave it (<see cref="StagedFile.Place"/>).</summary>
    public static string FilePlace(Uri hub, string database) => hub.ToString() + "\n" + database;

    /// <summary>The place of the reading of now (<see cref="FilePlace"/>), or null with no reading.</summary>
    public string? FilesPlace => Hub is { } hub && Fleet is { } fleet ? FilePlace(hub, fleet.Db) : null;

    /// <summary>A file of this composer is on its way up, or did not go: its message waits (filesAreWaiting).</summary>
    public bool FilesWait(string composer) => Staged.TryGetValue(composer, out var files) && files.Any(f => !f.IsOnHub);

    /// <summary>The words under a composer while a file of it waits: it goes up now, or it did not go.</summary>
    public (string Words, bool Warning)? FileWaitWords(string composer) =>
        !FilesWait(composer) ? null
        : Staged[composer].Any(f => !f.IsOnHub && Uploading.Contains(f.RequestId)) ? ("Sending a file…", false)
        : ("A file did not go up. Send it again, or take it out.", true);

    /// <summary>The words of the waiting write (pendingSummary).</summary>
    public string? PendingSummary => Pending switch
    {
        null => null,
        { NeedId: { } need } => $"Answer to item {need}",
        { ReplacesRequestId: not null } p => "Correction to " + Names.Label(p.Recipient ?? "manager"),
        // his message under a card goes to the agent that raised it, which only a reading of its own hub and generation
        // names: another one's item of that number is another card
        { TalkNeed: { } talk } p => "Message to " + Names.Label(
            (p.Hub == Hub && p.Database == Fleet?.Db ? Fleet?.Needs.FirstOrDefault(n => n.Id == talk)?.By : null) ?? "manager"),
        // a card set aside: the request line's name of it (NeedLater.RequestName)
        { LaterNeed: { } card } p => NeedLater.RequestName(CardTitle(p, card), p.Text),
        { Command: { } command } => command.Kind switch
        {
            "steer" => "Guidance to a task",
            _ => "A control of a task",
        },
        { } p => "Message to " + Names.Label(p.Recipient ?? "manager"),
    };

    /// <summary>The iPhone's words say "phone"; the PC's say "PC" (the owner's yes to the pictures, W5).</summary>
    internal static string PcWords(string words) =>
        words.Replace("This phone's", "This PC's").Replace("this phone's", "this PC's").Replace("This phone", "This PC")
             .Replace("this phone", "this PC").Replace("the phone sent", "the PC sent").Replace("The phone may", "The PC may")
             .Replace("the phone's routes", "the PC's routes").Replace("the phone's API", "the PC's API");

    private static DateTimeOffset Max(DateTimeOffset? a, DateTimeOffset b) => a is { } x && x > b ? x : b;
}

/// <summary>Why a write cannot go now: it waits, and goes when the store can write, or it does not go, with the owner's
/// words.</summary>
public readonly record struct WriteHold(bool Waits, string? Words);

/// <summary>What stands between this PC and a reading of its hub (<see cref="StoreState.Problem"/>), in the order in which
/// the connection line names them.</summary>
public enum ConnectionProblem
{
    /// <summary>Nothing: a read can come.</summary>
    None,
    /// <summary>This PC's key is locked (a PC with a hub).</summary>
    KeyLocked,
    /// <summary>This PC's key did not open (a PC with a hub).</summary>
    KeyFailed,
    /// <summary>The hub refused the key (its `auth`).</summary>
    KeyRefused,
    /// <summary>The hub refused the read, and said why.</summary>
    HubRefused,
    /// <summary>The hub did not answer.</summary>
    NoAnswer,
}

/// <summary>Where the search for a hub on this PC's Tailscale stands (the Mac's FleetOnTailscale.findHub).</summary>
public enum HubSearch
{
    /// <summary>No search: the PC has a hub address, or it has not looked yet.</summary>
    None,
    /// <summary>It asks the devices of the network now.</summary>
    Looking,
    /// <summary>This PC is on no network: no Tailscale, or Tailscale does not run.</summary>
    NoNetwork,
    /// <summary>No device of the network answered as a hub.</summary>
    NoHub,
    /// <summary>A device answered: its address is the hub's now.</summary>
    Found,
}

/// <summary>The parts of the screens, for <see cref="StoreChange.Parts"/>: each one is a model of <see cref="Screens"/>.</summary>
[Flags]
public enum StoreParts
{
    None = 0,
    /// <summary>The pane (<see cref="Screens.Pane"/>): Needs you and its count, the agents' rows.</summary>
    Pane = 1,
    /// <summary>The connection line over every page (<c>Screens.Line</c>).</summary>
    Line = 2,
    /// <summary>The open chat (<see cref="StoreState.OpenChat"/>, <see cref="Screens.Chat"/>): its rows, its waiting
    /// line, its composer and its panel.</summary>
    Chat = 4,
    /// <summary>Needs you (<see cref="Screens.Needs"/>): its cards, and the page of each open request.</summary>
    Needs = 8,
    /// <summary>Tasks (<see cref="Screens.Board"/>): the lanes and the cards of each period.</summary>
    Board = 16,
    /// <summary>The open task's page (<see cref="StoreState.OpenTask"/>, <see cref="Screens.Task"/>).</summary>
    Task = 32,
    /// <summary>Settings (<see cref="Screens.Settings"/>) and Add this PC: the hub, the key, this PC, the last reading,
    /// the waiting write, and the search for a hub.</summary>
    Settings = 64,
}

/// <summary>What changed from one state to the next, so that a screen changes only those rows. The store raises one
/// only when a model of a screen changed (<see cref="Parts"/>): a read that brought nothing new raises none. A screen that
/// builds its model again from <see cref="After"/> compares its rows with <see cref="RowDiff"/>.</summary>
public sealed record StoreChange
{
    public required StoreState Before { get; init; }
    public required StoreState After { get; init; }
    /// <summary>The parts of the screens whose models changed: never <see cref="StoreParts.None"/> in a change that the
    /// store raises. Ages that move with the clock alone are a screen's own timer, not a change.</summary>
    public StoreParts Parts { get; init; }
    /// <summary>The reading of the fleet changed (any part of GET /ui/mobile).</summary>
    public bool Fleet { get; init; }
    /// <summary>The agents whose row in the pane came, went or looks different.</summary>
    public IReadOnlySet<string> Agents { get; init; } = ImmutableHashSet<string>.Empty;
    /// <summary>The chats whose items, requests, waiting line or composer may look different.</summary>
    public IReadOnlySet<string> Chats { get; init; } = ImmutableHashSet<string>.Empty;
    /// <summary>The requests that came, went or changed, or whose answer moved.</summary>
    public IReadOnlySet<long> Needs { get; init; } = ImmutableHashSet<long>.Empty;
    /// <summary>The task heads that came, went or changed (the board).</summary>
    public IReadOnlySet<long> Tasks { get; init; } = ImmutableHashSet<long>.Empty;
    /// <summary>The task pages that changed.</summary>
    public IReadOnlySet<long> TaskPages { get; init; } = ImmutableHashSet<long>.Empty;
    /// <summary>The hub, the key, the device, the reading's freshness or its problem changed (Settings, the line).</summary>
    public bool Connection { get; init; }
    /// <summary>The waiting write, its words or the sending changed.</summary>
    public bool Pending { get; init; }

    /// <summary>The change from <paramref name="before"/> to <paramref name="after"/>, with the models of both built at
    /// the same moment, in this PC's zone and culture.</summary>
    public static StoreChange Between(StoreState before, StoreState after) =>
        Between(before, after, after.Clock ?? DateTimeOffset.UtcNow, ScreenContext.Local);

    /// <summary>The change from <paramref name="before"/> to <paramref name="after"/>, with the models of both built at
    /// <paramref name="now"/> in <paramref name="context"/>.</summary>
    public static StoreChange Between(StoreState before, StoreState after, DateTimeOffset now, ScreenContext context) =>
        Between(before, after, StoreView.Of(before, now, context), StoreView.Of(after, now, context));

    /// <summary>The change between two states whose models are built: the store keeps the models of the last state that
    /// it raised.</summary>
    internal static StoreChange Between(StoreState before, StoreState after, StoreView was, StoreView now)
    {
        var rows = Rows(before, after);
        var (parts, agents) = now.Changes(was);
        return rows with { Parts = parts, Agents = agents };
    }

    /// <summary>The rows whose data changed between two states.</summary>
    private static StoreChange Rows(StoreState before, StoreState after)
    {
        var fleet = !ReferenceEquals(before.Fleet, after.Fleet) || !ReferenceEquals(before.Ended, after.Ended);
        var agents = new HashSet<string>();
        var chats = new HashSet<string>();
        var needs = new HashSet<long>();
        var tasks = new HashSet<long>();
        if (fleet)
        {
            Differ(before.Fleet?.Agents ?? [], after.Fleet?.Agents ?? [], a => a.Name, agents);
            Differ((before.Fleet?.Needs ?? []).Concat(before.Fleet?.AnsweredNeeds ?? []).ToList(),
                   (after.Fleet?.Needs ?? []).Concat(after.Fleet?.AnsweredNeeds ?? []).ToList(), n => n.Id, needs);
            IReadOnlyList<MobileTaskHead> oldTasks = [], newTasks = [];
            bool exactPacket = after.Fleet?.TaskChanges is { } packet && packet.Previous.TryGetTarget(out var basis)
                && ReferenceEquals(basis, before.Fleet) && ReferenceEquals(before.Ended, after.Ended);
            if (exactPacket) tasks.UnionWith(after.Fleet!.TaskChanges!.Value.Tasks);
            else
            {
                oldTasks = before.AllTasks();
                newTasks = after.AllTasks();
                Differ(oldTasks, newTasks, t => t.Id, tasks);
            }
            if (!(before.Fleet?.Holds ?? []).SequenceEqual(after.Fleet?.Holds ?? []) ||
                !(before.Fleet?.Outcomes ?? []).SequenceEqual(after.Fleet?.Outcomes ?? []))
                foreach (var t in (before.Fleet?.Holds ?? []).Concat(after.Fleet?.Holds ?? []).Select(h => h.Task)
                             .Concat((before.Fleet?.Outcomes ?? []).Concat(after.Fleet?.Outcomes ?? []).Select(o => o.Task)))
                    tasks.Add(t);
            foreach (var id in tasks)
            {
                var head = exactPacket ? (after.Fleet?.Tasks.FirstOrDefault(t => t.Id == id) ??
                    after.Fleet?.Recent.FirstOrDefault(t => t.Id == id) ?? before.Fleet?.Tasks.FirstOrDefault(t => t.Id == id))
                    : newTasks.Concat(oldTasks).FirstOrDefault(t => t.Id == id);
                if (head is not null) agents.Add(head.Owner);
            }
            foreach (var need in needs)
            {
                var by = (after.Fleet?.Needs ?? []).Concat(after.Fleet?.AnsweredNeeds ?? [])
                    .Concat(before.Fleet?.Needs ?? []).Concat(before.Fleet?.AnsweredNeeds ?? [])
                    .FirstOrDefault(n => n.Id == need)?.By;
                if (by is not null) chats.Add(by);
            }
            foreach (var name in agents) chats.Add(name);
            if (before.Fleet?.Time != after.Fleet?.Time || before.Fleet?.Db != after.Fleet?.Db)
                foreach (var a in after.Fleet?.Agents ?? []) agents.Add(a.Name);     // ages and helpers move
        }
        foreach (var (agent, page) in after.Chats)
            if (!before.Chats.TryGetValue(agent, out var old) || !old.Equals(page)) { chats.Add(agent); agents.Add(agent); }
        foreach (var agent in before.Chats.Keys) if (!after.Chats.ContainsKey(agent)) chats.Add(agent);
        foreach (var agent in after.Seen.Keys.Concat(before.Seen.Keys))
            if (after.Seen.GetValueOrDefault(agent) != before.Seen.GetValueOrDefault(agent)) agents.Add(agent);
        foreach (var (agent, draft) in after.Drafts.Concat(before.Drafts))
            if (after.Drafts.GetValueOrDefault(agent) != before.Drafts.GetValueOrDefault(agent)) chats.Add(agent);
        // the hold over a box comes or goes with "Keep it"
        foreach (var box in after.KeysKept.SymmetricExcept(before.KeysKept))
        {
            if (box.StartsWith("agent:", StringComparison.Ordinal)) chats.Add(box[6..]);
            else if (long.TryParse(box.AsSpan(5), out var card)) needs.Add(card);
        }
        foreach (var key in after.Staged.Keys.Concat(before.Staged.Keys))
        {
            if (Equals(after.Staged.GetValueOrDefault(key), before.Staged.GetValueOrDefault(key))) continue;
            if (key.StartsWith("agent:", StringComparison.Ordinal)) chats.Add(key[6..]);
            else if (long.TryParse(key.AsSpan(5), out var need)) needs.Add(need);
        }
        foreach (var id in after.AnswerDrafts.Keys.Concat(before.AnswerDrafts.Keys)
                     .Concat(after.AnswersTaken.Keys).Concat(before.AnswersTaken.Keys)
                     .Concat(after.WaitingPresses.Keys).Concat(before.WaitingPresses.Keys)
                     .Concat(after.ClarifyDrafts.Keys).Concat(before.ClarifyDrafts.Keys)
                     .Concat(after.TalkTaken.Keys).Concat(before.TalkTaken.Keys)
                     .Concat(after.LaterTaken.Keys).Concat(before.LaterTaken.Keys)
                     .Concat(after.HeldAnswers.Keys).Concat(before.HeldAnswers.Keys)
                     .Concat(after.Undone.Keys).Concat(before.Undone.Keys)
                     .Concat(after.Presses.Keys).Concat(before.Presses.Keys))
            if (after.AnswerDrafts.GetValueOrDefault(id) != before.AnswerDrafts.GetValueOrDefault(id) ||
                !Equals(after.Presses.GetValueOrDefault(id), before.Presses.GetValueOrDefault(id)) ||
                !Equals(after.HeldAnswers.GetValueOrDefault(id), before.HeldAnswers.GetValueOrDefault(id)) ||
                !Equals(after.Undone.GetValueOrDefault(id), before.Undone.GetValueOrDefault(id)) ||
                !Equals(after.AnswersTaken.GetValueOrDefault(id), before.AnswersTaken.GetValueOrDefault(id)) ||
                after.WaitingPresses.GetValueOrDefault(id, -1) != before.WaitingPresses.GetValueOrDefault(id, -1) ||
                after.ClarifyDrafts.GetValueOrDefault(id) != before.ClarifyDrafts.GetValueOrDefault(id) ||
                after.ClarifyDrafts.ContainsKey(id) != before.ClarifyDrafts.ContainsKey(id) ||
                !Equals(after.TalkTaken.GetValueOrDefault(id), before.TalkTaken.GetValueOrDefault(id)) ||
                after.LaterTaken.GetValueOrDefault(id) != before.LaterTaken.GetValueOrDefault(id) ||
                after.LaterTaken.ContainsKey(id) != before.LaterTaken.ContainsKey(id))
                needs.Add(id);
        var pages = new HashSet<long>();
        foreach (var (id, page) in after.TaskPages)
            if (!before.TaskPages.TryGetValue(id, out var old) || !old.Equals(page)) pages.Add(id);
        var pending = !Equals(before.Pending, after.Pending) || !Equals(before.Delivered, after.Delivered) ||
                      before.Sending != after.Sending || before.SendError != after.SendError ||
                      before.StorageError != after.StorageError;
        if (pending)
        {
            foreach (var request in new[] { before.Pending, after.Pending, before.Delivered, after.Delivered })
            {
                if (request is null) continue;
                if (request.NeedId is { } need) needs.Add(need);
                else if ((request.TalkNeed ?? request.LaterNeed) is { } card) needs.Add(card);
                else if (request.Command is { } command) pages.Add(command.Target);
                else chats.Add(request.Recipient ?? "manager");
            }
            foreach (var agent in after.Fleet?.Agents ?? []) chats.Add(agent.Name);    // every composer's Send
        }
        var connection = before.Hub != after.Hub || before.Key != after.Key || !Equals(before.Device, after.Device) ||
                         before.LastRead != after.LastRead || before.ReadHeld != after.ReadHeld ||
                         before.FirstReadWaits != after.FirstReadWaits || before.AuthProblem != after.AuthProblem ||
                         !ReferenceEquals(before.ReadError, after.ReadError) || before.AddressError != after.AddressError ||
                         before.Refreshing != after.Refreshing;
        return new StoreChange
        {
            Before = before,
            After = after,
            Fleet = fleet,
            Agents = agents,
            Chats = chats,
            Needs = needs,
            Tasks = tasks,
            TaskPages = pages,
            Connection = connection,
            Pending = pending,
        };
    }

    internal static void Differ<T, TKey>(IReadOnlyList<T> before, IReadOnlyList<T> after, Func<T, TKey> key,
                                        HashSet<TKey> changed) where TKey : notnull where T : class
    {
        var old = new Dictionary<TKey, T>();
        foreach (var item in before) old.TryAdd(key(item), item);
        var seen = new HashSet<TKey>();
        foreach (var item in after)
        {
            var k = key(item);
            seen.Add(k);
            if (!old.TryGetValue(k, out var was) || !(was.Equals(item) || RecordValues.Equal(was, item))) changed.Add(k);
        }
        foreach (var k in old.Keys) if (!seen.Contains(k)) changed.Add(k);
    }
}

/// <summary>The models of the screens of one state at one moment, which a change compares: the pane, the line, the open
/// chat, Needs you with the page of each open request, the board of each period, the open task, and Settings.</summary>
internal sealed class StoreView
{
    public required PaneModel Pane { get; init; }
    public required ConnectionLine? Line { get; init; }
    public required string? ChatAgent { get; init; }
    public required ChatModel? Chat { get; init; }
    public required NeedsModel? Needs { get; init; }
    public required IReadOnlyDictionary<long, RequestStep?> Steps { get; init; }
    public required IReadOnlyList<TaskBoardModel> Boards { get; init; }
    public required long? TaskId { get; init; }
    public required TaskPageModel? Task { get; init; }
    public required SettingsModel Settings { get; init; }
    public required HubSearch Search { get; init; }

    public static StoreView Of(StoreState s, DateTimeOffset now, ScreenContext context)
    {
        var steps = new Dictionary<long, RequestStep?>();
        bool focused = s.ScreenDB is not null;
        var screen = s.Screen ?? Screens.FirstPage(s).Kind;
        if (!focused)
            foreach (var need in s.Fleet?.Needs ?? []) steps[need.Id] = Screens.Needs(s, need.Id, null, now, context).AtHand;
        return new StoreView
        {
            Pane = Screens.Pane(s, Page.Tasks, now, context),
            Line = Screens.Line(s, now),
            ChatAgent = s.OpenChat,
            Chat = s.OpenChat is { } agent ? Screens.Chat(s, agent, now, context) : null,
            Needs = !focused || screen == PageKind.Needs
                ? Screens.Needs(s, s.SelectedNeed, null, now, context, focused ? s.LaneLimit : int.MaxValue) : null,
            Steps = steps,
            Boards = !focused ? Enum.GetValues<ActivityPeriod>().Select(p => Screens.Board(s, p, null, now, context)).ToList()
                : screen == PageKind.Tasks ? [Screens.Board(s, s.BoardPeriod, s.BoardAgent, now, context, s.LaneLimit, s.EndedOpen)] : [],
            TaskId = s.OpenTask,
            Task = s.OpenTask is { } task ? Screens.Task(s, task, now, context) : null,
            Settings = Screens.Settings(s, "", now, context),
            Search = s.Search,
        };
    }

    /// <summary>The parts whose models differ from <paramref name="was"/>, and the agents whose pane rows did.</summary>
    public (StoreParts Parts, IReadOnlySet<string> Agents) Changes(StoreView was)
    {
        var parts = StoreParts.None;
        var rows = RowDiff.Of(was.Pane.Agents, Pane.Agents, r => r.Key);
        var agents = rows.Added.Concat(rows.Removed).Concat(rows.Changed).ToImmutableHashSet();
        if (!Equals(was.Pane, Pane)) parts |= StoreParts.Pane;
        if (!Equals(was.Line, Line)) parts |= StoreParts.Line;
        if (was.ChatAgent != ChatAgent || !Equals(was.Chat, Chat)) parts |= StoreParts.Chat;
        if (!Equals(was.Needs, Needs) || was.Steps.Count != Steps.Count ||
            Steps.Any(p => !was.Steps.TryGetValue(p.Key, out var step) || !Equals(step, p.Value)))
            parts |= StoreParts.Needs;
        if (!was.Boards.SequenceEqual(Boards)) parts |= StoreParts.Board;
        if (was.TaskId != TaskId || !Equals(was.Task, Task)) parts |= StoreParts.Task;
        if (!Equals(was.Settings, Settings) || was.Search != Search) parts |= StoreParts.Settings;
        return (parts, agents);
    }
}

/// <summary>The rows of a screen model that came, went, changed or moved between two builds.</summary>
public sealed record RowChanges<TKey>(IReadOnlyList<TKey> Added, IReadOnlyList<TKey> Removed, IReadOnlyList<TKey> Changed,
                                      bool Moved) where TKey : notnull
{
    public bool None => Added.Count == 0 && Removed.Count == 0 && Changed.Count == 0 && !Moved;
}

/// <summary>Compares two builds of a screen's rows by their key and their values.</summary>
public static class RowDiff
{
    public static RowChanges<TKey> Of<TRow, TKey>(IReadOnlyList<TRow> before, IReadOnlyList<TRow> after, Func<TRow, TKey> key)
        where TKey : notnull where TRow : class
    {
        var old = new Dictionary<TKey, TRow>();
        foreach (var row in before) old.TryAdd(key(row), row);
        var added = new List<TKey>();
        var changed = new List<TKey>();
        var keys = new HashSet<TKey>();
        foreach (var row in after)
        {
            var k = key(row);
            keys.Add(k);
            if (!old.TryGetValue(k, out var was)) added.Add(k);
            else if (!was.Equals(row) && !RecordValues.Equal(was, row)) changed.Add(k);
        }
        var removed = old.Keys.Where(k => !keys.Contains(k)).ToList();
        var oldOrder = before.Select(key).Where(keys.Contains).ToList();
        var newOrder = after.Select(key).Where(old.ContainsKey).ToList();
        return new RowChanges<TKey>(added, removed, changed, !oldOrder.SequenceEqual(newOrder));
    }
}
