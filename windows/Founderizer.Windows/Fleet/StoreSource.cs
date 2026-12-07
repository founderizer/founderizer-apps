using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Owner.Vault;
using Founderizer.Remote;
using Founderizer.Setup.Agents;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Network;

namespace Founderizer.Windows.Fleet;

/// <summary>The library's store against a hub (app/windows/README.md, "What the screens call"). A normal start
/// (<see cref="Create"/>) keeps the store in the user's LocalAppData, the device key in its own file there under
/// Windows' protection of the user's data, the secret box of the owner's computer in its own folder under a protection
/// of its own purpose, and reads this PC's Tailscale to find the hub; with no hub it opens on Add this PC, or on the
/// welcome page of the first run in a build that has it (<see cref="FirstRunSwitch"/>). A build with the proofs' switch
/// (<see cref="Proofs"/>) can also take a hub, a code and a folder from the environment, with the key in memory
/// (<see cref="FromProofs"/>).</summary>
public sealed class StoreSource : IFleetSource, IKeyForms
{
    private readonly OwnerStore store;
    private readonly ISecretBox? box;
    private readonly PcTailscale? tailscale;
    private SetupStore? firstRun;
    /// <summary>The first run's SSH connections to a server (made with <see cref="firstRun"/>, which never disposes it): it
    /// goes at the store's end, after the first run let go of its runs.</summary>
    private SshRemote? sshRemote;

    private StoreSource(OwnerStore store, ISecretBox? box = null, PcTailscale? tailscale = null)
    {
        this.store = store;
        this.box = box;
        this.tailscale = tailscale;
        store.Changed += (_, change) => Changed?.Invoke(this, new FleetChange(change.After, Stopwatch.GetTimestamp()));
        store.Notified += (_, due) => Notified?.Invoke(this, due);
        // A store that can be the owner's computer keeps the mark of a manager that its hub shows with no server, at each
        // current reading (the Mac's notePlacing): the window does not wait for the read that it may need.
        if (box is not null)
        {
            var placing = new ManagerPlacing(Founderizer.Owner.Reads.OwnerReads.Of(store), Choices());
            store.Changed += (_, change) => _ = placing.NoteAsync(change.After, DateTimeOffset.UtcNow);
            // His capitals of a name that the hub took without them (the first run's manager, which the installer names in
            // small letters), once, at a current reading, with nothing on a page (the Mac's spellingTick).
            var spellings = new AgentSpellingSender(Founderizer.Owner.Reads.OwnerReads.Of(store), Choices(), store.RefreshAsync);
            store.Changed += (_, change) => _ = spellings.NoteAsync(change.After, DateTimeOffset.UtcNow);
        }
        StartRootRounds();
    }

    /// <summary>The store of a normal start.</summary>
    public static StoreSource Create()
    {
        var box = new FileSecretBox(AppFolders.Keys, new UserKeyProtection(UserKeyProtection.SecretBox));
        var tailscale = PcTailscale.Create();
        ITailscaleStatus search = tailscale;
#if PROOFS
        // The member's screens of the proofs search no hub: in the VM the search finds the hub on the owner's own tailnet,
        // and Add this PC takes the welcome page's place. The first run keeps this PC's Tailscale.
        if (Proofs.Variable("FOUNDERIZER_MEMBER_SCREEN") is { Length: > 0 }) search = NoTailscale.Instance;
#endif
        return new(new OwnerStore(new StoreSettings
        {
            Folder = AppFolders.Store,
            Keys = new FileKeyStore(AppFolders.KeyFile, new UserKeyProtection()),
            ClientLabel = "founderizer-windows/1/" + AppFolders.InstallationId(),
            Tailscale = search,
            Box = box,
            Can = Navigation.Routes.Can,
            Welcome = FirstRunSwitch.Welcome,
            // A Needs-you item that a reading left out: its line, with no text of it, once in each run.
            LeftOut = line => Founderizer.Install.InstallFolder.ForUser().Log("app", line),
        }), box, tailscale);
    }

