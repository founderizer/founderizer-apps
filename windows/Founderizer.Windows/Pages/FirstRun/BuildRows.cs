using System;
using System.Collections.Generic;
using System.Linq;
using Founderizer.Setup.Cloud;
using Founderizer.Setup.FirstRun;
using Founderizer.Setup.Install;

namespace Founderizer.Windows.Pages.FirstRun;

/// <summary>**The lines of the build page, and whether its title moves** (the Mac's <c>FirstRunView</c>: <c>buildRows</c>,
/// <c>hubRow</c>, <c>managersRow</c> and <c>buildWaits</c>, which the Mac keeps in its view): one line under each box of
/// the fleet, by the box's place (the hub's server first, then the manager's own), from the first run's state. It calls
/// no WinUI, so a test reads it.</summary>
internal static class BuildRows
{
    /// <summary>The steps of the hub's install and of a server's join, as their plans name them, for the minutes of a
    /// server that is still made (the Mac's <c>hubPlan</c> and <c>joinPlan</c>).</summary>
    public static readonly IReadOnlyList<string> HubPlan =
        InstallPlan.Hub(new InstallTarget("server"), "", null).Steps.Select(s => s.Id).ToList();
    public static readonly IReadOnlyList<string> JoinPlan =
        InstallPlan.Join(new InstallTarget("server"), "", "", null).Steps.Select(s => s.Id).ToList();

    /// <summary>A line for each box: the hub's server, and on 2 servers and 1 per agent the manager's own.</summary>
    public static IReadOnlyList<FleetBuildRow?> Of(SetupState s, bool managersChoiceOpen, DateTimeOffset now) =>
        s.MakesManagersServer ? [Hub(s, now), Managers(s, managersChoiceOpen, now)] : [Hub(s, now)];

    /// <summary>**The hub's server**: its build at the provider, an install that runs (with its four parts, held by its
    /// press: <see cref="InstallView.Phases"/>), the start of one with no step yet, or ready once its checks came.</summary>
    public static FleetBuildRow Hub(SetupState s, DateTimeOffset now)
    {
        if (s.CloudBuilds) return FleetBuildRow.Building(s.Cloud?.Stage == CloudStep.Stage.Joining, HubPlan);
        if (s.Install.Checklist is not null) return FleetBuildRow.Ready;
        if (s.Install.Phases(Seconds(now - s.Install.RunningSince)) is { } phases)
            return FleetBuildRow.Installing(phases, afterBuild: s.HubBuilt);
        return FleetBuildRow.Starting(HubPlan, s.HubBuilt);
    }

    /// <summary>**The manager's own server**: its build, its wait for the hub, its join; none before its build begins,
    /// none while its choice after a refusal shows, and none after a join that stopped, whose server its setup installs
    /// again.</summary>
    public static FleetBuildRow? Managers(SetupState s, bool choiceOpen, DateTimeOffset now)
    {
        if (!s.MakesManagersServer || choiceOpen) return null;
        var install = s.ManagerInstall;
        if (install.Checklist is not null) return FleetBuildRow.Ready;
        if (install.Running)
        {
            var name = ManagerName.Shown(s.ManagerName);
            return install.Phases(Seconds(now - install.RunningSince)) is { } phases
                ? FleetBuildRow.Installing(phases, name, afterBuild: true)
                : FleetBuildRow.Starting(JoinPlan, afterBuild: true);
        }
        if (install.Failure is not null) return null;
        return s.ManagersCloud?.Stage switch
        {
            CloudStep.Stage.Making => FleetBuildRow.Building(false, JoinPlan),
            CloudStep.Stage.Joining => FleetBuildRow.Building(true, JoinPlan),
            _ => s.ManagersServer is not null ? FleetBuildRow.WaitsForHub(JoinPlan) : null,
        };
    }

    /// <summary>**The build page's title moves while something builds**; with only the owner's choice of the manager's
    /// server left, it stands (the Mac's <c>buildWaits</c>).</summary>
    public static bool Waits(SetupState s, bool managersChoiceOpen)
    {
        var managersBuilds = s.ManagersCloud?.Stage is CloudStep.Stage.Making or CloudStep.Stage.Joining;
        return s.Install.Running || s.ManagerInstall.Running || managersBuilds || !managersChoiceOpen;
    }

    private static double Seconds(TimeSpan since) => Math.Max(0, since.TotalSeconds);
}

/// <summary>**The mark over a step that a page drew**: the first run's quiet mark (no provider), or a provider's tile. A
/// page keeps the one that it drew (null before the first), and draws the mark again only when another one is wanted.</summary>
internal readonly record struct StepMark(CloudProvider? Provider)
{
    public static StepMark Quiet => default;
    public static StepMark Of(CloudProvider provider) => new(provider);
}

/// <summary>The views of a provider's pages (<see cref="TokenPage"/>), one for each state of the page that the model
/// gives (<see cref="SetupScreens.Token"/>).</summary>
internal enum TokenMode { Token, ManagersToken, Fleet, List, Build }

