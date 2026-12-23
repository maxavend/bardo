import SwiftUI

extension View {
    /// Applies Liquid Glass only to a genuinely floating interactive control.
    ///
    /// Bardo deliberately avoids custom glass for navigation, toolbars,
    /// content cards, forms, and buttons because native SwiftUI controls
    /// receive the platform appearance automatically.
    @ViewBuilder
    func bardoGlassSurface(cornerRadius: CGFloat = 12, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: .rect(cornerRadius: cornerRadius)
            )
        } else {
            self
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(.separator.opacity(0.3), lineWidth: 0.5)
                }
        }
    }

    /// A screen's one main action: prominent Liquid Glass on macOS 26 and later,
    /// the bordered prominent button before.
    @ViewBuilder
    func bardoPrimaryAction() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .bardoBrandFill()
        } else {
            buttonStyle(.borderedProminent)
                .bardoBrandFill()
        }
    }

    /// A choice between a few options, in the same shape and height as the buttons.
    @ViewBuilder
    func bardoSegmented() -> some View {
        if #available(macOS 26.0, *) {
            pickerStyle(.segmented)
                .controlSize(.large)
                .tint(BardoColor.brand)
        } else {
            pickerStyle(.segmented)
                .tint(BardoColor.brand)
        }
    }

    /// A single-line field, as tall as the buttons beside it.
    func bardoField() -> some View {
        textFieldStyle(.roundedBorder)
            .controlSize(.large)
    }

    /// Fills a prominent button with the brand yellow and gives its label a readable colour.
    func bardoBrandFill() -> some View {
        modifier(BardoBrandFill())
    }

    /// A screen's other actions, in clear Liquid Glass beside the main one.
    @ViewBuilder
    func bardoSecondaryAction() -> some View {
        if #available(macOS 26.0, *) {
            buttonStyle(.glass)
                .buttonBorderShape(.capsule)
        } else {
            buttonStyle(.bordered)
        }
    }

    /// A full-radius glass surface for floating status, such as an active recording.
    @ViewBuilder
    func bardoGlassCapsule() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(.separator.opacity(0.3), lineWidth: 0.5)
                }
        }
    }

    /// A stable Apple Music-like playback surface. The glass container itself
    /// is intentionally non-interactive so button presses never scale or morph
    /// the whole player.
    @ViewBuilder
    func bardoPlaybackSurface() -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .capsule)
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .stroke(.separator.opacity(0.25), lineWidth: 0.5)
                }
        }
    }

    /// A floating bar at the bottom of a scrolling document. On macOS 26 the bar
    /// joins the safe area, so content stops above it and the system scroll edge
    /// effect keeps text from showing through the glass behind its controls.
    @ViewBuilder
    func bardoBottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: .bottom, spacing: 0, content: bar)
        } else {
            overlay(alignment: .bottom, content: bar)
        }
    }

    /// A bar pinned above a scrolling document, with the same scroll-edge treatment as
    /// `bardoBottomBar` on macOS 26 and a plain material before that.
    /// Content scrolling under the top bars blurs away progressively, with the system's
    /// soft scroll edge, rather than being cut at a line. Applied to the scroll view itself.
    @ViewBuilder
    func bardoSoftTopEdge() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    @ViewBuilder
    func bardoTopBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(macOS 26.0, *) {
            safeAreaBar(edge: .top, spacing: 0, content: bar)
        } else {
            safeAreaInset(edge: .top, spacing: 0) {
                bar().background(.bar)
            }
        }
    }

    // IMPORTANT: SearchToolbarBehavior.minimize is explicitly unavailable on
    // macOS in the Xcode 26 SDK. Do not gate it with #available(macOS:); that
    // still fails to compile. For Bardo's macOS toolbar search, use SwiftUI
    // .searchable(..., placement: .toolbar) or bridge to NSSearchToolbarItem
    // when explicit collapsed/expanded AppKit behavior is required.

}

/// The system draws a prominent button's label in white, unreadable on yellow. It also
/// drops the fill when the button is disabled or its window is in the background, where
/// the dark label would be lost in dark mode, so those states keep the system's label.
private struct BardoBrandFill: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.appearsActive) private var appearsActive

    func body(content: Content) -> some View {
        content
            .tint(BardoColor.brand)
            .foregroundStyle(isEnabled && appearsActive ? AnyShapeStyle(BardoColor.onBrand) : AnyShapeStyle(.primary))
    }
}

/// A form row with a segmented choice. A labelled picker lines its title up with the first
/// line of the row, off centre beside the taller control.
struct SegmentedRow<Choice: View>: View {
    private let title: LocalizedStringKey
    private let choice: Choice

    init(_ title: LocalizedStringKey, @ViewBuilder choice: () -> Choice) {
        self.title = title
        self.choice = choice()
    }

    var body: some View {
        HStack {
            Text(title)
                .accessibilityHidden(true)
            Spacer(minLength: 12)
            choice
                .bardoSegmented()
                .labelsHidden()
                .fixedSize()
        }
    }
}
