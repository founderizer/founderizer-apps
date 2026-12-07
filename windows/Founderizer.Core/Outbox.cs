using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;

namespace Founderizer.Core;

/// <summary>What the owner does to a task from a device: its control (pause, stop, resume) and its guidance.</summary>
public enum TaskControl { Pause, Stop, Resume, ResumeCheck }

/// <summary>Causal partition for client writes (FleetCore's OutboxScope): independent chats, Needs-you items, task
/// controls, and fleet settings transmit in parallel without head-of-line blocking while preserving per-scope FIFO.</summary>
public readonly record struct OutboxScope(string Kind, string? Agent = null, long Id = 0)
{
    public static OutboxScope Chat(string agent) => new("chat", Agent: string.IsNullOrEmpty(agent) ? "manager" : agent);
    public static OutboxScope Need(long id) => new("need", Id: id);
    public static OutboxScope Task(long id) => new("task", Id: id);
    public static OutboxScope Fleet => new("fleet");
    /// <summary>**The scope of the fleet's settings** (the plan's name for it): the same scope as <see cref="Fleet"/>,
    /// which the file writes as "fleet" and reads also as "settings".</summary>
    public static OutboxScope Settings => Fleet;

    internal static OutboxScope FromRecord(string kind, string? agent, long id) => kind switch
    {
        "chat" when !string.IsNullOrEmpty(agent) => Chat(agent),
        "need" => Need(id),
        "task" => Task(id),
        "fleet" or "settings" => Fleet,
        _ => throw new OutboxException(OutboxException.Problem.InvalidRecord),
    };
}

/// <summary>The owner commands that a device may send (hub.py DEVICE_PATHS: POST /ui/tasks; DEVICE_NEED: POST
/// /ui/needs/&lt;id&gt;, its /secret, its /talk and its /later), as FleetCore's OwnerCommand writes them.</summary>
public sealed record OwnerCommand
{
    public string Kind { get; }
    public long Target { get; }
    public long Attempt { get; }
    public TaskControl Action { get; }
    /// <summary>The time until which a card goes aside (<see cref="Later"/>), as a Unix time; else 0.</summary>
    public double Until { get; }

    private OwnerCommand(string kind, long target, long attempt = 0, TaskControl control = TaskControl.Pause, double until = 0)
    {
        Kind = kind;
        Target = target;
        Attempt = attempt;
        Action = control;
        Until = until;
    }

    /// <summary>Guidance for one attempt of a task: POST /ui/tasks/&lt;id&gt;/steer.</summary>
    public static OwnerCommand Steer(long task, long attempt) => new("steer", task, attempt);
    /// <summary>Pause, stop or resume a task: POST /ui/tasks/&lt;id&gt;/control.</summary>
    public static OwnerCommand Control(long task, TaskControl action) => new("control", task, control: action);
    /// <summary>His message under one open card (Needs clarification, owner feature `need_clarify`, owner API 1.272),
    /// which keeps the item open and goes to the manager: POST /ui/needs/&lt;id&gt;/talk (FleetCore's needTalk). Its kind
    /// in this app's outbox is the feature's name: `need_talk` was a question of Discuss, which an old outbox may hold
    /// (<see cref="Outbox.DroppedKind"/>).</summary>
    public static OwnerCommand Talk(long need) => new(TalkKind, need);
    internal const string TalkKind = "need_clarify";
    /// <summary>**An open card goes aside until a time of his clock** (owner feature `need_later`, owner API 1.431): POST
    /// /ui/needs/&lt;id&gt;/later with `until`, once its 5 seconds with Undo ended (OwnerStore.HoldLater). It goes through
    /// the outbox as every write of his does, so it is saved before it goes, keeps its request id for each Try again, and
    /// a refusal shows in the request line (the brief of 2 December 2026, B6). Its kind is the feature's name.</summary>
    public static OwnerCommand Later(long need, double until) => new(LaterKind, need, until: until);
    internal const string LaterKind = NeedLater.Feature;

    public string Route => Kind switch
    {
        "steer" => $"ui/tasks/{Target}/steer",
        TalkKind => $"ui/needs/{Target}/talk",
        LaterKind => $"ui/needs/{Target}/later",
        _ => $"ui/tasks/{Target}/control",
    };

    /// <summary>The hub feature that this command needs.</summary>
    public string RequiredFeature => Kind switch
    {
        "steer" => "task_steering",
        TalkKind => NeedClarify.Feature,
        LaterKind => NeedLater.Feature,
        _ => "task_controls",
    };

