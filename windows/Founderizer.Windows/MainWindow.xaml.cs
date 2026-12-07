using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.Linq;
using Founderizer.Core;
using Founderizer.Setup.Agents;
using Founderizer.Setup.FirstRun;
using Founderizer.Windows.Fleet;
using Founderizer.Windows.Marks;
using Founderizer.Windows.Navigation;
using Founderizer.Windows.Pages;
using Founderizer.Windows.Pages.Agents.Setup;
using Founderizer.Windows.Pages.FirstRun;
using Founderizer.Windows.Pages.Members;
using Microsoft.UI;
using Microsoft.UI.Input;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using Windows.UI.ViewManagement;
using Page = Founderizer.Core.Page;

namespace Founderizer.Windows;

/// <summary>The window: the frame of the approved pictures, the pane as the library's Screens.Pane gives it, and the
/// content area, where the page of the history opens (a chat, Needs you, the board or a task). It draws; every rule,
/// word and order is the library's.</summary>
public sealed partial class MainWindow : Window
{
    /// <summary>**The window's life**, one closed value in place of the flags <c>searching</c>, <c>homeChosen</c> and
    /// <c>closed</c>: the search of this PC's Tailscale before the first page, the first page not settled yet, settled,
    /// and closed, after which nothing draws.</summary>
    private enum Phase
    {
        /// <summary>**The window waits for the search of this PC's Tailscale before its first page** (plan 5.1): a window
        /// that has the welcome page and no hub draws no page while the search looks, else a new owner would see Add this
        /// PC for a moment before the welcome page.</summary>
        Searching,

        /// <summary>The first page is not settled: no page was asked for, no reading chose it, and he went to none.</summary>
        Choosing,

        /// <summary>The first page is settled: it was asked for, a reading chose it, or he went to a page.</summary>
        Chosen,

        /// <summary>The window closed (PC piece E1): it draws nothing more.</summary>
        Closed,
    }

    /// <summary>**What the content area shows**, one closed value in place of <c>page</c>, <c>band</c>, <c>bar</c>,
    /// <c>waitingPage</c> and <c>fills</c>, so that a page, its line and whether it fills the window always agree.</summary>
    private abstract record Showing
    {
        private Showing() { }

        /// <summary>The first run fills the window (set 8: no pane, no Back, Forward or Search).</summary>
        public virtual bool Fills => false;

        /// <summary>Nothing yet (before the first page): step 1's frame.</summary>
        public sealed record Nothing : Showing;

        /// <summary>The empty canvas while the search of this PC's Tailscale looks.</summary>
        public sealed record Search : Showing
        {
            public override bool Fills => true;
        }

        /// <summary>The first run's frame, or its empty canvas where the PC can be no owner's computer.</summary>
        public sealed record FirstRun(FirstRunHost? Host) : Showing
        {
            public override bool Fills => true;
        }

        /// <summary>The setup of the manager (filling the window at its first setup) or of another agent, with the window's
        /// line over it.</summary>
        public sealed record Setup(SetupView View, bool FillsWindow) : Showing
        {
            public override bool Fills => FillsWindow;
        }

        /// <summary>The first read runs: the pages of the fleet wait, and the content area is empty (the Mac's waitingPage).</summary>
        public sealed record Waiting : Showing;

        /// <summary>A page of the fleet (or none for a page of a later slice), its line and its request line.</summary>
        public sealed record Fleet(IPageView? Page, LineBand Band, PendingBarView Bar) : Showing;

        /// <summary>The member's side (design 4w): its join fills the window, its window has the companies' pane.</summary>
        public sealed record Member(MemberMode Mode) : Showing
        {
            public override bool Fills => Mode.Fills;
        }
    }

    /// <summary>The setup's page with the window's line over it (the read of U3, fault 3): made with the page, so that the
    /// page keeps its one place in the window's tree while it comes and goes.</summary>
    private sealed record SetupView(ManagerSetupPage Page, Grid Frame, LineBand Band);

    private readonly IFleetSource source;
    /// <summary>**The member's companies of this PC** (Founderizer for Teams, design 4w): the window owns them, and ends
    /// them at its close.</summary>
    private readonly IMemberSource members = MemberSources.Open();
    /// <summary>The member's side while it shows, else null.</summary>
    private MemberMode? memberMode;
    private readonly Action<Founderizer.Core.Members.SharedLinksSnapshot> membersChanged;
    private readonly PageServices services;
    private readonly History history;
    private readonly ObservableCollection<AgentRowView> rows = new();
    private readonly UISettings settings = new();
    private StoreState state;
    private PaneModel pane = new();
    private Phase phase;
    private Showing shown = new Showing.Nothing();
    /// <summary>Ages that move with the clock alone ("25 min ago") raise no change of the store: while the window is
    /// in front, the pane and the open page are drawn again every 30 seconds, and only what changed is drawn.</summary>
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? clock;
    /// <summary>The page that the content area shows now, or null for a page of a later slice.</summary>
    private IPageView? page => (shown as Showing.Fleet)?.Page;
    /// <summary>The line over the page that shows now (the page's own, the window's over a page with no panel, or the
    /// window's over a setup).</summary>
    private LineBand? band => shown switch
    {
        Showing.Fleet fleet => fleet.Band,
        Showing.Setup setup => setup.View.Band,
        _ => null,
    };
    /// <summary>The request line of a write that waits (the page's own over its composer, or the window's at its foot).</summary>
    private PendingBarView? bar => (shown as Showing.Fleet)?.Bar;
    /// <summary>The first run fills the window (set 8: no pane, no Back, Forward or Search).</summary>
    private bool fills => shown.Fills;
    private bool closed => phase == Phase.Closed;
    /// <summary>The first read runs: the pane's line waits a second before it shows (the screens' timing).</summary>
    private Microsoft.UI.Dispatching.DispatcherQueueTimer? readingTimer;
    /// <summary>The search card over the whole window (Ctrl+K and the magnifier).</summary>
    private readonly SearchCard search;
    /// <summary>**The badge of his held answer at the foot of the pane** (the Mac's AnswerBadge in the sidebar; his F22-1
    /// (a) of 23 November 2026): on every page but the one where he gave it (PaneModel.Badge), 12 in from the pane's
    /// edges, as wide as its words; its room under the line grows with it over 0.18 s and goes with it over 0.12 s.</summary>
    private readonly AnswerBadgeView paneBadge = new() { HorizontalAlignment = HorizontalAlignment.Left };
    private Microsoft.UI.Xaml.Media.Animation.Storyboard? paneBadgeMove;
    private readonly WindowsNotices notices;
    private TaskbarCount? taskbar;
    /// <summary>The request that Needs you brings to hand when it opens from a task's orange line: held only until the
    /// Needs page that takes it is made, and dropped when the window goes to another page first.</summary>
    private long? needToOpen;
    private FirstRunHost? firstRun;
    /// <summary>The first run's store that the window's frame showed, with its hand-over's handler: the handler leaves it at
    /// the close (the store source disposes it).</summary>
    private SetupStore? firstRunStore;
    private EventHandler<SetupState>? firstRunChanged;
    private TailscaleSetup? tailscaleSetup;
    private SetupView? setupView;
    private readonly EventHandler<FleetChange> storeChanged;
    private readonly global::Windows.Foundation.TypedEventHandler<UISettings, UISettingsAnimationsEnabledChangedEventArgs> animationsChanged;
    private readonly Action widthsChanged;
    /// <summary>The Soft Foundry icons of the pane's rows, lit while their page shows (<see cref="ShowPane"/>).</summary>
    private readonly SoftFoundryGlyph needsMark, tasksMark, settingsMark;

