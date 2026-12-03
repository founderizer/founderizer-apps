using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Founderizer.Core;

// The answers of the device routes (hub.py DEVICE_PATHS), field for field as the Swift decoders read them:
// app/ios/Sources/MobileAPI.swift for the phone's own reads, and FleetCore's models where the hub sends the same rows.
//
// The rules of a Swift `Decodable`, kept by CoreJson's options: a field that is not optional must be there and must not
// be null (RespectRequiredConstructorParameters and RespectNullableAnnotations), an optional one may be absent or null
// (a default of null), a number is never read from text (Strict), and a field that this side does not know is skipped.
// Each record's own checks (sizes, unique ids, the generation) are in HubDecode, as in the Swift decoders.

/// <summary>GET /ui/mobile: the heads of the whole fleet, with an ETag (MobileSnapshot).</summary>
public sealed record MobileSnapshot(
    long SchemaVersion,
    string Db,
    double Time,
    IReadOnlyList<MobileAgent> Agents,
    IReadOnlyList<OwnerNeed> Needs,
    IReadOnlyList<MobileTaskHead> Tasks,
    IReadOnlyList<MobileTaskHead> Recent,
    IReadOnlyList<TaskHold> Holds,
    IReadOnlyList<TaskOutcome> Outcomes,
    ManagerWarning? ManagerWarning = null,
    IReadOnlyList<string>? UiFeatures = null,
    IReadOnlyList<OwnerNeed>? AnsweredNeeds = null,
    MobileCounts? Counts = null,
    string? Token = null,
    string? EndedMark = null)
{
    /// <summary>The sequence of this mobile reading on a hub with state streaming.</summary>
    public long? Seq { get; init; }

    [JsonIgnore] internal (WeakReference<MobileSnapshot> Previous, IReadOnlySet<long> Tasks)? TaskChanges { get; init; }

    /// <summary>The hub's change token as one that the wait can ask from, or null.</summary>
    public LiveToken? LiveToken => Core.LiveToken.Parse(Token);

    /// <summary>**The Needs-you items that this reading left out** (FleetCore's <c>SoftList</c>, its <c>$needs</c>): the rows of
    /// <c>needs</c> and <c>answered_needs</c> that did not decode, which <see cref="HubDecode.Snapshot"/> left out so that the
    /// rest of the reading stays (Founderizer 0.1.527 on the Mac and the iPhone). 0 for a reading that read whole.</summary>
    [JsonIgnore] public int NeedsLeftOut { get; init; }

    /// <summary>One log line for each item left out: its list, its place, its id when the id reads and the field that did
    /// not decode, never a value of it.</summary>
    [JsonIgnore] public IReadOnlyList<string> LeftOutLines { get; init; } = [];

    /// <summary>The reading left out an item that did not decode (the Mac's <c>leavesNeedsOut</c>).</summary>
    [JsonIgnore] public bool LeavesNeedsOut => NeedsLeftOut > 0;

    /// <summary>**This item can be one that the reading left out** (the Mac's rule of 8a3ad1a0c): the reading left one out,
    /// and it shows this one in neither list. An item that it shows, open or answered, is known; while it can be left
    /// out, its absence proves nothing, and no place takes it for answered or gone.</summary>
    public bool MayBeLeftOut(long need) =>
        LeavesNeedsOut && !Needs.Any(n => n.Id == need) && AnsweredNeeds?.Any(n => n.Id == need) != true;

    /// <summary>The hub serves this owner feature.</summary>
    public bool Offers(string feature) => UiFeatures is not null && UiFeatures.Contains(feature);

    /// <summary>This hub takes a message to this agent: the route is there and the agent is active (canChat).</summary>
    public bool CanChat(string name)
    {
        MobileAgent? agent = null;
        foreach (var a in Agents) if (a.Name == name) { agent = a; break; }
        if (agent is null) return false;
        return (name == "manager" || Offers("direct_chat")) && agent.DirectChat != false && agent.Active != false;
    }
}

public sealed record MobileCounts(long TasksOpen, long NeedsOpen, long Messages, long Reports);

/// <summary>One agent's row of GET /ui/mobile (MobileAgent). `can` is its Tools boxes (team.json `can`): without "shell",
/// a worker's or a lead's sessions record no outcome, and the owner checks its tasks' unknown outcomes
/// (<see cref="TaskOutcome.ShellOff"/>). Null from a hub that does not send it, which reads as [], as the hub sends a
/// missing list. `alive` is the sessions that its helper lists, comma-separated ("manager,owner-chat"): the setup of the
/// owner's computer reads it for the end of a manager's first setup (step 2, piece L4). `spelling` is its name as the
/// owner typed it (hub feature `agent_spelling`), which <see cref="AgentBook"/> takes only from a hub that serves the
/// feature.</summary>
public sealed record MobileAgent(
    string Name,
    string Role,
    string Runtime,
    long OpenTasks,
    IReadOnlyList<MobileUsageWindow> Usage,
    string? Title = null,
    bool? Active = null,
    bool? DirectChat = null,
    double? LastSeen = null,
    RuntimeLimit? Limit = null,
    MobilePreview? Last = null,
    string? Machine = null,
    double? TurnEndedAfter = null,
    double? WaitsSince = null,
    bool? ChatUndelivered = null,
    IReadOnlyList<string>? Can = null,
    string? Alive = null,
    [property: JsonPropertyName("spelling")] JsonElement? RawSpelling = null)
{
    /// <summary>Its name as the owner typed it, or null: a value that is no text is none, as FleetCore's `try?` reads it,
    /// and never refuses the reading.</summary>
    [JsonIgnore] public string? Spelling => RawSpelling is { ValueKind: JsonValueKind.String } text ? text.GetString() : null;

    /// <summary>The helper answered in the last minute of the hub's own clock (helperIsRecent).</summary>
    public bool HelperIsRecent(double serverTime) =>
        LastSeen is { } seen && serverTime - seen >= -5 && serverTime - seen < 60;
}

public sealed record MobileUsageWindow(string? Label = null, double? UsedPercent = null, double? ResetsAt = null);

/// <summary>The newest line of one conversation: who wrote it (`owner` or `agent`), when, and its first characters. On a hub
/// with `message_hands` (owner API 1.332), his line's hand and its AI's program (<see cref="OwnerHand"/>); null on an
/// agent's line, on a row from before owner API 1.289 and from a hub before the feature.</summary>
public sealed record MobilePreview(double Ts, string Side, string Preview, string? Hand = null, string? Runtime = null);

/// <summary>A task's head: no details, done-when or result, which come with the task itself (MobileTaskHead). `limit` is the
/// usage-limit hold that keeps this task waiting now (owner API 1.330, feature `task_limit`), or null: read it through
/// <see cref="TaskLimit"/>.</summary>
public sealed record MobileTaskHead(
    long Id,
    string Title,
    string State,
    string Owner,
    string Requester,
    long Attempt,
    double Created,
    string? Goal = null,
    string? Needs = null,
    long? Accepted = null,
    double? Started = null,
    double? LastActivity = null,
    double? Delivered = null,
    double? CheckedAt = null,
    string? WaitingOn = null,
    long? Follows = null,
    double? StalledSince = null,
    long? NudgeLevel = null,
    double? MissingSince = null,
    bool? Works = null,
    string? Doing = null,
    double? ParkedUntil = null,
    long? Parent = null,
    long? TriggerId = null,
    RuntimeLimit? Limit = null)
{
    public bool IsTerminal => State is "completed" or "failed" or "rejected" or "canceled";
}

