import SwiftUI

/// 4-point spacing scale.
enum Space {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
    static let section: CGFloat = 40
}

enum Radius {
    static let small: CGFloat = 8
    static let control: CGFloat = 14
    static let card: CGFloat = 20
}

extension Animation {
    /// Critically damped: the default for state changes.
    static let settle = Animation.spring(response: 0.38, dampingFraction: 1)
}

extension Font {
    /// Metric numerals: wide, tight and tabular. Scales with Dynamic Type through `relativeTo`.
    static func metric(_ style: Font.TextStyle, weight: Font.Weight = .semibold) -> Font {
        .system(style, design: .default, weight: weight).width(.expanded).monospacedDigit()
    }
}

extension View {
    /// A single, quiet surface. Do not nest.
    func card(padding: CGFloat = Space.l) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
    }

    func screenBackground() -> some View {
        background(Palette.background.ignoresSafeArea())
    }

    /// Applies `animation` unless Reduce Motion is on, in which case changes are immediate.
    func motionAware<V: Equatable>(_ animation: Animation = .settle, value: V) -> some View {
        modifier(MotionAware(animation: animation, value: value))
    }
}

private struct MotionAware<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let animation: Animation
    let value: V
    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

/// Heading for a group of content, with an optional trailing action.
/// A form in Pulse's colours.
struct PulseForm<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        Form { Group { content }.listRowBackground(Palette.surface) }.scrollContentBackground(.hidden).screenBackground()
    }
}

struct SectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: Space.xs / 2) {
                Text(title).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            Spacer(minLength: Space.s)
            trailing.font(.subheadline.weight(.medium))
        }
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// Number and unit on one baseline; the unit is always quieter than the number.
struct MetricText: View {
    let value: String
    var unit: String?
    var style: Font.TextStyle = .title2

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.metric(style)).foregroundStyle(Palette.textPrimary)
                .contentTransition(.numericText())
            if let unit, !unit.isEmpty {
                Text(unit).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .accessibilityElement(children: .combine)
    }
}
