using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace Founderizer.Owner.Vault;

/// <summary>**The sentences of the key card and of its form that the Mac's view files hold** (<c>SecretEntryView.swift</c>,
/// <c>SecretRequestViews.swift</c>, <c>KeySaveMark.swift</c>), word for word. No writer of vectors reaches a view file, so
/// a test holds each one to the Mac's own catalog, <c>app/Localization/Localizable.xcstrings</c>, with <c>%@</c> for a
/// slot, as <see cref="VaultWords"/> are held. The PC has no Spanish words yet (PARITY.md): the catalog holds the Spanish
/// of each one for the day that it has.</summary>
public static class KeyCardWords
{
    public const string NoVault = "Founderizer Vault does not answer";
    public const string NoVaultDetail = "Nothing was sent. Try again in a moment.";
    public const string TryAgain = "Try again";
    public const string Done = "Done";
    public const string Decline = "Decline";
    public const string Save = "Save";
    public const string Replace = "Replace";
    public const string Cancel = "Cancel";
    public const string Close = "Close";
    public const string NeedsClarification = "Needs clarification";
    public const string Saving = "Saving…";
    public const string Sending = "Sending…";
    public const string ReadingVault = "Reading Founderizer Vault…";
    public const string Saved = "Saved";
    public const string Kind = "Kind";
    public const string Login = "Login";
    public const string ApiKey = "API key";
    public const string VariableName = "Variable name";
    public const string Key = "Key";
    public const string Address = "Address";
    public const string UserName = "User name";
    public const string Password = "Password";
    public const string ServiceAddress = "Service address";
    public const string Note = "Note";
    public const string TwoFactor = "2FA code";
    public const string AddTwoFactor = "Add 2FA code";
    public const string Optional = "Optional.";
    public const string Seed = "Seed";
    public const string UserNameOrEmail = "User name or email";
    public const string AddressDetail = "The sign-in page, with https://.";
    public const string VariableDetail = "The agent's name for the key, for example OPENAI_API_KEY.";
    public const string ServiceDetail = "Optional. With it, an agent can call the service with the key (call_api).";
    public const string SeedDetail = "The authenticator's seed, or its otpauth:// address. The vault types the code at sign-in.";
    public const string AnswerWithIt = "Answer with it";
    public const string FitsFooter = "Answer with it, or save a new one below.";
    public const string InTheVaultAlready = "In the vault already";
    public const string RequestAnswered = "The request has its answer";
    public const string RequestNotAnswered = "The request is not answered yet";
    public const string WhoCanUseIt = "Who can use it";
    public const string AddSecret = "Add secret";
    public const string UsesIt = "Uses it";
    public const string ReadsIt = "Reads it";
    public const string NoAccess = "No access";
    public const string NoAgent = "No agent";
    public const string ShowEachAgent = "Show each agent with its access";
    public const string Closed = "Closed";
    public const string NoForm = "Update the hub to answer this request here. It takes no answer in words.";
    public const string TheAgent = "the agent";
    public const string SaveASecret = "Save a secret";
    public const string NoAgentSees = "It goes straight into the vault. No agent sees its value.";
    public const string UpdateToSave = "Update the hub to save secrets from here.";
    public const string Keeps = "Founderizer Vault keeps it, and gives it to the servers of the agents that get it. No agent sees it.";
    public const string SendThisMessage = "Send this message";
    public const string SendMessage = "Send message";

