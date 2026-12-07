using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using Founderizer.Core;
using Founderizer.Core.Members;

namespace Founderizer.Windows.Fleet;

/// <summary>A person of the member's branch (picture 17): a name, and a role where the company gave one.</summary>
internal sealed record MemberPerson(string Name, string? Role);

/// <summary>**The member's branch of the company** (the owner's yes to card s17b, 25 November 2026: "a person sees their
/// branch only"): its name, its people and its agents.</summary>
internal sealed record MemberBranch(string Name, IReadOnlyList<MemberPerson> People, IReadOnlyList<SharedAgentName> Agents);

/// <summary>A chat app that the person connected in a company: the app (<c>whatsapp</c> or <c>telegram</c>) and its handle
/// as the hub shows it (a masked number, or Telegram's name).</summary>
internal sealed record MemberHandle(string App, string Shown);

/// <summary>**Where the member's screens come from**: the library's store of the member's companies
/// (<see cref="MemberStoreSource"/>), or the proofs' sample (<c>MemberSample</c>), so that both run the same screens. Each
/// call is the store's own; <see cref="Changed"/> comes on any thread, after each change.</summary>
internal interface IMemberSource : IAsyncDisposable
{
    SharedLinksSnapshot Snapshot { get; }

    event Action<SharedLinksSnapshot>? Changed;

    /// <summary>The app's own sentences of a member's companies, in English as every other screen of the PC.</summary>
    SharedLinkWords Words { get; }

    /// <summary><c>en</c> or <c>es</c>: the language that Connect sends, so the hub writes its chat sentences in it.</summary>
    string Language { get; }

    // ---------------------------------------------------------------- the join
    SharedLinkCodeState? StartCode(string code);
    SharedLinkCodeState? CodeState(string code);
    /// <summary>The code of a try that ended by time, once: the code page opens with its line.</summary>
    string? TakeEndedCheck();
    string? Join(Guid link, string? name);
    void BackJoin(Guid link);
    SharedLinkCheck? Confirm(Guid link, string typed);

    // ---------------------------------------------------------------- a company and its chats
    byte[]? Logo(Guid link, bool large);
    SharedSendStart Send(Guid link, string agent, string text);
    void Drew(Guid link, string agent);
    void Drop(Guid link, string agent, string message);
    /// <summary>The bin on "This PC": this PC leaves; the person stays in the company elsewhere.</summary>
    void Leave(Guid link);
    /// <summary>Leave of the whole company: on each device and chat app of the person.</summary>
    string? LeaveCompany(Guid link);
    void TakeLeftAlone(Guid link);
    /// <summary>Remove, on a company that is over.</summary>
    void Remove(Guid link);

    // ---------------------------------------------------------------- chat apps and devices
    string? Connect(Guid link, string app, string agent);
    string? RemoveHandle(Guid link, string app);
    /// <summary>The person's devices in the company (a-join-wire.md section 9, <c>devices</c>): its answer lists them.</summary>
    string? ListDevices(Guid link);
    string? DeviceCode(Guid link);
    string? DeviceState(Guid link);
    string? DeviceJoin(Guid link, string ask, string typed);
    string? DeviceCodeEnd(Guid link);
    string? DeviceRemove(Guid link, string reference);
    SharedLinkMessage? Answer(Guid link, string request);
    bool GaveUp(Guid link, string request);

    /// <summary>The person's branch, or null: the hub's <c>list</c> gives none yet, so the card does not show.</summary>
    MemberBranch? Branch(Guid link);

    /// <summary>The chat apps that the person connected in the company: none until the hub's answer of <c>handles</c> has
    /// its form (B9 10.21, Chat and files' piece 1), so each app offers Connect.</summary>
    IReadOnlyList<MemberHandle> Handles(Guid link);
}

/// <summary>The member's source of this start: the proofs' sample where a proofs' build asks for one, else the store.</summary>
internal static class MemberSources
{
    public static IMemberSource Open()
    {
#if PROOFS
        if (MemberSample.FromProofs() is { } sample) return sample;
#endif
        return MemberStoreSource.Create();
    }

    /// <summary>**A PC that is a fleet's own** (its owner's computer, or a device that holds a key of its hub, or one that
    /// read its fleet) never opens on the member's side by itself, and offers no "Join with a code" in Add this PC. A hub
    /// that the search found on the PC's Tailscale is none of these: an employee's PC on a company's tailnet keeps its
    /// companies (the live check in the Windows 11 VM, 6 December 2026). A key that is not open yet counts: at a start the
    /// store holds a device's key locked until it reads.</summary>
    public static bool IsEnrolledOwner(StoreState s) => s.Role == HubRole.Owner || s.Key != KeyState.None || s.Fleet is not null;

    /// <summary>The place that the proofs' sample opens on, or null: the member's side opens on its own first place.</summary>
    public static Pages.Members.MemberPlace? Opening(IMemberSource members)
    {
#if PROOFS
        return (members as MemberSample)?.Opens;
#else
        return null;
#endif
    }
}

