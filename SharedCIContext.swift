import CoreImage
import Metal
enum SharedCIContext {
    static let device = MTLCreateSystemDefaultDevice()
    static let queue = device?.makeCommandQueue()
    static let shared: CIContext = {
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let o: [CIContextOption: Any] = [.workingColorSpace: cs, .cacheIntermediates: false, .useSoftwareRenderer: false]
        return queue.map { CIContext(mtlCommandQueue: $0, options: o) } ?? CIContext(options: o)
    }()
}
