using Bardo.Audio;
using Bardo.Settings;
using Bardo.Transcription;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics.X86;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;

namespace Bardo.App;

/// <summary>Settings: your name, the microphone and recording quality, and transcription.</summary>
public sealed partial class SettingsView : UserControl
{
    private SettingsViewModel? _viewModel;

    public SettingsView()
    {
        InitializeComponent();
        Loaded += (_, _) =>
        {
            ShowMicrophones();
            ShowLanguages();
            ShowCompatibility();
        };
    }

    public SettingsViewModel? ViewModel
    {
        get => _viewModel;
        set
        {
            _viewModel = value;
            Bindings.Update();
            if (IsLoaded)
            {
                ShowLanguages();
                ShowCompatibility();
            }
        }
    }

    public event RoutedEventHandler? StorageRequested;

    private void OnStorageRequested(object sender, RoutedEventArgs e) => StorageRequested?.Invoke(this, e);

    /// <summary>The microphones Windows has now; the first entry follows Windows' own choice.</summary>
    private void ShowMicrophones()
    {
        var devices = new List<AudioInputDevice> { new("", Localized.Get("MicrophoneDefault"), IsDefault: true) };
        try
        {
            devices.AddRange(AudioDevices.Microphones());
        }
        catch (System.Runtime.InteropServices.COMException)
        {
            // No audio service: only the default entry is offered.
        }
        MicrophoneBox.ItemsSource = devices;
        MicrophoneBox.SelectedItem = devices.FirstOrDefault(device => device.Id == (_viewModel?.MicrophoneDeviceId ?? "")) ?? devices[0];
    }

    private void OnMicrophoneChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_viewModel is null || MicrophoneBox.SelectedItem is not AudioInputDevice device) return;
        _viewModel.MicrophoneDeviceId = device.Id.Length == 0 ? null : device.Id;
    }

    private sealed record LanguageOption(string? Code, string Name);

    private void ShowLanguages()
    {
        var selectedCode = _viewModel?.TranscriptionLanguageCode;
        var automatic = new LanguageOption(null, Localized.Get("TranscriptionLanguageAuto"));
        var options = TranscriptionLanguage.Choices
            .Select(code => new LanguageOption(code, TranscriptionLanguage.DisplayName(code)))
            .OrderBy(language => language.Name, StringComparer.CurrentCulture);
        TranscriptionLanguageBox.ItemsSource = new[] { automatic }.Concat(options).ToArray();
        TranscriptionLanguageBox.SelectedItem = TranscriptionLanguageBox.Items
            .OfType<LanguageOption>().FirstOrDefault(option => option.Code == selectedCode) ?? automatic;
    }

    private void OnLanguageChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_viewModel is not null && TranscriptionLanguageBox.SelectedItem is LanguageOption option)
            _viewModel.TranscriptionLanguageCode = option.Code;
    }

    private void ShowCompatibility()
    {
        var architecture = RuntimeInformation.ProcessArchitecture;
        var memory = WhisperPerformanceProfile.Current().PhysicalMemory;
        var limitedCpu = architecture == Architecture.X64 && (!Avx2.IsSupported || !Fma.IsSupported);
        var assessment = limitedCpu ? "AiCompatibilityCheckCpu"
            : memory >= WhisperPerformanceProfile.SixteenGigabyteThreshold ? "AiCompatibilityHeadroom"
            : "AiCompatibilityTurbo";
        AiCompatibilitySummary.Text = Localized.Get(assessment);
        var free = _viewModel?.ModelDriveFreeBytes;
        var memoryText = Localized.Format("AiCompatibilityMemory", architecture, memory / 1_073_741_824d);
        AiCompatibilityDetails.Text = free is { } bytes
            ? memoryText + " · " + Localized.Format("AiCompatibilityStorage", bytes / 1_000_000_000d)
            : memoryText;
    }

    private async void OnDownloadModels(object sender, RoutedEventArgs e)
    {
        if (_viewModel is not null) await _viewModel.DownloadModelsAsync();
    }

    private void OnCancelDownload(object sender, RoutedEventArgs e) => _viewModel?.CancelDownload();
}
