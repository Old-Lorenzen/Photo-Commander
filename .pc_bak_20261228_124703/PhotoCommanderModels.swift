import Photos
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
    case jpegOnly = "JPEG Photos"
    case heicOnly = "HEIC Photos"
    case jpegHeicOnly = "JPEG & HEIC Photos"
    case pngTiffOnly = "PNG / TIFF Photos"
    case videosOnly = "Videos"
    case photosOnly = "Photos Only"
    case livePhotosOnly = "Live Photos"
    case portraitDepth = "Portrait (Depth Effect)"
    case panoramaOnly = "Panoramas"
    case screenshotsOnly = "Screenshots"
    case burstOnly = "Burst / Series Shots"
    case hdrOnly = "HDR Photos"
    case last7Days = "Last 7 Days"
    case last30Days = "Last 30 Days"
    case last90Days = "Last 90 Days"
    case thisYear = "This Year (2026)"
    case lastYear = "Last Year (2025)"
    case thisMonth = "This Month"
    case lastMonth = "Last Month"
    case onThisDay = "On This Day (Previous Years)"
    case geotagged = "Geotagged (Has GPS)"
    case missingGPS = "Missing GPS Location"
    case portraitOrientation = "Portrait Orientation (Vertical)"
    case landscapeOrientation = "Landscape Orientation (Horizontal)"
    case squareOrientation = "Square Photos"
    case highResolution = "High Resolution (> 20 MP)"
    case mediumResolution = "Medium Resolution (12-20 MP)"
    case lowResolution = "Low Resolution (< 12 MP)"
    case appleKeyword = "Apple Photos Keyword"
    case notInAnyAlbum = "Not in Any Album"
    case inAnyAlbum = "In Any Album"
    case hasKeywords = "Has Keywords"
    case missingKeywords = "Missing Keywords"
    case hasCaption = "Has Caption"
    case missingCaption = "Missing Caption"
    case hasTitle = "Has Title"
    case missingTitle = "Missing Title"
    case rotated = "Rotated"
    case cropped = "Cropped"
    case straightened = "Straightened"
    case blackAndWhite = "Black & White"
    case hasAdjustments = "Has Adjustments / Edited"
    case hasAIMasks = "Has AI Masks"
    case hasRetouch = "Has Retouch / Cleanup"
    case aiDenoised = "AI Denoised"
    case inStack = "In a Stack"
    case stackPicks = "Stack Pick Photos"
    // Apple's own on-device analysis of the photo's content (People & Pets / Objects & Scenes).
    // These live in the Photos database, not in keywords, which is why a keyword search never
    // found a dog or a beach.
    case appleScene = "Apple Scene (Objects & Scenes)"
    case applePersonOrPet = "Apple Person or Pet (People & Pets)"
    case caption = "Caption / Description"
}

