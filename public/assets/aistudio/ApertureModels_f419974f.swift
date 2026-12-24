enum InspectorTab: Int, CaseIterable, Identifiable {
    case library = 0, metadata = 1, adjustments = 2, maps = 3
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .library: return "Library"
        case .metadata: return "Metadata"
        case .adjustments: return "Adjustments"
        case .maps: return "Maps"
        }
    }
    var icon: String {
        switch self {
        case .library: return "folder"
        case .metadata: return "info.circle"
        case .adjustments: return "slider.horizontal.3"
        case .maps: return "map"
        }
    }
}

enum SmartCriterion: String, Codable, CaseIterable {
    case favorites = "Favorites (♥)"
    case fiveStars = "5-Star Rated in Photo Commander"
    case fourPlusStars = "4+ Stars (★★★★+)"
    case threePlusStars = "3+ Stars (★★★+)"
    case unrated = "Unrated (0 Stars)"
    case editedInStudio = "Edited in Photo Commander"
    case uneditedOnly = "Unedited Originals"
    case rawOnly = "RAW Files (.NEF / .DNG)"
    case jpegHeicOnly = "JPEG & HEIC Photos"
    case videosOnly = "Videos"
    case livePhotosOnly = "Live Photos"
    case portraitDepth = "Portrait (Depth Effect)"
    case panoramaOnly = "Panoramas"
    case screenshotsOnly = "Screenshots"
    case burstOnly = "Burst / Series Shots"
    case last7Days = "Last 7 Days"
    case last30Days = "Last 30 Days"
    case thisYear = "This Year (2026)"
    case lastYear = "Last Year (2025)"
    case onThisDay = "On This Day (Previous Years)"
    case geotagged = "Geotagged (Has GPS)"
    case missingGPS = "Missing GPS Location"
    case portraitOrientation = "Portrait Orientation (Vertical)"
    case landscapeOrientation = "Landscape Orientation (Horizontal)"
    case highResolution = "High Resolution (> 20 MP)"
    case appleKeyword = "Apple Photos Keyword"
    case notInAnyAlbum = "Not in Any Album"
}

struct CustomSmartAlbum: Codable, Identifiable, Hashable {
    var id: String = "SMART_" + UUID().uuidString
    var title: String
    var criterion: SmartCriterion
    var parentFolderID: String? = nil
    var keyword: String? = nil
}

struct SidebarNode: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let isFolder: Bool
    var depth: Int = 0
    var sortDate: Date = .distantPast
    var children: [SidebarNode]?
}

struct ExifInfo {
    var fileName: String = "—"
    var camera: String = "—"
    var lens: String = "—"
    var settings: String = "—"
    var dimensions: String = "—"
    var dateString: String = "—"
}

struct SpotHeal: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var targetX: Double
    var targetY: Double
    var sourceX: Double
    var sourceY: Double
    var radius: Double
}

enum BrushEffect: String, Codable, CaseIterable {
    case dodge = "Dodge (+EV)"
    case burn = "Burn (-EV)"
    case saturate = "Saturate"
    case sharpen = "Detail"
    case smooth = "Smooth"
    case cleanUp = "Visk ud"
}

struct BrushStroke: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var effect: BrushEffect
    var points: [CGPoint]
    var radius: Double
    var strength: Double
}

enum AIMaskType: String, Codable, CaseIterable {
    case subject = "AI Subject"
    case background = "AI Background"
    case sky = "Sky Gradient"
    case radial = "Radial Spotlight"
}

struct AIMaskLayer: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var name: String
    var type: AIMaskType
    var enabled: Bool = true
    var inverted: Bool = false
    var feather: Double = 0.25
    var lumaMin: Double = 0.0
    var lumaMax: Double = 1.0
    var lumaFeather: Double = 0.15
    var opacity: Double = 1.0
    var rawExposure: Double = 0.0
    var rawBaselineExposure: Double = 0.0
    var rawShadowBias: Double = 0.0
    var rawBoostAmount: Double = 1.0
    var rawBoostShadowAmount: Double = 0.0
    var rawLocalToneMapAmount: Double = 0.0
    var rawEDRAmount: Double = 0.0
    var rawNeutralTemp: Double = 6500.0
    var rawNeutralTint: Double = 0.0
    var rawNeutralChromaX: Double = 0.3127
    var rawNeutralChromaY: Double = 0.3290
    var rawUseChromaticity: Bool = false
    var rawGamutMapping: Bool = true
    var rawSharpnessAmount: Double = 0.5
    var rawContrastAmount: Double = 0.0
    var rawAppleLensCorrection: Bool = true
    var autoEnhanceEnabled: Bool = false
    var brilliance: Double = 0.0
    var exposure: Double = 0.0
    var brightness: Double = 0.0
    var contrast: Double = 1.0
    var highlights: Double = 0.0
    var shadows: Double = 0.0
    var warmth: Double = 0.0
    var saturation: Double = 1.0
    var clarity: Double = 0.0
}

