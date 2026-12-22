using Bardo.Domain;
using Bardo.Serialization;

namespace Bardo.Persistence;

public sealed record RecordingStorageEntry(Recording Recording, long TotalBytes, IReadOnlyDictionary<Guid, long> TrackSizes)
{
    public long AudioBytes => TrackSizes.Values.Sum();
}

public sealed record RecordingStorageReport(
    IReadOnlyList<RecordingStorageEntry> Entries, long LibraryBytes, long ModelBytes, long? FreeBytes);

public sealed partial class RecordingStore
{
    public Task<RecordingStorageReport> ReadStorageAsync(string modelsDirectory) => Run(() =>
    {
        var entries = LoadLibrary().Recordings.Select(ReadStorage).OrderByDescending(entry => entry.TotalBytes).ToList();
        return new RecordingStorageReport(entries, MeasureDirectory(_rootPath), MeasureDirectory(modelsDirectory), FreeBytes());
    });

    public Task<RecordingStorageEntry> ReadStorageAsync(Guid recordingId) => Run(() => ReadStorage(Read(recordingId)));

    /// <summary>
    /// Publishes new recordings' audio files under new IDs before switching the manifest.
    /// The original remains readable if staging, validation, or publication fails.
    /// </summary>
    public Task PublishCompressedAudioAsync(
        Recording expected,
        EquatableArray<AudioAsset> newAssets,
        IReadOnlyDictionary<Guid, string> encodedFiles) => Run(() =>
    {
        var current = Read(expected.Id);
        if (current.AudioAssets != expected.AudioAssets || current.ProcessingState == ProcessingState.Processing)
        {
            throw RecordingStoreException.FileSystem(
                "publish compressed audio", expected.Id.ToUuidString(),
                "The audio changed while the compression was running.");
        }

        var retained = current.AudioAssets.Select(asset => asset.Id).ToHashSet();
        var staged = new List<(string Temporary, string Final)>();
        var published = new List<string>();
        var directory = AudioDirectory(current.Id);
        EnsureDirectoryExists(directory);

        try
        {
            foreach (var asset in newAssets)
            {
                if (retained.Contains(asset.Id)) continue;
                var temporary = Path.Combine(directory, $".audio-{asset.Id.ToUuidString()}.tmp");
                var final = ManagedAudioPath(current.Id, asset);
                staged.Add((temporary, final));
                using var source = File.OpenRead(encodedFiles[asset.Id]);
                using var destination = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None);
                source.CopyTo(destination);
                destination.Flush(flushToDisk: true);
                DurableFile.RestrictToOwner(temporary);
            }

            foreach (var file in staged)
            {
                File.Move(file.Temporary, file.Final);
                published.Add(file.Final);
            }

            Save(current with { AudioAssets = newAssets });
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or RecordingStoreException)
        {
            foreach (var file in staged) TryDeleteFile(file.Temporary);
            foreach (var path in published) TryDeleteFile(path);
            throw RecordingStoreException.FileSystem("publish compressed audio", current.Id.ToUuidString(), error.Message, error);
        }

        var visible = newAssets.Select(asset => asset.Id).ToHashSet();
        foreach (var asset in current.AudioAssets)
        {
            if (!visible.Contains(asset.Id)) TryDeleteFile(ManagedAudioPath(current.Id, asset));
        }
    });

    private RecordingStorageEntry ReadStorage(Recording recording)
    {
        var sizes = new Dictionary<Guid, long>();
        foreach (var asset in recording.AudioAssets)
        {
            var info = new FileInfo(ManagedAudioPath(recording.Id, asset));
            if (info.Exists) sizes.Add(asset.Id, info.Length);
        }

        return new RecordingStorageEntry(recording, MeasureDirectory(RecordingDirectory(recording.Id)), sizes);
    }

    private static long MeasureDirectory(string path)
    {
        if (path.Length == 0 || !Directory.Exists(path)) return 0;
        var options = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            IgnoreInaccessible = true,
            AttributesToSkip = FileAttributes.ReparsePoint,
        };
        return new DirectoryInfo(path).EnumerateFiles("*", options).Sum(file => file.Length);
    }

    private long? FreeBytes()
    {
        try
        {
            return new DriveInfo(Path.GetPathRoot(Path.GetFullPath(_rootPath))!).AvailableFreeSpace;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException)
        {
            return null;
        }
    }
}
