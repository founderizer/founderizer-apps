using Founderizer.Windows.Fleet;
using Microsoft.VisualStudio.TestTools.UnitTesting;
using static Founderizer.Windows.Fleet.WindowPlace;

namespace Founderizer.Windows.Tests;

/// <summary>**Where the window opens** (Fleet/WindowPlace.cs), at each start: 1440 x 900 in the middle of a large screen
/// (the owner's "1440 x 900, centred", 29 November 2026), and the whole screen on a small one. A frame of 14 by 7 pixels
/// stands for the edges that Windows adds around the client area.</summary>
[TestClass]
public sealed class WindowPlaceTests
{
    private static readonly (int Width, int Height) Frame = (14, 7);

    /// <summary>A screen of 1920 x 1080 with a taskbar of 48 at the foot, at 100 %, and the same screen at 125 % (2400 x
    /// 1350 pixels). The bugs: a first window that is maximized as before, one that is not in the middle of the work area,
    /// or one of 1440 x 900 pixels where the scale asks for 1440 x 900 effective pixels.</summary>
    [TestMethod]
    public void TheFirstWindowIs1440By900InTheMiddleOfALargeScreen()
    {
        var first = First(new Screen(new Box(0, 0, 1920, 1032), 1), Frame);
        Assert.AreEqual(new Opening(new Box(233, 62, 1454, 907), false), first);
        var scaled = First(new Screen(new Box(0, 0, 2400, 1290), 1.25), Frame);
        Assert.AreEqual(new Opening(new Box(293, 79, 1814, 1132), false), scaled, "1440 x 900 effective pixels at 125 %");
    }

    /// <summary>A work area of 1440 x 900 effective pixels or smaller, in either side, opens the window over the whole
    /// screen: 1440 x 900 itself (a taskbar that hides), 1366 x 720, and a screen of 1920 x 1080 at 150 % (1280 x 688
    /// effective pixels); and a work area a little larger than 1440 x 900 but too small for the window with its edges
    /// (1450 x 1000 at 100 %). The bugs: a window that hangs over the edges of a small screen, and a compare of the
    /// screen's pixels where the scale makes the screen small.</summary>
    [TestMethod]
    public void AScreenOf1440By900OrSmallerOpensTheWindowOverTheWholeScreen()
    {
        var full = new Opening(null, true);
        Assert.AreEqual(full, First(new Screen(new Box(0, 0, 1440, 900), 1), Frame), "1440 x 900");
        Assert.AreEqual(full, First(new Screen(new Box(0, 0, 1366, 720), 1), Frame), "1366 x 720");
        Assert.AreEqual(full, First(new Screen(new Box(0, 0, 1920, 1032), 1.5), Frame), "1920 x 1080 at 150 %");
        Assert.AreEqual(full, First(new Screen(new Box(0, 0, 2560, 900), 1), Frame), "wide, but 900 high");
        Assert.AreEqual(full, First(new Screen(new Box(0, 0, 1450, 1000), 1), Frame), "1450 x 1000: the window with its edges does not fit");
    }
}