struct ColorSlice: Codable, Equatable, Identifiable {
    var id: UUID = UUID(); var enabled: Bool = true; var targetHue: Double = 0.07; var smoothness: Double = 0.25; var uniformity: Double = 0.0; var hueShift: Double = 0.0; var satShift: Double = 0.0; var lumShift: Double = 0.0
}

struct EditRecipe: Codable, Equatable {
    var rawExposure: Double = 0.0
    var rawBaselineExposure: Double = 0.0
    var rawShadowBias: Double = 0.0
    var rawBoostAmount: Double = 1.0
    var rawBoostShadowAmount: Double = 0.0
    var rawLocalToneMapAmount: Double = 0.0
    var rawEDRAmount: Double = 0.0
    var rawNeutralTemp: Double = 6500.0
    var rawNeutralTint: Double = 0.0
    var rawNeutralChromaX: Double = 0.3127
    var rawNeutralChromaY: Double = 0.3290
    var rawUseChromaticity: Bool = false
    var rawGamutMapping: Bool = true
    var rawSharpnessAmount: Double = 0.5
    var rawContrastAmount: Double = 0.0
    var rawAppleLensCorrection: Bool = true
    // RAW Sensor
    var denoise: Double = 0.0
    var colorDenoise: Double = 0.5
    var sharpness: Double = 0.5
    var waveletLuma: Double = 0.0
    var waveletChroma: Double = 0.0
    var aiDenoiseStrength: Double = 0.0
    var aiDenoiseDetail: Double = 0.5
    var aiDenoiseEngine: Int = 1 // 0=NIND ONNX, 1=OpenImageDenoise
    // White Balance
    var warmth: Double = 6500.0
    var tint: Double = 0.0
    // Exposure & Tone
    var brilliance: Double = 0.0
    var exposure: Double = 0.0
    var brightness: Double = 0.0
    var blackPoint: Double = 0.0
    var contrast: Double = 1.0
    var definition: Double = 0.0
    var highlights: Double = 1.0
    var shadows: Double = 0.0
    // Tone Curve (3-point)
    var curveShadows: Double = 0.25
    var curveMidtones: Double = 0.50
    var curveHighlights: Double = 0.75
    var colorBalanceEnabled: Bool = false
    var colorBalanceMode: Int = 0
    var cbHighlightsX: Double = 0.0
    var cbHighlightsY: Double = 0.0
    var cbHighlightsLum: Double = 0.0
    var cbMidtonesX: Double = 0.0
    var cbMidtonesY: Double = 0.0
    var cbMidtonesLum: Double = 0.0
    var cbShadowsX: Double = 0.0
    var cbShadowsY: Double = 0.0
    var cbShadowsLum: Double = 0.0
    // Color & B&W
    var vibrance: Double = 0.0
    var saturation: Double = 1.0
    var bwEnabled: Bool = false
    var bwIntensity: Double = 1.0
    // Sharpen, Vignette & Lensfun
    var edgeSharpen: Double = 0.0
    var vignette: Double = 0.0
    var straightenAngle: Double = 0.0
    var flipH: Bool = false
    var cropZoom: Double = 1.0
    var cropX: Double = 0.0
    var cropY: Double = 0.0
    var cropW: Double = 1.0
    var cropH: Double = 1.0
    var lensCorrection: Double = 0.0
    var manualLens: String? = nil
    var rating: Int = 0
    var isRejected: Bool = false
    var spots: [SpotHeal] = []
    var strokes: [BrushStroke] = []
    var aiMasks: [AIMaskLayer] = []
    var rfModel: String = "NAFNet"
    var rfLuma: Double = 0.75
    var rfChroma: Double = 0.85
    var videoTrimStart: Double = 0.0
    var videoTrimEnd: Double = 1.0
    var videoSpeed: Double = 1.0
    var videoVolume: Double = 1.0
    var videoMuted: Bool = false
    var videoRotation: Int = 0
    var videoFlipH: Bool = false
    var videoFlipV: Bool = false
    var portraitBokehAmount: Double = 0.0
    var keywords: [String] = []
    var creativeLookName: String = "None"
    var creativeLookIntensity: Double = 0.85
    var lutPath: String? = nil
    var lutIntensity: Double = 0.85
    var gradeShadowHue: Double = 0.60
    var gradeShadowSat: Double = 0.0
    var gradeHighlightHue: Double = 0.10
    var gradeHighlightSat: Double = 0.0
    var gradeBalance: Double = 0.0
    var wheelShadowX: Double = 0.0
    var wheelShadowY: Double = 0.0
    var wheelShadowLuma: Double = 0.0
    var wheelMidX: Double = 0.0
    var wheelMidY: Double = 0.0
    var wheelMidLuma: Double = 0.0
    var wheelHighX: Double = 0.0
    var wheelHighY: Double = 0.0
    var wheelHighLuma: Double = 0.0
    var texture: Double = 0.0
    var dehaze: Double = 0.0
    var linGradActive: Bool = false
    var linGradTopY: Double = 0.0
    var linGradBottomY: Double = 0.55
    var linGradExposure: Double = -0.65
    var linGradWarmth: Double = 0.0
    var radGradActive: Bool = false
    var radGradX: Double = 0.5
    var radGradY: Double = 0.5
    var radGradRadius: Double = 0.45
    var radGradExposure: Double = -0.55
    var radGradInvert: Bool = true
    var keystoneVertical: Double = 0.0
    var keystoneHorizontal: Double = 0.0
    var lumaContrast: Double = 0.0
    var skinTargetHue: Double = 0.07
    var skinUniformity: Double = 0.0
    var skinHueShift: Double = 0.0
    var skinSatShift: Double = 0.0
    var skinSmoothness: Double = 0.25
    var skinLumShift: Double = 0.0
    var colorSlices: [ColorSlice] = []
    var hslHue: [Double] = Array(repeating: 0.0, count: 8)
    var hslSat: [Double] = Array(repeating: 0.0, count: 8)
    var hslLum: [Double] = Array(repeating: 0.0, count: 8)
    var aiSubjectExposure: Double = 0.0
    var aiSubjectWarmth: Double = 0.0
    var aiSubjectClarity: Double = 0.0
    var aiBgExposure: Double = 0.0
    var aiBgWarmth: Double = 0.0
    var aiBgBlur: Double = 0.0
    var styleMatchPath: String = ""
    var styleMatchStrength: Double = 0.0
    var styleMatchContrast: Double = 0.5
    var styleMatchSkinProtect: Double = 0.5
    var filmHalationAmount: Double = 0.0
    var filmHalationRadius: Double = 18.0
    var filmGrainAmount: Double = 0.0
    var filmGrainSize: Double = 1.2
    var defringePurple: Double = 0.0
    var defringeGreen: Double = 0.0
    var softProofEnabled: Bool = false
    var softProofProfile: Int = 0
    var softProofGamutWarning: Bool = false
    var exportSuperRes2x: Bool = false
}

