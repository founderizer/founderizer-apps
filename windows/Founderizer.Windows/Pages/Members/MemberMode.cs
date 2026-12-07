using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Core.Members;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Founderizer.Windows.Pages.Members;

/// <summary>A place of the member's screens: a page of the join, or a page of the member's window.</summary>
internal abstract record MemberPlace
{
    private MemberPlace() { }

    /// <summary>"Join with a code", with the code that went before (its line shows), or none.</summary>
    public sealed record Code(string? Typed) : MemberPlace;

    /// <summary>The join page of an offer, before Join.</summary>
    public sealed record Offer(Guid Link) : MemberPlace;

    /// <summary>The wait to be let in, or the check after it: the link's phase says which.</summary>
    public sealed record Waiting(Guid Link) : MemberPlace;

    /// <summary>"Where do you want to reach your agents?", once, right after a join.</summary>
    public sealed record Reach(Guid Link) : MemberPlace;

    public sealed record Chat(Guid Link, string Agent) : MemberPlace;

    public sealed record Company(Guid Link) : MemberPlace;

    public sealed record AddDevice(Guid Link) : MemberPlace;
}

/// <summary>**The member's side of the window** (Founderizer for Teams, design 4w): the join (a code, its offer, the wait,
/// the check and the chat apps' question) fills the window as the first run does; a person who joined has the window's
/// frame with the companies' pane (<see cref="MemberSidebar"/>), a chat, a company's page or Add device. It keeps its own
/// Back and Forward, follows the join by itself (a code that found its offer opens it, Join opens the wait, the owner's
/// let-in opens the check, the check opens the chat apps' question, an end goes back to the code with its line), and goes
/// to the person's first chat when the place that shows is gone. The window draws its frame again after each move, and
/// the member's side gives the window back to the owner's side when the person leaves it.</summary>
internal sealed class MemberMode
{
    private readonly MemberContext context;
    private readonly Action moved;
    private readonly Action<bool> leave;
    private readonly List<MemberPlace> back = [], forward = [];
    private readonly Grid content = new();
    private readonly Grid body = new();
    private readonly MemberJoinFrame frame = new();
    private readonly Border notice;
    private readonly TextBlock noticeWords = Look.Words("", 13, 18);
    private IMemberPage? page;
    /// <summary>What the page was made for: its place, for the wait its link's phase (the check is another page), and
    /// whether it fills the window.</summary>
    private (MemberPlace Place, SharedLinkPhase? Phase, bool Fills)? made;
    /// <summary>The code that the join follows, typed in this run.</summary>
    private string? following;
    private SharedLinkLeftAlone? shownNotice;
    /// <summary>The store's state that the page drew last: one copy of it for each move.</summary>
    private SharedLinksSnapshot current;
    private bool detached;

    /// <param name="leave">To the owner's side: true for "Set up your fleet", false for Back where the join began.</param>
    public MemberMode(MemberContext context, MemberPlace? first, Action moved, Action<bool> leave)
    {
        this.context = context;
        this.moved = moved;
        this.leave = leave;
        Sidebar = new MemberSidebar(context, Go, () => Go(new MemberPlace.Code(null)), () => leave(true));
        frame.Back += Back;
        content.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        content.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        // A Leave of the company that became this PC's own says so until the person takes it (SharedLinkLeftAlone).
        var ok = Capsules.Outline(MemberWords.Dismiss);
        ok.VerticalAlignment = VerticalAlignment.Center;
        ok.Click += (_, _) =>
        {
            if (shownNotice is { } left) context.Members.TakeLeftAlone(left.Link);
        };
        noticeWords.VerticalAlignment = VerticalAlignment.Center;
        var line = new Grid { ColumnSpacing = 16, MaxWidth = Look.ReadingWidth };
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        line.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        line.Children.Add(noticeWords);
        Grid.SetColumn(ok, 1);
        line.Children.Add(ok);
        notice = new Border
        {
            Background = Look.SurfaceBrush,
            BorderBrush = Look.Line,
            BorderThickness = new Thickness(0, 0, 0, 1),
            Padding = new Thickness(20, 10, 20, 10),
            Child = line,
            Visibility = Visibility.Collapsed,
        };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetLiveSetting(noticeWords, Microsoft.UI.Xaml.Automation.Peers.AutomationLiveSetting.Polite);
        content.Children.Add(notice);
        Grid.SetRow(body, 1);
        content.Children.Add(body);
        var snapshot = current = context.Members.Snapshot;
        // a try that ended by time while the app was closed opens the code page with its line, once
        Place = first ?? (context.Members.TakeEndedCheck() is { } ended ? new MemberPlace.Code(ended) : Home(snapshot));
        if (Place is MemberPlace.Code { Typed: { } typed }) following = typed;
    }

