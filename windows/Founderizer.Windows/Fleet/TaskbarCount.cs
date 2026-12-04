using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media.Imaging;

namespace Founderizer.Windows.Fleet;

/// <summary>The count of open requests on the app's taskbar button, as the Mac's Dock badge (the owner's "Yes, add
/// it"): the number in the ink on the product's orange, as the overlay that Windows gives an app that is not packaged
/// (ITaskbarList3.SetOverlayIcon), and nothing while no request is open (Screens.TaskbarCount). The window draws the
/// badge (<see cref="Badge"/>) and gives Windows its pixels.</summary>
internal sealed class TaskbarCount : IDisposable
{
    private readonly IntPtr window;
    private readonly FrameworkElement badge;
    private readonly Action<string> words;
    private ITaskbarList3? taskbar;

    /// <summary>What Windows shows on the button: no count (and no icon), or a count with the icon that this object
    /// gave Windows for it, which it destroys once another replaces it.</summary>
    private readonly record struct Overlay(string? Count, IntPtr Icon);

    /// <summary>**The badge's one closed state**, moved only on the window's thread (each call and each continuation of
    /// <see cref="Show"/> runs there). A draw takes a number; only the draw whose number the state still holds puts its
    /// icon on the button, so a draw that a newer count, a clear or the close overtook during its render puts nothing
    /// there and destroys its own icon.</summary>
    private abstract record Phase
    {
        private Phase() { }

        /// <summary>The button shows <paramref name="On"/>, and nothing draws.</summary>
        public sealed record Showing(Overlay On) : Phase;

        /// <summary>Draw <paramref name="Draw"/> renders <paramref name="Count"/>; the button still shows
        /// <paramref name="On"/> until it lands.</summary>
        public sealed record Drawing(Overlay On, long Draw, string Count) : Phase;

        /// <summary>The window closed: the last icon is destroyed, and no call shows anything again.</summary>
        public sealed record Disposed : Phase;
    }

    private Phase phase = new Phase.Showing(default);
    private long draws;

    /// <param name="badge">The badge in the window's tree, out of sight, whose words <paramref name="words"/> sets.</param>
    public TaskbarCount(IntPtr window, FrameworkElement badge, Action<string> words)
    {
        this.window = window;
        this.badge = badge;
        this.words = words;
    }

    /// <param name="count">The number on the badge (Screens.TaskbarCount); null for none.</param>
    /// <param name="sentence">Its words for assistive apps (Screens.TaskbarWords).</param>
    public async Task Show(string? count, string? sentence)
    {
        Overlay on;
        switch (phase)
        {
            case Phase.Disposed:
                return;
            case Phase.Drawing drawing:
                if (drawing.Count == count) return;
                if (drawing.On.Count == count)
                {
                    // Back to the count that the button shows: the draw that runs lands nothing.
                    phase = new Phase.Showing(drawing.On);
                    return;
                }
                on = drawing.On;
                break;
            case Phase.Showing showing:
                if (showing.On.Count == count) return;
                on = showing.On;
                break;
            default:
                return;
        }
        long draw = ++draws;
        IntPtr next = IntPtr.Zero;
        try
        {
            taskbar ??= Make();
            if (count is null)
            {
                // A clear lands at once, and a draw that runs puts nothing on the button after it.
                phase = new Phase.Showing(default);
                taskbar.SetOverlayIcon(window, IntPtr.Zero, null);
                Free(on.Icon);
                return;
            }
            phase = new Phase.Drawing(on, draw, count);
            // Up to two digits fit Windows' overlay; from 100 on it says 99. Its words for assistive apps are the
            // library's sentence of the whole count.
            int n = int.TryParse(count, out var whole) ? whole : 0;
            words(n > 99 ? "99" : count);
            badge.UpdateLayout();
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(badge, 32, 32);
            var pixels = (await bitmap.GetPixelsAsync()).ToArray();
            if (!Current(draw)) return;
            next = Icon(pixels, bitmap.PixelWidth, bitmap.PixelHeight);
            if (next == IntPtr.Zero)
            {
                phase = new Phase.Showing(on);
                return;
            }
            taskbar.SetOverlayIcon(window, next, sentence ?? count);
            phase = new Phase.Showing(new Overlay(count, next));
            next = IntPtr.Zero;
            Free(on.Icon);
        }
        catch (Exception e) when (e is COMException or InvalidCastException or ArgumentException)
        {
            Readings.Note("taskbar count: " + e.Message);
            // The count did not land: the button keeps what it showed, and the next call with this count draws again.
            if (Current(draw)) phase = new Phase.Showing(on);
        }
        finally
        {
            Free(next);
        }
    }

