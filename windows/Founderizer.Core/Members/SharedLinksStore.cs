using System;
using System.Buffers;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace Founderizer.Core.Members;

/// <summary>A link as the screens draw it: a copy of its record, and what the engine knows beside it.</summary>
/// <param name="Link">A copy of the link's record.</param>
/// <param name="Silent">The company does not answer (D7), or its secret cannot be read now.</param>
/// <param name="Number">The number of the ask once the hub answered <c>accept</c>; never beside a text of the other end.</param>
/// <param name="ChecksLeft">Values of the check that can still be typed, in the phase checking.</param>
/// <param name="Devices">What the link's answers and events said of the person's devices (Add device).</param>
/// <param name="Connect">The last Connect of a chat app on this link, or null.</param>
/// <param name="HasLogo">The store keeps the company's 64-pixel logo.</param>
/// <param name="HasLogo128">The store keeps the company's 128-pixel logo.</param>
public sealed record MemberLinkView(SharedLink Link, bool Silent, string? Number, int ChecksLeft, SharedLinkDevices Devices,
                                   SharedLinkConnect? Connect, bool HasLogo, bool HasLogo128)
{
    public Guid Id => Link.Id;

    /// <summary>The agents' messages that the chats did not draw, of all conversations of the link.</summary>
    public int Unread => Link.Conversations.Values.Sum(conversation => conversation.Unread);

    /// <summary>A row of Chats, or a page of the join that the person is in: a company that is active or checking, or
    /// whose Join was pressed. Not the join page before the press, which the code page leads to.</summary>
    public bool Member => Link.Phase is SharedLinkPhase.Active or SharedLinkPhase.Checking ||
                          Link.Phase == SharedLinkPhase.Waiting && Link.Step == SharedLinkStep.Accepted;

    /// <summary>A text that names neither the number nor the devices' letters and digits: a log line can hold it.</summary>
    public override string ToString() =>
        $"MemberLinkView({Id:D}, {Link.Phase}, silent: {Silent}, number: {(Number is null ? "none" : "kept")}, checksLeft: {ChecksLeft}, {Devices})";
}

/// <summary>A Connect of a chat app (B9 10.21): the app, the request that started it, and its answer once it came.</summary>
public sealed record SharedLinkConnect(string App, string Request, SharedLinkMessage? Answer);

/// <summary>**A Leave of the company that became this PC's own <c>leave</c>** (no answer within 120 seconds, or a
/// refusal): the page says so with <see cref="SharedLinkWords.LeftAlone"/>, also after the link has no row and after it
/// went, through a start of the app, until the screen took it (<see cref="SharedLinksStore.TakeLeftAlone"/>).</summary>
/// <param name="Link">The link's id.</param>
/// <param name="Company">The company's name, or null for a company with none.</param>
/// <param name="From">The owner's name of the offer, or null.</param>
public sealed record SharedLinkLeftAlone(Guid Link, string? Company, string? From);

/// <summary>What the store holds now, for the screens: each link with a row, the oldest first, and each Leave of a company
/// that became this PC's own and that the screen has not taken yet.</summary>
public sealed record SharedLinksSnapshot(IReadOnlyList<MemberLinkView> Links, IReadOnlyList<SharedLinkLeftAlone> LeftAlone)
{
    /// <summary>True when the app opens in Member mode: a company that is active, checking, or whose Join was pressed.</summary>
    public bool HasMemberLinks => Links.Any(link => link.Member);
}

/// <summary>**The member's companies: the store and its client** (Founderizer for Teams, design 4; agent-sharing-spec.md
/// 6.2; the Mac's <c>SharedLinks</c>). A person joins a company with the code that its owner gave (<see cref="Joins"/>),
/// and then talks to the agents of their list. It holds several companies at once, and joins that wait or check beside
/// them, with one client of the mailbox for all.
///
/// **Dormant alone**: with no code typed and no link adopted it holds no link, makes no call, and draws nothing.
///
/// **What the other fleet can make this app do: draw text in one chat, and nothing else** (spec 6.2). Each sentence in
/// the app's own voice is <see cref="SharedLinkWords"/>'; no file path, key of a store, notification or draft is made from
/// a text of the other side: each link and each conversation has an id of the app's own.
///
/// **Where things are kept**: each link's record (<c>link.json</c>), each conversation (<c>c-&lt;id&gt;.json</c>) and the
/// company's logos (<c>logo.png</c>, <c>logo128.png</c>) in the link's own folder under <c>folder</c>, each file written
/// whole (a new file, then moved over the old one); each link's keys and <c>r_d</c> only in the secret box
/// (<c>member-links/&lt;id&gt;</c>), and the join half's states only there too (<c>member-join/…</c>). A link whose record
/// this build cannot read (a later build's phase) is neither run nor shown, and nothing writes or deletes its folder or
/// its secret.
///
/// Thread-safe: every call takes the store's lock; the join half and the screens hear of a change after it. Its end
/// (<see cref="Dispose"/>) stops the client and its calls; what they would have done goes at the next start.</summary>
public sealed class SharedLinksStore : ISharedLinkJoinHost, IDisposable
{
    /// <summary>Bytes of one kept file at most: a conversation of 2,000 messages of up to 4,000 characters.</summary>
    internal const int FileMost = 64 * 1024 * 1024;
    /// <summary>Wait calls of the links in flight at most: one for all boxes, and one beside it for boxes that a held call
    /// does not name (a new ask), never two on one box (D73 c). The codes' waits have the same count of their own.</summary>
    internal const int CallsMost = 2;
    /// <summary>A wait that ends sooner than this with no message holds the next one <see cref="FastPause"/>.</summary>
    internal static readonly TimeSpan FastEnd = TimeSpan.FromSeconds(1), FastPause = TimeSpan.FromSeconds(5);
    /// <summary>A good wait this long after the last one is a wait that connects again (the PC slept): <c>list</c> again.</summary>
    internal static readonly TimeSpan ConnectedGap = TimeSpan.FromSeconds(60);
    /// <summary>Between two reads of a secret that the box could not give.</summary>
    internal static readonly TimeSpan UnreadRetry = TimeSpan.FromSeconds(60);
    /// <summary>The file of the Leave notices (<see cref="SharedLinkLeftAlone"/>) in the store's folder: no secret.</summary>
    internal const string NoticesFile = "left-alone.json";

    private sealed record Call(IReadOnlySet<string> Boxes, DateTimeOffset At, bool Codes);

    private readonly string folder;
    private readonly ISecretBox box;
    private readonly SharedLinksMailboxClient mailbox;
    private readonly Func<DateTimeOffset> clock;
    private readonly Func<string>? newId;
    private readonly object gate = new();
    private readonly Dictionary<Guid, SharedLinkEngine> engines = [];
    /// <summary>Links whose secret the box could not give: kept, shown as not answering, and not run until a read works.</summary>
    private readonly Dictionary<Guid, SharedLink> unread = [];
    private DateTimeOffset? unreadTried;
    private readonly SharedLinkBoxes boxes = new();
    private DateTimeOffset? hold, waitHold, codeHold, lastGoodWait;
    private bool failedSinceGood, loaded;
    private int failures, codeFailures;
    private readonly Dictionary<Guid, Call> calls = [];
    private readonly Dictionary<Guid, byte[]> writtenLinks = [];
    private readonly Dictionary<Guid, Dictionary<Guid, ConversationMark>> writtenConversations = [];
    private readonly Dictionary<Guid, SharedLinkSecrets> writtenSecrets = [];
    /// <summary>What the screens were last told of each link beside its files: whether it answers, its devices, the
    /// count of answers of its requests and of those given up, and its Connect.</summary>
    private readonly Dictionary<Guid, (bool Silent, SharedLinkDevices Devices, int Answers, int GivenUp, (string, string)? Connect)> shown = [];
    private readonly Dictionary<Guid, (string App, string Request)> connects = [];
    /// <summary>Links whose cause the join half heard in this run, and whose cause it kept.</summary>
    private readonly HashSet<Guid> told = [], causeKept = [];
    /// <summary>The Leave notices, in their order; one that the screen took stays (taken) while its link is kept, so its
    /// record's mark makes no second one.</summary>
    private readonly List<Notice> notices = [];
    private byte[]? writtenNotices;
    private readonly List<Task> inFlight = [];
    private readonly SemaphoreSlim wake = new(0);
    private readonly object wakeGate = new();
    private readonly CancellationTokenSource stopping = new();
    private bool disposed;

    private sealed class Notice(SharedLinkLeftAlone left)
    {
        public SharedLinkLeftAlone Left { get; } = left;
        public bool Taken { get; set; }
    }

