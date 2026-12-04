using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Threading.Tasks;
using Founderizer.Core;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;

namespace Founderizer.Windows.Fleet;

/// <summary>The notification of a new request (picture 10 of the second set, the Mac's FleetNotifications): Windows' own
/// notification for the app, its header with the product's mark and name, the asking agent as its title and the
/// request's title as its text, and no buttons. The store says which are due, once each, also while the window is
/// behind (OwnerStore.Notified); a shown one goes when its request is no longer open; a press opens Needs you at that
/// request (Screens.NoticeTarget), or only brings the window to the front. A press while the app is closed makes Windows
/// start it: the start reads the press (the Windows App SDK's activation of the kind AppNotification) and opens that
/// request once the store has a reading. The manager's warning (a notice with no request) waits for the owner's word,
/// so none is shown.</summary>
internal sealed class WindowsNotices
{
    private readonly DispatcherQueue ui;
    private readonly Func<StoreState> state;
    private readonly Action<long?> open;
    private readonly Dictionary<string, Notice> shown = new();
    private readonly IFleetSource source;
    private IDictionary<string, string>? waiting;

    /// <summary>**Where the notices are with Windows**: one closed state, which only <see cref="Register"/> and
    /// <see cref="Stop"/> move, on the window's thread. New, then Registered or NotRegistered, then Stopped, which
    /// nothing leaves: the listeners of the store and of Windows are attached from the first two moves and detached at
    /// Stop, so that nothing of a closed window shows or opens a notification.</summary>
    private enum Phase
    {
        /// <summary>Made: the store's listener is attached, Windows' is not.</summary>
        New,
        /// <summary>Windows took the app: both listeners are attached, and notifications show.</summary>
        Registered,
        /// <summary>Windows refused the app: no notification shows, and Windows' listener is detached again.</summary>
        NotRegistered,
        /// <summary>The window closed: no listener is attached, and nothing shows or opens.</summary>
        Stopped,
    }

    private Phase phase = Phase.New;

    /// <summary>Notifications show: Windows took the app, and the window has not closed.</summary>
    private bool Registered => phase == Phase.Registered;

    public WindowsNotices(IFleetSource source, DispatcherQueue ui, Func<StoreState> state, Action<long?> open)
    {
        this.source = source;
        this.ui = ui;
        this.state = state;
        this.open = open;
        source.Notified += Notified;
    }

    private void Notified(object? sender, IReadOnlyList<Notice> due) => ui.Enqueue(() => Show(due));

    /// <summary>Registers the app with Windows' notifications as the window opens: a press goes to this app while it runs
    /// (the handler comes before Register, so that Windows starts no second app for it), and a start that a press
    /// made opens its request.</summary>
    public void Register()
    {
        if (phase != Phase.New) return;
        AppNotificationManager.Default.NotificationInvoked += Invoked;
        try
        {
            AppNotificationManager.Default.Register();
            phase = Phase.Registered;
        }
        catch (Exception e) when (e is COMException or InvalidOperationException or UnauthorizedAccessException)
        {
            AppNotificationManager.Default.NotificationInvoked -= Invoked;
            phase = Phase.NotRegistered;
            Readings.Note("notifications: not registered: " + e.Message);
            return;
        }
        // A press while the app is closed starts the launcher of an install (the build that is current then), or this
        // program when it runs from no install.
        try
        {
            var program = Update.Updater.ThisInstall() is { } install ? install.Folder.Launcher : Environment.ProcessPath;
            if (program is not null && Install.WindowsEntries.PointActivator(program) is { } before)
                Readings.Note($"notifications: a press while the app is closed starts {program} (it named {before})");
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            Readings.Note("notifications: the program of a press was not written: " + e.Message);
        }
        try
        {
            var started = Microsoft.Windows.AppLifecycle.AppInstance.GetCurrent().GetActivatedEventArgs();
            if (started.Kind == Microsoft.Windows.AppLifecycle.ExtendedActivationKind.AppNotification &&
                started.Data is AppNotificationActivatedEventArgs press)
            {
                // Its request opens with the store's next state that has a reading (Prune), after the window chose
                // its first page, so that the first page does not cover it.
                Readings.Note("started by a notification");
                waiting = press.Arguments;
            }
        }
        catch (COMException e)
        {
            Readings.Note("notifications: the start's kind was not read: " + e.Message);
        }
    }