    /// <param name="beginExit">The app's exit begins (the UI thread's context and the queue's wrapper): the window's first
    /// Closed handler calls it.</param>
    /// <param name="disposeFailed">The line of a throw out of the store's dispose at the close (CrashReports.Dropped).</param>
    public MainWindow(IFleetSource source, Page? asked, Action beginExit, Action<Exception> disposeFailed)
    {
        this.source = source;
        state = source.State;
        // **The window's first Closed handler starts the app's exit** (PC piece E1b), before any other handler of the close
        // runs and before one of them can pump the queue (notices' Unregister is a COM call): from here, a continuation or
        // a callback that throws is dropped with its line, and is no crash. The handler is synchronous: the store's dispose
        // gives its throw as a task that is faulted at once (DisposeEnd.Ended writes its line before the close goes on),
        // and a throw of the call itself (another source's) is its line here.
        Closed += (_, _) =>
        {
            phase = Phase.Closed;
            beginExit();
            // the one copy ends: a later start waits for its end (OneCopyGate), before a handler of the close pumps
            OneCopyGate.Leave();
            System.Threading.Tasks.ValueTask ending;
            try
            {
                ending = source.DisposeAsync();
            }
            catch (Exception e)
            {
                disposeFailed(e);
                return;
            }
            _ = DisposeEnd.Ended(ending, disposeFailed);
        };
        services = new PageServices(source, Go, OpenNeed, () => WinRT.Interop.WindowNative.GetWindowHandle(this));
        InitializeComponent();
        // the search card is made before anything draws: the title bar's regions read whether it is open
        search = new SearchCard(() => state, Go, () =>
        {
            Passthrough();
            PageHost.Focus(FocusState.Programmatic);
        });
        PaneBadgeRoom.Child = paneBadge;
        paneBadge.Undone += badge => UndoHeld(badge.Need);
        // nothing of the badge draws over the line or Settings while its room grows or goes
        PaneBadgeRoom.SizeChanged += (_, e) => PaneBadgeRoom.Clip = new Microsoft.UI.Xaml.Media.RectangleGeometry
        {
            Rect = new global::Windows.Foundation.Rect(0, 0, e.NewSize.Width, e.NewSize.Height),
        };
        NeedsIcon.Content = needsMark = Mark(NeedsButton, SoftFoundryIconId.Needs, pane: true);
        TasksIcon.Content = tasksMark = Mark(TasksButton, SoftFoundryIconId.Tasks, pane: true);
        SettingsIcon.Content = settingsMark = Mark(SettingsButton, SoftFoundryIconId.Settings, pane: true);
        BackButton.Content = Mark(BackButton, SoftFoundryIconId.Back, pane: false);
        ForwardButton.Content = Mark(ForwardButton, SoftFoundryIconId.Back, pane: false, mirrored: true);
        SearchButton.Content = Mark(SearchButton, SoftFoundryIconId.Search, pane: false);
        AgentRows.ItemsSource = rows;

        // The title bar is the window's own (W1, W2): tall, as it carries Back, with Windows' caption buttons in the
        // page's colours. The window opens at 1440 x 900 in the middle of its screen, or over a small one (OpenPlace).
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);
        var bar = AppWindow.TitleBar;
        bar.PreferredHeightOption = TitleBarHeightOption.Tall;
        bar.ButtonBackgroundColor = Colors.Transparent;
        bar.ButtonInactiveBackgroundColor = Colors.Transparent;
        bar.ButtonForegroundColor = Color.FromArgb(255, 0xE6, 0xE6, 0xE6);
        bar.ButtonInactiveForegroundColor = Color.FromArgb(255, 0x99, 0x99, 0x99);
        bar.ButtonHoverBackgroundColor = Color.FromArgb(0x0F, 255, 255, 255);
        bar.ButtonHoverForegroundColor = Color.FromArgb(255, 0xE6, 0xE6, 0xE6);
        bar.ButtonPressedBackgroundColor = Color.FromArgb(0x0A, 255, 255, 255);
        bar.ButtonPressedForegroundColor = Color.FromArgb(255, 0xE6, 0xE6, 0xE6);
        ShowIcon();
        OpenPlace();
        // The least window (picture 11, the Mac's 960 by 560), in the screen's own pixels at the window's scale; the
        // pane and the panel give up width before the chat below 1440.
        Root.Loaded += (_, _) =>
        {
            LeastSize();
            Content.XamlRoot.Changed += (_, _) => LeastSize();
        };
        Root.SizeChanged += (_, e) => Widths.For(e.NewSize.Width);
        // Widths is static: its handler leaves it at the close
        widthsChanged = () =>
        {
            if (closed) return;
            PaneColumn.Width = new GridLength(fills ? 0 : Widths.Pane);
            Canvas.SetLeft(SearchButton, Widths.Pane - 48);
            Passthrough();
        };
        Widths.Changed += widthsChanged;
        TitleBar.SizeChanged += (_, _) => Passthrough();
        TitleBar.Loaded += (_, _) => Passthrough();

