import PulseCore
import SwiftUI

struct HealthView: View { var body: some View { Text("Health") } }
struct MetricDestination: View { let metric: MetricID; let day: LocalDay?; var body: some View { Text(metric.title) } }
