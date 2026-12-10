using System.ComponentModel;
using System.Globalization;
using Bardo.App.Services;
using Bardo.Domain;
using Bardo.Library;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;

namespace Bardo.App.Controls;

/// <summary>A selectable transcript paragraph with native inline links to its timed audio.</summary>
public sealed partial class TranscriptPlaybackText : UserControl
{
    private readonly List<(double Start, double End, TextRange Range)> _timedWords = [];
    private readonly List<Hyperlink> _links = [];
    private readonly TextHighlighter _searchHighlight;
    private readonly TextHighlighter _playbackHighlight;
    private PlaybackController? _playback;
    private LibraryViewModel? _library;
    private int _activeWord = -1;

    public TranscriptPlaybackText()
    {
        InitializeComponent();
        _searchHighlight = Body.TextHighlighters[0];
        _playbackHighlight = Body.TextHighlighters[1];
        ActualThemeChanged += (_, _) => UpdateLinkColor();
        Unloaded += (_, _) => Detach();
    }

    public static readonly DependencyProperty RowProperty = DependencyProperty.Register(
        nameof(Row), typeof(TranscriptBlockRow), typeof(TranscriptPlaybackText),
        new PropertyMetadata(null, (sender, _) => ((TranscriptPlaybackText)sender).Render()));

    public TranscriptBlockRow? Row
    {
        get => (TranscriptBlockRow?)GetValue(RowProperty);
        set => SetValue(RowProperty, value);
    }

    internal void Attach(PlaybackController playback, LibraryViewModel library)
    {
        if (_playback == playback) return;
        Detach();
        _playback = playback;
        _library = library;
        playback.PropertyChanged += PlaybackChanged;
        library.PropertyChanged += LibraryChanged;
        Render();
    }

    private void Detach()
    {
        if (_playback is not null) _playback.PropertyChanged -= PlaybackChanged;
        if (_library is not null) _library.PropertyChanged -= LibraryChanged;
        _playback = null;
        _library = null;
    }

    private void PlaybackChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName == nameof(PlaybackController.IsAvailable)) Render();
        else if (args.PropertyName is nameof(PlaybackController.Position) or nameof(PlaybackController.IsPlaying)) HighlightWord();
    }

    private void LibraryChanged(object? sender, PropertyChangedEventArgs args)
    {
        if (args.PropertyName == nameof(LibraryViewModel.Query)) HighlightSearchTerms();
    }

    private void Render()
    {
        Body.Inlines.Clear();
        _links.Clear();
        _timedWords.Clear();
        _activeWord = -1;
        _playbackHighlight.Ranges.Clear();
        if (Row is { } row)
        {
            if (_playback?.IsAvailable != true || row.Segments.Count == 0)
            {
                Body.Inlines.Add(new Run { Text = row.Text });
            }
            else
            {
                var offset = 0;
                foreach (var span in TranscriptPlaybackSpans.For(row.Segments))
                {
                    var run = new Run { Text = span.Text };
                    if (span.Start is { } start)
                    {
                        var link = new Hyperlink { UnderlineStyle = UnderlineStyle.None };
                        link.Inlines.Add(run);
                        link.Click += (_, _) => _playback?.Seek(start, play: true);
                        _links.Add(link);
                        Body.Inlines.Add(link);
                        if (span.End is { } end)
                        {
                            _timedWords.Add((start, end, new TextRange { StartIndex = offset, Length = span.Text.Length }));
                        }
                    }
                    else Body.Inlines.Add(run);
                    offset += span.Text.Length;
                }
                UpdateLinkColor();
            }
        }
        HighlightSearchTerms();
        HighlightWord();
    }

    private void UpdateLinkColor()
    {
        foreach (var link in _links) link.Foreground = Body.Foreground;
    }

    private void HighlightWord()
    {
        var index = -1;
        if (Row is { } row && _playback is { IsAvailable: true } player &&
            (player.Position > 0 || player.IsPlaying) && player.Position >= row.Start && player.Position <= row.End)
        {
            var position = player.Position;
            index = _timedWords.FindLastIndex(word => word.Start <= position && position < word.End);
        }

        if (index == _activeWord) return;
        _activeWord = index;
        _playbackHighlight.Ranges.Clear();
        if (index >= 0) _playbackHighlight.Ranges.Add(_timedWords[index].Range);
    }

    private void HighlightSearchTerms()
    {
        _searchHighlight.Ranges.Clear();
        if (Row is not { } row || _library is null) return;

        foreach (var term in LibrarySearch.Terms(_library.Query))
        {
            var offset = 0;
            while (offset < row.Text.Length)
            {
                var index = CultureInfo.InvariantCulture.CompareInfo.IndexOf(
                    row.Text.AsSpan(offset), term.AsSpan(), CompareOptions.IgnoreCase | CompareOptions.IgnoreNonSpace, out var length);
                if (index < 0 || length == 0) break;
                var match = offset + index;
                _searchHighlight.Ranges.Add(new TextRange { StartIndex = match, Length = length });
                offset = match + length;
            }
        }
    }
}
