using System;
using System.Collections.Generic;
using System.Numerics;
using Founderizer.Core;
using Founderizer.Windows.Fleet;
using Microsoft.UI.Composition;
using Microsoft.UI.System;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Hosting;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Windows.UI.ViewManagement;

namespace Founderizer.Windows.Marks;

/// <summary>**A Soft Foundry icon** (the owner's yes of 5 December 2026 to P2 and P3; the library's
/// <see cref="SoftFoundryIcons"/>): each part of the icon one path in its square of 24, scaled to the side, in its
/// layer's paint. At rest the body has its matte gradient; lit (its row under the pointer, or its page shown) the body
/// takes its tone's gradient over 0.2 s, or over 0.12 s where Windows' animation effects are off. A press squishes it
/// once (sf-styles.css's sf-squish), and so does the pointer that comes into a row that lights it, only while animation
/// effects are on. In a contrast theme the rest gradient is lighter and the body has its 0.75-pixel contour. The
/// compositor runs the fades and the squish, so nothing runs at rest.</summary>
public sealed class SoftFoundryGlyph : Grid
{
    private static readonly UISettings Settings = new();

    private readonly SoftFoundryIcon icon;
    private readonly double side;
    /// <summary>Each part whose paint changes when the icon lights, with its lit copy over it. At rest the part shows
    /// alone, lit its copy alone: a part's edge never shows around its copy, and a contrast theme's contour is one line.</summary>
    private readonly List<(UIElement Idle, UIElement Lit)> pairs = new();
    private bool selected, hovered, lit, contrast;
    /// <summary>The fades begun: a fade's end that a later fade, a draw or an unload passed settles nothing.</summary>
    private long fades;
    /// <summary>A fade ran in the lit copies' visuals since they last settled.</summary>
    private bool faded;
    /// <summary>The window's contrast theme, while the icon is in a window.</summary>
    private ThemeSettings? theme;
    /// <summary>The icon's own visual, once a squish took it.</summary>
    private Visual? squished;
    private ButtonBase? followed, attached;
    private bool lightsOnHover;
    private long? visibilityToken;

    /// <param name="mirrored">Left to right: Forward is Back mirrored.</param>
    public SoftFoundryGlyph(SoftFoundryIconId id, double side, bool mirrored = false)
    {
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(side);
        icon = mirrored ? SoftFoundryIcons.Of(id).Mirrored() : SoftFoundryIcons.Of(id);
        this.side = side;
        Width = Height = side;
        IsHitTestVisible = false;
        Loaded += (_, _) =>
        {
            // WinUI's own contrast setting of the window: Windows.UI.ViewManagement's AccessibilitySettings gives its
            // change only to a CoreWindow, which this unpackaged app has not.
            if (theme is null && XamlRoot?.ContentIslandEnvironment is { AppWindowId.Value: not 0 } place)
            {
                theme = ThemeSettings.CreateForWindowId(place.AppWindowId);
                theme.Changed += ContrastChanged;
            }
            Attach();
            if ((theme?.HighContrast ?? false) != contrast) Build();
        };
        Unloaded += (_, _) =>
        {
            Detach();
            if (theme is { } settings)
            {
                settings.Changed -= ContrastChanged;
                theme = null;
            }
            // No pointer is over an icon that left the window, and a squish ends at its rest.
            hovered = false;
            lit = selected;
            Settle();
            if (squished is { } visual)
            {
                visual.StopAnimation("Scale");
                visual.Scale = Vector3.One;
            }
        };
        Build();
    }

    /// <summary>Its page is the one that shows: it stays lit.</summary>
    public bool Selected
    {
        get => selected;
        set
        {
            selected = value;
            Light();
        }
    }

    /// <summary>**The icon of a button**: dimmed while the button cannot be pressed (0.45, as the Mac's icon buttons: its
    /// paint is its own, which the style's disabled colour does not reach), squished by a press, and, where
    /// <paramref name="lightsOnHover"/> (a row of the pane, the approved page's nav-row), lit while the pointer is over
    /// it, with a squish as the pointer comes. In the title bar the button's own fill answers the pointer. The icon
    /// takes the button's events only while it is in a window, and from the last button that it follows: a button that
    /// outlives its icon keeps no hold of it.</summary>
    public void Follow(ButtonBase button, bool lightsOnHover)
    {
        Detach();
        // The pointer that was over the button it followed is not over this one, and that button's exit no longer comes.
        if (followed is not null) Hover(false);
        followed = button;
        this.lightsOnHover = lightsOnHover;
        EnabledChanged(button, null);
        if (IsLoaded) Attach();
    }

    private void Attach()
    {
        if (attached is not null || followed is not { } button) return;
        attached = button;
        EnabledChanged(button, null);
        button.IsEnabledChanged += EnabledChanged;
        button.Click += Pressed;
        if (!lightsOnHover) return;
        button.PointerEntered += Entered;
        button.PointerExited += Left;
        button.PointerCanceled += Left;
        visibilityToken = button.RegisterPropertyChangedCallback(VisibilityProperty, VisibilityChanged);
    }

