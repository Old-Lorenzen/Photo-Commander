import SwiftUI
import CoreImage

enum DarktableScopeMode: String, CaseIterable, Identifiable {
    case histogram = "Hist"
    case waveform = "Wave"
    case parade = "Parade"
    case vectorscope = "Vector"
    var id: String { rawValue }
}

final class DarktableScopeAnalyzer: ObservableObject {
    static let shared = DarktableScopeAnalyzer()

    @Published var rBins: [Float] = Array(repeating: 0, count: 128)
    @Published var gBins: [Float] = Array(repeating: 0, count: 128)
    @Published var bBins: [Float] = Array(repeating: 0, count: 128)
    @Published var lumaBins: [Float] = Array(repeating: 0, count: 128)

    // Waveform / Parade: 64 columns x 32 vertical rows
    @Published var waveR: [[Float]] = Array(repeating: Array(repeating: 0, count: 32), count: 64)
    @Published var waveG: [[Float]] = Array(repeating: Array(repeating: 0, count: 32), count: 64)
    @Published var waveB: [[Float]] = Array(repeating: Array(repeating: 0, count: 32), count: 64)

    // Vectorscope: 48x48 Cb/Cr density grid
    @Published var vectorGrid: [[Float]] = Array(repeating: Array(repeating: 0, count: 48), count: 48)

    private let queue = DispatchQueue(label: "com.photocomandor.scope", qos: .userInitiated)
    private lazy var fallbackCtx = CIContext(options: [.useSoftwareRenderer: false])
    private let genLock = NSLock()
    private var generation: Int = 0

    func update(from ciImage: CIImage) {
        let extent = ciImage.extent
        guard extent.width.isFinite, extent.height.isFinite, extent.width > 1, extent.height > 1 else { return }
        genLock.lock(); generation &+= 1; let myGen = generation; genLock.unlock()
        let targetW = 96
        let targetH = 64
        let sx = CGFloat(targetW) / extent.width
        let sy = CGFloat(targetH) / extent.height
        let scaled = ciImage
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        queue.async { [weak self] in
            guard let self else { return }
            self.genLock.lock(); let staleEarly = (myGen != self.generation); self.genLock.unlock()
            if staleEarly { return }
            var rgba = [UInt8](repeating: 0, count: targetW * targetH * 4)
            let renderCtx = LibraryStore.shared?.ciContext ?? self.fallbackCtx
            renderCtx.render(
                scaled,
                toBitmap: &rgba,
                rowBytes: targetW * 4,
                bounds: CGRect(x: 0, y: 0, width: targetW, height: targetH),
                format: .RGBA8,
                colorSpace: CGColorSpaceCreateDeviceRGB()
            )

            var rH = [Float](repeating: 0, count: 128)
            var gH = [Float](repeating: 0, count: 128)
            var bH = [Float](repeating: 0, count: 128)
            var lH = [Float](repeating: 0, count: 128)

            var wR = Array(repeating: Array(repeating: Float(0), count: 32), count: 64)
            var wG = Array(repeating: Array(repeating: Float(0), count: 32), count: 64)
            var wB = Array(repeating: Array(repeating: Float(0), count: 32), count: 64)
            var vec = Array(repeating: Array(repeating: Float(0), count: 48), count: 48)

            for y in 0..<targetH {
                for x in 0..<targetW {
                    let i = (y * targetW + x) * 4
                    let rf = Float(rgba[i]) / 255.0
                    let gf = Float(rgba[i + 1]) / 255.0
                    let bf = Float(rgba[i + 2]) / 255.0
                    let lum = 0.2126 * rf + 0.7152 * gf + 0.0722 * bf

                    rH[min(127, Int(rf * 127))] += 1
                    gH[min(127, Int(gf * 127))] += 1
                    bH[min(127, Int(bf * 127))] += 1
                    lH[min(127, Int(lum * 127))] += 1

                    let col = min(63, (x * 64) / targetW)
                    wR[col][min(31, Int(rf * 31))] += 1
                    wG[col][min(31, Int(gf * 31))] += 1
                    wB[col][min(31, Int(bf * 31))] += 1

                    // Rec.709 Cb / Cr for Vectorscope
                    let cb = -0.1146 * rf - 0.3854 * gf + 0.5000 * bf // -0.5...0.5
                    let cr =  0.5000 * rf - 0.4542 * gf - 0.0458 * bf // -0.5...0.5
                    let vx = min(47, max(0, Int((cb + 0.5) * 47)))
                    let vy = min(47, max(0, Int((0.5 - cr) * 47)))
                    vec[vx][vy] += 1
                }
            }

            DispatchQueue.main.async {
                self.genLock.lock(); let isStale = (myGen != self.generation); self.genLock.unlock()
                if isStale { return }
                self.rBins = rH
                self.gBins = gH
                self.bBins = bH
                self.lumaBins = lH
                self.waveR = wR
                self.waveG = wG
                self.waveB = wB
                self.vectorGrid = vec
            }
        }
    }
}
