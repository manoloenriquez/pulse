import Foundation

/// SplitMix64: small, fast and reproducible. Used for retry jitter and for the simulator, never for security.
struct SeededGenerator: RandomNumberGenerator, Hashable, Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0..<1
    mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }

    /// Standard normal, by the Box-Muller transform.
    mutating func gaussian() -> Double {
        let radius = (-2 * log(1 - unit())).squareRoot()
        return radius * cos(2 * .pi * unit())
    }

    mutating func uuid() -> UUID {
        var bytes: [UInt8] = []
        for word in [next(), next()] {
            for shift in stride(from: 0, to: 64, by: 8) { bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(shift))) }
        }
        bytes[6] = bytes[6] & 0x0F | 0x40
        bytes[8] = bytes[8] & 0x3F | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// Where record IDs come from: random on a real device, reproducible in the simulator.
public struct IdentifierSource: Sendable {
    private var generator: SeededGenerator?

    public static let random = IdentifierSource(generator: nil)
    public static func seeded(_ seed: UInt64) -> IdentifierSource {
        IdentifierSource(generator: SeededGenerator(seed: seed))
    }

    mutating func next() -> UUID { generator?.uuid() ?? UUID() }

    /// An independent source, reproducible when this one is.
    mutating func split() -> IdentifierSource {
        guard let seed = generator?.next() else { return .random }
        return .seeded(seed)
    }
}
