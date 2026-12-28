import SwiftUI
import Photos
import Vision
import AppKit

extension LibraryStore {
    func regularUserAlbums() -> [(String, String)] {
        var list: [(String, String)] = []
        let res = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        res.enumerateObjects { c, _, _ in
            list.append((c.localIdentifier, c.localizedTitle ?? "Album"))
        }
        return list.sorted { $0.1.localizedStandardCompare($1.1) == .orderedAscending }
    }

    func addSelectedAssetsToAlbum(collectionID: String) {
        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !list.isEmpty else { return }

        let cols = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [collectionID], options: nil)
        guard let col = cols.firstObject else { return }

        let _movedIDs = list.map(\.localIdentifier)
        self.optimisticallyRemovedIDs.formUnion(_movedIDs)
        LibraryStore.cachedInAnyAlbumIDs = nil
        if self.selectedAlbumID == "SMART_NOT_IN_ALBUM" {
            let _movedSet = Set(_movedIDs)
            self.assets.removeAll { _movedSet.contains($0.localIdentifier) }
            self.selectedAssetIDs.subtract(_movedSet)
            self.isAllSelected = false
            if let cur = self.selectedAsset, _movedSet.contains(cur.localIdentifier) {
                // Select a remaining asset in this album instead of reselecting the removed one.
                if let nxt = self.assets.first(where: { !_movedSet.contains($0.localIdentifier) }) {
                    self.selectAsset(nxt)
                } else {
                    self.selectedAsset = nil
                    self.clearSelection()
                }
            }
        }
        PHPhotoLibrary.shared().performChanges({
            let validList = list.filter { $0.sourceType == .typeUserLibrary }
            if !validList.isEmpty {
                PHAssetCollectionChangeRequest(for: col)?.addAssets(validList as NSFastEnumeration)
            }
        }) { ok, err in
            Task { @MainActor in
                if ok {
                    LibraryStore.cachedInAnyAlbumIDs = nil
                    self.loadAssets()
                    self.statusText = "Added \(list.count) photo(s) to '\(col.localizedTitle ?? "Album")'"
                } else {
                    self.optimisticallyRemovedIDs.subtract(_movedIDs)
                    self.statusText = "Could not add to album: \(err?.localizedDescription ?? "")"
                }
            }
        }
    }

    func removeSelectedAssetsFromCurrentAlbum() {
        removeSelectedFromCurrentAlbum()
    }

    func extractLiveTextFromSelectedAsset(completion: @escaping @MainActor (String) -> Void) {
        guard let asset = selectedAsset else { return }
        let assetID = asset.localIdentifier
        statusText = "Scanning Live Text (OCR)..."
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .highQualityFormat
        opts.isNetworkAccessAllowed = false
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 2400, height: 2400), contentMode: .aspectFit, options: opts) { img, _ in
            guard let img, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                Task { @MainActor in self.statusText = "No image available for Live Text" }
                return
            }
            let req = VNRecognizeTextRequest { request, _ in
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                let lines = observations.compactMap { $0.topCandidates(1).first?.string }
                let joined = lines.joined(separator: "\n")
                Task { @MainActor in
                    guard self.selectedAsset?.localIdentifier == assetID else { return }
                    if !joined.isEmpty {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(joined, forType: .string)
                        self.statusText = "Copied \(lines.count) line(s) of Live Text to clipboard"
                    } else {
                        self.statusText = "No text detected in photo"
                    }
                    completion(joined)
                }
            }
            req.recognitionLevel = .accurate
            req.recognitionLanguages = ["da-DK", "en-US"]
            req.usesLanguageCorrection = true
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([req])
        }
    }

    func autoStraightenHorizon() {
        guard let asset = selectedAsset else { return }
        let assetID = asset.localIdentifier
        statusText = "Auto-straightening..."
        let opts = PHImageRequestOptions()
        opts.deliveryMode = .fastFormat
        opts.resizeMode = .fast
        opts.isNetworkAccessAllowed = true
        PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 640, height: 640), contentMode: .aspectFit, options: opts) { img, _ in
            guard let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            Task.detached(priority: .userInitiated) {
                let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                let hReq = VNDetectHorizonRequest()
                let rReq = VNDetectRectanglesRequest()
                rReq.maximumObservations = 6
                rReq.minimumConfidence = 0.55
                try? handler.perform([hReq, rReq])

                var detectedDeg: Double? = nil
                if let hObs = hReq.results?.first, hObs.confidence > 0.45 {
                    let deg = -Double(hObs.angle) * 180.0 / .pi
                    if abs(deg) <= 20.0 { detectedDeg = deg }
                }
                if detectedDeg == nil, let rects = rReq.results, !rects.isEmpty {
                    var angles: [Double] = []
                    for r in rects {
                        for (p1, p2) in [(r.topLeft, r.topRight), (r.bottomLeft, r.bottomRight)] {
                            let dx = Double(p2.x - p1.x)
                            let dy = Double(p2.y - p1.y)
                            var deg = -atan2(dy, dx) * 180.0 / .pi
                            while deg > 45 { deg -= 90 }
                            while deg < -45 { deg += 90 }
                            if abs(deg) <= 8.0 { angles.append(deg) }
                        }
                    }
                    if !angles.isEmpty {
                        angles.sort()
                        detectedDeg = angles[angles.count / 2]
                    }
                }

                let finalDeg = detectedDeg
                await MainActor.run {
                    guard self.selectedAsset?.localIdentifier == assetID else { return }
                    if let deg = finalDeg, abs(deg) > 0.08 {
                        let rounded = (deg * 10.0).rounded() / 10.0
                        self.recipe.straightenAngle = rounded
                        self.recipe.gc.geometry.angle = rounded
                        DarktableEmbeddedEngine.shared.rotationDeg = rounded
                        DarktableEmbeddedEngine.shared.enabledModules.insert("ashift")
                        self.renderPreview()
                        self.statusText = String(format: "Auto-straightened: %.1f° ✓", rounded)
                    } else {
                        self.recipe.straightenAngle = 0
                        self.recipe.gc.geometry.angle = 0
                        DarktableEmbeddedEngine.shared.rotationDeg = 0
                        if !DarktableEmbeddedEngine.shared.flipH { DarktableEmbeddedEngine.shared.enabledModules.remove("ashift") }
                        self.renderPreview()
                        self.statusText = "Level (0.0°)"
                    }
                }
            }
        }
    }
}


