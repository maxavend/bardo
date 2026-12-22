using Bardo.App.Controls;
using Microsoft.UI.Xaml;

namespace Bardo.App;

public sealed partial class MainWindow
{
    private void OnTranscriptPlaybackTextLoaded(object sender, RoutedEventArgs e) =>
        ((TranscriptPlaybackText)sender).Attach(Playback, ViewModel);
}
