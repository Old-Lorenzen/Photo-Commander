import SwiftUI
import Photos
import CoreImage

enum DTModuleGroup: String, CaseIterable, Identifiable {
    case quick = "Quick Access"
    case active = "Active Modules"
    case tone = "Tone"
    case color = "Color"
    case correct = "Correct & Crop"
    case effects = "Effects & AI"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .quick: return "star.circle"
        case .active: return "square.stack.3d.up"
        case .tone: return "circle.lefthalf.filled"
        case .color: return "paintpalette"
        case .correct: return "slider.horizontal.3"
        case .effects: return "sparkles"
        }
    }
    var shortLabel: String {
        switch self {
        case .quick: return "Quick"
        case .active: return "Active"
        case .tone: return "Tone"
        case .color: return "Color"
        case .correct: return "Crop"
        case .effects: return "AI"
        }
    }
}

@MainActor
final class DarktableEmbeddedEngine: ObservableObject {
    static let shared = DarktableEmbeddedEngine()
    @Published var selectedGroup: DTModuleGroup = .tone
    @Published var searchQuery: String = ""
    @Published var enabledModules: Set<String> = ["exposure", "agx", "colorbalancergb", "channelmixerrgb", "diffuse", "denoiseprofile", "lens", "demosaic", "colorin", "colorout"]
    @Published var activeToneMapper: String = "agx"

    // Tone
    @Published var exposureEV = 0.0; @Published var blackLevel = 0.0
    @Published var contrast = 1.0; @Published var toneHighlights = 0.0; @Published var toneMidtones = 0.0; @Published var toneShadows = 0.0
    @Published var eqShadows = 0.0; @Published var eqMidtones = 0.0; @Published var eqHighlights = 0.0
    @Published var curveShadows = 0.25; @Published var curveMidtones = 0.50; @Published var curveHighlights = 0.75

    // Color
    @Published var temperatureK = 5500.0; @Published var tintValue = 0.0
    @Published var vibrance = 0.0; @Published var chromaGlobal = 0.0; @Published var saturationGlobal = 0.0
    @Published var brillianceShadows = 0.0; @Published var brillianceMidtones = 0.0; @Published var brillianceHighlights = 0.0
    @Published var colorEqHue = 0.0; @Published var colorEqSat = 0.0; @Published var velviaStrength = 0.0

    // Detail & RAW
    @Published var diffuseSharpen = 0.0; @Published var localContrast = 0.0; @Published var atrousClarity = 0.0
    @Published var denoiseLuma = 0.0; @Published var denoiseChroma = 0.0; @Published var rawDenoiseThresh = 0.0
    @Published var hazeStrength = 0.0; @Published var defringeAmount = 0.0; @Published var hotPixels = false

    // Geometry & Lens
    @Published var rotationDeg = 0.0; @Published var flipH = false; @Published var cropInset = 0.0
    @Published var distortionK1 = 0.0; @Published var caRed = 0.0; @Published var caBlue = 0.0

    // Effects & Retouch
    @Published var vignetteScale = 0.0; @Published var filmGrain = 0.0; @Published var bloomStrength = 0.0
    @Published var splitWarmth = 0.0; @Published var gradNDExposure = 0.0; @Published var bwEnabled = false

    // Darktable 5.8.0 AI Models
    @Published var aiDenoiseNIND = false; @Published var aiRawDenoise = false; @Published var aiDenoiseLuma = 0.0
    @Published var aiSubjectMask = false; @Published var aiSkyMask = false; @Published var aiUpscale2x = false
    @Published var statusLine = "RAW C-Engine + AI Ready"
    /// Session history of darktable pixelpipe passes, shown in the darkroom History panel.
    @Published var historyEntries: [String] = []

    // Coalesced raw-render-cli rendering state.
    var pendingCLIWork: DispatchWorkItem?
    var cliGeneration: Int = 0
    var lastCLIKey: String = ""

    var allBundledIOPs: [String] {
        let dir = Bundle.main.bundlePath + "/Contents/Resources/darktable/Resources/lib/darktable/plugins"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { $0.hasPrefix("lib") && $0.hasSuffix(".so") }
            .map { String($0.dropFirst(3).dropLast(3)) }.sorted()
    }
}