    /// <summary>This PC's Tailscale as the first run reads it, or null for a store of the proofs with a hub.</summary>
    internal PcTailscale? Tailscale => tailscale;

#if PROOFS
    /// <summary>A Tailscale that does not run: the store's search ends at once with no network, so the window that has the
    /// welcome page shows it (a store with no Tailscale at all would wait on the search's empty canvas).</summary>
    private sealed class NoTailscale : ITailscaleStatus
    {
        public static readonly NoTailscale Instance = new();

        public Task<string?> ReadAsync(System.Threading.CancellationToken cancel) => Task.FromResult<string?>(null);
    }
#endif

    /// <summary>**The first run's store** (the library's <see cref="SetupStore"/>, piece L4), made once, when the welcome
    /// page first shows; null for a store that can be no owner's computer (no secret box). It shares this store and its
    /// box: the claim makes this store the owner's computer of the new hub. Its records, the servers' host keys and the
    /// owner's kept answers are in the first run's own folder; every key and token is in the box.</summary>
    internal SetupStore? FirstRun()
    {
        if (firstRun is not null || box is not { } secrets || tailscale is not { } pc) return firstRun;
        var hostKeys = new HostKeys(AppFolders.Setup);
        // One exchange for every provider: the provider's own client never disposes it (ProviderHttp).
        var providers = Providers();
        clouds = provider => CloudServers.For(provider, providers, secrets);
        sshRemote = new SshRemote(hostKeys, () => secrets.Read(AppSshKey.BoxName));
        firstRun = new SetupStore(new SetupSettings
        {
            Owner = store,
            Box = secrets,
            Remote = sshRemote,
            HostKeys = hostKeys,
            // The faults of the first run's records go to the app's log (piece U4b-1): a line names no path and no address.
            Records = new SetupRecords(AppFolders.Setup, log: line => Founderizer.Install.InstallFolder.ForUser().Log("setup", line)),
            Tailscale = new FleetNet(new TailscaleApi(Providers(), secrets)),
            Cloud = clouds,
            Status = cancel => pc.ReadAsync(cancel),
            Choices = Choices(),
        });
        return firstRun;
    }

    private FileChoices? choices;

    /// <summary>The first run's kept answers, one file read by one instance: the first run and the manager's setup both
    /// keep their marks there (the instance holds what it read, so a second one would not see the first one's writes).</summary>
    private FileChoices Choices() => choices ??= new FileChoices(System.IO.Path.Combine(AppFolders.Setup, "choices.json"));

    private ManagerSetup? managerSetup;
    /// <summary>The setups that a rename replaced on the same hub and generation: each keeps running what it began (a join
    /// that a rename met goes on), and goes at the store's end.</summary>
    private readonly List<ManagerSetup> renamedSetups = new();

    /// <summary>**The setup of the manager of a new fleet** (piece U3), while this PC keeps its mark for the hub that it
    /// owns now, of this generation, with that manager in its reading: the first run writes it from the claim on, a
    /// current reading of a manager with no server writes it (<see cref="ManagerPlacing"/>), and the manager's run takes
    /// it away. Null otherwise, and for a store that can be no owner's computer. Made once for a mark,
    /// so that its readings stay while its page comes and goes. A build with the proofs' switch takes the stand-in of
    /// FOUNDERIZER_SETUP_READINGS in its place (<see cref="SetupStandIn"/>).</summary>
    internal ManagerSetup? ManagerSetup()
    {
#if PROOFS
        if (SetupStandIn.Create() is { } standIn)
        {
            return managerSetup ??= new ManagerSetup(new ManagerSetupSettings { Calls = standIn, Fleet = standIn.Fleet, Choices = Choices() }, standIn.Mark());
        }
#endif
        if (box is null || ManagerSetupMark.Shown(store.State, Choices()) is not { } mark) return null;
        if (managerSetup is { } kept && kept.Mark.IsOf(mark.Hub, mark.Db) && kept.Mark.Agent == mark.Agent) return kept;
        if (managerSetup is { } before)
        {
            // Another hub or generation: the setup before it belongs to no fleet that shows, and goes (its server's page
            // closes). Only a new name on the same hub and generation (a rename): the setup before it keeps what it runs, a
            // join that the rename met included, until the store's end.
            if (before.Mark.IsOf(mark.Hub, mark.Db)) renamedSetups.Add(before);
            else Dropping(before.Dispose);
        }
        return managerSetup = new ManagerSetup(new ManagerSetupSettings
        {
            Calls = Founderizer.Owner.Reads.OwnerReads.Of(store),
            Fleet = () => store.State.Fleet,
            Hub = () => store.State.Hub,
            Choices = Choices(),
            Refresh = store.RefreshAsync,
            // Its reads only while the window is in front (the readers of U6a: a minimized window read every 5 seconds).
            Fresh = ManagerSetupSettings.InFront(() => store.State, () => DateTimeOffset.UtcNow),
            // Its command that places the manager goes only while the store can send a write (the Mac's store.canWrite).
            CanWrite = () => store.State.CanWrite(DateTimeOffset.UtcNow),
            // PC piece U5f: the key's grant again of an agent on a key whose check found none.
            GrantKey = KeyForms.GrantReadAsync,
        }, mark);
    }