/// <summary>GET /ui/mobile/chat/&lt;agent&gt;: one page of a conversation, oldest first (MobileChatPage).</summary>
public sealed record MobileChatPage(string Db, string Agent, IReadOnlyList<MobileChatItem> Items, double Cursor);

/// <summary>One line of a conversation: a message of the owner, or a report of the agent (MobileChatItem). Its `id` is a
/// message's request UUID or a report's number; <see cref="Key"/> holds either as text. A message's `hand` and `runtime`:
/// the hand that sent it and the program of the AI session that sent it (owner feature `message_hands`,
/// <see cref="OwnerHand"/>); null on a row from before owner API 1.289, from a hub without the feature, and on a report.</summary>
public sealed record MobileChatItem(
    string Kind,
    double Ts,
    [property: JsonPropertyName("id")] JsonElement RawId,
    string Text,
    string? Client = null,
    double? ReadAt = null,
    string? Replaces = null,
    string? About = null,
    string? InReplyTo = null,
    [property: JsonPropertyName("attachments")] IReadOnlyList<MessageAttachment>? RawAttachments = null,
    bool? Pushed = null,
    long? AnswerTo = null,
    double? Edited = null,
    string? Hand = null,
    string? Runtime = null)
{
    /// <summary>A message's request UUID, or a report's number as text. Set by HubDecode.</summary>
    [JsonIgnore] public string Key { get; init; } = "";
    /// <summary>The files that went with the owner's message; none from a hub without them.</summary>
    [JsonIgnore] public IReadOnlyList<MessageAttachment> Attachments => RawAttachments ?? [];
    [JsonIgnore] public string Id => Kind + "-" + Key;
    [JsonIgnore] public bool IsFromAgent => Kind == "report";
    [JsonIgnore] public bool IsPushed => Pushed == true;
    /// <summary>His words on their way, which the chat itself draws until the hub's copy comes (the Mac's event 0).</summary>
    [JsonIgnore] public bool OnItsWay { get; init; }
}

/// <summary>GET /ui/mobile/task/&lt;id&gt;: the task itself, its notes after the cursor, its holds and outcomes.</summary>
public sealed record MobileTaskPage(
    string Db,
    FleetTask Task,
    IReadOnlyList<ProgressNote> Notes,
    IReadOnlyList<TaskHold> Holds,
    IReadOnlyList<TaskOutcome> Outcomes,
    long Cursor,
    IReadOnlyList<TaskPermission>? Permissions = null,
    IReadOnlyList<TaskSteer>? Steers = null,
    IReadOnlyList<MobileTaskHead>? Subtasks = null,
    MobileTaskHead? ParentTask = null);

/// <summary>A task in full (FleetCore's FleetTask). `goal` must be there and may be null, which reads as none. `limit`: as the
/// head's (<see cref="MobileTaskHead"/>).</summary>
public sealed record FleetTask(
    long Id,
    string Title,
    string Details,
    string DoneWhen,
    string Needs,
    string? Goal,
    string Owner,
    string Requester,
    string State,
    double Created,
    long Attempt,
    long Restarts,
    long NudgeLevel,
    long StopSent,
    long? GoalId = null,
    long? TriggerId = null,
    long? TriggerRun = null,
    string? Project = null,
    string? Why = null,
    long? Parent = null,
    long? Follows = null,
    double? Started = null,
    double? LastActivity = null,
    double? Delivered = null,
    double? CheckedAt = null,
    double? MissingSince = null,
    string? LastTool = null,
    string? Outcome = null,
    string? What = null,
    [property: JsonPropertyName("where_")] string? Where = null,
    string? How = null,
    string? CheckNote = null,
    string? WaitingOn = null,
    string? CaseId = null,
    long? Accepted = null,
    string? LivePath = null,
    double? ParkedUntil = null,
    double? StalledSince = null,
    string? StalledReason = null,
    RuntimeLimit? Limit = null)
{
    public bool IsTerminal => State is "completed" or "failed" or "rejected" or "canceled";
    /// <summary>The goal in words, "" for none.</summary>
    public string GoalText => Goal ?? "";
}

public sealed record ProgressNote(long Id, long Task, string Agent, double Ts, string Text);

public sealed record TaskHold(
    long Id,
    long Task,
    string Kind,
    string State,
    long Attempt,
    string? Detail = null,
    double? Released = null,
    string? ResumeMode = null,
    string? By = null);

public sealed record TaskOutcome(long Id, long Task, long Attempt, string Title, string Kind, string State,
                                 string? Note = null, string? Checker = null)
{
    /// <summary>Whether the owner checks this action, and not its agent (FleetCore's TaskOutcome.waitsOnOwner; the owner,
    /// 19 November 2026, of an orange check on a task whose new session had not started yet: "who needs to check?"): its
    /// outcome is not known, and no session of the task's agent comes to check it, because a hold that is not released
    /// holds the task (any hold), the task has ended (<paramref name="taskEnded"/> null: the reading has no such task,
    /// which counts as ended), or its agent's sessions cannot record a finding (<paramref name="shellOff"/>). While the
    /// task runs or waits for its next session, each new session of its agent gets the list of these actions first and
    /// records each one, so no Needs-you row, count or orange line asks the owner. A hub that says who checks it
    /// decides alone, as on the Mac (<paramref name="routed"/>: the hub serves <see cref="RoutedFeature"/>, and the row
    /// has its <see cref="Checker"/>, owner API 1.324: "" the task's own agent, an agent's name, or "owner"): only
    /// "owner" is the owner's, because the hub gives a check that the task's agent cannot make to its requester first.
    /// A null Checker, or a hub that does not serve the name (an older one, or one that went back to an older release
    /// and still sends the column), keeps the rule above. The hub's owner_count, the number on the phone's icon, counts
    /// the same rows.</summary>
    public bool WaitsOnOwner(IReadOnlyList<TaskHold> holds, bool? taskEnded, bool shellOff, bool routed = false) =>
        routed && Checker is not null
            ? State == "unknown" && Checker == "owner"
            : State == "unknown" && (shellOff || taskEnded != false || holds.Any(h => h.Task == Task && h.State != "released"));

    /// <summary>The feature name of a hub that gives each unknown outcome its <see cref="Checker"/>.</summary>
    public const string RoutedFeature = "outcome_checks";

    /// <summary>Whether the sessions of an agent with this role and these Tools boxes have no resolve_outcome (FleetCore's
    /// TaskOutcome.shellOff): a worker's or a lead's whose Shell box is off, as the hub's shell_off reads it. A manager's
    /// sessions always have it. Null boxes read as not off; <see cref="Activity.ShellOff"/> gives a missing list as [],
    /// as the iPhone does.</summary>
    public static bool ShellOff(string? role, IReadOnlyList<string>? can) =>
        role is "worker" or "lead" && can is not null && !can.Contains("shell");
}

public sealed record RuntimeLimit(double Since, double Until, bool ResetKnown, long? Task = null);

public sealed record ManagerWarning(string Kind, double Since);

/// <summary>The mark of a file where no picture shows: a picture's, a PDF's, a ZIP's, or a text's.</summary>
public enum FileSymbol { Picture, Pdf, Zip, Text }


/// <summary>One asking agent's own words behind Details (owner feature `need_question_fold`, API 1.427), shown inside a
/// closed fold (`&lt;Agent&gt;'s question`).</summary>
public sealed record NeedAskedQuestion(string Agent, string Text);

