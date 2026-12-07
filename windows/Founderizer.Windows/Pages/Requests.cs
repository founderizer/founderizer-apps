using System;
using System.Collections.Generic;
using System.Linq;
using System.Numerics;
using System.Runtime.InteropServices;
using Founderizer.Core;
using Founderizer.Owner.Vault;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Pages.Cards;
using Microsoft.UI.Composition;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Media;
using Windows.UI.ViewManagement;
using Founderizer.Windows.Fleet;

namespace Founderizer.Windows.Pages;

/// <summary>What a request's controls do: a press on an option, ticks and their send, his words in the answer box (his one
/// reply), his answer, and the open state that the screen keeps for each request while its page shows (Show all,
/// Details).</summary>
internal interface IAnswers
{
    void Press(long need, int choice);
    /// <summary>A press of an option of question <paramref name="question"/> on a card with steps (owner feature
    /// `need_steps`, OwnerStore.PressQuestion): one that goes on shows the next question and sends nothing. A page that
    /// does not take it does nothing: an index of a later question's option is never the first question's press.</summary>
    void PressQuestion(long need, int question, int choice) { }
    /// <summary>A press of a done mark over a card with steps: back to that question (OwnerStore.BackTo).</summary>
    void BackTo(long need, int question) { }
    /// <summary>The rows of the clock's menu now (owner feature `need_later`, NeedLater.Choices); none on a page that does
    /// not draw the clock.</summary>
    IReadOnlyList<LaterChoice> LaterChoices() => [];
    /// <summary>A row of the clock's menu: the card goes aside until <paramref name="until"/>, with 5 seconds of Undo
    /// (OwnerStore.HoldLater).</summary>
    void Later(long need, double until) { }
    /// <summary>A quick reply ("Done", "Skip", "Tell me more"): its words are his answer (OwnerStore.Hold). The words that
    /// the box shows now where the store put them into its draft (a reply that waits for nothing); else null.</summary>
    string? Reply(long need, string words);
    void Tick(long need, IReadOnlyCollection<int> choices);
    void Type(long need, string text);
    void Answer(long need);
    bool CanSendTicks(long need, int ticked);
    /// <summary>The plus of a request's answer box: Windows' picker, and the files go to its composer ("need:&lt;id&gt;").</summary>
    void AddFiles(long need) { }
    /// <summary>A chip of the answer box: its cross (false) or Send it up again (true).</summary>
    void Chip(long need, FileChip chip, bool again) { }
    /// <summary>The request's open part: "more" (Show all, Details).</summary>
    bool IsOpen(long need, string part);
    void SetOpen(long need, string part, bool open);

    /// <summary>A file of a message, or a picture of a request's option: its picture once its bytes came (null until
    /// then; the page draws again then), a press that opens it, and Read again.</summary>
    Microsoft.UI.Xaml.Media.ImageSource? Picture(FileTile tile) => null;
    void OpenFile(FileTile tile) { }
    void ReadAgain(FileTile tile) { }

    /// <summary>Needs clarification (owner feature `need_clarify`): a press on its link, his words in its field, and its
    /// Send (OwnerStore.OpenClarify, SetClarifyDraft, TalkAsync). OpenClarify is true when the field stands.</summary>
    bool OpenClarify(long need) => false;
    void TypeClarify(long need, string text) { }
    void SendClarify(long need) { }

    /// <summary>The hold of words that look like a key (KeyHold): whether the words of a box wait for his choice now (the
    /// store's StoreState.HoldsKey), and its "Keep it" (OwnerStore.KeepKey).</summary>
    bool HoldsKey(string box, string text) => false;
    void KeepKey(string box) { }

    /// <summary>The guard of a pasted key in a request's box (PC piece U5d): the hold of a paste where the hub keeps secrets
    /// (<see cref="KeyHold.Pasted"/>), else null; and "Save it as a secret" of a hold there, with the key that it took: true
    /// once the card opened with it.</summary>
    KeyHoldModel? PasteHold(long need) => null;
    bool SaveKey(long need, string? key) => false;

    /// <summary>The key card's forms and the state that the page shows (PC piece U5d), or null where the page has none.</summary>
    (IKeyForms Forms, StoreState State)? KeyForms => null;

    /// <summary>Undo at the end of a folded card's answer line while his answer waits (OwnerStore.Undo), the mark that
    /// opens its task's page, and the task's Pause at the end of the line (OwnerStore.ControlAsync).</summary>
    void Undo(long need) { }
    void OpenTask(long task) { }
    void Pause(long task) { }
    /// <summary>The view showed the ticks that Undo <paramref name="number"/> gave back (OwnerStore.TicksShown).</summary>
    void TicksShown(long need, long number) { }
}

/// <summary>A request's options and its answer box, as the pictures draw them in a chat's card (rows of 14) and in the
/// request at hand (rows of 15, 44 high). A press sends that option (OptionsKind.Press); a quick reply sends its words
/// as his answer with the box's files, and they stand in the box while it waits for the store (OwnerStore.Reply); ticks
/// (options that combine) mark each pressed row, and "Send N" sends them. An option whose press waits for the store
/// says "Sending…" at its end after a second.
///
/// Pictures as the options (owner feature `need_pictures`; the owner's "Yes, as shown" of 21 November 2026 to
/// w4-windows-chat.png and w4-windows-needs.png): three in a row and a row more for each three more, each picture
/// square over its option's row, 7 apart in a chat's card and 8 at hand, "Your answer" under them. A click on a picture
/// opens it as a file of a message opens, and answers nothing; a click on the row answers as a row of before does. The
/// rows of one row of pictures take one height. The ticks and "Send N" stay as before, under the pictures.
///
/// Needs clarification (owner feature `need_clarify`; the owner's "Yes, as shown" of 21 November 2026 to the same two
/// drawings, and his "Keep Your answer too" of 20 November for the Mac and the iPhone): his talk with the agent stands
/// over the options (<see cref="Talk"/>), and under "Your answer" the quiet link "Needs clarification" (<see
/// cref="Clarify"/>), small muted words at the leading side in a chat's card (12 on 16), muted words in the middle at
/// hand (15 on 21, 8 under the box). A press puts its field in the link's place: the answer's box with no plus,
/// "Message to" and the agent, Send with Enter. Once the outbox has his message the link comes back.</summary>
internal sealed class AnswerParts
{
    private readonly IAnswers answers;
    private readonly bool step;
    private readonly StackPanel options;
    private readonly Field answerBox;
    private readonly Button sendTicks;
    private readonly TextBlock sendTicksWords;
    private readonly HashSet<int> ticked = new();
    private readonly List<(Border Square, FrameworkElement Check, TextBlock Sending)> rows = new();
    private readonly List<OptionPictureView> pictures = new();
    private readonly Microsoft.UI.Dispatching.DispatcherQueueTimer? sendingTimer;
    /// <summary>"Sending…" of the option whose press waits for the store (<see cref="Sending"/>).</summary>
    private Sending sending = Sending.None;
    /// <summary>**The one card that the parts show now**, which every control of the answer and of Needs clarification
    /// names: <see cref="Show"/> and <see cref="ShowClarify"/> both set it, so a row that the list uses again for another
    /// card (or a draw with no options) never leaves one of them on the card before.</summary>
    private long need;
    /// <summary>The card whose options the rows draw now (null: none drawn yet): a picture's read keeps its rows in place
    /// only for that one.</summary>
    private long? optionsOf;
    private OptionsModel shown = new();
    private bool filesWait;
    /// <summary>What the box and the ticks take at a draw: another card's draft and ticks, and what an Undo gave back.</summary>
    private readonly AnswerBoxLoad boxLoad = new();
    // Needs clarification: the talk over the options, and the link or its field under the answer box
    private readonly StackPanel talk = new() { Spacing = 6, Visibility = Visibility.Collapsed };
    private readonly Grid clarifyPlace = new() { Visibility = Visibility.Collapsed };
    private readonly Button clarifyLink;
    private readonly Field clarifyBox;
    private ValueList<TalkLine> shownTalk = ValueList<TalkLine>.Empty;
    /// <summary>Which words the field loads, which of its changes are his, and when it takes the cursor.</summary>
    private readonly ClarifyField clarifyField = new();
    /// <summary>The pointer's presses on the controls that answer, and Windows' double click (Founderizer.Core's
    /// SecondClick), for <see cref="SecondClick"/>.</summary>
    private readonly Founderizer.Core.SecondClick clicks;
    /// <summary>The same rule for Needs clarification's link and its Send, which answer nothing: a press there followed by
    /// a press on an option was the option's "second click", and the option sent nothing.</summary>
    private readonly Founderizer.Core.SecondClick clarifyClicks;

    [DllImport("user32.dll")]
    private static extern uint GetDoubleClickTime();

    [DllImport("user32.dll")]
    private static extern int GetSystemMetricsForDpi(int index, uint dpi);

    /// <summary>A click that answers (an option, a quick reply, "Send N", the box's Send) is the second click of a
    /// double-click on the request at hand: the next request comes to hand under the pointer as the first click answers,
    /// and the second would answer that one too (the Mac's SecondClick, on the same four). **On a card with steps also in
    /// a chat** (owner feature `need_steps`): the next question comes under the pointer as the first click goes on, so a
    /// double click on Yes does not fall on the next question's first option. The rule is Founderizer.Core's
    /// SecondClick: Windows' own double click, by the pointer's presses.</summary>
    internal bool SecondClick() => clicks.Is();

    /// <summary>The pointer's press on a control that answers, also when the button takes the press as its own.</summary>
    internal void Watch(UIElement control) => Watch(control, clicks);