enum SmartRuleField: String, Codable, CaseIterable, Hashable {
    case photo = "Photo"
    case personOrPet = "Person/Pet"
    case dateAdded = "Date Added"
    case dateCaptured = "Date Captured"
    case keyword = "Keyword"
    case caption = "Caption"
    case title = "Title"
    case filename = "Filename"
    case scene = "Scene / Subject"
    case rating = "Rating"
    case album = "Album"
    case gps = "GPS Location"
    case orientation = "Orientation"
    case fileType = "File Type"
    case resolution = "Resolution (MP)"
    case editState = "Edit State"
    case stack = "Stack"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "Foto", "Photo": self = .photo
        case "Person/k\u{00E6}ledyr", "Person/Pet": self = .personOrPet
        case "Tilf\u{00F8}jet den", "Date Added": self = .dateAdded
        case "Dato taget", "Date Captured": self = .dateCaptured
        case "N\u{00F8}gleord", "Keyword": self = .keyword
        case "Billedtekst", "Caption": self = .caption
        case "Titel", "Title": self = .title
        case "Filnavn", "Filename": self = .filename
        case "Scene / Motiv", "Scene / Subject": self = .scene
        case "Vurdering", "Rating": self = .rating
        case "Album": self = .album
        case "GPS-lokation", "GPS Location": self = .gps
        case "Orientering", "Orientation": self = .orientation
        case "Filtype", "File Type": self = .fileType
        case "Opløsning (MP)", "Resolution (MP)": self = .resolution
        case "Redigering", "Edit State": self = .editState
        case "Stak", "Stack": self = .stack
        default: self = SmartRuleField(rawValue: raw) ?? .photo
        }
    }
}
enum SmartRuleOperator: String, Codable, CaseIterable, Hashable {
    case isEqual = "is"
    case isNotEqual = "is not"
    case includes = "includes"
    case excludes = "does not include"
    case withinLast = "is within the last"
    case notWithinLast = "is not within the last"
    case contains = "contains"
    case atLeast = "is at least"
    case atMost = "is at most"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "er", "is": self = .isEqual
        case "er ikke", "is not": self = .isNotEqual
        case "inkluderer", "includes": self = .includes
        case "inkluderer ikke", "does not include": self = .excludes
        case "er indenfor de sidste", "is within the last": self = .withinLast
        case "er ikke indenfor de sidste", "is not within the last": self = .notWithinLast
        case "indeholder", "contains": self = .contains
        case "er mindst", "is at least": self = .atLeast
        case "er h\u{00F8}jst", "is at most": self = .atMost
        default: self = SmartRuleOperator(rawValue: raw) ?? .isEqual
        }
    }
}
enum SmartDateUnit: String, Codable, CaseIterable, Hashable {
    case days = "days"
    case weeks = "weeks"
    case months = "months"
    case years = "years"

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "dage", "days": self = .days
        case "uger", "weeks": self = .weeks
        case "m\u{00E5}neder", "months": self = .months
        case "\u{00E5}r", "years": self = .years
        default: self = SmartDateUnit(rawValue: raw) ?? .days
        }
    }
}
struct SmartRule: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var field: SmartRuleField = .photo
    var op: SmartRuleOperator = .isEqual
    var value: String = "Favorite"
    var amount: Int = 30
    var unit: SmartDateUnit = .days
}
struct CustomSmartAlbum: Codable, Identifiable, Hashable {
    var id: String = "SMART_" + UUID().uuidString
    var title: String
    // Defaults keep the smart albums already on disk decodable.
    var criterion: SmartCriterion = .favorites
    var parentFolderID: String? = nil
    var keyword: String? = nil
    var matchAll: Bool? = true
    var rules: [SmartRule]? = nil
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
    var fileFormat: String = "—"
    var fileSize: String = "—"
    var camera: String = "—"
    var lens: String = "—"
    var settings: String = "—"
    var exposureDetails: String = "—"
    var dimensions: String = "—"
    var colorProfile: String = "—"
    var dateString: String = "—"
    var title: String = ""
    var caption: String = ""
    var keywords: [String] = []
    var gpsLat: Double? = nil
    var gpsLon: Double? = nil
    var gpsAlt: Double? = nil
    var locationName: String = ""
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
    case cleanUp = "Clean Up"
}

struct BrushStroke: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var effect: BrushEffect
    var points: [CGPoint]
    var radius: Double
    var strength: Double
    var feather: Double = 0.65
    var exposure: Double = 0.0
    var contrast: Double = 1.0
    var warmth: Double = 0.0
    var highlights: Double = 0.0
    var shadows: Double = 0.0

    enum CodingKeys: String, CodingKey {
        case id, effect, points, radius, strength, feather, exposure, contrast, warmth, highlights, shadows
    }

    init(id: UUID = UUID(), effect: BrushEffect, points: [CGPoint], radius: Double, strength: Double, feather: Double = 0.65,
         exposure: Double = 0.0, contrast: Double = 1.0, warmth: Double = 0.0, highlights: Double = 0.0, shadows: Double = 0.0) {
        self.id = id
        self.effect = effect
        self.points = points
        self.radius = radius
        self.strength = strength
        self.feather = feather
        self.exposure = exposure
        self.contrast = contrast
        self.warmth = warmth
        self.highlights = highlights
        self.shadows = shadows
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        effect = try c.decode(BrushEffect.self, forKey: .effect)
        points = try c.decode([CGPoint].self, forKey: .points)
        radius = try c.decode(Double.self, forKey: .radius)
        strength = try c.decode(Double.self, forKey: .strength)
        feather = try c.decodeIfPresent(Double.self, forKey: .feather) ?? 0.65
        exposure = try c.decodeIfPresent(Double.self, forKey: .exposure) ?? 0.0
        contrast = try c.decodeIfPresent(Double.self, forKey: .contrast) ?? 1.0
        warmth = try c.decodeIfPresent(Double.self, forKey: .warmth) ?? 0.0
        highlights = try c.decodeIfPresent(Double.self, forKey: .highlights) ?? 0.0
        shadows = try c.decodeIfPresent(Double.self, forKey: .shadows) ?? 0.0
    }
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
    var gc: RenderEdit = RenderEdit()
    var skyReplacement: SkyReplacementSettings = SkyReplacementSettings()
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
    var highlights: Double = 0.0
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
    var selectiveColorPop: Double = 0.0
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
    var effectLayers: [ON1EffectLayer] = []
}

