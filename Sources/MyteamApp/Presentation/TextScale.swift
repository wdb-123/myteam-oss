import SwiftUI

/// App-wide text size, changed from 视图 → 放大 / 缩小 / 实际大小 (⌘+ ⌘− ⌘0).
/// macOS keeps text styles at fixed sizes and ignores Dynamic Type, so views
/// describe text with `ScaledFont` and resolve it against `\.textScale`.
enum TextScale {
    static let key = "myteam.textScale"
    static let steps: [Double] = [0.85, 0.92, 1, 1.08, 1.17, 1.25, 1.35, 1.5]

    static func clamp(_ value: Double) -> Double {
        value.isFinite && value > 0 ? min(max(value, steps[0]), steps[steps.count - 1]) : 1
    }

    /// The next size up or down from `value`, or `value` at either end.
    static func step(_ value: Double, by direction: Int) -> Double {
        let value = clamp(value)
        if direction > 0 { return steps.first { $0 > value + 0.001 } ?? value }
        if direction < 0 { return steps.last { $0 < value - 0.001 } ?? value }
        return 1
    }

    /// For AppKit text that is laid out outside SwiftUI's environment.
    static var current: CGFloat { CGFloat(clamp(UserDefaults.standard.object(forKey: key) as? Double ?? 1)) }
}

extension EnvironmentValues {
    @Entry var textScale: CGFloat = 1
}

/// A text style with macOS's point sizes, scaled when it is applied.
struct ScaledFont: Equatable {
    var size: CGFloat
    var weight: Font.Weight = .regular
    var design: Font.Design = .default
    var isItalic = false
    var digits = false

    static let largeTitle = Self(size: 26)
    static let title = Self(size: 22)
    static let title2 = Self(size: 17)
    static let title3 = Self(size: 15)
    static let headline = Self(size: 13, weight: .bold)
    static let body = Self(size: 13)
    static let callout = Self(size: 12)
    static let subheadline = Self(size: 11)
    static let footnote = Self(size: 10)
    static let caption = Self(size: 10)
    static let caption2 = Self(size: 10)

    static func system(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design = .default) -> Self {
        Self(size: size, weight: weight, design: design)
    }

    static func system(_ style: Self, design: Font.Design = .default, weight: Font.Weight? = nil) -> Self {
        var copy = style
        copy.design = design
        if let weight { copy.weight = weight }
        return copy
    }

    func weight(_ weight: Font.Weight) -> Self { var copy = self; copy.weight = weight; return copy }
    func bold() -> Self { weight(.bold) }
    func italic() -> Self { var copy = self; copy.isItalic = true; return copy }
    func monospaced() -> Self { var copy = self; copy.design = .monospaced; return copy }
    func monospacedDigit() -> Self { var copy = self; copy.digits = true; return copy }

    func font(_ scale: CGFloat) -> Font {
        var font = Font.system(size: (size * scale).rounded(toPlaces: 1), weight: weight, design: design)
        if isItalic { font = font.italic() }
        if digits { font = font.monospacedDigit() }
        return font
    }

    func nsFont(_ scale: CGFloat) -> NSFont {
        let points = (size * scale).rounded(toPlaces: 1)
        switch design {
        case .monospaced: return .monospacedSystemFont(ofSize: points, weight: weight.appKit)
        default: return digits ? .monospacedDigitSystemFont(ofSize: points, weight: weight.appKit)
                                        : .systemFont(ofSize: points, weight: weight.appKit)
        }
    }
}

private extension CGFloat {
    func rounded(toPlaces places: Int) -> CGFloat {
        let factor = pow(10, CGFloat(places))
        return (self * factor).rounded() / factor
    }
}

private extension Font.Weight {
    var appKit: NSFont.Weight {
        switch self {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}

private struct ScaledFontModifier: ViewModifier {
    @Environment(\.textScale) private var scale
    let style: ScaledFont

    func body(content: Content) -> some View { content.font(style.font(scale)) }
}

extension View {
    /// `.font(_:)` that follows the app's text size.
    func scaledFont(_ style: ScaledFont) -> some View { modifier(ScaledFontModifier(style: style)) }

    /// Give a window's content the chosen text size. Text without its own font
    /// uses the scaled body size once the size is changed.
    func textScaleRoot(_ scale: Double) -> some View {
        let scale = CGFloat(TextScale.clamp(scale))
        // At 100% leave the default font unset, so small controls keep AppKit's own sizes.
        // Bordered buttons and menus draw with AppKit's control font and drop a
        // larger font, so they grow by control size instead.
        return environment(\.textScale, scale).font(scale == 1 ? nil : ScaledFont.body.font(scale))
            .controlSize(scale >= 1.08 ? .large : scale < 0.95 ? .small : .regular)
    }
}

/// 视图 menu items for the text size.
struct TextScaleCommands: Commands {
    @AppStorage(TextScale.key) private var scale = 1.0

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            Button("放大") { scale = TextScale.step(scale, by: 1) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(TextScale.step(scale, by: 1) == TextScale.clamp(scale))
            Button("缩小") { scale = TextScale.step(scale, by: -1) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(TextScale.step(scale, by: -1) == TextScale.clamp(scale))
            Button("实际大小") { scale = 1 }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(TextScale.clamp(scale) == 1)
            Divider()
        }
    }
}
