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
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero

    func toggleZoom1to1() {
        if let v = mtkView as? InteractiveMetalMTKView {
            v.setZoom(zoomScale > 1.001 ? 1.0 : 2.5, notify: true)
        } else {
            zoomScale = (zoomScale > 1.001) ? 1.0 : 2.5
            panOffset = .zero
            if let v = mtkView { v.needsDisplay = true; v.draw() }
        }
    }
    private var isEDR: Bool = false
    private var drawingInEDRSpace: Bool?
    private var stateGen: UInt64 = 0
    private var needsClearRetry: Bool = false
    var loadedAssetID: String = "" {
        didSet {
            if loadedAssetID != oldValue {
                zoomScale = 1.0
                panOffset = .zero
                if let v = mtkView as? InteractiveMetalMTKView {
                    DispatchQueue.main.async {
                        v.window?.invalidateCursorRects(for: v)
                        v.onZoomStateChanged?(false)
                    }
                }
            }
        }
    }
    var hasImage: Bool { lock.lock(); defer { lock.unlock() }; return currentCIImage != nil || originalCIImage != nil }
    func clear() {
        lock.lock()
        stateGen &+= 1
        let clearGen = stateGen
        currentCIImage = nil
        originalCIImage = nil
        loadedAssetID = ""
        needsClearRetry = true
        lock.unlock()
        // Force an immediate flushed transparent draw so the old photo vanishes immediately.
        if Thread.isMainThread { redrawEmpty(gen: clearGen) } else { DispatchQueue.main.async { [weak self] in self?.redrawEmpty(gen: clearGen) } }
    }
    private func redrawEmpty(gen: UInt64) {
        lock.lock(); let stillEmpty = (stateGen == gen && currentCIImage == nil && originalCIImage == nil); lock.unlock()
        guard stillEmpty, let view = mtkView else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.needsDisplay = true
        view.draw()
        CATransaction.commit()
    }
    weak var mtkView: MTKView?

    init?(sharedContext: CIContext) {
        guard let dev = SharedMetalContext.device,
              let queue = SharedMetalContext.queue else { return nil }
        self.device = dev
        self.commandQueue = queue
        self.ciContext = sharedContext
        super.init()
    }

    func update(image: CIImage?, original: CIImage? = nil, edr: Bool, flushImmediately: Bool = true) {
        lock.lock()
        stateGen &+= 1
        let gen = stateGen
        if let image { currentCIImage = image; needsClearRetry = false }
        if let original { originalCIImage = original; needsClearRetry = false }
        isEDR = edr
        lock.unlock()
        let triggerDraw = { [weak self] in
            guard let self, let view = self.mtkView, view.window != nil else { return }
            self.lock.lock(); let isCurrent = (self.stateGen == gen); self.lock.unlock()
            guard isCurrent else { return }
            if flushImmediately {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                view.needsDisplay = true
                view.draw()
                CATransaction.commit()
                    } else {
                view.needsDisplay = true
                view.draw()
            }
        }
        if Thread.isMainThread { triggerDraw() } else { DispatchQueue.main.async(execute: triggerDraw) }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        view.draw()
    }

    func draw(in view: MTKView) {
        lock.lock()
        let img = showBefore ? (originalCIImage ?? currentCIImage) : currentCIImage
        let edr = isEDR
        let gen = stateGen
        let retryClear = needsClearRetry
        lock.unlock()

        guard let drawable = view.currentDrawable,
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            if img == nil && retryClear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { [weak self] in self?.redrawEmpty(gen: gen) }
            }
            return
        }
        guard let img = img else {
            lock.lock(); if stateGen == gen { needsClearRetry = false }; lock.unlock()
            // No image: clear the drawable instead of returning, otherwise the last frame stays.
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            if let enc = cmdBuf.makeRenderCommandEncoder(descriptor: pass) {
                enc.endEncoding()
                cmdBuf.present(drawable)
                cmdBuf.commit()
            }
            return
        }

        let backing = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let dSize = view.drawableSize
        guard dSize.width > 1, dSize.height > 1 else { return }

        let srcExt = img.extent
        guard srcExt.width > 1, srcExt.height > 1, !srcExt.isInfinite else { return }

        let fitScale = min(dSize.width / srcExt.width, dSize.height / srcExt.height)
        let effectiveZoom = max(1.0, min(8.0, zoomScale))
        let scale = fitScale * effectiveZoom
        let scaledW = srcExt.width * scale
        let scaledH = srcExt.height * scale
        let maxPanX = max(0, (scaledW - dSize.width) * 0.5)
        let maxPanY = max(0, (scaledH - dSize.height) * 0.5)
        let clampedPanX = max(-maxPanX, min(maxPanX, panOffset.width * backing))
        let clampedPanY = max(-maxPanY, min(maxPanY, panOffset.height * backing))
        let offsetX = (dSize.width - scaledW) * 0.5 + clampedPanX
        let offsetY = (dSize.height - scaledH) * 0.5 + clampedPanY

        let shifted = img.transformed(by: CGAffineTransform(translationX: -srcExt.origin.x, y: -srcExt.origin.y))
        let scaledImg: CIImage
        if abs(scale - 1.0) > 0.001 {
            scaledImg = shifted.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        } else {
            scaledImg = shifted
        }
        let normalized = scaledImg.transformed(by: CGAffineTransform(translationX: offsetX, y: offsetY))

        let bounds = CGRect(origin: .zero, size: dSize)
        let cs = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? CGColorSpaceCreateDeviceRGB()

        // Tell the compositor what the drawable's pixels actually are. Without this the
        // layer keeps its default space while Core Image writes linear (EDR) values,
        // which shows the preview washed-out compared with the same photo in Photos.
        if let layer = view.layer as? CAMetalLayer {
            if drawingInEDRSpace != edr || layer.colorspace == nil {
                layer.wantsExtendedDynamicRangeContent = edr
                layer.colorspace = cs
                drawingInEDRSpace = edr
            }
        }

        if offsetX > 0.5 || offsetY > 0.5 { let cp = MTLRenderPassDescriptor(); cp.colorAttachments[0].texture = drawable.texture; cp.colorAttachments[0].loadAction = .clear; cp.colorAttachments[0].storeAction = .store; cp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0); cmdBuf.makeRenderCommandEncoder(descriptor: cp)?.endEncoding() }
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