    private static void Watch(UIElement control, Founderizer.Core.SecondClick tracker) =>
        control.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, e) =>
        {
            var point = e.GetCurrentPoint(null);
            tracker.Pressed(point.Timestamp, point.Position.X, point.Position.Y);
        }), handledEventsToo: true);

    public AnswerParts(IAnswers answers, bool step)
    {
        this.answers = answers;
        this.step = step;
        clicks = new Founderizer.Core.SecondClick(step, () => GetDoubleClickTime() * 1000UL,
                                                  () => GetSystemMetricsForDpi(36, 96),     // SM_CXDOUBLECLK
                                                  () => GetSystemMetricsForDpi(37, 96));    // SM_CYDOUBLECLK
        clarifyClicks = new Founderizer.Core.SecondClick(step, () => GetDoubleClickTime() * 1000UL,
                                                         () => GetSystemMetricsForDpi(36, 96),
                                                         () => GetSystemMetricsForDpi(37, 96));
        options = new StackPanel { Spacing = step ? 8 : 7 };
        answerBox = new Field(step ? 44 : 40, step ? 15 : 14, 42, most: 8);
        answerBox.Typed += text => answers.Type(need, text);
        // words that look like a key stay in the box until "Keep it" (KeyHold), and do not fold the card
        answerBox.HoldsKey = text => answers.HoldsKey(KeyHold.Answer(need), text);
        answerBox.KeepPressed += () => answers.KeepKey(KeyHold.Answer(need));
        answerBox.PasteHold = () => answers.PasteHold(need);
        answerBox.SaveKey = key => answers.SaveKey(need, key);
        answerBox.PlusPressed += () => answers.AddFiles(need);
        Watch(answerBox.SendButton);
        answerBox.Sent += () =>
        {
            if (SecondClick()) return;
            answers.Answer(need);
            answerBox.Clear();
        };
        sendTicks = Buttons.Plain("");
        sendTicksWords = (TextBlock)((Border)sendTicks.Content).Child;
        sendTicks.HorizontalAlignment = HorizontalAlignment.Left;
        Watch(sendTicks);
        sendTicks.Click += (_, _) =>
        {
            if (ticked.Count == 0 || SecondClick()) return;
            answers.Tick(need, ticked.OrderBy(i => i).ToList());
            ticked.Clear();
            DrawTicks();
        };
        sendingTimer = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread()?.CreateTimer();
        if (sendingTimer is { } timer)
        {
            timer.Interval = TimeSpan.FromSeconds(1);
            timer.IsRepeating = false;
            timer.OnTick(SendingShows);
        }

        // The drawings: "Needs clarification" in the muted grey, 12 on 16 at the leading side of a chat's card, 15 on
        // 21 in the middle at hand, 8 under the box (a card's stack puts its own 10 there).
        var linkWords = Look.Words("Needs clarification", step ? 15 : 12, step ? 21 : 16, Look.Muted, wrap: false);
        clarifyLink = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = step ? HorizontalAlignment.Center : HorizontalAlignment.Left,
            Content = linkWords,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(clarifyLink, linkWords.Text);
        Watch(clarifyLink, clarifyClicks);
        clarifyLink.Click += (_, _) =>
        {
            if (clarifyClicks.Is()) return;
            // the cursor only for a field that the store opened (ClarifyField.Opened)
            var id = need;
            if (!answers.OpenClarify(id)) return;
            clarifyField.Opened(id);
            // the store draws the field on the window's next turn (MainWindow's Changed): the thread hears of it first
            ClarifyOpens?.Invoke();
        };
        clarifyBox = new Field(step ? 44 : 40, step ? 15 : 14, 16, most: 8);
        // a text box reports a text that this view set as a change too: only his own words go to the store
        clarifyBox.Typed += text =>
        {
            if (clarifyField.Typed(text) is { } card) answers.TypeClarify(card, text);
        };
        clarifyBox.HoldsKey = text => answers.HoldsKey(KeyHold.Talk(need), text);
        clarifyBox.KeepPressed += () => answers.KeepKey(KeyHold.Talk(need));
        clarifyBox.PasteHold = () => answers.PasteHold(need);
        clarifyBox.SaveKey = key => answers.SaveKey(need, key);
        Watch(clarifyBox.SendButton, clarifyClicks);
        clarifyBox.Sent += () =>
        {
            if (clarifyClicks.Is()) return;
            answers.SendClarify(need);
        };
        clarifyPlace.Children.Add(clarifyLink);
        clarifyPlace.Children.Add(clarifyBox);
        if (step) clarifyPlace.Margin = new Thickness(0, 8, 0, 0);
    }

    public StackPanel Options => options;
    public Field Box => answerBox;
    /// <summary>His talk with the agent, which stands over the options.</summary>
    public StackPanel Talk => talk;
    /// <summary>The link Needs clarification, or its field, which stands under the answer box.</summary>
    public FrameworkElement Clarify => clarifyPlace;
    /// <summary>His press on the link opened the field, which the next model draws: the card grows (RequestCardView.Grows).</summary>
    public event Action? ClarifyOpens;

    /// <summary>The talk of the request <paramref name="id"/>, and its link or field (null: the card takes no message).
    /// The field's words are loaded only as <see cref="ClarifyField.Show"/> says: when it comes to stand, when another
    /// request comes, and when the store gave words of its own (Discard of a refused message); never on another draw,
    /// which can come from a state older than his last key.</summary>
    public void ShowClarify(long id, ValueList<TalkLine> lines, ClarifyModel? model)
    {
        if (!lines.Equals(shownTalk))
        {
            shownTalk = lines;
            talk.Children.Clear();
            foreach (var line in lines) talk.Children.Add(TalkRow(line));
        }
        talk.Visibility = lines.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        Bind(id);
        clarifyPlace.Visibility = model is null ? Visibility.Collapsed : Visibility.Visible;
        bool stands = model?.Stands == true;
        var (load, cursor) = clarifyField.Show(id, model, clarifyBox.Text);
        if (load is not null) clarifyBox.Load(load);
        clarifyLink.Visibility = model is not null && !stands ? Visibility.Visible : Visibility.Collapsed;
        clarifyBox.Visibility = stands ? Visibility.Visible : Visibility.Collapsed;
        clarifyBox.ShowHold(stands ? model!.KeyHold : null);
        if (model is null) return;
        clarifyBox.Show(model.Placeholder, showsPlus: false, model.CanSend);
        clarifyBox.Hovers(null, model.SendHover);
        if (cursor)
        {
            // the cursor comes once the field stands, as the key card's field takes it
            var box = clarifyBox.Box;
            box.DispatcherQueue?.Enqueue(() =>
            {
                box.Focus(FocusState.Programmatic);
                box.Select(box.Text.Length, 0);
            });
        }
    }

    /// <summary>One line of the talk (the Mac's NeedTalkLines): his message at the trailing side in his chat's bubble,
    /// 48 in from the leading edge; the agent's reply at the leading side after its 16-pixel mark, 48 in from the
    /// trailing edge. Plain text, which he can select. A line that an AI session sent for him is in the bubble's outline
    /// with the AI's mark, as in the chat (owner feature `message_hands`, <see cref="TalkLine.Hand"/>).</summary>
    private FrameworkElement TalkRow(TalkLine line)
    {
        var words = Blocks.Selectable(line.Text, size: step ? 15 : 14, lineHeight: step ? 21 : 20);
        FrameworkElement row;
        if (line.Own)
        {
            var bubble = new Border { CornerRadius = new CornerRadius(16), Child = words };
            Look.OwnBubble(bubble, line.Hand, new Thickness(12, 7, 12, 7));
            var mark = new AiSessionMark();
            mark.Show(line.Hand.Mark);
            row = new Grid
            {
                Margin = new Thickness(48, 0, 0, 0),
                HorizontalAlignment = HorizontalAlignment.Right,
                Children = { bubble, mark },
            };
        }
        else
        {
            var mark = new AgentGlyph { Side = 16, Mark = line.Mark, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, 2, 0, 0) };
            var grid = new Grid { ColumnSpacing = 8, Margin = new Thickness(0, 0, 48, 0) };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            grid.Children.Add(mark);
            Grid.SetColumn(words, 1);
            grid.Children.Add(words);
            row = grid;
        }
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(row, line.Spoken);
        return row;
    }

    public void Show(long id, OptionsModel model, AnswerBoxModel box, bool canSend)
    {
        // The request that the parts showed: a picture's read keeps its rows in place only for that one.
        bool sameNeed = id == optionsOf;
        bool same = sameNeed && model == shown;
        // Another card (a row that the list uses again, the next request at hand), or his Undo: the store's words and the
        // ticks that an Undo gave back, which this view takes for every view (AnswerBoxLoad).
        var (load, ticks) = boxLoad.Show(id, model, box);
        if (load is not null) answerBox.Load(load);
        if (ticks is not null)
        {
            ticked.Clear();
            ticked.UnionWith(ticks);
            if (ticks.Count > 0) answers.TicksShown(id, box.Given);
        }
        Bind(id);
        optionsOf = id;
        clicks.Questions = model.OfQuestions;
        clarifyClicks.Questions = model.OfQuestions;
        filesWait = box.FilesWait;
        answerBox.Show(box.Placeholder, box.ShowsPlus, canSend);
        answerBox.ShowHold(box.KeyHold);
        answerBox.Hovers(box.PlusHover, box.SendHover);
        answerBox.ShowChips(box.Chips.Select(chip => (UIElement)new FileChipView(chip, (c, again) => answers.Chip(id, c, again))).ToList());
        if (same)
        {
            DrawTicks();
            Wait(model.WaitingPress, redrawn: false);
            return;
        }
        // Only a picture's read began or ended: its tile draws again in place, and the rows keep their hover and focus.
        if (sameNeed && pictures.Count > 0 && model.Pictures.Count == pictures.Count && model with { Pictures = shown.Pictures } == shown)
        {
            shown = model;
            for (int i = 0; i < pictures.Count; i++) pictures[i].Show(model.Pictures[i], answers.Picture(model.Pictures[i]));
            DrawTicks();
            Wait(model.WaitingPress, redrawn: false);
            return;
        }
        shown = model;
        options.Children.Clear();
        rows.Clear();
        pictures.Clear();
        bool drawsPictures = model.Pictures.Count > 0 && model.Pictures.Count == model.Labels.Count;
        var grid = drawsPictures ? PictureGrid(model.Labels.Count) : null;
        for (int i = 0; i < model.Labels.Count; i++)
        {
            int choice = i;
            string label = model.Labels[i];
            // the first option of an item that carries its grant or hub-executed draft send: white
            var row = Row(label, model.Kind == OptionsKind.Ticks, model.SendingWords, drawsPictures,
                          gives: model.Gives && i == 0, primary: model.SendsProposal && i == 0);
            // an option whose action this PC does not have yet shows its words in its place as plain words: no button, no
            // focus and no hover (OptionsModel.Absent, U5's rule; App shell's decision of 30 November 2026, the iPhone's
            // unavailable row); its row is made and not drawn, so the rows keep their indexes
            bool absent = model.Absent.Contains(i);
            Watch(row);
            row.Click += (_, _) =>
            {
                var click = shown.Click(choice, onPicture: false);
                switch (click.Kind)
                {
                    case OptionClickKind.Press:
                        if (SecondClick()) break;
                        // on a card with steps the press names its question: one that goes on sends nothing
                        if (shown.OfQuestions) answers.PressQuestion(need, shown.Question, click.Index);
                        else answers.Press(need, click.Index);
                        break;
                    case OptionClickKind.Tick:
                        if (!ticked.Remove(click.Index)) ticked.Add(click.Index);
                        DrawTicks();
                        break;
                    case OptionClickKind.Reply when click.Words is { } words:
                        // The owner, 18 November 2026: "If I click done, I want to send it directly! not paste it into
                        // the text input!".
                        if (SecondClick()) break;
                        // Held, the words wait 5 seconds on the folded card with Undo (OwnerStore.Hold), and his own words
                        // stay in the box for Undo. Not held (a key request, a card whose own request waits unsent, a file
                        // of the box that goes up), they stand in the store's draft, and so in the box; while a file goes
                        // up they wait there for Enter or Send, with the caret.
                        if (answers.Reply(need, words) is { } standing)
                        {
                            answerBox.Load(standing);
                            if (filesWait)
                            {
                                answerBox.Box.Focus(FocusState.Programmatic);
                                answerBox.Box.Select(standing.Length, 0);
                            }
                        }
                        break;
                }
            };
            // the Recommended badge on its row's top edge (the Mac's RecommendedBadge: a card with steps, and every card on a
            // hub with need_recommended)
            FrameworkElement placed = absent ? OptionWords(label)
                : model.Recommended == i ? Recommended(row, model.RecommendedMark, model.RecommendedWords) : row;
            if (grid is null)
            {
                options.Children.Add(placed);
                continue;
            }
            // The picture over its option: a click opens it, as a file of a message opens, and sends nothing.
            var picture = new OptionPictureView(() => shown.Click(choice, onPicture: true).Picture, answers.OpenFile, answers.ReadAgain);
            picture.Show(model.Pictures[i], answers.Picture(model.Pictures[i]));
            if (absent) picture.Visibility = Visibility.Collapsed;
            pictures.Add(picture);
            int line = i / NeedPictures.Columns, column = i % NeedPictures.Columns;
            Grid.SetRow(picture, line * 2);
            Grid.SetColumn(picture, column);
            grid.Children.Add(picture);
            Grid.SetRow(placed, line * 2 + 1);
            Grid.SetColumn(placed, column);
            grid.Children.Add(placed);
        }
        if (grid is not null) options.Children.Add(grid);
        if (model.Kind == OptionsKind.Ticks) options.Children.Add(sendTicks);
        DrawTicks();
        Wait(model.WaitingPress, redrawn: true);
    }

    /// <summary>The parts show card <paramref name="id"/>: a card that is not the one before has no press of the one
    /// before waiting.</summary>
    private void Bind(long id)
    {
        if (id == need) return;
        need = id;
        Wait(null, redrawn: false);
    }

    /// <summary>**"Sending…" of an option whose press waits for the store, after a second** (the store's
    /// <c>OptionsModel.WaitingPress</c>): none; a press that waits, whose second runs; or one whose words show. Only <see
    /// cref="Wait"/> and the second's end change it, and each change stops or starts the one timer: a press that ended
    /// (or a card that the list used again) left the timer running, and its tick could show "Sending…" at once for the next
    /// press; and a row that the list used again for another card's press of the same option showed no "Sending…" at
    /// all.</summary>
    private abstract record Sending
    {
        public static readonly Sending None = new Idle();
        public sealed record Idle : Sending;
        public sealed record Waits(long Need, int Choice) : Sending;
        public sealed record Shows(long Need, int Choice) : Sending;
    }

    /// <summary>The press that waits now on the card that the parts show (null: none). <paramref name="redrawn"/>: the
    /// rows were made again, with no "Sending…" drawn.</summary>
    private void Wait(int? choice, bool redrawn)
    {
        Sending next = choice is not { } c ? Sending.None
            : sending is Sending.Waits w && w.Need == need && w.Choice == c ? sending
            : sending is Sending.Shows s && s.Need == need && s.Choice == c ? sending
            : new Sending.Waits(need, c);
        if (ReferenceEquals(next, sending))
        {
            if (redrawn && sending is Sending.Shows) DrawSending(true);
            return;
        }
        sending = next;
        sendingTimer?.Stop();
        DrawSending(false);
        if (sending is Sending.Waits) sendingTimer?.Start();
    }

    /// <summary>The press's second ran out while it still waits: its "Sending…" shows.</summary>
    private void SendingShows()
    {
        if (sending is not Sending.Waits w) return;
        sending = new Sending.Shows(w.Need, w.Choice);
        DrawSending(true);
    }

    /// <summary>**The Recommended badge** (the Mac's RecommendedBadge; the owner's "Yes, build it" of 28 November 2026 to
    /// the PC's pictures of page P, which draw it on a card with steps): the asking agent's glyph at 14 and "Recommended"
    /// in 12, in a capsule on its row's top edge, 12 in from the row's trailing side, with its middle on the edge, and
    /// room over the row (8 in a chat's card, 10 at hand) so that its upper half stands clear of the row above. Its
    /// colours are the Mac's: the words in the glyph's light colour half mixed with white, the fill the ground under it
    /// with the agent's colour at 25 %, the edge the agent's colour at 80 %. It takes no press and no focus, and an
    /// assistive app reads it in the row's name.</summary>
    private FrameworkElement Recommended(Button row, MarkLook? mark, string words)
    {
        var (tint, _) = Look.Tint(mark);
        var light = mark?.Light ?? new Rgb(1, 1, 1);
        static byte Mix(double a, double b, double by) => (byte)Math.Round(Math.Clamp(a * (1 - by) + b * by, 0, 1) * 255);
        var ground = step ? Look.Canvas : Look.Surface;
        var fill = global::Windows.UI.Color.FromArgb(255, Mix(ground.R / 255.0, tint.R / 255.0, 0.25),
                                                     Mix(ground.G / 255.0, tint.G / 255.0, 0.25), Mix(ground.B / 255.0, tint.B / 255.0, 0.25));
        var ink = global::Windows.UI.Color.FromArgb(255, Mix(light.Red, 1, 0.5), Mix(light.Green, 1, 0.5), Mix(light.Blue, 1, 0.5));
        var label = Look.Words(words, 12, 15, Look.Brush(ink), wrap: false);
        label.FontWeight = Microsoft.UI.Text.FontWeights.Medium;
        label.VerticalAlignment = VerticalAlignment.Center;
        var glyph = Look.Glyph(mark, 14);
        glyph.VerticalAlignment = VerticalAlignment.Center;
        var badge = new Border
        {
            Background = Look.Brush(fill),
            BorderBrush = Look.Brush(global::Windows.UI.Color.FromArgb(204, tint.R, tint.G, tint.B)),
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(3, 1, 8, 1),
            HorizontalAlignment = HorizontalAlignment.Right,
            VerticalAlignment = VerticalAlignment.Top,
            // its middle on the row's top edge (19 high), 12 in from the row's trailing side
            Margin = new Thickness(0, -10, 12, 0),
            IsHitTestVisible = false,
            Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5, Children = { glyph, label } },
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAccessibilityView(badge, Microsoft.UI.Xaml.Automation.Peers.AccessibilityView.Raw);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(row,
            Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(row) + ", " + words);
        return new Grid { Margin = new Thickness(0, step ? 10 : 8, 0, 0), Children = { row, badge } };
    }

    private void DrawTicks()
    {
        for (int i = 0; i < rows.Count; i++)
        {
            bool on = ticked.Contains(i);
            rows[i].Square.Background = on ? Look.Brush(Look.Accent) : Look.Brush(Look.White(0));
            rows[i].Square.BorderBrush = on ? Look.Brush(Look.Accent) : Look.Brush(Look.White(0.45));
            rows[i].Check.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        }
        sendTicksWords.Text = OptionsModel.SendWords(ticked.Count);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(sendTicks, sendTicksWords.Text);
        sendTicks.Visibility = shown.Kind == OptionsKind.Ticks && ticked.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        sendTicks.IsEnabled = answers.CanSendTicks(need, ticked.Count);
    }

    private void DrawSending(bool on)
    {
        int? at = sending switch { Sending.Shows s => s.Choice, Sending.Waits w => w.Choice, _ => null };
        for (int i = 0; i < rows.Count; i++)
            rows[i].Sending.Visibility = on && at == i ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The grid of pictures and their rows: three columns of one width, and for each row of pictures a row of
    /// their options under it, whose height is its highest option's.</summary>
    private Grid PictureGrid(int count)
    {
        double gap = step ? 8 : 7;
        var grid = new Grid { ColumnSpacing = gap, RowSpacing = gap };
        for (int c = 0; c < NeedPictures.Columns; c++)
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        int lines = (count + NeedPictures.Columns - 1) / NeedPictures.Columns;
        for (int r = 0; r < lines * 2; r++) grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        return grid;
    }

    /// <summary>Give's white row (the Mac's NeedOptionButtonStyle.gives): white at 94 %, 100 % under the pointer, 78 % at
    /// the press, with dark words (black at 92 %) and its "Sending…" darker still (black at 60 %, 5.7:1 on its white).</summary>
    private static readonly SolidColorBrush GiveRest = Look.Brush(Look.White(0.94)), GiveLit = Look.Brush(Look.White(1)),
        GivePressed = Look.Brush(Look.White(0.78)), OnWhite = Look.Brush(global::Windows.UI.Color.FromArgb(235, 0, 0, 0)),
        OnWhiteMuted = Look.Brush(global::Windows.UI.Color.FromArgb(153, 0, 0, 0));

    /// <summary>**The words of an option that has no action on this PC** (OptionsModel.Absent): in the place of its row,
    /// at the row's words' place and size, in the muted colour, as plain words: no button, no focus, no hover and no
    /// press (the area's decision of 30 November 2026: the iPhone's unavailable row; "a grey control is a control that
    /// does nothing").</summary>
    private FrameworkElement OptionWords(string label)
    {
        var words = Look.Words(label, step ? 15 : 14, 20, Look.Muted);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(words, label);
        return new Border
        {
            BorderThickness = new Thickness(1),
            Padding = step ? new Thickness(14, 11, 14, 11) : new Thickness(12, 10, 12, 10),
            Child = words,
        };
    }

    private Button Row(string label, bool tick, string sendingWords, bool underPicture = false, bool gives = false, bool primary = false)
    {
        bool onWhite = gives || primary;
        var words = Look.Words(label, step ? 15 : 14, 20, onWhite ? OnWhite : null);
        var square = new Border
        {
            Width = 16,
            Height = 16,
            CornerRadius = new CornerRadius(3),
            BorderThickness = new Thickness(1),
            VerticalAlignment = VerticalAlignment.Center,
        };
        var check = Icons.Of(Icons.Check, Look.Brush(global::Windows.UI.Color.FromArgb(255, 255, 255, 255)), 12);
        check.HorizontalAlignment = HorizontalAlignment.Center;
        check.VerticalAlignment = VerticalAlignment.Center;
        square.Child = check;
        var sending = Look.Words(sendingWords, 12, 16, onWhite ? OnWhiteMuted : Look.Muted, wrap: false);
        sending.VerticalAlignment = VerticalAlignment.Center;
        sending.Visibility = Visibility.Collapsed;
        var line = new Grid { ColumnSpacing = 10 };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        if (tick) line.Children.Add(square);
        else if (gives)
        {
            // the key before its words (the Mac's key.fill, 11 in a chat's card and 13 at hand; Segoe's key glyph, as the
            // hold of a key draws it, Field.cs)
            line.Children.Add(new FontIcon
            {
                Glyph = "\uE8D7", FontSize = step ? 14 : 12, Foreground = OnWhite, VerticalAlignment = VerticalAlignment.Center,
            });
            line.ColumnSpacing = 8;
        }
        else line.ColumnSpacing = 0;
        Grid.SetColumn(words, 1);
        line.Children.Add(words);
        Grid.SetColumn(sending, 2);
        line.Children.Add(sending);
        rows.Add((square, check, sending));
        // Under a picture, the words stand in the middle of a row as high as the highest of its line.
        if (underPicture) line.VerticalAlignment = VerticalAlignment.Center;
        var button = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = underPicture ? VerticalAlignment.Stretch : VerticalAlignment.Top,
            Content = new Border
            {
                Background = onWhite ? GiveRest : Look.Brush(Look.White(0.05)),
                BorderBrush = Look.Brush(Look.White(0.10)),
                BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(4),
                Padding = step ? new Thickness(14, 11, 14, 11) : new Thickness(12, 10, 12, 10),
                MinHeight = step ? 44 : 0,
                Child = line,
            },
        };
        if (onWhite)
        {
            var face = (Border)button.Content;
            button.PointerEntered += (_, _) => face.Background = GiveLit;
            button.PointerExited += (_, _) => face.Background = GiveRest;
            button.PointerCanceled += (_, _) => face.Background = GiveRest;
            button.PointerCaptureLost += (_, _) => face.Background = GiveRest;
            button.AddHandler(UIElement.PointerPressedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => face.Background = GivePressed), true);
            button.AddHandler(UIElement.PointerReleasedEvent, new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => face.Background = GiveLit), true);
        }
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, label);
        return button;
    }
}

