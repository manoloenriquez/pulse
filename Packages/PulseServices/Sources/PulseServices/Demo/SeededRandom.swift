import Foundation

/// SplitMix64. Deterministic across launches and platforms, which `SystemRandomNumberGenerator` is not.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    /// An independent stream per day, so changing one day never reshuffles the others.
    init(seed: UInt64, stream: Int) {
        var mixer = SeededRandom(seed: seed ^ (UInt64(bitPattern: Int64(stream)) &* 0x9E37_79B9_7F4A_7C15))
        state = mixer.next()
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func uniform(_ range: ClosedRange<Double> = 0...1) -> Double { Double.random(in: range, using: &self) }
    mutating func chance(_ probability: Double) -> Bool { uniform() < probability }

    /// Normal deviate (Box–Muller), clipped to ±3σ.
    mutating func normal(_ mean: Double = 0, _ deviation: Double = 1) -> Double {
        let u = max(uniform(), 1e-12), v = uniform()
        return mean + deviation * min(max((-2 * log(u)).squareRoot() * cos(2 * .pi * v), -3), 3)
    }
}
