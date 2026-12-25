import Foundation
import PulseCore

/// Turns Heart Rate Measurement notifications into `RRRun` chunks that contain only consecutive beats.
///
/// **Time.** Notifications carry no timestamps, so beats are laid end to end on a "beat clock". It is
/// anchored by back-dating the first intervals from their arrival, then compared with every later
/// arrival:
///
/// - A notification can only arrive *after* its last beat. If the beat clock is ahead of the arrival,
///   the anchor was late, and the whole pending chunk moves earlier.
/// - If the beat clock falls behind, beats are missing or the packet is late. Up to
///   `Configuration.driftTolerance` this is normal; beyond it the recording is broken.
/// - Between chunks, the smallest lag seen during the last chunk is added to the next start. That
///   follows the sensor's crystal (tens of parts per million, seconds per night) without following
///   radio jitter, so timestamps never drift away from the phone's clock.
public struct RRAssembler: Sendable {
    public struct Configuration: Hashable, Sendable {
        /// Pending beats are handed out once they span this many seconds.
        public var chunkDuration: TimeInterval
        /// Largest disagreement between the beat clock and arrival times that still counts as continuous.
        ///
        /// 2.5 s is the sum of the ordinary delays: up to 1 s waiting for the next once-a-second
        /// notification, 1 s more when a sensor skips one and merges its beats into the next, and 0.5 s
        /// for radio retries and scheduling. Two or more missing beats at rest exceed it. The bias is
        /// deliberate: a needless break costs one successive difference, while a missed one corrupts it.
        public var driftTolerance: TimeInterval
        /// Mirrors `HeartRateMeasurement.plausibleBPM`: 250 bpm and 25 bpm.
        public var plausibleMilliseconds: ClosedRange<Float>
        /// Without intervals to compare, an identical payload this soon after the last one is a repeat.
        public var repeatWindow: TimeInterval

        public init(chunkDuration: TimeInterval = 60, driftTolerance: TimeInterval = 2.5,
                    plausibleMilliseconds: ClosedRange<Float> = 240...2400, repeatWindow: TimeInterval = 0.05) {
            self.chunkDuration = chunkDuration
            self.driftTolerance = driftTolerance
            self.plausibleMilliseconds = plausibleMilliseconds
            self.repeatWindow = repeatWindow
        }
    }

    public enum BreakReason: String, Hashable, Sendable, Codable, CaseIterable {
        case disconnected, contactLost, invalidInterval, invalidHeartRate, malformedPacket, silence
        /// Beats are missing: the beat clock fell too far behind.
        case missingBeats
        /// More beats than time: repeated data, or the phone's clock was changed.
        case clockMismatch
    }

    public struct Output: Hashable, Sendable {
        public var runs: [RRRun] = []
        /// The notification was a repeat of the previous one, and nothing in it was used.
        public var isDuplicate = false
        /// Why continuity ended while handling this notification.
        public var breaks: [BreakReason] = []
    }

    private struct Recording {
        var id: UUID
        var sequence = 0
        /// Start of the first pending interval.
        var chunkStart: Date
        var ticks: [UInt16] = []
        var tickTotal = 0
        /// How far the anchor has moved earlier during this chunk.
        var movedEarlier: TimeInterval = 0
        var smallestLag: TimeInterval = .infinity

        var beatClock: Date { chunkStart.addingTimeInterval(Double(tickTotal) / 1024) }
    }

    private let sourceID: SourceID
    private let origin: CaptureOrigin
    private let configuration: Configuration
    private var identifiers: IdentifierSource
    private var recording: Recording?
    private var previous: (measurement: HeartRateMeasurement, arrival: Date)?

    public init(sourceID: SourceID, origin: CaptureOrigin, configuration: Configuration = .init(),
                identifiers: IdentifierSource = .random) {
        self.sourceID = sourceID
        self.origin = origin
        self.configuration = configuration
        self.identifiers = identifiers
    }

    /// Seconds of beats not handed out yet.
    public var pendingDuration: TimeInterval { Double(recording?.tickTotal ?? 0) / 1024 }

    public mutating func ingest(_ measurement: HeartRateMeasurement, at arrival: Date) -> Output {
        var output = Output()
        if isRepeat(measurement, at: arrival) {
            output.isDuplicate = true
            return output
        }
        previous = (measurement, arrival)

        guard measurement.contact != .notDetected else {
            stop(.contactLost, into: &output)
            return output
        }
        guard measurement.validity == .valid else {
            stop(.invalidHeartRate, into: &output)
            return output
        }

        if measurement.rrTicks.isEmpty {
            // At a slow heart rate, whole notifications pass without a completed beat. Give up only when
            // even the longest plausible interval would have ended.
            let limit = configuration.driftTolerance + Double(configuration.plausibleMilliseconds.upperBound) / 1000
            if let recording, arrival.timeIntervalSince(recording.beatClock) > limit {
                stop(.missingBeats, into: &output)
            }
        } else {
            append(measurement.rrTicks, arrival: arrival, into: &output)
        }

        // A leftover byte is half of an interval that was cut off, so the next beat does not follow directly.
        if measurement.trailingByteCount > 0 { stop(.malformedPacket, into: &output) }
        return output
    }

