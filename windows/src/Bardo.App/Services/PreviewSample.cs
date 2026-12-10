using Bardo.Audio;
using Bardo.Domain;
using Bardo.Persistence;
using Microsoft.UI.Dispatching;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace Bardo.App.Services;

/// <summary>Owns the temporary original/compressed sample for a dialog.</summary>
internal sealed class PreviewSample : IDisposable
{
    private readonly AudioCompressionWorkflow _workflow;
    private readonly MediaPlayer _player;
    private readonly CancellationToken _lifetime;
    private readonly DispatcherQueue _dispatcher = DispatcherQueue.GetForCurrentThread();
    private CancellationTokenSource? _preparing;
    private string? _directory;
    private MediaSource? _source;
    private MediaSource? _pendingSource;
    private TimeSpan _pendingPosition;
    private bool _pendingPlay;

    public PreviewSample(AudioCompressionWorkflow workflow, MediaPlayer player, CancellationToken lifetime)
    {
        _workflow = workflow;
        _player = player;
        _lifetime = lifetime;
        _player.MediaOpened += OnMediaOpened;
    }

    public async Task<bool> PrepareAsync(RecordingStorageEntry entry, bool merge, AudioCompressionEncoding encoding)
    {
        Stop();
        using var job = CancellationTokenSource.CreateLinkedTokenSource(_lifetime);
        _preparing = job;
        var directory = Path.Combine(Path.GetTempPath(), $"BardoPreview-{Guid.NewGuid():N}");
        try
        {
            DurableFile.CreatePrivateDirectory(directory);
            var input = await _workflow.PreviewInputAsync(entry, merge);
            await AudioCompressionTranscoder.WriteExcerptAsync(
                input,
                Path.Combine(directory, "original.wav"),
                Path.Combine(directory, "compressed.wav"),
                encoding,
                job.Token);
            if (job.IsCancellationRequested) return false;
            _directory = directory;
            return true;
        }
        catch (OperationCanceledException) when (job.IsCancellationRequested)
        {
            return false;
        }
        finally
        {
            if (ReferenceEquals(_preparing, job)) _preparing = null;
            if (_directory != directory) AudioCompressionWorkflow.DeleteTemporaryDirectory(directory);
        }
    }

    public void SelectVersion(int index)
    {
        if (_directory is null) return;
        var position = _pendingSource is not null ? _pendingPosition : _player.PlaybackSession.Position;
        var shouldPlay = _pendingSource is not null ? _pendingPlay : _player.PlaybackSession.PlaybackState == MediaPlaybackState.Playing;
        var path = Path.Combine(_directory, index == 0 ? "original.wav" : "compressed.wav");
        var previous = _source;
        _pendingPosition = position;
        _pendingPlay = shouldPlay;
        _pendingSource = _source = MediaSource.CreateFromUri(new Uri(path));
        _player.Source = _source;
        previous?.Dispose();
    }

    public void Stop()
    {
        _preparing?.Cancel();
        _player.Pause();
        _player.Source = null;
        _pendingSource = null;
        _source?.Dispose();
        _source = null;
        if (_directory is { } directory) AudioCompressionWorkflow.DeleteTemporaryDirectory(directory);
        _directory = null;
    }

    public void Dispose()
    {
        _player.MediaOpened -= OnMediaOpened;
        Stop();
    }

    private void OnMediaOpened(MediaPlayer sender, object args)
    {
        var source = sender.Source as MediaSource;
        _dispatcher.TryEnqueue(() =>
        {
            if (_pendingSource is null || _pendingSource != source || _pendingSource != _source) return;
            _pendingSource = null;
            var session = _player.PlaybackSession;
            session.Position = _pendingPosition < session.NaturalDuration ? _pendingPosition : TimeSpan.Zero;
            if (_pendingPlay) _player.Play();
        });
    }
}
