using System;
using System.Linq;
using Founderizer.Core.Members;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using VirtualKey = Windows.System.VirtualKey;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**Add device** (17k-add-device-check-pc.png; a-join-wire.md section 9), on the company's page's form: the
/// device code's letters with Copy, for the person's new device; once that device asks, the number that it shows, typed
/// here (also after the letters ended by time, while the ask still waits); at a right number, the 4 digits to type on that
/// device, and Done. The page asks the code's state when it opens, a new code when none is open, and the state again while
/// it waits for the letters or for an ask (<c>device_code</c> answers "making" with no letters). A refusal or an ask that
/// got no answer says so in orange, never a "Connecting…" with no end. What this page shows is of its own asks: the 4
/// digits, a wrong number and an end of an Add device before it do not show again. Back while a code is open ends it, as on
/// the Mac; Done after the 4 digits ends nothing, so the new device's check goes on.</summary>
internal sealed class MemberAddDevicePage : IMemberPage
{
    /// <summary>How often the page asks the code's state while it waits, one ask at a time.</summary>
    private static readonly TimeSpan AskEvery = TimeSpan.FromSeconds(3);

    private readonly MemberContext context;
    private readonly Guid link;
    private readonly Grid page;
    private readonly StackPanel form;
    private readonly ShimmerText waiting = MemberLook.Moving(MemberWords.Connecting, 14, 20);
    private readonly StackPanel code = new() { Spacing = 12 };
    private readonly TextBlock letters = MemberLook.Digits("", 24, centred: false);
    private readonly StackPanel number = new() { Spacing = 12, Margin = new Thickness(0, 26, 0, 0) };
    private readonly MemberBox typed;
    private readonly StackPanel check = new() { Spacing = 14 };
    private readonly TextBlock digits = MemberLook.Digits("", 24, centred: false);
    private readonly TextBlock line = Look.Words("", 13, 18, Look.Orange);
    private readonly Button finish = Form.Plain(MemberWords.Done);
    private readonly DispatcherQueueTimer? asking;
    /// <summary>The newest request of the code's state, of a new code and of a typed number; null before each goes.</summary>
    private string? stateAsk, codeAsk, joinAsk;
    private bool codeAsked;
    /// <summary>The page saw a code open: an end that it shows is that code's, never the end of an Add device before it.</summary>
    private bool sawCode;
    /// <summary>The page waits for the code's letters or for an ask, with nothing to say: its state goes again.</summary>
    private bool waits;
    /// <summary>The proofs' sample shows the 4 digits of a join that it made itself (17k-add-device-check-pc.png).</summary>
    private readonly bool sample;
    /// <summary>The page left the window: it asks and ends nothing more.</summary>
    private bool ended;

