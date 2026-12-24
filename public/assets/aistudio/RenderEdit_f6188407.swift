import Foundation

struct RenderEdit: Codable, Equatable {
    var version: Int = 10
    var process: Int = 8
    var light: GcLight = GcLight()
    var display_curve: String = "channels"
    var white_balance: GcWhiteBalance = GcWhiteBalance()
    var noise: GcNoise = GcNoise()
    var detail: GcDetail = GcDetail()
    var sharpen: GcSharpen = GcSharpen()
    var output_sharpen: GcOutputSharpen = GcOutputSharpen()
    var curves: GcCurves = GcCurves()
    var mixer: GcMixer = GcMixer()
    var color: GcColor = GcColor()
    var bw: GcBlackWhite = GcBlackWhite()
    var grading: GcGrading = GcGrading()
    var tint: GcTint = GcTint()
    var lens: GcLens = GcLens()
    var geometry: GcGeometry = GcGeometry()
    var vignette: GcVignette = GcVignette()
    var grain: GcGrain = GcGrain()
    var demosaic: String = "amaze-vng4"
    var camera: GcCamera = GcCamera()
    var highlight_fill: String? = nil
    var adjustments: [GcAdjustment] = []
    var retouch: GcRetouch = GcRetouch()

    struct GcLight: Codable, Equatable { var enabled: Bool = true; var exposure: Double = 0.0; var tone: GcTone = GcTone() }
    struct GcTone: Codable, Equatable { var contrast: Double = 1.0; var highlights: Double = 0.0; var midtones: Double = 0.0; var shadows: Double = 0.0; var whites: Double = 0.0; var blacks: Double = 0.0 }
    struct GcWhiteBalance: Codable, Equatable { var mode: String = "as_shot"; var temperature: Double? = nil; var tint: Double? = nil }
    struct GcNoise: Codable, Equatable { var enabled: Bool = true; var profiled: Bool = false; var strength: Double = 1.5; var learned: String = "off"; var learned_strength: Double = 1.0; var learned_chroma_strength: Double = 1.0 }
    struct GcDetail: Codable, Equatable { var enabled: Bool = true; var texture: Double = 0.0; var clarity: Double = 0.0; var structure: Double = 0.0; var dehaze: Double = 0.0 }
    struct GcSharpen: Codable, Equatable { var enabled: Bool = true; var auto_radius: Bool = true; var radius: Double = 0.75; var iterations: Int = 10; var auto_threshold: Bool = true; var threshold: Double = 0.1 }
    struct GcOutputSharpen: Codable, Equatable { var amount: Double = 0.0; var radius: Double = 1.0; var threshold: Double = 0.0 }
    struct GcParametric: Codable, Equatable { var highlights: Double = 0.0; var lights: Double = 0.0; var darks: Double = 0.0; var shadows: Double = 0.0; var splits: [Double] = [0.25, 0.5, 0.75] }
    struct GcCurves: Codable, Equatable {
        var enabled: Bool = true; var parametric: GcParametric = GcParametric()
        var rgb: [[Double]] = [[0,0],[1,1]]; var red: [[Double]] = [[0,0],[1,1]]; var green: [[Double]] = [[0,0],[1,1]]; var blue: [[Double]] = [[0,0],[1,1]]
        var red_green: [[Double]] = [[0,0.5],[1,0.5]]; var blue_yellow: [[Double]] = [[0,0.5],[1,0.5]]
    }
    struct GcMixer: Codable, Equatable { var enabled: Bool = true; var hue: [Double] = Array(repeating: 0, count: 8); var saturation: [Double] = Array(repeating: 0, count: 8); var luminance: [Double] = Array(repeating: 0, count: 8) }
    struct GcColor: Codable, Equatable { var enabled: Bool = true; var saturation: Double = 0.0; var vibrance: Double = 0.0 }
    struct GcBlackWhite: Codable, Equatable { var enabled: Bool = false; var weights: [Double] = Array(repeating: 0, count: 8); var strength: Double = 1.0 }
    struct GcWheel: Codable, Equatable { var hue: Double = 0.0; var saturation: Double = 0.0 }
    struct GcGrading: Codable, Equatable { var enabled: Bool = true; var shadows: GcWheel = GcWheel(); var midtones: GcWheel = GcWheel(); var highlights: GcWheel = GcWheel(); var balance: Double = 0.0 }
    struct GcTint: Codable, Equatable { var enabled: Bool = true; var hue: Double = 0.0; var amount: Double = 0.0 }
    struct GcLensChoice: Codable, Equatable {
        var database: String? = nil
        var lcp: String? = nil
    }
    struct GcLens: Codable, Equatable { var enabled: Bool = true; var profile: Bool = true; var chosen: GcLensChoice? = nil; var distortion: Bool = true; var chromatic_aberration: Bool = true; var vignetting: Bool = true; var manual: Double = 0.0; var ca_red: Double = 0.0; var ca_blue: Double = 0.0; var auto_scale: Bool = true; var scale: Double = 1.0; var defringe: Bool = false; var defringe_radius: Double = 2.0; var defringe_threshold: Double = 13.0; var defringe_purple_center: Double = 310.0; var defringe_purple_width: Double = 120.0; var defringe_purple_amount: Double = 1.0; var defringe_green_center: Double = 130.0; var defringe_green_width: Double = 120.0; var defringe_green_amount: Double = 1.0 }
    struct GcCrop: Codable, Equatable { var x: Double; var y: Double; var w: Double; var h: Double }
    struct GcGeometry: Codable, Equatable { var turns: Int = 0; var flip: Bool = false; var angle: Double = 0.0; var vertical: Double = 0.0; var horizontal: Double = 0.0; var stretch: Double = 0.0; var shear: Double = 0.0; var crop: GcCrop? = nil; var portrait: Bool = false }
    struct GcVignette: Codable, Equatable { var enabled: Bool = true; var amount: Double = 0.0; var midpoint: Double = 0.5; var feather: Double = 0.5; var roundness: Double = 0.0; var place: String = "scene" }
    struct GcGrain: Codable, Equatable { var enabled: Bool = true; var amount: Double = 0.0; var size: Double = 0.5; var roughness: Double = 0.5; var kind: String = "cubic" }
    struct GcPick: Codable, Equatable { var pos: [Double]; var positive: Bool = true }
    struct GcShape: Codable, Equatable { var kind: String; var picks: [GcPick]? = nil; var boxes: [[[Double]]]? = nil; var phrase: String? = nil; var route: String? = nil; var group: String? = nil; var near: Double? = nil; var far: Double? = nil; var near_feather: Double? = nil; var far_feather: Double? = nil }
    struct GcComponent: Codable, Equatable { var shape: GcShape; var mode: String = "add"; var invert: Bool = false; var enabled: Bool = true }
    struct GcMask: Codable, Equatable { var components: [GcComponent] = []; var invert: Bool = false; var refine: Double = 0.0 }
    struct GcLocalWhite: Codable, Equatable { var enabled: Bool = false; var temperature: Double = 0.0; var tint: Double = 0.0 }
    struct GcLook: Codable, Equatable { var light: GcLight = GcLight(); var curves: GcCurves = GcCurves(); var mixer: GcMixer = GcMixer(); var color: GcColor = GcColor(); var grading: GcGrading = GcGrading(); var tint: GcTint = GcTint(); var white_balance: GcLocalWhite = GcLocalWhite(); var detail: GcDetail = GcDetail() }
    struct GcAdjustment: Codable, Equatable, Identifiable { var id: UInt64; var name: String; var enabled: Bool = true; var mask: GcMask = GcMask(); var look: GcLook = GcLook(); var opacity: Double = 1.0 }
    struct GcStroke: Codable, Equatable { var points: [[Double]] = []; var radius: Double = 0.02 }
    struct GcPatch: Codable, Equatable, Identifiable { var id: UInt64; var method: String = "fill"; var points: [[Double]] = []; var radius: Double = 0.025; var feather: Double = 0.3; var opacity: Double = 1.0; var seed: UInt32 = 0; var remove: Bool = true; var fast: Bool = false; var more: [GcStroke] = [] }
    struct GcCamera: Codable, Equatable { var profile: String = "embedded" }
    struct GcRetouch: Codable, Equatable { var enabled: Bool = true; var patches: [GcPatch] = [] }

