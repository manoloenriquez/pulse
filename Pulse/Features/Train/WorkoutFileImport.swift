import PulseCore
import PulseServices
import PulseStore
import SwiftUI
import UniformTypeIdentifiers

/// Workout files on their way into Pulse: picked in Train, or opened from another app.
@Observable
final class WorkoutFileImport {
    struct Notice: Equatable {
        var title: String
        var text: String
        /// The only workout concerned.
        var workoutID: UUID?
    }

    private(set) var isReading = false
    var notice: Notice?

    static let types: [UTType] = ["fit", "tcx", "gpx", "gz"].compactMap { UTType(filenameExtension: $0) } + [.zip, .gzip]

    func run(_ urls: [URL], services: AppServices) async {
        guard !urls.isEmpty else { return }
        guard !services.isDemo else {
            urls.forEach(Self.discard)
            notice = Notice(title: "Turn off the demo first", text: "Workout files belong to your own data. You can leave the demo in Settings.")
            return
        }
        isReading = true
        defer { isReading = false }
        var tally = Tally()
        for url in urls {
            do throws(WorkoutFileError) {
                let contents = try await Self.read(url, timeZone: .current)
                tally.unreadable += Array(repeating: .damaged, count: contents.unreadable)
                for item in contents.workouts {
                    do { tally.add(try await services.database.importFile(item)) } catch { tally.unsaved += 1 }
                }
            } catch { tally.unreadable.append(error) }
            Self.discard(url)
        }
        notice = tally.notice
    }

    /// Reads one file away from the main thread.
    @concurrent private static func read(_ url: URL, timeZone: TimeZone) async throws(WorkoutFileError) -> WorkoutFile.Contents {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= maximumSize else { throw .tooLarge }
        guard let data = try? Data(contentsOf: url) else { throw .damaged }
        var contents = try WorkoutFile.read(data, timeZone: timeZone)
        for index in contents.workouts.indices { contents.workouts[index].describeRoute() }
        return contents
    }

    /// Far more than a day of recording every second.
    private nonisolated static let maximumSize = 64 << 20

    /// iOS leaves a copy in the app's inbox when another app opens a file here. Files the user picked are not touched.
    private static func discard(_ url: URL) {
        let inbox = URL.documentsDirectory.appending(path: "Inbox", directoryHint: .isDirectory).standardizedFileURL.resolvingSymlinksInPath().path()
        if url.standardizedFileURL.resolvingSymlinksInPath().path().hasPrefix(inbox) { try? FileManager.default.removeItem(at: url) }
    }

    struct Tally {
        var added: [UUID] = [], completed: [UUID] = [], unchanged: [UUID] = []
        var unreadable: [WorkoutFileError] = []
        var unsaved = 0

        mutating func add(_ result: WorkoutImportResult) {
            switch result {
            case .added(let id): added.append(id)
            case .completed(let id): completed.append(id)
            case .unchanged(let id): unchanged.append(id)
            }
        }

        var notice: Notice {
            let known = added + completed + unchanged
            var lines: [String] = []
            if known.count == 1, unreadable.isEmpty, unsaved == 0 {
                let id = known.first
                if !added.isEmpty { return Notice(title: "Workout added", text: "It counts toward your strain and history like any other.", workoutID: id) }
                if !completed.isEmpty { return Notice(title: "Workout completed", text: "Pulse already had this one. The file added what was missing.", workoutID: id) }
                return Notice(title: "Nothing new", text: "Pulse already has everything in this file.", workoutID: id)
            }
            if known.isEmpty, unsaved == 0, unreadable.count == 1, let error = unreadable.first { return Notice(title: "This file could not be added", text: error.text) }
            func count(_ number: Int, _ text: String) { if number > 0 { lines.append("\(number) \(text)") } }
            count(added.count, "added")
            count(completed.count, "completed with what was missing")
            count(unchanged.count, "already in Pulse")
            count(unreadable.count, unreadable.count == 1 ? "file could not be read" : "files could not be read")
            count(unsaved, "could not be saved. Check that there is enough free storage")
            return Notice(title: known.isEmpty ? "Nothing was added" : "Workout files", text: lines.joined(separator: ".\n") + ".")
        }
    }
}

extension WorkoutFileError {
    var text: String {
        switch self {
        case .unsupported: "Pulse reads FIT, TCX and GPX files, also inside a ZIP. Export the original file from your watch's app or website."
        case .damaged: "The file is damaged or incomplete. Export it again and retry."
        case .noWorkout: "There is no recorded workout in it. Planned routes and settings cannot be added."
        case .tooLong: "The recording runs for more than two days, probably because of a wrong date in the file."
        case .tooLarge: "The file is larger than any single workout. For an archive with many workouts, unpack it and choose the files you want."
        }
    }
}

extension View {
    /// Shows progress and the result of an import, with a way to the workout.
    func reports(_ files: WorkoutFileImport, open: @escaping (UUID) -> Void) -> some View {
        overlay {
            if files.isReading {
                HStack(spacing: Space.m) { ProgressView(); Text("Reading workout files").font(.subheadline) }
                    .padding(Space.l).background(Palette.elevated, in: .rect(cornerRadius: Radius.control, style: .continuous))
                    .accessibilityElement(children: .combine)
            }
        }
        .alert(files.notice?.title ?? "", isPresented: Binding { files.notice != nil } set: { if !$0 { files.notice = nil } }, presenting: files.notice) { notice in
            if let id = notice.workoutID { Button("Show workout") { open(id) } }
            Button("OK", role: .cancel) {}
        } message: { Text($0.text) }
    }
}
