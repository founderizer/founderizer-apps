using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.Json;

namespace Founderizer.Core;

/// <summary>What the owner does to a task from a device: its control (pause, stop, resume) and its guidance.</summary>
public enum TaskControl { Pause, Stop, Resume, ResumeCheck }

/// <summary>The owner commands that a device may send (hub.py DEVICE_PATHS: POST /ui/tasks; DEVICE_NEED: POST
/// /ui/needs/&lt;id&gt;, its /secret and its /talk), as FleetCore's OwnerCommand writes them.</summary>
public sealed record OwnerCommand
{
    public string Kind { get; }
    public long Target { get; }
    public long Attempt { get; }
    public TaskControl Action { get; }

    private OwnerCommand(string kind, long target, long attempt = 0, TaskControl control = TaskControl.Pause)
    {
        Kind = kind;
        Target = target;
        Attempt = attempt;
        Action = control;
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

    public string Route => Kind switch
    {
        "steer" => $"ui/tasks/{Target}/steer",
        TalkKind => $"ui/needs/{Target}/talk",
        _ => $"ui/tasks/{Target}/control",
    };

    /// <summary>The hub feature that this command needs.</summary>
    public string RequiredFeature => Kind switch
    {
        "steer" => "task_steering",
        TalkKind => NeedClarify.Feature,
        _ => "task_controls",
    };

    public string ActionName => Action switch
    {
        Core.TaskControl.Pause => "pause",
        Core.TaskControl.Stop => "stop",
        Core.TaskControl.Resume => "resume",
        _ => "resume_check",
    };

    internal static OwnerCommand? FromRecord(string? kind, long target, long attempt, string? action) => kind switch
    {
        null => null,
        "steer" => Steer(target, attempt),
        TalkKind => Talk(target),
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
                                     string? signature = null, IEnumerable<long>? steps = null, bool stepsWithWords = false) =>
        new()
        {
            RequestId = Guid.NewGuid(),
            Hub = hub,
            Database = database,
            Client = client,
            NeedId = needId,
            Choice = needId is null ? null : choice,
            Choices = needId is null || choice is not null || choices is null
                ? null : choices.Distinct().Order().ToArray(),
            // (no empty list, which the hub refuses: his words at the first question are a plain answer)
            Steps = needId is null || choice is not null || choices is not null || steps?.ToArray() is not { Length: > 0 } pressed
                ? null : pressed,
            StepsWithWords = needId is not null && choice is null && choices is null && steps?.Any() == true && stepsWithWords,
            Recipient = recipient,
            Command = command,
            ReplacesRequestId = replacesRequestId,
            Attachments = attachments?.ToArray() ?? [],
            Statement = needId is null || signature is null ? null : statement,
            Signature = needId is null || statement is null ? null : signature,
            Text = text,
            CreatedAt = DateTimeOffset.UtcNow,
        };

    public string RequestIdText => RequestId.ToString("D");

    /// <summary>An answer to a request in his own words, or with files alone (PendingRequest.answersInWords): no option
    /// that he pressed or ticked, and no whole press of a card with steps (steps-build-design.md, section 2).</summary>
    public bool AnswersInWords => NeedId is not null && Command is null && Choice is null && Choices is null &&
                                  (Steps is null || StepsWithWords);

    /// <summary>The item that this request is his message under (Needs clarification, <see cref="OwnerCommand.Talk"/>),
    /// or null for every other request (PendingRequest.talkNeed). It is no answer: its NeedId is null.</summary>
    public long? TalkNeed => Command is { Kind: OwnerCommand.TalkKind } talk ? talk.Target : null;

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
                default:
                    fields["action"] = command.ActionName;
                    fields["note"] = Text;
                    break;
            }
            return Write(fields);
        }
        if (Choice is { } choice && NeedId is not null) fields["choice"] = choice;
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
        Choice == other.Choice && (Steps ?? []).SequenceEqual(other.Steps ?? []) && (Steps is null) == (other.Steps is null) &&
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
        StepsWithWords ? true : null);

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
            Choices = r.Choices,
            Recipient = r.Recipient,
            Command = OwnerCommand.FromRecord(r.Command, r.CommandTarget, r.CommandAttempt, r.CommandAction),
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
    bool? StepsWithWords = null);

