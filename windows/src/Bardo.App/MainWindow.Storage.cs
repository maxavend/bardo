using Bardo.App.Services;
using Bardo.Audio;
using Bardo.Domain;
using Bardo.Library;
using Bardo.Persistence;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Windows.Media.Playback;
using Windows.Storage.Pickers;

namespace Bardo.App;

public sealed partial class MainWindow
{
    private string _storageModelsDirectory = "";
    private CancellationTokenSource? _storageWork;
    private bool _compressionActive;
    private bool _storageWindowClosed;

    private void InitializeStorage(string modelsDirectory)
    {
        _storageModelsDirectory = modelsDirectory;
        Closed += (_, _) =>
        {
            _storageWindowClosed = true;
            _storageWork?.Cancel();
        };
    }

    private async void OnManageStorage(object sender, RoutedEventArgs e) => await ShowStorageAsync();

    private async void OnCompressAudio(object sender, RoutedEventArgs e)
    {
        if (ViewModel.Selected?.Recording is { } recording) await ShowCompressionAsync(recording);
    }

    private async Task ShowStorageAsync()
    {
        if (_compressionActive) return;

        RecordingStorageReport report;
        try
        {
            report = await ViewModel.RecordingStore.ReadStorageAsync(_storageModelsDirectory);
        }
        catch (Exception error) when (IsStorageFailure(error))
        {
            ViewModel.ShowNotice(CompressionText.Format("StorageFailed", error.Message), isError: true);
            return;
        }

        if (_storageWindowClosed) return;
        var body = new StackPanel { Spacing = 12, MinWidth = DialogWidth(685) };
        var audioBytes = report.Entries.Sum(entry => entry.AudioBytes);
        var usage = new Grid { ColumnSpacing = 14 };
        for (var index = 0; index < 4; index++) usage.ColumnDefinitions.Add(new ColumnDefinition());
        AddUsage(usage, 0, "Audio", audioBytes);
        AddUsage(usage, 1, "LibraryOther", Math.Max(0, report.LibraryBytes - audioBytes));
        AddUsage(usage, 2, "Models", report.ModelBytes);
        AddUsage(usage, 3, "FreeDisk", report.FreeBytes);
        body.Children.Add(usage);

        var header = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        header.Children.Add(Strong(CompressionText.Get("Conversations")));
        header.Children.Add(Muted(CompressionText.Get("LargestFirst")));
        body.Children.Add(header);

        var list = new ListView
        {
            SelectionMode = ListViewSelectionMode.Multiple,
            MaxHeight = Math.Max(120, Math.Min(262, ((FrameworkElement)Content).ActualHeight - 360)),
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
        };
        AutomationProperties.SetName(list, CompressionText.Get("Conversations"));
        ListViewItem? currentItem = null;
        foreach (var entry in report.Entries)
        {
            var item = new ListViewItem
            {
                Content = StorageRow(entry),
                Tag = entry,
                HorizontalContentAlignment = HorizontalAlignment.Stretch,
            };
            list.Items.Add(item);
            if (entry.Recording.Id == ViewModel.Selected?.Id) currentItem = item;
        }
        if (report.Entries.Count == 0) body.Children.Add(Muted(CompressionText.Get("EmptyStorage")));
        else body.Children.Add(list);

        var details = new StackPanel { Spacing = 5 };
        var detailsExpander = new Expander
        {
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Header = CompressionText.Get("TrackSizes"),
            Content = ScrollContent(details, 108),
            IsEnabled = false,
        };
        AutomationProperties.SetAutomationId(detailsExpander, "StorageTrackSizes");
        body.Children.Add(detailsExpander);

        var dialog = StorageDialog(
            CompressionText.Get("ManageStorage"),
            ScrollContent(body, DialogContentHeight()),
            780);
        dialog.CloseButtonText = CompressionText.Get("Done");
        dialog.PrimaryButtonText = CompressionText.Get("CompressEllipsis");
        dialog.SecondaryButtonText = CompressionText.Get("RecycleEllipsis");
        dialog.DefaultButton = ContentDialogButton.Close;

        List<RecordingStorageEntry> Selected() => list.SelectedItems.OfType<ListViewItem>()
            .Select(item => (RecordingStorageEntry)item.Tag).ToList();

        void UpdateSelection()
        {
            var selected = Selected();
            dialog.IsPrimaryButtonEnabled = selected.Any(entry => entry.TrackSizes.Count > 0);
            dialog.IsSecondaryButtonEnabled = selected.Count > 0;
            detailsExpander.IsEnabled = selected.Count == 1 && selected[0].Recording.AudioAssets.Count > 0;
            details.Children.Clear();
            if (selected.Count != 1)
            {
                detailsExpander.IsExpanded = false;
                return;
            }
            foreach (var asset in selected[0].Recording.AudioAssets)
            {
                var label = $"{AudioCompressionWorkflow.TrackTitle(asset)} · {asset.Metadata.Codec}";
                var bytes = selected[0].TrackSizes.TryGetValue(asset.Id, out var size) ? CompressionText.Bytes(size) : "—";
                details.Children.Add(ValueRow(label, bytes));
            }
        }

        list.SelectionChanged += (_, _) => UpdateSelection();
        dialog.Opened += (_, _) =>
        {
            if (currentItem is not null && list.SelectedItems.Count == 0) list.SelectedItems.Add(currentItem);
        };
        UpdateSelection();

        var result = await dialog.ShowAsync();
        var chosen = Selected();
        if (_storageWindowClosed) return;
        if (result == ContentDialogResult.Primary)
        {
            await ShowCompressionAsync(chosen.Where(entry => entry.TrackSizes.Count > 0).ToList());
        }
        else if (result == ContentDialogResult.Secondary)
        {
            await RecycleStorageSelectionAsync(chosen);
        }
    }

