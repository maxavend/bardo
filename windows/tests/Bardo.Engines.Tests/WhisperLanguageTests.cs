namespace Bardo.Engines.Tests;

[TestClass]
public sealed class WhisperLanguageTests
{
    [TestMethod]
    public void TheLanguageProbeSkipsLeadingSilenceAndStaysBounded()
    {
        const int sampleRate = WhisperTranscriber.SampleRate;
        var samples = new float[75 * sampleRate];
        samples.AsSpan(40 * sampleRate).Fill(0.1f);

        var detection = WhisperTranscriber.LanguageSample(samples);

        Assert.AreEqual(30 * sampleRate, detection.Length);
        Assert.AreEqual(0.1f, detection.Span[0]);
        Assert.IsTrue(WhisperTranscriber.LanguageSample(new float[sampleRate]).IsEmpty);
    }
}