/// <summary>**The marks over a card with steps** (owner feature `need_steps`; the owner's "Yes, build it" of 28 November
/// 2026 to the PC's pictures of page P, part 4): one for each question, a dot and its label in a capsule, 6 apart; at
/// the leading side over the title of a chat's card (12 on 18, 9 and 2 in), in the middle between who asks and the title
/// on Needs you (13 on 20, 10 and 3 in). The mark at hand is outlined (white at 40 %) with its words in the text's
/// colour; a done one has its dot green, and a press on it goes back to its question (OwnerStore.BackTo); a later one is
/// dimmed and not enabled, as the one at hand takes no press either. For Narrator each mark is a button with its label,
/// a done one has the value "Done", and the one at hand is selected (<see cref="QuestionMarkPeer"/>). The marks are no
/// motion: the next question stands in one frame.</summary>
internal sealed class QuestionMarks : StackPanel
{
    private readonly IAnswers answers;
    private readonly bool step;
    private long need;

    public QuestionMarks(IAnswers answers, bool step)
    {
        this.answers = answers;
        this.step = step;
        Orientation = Orientation.Horizontal;
        Spacing = 6;
        HorizontalAlignment = step ? HorizontalAlignment.Center : HorizontalAlignment.Left;
        Visibility = Visibility.Collapsed;
    }

    /// <summary>The marks of card <paramref name="id"/>, or none. A mark keeps its button while the card keeps its
    /// number of questions, so the keyboard's focus stays where it is.</summary>
    public void Show(long id, ValueList<QuestionMark> marks)
    {
        need = id;
        Visibility = marks.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        if (Children.Count != marks.Count)
        {
            Children.Clear();
            for (int k = 0; k < marks.Count; k++)
            {
                int question = k;
                var mark = new QuestionMarkButton(step);
                mark.Click += (_, _) => { if (mark.Model.Done) answers.BackTo(need, question); };
                Children.Add(mark);
            }
        }
        for (int k = 0; k < marks.Count; k++) ((QuestionMarkButton)Children[k]).Show(marks[k]);
    }
}

/// <summary>One mark of <see cref="QuestionMarks"/>: a button whose automation peer reads its model.</summary>
internal sealed partial class QuestionMarkButton : Button
{
    /// <summary>The green of a done mark's dot, as the pictures draw it.</summary>
    private static readonly SolidColorBrush DoneGreen = Look.Brush(Look.Rgb(0x6C, 0xC2, 0x87));
    private static readonly SolidColorBrush AtHandEdge = Look.Brush(Look.White(0.4));
    private static readonly SolidColorBrush Edge = Look.Brush(Look.White(0.13));
    private readonly Microsoft.UI.Xaml.Shapes.Ellipse dot = new() { Width = 8, Height = 8, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock words;
    private readonly Border face;

    public QuestionMark Model { get; private set; } = new("", false, false);

    public QuestionMarkButton(bool step)
    {
        Style = (Style)Application.Current.Resources["QuietButtonStyle"];
        CornerRadius = new CornerRadius(12);
        HorizontalAlignment = HorizontalAlignment.Left;
        VerticalAlignment = VerticalAlignment.Center;
        words = Look.Words("", step ? 13 : 12, step ? 20 : 18, wrap: false);
        words.VerticalAlignment = VerticalAlignment.Center;
        face = new Border
        {
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            Padding = step ? new Thickness(10, 3, 10, 3) : new Thickness(9, 2, 9, 2),
            Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { dot, words } },
        };
        Content = face;
    }

    public void Show(QuestionMark model)
    {
        var before = Model;
        Model = model;
        words.Text = model.Label;
        var ink = model.AtHand ? Look.Text : Look.Muted;
        words.Foreground = ink;
        dot.Fill = model.Done ? DoneGreen : null;
        dot.Stroke = model.Done ? null : ink;
        dot.StrokeThickness = model.Done ? 0 : 1.5;
        face.BorderBrush = model.AtHand ? AtHandEdge : Edge;
        IsEnabled = model.Enabled;
        Opacity = model.Done || model.AtHand ? 1 : 0.55;
        ProtectedCursor = Microsoft.UI.Input.InputSystemCursor.Create(model.Done ? Microsoft.UI.Input.InputSystemCursorShape.Hand
                                                                                 : Microsoft.UI.Input.InputSystemCursorShape.Arrow);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(this, model.Label);
        if (Microsoft.UI.Xaml.Automation.Peers.FrameworkElementAutomationPeer.FromElement(this) is QuestionMarkPeer peer)
        {
            if (before.AtHand != model.AtHand)
                peer.RaisePropertyChangedEvent(Microsoft.UI.Xaml.Automation.SelectionItemPatternIdentifiers.IsSelectedProperty, before.AtHand, model.AtHand);
            if (before.Value != model.Value)
                peer.RaisePropertyChangedEvent(Microsoft.UI.Xaml.Automation.ValuePatternIdentifiers.ValueProperty, before.Value, model.Value);
        }
    }

    protected override Microsoft.UI.Xaml.Automation.Peers.AutomationPeer OnCreateAutomationPeer() => new QuestionMarkPeer(this);
}

