using System;
using System.Collections.Generic;
using System.Linq;
using System.Security.Cryptography;

namespace Founderizer.Core.Members;

// The member's side of one link (Founderizer for Teams, design 4, piece 5a, with the join of a-join-wire.md sections 5b,
// 9, 9b, 10 and 10b): the Mac's SharedLinkEngine. Pure: each input carries the time, and the engine gives the puts that it
// wants, so a test drives it with a clock of its own and no network. The store (SharedLinksStore) keeps it and runs the
// calls.

/// <summary>Where a link stands. A kept link whose phase is none of these is no link of this build: its file does not
/// decode (<see cref="SharedLinkPhaseUnknownException"/>), so the store neither runs, writes nor deletes it.</summary>
public enum SharedLinkPhase
{
    /// <summary>The device's ask waits for the owner: <c>list</c> goes each 5 seconds. Its step says whether
    /// <c>accept</c> went.</summary>
    Waiting,
    /// <summary>The owner let the device in, and the person has not typed the 4 digits that the owner says (5b): nothing
    /// goes but a <c>leave</c>, and nothing of the other end is taken.</summary>
    Checking,
    /// <summary>The device is the link's: the shared chats.</summary>
    Active,
    /// <summary>The owner refused the device (a <c>k_end</c> answer <c>refused</c>).</summary>
    Refused,
    /// <summary>The owner typed three wrong numbers (<c>again</c>): the join half starts a new round.</summary>
    Again,
    /// <summary>The share ended after the join (<c>ended</c>): "No longer shared".</summary>
    Ended,
    /// <summary>The ask ended before its join (<c>ended</c> while it waited, or its 8 days in the step offered).</summary>
    Failed,
    /// <summary>The device's <c>leave</c> goes until the hub answers it, 30 days at most: no row.</summary>
    Leaving,
    /// <summary>The hub answered the <c>leave</c>: the store takes the link away whole, its secrets too.</summary>
    Left,
}

/// <summary>The step of a link inside <see cref="SharedLinkPhase.Waiting"/> (a-join-wire.md 10b, point 3).</summary>
public enum SharedLinkStep
{
    /// <summary>The join page shows: no <c>accept</c> went, so no number exists and no let-in can.</summary>
    Offered,
    /// <summary><c>accept</c> went (the person pressed Join): the number's page shows at its answer.</summary>
    Accepted,
}

/// <summary>The cause of an end that the device decided itself after <c>accept</c> (10b, point 8), which its
/// <c>leave</c> says as <c>why</c> (9b).</summary>
public enum SharedLinkCause
{
    /// <summary>The third wrong value of the check.</summary>
    Wrong,
    /// <summary>The check's end, or the end of a wait in the step accepted.</summary>
    Time,
}

/// <summary>A kept link whose phase this build does not know, or that has none (a-join-wire.md 10b, point 7): its file is
/// a later build's, which goes on with it as it was.</summary>
public sealed class SharedLinkPhaseUnknownException() : Exception("the kept link has a phase that this build does not know");

/// <summary>An agent of <c>list</c>: its id (text of 64 code points at most, of which no path or key is made), its
/// words, the newest number of its conversation, and what runs it.</summary>
public sealed record SharedLinkAgent(string Agent, SharedAgentName Words, long Newest, SharedAgentAI? AI);

/// <summary>The state of a task of <c>work</c>.</summary>
public enum SharedJobState
{
    Working,
    Done,
    Failed,
    Canceled,
}

/// <summary>One task of <c>work</c> (design 4, 3.6). An empty title is drawn with the app's own word for a task.</summary>
public sealed record SharedJob(long N, string Agent, string Title, SharedJobState State, string? Line, long At);

/// <summary>Who wrote a message of a conversation.</summary>
public enum SharedWho
{
    You,
    Agent,
}

/// <summary>One message of a conversation.</summary>
public sealed record SharedMessage(long N, SharedWho Who, string Text, long At);

/// <summary>Where a member's message that is not in the conversation yet stands.</summary>
public enum SharedOutgoingState
{
    /// <summary>Sent, with no final answer yet (also after <c>slow</c>: it goes again after 60 seconds).</summary>
    Sending,
    /// <summary>A final refusal: the bubble dimmed, with the line of its code.</summary>
    Refused,
    /// <summary><c>newer</c>: the agent wrote first; the text goes back to the composer, with no line.</summary>
    Newer,
}

/// <summary>A member's message that waits for its answer, or that did not go. <c>Code</c> is the refusal's code.</summary>
public sealed record SharedOutgoing(string Id, long Count, long Seen, string Text, SharedOutgoingState State, string? Code = null);

/// <summary>The copy of one conversation: at most <see cref="Kept"/> messages, the member's outgoing ones, and what the
/// chat drew.</summary>
public sealed class SharedConversation(Guid id)
{
    /// <summary>Messages of a conversation that the app keeps at most (spec 6.2).</summary>
    public const int Kept = 2000;

    /// <summary>The app's own id of the conversation: its file, its notification and its draft.</summary>
    public Guid Id { get; } = id;
    public List<SharedMessage> Messages { get; init; } = [];
    public List<SharedOutgoing> Outbox { get; init; } = [];
    /// <summary>The newest <c>n</c> that the chat drew: <c>seen</c> of a <c>send</c>.</summary>
    public long Seen { get; set; }
    /// <summary>True while the agent read the member's newest message and has not answered.</summary>
    public bool Replying { get; set; }
    /// <summary>The highest <c>n</c> that a <c>read</c> served, also of a row that the app does not keep.</summary>
    public long Served { get; set; }

    public long Newest => Messages.Count > 0 ? Messages[^1].N : 0;
    /// <summary>Where the next <c>read</c> starts.</summary>
    public long ReadFrom => Math.Max(Newest, Served);
    /// <summary>The agent's messages after what the chat drew.</summary>
    public int Unread => Messages.Count(message => message.Who == SharedWho.Agent && message.N > Seen);

    public SharedConversation Clone() =>
        new(Id) { Messages = [.. Messages], Outbox = [.. Outbox], Seen = Seen, Replying = Replying, Served = Served };
}

/// <summary>**What the app keeps of one link**, beside its secrets: written whole to the app's own folder at each change,
/// never to a path that the other side named. Its secrets are in the secret box (<see cref="SharedLinkSecrets"/>).</summary>
public sealed class SharedLink(Guid id, SharedLinkPhase phase, DateTimeOffset made)
{
    /// <summary>The app's own id of the link: its secret's name, its folder, and each key of a notification or a draft.</summary>
    public Guid Id { get; } = id;
    public SharedLinkPhase Phase { get; set; } = phase;
    public DateTimeOffset Made { get; } = made;
    /// <summary>The owner's name of the offer (<c>from</c>), fixed when the person pressed Join.</summary>
    public string? From { get; set; }
    /// <summary>The first agent of the offer.</summary>
    public SharedAgentName? First { get; set; }
    /// <summary>The hub's generation (<c>db</c> of <c>list</c>): a new one drops the copies of the conversations.</summary>
    public string? Db { get; set; }
    /// <summary>The fleet's id of the hub's licence, or null.</summary>
    public string? Fleet { get; set; }
    /// <summary>The agents of <c>list</c>, in its order.</summary>
    public List<SharedLinkAgent> Agents { get; set; } = [];
    /// <summary>The device's own count of its messages: each new <c>send</c> has a higher one.</summary>
    public long Count { get; set; }
    /// <summary>The company of the offer until the link is active, and of <c>list</c> from then on (D87).</summary>
    public SharedLinkCompany? Company { get; set; }
    /// <summary>The value of the 64-pixel logo whose PNG the store keeps, or null.</summary>
    public string? Logo { get; set; }
    /// <summary>The value of the 128-pixel logo whose PNG the store keeps, or null.</summary>
    public string? Logo128 { get; set; }
    /// <summary>The work of the member's conversations, as <c>work</c> gave it last; null while none was read.</summary>
    public List<SharedJob>? Jobs { get; set; }
    /// <summary>The copy of each conversation, by the agent's id of <c>list</c>.</summary>
    public Dictionary<string, SharedConversation> Conversations { get; set; } = new(StringComparer.Ordinal);
    /// <summary>When the device's <c>leave</c> was asked, or null.</summary>
    public DateTimeOffset? LeaveAsked { get; set; }
    /// <summary>The end of an ask that waits: 8 days after its first <c>find</c> that found the code.</summary>
    public DateTimeOffset? WaitUntil { get; set; }
    /// <summary>The key of the join half's state (32 lower-case hex characters), or null.</summary>
    public string? Lookup { get; set; }
    /// <summary>The step inside <see cref="SharedLinkPhase.Waiting"/>.</summary>
    public SharedLinkStep? Step { get; set; }
    /// <summary>True once the hub answered <c>accept</c> with <c>{"ok":true,"state":"waiting"}</c>: the number's page shows.</summary>
    public bool AcceptAnswered { get; set; }
    /// <summary>The end of the check: the first <c>active</c> answer's time plus its <c>check_left</c>.</summary>
    public DateTimeOffset? CheckUntil { get; set; }
    /// <summary>Why the device left, for an end that it decided itself after <c>accept</c>; null for the bin.</summary>
    public SharedLinkCause? LeaveWhy { get; set; }
    /// <summary>The offer's role of a role's code, or null.</summary>
    public string? Role { get; set; }
    /// <summary>The offer's person of a person's code and of a device code, or null.</summary>
    public string? Person { get; set; }
    /// <summary>The agents that the offer's code reaches, for the join page.</summary>
    public List<SharedLinkJoinAgent> JoinAgents { get; set; } = [];
    /// <summary>The offer's <c>for</c>: a device code's page is section 9's.</summary>
    public SharedLinkPurpose? Kind { get; set; }
    /// <summary>When the person pressed Leave of the whole company (<c>leave_person</c>), or null.</summary>
    public DateTimeOffset? CompanyLeaveAsked { get; set; }
    /// <summary>True when that Leave got no answer within 120 seconds, or a refusal, and became this device's own
    /// <c>leave</c>: the company stays on the person's other devices and chat apps, and the page says so.</summary>
    public bool LeftAlone { get; set; }