    /// <param name="folder">The app's own folder of the member's links, or a test's.</param>
    /// <param name="box">The secret box of each link's keys and of the join half's states.</param>
    /// <param name="mailbox">The one client of the platform's mailbox.</param>
    /// <param name="clock">The time (a test's own).</param>
    /// <param name="newKey">32 random bytes for <c>d</c> and <c>r_d</c> (a test's own).</param>
    /// <param name="newId">The id of each request (a test's own).</param>
    public SharedLinksStore(string folder, ISecretBox box, SharedLinksMailboxClient mailbox, Func<DateTimeOffset>? clock = null,
                            Func<byte[]>? newKey = null, Func<string>? newId = null)
    {
        this.folder = Path.GetFullPath(folder);
        this.box = box;
        this.mailbox = mailbox;
        this.clock = clock ?? (() => DateTimeOffset.UtcNow);
        this.newId = newId;
        Joins = new SharedLinkJoins(box, this, "pc", newKey);
        Joins.Changed += () => Changed?.Invoke(Snapshot());
    }

    /// <summary>The join half: the codes that the person types, their pages, Join, Back and the check.</summary>
    public SharedLinkJoins Joins { get; }

    /// <summary>After each change that a screen shows: the store's state now.</summary>
    public event Action<SharedLinksSnapshot>? Changed;

    // ---------------------------------------------------------------- what the screens read

    /// <summary>Each link with a row, the oldest first: not one that leaves or left (also one whose secret cannot be read
    /// now), and not one of a later build's phase; and the Leave notices that the screen has not taken.</summary>
    public SharedLinksSnapshot Snapshot()
    {
        lock (gate)
        {
            Load();
            var views = engines.Values.Where(engine => engine.Shown).Select(View)
                .Concat(unread.Values.Where(link => link.Phase is not (SharedLinkPhase.Leaving or SharedLinkPhase.Left))
                                     .Select(link => new MemberLinkView(link.Clone(), true, null, 0, new SharedLinkDevices(), null, false, false)))
                .OrderBy(view => view.Link.Made).ToList();
            return new SharedLinksSnapshot(views, [.. notices.Where(notice => !notice.Taken).Select(notice => notice.Left)]);
        }
    }

    /// <summary>True when the app opens in Member mode (<see cref="SharedLinksSnapshot.HasMemberLinks"/>).</summary>
    public bool HasMemberLinks => Snapshot().HasMemberLinks;

    /// <summary>**The start's check, before the store is made**: whether the folder holds a company that is active,
    /// checking, or whose Join was pressed, by the records alone (no secret is read), and by the links that the store reads
    /// (<see cref="IsLinkFolder"/>).</summary>
    public static bool HasMemberLinksIn(string folder)
    {
        if (!Directory.Exists(folder)) return false;
        foreach (var path in Directory.EnumerateDirectories(folder))
        {
            if (!IsLinkFolder(path, out var id) || ReadFile(Path.Combine(path, "link.json")) is not { } bytes) continue;
            try
            {
                var link = SharedLinkFiles.DecodeLink(bytes);
                if (link.Id == id && (link.Phase is SharedLinkPhase.Active or SharedLinkPhase.Checking ||
                                      link.Phase == SharedLinkPhase.Waiting && link.Step == SharedLinkStep.Accepted))
                    return true;
            }
            catch (Exception e) when (e is SharedLinkPhaseUnknownException or JsonException or FormatException)
            {
                // a later build's record, or one that does not read: not this build's link
            }
        }
        return false;
    }

    /// <summary>A folder of a link that the store reads: named by its id in the one form that the store writes, and no
    /// link to another place (a folder that a program linked elsewhere is no folder of this store's, and no removal goes
    /// through it).</summary>
    private static bool IsLinkFolder(string path, out Guid id)
    {
        var name = Path.GetFileName(path);
        try
        {
            return Guid.TryParse(name, out id) && name == id.ToString("D") && new DirectoryInfo(path).LinkTarget is null;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            id = Guid.Empty;
            return false;
        }
    }

    /// <summary>The PNG of the company's logo as the store keeps it, or null (D87 d): the screen decodes it.</summary>
    public byte[]? Logo(Guid id, bool large = false)
    {
        lock (gate)
        {
            Load();
            if (!engines.TryGetValue(id, out var engine) || (large ? engine.Link.Logo128 : engine.Link.Logo) is null) return null;
        }
        var bytes = ReadFile(Path.Combine(LinkFolder(id), large ? "logo128.png" : "logo.png"), large ? SharedLinkEngine.Logo128Bytes : SharedLinkEngine.LogoBytes);
        return bytes is not null && SharedLinkEngine.LogoPng(Convert.ToBase64String(bytes), large ? SharedLinkEngine.Logo128Bytes : SharedLinkEngine.LogoBytes) is not null ? bytes : null;
    }

    /// <summary>The answer of a request that went (<c>accept</c>, an op of section 9, Connect), once it came.</summary>
    public SharedLinkMessage? Answer(Guid id, string request)
    {
        lock (gate)
        {
            Load();
            return engines.TryGetValue(id, out var engine) && engine.Answers.TryGetValue(request, out var answer) ? answer : null;
        }
    }

    /// <summary>True when a request of an op got no answer within its time and goes no more: its page stops waiting.</summary>
    public bool GaveUp(Guid id, string request)
    {
        lock (gate)
        {
            Load();
            return engines.TryGetValue(id, out var engine) && engine.GivenUp.Contains(request);
        }
    }

    // ---------------------------------------------------------------- what the member does

    /// <summary>**The seam of the join**: the join half hands the ask that it took, and the store keeps it and asks
    /// <c>list</c> until the owner lets the device in. Null for keys or texts that are not of the contract, and when the
    /// box does not keep the secret (a link whose key is only in memory would end at the next start while the hub holds
    /// it). The same keys again give the same link.</summary>
    public Guid? Adopt(SharedLinkJoin join, DateTimeOffset now, Guid id)
    {
        Guid? taken = null;
        var adopted = Change(() =>
        {
            if (SharedLinkEngine.Adopt(join, now, id, newId) is not { } engine) return false;
            var down = engine.Secrets.Keys.BoxDown;
            if (engines.FirstOrDefault(pair => !pair.Value.Over && pair.Value.Secrets.Keys.BoxDown == down) is { Value: not null } same)
            {
                taken = same.Key; // a second adopt of the same keys: the first one stands
                return false;
            }
            if (!WriteSecrets(id, engine.Secrets)) return false;
            writtenSecrets[id] = engine.Secrets.Clone();
            engine.Start(now);
            engines[id] = engine;
            return true;
        });
        WakeUp();
        return adopted ? id : taken;
    }

    /// <summary>A member's message: it waits in the app until its answer.</summary>
    public SharedSendStart Send(Guid id, string agent, string text) =>
        Change(() => engines.TryGetValue(id, out var engine) ? engine.Send(agent, text, clock()) : new SharedSendStart(null, "unknown"), wakes: true);

    /// <summary>The chat drew the conversation up to its newest message: no unread, and the next send's <c>seen</c>.</summary>
    public void Drew(Guid id, string agent) => Change(() => Engine(id)?.Drew(agent));

    /// <summary>A message that did not go leaves the chat.</summary>
    public void Drop(Guid id, string agent, string message) => Change(() => Engine(id)?.Drop(agent, message));

    /// <summary>The bin on "This PC": the link shows no row, and its <c>leave</c> goes until the hub answers it.</summary>
    public void Leave(Guid id) => Leave(id, clock());

    /// <summary>Leave of the whole company; with no answer within 120 seconds, this PC's own <c>leave</c>, and the link
    /// says so (<see cref="SharedLink.LeftAlone"/>).</summary>
    public string? LeaveCompany(Guid id) => Change(() => Engine(id)?.LeaveCompany(clock()), wakes: true);

    /// <summary>**Remove**, on the row of a company that is over: the link, its copies and its secret go from this PC. The
    /// join half hears the link's last record, so its end counts also when no pass read it yet (D183).</summary>
    public void Remove(Guid id)
    {
        SharedLink link;
        lock (gate)
        {
            Load();
            if (engines.Remove(id, out var engine)) link = engine.Link.Clone();
            else if (unread.Remove(id, out var kept)) link = kept.Clone();
            else return;
            Forget(id);
        }
        Joins.Gone(link, clock());
        Changed?.Invoke(Snapshot());
    }

    /// <summary>The screen showed the line of a Leave of the company that became this PC's own
    /// (<see cref="SharedLinksSnapshot.LeftAlone"/>): it shows no more, also after a start of the app.</summary>
    public void TakeLeftAlone(Guid id) =>
        Change(() =>
        {
            if (notices.Find(notice => notice.Left.Link == id) is not { Taken: false } notice) return;
            if (engines.ContainsKey(id) || unread.ContainsKey(id)) notice.Taken = true; // its link's mark makes no second one
            else notices.Remove(notice);
        });

    /// <summary>A request of an op of an active link that the engine does not run itself (<see cref="SharedLinkEngine.Ask"/>).</summary>
    public string? Ask(Guid id, string op, IReadOnlyList<(string Key, SharedLinkJson Value)> fields) =>
        Change(() => Engine(id)?.Ask(op, fields, clock()), wakes: true);