    public static string InVault(string name) => $"“{name}” is in the vault";
    public static string NotInVault(string name) => $"“{name}” is not in the vault yet";
    public static string NewKeyNotInVault(string name) => $"The new key of “{name}” is not in the vault yet";
    public static string CanUse(string agent) => $"{agent} can use it";
    public static string ReadsInSessions(string agent) => $"{agent} reads it in its sessions";
    public static string NotYetHas(string agent) => $"{agent} does not have it yet";
    public static string TookBack(string agent) => $"{agent} has no access";
    public static string StillHas(string agent) => $"{agent} still has it";
    public static string Told(string agent) => $"{agent} has its name and who holds it";
    public static string NotTold(string agent) => $"{agent} is not told yet";
    public static string MessageTo(string agent) => $"Message to {agent}";
    public static string WriteTo(string agent) => $"Write to {agent} about this request";
    public static string TellNo(string agent) => $"Tell {agent} that you do not give it";
    public static string UsesNeverSees(string agent) => $"{agent} uses it and never sees it.";
    public static string ReadsCanCopy(string agent) => $"The key is in its sessions. {agent} can copy it.";
    public static string AccessOf(string agent) => $"Access of {agent}";
    public static string SaveAndTell(string agent) => $"Save and tell {agent}";
    public static string GoesStraight(string agent) => $"It goes straight into the vault. {agent} gets its name and who holds it, never its value.";
    public static string ShowsAs(string title) =>
        $"Founderizer shows it as “{title}”. Founderizer Vault keeps it, and gives it to the servers of the agents that get it. No agent sees it.";
    /// <summary>One level of "Who can use it" for an assistive app: its word and its agents' names (the Mac's
    /// <c>"\(word): \(names)"</c>).</summary>
    public static string LevelSpoken(string level, string agents) => $"{level}: {agents}";

    /// <summary>"+N" after the faces of a line, with the Mac's digits.</summary>
    public static string More(int count) => "+" + count.ToString(CultureInfo.InvariantCulture);
}

/// <summary>**One line of "Who can use it"** (the Mac's <c>SecretsList.AccessLine</c>; the owner, 21 November 2026: "do not
/// show all agents, show the agent icons ... for every group of agents with the same access level", and "No, no access does
/// not need to show at all"; his "Yes, as drawn" of 23 November to the caret): a level and its agents. A press on the
/// lines opens and closes the row of each agent under them.</summary>
public sealed record KeyAccessLine(SecretGrant Level, IReadOnlyList<string> Agents)
{
    /// <summary>The most faces that a line draws; past them "+N" (the Mac's <c>SecretsList.lineFaces</c>).</summary>
    public const int Faces = 8;

    /// <summary>The faces that the line draws, in its order.</summary>
    public IReadOnlyList<string> Shown => Agents.Take(Faces).ToList();
    /// <summary>The agents that its "+N" stands for, whose names stand under the pointer.</summary>
    public IReadOnlyList<string> Rest => Agents.Skip(Faces).ToList();
    /// <summary>The level's word: Uses it or Reads it.</summary>
    public string Word => Level == SecretGrant.Read ? KeyCardWords.ReadsIt : KeyCardWords.UsesIt;

    /// <summary>The lines: Uses it, then Reads it, each only with an agent, in the order of <paramref name="holders"/>. An
    /// agent with no access has no line. A login is never read, so each of its grants is Uses it. A grant of no holder (the
    /// door's) has no line. A name that the holders have two times is one face.</summary>
    public static IReadOnlyList<KeyAccessLine> Of(IReadOnlyDictionary<string, SecretGrant> access, IReadOnlyList<string> holders, bool login)
    {
        var seen = new HashSet<string>(StringComparer.Ordinal);
        var agents = holders.Where(seen.Add).ToList();
        return new[] { SecretGrant.Use, SecretGrant.Read }
            .Select(level => new KeyAccessLine(level, agents.Where(a => access.TryGetValue(a, out var g) && (login ? SecretGrant.Use : g) == level).ToList()))
            .Where(line => line.Agents.Count > 0)
            .ToList();
    }
}

/// <summary>What a row of the form holds at its value's place.</summary>
public enum KeyRowValue
{
    /// <summary>Words of the request, in code's type: the variable name that the request names.</summary>
    Code,
    /// <summary>A field he types in.</summary>
    Text,
    /// <summary>A field he types in, in code's type: a variable name.</summary>
    CodeText,
    /// <summary>A field that shows no character: the key, a password, a seed.</summary>
    Secret,
    /// <summary>The choice of Login or API key (Add secret alone).</summary>
    Kind,
    /// <summary>The button Add 2FA code (Add secret alone).</summary>
    AddSeed,
}

