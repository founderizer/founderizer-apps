using System;
using System.Collections.Generic;
using System.Threading.Tasks;
using Founderizer.Core;

namespace Founderizer.Windows.Fleet;

/// <summary>A new state of the store, with the moment it reached the window's side (Stopwatch ticks), for the reading of
/// the time from an answer to the change on screen.</summary>
public sealed record FleetChange(StoreState State, long ArrivedTicks);

/// <summary>Where the window's state comes from: the library's store against a hub (<see cref="StoreSource"/>), or the
/// sample fleet of the Mac and iPhone apps (<see cref="SampleSource"/>). The screens draw only what the library's
/// models (Screens.Pane and the others) make of <see cref="State"/>, and every write is the store's own
/// ("What the screens call" in app/windows/README.md).</summary>
public interface IFleetSource : IAsyncDisposable
{
    StoreState State { get; }

    /// <summary>Raised on any thread, in order, after each change.</summary>
    event EventHandler<FleetChange>? Changed;

    /// <summary>The window came to the front (true) or left it (false).</summary>
    void SetFront(bool front);

    /// <summary>The chat that a page shows now, or null.</summary>
    void OpenChat(string? agent);

    /// <summary>Read more of an indexed chat. A sample source already holds its whole chat.</summary>
    void ShowChatItems(string agent, int count) { }

    void ObservePage(PageKind page) { }
    void ObserveBoard(ActivityPeriod period, string? agent, int count, bool endedOpen) { }
    void ObserveNeeds(long? chosen, int count) { }

    /// <summary>The task whose page shows now, or null.</summary>
    void OpenTask(long? task);

    /// <summary>His words in a chat's composer, kept as he types.</summary>
    long SetDraft(string agent, string text);

    /// <summary>His words in a task's guidance box, kept as he types (<see cref="StoreState.GuidanceDrafts"/>).</summary>
    long SetGuidanceDraft(long task, string text);

    /// <summary>Adds, updates or removes a compact quoted reply chip in a chat or task composer.</summary>
    void AddQuote(string composer, ChatQuote quote);
    void UpdateQuote(string composer, Guid id, string reply);
    void RemoveQuote(string composer, Guid id);

    /// <summary>Sends the chat's draft through the store's outbox. Null when it went; else the owner's words.</summary>
    Task<string?> SendMessageAsync(string agent);

    /// <summary>His words in a request's answer box, kept as he types.</summary>
    void SetAnswerDraft(long need, string text);

    /// <summary>Sends a request's typed answer through the outbox.</summary>
    Task<string?> AnswerAsync(long need);

    /// <summary>The ticks of a request whose options combine ("Send N").</summary>
    Task<string?> TickAsync(long need, IReadOnlyCollection<int> choices);

    /// <summary>A press on one of a request's options.</summary>
    void Press(long need, int choice);

    /// <summary>A press on one of the app's quick replies of a request with no options: its words are his answer, sent at
    /// once through the outbox, or when the store can write.</summary>
    void Reply(long need, string words);

    /// <summary>An answer that a card sends: it waits 5 seconds with Undo on the card, then goes as the press, the ticks,
    /// the quick reply or the typed answer above (OwnerStore.Hold). The words that the card's box shows now, where the
    /// store put a quick reply that waits for nothing into its draft; else null. <paramref name="place"/>: the page where
    /// he gave it, where its one Undo stands (HeldAnswer.Place).</summary>
    string? Hold(long need, CardAnswer answer, Page place);

    /// <summary>A row of the clock's menu (owner feature `need_later`): the card goes aside until <paramref name="until"/>
    /// and waits 5 seconds with Undo, its badge "Back at …", then goes to the hub through the outbox (OwnerStore.HoldLater).
    /// False where it cannot wait: no hub, the hub without the feature, a time that is not ahead, or a card that is not
    /// open.</summary>
    bool HoldLater(long need, double until, Page place);

    /// <summary>Undo of the answer that waits on a card: it goes nowhere, and the card opens as it was.</summary>
    void Undo(long need);

