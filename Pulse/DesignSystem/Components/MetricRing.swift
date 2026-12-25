import PulseCore
import SwiftUI

/// An open gauge on a 0–100 scale. A thin outer arc marks the user's normal range or today's target,
/// so the value always reads against something personal rather than an absolute "good" or "bad".
struct MetricRing<Center: View>: View {
    /// `nil` draws a dashed track: visibly empty rather than zero.
    let value: Double?
    let color: Color
    var reference: ClosedRange<Double>?
    var lineWidth: CGFloat = 14
    /// Portion of a full circle the gauge spans.
    var sweep: Double = 0.68
    @ViewBuilder var center: Center

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown: Double = 0

    private var rotation: Angle { .degrees(90 + (1 - sweep) * 180) }
    private var fraction: Double { min(max((value ?? 0) / 100, 0), 1) }

    var body: some View {
        ZStack {
            if value == nil {
                arc(0, 1).stroke(Palette.track, style: .init(lineWidth: lineWidth * 0.35, lineCap: .round, dash: [2, lineWidth * 0.9]))
            } else {
                arc(0, 1).stroke(Palette.track, style: .init(lineWidth: lineWidth, lineCap: .round))
                arc(0, max(shown, 0.001)).stroke(color, style: .init(lineWidth: lineWidth, lineCap: .round))
            }
            if let reference, value != nil {
                arc(reference.lowerBound / 100, reference.upperBound / 100)
                    .stroke(Palette.textPrimary.opacity(0.55), style: .init(lineWidth: 2, lineCap: .round))
                    .padding(-(lineWidth / 2 + 5))
            }
            center
        }
        .padding(lineWidth / 2 + 6)
        .modifier(OpenArcCrop(sweep: sweep))
        .onAppear { update(animated: true) }
        .onChange(of: value) { update(animated: true) }
        .accessibilityElement(children: .combine)
    }

    private func arc(_ from: Double, _ to: Double) -> some Shape {
        Circle().trim(from: from * sweep, to: to * sweep).rotation(rotation)
    }

    private func update(animated: Bool) {
        withAnimation(animated && !reduceMotion ? .spring(response: 0.7, dampingFraction: 1) : nil) { shown = fraction }
    }
}

/// Lays the gauge out as a square but reports only the height the open arc uses, so what follows sits close to it.
private struct OpenArcCrop: ViewModifier {
    let sweep: Double
    func body(content: Content) -> some View { CropLayout(sweep: sweep) { content } }

    private nonisolated struct CropLayout: Layout {
        let sweep: Double
        /// The arc ends this far below the centre, as a share of the radius.
        private var visible: CGFloat { 0.5 + 0.5 * max(0.35, cos((1 - sweep) * .pi)) }

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let side = min(proposal.width ?? 200, (proposal.height ?? .infinity) / visible)
            return CGSize(width: side, height: side * visible)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: .init(width: bounds.width, height: bounds.width))
        }
    }
}

#Preview("Gauge states") {
    HStack(spacing: 24) {
        MetricRing(value: 72, color: Palette.recovery, reference: 48...74) { MetricText(value: "72") }
        MetricRing(value: 31, color: Palette.strain, reference: 40...58) { MetricText(value: "31") }
        MetricRing(value: nil, color: Palette.sleep) { Text("4 of 7").font(.footnote) }
    }
    .padding().frame(maxHeight: .infinity).screenBackground()
}