/// <summary>**One row of the form** (the Mac's <c>FormRow</c> of <c>SecretEntryView.rowsCard</c>): its title, what stands at
/// its value's place, the field's placeholder or the request's words, a muted detail, and the id of its control
/// (<c>secret-password</c> and the others, the Mac's accessibility identifiers).</summary>
public sealed record KeyFormRow(string Id, string Title, KeyRowValue Value, string Placeholder = "", string? Detail = null, string Words = "");

/// <summary>One row of what came of a save (the Mac's <c>SecretEntryView.saved</c>): its words, whether it is done (a
/// check) or not (the mark of a warning), a muted detail and the orange words of a problem.</summary>
public sealed record KeySavedRow(string Words, bool Done, string? Detail = null, string? Warning = null);

/// <summary>What a button of the form is.</summary>
public enum KeyButton { Clarify, Decline, Cancel, Save, TryAgain, Done }

/// <summary>One button of the form: what it is, its words, its hover words, whether it can be pressed now, and whether it is
/// the form's white button (Save, Replace, Done).</summary>
public sealed record KeyFormButton(KeyButton Is, string Words, bool Enabled, bool Primary = false, string? Hover = null);

/// <summary>Where the form stands: a request's card in a chat (<see cref="Card"/>), the request at hand on Needs you
/// (<see cref="Step"/>), or Save a secret over the window (<see cref="Sheet"/>, a form that no request opened).</summary>
public enum KeyFormAt { Card, Step, Sheet }

/// <summary>**The view's own state of one form**, which no value is in (the Mac's <c>SecretFormDraft</c> apart from what
/// <see cref="SecretForm"/> keeps): the rows of the agents are open, the seed's field shows, his words of Needs clarification
/// stand in their field, and those words are on their way.</summary>
public sealed class KeyFormState
{
    /// <summary>The rows of the agents stand under the lines of "Who can use it".</summary>
    public bool Managing { get; set; }
    /// <summary>The authenticator seed's field shows (Add secret alone).</summary>
    public bool WithSeed { get; set; }
    /// <summary>The field of Needs clarification stands in its link's place.</summary>
    public bool Clarifying { get; set; }
    /// <summary>His words there go to the hub now: the wait says "Sending…", where a save says "Saving…".</summary>
    public bool SendingWords { get; set; }
    /// <summary>He pressed the link now: the field takes the cursor once it stands.</summary>
    public bool CursorToWords { get; set; }
    /// <summary>The secrets of the list that fit the request (<see cref="SecretForm.FitsAsync"/>).</summary>
    public IReadOnlyList<(string Reference, CatalogEntry Entry)> Fits { get; set; } = [];
}

/// <summary>**What the key's form draws, as a model** (the Mac's <c>SecretEntryView.body</c> without its drawing): the rows of
/// its card and where their values stand, the secrets of the list that fit, the lines of "Who can use it", what came of a
/// save, the form's one orange line, its wait's words and its buttons. Everything here comes from the form, its view state
/// and the names; the window draws it and calls the form's presses.</summary>
public sealed class KeyFormLook
{
    /// <summary>The least room of a field beside the column of the titles: with less, a card's values stand under their
    /// titles (the Mac's <c>FormRowColumn.fieldLeast</c>).</summary>
    public const double FieldLeast = 200;
    /// <summary>Between the column of the titles and the values (the Mac's 16 points).</summary>
    public const double ColumnGap = 16;
    /// <summary>A row's inset at each side (the Mac's <c>FormMetrics.rowInset</c>).</summary>
    public const double RowInset = 16;

