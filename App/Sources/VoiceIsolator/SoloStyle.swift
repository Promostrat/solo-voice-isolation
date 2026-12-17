import AppKit
import SwiftUI

/// Solo's look (Caleb, 15 Dec 2026: "native macOS + Solo green"): follows light and dark mode,
/// grouped cards with properly sized row icons, little text with explanations behind an "i",
/// and the app icon's teal-green as the one accent (listening dot, meters, switches).
enum SoloStyle {
    /// Solo green, sampled from the approved mock-up (#19C39A) and the 1C icon. One shade per
    /// appearance: a touch deeper on light backgrounds, a touch brighter on dark ones, so the
    /// dot, meters and switches read on both. Change the accent here and nowhere else.
    static let greenLight = NSColor(srgbRed: 0x17 / 255, green: 0xBC / 255, blue: 0x94 / 255, alpha: 1)
    static let greenDark = NSColor(srgbRed: 0x24 / 255, green: 0xD6 / 255, blue: 0xA8 / 255, alpha: 1)
    static let greenNS = NSColor(name: "SoloGreen") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? greenDark : greenLight
    }
    static let green = Color(nsColor: greenNS)

    /// The cards' fill: white on light, a faint lift on dark (as in the mock-up).
    static let cardFillNS = NSColor(name: "SoloCard") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(white: 1, alpha: 0.07) : NSColor(white: 1, alpha: 0.92)
    }
    static let cardStrokeNS = NSColor(name: "SoloCardStroke") { appearance in
        appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 0, alpha: 0.08)
    }

    /// Panel width (points): 320 before the rebrand, 20 more so a row fits its icon, title and a
    /// mic name like "MacBook Pro Microphone" without cutting it (with a few points to spare).
    static let panelWidth: CGFloat = 340
    /// Row icons: one column, sized like System Settings' row symbols (Caleb's note: the
    /// mock-up's were far too small).
    static let iconColumn: CGFloat = 22
    static let iconSize: CGFloat = 15
    /// Where row text starts inside a card (icon column plus its gap), for captions under a row.
    static let rowTextInset: CGFloat = iconColumn + 8
    static let cardPadding = EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12)
}

/// A rounded group of rows (the mock-up's cards).
struct SoloCard<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(SoloStyle.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: SoloStyle.cardFillNS))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: SoloStyle.cardStrokeNS), lineWidth: 0.5))
            )
    }
}

/// A thin separator between rows of a card, starting under the row text (like System Settings).
struct SoloRowDivider: View {
    var inset: CGFloat = SoloStyle.rowTextInset
    var body: some View {
        Rectangle().fill(Color.secondary.opacity(0.22)).frame(height: 0.5).padding(.leading, inset)
    }
}

/// A row's symbol in the shared icon column.
struct SoloRowIcon: View {
    let systemName: String
    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: SoloStyle.iconSize, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(.secondary)
            .frame(width: SoloStyle.iconColumn, alignment: .center)
            .accessibilityHidden(true)
    }
}

/// The "i" that holds an explanation (Caleb: far less text, explanations behind an "i").
/// Click for a popover; hovering shows the same text as a tooltip.
struct InfoButton: View {
    let text: String
    /// What it explains, for VoiceOver ("About Only my voice").
    let topic: String
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel("About \(topic)")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            InfoPopoverText(text: text)
        }
    }
}

/// The popover's content (also rendered on its own for review).
struct InfoPopoverText: View {
    let text: String
    var body: some View {
        Text(verbatim: text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 260, alignment: .leading)
            .padding(12)
    }
}

/// A row's value as a compact pop-up (the mock-up's pills): the current choice and a chevron,
/// opening a menu with a check by the chosen item. Long names are cut in the middle. Items after
/// the choices (`extra`) follow a separator.
struct SoloMenuPicker<Value: Hashable, Items: View, Extra: View>: View {
    /// What is being chosen (VoiceOver and the menu's picker).
    let title: String
    @Binding var selection: Value
    /// The current choice as shown (callers cap very long names, see `SoloText.shortName`).
    let current: String
    /// The current choice in full, for VoiceOver (defaults to `current`).
    var fullCurrent: String?
    /// A note after the choice that is never cut, in orange (" (not connected)"); the choice
    /// gives way first.
    var note: String?
    /// The choices can't be changed now (the menu still opens for `extra`); the pill reads dimmed.
    var choicesDisabled = false
    @ViewBuilder var items: Items
    @ViewBuilder var extra: Extra
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { items }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(choicesDisabled)
            if Extra.self != EmptyView.self {
                Divider()
                extra
            }
        } label: {
            HStack(spacing: 3) {
                HStack(spacing: 0) {
                    Text(current).lineLimit(1).truncationMode(.middle)
                    if let note {
                        Text(note).lineLimit(1).fixedSize().foregroundStyle(.orange)
                    }
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 12))
            .foregroundStyle(enabled && !choicesDisabled ? Color.primary : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.secondary.opacity(0.13)))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        // Hugs its text; gives way (cut in the middle) before the row's title does.
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel(title)
        .accessibilityValue(fullCurrent ?? current)
    }
}

