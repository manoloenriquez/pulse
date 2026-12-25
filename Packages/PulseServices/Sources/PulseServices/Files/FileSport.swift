import Foundation
import PulseCore

extension SourceKind {
    static func manufacturer(_ id: Int?) -> SourceKind {
        switch id {
        case 1, 2: .garmin
        case 23: .suunto
        case 32: .wahoo
        case 123: .polar
        case 129, 294: .coros
        case 305: .whoop
        case 339: .amazfit
        case 348: .huawei
        default: .file
        }
    }

    static func creator(_ name: String) -> SourceKind {
        let key = name.lowercased().filter(\.isLetter)
        if key.contains("strava") { return .file }
        if key.contains("zepp") || key.contains("huami") { return .amazfit }
        if key.contains("mifitness") { return .xiaomi }
        for brand: SourceKind in [.garmin, .coros, .suunto, .polar, .wahoo, .amazfit, .fitbit, .whoop,
                                  .huawei, .xiaomi, .samsung, .appleWatch, .withings, .oura] {
            if key.contains(brand.rawValue.lowercased()) { return brand }
        }
        return .file
    }
}

struct FileSport: Equatable {
    var activity: ActivityType = .custom
    var title: String?
    var known: Bool { activity != .custom || title != nil }

    // Garmin Global FIT Profile, sport and sub_sport. Some specialisations appear under several sports.
    static func fit(_ sport: Int?, _ sub: Int?) -> FileSport {
        switch sub {
        case 1, 45: return .init(activity: .indoorRun)
        case 3 where sport == 1: return .init(activity: .trailRun)
        case 5, 6, 88: return .init(activity: .indoorCycling)
        case 8, 9, 47, 123, 127: return .init(activity: .mountainBiking)
        case 14: return .init(activity: .rowing)
        case 15: return .init(activity: .elliptical)
        case 16: return .init(activity: .stairClimbing)
        case 17: return .init(activity: .swimming)
        case 18: return .init(activity: .openWaterSwimming)
        case 19: return .init(activity: .mobility)
        case 20: return .init(activity: .strength)
        case 26: return .init(activity: .cardio)
        case 43: return .init(activity: .yoga)
        case 44: return .init(activity: .pilates)
        case 58 where sport == 1: return .init(activity: .indoorRun)
        case 58 where sport == 2 || sport == 21: return .init(activity: .indoorCycling)
        case 62: return .init(title: "Breathing")
        case 68, 69: return .init(activity: .climbing)
        case 70, 73, 74, 75: return .init(activity: .hiit)
        case 84: return .init(activity: .pickleball)
        case 85: return .init(activity: .padel)
        case 94: return .init(activity: .squash)
        case 95: return .init(activity: .badminton)
        case 96: return .init(title: "Racquetball")
        case 97: return .init(activity: .tableTennis)
        default: break
        }
        return switch sport {
        case 1: .init(activity: .outdoorRun)
        case 2, 21: .init(activity: .cycling)
        case 4: .init(activity: .cardio)
        case 5: .init(activity: .swimming)
        case 6: .init(activity: .basketball)
        case 7: .init(activity: .soccer)
        case 8: .init(activity: .tennis)
        case 10: .init(activity: .crossTraining)
        case 11: .init(activity: .walk)
        case 12: .init(activity: .crossCountrySkiing)
        case 13: .init(activity: .downhillSkiing)
        case 14: .init(activity: .snowboarding)
        case 15: .init(activity: .rowing)
        case 17: .init(activity: .hiking)
        case 19, 41, 88: .init(activity: .paddling)
        case 25: .init(activity: .golf)
        case 30, 33: .init(activity: .skating)
        case 31: .init(activity: .climbing)
        case 37: .init(activity: .paddleboarding)
        case 38: .init(activity: .surfing)
        case 47: .init(activity: .boxing)
        case 48: .init(activity: .stairClimbing)
        case 62: .init(activity: .hiit)
        case 75: .init(activity: .volleyball)
        case 80: .init(activity: .martialArts)
        case 83: .init(activity: .dance)
        case 84: .init(activity: .jumpRope)
        case 86: .init(activity: .mobility)
        default: .init(title: sport.flatMap { otherSports[$0] })
        }
    }