    /// <summary>**Connect of a chat app**: WhatsApp or Telegram, for an agent, in the language of the app's screens
    /// (<see cref="SharedLinkWords.Language"/>). The link's Connect shows its answer once it comes.</summary>
    public string? Connect(Guid id, string app, string agent, string language) =>
        Change(() =>
        {
            if (Engine(id)?.Connect(app, agent, language, clock()) is not { } request) return null;
            connects[id] = (app, request);
            return request;
        }, wakes: true);

    /// <summary>The person's own handles of each chat app in this company.</summary>
    public string? Handles(Guid id) => Change(() => Engine(id)?.Handles(clock()), wakes: true);

    /// <summary>Removes the person's own handle of one chat app in this company.</summary>
    public string? RemoveHandle(Guid id, string app) => Change(() => Engine(id)?.RemoveHandle(app, clock()), wakes: true);

    /// <summary>The person's devices.</summary>
    public string? ListDevices(Guid id) => Change(() => Engine(id)?.ListDevices(clock()), wakes: true);

    /// <summary>Add device: a new device code.</summary>
    public string? DeviceCode(Guid id) => Change(() => Engine(id)?.DeviceCode(clock()), wakes: true);

    /// <summary>Add device: the code's state, at the page's open.</summary>
    public string? DeviceState(Guid id) => Change(() => Engine(id)?.DeviceState(clock()), wakes: true);

    /// <summary>Add device: the number that the new device shows, typed here; a right one gives the 4 digits.</summary>
    public string? DeviceJoin(Guid id, string ask, string typed) => Change(() => Engine(id)?.DeviceJoin(ask, typed, clock()), wakes: true);

    /// <summary>Add device: Back, which ends the code.</summary>
    public string? DeviceCodeEnd(Guid id) => Change(() => Engine(id)?.DeviceCodeEnd(clock()), wakes: true);

    /// <summary>Ends another device of the person.</summary>
    public string? DeviceRemove(Guid id, string reference) => Change(() => Engine(id)?.DeviceRemove(reference, clock()), wakes: true);

    // ---------------------------------------------------------------- the join half's calls (ISharedLinkJoinHost)

    SharedLinkHeld ISharedLinkJoinHost.Held(Guid id)
    {
        lock (gate)
        {
            Load();
            if (engines.TryGetValue(id, out var engine)) return new SharedLinkHeld(SharedLinkHeldKind.Link, engine.Link.Clone());
            return new SharedLinkHeld(unread.ContainsKey(id) ? SharedLinkHeldKind.Unread : SharedLinkHeldKind.Missing);
        }
    }

    string? ISharedLinkJoinHost.AskWaiting(Guid id, IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now) =>
        Change(() => Engine(id)?.AskWaiting("accept", fields, now), wakes: true);

    SharedLinkCheck? ISharedLinkJoinHost.Confirm(Guid id, string typed, DateTimeOffset now) =>
        Change(() => Engine(id)?.Confirm(typed, now), wakes: true);

    void ISharedLinkJoinHost.Remove(Guid id) => Remove(id);

    void ISharedLinkJoinHost.Leave(Guid id, DateTimeOffset now) => Leave(id, now);

    /// <summary>The client's next pass comes now (a call ended, or the member did something). One wake at most waits, and
    /// none after the store's end.</summary>
    public void WakeUp()
    {
        lock (wakeGate)
            if (!disposed && wake.CurrentCount == 0) wake.Release();
    }

    /// <summary>**The store's end**: the client stops, and each call in flight ends with no answer and no fault; a second
    /// end does nothing.</summary>
    public void Dispose()
    {
        lock (wakeGate)
        {
            if (disposed) return;
            disposed = true;
        }
        stopping.Cancel(); // the client's wait and each call hear it now, so no wait is left on the wake below
        lock (wakeGate) wake.Dispose();
    }

    private void Leave(Guid id, DateTimeOffset now) => Change(() => Engine(id)?.Leave(now), wakes: true);

    // ---------------------------------------------------------------- the client

    /// <summary>**The one client of the mailbox while the app runs**: at each pass the requests that wait go again, at most
    /// one put each second for one link, and one wait call holds all boxes. Between two passes it sleeps until the next
    /// time that a link or a code has work, and with none until something wakes it: it calls nobody then. At
    /// <paramref name="cancel"/> or the store's end it stops, and so does each call that it made: what they would have done
    /// goes at the next start, with no fault counted.</summary>
    public async Task RunAsync(CancellationToken cancel)
    {
        using var stop = CancellationTokenSource.CreateLinkedTokenSource(cancel, stopping.Token);
        while (!stop.IsCancellationRequested)
        {
            var now = clock();
            Step(now, stop.Token);
            try
            {
                await wake.WaitAsync(NextPass(now), stop.Token);
            }
            catch (Exception e) when (e is OperationCanceledException or ObjectDisposedException)
            {
                return;
            }
        }
    }

    /// <summary>Waits for each call that a pass started, and for the calls that their answers started (a test's).</summary>
    internal async Task SettleAsync()
    {
        while (true)
        {
            Task[] running;
            lock (gate) running = [.. inFlight];
            if (running.Length == 0) return;
            await Task.WhenAll(running);
        }
    }

    /// <summary>The time to the next pass: the soonest due time of a link or a code, a hold, a closed box's next try or a
    /// secret's next read, at least a quarter of a second and at most 5 seconds while a link reads; an hour with nothing.
    /// **Only a time to come counts**: a hold, a pause or a box's try that passed is no reason for a pass (else the client
    /// would pass four times a second for ever after one), and a link's put that a hold keeps waits for its end.</summary>
    internal TimeSpan NextPass(DateTimeOffset now)
    {
        var joinDue = Joins.NextDue(now);
        var codes = Joins.WaitBoxes(now);
        lock (gate)
        {
            DateTimeOffset? Coming(DateTimeOffset? time) => time > now ? time : null;
            var mailboxHold = Coming(hold);
            var codeWait = codes.Count == 0 || calls.Values.Any(call => call.Codes)
                ? null : new[] { Coming(codeHold), Coming(boxes.NextTry(codes)) }.Where(time => time is not null).Min();
            var join = new[] { joinDue, codeWait }.OfType<DateTimeOffset>().Select(time => mailboxHold is { } held && held > time ? held : time).ToList();
            var working = engines.Values.Where(engine => engine.Boxes.Count > 0).ToList();
            if (working.Count == 0 && unread.Count == 0)
                return join.Count == 0 ? TimeSpan.FromHours(1) : Clamp(join.Min() - now, TimeSpan.FromHours(1));
            var wanted = working.SelectMany(engine => engine.Boxes).ToHashSet(StringComparer.Ordinal);
            // after the pass's tick a link's time that passed is a put that is due: it waits for a hold of every call
            var times = working.Select(engine => engine.NextDue).OfType<DateTimeOffset>()
                               .Select(time => time <= now && mailboxHold is { } held ? held : time).Concat(join).ToList();
            times.AddRange(new[] { mailboxHold, Coming(waitHold), Coming(boxes.NextTry(wanted)) }.OfType<DateTimeOffset>());
            if (unread.Count > 0) times.Add((unreadTried ?? now) + UnreadRetry);
            return times.Count == 0 ? TimeSpan.FromSeconds(5) : Clamp(times.Min() - now, TimeSpan.FromSeconds(5));
        }
    }

    private static TimeSpan Clamp(TimeSpan wait, TimeSpan most) =>
        wait < TimeSpan.FromSeconds(0.25) ? TimeSpan.FromSeconds(0.25) : wait > most ? most : wait;

    /// <summary>**One pass of the client**: the time passes, the puts that are due go, the join half's <c>hello</c>s and
    /// <c>find</c>s go, and a wait starts for the boxes that no call in flight names, the codes' boxes in a call of their
    /// own. Each call runs in a task of its own and hands its answer back here.</summary>
    internal void Step(DateTimeOffset now, CancellationToken cancel = default)
    {
        lock (gate) // a hold or a pause that passed holds nothing more
        {
            if (hold <= now) hold = null;
            if (waitHold <= now) waitHold = null;
            if (codeHold <= now) codeHold = null;
        }
        TickLinks(now);
        Joins.Tick(now);
        ForgetBoxes();
        foreach (var (id, put) in DuePuts(now)) Begin(PutAsync(id, put, cancel));
        bool free;
        lock (gate) free = hold is not { } held || held <= now;
        if (free)
        {
            foreach (var put in Joins.TakeHellos(now)) Begin(HelloAsync(put, cancel));
            foreach (var lookup in Joins.TakeFinds(now)) Begin(FindAsync(lookup, cancel));
        }
        if (StartWait(now, codes: false) is { } links) Begin(WaitAsync(links.Call, links.Boxes, cancel));
        if (StartWait(now, codes: true) is { } codeWait) Begin(WaitAsync(codeWait.Call, codeWait.Boxes, cancel));
    }

