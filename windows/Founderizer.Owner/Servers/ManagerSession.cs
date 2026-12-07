using System;
using Founderizer.Core;

namespace Founderizer.Owner.Servers;

/// <summary>The manager's standing session as the owner's apps show it when it is not running (the Mac's
/// <c>ManagerSession</c>, owner feature <c>manager_start</c>).</summary>
public static class ManagerSession
{
    public const string Feature = "manager_start";

    /// <summary>The <c>manager_warning</c> kind of a session that is not running or a server that went silent.</summary>
    public const string DownKind = "down";

    /// <summary>The <c>cause</c> of a <c>down</c> warning whose helper answers and whose window is gone.</summary>
    public const string NotRunningCause = "not_running";

    /// <summary>The <c>manager_warning</c> kind of a manager whose machine reports it signed out.</summary>
    public const string SignedOutKind = "signed_out";

    /// <summary>Whether the banner reports this warning via Report a problem rather than opening the manager's page: only a
    /// session that is not running while its helper answers (<c>kind == "down"</c> and <c>cause == "not_running"</c>).</summary>
    public static bool Reports(string? kind, string? cause) => kind == DownKind && cause == NotRunningCause;

    /// <summary>The banner's words stripped of the obsolete " Start it again." tail from hubs before 16 November 2026.</summary>
    public static string BandWords(string flag)
    {
        const string tail = " Start it again.";
        return flag.EndsWith(tail, StringComparison.Ordinal) ? flag[..^tail.Length] : flag;
    }

    /// <summary>Pre-filled text for the Report a problem window when opened from the down-session banner, formatting
    /// <paramref name="since"/> in <paramref name="context"/> (today's time alone, or date and time for an earlier day).</summary>
    public static string ReportText(double? since, double now, ScreenContext? context = null)
    {
        if (since is not { } at || !double.IsFinite(at) || at <= 0)
            return "The manager session is not running.";
        var time = FleetTrouble.Since(at, now, context);
        return $"The manager session is not running, since {time}.";
    }

    /// <summary>Suppresses the "not signed in" banner while the page underneath is already the manager's own setup or
    /// sign-in; every other warning and every other page shows the banner as before.</summary>
    public static bool BandShows(string? kind, bool overItsSetup) => !(overItsSetup && kind == SignedOutKind);
}