    private static let otherSports: [Int: String] = [
        9: "American football", 16: "Mountaineering", 18: "Multisport", 20: "Flying", 22: "Motorcycling",
        23: "Boating", 24: "Driving", 26: "Hang gliding", 27: "Horseback riding", 28: "Hunting", 29: "Fishing",
        32: "Sailing", 34: "Skydiving", 35: "Snowshoeing", 36: "Snowmobiling", 39: "Wakeboarding", 40: "Water skiing",
        42: "Rafting", 43: "Windsurfing", 44: "Kitesurfing", 45: "Tactical", 46: "Jumpmaster", 49: "Baseball",
        53: "Diving", 56: "Shooting", 58: "Winter sport", 59: "Grinding", 63: "Video gaming", 64: "Racket sport",
        65: "Wheelchair walk", 66: "Wheelchair run", 67: "Meditation", 68: "Para sport", 69: "Disc golf",
        70: "Team sport", 71: "Cricket", 72: "Rugby", 73: "Hockey", 74: "Lacrosse", 76: "Water tubing",
        77: "Wakesurfing", 78: "Water sport", 79: "Archery", 81: "Motor sports", 82: "Snorkeling", 85: "Pool apnea",
        87: "Geocaching"
    ]

    static func gpx(_ key: String) -> FileSport {
        let activity: ActivityType? = switch key {
        case "run", "running", "outdoorrunning", "track", "trackrunning", "street": .outdoorRun
        case "trail", "trailrunning": .trailRun
        case "treadmill", "treadmillrunning", "indoorrunning", "virtualrun", "virtualrunning", "virtualactivityrunning": .indoorRun
        case "walking", "indoorwalking": .walk
        case "hike", "rucking": .hiking
        case "bike", "biking", "ride", "roadbiking", "gravelride", "ebikeride", "ebiking", "gravelcycling": .cycling
        case "indoorride", "indoorbike", "spinning", "spin", "virtualride", "virtualcycling", "virtualactivitycycling": .indoorCycling
        case "mountain", "mountainbike", "mountainbikeride", "mtb", "emountainbikeride": .mountainBiking
        case "weighttraining", "strengthtraining", "weightlifting": .strength
        case "cardiotraining": .cardio
        case "crossfit": .crossTraining
        case "highintensityintervaltraining": .hiit
        case "indoorrowing", "row", "rowingmachine": .rowing
        case "stairstepper", "stairclimber", "floorclimbing": .stairClimbing
        case "ski", "skiing", "alpineski", "alpineskiing", "backcountryski", "backcountryskiing", "downhillski": .downhillSkiing
        case "snowboard": .snowboarding
        case "nordicski", "nordicskiing", "crosscountryski": .crossCountrySkiing
        case "iceskate", "iceskating", "inlineskate", "inlineskating": .skating
        case "swim", "lapswimming", "poolswim", "poolswimming": .swimming
        case "openwater", "openwaterswim": .openWaterSwimming
        case "kayak", "kayaking", "canoe", "canoeing": .paddling
        case "standuppaddleboarding", "standuppaddling", "sup": .paddleboarding
        case "surf": .surfing
        case "rockclimbing", "indoorclimbing", "bouldering": .climbing
        case "mixedmartialarts", "mma": .martialArts
        case "flexibilitytraining", "stretching": .mobility
        case "dancing": .dance
        case "jumpingrope": .jumpRope
        default: ActivityType.allCases.first { $0.rawValue.lowercased() == key }
        }
        if let activity { return .init(activity: activity) }
        if key == "breathing" { return .init(title: "Breathing") }
        return .init(title: otherSports.values.first { $0.lowercased().filter(\.isLetter) == key })
    }
}
