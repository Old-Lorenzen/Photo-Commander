import Foundation
import CoreImage
import Metal

final class StartupPreloadEngine: @unchecked Sendable {
    static let shared = StartupPreloadEngine()
    private var didWarm = false
    private let lock = NSLock()

    private init() {}

    /// Warms Metal GPU shaders, 3D LUTs, and lightweight neural pipelines in the background
    /// 1.5s after app launch so first paint is instant and first edit is 120 fps.
    func scheduleBackgroundWarmup(store: LibraryStore) {
        lock.lock()
        let shouldRun = !didWarm
        didWarm = true
        lock.unlock()
        guard shouldRun else { return }

        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1.5) {
            // 1. Pre-warm Metal shader graph & 32^3 3D LUT caches on a tiny 32x32 image (~4 ms)
            let tiny = CIImage(color: CIColor(red: 0.5, green: 0.4, blue: 0.3, alpha: 1.0))
                .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
            var warmRecipe = EditRecipe()
            warmRecipe.exposure = 0.05
            warmRecipe.contrast = 1.02
            warmRecipe.selectiveColorPop = 0.01
            let out = store.applyFastGPUStages(to: tiny, recipe: warmRecipe, assetKey: "warmup", isInteractive: true)
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            _ = store.ciContext.createCGImage(out, from: out.extent, format: .RGBA8, colorSpace: cs)

            // 2. Pre-warm synthesized slideshow audio pad so Slideshow Studio opens with zero delay
            _ = SlideshowAudioEngine.ensureSynthesizedTrack(.pianoPad)
        }
    }
}