    public SecretFormPhase Phase { get; init; }
    public KeyFormAt Place { get; init; }
    /// <summary>On a step, the fields alone of a request that names all but the value, in the middle (the Mac's
    /// <c>fieldsAlone</c>): its site, and for a key its variable, stand in the request's own title.</summary>
    public bool FieldsAlone { get; init; }
    /// <summary>The rows of the form: on a step with <see cref="FieldsAlone"/> the step's fields, else the rows of its card.</summary>
    public IReadOnlyList<KeyFormRow> Rows { get; init; } = [];
    /// <summary>**The rows' values start after one column of their titles** (the Mac's <c>requestValues</c>; the owner, 26
    /// November 2026: "also on a card, alignment is very important"): in a request's card alone. The window measures
    /// <see cref="ColumnTitles"/> and <see cref="WidestWords"/> in the row's type and takes the column while the widest value
    /// fits beside it (<see cref="ColumnFits"/>), else every row of the card under its title.</summary>
    public bool InCard { get; init; }
    public IReadOnlyList<string> ColumnTitles { get; init; } = [];
    /// <summary>The words that stand as a row's value (the variable name that the request names), or "".</summary>
    public string WidestWords { get; init; } = "";
    /// <summary>The secrets of the list that fit the request: "Answer with it".</summary>
    public IReadOnlyList<(string Reference, CatalogEntry Entry)> Fits { get; init; } = [];
    /// <summary>"Who can use it" stands, with its lines, and with the row of each agent while <see cref="Managing"/>.</summary>
    public bool ShowsAccess { get; init; }
    public IReadOnlyList<KeyAccessLine> AccessLines { get; init; } = [];
    public bool Managing { get; init; }
    /// <summary>The agents of the rows, in the hub's order, each once.</summary>
    public IReadOnlyList<string> Holders { get; init; } = [];
    /// <summary>Each row's level now: null for no access.</summary>
    public IReadOnlyDictionary<string, SecretGrant> Access { get; init; } = new Dictionary<string, SecretGrant>();
    /// <summary>A login is never read: its rows offer Uses it alone.</summary>
    public bool Login { get; init; }
    public IReadOnlyList<KeySavedRow> Saved { get; init; } = [];
    /// <summary>The form's one orange line, or null.</summary>
    public string? Message { get; init; }
    /// <summary>The wait's words, as the last row of its section, a second after it starts; null while nothing waits.</summary>
    public string? Wait { get; init; }
    /// <summary>The section's heading over the form (Add secret's "Add secret", "Who can use it", "In the vault already"),
    /// none in a request's card or on a step.</summary>
    public bool Headings { get; init; }
    /// <summary>Add secret's footer under its rows; none for a request.</summary>
    public string? Footer { get; init; }
    /// <summary>The buttons: in a card, at the row's trailing edge, with Needs clarification at its leading edge; on a step,
    /// in the middle, Decline and Save in one row and the link under them.</summary>
    public IReadOnlyList<KeyFormButton> Buttons { get; init; } = [];
    /// <summary>The field of Needs clarification stands in the link's place, with its placeholder.</summary>
    public bool ClarifyBox { get; init; }
    public string ClarifyPlaceholder { get; init; } = "";
    /// <summary>The words of a press of Send there can go now.</summary>
    public bool CanClarify { get; init; }
    /// <summary>The row "Founderizer Vault does not answer": Try again reads the vault's key once more.</summary>
    public bool NoVaultRetry { get; init; }
    /// <summary>What the card draws for his save: the ring, the check, or the card whole (<see cref="KeySaveLooks"/>).</summary>
    public KeySaveLook? CardLook { get; init; }

    /// <summary>The column of the titles, or every row under its title: the column while the room of a row, its two insets,
    /// the column, its gap and the widest value (the words, or a field's least room) fit in the card's
    /// <paramref name="room"/>.</summary>
    public static bool ColumnFits(double room, double column, double words) =>
        2 * RowInset + column + ColumnGap + Math.Max(words, FieldLeast) <= room;