    /// <summary>Draw <paramref name="draw"/> is still the one that the state waits for.</summary>
    private bool Current(long draw) => phase is Phase.Drawing drawing && drawing.Draw == draw;

    /// <summary>The window closed: the icon that Windows was given goes, and later calls show nothing.</summary>
    public void Dispose()
    {
        var was = phase;
        phase = new Phase.Disposed();
        switch (was)
        {
            case Phase.Showing showing:
                Free(showing.On.Icon);
                break;
            case Phase.Drawing drawing:
                Free(drawing.On.Icon);
                break;
        }
    }

    private static void Free(IntPtr icon)
    {
        if (icon != IntPtr.Zero) DestroyIcon(icon);
    }

    private static ITaskbarList3 Make()
    {
        var list = (ITaskbarList3)new TaskbarList();
        list.HrInit();
        return list;
    }

    /// <summary>An icon from premultiplied BGRA pixels: a 32-bit colour bitmap with its alpha, and an empty mask; zero when
    /// Windows gives no bitmap.</summary>
    private static IntPtr Icon(byte[] bgra, int width, int height)
    {
        var info = new BitmapInfo { Size = 40, Width = width, Height = -height, Planes = 1, BitCount = 32 };
        var color = CreateDIBSection(IntPtr.Zero, ref info, 0, out var bits, IntPtr.Zero, 0);
        // No bitmap from Windows: no icon, and no copy into an address that Windows did not give.
        if (color == IntPtr.Zero || bits == IntPtr.Zero)
        {
            if (color != IntPtr.Zero) DeleteObject(color);
            return IntPtr.Zero;
        }
        Marshal.Copy(bgra, 0, bits, bgra.Length);
        var mask = CreateBitmap(width, height, 1, 1, IntPtr.Zero);
        var icon = new IconInfo { IsIcon = true, Mask = mask, Color = color };
        var handle = CreateIconIndirect(ref icon);
        DeleteObject(color);
        DeleteObject(mask);
        return handle;
    }

    [ComImport, Guid("56FDF344-FD6D-11d0-958A-006097C9A090"), ClassInterface(ClassInterfaceType.None)]
    private class TaskbarList { }

    [ComImport, Guid("ea1afb91-9e28-4b86-90e9-9e9f8a5eefaf"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ITaskbarList3
    {
        void HrInit();
        void AddTab(IntPtr window);
        void DeleteTab(IntPtr window);
        void ActivateTab(IntPtr window);
        void SetActiveAlt(IntPtr window);
        void MarkFullscreenWindow(IntPtr window, [MarshalAs(UnmanagedType.Bool)] bool fullscreen);
        void SetProgressValue(IntPtr window, ulong completed, ulong total);
        void SetProgressState(IntPtr window, int flags);
        void RegisterTab(IntPtr tab, IntPtr main);
        void UnregisterTab(IntPtr tab);
        void SetTabOrder(IntPtr tab, IntPtr before);
        void SetTabActive(IntPtr tab, IntPtr main, uint reserved);
        void ThumbBarAddButtons(IntPtr window, uint count, IntPtr buttons);
        void ThumbBarUpdateButtons(IntPtr window, uint count, IntPtr buttons);
        void ThumbBarSetImageList(IntPtr window, IntPtr images);
        void SetOverlayIcon(IntPtr window, IntPtr icon, [MarshalAs(UnmanagedType.LPWStr)] string? description);
        void SetThumbnailTooltip(IntPtr window, [MarshalAs(UnmanagedType.LPWStr)] string? tip);
        void SetThumbnailClip(IntPtr window, IntPtr clip);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct BitmapInfo
    {
        public int Size;
        public int Width;
        public int Height;
        public short Planes;
        public short BitCount;
        public int Compression;
        public int SizeImage;
        public int XPelsPerMeter;
        public int YPelsPerMeter;
        public int ClrUsed;
        public int ClrImportant;
        public int Colors;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct IconInfo
    {
        [MarshalAs(UnmanagedType.Bool)] public bool IsIcon;
        public int HotspotX;
        public int HotspotY;
        public IntPtr Mask;
        public IntPtr Color;
    }

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateDIBSection(IntPtr dc, ref BitmapInfo info, uint usage, out IntPtr bits, IntPtr section, uint offset);

    [DllImport("gdi32.dll")]
    private static extern IntPtr CreateBitmap(int width, int height, uint planes, uint bitCount, IntPtr bits);

    [DllImport("gdi32.dll")]
    private static extern bool DeleteObject(IntPtr handle);

    [DllImport("user32.dll")]
    private static extern IntPtr CreateIconIndirect(ref IconInfo icon);

    [DllImport("user32.dll")]
    private static extern bool DestroyIcon(IntPtr icon);
}
