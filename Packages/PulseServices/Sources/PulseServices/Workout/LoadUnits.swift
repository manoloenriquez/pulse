import Foundation
import PulseCore

/// Converts loads between what is stored (kilograms) and what is shown and typed.
///
/// Every step starts from the *shown* number, rounded to a clean decimal, so going up and down any number of
/// times returns to exactly the same kilograms.
public extension WeightUnit {
    private static let kilogramsPerPound = 0.453_592_37
    /// Finest load a user can enter, in the shown unit.
    static let resolution = 0.25

    func shown(kilograms: Double) -> Double {
        let value = self == .kilograms ? kilograms : kilograms / Self.kilogramsPerPound
        return (value / Self.resolution).rounded() * Self.resolution
    }

    func kilograms(shown value: Double) -> Double {
        let clean = max(0, (value / Self.resolution).rounded() * Self.resolution)
        return self == .kilograms ? clean : clean * Self.kilogramsPerPound
    }

    /// Smallest useful change for this kind of equipment, in the shown unit.
    func increment(for equipment: Equipment) -> Double {
        switch equipment {
        case .dumbbell, .kettlebell: self == .kilograms ? 1 : 2.5
        default: self == .kilograms ? 2.5 : 5
        }
    }

    /// One press of a stepper. Never goes below zero.
    func stepped(kilograms: Double?, by steps: Int, increment: Double) -> Double {
        self.kilograms(shown: max(0, shown(kilograms: kilograms ?? 0) + Double(steps) * increment))
    }
}

public extension UnitSystem {
    /// Length of one split.
    var splitMeters: Double { self == .metric ? 1000 : 1609.344 }
}