    /// <summary>**The manager's rename that this reading shows** (piece U3b, <see cref="ManagerSetupMark.TakeRename"/>): the
    /// kept mark goes to the new name, and the window moves the manager's pages there. Null for none.</summary>
    internal (string Was, string Now)? TakeRename(StoreState next) => ManagerSetupMark.TakeRename(next, Choices());

    // ---------------------------------------------------------------- pieces U6a and U5c: an agent's setup in its chat's place

    private AgentSignIn? signIns;
#if PROOFS
    private ManagerSetup? signInStandIn;
#endif

    /// <summary>**The setup that takes the place of an agent's chat** (<see cref="AgentSignIn"/>): the sign-in of an active
    /// agent that its provider signed out (piece U6a), or the whole setup of an agent that is not active (piece U5c); null
    /// for its chat, and always for a store that can be no owner's computer. Made at the window's first ask, before the chat
    /// that it asks for opens: from then on it follows each state of the store (the chat that is open while the window is in
    /// front), and a read of another agent that changes what its chat's place shows is a change of this source, so that the
    /// window asks again. A build with the proofs' switch takes the stand-in of FOUNDERIZER_SIGNIN_READINGS for the chat of
    /// the stand-in's agent in its place (<see cref="SetupStandIn.CreateSignIn"/>): its whole setup when its row is not
    /// active, else its sign-in.</summary>
    internal ManagerSetup? AgentSetupOf(string agent)
    {
#if PROOFS
        if (SetupStandIn.CreateSignIn() is { } standIn && standIn.Fleet().Agents is [{ } row] && row.Name == agent)
        {
            // The type by its whole name: in this class, ManagerSetup is the method of the manager's first setup.
            var parts = new ManagerSetupSettings { Calls = standIn, Fleet = standIn.Fleet, Choices = Choices() };
            signInStandIn ??= row.Active == false
                ? Founderizer.Setup.Agents.ManagerSetup.ForAgent(parts, SetupStandIn.Hub, "db-1", agent)
                : Founderizer.Setup.Agents.ManagerSetup.ForSignIn(parts, SetupStandIn.Hub, "db-1", agent);
            return signInStandIn.View.Ended ? null : signInStandIn;
        }
#endif
        if (box is null) return null;
        if (signIns is not { } signIn)
        {
            signIns = signIn = new AgentSignIn(new AgentSignInSettings
            {
                Calls = Founderizer.Owner.Reads.OwnerReads.Of(store),
                State = () => store.State,
                Choices = Choices(),
                Refresh = store.RefreshAsync,
                // PC piece U5f: the key's grant again of an agent on a key whose check found none.
                GrantKey = KeyForms.GrantReadAsync,
            });
            store.Changed += (_, change) => signIn.Note(change.After);
            signIn.Changed += (_, _) => Changed?.Invoke(this, new FleetChange(store.State, Stopwatch.GetTimestamp()));
            signIn.Note(store.State);
        }
        return signIn.Of(store.State, agent, DateTimeOffset.UtcNow);
    }

    private Func<CloudProvider, ICloud>? clouds;