    private async Task RecycleStorageSelectionAsync(IReadOnlyList<RecordingStorageEntry> chosen)
    {
        if (chosen.Count == 0) return;
        var confirmation = StorageDialog(
            CompressionText.Get("RecycleSelected"), Muted(CompressionText.Format("RecycleStoragePrompt", chosen.Count)), 530);
        confirmation.PrimaryButtonText = Localized.Get("RecycleDialogConfirm");
        confirmation.CloseButtonText = Localized.Get("Cancel");
        confirmation.DefaultButton = ContentDialogButton.Close;
        if (await confirmation.ShowAsync() != ContentDialogResult.Primary) return;

        try
        {
            await Playback.LoadAsync(null);
            foreach (var entry in chosen) await ViewModel.RecordingStore.MoveToRecycleBinAsync(entry.Recording.Id);
        }
        catch (Exception error) when (IsStorageFailure(error))
        {
            ViewModel.ShowNotice(CompressionText.Format("StorageFailed", error.Message), isError: true);
        }
        if (!_storageWindowClosed) await RefreshCompressedLibraryAsync();
    }

    private async Task ShowCompressionAsync(Recording recording)
    {
        if (_compressionActive || recording.AudioAssets.Count == 0) return;
        try
        {
            var entry = await ViewModel.RecordingStore.ReadStorageAsync(recording.Id);
            if (!_storageWindowClosed) await ShowCompressionAsync([entry]);
        }
        catch (Exception error) when (IsStorageFailure(error))
        {
            ViewModel.ShowNotice(CompressionText.Format("StorageFailed", error.Message), isError: true);
        }
    }