    /// <summary>Each call runs in a task of its own, which ends in its own catches; a throw past them is observed here, and
    /// each call's own end has taken its place in the calls in flight back.</summary>
    private void Begin(Task task)
    {
        lock (gate) inFlight.Add(task);
        task.ContinueWith(done =>
        {
            _ = done.Exception;
            lock (gate) inFlight.Remove(done);
            WakeUp();
        }, CancellationToken.None, TaskContinuationOptions.None, TaskScheduler.Default);
    }

    /// <summary>What the client keeps of each box that no link and no code reads now, and no call names, goes.</summary>
    private void ForgetBoxes()
    {
        var codeBoxes = Joins.Boxes();
        lock (gate)
        {
            var read = engines.Values.SelectMany(engine => engine.Boxes).Concat(codeBoxes).Concat(calls.Values.SelectMany(call => call.Boxes))
                              .ToHashSet(StringComparer.Ordinal);
            foreach (var gone in boxes.Known.Where(box => !read.Contains(box)).ToList()) boxes.Forget(gone);
        }
    }

    private async Task PutAsync(Guid link, SharedLinkPut put, CancellationToken cancel)
    {
        try
        {
            await mailbox.PutAsync(put.Box, put.Data, cancel);
        }
        catch (SharedLinksMailboxFailure failure) when (failure.Kind == MailboxFailureKind.Held)
        {
            // a hold stops each call of the links until its time; `no_reader` and no answer heal by the request's repeat
            Change(() =>
            {
                hold = Later(hold, clock() + TimeSpan.FromSeconds(failure.Seconds));
                failedSinceGood = true;
            });
        }
        catch (Exception e) when (e is SharedLinksMailboxFailure or OperationCanceledException)
        {
            // the request goes again at its repeat, or at the next start
        }
    }

    /// <summary>A <c>hello</c>'s put: a hold holds only that code's try (its box is the code's, which a stranger with the
    /// code can fill), never the links' calls; <c>no_reader</c> and no answer count as a <c>hello</c> that went.</summary>
    private async Task HelloAsync(SharedLinkPut put, CancellationToken cancel)
    {
        try
        {
            await mailbox.PutAsync(put.Box, put.Data, cancel);
        }
        catch (SharedLinksMailboxFailure failure) when (failure.Kind == MailboxFailureKind.Held)
        {
            Joins.Held(new HashSet<string>(StringComparer.Ordinal) { put.Box }, failure.Seconds, clock());
        }
        catch (Exception e) when (e is SharedLinksMailboxFailure or OperationCanceledException)
        {
        }
    }

    /// <summary>A <c>find</c>: its answer, or its failure, goes to the join half; the app's end is neither, and the find
    /// is no more in flight. A throw of no known kind counts as no answer, so the lookup never stays in flight.</summary>
    private async Task FindAsync(string lookup, CancellationToken cancel)
    {
        SharedLinkFound result;
        try
        {
            result = new SharedLinkFound(await mailbox.FindAsync(lookup, cancel));
        }
        catch (SharedLinksMailboxFailure failure)
        {
            result = new SharedLinkFound(null, failure);
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            Joins.FindStopped(lookup);
            return;
        }
        catch (Exception)
        {
            result = new SharedLinkFound(null, new SharedLinksMailboxFailure(MailboxFailureKind.NoAnswer));
        }
        Joins.Found(lookup, result, clock());
    }

    /// <summary>A wait: its answer, or its failure; at the app's end its call goes with no fault counted. A throw of no
    /// known kind counts as no answer (a fault, with its pause), so a call never stays in flight.</summary>
    private async Task WaitAsync(Guid call, Dictionary<string, long> named, CancellationToken cancel)
    {
        MailboxWait answer;
        try
        {
            answer = await mailbox.WaitAsync(named, cancel: cancel);
        }
        catch (SharedLinksMailboxFailure failure)
        {
            WaitFailed(failure, call, clock());
            return;
        }
        catch (OperationCanceledException) when (cancel.IsCancellationRequested)
        {
            lock (gate) calls.Remove(call);
            return;
        }
        catch (Exception)
        {
            WaitFailed(new SharedLinksMailboxFailure(MailboxFailureKind.NoAnswer), call, clock());
            return;
        }
        try
        {
            Took(answer, call, clock());
        }
        finally
        {
            lock (gate) calls.Remove(call); // a throw in the answer's reading leaves no call in flight
        }
    }

    private static DateTimeOffset Later(DateTimeOffset? was, DateTimeOffset until) => was is { } held && held > until ? held : until;

    /// <summary>The time passes for each link; a secret that could not be read is read again each minute.</summary>
    private void TickLinks(DateTimeOffset now)
    {
        Change(() =>
        {
            ReadUnread(now);
            foreach (var engine in engines.Values)
            {
                engine.Closed(engine.Boxes.FirstOrDefault() is { } down ? boxes.ClosedSince(down) : null, now);
                engine.Tick(now);
            }
        });
    }

    private void ReadUnread(DateTimeOffset now)
    {
        if (unread.Count == 0 || unreadTried is { } tried && now - tried < UnreadRetry) return;
        unreadTried = now;
        foreach (var (id, link) in unread.ToList())
        {
            if (EngineFor(link, now) is not { } engine) continue;
            unread.Remove(id);
            engines[id] = engine;
        }
    }

    /// <summary>The puts that are due now, one for each link at most; none while the mailbox holds every call, and none of
    /// a link whose cause of its end the join half has not heard yet.</summary>
    private List<(Guid, SharedLinkPut)> DuePuts(DateTimeOffset now) =>
        Change(() =>
        {
            var puts = new List<(Guid, SharedLinkPut)>();
            if (hold is { } held && held > now) return puts;
            foreach (var (id, engine) in engines.OrderBy(pair => pair.Key))
            {
                if (engine.Link is { Phase: SharedLinkPhase.Leaving, LeaveWhy: not null } && !told.Contains(id)) continue;
                if (engine.TakePut(now) is { } put) puts.Add((id, put));
            }
            return puts;
        });

    /// <summary>The boxes of a new wait call, or null: each box that a link (or, for <paramref name="codes"/>, a code's try)
    /// reads, that is not closed before its next try, and that no call in flight names, of either kind; none while the
    /// mailbox holds every call or after a fast empty wait, and none past <see cref="CallsMost"/>. **The codes' wait is a
    /// call of its own**: a stranger who holds a code can fill its box's waits, so its <c>429</c> holds only the codes'
    /// tries. A box that a link reads is the link's: a code that <c>find</c> gave the same box does not read it.</summary>
    private (Guid Call, Dictionary<string, long> Boxes)? StartWait(DateTimeOffset now, bool codes)
    {
        var codeBoxes = codes ? Joins.WaitBoxes(now) : null;
        lock (gate)
        {
            var own = calls.Values.Count(call => call.Codes == codes);
            var paused = codes ? codeHold : waitHold;
            if (hold is { } held && held > now || paused is { } pause && pause > now || own >= CallsMost) return null;
            var links = engines.Values.SelectMany(engine => engine.Boxes).ToHashSet(StringComparer.Ordinal);
            var wanted = codeBoxes?.Where(box => !links.Contains(box)) ?? links;
            var named = boxes.ToWait(wanted.Except(calls.Values.SelectMany(call => call.Boxes)), now);
            foreach (var extra in named.Keys.OrderBy(name => name, StringComparer.Ordinal).Skip(SharedLinksMailboxClient.BoxesMost).ToList()) named.Remove(extra);
            if (named.Count == 0) return null;
            var id = Guid.NewGuid();
            calls[id] = new Call(named.Keys.ToHashSet(StringComparer.Ordinal), now, codes);
            return (id, named);
        }
    }

