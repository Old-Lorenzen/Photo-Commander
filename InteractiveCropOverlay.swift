import SwiftUI
import AppKit

private enum CropDragMode: Equatable {
    case none
    case move
    case handle(Int)
}

private struct CropAspectPreset: Identifiable, Equatable {
    let id: String
    let label: String
    let ratio: CGFloat?
}

private let cropPresets: [CropAspectPreset] = [
    CropAspectPreset(id: "free", label: "Free", ratio: nil),
    CropAspectPreset(id: "orig", label: "Original", ratio: 0),
    CropAspectPreset(id: "1x1", label: "1:1", ratio: 1.0),
    CropAspectPreset(id: "4x3", label: "4:3", ratio: 4.0 / 3.0),
    CropAspectPreset(id: "3x2", label: "3:2", ratio: 3.0 / 2.0),
    CropAspectPreset(id: "16x9", label: "16:9", ratio: 16.0 / 9.0)
]

private struct CropMouseCatcher: NSViewRepresentable {
    var onDown: (CGPoint) -> Void
    var onDrag: (CGPoint) -> Void
    var onUp: (CGPoint) -> Void

    func makeNSView(context: Context) -> CatcherNSView {
        let v = CatcherNSView()
        v.onDown = onDown; v.onDrag = onDrag; v.onUp = onUp
        return v
    }

    func updateNSView(_ nsView: CatcherNSView, context: Context) {
        nsView.onDown = onDown; nsView.onDrag = onDrag; nsView.onUp = onUp
    }

    final class CatcherNSView: NSView {
        var onDown: ((CGPoint) -> Void)?
        var onDrag: ((CGPoint) -> Void)?
        var onUp: ((CGPoint) -> Void)?
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            bounds.contains(point) ? self : nil
        }
        override func mouseDown(with event: NSEvent) {
            onDown?(convert(event.locationInWindow, from: nil))
        }
        override func mouseDragged(with event: NSEvent) {
            onDrag?(convert(event.locationInWindow, from: nil))
        }
        override func mouseUp(with event: NSEvent) {
            onUp?(convert(event.locationInWindow, from: nil))
        }
    }
}