    private async Task ShowCompressionAsync(IReadOnlyList<RecordingStorageEntry> entries)
    {
        if (entries.Count == 0 || _compressionActive) return;
        if (ViewModel.IsWorking)
        {
            ViewModel.ShowNotice(CompressionText.Get("WorkInProgress"), isError: true);
            return;
        }

        var workflow = new AudioCompressionWorkflow(ViewModel.RecordingStore);
        var entryTitles = entries.Select(entry => LibraryFormatting.RecordingTitle(entry.Recording)).ToArray();
        var channel = entries.Any(entry => entry.Recording.AudioAssets.Any(asset => asset.Metadata.ChannelCount > 1)) ? 1 : 0;
        var canMerge = entries.Any(entry => entry.Recording.AudioAssets.Count > 1);
        var body = new StackPanel { Spacing = 12, MinWidth = DialogWidth(520) };
        body.Children.Add(Muted(entryTitles.Length == 1 ? entryTitles[0] : CompressionText.Format("SelectionCount", entryTitles.Length)));

        var formats = Enum.GetValues<AudioCompressionFormat>();
        var rates = new[] { 16, 24, 48, 96 };
        var codecControl = Choice("Format", formats.Select(format => format switch
        {
            AudioCompressionFormat.Aac => "AAC",
            AudioCompressionFormat.Opus => "Opus",
            _ => "MP3",
        }), 0);
        var rateControl = Choice("Bitrate", rates.Select(bitRate => $"{bitRate} kbps"), 1);
        var channelsControl = Choice("Channels", ["Mono", CompressionText.Get("Stereo")], channel);
        var encodingControls = new Grid { ColumnSpacing = 10 };
        var column = 0;
        foreach (var control in new[] { codecControl, rateControl, channelsControl })
        {
            encodingControls.ColumnDefinitions.Add(new ColumnDefinition());
            Grid.SetColumn(control, column++);
            encodingControls.Children.Add(control);
        }
        body.Children.Add(encodingControls);

        var merge = new CheckBox { Content = CompressionText.Get("JoinTracks"), IsChecked = canMerge };
        var copy = new CheckBox { Content = CompressionText.Get("SaveCopy") };
        if (canMerge) body.Children.Add(merge);
        body.Children.Add(copy);

        var version = Choice("Version", [CompressionText.Get("Original"), CompressionText.Get("Compressed")], 0);
        var comparison = Choice("Conversation", entryTitles, 0);
        var play = new Button { Content = CompressionText.Get("PlaySample"), MinWidth = 115, IsEnabled = false };
        AutomationProperties.SetAutomationId(play, "CompressionPreviewPlay");
        var previewStatus = Muted(CompressionText.Get("PreparingSample"));
        var preview = new StackPanel { Spacing = 8 };
        preview.Children.Add(Strong(CompressionText.Get("Preview")));
        if (entries.Count > 1) preview.Children.Add(comparison);
        var playback = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
        // The visible section heading and the accessible version name label a compact A/B comparison.
        version.Header = null;
        AutomationProperties.SetName(version, CompressionText.Get("Version"));
        playback.Children.Add(version);
        playback.Children.Add(play);
        preview.Children.Add(playback);
        preview.Children.Add(previewStatus);
        body.Children.Add(preview);

        var estimate = Strong("");
        var explain = Muted("");
        body.Children.Add(estimate);
        body.Children.Add(explain);

        var dialog = StorageDialog(CompressionText.Get("CompressAudio"), ScrollContent(body, DialogContentHeight()), 620);
        dialog.CloseButtonText = Localized.Get("Cancel");
        dialog.DefaultButton = ContentDialogButton.Primary;
        using var previewLifetime = new CancellationTokenSource();
        using var previewPlayer = new MediaPlayer { AutoPlay = false };
        using var sample = new PreviewSample(workflow, previewPlayer, previewLifetime.Token);
        var resultChosen = false;
        AudioCompressionEncoding Encoding() => new(formats[codecControl.SelectedIndex], rates[rateControl.SelectedIndex], channelsControl.SelectedIndex + 1);
        bool JoinsTracks() => canMerge && merge.IsChecked == true;
        bool KeepsCopy() => copy.IsChecked == true;

        void UpdateEstimate()
        {
            var value = AudioCompressionWorkflow.Estimate(entries, Encoding(), JoinsTracks());
            estimate.Text = KeepsCopy()
                ? CompressionText.Format("CopySize", CompressionText.Bytes(value.CopyBytes))
                : value.Saved > 0 ? CompressionText.Format("SaveSize", CompressionText.Bytes(value.Saved)) : CompressionText.Get("NoSavings");
            explain.Text = KeepsCopy()
                ? CompressionText.Get("OriginalsKept")
                : CompressionText.Format(JoinsTracks() ? "ReplaceJoined" : "ReplaceTracks", CompressionText.Bytes(value.Before), CompressionText.Bytes(value.After));
            dialog.PrimaryButtonText = CompressionText.Get(KeepsCopy() ? "ChooseFolder" : JoinsTracks() ? "JoinAndCompress" : "Compress");
            dialog.IsPrimaryButtonEnabled = KeepsCopy() || value.Saved > 0;
        }

        async Task PrepareSampleAsync()
        {
            play.Content = CompressionText.Get("PlaySample");
            play.IsEnabled = false;
            previewStatus.Text = CompressionText.Get("PreparingSample");
            try
            {
                if (!await sample.PrepareAsync(entries[comparison.SelectedIndex], JoinsTracks(), Encoding())) return;
                sample.SelectVersion(version.SelectedIndex);
                play.IsEnabled = true;
                previewStatus.Text = CompressionText.Get("ComparisonHelp");
            }
            catch (Exception error) when (IsStorageFailure(error))
            {
                previewStatus.Text = CompressionText.Format("SampleFailed", error.Message);
            }
        }

        async void ChangeEncoding(object sender, SelectionChangedEventArgs e)
        {
            if (resultChosen) return;
            UpdateEstimate();
            await PrepareSampleAsync();
        }

        codecControl.SelectionChanged += ChangeEncoding;
        rateControl.SelectionChanged += ChangeEncoding;
        channelsControl.SelectionChanged += ChangeEncoding;
        comparison.SelectionChanged += ChangeEncoding;
        merge.Click += async (_, _) =>
        {
            UpdateEstimate();
            await PrepareSampleAsync();
        };
        copy.Click += (_, _) => UpdateEstimate();
        version.SelectionChanged += (_, _) => sample.SelectVersion(version.SelectedIndex);
        play.Click += async (_, _) =>
        {
            var isPlaying = previewPlayer.PlaybackSession.PlaybackState == MediaPlaybackState.Playing;
            if (isPlaying)
            {
                previewPlayer.Pause();
                play.Content = CompressionText.Get("PlaySample");
            }
            else
            {
                await Playback.LoadAsync(null);
                previewPlayer.Play();
                play.Content = CompressionText.Get("PauseSample");
            }
        };
        previewPlayer.MediaEnded += (_, _) =>
            DispatcherQueue.TryEnqueue(() => play.Content = CompressionText.Get("PlaySample"));
        dialog.Opened += async (_, _) => await PrepareSampleAsync();
        dialog.Closing += (_, _) =>
        {
            resultChosen = true;
            previewLifetime.Cancel();
            sample.Stop();
        };
        UpdateEstimate();

        var result = await dialog.ShowAsync();
        if (_storageWindowClosed) return;
        if (result == ContentDialogResult.Primary)
        {
            string? copyFolder = null;
            if (KeepsCopy())
            {
                copyFolder = await PickCompressionFolderAsync();
                if (copyFolder is null)
                {
                    await RestoreStoragePlaybackAsync();
                    return;
                }
            }
            await RunCompressionAsync(entries, workflow, Encoding(), JoinsTracks(), copyFolder);
        }
        else
        {
            await RestoreStoragePlaybackAsync();
        }
    }