    /// <summary>A copy that shares nothing that the engine changes.</summary>
    public SharedLink Clone() => new(Id, Phase, Made)
    {
        From = From, First = First, Db = Db, Fleet = Fleet, Agents = [.. Agents], Count = Count, Company = Company, Logo = Logo,
        Logo128 = Logo128, Jobs = Jobs is null ? null : [.. Jobs],
        Conversations = Conversations.ToDictionary(pair => pair.Key, pair => pair.Value.Clone(), StringComparer.Ordinal),
        LeaveAsked = LeaveAsked, WaitUntil = WaitUntil, Lookup = Lookup, Step = Step, AcceptAnswered = AcceptAnswered,
        CheckUntil = CheckUntil, LeaveWhy = LeaveWhy, Role = Role, Person = Person, JoinAgents = [.. JoinAgents], Kind = Kind,
        CompanyLeaveAsked = CompanyLeaveAsked, LeftAlone = LeftAlone,
    };
}

/// <summary>**The secrets of one link**, kept in one item of the secret box: <c>K</c>, the salt of its keys (the join's
/// <c>ts</c>) and the device's public key; and, until the check is right (5b), <c>r_d</c> and the count of wrong values.
/// Each wrong value is one write of this item, so the count lives through a start of the app. Its text names no secret.</summary>
public sealed class SharedLinkSecrets(byte[] inv, byte[] k, byte[] deviceKey, byte[]? rD = null, int wrong = 0, bool @checked = false)
{
    private SharedLinkKeys? keys;

    public byte[] Inv { get; } = inv;
    public byte[] K { get; } = k;
    public byte[] DeviceKey { get; } = deviceKey;
    /// <summary><c>r_d</c>, the device's random value of the join: null once the check is right.</summary>
    public byte[]? RD { get; set; } = rD;
    /// <summary>The wrong values of the check that the person typed.</summary>
    public int Wrong { get; set; } = wrong;
    /// <summary>True once the person typed the right digits, written in the same write as <c>r_d</c>'s end: a link whose
    /// file still says checking (the app stopped before the file's write) is active with this mark.</summary>
    public bool Checked { get; set; } = @checked;

    public SharedLinkKeys Keys => keys ??= SharedLinkWire.LinkKeys(Inv, K);

    public SharedLinkSecrets Clone() => new(Inv, K, DeviceKey, RD, Wrong, Checked);

    /// <summary>True for the same values.</summary>
    public bool SameAs(SharedLinkSecrets other) =>
        Inv.AsSpan().SequenceEqual(other.Inv) && K.AsSpan().SequenceEqual(other.K) && DeviceKey.AsSpan().SequenceEqual(other.DeviceKey) &&
        (RD is null ? other.RD is null : other.RD is not null && RD.AsSpan().SequenceEqual(other.RD)) && Wrong == other.Wrong && Checked == other.Checked;

    public override string ToString() => $"SharedLinkSecrets(rD: {(RD is null ? "none" : "kept")}, wrong: {Wrong}, checked: {Checked})";
}

/// <summary>**The seam of the join** (a-join-wire.md 10b, point 2): what a device holds once it took an offer, which
/// <see cref="SharedLinksStore"/> adopts. Its text names no secret.</summary>
public sealed class SharedLinkJoin(byte[] inv, byte[] k, byte[] deviceKey, byte[] rD, string from, DateTimeOffset firstFind)
{
    /// <summary>Days that an ask waits at most after its first <c>find</c> that found the code.</summary>
    public static readonly TimeSpan WaitDays = TimeSpan.FromDays(8);

    /// <summary>The salt of the link's keys: the join's <c>ts</c>.</summary>
    public byte[] Inv { get; } = inv;
    public byte[] K { get; } = k;
    public byte[] DeviceKey { get; } = deviceKey;
    /// <summary><c>r_d</c>: kept with the link's secrets until the check is right.</summary>
    public byte[] RD { get; } = rD;
    public string From { get; } = from;
    /// <summary>The time of the ask's first <c>find</c> that found the code: its wait ends 8 days later.</summary>
    public DateTimeOffset FirstFind { get; } = firstFind;
    public SharedAgentName? First { get; init; }
    public string? Lookup { get; init; }
    /// <summary>The company of the offer, as the device read it before the press of Join: the waiting row's name and tile,
    /// which nothing that comes after the press changes.</summary>
    public SharedLinkCompany? Company { get; init; }
    public string? Role { get; init; }
    public string? Person { get; init; }
    public IReadOnlyList<SharedLinkJoinAgent> Agents { get; init; } = [];
    public string? Fleet { get; init; }
    public SharedLinkPurpose? Kind { get; init; }

    /// <summary>The join of an offer that the device took (<see cref="SharedLinkOffer"/>, which checked each text).</summary>
    public static SharedLinkJoin Of(SharedLinkOffer offer, byte[] ts, byte[] k, byte[] deviceKey, byte[] rD, DateTimeOffset firstFind, string? lookup) =>
        new(ts, k, deviceKey, rD, offer.From, firstFind)
        {
            First = offer.Agents.FirstOrDefault()?.Words, Lookup = lookup, Company = offer.Company, Role = offer.Role, Person = offer.Person,
            Agents = offer.Agents, Fleet = offer.Fleet, Kind = offer.Purpose,
        };

    /// <summary>True for keys and <c>r_d</c> of 32 bytes, a <c>lookup</c> of its form, and texts by the rules of the page.</summary>
    internal bool Valid =>
        Inv.Length == 32 && K.Length == 32 && DeviceKey.Length == 32 && RD.Length == 32 && SharedLinkNames.Ok(From) &&
        (First is null || SharedLinkNames.Ok(First.Name) && SharedLinkNames.RoleOk(First.Role)) &&
        (Lookup is null || SharedLinkWire.IsBox(Lookup)) &&
        (Company is null || (Company.Name is null || SharedLinkOffer.PageName(Company.Name)) &&
            (Company.Logo is null || SharedLinkCompany.LogoValue(Company.Logo) is not null) &&
            (Company.Logo128 is null || SharedLinkCompany.LogoValue(Company.Logo128) is not null)) &&
        (Role is null || SharedLinkOffer.PageName(Role)) && (Person is null || SharedLinkOffer.PageName(Person)) &&
        Agents.Count <= SharedLinkOffer.AgentsMost &&
        Agents.All(agent => SharedLinkOffer.PageName(agent.Words.Name) && SharedLinkNames.RoleOk(agent.Words.Role) &&
                            SharedLinkNames.PageText(agent.Words.Role)) &&
        (Fleet is null || SharedLinkWire.FleetId(Fleet) is not null);

    public override string ToString() => $"SharedLinkJoin(lookup: {Lookup ?? "none"}, agents: {Agents.Count})";
}

/// <summary>One put that the engine wants: sealed bytes for a box. <c>What</c> is the request's id, so that a newer copy of
/// the same request takes its place in the line.</summary>
public sealed record SharedLinkPut(string Box, byte[] Data, string What);

/// <summary>A logo's PNG that an answer gave and the store has not kept yet: of 64 pixels, or the large one of 128.</summary>
public sealed record SharedLinkLogo(string Value, byte[] Png, bool Large);

/// <summary>An ask of the device code that the engine follows (<c>device_asks</c>, and the <c>asks</c> of
/// <c>device_state</c>): its id, its kind, and the wrong numbers typed for it (<c>device_state</c> says them).</summary>
public sealed record SharedDeviceAsk(string Ask, string? Kind, int Wrong = 0);

/// <summary>Another device of the person (<c>device_added</c>): its <c>ref</c> and its kind.</summary>
public sealed record SharedDeviceAdded(string Ref, string? Kind);

/// <summary>**A person's devices, as this link's answers and events say them** (a-join-wire.md section 9), for the Add
/// device page: the code that the engine follows, its letters and end while it is open, its asks, the end of the code
/// that it followed last, the 4 digits that a right number gave, and the person's other devices that joined. In memory
/// only: the page asks <c>device_state</c> at its open.</summary>
public sealed record SharedLinkDevices
{
    /// <summary>The <c>code_id</c> of the device code that the engine follows, or null.</summary>
    public string? Code { get; init; }
    /// <summary>The code's 8 letters while it is open (<c>device_state</c>'s <c>code</c>), or null.</summary>
    public string? Letters { get; init; }
    /// <summary>The end of those letters, in the hub's seconds, or null.</summary>
    public long? Until { get; init; }
    public IReadOnlyList<SharedDeviceAsk> Asks { get; init; } = [];
    /// <summary>The <c>why</c> of the end of the code followed last: <c>time</c>, <c>done</c>, <c>wrong</c> or <c>ended</c>.</summary>
    public string? Ended { get; init; }
    /// <summary>The 4 digits of the check for the new device, from the answer of a right <c>device_join</c>.</summary>
    public string? Confirm { get; init; }
    /// <summary>The code of the last refused <c>device_join</c> (<c>wrong</c>, <c>again</c>, <c>unknown</c>), or null.</summary>
    public string? JoinRefused { get; init; }
    public IReadOnlyList<SharedDeviceAdded> Added { get; init; } = [];

    /// <summary>A text that names neither the code's letters nor the 4 digits: a log line can hold it.</summary>
    public override string ToString() =>
        $"SharedLinkDevices(code: {Code ?? "none"}, letters: {(Letters is null ? "none" : "kept")}, asks: {Asks.Count}, ended: {Ended ?? "none"}, " +
        $"confirm: {(Confirm is null ? "none" : "kept")}, joinRefused: {JoinRefused ?? "none"}, added: {Added.Count})";
}