    public string ActionName => Action switch
    {
        Core.TaskControl.Pause => "pause",
        Core.TaskControl.Stop => "stop",
        Core.TaskControl.Resume => "resume",
        _ => "resume_check",
    };

    public OutboxScope OutboxScope => Kind switch
    {
        "steer" or "control" => OutboxScope.Task(Target),
        TalkKind or LaterKind => OutboxScope.Need(Target),
        _ => OutboxScope.Fleet,
    };

    internal static OwnerCommand? FromRecord(string? kind, long target, long attempt, string? action, double? until = null) => kind switch
    {
        null => null,
        "steer" => Steer(target, attempt),
        TalkKind => Talk(target),
        LaterKind when until is { } time && double.IsFinite(time) => Later(target, time),
        "control" => Control(target, action switch
        {
            "pause" => Core.TaskControl.Pause,
            "stop" => Core.TaskControl.Stop,
            "resume" => Core.TaskControl.Resume,
            "resume_check" => Core.TaskControl.ResumeCheck,
            _ => throw new OutboxException(OutboxException.Problem.InvalidRecord),
        }),
        _ => throw new OutboxException(OutboxException.Problem.InvalidRecord),
    };
}

/// <summary>One owner write, written to the outbox before it goes and kept until its receipt (FleetCore's
/// PendingRequest). Its request id makes a repeat the same request on the hub.</summary>
public sealed record PendingRequest
{

    public Guid RequestId { get; init; }
    public Uri Hub { get; init; } = null!;
    public string Database { get; init; } = "";
    public long? NeedId { get; init; }
    /// <summary>An option of the item pressed: its 0-based index. `choice` and `answer` are exclusive.</summary>
    public long? Choice { get; init; }
    /// <summary>Edited draft email body sent alongside Choice == 0 on a hub-executed draft proposal (API 1.429).</summary>
    public string? ProposalText { get; init; }
    /// <summary>The options ticked on an item whose options combine, in order.</summary>
    public IReadOnlyList<long>? Choices { get; init; }
    /// <summary>On a card with steps (owner API 1.404, owner feature `need_steps`), the index that he pressed at each
    /// question, in order: one for each question of the card (<see cref="StepsWithWords"/> false, a whole press, whose
    /// <see cref="Text"/> is the hub's lines and goes nowhere), or one for each question before his words, which go as
    /// the answer (true). Null on every other answer, also on his words at the first question and on his press of an
    /// option of the first question that ends the card (<see cref="Choice"/>).</summary>
    public IReadOnlyList<long>? Steps { get; init; }
    /// <summary>His words at the question after <see cref="Steps"/> go with them, as the answer.</summary>
    public bool StepsWithWords { get; init; }
    public string? Recipient { get; init; }
    public OwnerCommand? Command { get; init; }
    public string? ReplacesRequestId { get; init; }
    /// <summary>The files that the hub already holds and that this message carries.</summary>
    public IReadOnlyList<long> Attachments { get; init; } = [];
    /// <summary>The owner's signed yes to a door call, beside an answer (owner feature `door_calls`).</summary>
    public string? Statement { get; init; }
    public string? Signature { get; init; }
    public string Text { get; init; } = "";
    public DateTimeOffset CreatedAt { get; init; }
    public string Client { get; init; } = "";
    public string? Refusal { get; init; }

    /// <summary>A new request, as the Swift initializer makes one.</summary>
    public static PendingRequest New(Uri hub, string database, string client, string text, long? needId = null,
                                     long? choice = null, IEnumerable<long>? choices = null, string? recipient = null,
                                     string? replacesRequestId = null, OwnerCommand? command = null,
                                     IEnumerable<long>? attachments = null, string? statement = null,
                                     string? signature = null, IEnumerable<long>? steps = null, bool stepsWithWords = false,
                                     string? proposalText = null)
    {
        var answerChoice = command is not null || needId is null ? null : choice;
        var answerChoices = command is not null || needId is null || answerChoice is not null || choices is null
            ? null : choices.Distinct().Order().ToArray();
        // Materialize once so single-pass IEnumerable<long> iterators are not enumerated twice (CLI-02).
        var pressed = command is not null || needId is null || answerChoice is not null || answerChoices is not null
            ? null : steps?.ToArray();
        var answerSteps = pressed is { Length: > 0 } ? pressed : null;
        return new()
        {
            RequestId = Guid.NewGuid(),
            Hub = hub,
            Database = database,
            Client = client,
            NeedId = command is not null ? null : needId,
            Choice = answerChoice,
            ProposalText = answerChoice == 0 && proposalText is { Length: > 0 } ? proposalText : null,
            Choices = answerChoices,
            // (no empty list, which the hub refuses: his words at the first question are a plain answer)
            Steps = answerSteps,
            StepsWithWords = answerSteps is not null && stepsWithWords,
            Recipient = recipient,
            Command = command,
            ReplacesRequestId = replacesRequestId,
            Attachments = attachments?.ToArray() ?? [],
            Statement = command is not null || needId is null || signature is null ? null : statement,
            Signature = command is not null || needId is null || statement is null ? null : signature,
            Text = text,
            CreatedAt = DateTimeOffset.UtcNow,
        };
    }