    private async Task<string?> PickCompressionFolderAsync()
    {
        var picker = new FolderPicker { SuggestedStartLocation = PickerLocationId.MusicLibrary };
        picker.FileTypeFilter.Add("*");
        WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
        return (await picker.PickSingleFolderAsync())?.Path;
    }

    private async Task RunCompressionAsync(
        IReadOnlyList<RecordingStorageEntry> entries,
        AudioCompressionWorkflow workflow,
        AudioCompressionEncoding encoding,
        bool merge,
        string? copyFolder)
    {
        _compressionActive = true;
        using var job = new CancellationTokenSource();
        _storageWork = job;
        var counter = Muted("");
        var heading = Strong("");
        var stage = Muted(CompressionText.Get("PreparingCompression"));
        var progressBar = new ProgressBar { IsIndeterminate = true };
        AutomationProperties.SetName(progressBar, CompressionText.Get("TrackProgress"));
        var stopRequested = false;
        var stop = new Button { Content = CompressionText.Get("StopAfterCurrent") };
        stop.Click += (_, _) =>
        {
            stopRequested = true;
            stop.Content = CompressionText.Get("StoppingAfterCurrent");
            stop.IsEnabled = false;
        };
        var body = new StackPanel { Spacing = 10, MinWidth = DialogWidth(510) };
        foreach (var element in new UIElement[] { counter, heading, stage, progressBar, stop }) body.Children.Add(element);
        var dialog = StorageDialog(CompressionText.Get("CompressAudio"), ScrollContent(body, DialogContentHeight()), 620);
        dialog.Closing += (_, args) => args.Cancel = _compressionActive && !_storageWindowClosed;
        var closed = dialog.ShowAsync();

        var failures = new List<string>();
        var copied = new List<string>();
        long bytes = 0;
        var attempted = 0;
        try
        {
            if (copyFolder is null) await Playback.LoadAsync(null);
            for (var index = 0; index < entries.Count; index++)
            {
                if (stopRequested) break;
                job.Token.ThrowIfCancellationRequested();
                var entry = entries[index];
                attempted++;
                counter.Text = CompressionText.Format("CompressionCounter", attempted, entries.Count);
                heading.Text = LibraryFormatting.RecordingTitle(entry.Recording);
                stage.Text = CompressionText.Get("PreparingCompression");
                progressBar.IsIndeterminate = true;
                var attempt = attempted;
                var updates = new Progress<CompressionProgress>(item =>
                {
                    if (!_compressionActive || attempted != attempt) return;
                    stage.Text = CompressionText.Format("EncodingTrack", item.TrackNumber, item.TrackCount, item.Track);
                    progressBar.IsIndeterminate = false;
                    progressBar.Value = item.TrackPercent;
                });
                try
                {
                    var result = await workflow.EncodeAsync(entry, encoding, merge, copyFolder, updates, job.Token);
                    bytes += result.Bytes;
                    if (result.CopyPath is not null) copied.Add(result.CopyPath);
                }
                catch (Exception error) when (IsStorageFailure(error))
                {
                    failures.Add($"{heading.Text} · {error.Message}");
                }
            }
        }
        catch (OperationCanceledException) when (job.IsCancellationRequested)
        {
            return;
        }
        finally
        {
            _compressionActive = false;
            _storageWork = null;
        }

        if (_storageWindowClosed) return;
        await RefreshCompressedLibraryAsync();
        if (_storageWindowClosed) return;

        body.Children.Clear();
        body.Children.Add(Strong(CompressionText.Format(copyFolder is null ? "SavedSpace" : "CopiedSize", CompressionText.Bytes(bytes))));
        if (attempted < entries.Count) body.Children.Add(Muted(CompressionText.Format("StoppedCount", attempted, entries.Count)));
        foreach (var failure in failures) body.Children.Add(Muted(failure));

        if (copied.Count > 0 && copyFolder is not null)
        {
            var show = new Button { Content = CompressionText.Get("OpenCopies") };
            show.Click += (_, _) => OpenInExplorer(copied.Count == 1 ? copied[0] : copyFolder);
            body.Children.Add(show);
        }
        dialog.CloseButtonText = CompressionText.Get("Done");
        dialog.DefaultButton = ContentDialogButton.Close;
        await closed;
    }