struct BrushHitCaptureView: NSViewRepresentable {
    var onHover: (CGPoint?) -> Void
    var onDown: (CGPoint) -> Void
    var onDrag: (CGPoint) -> Void
    var onUp: (CGPoint) -> Void

    func makeNSView(context: Context) -> HitNSView {
        let v = HitNSView()
        v.onHover = onHover; v.onDown = onDown; v.onDrag = onDrag; v.onUp = onUp
        return v
    }

    func updateNSView(_ nsView: HitNSView, context: Context) {
        nsView.onHover = onHover; nsView.onDown = onDown; nsView.onDrag = onDrag; nsView.onUp = onUp
    }

    final class HitNSView: NSView {
        var onHover: ((CGPoint?) -> Void)?
        var onDown: ((CGPoint) -> Void)?
        var onDrag: ((CGPoint) -> Void)?
        var onUp: ((CGPoint) -> Void)?
        private var trackingArea: NSTrackingArea?

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? {
            return bounds.contains(point) ? self : nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let ta = trackingArea { removeTrackingArea(ta) }
            let ta = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(ta)
            trackingArea = ta
        }

        private func loc(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        override func mouseMoved(with event: NSEvent) { onHover?(loc(event)) }
        override func mouseExited(with event: NSEvent) { onHover?(nil) }
        override func mouseDown(with event: NSEvent) { onDown?(loc(event)) }
        override func mouseDragged(with event: NSEvent) { onDrag?(loc(event)) }
        override func mouseUp(with event: NSEvent) { onUp?(loc(event)) }
    }
}

struct BrushCursorOverlay: View {
    @ObservedObject var store: LibraryStore
    @Binding var isDraggingBrush: Bool
    @State private var hoverLocation: CGPoint? = nil