    public string RequestIdText => RequestId.ToString("D");

    /// <summary>An answer to a request in his own words, or with files alone (PendingRequest.answersInWords): no option
    /// that he pressed or ticked, and no whole press of a card with steps (steps-build-design.md, section 2).</summary>
    public bool AnswersInWords => NeedId is not null && Command is null && Choice is null && Choices is null &&
                                  (Steps is null || StepsWithWords);

    /// <summary>The item that this request is his message under (Needs clarification, <see cref="OwnerCommand.Talk"/>),
    /// or null for every other request (PendingRequest.talkNeed). It is no answer: its NeedId is null.</summary>
    public long? TalkNeed => Command is { Kind: OwnerCommand.TalkKind } talk ? talk.Target : null;

    /// <summary>The card that this request sets aside (<see cref="OwnerCommand.Later"/>), or null for every other request.
    /// It is no answer: its NeedId is null.</summary>
    public long? LaterNeed => Command is { Kind: OwnerCommand.LaterKind } later ? later.Target : null;

    /// <summary>The causal scope lane of this request.</summary>
    public OutboxScope Scope => Command is { } command ? command.OutboxScope
        : NeedId is { } need ? OutboxScope.Need(need)
        : OutboxScope.Chat(string.IsNullOrEmpty(Recipient) ? "manager" : Recipient);

    public string Route => Command?.Route ?? (NeedId is { } need ? $"ui/needs/{need}" : "ui/messages");

    /// <summary>The body that goes, with its keys sorted as the Mac's: `request_id` and `db`, then the request's own.</summary>
    public byte[] Body()
    {
        var fields = new SortedDictionary<string, object>(StringComparer.Ordinal)
        {
            ["request_id"] = RequestIdText,
            ["db"] = Database,
        };
        if (Command is { } command)
        {
            switch (command.Kind)
            {
                case "steer":
                    var steer = NormalizedOwnerText(Text);
                    if (command.Target <= 0 || command.Attempt <= 0 || steer.Length == 0 || steer.Length > 4000)
                        throw new OutboxException(OutboxException.Problem.InvalidRecord);
                    fields["text"] = steer;
                    fields["expected_attempt"] = command.Attempt;
                    break;
                case OwnerCommand.TalkKind:
                    // as the hub counts it (need_talk_read): 1 to NEED_TALK_CHARS code points, without white space at
                    // the ends
                    var words = NormalizedOwnerText(Text);
                    if (command.Target <= 0 || words.Length == 0 || NeedClarify.Length(words) > NeedClarify.Most)
                        throw new OutboxException(OutboxException.Problem.InvalidRecord);
                    fields["text"] = words;
                    break;
                case OwnerCommand.LaterKind:
                    // as the hub reads it (need_later_read): `db`, `request_id` and `until`, a number, and no other field
                    if (command.Target <= 0 || !double.IsFinite(command.Until) || command.Until <= 0)
                        throw new OutboxException(OutboxException.Problem.InvalidRecord);
                    fields["until"] = command.Until;
                    break;
                default:
                    fields["action"] = command.ActionName;
                    fields["note"] = Text;
                    break;
            }
            return Write(fields);
        }
        if (Choice is { } choice && NeedId is not null)
        {
            fields["choice"] = choice;
            if (choice == 0 && ProposalText is { Length: > 0 }) fields["proposal_text"] = ProposalText;
        }
        else if (Choices is { } choices && NeedId is not null) fields["choices"] = choices;
        else if (Steps is { } steps && NeedId is not null)
        {
            // a card with steps (POST /ui/needs/<id>, owner API 1.404): the presses, and his words only after them
            fields["steps"] = steps;
            if (StepsWithWords) fields["answer"] = Text;
        }
        else fields[NeedId is null ? "text" : "answer"] = Text;
        if (Recipient is not null) fields["recipient"] = Recipient;
        if (ReplacesRequestId is not null) fields["replaces_request_id"] = ReplacesRequestId;
        if (Attachments.Count > 0) fields["attachments"] = Attachments;
        if (Statement is not null && Signature is not null && NeedId is not null)
        {
            fields["statement"] = Statement;
            fields["signature"] = Signature;
        }
        return Write(fields);
    }