extension SoloMenuPicker where Extra == EmptyView {
    init(title: String, selection: Binding<Value>, current: String, fullCurrent: String? = nil,
         note: String? = nil, choicesDisabled: Bool = false, @ViewBuilder items: () -> Items) {
        self.init(title: title, selection: selection, current: current, fullCurrent: fullCurrent,
                  note: note, choicesDisabled: choicesDisabled, items: items, extra: { EmptyView() })
    }
}

/// A row's action as a pill the size of the menu pills, tinted Solo green (e.g. "Train my
/// voice…"). Drawn here, not with AppKit's prominent button, which turns plain grey whenever the
/// app isn't active (as a menu bar app often isn't).
struct SoloPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(enabled ? Color.primary : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(SoloStyle.green.opacity(configuration.isPressed ? 0.42 : 0.26)))
            .contentShape(Rectangle())
    }
}

/// The on/off switch in Solo green. Drawn here rather than by AppKit so it's Solo green on every
/// macOS version and in every state the app can be in (AppKit greys an inactive app's switches,
/// and doesn't tint them on every version). Still a Toggle: VoiceOver reads it as a switch, and
/// it's a button for clicks, Space and full keyboard access.
struct SoloSwitchStyle: ToggleStyle {
    /// Large for the panel's main switch, small for rows.
    var large = false
    /// Off where the row draws its own title (the panel); VoiceOver still reads the label.
    var showsLabel = true
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let width: CGFloat = large ? 38 : 32
        let height: CGFloat = large ? 22 : 18
        let knob = height - 4
        return HStack(spacing: 8) {
            if showsLabel {
                configuration.label
                Spacer(minLength: 0)
            }
            Button { configuration.isOn.toggle() } label: {
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    // Disabled dims the track only: a dimmed white knob all but vanished on the
                    // light card (review finding, 15 Dec 2026); the knob stays solid, outlined.
                    Capsule()
                        .fill(configuration.isOn ? SoloStyle.green : Color.secondary.opacity(0.28))
                        .opacity(enabled ? 1 : 0.5)
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().strokeBorder(Color.black.opacity(enabled ? 0 : 0.15), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                        .frame(width: knob, height: knob)
                        .padding(2)
                }
                .frame(width: width, height: height)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
                .contentShape(Capsule())
            }
            // Not .plain: that fades the whole switch, knob included, when disabled.
            .buttonStyle(SoloBareButtonStyle())
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// A button that draws only its label: no fade when disabled (the label draws that itself).
struct SoloBareButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

/// A thin progress bar that turns Solo green when full (grey until then). Drawn here because
/// AppKit's bar ignores the tint whenever the app isn't active; VoiceOver still reads a
/// progress indicator.
struct SoloProgressBar: View {
    let value: Double
    let total: Double

    private var fraction: CGFloat { total > 0 ? CGFloat(max(0, min(1, value / total))) : 0 }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.2))
                Capsule()
                    .fill(fraction >= 1 ? SoloStyle.green : Color.secondary.opacity(0.55))
                    .frame(width: geo.size.width * fraction)
            }
        }
        .frame(height: 6)
        .accessibilityRepresentation {
            ProgressView(value: min(value, total), total: max(total, 1))
        }
    }
}

/// The listening dot.
struct SoloDot: View {
    var color: Color = SoloStyle.green
    var body: some View {
        Circle().fill(color).frame(width: 8, height: 8)
            .shadow(color: color.opacity(0.6), radius: 3)
            .accessibilityHidden(true)
    }
}

/// The app's icon for headers. The app passes its own; the off-screen renders pass a file.
struct SoloAppIconKey: EnvironmentKey {
    static var defaultValue: NSImage? { nil }
}

extension EnvironmentValues {
    var soloAppIcon: NSImage? {
        get { self[SoloAppIconKey.self] }
        set { self[SoloAppIconKey.self] = newValue }
    }
}

struct SoloAppIcon: View {
    let size: CGFloat
    @Environment(\.soloAppIcon) private var icon

    var body: some View {
        Image(nsImage: icon ?? NSApplication.shared.applicationIconImage ?? NSImage())
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
