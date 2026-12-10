using Bardo.Audio;
using Bardo.Domain;
using Bardo.Library;
using Bardo.Persistence;
using Microsoft.UI.Dispatching;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace Bardo.App.Services;

/// <summary>
/// Plays the selected conversation with Windows' media player: its conversation mix
/// when it has one, otherwise its original. Position updates arrive on the window's thread.
/// </summary>
public sealed class PlaybackController : ObservableModel, IDisposable
{
    private readonly MediaPlayer _player = new() { AutoPlay = false };
    private readonly DispatcherQueue _dispatcher;
    private readonly RecordingStore _store;
    private (Guid? RecordingId, AudioAsset? Asset) _selection;
    private CancellationTokenSource? _loading;
    private PortableAudioFile? _decodedAudio;
    private MediaSource? _source;
    private double _position;
    private double _duration;
    private bool _isPlaying;
    private bool _isAvailable;

    public PlaybackController(DispatcherQueue dispatcher, RecordingStore store)
    {
        _dispatcher = dispatcher;
        _store = store;
        _player.PlaybackSession.PositionChanged += (session, _) => OnPlayer(() =>
        {
            Position = session.Position.TotalSeconds;
            SkipAhead();
        });
        _player.PlaybackSession.PlaybackStateChanged += (session, _) =>
            OnPlayer(() => IsPlaying = session.PlaybackState == MediaPlaybackState.Playing);
        _player.MediaOpened += (player, _) => OnPlayer(() => Duration = player.PlaybackSession.NaturalDuration.TotalSeconds);
    }

    public bool IsAvailable
    {
        get => _isAvailable;
        private set => SetProperty(ref _isAvailable, value);
    }

    public bool IsPlaying
    {
        get => _isPlaying;
        private set
        {
            if (SetProperty(ref _isPlaying, value)) OnPropertyChanged(nameof(PlayGlyph));
        }
    }

    /// <summary>Segoe Fluent Icons: pause while playing, play otherwise.</summary>
    public string PlayGlyph => IsPlaying ? "" : "";

    public double Position
    {
        get => _position;
        private set
        {
            if (SetProperty(ref _position, value)) OnPropertyChanged(nameof(PositionText));
        }
    }

    public double Duration
    {
        get => _duration;
        private set
        {
            if (SetProperty(ref _duration, Math.Max(value, 0.01))) OnPropertyChanged(nameof(DurationText));
        }
    }

    public string PositionText => DurationFormatting.Duration(Position);

    /// <summary>Stretches playback jumps over while it plays, in seconds on the recording's timeline.</summary>
    public IReadOnlyList<TimeRange> SkippedRanges { get; set; } = [];

    public string DurationText => DurationFormatting.Duration(Duration);

    public async Task LoadAsync(Recording? recording)
    {
        var asset = recording?.PlaybackAudioAssets.FirstOrDefault();
        var selection = (recording?.Id, asset);
        if (selection == _selection) return;
        _loading?.Cancel();
        _selection = selection;
        _player.Pause();
        ClearSource();
        Position = 0;
        Duration = recording?.Duration ?? 0;
        IsPlaying = false;
        IsAvailable = false;
        if (recording is null || asset is null) return;

        using var loading = new CancellationTokenSource();
        _loading = loading;
        PortableAudioFile? decoded = null;
        try
        {
            var path = await _store.ManagedAudioPathAsync(recording.Id, asset.Id);
            loading.Token.ThrowIfCancellationRequested();
            if (PortableAudioFile.RequiresDecoding(path))
            {
                decoded = await PortableAudioFile.DecodeAsync(path, loading.Token);
                path = decoded.Path;
            }
            loading.Token.ThrowIfCancellationRequested();
            _source = MediaSource.CreateFromUri(new Uri(path));
            _player.Source = _source;
            _decodedAudio = decoded;
            decoded = null;
            IsAvailable = true;
        }
        catch (OperationCanceledException) when (loading.IsCancellationRequested)
        {
            // A different selection took its place.
        }
        catch (RecordingStoreException)
        {
            // Missing audio is reported by the Library; there is nothing to play.
        }
        finally
        {
            if (_loading == loading) _loading = null;
            decoded?.Dispose();
        }
    }

    public void TogglePlay()
    {
        if (!IsAvailable) return;
        if (IsPlaying)
        {
            _player.Pause();
            return;
        }
        // Played to its end, it starts again.
        if (Position >= Duration - 0.05) Seek(0);
        _player.Play();
    }

    public void Seek(double seconds, bool play = false)
    {
        if (!IsAvailable) return;
        var position = Math.Clamp(seconds, 0, Duration);
        _player.PlaybackSession.Position = TimeSpan.FromSeconds(position);
        Position = position;
        if (play) _player.Play();
    }

    public void SkipBy(double seconds) => Seek(Position + seconds);

    public void Dispose()
    {
        _loading?.Cancel();
        ClearSource();
        _player.Dispose();
    }

    private void ClearSource()
    {
        _player.Source = null;
        _source?.Dispose();
        _source = null;
        _decodedAudio?.Dispose();
        _decodedAudio = null;
    }

    private void SkipAhead()
    {
        if (_player.PlaybackSession.PlaybackState != MediaPlaybackState.Playing) return;
        if (SkippedRanges.FirstOrDefault(range => range.Contains(Position)) is not { End: > 0 } skipped) return;
        if (skipped.End < Duration)
        {
            Seek(skipped.End);
            return;
        }
        // Nothing left to hear: it ends as the recording would.
        _player.Pause();
        Position = Duration;
    }

    private void OnPlayer(Action update) => _dispatcher.TryEnqueue(() => update());
}
