import SwiftUI

struct InteractiveCropOverlay: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var cropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)
    @State private var dragStartRect: CGRect? = nil
    @State private var initialCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    var body: some View {
        GeometryReader { geo in
            let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
            let rawSz = store.proxyCIImage?.extent.size ?? store.originalImage?.size ?? store.previewImage?.size ?? CGSize(width: gw, height: gh)
            let ang = abs(store.recipe.gc.geometry.angle) > 0.01 ? store.recipe.gc.geometry.angle : store.recipe.straightenAngle
            let isQuarter = abs(abs(ang).truncatingRemainder(dividingBy: 180.0) - 90.0) < 0.5
            let iSz = isQuarter ? CGSize(width: rawSz.height, height: rawSz.width) : rawSz
            let sc = min(gw / max(1, iSz.width), gh / max(1, iSz.height))
            let w = max(1, iSz.width * sc), h = max(1, iSz.height * sc)
            let ox = (gw - w) * 0.5, oy = (gh - h) * 0.5
            let rx = ox + cropRect.minX * w, ry = oy + cropRect.minY * h
            let rw = max(24, cropRect.width * w), rh = max(24, cropRect.height * h)

            ZStack {
                Path { p in
                    p.addRect(CGRect(x: ox, y: oy, width: w, height: h))
                    p.addRect(CGRect(x: rx, y: ry, width: rw, height: rh))
                }
                .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)

                Rectangle()
                    .fill(Color.white.opacity(0.001))
                    .overlay(Rectangle().stroke(Color.orange, lineWidth: 2))
                    .frame(width: rw, height: rh)
                    .position(x: rx + rw * 0.5, y: ry + rh * 0.5)
                    .gesture(DragGesture(minimumDistance: 1).onChanged { v in
                        let base = dragStartRect ?? cropRect
                        if dragStartRect == nil { dragStartRect = base }
                        let nx = max(0, min(1 - base.width, base.minX + v.translation.width / w))
                        let ny = max(0, min(1 - base.height, base.minY + v.translation.height / h))
                        cropRect = CGRect(x: nx, y: ny, width: base.width, height: base.height)
                    }.onEnded { _ in dragStartRect = nil })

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
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                        .position(pt)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            let base = dragStartRect ?? cropRect
                            if dragStartRect == nil { dragStartRect = base }
                            cropRect = resized(base: base, idx: idx, dx: v.translation.width / w, dy: v.translation.height / h)
                        }.onEnded { _ in dragStartRect = nil })
                }

                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Button("Nulstil") {
                            cropRect = CGRect(x: 0, y: 0, width: 1, height: 1)
                            store.applyAspectCrop(ratio: nil)
                        }.controlSize(.small)
                        Button("Annuller") {
                            store.recipe.cropX = Double(initialCropRect.minX)
                            store.recipe.cropY = Double(initialCropRect.minY)
                            store.recipe.cropW = Double(initialCropRect.width)
                            store.recipe.cropH = Double(initialCropRect.height)
                            isPresented = false
                            store.renderPreview()
                        }.controlSize(.small)
                        Button("Apply Crop") {
                            store.recipe.cropX = Double(cropRect.minX)
                            store.recipe.cropY = Double(cropRect.minY)
                            store.recipe.cropW = Double(cropRect.width)
                            store.recipe.cropH = Double(cropRect.height)
                            store.recipe.gc.geometry.crop = nil
                            isPresented = false
                            store.renderPreview()
                        }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.orange.opacity(0.6), lineWidth: 1))
                    .padding(.bottom, 14)
                }
            }
        }
        .onAppear {
            let saved = CGRect(x: store.recipe.cropX, y: store.recipe.cropY, width: store.recipe.cropW, height: store.recipe.cropH)
            initialCropRect = saved
            cropRect = saved
            if cropRect.width < 0.999 || cropRect.height < 0.999 {
                store.recipe.cropX = 0; store.recipe.cropY = 0; store.recipe.cropW = 1; store.recipe.cropH = 1
                store.renderPreview()
            }
        }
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

    private func resized(base: CGRect, idx: Int, dx: CGFloat, dy: CGFloat) -> CGRect {
        var minX = base.minX, maxX = base.maxX, minY = base.minY, maxY = base.maxY
        if [0, 6, 7].contains(idx) { minX = max(0, min(maxX - 0.05, base.minX + dx)) }
        if [2, 3, 4].contains(idx) { maxX = min(1, max(minX + 0.05, base.maxX + dx)) }
        if [0, 1, 2].contains(idx) { minY = max(0, min(maxY - 0.05, base.minY + dy)) }
        if [4, 5, 6].contains(idx) { maxY = min(1, max(minY + 0.05, base.maxY + dy)) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}