/// <summary>What <see cref="SharedLinkEngine.Send"/> did with a member's text: it waits as the outgoing message of
/// <c>Id</c>, or it was refused in the app with <c>Code</c> (<c>not_text</c>, <c>too_long</c>, <c>unknown</c>).</summary>
public readonly record struct SharedSendStart(string? Id, string? Code)
{
    public bool Sent => Id is not null;
}

/// <summary>What a typed value of the check did.</summary>
public enum SharedLinkCheckKind
{
    /// <summary>The digits are right: the link is active.</summary>
    Right,
    /// <summary>A wrong value; <see cref="SharedLinkCheck.Left"/> more can be typed.</summary>
    Wrong,
    /// <summary>The third wrong value: the device sends <c>leave</c> with the cause <c>wrong</c>.</summary>
    Third,
    /// <summary>A value that is not 4 ASCII digits: it counts nothing.</summary>
    NotTheForm,
}

/// <summary>The result of <see cref="SharedLinkEngine.Confirm"/>.</summary>
public readonly record struct SharedLinkCheck(SharedLinkCheckKind Kind, int Left = 0);

/// <summary>**The member's side of one link.** Not thread-safe: the store holds each engine under its lock.</summary>
public sealed class SharedLinkEngine
{
    /// <summary>Seconds before a request with no answer goes again: 5, then 10, 20, 40, and then each 60.</summary>
    public static readonly IReadOnlyList<TimeSpan> Waits =
        [TimeSpan.FromSeconds(5), TimeSpan.FromSeconds(10), TimeSpan.FromSeconds(20), TimeSpan.FromSeconds(40), TimeSpan.FromSeconds(60)];
    /// <summary><c>list</c> requests in a row with no answer before the link "Does not answer" (D7).</summary>
    public const int SilentLists = 6;
    /// <summary><c>closed</c> for the link's box this long before it "Does not answer" (D7).</summary>
    public static readonly TimeSpan SilentClosed = TimeSpan.FromSeconds(180);
    /// <summary>Between two <c>list</c> while the device's ask waits.</summary>
    public static readonly TimeSpan AskEvery = TimeSpan.FromSeconds(5);
    /// <summary>Before a <c>slow</c> message goes again, with its id and its count.</summary>
    public static readonly TimeSpan SlowWait = TimeSpan.FromSeconds(60);
    /// <summary>Between two puts of one link at least (D73 c: about one put each second).</summary>
    public static readonly TimeSpan PutGap = TimeSpan.FromSeconds(1);
    /// <summary>How long a request of <see cref="Ask"/> is sent again at most: within the 600 seconds of an op's <c>at</c>
    /// window, and never for ever, as an op that the hub does not repeat by its id would act twice.</summary>
    public static readonly TimeSpan AskWithin = TimeSpan.FromSeconds(600);
    /// <summary>Between two <c>list</c> that news of an agent that <c>list</c> does not name asks at most.</summary>
    public static readonly TimeSpan UnknownNewsEvery = TimeSpan.FromSeconds(60);
    /// <summary>A pending <c>leave</c> goes at the pace of a request for its first hour, then once an hour.</summary>
    public static readonly TimeSpan LeaveHourly = TimeSpan.FromHours(1);
    /// <summary>A link that leaves is left this long after the press.</summary>
    public static readonly TimeSpan LeaveDays = TimeSpan.FromDays(30);
    /// <summary>How long the id of a dropped message is kept: its put can wait 120 s in the mailbox, its answer 120 more.</summary>
    public static readonly TimeSpan DroppedKeep = TimeSpan.FromSeconds(240);
    /// <summary>How long the Leave of the whole company waits for its answer before it becomes this device's own
    /// <c>leave</c> (B9 10.21, point 1: the mailbox's 120 seconds).</summary>
    public static readonly TimeSpan CompanyLeaveWait = TimeSpan.FromSeconds(120);
    /// <summary>Agents of <c>list</c> at most.</summary>
    public const int AgentsMost = 16;
    /// <summary>The PNG of a company's 64-pixel logo: bytes at most (D87 f).</summary>
    public const int LogoBytes = 12288;
    /// <summary>The PNG of a company's 128-pixel logo: bytes at most (D149).</summary>
    public const int Logo128Bytes = 14336;
    /// <summary>Pixels of a side of a logo's PNG at most.</summary>
    public const int LogoSide = 128;
    /// <summary>Seconds that the check lives at most after the let-in (5b).</summary>
    public const int CheckLife = 604_800;
    /// <summary>Wrong values of the check at most: the third ends the try.</summary>
    public const int CheckTries = 3;
    /// <summary>The chat apps that Connect offers at the launch: WhatsApp and Telegram, and no Discord (B9 10.21, point 2).</summary>
    public static readonly IReadOnlyList<string> ConnectApps = ["whatsapp", "telegram"];

    private static readonly HashSet<string> OwnOps = ["list", "read", "send", "work", "leave", "logo", "accept", "leave_person"];
    private static readonly HashSet<string> DeviceOps = ["device_code", "device_state"];
    private static readonly HashSet<string> DeviceEvents = ["device_asks", "device_ended", "device_added"];
    private static readonly HashSet<string> DeviceKinds = ["mac", "iphone", "pc", "android"];
    private static readonly HashSet<string> DeviceEnds = ["time", "done", "wrong", "ended"];

    private enum Op { List, Work, Leave, Read, Send, Logo, Logo128, Accept, CompanyLeave, Other }

    private sealed class Pending(string id, Op op, string? arg, string json, DateTimeOffset next)
    {
        public string Id { get; } = id;
        public Op Op { get; } = op;
        /// <summary>The agent of a read or a send, the value of a logo, or the op of another request.</summary>
        public string? Arg { get; } = arg;
        public string Json { get; } = json;
        public int Sends { get; set; }
        public DateTimeOffset Next { get; set; } = next;
        /// <summary>No send after this time, or null.</summary>
        public DateTimeOffset? Until { get; init; }
        /// <summary>A message that waits for the final answer of the one before it (one send of a link at a time).</summary>
        public bool Held { get; set; }
        /// <summary>The id under which its answer is kept: the first request's, for the one request again after a
        /// <c>late</c>, so the page sees only the answer of the two that counts.</summary>
        public string AnswerId { get; init; } = id;
        /// <summary>The device's time that the request says (<c>at</c>), for the one request again after a <c>late</c>.</summary>
        public long? At { get; init; }
        /// <summary>The fields of a request of <see cref="Ask"/> after its id and op.</summary>
        public IReadOnlyList<(string Key, SharedLinkJson Value)> Fields { get; init; } = [];
        /// <summary>The request again after a <c>late</c>: a second <c>late</c> is its answer.</summary>
        public bool Again { get; init; }
    }

    private readonly List<Pending> pending = [];
    private readonly List<SharedLinkPut> line = [];
    private readonly Dictionary<string, long> news = new(StringComparer.Ordinal);
    private readonly Dictionary<string, (string Agent, DateTimeOffset Until)> dropped = new(StringComparer.Ordinal);
    private readonly Dictionary<string, SharedLinkMessage> answers = new(StringComparer.Ordinal);
    private readonly HashSet<string> givenUp = new(StringComparer.Ordinal);
    private readonly Dictionary<string, int> deviceOrder = new(StringComparer.Ordinal);
    private readonly List<SharedLinkLogo> logos = [];
    private readonly Func<string> newId;
    private DateTimeOffset? lastPut, listNext, closedSince, unknownNewsList;
    private int unansweredLists, deviceAsked, deviceFollowed;
    private bool workAgain, workUnknown, logoUnknown, logo128Unknown;

    private SharedLinkEngine(SharedLink link, SharedLinkSecrets secrets, Func<string>? newId)
    {
        Link = link;
        Secrets = secrets;
        this.newId = newId ?? (() => Guid.NewGuid().ToString("D"));
    }

    /// <summary>A new link for an ask that the join made: it waits in the step offered; null for keys or texts that are
    /// not of the contract.</summary>
    public static SharedLinkEngine? Adopt(SharedLinkJoin join, DateTimeOffset now, Guid id, Func<string>? newId = null)
    {
        if (!join.Valid) return null;
        var link = new SharedLink(id, SharedLinkPhase.Waiting, now)
        {
            From = join.From, First = join.First, WaitUntil = join.FirstFind + SharedLinkJoin.WaitDays, Lookup = join.Lookup,
            Company = join.Company, Step = SharedLinkStep.Offered, Role = join.Role, Person = join.Person, JoinAgents = [.. join.Agents],
            Fleet = join.Fleet, Kind = join.Kind,
        };
        return new SharedLinkEngine(link, new SharedLinkSecrets(join.Inv, join.K, join.DeviceKey, join.RD), newId);
    }