/// <summary>**What Narrator reads of a mark** (steps-build-design.md, section 5): a button with its label (the button's
/// own peer, which is not enabled where the mark takes no press), the value "Done" of a done mark (UI Automation's Value,
/// read only), and the mark at hand selected (SelectionItem). No count is added.</summary>
internal sealed partial class QuestionMarkPeer
    : Microsoft.UI.Xaml.Automation.Peers.ButtonAutomationPeer,
      Microsoft.UI.Xaml.Automation.Provider.ISelectionItemProvider, Microsoft.UI.Xaml.Automation.Provider.IValueProvider
{
    private readonly QuestionMarkButton owner;

    public QuestionMarkPeer(QuestionMarkButton owner) : base(owner) => this.owner = owner;

    protected override object GetPatternCore(Microsoft.UI.Xaml.Automation.Peers.PatternInterface patternInterface) =>
        patternInterface is Microsoft.UI.Xaml.Automation.Peers.PatternInterface.SelectionItem or Microsoft.UI.Xaml.Automation.Peers.PatternInterface.Value
            ? this : base.GetPatternCore(patternInterface);

    public bool IsSelected => owner.Model.AtHand;
    public Microsoft.UI.Xaml.Automation.Provider.IRawElementProviderSimple SelectionContainer => null!;
    public void AddToSelection() { }
    public void RemoveFromSelection() { }
    public void Select() { }

    public bool IsReadOnly => true;
    public string Value => owner.Model.Value;
    public void SetValue(string value) { }
}

/// <summary>The mark in the place of an answered card's check (owner API 1.280, <see cref="AnswerMark"/>; the owner's "Yes,
/// as drawn" of 21 November 2026, and "Yes, same marks there" for the request at hand in Needs you), at the check's 12
/// pixels: the muted check; the search card's mark of work (circle_hint in the green of work), which turns once in three
/// seconds as the Mac's WorkMark does and rests, green, on a last reading and where Windows' animation effects are off;
/// the search card's red mark of a result that is no success; where the task's row needs him (his "Orange mark" of
/// the same day), the search card's icon of the task's own mark (<see cref="AnswerMark.Row"/>, <see cref="SearchCard.IconOf"/>)
/// in its orange; or, where his own pause holds the task (his "Gray pause, as the row" of the same day), that icon of
/// the row's pause mark in the muted gray of the row. Its <see cref="AnswerMark.Hover"/> shows under the pointer as the system's tooltip (none for the plain
/// check); the work of a task shows its tag under the mark instead (<see cref="WorkTag"/>). An assistive app reads its
/// <see cref="AnswerMark.Words"/> as its name (the Mac's value of the folded card). The compositor turns it, so the app
/// does no work for a frame.</summary>
internal sealed class AnswerMarkView : Grid
{
    private static readonly UISettings Settings = new();
    private static readonly SolidColorBrush FailedTint = Look.Brush(Look.Rgb(0xFF, 0x45, 0x3A));
    /// <summary>A badge's fill and edge: the link's colour at 12 and at 30 %, as the Mac's CardBadge draws them.</summary>
    private static readonly SolidColorBrush BadgeFill = Look.Brush(global::Windows.UI.Color.FromArgb(31, Look.LinkColor.R, Look.LinkColor.G, Look.LinkColor.B));
    private static readonly SolidColorBrush BadgeEdge = Look.Brush(global::Windows.UI.Color.FromArgb(77, Look.LinkColor.R, Look.LinkColor.G, Look.LinkColor.B));
    /// <summary>The widest that the tag's words run before they wrap (the Mac's HoverTag.widest).</summary>
    private const double TagWidest = 360;
    /// <summary>The room around the tag's words, and between the tag and its mark (the Mac's HoverTag.inset and gap).</summary>
    private const double TagInsetX = 9, TagInsetY = 6, TagGap = 6;
    /// <summary>The rest of the pointer on the mark before its tag shows (the Mac's AnsweredMarkView: 350 ms).</summary>
    private static readonly TimeSpan TagRest = TimeSpan.FromMilliseconds(350);
    private FrameworkElement? icon;
    /// <summary>The look drawn now: the mark's symbol, and for the orange and the gray mark the task's own symbol.</summary>
    private (AnswerSymbol, TaskSymbol?)? shown;
    /// <summary>The badge and the title of the tag that the mark has now: a reading with the same ones keeps its tooltip.</summary>
    private (AgentBadge, string)? tagged;
    /// <summary>The tag of a task's work, which this view opens and closes itself (<see cref="OpenTag"/>).</summary>
    private ToolTip? workTag;
    /// <summary>The tag's owner for the system's tooltip service, as large as the mark and at its place: the pointer never
    /// finds it, so the service never opens the tag by itself. A tooltip that the service opens for the pointer stands
    /// where the pointer is, whatever its placement rectangle says (WinUI's ToolTip,
    /// `PerformDirectionalPlacementWithWindowedPopup`).</summary>
    private readonly Border tagOwner = new() { IsHitTestVisible = false };
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? tagRest;

    /// <summary>**Where the tag of a task's work stands** (the Mac's HoverTag): away; the pointer rests on the mark and the
    /// rest's timer runs; the tag shows; or a click, a key or a scroll took it away, and it shows again only after the
    /// pointer left the mark (the Mac's HoverTag.silenced). Only <see cref="Rests"/>, <see cref="OpenTag"/> and <see
    /// cref="CloseTag(TagPhase)"/> change it, and each stops the timer that it leaves.</summary>
    private enum TagPhase { Away, Resting, Shown, Silenced }

    private TagPhase phase;
    /// <summary>Where the mark stood in the window when its tag opened: the tag goes when the mark moves.</summary>
    private global::Windows.Foundation.Point tagAt;
    private bool moves;
    private bool turning;

    public AnswerMarkView()
    {
        Width = Height = 12;
        VerticalAlignment = VerticalAlignment.Center;
        // A clear fill, so that the pointer finds the mark for its words (the icon itself takes no pointer).
        Background = new SolidColorBrush(global::Windows.UI.Color.FromArgb(0, 0, 0, 0));
        Children.Add(tagOwner);
        // the settings are the whole app's: one handler for each mark, also where WinUI raises Loaded twice
        Loaded += (_, _) =>
        {
            Settings.AnimationsEnabledChanged -= AnimationsChanged;
            Settings.AnimationsEnabledChanged += AnimationsChanged;
            Turn();
        };
        Unloaded += (_, _) => { Settings.AnimationsEnabledChanged -= AnimationsChanged; Rest(); CloseTag(); };
        PointerEntered += (_, e) =>
        {
            if (e.Pointer.PointerDeviceType != Microsoft.UI.Input.PointerDeviceType.Touch) Rests();
        };
        PointerExited += (_, _) => LeaveTag();
        PointerCanceled += (_, _) => LeaveTag();
    }

    /// <summary>The pointer came to the mark: its tag shows after the rest (<see cref="TagRest"/>).</summary>
    private void Rests()
    {
        if (workTag is null || phase is TagPhase.Silenced or TagPhase.Shown) return;
        if (tagRest is null)
        {
            tagRest = DispatcherQueue.CreateTimer();
            tagRest.Interval = TagRest;
            tagRest.IsRepeating = false;
            tagRest.OnTick(() => { if (phase == TagPhase.Resting) OpenTag(); });
        }
        phase = TagPhase.Resting;
        tagRest.Stop();
        tagRest.Start();
    }

    /// <summary>The pointer rested on the mark: its tag shows, at its place (<see cref="PlaceTag"/>).</summary>
    private void OpenTag()
    {
        tagRest?.Stop();
        if (workTag is not { } tag || phase == TagPhase.Silenced || !IsLoaded || XamlRoot is null) return;
        phase = TagPhase.Shown;
        tagAt = TransformToVisual(null).TransformPoint(default);
        // A tag that showed before knows its size; a new one takes its place when it has one (Watch, its SizeChanged).
        if (tag.ActualWidth > 0) PlaceTag(tag, new global::Windows.Foundation.Size(tag.ActualWidth, tag.ActualHeight));
        tag.IsOpen = true;
    }

    /// <summary>The pointer left the mark: its tag goes, and the next rest shows it again.</summary>
    private void LeaveTag() => CloseTag(TagPhase.Away);

    /// <summary>The tag goes (the mark moved, hid, left, or has another tag); a tag that a click took away stays away
    /// till the pointer leaves.</summary>
    private void CloseTag() => CloseTag(phase == TagPhase.Silenced ? TagPhase.Silenced : TagPhase.Away);

    private void CloseTag(TagPhase to)
    {
        tagRest?.Stop();
        phase = to;
        if (workTag is { IsOpen: true } tag) tag.IsOpen = false;
    }

    /// <summary>**The tag stands under its mark, its words at the answer line's left edge** (the Mac's HoverTag.show:
    /// `anchor.minX - inset`, the gap under the mark), and above the mark only where the window's bottom ends, so it
    /// never stands over another column, also where the answer line is centred (the request at hand in Needs you). The
    /// mark is the first part of its answer line, so its left edge is the line's. WinUI centres a tooltip that it does
    /// not open for the pointer on its placement rectangle (in its owner's points, which are the mark's): a rectangle as
    /// wide as the tag, from the inset left of the mark, puts the tag's left edge there; it reaches from the gap over the
    /// mark to the gap under it, so the tag stands at the same gap under the mark or over it. <paramref name="size"/>:
    /// the tag's own.</summary>
    private void PlaceTag(ToolTip tag, global::Windows.Foundation.Size size)
    {
        if (!IsLoaded || XamlRoot is null || size.Width <= 0) return;
        double top = TransformToVisual(null).TransformPoint(default).Y;
        var placement = top + ActualHeight + TagGap + size.Height <= XamlRoot.Size.Height
            ? Microsoft.UI.Xaml.Controls.Primitives.PlacementMode.Bottom
            : Microsoft.UI.Xaml.Controls.Primitives.PlacementMode.Top;
        if (tag.Placement != placement)
        {
            tag.Placement = placement;
            // WinUI places an open tag again when its rectangle changes, not when its placement does.
            if (tag.IsOpen) tag.PlacementRect = null;
        }
        tag.PlacementRect = new global::Windows.Foundation.Rect(-TagInsetX, -TagGap, size.Width, ActualHeight + 2 * TagGap);
    }

    public void Show(AnswerMark mark, bool marksMove)
    {
        if ((mark.Symbol, mark.Row) != shown)
        {
            Rest();
            shown = (mark.Symbol, mark.Row);
            if (icon is not null) Children.Remove(icon);
            icon = mark.Symbol switch
            {
                AnswerSymbol.Working => Icons.Of(Icons.Hint, Look.Green, 12),
                AnswerSymbol.Failed => Icons.Of(Icons.Dismiss16, FailedTint, 12),
                AnswerSymbol.Attention => Icons.Of(SearchCard.IconOf(mark.Row ?? TaskSymbol.Alert), Look.Orange, 12),
                AnswerSymbol.Paused => Icons.Of(SearchCard.IconOf(mark.Row ?? TaskSymbol.Paused), Look.Muted, 12),
                _ => Icons.Of(Icons.Check, Look.Muted, 12),
            };
            Children.Insert(0, icon);
        }
        if (marksMove != moves)
        {
            moves = marksMove;
            Rest();
        }
        Turn();
        if (mark.Badge is { } badge && mark.Title is { } title)
        {
            if (tagged != (badge, title))
            {
                // A new title while the tag shows: the new tag shows in its place.
                bool open = phase == TagPhase.Shown && workTag?.IsOpen == true;
                CloseTag();
                tagged = (badge, title);
                workTag = WorkTag(badge, title);
                Watch(workTag);
                ToolTipService.SetToolTip(this, null);
                ToolTipService.SetToolTip(tagOwner, workTag);
                if (open) OpenTag();
            }
        }
        else
        {
            if (workTag is not null)
            {
                CloseTag();
                ToolTipService.SetToolTip(tagOwner, null);
                workTag = null;
            }
            tagged = null;
            ToolTipService.SetToolTip(this, mark.Hover);
        }
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(this, mark.Words ?? "");
    }

    /// <summary>**The hover of a task's work** (the owner's "Yes, badge as drawn" of 21 November 2026; the Mac's
    /// AnsweredMarkView tag): the agent's badge, then " · " and the task's title, in one text that wraps at 360 under
    /// the badge. The badge is the Mac's CardBadge at the words' 12: the agent's mark at 10 (0.82 of the words' size),
    /// then its label in the words' colour, on the link's colour at 12 % with an edge at 30 %, 18 high, so that it stands
    /// a pixel over the line of 16 and a pixel under it, as the Mac's does. It is the system's tooltip, as the other
    /// marks' words are, so it takes no focus and no click; but this view opens it, after the Mac's rest of the pointer
    /// (350 ms, <see cref="OpenTag"/>), and it goes when the pointer leaves, when the mark moves, and at a click, a key or
    /// a scroll (<see cref="Watch"/>); it stands under the mark, its words at the answer line's left edge
    /// (<see cref="PlaceTag"/>), so that it hides no title of the card and no other column.</summary>
    private static ToolTip WorkTag(AgentBadge badge, string title)
    {
        var mark = Look.Glyph(badge.Mark, 10);
        mark.VerticalAlignment = VerticalAlignment.Center;
        var face = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        face.Children.Add(mark);
        face.Children.Add(Look.Words(badge.Label, 12, 16, wrap: false));
        var pill = new Border
        {
            Background = BadgeFill,
            BorderBrush = BadgeEdge,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(4),
            Padding = new Thickness(3, 0, 3, 0),
            // An element in a text stands on the text's baseline: 4 under it, the badge's middle is the line's.
            Margin = new Thickness(0, 0, 0, -4),
            Child = face,
        };
        var line = new Microsoft.UI.Xaml.Documents.Paragraph();
        line.Inlines.Add(new Microsoft.UI.Xaml.Documents.InlineUIContainer { Child = pill });
        line.Inlines.Add(new Microsoft.UI.Xaml.Documents.Run { Text = " · " + title });
        var words = new RichTextBlock
        {
            FontFamily = Look.TextFont,
            FontSize = 12,
            LineHeight = 16,
            LineStackingStrategy = LineStackingStrategy.BlockLineHeight,
            Foreground = Look.Text,
            TextWrapping = TextWrapping.Wrap,
            IsTextSelectionEnabled = false,
            MaxWidth = TagWidest,
        };
        words.Blocks.Add(line);
        // The tooltip's own widest (320) would wrap the words before 360; its room is the Mac's tag's.
        return new ToolTip
        {
            Content = words,
            MaxWidth = double.PositiveInfinity,
            Padding = new Thickness(TagInsetX, TagInsetY, TagInsetX, TagInsetY),
            BorderThickness = new Thickness(1),
            Placement = Microsoft.UI.Xaml.Controls.Primitives.PlacementMode.Bottom,
        };
    }