    private static let jsonEncoder = JSONEncoder()

    func toJSONData() -> Data {
        let needsFix = adjustments.contains { adj in
            adj.mask.components.contains { comp in
                let kind = comp.shape.kind
                if kind == "object" {
                    return comp.shape.picks == nil || comp.shape.boxes == nil
                } else if kind == "sky" {
                    return comp.shape.picks == nil
                }
                return false
            }
        }
        let encoded: Data?
        if needsFix {
            var copy = self
            for i in copy.adjustments.indices {
                for j in copy.adjustments[i].mask.components.indices {
                    let kind = copy.adjustments[i].mask.components[j].shape.kind
                    if kind == "object" {
                        if copy.adjustments[i].mask.components[j].shape.picks == nil {
                            copy.adjustments[i].mask.components[j].shape.picks = []
                        }
                        if copy.adjustments[i].mask.components[j].shape.boxes == nil {
                            copy.adjustments[i].mask.components[j].shape.boxes = []
                        }
                    } else if kind == "sky" && copy.adjustments[i].mask.components[j].shape.picks == nil {
                        copy.adjustments[i].mask.components[j].shape.picks = []
                    }
                }
            }
            encoded = try? Self.jsonEncoder.encode(copy)
        } else {
            encoded = try? Self.jsonEncoder.encode(self)
        }
        var data = encoded ?? Data("{}".utf8)
        data.append(0)
        return data
    }

    func toJSON() -> String {
        let data = toJSONData()
        guard data.count > 1 else { return "{}" }
        return String(decoding: data.dropLast(), as: UTF8.self)
    }
}