    /// <summary>A link as the store kept it. A message that was in flight when the app stopped goes again at the first
    /// tick, with its id, count, seen and text: the hub keeps the first answer of an id, so a repeat stores nothing twice.</summary>
    public static SharedLinkEngine Kept(SharedLink link, SharedLinkSecrets secrets, Func<string>? newId = null)
    {
        var engine = new SharedLinkEngine(link, secrets, newId);
        if (link.Phase == SharedLinkPhase.Checking && secrets.Checked) // the right digits were kept, and the file's active was not
        {
            link.Phase = SharedLinkPhase.Active;
            link.CheckUntil = null;
        }
        if (link.Phase != SharedLinkPhase.Active) return engine;
        var inFlight = link.Conversations.SelectMany(pair => pair.Value.Outbox.Where(sent => sent.State == SharedOutgoingState.Sending)
                                                                    .Select(sent => (Agent: pair.Key, Sent: sent)))
                                         .OrderBy(one => one.Sent.Count);
        foreach (var (agent, sent) in inFlight)
        {
            var held = engine.pending.Any(request => request.Op == Op.Send);
            engine.pending.Add(new Pending(sent.Id, Op.Send, agent, SendJson(sent.Id, agent, sent.Count, sent.Seen, sent.Text),
                                           held ? DateTimeOffset.MaxValue : DateTimeOffset.MinValue) { Held = held });
        }
        // a Leave of the company that a stop of the app cut goes again at the first tick; its 120 seconds run from the
        // press, and Start ends it at once when they passed
        if (link.CompanyLeaveAsked is { } asked)
        {
            var id = engine.newId();
            engine.pending.Add(new Pending(id, Op.CompanyLeave, null, CompanyLeaveJson(id, asked.ToUnixTimeSeconds()), DateTimeOffset.MinValue)
            {
                Until = asked + CompanyLeaveWait, At = asked.ToUnixTimeSeconds(),
            });
        }
        return engine;
    }

    public SharedLink Link { get; }
    public SharedLinkSecrets Secrets { get; }
    /// <summary>True while the link does not answer (D7).</summary>
    public bool Silent { get; private set; }
    /// <summary>The answers of the requests of <see cref="Ask"/> and <see cref="AskWaiting"/>, by request id.</summary>
    public IReadOnlyDictionary<string, SharedLinkMessage> Answers => answers;
    /// <summary>The requests of <see cref="Ask"/> that got no answer within their time, and go no more.</summary>
    public IReadOnlySet<string> GivenUp => givenUp;
    /// <summary>What the answers and events of the person's devices said.</summary>
    public SharedLinkDevices Devices { get; private set; } = new();

    /// <summary>True while the link is over: nothing is read and nothing is sent.</summary>
    public bool Over => Link.Phase is SharedLinkPhase.Refused or SharedLinkPhase.Again or SharedLinkPhase.Ended or
        SharedLinkPhase.Failed or SharedLinkPhase.Left;

    /// <summary>True while the link has a row: not while it leaves or after it left.</summary>
    public bool Shown => Link.Phase is not (SharedLinkPhase.Leaving or SharedLinkPhase.Left);

    /// <summary>True where the engine may ask a logo and keep its picture: in the step offered (the join page's tile) and
    /// once the link is active. Not from the press of Join until the check is right: a false hub knows the check's
    /// digits from <c>accept</c> on, and could draw them into a picture.</summary>
    private bool TakesLogo => Link.Phase == SharedLinkPhase.Active || Link.Phase == SharedLinkPhase.Waiting && Link.Step != SharedLinkStep.Accepted;

    /// <summary>**The number of this ask**: its 10 digits once the hub answered <c>accept</c>; null before and in each
    /// other phase.</summary>
    public string? Number =>
        Link.Phase == SharedLinkPhase.Waiting && Link.AcceptAnswered && Secrets.RD is { } rD ? SharedLinkJoinDigits.Number(Secrets.Inv, Secrets.K, rD) : null;

    /// <summary>The boxes that the app reads for this link: <c>box_down</c>, while the link is not over.</summary>
    public IReadOnlySet<string> Boxes => Over ? new HashSet<string>() : new HashSet<string>(StringComparer.Ordinal) { Secrets.Keys.BoxDown };

    /// <summary>The logos' PNGs that answers gave and the store has not kept yet.</summary>
    public IReadOnlyList<SharedLinkLogo> LogosToKeep => logos;

    // ---------------------------------------------------------------- inputs

    /// <summary>At each start of the app and each time its wait connects (spec 6.2): <c>list</c>; in the step offered also
    /// the join page's logos; a link that leaves sends its <c>leave</c>; a link in checking sends nothing. A Leave of the
    /// company whose 120 seconds passed while the app was stopped is this device's own <c>leave</c> at once.</summary>
    public void Start(DateTimeOffset now)
    {
        if (CompanyLeaveOver(now)) LeaveAlone(now);
        if (Link.Phase is SharedLinkPhase.Waiting or SharedLinkPhase.Active) AskSimple(Op.List, now);
        if (Link.Phase == SharedLinkPhase.Waiting) AskLogos(now);
        if (Link.Phase == SharedLinkPhase.Leaving) AskSimple(Op.Leave, now);
    }

    /// <summary>A member's message to an agent of the link. It waits in the app until its answer.</summary>
    public SharedSendStart Send(string agent, string text, DateTimeOffset now)
    {
        if (Link.Phase != SharedLinkPhase.Active || Link.Agents.All(listed => listed.Agent != agent)) return new(null, "unknown");
        if (SharedLinkWire.TextProblem(text) is { } problem) return new(null, problem);
        var id = newId();
        var count = Link.Count + 1;
        var seen = Link.Conversations.TryGetValue(agent, out var known) ? known.Seen : 0;
        var json = SendJson(id, agent, count, seen, text);
        if (SharedLinkWire.SealedSize(json) > SharedLinkWire.SealedMost) return new(null, "too_long");
        Link.Count = count;
        Conversation(agent).Outbox.Add(new SharedOutgoing(id, count, seen, text, SharedOutgoingState.Sending));
        // one message of a link at a time: a later one goes when the one before has its final answer, else the hub can
        // store the later count first and refuse the earlier one with `order`
        if (pending.Any(request => request.Op == Op.Send))
            pending.Add(new Pending(id, Op.Send, agent, json, DateTimeOffset.MaxValue) { Held = true });
        else
            Request(new Pending(id, Op.Send, agent, json, now), now);
        return new(id, null);
    }

    /// <summary>The chat drew the conversation up to its newest message: the next send's <c>seen</c>, and no unread.</summary>
    public void Drew(string agent)
    {
        if (Link.Conversations.TryGetValue(agent, out var conversation)) conversation.Seen = conversation.Newest;
    }

    /// <summary>The member takes a message that did not go out of the chat.</summary>
    public void Drop(string agent, string message)
    {
        if (Link.Conversations.TryGetValue(agent, out var conversation))
            conversation.Outbox.RemoveAll(sent => sent.Id == message && sent.State != SharedOutgoingState.Sending);
    }

    /// <summary>**This device's <c>leave</c>** (the bin on "This PC"; Back on the join page; each end that the device
    /// decides itself after <c>accept</c>, with its cause): the link shows no row, keeps its secrets, and its
    /// <c>leave</c> goes at the pace of a request for an hour, then once an hour and at each start, until the hub answers
    /// it or says <c>ended</c>, <c>refused</c> or <c>again</c>; 30 days after the press the link is left. Each other
    /// request and each message in flight stop now.</summary>
    public void Leave(DateTimeOffset now, SharedLinkCause? why = null)
    {
        if (Link.Phase is not (SharedLinkPhase.Active or SharedLinkPhase.Waiting or SharedLinkPhase.Checking)) return;
        Link.Phase = SharedLinkPhase.Leaving;
        Link.LeaveAsked = now;
        Link.LeaveWhy = why;
        var leaves = pending.Where(request => request.Op == Op.Leave).Select(request => request.Id).ToHashSet(StringComparer.Ordinal);
        pending.RemoveAll(request => request.Op != Op.Leave);
        line.RemoveAll(put => !leaves.Contains(put.What));
        NotSent("unknown");
        news.Clear();
        dropped.Clear(); // a late answer of a dropped message would ask a `read`
        listNext = null;
        AskSimple(Op.Leave, now);
    }

    /// <summary>**Leave of the whole company** (a-join-wire.md section 9, <c>leave_person</c>; B9 10.21, point 1): the
    /// person leaves the company on each device and chat app. With no answer within 120 seconds, or a refusal (the hub
    /// answers <c>unknown</c> until it serves the op), it becomes this device's own <c>leave</c>, and
    /// <see cref="SharedLink.LeftAlone"/> says so, so the page tells the truth. A <c>late</c> (a wrong clock) goes again
    /// once with the hub's time. The request's id, or null outside the phase active or while one waits.</summary>
    public string? LeaveCompany(DateTimeOffset now)
    {
        if (Link.Phase != SharedLinkPhase.Active || Link.CompanyLeaveAsked is not null) return null;
        Link.CompanyLeaveAsked = now;
        var id = newId();
        Request(new Pending(id, Op.CompanyLeave, null, CompanyLeaveJson(id, now.ToUnixTimeSeconds()), now)
        {
            Until = now + CompanyLeaveWait, At = now.ToUnixTimeSeconds(),
        }, now);
        return id;
    }

    /// <summary>**A request of an op of an active link that the engine does not run itself** (the ops of section 9 and of
    /// a person's own handles): <c>{"id","op",…fields}</c>, sent and repeated as each request for at most
    /// <see cref="AskWithin"/>, with its answer in <see cref="Answers"/> under the id that this gives. Null while the link
    /// is not active, for one of the engine's own ops, and for a message too large to seal.</summary>
    public string? Ask(string op, IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now) => AskAt(op, fields, now, null);