    /// <summary>While the tag shows: it takes its place again when its size changes (the first time that it shows, WinUI
    /// measures it then), and it goes when its mark moves, hides or leaves, and at a click, a key or a scroll anywhere in
    /// the window, as the Mac's does (HoverTag), and then stays away until the pointer leaves the mark. The window's
    /// content tells it only while it shows, also of a press or a key that a control took.</summary>
    private void Watch(ToolTip tag)
    {
        // The window's content that holds the handlers while this tag shows: the one where they were added, also when the
        // window's content changed meanwhile, and at most once for each Opened that WinUI raises.
        UIElement? root = null;
        var press = new Microsoft.UI.Xaml.Input.PointerEventHandler((_, _) => { if (ReferenceEquals(workTag, tag)) CloseTag(TagPhase.Silenced); });
        var key = new Microsoft.UI.Xaml.Input.KeyEventHandler((_, _) => { if (ReferenceEquals(workTag, tag)) CloseTag(TagPhase.Silenced); });
        void Unwatch()
        {
            root?.RemoveHandler(PointerPressedEvent, press);
            root?.RemoveHandler(PointerWheelChangedEvent, press);
            root?.RemoveHandler(KeyDownEvent, key);
            root = null;
        }
        tag.SizeChanged += (_, e) => { if (tag.IsOpen) PlaceTag(tag, e.NewSize); };
        tag.Opened += (_, _) =>
        {
            Unwatch();
            // a tag that a later title replaced, or a mark that left, before WinUI opened it: it goes at once
            if (!ReferenceEquals(workTag, tag) || phase != TagPhase.Shown)
            {
                tag.IsOpen = false;
                return;
            }
            root = XamlRoot?.Content;
            root?.AddHandler(PointerPressedEvent, press, true);
            root?.AddHandler(PointerWheelChangedEvent, press, true);
            root?.AddHandler(KeyDownEvent, key, true);
            LayoutUpdated -= Moved;
            LayoutUpdated += Moved;
        };
        tag.Closed += (_, _) =>
        {
            Unwatch();
            // A tag of a new title can show before the old one has closed: the watch stays for it.
            if (workTag is not { IsOpen: true }) LayoutUpdated -= Moved;
        };
    }

    /// <summary>A layout of the window while the tag shows: the tag goes when its mark moved, hid or left.</summary>
    private void Moved(object? sender, object e)
    {
        if (workTag is not { IsOpen: true }) return;
        if (!IsLoaded || XamlRoot is null || Visibility != Visibility.Visible) { CloseTag(); return; }
        var at = TransformToVisual(null).TransformPoint(default);
        if (Math.Abs(at.X - tagAt.X) > 0.5 || Math.Abs(at.Y - tagAt.Y) > 0.5) CloseTag();
    }

    /// <summary>Windows' animation effects were turned on or off: the mark follows at once.</summary>
    private void AnimationsChanged(UISettings sender, UISettingsAnimationsEnabledChangedEventArgs args) =>
        DispatcherQueue?.Enqueue(() => { Rest(); Turn(); });

    private void Turn()
    {
        if (turning || shown?.Item1 != AnswerSymbol.Working || !moves || icon is null || !IsLoaded || !Settings.AnimationsEnabled) return;
        var visual = ElementCompositionPreview.GetElementVisual(icon);
        var c = visual.Compositor;
        visual.CenterPoint = new Vector3(6, 6, 0);
        var turn = c.CreateScalarKeyFrameAnimation();
        turn.InsertKeyFrame(0, 0);
        turn.InsertKeyFrame(1, 360, c.CreateLinearEasingFunction());
        turn.Duration = TimeSpan.FromSeconds(3);
        turn.IterationBehavior = AnimationIterationBehavior.Forever;
        visual.StartAnimation("RotationAngleInDegrees", turn);
        turning = true;
    }

    private void Rest()
    {
        if (!turning || icon is null) return;
        turning = false;
        var visual = ElementCompositionPreview.GetElementVisual(icon);
        visual.StopAnimation("RotationAngleInDegrees");
        visual.RotationAngleInDegrees = 0;
    }
}

/// <summary>The picture of a request's option (owner feature `need_pictures`): a square as wide as its column, from the
/// first frame, with a card's corners. The picture stands in it whole, on the fill of a file's place; while its bytes
/// come, the square keeps its size with "Reading…" in it, and a picture that did not come says "Not loaded" with Read
/// again, as a picture of a message does (FileTileView). A click opens it, as a file of a message opens.</summary>
internal sealed partial class OptionPictureView : Panel
{
    private readonly Button face;
    private readonly Image image = new() { Stretch = Stretch.Uniform };
    private readonly TextBlock words = Look.Words("", 12, 16, Look.Muted, wrap: false);
    private readonly Button read;
    private FileTile? tile;

    /// <param name="current">The option's picture now (<see cref="OptionsModel.Click"/>): what a click opens.</param>
    public OptionPictureView(Func<FileTile?> current, Action<FileTile> open, Action<FileTile> again)
    {
        words.HorizontalAlignment = HorizontalAlignment.Center;
        words.VerticalAlignment = VerticalAlignment.Center;
        read = Buttons.IconOnly(Icons.Refresh, "");
        read.HorizontalAlignment = HorizontalAlignment.Center;
        read.VerticalAlignment = VerticalAlignment.Bottom;
        read.Margin = new Thickness(0, 0, 0, 16);
        read.Click += (_, _) => { if (tile is { } t) again(t); };
        face = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Stretch,
            VerticalAlignment = VerticalAlignment.Stretch,
            CornerRadius = new CornerRadius(8),
            Content = new Grid
            {
                Children =
                {
                    // The picture with a card's corners, as FileTileView draws a picture of a message.
                    new Border { CornerRadius = new CornerRadius(8), Background = Look.SelectBrush, Child = image },
                    words,
                    read,
                },
            },
        };
        face.Click += (_, _) => { if (current() is { } t) open(t); };
        Children.Add(face);
    }

    public void Show(FileTile next, ImageSource? picture)
    {
        tile = next;
        image.Source = picture;
        image.Visibility = picture is null ? Visibility.Collapsed : Visibility.Visible;
        words.Text = next.Reading ? next.ReadingWords : next.Words;
        words.Foreground = next.WordsAreWarning ? Look.Orange : Look.Muted;
        words.Visibility = picture is null ? Visibility.Visible : Visibility.Collapsed;
        read.Visibility = picture is null && next.ShowsReadAgain ? Visibility.Visible : Visibility.Collapsed;
        ToolTipService.SetToolTip(read, next.ReadAgainHover);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(read, next.ReadAgainHover);
        ToolTipService.SetToolTip(face, next.Hover);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(face, next.Name);
    }

    /// <summary>A square as wide as the column gives.</summary>
    protected override global::Windows.Foundation.Size MeasureOverride(global::Windows.Foundation.Size available)
    {
        double side = double.IsFinite(available.Width) ? available.Width : 0;
        face.Measure(new global::Windows.Foundation.Size(side, side));
        return new global::Windows.Foundation.Size(side, side);
    }

    protected override global::Windows.Foundation.Size ArrangeOverride(global::Windows.Foundation.Size final)
    {
        face.Arrange(new global::Windows.Foundation.Rect(0, 0, final.Width, final.Width));
        return new global::Windows.Foundation.Size(final.Width, final.Width);
    }
}

