using System.Diagnostics;
using System.Text.RegularExpressions;
using Avalonia;
using Avalonia.Animation;
using Avalonia.Animation.Easings;
using Avalonia.Controls;
using Avalonia.Controls.Documents;
using Avalonia.Input;
using Avalonia.Layout;
using Avalonia.Media;
using Avalonia.Threading;

namespace Mochinotch.Win;

/// <summary>
/// 인앱 업데이트가 끝나고 새 버전으로 켜진 직후 한 번 뜨는 패치 노트 팝오버.
/// 확인 버튼을 누르거나 Esc를 누르기 전까지 닫히지 않는다.
/// </summary>
sealed class ReleaseNotesWindow : Window
{
    const double Gap = 14;
    static readonly Rgb UpdateOrange = new(1, 0.52, 0.22);
    static readonly Regex InlineToken = new(@"(\*\*[^*]+\*\*|`[^`]+`|\[[^\]]+\]\([^)]+\))", RegexOptions.Compiled);

    readonly Border card;
    readonly TranslateTransform slide = new();
    bool fromTop;

    public ReleaseNotesWindow(PendingReleaseNotes notes, Lang language)
    {
        Title = $"Mochinotch v{notes.Version}";
        Width = 376 + Gap * 2;
        SizeToContent = SizeToContent.Height;
        CanResize = false;
        Topmost = true;
        WindowStartupLocation = WindowStartupLocation.Manual;
        SystemDecorations = SystemDecorations.None;
        Background = Brushes.Transparent;
        TransparencyLevelHint = [WindowTransparencyLevel.Transparent];
        ExtendClientAreaToDecorationsHint = true;
        ExtendClientAreaChromeHints = Avalonia.Platform.ExtendClientAreaChromeHints.NoChrome;
        FontFamily = AppFont.Family;
        ShowInTaskbar = false;

        var contentStack = new StackPanel { Spacing = 14 };
        contentStack.Children.Add(Header(notes, language));
        var blocks = ReleaseNoteBlock.Parse(notes.Body);
        foreach (var section in GroupSections(blocks))
            contentStack.Children.Add(BuildSection(section));

        var scroller = new ScrollViewer
        {
            MaxHeight = 360,
            VerticalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Auto,
            HorizontalScrollBarVisibility = Avalonia.Controls.Primitives.ScrollBarVisibility.Disabled,
            Content = contentStack,
        };

        var layout = new StackPanel { Spacing = 14 };
        layout.Children.Add(scroller);
        layout.Children.Add(Footer(notes, language));

        card = new Border
        {
            Margin = new Thickness(Gap),
            Padding = new Thickness(16, 16, 16, 14),
            CornerRadius = new CornerRadius(16),
            Background = Paint.Brush(new Rgb(0.075, 0.075, 0.082)),
            BorderBrush = Paint.Brush(Rgb.White, 0.1),
            BorderThickness = new Thickness(1),
            BoxShadow = new BoxShadows(new BoxShadow { Blur = 28, OffsetY = 8, Color = Color.FromArgb(120, 0, 0, 0) }),
            Child = layout,
            RenderTransform = slide,
            Opacity = 0,
        };
        Content = card;

        Opened += (_, _) =>
        {
            WindowChrome.Bare(this);
            Dispatcher.UIThread.Post(() =>
            {
                Place();
                slide.Y = fromTop ? -10 : 10;
                var ease = new CubicEaseOut();
                card.Transitions = [new DoubleTransition { Property = OpacityProperty, Duration = TimeSpan.FromSeconds(0.2), Easing = ease }];
                slide.Transitions = [new DoubleTransition { Property = TranslateTransform.YProperty, Duration = TimeSpan.FromSeconds(0.32), Easing = new BackEaseOut() }];
                card.Opacity = 1;
                slide.Y = 0;
            }, DispatcherPriority.Loaded);
        };
        LayoutUpdated += (_, _) =>
        {
            if (IsVisible) Place();
        };
        KeyDown += (_, eventArgs) =>
        {
            if (eventArgs.Key == Key.Escape) Close();
        };
    }