    public MemberAddDevicePage(MemberContext context, Guid link, Action done)
    {
        this.context = context;
        this.link = link;
#if PROOFS
        sample = context.Members is MemberSample;
#else
        sample = false;
#endif
        (page, form) = Form.Page(MemberWords.AddDevice);

        waiting.HorizontalAlignment = HorizontalAlignment.Left;
        form.Children.Add(waiting);

        code.Children.Add(Look.Words(MemberWords.DeviceCode, brush: Look.Muted));
        var copy = Capsules.Outline(MemberWords.Copy);
        copy.VerticalAlignment = VerticalAlignment.Center;
        copy.Click += (_, _) => ClipboardText.Copy(letters.Text);
        code.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16, Children = { letters, copy } });
        form.Children.Add(code);
        // the number has its own place: an ask can outlive the letters, which end by time
        typed = new MemberBox(MemberWords.NumberPlaceholder, 220, 44, 18, centred: true) { HorizontalAlignment = HorizontalAlignment.Left };
        typed.Box.MaxLength = 16;
        typed.Box.KeyDown += (_, e) =>
        {
            if (e.Key != VirtualKey.Enter) return;
            e.Handled = true;
            Continue();
        };
        var go = Capsules.White(MemberWords.Continue);
        go.VerticalAlignment = VerticalAlignment.Center;
        go.Click += (_, _) => Continue();
        number.Children.Add(Look.Words(MemberWords.DeviceNumber, brush: Look.Muted));
        number.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { typed, go } });
        form.Children.Add(number);

        check.Children.Add(Look.Words(MemberWords.DeviceDigits, brush: Look.Muted));
        // the digits apart by their spaces, as the picture writes them ("5 7 3 1"), with no spacing of letters on top
        digits.CharacterSpacing = 0;
        check.Children.Add(digits);
        form.Children.Add(check);
        line.Margin = new Thickness(2, 12, 0, 0);
        form.Children.Add(line);
        finish.HorizontalAlignment = HorizontalAlignment.Left;
        finish.Margin = new Thickness(0, 22, 0, 0);
        finish.Click += (_, _) => done();
        form.Children.Add(finish);

        asking = DispatcherQueue.GetForCurrentThread()?.CreateTimer();
        if (asking is { } timer)
        {
            timer.Interval = AskEvery;
            timer.IsRepeating = true;
            timer.OnTick(AskAgain);
        }
        // its asks run only while the page is in the window
        page.Loaded += (_, _) =>
        {
            if (!ended) asking?.Start();
        };
        page.Unloaded += (_, _) => asking?.Stop();
        stateAsk = context.Members.DeviceState(link);
    }

    public FrameworkElement View => page;

    /// <summary>The page leaves the window: its asks stop, and a code that is still open (no 4 digits yet) ends.</summary>
    public void Detach()
    {
        if (ended) return;
        ended = true;
        asking?.Stop();
        if (context.Members.Snapshot.Links.FirstOrDefault(view => view.Id == link)?.Devices is { Code: not null, Confirm: null })
            context.Members.DeviceCodeEnd(link);
    }

    public void Show(SharedLinksSnapshot snapshot)
    {
        if (ended || snapshot.Links.FirstOrDefault(view => view.Id == link) is not { } view) return;
        var members = context.Members;
        var devices = view.Devices;
        sawCode |= devices.Code is not null;
        // no code open at the page's open: a new one, once the state's answer says so
        if (!codeAsked && devices.Code is null && stateAsk is not null && members.Answer(link, stateAsk)?.Flag("ok") == true)
        {
            codeAsked = true;
            codeAsk = members.DeviceCode(link);
        }
        // what refused this page's asks: the hub's code, or "" for an ask that could not go or got no answer
        var fault = stateAsk is null && !sample || codeAsked && codeAsk is null ? ""
                  : Refusal(codeAsk) ?? (devices.Code is null ? Refusal(stateAsk) : null);
        var joinFault = Refusal(joinAsk);
        bool confirm = devices.Confirm is not null && (sample || joinAsk is not null && members.Answer(link, joinAsk)?.Flag("ok") == true);
        bool over = !confirm && sawCode && devices.Ended is not null && devices.Code is null;
        bool stops = over || fault is not null || joinFault is "again" or "unknown" or "";
        bool open = !confirm && !stops && devices.Letters is not null;
        bool asks = !confirm && !stops && devices.Asks.Count > 0;
        waits = !confirm && !stops && devices.Asks.Count == 0;
        waiting.Visibility = waits && !open ? Visibility.Visible : Visibility.Collapsed;
        waiting.Shimmer = waiting.Visibility == Visibility.Visible && !context.ReduceMotion();
        check.Visibility = confirm ? Visibility.Visible : Visibility.Collapsed;
        digits.Text = confirm ? string.Join(" ", devices.Confirm!.ToCharArray()) : "";
        code.Visibility = open ? Visibility.Visible : Visibility.Collapsed;
        letters.Text = open ? SharedLinkTyped.ShownCode(devices.Letters!) : "";
        number.Visibility = asks ? Visibility.Visible : Visibility.Collapsed;
        var said = confirm ? null
                 : over ? MemberWords.DeviceEnded
                 : joinFault == "wrong" ? MemberWords.NumberWrong
                 : joinFault is "again" or "unknown" ? MemberWords.DeviceEnded
                 : joinFault is not null ? MemberWords.DeviceNotNow
                 : fault == "most" ? MemberWords.DeviceMost
                 : fault is not null ? MemberWords.DeviceNotNow
                 : null;
        line.Text = said ?? "";
        line.Visibility = said is null ? Visibility.Collapsed : Visibility.Visible;
        finish.Visibility = confirm || stops ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The code of a refused ask, "" for one that got no answer within its time, null for one that worked or waits.</summary>
    private string? Refusal(string? request)
    {
        if (request is null) return null;
        if (context.Members.Answer(link, request) is { } answer) return answer.Flag("ok") == true ? null : answer.Text("code") ?? "unknown";
        return context.Members.GaveUp(link, request) ? "" : null;
    }

    /// <summary>The state again, while the page waits: once the last ask has its answer, or goes no more.</summary>
    private void AskAgain()
    {
        if (ended || !waits || stateAsk is null) return;
        if (context.Members.Answer(link, stateAsk) is null && !context.Members.GaveUp(link, stateAsk)) return;
        stateAsk = context.Members.DeviceState(link) ?? stateAsk;
    }

    /// <summary>The number of the newest ask goes; a number of another form counts nothing and goes nowhere.</summary>
    private void Continue()
    {
        if (ended || context.Members.Snapshot.Links.FirstOrDefault(view => view.Id == link)?.Devices.Asks.LastOrDefault() is not { } ask ||
            SharedLinkTyped.Number(typed.Box.Text) is not { } whole)
            return;
        joinAsk = context.Members.DeviceJoin(link, ask.Ask, whole) ?? joinAsk;
        typed.Box.Text = "";
    }
}