    /// <summary>The receipt names this request: the same id and client, recipient, correction and files.</summary>
    public bool IsConfirmedBy(SendReceipt receipt) =>
        receipt.Ok && string.Equals(receipt.RequestId, RequestIdText, StringComparison.OrdinalIgnoreCase) &&
        receipt.Client == Client &&
        (NeedId is not null || (receipt.Recipient ?? "manager") == (Recipient ?? "manager")) &&
        receipt.ReplacesRequestId == ReplacesRequestId &&
        (receipt.Attachments ?? []).SequenceEqual(Attachments);

    /// <summary>The receipt of a command names this request and says that it did what was asked
    /// (ControlReceipt.matches).</summary>
    public bool IsConfirmedBy(ControlReceipt receipt)
    {
        if (!receipt.Ok || receipt.RequestId.ToLowerInvariant() != RequestIdText || receipt.Client != Client ||
            Command is not { } command)
            return false;
        switch (command.Kind)
        {
            case "steer":
                return receipt.Steer is { } steer && steer.IsValid && steer.Task == command.Target &&
                       steer.Attempt == command.Attempt && steer.Client == Client &&
                       steer.RequestId.ToLowerInvariant() == RequestIdText && steer.Text == NormalizedOwnerText(Text);
            case OwnerCommand.TalkKind:
                // the item, and its talk with a message of his in it (ControlReceipt.matches): the hub took it, and the
                // item stays open; an answer's receipt, which has no `need`, never confirms it
                return receipt.Need == command.Target && (receipt.Talk ?? []).Any(m => m.FromOwner);
            case OwnerCommand.LaterKind:
                // the card that it set aside (need_later_set's `need`): a receipt of another card is no receipt of it
                return receipt.Need == command.Target;
            default:
                if (receipt.Hold is not { } hold || hold.Task != command.Target || hold.Id <= 0) return false;
                if (command.Action is Core.TaskControl.Resume or Core.TaskControl.ResumeCheck)
                    return hold.State == "released";
                return (hold.Kind == command.ActionName || hold.Kind == "stop" || receipt.ChangedFlag == false) &&
                       hold.State is "requested" or "stopped" or "not_confirmed";
        }
    }

    /// <summary>The owner's text as the hub keeps it: CRLF as LF, without white space at the ends.</summary>
    public static string NormalizedOwnerText(string text) => text.Replace("\r\n", "\n").Trim();

    /// <summary>The same request, as the outbox compares two (Outbox.save): every field that goes.</summary>
    internal bool SameRequest(PendingRequest other) =>
        RequestId == other.RequestId && Hub == other.Hub && Database == other.Database && NeedId == other.NeedId &&
        Choice == other.Choice && ProposalText == other.ProposalText &&
        (Choices ?? []).SequenceEqual(other.Choices ?? []) && (Choices is null) == (other.Choices is null) &&
        (Steps ?? []).SequenceEqual(other.Steps ?? []) && (Steps is null) == (other.Steps is null) &&
        StepsWithWords == other.StepsWithWords && Command == other.Command && Recipient == other.Recipient &&
        ReplacesRequestId == other.ReplacesRequestId && Attachments.SequenceEqual(other.Attachments) &&
        Statement == other.Statement && Signature == other.Signature && Text == other.Text && Client == other.Client;

    private static byte[] Write(SortedDictionary<string, object> fields)
    {
        using var stream = new MemoryStream();
        using (var json = new Utf8JsonWriter(stream))
        {
            json.WriteStartObject();
            foreach (var (key, value) in fields)
            {
                json.WritePropertyName(key);
                switch (value)
                {
                    case string text: json.WriteStringValue(text); break;
                    case long number: json.WriteNumberValue(number); break;
                    case double time: json.WriteNumberValue(time); break;
                    case IEnumerable<long> numbers:
                        json.WriteStartArray();
                        foreach (var n in numbers) json.WriteNumberValue(n);
                        json.WriteEndArray();
                        break;
                }
            }
            json.WriteEndObject();
        }
        return stream.ToArray();
    }

    internal PendingRequestRecord ToRecord() => new(
        RequestIdText, Hub.ToString(), Database, NeedId, Choice, Choices, Recipient, Command?.Kind, Command?.Target ?? 0,
        Command?.Attempt ?? 0, Command is { Kind: "control" } c ? c.ActionName : null, ReplacesRequestId, Attachments,
        Statement, Signature, Text, CreatedAt.ToUnixTimeMilliseconds() / 1000.0, Client, Refusal, Steps,
        StepsWithWords ? true : null, Command is { Kind: OwnerCommand.LaterKind } later ? later.Until : null,
        ProposalText);

