using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Text.Json;
using Bardo.Domain;

namespace Bardo.Audio;

public sealed record AudioCompressionTrack(string Path, double Offset, double Duration);

public sealed record AudioCompressionInput(double Duration, IReadOnlyList<AudioCompressionTrack> Tracks)
{
    public static AudioCompressionInput FromFile(string path, double duration) => new(duration, [new(path, 0, duration)]);
}

/// <summary>Converts local Library audio using the FFmpeg tools shipped with Bardo.</summary>
public static class AudioCompressionTranscoder
{
    private const int MixSampleRate = 48_000;
    private const double ExcerptSeconds = 20;
    private const string AudioDemuxers = "aac,aiff,amr,amrnb,amrwb,asf,asf_o,caf,flac,matroska,webm,mov,mp4,m4a,3gp,3g2,mj2,mp3,ogg,wav";

    public static async Task<AudioMetadata> EncodeAsync(
        AudioCompressionInput input,
        string destination,
        AudioCompressionEncoding encoding,
        IProgress<double>? progress = null,
        CancellationToken cancellationToken = default)
    {
        if (encoding.Channels is not (1 or 2) || encoding.KilobitsPerSecond is not (16 or 24 or 48 or 96))
        {
            throw new ArgumentOutOfRangeException(nameof(encoding));
        }

        string[] codec = encoding.Format switch
        {
            AudioCompressionFormat.Aac => ["-c:a", "aac", "-aac_coder", "fast", "-f", "ipod"],
            // libopus switches to mono at very low rates, so use the native encoder for 16 kbps stereo.
            AudioCompressionFormat.Opus when encoding.KilobitsPerSecond == 16 && encoding.Channels == 2 =>
                ["-c:a", "opus", "-strict", "experimental", "-f", "opus"],
            AudioCompressionFormat.Opus => ["-c:a", "libopus", "-vbr", "off", "-f", "opus"],
            AudioCompressionFormat.Mp3 => ["-c:a", "libmp3lame", "-joint_stereo", "0", "-f", "mp3"],
            _ => throw new ArgumentOutOfRangeException(nameof(encoding)),
        };
        var staged = StagedPath(destination);
        try
        {
            var args = InputArguments(input, start: 0, length: input.Duration);
            args.AddRange(["-ac", Number(encoding.Channels), "-ar", Number(encoding.SampleRate), "-b:a", Number(encoding.BitsPerSecond)]);
            args.AddRange(codec);
            if (progress is not null)
            {
                // The packet timestamp is available even when the Ogg muxer omits progress timestamps.
                args.AddRange(["-stats_enc_post", "pipe:1", "-stats_enc_post_fmt", "{t}"]);
            }
            await ConvertAsync(args, staged, progress, input.Duration, cancellationToken).ConfigureAwait(false);
            var metadata = await ProbeAsync(staged, cancellationToken).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            File.Move(staged, destination);
            progress?.Report(input.Duration);
            return metadata;
        }
        finally
        {
            DeleteTemporaryFile(staged);
        }
    }

    public static async Task WriteExcerptAsync(
        AudioCompressionInput input,
        string originalWav,
        string compressedWav,
        AudioCompressionEncoding encoding,
        CancellationToken cancellationToken = default)
    {
        var length = Math.Min(input.Duration, ExcerptSeconds);
        var start = Math.Min(input.Duration * 0.25, input.Duration - length);
        if (input.Tracks.Count > 0 && !input.Tracks.Any(track => Overlaps(track, start, length)))
        {
            start = Math.Clamp(input.Tracks.Min(track => track.Offset), 0, input.Duration - length);
        }

        var stagedOriginal = StagedPath(originalWav);
        var encoded = StagedPath(Path.ChangeExtension(compressedWav, encoding.FileExtension));
        try
        {
            var args = InputArguments(input, start, length);
            args.AddRange(["-c:a", "pcm_s16le", "-f", "wav"]);
            await ConvertAsync(args, stagedOriginal, null, length, cancellationToken).ConfigureAwait(false);
            await EncodeAsync(AudioCompressionInput.FromFile(stagedOriginal, length), encoded, encoding,
                cancellationToken: cancellationToken).ConfigureAwait(false);

            // Decode the real encoded file for an A/B comparison, even for containers MediaPlayer may not open.
            await DecodeToWaveAsync(encoded, compressedWav, cancellationToken).ConfigureAwait(false);
            try
            {
                cancellationToken.ThrowIfCancellationRequested();
                File.Move(stagedOriginal, originalWav);
            }
            catch
            {
                DeleteTemporaryFile(compressedWav);
                throw;
            }
        }
        finally
        {
            DeleteTemporaryFile(stagedOriginal);
            DeleteTemporaryFile(encoded);
        }
    }

