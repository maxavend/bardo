namespace Bardo.Domain;

/// <summary>A piece of the visible text, with a segment or word target if its timing is known.</summary>
public readonly record struct TranscriptPlaybackSpan(string Text, double? Start = null, double? End = null);

public static class TranscriptPlaybackSpans
{
    public static IEnumerable<TranscriptPlaybackSpan> For(IReadOnlyList<TranscriptSegment> segments)
    {
        var hasText = false;
        foreach (var segment in segments)
        {
            var text = segment.DisplayText;
            if (text.Length == 0) continue;
            if (hasText) yield return new TranscriptPlaybackSpan(" ");
            hasText = true;

            var segmentStart = IsTime(segment.StartTime) ? segment.StartTime : (double?)null;
            var tokens = text.Split(' ');
            if (segment.EditedText is not null || tokens.Length != segment.Words.Count)
            {
                yield return new TranscriptPlaybackSpan(text, segmentStart);
                continue;
            }

            var index = 0;
            foreach (var token in tokens)
            {
                var word = segment.Words[index];
                if (index++ > 0) yield return new TranscriptPlaybackSpan(" ");
                var key = TranscriptTextSanitizer.WordKey(token);
                if (key.Length > 0 && key == TranscriptTextSanitizer.WordKey(word.Text) && IsTime(word.StartTime))
                {
                    var end = double.IsFinite(word.EndTime) && word.EndTime > word.StartTime ? word.EndTime : (double?)null;
                    yield return new TranscriptPlaybackSpan(token, word.StartTime, end);
                }
                else
                {
                    yield return new TranscriptPlaybackSpan(token, segmentStart);
                }
            }
        }
    }

    private static bool IsTime(double value) => double.IsFinite(value) && value >= 0;
}