/// <summary>A request's card in a chat (NeedRequestCard), as pictures 1, 2a and 16 draw it: its title, its reason
/// (three lines, or whole after Show all, with what it needs from him and its details), "Show all" or "Show less" alone
/// on its row (Discuss left the product: the owner, 13 November 2026), who asks and when, the options and the answer
/// box, his answer. Where the hub says that the card takes a message (owner feature `need_clarify`), his talk with the
/// agent stands over the options and "Needs clarification" under the box (w4-windows-chat.png). After his answer the
/// card folds to its title and his answer with a check.
///
/// His answer waits 5 seconds with Undo (the owner's "Yes, 5 seconds (Recommended)", 21 November 2026;
/// <see cref="RequestCard.Holds"/>): the folded card shows his answer with "Undo" at the end of its line, in the link's
/// colour, and no mark. While his answer's task works, the task's Pause icon stands there (his "Both (Recommended)";
/// <see cref="RequestCard.Pause"/>), 20 square, so the line keeps its height; and the turning mark, the orange mark and
/// the gray mark of his pause open the task's page (his "Yes, open task"; <see cref="RequestCard.OpensTask"/>,
/// <see cref="MarkPress"/>).</summary>
internal sealed class RequestCardView : Grid
{
    private readonly IAnswers answers;
    private readonly StackPanel stack = new() { Spacing = 10 };
    private readonly TextBlock title = Look.Words("", semibold: true);
    private readonly ContentControl why = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
    private readonly ContentControl task = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(0, 11, 0, 0) };
    private readonly TextBlock todoLabel = Look.Words("", 12, 16, Look.Muted, semibold: true);
    private readonly ContentControl todo = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
    private readonly ContentControl details = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch };
    private readonly StackPanel askedQuestions = new() { Spacing = 8, Visibility = Visibility.Collapsed };
    private readonly ContentControl proposalBox = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, Visibility = Visibility.Collapsed };
    private readonly Grid links = new();
    private readonly TextBlock more = Look.Words("", 12, 16, Look.Link, wrap: false);
    private readonly ContentControl moreChevron = new() { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
    private readonly Button moreButton;
    private readonly StackPanel from = new() { Orientation = Orientation.Horizontal, Spacing = 6 };
    private readonly AgentGlyph fromMark = new() { Side = 16, VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock fromWords = Look.Words("", 12, 16, Look.Muted, wrap: false);
    /// <summary>The folded card's answer line: the mark (or the press that holds it), his answer, and at its end Undo or
    /// Pause.</summary>
    private readonly Grid answered = new() { Margin = new Thickness(0, -6, 0, 0) };
    private readonly TextBlock answeredWords = Look.Words("", 12, 16, Look.Muted, wrap: false);
    private readonly AnswerMarkView answeredMark = new();
    private readonly MarkPress markPress = new();
    private readonly Button undo;
    private readonly Button pause;
    private readonly AnswerParts parts;
    /// <summary>The marks of a card with steps, over its title (owner feature `need_steps`).</summary>
    private readonly QuestionMarks marks;
    /// <summary>The place of a key request's form (RequestAnswers.KeyForm; piece U5d).</summary>
    private readonly KeyFormPlace keyForm;
    private RequestCard? card;
    private bool canSend;
    private string shownWhy = "", shownTask = "", shownTodo = "", shownDetails = "", shownFolds = "";
    private bool shownWhole;

    public RequestCardView(IAnswers answers)
    {
        this.answers = answers;
        parts = new AnswerParts(answers, step: false);
        marks = new QuestionMarks(answers, step: false);
        keyForm = new KeyFormPlace(answers, KeyFormAt.Card);
        // his save's look changed: the card draws again (its head, its fold)
        keyForm.Changed += () => { if (card is { } c) Show(c, canSend); };

        moreButton = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3, Children = { more, moreChevron } },
        };
        moreButton.Click += (_, _) =>
        {
            if (card is not { } c) return;
            bool opens = !answers.IsOpen(c.Id, "more");
            answers.SetOpen(c.Id, "more", opens);
            // Show all makes the card taller: in a thread, nothing over it moves (ThreadList.Grows)
            if (opens) Grows?.Invoke();
            Show(c, canSend);
        };
        parts.ClarifyOpens += () => Grows?.Invoke();
        links.Children.Add(moreButton);
        from.Children.Add(fromMark);
        from.Children.Add(fromWords);
        todoLabel.Margin = new Thickness(0, 2, 0, 0);
        answered.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        answered.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        answered.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        answeredWords.TextTrimming = TextTrimming.CharacterEllipsis;
        answeredWords.VerticalAlignment = VerticalAlignment.Center;
        Grid.SetColumn(answeredWords, 1);
        answered.Children.Add(answeredMark);
        answered.Children.Add(answeredWords);
        markPress.Click += (_, _) => { if (card?.OpensTask is { } t) answers.OpenTask(t); };
        // At the end of the line, 8 after his answer (the Mac's Spacer(minLength: 8)): Undo, or the task's Pause.
        undo = LinkPress("Undo", 12, 16);
        undo.Margin = new Thickness(8, 0, 0, 0);
        undo.Click += (_, _) => { if (card is { Holds: true } c) answers.Undo(c.Id); };
        pause = Buttons.IconOnly(Icons.Pause, "Pause", side: 20, size: 12);
        // its 20 stand over the line of 16 and do not make it taller: the card keeps its height when Pause comes and goes
        pause.Margin = new Thickness(8, -2, 0, -2);
        pause.Click += (_, _) => { if (card?.Pause is { } t) answers.Pause(t); };
        var end = new Grid { VerticalAlignment = VerticalAlignment.Center, Children = { undo, pause } };
        Grid.SetColumn(end, 2);
        answered.Children.Add(end);

        stack.Children.Add(marks);
        stack.Children.Add(title);
        stack.Children.Add(keyForm.Head);
        stack.Children.Add(answered);
        stack.Children.Add(why);
        stack.Children.Add(task);
        stack.Children.Add(details);
        stack.Children.Add(todoLabel);
        stack.Children.Add(todo);
        stack.Children.Add(askedQuestions);
        stack.Children.Add(links);
        stack.Children.Add(from);
        stack.Children.Add(parts.Talk);
        stack.Children.Add(proposalBox);
        stack.Children.Add(parts.Options);
        stack.Children.Add(parts.Box);
        stack.Children.Add(keyForm);
        stack.Children.Add(parts.Clarify);
        Children.Add(new Border
        {
            Background = Look.SurfaceBrush,
            BorderBrush = Look.CardEdge,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(16),
            Child = stack,
        });
    }

    /// <summary>His press inside the card makes it taller (Show all, the field of Needs clarification), before the layout
    /// that draws it: the thread keeps its top (ThreadList.Grows).</summary>
    public event Action? Grows;

    public void Show(RequestCard next, bool sendable)
    {
        card = next;
        canSend = sendable;
        title.Text = next.Title;
        // The key card (U5d): its form and its save, found first, because a save that runs, a step that failed or a check
        // that still draws holds the card open over his answer (the Mac's KeySaveCard.folds).
        bool keyCard = next.Answers == RequestAnswers.KeyForm;
        if (keyCard) keyForm.Find(next.Id);
        bool folded = next.Folded && !(keyCard && keyForm.Holds);
        // A card with steps (page P, part 4): its marks over the title; a later question shows its question, who asks,
        // its options and the answer box only (the model gives no reason, task, details or talk there).
        marks.Show(next.Id, folded ? ValueList<QuestionMark>.Empty : next.Questions);
        bool later = next.QuestionAtHand > 0;
        // His answer in his own words is his message bubble (the Mac's rule of 14 November 2026): the card then folds to
        // its title, with no answer line and no check; a pressed option keeps both.
        answered.Visibility = folded && next.ShowsAnswerLine ? Visibility.Visible : Visibility.Collapsed;
        // In the check's place, the mark of where the work of his answer stands (owner API 1.280); none while his
        // answer waits with Undo. A mark of a task's work, of a task that needs him, or of his pause opens the task.
        PlaceMark(next.OpensTask is not null);
        (next.OpensTask is null ? (FrameworkElement)answeredMark : markPress).Visibility =
            next.ShowsCheck ? Visibility.Visible : Visibility.Collapsed;
        answeredMark.Visibility = next.ShowsCheck ? Visibility.Visible : Visibility.Collapsed;
        answeredMark.Show(next.AnswerMark, next.MarkMoves);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(markPress, next.AnswerMark.Words ?? "");
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetHelpText(markPress, next.OpenWords);
        answeredWords.Text = next.AnswerWords;
        // 5 after the mark, as before; at the leading edge where no mark stands (his words, an answer that waits)
        answeredWords.Margin = new Thickness(next.ShowsCheck ? 5 : 0, 0, 0, 0);
        undo.Visibility = next.Holds ? Visibility.Visible : Visibility.Collapsed;
        pause.Visibility = next.Pause is not null && !next.Holds ? Visibility.Visible : Visibility.Collapsed;
        pause.IsEnabled = next.PauseEnabled;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(this, folded ? next.FoldedWords : "");
        // The Mac's card of Founderizer 0.1.239 (NeedRequestCard; the owner, 15 November 2026: "the task itself need to
        // be very clear and also formatted like the chat messages (links, code format etc)"): the reason and the task are
        // message text, a message's room apart (21), and the link shows only when something stands behind it.
        var b = next.Body;
        bool whole = answers.IsOpen(next.Id, "more") && b.MoreClosed is not null;
        if (b.Why != shownWhy || whole != shownWhole)
        {
            shownWhy = b.Why;
            shownWhole = whole;
            if (b.Short || whole) why.Content = Blocks.Of(b.WhyBlocks, b.Why, card: true, copies: true, values: b.WhyValues);
            else
            {
                // The start of a long reason, with its inline marks, in three lines, until Show all.
                var block = Blocks.Marked(b.FoldedWhy);
                block.MaxLines = 3;
                block.TextTrimming = TextTrimming.CharacterEllipsis;
                why.Content = block;
            }
        }
        why.Visibility = folded || later ? Visibility.Collapsed : Visibility.Visible;
        bool taskShows = !folded && b.Task is not null;
        task.Visibility = taskShows ? Visibility.Visible : Visibility.Collapsed;
        if (taskShows && b.Task != shownTask) { shownTask = b.Task!; task.Content = Blocks.Of(b.TaskBlocks, b.Task!, card: true, copies: true, values: b.TaskValues); }
        // Behind the link: the details (a door's script is one fenced block from the hub already, door_script_details),
        // then a task that stays behind it (a door call, a conversation's item), under its label.
        bool detailsShow = !folded && whole && b.Details is not null;
        details.Visibility = detailsShow ? Visibility.Visible : Visibility.Collapsed;
        if (detailsShow && b.Details != shownDetails)
        {
            shownDetails = b.Details!;
            details.Content = Blocks.Of(b.DetailsBlocks, b.Details!, script: b.DetailsIsScript, card: true, copies: true, values: b.DetailsValues);
        }
        bool todoShows = !folded && whole && b.TodoBehind is not null;
        todoLabel.Text = b.TodoLabel;
        todoLabel.Visibility = todo.Visibility = todoShows ? Visibility.Visible : Visibility.Collapsed;
        if (todoShows && b.TodoBehind != shownTodo) { shownTodo = b.TodoBehind!; todo.Content = Blocks.Of(b.TodoBehindBlocks, b.TodoBehind!, card: true, copies: true, values: b.TodoBehindValues); }
        bool questionsShow = !folded && whole && b.AskedQuestions.Count > 0;
        askedQuestions.Visibility = questionsShow ? Visibility.Visible : Visibility.Collapsed;
        // The folds are drawn again only when their names, words or open states change (FoldsKey), so a fold's press keeps
        // its focus when the card shows again with no change.
        var foldsKey = questionsShow ? FoldsKey(next.Id, b.AskedQuestions, answers) : "";
        if (foldsKey != shownFolds)
        {
            shownFolds = foldsKey;
            askedQuestions.Children.Clear();
            if (questionsShow)
                FillAskedQuestions(askedQuestions, next.Id, b.AskedQuestions, answers, step: false, () =>
                {
                    Grows?.Invoke();
                    if (card is { } c) Show(c, canSend);
                });
        }
        more.Text = (whole ? b.MoreOpen : b.MoreClosed) ?? "";
        moreChevron.Content = Icons.Of(whole ? Icons.ChevronDown : Icons.ChevronRight, Look.Link, 12);
        moreChevron.Visibility = b.MoreChevron ? Visibility.Visible : Visibility.Collapsed;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(moreButton, more.Text);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(moreButton, FoldWords.State(whole));
        moreButton.Visibility = folded || b.MoreClosed is null ? Visibility.Collapsed : Visibility.Visible;
        links.Visibility = moreButton.Visibility;
        from.Visibility = folded ? Visibility.Collapsed : Visibility.Visible;
        fromMark.Mark = next.Mark;
        fromMark.Visibility = next.Mark is null ? Visibility.Collapsed : Visibility.Visible;
        fromWords.Text = next.From;
        // the card's dispatch (RequestAnswers): its options and box, or a key's form (U5d)
        bool options = !folded && next.Answers == RequestAnswers.Options;
        parts.Options.Visibility = parts.Box.Visibility = options ? Visibility.Visible : Visibility.Collapsed;
        if (options) parts.Show(next.Id, next.Options, next.Answer, sendable);
        // **A key request goes to its title and a mark when he saves** (the Mac's keyHead): while his save runs and its check
        // draws, and folded once a saved key answered it, the card is its title and the mark, with no words
        bool expanded = answers.IsOpen(next.Id, "more");
        bool keyHead = keyCard && (folded ? next.SavedKey : keyForm.Collapsed(expanded));
        if (keyCard) keyForm.Show(next.Id, keyForm.ShowsForm(!next.Folded), expanded, keyHead);
        else keyForm.Visibility = keyForm.Head.Visibility = Visibility.Collapsed;
        // a folded card's model has no talk and no link
        parts.ShowClarify(next.Id, next.Talk, next.Clarify);
        bool showProposal = !folded && !later && b.Proposal is not null;
        proposalBox.Visibility = showProposal ? Visibility.Visible : Visibility.Collapsed;
        if (showProposal) proposalBox.Content = BuildProposalBox(b.Proposal!);
        title.Visibility = keyHead ? Visibility.Collapsed : Visibility.Visible;
        if (keyHead)
            foreach (var part in new UIElement[] { answered, why, task, details, todoLabel, todo, askedQuestions, links, from, parts.Talk, proposalBox })
                part.Visibility = Visibility.Collapsed;
    }

    /// <summary>The mark stands in its press while it opens a task, else alone, as before: a mark that opens nothing has
    /// no hand, no fill and no place in the keyboard's order.</summary>
    private void PlaceMark(bool opens)
    {
        bool inPress = ReferenceEquals(markPress.Content, answeredMark);
        if (opens == inPress) return;
        if (opens)
        {
            answered.Children.Remove(answeredMark);
            markPress.Content = answeredMark;
            answered.Children.Insert(0, markPress);
        }
        else
        {
            markPress.Content = null;
            answered.Children.Remove(markPress);
            answered.Children.Insert(0, answeredMark);
        }
    }

    /// <summary>The fold whose press draws the folds again, and the focus that the press had: the fill that draws that fold
    /// again gives the same focus to the fold's new press once it stands in the window (<see cref="FillAskedQuestions"/>).
    /// The window has one UI thread, and a press draws only its own page again.</summary>
    private static (long Need, string Key, FocusState How)? refocus;

    /// <summary>The asking agents' folds of a request as a fill draws them: each fold's name, its words and whether it is
    /// open. A view draws its folds again only when this changes: the window shows its page again at each tick of its clock
    /// (every 30 s) and at each change of the store, and a fold that it draws again loses the focus.</summary>
    internal static string FoldsKey(long needId, ValueList<RequestAskedQuestion> questions, IAnswers answers) =>
        needId + "\u001f" + string.Join("\u001e", questions.Select((q, i) =>
            q.Label + "\u001d" + q.Text + "\u001d" + (answers.IsOpen(needId, $"question-{i}") ? "open" : "closed")));

    /// <summary>Closed folds for asking agents' own words inside Details (owner feature `need_question_fold`, API 1.427).</summary>
    internal static void FillAskedQuestions(
        StackPanel target,
        long needId,
        ValueList<RequestAskedQuestion> questions,
        IAnswers answers,
        bool step,
        Action onToggle)
    {
        for (int i = 0; i < questions.Count; i++)
        {
            var q = questions[i];
            var key = $"question-{i}";
            var isOpen = answers.IsOpen(needId, key);
            var item = new StackPanel { Spacing = 6 };
            var label = Look.Words(q.Label, 12, 16, Look.Muted, wrap: false);
            var chev = new ContentControl
            {
                IsTabStop = false,
                VerticalAlignment = VerticalAlignment.Center,
                Content = Icons.Of(isOpen ? Icons.ChevronDown : Icons.ChevronRight, Look.Muted, 11),
            };
            var toggle = new HandButton
            {
                Style = (Style)Application.Current.Resources["QuietButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Left,
                VerticalAlignment = VerticalAlignment.Center,
                Content = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Children = { label, chev } },
            };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(toggle, q.Label);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(toggle, FoldWords.State(isOpen));
            toggle.Click += (_, _) =>
            {
                // The press draws the folds again, with a new press for each fold: the new press of this fold takes the focus
                // that this one had, so a press by the keyboard keeps its place and Narrator reads the fold again, as the
                // Mac's NeedQuestionFolds keeps its button.
                refocus = toggle.FocusState == FocusState.Unfocused ? null : (needId, key, toggle.FocusState);
                answers.SetOpen(needId, key, !answers.IsOpen(needId, key));
                onToggle();
                refocus = null;
            };
            if (refocus is { } again && again.Need == needId && again.Key == key)
            {
                refocus = null;
                // A press takes the focus only once it stands in the window: the request at hand puts its folds there
                // after this fill.
                void Take(object sender, RoutedEventArgs e)
                {
                    toggle.Loaded -= Take;
                    toggle.Focus(again.How);
                }
                toggle.Loaded += Take;
            }
            item.Children.Add(toggle);
            if (isOpen)
            {
                var content = step
                    ? Blocks.Of(q.Blocks, q.Text, measure: Blocks.Measure.Step, copies: true, values: q.Values)
                    : Blocks.Of(q.Blocks, q.Text, card: true, copies: true, values: q.Values);
                item.Children.Add(new Border
                {
                    BorderBrush = Look.CardEdge,
                    BorderThickness = new Thickness(2, 0, 0, 0),
                    Padding = new Thickness(10, 0, 0, 0),
                    Child = content,
                });
            }
            target.Children.Add(item);
        }
    }

    /// <summary>Proposal box above the options (owner feature `need_proposal`, API 1.429).</summary>
    internal static UIElement BuildProposalBox(NeedProposal proposal)
    {
        var box = new StackPanel { Spacing = 8 };
        if (proposal.IsDraft)
        {
            var meta = new StackPanel { Spacing = 3 };
            void AddMeta(string label, string? value, bool strong = false)
            {
                if (string.IsNullOrEmpty(value)) return;
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                row.Children.Add(Look.Words(label, 12, 16, Look.Muted, wrap: false));
                row.Children.Add(Look.Words(value, 12, 16, strong ? null : Look.Muted, semibold: strong));
                meta.Children.Add(row);
            }
            AddMeta("To", proposal.To is { Count: > 0 } ? string.Join(", ", proposal.To) : null);
            AddMeta("Cc", proposal.Cc is { Count: > 0 } ? string.Join(", ", proposal.Cc) : null);
            AddMeta("Subject", proposal.Subject, strong: true);
            AddMeta("From", proposal.Account);
            box.Children.Add(meta);
            box.Children.Add(new Border { Height = 1, Background = Look.CardEdge });
            var body = proposal.Sent?.Text ?? proposal.Text;
            if (!string.IsNullOrEmpty(body))
                box.Children.Add(Look.Words(body, 13, 19));
        }
        else if (proposal.IsChange)
        {
            if (!string.IsNullOrEmpty(proposal.Where))
                box.Children.Add(Look.Words(proposal.Where, 12, 16, Look.Muted, semibold: true));
            foreach (var item in proposal.Changes ?? [])
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                row.Children.Add(Look.Words(item.Name, 12, 16, Look.Muted, wrap: false));
                if (!string.IsNullOrEmpty(item.Old))
                {
                    var oldText = Look.Words(item.Old, 13, 19, Look.Muted, wrap: false);
                    oldText.TextDecorations = global::Windows.UI.Text.TextDecorations.Strikethrough;
                    row.Children.Add(oldText);
                    row.Children.Add(Look.Words("→", 12, 16, Look.Muted, wrap: false));
                }
                row.Children.Add(Look.Words(item.New, 13, 19, semibold: true));
                box.Children.Add(row);
            }
        }
        return new Border
        {
            Background = Look.SurfaceBrush,
            BorderBrush = Look.CardEdge,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12),
            Child = box,
        };
    }

    /// <summary>A press in words in the link's colour, with the hand, as Undo (the Mac's Undo with its link pointer).</summary>
    internal static Button LinkPress(string words, double size, double lineHeight)
    {
        var label = Look.Words(words, size, lineHeight, Look.Link, wrap: false);
        var button = new HandButton
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Left,
            VerticalAlignment = VerticalAlignment.Center,
            Content = label,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(button, words);
        return button;
    }
}

