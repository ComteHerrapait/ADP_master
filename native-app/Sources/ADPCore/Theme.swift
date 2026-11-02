// Theme.swift — the always-dark palette and progress ring shared by the popover
// (app) and the widget extension. Values come from the mockup
// (docs/designs/punch-assist-revised-popover.html).

import SwiftUI

/// The mockup's colors, independent of the system appearance: the popover and
/// the widget are always dark, so nothing here reads a semantic system color.
public enum Palette {
    /// Card surface: popover background, widget container background.
    public static let background = Color(hex: 0x1D1D20)
    /// Dividers, row separators, timeline track, ring track, chip fill.
    public static let border = Color(hex: 0x2C2C30)
    public static let textPrimary = Color(hex: 0xF2F2F4)
    public static let textSecondary = Color(hex: 0xA9A9B2)
    /// Ring arc and worked segments.
    public static let blue = Color(hex: 0x4F9BFF)
    /// Primary button fill.
    public static let buttonBlue = Color(hex: 0x2F6FED)
    /// Footer link.
    public static let link = Color(hex: 0x6EA8FF)
    /// Done state: arc, signed "+" figure, punch button.
    public static let green = Color(hex: 0x34C759)
    public static let orange = Color(hex: 0xF5A524)
    /// Clock-out arrow, error text, expired dot.
    public static let danger = Color(hex: 0xFF8A7A)
    /// Non-lunch break segment in the timeline.
    public static let breakGrey = Color(hex: 0x35353A)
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

/// Circular worked/target ring with the signed figure centred inside:
/// `Palette.blue` while time remains, `Palette.green` once the target is reached
/// (figure and arc share that state). The arc starts at 12 o'clock and runs
/// clockwise; rounded caps keep small sizes from looking clipped. The centre
/// text scales down instead of truncating.
public struct Ring: View {
    let fraction: Double
    let done: Bool
    let diameter: CGFloat
    let lineWidth: CGFloat
    let label: String
    let font: Font
    let labelPadding: CGFloat

    public init(
        fraction: Double,
        done: Bool,
        diameter: CGFloat,
        lineWidth: CGFloat,
        label: String,
        font: Font,
        labelPadding: CGFloat
    ) {
        self.fraction = fraction
        self.done = done
        self.diameter = diameter
        self.lineWidth = lineWidth
        self.label = label
        self.font = font
        self.labelPadding = labelPadding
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

            Text(label)
                .font(font)
                .monospacedDigit()
                .foregroundStyle(done ? Palette.green : Palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .padding(.horizontal, labelPadding)
        }
        .frame(width: diameter, height: diameter)
    }
}