    /// <summary>Whether this PC holds a token of the provider, as the first run's list under a server reads it.</summary>
    internal bool HoldsToken(CloudProvider provider) => clouds?.Invoke(provider).IsHeld == true;

    /// <summary>The way out to the providers' own APIs: Windows' exchange with no redirect (<see cref="ProviderHandler"/>).
    /// A build with the proofs' switch takes the stand-in of FOUNDERIZER_PROVIDERS in its place
    /// (<see cref="ProviderStandIn"/>); any other build has no such way.</summary>
    private static System.Net.Http.HttpMessageHandler Providers()
    {
#if PROOFS
        if (ProviderStandIn.Create() is { } standIn) return standIn;
#endif
        return ProviderHandler.Create();
    }

    /// <summary>For the proofs only: the store of FOUNDERIZER_HUB, or null when the build has no switch or the variable
    /// is not set; the key stays in memory, so each start enrolls again with FOUNDERIZER_DEVICE_CODE.</summary>
    public static StoreSource? FromProofs()
    {
        if (Proofs.Variable("FOUNDERIZER_HUB") is not { Length: > 0 }) return null;
        var folder = Proofs.Variable("FOUNDERIZER_STORE") ?? AppFolders.Store;
        return new StoreSource(new OwnerStore(new StoreSettings
        {
            Folder = folder,
            Keys = new MemoryKeyStore(),
            ClientLabel = "founderizer-windows/1",
        }))
        { fromProofs = true };
    }

    private bool fromProofs;

    public StoreState State => store.State;

    public event EventHandler<FleetChange>? Changed;

    /// <summary>For the proofs only: connects to FOUNDERIZER_HUB and enrolls with FOUNDERIZER_DEVICE_CODE. The words of a
    /// failure, or null. A normal start does nothing here: the store reads what it kept.</summary>
    public async Task<string?> StartAsync()
    {
        if (!fromProofs || Proofs.Variable("FOUNDERIZER_HUB") is not { } hub) return null;
        if (await store.ConnectAsync(hub) is { } refused) return refused;
        if (Proofs.Variable("FOUNDERIZER_DEVICE_CODE") is { Length: > 0 } code)
        {
            return await store.EnrollAsync(code);
        }
        return null;
    }

    public void SetFront(bool front)
    {
        store.SetFront(front);
        // The store raises no change for its place in front alone: the reads of an agent's sign-in (piece U6a) stop behind,
        // and the read of a chat that is open goes at once when the window comes to the front, not after a turn of 30 s.
        signIns?.Note(store.State);
    }

    public void ObservePage(PageKind page) => store.ObservePage(page);
    public void ObserveBoard(ActivityPeriod period, string? agent, int count, bool endedOpen) =>
        store.ObserveBoard(period, agent, count, endedOpen);
    public void ObserveNeeds(long? chosen, int count) => store.ObserveNeeds(chosen, count);

    public void ShowChatItems(string agent, int count) => store.ShowChatItems(agent, count);

    // A page that opens reads at once, as the iPhone's chat and task pages do (beginWait, then refresh).
    public void OpenChat(string? agent)
    {
        store.OpenChat(agent);
        if (agent is not null) _ = store.RefreshAsync();
    }

    public void OpenTask(long? task)
    {
        store.OpenTask(task);
        if (task is not null) _ = store.RefreshAsync();
    }

    public long SetDraft(string agent, string text) => store.SetDraft(agent, text);

    public void AddQuote(string composer, ChatQuote quote) => store.AddQuote(composer, quote);

    public void UpdateQuote(string composer, Guid id, string reply) => store.UpdateQuote(composer, id, reply);

    public void RemoveQuote(string composer, Guid id) => store.RemoveQuote(composer, id);

    public Task<string?> SendMessageAsync(string agent) => store.SendMessageAsync(agent);

    public void SetAnswerDraft(long need, string text) => store.SetAnswerDraft(need, text);

    public Task<string?> AnswerAsync(long need) => store.AnswerAsync(need);

    public Task<string?> TickAsync(long need, IReadOnlyCollection<int> choices) => store.TickAsync(need, choices);