/// <summary>**The place of a key request's form** (U5b's card dispatch: <see cref="RequestAnswers.KeyForm"/>; the Mac's
/// SecretRequestForm in NeedRequestCard.whole and NeedStep): the chat's card and the request at hand draw it where every
/// other request has its options and box. It holds the key card (PC piece U5d, <see cref="KeyCardPart"/>): the secure form
/// over L5's SecretForm, its saved state and its Needs clarification; the hub refuses every other answer to a key request.
/// The card's view asks it whether a save holds the card (<see cref="Holds"/>) and whether the card is its head
/// (<see cref="Collapsed"/>), and puts its <see cref="Head"/> in the title's place.</summary>
internal sealed class KeyFormPlace : ContentControl
{
    private readonly IAnswers answers;
    private readonly KeyCardPart part;
    private OwnerNeed? need;

    /// <summary>His save's look changed, or the form ended: the card draws again.</summary>
    public event Action? Changed;

    public KeyFormPlace(IAnswers answers, KeyFormAt at)
    {
        this.answers = answers;
        part = new KeyCardPart(at);
        IsTabStop = false;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Visibility = Visibility.Collapsed;
        Content = part.View;
        // after the draw that saw the change, never inside it: the card draws again from its own Show
        part.Changed += () => DispatcherQueue?.Enqueue(() => Changed?.Invoke());
        // a save that starts closes the card's long part, so the card has nothing open under the ring (the Mac's took)
        part.Goes += () => { if (need is { } n) answers.SetOpen(n.Id, "more", false); };
    }

    /// <summary>The title and the mark of his save, in the card's title's place.</summary>
    public FrameworkElement Head => part.Head;

    public bool Holds => part.Holds;

    public bool Collapsed(bool expanded) => part.Collapsed(expanded);

    public bool ShowsForm(bool open) => part.ShowsForm(open);

    /// <summary>The form of key request <paramref name="id"/> and its save, found before the card decides what it draws.</summary>
    public void Find(long id)
    {
        var keys = answers.KeyForms;
        need = keys?.State.Fleet is { } fleet ? fleet.Needs.Concat(fleet.AnsweredNeeds ?? []).FirstOrDefault(n => n.Id == id) : null;
        part.Find(keys?.Forms, keys?.State, need);
    }

    /// <summary>The form, where <paramref name="shows"/>, and the head, where <paramref name="headShows"/>.
    /// <paramref name="expanded"/>: the card's long part is open, which shows the request's note.</summary>
    public void Show(long id, bool shows, bool expanded, bool headShows)
    {
        var keys = answers.KeyForms;
        Visibility = shows ? Visibility.Visible : Visibility.Collapsed;
        if (need is { } n && n.Id == id && keys is { } k) part.Show(k.Forms, k.State, n, expanded, shows, headShows);
        else Head.Visibility = Visibility.Collapsed;
    }
}

/// <summary>A button with the hand under the pointer.</summary>
internal class HandButton : Button
{
    public HandButton() => ProtectedCursor = Microsoft.UI.Input.InputSystemCursor.Create(Microsoft.UI.Input.InputSystemCursorShape.Hand);
}

/// <summary>**A press of an answered card's mark opens its task** (the owner's "Both (Recommended)" and "Yes, open task"
/// of 21 November 2026; the Mac's AnsweredMarkView.pressable): the mark in it at its own place, the hand and a soft fill,
/// a circle 3 wider than the mark, under the pointer (his sign of a press), the system's focus frame, and Enter or Space
/// from the keyboard. The mark's own words and its tag under the pointer stay.</summary>
internal sealed class MarkPress : HandButton
{
    private static readonly SolidColorBrush Fill = Look.Brush(Look.White(0.16));
    private static readonly SolidColorBrush Clear = new(global::Windows.UI.Color.FromArgb(0, 0, 0, 0));

    public MarkPress()
    {
        Style = (Style)Application.Current.Resources["ChipKeyStyle"];
        Width = Height = 18;
        Margin = new Thickness(-3);
        CornerRadius = new CornerRadius(9);
        VerticalAlignment = VerticalAlignment.Center;
        Background = Clear;
        PointerEntered += (_, _) => Background = Fill;
        PointerExited += (_, _) => Background = Clear;
        PointerCanceled += (_, _) => Background = Clear;
        PointerCaptureLost += (_, _) => Background = Clear;
    }
}