/// <summary>One Needs-you item (FleetCore's OwnerNeed). `secret` is read leniently, as Swift's NeedSecret reads it: see
/// <see cref="NeedSecret.From"/>. `replaced_by` (owner API 1.274) is the id of the item that took this one's place (the
/// manager raised it again with `replaces`, or a new plan of team changes replaced it), whose answer is the hub's own
/// words; null on every other item and from a hub before that version. No page draws a card for it
/// (<see cref="Activity.Drawn"/>). `team_state`, `team_reason` and `task` (owner API 1.280, feature `need_marks`) say what
/// an answered card's mark stands on (<see cref="AnswerMark"/>): where a team card's plan stands after his yes ("making",
/// "made", "not_made", else null), the hub's words for a plan that it did not make, and the task that his answer lets go
/// on. They are no words of the card: no check of a pressed card compares them, as none compares `recommended`. `give`
/// (the lane "Give on a card") is the grant that the item's first option makes, read only for whether it is there
/// (<see cref="Gives"/>).
/// `pictures` (owner API 1.285, feature `need_pictures`): one picture for each option,
/// in the order of `options`, as a file of a message is; null for an item with none and from a hub before that version.
/// All or none: the hub gives null when the bytes of one picture are gone. A card draws them only as
/// <see cref="NeedPictures.Drawn"/> says, and the answer does not change: a press of an option's words sends its
/// index.
/// `clarify` and `talk` (owner API 1.272, feature `need_clarify`): the card takes his message under it now
/// (<see cref="Clarifies"/>), and his talk with the manager there, oldest first (<see cref="NeedMessage"/>); a hub with
/// `need_talk` alone sends `talk` empty, and one before it none.
/// `steps` and `steps_chosen` (owner API 1.404, feature `need_steps`): the two or three questions of a card with steps,
/// and the indexes that he pressed, one for each question pressed; null on every other card and from a hub before that
/// version. They are read leniently, as `secret` is: a value that does not read gives the card of before
/// (<see cref="CardQuestions.Of"/>), never a failed read of the whole state.
/// `recommended` (owner API 1.269, feature `need_recommended`): the answer that the agent that raised the item
/// recommends, one of `options` word for word or, on an item with no options, a line of its own words; null on an item
/// with none (<see cref="NeedRecommended"/>). No check of a pressed card compares it.</summary>
/// <summary>One diff row inside a read-only `change` proposal (owner API 1.429, feature `need_proposal`).</summary>
public sealed record NeedProposalChange(string Name, string Old, string New);

/// <summary>Hub send receipt stored on a hub-executed `draft` proposal once sent (owner API 1.429).</summary>
public sealed record NeedProposalSent(
    string State,
    string? GmailId = null,
    string? Thread = null,
    string? Account = null,
    IReadOnlyList<string>? To = null,
    bool? Edited = null,
    string? Text = null,
    string? Error = null);

/// <summary>Structured proposal shown above the options on a Needs-you card (owner API 1.429, feature `need_proposal`).</summary>
public sealed record NeedProposal(
    string Kind,
    bool? HubExec = null,
    string? Account = null,
    IReadOnlyList<string>? To = null,
    IReadOnlyList<string>? Cc = null,
    IReadOnlyList<string>? Bcc = null,
    string? ReplyTo = null,
    string? Subject = null,
    string? Text = null,
    IReadOnlyList<string>? Attachments = null,
    string? Where = null,
    IReadOnlyList<NeedProposalChange>? Changes = null,
    NeedProposalSent? Sent = null)
{
    public const string Feature = "need_proposal";
    [JsonIgnore] public bool IsDraft => Kind == "draft";
    [JsonIgnore] public bool IsChange => Kind == "change";
    [JsonIgnore] public bool HubExecSend => IsDraft && HubExec == true;
}