    internal static PendingRequest FromRecord(PendingRequestRecord r)
    {
        if (!Guid.TryParseExact(r.RequestId, "D", out var id) || !Uri.TryCreate(r.Hub, UriKind.Absolute, out var hub))
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        return new PendingRequest
        {
            RequestId = id,
            Hub = hub,
            Database = r.Database,
            NeedId = r.NeedId,
            Choice = r.Choice,
            ProposalText = r.Command is null && r.NeedId is not null && r.Choice == 0 && r.ProposalText is { Length: > 0 } ? r.ProposalText : null,
            Choices = r.Choices,
            Recipient = r.Recipient,
            Command = OwnerCommand.FromRecord(r.Command, r.CommandTarget, r.CommandAttempt, r.CommandAction, r.CommandUntil),
            ReplacesRequestId = r.ReplacesRequestId,
            Attachments = r.Attachments ?? [],
            Statement = r.Statement,
            Signature = r.Signature,
            Text = r.Text,
            CreatedAt = DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(r.CreatedAt * 1000)),
            Client = r.Client,
            Refusal = r.Refusal,
            Steps = r.NeedId is null ? null : r.Steps,
            StepsWithWords = r.NeedId is not null && r.Steps is not null && r.StepsWithWords == true,
        };
    }
}

/// <summary>A pending request as the outbox file keeps it. The Windows app's own format: no Swift app reads it.</summary>
internal sealed record PendingRequestRecord(
    string RequestId,
    string Hub,
    string Database,
    long? NeedId,
    long? Choice,
    IReadOnlyList<long>? Choices,
    string? Recipient,
    string? Command,
    long CommandTarget,
    long CommandAttempt,
    string? CommandAction,
    string? ReplacesRequestId,
    IReadOnlyList<long>? Attachments,
    string? Statement,
    string? Signature,
    string Text,
    double CreatedAt,
    string Client,
    string? Refusal = null,
    IReadOnlyList<long>? Steps = null,
    bool? StepsWithWords = null,
    double? CommandUntil = null,
    string? ProposalText = null);

/// <summary>One causal lane in a v2 partitioned outbox file.</summary>
internal sealed record OutboxLaneRecord(
    string Kind,
    IReadOnlyList<PendingRequestRecord> Requests,
    string? Agent = null,
    long Id = 0);

/// <summary>Versioned multi-lane outbox file envelope.</summary>
internal sealed record OutboxEnvelopeRecord(
    int Version,
    IReadOnlyList<OutboxLaneRecord> Lanes);

/// <summary>Why the outbox refused (FleetCore's OutboxError). <see cref="Problem.QueueFull"/>: the requests that wait
/// fill the outbox (<see cref="Outbox.QueuedLimit"/>), so a new one is not saved; the ones that wait go on as they
/// were.</summary>
public sealed class OutboxException(OutboxException.Problem problem) : Exception(problem switch
{
    Problem.PendingRequest or Problem.QueueFull => "Another saved request is waiting for a receipt.",
    _ => "The saved request cannot be read. Sending is blocked to prevent a duplicate.",
})
{
    public enum Problem { PendingRequest, InvalidRecord, QueueFull }
    public Problem Kind { get; } = problem;
}

/// <summary>Entity-partitioned durable client outbox (FleetCore's Outbox). Independent scopes dispatch concurrently while
/// preserving strict FIFO order within each scope and seamlessly reading legacy single-item outbox files.</summary>
public sealed class Outbox(string file)
{
    public const int MaxConcurrentScopes = 4;
    public const int MaxPerScopeDepth = 32;
    public const int RecordLimit = 262_144;
    /// <summary>**The most that a new request may fill the file to** (<see cref="Enqueue"/>): past it, only that
    /// request is refused (<see cref="OutboxException.Problem.QueueFull"/>), and the requests that the file holds go on
    /// as they were. The rest up to <see cref="RecordLimit"/> is room for what those requests still write (a
    /// refusal).</summary>
    public const int QueuedLimit = 196_608;
    public const int BodyLimit = 65_536;
    public string File { get; } = file;

    /// <summary>The command kind of an outbox record that no write makes any more and that is dropped when it is read.</summary>
    internal const string DroppedKind = "need_talk";

    /// <summary>**The scrubbed queue that an R23 build before this one could leave beside the file** (a 422's scrub whose
    /// rename did not end). This version never writes it (<see cref="RejectSecret(Guid, Action)"/>), and joins one that it
    /// finds (<see cref="Joining"/>).</summary>
    private string RecoveryFile => File + ".scrubbed";

