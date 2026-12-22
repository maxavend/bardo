using System.Globalization;

namespace Bardo.Transcription;

/// <summary>Language codes Bardo offers as explicit overrides for its multilingual Whisper models.</summary>
public static class TranscriptionLanguage
{
    public static IReadOnlyList<string> Choices { get; } = Array.AsReadOnly(new[]
    {
        "ar", "ca", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "hu", "id", "it", "ja", "ko", "nl", "no", "pl", "pt", "ro", "ru", "sv", "th", "tr", "uk", "vi", "zh"
    });

    public static string? Preferred(string? code) =>
        code is not null && Choices.Contains(code, StringComparer.Ordinal) ? code : null;

    public static string DisplayName(string code)
    {
        try
        {
            return CultureInfo.GetCultureInfo(code).DisplayName;
        }
        catch (CultureNotFoundException)
        {
            return code;
        }
    }
}