    /// <summary>Reads the first audio stream without forwarding input URLs or opening playlists.</summary>
    public static async Task<AudioMetadata> ProbeAsync(string source, CancellationToken cancellationToken = default)
    {
        string[] args = ["-hide_banner", "-loglevel", "error",
            "-protocol_whitelist", "file,pipe", "-format_whitelist", AudioDemuxers,
            "-select_streams", "a:0", "-show_entries", "stream=codec_name,sample_rate,channels,duration:format=duration",
            "-of", "json", Path.GetFullPath(source)];
        var result = await RunAsync("ffprobe", args, null, 0, cancellationToken).ConfigureAwait(false);
        using var document = JsonDocument.Parse(result);
        var root = document.RootElement;
        if (!root.TryGetProperty("streams", out var streams) || streams.GetArrayLength() == 0)
        {
            throw new IOException("The file has no readable audio stream.");
        }

        var stream = streams[0];
        var duration = ReadNumber(stream, "duration");
        if (duration <= 0 && root.TryGetProperty("format", out var format)) duration = ReadNumber(format, "duration");
        var sampleRate = ReadNumber(stream, "sample_rate");
        if (duration <= 0 || sampleRate <= 0 || !stream.TryGetProperty("channels", out var channels)
            || !channels.TryGetUInt32(out var channelCount) || channelCount == 0)
        {
            throw new IOException("The audio file has no readable duration or channel layout.");
        }

        var codec = stream.TryGetProperty("codec_name", out var codecName) ? codecName.GetString() : null;
        return new AudioMetadata(duration, DisplayCodec(codec), sampleRate, channelCount);
    }

    public static async Task DecodeToWaveAsync(string source, string destination, CancellationToken cancellationToken = default)
    {
        var metadata = await ProbeAsync(source, cancellationToken).ConfigureAwait(false);
        var staged = StagedPath(destination);
        try
        {
            var args = InputArguments(AudioCompressionInput.FromFile(source, metadata.Duration), 0, null);
            args.AddRange(["-c:a", "pcm_s16le", "-ac", Number(Math.Min(metadata.ChannelCount, 2)),
                "-ar", Number(Math.Min(metadata.SampleRate, MixSampleRate)), "-rf64", "auto", "-f", "wav"]);
            await ConvertAsync(args, staged, null, metadata.Duration, cancellationToken).ConfigureAwait(false);
            cancellationToken.ThrowIfCancellationRequested();
            File.Move(staged, destination);
        }
        finally
        {
            DeleteTemporaryFile(staged);
        }
    }

    private static string DisplayCodec(string? codec) => codec switch
    {
        "aac" => "AAC",
        "opus" => "Opus",
        "mp3" => "MP3",
        "vorbis" => "Vorbis",
        "alac" => "Apple Lossless",
        "flac" => "FLAC",
        "amr_nb" => "AMR-NB",
        "amr_wb" => "AMR-WB",
        "wmav1" or "wmav2" or "wmapro" or "wmalossless" => "WMA",
        _ when codec?.StartsWith("pcm_", StringComparison.Ordinal) == true => "Linear PCM",
        _ => codec?.ToUpperInvariant() ?? "Unknown",
    };

    private static double ReadNumber(JsonElement item, string name) =>
        item.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            && double.TryParse(value.GetString(), CultureInfo.InvariantCulture, out var number) && double.IsFinite(number) ? number : 0;

    private static List<string> InputArguments(AudioCompressionInput input, double start, double? length)
    {
        if (!double.IsFinite(input.Duration) || input.Duration <= 0 || input.Tracks.Count == 0 ||
            input.Tracks.Any(track => !double.IsFinite(track.Offset) || track.Offset < 0
                || track.Offset >= input.Duration || !double.IsFinite(track.Duration) || track.Duration <= 0))
        {
            throw new IOException("There is no audio to convert.");
        }

        var args = new List<string>();
        if (input.Tracks is [{ Offset: 0 } singleTrack])
        {
            AddInput(args, singleTrack.Path, start);
            args.AddRange(["-map", "0:a:0"]);
            if (length is { } duration) args.AddRange(["-t", Number(duration)]);
            return args;
        }

        var window = length ?? input.Duration;
        var audible = input.Tracks.Where(track => Overlaps(track, start, window)).ToArray();
        if (audible.Length == 0) throw new IOException("There is no audio in this excerpt.");

        var filters = new List<string>();
        var labels = new List<string>();
        for (var index = 0; index < audible.Length; index++)
        {
            var track = audible[index];
            AddInput(args, track.Path, Math.Max(0, start - track.Offset));
            var delayInSamples = Math.Round(Math.Max(0, track.Offset - start) * MixSampleRate);
            var label = $"[track{Number(index)}]";
            filters.Add($"[{Number(index)}:a:0]asetpts=PTS-STARTPTS,aformat=sample_rates={Number(MixSampleRate)}:channel_layouts=stereo,adelay={Number(delayInSamples)}S:all=1{label}");
            labels.Add(label);
        }

        // A fixed gain avoids clipping and level changes when one participant's track ends before the other.
        filters.Add($"{string.Concat(labels)}amix=inputs={Number(audible.Length)}:duration=longest:normalize=0,volume={Number(1.0 / input.Tracks.Count)},apad[mix]");
        args.AddRange(["-filter_complex", string.Join(';', filters), "-map", "[mix]", "-t", Number(window)]);
        return args;
    }

