using System;
using System.Runtime.InteropServices;
using Founderizer.Core;
using Founderizer.Owner.Vault;
using Founderizer.Windows.Fleet;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Windows.UI;

namespace Founderizer.Windows.Pages.Cards;

/// <summary>**The guard of a pasted key** (the Mac's <c>KeyPasteGuard</c>; PC piece U5d, a ported Mac element): Ctrl+V, the
/// menu's Paste or Shift+Insert in a box that the owner writes in, while the hub keeps secrets, with a text on the clipboard
/// that looks like a key (<see cref="KeyInText"/>): nothing is pasted, and the box's hold asks him what to do with it
/// (<see cref="KeyHold.Pasted"/>): "Paste it anyway" pastes it and lets it go, "Save it as a secret" puts it into the
/// secure form over the window. Every other paste goes on as Windows does it. The clipboard is read here and nothing of it
/// is kept: his choice reads it again.
///
/// The text is read in the paste itself, with Windows' own clipboard calls (<c>CF_UNICODETEXT</c>), because the paste is
/// decided before it returns, and WinUI reads the clipboard only later. A clipboard that another program holds open, or a
/// text over the Mac's 100,000 characters, is no key here: the paste goes on, and the hold of the box's words takes a key
/// that came in (<see cref="KeyHold.Of"/>).</summary>
internal sealed class PasteGuard
{
    private readonly TextBox box;
    private readonly Func<KeyHoldModel?> watch;

    /// <summary>The hold of a paste that did not happen, until his choice; null while none waits.</summary>
    public KeyHoldModel? Held { get; private set; }

    /// <summary>A paste was held, or his choice ended the hold.</summary>
    public event Action? Changed;

    /// <param name="watch">The hold of a paste for this box now, or null: the hub keeps no secrets, and the guard watches
    /// nothing.</param>
    public PasteGuard(TextBox box, Func<KeyHoldModel?> watch)
    {
        this.box = box;
        this.watch = watch;
        box.Paste += Pasted;
    }

    private void Pasted(object sender, TextControlPasteEventArgs e)
    {
        if (e.Handled || watch() is not { } hold) return;
        if (!KeyCut.Holds(Clipboard())) return;
        e.Handled = true;
        Held = hold;
        Changed?.Invoke();
    }

    /// <summary>"Paste it anyway": the clipboard's text, read now, at the cursor, and the hold goes. The whole text, within its
    /// block (the readers of U5d, round 2): a clipboard that took a longer text before the press is not cut.</summary>
    public void PasteAnyway()
    {
        Held = null;
        if (Clipboard(int.MaxValue) is { } text) Insert(box, text);
        Changed?.Invoke();
    }

    /// <summary>"Save it as a secret": the key of the clipboard's text, read now (null when it holds none any more), to
    /// <paramref name="save"/>; the hold goes only once the card opened with it (the readers of U5d), and stays for his next
    /// choice else.</summary>
    public bool TakeKey(Func<string?, bool> save)
    {
        if (!save(KeyCut.Of(Clipboard()))) return false;
        Held = null;
        Changed?.Invoke();
        return true;
    }

    /// <summary>The words go from the box (its Send, another request): no hold of a paste stands over an empty box.</summary>
    public void Drop()
    {
        if (Held is null) return;
        Held = null;
        Changed?.Invoke();
    }

    /// <summary>Words at the cursor, in the place of what is selected, as a paste puts them.</summary>
    internal static void Insert(TextBox box, string text)
    {
        // A box that takes new lines (a composer) keeps one character for each line end, so the caret counts them so.
        text = box.AcceptsReturn ? BoxDraft.Lines(text) : text.Replace("\r\n", " ").Replace('\n', ' ').Replace('\r', ' ');
        int start = box.SelectionStart;
        box.SelectedText = text;
        box.SelectionStart = start + text.Length;
        box.SelectionLength = 0;
    }

    // ---------------------------------------------------------------- Windows' clipboard, read in the paste

    private const uint UnicodeText = 13;     // CF_UNICODETEXT