/// <summary>**The member's companies of this PC** (the library's <see cref="SharedLinksStore"/>): each link's record, its
/// conversations and its logos under <see cref="AppFolders.Members"/>, each key in the app's secret box (Windows'
/// protection of the user's data, the box's own purpose), and one client of the platform's mailbox, over HTTPS only.
///
/// **Dormant alone**: the client runs only once the folder holds a company or the person typed a code, so a PC with no
/// company makes no call and runs nothing. Its end stops the client and each call in flight; what they would have done
/// goes at the next start.</summary>
internal sealed class MemberStoreSource : IMemberSource
{
    /// <summary>How long the end waits for the client's loop.</summary>
    private static readonly TimeSpan EndWait = TimeSpan.FromSeconds(2);

    private readonly SharedLinksStore store;
    private readonly HttpMailboxTransport transport;
    private readonly CancellationTokenSource stop = new();
    private readonly object gate = new();
    private Task? running;
    private bool ended;

    private MemberStoreSource(string folder, ISecretBox box)
    {
        transport = new HttpMailboxTransport();
        store = new SharedLinksStore(folder, box, new SharedLinksMailboxClient(transport));
        store.Changed += snapshot => Changed?.Invoke(snapshot);
        // The hub writes its chat sentences in the language of Windows (B9 10.21, point 3); the screens stay in English as
        // every other screen of the PC, so no line mixes two languages.
        Language = SharedLinkWords.Language(CultureInfo.CurrentUICulture);
        Words = SharedLinkWords.English;
        if (HoldsALink(folder)) Run();
    }

    /// <summary>The folder holds a link's folder: a folder alone (the Leave notices' file, a company that went) runs no
    /// client.</summary>
    private static bool HoldsALink(string folder)
    {
        try
        {
            return Directory.Exists(folder) && Directory.EnumerateDirectories(folder).Any();
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    /// <summary>The store of a normal start.</summary>
    public static MemberStoreSource Create() =>
        new(AppFolders.Members, new FileSecretBox(AppFolders.Keys, new UserKeyProtection(UserKeyProtection.SecretBox)));

    public SharedLinksSnapshot Snapshot => store.Snapshot();

    public event Action<SharedLinksSnapshot>? Changed;

    public SharedLinkWords Words { get; }

    public string Language { get; }

    public SharedLinkCodeState? StartCode(string code)
    {
        Run();
        return store.Joins.Start(code, DateTimeOffset.UtcNow);
    }

    public SharedLinkCodeState? CodeState(string code) => store.Joins.State(code);
    public string? TakeEndedCheck() => store.Joins.TakeEndedCheck();
    public string? Join(Guid link, string? name) => store.Joins.Join(link, name, DateTimeOffset.UtcNow);
    public void BackJoin(Guid link) => store.Joins.Back(link, DateTimeOffset.UtcNow);
    public SharedLinkCheck? Confirm(Guid link, string typed) => store.Joins.Check(link, typed, DateTimeOffset.UtcNow);

    public byte[]? Logo(Guid link, bool large) => store.Logo(link, large);
    public SharedSendStart Send(Guid link, string agent, string text) => store.Send(link, agent, text);
    public void Drew(Guid link, string agent) => store.Drew(link, agent);
    public void Drop(Guid link, string agent, string message) => store.Drop(link, agent, message);
    public void Leave(Guid link) => store.Leave(link);
    public string? LeaveCompany(Guid link) => store.LeaveCompany(link);
    public void TakeLeftAlone(Guid link) => store.TakeLeftAlone(link);
    public void Remove(Guid link) => store.Remove(link);

    public string? Connect(Guid link, string app, string agent) => store.Connect(link, app, agent, Language);
    public string? RemoveHandle(Guid link, string app) => store.RemoveHandle(link, app);
    public string? ListDevices(Guid link) => store.ListDevices(link);
    public string? DeviceCode(Guid link) => store.DeviceCode(link);
    public string? DeviceState(Guid link) => store.DeviceState(link);
    public string? DeviceJoin(Guid link, string ask, string typed) => store.DeviceJoin(link, ask, typed);
    public string? DeviceCodeEnd(Guid link) => store.DeviceCodeEnd(link);
    public string? DeviceRemove(Guid link, string reference) => store.DeviceRemove(link, reference);
    public SharedLinkMessage? Answer(Guid link, string request) => store.Answer(link, request);
    public bool GaveUp(Guid link, string request) => store.GaveUp(link, request);

    public MemberBranch? Branch(Guid link) => null;
    public IReadOnlyList<MemberHandle> Handles(Guid link) => [];

    /// <summary>The client starts, once, and never after the end.</summary>
    private void Run()
    {
        lock (gate)
            if (!ended) running ??= Task.Run(() => store.RunAsync(stop.Token));
    }

    /// <summary>**The end**: the client and each call in flight stop, the loop gets a moment to end, then the exchange
    /// goes. A second end does nothing.</summary>
    public async ValueTask DisposeAsync()
    {
        Task? loop;
        lock (gate)
        {
            if (ended) return;
            ended = true;
            loop = running;
        }
        stop.Cancel();
        store.Dispose();
        if (loop is not null) await Task.WhenAny(loop, Task.Delay(EndWait)).ConfigureAwait(false);
        transport.Dispose();
        stop.Dispose();
    }
}