    public MemberSidebar Sidebar { get; }

    /// <summary>The content area's one element: the notice over the join's frame or a page of the window.</summary>
    public UIElement Content => content;

    public MemberPlace Place { get; private set; }

    /// <summary>A step of the join has Back (its frame's own, also from the keyboard and the mouse) and nothing forward.</summary>
    public bool CanGoBack => Fills || back.Count > 0;
    public bool CanGoForward => !Fills && forward.Count > 0;

    /// <summary>**The join fills the window** (set 8's frame), each step of it: the code, the offer, the wait, the check and
    /// the chat apps' question. No pane stands beside the wait's number or the check's digits, so no company's name, owner
    /// or logo stands next to them (a-join-wire.md section 10), and Back and Esc stay, also at the check's end.</summary>
    public bool Fills => Place is MemberPlace.Code or MemberPlace.Offer or MemberPlace.Waiting or MemberPlace.Reach;

    /// <summary>The name of the page for assistive apps.</summary>
    public string Title => Place switch
    {
        MemberPlace.Code or MemberPlace.Offer => MemberWords.JoinWithACode,
        MemberPlace.Waiting { Link: var waiting } => Link(waiting)?.Link.Phase == SharedLinkPhase.Checking
            ? context.Members.Words.CheckTitle : context.Members.Words.WaitTitle,
        MemberPlace.Reach => MemberWords.Reach,
        MemberPlace.AddDevice => MemberWords.AddDevice,
        MemberPlace.Chat { Link: var link, Agent: var agent } => Link(link)?.Link.Agents.FirstOrDefault(one => one.Agent == agent)?.Words.Line ?? "",
        MemberPlace.Company { Link: var link } => Link(link)?.Link.Company?.Name ?? "",
        _ => "",
    };

    /// <summary>A new state of the store: the join moves on, a place that went goes, and what shows is drawn.</summary>
    public void Show()
    {
        if (detached) return;
        var snapshot = context.Members.Snapshot;
        if (Follow(snapshot) is { } next) Replace(next, snapshot);
        else Draw(snapshot);
    }

    public void Go(MemberPlace place)
    {
        if (detached || place == Place) return;
        back.Add(Place);
        forward.Clear();
        Place = place;
        Draw(context.Members.Snapshot);
    }

    /// <summary>**Back from the title bar, Alt+Left or the mouse's side button**: a step of the join takes it as its frame's
    /// Back does (the offer sends its <c>leave</c>, the check and the chat apps' question keep their rules); any other page
    /// goes one place back.</summary>
    public void GoBack()
    {
        if (Fills) Back();
        else Return();
    }

    public void GoForward()
    {
        if (!CanGoForward) return;
        back.Add(Place);
        Place = forward[^1];
        forward.RemoveAt(forward.Count - 1);
        Show();
    }

    /// <summary>The window leaves the member's side, or closes: the page's own work stops.</summary>
    public void Detach()
    {
        detached = true;
        page?.Detach();
        page = null;
    }

    /// <summary>One place back in the member's history.</summary>
    private void Return()
    {
        if (back.Count == 0) return;
        forward.Add(Place);
        Place = back[^1];
        back.RemoveAt(back.Count - 1);
        Show();
    }

    /// <summary>A move with no way back to the place it leaves (the join's own steps).</summary>
    private void Replace(MemberPlace place, SharedLinksSnapshot snapshot)
    {
        Place = place;
        back.RemoveAll(was => Gone(was, snapshot));
        forward.Clear();
        Draw(snapshot);
    }

