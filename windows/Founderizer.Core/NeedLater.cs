using System;
using System.Collections.Generic;
using System.Globalization;

namespace Founderizer.Core;

/// <summary>Owner feature `need_later` (owner API 1.431; the owner's "Yes, build Later and rename Not now to
/// Skip", 2 December 2026): an open card that he set aside until a time of his clock (`later_until`) is not in the lane
/// of Needs you until then, and the row "N later" under the lane lists it with that time (the Mac's FleetCore NeedLater
/// and NeedsBoard.laterRows).</summary>
public static class NeedLater
{
    /// <summary>The hub's feature word.</summary>
    public const string Feature = "need_later";

    /// <summary>The clock button's words: its hover and its name for Narrator (the Mac's NeedLaterButton).</summary>
    public const string ButtonWords = "Later";

    /// <summary>**The header of the clock's menu**, over its four rows in small muted words; it is no row and no key stop
    /// (the brief of 2 December 2026, M1, and its picture 2-later-menu.png). The Mac's string catalog does not have it yet:
    /// it is this literal until the Mac's NeedLaterButton says it.</summary>
    public const string MenuHeader = "Show it again";

    /// <summary>**The words of a card's wake time in the list of "N later" and in the stage's line of who asks** (the
    /// brief's shared words, NeedLater.backAt; picture 2-after-later.png): the same day, the next day, and a later day
    /// with <see cref="ShortTime"/>'s words ("back Mon 09:00", "back 8 Dec"). They start with a small letter, as they
    /// follow "Fleet Manager · ".</summary>
    public const string BackAtToday = "back at {0}";
    public const string BackAtTomorrow = "back tomorrow at {0}";
    public const string BackAtLater = "back {0}";

    /// <summary>**A Later write in the request line** (brief B6): the card's title, and the badge's words of its time
    /// (<see cref="BackLabel"/>), "“Choose the day of the launch post”: Back at 18:00".</summary>
    public const string RequestWords = "\u201c{0}\u201d: {1}";

    /// <summary>**The clock's menu** (the Mac's NeedLater.choices and NeedLaterButton), from <paramref name="now"/> in the
    /// days of <paramref name="context"/>'s zone: "In 1 hour"; "This evening", 18:00, only while 18:00 is 30 minutes or more
    /// ahead; "Tomorrow morning", 09:00 of the next day; "Monday morning", 09:00 of the next Monday, left out when the next
    /// day is a Monday. Each row has its menu time (<see cref="MenuTime"/>). The times are the zone's clock times, also on a
    /// day that changes to or from summer time.</summary>
    public static IReadOnlyList<LaterChoice> Choices(double now, ScreenContext context)
    {
        var today = context.Day(now);
        var tomorrow = today.AddDays(1);
        var times = new List<(string Label, double Until)> { ("In 1 hour", now + 3600) };
        var evening = context.Unix(today.AddHours(18));
        if (evening - now >= 30 * 60) times.Add(("This evening", evening));
        times.Add(("Tomorrow morning", context.Unix(tomorrow.AddHours(9))));
        if (tomorrow.DayOfWeek != DayOfWeek.Monday)
        {
            var days = ((int)DayOfWeek.Monday - (int)today.DayOfWeek + 7) % 7;
            times.Add(("Monday morning", context.Unix(today.AddDays(days == 0 ? 7 : days).AddHours(9))));
        }
        return times.ConvertAll(t => new LaterChoice(t.Label, MenuTime(t.Until, now, context), t.Until));
    }

    /// <summary>The words of the badge while the card waits its 5 seconds with Undo (the Mac's NeedLater.backLabel):
    /// "Back at 18:00" on the same day, else "Back Tomorrow 09:00", "Back Mon 09:00".</summary>
    public static string BackLabel(double until, double now, ScreenContext context) =>
        context.Day(until) == context.Day(now) ? $"Back at {ShortTime(until, now, context)}" : $"Back {ShortTime(until, now, context)}";

    /// <summary>**A row's time in the clock's menu** (brief M1b and picture 2-later-menu.png: "13:15", "18:00", "09:00",
    /// "Mon 09:00"): the clock alone for today and tomorrow, whose row's words already say "Tomorrow", else the weekday and
    /// the clock. "Monday morning" is a weekday also when it is seven days ahead.</summary>
    public static string MenuTime(double until, double now, ScreenContext context)
    {
        var target = context.LocalTime(until);
        var clock = target.ToString("HH':'mm", CultureInfo.InvariantCulture);
        return target.Date <= context.Day(now).AddDays(1) ? clock : target.ToString("ddd", context.Culture) + " " + clock;
    }

    /// <summary>The words "back at 18:00", "back tomorrow at 09:00", "back Mon 09:00" or "back 8 Dec" of a card set aside
    /// until <paramref name="until"/> (<see cref="BackAtToday"/>), in the days and hours of <paramref name="context"/>'s
    /// zone; <paramref name="now"/> is the hub's time of the reading.</summary>
    public static string BackAt(double until, double now, ScreenContext context)
    {
        var target = context.LocalTime(until);
        var today = context.Day(now);
        var clock = target.ToString("HH':'mm", CultureInfo.InvariantCulture);
        if (target.Date == today) return string.Format(CultureInfo.InvariantCulture, BackAtToday, clock);
        if (target.Date == today.AddDays(1)) return string.Format(CultureInfo.InvariantCulture, BackAtTomorrow, clock);
        return string.Format(CultureInfo.InvariantCulture, BackAtLater, ShortTime(until, now, context));
    }

    /// <summary>The name of a Later write in the request line (<see cref="RequestWords"/>): the badge's words alone while
    /// the reading has no title for its card.</summary>
    public static string RequestName(string? title, string words) =>
        title is null ? words : string.Format(CultureInfo.InvariantCulture, RequestWords, title, words);

    /// <summary>The time of the badge's "Back at …" (<see cref="BackLabel"/>) and of a line's "back 8 Dec" in "N later"
    /// (<see cref="BackAt"/>; the Mac's NeedLater.shortTime): "18:00" on the same day,
    /// "Tomorrow 09:00" on the next day, "Mon 09:00" for less than six days ahead, else the day and the month ("8 Dec").
    /// The days are the days of <paramref name="context"/>'s zone, and <paramref name="now"/> is the hub's time of the
    /// reading.</summary>
    public static string ShortTime(double until, double now, ScreenContext context)
    {
        var target = context.LocalTime(until);
        var today = context.Day(now);
        var clock = target.ToString("HH':'mm", CultureInfo.InvariantCulture);
        if (target.Date == today) return clock;
        if (target.Date == today.AddDays(1)) return $"Tomorrow {clock}";
        if (until - now < 6 * 86400) return target.ToString("ddd", context.Culture) + " " + clock;
        return target.ToString(context.Culture.DateTimeFormat.MonthDayPattern.Replace("MMMM", "MMM"), context.Culture);
    }
}

/// <summary>One row of the clock's menu: its words, its time at the row's end, and the time that it sets.</summary>
public sealed record LaterChoice(string Label, string Time, double Until)
{
    /// <summary>What Narrator reads of the row: its words and its time.</summary>
    public string Spoken => $"{Label}, {Time}";
}
