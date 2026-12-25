import Foundation
import PulseCore

func clamp(_ x: Double, _ lower: Double = 0, _ upper: Double = 1) -> Double {
    min(upper, max(lower, x))
}

func finite(_ x: Double) -> Double? { x.isFinite ? x : nil }

func confidence(_ coverage: Double) -> Confidence {
    coverage >= 0.8 ? .high : coverage >= 0.55 ? .medium : .low
}

func provenance(_ algorithm: String, _ sources: [SourceID], _ date: Date,
                _ coverage: Double, _ limit: Confidence, _ notes: [String]) -> Provenance {
    Provenance(algorithm: algorithm, sourceIDs: Set(sources).sorted { $0.rawValue < $1.rawValue },
               computedAt: date, coverage: clamp(coverage), confidence: limit, limitations: notes)
}

extension DayInputs {
    var end: Date { max(interval.start, min(asOf, interval.end)) }
    var inProgress: Bool { asOf < interval.end }
    var absent: UnavailableReason { inProgress ? .notYet : .noData }
    var completedSleep: [SleepSession] {
        sleepSessions.filter {
            $0.start.timeIntervalSince1970.isFinite && $0.end.timeIntervalSince1970.isFinite &&
            $0.end <= end && $0.start < $0.end
        }
    }
    var main: SleepSession? {
        completedSleep.filter { ($0.asleepDuration ?? 0) > 0 }.mainNight
    }
    var naps: [SleepSession] { completedSleep.filter { $0.isNap && ($0.asleepDuration ?? 0) > 0 } }
}

extension Sequence<SleepSession> {
    /// The night that counts: the one with the most measured sleep. Time in bed only decides between equals.
    public var mainNight: SleepSession? {
        filter { !$0.isNap }.max { ($0.asleepDuration ?? 0, $0.interval.duration) < ($1.asleepDuration ?? 0, $1.interval.duration) }
    }
}

public enum Statistics {
    public static func median(_ values: [Double]) -> Double? {
        let sorted = values.filter(\.isFinite).sorted()
        let i = sorted.count / 2
        guard !sorted.isEmpty else { return nil }
        return sorted.count.isMultiple(of: 2) ? sorted[i - 1] / 2 + sorted[i] / 2 : sorted[i]
    }

    public static func mad(_ values: [Double]) -> Double? {
        guard let center = median(values) else { return nil }
        return median(values.map { abs($0 - center) })
    }

    public static func circularSD(_ minutes: [Double]) -> Double? {
        let scale = 720 / Double.pi
        var x = 0.0, y = 0.0
        guard !minutes.isEmpty, minutes.allSatisfy(\.isFinite) else { return nil }
        for m in minutes {
            x += cos(m / scale)
            y += sin(m / scale)
        }
        let radius = clamp(hypot(x, y) / Double(minutes.count), Double.ulpOfOne, 1)
        return scale * sqrt(-2 * log(radius))
    }

    public static func ewma(_ values: [Double], timeConstant: Double) -> Double? {
        guard timeConstant.isFinite, timeConstant > 0 else { return nil }
        let alpha = -expm1(-1 / timeConstant)
        var mean: Double?
        for x in values where x.isFinite {
            mean = mean.map { $0 * (1 - alpha) + x * alpha } ?? x
        }
        return mean.flatMap(finite)
    }

    public struct WelchResult: Sendable, Hashable {
        public let effect: Double
        public let interval: ClosedRange<Double>
        public let degreesOfFreedom: Double
        public let pValue: Double
    }

    struct Moments {
        var n = 0.0, mean = 0.0, sumSquares = 0.0
        var variance: Double { sumSquares / (n - 1) }
        mutating func add(_ x: Double) {
            n += 1
            let delta = x - mean
            mean += delta / n
            sumSquares += delta * (x - mean)
        }

        init(_ values: [Double] = []) {
            for x in values where x.isFinite { add(x) }
        }
    }

