import PulseCore
import SwiftUI

/// How the data of one brand reaches Pulse. Only what the maker documents, or a plain statement that it is not known.
struct WearableGuide: Identifiable {
    let kind: SourceKind
    /// Through Apple Health: history, sleep and workouts.
    let health: String
    /// Live heart rate during a workout.
    let live: String
    /// Whether the brand lets you export a workout as a file.
    var files: String?
    var note: String?

    var id: SourceKind { kind }

    static let all: [WearableGuide] = [
        WearableGuide(kind: .appleWatch,
                      health: "Your watch already saves to Apple Health. Connect Apple Health in Pulse and there is nothing else to set up.",
                      live: "An Apple Watch does not broadcast over Bluetooth. Install Pulse on your watch and start the workout there: heart rate then shows live on your iPhone.",
                      note: "Apple Health keeps HRV as SDNN. Pulse shows it, and never mixes it with the RMSSD other wearables use."),
        WearableGuide(kind: .garmin,
                      health: "In the Garmin Connect app, allow sharing with Apple Health. Garmin sends data while its app is open.",
                      live: "On the watch, turn on Broadcast Heart Rate, then search for it under Sensor in Pulse.",
                      files: "On the Garmin Connect website, open an activity and export the original file.",
                      note: "Users report that Garmin does not share HRV, so recovery may rest on resting heart rate and sleep."),
        WearableGuide(kind: .whoop,
                      health: "In the WHOOP app, turn on the Apple Health connection to share what WHOOP offers there.",
                      live: "Turn on heart rate broadcast in the WHOOP app, close that app, then search for the band under Sensor in Pulse.",
                      note: "A band that broadcasts also sends heartbeat intervals, so Pulse can measure HRV itself while you sleep and estimate the night if WHOOP does not share it. Users report that shared sleep can arrive late and without stages."),
        WearableGuide(kind: .oura,
                      health: "In the Oura app, turn on Apple Health. Oura shares sleep, heart rate, workouts and more.",
                      live: "The ring does not broadcast. Pair a chest strap or a watch with Pulse for live heart rate."),
        WearableGuide(kind: .ultrahuman,
                      health: "In the Ultrahuman app, allow writing to Apple Health.",
                      live: "The ring does not broadcast. Pair a chest strap or a watch with Pulse for live heart rate.",
                      note: "Reports differ on whether sleep stages are shared. Without them, Pulse uses the time you slept."),
        WearableGuide(kind: .coros,
                      health: "In the COROS app, connect Apple Health.",
                      live: "On the watch, turn on Broadcast Heart Rate, then search for it under Sensor in Pulse.",
                      files: "Open an activity in the COROS app or on its website and export it as FIT, TCX or GPX."),
        WearableGuide(kind: .polar,
                      health: "In the Polar Flow app, connect Apple Health.",
                      live: "A Polar chest strap works as soon as you wear it, and sends heartbeat intervals. Some Polar watches can share heart rate as well.",
                      files: "On the Polar Flow website, open a training session and export it."),
        WearableGuide(kind: .healthKit,
                      health: "Look for Apple Health in the settings of your wearable's app and allow sharing. Pulse reads whatever arrives there.",
                      live: "Any device that offers the standard Bluetooth heart rate signal works. Look for a setting called heart rate broadcast.",
                      files: "FIT, TCX and GPX files from any brand can be added under More in Train."),
    ]

    var title: String { kind == .healthKit ? "Another wearable" : kind.title }
}

struct WearableGuideView: View {
    var body: some View {
        PulseForm {
            Section {
                ForEach(WearableGuide.all) { guide in
                    NavigationLink(guide.title) { WearableGuideDetail(guide: guide) }.accessibilityIdentifier("guide.\(guide.kind.rawValue)")
                }
            } footer: {
                Text("You can use several at once. When two measured the same moment, Pulse uses the one you prefer and never adds them up.")
            }
        }
        .navigationTitle("Connect your wearable").navigationBarTitleDisplayMode(.inline)
    }
}

private struct WearableGuideDetail: View {
    let guide: WearableGuide
    @Environment(HealthController.self) private var health

    var body: some View {
        PulseForm {
            Section("Sleep, history and workouts") {
                Text(guide.health)
                switch health.status {
                case .off, .failed: Button("Connect Apple Health") { Task { await health.connect() } }.accessibilityIdentifier("guide.health")
                case .idle, .syncing: LabeledContent("Apple Health", value: "Connected")
                case .unavailable: EmptyView()
                }
            }
            Section("Live heart rate") { Text(guide.live) }
            if let files = guide.files { Section("Workout files") { Text(files) } }
            if let note = guide.note { Section("Good to know") { Text(note) } }
            Section {} footer: { Text("Menus differ between app versions. Product names belong to their owners, who have no part in Pulse.") }
        }
        .navigationTitle(guide.title).navigationBarTitleDisplayMode(.inline)
    }
}