    /// <summary>**A wait's answer**: the boxes' waits and <c>start</c>, and each message to the reader of its box, by the
    /// call's kind alone (one reader of each box: 10b, point 1): the messages of the codes' wait go to the join half, and
    /// those of the links' wait to the link that reads the box. A wait that connects again (one after a failure or a hold,
    /// one more than <see cref="ConnectedGap"/> after the last good one, or one with a new <c>start</c>) asks <c>list</c>
    /// again for each link of its boxes. An answer of a call that is no more in flight is nothing.</summary>
    private void Took(MailboxWait answer, Guid call, DateTimeOffset now)
    {
        var codeMessages = Change<List<MailboxMessage>?>(() =>
        {
            if (!calls.Remove(call, out var made)) return null;
            var newStart = boxes.Start is not null && boxes.Start != answer.Start;
            var fast = answer.Messages.Count == 0 && now - made.At < FastEnd;
            if (made.Codes)
            {
                if (newStart) failedSinceGood = true; // the links' next wait connects again: their news may be lost
                boxes.Took(answer, made.Boxes, now);
                codeFailures = 0;
                if (fast) codeHold = now + FastPause;
                return [.. answer.Messages.Where(message => made.Boxes.Contains(message.Box))];
            }
            var connects = failedSinceGood || newStart || lastGoodWait is { } last && now - last > ConnectedGap;
            boxes.Took(answer, made.Boxes, now);
            lastGoodWait = now;
            failedSinceGood = false;
            failures = 0;
            if (fast) waitHold = now + FastPause;
            if (connects)
                foreach (var engine in engines.Values.Where(engine => engine.Boxes.Overlaps(made.Boxes))) engine.Start(now);
            foreach (var message in answer.Messages.Where(message => made.Boxes.Contains(message.Box)))
                engines.Values.FirstOrDefault(engine => engine.Boxes.Contains(message.Box))?.Received(message.Data, now);
            return null;
        });
        if (codeMessages is not null) Joins.Received(codeMessages, now);
    }

    /// <summary>A wait that gave nothing to use. <c>closed</c> waits for each box's next try; a hold of the codes' wait
    /// holds only the tries of its boxes, and of the links' wait each call; a fault holds the next wait 5, 10, 20, 40, then
    /// 60 seconds (no hot loop after a fault).</summary>
    private void WaitFailed(SharedLinksMailboxFailure failure, Guid call, DateTimeOffset now)
    {
        IReadOnlySet<string>? heldCodes = null;
        Change(() =>
        {
            if (!calls.Remove(call, out var made)) return;
            if (failure.Kind == MailboxFailureKind.Closed)
            {
                boxes.AllClosed(made.Boxes, now);
                if (!made.Codes) failedSinceGood = true;
                return;
            }
            if (made.Codes)
            {
                if (failure.Kind == MailboxFailureKind.Held)
                {
                    heldCodes = made.Boxes;
                    return;
                }
                var pause = SharedLinkEngine.Waits[Math.Min(codeFailures++, SharedLinkEngine.Waits.Count - 1)];
                codeHold = codeHold is { } was && was > now + pause ? was : now + pause;
                return;
            }
            failedSinceGood = true;
            if (failure.Kind == MailboxFailureKind.Held)
            {
                hold = Later(hold, now + TimeSpan.FromSeconds(failure.Seconds)); // a shorter hold ends no longer one
                return;
            }
            var wait = SharedLinkEngine.Waits[Math.Min(failures++, SharedLinkEngine.Waits.Count - 1)];
            hold = hold is { } held && held > now + wait ? held : now + wait;
        });
        if (heldCodes is not null) Joins.Held(heldCodes, failure.Seconds, now);
    }

    // ---------------------------------------------------------------- kept files and secrets

    private SharedLinkEngine? Engine(Guid id) => engines.GetValueOrDefault(id);

    private MemberLinkView View(SharedLinkEngine engine) =>
        new(engine.Link.Clone(), engine.Silent, engine.Number, engine.Link.Phase == SharedLinkPhase.Checking ? SharedLinkEngine.CheckTries - engine.Secrets.Wrong : 0,
            engine.Devices,
            connects.TryGetValue(engine.Link.Id, out var connect) ? new SharedLinkConnect(connect.App, connect.Request, engine.Answers.GetValueOrDefault(connect.Request)) : null,
            engine.Link.Logo is not null, engine.Link.Logo128 is not null);

    private string LinkFolder(Guid id) => Path.Combine(folder, id.ToString("D"));

    private static string SecretName(Guid id) => "member-links/" + id.ToString("D");

    /// <summary>The engine of a kept link for its secret: the link with its secret; an over link with no secret needs
    /// none; a link whose secret is not there (a copy of the folder on another PC, or a removed secret) is ended, as a
    /// share never comes back from a copy; null while the box cannot give the secret now.</summary>
    private SharedLinkEngine? EngineFor(SharedLink link, DateTimeOffset now)
    {
        byte[]? kept;
        try
        {
            kept = box.Read(SecretName(link.Id));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            return null;
        }
        if (kept is not null)
        {
            var secrets = SharedLinkFiles.DecodeSecrets(kept);
            CryptographicOperations.ZeroMemory(kept);
            if (secrets is null) return null;
            writtenSecrets[link.Id] = secrets.Clone();
            var engine = SharedLinkEngine.Kept(link, secrets, newId);
            engine.Start(now);
            return engine;
        }
        if (link.Phase is not (SharedLinkPhase.Refused or SharedLinkPhase.Again or SharedLinkPhase.Ended or SharedLinkPhase.Failed or SharedLinkPhase.Left))
            link.Phase = link.Phase == SharedLinkPhase.Leaving ? SharedLinkPhase.Left : SharedLinkPhase.Ended;
        return SharedLinkEngine.Kept(link, new SharedLinkSecrets([], [], []), newId);
    }

    /// <summary>Reads the kept links and their secrets, and the Leave notices, one time; a link that left alone (also at
    /// this start, its 120 seconds past) gives its notice at once, before a pass. A folder whose record does not decode (a
    /// later build's phase, or none), or that links to another place, is passed over: nothing reads its secret, writes or
    /// deletes it.</summary>
    private void Load()
    {
        if (loaded) return;
        loaded = true;
        if (!Directory.Exists(folder)) return;
        var now = clock();
        foreach (var path in Directory.EnumerateDirectories(folder))
        {
            if (!IsLinkFolder(path, out var id) || ReadFile(Path.Combine(path, "link.json")) is not { } bytes) continue;
            SharedLink link;
            try
            {
                link = SharedLinkFiles.DecodeLink(bytes);
            }
            catch (Exception e) when (e is SharedLinkPhaseUnknownException or JsonException or FormatException)
            {
                continue;
            }
            if (link.Id != id) continue;
            var marks = new Dictionary<Guid, ConversationMark>();
            foreach (var file in Directory.EnumerateFiles(path, "c-*.json"))
            {
                if (ReadFile(file) is not { } kept || SharedLinkFiles.DecodeConversation(kept) is not { } one ||
                    Path.GetFileName(file) != ConversationFile(one.Conversation.Id))
                    continue;
                link.Conversations[one.Agent] = one.Conversation;
                marks[one.Conversation.Id] = ConversationMark.Of(one.Agent, one.Conversation);
            }
            writtenLinks[id] = SharedLinkFiles.EncodeLink(link);
            writtenConversations[id] = marks;
            if (EngineFor(link, now) is { } engine) engines[id] = engine;
            else unread[id] = link;
        }
        if (unread.Count > 0) unreadTried = now;
        if (ReadFile(Path.Combine(folder, NoticesFile)) is { } noticed)
        {
            writtenNotices = noticed;
            // a notice that the screen took goes with its link
            foreach (var (left, taken) in SharedLinkFiles.DecodeNotices(noticed))
                if (notices.All(one => one.Left.Link != left.Link) && (!taken || engines.ContainsKey(left.Link) || unread.ContainsKey(left.Link)))
                    notices.Add(new Notice(left) { Taken = taken });
        }
        foreach (var link in engines.Values.Select(engine => engine.Link).Concat(unread.Values)) Noticed(link);
    }

    /// <summary>A link whose Leave of the company became this PC's own leaves its notice, once.</summary>
    private void Noticed(SharedLink link)
    {
        if (link.LeftAlone && notices.All(notice => notice.Left.Link != link.Id))
            notices.Add(new Notice(new SharedLinkLeftAlone(link.Id, link.Company?.Name, link.From)));
    }

    /// <summary>**A change under the lock, then what changed is kept**: each link's secret (written before its files, so a
    /// record never names a state whose secret is not kept), its record, each conversation that changed and the logos;
    /// a link that is over forgets its secret, and a link that left goes whole. The join half hears the cause of an end
    /// before the owed <c>leave</c> can go, and the screens hear of the change, after the lock.</summary>
    private T Change<T>(Func<T> body, bool wakes = false)
    {
        T value;
        var causes = new List<(Guid, SharedLinkCause)>();
        var gone = new List<SharedLink>();
        bool any;
        DateTimeOffset now;
        lock (gate)
        {
            Load();
            var count = engines.Count;
            value = body();
            any = Keep(causes, gone) || count != engines.Count;
            now = clock();
        }
        foreach (var (id, cause) in causes)
        {
            var kept = Joins.Ended(id, cause);
            lock (gate)
            {
                told.Add(id);
                if (kept) causeKept.Add(id);
            }
        }
        foreach (var link in gone) Joins.Gone(link, now);
        if (wakes) WakeUp();
        if (any) Changed?.Invoke(Snapshot());
        return value;
    }

    private void Change(Action body, bool wakes = false) => Change<bool>(() =>
    {
        body();
        return true;
    }, wakes);