    public static func welch(_ a: [Double], _ b: [Double]) -> WelchResult? {
        let x = Moments(a), y = Moments(b)
        guard x.n > 1, y.n > 1 else { return nil }
        let u = x.variance / x.n, v = y.variance / y.n
        let se = sqrt(u + v)
        guard se.isFinite, se > 0 else { return nil }
        let df = 1 / (pow(u / (u + v), 2) / (x.n - 1) + pow(v / (u + v), 2) / (y.n - 1))
        guard let t = studentTQuantile(0.975, degreesOfFreedom: df) else { return nil }
        let difference = x.mean - y.mean
        let lo = difference - se * t, hi = difference + se * t
        let p = twoTails(abs(difference) / se, df)
        guard lo.isFinite, hi.isFinite, p.isFinite else { return nil }
        return WelchResult(effect: difference, interval: lo...hi, degreesOfFreedom: df, pValue: clamp(p))
    }

    public static func hedgesG(_ a: [Double], _ b: [Double]) -> Double? {
        let x = Moments(a), y = Moments(b)
        guard x.n > 1, y.n > 1 else { return nil }
        let df = x.n + y.n - 2
        let sd = sqrt((x.sumSquares + y.sumSquares) / df)
        guard sd > 0, sd.isFinite else { return nil }
        return finite((1 - 3 / (4 * df - 1)) * (x.mean - y.mean) / sd)
    }

    /// Returns adjusted p values in input order. Invalid p values count as failed tests.
    public static func benjaminiHochberg(_ pValues: [Double]) -> [Double] {
        let p = pValues.map { (0...1).contains($0) ? $0 : 1 }
        let order = p.indices.sorted { p[$0] < p[$1] }
        var adjusted = p, running = 1.0
        for i in order.indices.reversed() {
            running = min(running, p[order[i]] * Double(order.count) / Double(i + 1))
            adjusted[order[i]] = running
        }
        return adjusted
    }

    public static func studentTQuantile(_ probability: Double, degreesOfFreedom df: Double) -> Double? {
        guard probability > 0, probability < 1, df.isFinite, df > 0 else { return nil }
        if probability == 0.5 { return 0 }
        let target = 2 * min(probability, 1 - probability)
        var lo = 0.0, hi = 1.0
        while twoTails(hi, df) > target {
            hi *= 2
            guard hi.isFinite else { return nil }
        }
        for _ in 0..<64 {
            let mid = lo + (hi - lo) / 2
            let p = twoTails(mid, df)
            guard p.isFinite else { return nil }
            if p > target { lo = mid } else { hi = mid }
        }
        return probability < 0.5 ? -hi : hi
    }

    // P(|T| >= t) = I_x(df/2, 1/2). Use the smaller tail for continued-fraction convergence.
    private static func twoTails(_ t: Double, _ df: Double) -> Double {
        let x = df / (df + t * t), a = df / 2, b = 0.5
        if x == 0 || x == 1 { return x }
        let factor = exp(lgamma(a + b) - lgamma(a) - lgamma(b) + a * log(x) + b * log1p(-x))
        if x < (a + 1) / (a + b + 2) { return factor * fraction(a, b, x) / a }
        return 1 - factor * fraction(b, a, 1 - x) / b
    }

    private static func fraction(_ a: Double, _ b: Double, _ x: Double) -> Double {
        func nonzero(_ value: Double) -> Double { abs(value) < 1e-280 ? 1e-280 : value }
        var c = 1.0, d = 1 / nonzero(1 - (a + b) * x / (a + 1))
        var result = d
        for i in 1...256 {
            let m = Double(i), k = a + 2 * m
            let even = m * (b - m) * x / ((k - 1) * k)
            let odd = -(a + m) * (a + b + m) * x / (k * (k + 1))
            for term in [even, odd] {
                d = 1 / nonzero(1 + term * d)
                c = nonzero(1 + term / c)
                result *= c * d
            }
            if abs(c * d - 1) < 1e-14 { break }
        }
        return result
    }
}