enum VideoExportFormat: String, CaseIterable, Identifiable {
    case h264 = "H.264 (.mp4)"
    case hevc = "HEVC / H.265 (.mp4)"
    case hevc4K = "4K HEVC (.mov)"
    case proRes422 = "Apple ProRes 422 (.mov)"
    var id: String { rawValue }
}

private let exifDateOutFormatter: DateFormatter = {
    let df = DateFormatter(); df.dateStyle = .medium; df.timeStyle = .short; return df
}()
private let exifDateInFormatter: DateFormatter = {
    let df = DateFormatter(); df.dateFormat = "yyyy:MM:dd HH:mm:ss"; return df
}()

func readExifMetadata(from url: URL, asset: PHAsset? = nil) -> ExifInfo {
    let origName = asset.flatMap { ($0.value(forKey: "filename") as? String) ?? PHAssetResource.assetResources(for: $0).first?.originalFilename } ?? url.lastPathComponent
    let ext = (origName as NSString).pathExtension.uppercased()
    let fSizeBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    let fSizeStr = fSizeBytes > 0 ? ByteCountFormatter.string(fromByteCount: fSizeBytes, countStyle: .file) : "—"
    let fallbackDate = asset?.creationDate.map { exifDateOutFormatter.string(from: $0) } ?? "—"
    let fallbackDim = (asset != nil && asset!.pixelWidth > 0) ? "\(asset!.pixelWidth) × \(asset!.pixelHeight)" : "—"
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else {
        return ExifInfo(fileName: origName, fileFormat: ext.isEmpty ? "—" : ext, fileSize: fSizeStr, dimensions: fallbackDim, dateString: fallbackDate, gpsLat: asset?.location?.coordinate.latitude, gpsLon: asset?.location?.coordinate.longitude)
    }
    let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let aux = props[kCGImagePropertyExifAuxDictionary as String] as? [String: Any] ?? [:]
    let iptc = props[kCGImagePropertyIPTCDictionary as String] as? [String: Any] ?? [:]
    let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any] ?? [:]
    let make = (tiff[kCGImagePropertyTIFFMake as String] as? String ?? "").trimmingCharacters(in: .whitespaces)
    let model = (tiff[kCGImagePropertyTIFFModel as String] as? String ?? "").trimmingCharacters(in: .whitespaces)
    let camFull = model.isEmpty ? (make.isEmpty ? "Unknown Camera" : make) : (model.lowercased().hasPrefix(make.lowercased()) || make.isEmpty ? model : "\(make) \(model)")
    let lensRaw = (exif[kCGImagePropertyExifLensModel as String] as? String) ?? (aux[kCGImagePropertyExifAuxLensModel as String] as? String) ?? (tiff["LensModel"] as? String) ?? ""
    var dateStr = fallbackDate
    if let dRaw = exif[kCGImagePropertyExifDateTimeOriginal as String] as? String ?? tiff[kCGImagePropertyTIFFDateTime as String] as? String {
        if let parsed = exifDateInFormatter.date(from: dRaw) { dateStr = exifDateOutFormatter.string(from: parsed) } else if !dRaw.isEmpty { dateStr = dRaw }
    }
    let fNum = exif[kCGImagePropertyExifFNumber as String] as? Double
    let expTime = exif[kCGImagePropertyExifExposureTime as String] as? Double
    let isoVal = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first?.intValue ?? (exif[kCGImagePropertyExifISOSpeedRatings as String] as? Int)
    let focal = exif[kCGImagePropertyExifFocalLength as String] as? Double
    let focal35 = exif[kCGImagePropertyExifFocalLenIn35mmFilm as String] as? Int
    let evBias = exif[kCGImagePropertyExifExposureBiasValue as String] as? Double
    let flashVal = exif[kCGImagePropertyExifFlash as String] as? Int
    let w = props[kCGImagePropertyPixelWidth as String] as? Int ?? asset?.pixelWidth ?? 0
    let h = props[kCGImagePropertyPixelHeight as String] as? Int ?? asset?.pixelHeight ?? 0
    let mp = (w > 0 && h > 0) ? String(format: " (%.1f MP)", Double(w * h) / 1_000_000.0) : ""
    let profName = (props[kCGImagePropertyProfileName as String] as? String) ?? (props[kCGImagePropertyColorModel as String] as? String) ?? "sRGB / Display P3"
    var parts: [String] = []
    if let f = focal { parts.append(focal35 != nil && focal35! > 0 && Int(round(f)) != focal35! ? "\(Int(round(f)))mm (\(focal35!)mm eq)" : "\(Int(round(f)))mm") }
    if let fn = fNum { parts.append(String(format: "f/%.1f", fn)) }
    if let et = expTime, et > 0 { parts.append(et < 1.0 ? "1/\(Int(round(1.0 / et)))s" : String(format: "%.1fs", et)) }
    if let iso = isoVal { parts.append("ISO \(iso)") }
    var extra: [String] = []
    if let ev = evBias, abs(ev) > 0.01 { extra.append(String(format: "%+.1f EV", ev)) }
    if let fl = flashVal { extra.append((fl & 1) == 1 ? "Flash Fired" : "No Flash") }
    var lat: Double? = asset?.location?.coordinate.latitude
    var lon: Double? = asset?.location?.coordinate.longitude
    var alt: Double? = asset?.location?.altitude
    if lat == nil {
        if let gLatNum = gps[kCGImagePropertyGPSLatitude as String] as? NSNumber,
           let gLonNum = gps[kCGImagePropertyGPSLongitude as String] as? NSNumber {
            let gLat = gLatNum.doubleValue
            let gLon = gLonNum.doubleValue
            let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String) ?? "N"
            let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String) ?? "E"
            lat = latRef == "S" ? -gLat : gLat
            lon = lonRef == "W" ? -gLon : gLon
            if let altNum = gps[kCGImagePropertyGPSAltitude as String] as? NSNumber {
                alt = altNum.doubleValue
            }
        }
    }
    if let la = lat, let lo = lon, abs(la) < 0.0001 && abs(lo) < 0.0001 { lat = nil; lon = nil }
    let titleStr = (iptc[kCGImagePropertyIPTCObjectName as String] as? String) ?? ""
    let capStr = (iptc[kCGImagePropertyIPTCCaptionAbstract as String] as? String) ?? (tiff[kCGImagePropertyTIFFImageDescription as String] as? String) ?? ""
    var kwArr = (iptc[kCGImagePropertyIPTCKeywords as String] as? [String]) ?? []
    if let aid = asset?.localIdentifier {
        let uuid = String(aid.prefix(36)).uppercased(); let appleTags = KeywordIndex.shared.appleKeywordsForUUID(uuid)
        if !appleTags.isEmpty {
            var seen = Set(kwArr.map { $0.lowercased() })
            for t in appleTags where !seen.contains(t.lowercased()) {
                seen.insert(t.lowercased())
                kwArr.append(t)
            }
        }
    }
    return ExifInfo(fileName: origName, fileFormat: ext.isEmpty ? "—" : ext, fileSize: fSizeStr, camera: camFull, lens: lensRaw.isEmpty ? "—" : lensRaw, settings: parts.isEmpty ? "—" : parts.joined(separator: " • "), exposureDetails: extra.joined(separator: " • "), dimensions: w > 0 ? "\(w) × \(h)\(mp)" : "—", colorProfile: profName, dateString: dateStr, title: titleStr, caption: capStr, keywords: kwArr, gpsLat: lat, gpsLon: lon, gpsAlt: alt)
}
