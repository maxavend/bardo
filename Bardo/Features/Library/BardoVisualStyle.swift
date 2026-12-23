import AppKit
import SwiftUI

/// Structural proportions shared by the native macOS library shell.
///
/// Keep these values limited to constraints SwiftUI cannot infer from the
/// semantic controls themselves. Visual styling belongs to the system.
enum BardoLayout {
    static let windowMinWidth: CGFloat = 980
    static let windowMinHeight: CGFloat = 620
    static let windowDefaultWidth: CGFloat = 1240
    static let librarySidebarMinWidth: CGFloat = 190
    static let librarySidebarIdealWidth: CGFloat = 220
    static let librarySidebarMaxWidth: CGFloat = 300
    static let listColumnMinWidth: CGFloat = 260
    static let listColumnIdealWidth: CGFloat = 310
    static let listColumnMaxWidth: CGFloat = 460
    static let detailColumnMinWidth: CGFloat = 420
    static let libraryDetailPadding: CGFloat = 28
    /// Keeps transcript lines near a comfortable reading measure.
    static let detailContentMaxWidth: CGFloat = 720

    static let playbackMaxWidth: CGFloat = 720
    static let playbackHorizontalPadding: CGFloat = 20
    static let playbackBottomPadding: CGFloat = 16
    static let playbackSurfaceHeight: CGFloat = 58
    static let playbackContentClearance: CGFloat = 96
    static let followLiveGapAbovePlayback: CGFloat = 8
}

enum BardoColor {
    /// The brand yellow, always a fill with `onBrand` on top. It reaches only 1.5:1 on
    /// white, so icons and thin bars on a light background use `accent`.
    static let brand = Color(red: 1, green: 201 / 255, blue: 40 / 255)
    /// Text and icons on `brand`: 11.3:1.
    static let onBrand = Color(red: 29 / 255, green: 26 / 255, blue: 20 / 255)
    /// Icons, sliders, switches and progress: ink on light, yellow on dark.
    static let accent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 201 / 255, blue: 40 / 255, alpha: 1)
            : NSColor(srgbRed: 29 / 255, green: 26 / 255, blue: 20 / 255, alpha: 1)
    })
    /// Something to review. The system orange stays near 2:1 on white.
    static let attention = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .systemOrange
            : NSColor(srgbRed: 0.62, green: 0.29, blue: 0, alpha: 1)
    })
    /// Stop recording: deeper than the system red so its white label reaches 6:1.
    static let stopRecording = Color(red: 0.76, green: 0.11, blue: 0.13)
    /// Red text on a soft red capsule: the system red stays under 4.5:1 there.
    static let resumeRecording = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 1, green: 0.56, blue: 0.53, alpha: 1)
            : NSColor(srgbRed: 0.65, green: 0.07, blue: 0.09, alpha: 1)
    })
}

/// Black or white, whichever reads better on `fill`: always at least 4.5:1.
private struct BardoReadableContent: ViewModifier {
    let fill: Color
    @Environment(\.self) private var environment

    func body(content: Content) -> some View {
        let color = fill.resolve(in: environment)
        let luminance = 0.2126 * color.linearRed + 0.7152 * color.linearGreen + 0.0722 * color.linearBlue
        content.foregroundStyle(luminance > 0.179 ? Color.black : Color.white)
    }
}

extension View {
    func bardoReadable(on fill: Color) -> some View {
        modifier(BardoReadableContent(fill: fill))
    }
}

enum BardoSpacing {
    static let detailHorizontal: CGFloat = BardoLayout.libraryDetailPadding
    static let section: CGFloat = 20
}

enum BardoCornerRadius {
    /// Reserved for the one legitimate floating glass control: playback.
    static let floating: CGFloat = 12
}

/// The system group box with room to breathe: AppKit's default inset leaves text and
/// buttons close to the edge, which reads as cramped in Bardo's progress and notice
/// cards. The box itself stays native.
struct BardoCardGroupBoxStyle: GroupBoxStyle {
    func makeBody(configuration: Configuration) -> some View {
        GroupBox {
            configuration.content
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
        } label: {
            configuration.label
        }
        .groupBoxStyle(.automatic)
    }
}

extension GroupBoxStyle where Self == BardoCardGroupBoxStyle {
    static var bardoCard: BardoCardGroupBoxStyle { BardoCardGroupBoxStyle() }
}