public sealed record OwnerNeed(
    long Id,
    string Title,
    string Why,
    string Todo,
    double Raised,
    string By,
    string? Answer = null,
    double? Answered = null,
    IReadOnlyList<string>? Options = null,
    long? Chosen = null,
    string? Kind = null,
    long? Conversation = null,
    long? Question = null,
    [property: JsonPropertyName("secret")] JsonElement? RawSecret = null,
    string? DoorCall = null,
    string? DoorFleet = null,
    string? DoorHost = null,
    string? DoorScript = null,
    string? GithubApp = null,
    long? AddDevice = null,
    string? Details = null,
    IReadOnlyList<NeedAskedQuestion>? AskedQuestions = null,
    bool? Multi = null,
    IReadOnlyList<long>? Chose = null,
    long? ReplacedBy = null,
    string? TeamState = null,
    string? TeamReason = null,
    long? Task = null,
    [property: JsonPropertyName("give")] JsonElement? RawGive = null,
    IReadOnlyList<MessageAttachment>? Pictures = null,
    bool? Clarify = null,
    IReadOnlyList<NeedMessage>? Talk = null,
    bool? Team = null,
    [property: JsonPropertyName("steps")] JsonElement? RawSteps = null,
    [property: JsonPropertyName("steps_chosen")] JsonElement? RawStepsChosen = null,
    string? Recommended = null,
    NeedProposal? Proposal = null,
    double? LaterUntil = null)
{
    [JsonIgnore] public bool IsOpen => Answered is null && Answer is null;
    public bool IsLater(double? now = null) => IsOpen && LaterUntil is { } until && (now is null || until > now.Value);
    public bool IsActiveOpen(double? now = null) => IsOpen && !IsLater(now);

    /// <summary>The card takes his message under it now (OwnerNeed.clarifies): an open item that the hub says takes one
    /// (`clarify`), on a hub that names <see cref="NeedClarify.Feature"/>. The hub says false for a key request, which
    /// has its own Needs clarification, for a conversation's item, which is that person's question, and for an item
    /// that another agent than the manager raised.</summary>
    public bool Clarifies(MobileSnapshot? fleet) => IsOpen && Clarify == true && fleet?.Offers(NeedClarify.Feature) == true;

    /// <summary>His talk under the card as the hub gives it (OwnerNeed.shownTalk): on a hub that names the feature, the
    /// whole talk, open or answered, also where the card takes no more of it; none on a hub without it.</summary>
    public IReadOnlyList<NeedMessage> ShownTalk(MobileSnapshot? fleet) =>
        fleet?.Offers(NeedClarify.Feature) == true ? Talk ?? [] : [];
    [JsonIgnore] public NeedSecret? Secret => NeedSecret.From(RawSecret);
    /// <summary>Its first option gives a grant (OwnerNeed.give): Give, whose press makes the grant with his answer.</summary>
    [JsonIgnore] public bool Gives => RawGive is { ValueKind: JsonValueKind.Object };
    /// <summary>A key that he saved answered this secret request (OwnerNeed.answeredWithKey), or he answered it in his own
    /// words (Needs clarification, `clarified`), which the Mac counts as words (OwnerNeed.answeredInWords): neither card
    /// has the mark of an answered card (<see cref="AnswerMark"/>).</summary>
    [JsonIgnore] public bool AnsweredWithKeyOrWords =>
        AsksForSecret && !IsOpen && Secret is { } secret && (secret.Saved is not null || secret.Clarified);
    [JsonIgnore] public bool AsksForSecret => Kind == "secret";

    /// <summary>**Its first option starts a step that only the Mac's press starts** (FleetCore's
    /// `OwnerNeed.firstOptionStartsOnTheMac`, which the iPhone's `MobileStore.startsOnTheMac` holds to): an item of two
    /// options or more, which is no team yes, no full access and no give (FleetCore's `onlyOnAComputer`), whose first
    /// option makes a GitHub App in the account that `github_app` names (owner feature `door_setup`: GitHub's manifest
    /// flow, GitHubManifestFlow), or opens the Add device picture (`add_device` 1, owner feature `recovery_copy`). This
    /// app starts neither, and a press here answered the item with choice 0: the hub closed it, and nothing started. So
    /// the option stands, and no route of this app sends it; the other options and his own words still go.</summary>
    [JsonIgnore] public bool FirstOptionOnTheMac =>
        Choices.Count >= 2 && Team != true && DoorHost is not { Length: > 0 } && !Gives && (GithubApp is { Length: > 0 } || AddDevice == 1);

    /// <summary>Option <paramref name="choice"/> is one that only the Mac's press starts (<see cref="FirstOptionOnTheMac"/>).</summary>
    public bool OnlyOnTheMac(long choice) => choice == 0 && FirstOptionOnTheMac;

    /// <summary>**Option <paramref name="choice"/> is a yes that the owner's key signs** (FleetCore's onlyOnAComputer
    /// .fullAccess and .giveKey, and the door call's yes, which the Mac signs, DoorCallSigning and GrantSigning.cardGive):
    /// Run it once, the first option of an item with a door call (`door_call`); Full access on the door's server, the
    /// second option of an item with `door_host`; and Give of a key that stays the owner's, the first option of an item
    /// whose grant's first resource is a key (<see cref="GivesKey"/>). This PC signs none of them yet (piece U5e), and the
    /// hub refuses each with no signature (Give of a key: 409 NEED_GIVE_KEY_UNSIGNED).</summary>
    public bool SignedYes(long choice) =>
        choice == 0 && DoorCall is { Length: > 0 } && Choices.Count >= 2 ||
        choice == 1 && DoorHost is { Length: > 0 } && Choices.Count >= 2 ||
        choice == 0 && GivesKey;

    /// <summary>**Its Give gives a key that stays the owner's** (FleetCore's `onlyOnAComputer` `.giveKey`): an item of two
    /// options or more, no team card and no door card, whose grant's first resource is a key (`secret:`).</summary>
    [JsonIgnore] public bool GivesKey =>
        Choices.Count >= 2 && Team != true && DoorHost is not { Length: > 0 } && RawGive is { ValueKind: JsonValueKind.Object } give &&
        give.TryGetProperty("resources", out var resources) && resources.ValueKind == JsonValueKind.Array &&
        resources.GetArrayLength() > 0 && resources[0].ValueKind == JsonValueKind.String &&
        resources[0].GetString()!.StartsWith("secret:", StringComparison.Ordinal);

    /// <summary>**Option <paramref name="choice"/> has no action on this PC yet** (windows-app-plan-v2.md, U5's rule: "a
    /// card whose action the PC does not have yet shows its words and no action"; App shell's word of 29 November 2026: "a
    /// grey control is a control that does nothing"): a first option that only the Mac's press starts
    /// (<see cref="OnlyOnTheMac"/>), and a yes that the owner's key signs (<see cref="SignedYes"/>). The card draws no
    /// such option, and no route of the store sends it; its other options and his words still go.</summary>
    public bool NoAction(long choice) => OnlyOnTheMac(choice) || SignedYes(choice);
    [JsonIgnore] public bool TakesFiles => Conversation is null && !AsksForSecret;

    /// <summary>The task of the item stands on the front of its card, under the reason (OwnerNeed.taskInFront, Founderizer
    /// 0.1.239; the owner, 15 November 2026: "the task itself need to be very clear"): the words that an agent wrote as
    /// what he does. Not the hub's own sentence of a secret request or of a conversation's item (both have a kind), and
    /// not an item with a door call, whose yes signs a call by its hash: those keep their task behind Details. **Nor an
    /// item that carries its grant** (`give`; the Mac's taskInFront and NeedRequestCard.todo): Give is its step, and the
    /// hub's sentence about that press, which the card does not show at all, says nothing that the button does not.</summary>
    [JsonIgnore] public bool TaskInFront => Kind is null && DoorCall is null && !Gives;

    /// <summary>The options as one answer each, or none (OwnerNeed.choices): fewer than two, an empty label, a control
    /// character, or two that say the same thing make it no choice. One option is a choice on an item with one picture
    /// for it (owner API 1.285): one design to approve, whose no is his own words.</summary>
    [JsonIgnore]
    public IReadOnlyList<string> Choices
    {
        get
        {
            var given = new List<string>();
            foreach (var option in Options ?? []) given.Add(option.Trim());
            if (given.Count < (Pictures?.Count == given.Count ? 1 : 2)) return [];
            var seen = new HashSet<string>();
            foreach (var label in given)
            {
                if (label.Length == 0) return [];
                foreach (var c in label) if (c < 32 || c == 127) return [];
                if (!seen.Add(label.ToLowerInvariant())) return [];
            }
            return given;
        }
    }

    /// <summary>The options combine: he ticks any of them and sends them together.</summary>
    [JsonIgnore] public bool Combines => Multi == true && Choices.Count >= 2;

    /// <summary>He answered it in his own words (OwnerNeed.answeredInWords): no option pressed or ticked, and no secure
    /// form. **On a card with steps by the design's own rule** (steps-build-design.md, section 2): in words when the hub
    /// keeps no presses, or fewer than the card's questions that are not the one press of an option of the first question
    /// that ends the card (No); `chosen` is the first press of every answer there, also of words at a later question.</summary>
    [JsonIgnore]
    public bool AnsweredInWords
    {
        get
        {
            if (IsOpen || AsksForSecret) return false;
            var questions = CardQuestions.Of(this);
            if (questions.Count == 0) return Chosen is null && (Chose ?? []).Count == 0;
            var pressed = StepsChosen;
            if (pressed is null) return true;
            return pressed.Count < questions.Count && !(pressed.Count == 1 && CardQuestions.Ends(questions, (int)pressed[0]));
        }
    }

    /// <summary>The indexes that he pressed on a card with steps, one for each question pressed (`steps_chosen`), or null:
    /// a card with none, an answer that has none, and a value that does not read as a list of whole numbers.</summary>
    [JsonIgnore]
    public IReadOnlyList<long>? StepsChosen
    {
        get
        {
            if (RawStepsChosen is not { ValueKind: JsonValueKind.Array } raw) return null;
            var pressed = new List<long>();
            foreach (var item in raw.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Number || !item.TryGetInt64(out var index) || index < 0) return null;
                pressed.Add(index);
            }
            return pressed;
        }
    }

    /// <summary><paramref name="words"/> are an option of this request, or its ticked options as the hub joins them
    /// (OwnerNeed.offers): what a press writes as the answer. On a card with steps, the hub's text of a press: a line for
    /// each question with one of its options, or the one line of an option of the first question that ends the card
    /// (<see cref="CardQuestions.IsPress"/>).</summary>
    public bool Offers(string words)
    {
        if (CardQuestions.Of(this) is { Count: > 0 } questions) return CardQuestions.IsPress(questions, words);
        var choices = Choices;
        if (choices.Contains(words)) return true;
        var parts = words.Split("; ");
        return Combines && parts.Length > 1 && parts.All(choices.Contains);
    }
}

/// <summary>**Needs clarification on every card** (owner feature `need_clarify`, owner API 1.272; FleetCore's NeedClarify;
/// the owner, 20 November 2026: "a button link, that then shows the extra text input", and "Keep Your answer too"): under
/// his answer a quiet link opens one field, and his message there goes to the manager while the item stays open
/// (<see cref="OwnerCommand.Talk"/>). The manager's replies and his messages stand in the card over the answers
/// (<see cref="OwnerNeed.Talk"/>). His answer still closes the item.</summary>
public static class NeedClarify
{
    /// <summary>`ui_features` of a hub that takes his message under a card (`POST /ui/needs/&lt;id&gt;/talk`).</summary>
    public const string Feature = "need_clarify";
    /// <summary>The hub's most for one message (NEED_TALK_CHARS), as Python counts it: code points, not the characters
    /// that he sees.</summary>
    public const int Most = 2000;

