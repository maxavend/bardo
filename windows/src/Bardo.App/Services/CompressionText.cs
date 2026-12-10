using System.Globalization;
using System.Resources;

namespace Bardo.App.Services;

internal static class CompressionText
{
    private static readonly ResourceManager Resources = new("Bardo.App.Services.CompressionStrings", typeof(CompressionText).Assembly);

    public static string Get(string key)
    {
        var appLanguage = Microsoft.Windows.Globalization.ApplicationLanguages.PrimaryLanguageOverride;
        var culture = string.IsNullOrEmpty(appLanguage) ? CultureInfo.CurrentUICulture : CultureInfo.GetCultureInfo(appLanguage);
        return Resources.GetString(key, culture) ?? key;
    }

    public static string Format(string key, params object[] values) => string.Format(CultureInfo.CurrentCulture, Get(key), values);

    public static string Bytes(long bytes)
    {
        var units = new[] { "B", "KB", "MB", "GB", "TB" };
        var unit = 0;
        var size = Math.Max(0, (double)bytes);
        while (size >= 1_000 && unit < units.Length - 1)
        {
            size /= 1_000;
            unit++;
        }
        return $"{size:0.#} {units[unit]}";
    }
}