    /// <summary>The writes of a change, under the lock: true when a screen would show something new. A link that left goes
    /// whole, and the join half hears its last record (<paramref name="gone"/>); a Leave of the company that became this
    /// PC's own leaves its notice, which outlives the link.</summary>
    private bool Keep(List<(Guid, SharedLinkCause)> causes, List<SharedLink> gone)
    {
        var any = false;
        foreach (var (id, engine) in engines.ToList())
        {
            var link = engine.Link;
            Noticed(link);
            if (link.Phase == SharedLinkPhase.Leaving && link.LeaveWhy is { } why && !causeKept.Contains(id)) causes.Add((id, why));
            if (link.Phase == SharedLinkPhase.Left) // the hub answered the leave: no row, no file and no secret stay
            {
                engines.Remove(id);
                Forget(id);
                gone.Add(link.Clone());
                any = true;
                continue;
            }
            KeepSecrets(id, engine);
            any |= KeepLogos(id, engine);
            any |= KeepFiles(id, link);
            var now = (engine.Silent, engine.Devices, engine.Answers.Count, engine.GivenUp.Count,
                       connects.TryGetValue(id, out var connect) ? (connect.App, connect.Request) : ((string, string)?)null);
            if (!shown.TryGetValue(id, out var was) || was != now)
            {
                shown[id] = now;
                any = true;
            }
        }
        return KeepNotices() | any;
    }

    /// <summary>The Leave notices' file, written whole when they changed: true when they did.</summary>
    private bool KeepNotices()
    {
        if (notices.Count == 0 && writtenNotices is null) return false;
        var bytes = SharedLinkFiles.EncodeNotices(notices.Select(notice => (notice.Left, notice.Taken)));
        if (writtenNotices is not null && writtenNotices.AsSpan().SequenceEqual(bytes)) return false;
        if (WriteFile(Path.Combine(folder, NoticesFile), bytes)) writtenNotices = bytes;
        return true;
    }

    private void KeepSecrets(Guid id, SharedLinkEngine engine)
    {
        try
        {
            if (engine.Over)
            {
                if (writtenSecrets.Remove(id)) box.Remove(SecretName(id));
            }
            else if ((!writtenSecrets.TryGetValue(id, out var was) || !was.SameAs(engine.Secrets)) && WriteSecrets(id, engine.Secrets))
            {
                writtenSecrets[id] = engine.Secrets.Clone();
            }
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            // kept in this run's memory, and written again at the next change
        }
    }

    /// <summary>One write of a link's secrets to the box; the bytes that held them are zeroed. False when the box refused.</summary>
    private bool WriteSecrets(Guid id, SharedLinkSecrets secrets)
    {
        var bytes = SharedLinkFiles.EncodeSecrets(secrets);
        try
        {
            box.Write(SecretName(id), bytes);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            return false;
        }
        finally
        {
            CryptographicOperations.ZeroMemory(bytes);
        }
    }

    private bool KeepLogos(Guid id, SharedLinkEngine engine)
    {
        var any = false;
        foreach (var logo in engine.LogosToKeep.ToList())
        {
            if (WriteFile(Path.Combine(LinkFolder(id), logo.Large ? "logo128.png" : "logo.png"), logo.Png)) engine.KeptLogo(logo.Value, logo.Large);
            any = true;
        }
        foreach (var large in new[] { false, true })
        {
            var value = large ? engine.Link.Company?.Logo128 : engine.Link.Company?.Logo;
            if (value is not null || (large ? engine.Link.Logo128 : engine.Link.Logo) is null) continue;
            DeleteFile(Path.Combine(LinkFolder(id), large ? "logo128.png" : "logo.png"));
            engine.KeptLogo(null, large);
            any = true;
        }
        return any;
    }

    /// <summary>The record and each conversation whose content changed; the files of conversations that the link holds no
    /// more go. True when one was written.</summary>
    private bool KeepFiles(Guid id, SharedLink link)
    {
        var any = false;
        var record = SharedLinkFiles.EncodeLink(link);
        if (!writtenLinks.TryGetValue(id, out var was) || !was.AsSpan().SequenceEqual(record))
        {
            if (WriteFile(Path.Combine(LinkFolder(id), "link.json"), record)) writtenLinks[id] = record;
            any = true;
        }
        var marks = writtenConversations.TryGetValue(id, out var kept) ? kept : writtenConversations[id] = [];
        foreach (var (agent, conversation) in link.Conversations)
        {
            var mark = ConversationMark.Of(agent, conversation);
            if (marks.TryGetValue(conversation.Id, out var old) && old == mark) continue;
            if (WriteFile(Path.Combine(LinkFolder(id), ConversationFile(conversation.Id)), SharedLinkFiles.EncodeConversation(agent, conversation)))
                marks[conversation.Id] = mark;
            any = true;
        }
        var held = link.Conversations.Values.Select(conversation => conversation.Id).ToHashSet();
        foreach (var dropped in marks.Keys.Where(conversation => !held.Contains(conversation)).ToList())
        {
            DeleteFile(Path.Combine(LinkFolder(id), ConversationFile(dropped)));
            marks.Remove(dropped);
            any = true;
        }
        return any;
    }