    private async Task RefreshCompressedLibraryAsync()
    {
        await LoadAsync();
        if (_storageWindowClosed) return;
        await RestoreStoragePlaybackAsync();
        await ShowOverviewAsync();
    }

    private async Task RestoreStoragePlaybackAsync()
    {
        try
        {
            await Playback.LoadAsync(ViewModel.Selected?.Recording);
        }
        catch (Exception error) when (IsStorageFailure(error))
        {
            ViewModel.ShowNotice(CompressionText.Format("StorageFailed", error.Message), isError: true);
        }
    }

    private ContentDialog StorageDialog(string title, UIElement content, double maxWidth)
    {
        var root = (FrameworkElement)Content;
        var dialog = new ContentDialog
        {
            XamlRoot = root.XamlRoot,
            RequestedTheme = root.ActualTheme,
            Title = title,
            Content = content,
        };
        dialog.Resources["ContentDialogMaxWidth"] = maxWidth;
        return dialog;
    }

    private double DialogWidth(double maximum) => Math.Clamp(((FrameworkElement)Content).ActualWidth - 112, 330, maximum);

    private double DialogContentHeight() => Math.Clamp(((FrameworkElement)Content).ActualHeight - 148, 250, 520);

    private static ComboBox Choice(string label, IEnumerable<string> options, int selected) => new()
    {
        Header = CompressionText.Get(label),
        ItemsSource = options.ToArray(),
        SelectedIndex = selected,
        HorizontalAlignment = HorizontalAlignment.Stretch,
    };