/// <summary>Why the outbox refused (FleetCore's OutboxError).</summary>
public sealed class OutboxException(OutboxException.Problem problem) : Exception(problem switch
{
    Problem.PendingRequest => "Another saved request is waiting for a receipt.",
    _ => "The saved request cannot be read. Sending is blocked to prevent a duplicate.",
})
{
    public enum Problem { PendingRequest, InvalidRecord }
    public Problem Kind { get; } = problem;
}

/// <summary>One saved request at a time, in one file, until its receipt (FleetCore's Outbox). A second request waits until
/// the first is confirmed or cleared, so no write goes twice and none is lost across a restart.</summary>
public sealed class Outbox(string file)
{
    public const int RecordLimit = 262_144;
    public const int BodyLimit = 65_536;
    public string File { get; } = file;

    /// <summary>The command kind of an outbox record that no write makes any more and that is dropped when it is read.</summary>
    internal const string DroppedKind = "need_talk";

    public PendingRequest? Load()
    {
        if (!System.IO.File.Exists(File)) return null;
        var data = System.IO.File.ReadAllBytes(File);
        if (data.Length > RecordLimit) throw new OutboxException(OutboxException.Problem.InvalidRecord);
        try
        {
            var record = JsonSerializer.Deserialize(data, CoreJson.Default.PendingRequestRecord)
                         ?? throw new OutboxException(OutboxException.Problem.InvalidRecord);
            if (record.Command == DroppedKind)
            {
                // A question about a request that a build saved before Discuss left the product (owner API 1.158). The
                // hub serves that route again since owner API 1.272, and this app's message under a card is a command of
                // its own kind (OwnerCommand.Talk); such a question is stale, so it is dropped here, with no word to the
                // owner, and never goes again.
                System.IO.File.Delete(File);
                return null;
            }
            return PendingRequest.FromRecord(record);
        }
        catch (JsonException)
        {
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        }
    }

    /// <summary>Keeps the request. The same request again is kept again; another one is refused while one waits.</summary>
    public void Save(PendingRequest request)
    {
        var encoded = JsonSerializer.SerializeToUtf8Bytes(request.ToRecord(), CoreJson.Default.PendingRequestRecord);
        if (encoded.Length > RecordLimit || request.Body().Length > BodyLimit)
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        if (Load() is { } existing && !existing.SameRequest(request))
            throw new OutboxException(OutboxException.Problem.PendingRequest);
        Write(encoded);
    }

    /// <summary>Removes the saved request once its receipt came. Another request is not this one's to remove.</summary>
    public void Clear(Guid requestId)
    {
        if (Load() is not { } request) return;
        if (request.RequestId != requestId) throw new OutboxException(OutboxException.Problem.PendingRequest);
        System.IO.File.Delete(File);
    }

    /// <summary>The hub refused the text because it holds a registered login (422): the saved text goes, and the request
    /// stays as a refusal for the owner to see. <paramref name="clearDrafts"/> removes the app's drafts, because the hub
    /// does not say which part was the secret.</summary>
    public PendingRequest RejectSecret(Guid requestId, Action clearDrafts)
    {
        clearDrafts();
        if (Load() is not { } request || request.RequestId != requestId)
            throw new OutboxException(OutboxException.Problem.InvalidRecord);
        var refused = request with
        {
            Text = "",
            Refusal = "The hub refused registered login text (422). Saved text and drafts were removed.",
        };
        try
        {
            Write(JsonSerializer.SerializeToUtf8Bytes(refused.ToRecord(), CoreJson.Default.PendingRequestRecord));
        }
        catch (IOException)
        {
            System.IO.File.Delete(File);    // the refusal is definitive: deleting this record cannot replay work
        }
        return refused;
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