    Control Header(PendingReleaseNotes notes, Lang language)
    {
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
        var image = Bundled.Image("MochinotchIcon.png");
        row.Children.Add(new Border
        {
            Width = 42,
            Height = 42,
            CornerRadius = new CornerRadius(10),
            ClipToBounds = true,
            VerticalAlignment = VerticalAlignment.Center,
            Child = image == null ? null : new Image { Source = image, Stretch = Stretch.UniformToFill },
        });
        var titles = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        titles.Children.Add(new TextBlock
        {
            Text = Copy.Get(Phrase.NotesBadge, language),
            FontSize = 11,
            FontWeight = FontWeight.SemiBold,
            Foreground = Paint.Brush(UpdateOrange),
        });
        var versions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        if (!string.IsNullOrWhiteSpace(notes.Previous))
        {
            versions.Children.Add(new TextBlock
            {
                Text = $"v{notes.Previous}",
                FontSize = 13,
                FontWeight = FontWeight.Medium,
                Foreground = Paint.Brush(Rgb.White, 0.56),
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 2),
            });
            versions.Children.Add(new TextBlock
            {
                Text = "→",
                FontSize = 11,
                FontWeight = FontWeight.Bold,
                Foreground = Paint.Brush(Rgb.White, 0.45),
                VerticalAlignment = VerticalAlignment.Bottom,
                Margin = new Thickness(0, 0, 0, 3),
            });
        }
        versions.Children.Add(new TextBlock
        {
            Text = $"v{notes.Version}",
            FontSize = 20,
            FontWeight = FontWeight.Bold,
            Foreground = Brushes.White,
        });
        titles.Children.Add(versions);
        row.Children.Add(titles);
        return row;
    }

    Control Footer(PendingReleaseNotes notes, Lang language)
    {
        var grid = new Grid { ColumnDefinitions = { new ColumnDefinition(GridLength.Auto), new ColumnDefinition(GridLength.Star) } };
        if (!string.IsNullOrWhiteSpace(notes.Page) && WinUpdate.IsAllowedDownload(notes.Page))
        {
            var linkText = new TextBlock
            {
                Text = Copy.Get(Phrase.NotesPage, language) + " ↗",
                FontSize = 12,
                FontWeight = FontWeight.Medium,
                Foreground = Paint.Brush(Rgb.White, 0.55),
                VerticalAlignment = VerticalAlignment.Center,
            };
            var linkButton = new Border
            {
                Padding = new Thickness(4, 6),
                Background = Brushes.Transparent,
                Cursor = new Cursor(StandardCursorType.Hand),
                Child = linkText,
            };
            linkButton.PointerEntered += (_, _) => linkText.Foreground = Paint.Brush(Rgb.White, 0.9);
            linkButton.PointerExited += (_, _) => linkText.Foreground = Paint.Brush(Rgb.White, 0.55);
            linkButton.PointerPressed += (_, eventArgs) =>
            {
                if (!eventArgs.GetCurrentPoint(linkButton).Properties.IsLeftButtonPressed) return;
                OpenUrl(notes.Page);
                eventArgs.Handled = true;
            };
            grid.Children.Add(linkButton);
        }

        var doneText = new TextBlock
        {
            Text = Copy.Get(Phrase.NotesDone, language),
            FontSize = 12,
            FontWeight = FontWeight.SemiBold,
            Foreground = Paint.Brush(new Rgb(0.06, 0.06, 0.07)),
        };
        var doneButton = new Border
        {
            HorizontalAlignment = HorizontalAlignment.Right,
            Padding = new Thickness(16, 6),
            CornerRadius = new CornerRadius(14),
            Background = Paint.Brush(UpdateOrange),
            Cursor = new Cursor(StandardCursorType.Hand),
            Child = doneText,
        };
        doneButton.PointerEntered += (_, _) => doneButton.Background = Paint.Brush(UpdateOrange, 0.86);
        doneButton.PointerExited += (_, _) => doneButton.Background = Paint.Brush(UpdateOrange, 1);
        doneButton.PointerPressed += (_, eventArgs) =>
        {
            if (!eventArgs.GetCurrentPoint(doneButton).Properties.IsLeftButtonPressed) return;
            Close();
            eventArgs.Handled = true;
        };
        Grid.SetColumn(doneButton, 1);
        grid.Children.Add(doneButton);
        return grid;
    }

    Control BuildSection(Section section)
    {
        var stack = new StackPanel { Spacing = 8 };
        if (!string.IsNullOrEmpty(section.Title))
        {
            stack.Children.Add(new TextBlock
            {
                Text = StripInline(section.Title),
                FontSize = 11,
                FontWeight = FontWeight.SemiBold,
                Foreground = Paint.Brush(Rgb.White, 0.56),
                Margin = new Thickness(2, 0, 0, 0),
            });
        }
        foreach (var paragraph in section.Paragraphs)
            stack.Children.Add(RichText(paragraph, 13, FontWeight.Medium, 0.92));

        if (section.Bullets.Count > 0)
        {
            var bulletStack = new StackPanel { Spacing = 9 };
            foreach (var bullet in section.Bullets)
            {
                var row = new Grid { ColumnDefinitions = { new ColumnDefinition(GridLength.Auto), new ColumnDefinition(GridLength.Star) } };
                row.Children.Add(new Border
                {
                    Width = 5,
                    Height = 5,
                    CornerRadius = new CornerRadius(2.5),
                    Background = Paint.Brush(UpdateOrange),
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 6.5, 9, 0),
                });
                var text = RichText(bullet, 12, FontWeight.Normal, 0.8);
                Grid.SetColumn(text, 1);
                row.Children.Add(text);
                bulletStack.Children.Add(row);
            }
            stack.Children.Add(new Border
            {
                Padding = new Thickness(13, 12),
                CornerRadius = new CornerRadius(13),
                Background = Paint.Brush(Rgb.White, 0.055),
                BorderBrush = Paint.Brush(Rgb.White, 0.06),
                BorderThickness = new Thickness(1),
                Child = bulletStack,
            });
        }
        return stack;
    }

    static TextBlock RichText(string markdown, double size, FontWeight weight, double opacity)
    {
        var block = new TextBlock
        {
            FontSize = size,
            FontWeight = weight,
            Foreground = Paint.Brush(Rgb.White, opacity),
            TextWrapping = TextWrapping.Wrap,
            LineHeight = size * 1.48,
        };
        var inlines = block.Inlines!;
        var cursor = 0;
        foreach (Match match in InlineToken.Matches(markdown))
        {
            if (match.Index > cursor)
                inlines.Add(new Run(markdown[cursor..match.Index]));
            var token = match.Value;
            if (token.StartsWith("**", StringComparison.Ordinal) && token.EndsWith("**", StringComparison.Ordinal))
            {
                inlines.Add(new Run(token[2..^2])
                {
                    FontWeight = FontWeight.SemiBold,
                    Foreground = Brushes.White,
                });
            }
            else if (token.StartsWith('`') && token.EndsWith('`'))
            {
                inlines.Add(new Run(token[1..^1])
                {
                    FontFamily = new FontFamily("Cascadia Mono, Consolas, monospace"),
                    FontSize = Math.Max(10.5, size - 1),
                    Foreground = Paint.Brush(Rgb.White, 0.94),
                });
            }
            else if (token.StartsWith('['))
            {
                var close = token.IndexOf("](", StringComparison.Ordinal);
                var label = close > 1 ? token[1..close] : token;
                inlines.Add(new Run(label)
                {
                    Foreground = Paint.Brush(UpdateOrange, 0.95),
                });
            }
            else
            {
                inlines.Add(new Run(token));
            }
            cursor = match.Index + match.Length;
        }
        if (cursor < markdown.Length)
            inlines.Add(new Run(markdown[cursor..]));
        return block;
    }

    static string StripInline(string text)
        => InlineToken.Replace(text, match =>
        {
            var token = match.Value;
            if (token.StartsWith("**", StringComparison.Ordinal) && token.EndsWith("**", StringComparison.Ordinal))
                return token[2..^2];
            if (token.StartsWith('`') && token.EndsWith('`'))
                return token[1..^1];
            if (token.StartsWith('['))
            {
                var close = token.IndexOf("](", StringComparison.Ordinal);
                if (close > 1) return token[1..close];
            }
            return token;
        });

    void Place()
    {
        var screen = Screens?.Primary;
        if (screen == null) return;
        var area = screen.WorkingArea;
        var bounds = screen.Bounds;
        var scale = screen.Scaling;
        var width = Bounds.Width * scale;
        var height = Bounds.Height * scale;
        fromTop = area.Y > bounds.Y;
        var x = area.X > bounds.X ? area.X : area.Right - width;
        var y = fromTop ? area.Y : area.Bottom - height;
        Position = new PixelPoint((int)Math.Round(x), (int)Math.Round(y));
    }

    static void OpenUrl(string url)
    {
        try
        {
            Process.Start(new ProcessStartInfo(url) { UseShellExecute = true });
        }
        catch
        {
            // 브라우저를 못 열어도 창은 유지한다.
        }
    }

    sealed class Section
    {
        public string? Title;
        public List<string> Paragraphs = [];
        public List<string> Bullets = [];
    }

    static List<Section> GroupSections(List<ReleaseNoteBlock> blocks)
    {
        var result = new List<Section>();
        var current = new Section();
        void Push()
        {
            if (current.Title != null || current.Paragraphs.Count > 0 || current.Bullets.Count > 0)
                result.Add(current);
            current = new Section();
        }
        foreach (var block in blocks)
        {
            switch (block.Kind)
            {
                case ReleaseNoteKind.Heading:
                    Push();
                    current.Title = block.Text;
                    break;
                case ReleaseNoteKind.Paragraph:
                    if (current.Bullets.Count > 0) Push();
                    current.Paragraphs.Add(block.Text);
                    break;
                case ReleaseNoteKind.Bullet:
                    current.Bullets.Add(block.Text);
                    break;
            }
        }
        Push();
        return result;
    }
}
