using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Core;
using Founderizer.Core.Members;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;

namespace Founderizer.Windows.Pages.Members;

/// <summary>**The company's page of a person who joined** (17-member-page.png; ELEMENTS.md E19 with the owner's yes to s17b,
/// and B9 10.21's rules): the company's name as the title; the person's branch, where the hub gives it (its people, and
/// its agents as small tiles); "Your chat apps", WhatsApp and Telegram only, a connected one with its handle and the bin,
/// another with Connect; "Your devices" with Add device, "This PC" and each other device with its bin; and the red "Leave
/// Costa Studio" at the end. A bin and Leave ask again in their own place, with no dialog: the bin on "This PC" ends this
/// PC only, Leave ends the person's place in the company on each device and chat app. A company that is over offers
/// Remove alone.</summary>
internal sealed class MemberCompanyPage : IMemberPage
{
    private static readonly string[] Apps = ["whatsapp", "telegram"];

    private readonly MemberContext context;
    private readonly Guid link;
    private readonly Action addDevice;
    private readonly Grid page;
    private readonly StackPanel form;
    private readonly TextBlock title;
    /// <summary>The place that asks again now: "pc", "leave", "app:&lt;app&gt;" or "device:&lt;ref&gt;"; null for none.</summary>
    private string? asking;
    /// <summary>The request of the person's devices at the page's open (<c>devices</c>), or null.</summary>
    private readonly string? devicesAsk;
    /// <summary>Each removal of another device, by its <c>ref</c>: its row goes once the hub took it.</summary>
    private readonly Dictionary<string, string> removals = new(StringComparer.Ordinal);
    private string drawn = "";

    public MemberCompanyPage(MemberContext context, Guid link, Action addDevice)
    {
        this.context = context;
        this.link = link;
        this.addDevice = addDevice;
        (page, form) = Form.Page("");
        title = (TextBlock)form.Children[0];
        devicesAsk = context.Members.ListDevices(link);
    }

    public FrameworkElement View => page;

    public void Show(SharedLinksSnapshot snapshot)
    {
        if (snapshot.Links.FirstOrDefault(one => one.Id == link) is not { } now) return;
        var shared = now.Link;
        var devices = OtherDevices(now);
        var key = string.Join("|", shared.Phase, shared.Company?.Name, shared.From, asking, now.Connect?.App, now.Connect?.Answer is null,
                              now.Connect is { } c && context.Members.GaveUp(link, c.Request), shared.Agents.Count,
                              shared.CompanyLeaveAsked is null, context.ReduceMotion(),
                              string.Join(",", devices.Select(device => device.Ref + device.Kind)),
                              string.Join(",", context.Members.Handles(link).Select(handle => handle.App + handle.Shown)));
        if (key == drawn) return;
        drawn = key;
        Draw(now, devices);
    }

    private void Draw(MemberLinkView now, IReadOnlyList<SharedDeviceAdded> devices)
    {
        var shared = now.Link;
        var company = shared.Company?.Name ?? context.Members.Words.SharedBy(shared.From ?? "");
        title.Text = company;
        while (form.Children.Count > 1) form.Children.RemoveAt(form.Children.Count - 1);
        if (shared.Phase != SharedLinkPhase.Active)
        {
            // a company that is over: its rows and its secret go from this PC with Remove
            var remove = Capsules.Outline(MemberWords.Remove);
            remove.Click += (_, _) => context.Members.Remove(link);
            form.Children.Add(remove);
            return;
        }
        if (context.Members.Branch(link) is { } branch) DrawBranch(branch);
        DrawApps(now);
        DrawDevices(devices);
        DrawLeave(company, shared.CompanyLeaveAsked is not null);
    }

    /// <summary>**The person's other devices**: the hub's list of the page's open (<c>devices</c>, a-join-wire.md section 9),
    /// with those that joined since (<c>device_added</c>), each once, this PC's own row left out, and none whose removal the
    /// hub took.</summary>
    private List<SharedDeviceAdded> OtherDevices(MemberLinkView now)
    {
        var devices = new List<SharedDeviceAdded>();
        var listed = devicesAsk is null ? null : context.Members.Answer(link, devicesAsk)?.Objects("devices");
        foreach (var one in listed ?? [])
            if (one.Flag("this") != true && SharedLinkWire.FleetId(one.Text("ref")) is { } reference && devices.All(device => device.Ref != reference))
                devices.Add(new SharedDeviceAdded(reference, one.Text("kind")));
        foreach (var added in now.Devices.Added)
            if (devices.All(device => device.Ref != added.Ref)) devices.Add(added);
        devices.RemoveAll(device => removals.TryGetValue(device.Ref, out var asked) && context.Members.Answer(link, asked)?.Flag("ok") == true);
        return devices;
    }