    /// <summary>The request of an op, with the device's time <paramref name="at"/> that one of its fields says.</summary>
    private string? AskAt(string op, IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now, long? at)
    {
        if (Link.Phase != SharedLinkPhase.Active || OwnOps.Contains(op)) return null;
        var id = newId();
        var json = SharedLinkJson.Object([("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text(op)), .. fields]).Written;
        if (SharedLinkWire.SealedSize(json) > SharedLinkWire.SealedMost) return null;
        Request(new Pending(id, Op.Other, op, json, now) { Until = now + AskWithin, At = at, Fields = [.. fields] }, now);
        if (DeviceOps.Contains(op)) deviceOrder[id] = ++deviceAsked; // the order in which they went: the newest decides
        return id;
    }

    /// <summary>**Connect of a chat app** (B9 10.21, points 2 and 3): WhatsApp or Telegram only (no Discord at the launch),
    /// for an agent of the link, with the language of the app's own screens, <c>en</c> or <c>es</c>, in which the hub
    /// writes its chat sentences. Null for another app or agent.</summary>
    public string? Connect(string app, string agent, string language, DateTimeOffset now) =>
        ConnectApps.Contains(app) && Link.Agents.Any(listed => listed.Agent == agent)
            ? Ask("connect", [("app", SharedLinkJson.Text(app)), ("agent", SharedLinkJson.Text(agent)),
                              ("lang", SharedLinkJson.Text(language == "es" ? "es" : "en"))], now)
            : null;

    /// <summary>The person's own handles of each chat app in this company.</summary>
    public string? Handles(DateTimeOffset now) => Ask("handles", [], now);

    /// <summary>Removes the person's own handle of one chat app, for each of the person's agents in this company.</summary>
    public string? RemoveHandle(string app, DateTimeOffset now) =>
        ConnectApps.Contains(app) ? Ask("remove_handle", [("app", SharedLinkJson.Text(app))], now) : null;

    /// <summary>The person's devices (section 9's <c>devices</c>).</summary>
    public string? ListDevices(DateTimeOffset now) => Ask("devices", [], now);

    /// <summary>A new device code of the person, for Add device.</summary>
    public string? DeviceCode(DateTimeOffset now) => Ask("device_code", [], now);

    /// <summary>The state of the person's device code: its letters, its asks and its end; the truth after a start.</summary>
    public string? DeviceState(DateTimeOffset now) => Ask("device_state", [], now);

    /// <summary>The number that the new device shows, typed on this one: only a text of the number's form goes (else
    /// null, and it counts nothing); a right one answers the 4 digits of the new device's check.</summary>
    public string? DeviceJoin(string ask, string typed, DateTimeOffset now) =>
        SharedLinkNames.AgentOk(ask) && SharedLinkTyped.Number(typed) is { } number
            ? Ask("device_join", [("ask", SharedLinkJson.Text(ask)), ("number", SharedLinkJson.Text(number))], now)
            : null;

    /// <summary>Ends the person's device code and its asks.</summary>
    public string? DeviceCodeEnd(DateTimeOffset now) => Ask("device_code_end", [], now);

    /// <summary>Ends another device of the person, by its <c>ref</c>, with this device's time; a <c>late</c> (a wrong
    /// clock) goes again once with the time moved by the difference, and the request's id keeps the answer of that one.</summary>
    public string? DeviceRemove(string reference, DateTimeOffset now) =>
        SharedLinkWire.FleetId(reference) is { } found
            ? AskAt("device_remove", [("ref", SharedLinkJson.Text(found)), ("at", SharedLinkJson.Number(now.ToUnixTimeSeconds()))], now, now.ToUnixTimeSeconds())
            : null;

    /// <summary>**The op of an ask while its link waits** (10b, point 4): exactly <c>accept</c>, sent and repeated as each
    /// request, with its answer in <see cref="Answers"/>. The first send sets the step accepted, also when its answer is
    /// lost, and the logo requests of the join page stop: nothing of the other end shows after the press. Null for each
    /// other op, in each other phase, while an <c>accept</c> is pending, and once the hub answered one.</summary>
    public string? AskWaiting(string op, IReadOnlyList<(string Key, SharedLinkJson Value)> fields, DateTimeOffset now)
    {
        if (op != "accept" || Link.Phase != SharedLinkPhase.Waiting || Link.AcceptAnswered || pending.Any(request => request.Op == Op.Accept))
            return null;
        var id = newId();
        var json = SharedLinkJson.Object([("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text(op)), .. fields]).Written;
        if (SharedLinkWire.SealedSize(json) > SharedLinkWire.SealedMost) return null;
        if (Link.Step != SharedLinkStep.Accepted)
        {
            Link.Step = SharedLinkStep.Accepted;
            var asked = pending.Where(request => request.Op is Op.Logo or Op.Logo128).Select(request => request.Id).ToHashSet(StringComparer.Ordinal);
            pending.RemoveAll(request => asked.Contains(request.Id));
            line.RemoveAll(put => asked.Contains(put.What));
        }
        Request(new Pending(id, Op.Accept, null, json, now), now);
        return id;
    }

    /// <summary>**The check** (5b, 10b point 7): the typed value, in the form of a check's digits, against the 4 digits of
    /// <c>HKDF(salt=ts, ikm=K, info=T2 ‖ "confirm" ‖ r_d, 4)</c> mod 10,000, in constant time and with no call. Right:
    /// the link is active, <c>r_d</c>, the count and the check's end go, and the engine starts. Wrong: the count goes up
    /// in the secrets (the store writes them); the third wrong value leaves with the cause wrong. Null outside checking.</summary>
    public SharedLinkCheck? Confirm(string typed, DateTimeOffset now)
    {
        if (Link.Phase != SharedLinkPhase.Checking || Secrets.RD is not { } rD || Secrets.Wrong >= CheckTries) return null;
        if (SharedLinkTyped.Check(typed) is not { } digits) return new SharedLinkCheck(SharedLinkCheckKind.NotTheForm);
        if (SharedLinkJoinDigits.CheckMatches(digits, Secrets.Inv, Secrets.K, rD))
        {
            Link.Phase = SharedLinkPhase.Active;
            Link.CheckUntil = null;
            CryptographicOperations.ZeroMemory(rD); // r_d gives the number and the check: no copy of it stays in memory
            Secrets.RD = null;
            Secrets.Wrong = 0;
            Secrets.Checked = true;
            Start(now);
            return new SharedLinkCheck(SharedLinkCheckKind.Right);
        }
        Secrets.Wrong++;
        if (Secrets.Wrong >= CheckTries)
        {
            Leave(now, SharedLinkCause.Wrong);
            return new SharedLinkCheck(SharedLinkCheckKind.Third);
        }
        return new SharedLinkCheck(SharedLinkCheckKind.Wrong, CheckTries - Secrets.Wrong);
    }

    /// <summary>The mailbox said <c>closed</c> for this link's box since <paramref name="since"/>, or null when it holds
    /// the box again. A box that comes back is a wait that connects: <c>list</c> again.</summary>
    public void Closed(DateTimeOffset? since, DateTimeOffset now)
    {
        var back = closedSince is not null && since is null;
        closedSince = since;
        if (back) Start(now);
        SettleSilence(now);
    }

    /// <summary>**The time passes**: the requests with no answer go again, and the ends by time (10b, points 7 and 8): a
    /// link that leaves is left 30 days after its press; a wait past <see cref="SharedLink.WaitUntil"/> is failed in the
    /// step offered and owes a <c>leave</c> in the step accepted; a check past its end, or with three wrong values, owes
    /// a <c>leave</c> too; a Leave of the company with no answer in 120 seconds becomes this device's own.</summary>
    public void Tick(DateTimeOffset now)
    {
        if (Link.Phase == SharedLinkPhase.Leaving && Link.LeaveAsked is { } asked && now - asked >= LeaveDays)
        {
            End(SharedLinkPhase.Left);
            return;
        }
        if (Link.Phase == SharedLinkPhase.Waiting && Link.WaitUntil is { } until && until <= now)
        {
            if (Link.Step != SharedLinkStep.Accepted)
            {
                End(SharedLinkPhase.Failed);
                return;
            }
            Leave(now, SharedLinkCause.Time);
        }
        if (Link.Phase == SharedLinkPhase.Checking)
        {
            if (Secrets.Wrong >= CheckTries) Leave(now, SharedLinkCause.Wrong);
            else if (Link.CheckUntil is not { } end || end <= now) Leave(now, SharedLinkCause.Time);
        }
        if (CompanyLeaveOver(now)) LeaveAlone(now);
        foreach (var gone in dropped.Where(pair => pair.Value.Until <= now).Select(pair => pair.Key).ToList()) dropped.Remove(gone);
        var ending = pending.Where(request => request.Until <= now).Select(request => request.Id).ToHashSet(StringComparer.Ordinal);
        if (ending.Count > 0) // given up: its request goes no more, also a copy that waits in the line
        {
            givenUp.UnionWith(pending.Where(request => ending.Contains(request.Id)).Select(request => request.AnswerId));
            pending.RemoveAll(request => ending.Contains(request.Id));
            line.RemoveAll(put => ending.Contains(put.What));
            foreach (var id in ending) deviceOrder.Remove(id);
        }
        if (Link.Phase == SharedLinkPhase.Waiting && listNext is { } next && next <= now && pending.All(request => request.Op != Op.List))
        {
            listNext = null;
            AskSimple(Op.List, now);
        }
        for (var i = 0; i < pending.Count; i++)
        {
            if (pending[i].Next > now || pending[i].Held) continue;
            if (pending[i].Op == Op.List) unansweredLists++; // its wait passed with no answer
            Repeat(pending[i], now);
        }
        SettleSilence(now);
    }

    /// <summary>The next time that <see cref="Tick"/> or <see cref="TakePut"/> has work, for the store's timer.</summary>
    public DateTimeOffset? NextDue
    {
        get
        {
            var times = pending.Where(request => !request.Held).Select(request => request.Next).ToList();
            times.AddRange(pending.Select(request => request.Until).OfType<DateTimeOffset>());
            if (Link.Phase == SharedLinkPhase.Waiting && listNext is { } next) times.Add(next);
            if (Link.Phase == SharedLinkPhase.Waiting && Link.WaitUntil is { } wait) times.Add(wait);
            if (Link.Phase == SharedLinkPhase.Checking && Link.CheckUntil is { } check) times.Add(check);
            if (Link.Phase == SharedLinkPhase.Active && Link.CompanyLeaveAsked is { } company) times.Add(company + CompanyLeaveWait);
            if (Link.Phase == SharedLinkPhase.Leaving && Link.LeaveAsked is { } asked) times.Add(asked + LeaveDays);
            if (line.Count > 0 && lastPut is { } last) times.Add(last + PutGap);
            return times.Count > 0 ? times.Min() : null;
        }
    }

    /// <summary>The next put of this link, at most one each <see cref="PutGap"/> (D73 c).</summary>
    public SharedLinkPut? TakePut(DateTimeOffset now)
    {
        if (line.Count == 0 || lastPut is { } last && now - last < PutGap) return null;
        lastPut = now;
        var put = line[0];
        line.RemoveAt(0);
        return put;
    }

    /// <summary>**One message of the link's <c>box_down</c>**: <c>k_down</c> first, then <c>k_end</c> (spec 3.5). The ends
    /// of <c>k_end</c>: <c>refused</c> and <c>again</c> end a wait, <c>ended</c> ends a link, and each of the three ends a
    /// <c>leave</c> that is on its way (10b, point 8).</summary>
    public void Received(byte[] data, DateTimeOffset now)
    {
        var keys = Secrets.Keys;
        if (SharedLinkWire.Open(keys.Down, data) is { } message)
        {
            Answered(message, now);
            return;
        }
        if (SharedLinkWire.Open(keys.End, data) is not { } end) return;
        switch (end.Text("state"))
        {
            case "refused" or "again" or "ended" when Link.Phase == SharedLinkPhase.Leaving:
                End(SharedLinkPhase.Left);
                break;
            case "refused" when Link.Phase == SharedLinkPhase.Waiting:
                End(SharedLinkPhase.Refused);
                break;
            case "again" when Link.Phase == SharedLinkPhase.Waiting:
                End(SharedLinkPhase.Again);
                break;
            case "ended" when !Over:
                // with a Leave of the company asked, the end is that Leave's: the link goes whole, with no "No longer shared"
                End(Link.Phase != SharedLinkPhase.Active ? SharedLinkPhase.Failed
                    : Link.CompanyLeaveAsked is null ? SharedLinkPhase.Ended : SharedLinkPhase.Left);
                break;
        }
    }

    /// <summary>The store kept the PNG of a logo (or took the kept one away, with null).</summary>
    public void KeptLogo(string? value, bool large)
    {
        if (large) Link.Logo128 = value;
        else Link.Logo = value;
        logos.RemoveAll(logo => logo.Large == large);
    }

    // ---------------------------------------------------------------- requests (3.5, 3.6)

    internal static string SendJson(string id, string agent, long count, long seen, string text) =>
        SharedLinkJson.Object([("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text("send")), ("agent", SharedLinkJson.Text(agent)),
                               ("count", SharedLinkJson.Number(count)), ("seen", SharedLinkJson.Number(seen)), ("text", SharedLinkJson.Text(text))]).Written;

    private void AskSimple(Op op, DateTimeOffset now)
    {
        if (pending.Any(request => request.Op == op)) return;
        var id = newId();
        Request(new Pending(id, op, null, SimpleJson(op, id), now), now);
    }

    private string SimpleJson(Op op, string id)
    {
        var name = op switch { Op.List => "list", Op.Work => "work", _ => "leave" };
        List<(string, SharedLinkJson)> fields = [("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text(name))];
        // the leave of an end that the device decided itself says why (9b); the bin's has none
        if (op == Op.Leave && Link.LeaveWhy is { } why) fields.Add(("why", SharedLinkJson.Text(why == SharedLinkCause.Wrong ? "wrong" : "time")));
        return SharedLinkJson.Object(fields).Written;
    }

    /// <summary>A <c>leave</c> that the hub answered with no end (a refusal): it goes on as a new request at the pace that
    /// it had, until an answer ends it or its 30 days pass, as the hub gives each request id its first answer only.</summary>
    private void LeaveAgain(Pending answered)
    {
        if (pending.Any(request => request.Op == Op.Leave)) return;
        var id = newId();
        pending.Add(new Pending(id, Op.Leave, null, SimpleJson(Op.Leave, id), answered.Next) { Sends = answered.Sends });
    }

    private void Read(string agent, DateTimeOffset now)
    {
        if (pending.Any(request => request.Op == Op.Read && request.Arg == agent)) return;
        var id = newId();
        var after = Link.Conversations.TryGetValue(agent, out var conversation) ? conversation.ReadFrom : 0;
        var json = SharedLinkJson.Object([("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text("read")), ("agent", SharedLinkJson.Text(agent)),
                                          ("after", SharedLinkJson.Number(after))]).Written;
        Request(new Pending(id, Op.Read, agent, json, now), now);
    }

    /// <summary>The logos of the company that the store does not keep: the 64-pixel one, and the large one with
    /// <c>size</c> 128, whose answer must say that size (a hub of before gives the small one to any request).</summary>
    private void AskLogos(DateTimeOffset now)
    {
        if (Link.Company?.Logo is { } logo && logo != Link.Logo) AskLogo(logo, false, now);
        if (Link.Company?.Logo128 is { } large && large != Link.Logo128) AskLogo(large, true, now);
    }

    private void AskLogo(string value, bool large, DateTimeOffset now)
    {
        var op = large ? Op.Logo128 : Op.Logo;
        if (!TakesLogo || (large ? logo128Unknown : logoUnknown) || pending.Any(request => request.Op == op)) return;
        var id = newId();
        List<(string, SharedLinkJson)> fields = [("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text("logo")), ("logo", SharedLinkJson.Text(value))];
        if (large) fields.Add(("size", SharedLinkJson.Number(128)));
        Request(new Pending(id, op, value, SharedLinkJson.Object(fields).Written, now), now);
    }

    private static string CompanyLeaveJson(string id, long at) =>
        SharedLinkJson.Object([("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text("leave_person")), ("at", SharedLinkJson.Number(at))]).Written;

    /// <summary>True when the Leave of the company is past its 120 seconds with no end: also with no request in memory,
    /// as after a start of the app.</summary>
    private bool CompanyLeaveOver(DateTimeOffset now) =>
        Link.Phase == SharedLinkPhase.Active && Link.CompanyLeaveAsked is { } asked && now - asked >= CompanyLeaveWait;

    /// <summary>The Leave of the company became this device's own <c>leave</c>.</summary>
    private void LeaveAlone(DateTimeOffset now)
    {
        Link.LeftAlone = true;
        Leave(now);
    }

    /// <summary>**A <c>late</c> of a request that carries the device's time** (section 9: <c>device_remove</c>,
    /// <c>leave_person</c>): a wrong clock. The request goes once more, as a new request with its <c>at</c> moved by the
    /// difference to the hub's <c>now</c>, only within its first wait (so a held one is not sent again later), and its
    /// answer is kept under the first id, so the page shows nothing new. False when this answer is the one that counts.</summary>
    private bool LateAgain(Pending request, SharedLinkMessage message, DateTimeOffset now)
    {
        if (request.At is not { } at || request.Again || message.Text("code") != "late" || message.Whole("now") is not { } hubNow ||
            request.Until is not { } until || until <= now)
            return false;
        var moved = at + (hubNow - now.ToUnixTimeSeconds());
        var id = newId();
        List<(string Key, SharedLinkJson Value)> fields =
            [.. request.Fields.Select(field => field.Key == "at" ? (Key: field.Key, Value: SharedLinkJson.Number(moved)) : field)];
        var json = request.Op == Op.CompanyLeave ? CompanyLeaveJson(id, moved)
            : SharedLinkJson.Object([("id", SharedLinkJson.Text(id)), ("op", SharedLinkJson.Text(request.Arg!)), .. fields]).Written;
        Request(new Pending(id, request.Op, request.Arg, json, now) { Until = until, AnswerId = request.AnswerId, At = moved, Fields = fields, Again = true }, now);
        return true;
    }

    private void Request(Pending request, DateTimeOffset now)
    {
        pending.Add(request);
        Repeat(request, now);
    }

    /// <summary>A request goes (again) with its id and its JSON, **sealed with a new nonce**, so that the hub, which drops
    /// a copy of the same bytes, opens it and gives its first answer again (the 27 November fix of REPLAY_KEEP).</summary>
    private void Repeat(Pending request, DateTimeOffset now)
    {
        var keys = Secrets.Keys;
        Enqueue(keys.BoxUp, keys.Up, request.Json, request.Id);
        // while the device joins, `list` goes each 5 seconds; a pending leave after its first hour once an hour; else the
        // waits of a repeat
        var joining = Link.Phase == SharedLinkPhase.Waiting && request.Op == Op.List;
        var hourly = Link.Phase == SharedLinkPhase.Leaving && Link.LeaveAsked is { } asked && now - asked >= LeaveHourly;
        request.Next = now + (joining ? AskEvery : hourly ? LeaveHourly : Waits[Math.Min(request.Sends, Waits.Count - 1)]);
        request.Sends++;
    }

    private void Enqueue(string box, byte[] key, string json, string what)
    {
        byte[] data;
        try
        {
            data = SharedLinkWire.Seal(key, json);
        }
        catch (SharedLinkTooLargeException)
        {
            return;
        }
        line.RemoveAll(put => put.What == what);
        line.Add(new SharedLinkPut(box, data, what));
    }

    // ---------------------------------------------------------------- answers

    private void Answered(SharedLinkMessage message, DateTimeOffset now)
    {
        if (message.Text("ev") is { } ev)
        {
            Heard(ev, message, now);
            return;
        }
        if (message.Text("id") is not { } id) return;
        var index = pending.FindIndex(request => request.Id == id);
        if (index < 0)
        {
            // a message that a new generation dropped while its put was on its way: the restored hub stored it, so it
            // leaves the outbox and `read` brings its row; any other answer leaves its "Not sent". Only an active link
            // reads it: one that leaves or is over asks nothing more.
            if (Link.Phase == SharedLinkPhase.Active && dropped.Remove(id, out var drop) && drop.Until > now && message.Flag("ok") == true)
                SendAnswer(drop.Agent, id, message, now);
            return;
        }
        var request = pending[index];
        pending.RemoveAt(index);
        line.RemoveAll(put => put.What == id); // a copy that a repeat queued goes no more
        Silent = false;
        unansweredLists = 0;
        switch (request.Op)
        {
            case Op.List:
                Listed(message, now);
                break;
            case Op.Read:
                ReadAnswer(request.Arg!, message, now);
                break;
            case Op.Send:
                SendAnswer(request.Arg!, id, message, now);
                ReleaseNextSend(now);
                break;
            case Op.Work:
                WorkAnswer(message, now);
                break;
            case Op.Leave:
                if (message.Text("state") == "ended") End(SharedLinkPhase.Left);
                else if (Link.Phase == SharedLinkPhase.Leaving) LeaveAgain(request);
                break;
            case Op.Logo:
            case Op.Logo128:
                LogoAnswer(request.Arg!, request.Op == Op.Logo128, message);
                break;
            case Op.Accept:
                answers[id] = message;
                if (Link.Phase == SharedLinkPhase.Waiting && message.Flag("ok") == true && message.Text("state") == "waiting") Link.AcceptAnswered = true;
                break;
            case Op.CompanyLeave:
                CompanyLeaveAnswer(request, message, now);
                break;
            case Op.Other:
                OtherAnswer(request, message, now);
                break;
        }
    }

    private void CompanyLeaveAnswer(Pending request, SharedLinkMessage message, DateTimeOffset now)
    {
        if (LateAgain(request, message, now)) return;
        answers[request.AnswerId] = message;
        if (message.Flag("ok") == true && message.Text("state") == "ended")
        {
            End(SharedLinkPhase.Left);
            return;
        }
        LeaveAlone(now);
    }

    private void OtherAnswer(Pending request, SharedLinkMessage message, DateTimeOffset now)
    {
        if (LateAgain(request, message, now)) return;
        answers[request.AnswerId] = message;
        // only the answer of the newest device request counts, also when it is a refusal
        if (deviceOrder.Remove(request.Id, out var order) && order > deviceFollowed)
        {
            deviceFollowed = order;
            if (message.Flag("ok") == true) Follow(message);
        }
        if (request.Arg == "device_join")
        {
            Devices = message.Flag("ok") == true
                ? Devices with { Confirm = message.Text("confirm") is { } confirm && SharedLinkTyped.Check(confirm) == confirm ? confirm : null, JoinRefused = null }
                : Devices with { Confirm = null, JoinRefused = message.Text("code") ?? "unknown" };
        }
    }

    private void Heard(string ev, SharedLinkMessage message, DateTimeOffset now)
    {
        if (Link.Phase != SharedLinkPhase.Active) return;
        // the events of a person's devices name no agent (section 9): only an active link reads them
        if (DeviceEvents.Contains(ev))
        {
            DeviceEvent(ev, message);
            return;
        }
        if (message.Text("agent") is not { } agent) return;
        if (Link.Agents.All(listed => listed.Agent != agent))
        {
            // news of an agent that `list` does not name yet (the agent writes first): `list` again, once a minute at most
            if (ev == "news" && SharedLinkNames.AgentOk(agent) && (unknownNewsList is not { } last || now - last >= UnknownNewsEvery))
            {
                unknownNewsList = now;
                AskSimple(Op.List, now);
            }
            return;
        }
        Silent = false;
        if (ev == "news" && message.Whole("n") is { } n)
        {
            if (n > (Link.Conversations.TryGetValue(agent, out var conversation) ? conversation.ReadFrom : 0))
            {
                news[agent] = Math.Max(news.GetValueOrDefault(agent), n);
                Read(agent, now);
            }
            if (pending.Any(request => request.Op == Op.Work)) workAgain = true;
            else if (!workUnknown) AskSimple(Op.Work, now);
        }
        else if (ev == "replying" && Link.Conversations.TryGetValue(agent, out var replying))
        {
            replying.Replying = true;
        }
    }

    /// <summary>**Which code the engine follows** (section 9): the <c>code_id</c> of the answer of the newest request of
    /// <c>device_code</c> or <c>device_state</c>, in the order in which they went; <c>device_state</c> also gives the
    /// letters of an open code. A new code has no ask and no end yet.</summary>
    private void Follow(SharedLinkMessage message)
    {
        string? code;
        if (message.IsNull("code_id")) code = null;
        else if (SharedLinkWire.FleetId(message.Text("code_id")) is { } id) code = id;
        else return; // a `code_id` of another form changes nothing
        // a new code: nothing of the old one stays, neither its asks and end nor the 4 digits or refusal of its numbers
        var devices = code != Devices.Code
            ? Devices with { Code = code, Asks = [], Ended = null, Letters = null, Until = null, Confirm = null, JoinRefused = null }
            : Devices;
        if (message.Has("code"))
        {
            var open = message.Object("code");
            var letters = open?.Text("code") is { } text && SharedLinkTyped.Code(text).Value == text ? text : null;
            devices = devices with { Letters = code is null ? null : letters, Until = letters is null ? null : open!.Whole("until") };
        }
        // `device_state` lists the code's asks, also those of an ask whose event came before the code was known
        if (code is not null && message.Objects("asks") is { } listed)
        {
            var asks = new List<SharedDeviceAsk>();
            foreach (var entry in listed)
                if (entry.Text("ask") is { } ask && SharedLinkNames.AgentOk(ask) && asks.All(one => one.Ask != ask))
                    asks.Add(new SharedDeviceAsk(ask, entry.Text("kind") is { } kind && DeviceKinds.Contains(kind) ? kind : null,
                                                 entry.Whole("wrong") is { } wrong ? (int)Math.Min(wrong, int.MaxValue) : 0));
            devices = devices with { Asks = asks };
        }
        Devices = devices;
    }

    /// <summary>**A device event**: <c>device_asks</c> and <c>device_ended</c> change something only for the code that the
    /// engine follows; <c>device_added</c> is another device of the person.</summary>
    private void DeviceEvent(string ev, SharedLinkMessage message)
    {
        var kind = message.Text("kind") is { } text && DeviceKinds.Contains(text) ? text : null;
        if (ev == "device_added")
        {
            if (SharedLinkWire.FleetId(message.Text("ref")) is { } reference && Devices.Added.All(added => added.Ref != reference))
                Devices = Devices with { Added = [.. Devices.Added, new SharedDeviceAdded(reference, kind)] };
            return;
        }
        if (Devices.Code is not { } code || message.Text("code_id") != code) return;
        if (ev == "device_asks")
        {
            if (message.Text("ask") is { } ask && SharedLinkNames.AgentOk(ask) && Devices.Asks.All(one => one.Ask != ask))
                Devices = Devices with { Asks = [.. Devices.Asks, new SharedDeviceAsk(ask, kind)] };
            return;
        }
        var why = message.Text("why") is { } word && DeviceEnds.Contains(word) ? word : "ended";
        Devices = Devices with { Ended = why, Code = null, Asks = [], Letters = null, Until = null };
    }

    private void Listed(SharedLinkMessage message, DateTimeOffset now)
    {
        switch (message.Text("state"))
        {
            case "offered" or "waiting" when Link.Phase == SharedLinkPhase.Waiting:
                listNext = now + AskEvery;
                break;
            case "active" when Link.Phase == SharedLinkPhase.Waiting && Link.Step == SharedLinkStep.Accepted:
                StartCheck(message, now);
                break;
            case "active" when Link.Phase == SharedLinkPhase.Waiting:
                // before `accept` no let-in can exist: a hub that says `active` now is no hub of this ask; the wait goes on
                listNext = now + AskEvery;
                break;
            case "active" when Link.Phase == SharedLinkPhase.Active:
                listNext = null;
                Active(message, now);
                break;
        }
    }

    /// <summary>**The owner let the device in**: the phase checking, until the person types the 4 digits. The answer gives
    /// only the check's end: its time plus <c>check_left</c> (0 to 604,800; with none, 604,800). Nothing else of it is
    /// taken, and nothing goes: each request of the wait stops.</summary>
    private void StartCheck(SharedLinkMessage message, DateTimeOffset now)
    {
        Link.Phase = SharedLinkPhase.Checking;
        listNext = null;
        pending.Clear();
        line.Clear();
        var left = message.Whole("check_left") is { } given && given <= CheckLife ? given : CheckLife;
        Link.CheckUntil = now + TimeSpan.FromSeconds(left);
    }

    private void Active(SharedLinkMessage message, DateTimeOffset now)
    {
        if (message.Text("db") is { Length: > 0 } db && SharedLinkTyped.CodePoints(db).Length <= 64)
        {
            if (Link.Db is not null && Link.Db != db) NewGeneration(now);
            Link.Db = db;
        }
        var agents = new List<SharedLinkAgent>();
        foreach (var entry in message.Objects("agents") ?? [])
        {
            if (agents.Count >= AgentsMost) break;
            if (entry.Text("agent") is not { } agent || !SharedLinkNames.AgentOk(agent) || agents.Any(one => one.Agent == agent) ||
                entry.Text("name") is not { } name || !SharedLinkNames.Ok(name) ||
                entry.Text("role") is not { } role || !SharedLinkNames.RoleOk(role) || entry.Whole("newest") is not { } newest)
                continue;
            agents.Add(new SharedLinkAgent(agent, new SharedAgentName(name, role), newest, SharedAgentAI.Of(entry)));
        }
        Link.Agents = agents;
        // an agent that is not listed now (removed, or renamed: D3) loses its copy
        foreach (var gone in Link.Conversations.Keys.Where(agent => agents.All(one => one.Agent != agent)).ToList())
        {
            Link.Conversations.Remove(gone);
            news.Remove(gone);
        }
        if (message.Whole("count") is { } count && count > Link.Count) Link.Count = count;
        Link.Fleet = SharedLinkWire.FleetId(message.Text("fleet")); // absent while the fleet holds no licence
        Link.Company = SharedLinkCompany.Read(message.Object("company"));
        AskLogos(now);
        foreach (var agent in agents.Where(one => one.Newest > (Link.Conversations.TryGetValue(one.Agent, out var copy) ? copy.ReadFrom : 0)))
        {
            news[agent.Agent] = Math.Max(news.GetValueOrDefault(agent.Agent), agent.Newest);
            Read(agent.Agent, now);
        }
        if (!workUnknown) AskSimple(Op.Work, now);
    }

    /// <summary>A new generation of the hub: the copies go, and each is read again from 0. Each read and each message in
    /// flight goes no more; a put of a message that was on its way can still be stored, and its <c>ok</c> is taken for
    /// <see cref="DroppedKeep"/>. Each message that did not go stays, with its line.</summary>
    private void NewGeneration(DateTimeOffset now)
    {
        NotSent("unknown");
        var gone = pending.Where(request => request.Op is Op.Read or Op.Send).ToList();
        foreach (var request in gone.Where(request => request.Op == Op.Send && !request.Held))
            dropped[request.Id] = (request.Arg!, now + DroppedKeep);
        var ids = gone.Select(request => request.Id).ToHashSet(StringComparer.Ordinal);
        pending.RemoveAll(request => ids.Contains(request.Id));
        line.RemoveAll(put => ids.Contains(put.What));
        Link.Conversations = Link.Conversations.Where(pair => pair.Value.Outbox.Count > 0)
            .ToDictionary(pair => pair.Key, pair => new SharedConversation(pair.Value.Id) { Outbox = pair.Value.Outbox }, StringComparer.Ordinal);
        Link.Jobs = null;
        news.Clear();
        workUnknown = false;
        logoUnknown = false;
        logo128Unknown = false;
    }

    private void ReadAnswer(string agent, SharedLinkMessage message, DateTimeOffset now)
    {
        if (message.Flag("ok") != true || Link.Agents.All(listed => listed.Agent != agent))
        {
            news.Remove(agent);
            return;
        }
        var copy = Conversation(agent);
        var before = copy.ReadFrom;
        foreach (var entry in message.Objects("messages") ?? [])
        {
            if (entry.Whole("n") is not { } n || n <= copy.ReadFrom) continue;
            copy.Served = n; // the hub served it: the next read goes on after it, kept or not
            var who = entry.Text("who") switch { "you" => SharedWho.You, "agent" => SharedWho.Agent, _ => (SharedWho?)null };
            if (who is null || entry.Text("text") is not { } text || entry.Whole("at") is not { } at) continue;
            copy.Messages.Add(new SharedMessage(n, who.Value, text, at));
        }
        if (copy.Messages.Count > SharedConversation.Kept) copy.Messages.RemoveRange(0, copy.Messages.Count - SharedConversation.Kept);
        copy.Replying = message.Flag("replying") ?? false;
        // a page that serves no row past the last one ends the chase, whatever `more` or a news said
        if (copy.ReadFrom > before && (message.Flag("more") == true || news.GetValueOrDefault(agent) > copy.ReadFrom)) Read(agent, now);
        else news.Remove(agent);
    }

    private void SendAnswer(string agent, string id, SharedLinkMessage message, DateTimeOffset now)
    {
        if (!Link.Conversations.TryGetValue(agent, out var copy)) return;
        var index = copy.Outbox.FindIndex(sent => sent.Id == id);
        if (index < 0) return;
        if (message.Flag("ok") == true && message.Whole("n") is { } n)
        {
            copy.Outbox.RemoveAt(index);
            if (n > copy.ReadFrom)
            {
                news[agent] = Math.Max(news.GetValueOrDefault(agent), n);
                Read(agent, now);
            }
            return;
        }
        var code = message.Text("code") ?? "unknown";
        var sent = copy.Outbox[index];
        switch (code)
        {
            case "slow": // not final: the same request again after 60 seconds, with no line
                pending.Add(new Pending(id, Op.Send, agent, SendJson(id, agent, sent.Count, sent.Seen, sent.Text), now + SlowWait) { Sends = Waits.Count - 1 });
                break;
            case "newer": // the agent wrote first: read once, and the text goes back to the composer
                copy.Outbox[index] = sent with { State = SharedOutgoingState.Newer };
                Read(agent, now);
                break;
            default:
                copy.Outbox[index] = sent with { State = SharedOutgoingState.Refused, Code = code };
                if (code == "order") AskSimple(Op.List, now); // `list` gives the hub's count, and the next send goes above it
                break;
        }
    }

    /// <summary>The next message of the link goes, once the one before it has its final answer (<c>slow</c> is none).</summary>
    private void ReleaseNextSend(DateTimeOffset now)
    {
        if (pending.Any(request => request.Op == Op.Send && !request.Held)) return;
        if (pending.Find(request => request.Op == Op.Send && request.Held) is not { } next) return;
        next.Held = false;
        Repeat(next, now);
    }

    private void WorkAnswer(SharedLinkMessage message, DateTimeOffset now)
    {
        if (message.Flag("ok") != true) // D6: an older hub does not know `work`: no list, and no fault
        {
            if (message.Text("code") == "unknown") workUnknown = true;
            return;
        }
        var jobs = new List<SharedJob>();
        foreach (var entry in message.Objects("jobs") ?? [])
        {
            if (entry.Whole("n") is not { } n || entry.Text("agent") is not { } agent || !SharedLinkNames.AgentOk(agent) ||
                entry.Text("title") is not { } title || JobState(entry.Text("state")) is not { } state || entry.Whole("at") is not { } at)
                continue;
            jobs.Add(new SharedJob(n, agent, title, state, state == SharedJobState.Working ? null : entry.Text("line"), at));
        }
        Link.Jobs = jobs;
        if (workAgain) // news came while it was asked: one more `work` for all of them
        {
            workAgain = false;
            AskSimple(Op.Work, now);
        }
    }

    private static SharedJobState? JobState(string? text) => text switch
    {
        "working" => SharedJobState.Working,
        "done" => SharedJobState.Done,
        "failed" => SharedJobState.Failed,
        "canceled" => SharedJobState.Canceled,
        _ => null,
    };

    private void LogoAnswer(string value, bool large, SharedLinkMessage message)
    {
        if (message.Flag("ok") == true && message.Text("png") is { } text && (!large || message.Whole("size") == 128) &&
            LogoPng(text, large ? Logo128Bytes : LogoBytes) is { } png)
        {
            logos.RemoveAll(logo => logo.Large == large);
            logos.Add(new SharedLinkLogo(value, png, large));
        }
        else if (message.Text("code") == "unknown")
        {
            if (large) logo128Unknown = true;
            else logoUnknown = true;
        }
        // `changed`: the next `list` gives the new value, and its logo is asked then
    }

    /// <summary>The PNG of a logo's answer, or null: strict standard base64, at most <paramref name="most"/> bytes, a PNG's
    /// signature and a header whose sides are 1 to <see cref="LogoSide"/> pixels (D87 f). Nothing decodes it here.</summary>
    public static byte[]? LogoPng(string text, int most = LogoBytes)
    {
        if (text.Length > (most + 2) / 3 * 4 || SharedLinkWire.Unbase64(text) is not { } png || png.Length > most || png.Length <= 24 ||
            !png.AsSpan(0, 8).SequenceEqual(new byte[] { 0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a }) || !png.AsSpan(12, 4).SequenceEqual("IHDR"u8))
            return null;
        int Side(int at) => png[at] << 24 | png[at + 1] << 16 | png[at + 2] << 8 | png[at + 3];
        return Side(16) is >= 1 and <= LogoSide && Side(20) is >= 1 and <= LogoSide ? png : null;
    }

    // ---------------------------------------------------------------- the ends

    private void End(SharedLinkPhase phase)
    {
        Link.Phase = phase;
        pending.Clear();
        line.Clear();
        news.Clear();
        dropped.Clear();
        Silent = false;
        listNext = null;
        NotSent("unknown");
        foreach (var conversation in Link.Conversations.Values) conversation.Replying = false;
    }

    /// <summary>Each message in flight did not go: it keeps its text, with the line of its code under it, so that a
    /// member's text is never lost without a word.</summary>
    private void NotSent(string code)
    {
        foreach (var conversation in Link.Conversations.Values)
            for (var i = 0; i < conversation.Outbox.Count; i++)
                if (conversation.Outbox[i].State == SharedOutgoingState.Sending)
                    conversation.Outbox[i] = conversation.Outbox[i] with { State = SharedOutgoingState.Refused, Code = code };
    }

    /// <summary>D7: an active link does not answer after six <c>list</c> in a row with no answer, or after <c>closed</c>
    /// for its box for three minutes; the first answer takes it away.</summary>
    private void SettleSilence(DateTimeOffset now)
    {
        if (Link.Phase != SharedLinkPhase.Active) return;
        if (unansweredLists >= SilentLists) Silent = true;
        if (closedSince is { } since && now - since >= SilentClosed) Silent = true;
    }

    private SharedConversation Conversation(string agent)
    {
        if (Link.Conversations.TryGetValue(agent, out var copy)) return copy;
        copy = new SharedConversation(Guid.NewGuid());
        Link.Conversations[agent] = copy;
        return copy;
    }

    public override string ToString() => $"SharedLinkEngine({Link.Id:D}, {Link.Phase})";
}