    /// <summary>The clipboard's text now, or null: no text, or a clipboard that another program holds open. At most
    /// <paramref name="most"/> characters: one over the Mac's 100,000 is enough to say that a text is too long to be a key.</summary>
    internal static string? Clipboard(int most = KeyCut.Most + 1)
    {
        if (!IsClipboardFormatAvailable(UnicodeText) || !OpenClipboard(IntPtr.Zero)) return null;
        try
        {
            var data = GetClipboardData(UnicodeText);
            if (data == IntPtr.Zero) return null;
            var at = GlobalLock(data);
            if (at == IntPtr.Zero) return null;
            try
            {
                // **No read past the clipboard's block** (the readers of U5d): another program writes it, maybe with no NUL
                // at its end, so the read takes at most the block's own size, and ends at its first NUL.
                var length = (int)Math.Min((long)(GlobalSize(data) / 2), most);
                var text = Marshal.PtrToStringUni(at, length);
                var end = text.IndexOf('\0');
                return end >= 0 ? text[..end] : text;
            }
            finally
            {
                GlobalUnlock(data);
            }
        }
        finally
        {
            CloseClipboard();
        }
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool IsClipboardFormatAvailable(uint format);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool OpenClipboard(IntPtr owner);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool CloseClipboard();

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr GetClipboardData(uint format);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr GlobalLock(IntPtr memory);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GlobalUnlock(IntPtr memory);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern nuint GlobalSize(IntPtr memory);
}

/// <summary>**Save a secret, over the window** (the Mac's <c>SecretFormCard</c>): from "Save it as a secret" of the hold of a
/// key, in a chat's box, a request's answer box or its field of Needs clarification. One card of 560 over the window's
/// page, dimmed under it: "Save a secret", one line that says where the key goes and who gets its name, and the secure
/// form of Add secret with the key in its field (<see cref="KeyFormView"/>, <see cref="KeyFormAt.Sheet"/>). The chat's
/// agent gets the secret's name, its reference and who holds it in a message of the owner's, never its value. Cancel, Esc
/// and Done close it, and its fields are empty from there. One card at a time: a second press while one stands brings
/// nothing new.</summary>
internal static class SecretSheet
{
    private static Popup? open;

    /// <summary>"Save it as a secret" of the hold of a key in a box whose words go to <paramref name="agent"/>: Save a secret
    /// with the key (none, where none was left to take: the form opens empty, as the Mac's), and the chat's agent gets the
    /// secret's name, where the owner has a chat with it. Nothing where the source gives no form.</summary>
    /// <returns>The card opened with it: only then do his words or the clipboard's hold let the key go.</returns>
    public static bool Save(FrameworkElement from, IFleetSource source, string agent, string? key)
    {
        if (source is not IKeyForms forms) return false;
        var s = source.State;
        return Open(from, forms, s, new SecretPreset { Tell = s.Fleet?.CanChat(agent) == true ? agent : null, Key = key });
    }

    /// <summary>The card over the window of <paramref name="from"/>: its form from <paramref name="forms"/>, for
    /// <paramref name="preset"/> (the key, and the chat's agent that gets its name), on the store's hub of
    /// <paramref name="s"/>. False: nothing opened (a hub with no form, a window that is not there, a card that stands).</summary>
    public static bool Open(FrameworkElement from, IKeyForms forms, StoreState s, SecretPreset preset)
    {
        if (open is { IsOpen: true } || from.XamlRoot is not { } root || s.Hub is not { } hub || s.Fleet?.Db is not { } db ||
            forms.Make(preset) is not { } form)
            return false;
        var hold = new KeyFormShelf.Hold(form);
        var view = new KeyFormView(KeyFormAt.Sheet);
        var title = Look.Words(KeyCardWords.SaveASecret, 14, 20, semibold: true);
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetHeadingLevel(title, Microsoft.UI.Xaml.Automation.Peers.AutomationHeadingLevel.Level1);
        var line = Look.Words(preset.Tell is { } agent ? KeyCardWords.GoesStraight(s.Names.Label(agent)) : KeyCardWords.NoAgentSees,
                              12, 16, Look.Muted);
        var card = Look.Card(new StackPanel
        {
            Spacing = 16,
            Children = { new StackPanel { Spacing = 4, Children = { title, line } }, view },
        }, new Thickness(22));
        card.Width = 560;
        card.HorizontalAlignment = HorizontalAlignment.Center;
        card.VerticalAlignment = VerticalAlignment.Center;
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetAutomationId(card, "secret-form-card");
        var scroll = new ScrollViewer
        {
            Content = card,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            HorizontalScrollMode = ScrollMode.Disabled,
            Padding = new Thickness(24),
        };
        var dim = new Grid
        {
            Width = root.Size.Width,
            Height = root.Size.Height,
            Background = Look.Brush(Color.FromArgb(0x80, 0, 0, 0)),
            Children = { scroll },
        };
        var popup = new Popup { XamlRoot = root, Child = dim, IsLightDismissEnabled = false };
        void Fit(XamlRoot sender, XamlRootChangedEventArgs e)
        {
            dim.Width = sender.Size.Width;
            dim.Height = sender.Size.Height;
        }
        root.Changed += Fit;
        void Close()
        {
            hold.Form.Close();
            // its boxes empty with the form, also while the card is no longer drawn (the readers of U5d, MUST 2)
            view.Release();
            root.Changed -= Fit;
            popup.IsOpen = false;
            if (ReferenceEquals(open, popup)) open = null;
        }
        view.Ended += Close;
        dim.KeyDown += (_, e) =>
        {
            // Esc is Cancel, as the Mac's card takes it, while nothing runs
            if (e.Key != global::Windows.System.VirtualKey.Escape || hold.Form.Busy) return;
            e.Handled = true;
            Close();
        };
        view.Show(hold, forms.Drafts, hub, db, details: true, n => s.Names.Label(n),
                  n => s.Agent(n) is null ? null : MarkLook.Of(s.MarkOf(n), AgentState.Online, moves: false));
        open = popup;
        popup.IsOpen = true;
        return true;
    }
}