    var body: some View {
        GeometryReader { geo in
            let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
            let imgSize = store.proxyCIImage?.extent.size ?? store.originalImage?.size ?? store.previewImage?.size ?? CGSize(width: gw, height: gh)
            let zScale = store.metalRenderer?.zoomScale ?? 1.0
            let zPan = store.metalRenderer?.panOffset ?? .zero
            let sc = min(gw / max(1, imgSize.width), gh / max(1, imgSize.height)) * zScale
            let w = max(1, imgSize.width * sc), h = max(1, imgSize.height * sc)
            let offX = (gw - w) * 0.5 + zPan.width, offY = (gh - h) * 0.5 + zPan.height
            let diameter = max(10, store.brushRadius * max(w, h) * 2.0)

            ZStack {
                BrushHitCaptureView(
                    onHover: { pt in hoverLocation = pt },
                    onDown: { loc in
                        hoverLocation = loc
                        let nx = max(0, min(1, (loc.x - offX) / w))
                        let ny = max(0, min(1, (loc.y - offY) / h))
                        if store.activeBrushTool == 2 || store.activeBrushTool == 3 {
                            store.isDraggingBrush = true
                            isDraggingBrush = true
                            store.appendBrushPoint(CGPoint(x: nx, y: ny), isNewStroke: true)
                        }
                    },
                    onDrag: { loc in
                        hoverLocation = loc
                        let nx = max(0, min(1, (loc.x - offX) / w))
                        let ny = max(0, min(1, (loc.y - offY) / h))
                        if store.activeBrushTool == 2 || store.activeBrushTool == 3 {
                            store.isDraggingBrush = true
                            store.appendBrushPoint(CGPoint(x: nx, y: ny), isNewStroke: !isDraggingBrush)
                            isDraggingBrush = true
                        }
                    },
                    onUp: { loc in
                        hoverLocation = loc
                        let nx = max(0, min(1, (loc.x - offX) / w))
                        let ny = max(0, min(1, (loc.y - offY) / h))
                        if store.activeBrushTool == 1 {
                            store.addSpotHeal(at: CGPoint(x: nx, y: ny))
                        } else if store.activeBrushTool == 4 {
                            store.handleGcObjectPick(at: CGPoint(x: nx, y: ny))
                        }
                        let wasDragging = isDraggingBrush
                        isDraggingBrush = false
                        store.isDraggingBrush = false
                        if (wasDragging || store.activeBrushTool == 3) && (store.activeBrushTool == 2 || store.activeBrushTool == 3) {
                            if store.activeBrushTool == 2 && store.selectedBrushEffect == .cleanUp {
                                store.runCleanUpInpaint()
                            } else if store.activeBrushTool == 3 {
                                store.statusText = "Applying Generative Remove..."
                                DispatchQueue.main.async { store.renderPreview(isInteractive: false) }
                            } else {
                                store.statusText = "\(store.selectedBrushEffect.rawValue) applied (\(store.recipe.strokes.count) stroke(s))"
                                DispatchQueue.main.async { store.renderPreview(isInteractive: false) }
                            }
                        }
                    }
                )

                if store.activeBrushTool == 3, store.isDraggingBrush,
                   let lastPatch = store.recipe.gc.retouch.patches.last, !lastPatch.points.isEmpty {
                    let aspect = Double(max(0.01, h / w))
                    let pRadius = max(6.0, CGFloat(lastPatch.radius) * max(w, h))
                    Canvas { ctx, _ in
                        for pt in lastPatch.points where pt.count >= 2 {
                            let cx = offX + CGFloat(pt[0]) * w
                            let cy = offY + CGFloat(pt[1] / aspect) * h
                            let rect = CGRect(x: cx - pRadius, y: cy - pRadius, width: pRadius * 2, height: pRadius * 2)
                            ctx.fill(Path(ellipseIn: rect), with: .color(Color.red.opacity(0.45)))
                        }
                    }
                    .allowsHitTesting(false)
                }

                if store.activeBrushTool == 4, let maskOv = store.gcObjectMaskOverlay {
                    Image(nsImage: maskOv)
                        .resizable()
                        .frame(width: w, height: h)
                        .position(x: offX + w * 0.5, y: offY + h * 0.5)
                        .allowsHitTesting(false)
                }

                if store.activeBrushTool == 4,
                   let selID = store.selectedGcMaskID ?? store.recipe.gc.adjustments.first?.id,
                   let adj = store.recipe.gc.adjustments.first(where: { $0.id == selID }),
                   let picks = adj.mask.components.first?.shape.picks, !picks.isEmpty {
                    let aspect = Double(max(0.01, h / w))
                    ForEach(Array(picks.enumerated()), id: \.offset) { _, pick in
                        let px = offX + CGFloat(pick.pos[0]) * w
                        let py = offY + CGFloat(pick.pos[1] / aspect) * h
                        ZStack {
                            Circle().fill(pick.positive ? Color.green : Color.red).frame(width: 14, height: 14)
                            Circle().stroke(Color.white, lineWidth: 1.5).frame(width: 14, height: 14)
                            Text(pick.positive ? "+" : "−").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                        }
                        .position(x: px, y: py)
                        .allowsHitTesting(false)
                    }
                }

                if isDraggingBrush, store.activeBrushTool == 2, store.selectedBrushEffect == .cleanUp,
                   let activeStroke = store.recipe.strokes.last, activeStroke.effect == .cleanUp, !activeStroke.points.isEmpty {
                    Path { path in
                        for (idx, pt) in activeStroke.points.enumerated() {
                            let p = CGPoint(x: offX + pt.x * w, y: offY + pt.y * h)
                            if idx == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                    }
                    .stroke(Color.purple.opacity(0.55), style: StrokeStyle(lineWidth: diameter, lineCap: .round, lineJoin: .round))
                    .allowsHitTesting(false)
                }
                if let pt = hoverLocation {
                    ZStack {
                        if store.activeBrushTool == 4 {
                            let isNeg = NSEvent.modifierFlags.contains(.option)
                            Circle().stroke(Color.black.opacity(0.75), lineWidth: 3).frame(width: 22, height: 22)
                            Circle().stroke(isNeg ? Color.red : Color.orange, lineWidth: 1.8).frame(width: 20, height: 20)
                            Text(isNeg ? "−" : "+")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                                .shadow(color: .black, radius: 2)
                        } else {
                            Circle().stroke(Color.black.opacity(0.65), lineWidth: 3).frame(width: diameter + 2, height: diameter + 2)
                            Circle().stroke(store.selectedBrushEffect == .burn && store.activeBrushTool == 2 ? Color.cyan : Color.orange, lineWidth: 1.6).frame(width: diameter, height: diameter)
                            if store.activeBrushTool == 2 {
                                Text(store.selectedBrushEffect == .dodge ? "+" : (store.selectedBrushEffect == .burn ? "−" : "•"))
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.white)
                                    .shadow(color: .black, radius: 2)
                            }
                        }
                    }
                    .position(pt)
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

/// Non-interactive red mask overlay shown whenever Show Red Mask (M / Layers) is active.
struct RedMaskOverlayView: View {
    @ObservedObject var store: LibraryStore

    var body: some View {
        if let maskOv = store.gcObjectMaskOverlay {
            GeometryReader { geo in
                let gw = max(1, geo.size.width), gh = max(1, geo.size.height)
                let imgSize = store.proxyCIImage?.extent.size ?? store.originalImage?.size ?? store.previewImage?.size ?? CGSize(width: gw, height: gh)
                let sc = min(gw / max(1, imgSize.width), gh / max(1, imgSize.height))
                let w = max(1, imgSize.width * sc), h = max(1, imgSize.height * sc)
                let offX = (gw - w) * 0.5, offY = (gh - h) * 0.5
                Image(nsImage: maskOv)
                    .resizable()
                    .frame(width: w, height: h)
                    .position(x: offX + w * 0.5, y: offY + h * 0.5)
            }
            .allowsHitTesting(false)
        }
    }
}

private final class DisplayNameCache: @unchecked Sendable {
    static let shared = DisplayNameCache()
    private let lock = NSLock()
    private var map: [String: String] = [:]
    func get(_ id: String) -> String? { lock.withLock { map[id] } }
    func set(_ id: String, _ name: String) { lock.withLock { map[id] = name } }
    func missingIDs(in list: [PHAsset]) -> [PHAsset] {
        lock.withLock { list.filter { map[$0.localIdentifier] == nil } }
    }
}

extension LibraryStore {
    func prefetchRealFilenames(for list: [PHAsset], loadToken: UUID) {
        let missing = DisplayNameCache.shared.missingIDs(in: list)
        guard !missing.isEmpty else { return }
        Task.detached(priority: .utility) { [weak self] in
            var resolved: [(String, String)] = []
            resolved.reserveCapacity(missing.count)
            for asset in missing {
                if Task.isCancelled { return }
                let id = asset.localIdentifier
                if let saved = UserDefaults.standard.string(forKey: "ApertureCustomName_" + id), !saved.isEmpty {
                    resolved.append((id, saved))
                } else if let orig = (asset.value(forKey: "filename") as? String), !orig.isEmpty {
                    resolved.append((id, orig))
                }
            }
            guard !resolved.isEmpty else { return }
            for (id, name) in resolved {
                DisplayNameCache.shared.set(id, name)
            }
            await MainActor.run {
                // A filename prefetch from an album the user already left must not trigger
                // a full SwiftUI invalidation of the new album's view.
                guard let self, !Task.isCancelled, self.assetsLoadToken == loadToken else { return }
                self.objectWillChange.send()
            }
        }
    }

    func customDisplayName(for asset: PHAsset) -> String {
        let id = asset.localIdentifier
        if let cached = DisplayNameCache.shared.get(id) {
            return cached
        }
        if let saved = UserDefaults.standard.string(forKey: "ApertureCustomName_" + id), !saved.isEmpty {
            DisplayNameCache.shared.set(id, saved)
            return saved
        }
        DisplayNameCache.shared.set(id, "…")
        return "…"
    }

    func renameSelectedAssets(baseName: String, startNumber: Int = 1) {
        let trimmed = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targets = isAllSelected ? assets : assets.filter { selectedAssetIDs.contains($0.localIdentifier) }
        let list = targets.isEmpty ? (selectedAsset.map { [$0] } ?? []) : targets
        guard !list.isEmpty else { return }

        var names: [(id: String, name: String)] = []
        names.reserveCapacity(list.count)
        for (idx, asset) in list.enumerated() {
            let finalName: String
            if list.count == 1 {
                finalName = trimmed
            } else {
                finalName = String(format: "%@_%03d", trimmed, startNumber + idx)
            }
            names.append((asset.localIdentifier, finalName))
            DisplayNameCache.shared.set(asset.localIdentifier, finalName)
            if asset.localIdentifier == selectedAsset?.localIdentifier {
                exifInfo.fileName = finalName
            }
        }
        // 50k UserDefaults writes used to block the main thread (plus a full plist flush).
        Task.detached(priority: .utility) {
            for pair in names {
                UserDefaults.standard.set(pair.name, forKey: "ApertureCustomName_" + pair.id)
            }
        }
        objectWillChange.send()
        statusText = list.count == 1 ? "Renamed photo to '\(trimmed)'" : "Batch renamed \(list.count) photos (\(trimmed)_001...)"
    }
}

struct LiveHistogramCard: View {
    @ObservedObject var store: LibraryStore
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label("HISTOGRAM", systemImage: "chart.bar.xaxis").font(.caption2.bold()).foregroundColor(.orange)
                Spacer()
                Text(store.exifInfo.dimensions).font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.65))
                if let hist = store.histogramImage {
                    Image(nsImage: hist).resizable().interpolation(.high).scaledToFill().frame(height: 68).clipped()
                }
            }
            .frame(height: 68).clipShape(RoundedRectangle(cornerRadius: 6))
            .onAppear { store.histogramPanelVisible = true; store.requestHistogramRefresh() }
            .onDisappear { store.histogramPanelVisible = false }
        }
        .padding(8).background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct InteractiveToneCurveView: View {
    @ObservedObject var store: LibraryStore
    @State private var activeHandle: Int? = nil
    private var pts: [CGPoint] {
        [CGPoint(x: 0.0, y: 0.0), CGPoint(x: 0.25, y: store.recipe.curveShadows), CGPoint(x: 0.50, y: store.recipe.curveMidtones), CGPoint(x: 0.75, y: store.recipe.curveHighlights), CGPoint(x: 1.0, y: 1.0)]
    }
    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Button("Linear") { store.recipe.curveShadows = 0.25; store.recipe.curveMidtones = 0.50; store.recipe.curveHighlights = 0.75; store.renderPreview() }.buttonStyle(.bordered).controlSize(.mini)
                Button("S-Curve") { store.recipe.curveShadows = 0.20; store.recipe.curveMidtones = 0.50; store.recipe.curveHighlights = 0.80; store.renderPreview() }.buttonStyle(.bordered).controlSize(.mini)
                Button("Punch") { store.recipe.curveShadows = 0.17; store.recipe.curveMidtones = 0.52; store.recipe.curveHighlights = 0.83; store.renderPreview() }.buttonStyle(.bordered).controlSize(.mini)
            }
            GeometryReader { geo in
                let w = geo.size.width, h = geo.size.height
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.75))
                    if let hist = store.histogramImage {
                        Image(nsImage: hist).resizable().scaledToFill().frame(width: w, height: h).clipped().opacity(0.32)
                    }
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: 0))
                    }.stroke(Color.white.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    Path { p in
                        let c = pts.map { CGPoint(x: $0.x * w, y: (1.0 - $0.y) * h) }
                        p.move(to: c[0])
                        for i in 0..<(c.count - 1) {
                            let mid = CGPoint(x: (c[i].x + c[i + 1].x) * 0.5, y: (c[i].y + c[i + 1].y) * 0.5)
                            p.addQuadCurve(to: mid, control: c[i])
                        }
                        if let last = c.last { p.addLine(to: last) }
                    }.stroke(Color.orange, lineWidth: 2)
                    ForEach(1..<4, id: \.self) { idx in
                        let pt = pts[idx]
                        Circle()
                            .fill(activeHandle == idx ? Color.orange : Color.white)
                            .frame(width: 11, height: 11)
                            .position(x: pt.x * w, y: (1.0 - pt.y) * h)
                            .gesture(DragGesture(minimumDistance: 0)
                                .onChanged { v in
                                    activeHandle = idx
                                    let ny = max(0.05, min(0.95, 1.0 - (v.location.y / max(1, h))))
                                    if idx == 1 { store.recipe.curveShadows = ny }
                                    else if idx == 2 { store.recipe.curveMidtones = ny }
                                    else { store.recipe.curveHighlights = ny }
                                    store.renderPreview(isInteractive: true)
                                }
                                .onEnded { _ in activeHandle = nil; store.renderPreview() }
                            )
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 6))
            }.frame(height: 150)
        }
    }
}