    /// <summary>Undo of the one answer that waits on a page (the pane's badge, Ctrl+Z outside a text box): its hold, so
    /// that the window opens the page where he gave it; null where none waits (OwnerStore.UndoOnAPage).</summary>
    HeldAnswer? UndoOnAPage();

    /// <summary>A press of an option of a question of a card with steps (owner feature `need_steps`): one that goes on
    /// shows the next question and sends nothing; the last one waits 5 seconds with Undo (OwnerStore.PressQuestion).</summary>
    void PressQuestion(long need, int question, int choice, Page place);

    /// <summary>A press of a done mark over a card with steps: back to that question, with the later presses gone
    /// (OwnerStore.BackTo).</summary>
    void BackTo(long need, int question);

    /// <summary>A view showed the ticks that an Undo gave back to a card: no other view ticks them again.</summary>
    void TicksShown(long need, long number);

    /// <summary>Pause, Stop or Resume of a task.</summary>
    Task<string?> ControlAsync(long task, TaskControl action);

    /// <summary>Guidance for a task.</summary>
    Task<string?> GuideAsync(long task, string? text = null);

    /// <summary>A press on a card's link Needs clarification: its field stands in the link's place. True when it stands.</summary>
    bool OpenClarify(long need);

    /// <summary>His words in a card's field of Needs clarification, kept as he types, in memory only.</summary>
    void SetClarifyDraft(long need, string text);

    /// <summary>His message under a card goes to its agent through the outbox; the card stays open.</summary>
    Task<string?> TalkAsync(long need);

    /// <summary>"Keep it" of the hold over a box whose words look like a key (KeyHold.Chat, Answer or Talk): they go at
    /// his next Send.</summary>
    void KeepKey(string box);

    /// <summary>A read now (the line's Try again, the request line's Refresh receipt).</summary>
    Task RefreshAsync();

    /// <summary>The request line's Try again: the write that it shows, by its number, goes again.</summary>
    Task RetryAsync(Guid request);

    /// <summary>The request line's Discard: the refused write that it shows, by its number, is taken away.</summary>
    void DiscardRefused(Guid request);

    /// <summary>A file that he added to a composer ("agent:&lt;name&gt;" or "need:&lt;id&gt;"). Null when it was
    /// taken; else the owner's words.</summary>
    Task<string?> AddFileAsync(string composer, string name, byte[] bytes, string? mime);

    /// <summary>A file of a composer that did not go up goes again.</summary>
    Task<string?> UploadAsync(string composer, Guid file);

    /// <summary>The cross of a file in a composer.</summary>
    void RemoveFile(string composer, Guid file);

    /// <summary>The bytes of a file of a message.</summary>
    Task<byte[]> FileAsync(MessageAttachment file);

    /// <summary>"View outputs" or "Reload outputs": the store reads the open task's checked outputs (CheckedOutputsModel).</summary>
    Task ListOutputsAsync();

    /// <summary>"View" on a checked output: the store reads and checks it, and the page shows it opened.</summary>
    Task ViewOutputAsync(ArtifactFile file);

    /// <summary>"Close": the opened file and the list go.</summary>
    void CloseOutputs();

    /// <summary>The notifications that are due, once each, also while the window is behind (the store's Notified).</summary>
    event EventHandler<IReadOnlyList<Notice>>? Notified;

    /// <summary>Settings' Connect: the hub's address as he typed it. Null when it took it; else the owner's words.</summary>
    Task<string?> ConnectAsync(string address);

    /// <summary>Add this PC: a whole code. Null when the PC took its key; else the owner's words.</summary>
    Task<string?> EnrollAsync(string code);

    /// <summary>Settings' Forget the key. Null when it went; else the owner's words.</summary>
    string? ForgetKey();

    /// <summary>Reads this PC as the hub names it, for Settings' address line, when Settings opens (the iPhone's
    /// readDevice).</summary>
    Task ReadDeviceAsync();
}