    /// <summary>The header's name and the product's mark (a picture that the window drew of it, in the app's own folder,
    /// <paramref name="mark"/>).</summary>
    public void Header(string mark)
    {
        if (!Registered) return;
        // Windows takes the header's name and picture of an app that is not packaged from its identity's key in the
        // user's part of the registry. (Register's own name and picture refuse a file's address: ERROR_INVALID_NAME.)
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(Install.WindowsEntries.IdentityKey, writable: true);
            key.SetValue("DisplayName", "Founderizer");
            key.SetValue("IconUri", mark);
        }
        catch (Exception e) when (e is UnauthorizedAccessException or IOException or System.Security.SecurityException)
        {
            Readings.Note("notifications: the header's name and mark were not written: " + e.Message);
        }
    }

    /// <summary>The window closed: the listeners go, and Windows forgets the app's registration. A second call does
    /// nothing.</summary>
    public void Stop()
    {
        if (phase == Phase.Stopped) return;
        var was = phase;
        phase = Phase.Stopped;
        source.Notified -= Notified;
        waiting = null;
        if (was != Phase.Registered) return;
        AppNotificationManager.Default.NotificationInvoked -= Invoked;
        try { AppNotificationManager.Default.Unregister(); } catch (COMException) { }
    }

    private void Show(IReadOnlyList<Notice> due)
    {
        if (!Registered) return;
        foreach (var notice in due)
        {
            if (notice.Need is not { } need) continue;
            var (tag, group) = Ids(notice);
            var toast = new AppNotificationBuilder()
                .AddArgument("need", need.ToString(CultureInfo.InvariantCulture))
                .AddArgument("context", notice.Context)
                .AddText(notice.Title)
                .AddText(notice.Body)
                .BuildNotification();
            toast.Tag = tag;
            toast.Group = group;
            try
            {
                AppNotificationManager.Default.Show(toast);
                shown[notice.Tag] = notice;
                Readings.Note($"notification: {notice.Title} · {notice.Body}");
            }
            catch (COMException e)
            {
                Readings.Note("notification not shown: " + e.Message);
            }
        }
    }

    /// <summary>Takes away the shown notifications whose request is no longer open; opens the request of a press that
    /// started the app, once the store has a reading.</summary>
    public void Prune(StoreState s)
    {
        if (phase == Phase.Stopped) return;
        if (waiting is { } press && s.Fleet is not null)
        {
            waiting = null;
            Pressed(press);
        }
        if (shown.Count == 0 || s.Hub is not { } hub || s.Fleet is not { } fleet) return;
        // A request that the reading can have left out keeps its notification (Notifications.Stays).
        foreach (var gone in shown.Keys.Where(tag => !Notifications.Stays(hub, fleet, shown[tag])).ToList())
        {
            var (tag, group) = Ids(shown[gone]);
            shown.Remove(gone);
            _ = AppNotificationManager.Default.RemoveByTagAndGroupAsync(tag, group).AsTask();
        }
    }

    /// <summary>Windows takes a tag and a group of at most 64 characters each: the request's number, and the hub's
    /// context cut to 64.</summary>
    private static (string Tag, string Group) Ids(Notice notice) =>
        ((notice.Need ?? 0).ToString(CultureInfo.InvariantCulture), notice.Context.Length > 64 ? notice.Context[..64] : notice.Context);

    private void Invoked(AppNotificationManager sender, AppNotificationActivatedEventArgs args) =>
        ui.Enqueue(() => { if (phase != Phase.Stopped) Pressed(args.Arguments); });

    /// <summary>A press on a notification: Needs you at its request while the reading still lists it, else only the
    /// window to the front. Before the store's first reading (a start that the press made), it waits for that reading.</summary>
    public void Pressed(IDictionary<string, string> arguments)
    {
        if (phase == Phase.Stopped) return;
        if (state().Fleet is null && arguments.ContainsKey("need"))
        {
            waiting = arguments;
            Readings.Note("notification pressed: waits for the first reading");
            return;
        }
        long? target = null;
        if (arguments.TryGetValue("need", out var text) && long.TryParse(text, NumberStyles.None, CultureInfo.InvariantCulture, out var need) &&
            arguments.TryGetValue("context", out var context))
        {
            target = Screens.NoticeTarget(state(), new Notice(context, need, "", ""));
        }
        Readings.Note("notification pressed: " + (target is { } t ? "Needs you at request " + t : "the window to the front"));
        open(target);
    }

    /// <summary>The product's mark as a picture for Windows' notification header, drawn by the window from its own mark
    /// (the title bar's), into the app's folder.</summary>
    public static async Task<string?> MarkFile(FrameworkElement mark, string folder)
    {
        try
        {
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(mark, 64, 64);
            var pixels = (await bitmap.GetPixelsAsync()).ToArray();
            var path = Path.Combine(folder, "mark.png");
            Directory.CreateDirectory(folder);
            File.WriteAllBytes(path, Png.Encode(pixels, bitmap.PixelWidth, bitmap.PixelHeight));
            return path;
        }
        catch (Exception e) when (e is COMException or IOException or UnauthorizedAccessException or ArgumentException)
        {
            Readings.Note("mark: " + e.Message);
            return null;
        }
    }
}