enum VideoExportFormat: String, CaseIterable, Identifiable {
    case h264 = "H.264 (.mp4)"
    case hevc = "HEVC / H.265 (.mp4)"
    case hevc4K = "4K HEVC (.mov)"
    case proRes422 = "Apple ProRes 422 (.mov)"
    var id: String { rawValue }
}

func readExifMetadata(from url: URL) -> ExifInfo {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else {
        return ExifInfo(fileName: url.lastPathComponent)
    }
    let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let model = tiff[kCGImagePropertyTIFFModel as String] as? String ?? ""
    let lens = exif[kCGImagePropertyExifLensModel as String] as? String ?? ""
    let dateRaw = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String ?? "—"
    let fNum = exif[kCGImagePropertyExifFNumber as String] as? Double
    let expTime = exif[kCGImagePropertyExifExposureTime as String] as? Double
    let isoArr = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int]
    let focal = exif[kCGImagePropertyExifFocalLength as String] as? Double
    let w = props[kCGImagePropertyPixelWidth as String] as? Int ?? 0
    let h = props[kCGImagePropertyPixelHeight as String] as? Int ?? 0

    var parts: [String] = []
    if let f = focal { parts.append("\(Int(f))mm") }
    if let fn = fNum { parts.append(String(format: "f/%.1f", fn)) }
    if let et = expTime {
        parts.append(et < 1.0 ? "1/\(Int(round(1.0 / et)))s" : String(format: "%.1fs", et))
    }
    if let iso = isoArr?.first { parts.append("ISO \(iso)") }

    return ExifInfo(
        fileName: url.lastPathComponent,
        camera: model.isEmpty ? "Unknown Camera" : model,
        lens: lens.isEmpty ? "Unknown Lens" : lens,
        settings: parts.isEmpty ? "—" : parts.joined(separator: " • "),
        dimensions: w > 0 ? "\(w) × \(h)" : "—",
        dateString: dateRaw
    )
}
