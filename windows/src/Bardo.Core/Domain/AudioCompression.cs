namespace Bardo.Domain;

public enum AudioCompressionFormat { Aac, Opus, Mp3 }

/// <summary>Output settings for compressing a recording that is already in the Library.</summary>
public sealed record AudioCompressionEncoding(
    AudioCompressionFormat Format = AudioCompressionFormat.Aac,
    int KilobitsPerSecond = 24,
    int Channels = 1)
{
    public string FileExtension => Format switch
    {
        AudioCompressionFormat.Aac => "m4a",
        AudioCompressionFormat.Opus => "opus",
        AudioCompressionFormat.Mp3 => "mp3",
        _ => throw new ArgumentOutOfRangeException(nameof(Format)),
    };

    public string CodecName => Format switch
    {
        AudioCompressionFormat.Aac => "AAC",
        AudioCompressionFormat.Opus => "Opus",
        AudioCompressionFormat.Mp3 => "MP3",
        _ => throw new ArgumentOutOfRangeException(nameof(Format)),
    };

    public int BitsPerSecond => checked(KilobitsPerSecond * 1000);

    public int SampleRate => Format == AudioCompressionFormat.Opus ? 48_000 : KilobitsPerSecond switch
    {
        96 => 48_000,
        48 => Format == AudioCompressionFormat.Aac ? 32_000 : 48_000,
        24 => 24_000,
        16 => 16_000,
        _ => throw new ArgumentOutOfRangeException(nameof(KilobitsPerSecond)),
    };
}
