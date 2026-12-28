import Foundation
import CoreGraphics

enum SkyPresetKind: String, CaseIterable, Codable, Identifiable {
    case none = "none"
    case clearBlue = "clear_blue"
    case goldenSunset = "golden_sunset"
    case dramaticStorm = "dramatic_storm"
    case pastelTwilight = "pastel_twilight"
    case alpineMorning = "alpine_morning"
    case starryNight = "starry_night"
    case customImage = "custom_image"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .none: return "Original Sky"
        case .clearBlue: return "Clear Blue Day"
        case .goldenSunset: return "Golden Sunset"
        case .dramaticStorm: return "Dramatic Storm"
        case .pastelTwilight: return "Pastel Twilight"
        case .alpineMorning: return "Alpine Morning"
        case .starryNight: return "Starry Night"
        case .customImage: return "Custom Photo..."
        }
    }

    var swatchColors: (top: (Double, Double, Double), bottom: (Double, Double, Double)) {
        switch self {
        case .none: return ((0.35, 0.55, 0.85), (0.75, 0.85, 0.95))
        case .clearBlue: return ((0.10, 0.36, 0.78), (0.62, 0.83, 0.98))
        case .goldenSunset: return ((0.18, 0.24, 0.48), (0.98, 0.54, 0.20))
        case .dramaticStorm: return ((0.14, 0.17, 0.22), (0.48, 0.53, 0.60))
        case .pastelTwilight: return ((0.26, 0.24, 0.52), (0.95, 0.66, 0.72))
        case .alpineMorning: return ((0.24, 0.52, 0.82), (0.92, 0.94, 0.96))
        case .starryNight: return ((0.03, 0.05, 0.14), (0.12, 0.18, 0.34))
        case .customImage: return ((0.25, 0.45, 0.70), (0.85, 0.75, 0.65))
        }
    }
}

struct SkyReplacementSettings: Codable, Equatable {
    var enabled: Bool = false
    var preset: SkyPresetKind = .clearBlue
    var customSkyPath: String = ""
    var horizonShift: Double = 0.0      // -0.35 ... +0.35
    var edgeFeather: Double = 0.35       // 0.0 ... 1.0
    var skyBrightness: Double = 0.0      // -2.0 ... +2.0 EV
    var skyWarmth: Double = 0.0          // -2500 ... +2500 K
    var skySaturation: Double = 1.0      // 0.0 ... 2.0
    var atmosphereBlend: Double = 0.30   // 0.0 ... 1.0
    var foregroundRelight: Double = 0.25 // 0.0 ... 1.0
    var flipHorizontal: Bool = false
}