    /// <summary>The length of a message as the hub counts it: its code points.</summary>
    public static int Length(string text)
    {
        var count = 0;
        foreach (var _ in text.EnumerateRunes()) count++;
        return count;
    }
}

/// <summary>One message of the talk under a card (FleetCore's NeedMessage): `who` is `owner` or the agent that replied.
/// The hub's receipt of his message carries the card's talk too. His line's hand and its AI's program, as on his
/// messages (owner feature `message_hands`, <see cref="OwnerHand"/>); null on an agent's reply.</summary>
public sealed record NeedMessage(string Who, string Text, double Ts, string? Hand = null, string? Runtime = null)
{
    [JsonIgnore] public bool FromOwner => Who == "owner";
}

/// <summary>What a secret request asks for (owner feature `secret_requests`). It names a secret and never holds a value.
/// A field that does not read is left out rather than failing the read, as in Swift. `clarified` (feature
/// `need_clarify`): he answered the request in his own words, with no key.</summary>
public sealed record NeedSecret(string Kind, string? Env, string? Site, IReadOnlyDictionary<string, string> Give,
                                string? Saved, bool Clarified = false)
{
    /// <summary>The secret of an item, or null. HubDecode refuses a `secret` that is neither an object nor null.</summary>
    public static NeedSecret? From(JsonElement? raw)
    {
        if (raw is not { ValueKind: JsonValueKind.Object } value) return null;
        string? Text(string name) =>
            value.TryGetProperty(name, out var field) && field.ValueKind == JsonValueKind.String ? field.GetString() : null;
        var kind = Text("kind") is "login" ? "login" : "api_key";
        var env = Text("env");
        if (env is not null && !Patterns.Variable().IsMatch(env)) env = null;
        var site = Text("site");
        if (site is not null && !IsAddress(site)) site = null;
        var give = new Dictionary<string, string>();
        if (value.TryGetProperty("give", out var grants) && grants.ValueKind == JsonValueKind.Object)
        {
            var all = true;
            foreach (var p in grants.EnumerateObject()) if (p.Value.ValueKind != JsonValueKind.String) all = false;
            if (all)
                foreach (var p in grants.EnumerateObject())
                    if (p.Value.GetString() is "use" or "read") give[p.Name] = p.Value.GetString()!;
        }
        var saved = Text("saved");
        if (saved is not null && !Patterns.SecretReference().IsMatch(saved)) saved = null;
        // The hub writes the time of his words there: any value says that words answered the request, as in Swift.
        var clarified = value.TryGetProperty("clarified", out var words) && words.ValueKind != JsonValueKind.Null;
        return new NeedSecret(kind, env, site, give, saved, clarified);
    }

    private static bool IsAddress(string text) =>
        System.Uri.TryCreate(text, System.UriKind.Absolute, out var uri) && (uri.Scheme is "https" or "http") &&
        uri.Host.Length > 0 && uri.UserInfo.Length == 0;
}

/// <summary>POST /ui/owner/enroll: this device's key, given once and never again.</summary>
public sealed record MobileEnrollment(string Device, string Label, string Key, double? Since = null);

/// <summary>GET /ui/owner/devices as a device reads it: `key` says that the hub has one, and is never a key.</summary>
public sealed record MobileDeviceList(string Db, IReadOnlyList<MobileDevice> Devices)
{
    public MobileDevice? ThisDevice
    {
        get
        {
            foreach (var d in Devices) if (d.ThisDevice == true) return d;
            return null;
        }
    }
}

/// <summary>One owner device. <see cref="Kind"/> (owner API 1.149): the kind of app that took its key, "iphone" or
/// "windows", null while it has none or on a hub of before the kind.</summary>
public sealed record MobileDevice(string Device, string Label, string Address, bool? Key = null, double? Since = null,
                                  double? LastSeen = null, bool? ThisDevice = null, string? Kind = null);

/// <summary>GET /ui/knowledge: one owner file with its text, which is untrusted display content.</summary>
public sealed record KnowledgeFile(string Db, string Path, string Title, string Text, string? Source = null);

/// <summary>The answer of GET /ui/wait.</summary>
public sealed record WaitAnswer(string Db, string Token);

/// <summary>The hub's receipt of POST /ui/messages and POST /ui/needs/&lt;id&gt; (FleetCore's SendReceipt).</summary>
public sealed record SendReceipt(
    bool Ok,
    string RequestId,
    long EventId,
    double Created,
    bool Replayed,
    string Client,
    string? Recipient = null,
    string? ReplacesRequestId = null,
    IReadOnlyList<long>? Attachments = null,
    double? ReadAt = null,
    bool? Edited = null,
    string? MessageRequestId = null);

/// <summary>GET /ui/mobile/ended (owner API 1.166): the head of every ended task, by id, with its schedule, and the
/// `ended_mark` of GET /ui/mobile that it is of. With `window=1` (owner API 1.270) the heads of the newest ids and
/// <see cref="Older"/>, where the others are; a reading that the store joined holds every head and no Older.</summary>
public sealed record EndedReading(string Db, string Mark, IReadOnlyList<MobileTaskHead> Tasks, EndedOlder? Older = null);

/// <summary>`older` of GET /ui/mobile/ended?window=1 (owner API 1.270): the id below which the heads are in blocks, the ids
/// of one block, and a mark that differs when a block below <see cref="Before"/> changed, or Before did.</summary>
public sealed record EndedOlder(long Before, long Block, string Mark)
{
    public bool IsValid => Block > 0 && Before >= 0 && Before % Block == 0 && Mark.Length > 0;
}

/// <summary>GET /ui/mobile/ended?blocks=1 (owner API 1.270): the blocks below the window, each with its mark.</summary>
public sealed record EndedBlockList(string Db, long Before, long Block, string Mark, IReadOnlyList<EndedBlockEntry> Blocks)
{
    public EndedOlder Head => new(Before, Block, Mark);
}

/// <summary>One block of <see cref="EndedBlockList"/>: its first id, its mark and the number of its heads.</summary>
public sealed record EndedBlockEntry(long From, string Mark, long Tasks);

/// <summary>GET /ui/mobile/ended?block=&lt;from&gt; (owner API 1.270): the heads of the ended tasks of one block, by id,
/// and its mark of the same moment.</summary>
public sealed record EndedBlock(string Db, long From, string Mark, IReadOnlyList<MobileTaskHead> Tasks);

/// <summary>A task's guidance as the hub keeps it (FleetCore's TaskSteer), with the hand that sent it and its AI's program
/// (owner feature `message_hands`, <see cref="OwnerHand"/>): an AI session steers through the owner tools too.</summary>
public sealed record TaskSteer(long Id, long Task, long Attempt, string Text, double Created, string RequestId,
                               string Client, double? ReadAt = null, string? Hand = null, string? Runtime = null)
{
    public bool IsValid => Id > 0 && Task > 0 && Attempt > 0 && Text.Length > 0 && Text.Length <= 4000 &&
                           double.IsFinite(Created);
}

/// <summary>The hub's receipt of an owner command (FleetCore's ControlReceipt), with the fields that the device's
/// commands read: a task's control and its guidance, and his message under a card, whose receipt names the item and
/// carries its talk with that message in it (`need`, `talk`).</summary>
public sealed record ControlReceipt(
    bool Ok,
    string RequestId,
    string Client,
    bool Replayed,
    JsonElement? Changed = null,
    TaskSteer? Steer = null,
    TaskHold? Hold = null,
    long? Need = null,
    IReadOnlyList<NeedMessage>? Talk = null)
{
    /// <summary>`changed` when the hub sent true or false; null for a list or nothing.</summary>
    [JsonIgnore]
    public bool? ChangedFlag => Changed is { ValueKind: JsonValueKind.True } ? true
        : Changed is { ValueKind: JsonValueKind.False } ? false : null;
}

