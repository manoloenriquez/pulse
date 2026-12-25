import SwiftUI
import WidgetKit

@main
struct PulseWidgetBundle: WidgetBundle {
    var body: some Widget {
        RecoveryWidget()
        SleepWidget()
        StrainWidget()
        OverviewWidget()
        WorkoutLiveActivity()
    }
}
