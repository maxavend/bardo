using Bardo.Audio;
using Bardo.Domain;
using Bardo.Library;
using Bardo.Persistence;
using Bardo.Serialization;

namespace Bardo.App.Services;

internal sealed record CompressionTrack(
    AudioAsset? Asset, IReadOnlyList<AudioAsset> Sources, IReadOnlyList<AudioAsset> FallbackSources, double Duration, long OriginalBytes);

internal sealed record CompressionEstimate(long Before, long After, long CopyBytes)
{
    public long Saved => Before - After;
}

internal sealed record CompressionProgress(string Track, int TrackNumber, int TrackCount, double TrackPercent);
internal sealed record CompressionResult(long Bytes, string? CopyPath);

internal sealed class AudioCompressionWorkflow(RecordingStore store)
{
    private const double WorthwhileShare = 0.8;

    public static CompressionEstimate Estimate(IEnumerable<RecordingStorageEntry> entries, AudioCompressionEncoding encoding, bool merge)
    {
        var tracks = entries.SelectMany(entry => Tracks(entry, merge)).ToList();
        return new CompressionEstimate(
            tracks.Sum(track => track.OriginalBytes),
            tracks.Sum(track => WorthEncoding(track, encoding) ? EstimateBytes(track, encoding) : track.OriginalBytes),
            tracks.Sum(track => EstimateBytes(track, encoding)));
    }

    public async Task<AudioCompressionInput> PreviewInputAsync(RecordingStorageEntry entry, bool merge)
    {
        var tracks = Tracks(entry, merge);
        var track = tracks.FirstOrDefault(track => track.Asset?.Id == entry.Recording.PlaybackAudioAssets[0].Id) ?? tracks[0];
        return await InputAsync(entry.Recording.Id, track);
    }

    public async Task<CompressionResult> EncodeAsync(
        RecordingStorageEntry entry,
        AudioCompressionEncoding encoding,
        bool merge,
        string? copyTo,
        IProgress<CompressionProgress> progress,
        CancellationToken token)
    {
        var tracks = Tracks(entry, merge).Where(track => copyTo is not null || WorthEncoding(track, encoding)).ToList();
        if (tracks.Count == 0) return new CompressionResult(0, null);

        var stage = Path.Combine(copyTo ?? Path.GetTempPath(), $".bardo-compress-{Guid.NewGuid():N}");
        DurableFile.CreatePrivateDirectory(stage);

        var merged = new List<AudioAsset>();
        var replacements = new Dictionary<Guid, AudioAsset>();
        var files = new Dictionary<Guid, string>();
        long bytes = 0;
        try
        {
            for (var index = 0; index < tracks.Count; index++)
            {
                token.ThrowIfCancellationRequested();
                var track = tracks[index];
                var trackNumber = index + 1;
                var title = track.Asset is { } asset ? TrackTitle(asset) : CompressionText.Get("UnifiedTrack");
                var destination = AvailablePath(stage, title, encoding.FileExtension);
                var input = await InputAsync(entry.Recording.Id, track);
                progress.Report(new(title, trackNumber, tracks.Count, 0));
                var updates = new InlineProgress<double>(seconds =>
                    progress.Report(new(title, trackNumber, tracks.Count, Math.Clamp(seconds / Math.Max(0.01, input.Duration) * 100, 0, 100))));
                var metadata = await AudioCompressionTranscoder.EncodeAsync(input, destination, encoding, updates, token);
                token.ThrowIfCancellationRequested();
                var outputBytes = new FileInfo(destination).Length;
                if (outputBytes == 0 || metadata.ChannelCount != (uint)encoding.Channels || metadata.Duration < input.Duration - 0.25)
                {
                    throw new IOException(CompressionText.Get("IncompleteOutput"));
                }

                if (copyTo is not null)
                {
                    bytes += outputBytes;
                    continue;
                }

                if (outputBytes >= track.OriginalBytes * WorthwhileShare) continue;
                bytes += track.OriginalBytes - outputBytes;
                var replacement = new AudioAsset(
                    Path.GetFileName(destination), encoding.FileExtension, metadata,
                    track.Asset?.Role ?? AudioAssetRole.ConversationMix, track.Asset?.TimelineOffset ?? 0,
                    track.Asset?.DerivedFromAssetIds ?? track.FallbackSources.Select(asset => asset.Id).ToEquatableArray());
                files.Add(replacement.Id, destination);
                if (track.Asset is { } old) replacements.Add(old.Id, replacement);
                else merged.Add(replacement);
            }

            if (copyTo is not null)
            {
                var name = LibraryFormatting.RecordingTitle(entry.Recording);
                var description = $"{encoding.CodecName} {encoding.KilobitsPerSecond}";
                var destination = AvailablePath(copyTo, $"{name[..Math.Min(40, name.Length)]} - {description}");
                Directory.Move(stage, destination);
                return new CompressionResult(bytes, destination);
            }

            if (bytes > 0)
            {
                var newAssets = merged.Count > 0 ? merged : entry.Recording.AudioAssets.Select(asset =>
                {
                    var next = replacements.GetValueOrDefault(asset.Id, asset);
                    var ids = next.DerivedFromAssetIds.Select(id => replacements.TryGetValue(id, out var replacement) ? replacement.Id : id).ToEquatableArray();
                    return ids == next.DerivedFromAssetIds ? next : new AudioAsset(
                        next.OriginalFileName, next.FileExtension, next.Metadata, next.Role, next.TimelineOffset, ids, next.Id);
                }).ToList();
                token.ThrowIfCancellationRequested();
                await store.PublishCompressedAudioAsync(entry.Recording, newAssets, files);
            }
            return new CompressionResult(bytes, null);
        }
        finally
        {
            DeleteTemporaryDirectory(stage);
        }
    }