    /// <summary>**The join's own steps, and a place that went**: the next place, or null to stay.</summary>
    private MemberPlace? Follow(SharedLinksSnapshot snapshot)
    {
        if (page?.Holds == true) return null;
        switch (Place)
        {
            case MemberPlace.Code:
                if (following is null || context.Members.CodeState(following) is not { Stage: SharedLinkCodeStage.Link, Link: { } found } ||
                    snapshot.Links.FirstOrDefault(view => view.Id == found) is not { } offered)
                    return null;
                // the code of a company that let this PC in already opens that company, not its chat apps' question again
                return offered.Link.Phase == SharedLinkPhase.Active ? Inside(found, snapshot)
                     : offered.Member ? new MemberPlace.Waiting(found)
                     : offered.Link.Phase == SharedLinkPhase.Waiting ? new MemberPlace.Offer(found) : null;
            case MemberPlace.Offer { Link: var id }:
                var offer = snapshot.Links.FirstOrDefault(view => view.Id == id);
                return offer is null || offer.Link.Phase != SharedLinkPhase.Waiting ? new MemberPlace.Code(following)
                     : offer.Member ? new MemberPlace.Waiting(id) : null;
            case MemberPlace.Waiting { Link: var id }:
                var waits = snapshot.Links.FirstOrDefault(view => view.Id == id);
                if (waits?.Link.Phase == SharedLinkPhase.Active) return new MemberPlace.Reach(id);
                if (waits is { Member: true }) return null;
                // a wait or a check that ended by time: the code page with its line, once, so a start does not open it again
                if (context.Members.TakeEndedCheck() is { } ended) following = ended;
                return following is not null ? new MemberPlace.Code(following) : Home(snapshot);
            default:
                return Gone(Place, snapshot) ? Home(snapshot) : null;
        }
    }

    /// <summary>**The person's first place**: the first chat of the first company that let this PC in, else its page;
    /// else the wait of a company; else a company that ended, else the code.</summary>
    private static MemberPlace Home(SharedLinksSnapshot snapshot)
    {
        foreach (var phase in new[] { SharedLinkPhase.Active, SharedLinkPhase.Ended })
            if (snapshot.Links.FirstOrDefault(view => view.Link.Phase == phase) is { } company) return Inside(company.Id, snapshot);
        if (snapshot.Links.FirstOrDefault(view => view.Member) is { } waits) return new MemberPlace.Waiting(waits.Id);
        return snapshot.Links.FirstOrDefault(view => view.Link.Phase is not SharedLinkPhase.Waiting) is { } over
            ? new MemberPlace.Company(over.Id) : new MemberPlace.Code(null);
    }

    /// <summary>The company's first chat, or its page while its list has no agent yet.</summary>
    private static MemberPlace Inside(Guid id, SharedLinksSnapshot snapshot) =>
        snapshot.Links.FirstOrDefault(view => view.Id == id)?.Link.Agents.FirstOrDefault() is { } agent
            ? new MemberPlace.Chat(id, agent.Agent) : new MemberPlace.Company(id);

    /// <summary>A place that the store no longer shows: a company that went, an agent that its list no longer names, the
    /// chat apps' question of a company that is no longer active, Add device of one that is not.</summary>
    private static bool Gone(MemberPlace place, SharedLinksSnapshot snapshot) => place switch
    {
        MemberPlace.Offer { Link: var id } => snapshot.Links.All(view => view.Id != id),
        MemberPlace.Waiting { Link: var id } => snapshot.Links.All(view => view.Id != id),
        MemberPlace.Reach { Link: var id } => snapshot.Links.FirstOrDefault(view => view.Id == id)?.Link.Phase != SharedLinkPhase.Active,
        MemberPlace.Chat { Link: var id, Agent: var agent } =>
            snapshot.Links.FirstOrDefault(view => view.Id == id) is not { } chat || chat.Link.Agents.All(one => one.Agent != agent),
        MemberPlace.Company { Link: var id } => snapshot.Links.All(view => view.Id != id),
        MemberPlace.AddDevice { Link: var id } => snapshot.Links.All(view => view.Id != id || view.Link.Phase != SharedLinkPhase.Active),
        _ => false,
    };