    private static bool Overlaps(AudioCompressionTrack track, double start, double length) =>
        track.Offset + track.Duration > start && track.Offset < start + length;

    private static void AddInput(List<string> args, string path, double seek)
    {
        args.AddRange(["-protocol_whitelist", "file,pipe", "-format_whitelist", AudioDemuxers]);
        if (seek > 0) args.AddRange(["-ss", Number(seek)]);
        args.AddRange(["-i", Path.GetFullPath(path)]);
    }

    private static string Number(double value) => value.ToString("0.#########", CultureInfo.InvariantCulture);

    private static async Task ConvertAsync(
        List<string> args, string destination, IProgress<double>? progress, double duration, CancellationToken cancellationToken)
    {
        List<string> command = ["-hide_banner", "-nostdin", "-n", "-loglevel", "error", "-xerror", .. args,
            "-map_metadata", "-1", "-map_chapters", "-1", Path.GetFullPath(destination)];
        await RunAsync("ffmpeg", command, progress, duration, cancellationToken).ConfigureAwait(false);
        if (!File.Exists(destination) || new FileInfo(destination).Length == 0)
        {
            throw new IOException("The audio converter did not produce a file.");
        }
    }

    private static async Task<string> RunAsync(
        string tool, IEnumerable<string> args, IProgress<double>? progress, double duration, CancellationToken cancellationToken)
    {
        cancellationToken.ThrowIfCancellationRequested();
        var executable = OperatingSystem.IsWindows()
            ? Path.Combine(AppContext.BaseDirectory, "ffmpeg", tool + ".exe")
            : tool;
        using var process = new Process
        {
            StartInfo = new ProcessStartInfo(executable)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
            },
        };
        foreach (var arg in args) process.StartInfo.ArgumentList.Add(arg);

        try
        {
            process.Start();
        }
        catch (Win32Exception error)
        {
            throw new IOException("The Bardo audio converter could not start.", error);
        }

        using var stop = cancellationToken.Register(static state => StopProcess((Process)state!), process);
        // Cancellation kills the child, then these tasks drain its pipes and wait for it to exit.
        var stderr = process.StandardError.ReadToEndAsync(CancellationToken.None);
        var stdout = progress is null
            ? process.StandardOutput.ReadToEndAsync(CancellationToken.None)
            : ReadProgressAsync(process, progress, duration);
        await Task.WhenAll(stdout, stderr, process.WaitForExitAsync(CancellationToken.None)).ConfigureAwait(false);
        cancellationToken.ThrowIfCancellationRequested();
        if (process.ExitCode != 0)
        {
            var diagnostic = (await stderr.ConfigureAwait(false)).Trim();
            throw new IOException(diagnostic.Length == 0 ? "The audio converter could not read or write the file." : diagnostic);
        }
        return await stdout.ConfigureAwait(false);
    }

    private static async Task<string> ReadProgressAsync(Process process, IProgress<double> progress, double duration)
    {
        try
        {
            var elapsed = Stopwatch.StartNew();
            var nextUpdate = TimeSpan.Zero;
            while (await process.StandardOutput.ReadLineAsync().ConfigureAwait(false) is { } line)
            {
                if (elapsed.Elapsed < nextUpdate || !double.TryParse(line, CultureInfo.InvariantCulture, out var seconds)
                    || !double.IsFinite(seconds) || seconds < 0)
                {
                    continue;
                }
                progress.Report(Math.Min(seconds, duration));
                nextUpdate = elapsed.Elapsed + TimeSpan.FromMilliseconds(250);
            }
            return string.Empty;
        }
        catch
        {
            StopProcess(process);
            throw;
        }
    }

    private static void StopProcess(Process process)
    {
        try { process.Kill(entireProcessTree: true); }
        catch (InvalidOperationException) { }
        catch (Win32Exception) { }
    }

    private static string StagedPath(string destination) => Path.Combine(
        Path.GetDirectoryName(Path.GetFullPath(destination))!, $".bardo-{Guid.NewGuid():N}{Path.GetExtension(destination)}");

    private static void DeleteTemporaryFile(string path)
    {
        try { File.Delete(path); }
        catch (IOException) { }
        catch (UnauthorizedAccessException) { }
    }
}