/// <summary>The request at hand in Needs you (NeedStep), as picture 3 and picture 2b of the second set draw it: the
/// asking agent's mark at 48, who asks and how long ago with the orange hourglass while an agent's work waits on it, the
/// title, the reason, "Details" with its chevron (opened: what it needs from him and its details, from the leading edge),
/// the options and the answer box, his answer. Where the hub says that the request takes a message (owner feature
/// `need_clarify`), "Needs clarification" stands in the middle under the box (w4-windows-needs.png), and his talk with
/// the agent over the options, and over his answer once the request ended, where it keeps its place.</summary>
internal sealed class RequestStepView : StackPanel
{
    private readonly IAnswers answers;
    private readonly AgentGlyph mark = new() { Side = 48, HorizontalAlignment = HorizontalAlignment.Center };
    private readonly TextBlock fromWords = Look.Words("", 12, 16, Look.Muted, wrap: false);
    private readonly FrameworkElement hourglass = Icons.Of(Icons.Hourglass, Look.Orange);
    /// <summary>Who asks and when, with the hourglass, in the middle of the line.</summary>
    private readonly StackPanel from;
    /// <summary>The clock at the line's right end (owner feature `need_later`; the Mac's NeedLaterButton): its menu of
    /// times, which key L opens too.</summary>
    private readonly Button later;
    /// <summary>The clock's menu shows: a second L or press opens no second one.</summary>
    private bool menuOpen;
    private readonly TextBlock title = Look.Words("", 20, 28, semibold: true);
    private readonly ContentControl why = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(0, 12, 0, 0) };
    private readonly ContentControl task = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(0, 12, 0, 0) };
    private readonly Button details;
    private readonly TextBlock detailsWords = Look.Words("", 15, 20, Look.Link, wrap: false);
    private readonly ContentControl chevron = new() { IsTabStop = false, VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel more = new() { Spacing = 12, Margin = new Thickness(0, 14, 0, 0) };
    private readonly ContentControl proposalBox = new() { IsTabStop = false, HorizontalContentAlignment = HorizontalAlignment.Stretch, Margin = new Thickness(0, 14, 0, 0), Visibility = Visibility.Collapsed };
    private readonly StackPanel answered = new() { Orientation = Orientation.Horizontal, Spacing = 6, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 18, 0, 0) };
    private readonly TextBlock answeredWords = Look.Words("", 15, 20, Look.Muted, wrap: false);
    private readonly AnswerMarkView answeredMark = new();
    private readonly AnswerParts parts;
    /// <summary>The marks of a card with steps, between who asks and the title (owner feature `need_steps`).</summary>
    private readonly QuestionMarks marks;
    /// <summary>The place of a key request's form (RequestAnswers.KeyForm; piece U5d).</summary>
    private readonly KeyFormPlace keyForm;
    private RequestStep? step;
    private bool canSend;
    private string shownWhy = "", shownTask = "";
    /// <summary>What stands behind the link, as the last Show drew it: the request, whether it is open, the details, the task
    /// behind it, their values, and the asking agents' folds (<see cref="RequestCardView.FoldsKey"/>). The text of each
    /// gives its blocks.</summary>
    private sealed record MoreDrawn(long Need, bool Open, string? Details, bool Script, ValueList<ValueList<CardValue>> DetailsValues,
                                    string? Todo, ValueList<ValueList<CardValue>> TodoValues, string Folds);
    private MoreDrawn? shownMore;

    public RequestStepView(IAnswers answers)
    {
        this.answers = answers;
        Width = 540;
        HorizontalAlignment = HorizontalAlignment.Center;
        parts = new AnswerParts(answers, step: true);
        keyForm = new KeyFormPlace(answers, KeyFormAt.Step) { Margin = new Thickness(0, 24, 0, 0) };
        keyForm.Changed += () => { if (step is { } s) Show(s, canSend); };
        marks = new QuestionMarks(answers, step: true) { Margin = new Thickness(0, 16, 0, 0) };
        title.FontFamily = Look.Display;
        title.TextAlignment = TextAlignment.Center;
        title.Margin = new Thickness(0, 14, 0, 0);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(title, "NeedAtHand");

        from = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            HorizontalAlignment = HorizontalAlignment.Center,
            Children = { fromWords, hourglass },
        };
        // The clock stands at the right end of the line of who asks and takes no room over or under it; the room of the
        // clock stands at both ends of the line while it shows, so the line keeps its middle (the Mac's fromLine).
        later = Buttons.IconOnly(Icons.Clock, NeedLater.ButtonWords, side: 22, size: 12, ink: Look.Muted);
        later.HorizontalAlignment = HorizontalAlignment.Right;
        later.Visibility = Visibility.Collapsed;
        later.Click += (_, _) => OpenLater();
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(later, "NeedLater");
        // **Key L opens the menu** (the Mac's NeedsBoard key L): only while the clock shows on the request that is on the
        // screen (RequestStep.LaterKey: the page keeps its last request while it shows none), with no other key held, and
        // only where the focus is in no text box, which takes the letter as his words. WinUI writes no key into the
        // clock's tooltip, which stays the Mac's "Later".
        var keyL = new Microsoft.UI.Xaml.Input.KeyboardAccelerator
        {
            Key = global::Windows.System.VirtualKey.L,
            Modifiers = global::Windows.System.VirtualKeyModifiers.None,
        };
        keyL.Invoked += (_, e) =>
        {
            if (XamlRoot is not { } root || menuOpen || step is not { } s ||
                !s.LaterKey(shown: IsLoaded && Visibility == Visibility.Visible && later.Visibility == Visibility.Visible,
                            inText: Microsoft.UI.Xaml.Input.FocusManager.GetFocusedElement(root) is TextBox or RichEditBox or PasswordBox))
                return;
            e.Handled = true;
            OpenLater(byKey: true);
        };
        later.KeyboardAccelerators.Add(keyL);
        later.KeyboardAcceleratorPlacementMode = Microsoft.UI.Xaml.Input.KeyboardAcceleratorPlacementMode.Hidden;
        var fromLine = new Grid { Margin = new Thickness(0, 14, 0, 0), Children = { from, later } };
        details = new Button
        {
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            HorizontalAlignment = HorizontalAlignment.Center,
            Margin = new Thickness(0, 10, 0, 0),
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 3,
                Children = { detailsWords, chevron },
            },
        };
        details.Click += (_, _) =>
        {
            if (step is not { } s) return;
            answers.SetOpen(s.Id, "more", !answers.IsOpen(s.Id, "more"));
            Show(s, canSend);
        };
        parts.Options.Margin = new Thickness(0, 24, 0, 0);
        parts.Box.Margin = new Thickness(0, 8, 0, 0);
        Children.Add(mark);
        Children.Add(fromLine);
        Children.Add(marks);
        Children.Add(title);
        Children.Add(why);
        Children.Add(task);
        Children.Add(details);
        Children.Add(more);
        parts.Talk.Margin = new Thickness(0, 24, 0, 0);
        Children.Add(parts.Talk);
        answered.Children.Add(answeredMark);
        answered.Children.Add(answeredWords);
        // No Undo here: his answer at hand leaves at once, and the badge under the next request has its Undo (the Mac's F12;
        // NeedsPage's badge).
        Children.Add(answered);
        Children.Add(proposalBox);
        Children.Add(parts.Options);
        Children.Add(parts.Box);
        Children.Add(keyForm);
        Children.Add(parts.Clarify);
    }

    /// <summary>**The clock's menu** (the Mac's NeedLaterButton popover; picture 2-later-menu.png), under the clock: the
    /// header "Show it again" in small muted words, which is no row and takes no focus, then a row for each time
    /// (NeedLater.Choices), its words at the leading side and its time muted at the trailing side. The row under the
    /// pointer, or the keyboard's row, has the accent's fill with white words; key L puts the keyboard on the first row. A
    /// press sets the card aside, which then waits 5 seconds with Undo. The clock keeps its pressed fill while the menu
    /// shows. For Narrator each row is a button with its words and its time. Its times are read when it opens. Nothing
    /// opens while the clock does not show.</summary>
    public void OpenLater(bool byKey = false)
    {
        if (step is not { LaterShows: true } s || menuOpen) return;
        var choices = answers.LaterChoices();
        if (choices.Count == 0) return;
        var menu = new Flyout { Placement = Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.Bottom };
        var clockFace = later.Content as Grid;
        var rows = new StackPanel { Spacing = 2, MinWidth = 210, XYFocusKeyboardNavigation = Microsoft.UI.Xaml.Input.XYFocusKeyboardNavigationMode.Enabled };
        var header = Look.Words(NeedLater.MenuHeader, 12, 16, Look.Muted, wrap: false);
        header.Margin = new Thickness(10, 2, 10, 4);
        rows.Children.Add(header);
        var accent = Look.Brush(Look.Accent);
        var white = Look.Brush(Look.Rgb(0xFF, 0xFF, 0xFF));
        var faces = new List<(Button Row, Grid Face, TextBlock Words, TextBlock Time)>();
        Button? lit = null;
        void Light(Button? row)
        {
            lit = row;
            foreach (var (each, face, words, time) in faces)
            {
                var on = each == row;
                face.Background = on ? accent : null;
                words.Foreground = on ? white : Look.Text;
                time.Foreground = on ? white : Look.Muted;
            }
        }
        foreach (var choice in choices)
        {
            var until = choice.Until;
            var words = Look.Words(choice.Label, wrap: false);
            words.VerticalAlignment = VerticalAlignment.Center;
            var time = Look.Words(choice.Time, 12, 16, Look.Muted, wrap: false);
            time.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(time, 1);
            var face = new Grid { ColumnSpacing = 12, Padding = new Thickness(10, 6, 10, 6), CornerRadius = new CornerRadius(4), Children = { words, time } };
            face.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            face.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var row = new Button
            {
                Style = (Style)Application.Current.Resources["QuietButtonStyle"],
                HorizontalAlignment = HorizontalAlignment.Stretch,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
                // the accent's fill marks the keyboard's row, as a menu's
                UseSystemFocusVisuals = false,
                Content = face,
            };
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(row, choice.Spoken);
            row.PointerEntered += (_, _) => Light(row);
            // the pointer that leaves gives the mark back to the keyboard's row, which has no other mark (the verdict's could 2)
            row.PointerExited += (_, _) => { if (lit == row) Light(faces.FirstOrDefault(f => f.Row.FocusState == FocusState.Keyboard).Row); };
            row.GotFocus += (_, _) => { if (row.FocusState == FocusState.Keyboard) Light(row); };
            // **A double click on a row answers nothing on the next card**: the menu closes at the first click and the next
            // request comes to hand under the pointer, so the row's press counts with the answering controls' presses
            // (WatchPress, as Undo's) and its click is the first of a double click there. The row itself acts at each click.
            WatchPress(row);
            row.Click += (_, _) =>
            {
                _ = SecondClick();
                menu.Hide();
                answers.Later(s.Id, until);
            };
            faces.Add((row, face, words, time));
            rows.Children.Add(row);
        }
        menu.Opened += (_, _) =>
        {
            menuOpen = true;
            if (clockFace is not null)
            {
                clockFace.CornerRadius = new CornerRadius(4);
                clockFace.Background = (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["PressedBrush"];
            }
            if (byKey) faces[0].Row.Focus(FocusState.Keyboard);
        };
        menu.Closed += (_, _) =>
        {
            menuOpen = false;
            if (clockFace is not null) clockFace.Background = null;
        };
        menu.Content = rows;
        menu.ShowAt(later);
    }

    /// <summary>**A control beside the request at hand that its double click can reach** (Undo of his answer's badge):
    /// its press counts with the answering controls' presses (<see cref="AnswerParts.SecondClick"/>), and
    /// <see cref="SecondClick"/> says that its click is the second of a double click.</summary>
    public void WatchPress(UIElement control) => parts.Watch(control);

    /// <summary>The click that comes now on a control of <see cref="WatchPress"/> is the second of a double click.</summary>
    public bool SecondClick() => parts.SecondClick();

    public void Show(RequestStep next, bool sendable)
    {
        step = next;
        canSend = sendable;
        mark.Mark = next.Mark;
        fromWords.Text = next.From;
        later.Visibility = next.LaterShows ? Visibility.Visible : Visibility.Collapsed;
        from.Margin = next.LaterShows ? new Thickness(30, 0, 30, 0) : new Thickness(0);
        hourglass.Visibility = next.Waits ? Visibility.Visible : Visibility.Collapsed;
        ToolTipService.SetToolTip(hourglass, next.Waits ? next.WaitWords : null);
        hourglass.IsHitTestVisible = next.Waits;
        title.Text = next.Title;
        // A card with steps (page P, part 4): its marks between who asks and the title; a later question shows its
        // question, its options and the answer box only.
        marks.Show(next.Id, next.Ended ? ValueList<QuestionMark>.Empty : next.Questions);
        why.Visibility = next.QuestionAtHand > 0 ? Visibility.Collapsed : Visibility.Visible;
        // The Mac's request at hand of Founderizer 0.1.239 (NeedStep): the reason and the task as message text in the
        // step's one size, the task under the reason; both in the middle as a step's line, or from the leading edge when
        // the task is a list, a command or several paragraphs (CentredClosed, CentredOpen); a long reason opens in place.
        var b = next.Body;
        bool open = answers.IsOpen(next.Id, "more") && b.MoreClosed is not null;
        bool centred = open ? b.CentredOpen : b.CentredClosed;
        var whyKey = (b.Short || open ? "whole\u001f" : "start\u001f") + centred + "\u001f" + b.Why;
        if (whyKey != shownWhy)
        {
            shownWhy = whyKey;
            if (b.Short || open) why.Content = Blocks.Of(b.WhyBlocks, b.Why, measure: Blocks.Measure.Step, copies: true, centred: centred, values: b.WhyValues);
            else
            {
                // The start of a long reason, with its inline marks, in three lines, until Show all.
                var start = Blocks.Marked(b.FoldedWhy, size: 15, lineHeight: 23, codeSize: 13.5);
                start.MaxLines = 3;
                start.TextTrimming = TextTrimming.CharacterEllipsis;
                start.TextAlignment = centred ? TextAlignment.Center : TextAlignment.Left;
                why.Content = start;
            }
        }
        task.Visibility = b.Task is null ? Visibility.Collapsed : Visibility.Visible;
        var taskKey = centred + "\u001f" + b.Task;
        if (b.Task is { } words && taskKey != shownTask)
        {
            shownTask = taskKey;
            task.Content = Blocks.Of(b.TaskBlocks, words, measure: Blocks.Measure.Step, copies: true, centred: centred, values: b.TaskValues);
        }
        detailsWords.Text = (open ? b.MoreOpen ?? b.MoreClosed : b.MoreClosed) ?? "";
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(details, detailsWords.Text);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetItemStatus(details, FoldWords.State(open));
        details.Visibility = b.MoreClosed is null ? Visibility.Collapsed : Visibility.Visible;
        chevron.Content = Icons.Of(open ? Icons.ChevronDown : Icons.ChevronRight, Look.Link, 12);
        chevron.Visibility = b.MoreChevron ? Visibility.Visible : Visibility.Collapsed;
        // Behind the link, drawn again only when what stands there changes (MoreDrawn): the window shows the request at
        // hand again at each tick of its clock (every 30 s) and at each change of the store, and a press that it draws
        // again (a fold, a copy) loses the focus.
        var drawn = new MoreDrawn(next.Id, open, b.Details, b.DetailsIsScript, b.DetailsValues, b.TodoBehind, b.TodoBehindValues,
                                  open ? RequestCardView.FoldsKey(next.Id, b.AskedQuestions, answers) : "");
        if (!drawn.Equals(shownMore))
        {
            shownMore = drawn;
            more.Children.Clear();
            if (open)
            {
                // Behind the link, from the leading edge: the details (a door's script wraps), then a task that stays there.
                if (b.Details is { } text)
                    more.Children.Add(Blocks.Of(b.DetailsBlocks, text, script: b.DetailsIsScript, measure: Blocks.Measure.Step, copies: true, values: b.DetailsValues));
                if (b.TodoBehind is { } behind)
                {
                    more.Children.Add(Look.Words(b.TodoLabel, 15, 23, Look.Muted, semibold: true));
                    more.Children.Add(Blocks.Of(b.TodoBehindBlocks, behind, measure: Blocks.Measure.Step, copies: true, values: b.TodoBehindValues));
                }
                if (b.AskedQuestions.Count > 0)
                {
                    var folds = new StackPanel { Spacing = 8 };
                    RequestCardView.FillAskedQuestions(folds, next.Id, b.AskedQuestions, answers, step: true, () =>
                    {
                        if (step is { } s) Show(s, canSend);
                    });
                    more.Children.Add(folds);
                }
            }
        }
        more.Visibility = more.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        // An ended request at hand (he chose it among the answered ones): his answer, and nothing to press. In the check's
        // place, the card's mark of where the work of his answer stands (owner API 1.280; his "Yes, same marks there").
        answered.Visibility = next.Ended ? Visibility.Visible : Visibility.Collapsed;
        answeredMark.Visibility = next.ShowsCheck ? Visibility.Visible : Visibility.Collapsed;
        answeredMark.Show(next.AnswerMark, next.MarkMoves);
        answeredWords.Text = next.AnswerWords;
        bool showProposal = b.Proposal is not null;
        proposalBox.Visibility = showProposal ? Visibility.Visible : Visibility.Collapsed;
        if (showProposal) proposalBox.Content = RequestCardView.BuildProposalBox(b.Proposal!);
        // the request's dispatch (RequestAnswers), as on the chat's card
        bool options = !next.Ended && next.Answers == RequestAnswers.Options;
        parts.Options.Visibility = parts.Box.Visibility = options ? Visibility.Visible : Visibility.Collapsed;
        if (options) parts.Show(next.Id, next.Options, next.Answer, sendable);
        // the key's form at hand (U5d): its fields, or the ring and the check of his save in their place
        if (next.Answers == RequestAnswers.KeyForm)
        {
            keyForm.Find(next.Id);
            keyForm.Show(next.Id, keyForm.ShowsForm(!next.Ended), expanded: false, headShows: false);
        }
        else keyForm.Visibility = Visibility.Collapsed;
        // His talk keeps its place over the answers, and over his answer once it ended (the Mac's NeedStep.answers): what
        // stands under it comes 10 under it, as the Mac's answers do.
        parts.ShowClarify(next.Id, next.Talk, next.Clarify);
        bool talks = next.Talk.Count > 0;
        parts.Options.Margin = new Thickness(0, talks ? 10 : 24, 0, 0);
        answered.Margin = new Thickness(0, talks ? 10 : 18, 0, 0);
    }
}
