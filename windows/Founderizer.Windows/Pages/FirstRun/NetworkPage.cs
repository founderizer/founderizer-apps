using System.Linq;
using System.Threading;
using Founderizer.Setup.FirstRun;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Founderizer.Windows.Pages.FirstRun;

/// <summary>**Connect your PC, and Waiting for Tailscale** (set 8, pictures 6 and 7; the Mac's network step of
/// <c>FirstRunView</c>, in the words of its Signal page "Connect your Mac" since 30 November 2026): Tailscale's logo on its
/// white tile, the title, the line of what Tailscale does, and Connect Tailscale with "Sign in to Tailscale to continue."
/// under it; after the press the moving title
/// "Waiting for Tailscale" and the quiet link "Open Tailscale again", which presses again. While a press runs (the
/// download, its check, Windows' installer) neither shows, as on the Mac. What stopped a press is the one orange line
/// under them. The frame reads this PC every two seconds, and the page goes on by itself once the PC is on its network
/// (<see cref="SetupStore.ReadPc"/>). Back stops a download that runs; Windows' installer, once it runs, is never cut
/// off.</summary>
internal sealed class NetworkPage : IStepView
{
    private readonly StepHost host;
    private readonly StepColumn column = new(StepLook.Width) { Mark = StepMarks.Network() };
    private readonly Button connect = StepControls.Primary(SetupScreens.ConnectTailscale, "first-run-network-connect");
    /// <summary>The note under Connect Tailscale before the press (the Mac's Signal <c>SignalNote</c>).</summary>
    private readonly TextBlock signIn = StepLook.Words(SetupScreens.SignInToContinue, Look.Muted);
    private readonly Button again = StepControls.Link(SetupScreens.OpenTailscaleAgain, "first-run-network-again");
    private readonly TextBlock warning = StepControls.Warning("");
    /// <summary>The page's press: none, one that runs with its own token source (which the press disposes at its end), or
    /// the page was left, which cancels a press that runs and starts none again.</summary>
    private Press press = Press.Idle.Instance;
    /// <summary>What the frame showed last (a proofs' sample too): the page draws it again at the end of its press.</summary>
    private (SetupState State, SetupScreen Screen)? shown;

    private abstract record Press
    {
        public sealed record Idle : Press
        {
            public static readonly Idle Instance = new();
        }

        public sealed record Running(CancellationTokenSource Cancel) : Press;

        public sealed record Left : Press
        {
            public static readonly Left Instance = new();
        }
    }

    private bool Busy => press is Press.Running;

    public NetworkPage(StepHost host)
    {
        this.host = host;
        column.Controls.Children.Add(connect);
        // 13 under the button, as the Mac's SignalNote: Controls already sets 18 between its children, so the margin
        // takes 5 from the note's slot. The note keeps its whole height, and its slot still ends at its last line.
        signIn.Margin = new Thickness(0, 13 - StepLook.Gap, 0, 0);
        column.Controls.Children.Add(signIn);
        column.Controls.Children.Add(again);
        column.Controls.Children.Add(warning);
        connect.Click += (_, _) => Connect();
        again.Click += (_, _) => Connect();
    }

    public FrameworkElement View => column;

    public void Show(SetupState state, SetupScreen screen)
    {
        if (press is Press.Left) return;
        shown = (state, screen);
        column.Show(screen.Title, screen.Waits, screen.Detail, host.ReduceMotion());
        connect.Visibility = !Busy && screen.Controls.Any(c => c.Id == "first-run-network-connect") ? Visibility.Visible : Visibility.Collapsed;
        signIn.Visibility = !Busy && screen.Controls.Any(c => c.Id == "first-run-network-sign-in") ? Visibility.Visible : Visibility.Collapsed;
        again.Visibility = !Busy && screen.Controls.Any(c => c.Id == "first-run-network-again") ? Visibility.Visible : Visibility.Collapsed;
        warning.Text = screen.Warning ?? "";
        warning.Visibility = screen.Warning is null ? Visibility.Collapsed : Visibility.Visible;
    }

    public bool Enter()
    {
        if (connect.Visibility != Visibility.Visible) return false;
        Connect();
        return true;
    }

    /// <summary>Connect, or Open Tailscale again: Tailscale's installer when this PC has none, then Tailscale's sign-in.</summary>
    private async void Connect()
    {
        if (press is not Press.Idle) return;
        var running = new Press.Running(new CancellationTokenSource());
        press = running;
        var cancel = running.Cancel.Token;
        host.Store.PressConnect();
        string? stop = null;
        var ended = false;
        // An async void method: a cancel that ends the press (the page went on or was left) ends it here, never the app.
        try
        {
            stop = await host.Tailscale.ConnectAsync(cancel);
            ended = true;
        }
        catch (System.OperationCanceledException) { }
        finally
        {
            // only this press ends here: Left keeps its own end
            if (ReferenceEquals(press, running)) press = Press.Idle.Instance;
            running.Cancel.Dispose();
        }
        if (!ended || cancel.IsCancellationRequested || press is Press.Left) return;
        if (stop is not null) host.Store.NetworkStopped(stop);
        else if (shown is { } last) Show(last.State, last.Screen);
    }

    public void Left()
    {
        if (press is Press.Running running) running.Cancel.Cancel();
        press = Press.Left.Instance;
        host.Tailscale.Stop();
    }
}