    public void Press(long need, int choice) => store.Press(need, choice);

    public void Reply(long need, string words) => store.Reply(need, words);

    public string? Hold(long need, CardAnswer answer, Page place) => store.Hold(need, answer, place);

    public bool HoldLater(long need, double until, Page place) => store.HoldLater(need, until, place, ScreenContext.Local);

    public void Undo(long need) => store.Undo(need);

    public HeldAnswer? UndoOnAPage() => store.UndoOnAPage();

    public void PressQuestion(long need, int question, int choice, Page place) => store.PressQuestion(need, question, choice, place);

    public void BackTo(long need, int question) => store.BackTo(need, question);

    public void TicksShown(long need, long number) => store.TicksShown(need, number);

    public Task<string?> ControlAsync(long task, TaskControl action) => store.ControlAsync(task, action);

    public Task<string?> GuideAsync(long task, string? text = null) => store.GuideAsync(task, text);

    public long SetGuidanceDraft(long task, string text) => store.SetGuidanceDraft(task, text);

    public bool OpenClarify(long need) => store.OpenClarify(need);

    public void SetClarifyDraft(long need, string text) => store.SetClarifyDraft(need, text);

    public Task<string?> TalkAsync(long need) => store.TalkAsync(need);

    public void KeepKey(string box) => store.KeepKey(box);

    public Task RefreshAsync() => store.RefreshAsync();

    public Task RetryAsync(Guid request) => store.RetryAsync(request);

    public void DiscardRefused(Guid request) => store.DiscardRefused(request);

    public Task<string?> AddFileAsync(string composer, string name, byte[] bytes, string? mime) =>
        store.AddFileAsync(composer, name, bytes, mime);

    public Task<string?> UploadAsync(string composer, Guid file) => store.UploadAsync(composer, file);

    public void RemoveFile(string composer, Guid file) => store.RemoveFile(composer, file);

    public Task<byte[]> FileAsync(MessageAttachment file) => store.FileAsync(file);

    public Task ListOutputsAsync() => store.ListOutputsAsync();

    public Task ViewOutputAsync(ArtifactFile file) => store.ViewOutputAsync(file);

    public void CloseOutputs() => store.CloseOutputs();

    public event EventHandler<IReadOnlyList<Notice>>? Notified;

    public Task<string?> ConnectAsync(string address) => store.ConnectAsync(address);

    public Task<string?> EnrollAsync(string code) => store.EnrollAsync(code);

    public string? ForgetKey() => store.ForgetKey();

    public Task ReadDeviceAsync() => store.ReadDeviceAsync();

    // ---------------------------------------------------------------- piece U4b-2: the root rounds

    private RootRounds? rounds;

    /// <summary>**The rounds that the owner's computer runs by itself as root on the fleet's servers** (piece U4b-2,
    /// <see cref="RootRounds"/>), for a store that can be the owner's computer (a secret box): from each change of the store
    /// and from a tick of their own, with a read of their own while the window is behind, and nothing on a page. The vault's
    /// round (piece U4b-1, with the owner key that this PC keeps for each fleet), the connections that the installs kept
    /// and the rounds' own records share the first run's folder; a round that reads the hub's list of servers gives the kept
    /// connections their renames.</summary>
    private void StartRootRounds()
    {
        if (box is not { } secrets || rounds is not null) return;
        var kept = new Founderizer.Setup.RootJobs.KeptConnections(AppFolders.Setup, line => Founderizer.Install.InstallFolder.ForUser().Log("setup", line));
        var vault = new Founderizer.Setup.RootJobs.VaultRound(new OwnerKeys(secrets), secrets,
                                                              Founderizer.Windows.Update.ReleaseChannel.ShippedKeys + Founderizer.Windows.Update.ReleaseChannel.EarlyKeys,
                                                              AppFolders.Setup);
        var made = rounds = RootRounds.ForStore(store, secrets, tailscale, vault, kept.Of, kept.FollowRenames);
        store.Changed += (_, change) => made.Note(change.After);
        made.Start();
    }

    /// <summary>The rounds end with the store: no round starts again, and the one that runs stops at its next step.</summary>
    private void StopRootRounds() => rounds?.Stop();

