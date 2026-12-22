using Bardo.Domain;
using Bardo.Library;
using Bardo.Persistence;
using Bardo.Settings;
using Bardo.Transcription;
using Whisper.net;

namespace Bardo.Engines;

/// <summary>
/// Transcribes with Whisper through whisper.cpp (Whisper.net): on the GPU through Vulkan
/// where there is one, otherwise on the CPU. A recording with a microphone and system
/// track is transcribed per track, system first, as on macOS.
/// </summary>
public sealed class WhisperTranscriber : ITranscriber, IDisposable
{
    public const string EngineName = "Whisper.net";
    public const string EngineVersion = "1.9.1";
    public const int SampleRate = 16_000;

    /// <summary>Whisper.net takes the audio a stretch at a time, so a long recording never sits in memory whole.</summary>
    private static readonly TimeSpan ChunkLength = TimeSpan.FromMinutes(10);

    private readonly string _modelPath;
    private readonly TranscriptionQuality _quality;
    private readonly RecordingStore _store;
    private readonly IAudioDecoder _decoder;
    private readonly Func<TranscriptionTrackMode> _trackMode;
    private readonly Func<string?>? _preferredLanguage;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private WhisperFactory? _factory;

    public WhisperTranscriber(
        string modelPath,
        TranscriptionQuality quality,
        RecordingStore store,
        IAudioDecoder decoder,
        Func<TranscriptionTrackMode> trackMode,
        Func<string?>? preferredLanguage = null)
    {
        _modelPath = modelPath;
        _quality = quality;
        _store = store;
        _decoder = decoder;
        _trackMode = trackMode;
        _preferredLanguage = preferredLanguage;
    }

    public async Task<Transcript> TranscribeAsync(Recording recording, IProgress<WorkProgress> progress, CancellationToken cancellationToken)
    {
        await _gate.WaitAsync(cancellationToken).ConfigureAwait(false);
        try
        {
            var started = DateTimeOffset.UtcNow;
            var plan = await TranscriptionAudioSelection.ResolvePlanAsync(recording, _store, _trackMode()).ConfigureAwait(false);
            // Each track's loudness is read while the model loads and listens.
            var loudness = plan.Passes.Select(pass => Task.Run(() => LoudnessAsync(pass, cancellationToken), cancellationToken)).ToArray();
            var factory = await Task.Run(Factory, cancellationToken).ConfigureAwait(false);

            var totalDuration = plan.Passes.Sum(pass => pass.Duration);
            double doneBefore = 0;
            var preferredLanguage = TranscriptionLanguage.Preferred(_preferredLanguage?.Invoke());
            progress.Report(new WorkProgress(0, LanguageCode: preferredLanguage, IsLanguageSelected: preferredLanguage is not null,
                IsDetectingLanguage: preferredLanguage is null));
            var languages = new List<string>();
            var segmentsPerPass = new List<IReadOnlyList<TranscriptSegment>>();
            foreach (var pass in plan.Passes)
            {
                var recognized = new List<RecognizedSegment>();
                var passStart = doneBefore;
                await foreach (var segment in RecognizeAsync(factory, pass.Path, preferredLanguage, (seconds, language) =>
                    progress.Report(new WorkProgress((passStart + seconds) / Math.Max(1, totalDuration),
                        LanguageCode: language, IsLanguageSelected: preferredLanguage is not null,
                        IsDetectingLanguage: language is null)), cancellationToken).ConfigureAwait(false))
                {
                    recognized.Add(segment.Segment);
                    if (segment.Language is { Length: > 0 } detected) languages.Add(detected);
                }
                var heard = await loudness[segmentsPerPass.Count].ConfigureAwait(false);
                segmentsPerPass.Add([.. TranscriptionAssembly.Segments(recognized, pass)
                    .Select(TranscriptTextSanitizer.RemoveRecognitionLoop)
                    .Where(segment => heard is null || !TrackSilenceDetector.IsSilent(segment, heard))]);
                doneBefore += pass.Duration;
            }

            var (segments, speakers) = TranscriptionAssembly.Combine(plan, segmentsPerPass, await AcousticEchoCheckAsync(plan, loudness).ConfigureAwait(false));
            var selection = new TranscriptionSelection(
                TranscriptionBackend.WhisperKit,
                _quality == TranscriptionQuality.Precise ? TranscriptionSelection.LargeModelId : TranscriptionSelection.TurboModelId);
            return new Transcript(
                recording.Id,
                new TranscriptMetadata(
                    EngineName,
                    EngineVersion,
                    Path.GetFileNameWithoutExtension(_modelPath),
                    selection,
                    DateTimeOffset.UtcNow,
                    (DateTimeOffset.UtcNow - started).TotalSeconds,
                    plan.TrackMode),
                preferredLanguage ?? MostCommon(languages),
                speakers,
                segments);
        }
        finally
        {
            _gate.Release();
        }
    }