    public static string TrackTitle(AudioAsset asset) => asset.Role switch
    {
        AudioAssetRole.ImportedOriginal => Path.GetFileNameWithoutExtension(asset.OriginalFileName),
        AudioAssetRole.MicrophoneOriginal => CompressionText.Get("Microphone"),
        AudioAssetRole.SystemOriginal => CompressionText.Get("SystemAudio"),
        _ => CompressionText.Get("ConversationMix"),
    };

    private async Task<AudioCompressionInput> InputAsync(Guid id, CompressionTrack track)
    {
        var sources = track.Sources;
        if (track.Asset is not null)
        {
            var path = await store.ManagedAudioPathAsync(id, track.Asset.Id);
            return AudioCompressionInput.FromFile(path, track.Duration);
        }

        if (sources != track.FallbackSources)
        {
            try
            {
                var path = await store.ManagedAudioPathAsync(id, sources[0].Id);
                return AudioCompressionInput.FromFile(path, track.Duration);
            }
            catch (RecordingStoreException error) when (error.Kind == RecordingStoreErrorKind.ManagedAudioMissing)
            {
                sources = track.FallbackSources;
            }
        }

        var clips = new List<AudioCompressionTrack>();
        foreach (var asset in sources)
        {
            var path = await store.ManagedAudioPathAsync(id, asset.Id);
            clips.Add(new AudioCompressionTrack(path, asset.TimelineOffset, asset.Metadata.Duration));
        }
        return new AudioCompressionInput(track.Duration, clips);
    }

    private static IReadOnlyList<CompressionTrack> Tracks(RecordingStorageEntry entry, bool merge)
    {
        var assets = entry.Recording.AudioAssets;
        if (merge && assets.Count > 1)
        {
            var originals = assets.Where(asset => !asset.Role.IsDerived()).ToList();
            if (originals.Count > 0)
            {
                var end = originals.Max(asset => asset.TimelineOffset + asset.Metadata.Duration);
                var mix = assets.FirstOrDefault(asset =>
                    asset.Role == AudioAssetRole.ConversationMix && asset.TimelineOffset == 0 &&
                    asset.Metadata.Duration >= end - 0.25 && originals.All(source => asset.DerivedFromAssetIds.Contains(source.Id)));
                if (mix is not null && entry.TrackSizes.ContainsKey(mix.Id))
                {
                    return [new(null, [mix], originals, Math.Max(mix.Metadata.Duration, end), entry.AudioBytes)];
                }

                var sourceBytes = originals.All(asset => entry.TrackSizes.ContainsKey(asset.Id)) ? entry.AudioBytes : 0;
                return [new(null, originals, originals, end, sourceBytes)];
            }
        }

        return assets.Select(asset =>
            new CompressionTrack(asset, [asset], [], asset.Metadata.Duration, entry.TrackSizes.GetValueOrDefault(asset.Id))).ToList();
    }

    private static bool WorthEncoding(CompressionTrack track, AudioCompressionEncoding encoding) =>
        track.Duration > 0 && EstimateBytes(track, encoding) < track.OriginalBytes * WorthwhileShare;

    private static long EstimateBytes(CompressionTrack track, AudioCompressionEncoding encoding) =>
        double.IsFinite(track.Duration) && track.Duration > 0
            ? (long)Math.Min(long.MaxValue / 2d, Math.Round(track.Duration * encoding.BitsPerSecond / 8d))
            : 0;

    private static string AvailablePath(string folder, string baseName, string? extension = null)
    {
        var invalid = Path.GetInvalidFileNameChars().ToHashSet();
        var safe = new string(baseName.Select(character => invalid.Contains(character) ? '_' : character).ToArray()).Trim(' ', '.');
        safe = $"Bardo - {(safe.Length == 0 ? "Audio" : safe[..Math.Min(80, safe.Length)])}";
        var suffix = extension is null ? "" : $".{extension}";
        var path = Path.Combine(folder, safe + suffix);
        for (var index = 2; Path.Exists(path); index++)
        {
            path = Path.Combine(folder, $"{safe} ({index}){suffix}");
        }
        return path;
    }

    internal static void DeleteTemporaryDirectory(string path)
    {
        try
        {
            Directory.Delete(path, recursive: true);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            // A failed cleanup must not hide the outcome of audio publication.
        }
    }

    private sealed class InlineProgress<T>(Action<T> update) : IProgress<T>
    {
        public void Report(T value) => update(value);
    }
}