struct InteractiveCropOverlay: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    var canvasPadding: CGFloat = 0

    @State private var didCommitCrop: Bool = false
    @State private var editingAssetID: String = ""
    @State private var cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var initialCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var initialAngle: Double = 0
    @State private var selectedPresetID: String = "free"
    @State private var lockedAspect: CGFloat? = nil

    @State private var dragMode: CropDragMode = .none
    @State private var dragStartPoint: CGPoint = .zero
    @State private var dragStartRect: CGRect = .zero

    private func commitCrop() {
        guard let aid = store.selectedAsset?.localIdentifier, aid == editingAssetID else {
            isPresented = false
            return
        }
        didCommitCrop = true
        store.cancelPendingRecipePersists()
        let cx = Double(cropRect.minX)
        let cy = Double(cropRect.minY)
        let cw = Double(cropRect.width)
        let ch = Double(cropRect.height)
        let hasCrop = cx > 0.001 || cy > 0.001 || cw < 0.999 || ch < 0.999
        store.recipe.cropX = cx
        store.recipe.cropY = cy
        store.recipe.cropW = cw
        store.recipe.cropH = ch
        store.recipe.cropZoom = 1.0
        store.recipe.gc.geometry.crop = hasCrop ? RenderEdit.GcCrop(x: cx, y: cy, w: cw, h: ch) : nil
        DarktableEmbeddedEngine.shared.cropInset = 0.0
        if hasCrop {
            DarktableEmbeddedEngine.shared.enabledModules.insert("crop")
        } else {
            DarktableEmbeddedEngine.shared.enabledModules.remove("crop")
        }
        // Persist crop as a real edit (preview/reset paths cancel autosave).
        store.saveSidecar(for: aid, overrideRecipe: store.recipe)
        isPresented = false
        store.renderPreview()
        if store.autoSaveEnabled { store.scheduleAutoSave() }
        store.statusText = hasCrop ? "Crop applied ✓" : "Crop reset ✓"
    }

    var body: some View {
        GeometryReader { geo in
            let gw = max(1, geo.size.width - canvasPadding * 2)
            let gh = max(1, geo.size.height - canvasPadding * 2)
            let rawSz = store.proxyCIImage?.extent.size ?? store.originalImage?.size ?? store.previewImage?.size ?? CGSize(width: gw, height: gh)
            let ang = abs(store.recipe.gc.geometry.angle) > 0.01 ? store.recipe.gc.geometry.angle : store.recipe.straightenAngle
            let isQuarter = abs(abs(ang).truncatingRemainder(dividingBy: 180.0) - 90.0) < 0.5
            let iSz = isQuarter ? CGSize(width: rawSz.height, height: rawSz.width) : rawSz
            let zScale = store.metalRenderer?.zoomScale ?? 1.0
            let zPan = store.metalRenderer?.panOffset ?? .zero
            let sc = min(gw / max(1, iSz.width), gh / max(1, iSz.height)) * zScale
            let w = max(1, iSz.width * sc)
            let h = max(1, iSz.height * sc)
            let ox = canvasPadding + (gw - w) * 0.5 + zPan.width
            let oy = canvasPadding + (gh - h) * 0.5 + zPan.height
            let rx = ox + cropRect.minX * w
            let ry = oy + cropRect.minY * h
            let rw = max(16, cropRect.width * w)
            let rh = max(16, cropRect.height * h)
            let imgAspect = iSz.width / max(1, iSz.height)

            ZStack {
                Path { p in
                    p.addRect(CGRect(x: ox, y: oy, width: w, height: h))
                    p.addRect(CGRect(x: rx, y: ry, width: rw, height: rh))
                }
                .fill(Color.black.opacity(0.58), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                Rectangle()
                    .stroke(Color.orange, lineWidth: 2)
                    .frame(width: rw, height: rh)
                    .position(x: rx + rw * 0.5, y: ry + rh * 0.5)
                    .allowsHitTesting(false)

                Path { p in
                    for i in 1...2 {
                        let gx = rx + rw * CGFloat(i) / 3.0, gy = ry + rh * CGFloat(i) / 3.0
                        p.move(to: CGPoint(x: gx, y: ry)); p.addLine(to: CGPoint(x: gx, y: ry + rh))
                        p.move(to: CGPoint(x: rx, y: gy)); p.addLine(to: CGPoint(x: rx + rw, y: gy))
                    }
                }
                .stroke(Color.white.opacity(0.45), lineWidth: 0.8)
                .allowsHitTesting(false)

                ForEach(0..<8, id: \.self) { idx in
                    let pt = handlePoint(idx: idx, rx: rx, ry: ry, rw: rw, rh: rh)
                    let isActive = (dragMode == .handle(idx))
                    Circle()
                        .fill(isActive ? Color.white : Color.orange)
                        .frame(width: 13, height: 13)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .position(pt)
                        .allowsHitTesting(false)
                }

                CropMouseCatcher(
                    onDown: { pt in
                        dragStartPoint = pt
                        dragStartRect = cropRect
                        if let hitIdx = hitTestHandle(pt: pt, rx: rx, ry: ry, rw: rw, rh: rh) {
                            dragMode = .handle(hitIdx)
                        } else if CGRect(x: rx, y: ry, width: rw, height: rh).insetBy(dx: -10, dy: -10).contains(pt) {
                            dragMode = .move
                        } else {
                            dragMode = .none
                        }
                    },
                    onDrag: { pt in
                        let dx = (pt.x - dragStartPoint.x) / w
                        let dy = (pt.y - dragStartPoint.y) / h
                        switch dragMode {
                        case .move:
                            let nx = max(0, min(1 - dragStartRect.width, dragStartRect.minX + dx))
                            let ny = max(0, min(1 - dragStartRect.height, dragStartRect.minY + dy))
                            cropRect = CGRect(x: nx, y: ny, width: dragStartRect.width, height: dragStartRect.height)
                        case .handle(let idx):
                            cropRect = resized(base: dragStartRect, idx: idx, dx: dx, dy: dy, imgAspect: imgAspect)
                        case .none:
                            break
                        }
                    },
                    onUp: { _ in dragMode = .none }
                )

                VStack {
                    Spacer()
                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            ForEach(cropPresets) { preset in
                                let active = (selectedPresetID == preset.id)
                                Button(preset.label) {
                                    selectedPresetID = preset.id
                                    applyPreset(preset, imgAspect: imgAspect)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                .padding(.horizontal, 7).padding(.vertical, 3)
                                .background(active ? Color.orange : Color.white.opacity(0.12), in: Capsule())
                                .foregroundColor(active ? .black : .white)
                            }
                        }

                        HStack(spacing: 8) {
                            Image(systemName: "angle").font(.system(size: 10)).foregroundColor(.orange)
                            Slider(
                                value: Binding(
                                    get: { store.recipe.straightenAngle },
                                    set: { val in
                                        store.recipe.straightenAngle = val
                                        store.recipe.gc.geometry.angle = val
                                        DarktableEmbeddedEngine.shared.rotationDeg = val
                                        if abs(val) > 0.01 || DarktableEmbeddedEngine.shared.flipH {
                                            DarktableEmbeddedEngine.shared.enabledModules.insert("ashift")
                                        } else {
                                            DarktableEmbeddedEngine.shared.enabledModules.remove("ashift")
                                        }
                                        store.renderPreview(isInteractive: true)
                                    }
                                ),
                                in: -45...45
                            )
                            .frame(width: 140)
                            .controlSize(.mini)
                            Text(String(format: "%.1f°", store.recipe.straightenAngle))
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .frame(width: 40, alignment: .trailing)

                            Divider().frame(height: 14)

                            Button("Reset") {
                                dragMode = .none
                                selectedPresetID = "free"
                                lockedAspect = nil
                                cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                                store.cancelPendingRecipePersists()
                                store.recipe.cropX = 0; store.recipe.cropY = 0; store.recipe.cropW = 1; store.recipe.cropH = 1
                                store.recipe.straightenAngle = 0
                                store.recipe.gc.geometry.crop = nil
                                store.recipe.gc.geometry.angle = 0
                                DarktableEmbeddedEngine.shared.cropInset = 0.0
                                DarktableEmbeddedEngine.shared.rotationDeg = 0.0
                                DarktableEmbeddedEngine.shared.enabledModules.remove("crop")
                                if !DarktableEmbeddedEngine.shared.flipH { DarktableEmbeddedEngine.shared.enabledModules.remove("ashift") }
                                store.renderPreview(isInteractive: true)
                                store.cancelPendingRecipePersists()
                            }.controlSize(.small)

                            Button("Cancel") {
                                didCommitCrop = false
                                isPresented = false
                            }.controlSize(.small)

                            Button("Apply Crop") {
                                commitCrop()
                            }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.6), lineWidth: 1))
                    .padding(.bottom, 12)
                }
            }
        }
        .onAppear {
            didCommitCrop = false
            editingAssetID = store.selectedAsset?.localIdentifier ?? ""
            let saved = CGRect(x: store.recipe.cropX, y: store.recipe.cropY, width: store.recipe.cropW, height: store.recipe.cropH)
            initialCropRect = saved
            initialAngle = store.recipe.straightenAngle
            cropRect = saved
            if cropRect.width < 0.999 || cropRect.height < 0.999 || cropRect.minX > 0.001 || cropRect.minY > 0.001 {
                // Show full image while editing crop, but do not persist this temporary reset.
                store.cancelPendingRecipePersists()
                store.recipe.cropX = 0; store.recipe.cropY = 0; store.recipe.cropW = 1; store.recipe.cropH = 1
                store.recipe.gc.geometry.crop = nil
                store.renderPreview(isInteractive: true)
            }
        }
        .onDisappear {
            if !didCommitCrop {
                store.cancelPendingRecipePersists()
                if store.selectedAsset?.localIdentifier == editingAssetID {
                    store.recipe.cropX = Double(initialCropRect.minX)
                    store.recipe.cropY = Double(initialCropRect.minY)
                    store.recipe.cropW = Double(initialCropRect.width)
                    store.recipe.cropH = Double(initialCropRect.height)
                    store.recipe.straightenAngle = initialAngle
                    store.recipe.gc.geometry.angle = initialAngle
                    let hasCrop = initialCropRect.minX > 0.001 || initialCropRect.minY > 0.001 || initialCropRect.width < 0.999 || initialCropRect.height < 0.999
                    store.recipe.gc.geometry.crop = hasCrop ? RenderEdit.GcCrop(x: Double(initialCropRect.minX), y: Double(initialCropRect.minY), w: Double(initialCropRect.width), h: Double(initialCropRect.height)) : nil
                    // Restore preview without marking/saving an edit.
                    store.renderPreview(isInteractive: true)
                }
            }
        }
        .onChange(of: store.selectedAsset?.localIdentifier) { _, newID in
            // Never carry an in-progress crop onto another photo.
            guard !didCommitCrop else { return }
            if newID != editingAssetID {
                store.cancelPendingRecipePersists()
                if newID == nil || editingAssetID.isEmpty {
                    isPresented = false
                } else {
                    // Selection changed mid-crop; drop overlay without applying old crop to new asset.
                    didCommitCrop = true
                    isPresented = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("CommitCropOverlayRequest"))) { _ in
            guard !didCommitCrop else { return }
            commitCrop()
        }
    }

    private func applyPreset(_ preset: CropAspectPreset, imgAspect: CGFloat) {
        guard let r = preset.ratio else {
            lockedAspect = nil
            return
        }
        let targetAspect = (r == 0) ? imgAspect : r
        lockedAspect = targetAspect
        let normRatio = targetAspect / max(0.01, imgAspect)
        var w: CGFloat = 1.0
        var h: CGFloat = 1.0
        if normRatio > 1.0 {
            h = max(0.05, min(1.0, 1.0 / normRatio))
        } else {
            w = max(0.05, min(1.0, normRatio))
        }
        cropRect = CGRect(x: (1.0 - w) * 0.5, y: (1.0 - h) * 0.5, width: w, height: h)
    }

    private func hitTestHandle(pt: CGPoint, rx: CGFloat, ry: CGFloat, rw: CGFloat, rh: CGFloat) -> Int? {
        var bestIdx: Int? = nil
        var bestDist: CGFloat = 20.0
        for idx in 0..<8 {
            let hp = handlePoint(idx: idx, rx: rx, ry: ry, rw: rw, rh: rh)
            let d = hypot(pt.x - hp.x, pt.y - hp.y)
            if d <= bestDist {
                bestDist = d
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private func handlePoint(idx: Int, rx: CGFloat, ry: CGFloat, rw: CGFloat, rh: CGFloat) -> CGPoint {
        switch idx {
        case 0: return CGPoint(x: rx, y: ry)
        case 1: return CGPoint(x: rx + rw * 0.5, y: ry)
        case 2: return CGPoint(x: rx + rw, y: ry)
        case 3: return CGPoint(x: rx + rw, y: ry + rh * 0.5)
        case 4: return CGPoint(x: rx + rw, y: ry + rh)
        case 5: return CGPoint(x: rx + rw * 0.5, y: ry + rh)
        case 6: return CGPoint(x: rx, y: ry + rh)
        default: return CGPoint(x: rx, y: ry + rh * 0.5)
        }
    }

    private func resized(base: CGRect, idx: Int, dx: CGFloat, dy: CGFloat, imgAspect: CGFloat) -> CGRect {
        var minX = base.minX, maxX = base.maxX, minY = base.minY, maxY = base.maxY
        let isLeft = (idx == 0 || idx == 6 || idx == 7)
        let isRight = (idx == 2 || idx == 3 || idx == 4)
        let isTop = (idx == 0 || idx == 1 || idx == 2)
        let isBottom = (idx == 4 || idx == 5 || idx == 6)

        if isLeft { minX = max(0, min(maxX - 0.05, base.minX + dx)) }
        if isRight { maxX = min(1, max(minX + 0.05, base.maxX + dx)) }
        if isTop { minY = max(0, min(maxY - 0.05, base.minY + dy)) }
        if isBottom { maxY = min(1, max(minY + 0.05, base.maxY + dy)) }

        var rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        if let aspect = lockedAspect {
            let normRatio = aspect / max(0.01, imgAspect)
            if idx == 1 || idx == 5 {
                var newW = rect.height * normRatio
                var newX = base.midX - newW * 0.5
                if newX < 0 { newX = 0; newW = min(1, base.midX * 2) }
                if newX + newW > 1 { newW = 1 - newX }
                let newH = newW / max(0.01, normRatio)
                let newY = (idx == 1) ? max(0, maxY - newH) : minY
                rect = CGRect(x: newX, y: newY, width: max(0.05, newW), height: max(0.05, newH))
            } else {
                var newH = rect.width / max(0.01, normRatio)
                var newY = isTop ? (maxY - newH) : minY
                if newY < 0 {
                    newY = 0
                    newH = maxY
                    let newW = newH * normRatio
                    let newX = isLeft ? max(0, maxX - newW) : minX
                    rect = CGRect(x: newX, y: newY, width: max(0.05, min(1 - newX, newW)), height: max(0.05, newH))
                } else if newY + newH > 1 {
                    newH = 1 - newY
                    let newW = newH * normRatio
                    let newX = isLeft ? max(0, maxX - newW) : minX
                    rect = CGRect(x: newX, y: newY, width: max(0.05, min(1 - newX, newW)), height: max(0.05, newH))
                } else {
                    rect = CGRect(x: minX, y: newY, width: rect.width, height: max(0.05, newH))
                }
            }
        }
        return rect
    }
}