    /// <summary>The person's branch (17-member-page.png: "Sales"): its people, a line, and its agents as small tiles.</summary>
    private void DrawBranch(MemberBranch branch)
    {
        form.Children.Add(Form.Heading(branch.Name));
        var rows = new StackPanel();
        foreach (var person in branch.People)
        {
            if (rows.Children.Count > 0) rows.Children.Add(Form.Rule());
            rows.Children.Add(Form.Row(Lead(Tile(new SoftFoundryGlyph(SoftFoundryIconId.People, 18)), person.Name, person.Role)));
        }
        if (branch.Agents.Count > 0)
        {
            if (rows.Children.Count > 0) rows.Children.Add(Form.Rule());
            var marks = MemberLook.Marks(branch.Agents);
            var chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Padding = new Thickness(16, 12, 16, 12) };
            foreach (var agent in branch.Agents)
            {
                var glyph = Look.Glyph(marks.GetValueOrDefault(agent.Name), 18);
                glyph.VerticalAlignment = VerticalAlignment.Center;
                var name = Look.Words(agent.Title, wrap: false);
                name.VerticalAlignment = VerticalAlignment.Center;
                chips.Children.Add(new Border
                {
                    Background = Look.Brush(Look.Lifted),
                    BorderBrush = Look.CardEdge,
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(9, 5, 12, 5),
                    Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { glyph, name } },
                });
            }
            rows.Children.Add(chips);
        }
        form.Children.Add(Form.Card(rows));
        form.Children.Add(new Border { Height = 22 });
    }

    /// <summary>"Your chat apps": WhatsApp and Telegram, no Discord at the launch (B9 10.21, rule 2).</summary>
    private void DrawApps(MemberLinkView now)
    {
        form.Children.Add(Form.Heading(MemberWords.YourChatApps));
        var handles = context.Members.Handles(link);
        var rows = new StackPanel();
        foreach (var app in Apps)
        {
            if (rows.Children.Count > 0) rows.Children.Add(Form.Rule());
            var brand = Icons.Of(app == "telegram" ? ChatBrand.Telegram : ChatBrand.WhatsApp, 20);
            var name = MemberWords.AppName(app);
            if (handles.FirstOrDefault(handle => handle.App == app) is { } handle)
            {
                var place = "app:" + app;
                rows.Children.Add(Form.Row(Lead(brand, name, handle.Shown),
                    asking == place ? Confirm(MemberWords.Remove, () => context.Members.RemoveHandle(link, app)) : Bin(name, place)));
                continue;
            }
            rows.Children.Add(Form.Row(Lead(brand, name, null), ConnectSlot(now, app)));
        }
        form.Children.Add(Form.Card(rows));
        form.Children.Add(new Border { Height = 22 });
    }

    /// <summary>An app's Connect, or what its last Connect says: it goes, it did not, or it took.</summary>
    private FrameworkElement ConnectSlot(MemberLinkView now, string app)
    {
        if (now.Connect is { App: var connected } connect && connected == app)
        {
            var name = MemberWords.AppName(app);
            if (connect.Answer is null && !context.Members.GaveUp(link, connect.Request))
            {
                var moving = MemberLook.Moving(MemberWords.Connecting, 14, 20);
                moving.Shimmer = !context.ReduceMotion();
                return moving;
            }
            if (connect.Answer?.Flag("ok") == true) return Look.Words(MemberWords.OpenToFinish(name), brush: Look.Muted, wrap: false);
            // a refusal or no answer in time: its orange line, beside Connect again
            var cannot = Look.Words(MemberWords.CannotConnect(name), 13, 18, Look.Orange, wrap: false);
            cannot.VerticalAlignment = VerticalAlignment.Center;
            return new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { cannot, ConnectButton(now, app) } };
        }
        return ConnectButton(now, app);
    }

    private Button ConnectButton(MemberLinkView now, string app)
    {
        var button = Capsules.Outline(MemberWords.Connect);
        button.IsEnabled = now.Link.Agents.Count > 0;
        button.Click += (_, _) =>
        {
            if (context.Members.Snapshot.Links.FirstOrDefault(one => one.Id == link)?.Link.Agents.FirstOrDefault() is { } first)
                context.Members.Connect(link, app, first.Agent);
        };
        return button;
    }

    /// <summary>"Your devices", its heading with Add device; this PC, and each other device of the person.</summary>
    private void DrawDevices(IReadOnlyList<SharedDeviceAdded> devices)
    {
        var head = new Grid { Margin = new Thickness(0, 0, 0, 10) };
        var heading = Form.Heading(MemberWords.YourDevices);
        heading.Margin = new Thickness(2, 0, 0, 0);
        heading.VerticalAlignment = VerticalAlignment.Center;
        head.Children.Add(heading);
        var add = Capsules.Outline(MemberWords.AddDevice);
        add.HorizontalAlignment = HorizontalAlignment.Right;
        add.Click += (_, _) => addDevice();
        head.Children.Add(add);
        form.Children.Add(head);
        var rows = new StackPanel();
        rows.Children.Add(Form.Row(Lead(Tile(Icons.Of(Icons.Desktop, Look.Text, 16)), MemberWords.ThisPc, null),
            asking == "pc" ? Confirm(MemberWords.RemoveThisPc, () => context.Members.Leave(link)) : Bin(MemberWords.ThisPc, "pc")));
        foreach (var device in devices)
        {
            rows.Children.Add(Form.Rule());
            var place = "device:" + device.Ref;
            var name = MemberWords.DeviceName(device.Kind);
            rows.Children.Add(Form.Row(Lead(Tile(Icons.Of(Icons.Desktop, Look.Text, 16)), name, null),
                asking == place ? Confirm(MemberWords.Remove, () =>
                {
                    if (context.Members.DeviceRemove(link, device.Ref) is { } asked) removals[device.Ref] = asked;
                }) : Bin(name, place)));
        }
        form.Children.Add(Form.Card(rows));
    }

    /// <summary>The red Leave at the end, 22 under the last card; pressed, it asks again in its place. While its Leave
    /// goes, it says so and takes no second press.</summary>
    private void DrawLeave(string company, bool leaving)
    {
        if (leaving || asking != "leave")
        {
            var leave = Capsules.Danger(leaving ? MemberWords.Leaving : MemberWords.LeaveCompany(company));
            leave.Margin = new Thickness(0, 22, 0, 24);
            leave.IsEnabled = !leaving;
            leave.Click += (_, _) => Ask("leave");
            form.Children.Add(leave);
            return;
        }
        var ask = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Margin = new Thickness(0, 22, 0, 24) };
        var words = Look.Words(MemberWords.LeaveAsk(company), wrap: false);
        words.VerticalAlignment = VerticalAlignment.Center;
        ask.Children.Add(words);
        ask.Children.Add(Confirm(MemberWords.Leave, () => context.Members.LeaveCompany(link)));
        form.Children.Add(ask);
    }

    /// <summary>A row's mark and words: the name, and a muted line under it where there is one.</summary>
    private static StackPanel Lead(FrameworkElement mark, string name, string? under)
    {
        mark.VerticalAlignment = VerticalAlignment.Center;
        var words = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Padding = new Thickness(0, under is null ? 0 : 10, 0, under is null ? 0 : 10) };
        words.Children.Add(Look.Words(name, wrap: false));
        if (under is not null) words.Children.Add(Look.Words(under, 13, 18, Look.Muted, wrap: false));
        return new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, MinHeight = 44, Children = { mark, words } };
    }

    /// <summary>A mark on its small tile (17-member-page.png: the person and the device).</summary>
    private static Border Tile(FrameworkElement mark)
    {
        mark.HorizontalAlignment = HorizontalAlignment.Center;
        mark.VerticalAlignment = VerticalAlignment.Center;
        return new Border
        {
            Width = 28,
            Height = 28,
            CornerRadius = new CornerRadius(8),
            Background = Look.Brush(Look.CardFill),
            BorderBrush = Look.CardEdge,
            BorderThickness = new Thickness(1),
            Child = mark,
        };
    }

    /// <summary>The bin of a row: Soft Foundry's Delete, lit under the pointer; pressed, the row asks again.</summary>
    private Button Bin(string name, string place)
    {
        var mark = new SoftFoundryGlyph(SoftFoundryIconId.Delete, 18);
        var bin = new Button
        {
            Width = 32,
            Height = 32,
            Style = (Style)Application.Current.Resources["QuietButtonStyle"],
            Content = mark,
        };
        mark.Follow(bin, lightsOnHover: true);
        AutomationProperties.SetName(bin, MemberWords.Remove + " " + name);
        ToolTipService.SetToolTip(bin, MemberWords.Remove);
        bin.Click += (_, _) => Ask(place);
        return bin;
    }

    /// <summary>The red action that asked, with Cancel beside it, in the place where it was pressed.</summary>
    private StackPanel Confirm(string words, Action act)
    {
        var yes = Capsules.Danger(words);
        yes.Click += (_, _) =>
        {
            asking = null;
            act();
            Redraw();
        };
        var no = Capsules.Outline(MemberWords.Cancel);
        no.Click += (_, _) => Ask(null);
        return new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { yes, no } };
    }

    private void Ask(string? place)
    {
        asking = place;
        Redraw();
    }

    private void Redraw()
    {
        drawn = "";
        Show(context.Members.Snapshot);
    }
}