    private MemberLinkView? Link(Guid id) => current.Links.FirstOrDefault(view => view.Id == id);

    /// <summary>The page of the place, made again only for another place (or the wait's turn to the check); then the
    /// pane, the notice and the window's frame.</summary>
    private void Draw(SharedLinksSnapshot snapshot)
    {
        current = snapshot;
        var phase = Place is MemberPlace.Waiting { Link: var waiting } ? snapshot.Links.FirstOrDefault(view => view.Id == waiting)?.Link.Phase : null;
        var fills = Fills;
        // a page that holds (the check's end) stays at its place until Back, also when its link went
        bool holds = page?.Holds == true && made?.Place == Place;
        if ((made != (Place, phase, fills) || page is null) && !holds)
        {
            page?.Detach();
            page = Make(snapshot, phase);
            made = (Place, phase, fills);
            body.Children.Clear();
            if (page is not null)
            {
                if (fills)
                {
                    frame.Show(page.View);
                    body.Children.Add(frame);
                }
                else body.Children.Add(page.View);
            }
        }
        page?.Show(snapshot);
        Sidebar.Show(snapshot, Place);
        // the notice names a company: none stands over the wait's number or the check's digits
        shownNotice = Place is MemberPlace.Waiting ? null : snapshot.LeftAlone.FirstOrDefault();
        notice.Visibility = shownNotice is null ? Visibility.Collapsed : Visibility.Visible;
        if (shownNotice is { } left)
            noticeWords.Text = context.Members.Words.LeftAlone(left.Company ?? left.From ?? "", left.From ?? "");
        moved();
    }

    private IMemberPage? Make(SharedLinksSnapshot snapshot, SharedLinkPhase? phase) => Place switch
    {
        // a code that went follows at once: one whose link this PC holds already opens its step with no wait for a change
        MemberPlace.Code { Typed: var typed } => new MemberCodePage(context, typed, code =>
        {
            following = code;
            Show();
        }),
        MemberPlace.Offer { Link: var id } => snapshot.Links.FirstOrDefault(view => view.Id == id) is { } offer ? new MemberOfferPage(context, offer) : null,
        MemberPlace.Waiting { Link: var id } => phase == SharedLinkPhase.Checking && snapshot.Links.FirstOrDefault(view => view.Id == id) is { } check
            ? new MemberCheckPage(context, check) : new MemberWaitPage(context, id),
        MemberPlace.Reach { Link: var id } => new MemberReachPage(context, id, () => Replace(Inside(id, context.Members.Snapshot), context.Members.Snapshot)),
        MemberPlace.Chat { Link: var id, Agent: var agent } => new MemberChatPage(context, id, agent),
        MemberPlace.Company { Link: var id } => new MemberCompanyPage(context, id, () => Go(new MemberPlace.AddDevice(id))),
        MemberPlace.AddDevice { Link: var id } => new MemberAddDevicePage(context, id, () => Replace(new MemberPlace.Company(id), context.Members.Snapshot)),
        _ => null,
    };

    /// <summary>**Back of the join's frame** (and Esc): the code goes back where the join began; the offer's Back sends
    /// its <c>leave</c> at once and goes back to the code; the wait, the check and the chat apps' question go back, or to
    /// the person's first place.</summary>
    private void Back()
    {
        switch (Place)
        {
            case MemberPlace.Offer { Link: var id }:
                context.Members.BackJoin(id);
                Replace(new MemberPlace.Code(following), context.Members.Snapshot);
                return;
            case MemberPlace.Reach { Link: var reached }:
                Replace(Inside(reached, context.Members.Snapshot), context.Members.Snapshot);
                return;
            case MemberPlace.Waiting when page?.Holds == true:
                Replace(new MemberPlace.Code(following), context.Members.Snapshot);
                return;
        }
        if (back.Count > 0) Return();
        else leave(false);
    }
}
