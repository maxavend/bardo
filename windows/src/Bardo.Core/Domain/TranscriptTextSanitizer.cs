using System.Text;
using System.Text.RegularExpressions;
using Bardo.Serialization;

namespace Bardo.Domain;

public static partial class TranscriptTextSanitizer
{
    [GeneratedRegex(@"<\|[^>]*\|>")]
    private static partial Regex WhisperControlToken();

    private static readonly (Regex Pattern, string Replacement)[] VocabularyReplacements =
    [
        (new Regex(@"(?i)\bfigma\b"), "Figma"),
        (new Regex(@"(?i)\bempty[- ]?state\b"), "empty state"),
        (new Regex(@"(?i)\banti[- ]?state\b"), "empty state"),
        (new Regex(@"(?i)\bsupport(?:ing| in)[- ]?text\b"), "supporting text"),
        (new Regex(@"(?i)\bdesign[- ]?system\b"), "design system"),
        (new Regex(@"(?i)\bhand[- ]?off\b"), "handoff"),
        (new Regex(@"(?i)\bbread[- ]?crumbs\b"), "breadcrumbs"),
    ];

    [GeneratedRegex(@"\.{3,}")]
    private static partial Regex Ellipsis();

    [GeneratedRegex(@"\s+([,.;:!?…])")]
    private static partial Regex SpaceBeforePunctuation();

    [GeneratedRegex(@"([¿¡])\s+")]
    private static partial Regex SpaceAfterOpeningMark();

    public static string Sanitize(string text)
    {
        var withoutControlTokens = WhisperControlToken().Replace(text, " ");
        return string.Join(' ', withoutControlTokens.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries)).Trim();
    }

    /// <summary>
    /// Conservative cleanup for raw ASR output. It improves presentation and fixes a
    /// small set of unambiguous product-design terms without rewriting what was said.
    /// </summary>
    public static string NormalizeRecognizedText(string text)
    {
        var value = Sanitize(text);
        foreach (var (pattern, replacement) in VocabularyReplacements)
        {
            value = pattern.Replace(value, replacement);
        }

        value = Ellipsis().Replace(value, "…");
        value = SpaceBeforePunctuation().Replace(value, "$1");
        value = SpaceAfterOpeningMark().Replace(value, "$1").Trim();

        return CapitalizeSentenceStarts(value);
    }

    internal static string WordKey(string text)
    {
        var key = new StringBuilder(text.Length);
        foreach (var rune in text.Normalize(NormalizationForm.FormD).EnumerateRunes())
        {
            if (Rune.IsLetter(rune) || Rune.IsNumber(rune)) key.Append(Rune.ToUpperInvariant(rune).ToString());
        }
        return key.ToString();
    }

    /// <summary>Removes excess copies in implausibly fast, long runs whose visible text and timings agree.</summary>
    public static TranscriptSegment RemoveRecognitionLoop(TranscriptSegment segment)
    {
        const int minimumRunLength = 8;
        var words = segment.Words;
        if (segment.EditedText is not null || words.Count < minimumRunLength) return segment;
        var tokens = segment.Text.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries);
        if (tokens.Length != words.Count) return segment;

        var keys = words.Select(word => WordKey(word.Text)).ToArray();
        if (!tokens.Select(WordKey).SequenceEqual(keys)) return segment;

        var kept = new List<int>(words.Count);
        for (var start = 0; start < keys.Length;)
        {
            var end = start + 1;
            while (end < keys.Length && keys[end] == keys[start]) end++;
            var count = end - start;
            var keep = count;
            if (count >= minimumRunLength && keys[start].Length > 0)
            {
                var duration = words[end - 1].EndTime - words[start].StartTime;
                var collapsed = 0;
                for (var index = start; index < end; index++)
                {
                    if (words[index].EndTime - words[index].StartTime < 0.01) collapsed++;
                }
                if (duration < count * 0.075 || collapsed * 2 >= count) keep = 3;
            }
            kept.AddRange(Enumerable.Range(start, keep));
            start = end;
        }

        return kept.Count == words.Count ? segment : segment with
        {
            Text = string.Join(' ', kept.Select(index => tokens[index])),
            Words = kept.Select(index => words[index]).ToEquatableArray(),
        };
    }

    private static string CapitalizeSentenceStarts(string text)
    {
        var result = new StringBuilder(text.Length);
        var shouldCapitalize = true;

        foreach (var rune in text.EnumerateRunes())
        {
            if (shouldCapitalize && Rune.IsLetter(rune))
            {
                result.Append(Rune.ToUpperInvariant(rune).ToString());
                shouldCapitalize = false;
            }
            else
            {
                result.Append(rune.ToString());
                if (Rune.IsLetterOrDigit(rune)) shouldCapitalize = false;
            }

            if (rune.Value is '.' or '!' or '?' or '…') shouldCapitalize = true;
        }

        return result.ToString();
    }
}