    /// <summary>A link that went: its secret, its folder, and what the store remembers of it.</summary>
    private void Forget(Guid id)
    {
        try
        {
            box.Remove(SecretName(id));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or CryptographicException)
        {
            // the value stays in the box with no link that names it
        }
        writtenSecrets.Remove(id);
        writtenLinks.Remove(id);
        writtenConversations.Remove(id);
        shown.Remove(id);
        connects.Remove(id);
        told.Remove(id);
        causeKept.Remove(id);
        notices.RemoveAll(notice => notice.Left.Link == id && notice.Taken); // one that the screen has not taken stays
        try
        {
            Directory.Delete(LinkFolder(id), recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // a folder that another program holds open stays, with no record that this build reads as a link
        }
    }

    private static string ConversationFile(Guid conversation) => "c-" + conversation.ToString("D") + ".json";

    /// <summary>What tells that a conversation changed, with no write of its whole text: its messages only grow at their end
    /// or lose their start, and each other field is here.</summary>
    private sealed record ConversationMark(string Agent, int Count, long First, long Newest, long Seen, bool Replying, long Served, string Outbox)
    {
        public static ConversationMark Of(string agent, SharedConversation conversation) =>
            new(agent, conversation.Messages.Count, conversation.Messages.Count > 0 ? conversation.Messages[0].N : 0, conversation.Newest,
                conversation.Seen, conversation.Replying, conversation.Served,
                string.Join("|", conversation.Outbox.Select(sent => sent.Id + ":" + sent.State + ":" + sent.Code)));
    }

    /// <summary>A file of this user only, written whole: a new file, then moved over the old one. False when it was not
    /// written (the next change tries again).</summary>
    private static bool WriteFile(string path, byte[] bytes)
    {
        var temporary = path + ".new";
        try
        {
            var parent = Path.GetDirectoryName(path)!;
            if (OperatingSystem.IsWindows()) Directory.CreateDirectory(parent);
            else Directory.CreateDirectory(parent, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
            var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
            if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
            using (var stream = new FileStream(temporary, options))
            {
                stream.Write(bytes);
                stream.Flush(flushToDisk: true);
            }
            File.Move(temporary, path, overwrite: true);
            return true;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private static void DeleteFile(string path)
    {
        try
        {
            File.Delete(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // it stays, and no record names it
        }
    }

    /// <summary>The bytes of a kept file of at most <paramref name="most"/> bytes that is no link to another place, or null.</summary>
    private static byte[]? ReadFile(string path, int most = FileMost)
    {
        try
        {
            var info = new FileInfo(path);
            if (!info.Exists || info.LinkTarget is not null || info.Length > most) return null;
            return File.ReadAllBytes(path);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }
}

/// <summary>**The kept files' forms**, written and read by hand with no reflection: a link's record, a conversation and a
/// link's secrets. A key that a later build adds is passed over; a key that is not there takes its default; an element of
/// a list that this build cannot read is left out. **A record whose phase this build does not know, or that has none,
/// throws** <see cref="SharedLinkPhaseUnknownException"/>: the store then leaves its folder and its secret as they are, so
/// a build that knows the phase goes on with it, and this one never opens a company without its check.</summary>
internal static class SharedLinkFiles
{
    public static byte[] EncodeLink(SharedLink link) => KeptJson.Write(w =>
    {
        w.WriteStartObject();
        w.WriteString("id", link.Id.ToString("D"));
        w.WriteString("phase", KeptJson.Word(link.Phase));
        KeptJson.WriteTime(w, "made", link.Made);
        KeptJson.WriteText(w, "from", link.From);
        if (link.First is { } first) WriteName(w, "first", first);
        KeptJson.WriteText(w, "db", link.Db);
        KeptJson.WriteText(w, "fleet", link.Fleet);
        w.WriteStartArray("agents");
        foreach (var agent in link.Agents)
        {
            w.WriteStartObject();
            w.WriteString("agent", agent.Agent);
            w.WriteString("name", agent.Words.Name);
            w.WriteString("role", agent.Words.Role);
            w.WriteNumber("newest", agent.Newest);
            WriteAI(w, agent.AI);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteNumber("count", link.Count);
        if (link.Company is { } company)
        {
            w.WriteStartObject("company");
            KeptJson.WriteText(w, "name", company.Name);
            KeptJson.WriteText(w, "logo", company.Logo);
            KeptJson.WriteText(w, "logo128", company.Logo128);
            w.WriteEndObject();
        }
        KeptJson.WriteText(w, "logo", link.Logo);
        KeptJson.WriteText(w, "logo128", link.Logo128);
        if (link.Jobs is { } jobs)
        {
            w.WriteStartArray("jobs");
            foreach (var job in jobs)
            {
                w.WriteStartObject();
                w.WriteNumber("n", job.N);
                w.WriteString("agent", job.Agent);
                w.WriteString("title", job.Title);
                w.WriteString("state", KeptJson.Word(job.State));
                KeptJson.WriteText(w, "line", job.Line);
                w.WriteNumber("at", job.At);
                w.WriteEndObject();
            }
            w.WriteEndArray();
        }
        KeptJson.WriteTime(w, "leaveAsked", link.LeaveAsked);
        KeptJson.WriteTime(w, "waitUntil", link.WaitUntil);
        KeptJson.WriteText(w, "lookup", link.Lookup);
        if (link.Step is { } step) w.WriteString("step", KeptJson.Word(step));
        w.WriteBoolean("acceptAnswered", link.AcceptAnswered);
        KeptJson.WriteTime(w, "checkUntil", link.CheckUntil);
        if (link.LeaveWhy is { } why) w.WriteString("leaveWhy", KeptJson.Word(why));
        KeptJson.WriteText(w, "role", link.Role);
        KeptJson.WriteText(w, "person", link.Person);
        w.WriteStartArray("joinAgents");
        foreach (var agent in link.JoinAgents)
        {
            w.WriteStartObject();
            w.WriteString("name", agent.Words.Name);
            w.WriteString("role", agent.Words.Role);
            WriteAI(w, agent.AI);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        if (link.Kind is { } kind) w.WriteString("kind", SharedLinkOffer.PurposeText(kind));
        KeptJson.WriteTime(w, "companyLeaveAsked", link.CompanyLeaveAsked);
        w.WriteBoolean("leftAlone", link.LeftAlone);
        w.WriteEndObject();
    });

    /// <summary>A kept record. Throws <see cref="SharedLinkPhaseUnknownException"/> for a phase that this build does not
    /// know or none, and <see cref="FormatException"/> or <see cref="JsonException"/> for a record with no id.</summary>
    public static SharedLink DecodeLink(byte[] bytes)
    {
        using var document = JsonDocument.Parse(bytes);
        var r = document.RootElement;
        if (KeptJson.Id(r, "id") is not { } id) throw new FormatException("a kept link has no id");
        if (KeptJson.Enum<SharedLinkPhase>(r, "phase") is not { } phase) throw new SharedLinkPhaseUnknownException();
        var link = new SharedLink(id, phase, KeptJson.Time(r, "made") ?? DateTimeOffset.MinValue)
        {
            From = KeptJson.Text(r, "from"), First = ReadName(r, "first"), Db = KeptJson.Text(r, "db"), Fleet = KeptJson.Text(r, "fleet"),
            Count = KeptJson.Long(r, "count") ?? 0, Logo = KeptJson.Text(r, "logo"), Logo128 = KeptJson.Text(r, "logo128"),
            LeaveAsked = KeptJson.Time(r, "leaveAsked"), WaitUntil = KeptJson.Time(r, "waitUntil"), Lookup = KeptJson.Text(r, "lookup"),
            Step = KeptJson.Enum<SharedLinkStep>(r, "step"), AcceptAnswered = KeptJson.Flag(r, "acceptAnswered") ?? false,
            CheckUntil = KeptJson.Time(r, "checkUntil"), LeaveWhy = KeptJson.Enum<SharedLinkCause>(r, "leaveWhy"),
            Role = KeptJson.Text(r, "role"), Person = KeptJson.Text(r, "person"), Kind = SharedLinkOffer.PurposeOf(KeptJson.Text(r, "kind")),
            CompanyLeaveAsked = KeptJson.Time(r, "companyLeaveAsked"), LeftAlone = KeptJson.Flag(r, "leftAlone") ?? false,
        };
        foreach (var item in KeptJson.Items(r, "agents"))
            if (KeptJson.Text(item, "agent") is { } agent && KeptJson.Text(item, "name") is { } name && KeptJson.Text(item, "role") is { } role &&
                KeptJson.Long(item, "newest") is { } newest)
                link.Agents.Add(new SharedLinkAgent(agent, new SharedAgentName(name, role), newest, ReadAI(item)));
        if (r.TryGetProperty("company", out var company) && company.ValueKind == JsonValueKind.Object)
            link.Company = new SharedLinkCompany(KeptJson.Text(company, "name"), KeptJson.Text(company, "logo"), KeptJson.Text(company, "logo128"));
        if (r.TryGetProperty("jobs", out var jobs) && jobs.ValueKind == JsonValueKind.Array)
        {
            link.Jobs = [];
            foreach (var item in jobs.EnumerateArray())
                if (KeptJson.Long(item, "n") is { } n && KeptJson.Text(item, "agent") is { } agent && KeptJson.Text(item, "title") is { } title &&
                    KeptJson.Enum<SharedJobState>(item, "state") is { } state && KeptJson.Long(item, "at") is { } at)
                    link.Jobs.Add(new SharedJob(n, agent, title, state, KeptJson.Text(item, "line"), at));
        }
        foreach (var item in KeptJson.Items(r, "joinAgents"))
            if (KeptJson.Text(item, "name") is { } name && KeptJson.Text(item, "role") is { } role)
                link.JoinAgents.Add(new SharedLinkJoinAgent(new SharedAgentName(name, role), ReadAI(item)));
        return link;
    }

    public static byte[] EncodeConversation(string agent, SharedConversation conversation) => KeptJson.Write(w =>
    {
        w.WriteStartObject();
        w.WriteString("agent", agent);
        w.WriteString("id", conversation.Id.ToString("D"));
        w.WriteStartArray("messages");
        foreach (var message in conversation.Messages)
        {
            w.WriteStartObject();
            w.WriteNumber("n", message.N);
            w.WriteString("who", KeptJson.Word(message.Who));
            w.WriteString("text", message.Text);
            w.WriteNumber("at", message.At);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteStartArray("outbox");
        foreach (var sent in conversation.Outbox)
        {
            w.WriteStartObject();
            w.WriteString("id", sent.Id);
            w.WriteNumber("count", sent.Count);
            w.WriteNumber("seen", sent.Seen);
            w.WriteString("text", sent.Text);
            w.WriteString("state", KeptJson.Word(sent.State));
            KeptJson.WriteText(w, "code", sent.Code);
            w.WriteEndObject();
        }
        w.WriteEndArray();
        w.WriteNumber("seen", conversation.Seen);
        w.WriteBoolean("replying", conversation.Replying);
        w.WriteNumber("served", conversation.Served);
        w.WriteEndObject();
    });

    /// <summary>A kept conversation, or null for one with no agent or id. A member's message of a state that this build
    /// does not know reads as a refusal with "Not sent.", so its text stays in the chat.</summary>
    public static (string Agent, SharedConversation Conversation)? DecodeConversation(byte[] bytes)
    {
        try
        {
            using var document = JsonDocument.Parse(bytes);
            var r = document.RootElement;
            if (KeptJson.Text(r, "agent") is not { } agent || KeptJson.Id(r, "id") is not { } id) return null;
            var conversation = new SharedConversation(id)
            {
                Seen = KeptJson.Long(r, "seen") ?? 0, Replying = KeptJson.Flag(r, "replying") ?? false, Served = KeptJson.Long(r, "served") ?? 0,
            };
            foreach (var item in KeptJson.Items(r, "messages"))
                if (KeptJson.Long(item, "n") is { } n && KeptJson.Enum<SharedWho>(item, "who") is { } who && KeptJson.Text(item, "text") is { } text &&
                    KeptJson.Long(item, "at") is { } at)
                    conversation.Messages.Add(new SharedMessage(n, who, text, at));
            foreach (var item in KeptJson.Items(r, "outbox"))
                if (KeptJson.Text(item, "id") is { } sentId && KeptJson.Long(item, "count") is { } count && KeptJson.Text(item, "text") is { } text)
                    conversation.Outbox.Add(KeptJson.Enum<SharedOutgoingState>(item, "state") is { } state
                        ? new SharedOutgoing(sentId, count, KeptJson.Long(item, "seen") ?? 0, text, state, KeptJson.Text(item, "code"))
                        : new SharedOutgoing(sentId, count, KeptJson.Long(item, "seen") ?? 0, text, SharedOutgoingState.Refused, "unknown"));
            return (agent, conversation);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    public static byte[] EncodeSecrets(SharedLinkSecrets secrets) => KeptJson.Write(w =>
    {
        w.WriteStartObject();
        w.WriteBase64String("inv", secrets.Inv);
        w.WriteBase64String("k", secrets.K);
        w.WriteBase64String("deviceKey", secrets.DeviceKey);
        if (secrets.RD is { } rD) w.WriteBase64String("rD", rD);
        w.WriteNumber("wrong", secrets.Wrong);
        w.WriteBoolean("checked", secrets.Checked);
        w.WriteEndObject();
    }, wipe: true);

    /// <summary>A kept secret of this build or another: the three keys must be there, each of 32 bytes, and an
    /// <c>r_d</c> of 32 bytes or none, and a count of wrong values that is not below zero; else null (a secret that does
    /// not read, never a throw of the keys' derivation at the first use).</summary>
    public static SharedLinkSecrets? DecodeSecrets(byte[] bytes)
    {
        try
        {
            using var document = JsonDocument.Parse(bytes);
            var r = document.RootElement;
            if (KeptJson.Bytes(r, "inv") is not { Length: 32 } inv || KeptJson.Bytes(r, "k") is not { Length: 32 } k ||
                KeptJson.Bytes(r, "deviceKey") is not { Length: 32 } deviceKey)
                return null;
            var rD = KeptJson.Bytes(r, "rD");
            var wrong = KeptJson.Int(r, "wrong") ?? 0;
            if (rD is not (null or { Length: 32 }) || wrong < 0) return null;
            return new SharedLinkSecrets(inv, k, deviceKey, rD, wrong, KeptJson.Flag(r, "checked") ?? false);
        }
        catch (JsonException)
        {
            return null;
        }
    }

    /// <summary>The Leave notices' file: each notice with whether the screen took it. No secret.</summary>
    public static byte[] EncodeNotices(IEnumerable<(SharedLinkLeftAlone Left, bool Taken)> notices) => KeptJson.Write(w =>
    {
        w.WriteStartArray();
        foreach (var (left, taken) in notices)
        {
            w.WriteStartObject();
            w.WriteString("link", left.Link.ToString("D"));
            KeptJson.WriteText(w, "company", left.Company);
            KeptJson.WriteText(w, "from", left.From);
            w.WriteBoolean("taken", taken);
            w.WriteEndObject();
        }
        w.WriteEndArray();
    });

    /// <summary>The kept Leave notices; an entry with no link id is left out, and a file that does not read holds none.</summary>
    public static List<(SharedLinkLeftAlone Left, bool Taken)> DecodeNotices(byte[] bytes)
    {
        var notices = new List<(SharedLinkLeftAlone, bool)>();
        try
        {
            using var document = JsonDocument.Parse(bytes);
            if (document.RootElement.ValueKind != JsonValueKind.Array) return notices;
            foreach (var item in document.RootElement.EnumerateArray())
                if (KeptJson.Id(item, "link") is { } link)
                    notices.Add((new SharedLinkLeftAlone(link, KeptJson.Text(item, "company"), KeptJson.Text(item, "from")), KeptJson.Flag(item, "taken") ?? false));
        }
        catch (JsonException)
        {
            notices.Clear();
        }
        return notices;
    }

    private static void WriteName(Utf8JsonWriter w, string key, SharedAgentName name)
    {
        w.WriteStartObject(key);
        w.WriteString("name", name.Name);
        w.WriteString("role", name.Role);
        w.WriteEndObject();
    }

    private static SharedAgentName? ReadName(JsonElement r, string key) =>
        r.TryGetProperty(key, out var item) && KeptJson.Text(item, "name") is { } name && KeptJson.Text(item, "role") is { } role
            ? new SharedAgentName(name, role) : null;

    private static void WriteAI(Utf8JsonWriter w, SharedAgentAI? ai)
    {
        if (ai is null) return;
        w.WriteStartObject("ai");
        KeptJson.WriteText(w, "maker", ai.Maker);
        KeptJson.WriteText(w, "via", ai.Via);
        w.WriteEndObject();
    }

    private static SharedAgentAI? ReadAI(JsonElement item) =>
        item.TryGetProperty("ai", out var ai) && ai.ValueKind == JsonValueKind.Object ? new SharedAgentAI(KeptJson.Text(ai, "maker"), KeptJson.Text(ai, "via")) : null;
}

/// <summary>**The reads and writes of the kept JSON**, by hand: no reflection, and each value read softly (a value of
/// another kind is none). An enum is kept by its name with a small first letter, as the Mac keeps its raw values; a time
/// as whole Unix milliseconds.</summary>
internal static class KeptJson
{
    /// <summary>The latest kept time that reads: one far before the end of the calendar, so a later time that the code
    /// adds to it (8 days, 30 days) never passes that end.</summary>
    private static readonly long TimeMost = new DateTimeOffset(9000, 1, 1, 0, 0, 0, TimeSpan.Zero).ToUnixTimeMilliseconds();

    /// <summary>The bytes that <paramref name="body"/> writes. With <paramref name="wipe"/> (a value that holds a secret)
    /// the writer's own buffer is zeroed: only the bytes given back hold it.</summary>
    public static byte[] Write(Action<Utf8JsonWriter> body, bool wipe = false)
    {
        var buffer = new ArrayBufferWriter<byte>(wipe ? 64 * 1024 : 256);
        using (var w = new Utf8JsonWriter(buffer)) body(w);
        var bytes = buffer.WrittenSpan.ToArray();
        if (wipe) buffer.Clear();
        return bytes;
    }

    public static string Word<T>(T value) where T : struct, Enum
    {
        var name = value.ToString();
        return char.ToLowerInvariant(name[0]) + name[1..];
    }

    public static T? Enum<T>(JsonElement e, string key) where T : struct, Enum =>
        Text(e, key) is { } text ? System.Enum.GetValues<T>().Cast<T?>().FirstOrDefault(value => Word(value!.Value) == text) : null;

    public static string? Text(JsonElement e, string key) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var value) ? TextOf(value) : null;

    /// <summary>A JSON text's value, or null for another kind and for a text with a lone surrogate escape, which no UTF-8
    /// holds (<see cref="JsonElement.GetString"/> throws for it).</summary>
    public static string? TextOf(JsonElement value)
    {
        if (value.ValueKind != JsonValueKind.String) return null;
        try
        {
            return value.GetString();
        }
        catch (InvalidOperationException)
        {
            return null;
        }
    }

    public static long? Long(JsonElement e, string key) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetInt64(out var n) ? n : null;

    public static int? Int(JsonElement e, string key) => Long(e, key) is { } n and >= int.MinValue and <= int.MaxValue ? (int)n : null;

    public static bool? Flag(JsonElement e, string key) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var value) && value.ValueKind is JsonValueKind.True or JsonValueKind.False ? value.GetBoolean() : null;

    public static byte[]? Bytes(JsonElement e, string key) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.String && value.TryGetBytesFromBase64(out var bytes) ? bytes : null;

    public static Guid? Id(JsonElement e, string key) => Guid.TryParse(Text(e, key), out var id) ? id : null;

    public static IEnumerable<JsonElement> Items(JsonElement e, string key) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(key, out var value) && value.ValueKind == JsonValueKind.Array ? value.EnumerateArray() : [];

    public static DateTimeOffset? Time(JsonElement e, string key) =>
        Long(e, key) is { } ms && ms >= -62_135_596_800_000 && ms <= TimeMost ? DateTimeOffset.FromUnixTimeMilliseconds(ms) : null;

    public static void WriteTime(Utf8JsonWriter w, string key, DateTimeOffset? time)
    {
        if (time is { } at) w.WriteNumber(key, at.ToUnixTimeMilliseconds());
    }

    public static void WriteText(Utf8JsonWriter w, string key, string? text)
    {
        if (text is not null) w.WriteString(key, text);
    }

    public static byte[] Strings(IEnumerable<string> texts) => Write(w =>
    {
        w.WriteStartArray();
        foreach (var text in texts) w.WriteStringValue(text);
        w.WriteEndArray();
    });

    /// <summary>The texts of a kept list, or null for bytes that are no JSON list: a list that does not read is never read
    /// as an empty one. An element of another kind is left out.</summary>
    public static IReadOnlyList<string>? ReadStrings(byte[] bytes)
    {
        try
        {
            using var document = JsonDocument.Parse(bytes);
            return document.RootElement.ValueKind == JsonValueKind.Array
                ? [.. document.RootElement.EnumerateArray().Select(TextOf).OfType<string>()]
                : null;
        }
        catch (JsonException)
        {
            return null;
        }
    }
}