    public IReadOnlyList<PendingRequest> LoadAll()
    {
        if (System.IO.File.Exists(RecoveryFile)) return JoinRecovery();
        var all = Read(File, out var droppedAny);
        if (droppedAny) WriteAll(all);
        return all;
    }

    /// <summary>**A scrubbed queue beside the file joins it, and never takes its place** (the second reader of R23's round
    /// 4): the file holds either the queue of before the scrub, or requests that a version before the scopes saved after
    /// it, when it read no file and so an empty queue. Each request of the scrubbed queue stays as it was scrubbed, and
    /// each other request of the file stays too (<see cref="Joining"/>). The joined queue is written before the scrubbed
    /// file goes; a write that fails leaves both, and the read throws.</summary>
    private IReadOnlyList<PendingRequest> JoinRecovery()
    {
        WriteAll(Joining(Read(RecoveryFile, out _), Read(File, out _)));
        System.IO.File.Delete(RecoveryFile);
        return Read(File, out _);
    }

    /// <summary>The scrubbed queue, and after it each request of the file that it does not hold, **but one that waited
    /// behind a refused request of the scrubbed queue in that request's scope of the file**: the scrub took that one out,
    /// with its words, and it never comes back. A request that a version before the scopes saved after the scrub has no
    /// refused request in front of it in the file, and stays.</summary>
    internal static List<PendingRequest> Joining(IReadOnlyList<PendingRequest> scrubbed, IReadOnlyList<PendingRequest> file)
    {
        var kept = scrubbed.Select(r => r.RequestId).ToHashSet();
        var refused = scrubbed.Where(r => r.Refusal is not null).Select(r => r.RequestId).ToHashSet();
        var scrubbedScopes = new HashSet<OutboxScope>();
        var joined = scrubbed.ToList();
        foreach (var item in file)
        {
            if (refused.Contains(item.RequestId)) scrubbedScopes.Add(item.Scope);
            if (kept.Contains(item.RequestId) || scrubbedScopes.Contains(item.Scope)) continue;
            joined.Add(item);
        }
        return joined;
    }

    /// <summary>The requests of one file, without the records of a kind that no write makes any more
    /// (<paramref name="droppedAny"/>: the file held one).</summary>
    private static List<PendingRequest> Read(string path, out bool droppedAny)
    {
        droppedAny = false;
        if (!System.IO.File.Exists(path)) return [];
        var data = System.IO.File.ReadAllBytes(path);
        if (data.Length > RecordLimit) throw new OutboxException(OutboxException.Problem.InvalidRecord);
        try
        {
            using var doc = JsonDocument.Parse(data);
            if (doc.RootElement.ValueKind != JsonValueKind.Object)
                throw new OutboxException(OutboxException.Problem.InvalidRecord);
            if (doc.RootElement.TryGetProperty("lanes", out _) || doc.RootElement.TryGetProperty("version", out _))
            {
                var envelope = JsonSerializer.Deserialize(data, CoreJson.Default.OutboxEnvelopeRecord)
                               ?? throw new OutboxException(OutboxException.Problem.InvalidRecord);
                if (envelope.Version != 2 || envelope.Lanes.Count == 0)
                    throw new OutboxException(OutboxException.Problem.InvalidRecord);
                var seenScopes = new HashSet<OutboxScope>();
                var seenIds = new HashSet<Guid>();
                var flat = new List<PendingRequest>();
                foreach (var lane in envelope.Lanes)
                {
                    var scope = OutboxScope.FromRecord(lane.Kind, lane.Agent, lane.Id);
                    if (lane.Requests.Count == 0 || !seenScopes.Add(scope))
                        throw new OutboxException(OutboxException.Problem.InvalidRecord);
                    foreach (var entry in lane.Requests)
                    {
                        if (entry.Command == DroppedKind) { droppedAny = true; continue; }
                        var request = PendingRequest.FromRecord(entry);
                        if (request.Scope != scope || !seenIds.Add(request.RequestId))
                            throw new OutboxException(OutboxException.Problem.InvalidRecord);
                        flat.Add(request);
                    }
                }
                return flat;
            }
            var record = JsonSerializer.Deserialize(data, CoreJson.Default.PendingRequestRecord)
                         ?? throw new OutboxException(OutboxException.Problem.InvalidRecord);
            if (record.Command == DroppedKind)
            {
                // A question about a request that a build saved before Discuss left the product (owner API 1.158). The
                // hub serves that route again since owner API 1.272, and this app's message under a card is a command of
                // its own kind (OwnerCommand.Talk); such a question is stale, so it is dropped here, with no word to the
                // owner, and never goes again.
                droppedAny = true;
                return [];
            }
            return [PendingRequest.FromRecord(record)];
        }
        catch (JsonException)
        {
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        }
    }

