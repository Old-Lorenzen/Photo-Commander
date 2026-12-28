import SwiftUI
import Combine

struct EditableModuleDefinition: Identifiable, Hashable {
    let id: String
    let title: String
    let group: String
}

final class DarktableModuleVisibilityStore: ObservableObject {
    static let shared = DarktableModuleVisibilityStore()

    static let allModules: [EditableModuleDefinition] = [
        .init(id: "exposure", title: "Exposure & Black Level", group: "Tone"),
        .init(id: "sigmoid", title: "Sigmoid Tone Mapper", group: "Tone"),
        .init(id: "filmicrgb", title: "Filmic RGB", group: "Tone"),
        .init(id: "rgbcurve", title: "Tone Curve (RGB)", group: "Tone"),
        .init(id: "toneequal", title: "Tone Equalizer", group: "Tone"),
        .init(id: "graduatednd", title: "Graduated Neutral Density", group: "Tone"),
        .init(id: "temperature", title: "White Balance (Temp & Tint)", group: "Color"),
        .init(id: "colorbalancergb", title: "Color Balance RGB", group: "Color"),
        .init(id: "colorzones", title: "Color Zones / Editor", group: "Color"),
        .init(id: "splittoning", title: "Split Toning", group: "Color"),
        .init(id: "monochrome", title: "Monochrome / B&W", group: "Color"),
        .init(id: "diffuse", title: "Diffuse or Sharpen", group: "Detail & Optics"),
        .init(id: "bilat", title: "Local Contrast", group: "Detail & Optics"),
        .init(id: "atrous", title: "Contrast Equalizer (À-Trous)", group: "Detail & Optics"),
        .init(id: "denoiseprofile", title: "Denoise (Profiled / Wavelet)", group: "Detail & Optics"),
        .init(id: "hazeremoval", title: "Haze Removal & Defringe", group: "Detail & Optics"),
        .init(id: "lens", title: "Lens Correction (Optical DB)", group: "Detail & Optics"),
        .init(id: "ashift", title: "Rotate & Perspective", group: "Detail & Optics"),
        .init(id: "crop", title: "Crop", group: "Detail & Optics"),
        .init(id: "spot_removal", title: "Auto Spot Removal (OpenCV)", group: "AI & Effects"),
        .init(id: "ai_denoise", title: "AI Neural RAW Denoise", group: "AI & Effects"),
        .init(id: "ai_masks", title: "AI Masks (SAM 2.1 & EoMT)", group: "AI & Effects"),
        .init(id: "vignette", title: "Vignetting", group: "AI & Effects"),
        .init(id: "grain", title: "Film Grain", group: "AI & Effects"),
        .init(id: "ai_upscale", title: "AI Upscale (2x)", group: "AI & Effects"),
        .init(id: "lua_all", title: "Lua & All 83 IOP Modules", group: "AI & Effects")
    ]

    static let essentialModuleIDs: Set<String> = [
        "exposure", "sigmoid", "rgbcurve", "temperature", "colorbalancergb",
        "diffuse", "denoiseprofile", "lens", "crop", "spot_removal", "ai_masks"
    ]

    @Published var hiddenModuleIDs: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenModuleIDs), forKey: "pcHiddenEditModuleIDs_v1") }
    }

    private init() {
        let saved = UserDefaults.standard.array(forKey: "pcHiddenEditModuleIDs_v1") as? [String] ?? []
        self.hiddenModuleIDs = Set(saved)
    }

    func isVisible(_ id: String) -> Bool { !hiddenModuleIDs.contains(id) }
    func setVisible(_ id: String, _ visible: Bool) {
        if visible { hiddenModuleIDs.remove(id) } else { hiddenModuleIDs.insert(id) }
    }
    func showAll() { hiddenModuleIDs.removeAll() }
    func setEssentialOnly() {
        hiddenModuleIDs = Set(Self.allModules.map(\.id)).subtracting(Self.essentialModuleIDs)
    }
}
