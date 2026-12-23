import SwiftUI
import AppKit

enum PhotoComandorColorTab: String, CaseIterable, Identifiable {
    case basic = "Basic"
    case advanced = "Advanced"
    case skinTone = "Skin Tone"
    var id: String { rawValue }
}

struct PhotoComandorColorNode: Identifiable, Equatable {
    let id = UUID()
    var name: String
    var baseHue: Double          // 0.0 ... 360.0
    var baseSaturation: Double   // 0.0 ... 1.0
    var hueRange: Double = 22.0  // Tighter wedge so Yellow doesn't bleed into Green
    var satMin: Double = 0.15
    var satMax: Double = 0.95
    var smoothness: Double = 20  // Crisper falloff (0 ... 100)

    // Amount
    var hueShift: Double = 0     // -100 ... +100
    var saturation: Double = 0   // -100 ... +100
    var lightness: Double = 0    // -100 ... +100

    // Uniformity
    var uniformityHue: Double = 0
    var uniformitySat: Double = 0
    var uniformityLight: Double = 0

    var isEnabled: Bool = true
    var isInverted: Bool = false

    var swatchColor: Color {
        Color(hue: baseHue / 360.0, saturation: max(0.35, baseSaturation), brightness: 0.9)
    }

    func hueWeight(for targetHue: Double) -> Double {
        guard isEnabled else { return 0 }
        var diff = abs(baseHue - targetHue).truncatingRemainder(dividingBy: 360.0)
        if diff > 180.0 { diff = 360.0 - diff }
        let halfWidth = max(4.0, hueRange / 2.0)
        let feather = max(1.5, (smoothness / 100.0) * 32.0)

        let rawWeight: Double
        if diff <= halfWidth {
            rawWeight = 1.0
        } else if diff >= halfWidth + feather {
            rawWeight = 0.0
        } else {
            rawWeight = 1.0 - ((diff - halfWidth) / feather)
        }
        return isInverted ? (1.0 - rawWeight) : rawWeight
    }
}

struct PhotoComandorColorMixerOutput: Equatable {
    var redH: Double = 0, redS: Double = 0, redL: Double = 0
    var orangeH: Double = 0, orangeS: Double = 0, orangeL: Double = 0
    var yellowH: Double = 0, yellowS: Double = 0, yellowL: Double = 0
    var greenH: Double = 0, greenS: Double = 0, greenL: Double = 0
    var aquaH: Double = 0, aquaS: Double = 0, aquaL: Double = 0
    var blueH: Double = 0, blueS: Double = 0, blueL: Double = 0
    var purpleH: Double = 0, purpleS: Double = 0, purpleL: Double = 0
    var magentaH: Double = 0, magentaS: Double = 0, magentaL: Double = 0

    static func compute(
        from nodes: [PhotoComandorColorNode],
        selectedNode: PhotoComandorColorNode?,
        isolateSelectedRange: Bool
    ) -> PhotoComandorColorMixerOutput {
        let bands: [(name: String, hue: Double)] = [
            ("red", 0), ("orange", 30), ("yellow", 58), ("green", 120),
            ("aqua", 185), ("blue", 225), ("purple", 275), ("magenta", 320)
        ]

        var out = PhotoComandorColorMixerOutput()

        for band in bands {
            var hSum = 0.0, sSum = 0.0, lSum = 0.0

            for node in nodes where node.isEnabled {
                let w = node.hueWeight(for: band.hue)
                guard w > 0.001 else { continue }

                hSum += node.hueShift * w
                if node.isInverted && node.saturation <= -90 && w >= 0.65 {
                    sSum += node.saturation
                } else {
                    sSum += node.saturation * w
                }
                lSum += node.lightness * w

                if node.uniformityHue > 0 {
                    var deltaToTarget = node.baseHue - band.hue
                    if deltaToTarget > 180 { deltaToTarget -= 360 }
                    if deltaToTarget < -180 { deltaToTarget += 360 }
                    hSum += deltaToTarget * (node.uniformityHue / 100.0) * w
                }
                if node.uniformitySat > 0 {
                    sSum += (node.saturation - sSum) * (node.uniformitySat / 100.0) * w * 0.5
                }
                if node.uniformityLight > 0 {
                    lSum += (node.lightness - lSum) * (node.uniformityLight / 100.0) * w * 0.5
                }
            }

            if isolateSelectedRange, let active = selectedNode {
                let maskWeight = active.hueWeight(for: band.hue)
                if maskWeight < 0.2 {
                    sSum = -100.0
                }
            }

            let ch = max(-100, min(100, hSum))
            let cs = max(-100, min(100, sSum))
            let cl = max(-100, min(100, lSum))

            switch band.name {
            case "red":     out.redH = ch; out.redS = cs; out.redL = cl
            case "orange":  out.orangeH = ch; out.orangeS = cs; out.orangeL = cl
            case "yellow":  out.yellowH = ch; out.yellowS = cs; out.yellowL = cl
            case "green":   out.greenH = ch; out.greenS = cs; out.greenL = cl
            case "aqua":    out.aquaH = ch; out.aquaS = cs; out.aquaL = cl
            case "blue":    out.blueH = ch; out.blueS = cs; out.blueL = cl
            case "purple":  out.purpleH = ch; out.purpleS = cs; out.purpleL = cl
            case "magenta": out.magentaH = ch; out.magentaS = cs; out.magentaL = cl
            default: break
            }
        }
        return out
    }
}

extension Color {
    init(pcHex: UInt, alpha: Double = 1.0) {
        self.init(
            .sRGB,
            red: Double((pcHex >> 16) & 0xFF) / 255.0,
            green: Double((pcHex >> 8) & 0xFF) / 255.0,
            blue: Double(pcHex & 0xFF) / 255.0,
            opacity: alpha
        )
    }
}