    /// <summary>The look of <paramref name="form"/> where it stands. <paramref name="detailsOpen"/>: the card's Details are
    /// open, which shows the request's note (the owner, 21 November 2026: "Note should also be hidden by default, unless
    /// Details are expanded"). <paramref name="label"/>: an agent's name as the app shows it.</summary>
    public static KeyFormLook Of(SecretForm form, KeyFormState state, KeyFormAt place, bool detailsOpen, string clarifyWords,
                                 Func<string, string> label)
    {
        var preset = form.Preset;
        var login = form.Login;
        var isRequest = form.IsRequest;
        var onStep = place == KeyFormAt.Step && isRequest;
        var knowsSite = isRequest && preset.Url.Length > 0;
        var fieldsAlone = onStep && (knowsSite && (login.Kind == SecretKind.Login || preset.Env.Length > 0) || preset.Replace is not null);
        var showsAddress = !knowsSite && (login.Kind == SecretKind.Login || preset.Replace is null);
        var variableIsWords = isRequest && preset.Env.Length > 0;
        var showsVariable = login.Kind == SecretKind.ApiKey && (!variableIsWords || preset.Replace is null);
        var noteField = form.ShowsNote && (detailsOpen || form.NoteOpened || form.Message == VaultWords.KeyInNote);
        var asker = form.Asker is { } by ? label(by) : KeyCardWords.TheAgent;
        var holders = form.Holders.Distinct(StringComparer.Ordinal).ToList();
        var forOneAgent = isRequest && preset.Give.Count == 1;
        var inCard = place == KeyFormAt.Card && isRequest;

        var rows = new List<KeyFormRow>();
        if (fieldsAlone)
        {
            if (login.Kind == SecretKind.Login)
            {
                rows.Add(new("secret-user", KeyCardWords.UserNameOrEmail, KeyRowValue.Text, KeyCardWords.UserNameOrEmail));
                rows.Add(new("secret-password", KeyCardWords.Password, KeyRowValue.Secret, KeyCardWords.Password));
            }
            else
            {
                rows.Add(new("secret-password", KeyCardWords.Key, KeyRowValue.Secret, KeyCardWords.Key));
            }
            if (noteField) rows.Add(new("secret-note", KeyCardWords.Note, KeyRowValue.Text, KeyCardWords.Note));
        }
        else
        {
            if (!isRequest) rows.Add(new("secret-kind", KeyCardWords.Kind, KeyRowValue.Kind));
            if (login.Kind == SecretKind.Login)
            {
                if (showsAddress) rows.Add(new("secret-url", KeyCardWords.Address, KeyRowValue.Text, "https://", KeyCardWords.AddressDetail));
                rows.Add(new("secret-user", KeyCardWords.UserName, KeyRowValue.Text, KeyCardWords.UserNameOrEmail));
                rows.Add(new("secret-password", KeyCardWords.Password, KeyRowValue.Secret, KeyCardWords.Password));
                // A request asks for the login alone: an authenticator's seed, if a site needs one, goes in on Add secret.
                if (!isRequest)
                    rows.Add(state.WithSeed
                        ? new("secret-totp", KeyCardWords.TwoFactor, KeyRowValue.Secret, KeyCardWords.Seed, KeyCardWords.SeedDetail)
                        : new("secret-add-totp", KeyCardWords.TwoFactor, KeyRowValue.AddSeed, Detail: KeyCardWords.Optional));
            }
            else
            {
                if (showsVariable)
                    rows.Add(variableIsWords
                        ? new("secret-env", KeyCardWords.VariableName, KeyRowValue.Code, Words: preset.Env)
                        : new("secret-env", KeyCardWords.VariableName, KeyRowValue.CodeText, "OPENAI_API_KEY", KeyCardWords.VariableDetail));
                rows.Add(new("secret-password", KeyCardWords.Key, KeyRowValue.Secret, KeyCardWords.Key));
                if (showsAddress)
                    rows.Add(new("secret-url", KeyCardWords.ServiceAddress, KeyRowValue.Text, "https://api.example.com", KeyCardWords.ServiceDetail));
            }
            if (noteField) rows.Add(new("secret-note", KeyCardWords.Note, KeyRowValue.Text, KeyCardWords.Note));
        }

        var saved = new List<KeySavedRow>();
        if (form.Progress is { } progress)
        {
            saved.Add(progress.InVault
                ? new KeySavedRow(KeyCardWords.InVault(progress.Title), true, progress.Login)
                : new KeySavedRow(progress.Replaces ? KeyCardWords.NewKeyNotInVault(progress.Title) : KeyCardWords.NotInVault(progress.Title),
                                  false, progress.Login, progress.SealedProblem));
            foreach (var grant in progress.Grants)
            {
                var name = label(grant.Agent);
                var words = grant.Done
                    ? grant.Grant switch
                    {
                        SecretGrant.Read => KeyCardWords.ReadsInSessions(name),
                        SecretGrant.Use => KeyCardWords.CanUse(name),
                        _ => KeyCardWords.TookBack(name),
                    }
                    : grant.Grant is null ? KeyCardWords.StillHas(name) : KeyCardWords.NotYetHas(name);
                saved.Add(new KeySavedRow(words, grant.Done && !grant.Warning, grant.Warning ? null : grant.Note, grant.Warning ? grant.Note : null));
            }
            if (progress.Needs.Count > 0)
                saved.Add(progress.Answered
                    ? new KeySavedRow(KeyCardWords.RequestAnswered, true, progress.AnswerNote)
                    : new KeySavedRow(KeyCardWords.RequestNotAnswered, false, Warning: progress.AnswerProblem));
            if (progress.Tell is { } told)
                saved.Add(new KeySavedRow(progress.Told ? KeyCardWords.Told(label(told)) : KeyCardWords.NotTold(label(told)), progress.Told,
                                          Warning: progress.TellProblem));
        }

        var atRest = form.Phase is SecretFormPhase.Form or SecretFormPhase.NoVault;
        var buttons = new List<KeyFormButton>();
        var clarifies = form.Clarifies && atRest;
        if (clarifies && !state.Clarifying)
            buttons.Add(new(KeyButton.Clarify, KeyCardWords.NeedsClarification, !form.Busy && form.Writes, Hover: KeyCardWords.WriteTo(asker)));
        if (form.Progress is { } done)
        {
            if (!done.IsDone) buttons.Add(new(KeyButton.TryAgain, KeyCardWords.TryAgain, !form.Busy && form.Writes));
            buttons.Add(new(KeyButton.Done, KeyCardWords.Done, !form.Busy, Primary: true));
        }
        else
        {
            if (isRequest) buttons.Add(new(KeyButton.Decline, KeyCardWords.Decline, !form.Busy && form.Writes, Hover: KeyCardWords.TellNo(asker)));
            else buttons.Add(new(KeyButton.Cancel, form.Phase == SecretFormPhase.Form ? KeyCardWords.Cancel : KeyCardWords.Close, !form.Busy));
            if (form.Phase == SecretFormPhase.Form)
                buttons.Add(new(KeyButton.Save, SaveWords(form, label), form.CanSave, Primary: true));
        }

        var typed = FoundationText.Trim(clarifyWords);
        return new KeyFormLook
        {
            Phase = form.Phase,
            Place = place,
            FieldsAlone = fieldsAlone,
            Rows = rows,
            InCard = inCard,
            ColumnTitles = inCard ? rows.Select(r => r.Title).ToList() : [],
            WidestWords = inCard && showsVariable && variableIsWords ? preset.Env : "",
            Fits = form.Phase == SecretFormPhase.Form && preset.Replace is null ? state.Fits : [],
            ShowsAccess = form.Phase == SecretFormPhase.Form && holders.Count > 0 && !forOneAgent && preset.Replace is null,
            AccessLines = KeyAccessLine.Of(form.Access, holders, login.Kind == SecretKind.Login),
            Managing = state.Managing,
            Holders = holders,
            Access = form.Access,
            Login = login.Kind == SecretKind.Login,
            Saved = saved,
            Message = form.Message,
            // the last row of the rows or of the saved rows; the row of a vault that does not answer has none
            Wait = form.Phase == SecretFormPhase.NoVault ? null
                : form.Busy ? (state.SendingWords ? KeyCardWords.Sending : KeyCardWords.Saving)
                : form.Phase == SecretFormPhase.Form && form.Central is null ? KeyCardWords.ReadingVault : null,
            Headings = place == KeyFormAt.Sheet,
            Footer = isRequest ? null : login.Problem is null ? KeyCardWords.ShowsAs(login.Title) : KeyCardWords.Keeps,
            Buttons = buttons,
            ClarifyBox = clarifies && state.Clarifying,
            ClarifyPlaceholder = KeyCardWords.MessageTo(asker),
            CanClarify = !form.Busy && form.Writes && typed.Length > 0 && SecretRequest.CodePoints(typed) <= SecretRequest.ClarifyMost,
            NoVaultRetry = form.Phase == SecretFormPhase.NoVault,
            CardLook = place != KeyFormAt.Sheet && isRequest ? form.Look : null,
        };
    }