    public IReadOnlyList<PendingRequest> Load(OutboxScope scope) =>
        LoadAll().Where(r => r.Scope == scope).ToList();

    public PendingRequest? Load() => LoadAll().FirstOrDefault();

    /// <summary>Appends <paramref name="request"/> to the FIFO tail of its <see cref="OutboxScope"/> lane (or updates
    /// an existing record with the same RequestId and immutable payload fields). A new request that would fill the file
    /// past <see cref="QueuedLimit"/> throws <see cref="OutboxException.Problem.QueueFull"/>, and the file stays as it
    /// was.</summary>
    public void Enqueue(PendingRequest request)
    {
        if (request.Body().Length > BodyLimit)
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        var all = LoadAll().ToList();
        var index = all.FindIndex(x => x.RequestId == request.RequestId);
        if (index >= 0)
        {
            if (!all[index].SameRequest(request))
                throw new OutboxException(OutboxException.Problem.PendingRequest);
            all[index] = request;
            WriteAll(all);
        }
        else
        {
            all.Add(request);
            WriteAll(all, admitting: true);
        }
    }

    /// <summary>Saves or updates a request in its <see cref="OutboxScope"/> lane; refuses overwriting an unconfirmed
    /// request in the same scope when called via single-item <see cref="Save"/> rather than <see cref="Enqueue"/>.</summary>
    public void Save(PendingRequest request)
    {
        if (request.Body().Length > BodyLimit)
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        var all = LoadAll().ToList();
        var index = all.FindIndex(x => x.RequestId == request.RequestId);
        if (index >= 0)
        {
            if (!all[index].SameRequest(request))
                throw new OutboxException(OutboxException.Problem.PendingRequest);
            all[index] = request;
        }
        else if (all.Any(x => x.Scope == request.Scope))
        {
            throw new OutboxException(OutboxException.Problem.PendingRequest);
        }
        else
        {
            all.Add(request);
        }
        WriteAll(all);
    }

    /// <summary>Removes the saved request once its receipt came. Another request is not this one's to remove.</summary>
    public void Clear(Guid requestId)
    {
        var all = LoadAll().ToList();
        if (all.Count == 0) return;
        var index = all.FindIndex(x => x.RequestId == requestId);
        if (index < 0) throw new OutboxException(OutboxException.Problem.PendingRequest);
        all.RemoveAt(index);
        WriteAll(all);
    }

    /// <summary>Removes the saved requests that <paramref name="requestIds"/> names, in one write: the ones that can never
    /// go (another hub's, another generation's). A request that the file does not hold is no fault here.</summary>
    public void Clear(IReadOnlySet<Guid> requestIds)
    {
        var all = LoadAll();
        var kept = all.Where(x => !requestIds.Contains(x.RequestId)).ToList();
        if (kept.Count != all.Count) WriteAll(kept);
    }

    /// <summary>The hub refused the text because it holds a registered login (422): the saved text goes, and the
    /// request stays as a refusal for the owner to see. <paramref name="clearDrafts"/> removes the app's drafts first,
    /// because the hub does not say which part was the secret. The requests of its scope behind it never went, and
    /// leave with their words (<see cref="WithoutSecret"/>); every other scope's requests stay as they are, with the
    /// receipts that they wait for.
    ///
    /// **A new file that cannot be written (a full disk) never costs the file** (R23's readers of round 4): the scrubbed
    /// queue goes over the file's own bytes (<see cref="Overwrite"/>), which needs no new block of the disk, and no word
    /// of the refused scope stays there. Where the refused request with its refusal is longer than the bytes that it and
    /// its scope had, it leaves the file, and the requests of the other scopes stay. The file is never removed while
    /// another scope's request is in it: it is that request's only copy. A throw: not even that write went, and the file
    /// is as it was.</summary>
    public PendingRequest RejectSecret(Guid requestId, Action clearDrafts) => RejectSecret(requestId, clearDrafts, out _);

    /// <summary><see cref="RejectSecret(Guid, Action)"/>, with the requests that the file holds after it.</summary>
    public PendingRequest RejectSecret(Guid requestId, Action clearDrafts, out IReadOnlyList<PendingRequest> kept)
    {
        clearDrafts();
        kept = WithoutSecret(LoadAll(), requestId, out var refused);
        try
        {
            WriteAll(kept);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            if (!Overwrite(kept))
            {
                kept = kept.Where(r => r.RequestId != requestId).ToList();
                if (!Overwrite(kept)) throw;
            }
        }
        return refused;
    }