/// <summary>**The view of a provider's page and the provider that it is drawn for**: the page makes its controls again
/// when either changes, so that another provider's token page (or the manager's) shows that provider's own steps and
/// guide, not those of the provider before it. The build page has no provider (its mark is the quiet one).</summary>
internal readonly record struct TokenView(TokenMode Mode, CloudProvider? Provider)
{
    public static TokenView Of(SetupState s)
    {
        if (s.CloudBuilds && s.Shaped) return new(TokenMode.Build, null);
        var provider = s.ManagersToken ?? s.TokenOf ?? CloudProvider.Hetzner;
        if (s.ManagersToken is not null) return new(TokenMode.ManagersToken, provider);
        var choosing = s.Cloud?.Stage == CloudStep.Stage.Choosing;
        if (choosing && s.ShowsFleet) return new(TokenMode.Fleet, provider);
        return new(choosing ? TokenMode.List : TokenMode.Token, provider);
    }

    public StepMark Mark => Provider is { } p ? StepMark.Of(p) : StepMark.Quiet;

    /// <summary>The page makes its controls again after <paramref name="was"/>: another view, or a token page of another
    /// provider (whose steps, field and guide are that provider's). The fleet's and the list's controls stay under a new
    /// provider's mark, as they did.</summary>
    public bool NewViewAfter(TokenView? was) =>
        was is not { } before || before.Mode != Mode || Mode is TokenMode.Token or TokenMode.ManagersToken && before.Provider != Provider;
}

/// <summary>The views of the hub's install (<see cref="InstallPage"/>), one for each state that the model gives
/// (<see cref="SetupScreens.Installing"/>).</summary>
internal enum InstallMode { ManagersToken, Build, Network, Stop, Approve, Checks, Wait }

/// <summary>**The view of the hub's install, read off the model's own page** (<see cref="SetupScreens.Installing"/>) and the
/// state that the frame shows, never off the store again: a proofs' sample shows as its own page says, and a change of
/// the store between the frame's read and the page's cannot draw another view than the page's model.</summary>
internal static class InstallModes
{
    public static InstallMode Of(SetupState s, SetupScreen screen)
    {
        bool Has(string id) => screen.Controls.Any(c => c.Id == id);
        if (Has("first-run-managers-token")) return InstallMode.ManagersToken;
        if (Has("install-network-key-steps")) return InstallMode.Network;
        if (Has("first-run-install-again")) return InstallMode.Stop;
        if (Has("install-network-sign-in")) return InstallMode.Approve;
        var install = s.Install;
        // The model's build page: its moving title alone. An install that runs on a server of "Other VPS" has the same page,
        // and the build page only when the owner shaped a fleet; after the hub's checks, only the build page has that title.
        var buildPage = screen.Title == SetupScreens.BuildingTitle && screen.Controls.Count == 0 && screen.Detail is null &&
                        screen.Warning is null;
        if (buildPage && (install.Running ? s.Shaped && !install.NeedsNetworkKey : install.Checklist is not null)) return InstallMode.Build;
        if (!install.Running && install.Checklist is not null && !install.Passed) return InstallMode.Checks;
        return InstallMode.Wait;
    }

    /// <summary>**What the install's page drew from** (all but the build page, which keeps its boxes): the page is drawn
    /// again when it changes. Each view has only its own parts in it, so that a change elsewhere does not empty a field
    /// that he types into: the manager's token page only by its provider; a stop by what stopped and each step's state; the
    /// network's stop with why, its key's state and its lines; Tailscale's link by the link itself; and the checks by
    /// each check's state, words and fix.</summary>
    public static string Key(InstallMode mode, SetupState s, SetupScreen screen)
    {
        var install = s.Install;
        string Controls() => string.Join(",", screen.Controls.Select(c => c.Id + "=" + c.Words + "=" + c.Line + "=" + string.Join("/", c.Lines ?? [])));
        return mode switch
        {
            InstallMode.ManagersToken => mode + "|" + s.ManagersToken,
            InstallMode.Stop => mode + "|" + install.Failure + "|" + string.Join(",", install.Steps.Select(p => p.Step + "=" + p.State + "=" + p.Title)),
            InstallMode.Network => mode + "|" + s.Key.Made + "|" + s.Key.Busy + "|" + screen.Warning + "|" + Controls(),
            InstallMode.Approve => mode + "|" + (install.NetworkSignIn ?? s.ManagerInstall.NetworkSignIn)?.Url + "|" + Controls(),
            InstallMode.Checks => mode + "|" + install.Checklist?.Summary + "|" +
                                  string.Join(",", install.Checklist?.Checks.Select(c => c.Check + "=" + c.State + "=" + c.Says + "=" + c.Fix) ?? []) +
                                  "|" + Controls(),
            _ => mode.ToString(),
        };
    }
}
