import SwiftUI
import QuartzCore
import MetalKit
import CoreImage

final class MetalLiveRenderer: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let ciContext: CIContext
    private let lock = NSLock()
    private var currentCIImage: CIImage?
    private var originalCIImage: CIImage?
    var showBefore: Bool = false
    private var isEDR: Bool = false
    private var drawingInEDRSpace: Bool?
    /// True once a frame has been handed to the canvas. Reading it under `lock` keeps it in step
    /// with `currentCIImage`, which `update(image:)` writes from the render queue.
    var hasImage: Bool { lock.lock(); defer { lock.unlock() }; return currentCIImage != nil }
    weak var mtkView: MTKView?

    init?(sharedContext: CIContext) {
        guard let dev = SharedMetalContext.device,
              let queue = SharedMetalContext.queue else { return nil }
        self.device = dev
        self.commandQueue = queue
        self.ciContext = sharedContext
        super.init()
    }

    func update(image: CIImage?, original: CIImage? = nil, edr: Bool) {
        lock.lock()
        if let image { currentCIImage = image }
        if let original { originalCIImage = original }
        isEDR = edr
        lock.unlock()
        DispatchQueue.main.async { [weak self] in
            guard let view = self?.mtkView else { return }
            // During a slider drag AppKit runs in event-tracking mode, where the implicit
            // CATransaction is not committed until the drag ends — the drawn frame sat in the
            // layer and the canvas looked frozen until the mouse came up. Disable actions and
            // flush explicitly so each push reaches the screen immediately.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            view.needsDisplay = true
            view.draw()
            CATransaction.commit()
            CATransaction.flush()
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.draw()
    }

    func draw(in view: MTKView) {
        lock.lock()
        let img = showBefore ? (originalCIImage ?? currentCIImage) : currentCIImage
        let edr = isEDR
        lock.unlock()

        guard let img = img,
              let drawable = view.currentDrawable,
              let cmdBuf = commandQueue.makeCommandBuffer() else { return }

        let dSize = view.drawableSize
        guard dSize.width > 1, dSize.height > 1 else { return }

        let srcExt = img.extent
        guard srcExt.width > 1, srcExt.height > 1, !srcExt.isInfinite else { return }

        let scale = min(dSize.width / srcExt.width, dSize.height / srcExt.height)
        let scaledW = srcExt.width * scale
        let scaledH = srcExt.height * scale
        let offsetX = (dSize.width - scaledW) * 0.5
        let offsetY = (dSize.height - scaledH) * 0.5

        let normalized = img
            .transformed(by: CGAffineTransform(translationX: -srcExt.origin.x, y: -srcExt.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        let bounds = CGRect(origin: .zero, size: dSize)
        let cs = edr
            ? (CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB())
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())

        // Tell the compositor what the drawable's pixels actually are. Without this the
        // layer keeps its default space while Core Image writes linear (EDR) values,
        // which shows the preview washed-out compared with the same photo in Photos.
        if let layer = view.layer as? CAMetalLayer {
            if drawingInEDRSpace != edr || layer.colorspace == nil {
                layer.colorspace = cs
                drawingInEDRSpace = edr
            }
        }

        let dest = CIRenderDestination(
            width: Int(dSize.width),
            height: Int(dSize.height),
            pixelFormat: view.colorPixelFormat,
            commandBuffer: cmdBuf,
            mtlTextureProvider: { () -> MTLTexture in
                return drawable.texture
            }
        )
        dest.colorSpace = cs
        dest.isFlipped = true

        _ = try? ciContext.startTask(toRender: normalized, from: bounds, to: dest, at: .zero)
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }
}

struct MetalLivePreviewView: NSViewRepresentable, Equatable {
    let store: LibraryStore
    let fallbackImage: NSImage
    var showBefore: Bool = false
    var assetID: String = ""

    /// The canvas draws itself from `renderPreview`; this only has to re-push the base image when
    /// the photo changes or the before/after toggle flips. Without this, every unrelated state
    /// change re-pushed the unedited proxy over the edited frame — the flicker.
    static func == (lhs: MetalLivePreviewView, rhs: MetalLivePreviewView) -> Bool {
        lhs.showBefore == rhs.showBefore && lhs.assetID == rhs.assetID
    }

    func makeNSView(context: Context) -> MTKView {
        let mtk = MTKView()
        if let renderer = store.metalRenderer {
            mtk.device = renderer.device
            mtk.delegate = renderer
            renderer.mtkView = mtk
        }
        mtk.framebufferOnly = false
        mtk.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        // The renderer pushes frames itself via `mtkView.draw()`; a paused view with
        // enableSetNeedsDisplay = false is not guaranteed to honour that, so the canvas could sit
        // on an old frame and only catch up on the next unrelated redraw. That is the "the display
        // updates slowly" symptom. Keep the view paused (no display link) but let it draw on demand.
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = true
        mtk.colorPixelFormat = .rgba16Float
        if let layer = mtk.layer as? CAMetalLayer {
            layer.wantsExtendedDynamicRangeContent = true
            layer.presentsWithTransaction = false
            // With vsync on, a drawable taken outside the display's refresh tick is presented at
            // the NEXT tick, so a slider's frames arrive a tick late and a fast drag shows only
            // every other one — the "laggy / not smooth" feel. The canvas is not a game loop: it
            // draws only when a render completes, so present immediately.
            layer.displaySyncEnabled = false
            layer.isOpaque = false
            layer.backgroundColor = NSColor.clear.cgColor
        }
        return mtk
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        if let renderer = store.metalRenderer {
            renderer.mtkView = nsView
            renderer.showBefore = showBefore
            if let px = store.proxyCIImage {
                // Do not overwrite a frame the renderer already produced for an edited recipe:
                // this branch used to replace it with the unedited proxy on every SwiftUI update.
                if !renderer.hasImage {
                    renderer.update(image: px, original: px, edr: SceneReferredProcessor.isEnabled)
                }
            } else if let cg = fallbackImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let ci = CIImage(cgImage: cg)
                renderer.update(image: ci, original: ci, edr: false)
            }
        }
    }
}