    /// <summary>**<paramref name="requests"/> written over the file's own bytes**, with spaces after them up to its
    /// length, which a reader of JSON takes as nothing: no new file and no new block, so it goes on a full disk, and no
    /// byte of before stays in the file. No request: the file goes. False when they do not fit in its length.</summary>
    private bool Overwrite(IReadOnlyList<PendingRequest> requests)
    {
        if (requests.Count == 0)
        {
            System.IO.File.Delete(File);
            return true;
        }
        var encoded = Encode(requests);
        using var stream = new FileStream(File, FileMode.Open, FileAccess.ReadWrite, FileShare.None);
        if (encoded.Length > stream.Length) return false;
        var bytes = new byte[stream.Length];
        encoded.CopyTo(bytes, 0);
        Array.Fill(bytes, (byte)' ', encoded.Length, bytes.Length - encoded.Length);
        stream.Write(bytes);
        stream.Flush(flushToDisk: true);
        return true;
    }

    /// <summary>The requests after a 422 of <paramref name="requestId"/>: that one in its place with no words and with its
    /// refusal, without the later requests of its scope, which never went; the other scopes' requests as they are.</summary>
    public static IReadOnlyList<PendingRequest> WithoutSecret(IReadOnlyList<PendingRequest> all, Guid requestId,
                                                              out PendingRequest refused)
    {
        refused = all.FirstOrDefault(x => x.RequestId == requestId) is { } found
            ? found with { Text = "", ProposalText = null, Refusal = "The hub refused registered login text (422). Saved text and drafts were removed." }
            : throw new OutboxException(OutboxException.Problem.InvalidRecord);
        var scope = refused.Scope;
        var kept = new List<PendingRequest>();
        var behind = false;
        foreach (var item in all)
        {
            if (item.RequestId == requestId)
            {
                kept.Add(refused);
                behind = true;
            }
            else if (!(behind && item.Scope == scope))
            {
                kept.Add(item);
            }
        }
        return kept;
    }

    /// <summary>The file: no file for no request; one request alone as the record that every version reads (the
    /// one-request outbox before the scopes), so that an older version still opens it after a downgrade; two or more in
    /// their scopes' lanes (version 2). <paramref name="admitting"/>: a new request enters (<see cref="Enqueue"/>), and
    /// the file may hold at most <see cref="QueuedLimit"/> with it.</summary>
    private void WriteAll(IReadOnlyList<PendingRequest> requests, bool admitting = false)
    {
        if (requests.Count == 0)
        {
            if (System.IO.File.Exists(File)) System.IO.File.Delete(File);
            return;
        }
        var encoded = Encode(requests);
        if (admitting && encoded.Length > QueuedLimit)
            throw new OutboxException(OutboxException.Problem.QueueFull);
        if (encoded.Length > RecordLimit)
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        Write(encoded);
    }

    /// <summary>The bytes of one or more requests (<see cref="WriteAll"/>).</summary>
    private static byte[] Encode(IReadOnlyList<PendingRequest> requests)
    {
        if (requests.Count == 1)
            return JsonSerializer.SerializeToUtf8Bytes(requests[0].ToRecord(), CoreJson.Default.PendingRequestRecord);
        var order = new List<OutboxScope>();
        var grouped = new Dictionary<OutboxScope, List<PendingRequestRecord>>();
        foreach (var item in requests)
        {
            var scope = item.Scope;
            if (!grouped.TryGetValue(scope, out var list))
            {
                list = [];
                grouped[scope] = list;
                order.Add(scope);
            }
            list.Add(item.ToRecord());
        }
        var lanes = order.Select(s => new OutboxLaneRecord(s.Kind, grouped[s], s.Agent, s.Id)).ToList();
        return JsonSerializer.SerializeToUtf8Bytes(new OutboxEnvelopeRecord(2, lanes), CoreJson.Default.OutboxEnvelopeRecord);
    }

    private void Write(byte[] data)
    {
        var folder = Path.GetDirectoryName(Path.GetFullPath(File))!;
        if (OperatingSystem.IsWindows()) Directory.CreateDirectory(folder);
        else Directory.CreateDirectory(folder, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        var temporary = File + ".new";
        var options = new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write };
        if (!OperatingSystem.IsWindows()) options.UnixCreateMode = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        using (var stream = new FileStream(temporary, options))
        {
            stream.Write(data);
            stream.Flush(flushToDisk: true);
        }
        System.IO.File.Move(temporary, File, overwrite: true);
    }
}