    /// <summary>Save's words: Replace for a new value of a key of the list, "Save and tell" the chat's agent for a form that a
    /// chat opened, else Save.</summary>
    public static string SaveWords(SecretForm form, Func<string, string> label) =>
        form.Preset.Replace is not null ? KeyCardWords.Replace
        : form.Preset.Tell is { } agent ? KeyCardWords.SaveAndTell(label(agent)) : KeyCardWords.Save;
}

/// <summary>**Whether a key card's view stands in the window**: its Loaded minus its Unloaded, never below zero (the readers
/// of PC piece U5d, round 2). WinUI can raise a new place's Loaded before the old place's Unloaded, an Unloaded twice, or
/// an Unloaded before its Loaded (the chat's cards are in a virtualized list): a count that went below zero would hold a
/// view on the window for off it, and its boxes would give his keys to no form.</summary>
public sealed class KeyViewPresence
{
    private int loads;

    /// <summary>The view stands in the window: its boxes are the form's.</summary>
    public bool OnScreen => loads > 0;

    public void Loaded() => loads++;

    /// <summary>One Unloaded: true when the view has left the window with it, and its boxes let their words go.</summary>
    public bool Unloaded()
    {
        loads = Math.Max(0, loads - 1);
        return loads == 0;
    }
}

/// <summary>**His words of Needs clarification that he did not send, by the request, in memory only** (the Mac's
/// <c>SecretEntryView.clarifyDrafts</c>): a request's card is drawn again and again as a chat scrolls, and words that he wrote
/// there were gone after it left the screen. They are never written to a file, as the drafts of an answer are, because a key
/// pasted there by mistake must not stay on the disk; words that look like a key, or that hold the value of the form's own
/// field, are not kept at all. Their key is the hub, its generation and the request; the words of a request that is no
/// longer open go at the next form of that hub. Not safe for two threads: the window keeps them on its own.</summary>
public sealed class KeyClarifyDrafts
{
    private readonly Dictionary<string, string> words = new(StringComparer.Ordinal);