    public void Dispose()
    {
        _factory?.Dispose();
        _gate.Dispose();
    }

    /// <summary>A track's loudness, or null when its audio cannot be read; then nothing is judged by it.</summary>
    private async Task<TrackLoudness?> LoudnessAsync(TranscriptionPass pass, CancellationToken cancellationToken)
    {
        try
        {
            return await TrackLoudness.MeasureAsync(_decoder.ReadMonoAsync(pass.Path, SampleRate, ChunkLength, cancellationToken), pass.Offset, cancellationToken).ConfigureAwait(false);
        }
        catch (Exception exception) when (exception is not OperationCanceledException)
        {
            return null;
        }
    }

    /// <summary>Compares the microphone's loudness with the computer's audio; without both, nothing is an echo by sound.</summary>
    private static async Task<Func<TranscriptSegment, bool>?> AcousticEchoCheckAsync(TranscriptionPlan plan, Task<TrackLoudness?>[] loudness)
    {
        var system = plan.Passes.ToList().FindIndex(pass => pass.Source == TranscriptSource.System);
        var microphone = plan.Passes.ToList().FindIndex(pass => pass.Source == TranscriptSource.Microphone);
        if (system < 0 || microphone < 0) return null;
        if (await loudness[system].ConfigureAwait(false) is not { } played
            || await loudness[microphone].ConfigureAwait(false) is not { } spoken) return null;
        return segment => TrackEchoDetector.IsEcho(segment, spoken, played);
    }

    /// <summary>
    /// Without dynamic time warping: with it, whisper.cpp 1.9.1 stopped after the first 30 s
    /// window and dropped the rest of a 44 s dialogue.
    /// </summary>
    private WhisperFactory Factory() => _factory ??= WhisperFactory.FromPath(_modelPath);

    private async IAsyncEnumerable<(RecognizedSegment Segment, string? Language)> RecognizeAsync(
        WhisperFactory factory,
        string path,
        string? preferredLanguage,
        Action<double, string?> heard,
        [System.Runtime.CompilerServices.EnumeratorCancellation] CancellationToken cancellationToken)
    {
        double offset = 0;
        await foreach (var chunk in _decoder.ReadMonoAsync(path, SampleRate, ChunkLength, cancellationToken).ConfigureAwait(false))
        {
            cancellationToken.ThrowIfCancellationRequested();
            await using var processor = Builder(factory, preferredLanguage).Build();
            var language = preferredLanguage;
            if (language is null && LanguageSample(chunk) is { Length: > 0 } sample)
            {
                var (detected, probability) = processor.DetectLanguageWithProbability(sample.Span);
                if (detected is not null && probability >= 0.65f)
                {
                    language = detected;
                    processor.ChangeLanguage(language);
                }
            }
            cancellationToken.ThrowIfCancellationRequested();
            heard(offset, language);

            await foreach (var segment in processor.ProcessAsync(chunk, cancellationToken).ConfigureAwait(false))
            {
                if (!string.IsNullOrWhiteSpace(segment.Text))
                    language ??= string.IsNullOrEmpty(segment.Language) ? null : segment.Language;
                yield return (WhisperSegments.Recognized(segment, offset), language);
                heard(offset + segment.End.TotalSeconds, language);
            }
            offset += (double)chunk.Length / SampleRate;
            heard(offset, language);
        }
    }

