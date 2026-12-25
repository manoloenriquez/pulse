import PulseCore
import SwiftUI

/// Pages on the web. The App Store listing names the same two. They open in the browser; Pulse itself loads nothing.
enum ProjectLink: String {
    case privacyPolicy = "PRIVACY.md"
    case support = "SUPPORT.md"

    var url: URL { URL(string: "https://github.com/manoloenriquez/pulse/blob/main/docs/")!.appending(path: rawValue) }
}

/// A row that leaves the app, and says so.
struct ProjectLinkRow: View {
    let title: String
    let link: ProjectLink

    var body: some View {
        Link(destination: link.url) {
            HStack {
                Text(title).foregroundStyle(Palette.textPrimary)
                Spacer()
                Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
            .contentShape(.rect)
        }
        .accessibilityHint("Opens in your browser")
    }
}

struct AlgorithmsView: View {
    private static let groups: [(String, [MetricID])] = [
        ("Scores", [.recovery, .strain, .sleep, .energy, .stress]),
        ("Heart", [.restingHeartRate, .hrvRMSSD, .hrvSDNN, .hrvMorning]),
        ("Sleep", [.sleepDebt, .sleepConsistency, .sleepEfficiency]),
        ("Training", [.trainingLoad, .strengthVolume]),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                Text("Every score is calculated on this iPhone with fixed, published rules. The scores are Pulse's own. They are not comparable with numbers from WHOOP, Garmin or Apple, and they are not medical advice.")
                    .font(.body).foregroundStyle(Palette.textSecondary)
                ForEach(Self.groups, id: \.0) { title, metrics in
                    DetailSection(title: title) {
                        VStack(alignment: .leading, spacing: Space.xl) {
                            ForEach(metrics) { metric in
                                VStack(alignment: .leading, spacing: Space.xs) {
                                    Text(metric.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                                    Text(metric.presentation.method).font(.subheadline).foregroundStyle(Palette.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                }
                DetailSection(title: "Your normal") {
                    Text("Ranges come from your own last 60 days, using the middle of your values so that single odd days have little effect. Pulse needs at least seven usable days and marks early ranges as less certain. Missing data is left out and never counted as zero.")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(Space.l)
        }
        .screenBackground()
        .navigationTitle("How the numbers are made").navigationBarTitleDisplayMode(.inline)
    }
}

struct PrivacyView: View {
    private static let points: [(String, String)] = [
        ("Stays on your iPhone", "Pulse has no account, no server and no analytics. It makes no network requests of its own."),
        ("Protected by iOS", "The database is encrypted by your passcode. It opens after the first unlock following a restart, so that recording can continue while your iPhone is locked."),
        ("Maps", "If you open a workout with a route, Apple Maps loads the map images for that area. Pulse does not send your route anywhere."),
        ("Apple Health", "Pulse reads only the kinds of data you allow. It writes only workouts you record, and only if you turn that on."),
        ("Location", "Used only while you record an outdoor workout with a route."),
        ("Backups", "Your iPhone's own backups include Pulse. Exports and backups you share from Pulse are not encrypted."),
        ("Deleting", "Delete all data in Settings removes everything Pulse stored. Data in Apple Health is not changed."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                ForEach(Self.points, id: \.0) { title, text in
                    VStack(alignment: .leading, spacing: Space.xs) {
                        Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
                        Text(text).font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
                ProjectLinkRow(title: "Read the full privacy policy", link: .privacyPolicy).frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(Space.l)
        }
        .screenBackground()
        .navigationTitle("Privacy").navigationBarTitleDisplayMode(.inline)
    }
}

struct AcknowledgementsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                DetailSection(title: "Software") {
                    VStack(alignment: .leading, spacing: Space.m) {
                        Text("GRDB.swift, Copyright (C) 2015-2025 Gwendal Roué").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(Self.mit).font(.footnote).foregroundStyle(Palette.textSecondary).textSelection(.enabled)
                    }
                }
                DetailSection(title: "Research") {
                    Text("Strain follows the training impulse method by Banister. HRV handling follows the 1996 Task Force standards. Load compares short and long averages in the way common in sports science. The full list with links is in the project documentation.")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                DetailSection(title: "Independence") {
                    Text("Pulse is an independent open source project. It is not affiliated with or endorsed by Apple, WHOOP, Garmin or any other brand it names. Product names belong to their owners.")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            .padding(Space.l)
        }
        .screenBackground()
        .navigationTitle("Acknowledgements").navigationBarTitleDisplayMode(.inline)
    }

    private static let mit = """
    Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
    """
}
