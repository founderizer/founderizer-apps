using System;

namespace Founderizer.Windows.Fleet;

/// <summary>**Where the window opens** (the owner's answer of 29 November 2026 to point 4 of the PC's branding list:
/// "1440 x 900, centred"): at each start, 1440 x 900 in the middle of its screen's work area (the screen less the
/// taskbar). 1440 x 900 are the Mac's points, so they are the PC's effective pixels: the screen's own pixels are 1440 x
/// 900 times its scale (1800 x 1125 at 125 %), and the work area is compared in the same units. On a work area of 1440 x
/// 900 or smaller, in either side, the window opens over the whole screen (maximized). As on the Mac, no place is kept:
/// each start opens this first window. He can always make the window larger or smaller: its least size stays the Mac's
/// 960 x 560 (MainWindow.LeastSize). Places are in the screens' own pixels, as AppWindow and DisplayArea give them.</summary>
internal static class WindowPlace
{
    /// <summary>The first window's client area in effective pixels: the Mac's window in points.</summary>
    public const double FirstWidth = 1440, FirstHeight = 900;

    /// <summary>A rectangle in the screens' own pixels.</summary>
    public readonly record struct Box(int X, int Y, int Width, int Height);

    /// <summary>A screen: its work area (without the taskbar), and its scale (1 at 100 %, 1.25 at 125 %).</summary>
    public readonly record struct Screen(Box WorkArea, double Scale);

    /// <summary>How the window opens: its outer box (null: Windows' own), and whether it is maximized.</summary>
    public sealed record Opening(Box? Outer, bool Maximized);

    /// <summary>The first window on a screen: a client area of 1440 x 900 effective pixels in the middle of the work area,
    /// or the whole screen when the work area is 1440 x 900 or smaller in either side, or too small for the window with
    /// its edges. <paramref name="frame"/> is the part of the outer box around the client area (the edges that resize
    /// the window, which Windows does not draw).</summary>
    public static Opening First(Screen screen, (int Width, int Height) frame)
    {
        var area = screen.WorkArea;
        if (area.Width / screen.Scale <= FirstWidth || area.Height / screen.Scale <= FirstHeight) return new Opening(null, true);
        int width = (int)Math.Round(FirstWidth * screen.Scale) + frame.Width;
        int height = (int)Math.Round(FirstHeight * screen.Scale) + frame.Height;
        // The outer box, with its edges, fits the work area too: else its edges stand off the screen (1450 x 1000 at 100 %).
        if (area.Width < width || area.Height < height) return new Opening(null, true);
        return new Opening(new Box(area.X + (area.Width - width) / 2, area.Y + (area.Height - height) / 2, width, height), false);
    }
}