    // Ignore the quiet lead-in when picking a language. Keep the whole chunk for transcription
    // so that word timestamps and the treatment of pauses and leading audio stay intact.
    internal static ReadOnlyMemory<float> LanguageSample(float[] samples)
    {
        const int frameSize = SampleRate / 50;
        const int sampleLength = 30 * SampleRate;
        var threshold = MathF.Pow(10, 2 * TrackSilenceDetector.Threshold) * frameSize;
        for (var start = 0; start + frameSize <= samples.Length; start += frameSize)
        {
            var energy = 0f;
            for (var index = start; index < start + frameSize; index++)
                energy += samples[index] * samples[index];
            if (energy >= threshold) return samples.AsMemory(start, Math.Min(sampleLength, samples.Length - start));
        }
        return ReadOnlyMemory<float>.Empty;
    }

    /// <summary>The decoding Bardo uses on macOS: no prompt, greedy at 0 with temperature fallback, word timings.</summary>
    private static WhisperProcessorBuilder Builder(WhisperFactory factory, string? language) => factory.CreateBuilder()
        .WithLanguage(language ?? "auto")
        .WithThreads(Math.Max(1, Environment.ProcessorCount - 1))
        .WithTokenTimestamps()
        .WithProbabilities()
        .WithTemperature(WhisperDecodingSettings.DefaultTemperature)
        .WithTemperatureInc(WhisperDecodingSettings.DefaultTemperatureIncrementOnFallback)
        .WithLogProbThreshold(WhisperDecodingSettings.DefaultLogProbThreshold)
        .WithNoSpeechThreshold(WhisperDecodingSettings.DefaultNoSpeechThreshold);

    private static string? MostCommon(IEnumerable<string> values) =>
        values.GroupBy(value => value).OrderByDescending(group => group.Count()).Select(group => group.Key).FirstOrDefault();
}

/// <summary>Whisper.net output in Bardo's engine-neutral terms.</summary>
internal static class WhisperSegments
{
    /// <summary>
    /// The segment's words, rebuilt from tokens: a token that starts with a space starts a
    /// word, and special and timestamp tokens are dropped. Times are seconds, offset by
    /// where the chunk began.
    /// </summary>
    public static RecognizedSegment Recognized(SegmentData segment, double offset)
    {
        var start = offset + segment.Start.TotalSeconds;
        var end = Math.Max(start, offset + segment.End.TotalSeconds);
        var words = new List<(string Text, double Start, float Probability, int Tokens)>();
        foreach (var token in segment.Tokens ?? [])
        {
            var text = token.Text ?? "";
            if (text.Length == 0 || text.StartsWith("[_", StringComparison.Ordinal) || text.StartsWith("<|", StringComparison.Ordinal)) continue;
            var time = Math.Clamp(offset + token.Start / 100.0, start, end);
            if (words.Count == 0 || text.StartsWith(' '))
            {
                words.Add((text, time, token.Probability, 1));
            }
            else
            {
                var last = words[^1];
                words[^1] = (last.Text + text, last.Start, last.Probability + token.Probability, last.Tokens + 1);
            }
        }

        var starts = words.Select(word => word.Start).ToList();
        // whisper.cpp often gives most tokens of a segment the same time; then the words
        // share the segment's length by how long each is to say.
        if (starts.Distinct().Count() < Math.Max(2, words.Count / 2))
        {
            var length = Math.Max(1, words.Sum(word => word.Text.Trim().Length));
            var position = start;
            for (var index = 0; index < words.Count; index++)
            {
                starts[index] = position;
                position += (end - start) * Math.Max(1, words[index].Text.Trim().Length) / length;
            }
        }

        var recognizedWords = words.Select((word, index) => new RecognizedWord(
            starts[index],
            index + 1 < words.Count ? Math.Max(starts[index], starts[index + 1]) : end,
            word.Text,
            word.Probability / word.Tokens)).ToList();
        return new RecognizedSegment(start, end, segment.Text ?? "", [.. recognizedWords]);
    }
}