final class InteractiveMetalMTKView: MTKView {
    weak var renderer: MetalLiveRenderer?
    var onZoomStateChanged: ((Bool) -> Void)?
    private var lastDragPt: NSPoint?
    private let mountedAt: CFTimeInterval = CACurrentMediaTime()

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            renderer?.zoomScale = 1.0
            renderer?.panOffset = .zero
        }
    }

    override func resetCursorRects() {
        discardCursorRects()
        if (renderer?.zoomScale ?? 1.0) > 1.001 {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    func setZoom(_ newZoom: CGFloat, anchorInView: NSPoint? = nil, notify: Bool = true) {
        guard let r = renderer else { return }
        let oldZoom = max(1.0, r.zoomScale)
        let clamped = max(1.0, min(8.0, newZoom))
        if clamped <= 1.001 {
            r.zoomScale = 1.0
            r.panOffset = .zero
        } else {
            let cx = bounds.midX
            let cy = bounds.midY
            let ax = (anchorInView?.x ?? cx) - cx
            let ay = cy - (anchorInView?.y ?? cy)
            let ratio = clamped / oldZoom
            r.panOffset = CGSize(
                width: r.panOffset.width * ratio - ax * (ratio - 1.0),
                height: r.panOffset.height * ratio - ay * (ratio - 1.0)
            )
            r.zoomScale = clamped
        }
        window?.invalidateCursorRects(for: self)
        if notify {
            let zoomed = (r.zoomScale > 1.001)
            DispatchQueue.main.async { [weak self] in self?.onZoomStateChanged?(zoomed) }
        }
        needsDisplay = true
        draw()
    }

    override func scrollWheel(with event: NSEvent) {
        guard !event.modifierFlags.intersection([.command, .option]).isEmpty else { super.scrollWheel(with: event); return }
        let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.012 : event.scrollingDeltaY * 0.06
        guard abs(dy) > 0.0001 else { super.scrollWheel(with: event); return }
        let cur = renderer?.zoomScale ?? 1.0
        let pt = convert(event.locationInWindow, from: nil)
        setZoom(cur * (1.0 + dy), anchorInView: pt)
    }

    override func magnify(with event: NSEvent) {
        let cur = renderer?.zoomScale ?? 1.0
        let pt = convert(event.locationInWindow, from: nil)
        setZoom(cur * (1.0 + event.magnification), anchorInView: pt)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2 {
            guard CACurrentMediaTime() - mountedAt > 0.65 else { return }
            let cur = renderer?.zoomScale ?? 1.0
            setZoom(cur > 1.001 ? 1.0 : 2.5, anchorInView: pt)
            return
        }
        if (renderer?.zoomScale ?? 1.0) > 1.001 {
            lastDragPt = pt
            NSCursor.closedHand.set()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let prev = lastDragPt, let r = renderer, r.zoomScale > 1.001 else {
            super.mouseDragged(with: event); return
        }
        let pt = convert(event.locationInWindow, from: nil)
        r.panOffset = CGSize(
            width: r.panOffset.width + (pt.x - prev.x),
            height: r.panOffset.height - (pt.y - prev.y)
        )
        lastDragPt = pt
        needsDisplay = true
        draw()
    }

    override func mouseUp(with event: NSEvent) {
        if lastDragPt != nil {
            lastDragPt = nil
            NSCursor.arrow.set()
        } else {
            super.mouseUp(with: event)
        }
    }
}

struct MetalLivePreviewView: NSViewRepresentable, Equatable {
    let store: LibraryStore
    let fallbackImage: NSImage
    var showBefore: Bool = false
    var isZoomed1to1: Bool = false
    var assetID: String = ""
    var onZoomChanged: ((Bool) -> Void)? = nil

    static func == (lhs: MetalLivePreviewView, rhs: MetalLivePreviewView) -> Bool {
        lhs.showBefore == rhs.showBefore && lhs.isZoomed1to1 == rhs.isZoomed1to1 && lhs.assetID == rhs.assetID
    }

    func makeNSView(context: Context) -> InteractiveMetalMTKView {
        let mtk = InteractiveMetalMTKView()
        if let renderer = store.metalRenderer {
            mtk.device = renderer.device
            mtk.delegate = renderer
            mtk.renderer = renderer
            mtk.onZoomStateChanged = onZoomChanged
            renderer.mtkView = mtk
            if renderer.hasImage {
                mtk.needsDisplay = true
                DispatchQueue.main.async { mtk.needsDisplay = true; mtk.draw() }
            }
        }
        mtk.framebufferOnly = true
        mtk.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        // The renderer pushes frames itself via `mtkView.draw()`; a paused view with
        // enableSetNeedsDisplay = false is not guaranteed to honour that, so the canvas could sit
        // on an old frame and only catch up on the next unrelated redraw. That is the "the display
        // updates slowly" symptom. Keep the view paused (no display link) but let it draw on demand.
        mtk.isPaused = true
        mtk.enableSetNeedsDisplay = true
        mtk.autoResizeDrawable = true
        mtk.colorPixelFormat = .rgba16Float
        let initScale = NSScreen.main?.backingScaleFactor ?? 2.0
        if let layer = mtk.layer as? CAMetalLayer {
            layer.contentsScale = initScale
            layer.wantsExtendedDynamicRangeContent = false
            layer.presentsWithTransaction = false
            // With vsync on, a drawable taken outside the display's refresh tick is presented at
            // the NEXT tick, so a slider's frames arrive a tick late and a fast drag shows only
            // every other one — the "laggy / not smooth" feel. The canvas is not a game loop: it
            // draws only when a render completes, so present immediately.
            layer.displaySyncEnabled = false
            layer.allowsNextDrawableTimeout = false
            layer.isOpaque = false
            layer.backgroundColor = NSColor.clear.cgColor
        }
        return mtk
    }

    func updateNSView(_ nsView: InteractiveMetalMTKView, context: Context) {
        nsView.onZoomStateChanged = onZoomChanged
        let scale = nsView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        if let layer = nsView.layer as? CAMetalLayer, layer.contentsScale != scale {
            layer.contentsScale = scale
            let bw = nsView.bounds.width * scale
            let bh = nsView.bounds.height * scale
            if bw > 1, bh > 1 {
                nsView.drawableSize = CGSize(width: bw, height: bh)
            }
        }

        if let renderer = store.metalRenderer {
            renderer.mtkView = nsView
            let beforeChanged = (renderer.showBefore != showBefore)
            renderer.showBefore = showBefore
            let assetChanged = (!assetID.isEmpty && renderer.loadedAssetID != assetID)
            if assetChanged {
                renderer.zoomScale = isZoomed1to1 ? 2.5 : 1.0
                renderer.panOffset = .zero
                nsView.window?.invalidateCursorRects(for: nsView)
            } else if isZoomed1to1 && renderer.zoomScale <= 1.001 {
                nsView.setZoom(2.5, notify: false)
            } else if !isZoomed1to1 && renderer.zoomScale > 1.001 {
                nsView.setZoom(1.0, notify: false)
            }
            if let px = store.proxyCIImage {
                if assetChanged || !renderer.hasImage {
                    if assetChanged { renderer.clear() }
                    renderer.loadedAssetID = assetID
                    if store.recipe != EditRecipe() {
                        if fallbackImage.size.width > 16, let fbCG = fallbackImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                            renderer.update(image: CIImage(cgImage: fbCG), original: px, edr: store.recipe.rawEDRAmount > 0.01)
                        } else {
                            renderer.update(image: nil, original: px, edr: store.recipe.rawEDRAmount > 0.01)
                            store.renderPreview(skipAutoSave: true)
                        }
                    } else {
                        renderer.update(image: px, original: px, edr: store.recipe.rawEDRAmount > 0.01)
                    }
                } else if beforeChanged {
                    nsView.needsDisplay = true; nsView.draw()
                }
            } else {
                // Clear the stale frame when the selected photo is gone (album switch / no selection).
                // assetChanged is false when assetID becomes empty, so handle that explicitly.
                if assetChanged || (assetID.isEmpty && renderer.hasImage) {
                    renderer.clear()
                    if !assetID.isEmpty { renderer.loadedAssetID = assetID }
                }
                if !assetID.isEmpty, !renderer.hasImage, let cg = fallbackImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    renderer.loadedAssetID = assetID
                    let ci = CIImage(cgImage: cg)
                    renderer.update(image: ci, original: ci, edr: false)
                } else if beforeChanged || assetID.isEmpty {
                    nsView.needsDisplay = true; nsView.draw()
                }
            }
        }
    }
}
