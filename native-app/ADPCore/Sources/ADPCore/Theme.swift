// Theme.swift — the always-dark palette and progress ring used by the popover.
// Values come from docs/designs/punch-assist-revised-popover.html.

import SwiftUI

/// The mockup colors. The popover is always dark, so no value reads a semantic
/// system color.
public enum Palette {
    /// Card surface: popover background and container background.
    public static let background = Color(hex: 0x1D1D20)
    /// Raised inner surface: banners and cards on the background.
    public static let surfaceRaised = Color(hex: 0x252528)
    /// Dividers, row separators, timeline track, ring track and chip fill.
    public static let border = Color(hex: 0x2C2C30)
    /// Hairline edge on raised surfaces.
    public static let hairline = Color.white.opacity(0.08)
    public static let textPrimary = Color.white
    /// Secondary text: white at reduced alpha, never a hardcoded grey.
    public static let textSecondary = Color.white.opacity(0.56)
    /// Ring arc and worked segments.
    public static let blue = Color(hex: 0x4F9BFF)
    /// Primary button fill.
    public static let buttonBlue = Color(hex: 0x2F6FED)
    /// Footer link.
    public static let link = Color(hex: 0x6EA8FF)
    /// Done state: arc and figure.
    public static let green = Color(hex: 0x34C759)
    public static let orange = Color(hex: 0xF5A524)
    /// Clock-out arrow, error text and expired dot.
    public static let danger = Color(hex: 0xFF8A7A)
    /// Non-lunch break segment in the timeline.
    public static let breakGrey = Color(hex: 0x35353A)
}

/// Continuous-curve radii ("squarcles") for surfaces the app draws itself.
/// The popover panel clips its own 12 pt continuous corners. Cards, controls
/// and chips use these values.
public enum Radius {
    /// Banners and raised cards.
    public static let card: CGFloat = 12
    /// Buttons and compact controls.
    public static let control: CGFloat = 8
}

private extension Color {
    /// 0xRRGGBB → opaque sRGB color.
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// Circular worked/target ring.
///
/// The main figure sits in the center. An optional caption sits under it.
/// The arc starts at 12 o'clock and runs clockwise. It is blue while time
/// remains and green once the target is reached. Rounded caps prevent clipping
/// at small sizes. Both lines scale down. They do not truncate.
public struct Ring: View {
    let fraction: Double
    let done: Bool
    let diameter: CGFloat
    let lineWidth: CGFloat
    let label: String
    let font: Font
    let labelPadding: CGFloat
    let subtitle: String?

    public init(
        fraction: Double,
        done: Bool,
        diameter: CGFloat,
        lineWidth: CGFloat,
        label: String,
        font: Font,
        labelPadding: CGFloat,
        subtitle: String? = nil
    ) {
        self.fraction = fraction
        self.done = done
        self.diameter = diameter
        self.lineWidth = lineWidth
        self.label = label
        self.font = font
        self.labelPadding = labelPadding
        self.subtitle = subtitle
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(Palette.border, lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    done ? Palette.green : Palette.blue,
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))

            VStack(spacing: 0) {
                Text(label)
                    .font(font)
                    .monospacedDigit()
                    .foregroundStyle(done ? Palette.green : Palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(done ? Palette.green : Palette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            .padding(.horizontal, labelPadding)
        }
        .frame(width: diameter, height: diameter)
    }
}