    private void Detach()
    {
        if (attached is not { } button) return;
        attached = null;
        button.IsEnabledChanged -= EnabledChanged;
        button.Click -= Pressed;
        if (visibilityToken is not { } token) return;
        button.PointerEntered -= Entered;
        button.PointerExited -= Left;
        button.PointerCanceled -= Left;
        button.UnregisterPropertyChangedCallback(VisibilityProperty, token);
        visibilityToken = null;
    }

    /// <summary>A button that cannot be pressed dims its icon, and takes no pointer, so the pointer's light goes too.</summary>
    private void EnabledChanged(object sender, DependencyPropertyChangedEventArgs? args)
    {
        var button = (ButtonBase)sender;
        Opacity = button.IsEnabled ? 1 : 0.45;
        if (!button.IsEnabled) Hover(false);
    }

    /// <summary>A collapsed row gives no pointer's exit: Needs you goes while the pointer is over it.</summary>
    private void VisibilityChanged(DependencyObject sender, DependencyProperty property)
    {
        if (((UIElement)sender).Visibility == Visibility.Collapsed) Hover(false);
    }

    private void Entered(object sender, PointerRoutedEventArgs e)
    {
        if (!((ButtonBase)sender).IsEnabled) return;
        Hover(true);
        Squish();
    }

    private void Left(object sender, PointerRoutedEventArgs e) => Hover(false);

    private void Pressed(object sender, RoutedEventArgs e) => Squish();

    private void Hover(bool over)
    {
        hovered = over;
        Light();
    }

    /// <summary>A contrast theme came or went: the icon draws again in its paints.</summary>
    private void ContrastChanged(ThemeSettings sender, object? args) => DispatcherQueue?.Enqueue(() =>
    {
        if (IsLoaded && theme is { } settings && settings.HighContrast != contrast) Build();
    });

    private void Build()
    {
        contrast = theme?.HighContrast ?? false;
        Children.Clear();
        pairs.Clear();
        faded = false;
        // The contour of 0.75 pixels in the square's own units, at any side.
        double contour = contrast ? SoftFoundryIcons.ContourWidth * SoftFoundryIcons.Side / side : 0;
        var square = new Canvas { Width = SoftFoundryIcons.Side, Height = SoftFoundryIcons.Side };
        foreach (var part in icon.Parts)
        {
            var rest = SoftFoundryIcons.Paint(part.Layer, icon.Tone, lit: false, contrast);
            var drawn = Draw(part, rest, contour);
            square.Children.Add(drawn);
            var shining = SoftFoundryIcons.Paint(part.Layer, icon.Tone, lit: true, contrast);
            if (shining == rest) continue;
            var twin = Draw(part, shining, contour);
            pairs.Add((drawn, twin));
            square.Children.Add(twin);
        }
        Children.Add(new Viewbox { Width = side, Height = side, Child = square });
        Settle();
    }

    /// <summary>Lit while selected or under the pointer: each lit copy fades in or out over its part. The part stays
    /// whole under its copy while the copy fades, so the body goes from one gradient to the other as sf-styles.css's
    /// "fill 200ms ease" does (two layers that fade against each other let the row's ground through at the middle, a
    /// quarter of it), and goes when the copy is whole. A fade from rest starts at its own first value, not at the
    /// visual's, which a copy that was collapsed may not have yet; a fade that turns back starts where the last one is.</summary>
    private void Light()
    {
        var next = selected || hovered;
        if (next == lit) return;
        lit = next;
        if (!IsLoaded || pairs.Count == 0)
        {
            Settle();
            return;
        }
        var mine = ++fades;
        bool midFade = faded;
        faded = true;
        var c = ElementCompositionPreview.GetElementVisual(pairs[0].Lit).Compositor;
        bool effects = Settings.AnimationsEnabled;
        // CSS's "ease", and the catalog's reduceMotion "ease-out"
        var ease = effects
            ? c.CreateCubicBezierEasingFunction(new Vector2(0.25f, 0.1f), new Vector2(0.25f, 1))
            : c.CreateCubicBezierEasingFunction(new Vector2(0, 0), new Vector2(0.58f, 1));
        var batch = c.CreateScopedBatch(CompositionBatchTypes.Animation);
        foreach (var (rest, twin) in pairs)
        {
            rest.Visibility = Visibility.Visible;
            twin.Visibility = Visibility.Visible;
            var fade = c.CreateScalarKeyFrameAnimation();
            if (midFade) fade.InsertExpressionKeyFrame(0, "this.StartingValue");
            else fade.InsertKeyFrame(0, lit ? 0 : 1);
            fade.InsertKeyFrame(1, lit ? 1 : 0, ease);
            fade.Duration = TimeSpan.FromSeconds(effects ? SoftFoundryIcons.FadeSeconds : SoftFoundryIcons.ReduceMotionSeconds);
            ElementCompositionPreview.GetElementVisual(twin).StartAnimation("Opacity", fade);
        }
        batch.End();
        batch.OnCompleted(() => DispatcherQueue?.Enqueue(() =>
        {
            if (mine == fades && IsLoaded) Settle();
        }));
    }