    private static string Key(Uri hub, string? database, long need) =>
        hub.AbsoluteUri + " " + (database ?? "") + " " + need.ToString(CultureInfo.InvariantCulture);

    /// <summary>The words that wait for a request, or "".</summary>
    public string Of(Uri hub, string? database, long need) => words.GetValueOrDefault(Key(hub, database, need), "");

    /// <summary>His words now: kept, or not, by the rule above.</summary>
    public void Keep(Uri hub, string? database, long need, string now, bool holdsKey)
    {
        var key = Key(hub, database, need);
        if (holdsKey || FoundationText.Trim(now).Length == 0) words.Remove(key);
        else words[key] = now;
    }

    /// <summary>A request closed in any way: its words go.</summary>
    public void Forget(Uri hub, string? database, long need) => words.Remove(Key(hub, database, need));

    /// <summary>The words of the requests of this hub and generation that are not in <paramref name="open"/> go.</summary>
    public void KeepOnly(Uri hub, string? database, IEnumerable<long> open)
    {
        var here = hub.AbsoluteUri + " " + (database ?? "") + " ";
        var kept = open.Select(n => Key(hub, database, n)).ToHashSet(StringComparer.Ordinal);
        foreach (var key in words.Keys.Where(k => k.StartsWith(here, StringComparison.Ordinal) && !kept.Contains(k)).ToList())
            words.Remove(key);
    }