extension LibraryStore {
    func autoStackSimilarWithML() {
        let pool = assets.filter { selectedAssetIDs.count >= 2 ? selectedAssetIDs.contains($0.localIdentifier) : true }
        guard pool.count >= 2 else { statusText = "Need at least 2 photos to ML auto-stack"; return }
        statusText = "Analyzing \(pool.count) photos with Apple Vision ML..."

        Task.detached(priority: .userInitiated) {
            let opts = PHImageRequestOptions()
            opts.isSynchronous = true
            opts.deliveryMode = .fastFormat
            opts.resizeMode = .fast
            opts.isNetworkAccessAllowed = false

            var prints: [(id: String, fp: VNFeaturePrintObservation, score: Float)] = []
            let mgr = PHImageManager.default()

            for asset in pool.prefix(250) {
                var obs: VNFeaturePrintObservation?
                mgr.requestImage(for: asset, targetSize: CGSize(width: 299, height: 299), contentMode: .aspectFit, options: opts) { img, _ in
                    guard let cg = img?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                    let req = VNGenerateImageFeaturePrintRequest()
                    let handler = VNImageRequestHandler(cgImage: cg, options: [:])
                    try? handler.perform([req])
                    obs = req.results?.first as? VNFeaturePrintObservation
                }
                if let fp = obs {
                    let qScore = (asset.isFavorite ? 100.0 : 0.0) + Float(asset.pixelWidth * asset.pixelHeight) / 1_000_000.0
                    prints.append((asset.localIdentifier, fp, qScore))
                }
            }

            var used = Set<String>()
            var newGroups: [[String]] = []
            for i in 0..<prints.count {
                let a = prints[i]
                if used.contains(a.id) { continue }
                var group: [(id: String, score: Float)] = [(a.id, a.score)]
                used.insert(a.id)
                for j in (i + 1)..<prints.count {
                    let b = prints[j]
                    if used.contains(b.id) { continue }
                    var dist: Float = 999
                    try? a.fp.computeDistance(&dist, to: b.fp)
                    if dist < 0.52 {
                        group.append((b.id, b.score))
                        used.insert(b.id)
                    }
                }
                if group.count >= 2 {
                    let sorted = group.sorted { $0.score > $1.score }.map(\.id)
                    newGroups.append(sorted)
                }
            }

            let finalGroups = newGroups
            await MainActor.run {
                guard !finalGroups.isEmpty else {
                    self.statusText = "No visually similar burst/duplicate groups found"
                    return
                }
                var stacks = self.photoStacks
                for g in finalGroups {
                    let setG = Set(g)
                    for idx in stacks.indices { stacks[idx].memberIDs.removeAll { setG.contains($0) } }
                    stacks.removeAll { $0.memberIDs.count < 2 }
                    if let pick = g.first {
                        stacks.append(PhotoStack(pickID: pick, memberIDs: g, isCollapsed: true))
                    }
                }
                self.savePhotoStacks(stacks)
                self.statusText = "ML Auto-Stacked \(finalGroups.count) similar group(s) — best shot picked!"
            }
        }
    }