        // The page it opens on: the one asked for (-openPage), else the library's first page (FleetStore.home).
        phase = asked is null && Searching(state) ? Phase.Searching
              : asked is not null || state.Fleet is not null ? Phase.Chosen
              : Phase.Choosing;
        history = new History(asked ?? Screens.FirstPage(state));
        history.Changed += ShowPage;
        // **A member's PC opens on its companies** (design 4w, section 0, point 6): a PC that is no fleet's own, with a company
        // that let it in, checks it or waits for it, or a Leave's notice that it has not shown, before the welcome page and
        // Add this PC. A hub that the search found on the company's tailnet does not make the PC a fleet's own.
        var opening = MemberSources.Opening(members);
        var companies = members.Snapshot;
        if (asked is null && !MemberSources.IsEnrolledOwner(state) && (companies.HasMemberLinks || companies.LeftAlone.Count > 0 || opening is not null))
            memberMode = MemberModeAt(opening);
        membersChanged = _ => DispatcherQueue.Enqueue(() =>
        {
            if (!closed) memberMode?.Show();
        });
        members.Changed += membersChanged;
        ShowPane();
        ShowPage();
        // **A window that closed draws nothing more** (PC piece E1): the store's dispose ends its reads, and their last
        // change comes after the close. A throw in a callback of the queue ends the app with a stowed exception (0xC000027B)
        // and a crash report, and a closed window's parts can throw (Azure lane 2, 28 November 2026).
        storeChanged = (_, change) => DispatcherQueue.Enqueue(() =>
        {
            if (!closed) Apply(change.State, change.ArrivedTicks);
        });
        source.Changed += storeChanged;
        animationsChanged = (_, _) => DispatcherQueue.Enqueue(() =>
        {
            if (closed) return;
            ShowPane();
            page?.Show(state, DateTimeOffset.UtcNow, !settings.AnimationsEnabled);
            memberMode?.Show();
        });
        settings.AnimationsEnabledChanged += animationsChanged;

        // The store reads only while the window is in front (StoreSettings): shown and not minimized. A window that
        // closed is asked nothing more: its Visible throws (0x800710DD), and the app would end with a crash report.
        VisibilityChanged += (_, _) => Front();
        AppWindow.OnChanged(e =>
        {
            if (closed) return;
            if (e.DidPresenterChange) Front();
            if (e.DidSizeChange || e.DidPresenterChange) LeastSize();
        });
        Front();

        // Back and Forward from the keyboard and the mouse's side buttons, as Windows' apps take them. WinUI would show
        // the keys in a tooltip wherever the pointer rests over the window ("Alt+Left"): no picture has that tooltip.
        Root.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Hidden;
        notices = new WindowsNotices(source, DispatcherQueue, () => state, OpenNotice);
        notices.Register();
        Root.Loaded += async (_, _) =>
        {
            taskbar = new TaskbarCount(WinRT.Interop.WindowNative.GetWindowHandle(this), CountBadge, words => CountWords.Text = words);
            _ = taskbar.Show(Screens.TaskbarCount(state), Screens.TaskbarWords(state));
            if (await WindowsNotices.MarkFile(TitleMark, AppFolders.Root) is { } mark) notices.Header(mark);
        };
        Closed += (_, _) => Teardown(disposeFailed);
        Grid.SetRowSpan(search, 2);
        Grid.SetColumnSpan(search, 2);
        Root.Children.Add(search);
        // Ctrl+K on the Search button: Windows writes the key's own name in its tooltip, beside the library's word.
        var ctrlK = new KeyboardAccelerator { Key = VirtualKey.K, Modifiers = VirtualKeyModifiers.Control };
        ctrlK.Invoked += (_, e) => { OpenSearch(); e.Handled = true; };
        SearchButton.KeyboardAccelerators.Add(ctrlK);
        SearchButton.KeyboardAcceleratorPlacementMode = KeyboardAcceleratorPlacementMode.Auto;
        ToolTipService.SetToolTip(SearchButton, new SearchModel().Placeholder);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(SearchButton, new SearchModel().Placeholder);
        // **Ctrl+Z takes his held answer back** (the Mac's Edit › Undo of AnswerBadge, on every page): only where the focus
        // is in no text box, which keeps its own Undo of what he typed there. No element shows it.
        var undoHeld = new KeyboardAccelerator { Key = VirtualKey.Z, Modifiers = VirtualKeyModifiers.Control };
        undoHeld.Invoked += (_, e) =>
        {
            if (Content?.XamlRoot is not { } root || FocusManager.GetFocusedElement(root) is TextBox or RichEditBox or PasswordBox) return;
            e.Handled = UndoHeld();
        };
        Root.KeyboardAccelerators.Add(undoHeld);
        Root.KeyboardAccelerators.Add(Accelerator(VirtualKey.Left, (_, e) => { GoBack(); e.Handled = true; }));
        Root.KeyboardAccelerators.Add(Accelerator(VirtualKey.Right, (_, e) => { GoForward(); e.Handled = true; }));
        Root.PointerPressed += (_, e) =>
        {
            var point = e.GetCurrentPoint(Root).Properties;
            if (point.IsXButton1Pressed) GoBack();
            else if (point.IsXButton2Pressed) GoForward();
        };