    /// <summary>A change of his words as the field takes it (the Mac's <c>clarifyText</c>'s change): a change that makes the
    /// words one character longer than they were, and too long, does not go in (a typed character, anywhere in the
    /// words); any other change that is too long is cut at the end of the words.</summary>
    public static string Limited(string old, string now)
    {
        if (SecretRequest.CodePoints(now) <= SecretRequest.ClarifyMost) return now;
        return new StringInfo(now).LengthInTextElements == new StringInfo(old).LengthInTextElements + 1 &&
               SecretRequest.CodePoints(old) <= SecretRequest.ClarifyMost
            ? old : SecretRequest.Cut(now, SecretRequest.ClarifyMost);
    }
}

/// <summary>**The forms of the key cards, kept outside the views that draw them** (the Mac's <c>SecretValueKept</c> and
/// <c>keptKeyForm</c>): the window draws a chat's cards again and again as it scrolls, and a form in a view was gone with
/// it, with his typed value, the save's ring and its line. One form for each request of a hub and its generation, with its
/// card's save look (<see cref="KeySaveCard"/>) and its view state; memory only, never on the disk. A form goes, its fields
/// emptied, when its request is no longer open and no save holds its card, and when the store shows another hub or
/// generation. Not safe for two threads: the window keeps it on its own.</summary>
public sealed class KeyFormShelf
{
    /// <summary>One request's form and what its card keeps.</summary>
    public sealed class Hold(SecretForm form)
    {
        public SecretForm Form { get; } = form;
        public KeySaveCard Card { get; } = new();
        public KeyFormState State { get; } = new();
        /// <summary>The form read the vault's key and the secrets that fit once (<see cref="SecretForm.StartAsync"/>).</summary>
        public bool Started { get; set; }
    }

    private readonly Dictionary<long, Hold> holds = [];
    private (Uri Hub, string Database)? place;

    /// <summary>The forms kept now, by request.</summary>
    public IReadOnlyDictionary<long, Hold> Holds => holds;

    /// <summary>A new form was kept (the pictures' sample sets its view state here).</summary>
    public event Action<Hold>? Made;

    /// <summary>The form of a request: the one kept, or a new one by <paramref name="make"/> (null: the request gives no
    /// form). A request of another hub or generation than the forms kept empties the shelf first.</summary>
    public Hold? Of(Uri hub, string database, long need, Func<SecretForm?> make)
    {
        Move(hub, database);
        if (holds.TryGetValue(need, out var kept)) return kept;
        if (make() is not { } form) return null;
        var hold = new Hold(form);
        holds[need] = hold;
        Made?.Invoke(hold);
        return hold;
    }

    /// <summary>A new reading: the forms of requests that are not open any more go, but where a save holds the card (its
    /// ring, its failed step, or its check that still draws: <see cref="KeySaveCard.Holds"/>); all go for another hub or
    /// generation.</summary>
    public void Keep(Uri? hub, string? database, IReadOnlyCollection<long> open)
    {
        if (hub is null || database is null) { Empty(); return; }
        Move(hub, database);
        foreach (var (need, hold) in holds.ToList())
        {
            if (open.Contains(need) || hold.Card.Holds) continue;
            hold.Form.Close();
            holds.Remove(need);
        }
    }

    /// <summary>Every form goes, its fields emptied.</summary>
    public void Empty()
    {
        foreach (var hold in holds.Values) hold.Form.Close();
        holds.Clear();
        place = null;
    }

    private void Move(Uri hub, string database)
    {
        if (place is { } now && (now.Hub != hub || now.Database != database)) Empty();
        place = (hub, database);
    }
}