    func smartAutoCropWithSaliency() {
        guard selectedAsset != nil else { return }
        statusText = "Detecting main subject with Vision Saliency..."
        if proxyCIImage == nil, let img = previewImage ?? originalImage, let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            proxyCIImage = CIImage(cgImage: cg)
        }
        guard let base = proxyCIImage else { return }

        Task.detached(priority: .userInitiated) {
            let ext = base.extent
            guard ext.width.isFinite, ext.height.isFinite, !ext.isEmpty else { return }
            let norm = base.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
            guard let cg = self.ciContext.createCGImage(norm, from: norm.extent) else { return }

            let req = VNGenerateAttentionBasedSaliencyImageRequest()
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            try? handler.perform([req])

            guard let sal = req.results?.first, let obj = sal.salientObjects?.first else {
                await MainActor.run { self.statusText = "No dominant subject detected for auto-crop" }
                return
            }

            let box = obj.boundingBox
            let padW = max(box.width * 1.45, 0.45)
            let padH = max(box.height * 1.45, 0.45)
            let side = min(1.0, max(padW, padH))
            let cx = box.midX
            let cy = 1.0 - box.midY
            let cw = min(1.0, max(0.35, side))
            let ch = min(1.0, max(0.35, side))
            let x0 = max(0.0, min(1.0 - cw, cx - cw * 0.5))
            let y0 = max(0.0, min(1.0 - ch, cy - ch * 0.5))

            await MainActor.run {
                self.recipe.cropZoom = 1.0
                self.recipe.cropX = x0; self.recipe.cropY = y0
                self.recipe.cropW = cw; self.recipe.cropH = ch
                self.recipe.gc.geometry.crop = nil
                self.renderPreview()
                self.statusText = "Smart Saliency Auto-Crop applied"
            }
        }
    }
}