        Readings.FirstFrame();
        Readings.BlockTheUiThread(DispatcherQueue);
    }

    /// <summary>**What the window started ends at its close** (after the first Closed handler began the app's exit): the
    /// clock and the reading's timer stop, the pane badge's motion stops, each handler on a longer-lived object (the
    /// store, Windows' settings, the static widths, the first run's store) leaves it, and the page, the setup's page, the
    /// first run's frame, Tailscale's setup, the notices and the taskbar's count end. A throw of one is a dropped line (CrashReports.Dropped) and skips none of
    /// the others.</summary>
    private void Teardown(Action<Exception> dropped)
    {
        void End(Action step)
        {
            try
            {
                step();
            }
            catch (Exception e)
            {
                dropped(e);
            }
        }
        End(() => clock?.Stop());
        End(() => readingTimer?.Stop());
        End(() => paneBadgeMove?.Stop());
        End(() => source.Changed -= storeChanged);
        End(() => settings.AnimationsEnabledChanged -= animationsChanged);
        End(() => Widths.Changed -= widthsChanged);
        End(() => page?.Detach());
        End(() => setupView?.Page.Close());
        End(() => firstRun?.Close());
        // the store owns the first run and lets it go at its own dispose (StoreSource.DisposeSetups)
        End(() =>
        {
            if (firstRunStore is { } store && firstRunChanged is not null) store.Changed -= firstRunChanged;
        });
        End(() => tailscaleSetup?.Dispose());
        End(() => notices.Stop());
        End(() => taskbar?.Dispose());
        End(() => members.Changed -= membersChanged);
        End(() => memberMode?.Detach());
        End(() => _ = DisposeEnd.Ended(members.DisposeAsync(), dropped));
        needToOpen = null;
    }

    private void Front()
    {
        if (closed) return;
        bool minimized = AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized };
        bool front = Visible && !minimized;
        source.SetFront(front);
        if (clock is null)
        {
            clock = DispatcherQueue.CreateTimer();
            clock.Interval = TimeSpan.FromSeconds(30);
            clock.IsRepeating = true;
            clock.OnTick(() =>
            {
                if (closed) return;
                ShowPane();
                ShowLine();
                page?.Show(state, DateTimeOffset.UtcNow, !settings.AnimationsEnabled);
                // the member's pane writes its rows' times again ("10:40" becomes yesterday's day)
                memberMode?.Show();
            });
        }
        if (front) clock.Start();
        else clock.Stop();
    }

    private static KeyboardAccelerator Accelerator(VirtualKey key,
        global::Windows.Foundation.TypedEventHandler<KeyboardAccelerator, KeyboardAcceleratorInvokedEventArgs> invoked)
    {
        var accelerator = new KeyboardAccelerator { Key = key, Modifiers = VirtualKeyModifiers.Menu };
        accelerator.Invoked += invoked;
        return accelerator;
    }

    /// <summary>**Where the window opens** (Fleet/WindowPlace.cs), at each start as on the Mac, which keeps no place: 1440 x
    /// 900 effective pixels in the middle of the work area of the screen that Windows opens it on, or the whole screen when
    /// that work area is 1440 x 900 or smaller.</summary>
    private void OpenPlace()
    {
        if (AppWindow.Presenter is not OverlappedPresenter presenter) return;
        var area = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
        var scale = GetDpiForWindow(WinRT.Interop.WindowNative.GetWindowHandle(this)) / 96.0;
        var frame = (Math.Max(0, AppWindow.Size.Width - AppWindow.ClientSize.Width), Math.Max(0, AppWindow.Size.Height - AppWindow.ClientSize.Height));
        var opening = WindowPlace.First(new WindowPlace.Screen(new WindowPlace.Box(area.X, area.Y, area.Width, area.Height), scale > 0 ? scale : 1), frame);
        if (opening.Outer is { } box) AppWindow.MoveAndResize(new RectInt32(box.X, box.Y, box.Width, box.Height));
        if (opening.Maximized) presenter.Maximize();
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern uint GetDpiForWindow(IntPtr window);

    /// <summary>**The window's icon**, which the taskbar and Alt+Tab show: the program's own
    /// (Founderizer.Windows/Brand.props), from its file beside Founderizer.App.exe, where Windows picks each size that
    /// it draws. With no such file, or one that Windows cannot read, the window keeps the icon that Windows takes from
    /// the program, and nothing stops.</summary>
    private void ShowIcon()
    {
        var icon = System.IO.Path.Combine(AppContext.BaseDirectory, "Founderizer.ico");
        if (!System.IO.File.Exists(icon)) return;
        try
        {
            AppWindow.SetIcon(icon);
        }
        catch (Exception e) when (e is System.Runtime.InteropServices.COMException or ArgumentException or System.IO.IOException)
        {
        }
    }

    /// <summary>Windows keeps the window's outer frame at its least size, and the frame is a little larger than the
    /// window's content (its edges for resizing): the least size takes the frame's own part, read while the window is
    /// not maximized.</summary>
    private (int Width, int Height) frame = (0, 0);

    /// <summary>The least size is being set: a set raises AppWindow.Changed at once, inside it.</summary>
    private bool settingLeast;

    /// <summary>A call came inside the set: the least size is read once more after the set, for a set that moved the
    /// window to a screen of another scale.</summary>
    private bool leastAgain;

    /// <summary>**The window's least size**, set again only when it changes, and never from inside its own set: each
    /// set of a preferred minimum raises AppWindow.Changed with a change of size inside the set, and that event calls
    /// this again. After a change of the screen's scale to 150 % under a maximized window (28 November 2026, lane 2),
    /// each set raised the next one, and the window stopped answering, with its UI thread busy in that chain. A call
    /// inside the set is kept, and done once after it: the equal values then end the chain.</summary>
    private void LeastSize()
    {
        if (closed) return;
        if (settingLeast)
        {
            leastAgain = true;
            return;
        }
        if (AppWindow.Presenter is not OverlappedPresenter presenter || Content?.XamlRoot is not { } root) return;
        if (presenter.State == OverlappedPresenterState.Restored)
            frame = (Math.Max(0, AppWindow.Size.Width - AppWindow.ClientSize.Width), Math.Max(0, AppWindow.Size.Height - AppWindow.ClientSize.Height));
        int width = (int)Math.Ceiling(Widths.LeastWidth * root.RasterizationScale) + frame.Width;
        int height = (int)Math.Ceiling(Widths.LeastHeight * root.RasterizationScale) + frame.Height;
        if (presenter.PreferredMinimumWidth == width && presenter.PreferredMinimumHeight == height) return;
        settingLeast = true;
        try
        {
            presenter.PreferredMinimumWidth = width;
            presenter.PreferredMinimumHeight = height;
        }
        finally
        {
            settingLeast = false;
        }
        if (leastAgain)
        {
            leastAgain = false;
            LeastSize();
        }
    }

    /// <summary>The buttons in the title bar take the pointer; the rest of it moves the window. While the search card is
    /// open, the whole title bar takes the pointer and none of it drags (a press on the dim closes the card), also when the
    /// pane or the clock draws again under the card.</summary>
    private void Passthrough()
    {
        if (closed || Content?.XamlRoot is not { } root) return;
        double scale = root.RasterizationScale;
        var rects = new List<RectInt32>();
        if (search.IsOpen)
        {
            rects.Add(new RectInt32(0, 0, (int)Math.Round(TitleBar.ActualWidth * scale), (int)Math.Round(TitleBar.ActualHeight * scale)));
            InputNonClientPointerSource.GetForWindowId(AppWindow.Id).SetRegionRects(NonClientRegionKind.Passthrough, rects.ToArray());
            return;
        }
        foreach (var button in new FrameworkElement[] { BackButton, ForwardButton, SearchButton })
        {
            if (button.Visibility != Visibility.Visible || button.ActualWidth <= 0) continue;
            var at = button.TransformToVisual(null).TransformPoint(new global::Windows.Foundation.Point(0, 0));
            rects.Add(new RectInt32((int)Math.Round(at.X * scale), (int)Math.Round(at.Y * scale),
                (int)Math.Round(button.ActualWidth * scale), (int)Math.Round(button.ActualHeight * scale)));
        }
        InputNonClientPointerSource.GetForWindowId(AppWindow.Id).SetRegionRects(NonClientRegionKind.Passthrough, rects.ToArray());
    }

    /// <summary>A new state of the store: once a reading can choose it, the first page; pages of agents that left go;
    /// then the pane draws what changed.</summary>
    private void Apply(StoreState next, long arrived)
    {
        // A change can come after a newer one (StoreSource's own change of an agent's setup comes from another thread,
        // piece U6a): the window keeps the newer state, and still looks again at what the change is about.
        if (next.Version < state.Version) next = state;
        var before = state;
        state = next;
        // The member's side keeps the window (design 4w): the owner's first page follows the store when the person leaves it.
        if (memberMode is null)
        {
            var at = history.Current;
            bool searched = phase == Phase.Searching;
            FollowFirstPage(before, next);
            // the search's end draws the first page also where the history already stands on it
            if (searched && phase != Phase.Searching && history.Current == at) ShowPage();
        }
        // A manager that its own setup renamed on this run: its pages go to its new name before an agent's page that is
        // gone leaves (the Mac's FleetStore.notePlacing with renamedManager).
        if ((source as StoreSource)?.TakeRename(next) is { } rename) history.Rename(rename.Was, rename.Now);
        if (next.Fleet is { } fleet)
        {
            var names = fleet.Agents.Select(a => a.Name).ToHashSet();
            history.Forget(p => p.Kind == PageKind.Chat && !names.Contains(p.Agent!));
            if (history.Current.Kind == PageKind.Chat && !names.Contains(history.Current.Agent!)) history.Go(Page.Tasks);
        }
        var was = pane;
        ShowPane();
        search.Show();
        notices.Prune(next);
        if (taskbar is not null) _ = taskbar.Show(Screens.TaskbarCount(next), Screens.TaskbarWords(next));
        // the member's side draws its own pages
        if (memberMode is null)
        {
            if (WaitingMoved(next)) ShowPage();
            // The manager's first setup comes with the reading that says that this PC owns its hub, and goes when it ends.
            else if (SetupMoved()) ShowPage();
        }
        ShowLine();
        page?.Show(next, DateTimeOffset.UtcNow, !settings.AnimationsEnabled);
        var now = pane;
        Readings.ChangeShown(arrived, () => Shown(was, now));
    }

    /// <summary>**The owner's first page follows the store** (plan 5.1; the Mac's FleetStore.chooseHome): the search's end
    /// opens the first page (the welcome page, or Add this PC for a hub on this PC's network); a hub that appears while the
    /// welcome page shows and no press was made opens Add this PC; a PC that took its key and read its fleet leaves Add this
    /// PC; the first reading of a fleet chooses its first page. Each move starts the history, with no way back.</summary>
    private void FollowFirstPage(StoreState before, StoreState next)
    {
        if (phase == Phase.Searching && !Searching(next))
        {
            phase = Phase.Chosen;
            history.Start(Screens.FirstPage(next));
        }
        if (history.Current.Kind == PageKind.Welcome && !next.HasNoHub &&
            (source as StoreSource)?.FirstRun() is not { State.Page: not SetupPage.Welcome })
            history.Start(Screens.FirstPage(next));
        // as the iPhone's EnrollPage closes: the launch's first page, with no way back to the code
        if (history.Current.Kind == PageKind.AddThisPc && next.Key == KeyState.InHand && next.Fleet is not null &&
            (before.Key != KeyState.InHand || before.Fleet is null))
        {
            Choose();
            history.Start(Screens.FirstPage(next));
        }
        if (phase == Phase.Choosing && next.Fleet is not null)
        {
            phase = Phase.Chosen;
            history.Start(Screens.FirstPage(next));
        }
    }

    /// <summary>For the timing log: what the pane shows differently after a change.</summary>
    private static string Shown(PaneModel was, PaneModel now)
    {
        var parts = new List<string>();
        if (was.ShowsNeeds != now.ShowsNeeds || was.NeedsCount != now.NeedsCount) parts.Add($"needs {now.NeedsCount}");
        var rows = RowDiff.Of(was.Agents, now.Agents, row => row.Name);
        parts.AddRange(rows.Added.Concat(rows.Changed).Select(name => "row " + name));
        return parts.Count == 0 ? "nothing new" : string.Join(", ", parts);
    }

    /// <summary>The pane as the library's model gives it: Needs you and its count, Tasks, the agents' rows (each row
    /// changed only where it changed), Settings, the selection, and Search.</summary>
    private void ShowPane()
    {
        var next = Screens.Pane(state, history.Current, DateTimeOffset.UtcNow, ScreenContext.Local, reduceMotion: !settings.AnimationsEnabled);
        NeedsButton.Visibility = next.ShowsNeeds ? Visibility.Visible : Visibility.Collapsed;
        if (fills || memberMode is not null) next = next with { ShowsSearch = false };
        var badge = Navigation.PaneMarks.NeedsBadge(next);
        NeedsCount.Text = badge ?? "";
        NeedsPill.Visibility = badge is null ? Visibility.Collapsed : Visibility.Visible;
        SearchButton.Visibility = next.ShowsSearch ? Visibility.Visible : Visibility.Collapsed;
        Show(NeedsFill, NeedsBar, needsMark, next.NeedsSelected);
        Show(TasksFill, TasksBar, tasksMark, next.TasksSelected);
        Show(SettingsFill, SettingsBar, settingsMark, next.SettingsSelected);

        var changes = RowDiff.Of(pane.Agents, next.Agents, row => row.Key);
        if (!changes.None || rows.Count != next.Agents.Count)
        {
            for (int i = 0; i < next.Agents.Count; i++)
            {
                var row = next.Agents[i];
                int at = IndexOf(row.Name, i);
                if (at < 0) rows.Insert(i, new AgentRowView(row.Name));
                else if (at != i) rows.Move(at, i);
                rows[i].Show(row);
            }
            while (rows.Count > next.Agents.Count) rows.RemoveAt(rows.Count - 1);
        }
        pane = next;
        ShowReading(next.Reading);
        ShowPaneBadge(next.Badge);
        Passthrough();
    }

    /// <summary>The pane's badge comes, changes its words or goes, and its room under the line with it (the Mac's
    /// sidebar line moves with the badge: FleetMotion.sent, cardOut).</summary>
    private void ShowPaneBadge(AnswerBadgeModel? badge)
    {
        bool reduce = !settings.AnimationsEnabled;
        bool was = paneBadge.Shows;
        paneBadge.MaxWidth = Math.Max(Widths.Pane - 24, 0);
        paneBadge.Show(badge, reduce);
        if (was == (badge is not null)) return;
        // the room: 8 under the line and the capsule's 28; Settings keeps its own 6 over it
        double to = badge is null ? 0 : 8 + AnswerBadgeView.CapsuleHeight;
        double from = PaneBadgeRoom.Height;
        paneBadgeMove?.Stop();
        PaneBadgeRoom.Height = to;
        if (reduce || from == to) return;
        var part = new Microsoft.UI.Xaml.Media.Animation.DoubleAnimation
        {
            From = from,
            To = to,
            Duration = TimeSpan.FromSeconds(badge is null ? 0.12 : 0.18),
            EasingFunction = new Microsoft.UI.Xaml.Media.Animation.CubicEase { EasingMode = Microsoft.UI.Xaml.Media.Animation.EasingMode.EaseOut },
            EnableDependentAnimation = true,
        };
        Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTarget(part, PaneBadgeRoom);
        Microsoft.UI.Xaml.Media.Animation.Storyboard.SetTargetProperty(part, "Height");
        paneBadgeMove = new Microsoft.UI.Xaml.Media.Animation.Storyboard();
        paneBadgeMove.Children.Add(part);
        paneBadgeMove.Begin();
    }

    /// <summary>**Undo of his held answer from the pane's badge or Ctrl+Z** (the Mac's AnswerBadge.undo): it goes nowhere,
    /// and the card comes back where he gave it, from any page: Needs you with the request at hand, or the agent's chat
    /// with its card in view. The page opens after the store's change of the Undo is drawn, so that it draws the card
    /// open. False where no answer waits. From the badge (<paramref name="need"/>): only the answer that the badge names,
    /// not one that came after it while the badge still shows the one before.</summary>
    private bool UndoHeld(long? need = null)
    {
        if (need is { } shown && source.State.HeldOnAPage()?.Need != shown) return false;
        if (source.UndoOnAPage() is not { Place: { } place } held) return false;
        DispatcherQueue.Enqueue(() =>
        {
            if (closed) return;
            if (place.Kind == PageKind.Needs) OpenNeed(held.Need);
            else if (place.Kind == PageKind.Chat)
            {
                Go(place);
                if (history.Current == place && page is ChatPage chat) chat.Reveal(held.Need);
            }
        });
        return true;
    }

    /// <summary>"Reading the hub…" in the pane, one second after the first read began, while it runs.</summary>
    private void ShowReading(bool reading)
    {
        if (!reading)
        {
            readingTimer?.Stop();
            ReadingLine.Visibility = Visibility.Collapsed;
            return;
        }
        ReadingLine.Text = pane.ReadingWords;
        ReadingLine.Shimmer = settings.AnimationsEnabled;
        if (ReadingLine.Visibility == Visibility.Visible || readingTimer?.IsRunning == true) return;
        if (readingTimer is null)
        {
            readingTimer = DispatcherQueue.CreateTimer();
            readingTimer.Interval = TimeSpan.FromSeconds(1);
            readingTimer.IsRepeating = false;
            readingTimer.OnTick(() => { if (!closed && pane.Reading) ReadingLine.Visibility = Visibility.Visible; });
        }
        readingTimer.Start();
    }

    private int IndexOf(string name, int from)
    {
        for (int i = from; i < rows.Count; i++) if (rows[i].Name == name) return i;
        return -1;
    }

    /// <summary>The page of the history opens in the content area, and the pane and the title bar follow; the store reads
    /// the chat or the task that shows.</summary>
    private void ShowPage()
    {
        if (closed) return;
        if (memberMode is { } mode)
        {
            source.OpenChat(null);
            source.OpenTask(null);
            mode.Show();
            return;
        }
        BackButton.IsEnabled = history.CanGoBack;
        ForwardButton.IsEnabled = history.CanGoForward;
        var current = history.Current;
        source.ObservePage(current.Kind);
        // a request to bring to hand belongs to the Needs page alone
        if (current.Kind != PageKind.Needs) needToOpen = null;
        // The first run, and the moment before it while the search looks, fill the window.
        if (phase == Phase.Searching || current.Kind == PageKind.Welcome)
        {
            source.OpenChat(null);
            source.OpenTask(null);
            var host = phase == Phase.Searching ? null : FirstRunPage();
            Enter(phase == Phase.Searching ? new Showing.Search() : new Showing.FirstRun(host),
                  (UIElement?)host ?? new Grid { Background = Look.CanvasBrush });
            if (host is null) AutomationProperties.SetName(PageHost, SetupScreens.WelcomeTitle);
            ShowPane();
            return;
        }
        if (SetupOf(current) is { } managerSetup)
        {
            // The manager's first setup fills the window; the setup of another agent keeps the pane (pieces U6a and U5c: the
            // Mac draws it in the agent's page with the sidebar).
            source.OpenChat(null);
            source.OpenTask(null);
            if (setupView is not { } view || view.Page.Setup != managerSetup)
            {
                setupView?.Page.Close();
                var setupPage = new ManagerSetupPage(managerSetup, DispatcherQueue, title => AutomationProperties.SetName(PageHost, title), SetupChanged);
                var setupBand = new LineBand(services);
                view = setupView = new SetupView(setupPage, Banded.Wrap(setupPage, setupBand), setupBand);
            }
            // **The window's line over the setup** (the read of U3, fault 3; the Mac's filled wizard keeps its notices'
            // band): with the hub not reached, "Setting up" or "Installing" would move with no end and no words, and
            // the sentences of a refused key of this PC would not show at all.
            Enter(new Showing.Setup(view, managerSetup.View.FirstSetup), view.Frame);
            ShowLine();
            ShowPane();
            return;
        }
        source.OpenChat(current.Kind == PageKind.Chat ? current.Agent : null);
        source.OpenTask(current.Kind == PageKind.Task ? current.Task : null);
        // While the first read runs, the pages of the fleet wait: the content area is empty (the Mac's waitingPage).
        if (WaitingPage(state))
        {
            Enter(new Showing.Waiting(), new Grid());
        }
        else
        {
            long? chosen = needToOpen;
            needToOpen = null;
            IPageView? made = current.Kind switch
            {
                PageKind.Chat => new ChatPage(current.Agent!, services),
                PageKind.Needs => new NeedsPage(services, chosen),
                PageKind.Tasks => new BoardPage(Go, OpenNeed, source),
                PageKind.Task => new TaskPage(current.Task!.Value, services),
                PageKind.Settings => new SettingsPage(source, Go, () => history.Start(Page.AddThisPc)),
                PageKind.AddThisPc => new AddThisPcPage(source, OpenMembers),
                _ => null,
            };
            var lineBand = made?.Band ?? new LineBand(services);
            var pendingBar = made?.Bar ?? new PendingBarView(services);
            Enter(new Showing.Fleet(made, lineBand, pendingBar),
                  made is null ? new Grid() : made.Band is null ? Banded.Wrap(made.View, lineBand, made.Bar is null ? pendingBar : null) : made.View);
            ShowLine();
            made?.Show(state, DateTimeOffset.UtcNow, !settings.AnimationsEnabled);
            if (made is ChatPage chat) Readings.ScrollWhenAsked(chat.Scroll);
        }
        string name = current.Kind switch
        {
            PageKind.Needs => "Needs you",
            PageKind.Tasks => "Tasks",
            PageKind.Settings => "Settings",
            PageKind.AddThisPc => "Add this PC",
            // The task page's own title (the library's), also for an ended task, which the fleet's open tasks do not hold.
            PageKind.Task => Screens.Task(state, current.Task!.Value, DateTimeOffset.UtcNow, ScreenContext.Local)?.Title ?? "Tasks",
            _ => state.Names.Label(current.Agent ?? ""),
        };
        AutomationProperties.SetName(PageHost, name);
        ShowPane();
    }

    /// <summary>**The one move of the content area**: the page that showed leaves (its timers and reads end), the window fills
    /// or keeps its frame as the next one asks, and its element takes the content area.</summary>
    private void Enter(Showing next, UIElement content)
    {
        var was = shown;
        shown = next;
        if (was is Showing.Fleet { Page: { } left } && !ReferenceEquals(left, page)) left.Detach();
        Fill(next.Fills);
        ShowPanes();
        PageHost.Content = content;
    }

    /// <summary>**The member's side in the window**, after each of its moves: its content in the content area, its pane in
    /// the pane's place, its own Back and Forward; its join fills the window as the first run does.</summary>
    private void ShowMember(MemberMode mode)
    {
        if (closed || memberMode != mode) return;
        BackButton.IsEnabled = mode.CanGoBack;
        ForwardButton.IsEnabled = mode.CanGoForward;
        if (shown is not Showing.Member) Enter(new Showing.Member(mode), mode.Content);
        else
        {
            Fill(mode.Fills);
            ShowPanes();
        }
        AutomationProperties.SetName(PageHost, mode.Title);
        ShowPane();
    }

    /// <summary>The member's side, at its first place (its own first place where none is asked).</summary>
    private MemberMode MemberModeAt(MemberPlace? first)
    {
        MemberMode? made = null;
        made = new MemberMode(new MemberContext(members, () => !settings.AnimationsEnabled), first,
                              () => { if (made is not null) ShowMember(made); }, LeaveMembers);
        MemberPane.Content = made.Sidebar;
        return made;
    }

    /// <summary>"Join with a code" of the welcome page or Add this PC: the member's join, in place of the owner's side.</summary>
    private void OpenMembers()
    {
        if (closed) return;
        if (memberMode is { } mode)
        {
            mode.Go(new MemberPlace.Code(null));
            return;
        }
        // the store reads no chat or task of the owner's side behind the member's side; the page that showed leaves at
        // the member's side's first draw (Enter)
        source.OpenChat(null);
        source.OpenTask(null);
        (memberMode = MemberModeAt(new MemberPlace.Code(null))).Show();
    }

    /// <summary>**The member's side gives the window back**: "Set up your fleet" opens the owner's first page (the welcome
    /// page, or Add this PC); Back where the join began goes back to the owner's page that showed.</summary>
    private void LeaveMembers(bool setUp)
    {
        if (closed || memberMode is not { } mode) return;
        mode.Detach();
        memberMode = null;
        MemberPane.Content = null;
        // what the owner's side did not follow while the member's side kept the window (the search's end, a hub found)
        var at = history.Current;
        FollowFirstPage(state, state);
        if (history.Current != at) return; // its move drew the page
        var first = Screens.FirstPage(state);
        if (setUp && first != history.Current)
        {
            Choose();
            history.Start(first);
        }
        else ShowPage();
    }

    /// <summary>The pane of the fleet or of the member's companies, by what shows; neither while the window fills.</summary>
    private void ShowPanes()
    {
        bool member = shown is Showing.Member;
        Pane.Visibility = !filled && !member ? Visibility.Visible : Visibility.Collapsed;
        MemberPane.Visibility = !filled && member ? Visibility.Visible : Visibility.Collapsed;
    }

    /// <summary>The search of this PC's Tailscale has not ended yet for a window that would open on the welcome page.</summary>
    private static bool Searching(StoreState s) => s.HasWelcome && s.HasNoHub && s.Search is HubSearch.None or HubSearch.Looking;

    /// <summary>The first run's frame over its store, made once; null where the PC can be no owner's computer.</summary>
    private FirstRunHost? FirstRunPage()
    {
        if (source is not StoreSource store || store.FirstRun() is not { } setup || store.Tailscale is not { } pc) return null;
        tailscaleSetup ??= new TailscaleSetup(pc);
        if (firstRun is null)
        {
            // **From "Connecting to your hub" to the manager's setup** (piece U3): the first run hands the window over by
            // itself, at the manager's page, where its setup shows while it gets its server and its sign-in.
            firstRunStore = setup;
            firstRunChanged = (_, s) => { if (s.HandedOver) DispatcherQueue.Enqueue(() => { if (!closed) HandedOver(); }); };
            setup.Changed += firstRunChanged;
        }
        Func<SetupState?>? sample = null;
#if PROOFS
        sample = SetupStandIn.Sample() is null ? null : SetupStandIn.Sample;
#endif
        return firstRun ??= new FirstRunHost(setup, pc, tailscaleSetup, () => Go(Page.AddThisPc), OpenMembers, DispatcherQueue,
                                             title => AutomationProperties.SetName(PageHost, title),
                                             WinRT.Interop.WindowNative.GetWindowHandle(this), store.HoldsToken, sample);
    }

    /// <summary>The first run handed the window over: the manager's page, with no way back to the first run (the Mac's
    /// <c>leave(to:)</c>).</summary>
    private void HandedOver()
    {
        if (history.Current.Kind != PageKind.Welcome || (source as StoreSource)?.FirstRun()?.State is not { HandedOver: true, HandedTo: { } manager })
            return;
        Choose();
        history.Start(Page.Chat(manager));
    }

    /// <summary>**The manager's first setup, in place of its chat and filling the window** (piece U3; the Mac's
    /// <c>fillsWindow</c>): while this PC keeps its mark for the hub that it owns and the setup shows, until the manager
    /// runs. Else **the setup of another agent in place of its chat** (<see cref="StoreSource.AgentSetupOf"/>): the sign-in of
    /// an active agent that its provider signed out (piece U6a), or the whole setup of an agent that is not active (piece
    /// U5c), until its reading ends it. Null for the chat.</summary>
    private ManagerSetup? SetupOf(Page page)
    {
        if (page.Kind != PageKind.Chat || source is not StoreSource store) return null;
        if (store.ManagerSetup() is { } setup && setup.Mark.Agent == page.Agent)
        {
            // A page that this build draws as its frame alone (the server's page and the fleet's servers of wave B) does not
            // take the window (the read of U3, fault 2): the manager's page shows with the pane.
            return ManagerSetupScreens.TakesWindow(setup.View) ? setup : null;
        }
        return store.AgentSetupOf(page.Agent!);
    }

    /// <summary>The setup's own change: once it ends or no longer shows, the manager's chat takes its page.</summary>
    private void SetupChanged()
    {
        if (closed) return;
        if (SetupMoved()) ShowPage();
    }

    /// <summary>The setup that the window shows is not the one that it shows now: it comes, it goes, or it is another, the
    /// setup of a manager that took a new name.</summary>
    private bool SetupMoved() =>
        SetupOf(history.Current) is var setup && ((setup is not null) != ShowsSetup || setup is not null && setupView?.Page.Setup != setup);

    /// <summary>The content area shows the manager's setup now.</summary>
    private bool ShowsSetup => shown is Showing.Setup;

    /// <summary>**The first run fills the window** (set 8; the Mac's <c>fillsWindow</c>): no pane, no Back, Forward or
    /// Search in the title bar, the product's mark and name at its left, and one canvas under it with no band and no
    /// rounded corner. Any other page has step 1's frame.</summary>
    private void Fill(bool on)
    {
        if (filled == on) return;
        filled = on;
        var shown = on ? Visibility.Collapsed : Visibility.Visible;
        Pane.Visibility = shown;
        PaneColumn.Width = new GridLength(on ? 0 : Widths.Pane);
        Grid.SetColumn(ContentArea, on ? 0 : 1);
        Grid.SetColumnSpan(ContentArea, on ? 2 : 1);
        ContentArea.Padding = on ? new Thickness(0) : new Thickness(1, 1, 0, 0);
        ContentCorner.Visibility = shown;
        Root.Background = on ? Look.CanvasBrush : (Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["RailBrush"];
        BackButton.Visibility = ForwardButton.Visibility = shown;
        if (on) SearchButton.Visibility = Visibility.Collapsed;
        Microsoft.UI.Xaml.Controls.Canvas.SetLeft(TitleMark, on ? 16 : 96);
        Microsoft.UI.Xaml.Controls.Canvas.SetLeft(TitleWords, on ? 44 : 124);
        Passthrough();
    }

    /// <summary>The frame that <see cref="Fill"/> drew last (the one that <see cref="Showing.Fills"/> asks for after it).</summary>
    private bool filled;

    private bool WaitingPage(StoreState s) =>
        s.ReadsTheHub && history.Current.Kind is PageKind.Chat or PageKind.Needs or PageKind.Tasks or PageKind.Task;

    /// <summary>A page of the fleet shows, and the first read began or ended under it: the waiting page comes or goes. A
    /// setup or the first run is no page of the fleet, and does not move with it.</summary>
    private bool WaitingMoved(StoreState s) =>
        shown is Showing.Waiting or Showing.Fleet && WaitingPage(s) != (shown is Showing.Waiting);

    /// <summary>The line over the page (Screens.Line): it comes and goes with the reading, and with the clock, since a
    /// reading turns old by itself.</summary>
    private void ShowLine()
    {
        var now = DateTimeOffset.UtcNow;
        band?.Show(OwnerKeyLine.Of(state, Screens.Line(state, now, history.Current)));
        bar?.Show(Screens.PendingBar(state, now));
    }

    /// <summary>A row of the pane says whether its page shows: its fill, its bar and its lit icon.</summary>
    private static void Show(UIElement fill, UIElement bar, SoftFoundryGlyph mark, bool on)
    {
        fill.Visibility = bar.Visibility = on ? Visibility.Visible : Visibility.Collapsed;
        mark.Selected = on;
    }

    /// <summary>**A Soft Foundry icon of the chrome on its button** (the owner's yes of 5 December 2026 to P2 and P3, at the
    /// approved page's sizes): 18 in a row of the pane, which lights it under the pointer and while its page shows; 16 in
    /// the title bar, where the button's own fill answers the pointer.</summary>
    private static SoftFoundryGlyph Mark(Button button, SoftFoundryIconId icon, bool pane, bool mirrored = false)
    {
        var mark = new SoftFoundryGlyph(icon, pane ? 18 : 16, mirrored)
        {
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
        };
        mark.Follow(button, lightsOnHover: pane);
        return mark;
    }

    private void Go(Page page)
    {
        if (closed) return;
        Choose();
        history.Go(page);
    }

    /// <summary>He went to a page: the first page is settled (the search's end still opens its own first page).</summary>
    private void Choose()
    {
        if (phase == Phase.Choosing) phase = Phase.Chosen;
    }

    /// <summary>A press on a notification: the window to the front, and Needs you at its request when it still stands.</summary>
    private void OpenNotice(long? need)
    {
        if (AppWindow.Presenter is OverlappedPresenter { State: OverlappedPresenterState.Minimized } presenter) presenter.Restore();
        Activate();
        if (need is { } id) OpenNeed(id);
    }

    /// <summary>**Another start of this app came to this copy** (OneCopyGate in AppStart.cs: one copy for each store, as
    /// the Mac app runs once): a notification's press opens Needs you at its request, as a press does while the app runs
    /// (WindowsNotices.Pressed); any other start, from Start or a double-click, brings this window to the front, restored.</summary>
    internal void ActivatedAgain(Microsoft.Windows.AppLifecycle.AppActivationArguments activation)
    {
        if (activation.Kind == Microsoft.Windows.AppLifecycle.ExtendedActivationKind.AppNotification &&
            activation.Data is Microsoft.Windows.AppNotifications.AppNotificationActivatedEventArgs press)
            notices.Pressed(press.Arguments);
        else OpenNotice(null);
    }

    /// <summary>A task's orange line: Needs you opens with that request at hand. Where Needs you shows already, its page
    /// brings the request to hand itself (a move to the page it is on makes no new page, and the request stayed held for a
    /// later one).</summary>
    private void OpenNeed(long need)
    {
        if (closed) return;
        if (history.Current.Kind == PageKind.Needs && page is NeedsPage needs)
        {
            Choose();
            needToOpen = null;
            needs.OpenNeed(need);
            return;
        }
        needToOpen = need;
        Go(Page.Needs);
    }

    private void GoBack()
    {
        if (memberMode is { } mode) mode.GoBack();
        else history.GoBack();
    }

    private void GoForward()
    {
        if (memberMode is { } mode) mode.GoForward();
        else history.GoForward();
    }

    /// <summary>The search card, while the pane offers Search (a hub's reading). While it is open, the title bar takes
    /// no drag: a press on the dim closes the card.</summary>
    private void OpenSearch()
    {
        if (closed || !pane.ShowsSearch || search.IsOpen) return;
        search.Open();
        Passthrough();
    }

    private void Search_Click(object sender, RoutedEventArgs e) => OpenSearch();

    private void Back_Click(object sender, RoutedEventArgs e) => GoBack();
    private void Forward_Click(object sender, RoutedEventArgs e) => GoForward();
    private void Needs_Click(object sender, RoutedEventArgs e) => Go(Page.Needs);
    private void Tasks_Click(object sender, RoutedEventArgs e) => Go(Page.Tasks);
    private void Settings_Click(object sender, RoutedEventArgs e) => Go(Page.Settings);

    private void Agent_Click(object sender, RoutedEventArgs e)
    {
        if (sender is FrameworkElement { Tag: string name }) Go(Page.Chat(name));
    }
}
