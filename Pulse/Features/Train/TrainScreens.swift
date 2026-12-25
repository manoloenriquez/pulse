import PulseCore
import SwiftUI

struct TrainView: View { var body: some View { Text("Train") } }
struct StartWorkoutView: View { var body: some View { Text("Start") } }
struct ActiveWorkoutView: View { var body: some View { Text("Active") } }
struct WorkoutBanner: View { var body: some View { EmptyView() } }
struct WorkoutDetailView: View { let id: UUID; var body: some View { Text("Workout") } }
struct WorkoutHistoryView: View { var body: some View { Text("History") } }
struct ExerciseDetailView: View { let id: String; var body: some View { Text("Exercise") } }
struct RecordsView: View { var body: some View { Text("Records") } }
