// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

extension RGB {
    var color: Color { Color(.sRGB, red: Double(r) / 255, green: Double(g) / 255, blue: Double(b) / 255) }
    /// The color for the 3D view. White comes down a step, or the lights wash out its shape. Black
    /// comes up one, or there's no shape to see.
    var lit: UIColor {
        let k = 1 - 0.12 * min(1, max(0, (luminance - 0.6) / 0.4))
        let up = max(0, 0.18 - CGFloat(max(r, g, b)) / 255)
        return UIColor(red: CGFloat(r) / 255 * k + up, green: CGFloat(g) / 255 * k + up, blue: CGFloat(b) / 255 * k + up, alpha: 1)
    }
    var ui: UIColor { UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1) }
}

extension UIColor {
    func faded(toward gray: CGFloat, by k: CGFloat = 0.72) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: nil)
        return UIColor(red: r + (gray - r) * k, green: g + (gray - g) * k, blue: b + (gray - b) * k, alpha: 1)
    }
}

/// A spool seen from the side: the filament's color around a hub with the toolhead's number. An empty one is dashed.
struct Spool: View {
    var number: Int
    var color: RGB?
    var size: CGFloat = 48
    var isActive = false
    var body: some View {
        ZStack {
            if let c = color {
                Circle().fill(c.color)
                Circle().strokeBorder(.primary.opacity(0.28), lineWidth: 1)
                Circle().strokeBorder((c.luminance > 0.25 ? Color.black : .white).opacity(0.18), lineWidth: 1).padding(size * 0.14)
            } else {
                Circle().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            }
            Circle().fill(Color(uiColor: .systemBackground)).frame(width: size * 0.44, height: size * 0.44)
            Text("\(number)").font(.system(size: size * 0.27, weight: .semibold)).monospacedDigit().foregroundStyle(Color(uiColor: .label))
        }
        .frame(width: size, height: size)
        .padding(isActive ? 4 : 0)
        .overlay { if isActive { Circle().strokeBorder(.primary, lineWidth: 2) } }
        .accessibilityHidden(true)
    }
}

/// The app's one big button: ink on light, white on dark. Filament is the only color on screen.
struct BigButton: ButtonStyle {
    var quiet = false
    @Environment(\.isEnabled) private var on
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.headline).lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 52)
            // Fixed colors, not .primary: over a material that one turns see-through gray.
            .foregroundStyle(Color(uiColor: quiet ? .label : .systemBackground))
            .background(Color(uiColor: quiet ? .secondarySystemFill : .label), in: .capsule)
            .opacity(on ? (c.isPressed ? 0.75 : 1) : 0.4)
            .contentShape(.capsule)
    }
}

extension View {
    /// The panel at the bottom of the plate.
    func panel() -> some View {
        padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 16)
            .background(Color(uiColor: .systemBackground).opacity(0.94), in: .rect(cornerRadius: 34, style: .continuous))
            .shadow(color: .black.opacity(0.10), radius: 12, y: 2)
            .padding(.horizontal, 10)
            .frame(maxWidth: 620)
    }
}

extension Color {
    /// A switch that's on: ink on light. On dark it's mid-gray, since the knob is white in both.
    static let switchOn = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.56, alpha: 1) : .label })
}

/// A row that opens something, with one plain chevron.
struct Chevron: View { var body: some View { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true) } }
