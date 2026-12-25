import MapKit
import PulseCore
import PulseServices
import SwiftUI

nonisolated enum RouteGeometry {
    /// Evenly drops points until at most `limit` remain. A line on a phone cannot show more.
    static func thinned(_ points: [RoutePoint], to limit: Int) -> [RoutePoint] {
        guard points.count > limit, limit > 1, let last = points.last else { return points }
        let step = Double(points.count - 1) / Double(limit - 1)
        return (0..<(limit - 1)).map { points[Int(Double($0) * step)] } + [last]
    }

    static func region(for points: [RoutePoint]) -> MKCoordinateRegion? {
        guard let first = points.first else { return nil }
        var south = first.latitude, north = first.latitude, west = first.longitude, east = first.longitude
        for point in points {
            south = min(south, point.latitude); north = max(north, point.latitude)
            west = min(west, point.longitude); east = max(east, point.longitude)
        }
        return MKCoordinateRegion(center: .init(latitude: (south + north) / 2, longitude: (west + east) / 2),
                                  span: .init(latitudeDelta: max((north - south) * 1.35, 0.003), longitudeDelta: max((east - west) * 1.35, 0.003)))
    }
}

private extension RoutePoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// A route on a muted map. Interrupted stretches are not joined.
struct RouteMap: View, Equatable {
    let segments: [[RoutePoint]]
    /// Follows the newest point instead of showing the whole route.
    var isLive = false
    var isInteractive = false
    @State private var camera: MapCameraPosition = .automatic
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    nonisolated static func == (a: Self, b: Self) -> Bool { a.segments == b.segments && a.isLive == b.isLive && a.isInteractive == b.isInteractive }

    private var latest: RoutePoint? { segments.last?.last }

    var body: some View {
        Map(position: $camera, interactionModes: isInteractive ? [.pan, .zoom] : []) {
            ForEach(segments.indices, id: \.self) { index in
                MapPolyline(coordinates: segments[index].map(\.coordinate))
                    .stroke(Palette.strain, style: .init(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            if !isLive, let first = segments.first?.first {
                Annotation("Start", coordinate: first.coordinate) { marker(filled: false) }.annotationTitles(.hidden)
            }
            if let latest {
                Annotation(isLive ? "You" : "Finish", coordinate: latest.coordinate) { marker(filled: true) }.annotationTitles(.hidden)
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControlVisibility(.hidden)
        .onAppear(perform: aim)
        .onChange(of: latest) { if isLive { withAnimation(reduceMotion ? nil : .easeInOut(duration: 1)) { aim() } } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isLive ? "Map of your position" : "Map of the route")
    }

    private func marker(filled: Bool) -> some View {
        Circle().fill(filled ? Palette.strain : Palette.surface)
            .frame(width: 14, height: 14)
            .overlay { Circle().strokeBorder(filled ? Color.white : Palette.strain, lineWidth: 3) }
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }

    private func aim() {
        if isLive, let latest {
            camera = .camera(MapCamera(centerCoordinate: latest.coordinate, distance: 1_400))
        } else if let region = RouteGeometry.region(for: segments.flatMap(\.self)) {
            camera = .region(region)
        }
    }
}

/// The whole screen for the map, with panning and zooming.
struct RouteMapSheet: View {
    let title: String
    let segments: [[RoutePoint]]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RouteMap(segments: segments, isInteractive: true).ignoresSafeArea(edges: .bottom)
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Splits as a table with bars. The longest bar is the fastest split.
struct SplitTable: View {
    let splits: [Split]
    let activity: ActivityType
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let speeds = splits.filter { !$0.isPartial || splits.count == 1 }.map { 1 / max($0.secondsPerMeter, 0.001) }
        let fastest = speeds.max() ?? 1, slowest = speeds.min() ?? 0
        VStack(spacing: Space.s) {
            ForEach(splits) { split in
                let speed = 1 / max(split.secondsPerMeter, 0.001)
                HStack(spacing: Space.m) {
                    Text(split.isPartial ? formatter.distance(split.distance).value : "\(split.index)")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                        .frame(minWidth: 36, alignment: .leading)
                    Text(formatter.rate(secondsPerMeter: split.secondsPerMeter, for: activity).value)
                        .font(.metric(.subheadline)).foregroundStyle(Palette.textPrimary).frame(minWidth: 56, alignment: .leading)
                    if !typeSize.isAccessibilitySize {
                        GeometryReader { proxy in
                            // Differences between splits are small; the scale starts below the slowest one.
                            let floor = slowest - max((fastest - slowest) * 0.8, fastest * 0.08)
                            let share = min(max((speed - floor) / max(fastest - floor, 0.001), 0.04), 1)
                            Capsule().fill(split.isPartial ? Palette.track : (speed == fastest ? Palette.strain : Palette.strain.opacity(0.45)))
                                .frame(width: proxy.size.width * share, height: 10).frame(maxHeight: .infinity)
                        }
                        .frame(height: 20)
                    } else { Spacer() }
                    // With a pace, the time of a full split says the same thing twice.
                    if activity.profile.rate == .speed { Text(MetricFormatter.clock(split.duration)).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                        .frame(minWidth: 48, alignment: .trailing) }
                }
                .frame(minHeight: 28)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(split.isPartial ? "Last \(formatter.distance(split.distance).joined)" : "Split \(split.index)")
                .accessibilityValue("\(formatter.rate(secondsPerMeter: split.secondsPerMeter, for: activity).joined), \(MetricFormatter.clock(split.duration))")
            }
        }
    }
}