/// <summary>One file that went with a message (FleetCore's MessageAttachment).</summary>
public sealed record MessageAttachment(long Id, string Name, string Mime, long Size, string Sha256, double Created,
                                       AttachmentKept? Kept = null)
{
    /// <summary>The pictures that the app draws from their bytes (FleetCore's drawnPictureTypes): the four types whose
    /// first bytes the hub checks. A chat app's picture of another type (a HEIC, a TIFF) is a file row, which opens
    /// through its marked copy: no decoder in the app's own process reads a stranger's bytes of a type that nobody
    /// checked.</summary>
    public static readonly IReadOnlySet<string> DrawnPictureTypes = new HashSet<string>(StringComparer.Ordinal)
    {
        "image/png", "image/jpeg", "image/gif", "image/webp",
    };

    /// <summary>A picture, which a message shows whole (MessageAttachment.isImage).</summary>
    public bool IsImage => DrawnPictureTypes.Contains(Mime);

    /// <summary>The mark that stands for it where no picture shows (MessageAttachment.symbol).</summary>
    public FileSymbol Symbol => Mime switch
    {
        _ when Mime.StartsWith("image/", StringComparison.Ordinal) => FileSymbol.Picture,
        "application/pdf" => FileSymbol.Pdf,
        "application/zip" => FileSymbol.Zip,
        _ => FileSymbol.Text,
    };

    /// <summary>The types that the hub takes, and the extension that each keeps.</summary>
    public static readonly IReadOnlyDictionary<string, string> Types = new Dictionary<string, string>
    {
        ["image/png"] = "png", ["image/jpeg"] = "jpg", ["image/gif"] = "gif", ["image/webp"] = "webp",
        ["application/pdf"] = "pdf", ["application/zip"] = "zip", ["text/plain"] = "txt",
        ["text/markdown"] = "md", ["text/csv"] = "csv", ["application/json"] = "json",
    };
    public const long SizeLimit = 25L * 1024 * 1024;
    public const int PerMessage = 4;

    /// <summary>**The time limits of a request that moves a file's bytes** (<see cref="HubClient.UploadAsync"/>, <see
    /// cref="HubClient.AttachmentAsync"/>): the Mac's <c>MessageAttachment.fileWhole</c> and <c>fileIdle</c>
    /// (<c>app/Sources/FleetCore/Attachments.swift</c>), the numbers of every app. A file has 10 minutes in all, so the
    /// largest one goes at 0.35 Mbit/s; a connection with no data ends after 30 s. A knowledge file's 90 s in all, which
    /// the PC gave a file before, stopped a file of 25 MiB below about 2.3 Mbit/s, and its Try again too.</summary>
    public static readonly TimeSpan FileWhole = TimeSpan.FromSeconds(600), FileIdle = TimeSpan.FromSeconds(30);

    /// <summary>**The time with no data after which an upload of <paramref name="bytes"/> ends** (the Mac's
    /// <c>uploadIdle</c>). The data of an upload counts when the socket takes it, and the socket holds megabytes that
    /// did not go out yet, while which no data counts. So an upload has <see cref="FileIdle"/>, and the time that those
    /// bytes (at most 4 MiB) need at 0.2 Mbit/s: about 198 s at most, and never more than <see cref="FileWhole"/>.</summary>
    public static TimeSpan UploadIdle(long bytes) => UploadIdle(bytes, FileIdle, FileWhole, UploadFloor);

    /// <summary>The rate at which <see cref="UploadIdle(long)"/> counts the held bytes to go out, in bytes each second:
    /// 0.2 Mbit/s, the Mac's floor.</summary>
    internal const double UploadFloor = 0.2e6 / 8;

    /// <summary><see cref="UploadIdle(long)"/> with a client's own limits and floor (<see cref="HubClientOptions.FileIdle"/>,
    /// <see cref="HubClientOptions.FileWhole"/> and <see cref="HubClientOptions.UploadFloor"/>, which a test sets).</summary>
    internal static TimeSpan UploadIdle(long bytes, TimeSpan idle, TimeSpan whole, double floor)
    {
        const double heldAtMost = 4 << 20;
        var held = Math.Min(Math.Max(bytes, 0), heldAtMost);
        return TimeSpan.FromSeconds(Math.Min(whole.TotalSeconds, idle.TotalSeconds + held / floor));
    }

    /// <summary>The owner feature of a hub that keeps a text file of any name as text under its own name (owner API
    /// 1.361): with it the app sends a file of any name (<see cref="ToSend"/>) and reads a file of any type.</summary>
    public const string TextFilesFeature = "text_files";

    /// <summary>The owner feature of a hub that searches each file of a ZIP for a login (owner API 1.399): only to such a
    /// hub does a file that passes no check go in a ZIP of the app's own (<see cref="ToSend"/>). A hub with
    /// <see cref="TextFilesFeature"/> and without this one reads a ZIP only as its packed bytes, so a login in the file
    /// of such a ZIP would reach an agent unsearched.</summary>
    public const string ZipFilesFeature = "zip_files";

    /// <summary>The owner feature of a hub that takes the owner's own Word, Excel and PowerPoint files (owner API 1.251,
    /// the Mac's sendable(office:)).</summary>
    public const string OfficeFeature = "office_files";

    /// <summary>The Office types that a hub with <see cref="OfficeFeature"/> takes, and the extension that each keeps
    /// (FleetCore's agentTypes, hub.py ATTACH_OFFICE).</summary>
    public static readonly IReadOnlyDictionary<string, string> OfficeTypes = new Dictionary<string, string>
    {
        ["application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"] = "xlsx",
        ["application/vnd.openxmlformats-officedocument.wordprocessingml.document"] = "docx",
        ["application/vnd.openxmlformats-officedocument.presentationml.presentation"] = "pptx",
    };

    /// <summary>The text types, which keep their own name on a hub with <see cref="TextFilesFeature"/> (hub.py
    /// ATTACH_TEXT_TYPES).</summary>
    private static readonly HashSet<string> TextTypes = new(StringComparer.Ordinal)
    {
        "text/plain", "text/markdown", "text/csv", "application/json",
    };

    /// <summary>What the hub said about this file is a file that an app may ask for (validate), by the rule of a hub
    /// before <see cref="TextFilesFeature"/>: a type of the table only.</summary>
    public bool IsValid => IsValidOn(textFiles: false);

    /// <summary>What the hub said about this file is a file that an app may ask for, on a hub with
    /// <paramref name="textFiles"/> or without it. With it: a file of any type that the hub keeps (<see cref="IsTypeToken"/>,
    /// the Mac's validate), which the hub serves under a name that runs nothing. Without it: a type of the table only, the
    /// rule of before: a hub before owner API 1.361 keeps a stranger's Office file or page under its own name and type
    /// (Budget.docx, invoice.html), and the PC opens no such file.</summary>
    public bool IsValidOn(bool textFiles)
    {
        if (Id <= 0 || Name.Length == 0 || System.Text.Encoding.UTF8.GetByteCount(Name) > 200) return false;
        if (!(textFiles ? IsTypeToken(Mime) : Types.ContainsKey(Mime)) || Size <= 0 || Size > SizeLimit || Created <= 0) return false;
        if (Sha256.Length != 64) return false;
        foreach (var c in Sha256) if (!(c is >= '0' and <= '9' or >= 'a' and <= 'f')) return false;
        return Kept is null || (Kept.At > 0 && Kept.Knowledge != "");
    }

    /// <summary>A type as the hub keeps one (FleetCore's isTypeToken, hub.py MIME_TOKEN): <c>type/subtype</c> in lower
    /// case, each part 1 to 127 of the letters, digits and <c>!#$&amp;^_.+-</c> of a type token, with a letter or a
    /// digit first. A chat app's file of any such type comes (CHAT-APPS.md 8.1), and the hub serves an unchecked type as
    /// <c>application/octet-stream</c>; so each such file is one that the app reads, shows, saves and opens.</summary>
    public static bool IsTypeToken(string mime)
    {
        static bool Token(char c) => char.IsAsciiLetterLower(c) || char.IsAsciiDigit(c) || "!#$&^_.+-".Contains(c);
        var parts = mime.Split('/');
        return parts.Length == 2 && parts.All(part => part.Length is >= 1 and <= 127 && part.All(Token)
                                                      && (char.IsAsciiLetterLower(part[0]) || char.IsAsciiDigit(part[0])));
    }

    /// <summary>The bytes are text as the hub reads text (hub.py attachment_text_problem): valid UTF-8 with no NUL
    /// byte.</summary>
    public static bool IsText(ReadOnlySpan<byte> bytes) => System.Text.Unicode.Utf8.IsValid(bytes) && bytes.IndexOf((byte)0) < 0;

    /// <summary>**What goes up for a picked file on a hub with <see cref="TextFilesFeature"/>** (the rule of Chat and
    /// files, 28 November 2026; owner API 1.399, "For the apps"), decided before the upload: a name of the app's table
    /// (with <paramref name="office"/>, a hub with <see cref="OfficeFeature"/>, also Word, Excel and PowerPoint) goes as
    /// that type when its bytes pass the hub's own check of that type (<see cref="PassesCheck"/>); else a file whose
    /// bytes are text (<see cref="IsText"/>: a <c>check.py</c>, a <c>Makefile</c>, a PNG's name on a text) goes as
    /// <c>text/plain</c> under its own name; and each other file, which the hub refuses (415: a .csv in Latin-1, a .txt
    /// in UTF-16, a .json with a NUL, JPEG bytes named x.png, a program), goes, with <paramref name="zipFiles"/> (a hub
    /// with <see cref="ZipFilesFeature"/>, which searches each file of a ZIP), as a ZIP of the app's own
    /// (<see cref="Zipped"/>), named the file's name and ".zip", as <c>application/zip</c>. Without
    /// <paramref name="zipFiles"/> such a file throws an <see cref="AttachmentException"/> (its type), the rule of
    /// before: that hub reads a ZIP only as its packed bytes, so a login in the ZIP's file would pass unsearched. The app
    /// never changes the bytes: the size and the SHA-256 hold them. Never as <c>application/octet-stream</c>. The name
    /// is the one that travels (<see cref="SafeName"/>). AppZip is true for the ZIP of the app's own, which the staged
    /// file keeps, so that a later upload goes only to a hub with <see cref="ZipFilesFeature"/> too. The caller holds
    /// the file to <see cref="SizeLimit"/> before this; a ZIP over it throws an <see cref="AttachmentException"/> (too
    /// large): the hub takes no upload over it.</summary>
    public static (string Name, string Mime, byte[] Bytes, bool AppZip) ToSend(string name, byte[] bytes, bool office, bool zipFiles)
    {
        // One check of text, the hub's own (utf8_bytes, no NUL), for the table's text types and for each other name.
        var text = IsText(bytes);
        if (MimeFor(name, office) is { } known && PassesCheck(known, bytes, text))
            return (SafeName(name, known, textFiles: true), known, bytes, false);
        if (text) return (SafeName(name, "text/plain", textFiles: true), "text/plain", bytes, false);
        if (!zipFiles) throw new AttachmentException(AttachmentException.Problem.Type);
        return (SafeName(name + ".zip", "application/zip", textFiles: true), "application/zip", Zipped(name, bytes), true);
    }

    /// <summary>The hub's check of the bytes of a type of the table (hub.py attachment_check): the first bytes of
    /// ATTACH_TYPES for a PNG, a JPEG, a GIF, a WebP ("RIFF", and "WEBP" at byte 8), a PDF and a ZIP; for an Office
    /// type, the ZIP's first bytes and its package (<see cref="IsOfficePackage"/>); a text type when its bytes are text
    /// (<paramref name="text"/>, <see cref="IsText"/>).</summary>
    public static bool PassesCheck(string mime, byte[] bytes, bool text)
    {
        ReadOnlySpan<byte> data = bytes;
        return mime switch
        {
            "image/png" => data.StartsWith(PngStart),
            "image/jpeg" => data.StartsWith(JpegStart),
            "image/gif" => data.StartsWith("GIF87a"u8) || data.StartsWith("GIF89a"u8),
            "image/webp" => data.StartsWith("RIFF"u8) && data.Length >= 12 && data[8..12].SequenceEqual("WEBP"u8),
            "application/pdf" => data.StartsWith("%PDF-"u8),
            "application/zip" => data.StartsWith(ZipStart) || data.StartsWith(EmptyZipStart),
            _ when OfficeTypes.ContainsKey(mime) => data.StartsWith(ZipStart) && IsOfficePackage(mime, bytes),
            _ => TextTypes.Contains(mime) && text,
        };
    }

    /// <summary>The main part of each Office type's package (hub.py OOXML_MAIN).</summary>
    private static readonly IReadOnlyDictionary<string, string> OfficeMain = new Dictionary<string, string>
    {
        ["application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"] = "xl/workbook.xml",
        ["application/vnd.openxmlformats-officedocument.wordprocessingml.document"] = "word/document.xml",
        ["application/vnd.openxmlformats-officedocument.presentationml.presentation"] = "ppt/presentation.xml",
    };

    /// <summary>The hub's check of an Office package (hub.py office_package): at most 5,000 signatures of an entry of the
    /// central directory ("PK\x01\x02", zip_entries), a ZIP that opens, with at most 5,000 names, which hold
    /// "[Content_Types].xml" and the type's main part. Nothing is unpacked. Each fault of the ZIP is no package: such a
    /// file (a plain ZIP named .docx, an .xlsb named .xlsx, a cut download) goes in the app's ZIP, as the hub would
    /// refuse it as its type.</summary>
    public static bool IsOfficePackage(string mime, byte[] bytes)
    {
        ReadOnlySpan<byte> rest = bytes;
        var entries = 0;
        for (var at = rest.IndexOf(EntrySignature); at >= 0; at = rest.IndexOf(EntrySignature))
        {
            if (++entries > 5000) return false;
            rest = rest[(at + EntrySignature.Length)..];
        }
        try
        {
            using var zip = new System.IO.Compression.ZipArchive(new System.IO.MemoryStream(bytes, writable: false),
                                                                 System.IO.Compression.ZipArchiveMode.Read);
            var names = zip.Entries.Select(e => e.FullName).ToList();
            return names.Count <= 5000 && names.Contains("[Content_Types].xml") && names.Contains(OfficeMain[mime]);
        }
        catch (Exception)
        {
            return false;
        }
    }

    /// <summary>The first bytes of a PNG, a JPEG, a ZIP and an empty ZIP (hub.py ATTACH_TYPES).</summary>
    private static readonly byte[] PngStart = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        JpegStart = [0xFF, 0xD8, 0xFF], ZipStart = [0x50, 0x4B, 0x03, 0x04], EmptyZipStart = [0x50, 0x4B, 0x05, 0x06],
        EntrySignature = [0x50, 0x4B, 0x01, 0x02];

    /// <summary>The date of the ZIP's entry: 1 January 2026, 00:00:00, the date of every app's ZIP of one file (the
    /// apps' vector group app/vectors/app-zips.json, "time"), so that one file gives one ZIP. A date of the clock is not
    /// taken: it would give each ZIP other bytes. The date is the same in every time zone: .NET writes the entry's DOS
    /// date and time from <c>LastWriteTime.DateTime</c>, the clock fields of the value in its own offset, and never
    /// converts them to the PC's zone; this value has the offset zero, so its fields are 2026-01-01 00:00:00 on each PC.
    /// A value converted to the local time (<c>ToLocalTime()</c>) would have the fields of the PC's zone.</summary>
    private static readonly DateTimeOffset ZipDate = new(2026, 1, 1, 0, 0, 0, TimeSpan.Zero);

    /// <summary>A ZIP with one entry, deflated: the file under its own name (no path part: a slash or a backslash
    /// becomes "_", a control character goes, an empty name is "file"), dated 1 January 2026 (<see cref="ZipDate"/>),
    /// laid out as owner API 1.399's canonical ZIP: the local header at the start, with the directory's method, flags,
    /// CRC-32, sizes and name (the stream is seekable, so .NET writes the CRC-32 and the sizes back into the local header
    /// and sets no data descriptor), the deflate stream up to the directory, one end record with no comment at the end,
    /// and no Zip64 field under 4 GB. The ZIP stops at <see cref="SizeLimit"/>, the most that the hub takes in one
    /// upload: past it, an <see cref="AttachmentException"/> (too large).</summary>
    public static byte[] Zipped(string name, byte[] bytes)
    {
        var entryName = new string(name.Where(c => !char.IsControl(c)).Select(c => c is '/' or '\\' ? '_' : c).ToArray()).Trim();
        using var output = new LimitedStream(SizeLimit);
        try
        {
            using (var zip = new System.IO.Compression.ZipArchive(output, System.IO.Compression.ZipArchiveMode.Create, leaveOpen: true))
            {
                var entry = zip.CreateEntry(entryName.Length == 0 ? "file" : entryName, System.IO.Compression.CompressionLevel.Optimal);
                entry.LastWriteTime = ZipDate;
                using var into = entry.Open();
                into.Write(bytes);
            }
        }
        catch (Exception) when (output.Over)
        {
            throw new AttachmentException(AttachmentException.Problem.TooLarge);
        }
        return output.ToArray();
    }

    /// <summary>A stream in memory that takes at most its limit, and throws an <see cref="System.IO.IOException"/> at a
    /// write past it. Each write checks, then goes to MemoryStream's own write of its kind: MemoryStream's write of a
    /// span gives a stream of another class to Stream's, which writes through the write of an array, so a write that
    /// gave one kind to the other would never end.</summary>
    private sealed class LimitedStream(long limit) : System.IO.MemoryStream
    {
        public bool Over { get; private set; }

        private void Check(long count)
        {
            if (Position + count <= limit) return;
            Over = true;
            throw new System.IO.IOException("past the limit of a file");
        }

        public override void Write(byte[] buffer, int offset, int count)
        {
            Check(count);
            base.Write(buffer, offset, count);
        }

        public override void Write(ReadOnlySpan<byte> buffer)
        {
            Check(buffer.Length);
            base.Write(buffer);
        }

        public override void WriteByte(byte value)
        {
            Check(1);
            base.WriteByte(value);
        }
    }

    /// <summary>The type that the hub takes for a file name, or null.</summary>
    public static string? MimeFor(string name, bool office = false)
    {
        var ext = System.IO.Path.GetExtension(name).TrimStart('.').ToLowerInvariant();
        if (ext == "jpeg") return "image/jpeg";
        if (ext == "markdown") return "text/markdown";
        foreach (var (mime, known) in Types) if (known == ext) return mime;
        if (office) foreach (var (mime, known) in OfficeTypes) if (known == ext) return mime;
        return null;
    }

    /// <summary>A name that travels in a header: ASCII letters, digits, . _ - and spaces, never a path, with the
    /// extension of its type (the hub's own rule, step by step). With <paramref name="textFiles"/> (a hub with
    /// <see cref="TextFilesFeature"/>, hub.py attachment_name): a text file keeps its own name, of any ending or of none
    /// (<c>check.py</c>, <c>Makefile</c>), and takes its type's extension only when it has no name; a name over 80
    /// characters loses the end of its stem and keeps its extension (hub.py attachment_cut).</summary>
    public static string SafeName(string name, string mime, bool textFiles = false)
    {
        var keep = new System.Text.StringBuilder();
        foreach (var c in name)
            keep.Append(c is >= 'A' and <= 'Z' or >= 'a' and <= 'z' or >= '0' and <= '9' or '.' or '_' or '-' or ' ' ? c : '_');
        var cleaned = keep.ToString().Trim(' ');
        var lead = 0;
        while (lead < cleaned.Length && cleaned[lead] is '.' or '-') lead++;
        if (lead > 0) cleaned = "_" + cleaned[lead..];
        if (textFiles)
        {
            cleaned = Cut(cleaned);
            if (TextTypes.Contains(mime)) return cleaned.Length == 0 ? "file." + Types[mime] : cleaned;
        }
        else if (cleaned.Length > 80) cleaned = cleaned[..80];
        var ext = "." + (Types.TryGetValue(mime, out var known) || OfficeTypes.TryGetValue(mime, out known) ? known : "bin");
        return cleaned.ToLowerInvariant().EndsWith(ext, StringComparison.Ordinal) ? cleaned
            : (cleaned.Length == 0 ? "file" : cleaned) + ext;
    }

    /// <summary>A safe name of at most 80 characters, as the hub cuts one (hub.py attachment_cut): a longer one loses the
    /// end of its stem and keeps its extension (1 to 20 letters, digits, _ or -); a name with no such extension is cut
    /// at 80, without the spaces at its end.</summary>
    private static string Cut(string safe)
    {
        if (safe.Length <= 80) return safe;
        var dot = safe.LastIndexOf('.');
        var ext = dot < 0 ? "" : safe[(dot + 1)..];
        if (dot < 0 || safe[..dot].Trim().Length == 0 || ext.Length is 0 or > 20
            || !ext.All(c => char.IsAsciiLetterOrDigit(c) || c is '_' or '-'))
            return safe[..80].TrimEnd(' ');
        return safe[..dot][..(80 - ext.Length - 1)].TrimEnd(' ') + "." + ext;
    }

    /// <summary>The size in the owner's words: "512 B", "40 KB", "2.5 MB".</summary>
    public static string SizeWords(long size, System.Globalization.CultureInfo? culture = null)
    {
        culture ??= System.Globalization.CultureInfo.CurrentCulture;
        if (size < 1024) return size.ToString("N0", culture) + " B";
        if (size < 1024 * 1024) return (size / 1024).ToString("N0", culture) + " KB";
        // Swift's FormatStyle rounds half to even: 1,310,720 B is "1.2 MB".
        return Math.Round(size / (1024.0 * 1024), 1, MidpointRounding.ToEven).ToString("N1", culture) + " MB";
    }

    /// <summary>These bytes are the file that the hub named: the same count and the same SHA-256.</summary>
    public bool Matches(System.ReadOnlySpan<byte> data) =>
        data.Length == Size && System.Convert.ToHexStringLower(System.Security.Cryptography.SHA256.HashData(data)) == Sha256;
}

/// <summary>When the owner kept a file past the ninety days, and the knowledge file that it became (null when kept
/// alone).</summary>
public sealed record AttachmentKept(double At, string? Knowledge = null);

/// <summary>The body of a refusal: `{"error": ..., "auth": ...}`.</summary>
internal sealed record RefusalBody(string? Error = null, string? Auth = null, string? Code = null);