/// <summary>A PNG of premultiplied BGRA pixels (RenderTargetBitmap's), with Windows' zlib from .NET.</summary>
internal static class Png
{
    public static byte[] Encode(byte[] bgra, int width, int height)
    {
        var raw = new byte[height * (width * 4 + 1)];
        for (int y = 0; y < height; y++)
        {
            raw[y * (width * 4 + 1)] = 0;
            for (int x = 0; x < width; x++)
            {
                int s = (y * width + x) * 4, d = y * (width * 4 + 1) + 1 + x * 4;
                byte a = bgra[s + 3];
                // Back from premultiplied alpha.
                raw[d] = a == 0 ? (byte)0 : (byte)Math.Min(255, bgra[s + 2] * 255 / a);
                raw[d + 1] = a == 0 ? (byte)0 : (byte)Math.Min(255, bgra[s + 1] * 255 / a);
                raw[d + 2] = a == 0 ? (byte)0 : (byte)Math.Min(255, bgra[s] * 255 / a);
                raw[d + 3] = a;
            }
        }
        using var output = new MemoryStream();
        output.Write([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
        var header = new byte[13];
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(header, width);
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(header.AsSpan(4), height);
        header[8] = 8; header[9] = 6;
        Chunk(output, "IHDR", header);
        using (var packed = new MemoryStream())
        {
            using (var zlib = new System.IO.Compression.ZLibStream(packed, System.IO.Compression.CompressionLevel.Optimal, leaveOpen: true))
                zlib.Write(raw);
            Chunk(output, "IDAT", packed.ToArray());
        }
        Chunk(output, "IEND", []);
        return output.ToArray();
    }

    private static void Chunk(Stream output, string type, byte[] data)
    {
        Span<byte> length = stackalloc byte[4];
        System.Buffers.Binary.BinaryPrimitives.WriteInt32BigEndian(length, data.Length);
        output.Write(length);
        var typed = new byte[4 + data.Length];
        System.Text.Encoding.ASCII.GetBytes(type).CopyTo(typed, 0);
        data.CopyTo(typed, 4);
        output.Write(typed);
        System.Buffers.Binary.BinaryPrimitives.WriteUInt32BigEndian(length, Crc(typed));
        output.Write(length);
    }

    private static uint[]? table;

    /// <summary>PNG's CRC-32 (ISO 3309), over a chunk's type and data.</summary>
    private static uint Crc(byte[] bytes)
    {
        if (table is null)
        {
            table = new uint[256];
            for (uint n = 0; n < 256; n++)
            {
                uint c = n;
                for (int k = 0; k < 8; k++) c = (c & 1) != 0 ? 0xEDB88320u ^ (c >> 1) : c >> 1;
                table[n] = c;
            }
        }
        uint crc = 0xFFFFFFFFu;
        foreach (var b in bytes) crc = table[(crc ^ b) & 0xFF] ^ (crc >> 8);
        return crc ^ 0xFFFFFFFFu;
    }
}