    private static ScrollViewer ScrollContent(UIElement child, double maxHeight) => new()
    {
        Content = child,
        MaxHeight = maxHeight,
        VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
        HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
    };

    private static TextBlock Strong(string text) => new()
    {
        Text = text, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap,
    };

    private static TextBlock Muted(string text) => new()
    {
        Text = text,
        Style = (Style)Application.Current.Resources["SecondaryCaptionTextBlockStyle"],
        TextWrapping = TextWrapping.Wrap,
    };

    private static void AddUsage(Grid grid, int column, string title, long? bytes)
    {
        var cell = new StackPanel { Spacing = 3 };
        cell.Children.Add(Muted(CompressionText.Get(title)));
        cell.Children.Add(new TextBlock
        {
            Text = bytes.HasValue ? CompressionText.Bytes(bytes.Value) : "—",
            FontSize = 18,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
        });
        Grid.SetColumn(cell, column);
        grid.Children.Add(cell);
    }

    private static Grid ValueRow(string label, string text)
    {
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.Children.Add(Strong(label));
        var value = Muted(text);
        Grid.SetColumn(value, 1);
        grid.Children.Add(value);
        return grid;
    }

    private static StackPanel StorageRow(RecordingStorageEntry entry)
    {
        var block = new StackPanel { Spacing = 2, Margin = new Thickness(0, 5, 0, 5) };
        block.Children.Add(ValueRow(LibraryFormatting.RecordingTitle(entry.Recording), CompressionText.Bytes(entry.TotalBytes)));
        var duration = DurationFormatting.Duration(entry.Recording.Duration ?? 0);
        var tracks = entry.Recording.AudioAssets.Count;
        var codecs = string.Join(" / ", entry.Recording.AudioAssets.Select(asset => asset.Metadata.Codec).Distinct());
        var metadata = CompressionText.Format(tracks == 1 ? "SingleTrack" : "MultipleTracks", duration, tracks);
        block.Children.Add(Muted(codecs.Length == 0 ? metadata : $"{metadata} · {codecs}"));
        return block;
    }

    private static bool IsStorageFailure(Exception error) =>
        error is IOException or UnauthorizedAccessException or RecordingStoreException or InvalidOperationException
            or System.Runtime.InteropServices.COMException or NotSupportedException or System.ComponentModel.Win32Exception;
}