    /// <summary>Each part as the icon's light leaves it: the part alone at rest, its lit copy alone lit, in XAML's
    /// visibility. XAML's opacity of both stays 1 (as KeyCard's white check): XAML writes an opacity that it set into the
    /// element's visual at its next commit, over the fade, and draws no element whose opacity is 0, so the copy would not
    /// fade in. Where a fade stops, the visual is whole again. A fade still on its way settles nothing after this.</summary>
    private void Settle()
    {
        fades++;
        foreach (var (rest, twin) in pairs)
        {
            rest.Visibility = lit ? Visibility.Collapsed : Visibility.Visible;
            twin.Visibility = lit ? Visibility.Visible : Visibility.Collapsed;
            if (!faded) continue;
            var visual = ElementCompositionPreview.GetElementVisual(twin);
            visual.StopAnimation("Opacity");
            visual.Opacity = 1;
        }
        faded = false;
    }

    /// <summary>sf-squish: wider and lower, then narrower and higher, then at rest, over 0.46 s about the icon's middle,
    /// each step on the catalog's spring (motion.spring, "cubic-bezier(0.34, 1.48, 0.64, 1)", which CSS gives each step
    /// of sf-squish); nothing where Windows' animation effects are off (the catalog's reduceMotion has no motion of the
    /// shape).</summary>
    private void Squish()
    {
        if (!IsLoaded || !Settings.AnimationsEnabled) return;
        var visual = squished ??= ElementCompositionPreview.GetElementVisual(this);
        var c = visual.Compositor;
        visual.CenterPoint = new Vector3((float)(side / 2), (float)(side / 2), 0);
        var spring = c.CreateCubicBezierEasingFunction(new Vector2(0.34f, 1.48f), new Vector2(0.64f, 1));
        var squish = c.CreateVector3KeyFrameAnimation();
        squish.InsertKeyFrame(0, Vector3.One);
        squish.InsertKeyFrame(0.30f, new Vector3(1.10f, 0.90f, 1), spring);
        squish.InsertKeyFrame(0.62f, new Vector3(0.95f, 1.06f, 1), spring);
        squish.InsertKeyFrame(1, Vector3.One, spring);
        squish.Duration = TimeSpan.FromSeconds(0.46);
        visual.StartAnimation("Scale", squish);
    }

    /// <summary>A part in a paint: a fill, or a line with round ends and joins; with the contour around the icon's outline
    /// where <paramref name="contour"/> is more than 0.</summary>
    private static Path Draw(SoftFoundryPart part, SoftFoundryPaint paint, double contour)
    {
        // The nonzero fill of SVG ("F1"): XAML's default even-odd fill would cut holes where an outline crosses itself.
        var path = new Path { Data = (Geometry)XamlBindingHelper.ConvertValue(typeof(Geometry), "F1 " + part.Data) };
        if (paint.Stroke > 0)
        {
            path.Stroke = Brush(paint);
            path.StrokeThickness = paint.Stroke;
            path.StrokeStartLineCap = PenLineCap.Round;
            path.StrokeEndLineCap = PenLineCap.Round;
            path.StrokeLineJoin = PenLineJoin.Round;
            return path;
        }
        path.Fill = Brush(paint);
        if (contour > 0 && SoftFoundryIcons.TakesContour(part.Layer))
        {
            path.Stroke = new SolidColorBrush(AgentGlyph.ToColor(SoftFoundryIcons.Contour, 1));
            path.StrokeThickness = contour;
            path.StrokeLineJoin = PenLineJoin.Round;
        }
        return path;
    }

    /// <summary>A paint's brush: its colour, or its gradient along the icon's gradient line, in the square's units, so that
    /// every part of one icon shares one gradient as the approved page draws it.</summary>
    private static Brush Brush(SoftFoundryPaint paint)
    {
        if (paint.Top == paint.Bottom) return new SolidColorBrush(AgentGlyph.ToColor(paint.Top, paint.Opacity));
        var gradient = new LinearGradientBrush
        {
            MappingMode = BrushMappingMode.Absolute,
            StartPoint = new global::Windows.Foundation.Point(SoftFoundryIcons.GradientStart.X, SoftFoundryIcons.GradientStart.Y),
            EndPoint = new global::Windows.Foundation.Point(SoftFoundryIcons.GradientEnd.X, SoftFoundryIcons.GradientEnd.Y),
        };
        gradient.GradientStops.Add(new GradientStop { Color = AgentGlyph.ToColor(paint.Top, paint.Opacity), Offset = 0 });
        gradient.GradientStops.Add(new GradientStop { Color = AgentGlyph.ToColor(paint.Bottom, paint.Opacity), Offset = 1 });
        return gradient;
    }
}