    /// Ends the current recording. Returns the beats collected so far.
    public mutating func interrupt(_ reason: BreakReason) -> Output {
        var output = Output()
        stop(reason, into: &output)
        previous = nil
        return output
    }

    /// Hands out the beats collected so far without ending the recording, for example before the app is suspended.
    public mutating func flush() -> [RRRun] {
        var output = Output()
        emitChunk(into: &output)
        return output.runs
    }

    // MARK: - Private

    /// A repeated packet and two equal readings in a row look the same byte for byte. Time tells them
    /// apart: new beats need time to happen. The payload is a repeat only if it arrived much sooner than
    /// its own beats would take *and* accepting it would push the beat clock past the arrival, so equal
    /// packets released together after a delay are still accepted.
    private func isRepeat(_ measurement: HeartRateMeasurement, at arrival: Date) -> Bool {
        guard let previous, previous.measurement == measurement else { return false }
        let elapsed = arrival.timeIntervalSince(previous.arrival)
        guard elapsed >= 0 else { return false }
        guard !measurement.rrTicks.isEmpty else { return elapsed < configuration.repeatWindow }
        let span = Double(measurement.rrTicks.reduce(0) { $0 + Int($1) }) / 1024
        guard elapsed < span / 2 else { return false }
        guard let recording else { return true }
        return recording.beatClock.addingTimeInterval(span / 2) > arrival
    }

    private mutating func append(_ ticks: [UInt16], arrival: Date, into output: inout Output) {
        let segments = ticks.split(omittingEmptySubsequences: false) {
            !configuration.plausibleMilliseconds.contains(HeartRateMeasurement.milliseconds($0))
        }
        var remaining = segments.joined().reduce(0) { $0 + Int($1) }
        for (index, segment) in segments.enumerated() {
            if index > 0 { stop(.invalidInterval, into: &output) }
            let total = segment.reduce(0) { $0 + Int($1) }
            remaining -= total
            guard !segment.isEmpty else { continue }
            append(Array(segment), total: total, endingAt: arrival.addingTimeInterval(-Double(remaining) / 1024),
                   into: &output)
        }
    }

    private mutating func append(_ ticks: [UInt16], total: Int, endingAt end: Date, into output: inout Output) {
        let duration = Double(total) / 1024
        if let current = recording {
            let lag = end.timeIntervalSince(current.beatClock) - duration
            if lag > configuration.driftTolerance {
                stop(.missingBeats, into: &output)
            } else if current.movedEarlier + max(0, -lag) > configuration.driftTolerance {
                stop(.clockMismatch, into: &output)
            }
        }

        var current = recording ?? Recording(id: identifiers.next(), chunkStart: end.addingTimeInterval(-duration))
        var lag = end.timeIntervalSince(current.beatClock) - duration
        if lag < 0 {
            current.chunkStart.addTimeInterval(lag)
            current.movedEarlier -= lag
            lag = 0
        }
        current.smallestLag = min(current.smallestLag, lag)
        current.ticks += ticks
        current.tickTotal += total
        recording = current
        if pendingDuration >= configuration.chunkDuration { emitChunk(into: &output) }
    }

    private mutating func stop(_ reason: BreakReason, into output: inout Output) {
        guard recording != nil else { return }
        emitChunk(into: &output)
        recording = nil
        output.breaks.append(reason)
    }

    private mutating func emitChunk(into output: inout Output) {
        guard var current = recording, !current.ticks.isEmpty else { return }
        output.runs.append(RRRun(
            id: identifiers.next(), start: current.chunkStart,
            milliseconds: current.ticks.map(HeartRateMeasurement.milliseconds),
            sourceID: sourceID, origin: origin, recordingID: current.id, sequence: current.sequence))
        // A short chunk, cut by `flush`, has seen too few arrivals to tell drift from ordinary delay.
        let measuredDrift = pendingDuration >= configuration.chunkDuration / 2 && current.smallestLag.isFinite
        current.chunkStart = current.beatClock.addingTimeInterval(measuredDrift ? current.smallestLag : 0)
        current.sequence += 1
        current.ticks = []
        current.tickTotal = 0
        current.movedEarlier = 0
        current.smallestLag = .infinity
        recording = current
    }
}
