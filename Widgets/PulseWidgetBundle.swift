import SwiftUI
import WidgetKit

@main
struct PulseWidgetBundle: WidgetBundle {
    var body: some Widget { PlaceholderWidget() }
}
struct PlaceholderWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "x", provider: P()) { _ in Text("x") }
    }
    struct E: TimelineEntry { let date: Date }
    struct P: TimelineProvider {
        func placeholder(in: Context) -> E { E(date: .now) }
        func getSnapshot(in: Context, completion: @escaping (E) -> Void) { completion(E(date: .now)) }
        func getTimeline(in: Context, completion: @escaping (Timeline<E>) -> Void) { completion(.init(entries: [], policy: .never)) }
    }
}
