using Bardo.Domain;

namespace Bardo.Tests.Domain;

[TestClass]
public sealed class TranscriptTextSanitizerTests
{
    [TestMethod]
    public void RemovesWhisperControlAndTimestampTokens() =>
        Assert.AreEqual("Hola, bueno", TranscriptTextSanitizer.Sanitize("<|startoftranscript|><|transcribe|><|0.00|> Hola, bueno <|6.58|>"));

    [TestMethod]
    public void CollapsesWhitespaceAfterRemovingTokens() =>
        Assert.AreEqual("Hola y ver si esto funciona.", TranscriptTextSanitizer.Sanitize("  Hola   <|6.58|>   y ver si esto funciona.  "));

    [TestMethod]
    public void NormalizesProductVocabularyAndPunctuationWithoutParaphrasing() =>
        Assert.AreEqual(
            "Figma tiene un empty state… Y un supporting text, después handoff.",
            TranscriptTextSanitizer.NormalizeRecognizedText("  figma tiene un anti-state ... y un support in text , después hand-off.  "));

    [TestMethod]
    public void CapitalizesSentenceStartsButPreservesExistingWords() =>
        Assert.AreEqual("Hola equipo. Revisemos UX y UI.", TranscriptTextSanitizer.NormalizeRecognizedText("hola equipo. revisemos UX y UI."));

    [TestMethod]
    public void DisplayTextSanitizesLegacyStoredSegments() =>
        Assert.AreEqual("Texto visible", new TranscriptSegment(0, 4, "<|0.00|> Texto visible <|4.00|>").DisplayText);

    [TestMethod]
    public void RemovesCollapsedWhisperRepeatsWithoutRemovingAudibleRepetitions()
    {
        const string text = "Sí sí sí sí sí sí sí sí, seguimos.";
        var tokens = text.Split(' ');
        TranscriptSegment Segment(double wordDuration) => new(0, 9, text, words:
            [.. tokens.Select((token, index) => new TranscriptWord(index * wordDuration, (index + 1) * wordDuration, token))]);

        var collapsed = Segment(0.005);
        var cleaned = TranscriptTextSanitizer.RemoveRecognitionLoop(collapsed);
        Assert.AreEqual("Sí sí sí seguimos.", cleaned.Text);
        CollectionAssert.AreEqual(new[] { collapsed.Words[0], collapsed.Words[1], collapsed.Words[2], collapsed.Words[8] }, cleaned.Words.ToArray());

        var audible = Segment(0.2);
        Assert.AreSame(audible, TranscriptTextSanitizer.RemoveRecognitionLoop(audible));
        var edited = collapsed with { EditedText = "Texto revisado" };
        Assert.AreSame(edited, TranscriptTextSanitizer.RemoveRecognitionLoop(edited));
    }

    [TestMethod]
    public void PlaybackSpansKeepVisibleTextAndFallBackToSegmentTiming()
    {
        var timed = new TranscriptSegment(1, 3, "¡Sí, hablamos!", words: [new TranscriptWord(1.2, 1.4, " si"), new TranscriptWord(2.4, 2.9, " hablamos")]);
        var legacy = new TranscriptSegment(4, 5, "Seguimos.");
        var edited = timed with { EditedText = "Bien, seguimos." };
        var spans = TranscriptPlaybackSpans.For([timed, legacy, edited]).ToArray();

        Assert.AreEqual("¡Sí, hablamos! Seguimos. Bien, seguimos.", string.Concat(spans.Select(span => span.Text)));
        CollectionAssert.AreEqual(new TranscriptPlaybackSpan[]
        {
            new("¡Sí,", 1.2, 1.4), new("hablamos!", 2.4, 2.9), new("Seguimos.", 4), new("Bien, seguimos.", 1),
        }, spans.Where(span => span.Start is not null).ToArray());
    }
}