    // ---------------------------------------------------------------- the key card's secure forms (PC piece U5d)

    private StoreKeyForms? keyForms;
    private StoreKeyForms KeyForms => keyForms ??= new StoreKeyForms(store, box);

    /// <summary>A secure form of the store's hub; none for a store that is no owner's computer (no secret box).</summary>
    SecretForm? IKeyForms.Make(SecretPreset preset) => box is null ? null : KeyForms.Make(preset);
    KeyFormShelf IKeyForms.Shelf => KeyForms.Shelf;
    KeyClarifyDrafts IKeyForms.Drafts => KeyForms.Drafts;

    /// <summary>The read grant of a key to an agent (PC piece U5f); none for a store that is no owner's computer.</summary>
    Task<bool> IKeyForms.GrantReadAsync(Founderizer.Owner.Reads.ModelAccount account, string agent, System.Threading.CancellationToken cancel) =>
        box is null ? Task.FromResult(false) : KeyForms.GrantReadAsync(account, agent, cancel);

    public ValueTask DisposeAsync()
    {
        StopRootRounds();
#if PROOFS
        // The proofs' fault on purpose at the store's dispose (FOUNDERIZER_FAULT=dispose): the store ends, and the dispose
        // gives a task that is faulted at once, with a thrown exception's frames, as the store's own dispose does when a
        // step threw (a held answer's throw). This is the release route: the window's first Closed handler gives the task
        // to DisposeEnd.Ended, which writes its line; the lane reads it in update.log.
        if (Proofs.Variable("FOUNDERIZER_FAULT") == "dispose")
        {
            _ = store.DisposeAsync();
            DisposeSetups();
            try
            {
                throw new InvalidOperationException("a fault of the proofs at the store's dispose, https://hub.example.test/");
            }
            catch (InvalidOperationException e)
            {
                return ValueTask.FromException(e);
            }
        }
#endif
        // The store's dispose starts first (the readers of U5d): a throw of the forms' dispose cannot skip it, nor its release
        // of the held answers.
        var ending = store.DisposeAsync();
        DisposeKeyForms();
        DisposeSetups();
        return ending;
    }

    /// <summary>**The first run and the manager's setup go at the window's end**, after the store's dispose started, as the
    /// key card's forms do: the first run (SetupStore) lets go of its runs and its secrets, the manager's setup and each one
    /// that a rename replaced close their server's page,
    /// and then the SSH connections end (their dispose cancels each call and waits for it to clear its secrets). A throw of
    /// one is a dropped line and skips none of the others; the store's own task stays the one that the dispose gives, so
    /// its fault still comes at once.</summary>
    private void DisposeSetups()
    {
        Dropping(() => firstRun?.Dispose());
        Dropping(() => managerSetup?.Dispose());
        foreach (var renamed in renamedSetups) Dropping(renamed.Dispose);
        renamedSetups.Clear();
        if (sshRemote is { } remote)
        {
            sshRemote = null;
            _ = EndRemoteAsync(remote);
        }
    }

    private static async Task EndRemoteAsync(SshRemote remote)
    {
        try
        {
            await remote.DisposeAsync().ConfigureAwait(false);
        }
        catch (Exception e)
        {
            Drop(e);
        }
    }

    /// <summary>**The key card's forms go at the window's end**, after the store's dispose started (the readers of U5d): a
    /// throw of theirs is E1's line of a dropped throw (<see cref="QueueGuard.Dropped"/>, CrashReports.Dropped, with none of
    /// its words), and ends nothing of the store's.</summary>
    private void DisposeKeyForms() => Dropping(() => keyForms?.Dispose());

    /// <summary>A step of the end whose throw is a dropped line (<see cref="QueueGuard.Dropped"/>), and ends nothing else.</summary>
    private static void Dropping(Action step)
    {
        try
        {
            step();
        }
        catch (Exception e)
        {
            Drop(e);
        }
    }

    private static void Drop(Exception e)
    {
        try { QueueGuard.Dropped?.Invoke(e); }
        catch (Exception) { }
    }
}
