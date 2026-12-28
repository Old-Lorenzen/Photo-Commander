import CoreLocation
import ImageIO
import SwiftUI
import Photos
import MapKit

final class GridThumbCache {
    static let shared: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 1500
        c.totalCostLimit = 350 * 1024 * 1024
        return c
    }()
    static let imageManager = PHCachingImageManager()
    static func thumbRequestOptions() -> PHImageRequestOptions {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .exact
        o.isNetworkAccessAllowed = true
        return o
    }
}

struct ThumbnailView: View, Equatable {
    let asset: PHAsset
    @State private var img: NSImage?
    @State private var reqID: PHImageRequestID = PHInvalidImageRequestID
    static func == (lhs: ThumbnailView, rhs: ThumbnailView) -> Bool {
        lhs.asset.localIdentifier == rhs.asset.localIdentifier
    }
    var body: some View {
        ZStack {
            Color.clear
            if let img {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFit()
                    .cornerRadius(5)
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.black.opacity(0.35), lineWidth: 0.5))
            }
            if asset.mediaType == .video {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        HStack(spacing: 3) {
                            Image(systemName: "video.fill").font(.system(size: 8))
                            Text(String(format: "%d:%02d", Int(asset.duration) / 60, Int(asset.duration) % 60))
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(Color.black.opacity(0.68))
                        .cornerRadius(4)
                        .padding(4)
                    }
                }
            }
        }
        // The grid cells can be up to 260 pt wide on a 2x display, but the photo was always
        // requested at 220 px and `resizeMode = .fast` (nearest-ish scaling). The grid therefore
        // looked soft until the photo was opened, where the full-size preview replaced it.
        .frame(maxWidth: .infinity)
        .onAppear {
            let id = asset.localIdentifier
            if reqID != PHInvalidImageRequestID {
                GridThumbCache.imageManager.cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }
            self.img = nil
            if let edited = LibraryStore.shared?.editedThumbnails[id] { self.img = edited; return }
            let key = id as NSString
            if let cached = GridThumbCache.shared.object(forKey: key) { self.img = cached; return }
            let dURL = GridThumbCache.diskURL(id)
            DispatchQueue.global(qos: .userInitiated).async {
                // The reader used to require 480 px while the writer stored whatever PhotoKit
                // returned (260 px), so every disk hit was rejected and the grid re-decoded every
                // cell on every scroll. One constant now governs both sides.
                if let diskImg = NSImage(contentsOf: dURL), max(diskImg.size.width, diskImg.size.height) >= GridThumbCache.minPixels {
                    GridThumbCache.shared.setObject(diskImg, forKey: key)
                    DispatchQueue.main.async { self.img = diskImg }
                    return
                }
                DispatchQueue.main.async {
                    let opts = GridThumbCache.thumbRequestOptions()
                    // Ask for a retina-sharp thumbnail for the largest grid cell (260 pt).
                    let px: CGFloat = GridThumbCache.requestPixels
                    reqID = GridThumbCache.imageManager.requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts) { im, info in
                        guard let im, self.asset.localIdentifier == id else { return }
                        let isDegraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                        // Show the degraded pass immediately, but never let it replace a sharper
                        // image or be cached as the final one.
                        if isDegraded {
                            if self.img == nil { self.img = im }
                            return
                        }
                        GridThumbCache.shared.setObject(im, forKey: key)
                        self.img = im
                        // Only encode and write when the file is missing or too small. Writing
                        // unconditionally meant every scroll back over a cell paid a JPEG encode
                        // and a disk write for a file that was already correct.
                        if !GridThumbCache.hasValidFile(dURL) {
                            DispatchQueue.global(qos: .utility).async {
                                if let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                   let buf = CFDataCreateMutable(nil, 0),
                                   let dst = CGImageDestinationCreateWithData(buf, "public.jpeg" as CFString, 1, nil) {
                                    CGImageDestinationAddImage(dst, cg, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
                                    if CGImageDestinationFinalize(dst) { try? (buf as Data).write(to: dURL, options: .atomic) }
                                }
                            }
                        }
                    }
                }
            }
        }
        .onDisappear {
            if reqID != PHInvalidImageRequestID {
                GridThumbCache.imageManager.cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("RefreshAssetThumb"))) { note in
            guard let targetID = note.object as? String, targetID == asset.localIdentifier else { return }
            let key = targetID as NSString
            // The cached library thumbnail does not know about a rotate/crop, so drop it and ask
            // Photos again; otherwise the cell showed the OLD orientation while the editor showed
            // the new one, which reads as "rotation did nothing".
            // Prefer an in-memory edited thumbnail before touching disk or evicting cache.
            if let edited = LibraryStore.shared?.editedThumbnails[targetID] {
                GridThumbCache.shared.setObject(edited, forKey: key)
                self.img = edited
            } else {
                GridThumbCache.shared.removeObject(forKey: key)
                try? FileManager.default.removeItem(at: GridThumbCache.diskURL(targetID))
                if let fresh = GridThumbCache.shared.object(forKey: key) {
                    self.img = fresh
                } else {
                self.img = nil
                let opts = PHImageRequestOptions()
                opts.deliveryMode = .highQualityFormat
                opts.resizeMode = .exact
                opts.isNetworkAccessAllowed = true
                let px = GridThumbCache.requestPixels; PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts) { im, _ in
                    if let im {
                        GridThumbCache.shared.setObject(im, forKey: key)
                        self.img = im
                    }
                }
                }
            }
        }
    }
}

struct AlbumCoverThumbView: View {
    let collectionID: String
    let fallbackIcon: String
    @State private var thumb: NSImage?
    var body: some View {
        Group {
            if let thumb {
                Image(nsImage: thumb).resizable().scaledToFill()
                    .frame(width: 22, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.18), lineWidth: 0.6))
            } else {
                Image(systemName: fallbackIcon).font(.system(size: 13)).foregroundColor(.secondary).frame(width: 22, height: 22)
            }
        }
        .onAppear {
            let key = ("ALBUM_COVER_" + collectionID) as NSString
            if let cached = GridThumbCache.shared.object(forKey: key) { self.thumb = cached; return }
            guard !collectionID.hasPrefix("SMART_"), collectionID != "ALL_PHOTOS", collectionID != "RECENTLY_DELETED" else { return }
            if let col = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [collectionID], options: nil).firstObject {
                let opts = PHFetchOptions(); opts.fetchLimit = 1; opts.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
                if let asset = PHAsset.fetchAssets(in: col, options: opts).firstObject {
                    let iopts = PHImageRequestOptions(); iopts.deliveryMode = .opportunistic; iopts.isNetworkAccessAllowed = true
                    PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 64, height: 64), contentMode: .aspectFill, options: iopts) { im, _ in
                        if let im { GridThumbCache.shared.setObject(im, forKey: key); self.thumb = im }
                    }
                }
            }
        }
    }
}

struct ApplePhotosGraySlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var format: String = "%.2f"
    var onInteractive: (() -> Void)? = nil
    let onCommit: () -> Void

    @State private var dragValue: Double? = nil
    @State private var lastPushTime: CFTimeInterval = 0
    @State private var lastDragX: CGFloat? = nil
    @AppStorage("pcAdjustmentFontSize") private var adjFontSize: Double = 10
    @State private var finePrefix: String = ""
    @State private var isHovered: Bool = false
    @State private var flagsMonitor: Any? = nil

    private var activeValue: Double { dragValue ?? value }
    private var isModified: Bool { abs(activeValue - defaultValue) > 0.004 }
    private var normalized: Double {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? max(0, min(1, (activeValue - range.lowerBound) / span)) : 0
    }
    private var defaultNormalized: Double {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? max(0, min(1, (defaultValue - range.lowerBound) / span)) : 0.5
    }
    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width), h: CGFloat = 26, padX: CGFloat = 8
            let trackW = max(1, w - padX * 2)
            let thumbX = padX + CGFloat(normalized) * trackW
            let defX = padX + CGFloat(defaultNormalized) * trackW
            let showTicks = !finePrefix.isEmpty
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.175)).frame(height: h)
                if showTicks {
                    Canvas { ctx, sz in
                        let step: CGFloat = 4.0
                        var x: CGFloat = 4.0; var i = 0
                        while x < sz.width - 4.0 {
                            let th: CGFloat = (i % 5 == 0) ? 6.5 : 3.5
                            ctx.fill(Path(CGRect(x: x, y: 1, width: 1, height: th)), with: .color(.white.opacity(i % 5 == 0 ? 0.55 : 0.28)))
                            x += step; i += 1
                        }
                    }.frame(height: h).allowsHitTesting(false)
                }
                if abs(thumbX - defX) > 0.5 {
                    Rectangle().fill(Color.orange.opacity(0.32))
                        .frame(width: abs(thumbX - defX), height: h).offset(x: min(defX, thumbX))
                }
                Rectangle().fill(Color.white.opacity(0.28)).frame(width: 1, height: 10).offset(x: defX)
                RoundedRectangle(cornerRadius: 1.5).fill(isModified ? Color.orange : Color(white: 0.72))
                    .frame(width: 2.5, height: 18).offset(x: thumbX - 1.25)
                HStack(spacing: 4) {
                    Text(title).font(.system(size: CGFloat(adjFontSize), weight: .medium))
                        .foregroundColor(isModified ? .white : Color(white: 0.84)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(formattedValue).font(.system(size: 10.5, weight: .medium, design: .monospaced)).monospacedDigit()
                        .foregroundColor(isModified ? .orange : Color(white: 0.72)).lineLimit(1).frame(width: 66, alignment: .trailing)
                }.padding(.horizontal, padX).frame(width: w, height: h)
            }
            .frame(width: w, height: h)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(showTicks ? Color.orange.opacity(0.55) : Color.white.opacity(0.08), lineWidth: 1))
            .contentShape(Rectangle())
            .onHover { inside in
                isHovered = inside
                if inside {
                    let f = NSEvent.modifierFlags
                    finePrefix = f.contains(.command) ? "⌘ " : (f.contains(.option) ? "⌥ " : "")
                } else if dragValue == nil {
                    finePrefix = ""
                }
            }
            .coordinateSpace(name: "sliderTrack")
            .simultaneousGesture(TapGesture(count: 2).onEnded { dragValue = nil; value = defaultValue; onCommit() })
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("sliderTrack")).onChanged { g in
                LibraryStore.shared?.isDraggingAdjustment = true
                let cmd = NSEvent.modifierFlags.contains(.command), opt = cmd || NSEvent.modifierFlags.contains(.option)
                finePrefix = cmd ? "⌘ " : (opt ? "⌥ " : "")
                let span = range.upperBound - range.lowerBound
                let raw = (opt && lastDragX != nil && dragValue != nil)
                    ? max(range.lowerBound, min(range.upperBound, dragValue! + (Double(g.location.x - lastDragX!) / Double(trackW)) * span * 0.2))
                    : range.lowerBound + Double(max(0, min(1, (g.location.x - padX) / trackW))) * span
                lastDragX = g.location.x
                let snapped = abs(raw - defaultValue) < span * (opt ? 0.002 : 0.015) ? defaultValue : raw
                if snapped == defaultValue && dragValue != defaultValue { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
                dragValue = snapped
                // Advance the clock whether or not this event pushes. Before this, a render slower
                // than the interval left lastPushTime stale, so the next mouse event always passed
                // the gate — the "throttle" became a flood exactly when rendering was slow.
                let now = CACurrentMediaTime()
                if now - lastPushTime >= 0.011, abs(snapped - value) > 0.0001 {
                    lastPushTime = now; value = snapped; if let onInteractive { onInteractive() } else { onCommit() }
                }
            }.onEnded { _ in LibraryStore.shared?.isDraggingAdjustment = false; if let fv = dragValue { value = fv; dragValue = nil }; lastDragX = nil; if !isHovered { finePrefix = "" }; onCommit() })
            .overlay(SliderScrollWheelCatcher(onScroll: { dy, _ in
                let span = range.upperBound - range.lowerBound
                let next = max(range.lowerBound, min(range.upperBound, value + Double(dy) * span * 0.0015))
                let snapped = abs(next - defaultValue) < span * 0.004 ? defaultValue : next
                if snapped == defaultValue && value != defaultValue { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
                let now = CACurrentMediaTime()
                guard now - lastPushTime >= 0.011 else { return }
                lastPushTime = now
                value = snapped; if let onInteractive { onInteractive() } else { onCommit() }
            }, onCommit: { onCommit() }))
        }.frame(height: 26)
    }

    private var formattedValue: String {
        let p = finePrefix
        if range.upperBound >= 2000 { return p + String(format: "%.0fK", activeValue) }
        if title.contains("Straighten") { return p + String(format: "%.1f°", activeValue) }
        if title.contains("Exposure") {
            return abs(activeValue) < 0.01 ? p + "0.00 EV" : p + String(format: "%+.2f EV", activeValue)
        }
        let span = range.upperBound - range.lowerBound
        let pct = span > 0 ? (activeValue - range.lowerBound) / span : 0
        let defPct = span > 0 ? (defaultValue - range.lowerBound) / span : 0
        let dVal = (defaultValue == 0 && range.lowerBound < 0) ? (pct * 200.0 - 100.0) : (pct * 100.0)
        let dDef = (defaultValue == 0 && range.lowerBound < 0) ? 0.0 : (defPct * 100.0)
        if abs(dVal - dDef) <= (!finePrefix.isEmpty ? 0.02 : 0.4) { return p + String(format: "%.2f", dDef) }
        let st = String(format: "%.2f", dVal)
        return (dDef == 0 && dVal > 0 && !st.hasPrefix("+")) ? p + "+" + st : p + st
    }
}

struct ApplePhotosFilmstripScrubber: View {
    let image: NSImage?
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    let mode: Int
    let onInteractive: () -> Void
    let onCommit: () -> Void

    private var normalized: Double {
        let span = range.upperBound - range.lowerBound
        return span > 0 ? max(0, min(1, (value - range.lowerBound) / span)) : 0.5
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h: CGFloat = 32
            let thumbX = CGFloat(normalized) * (w - 4) + 2

            ZStack(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(0...7, id: \.self) { i in
                        let t = Double(i) / 7.0
                        Group {
                            if let img = image {
                                Image(nsImage: img).resizable().scaledToFill()
                            } else {
                                Color(white: 0.25)
                            }
                        }
                        .frame(width: w / 8.0, height: h).clipped()
                        .brightness(mode == 0 ? (t - 0.5) * 0.45 : 0)
                        .saturation(mode == 2 ? 0.0 : (mode == 1 ? 0.2 + t * 1.8 : 1.0))
                        .contrast(mode == 2 ? 0.8 + t * 0.6 : 1.0)
                    }
                }.cornerRadius(4)
                Rectangle().fill(Color.white).frame(width: 2, height: h + 4).shadow(color: .black, radius: 1).position(x: thumbX, y: h * 0.5)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                LibraryStore.shared?.isDraggingAdjustment = true
                let pct = max(0, min(1, g.location.x / w))
                let span = range.upperBound - range.lowerBound
                let raw = range.lowerBound + Double(pct) * span
                value = abs(raw - defaultValue) < span * 0.02 ? defaultValue : raw
                onInteractive()
            }.onEnded { _ in LibraryStore.shared?.isDraggingAdjustment = false; onCommit() })
            .onTapGesture(count: 2) { value = defaultValue; onCommit() }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .frame(height: 32)
        .clipped()
    }
}

struct ApplePhotosSection<Content: View>: View {
    let title: String
    let systemImage: String
    let isActive: Bool
    @Binding var isExpanded: Bool
    var onToggleExpand: (() -> Void)? = nil
    var onReset: (() -> Void)? = nil
    var onAuto: (() -> Void)? = nil
    var onToggleActive: (() -> Void)? = nil
    @AppStorage("pcAdjustmentFontSize") private var adjFontSize: Double = 10
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: { withAnimation(.easeInOut(duration: 0.15)) { if let onToggleExpand { onToggleExpand() } else { isExpanded.toggle() } } }) {
                    HStack(spacing: 6) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white.opacity(0.45)).frame(width: 9)
                        Text(title.uppercased()).font(.system(size: CGFloat(adjFontSize), weight: .bold)).tracking(0.6).foregroundColor(isActive ? .white : .white.opacity(0.82)).lineLimit(1)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)

                if let onAuto {
                    Button(action: onAuto) {
                        Text("AUTO").font(.system(size: 8, weight: .bold)).foregroundColor(.orange)
                            .padding(.vertical, 1.5).padding(.horizontal, 5)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.orange.opacity(0.14)))
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.orange.opacity(0.45), lineWidth: 0.7))
                    }.buttonStyle(.plain)
                }
                if let onReset {
                    Button(action: onReset) {
                        Image(systemName: "arrow.uturn.backward").font(.system(size: 10, weight: .semibold)).foregroundColor(isActive ? .white.opacity(0.85) : .white.opacity(0.28))
                    }.buttonStyle(.plain).disabled(!isActive)
                }
                Button(action: { onToggleActive?() }) {
                    Circle().fill(isActive ? Color.orange : Color.white.opacity(0.18)).frame(width: 7, height: 7).padding(4).contentShape(Rectangle())
                }.buttonStyle(.plain)

                Menu {
                    if let onToggleActive { Button(isActive ? "Bypass Tool" : "Enable Tool") { onToggleActive() } }
                    if let onReset { Button("Reset \(title)") { onReset() } }
                    Divider()
                    Button(isExpanded ? "Collapse" : "Expand") { withAnimation(.easeInOut(duration: 0.15)) { if let onToggleExpand { onToggleExpand() } else { isExpanded.toggle() } } }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 10, weight: .bold)).foregroundColor(.white.opacity(0.55)).frame(width: 16, height: 16)
                }.menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.horizontal, 8).padding(.vertical, 6).background(Color(white: 0.165))

            if isExpanded {
                VStack(alignment: .leading, spacing: 6) { content() }
                    .padding(.horizontal, 9).padding(.vertical, 8).background(Color(white: 0.135))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.white.opacity(0.09), lineWidth: 1))
        .padding(.vertical, 2)
    
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SetAllInspectorSections"))) { note in
            if let open = note.object as? Bool {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded = open }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SoloInspectorSection"))) { note in
            if let activeTitle = note.object as? String, activeTitle != title, isExpanded {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded = false }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("CollapseAllExcept"))) { note in
            // Belt and braces: the card that is opening says "collapse everything except me", so a
            // missed announcement cannot leave two panels open side by side.
            if let keep = note.object as? String, keep != title, isExpanded {
                withAnimation(.easeInOut(duration: 0.16)) { isExpanded = false }
            }
        }
        .onChange(of: isExpanded) { _, nowOpen in
            if nowOpen && UserDefaults.standard.bool(forKey: "adjustmentsSoloMode") {
                NotificationCenter.default.post(name: NSNotification.Name("CollapseAllExcept"), object: title)
                NotificationCenter.default.post(name: NSNotification.Name("SoloInspectorSection"), object: title)
            }
        }
        .contextMenu {
            Button("Expand all adjustments") {
                UserDefaults.standard.set(false, forKey: "adjustmentsSoloMode")
                NotificationCenter.default.post(name: NSNotification.Name("SetAllInspectorSections"), object: true)
            }
            Button("Collapse All Adjustments") {
                NotificationCenter.default.post(name: NSNotification.Name("SetAllInspectorSections"), object: false)
            }
            Divider()
            Button(UserDefaults.standard.bool(forKey: "adjustmentsSoloMode") ? "Solo Mode ✓" : "Solo Mode") {
                let next = !UserDefaults.standard.bool(forKey: "adjustmentsSoloMode")
                UserDefaults.standard.set(next, forKey: "adjustmentsSoloMode")
                if next {
                    NotificationCenter.default.post(name: NSNotification.Name("SoloInspectorSection"), object: title)
                }
            }
        }
    }
}

struct MetadataInspectorView: View {
    @ObservedObject var store: LibraryStore
    var onJumpToMap: (() -> Void)? = nil
    @State private var placeLabel: String = ""
    @State private var newKeyword: String = ""
    private var assetID: String { store.selectedAsset?.localIdentifier ?? "" }
    private var titleBinding: Binding<String> {
        Binding(get: { store.sharedTitleForSelection().value },
                set: { store.applyTitleToSelection($0) })
    }
    private var captionBinding: Binding<String> {
        Binding(get: { store.sharedCaptionForSelection().value },
                set: { store.applyCaptionToSelection($0) })
    }
    private var savedKeywords: [String] {
        store.keywordsForSelection()
    }
    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label).font(.caption2).foregroundColor(.secondary).frame(width: 72, alignment: .leading)
            Text(value.isEmpty ? "—" : value).font(.caption).foregroundColor(.primary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                StudioEVHistogramView(store: store)
                VisualLookUpPanel(store: store)
                HStack(spacing: 8) {
                    ForEach(1...5, id: \.self) { star in
                        Button(action: { store.setRating(store.recipe.rating == star ? 0 : star) }) {
                            Image(systemName: star <= store.recipe.rating ? "star.fill" : "star").foregroundColor(star <= store.recipe.rating ? .yellow : .secondary)
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                    Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset?.isFavorite ?? false) ? "heart.fill" : "heart").foregroundColor((store.selectedAsset?.isFavorite ?? false) ? .red : .secondary) }.buttonStyle(.plain)
                    Button(action: { store.toggleReject() }) { Image(systemName: "xmark.circle.fill").foregroundColor(store.recipe.isRejected ? .red : .secondary) }.buttonStyle(.plain)
                }.padding(8).background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 6) {
                    let selCount = store.effectiveSelectedCount
                    let tMixed = store.sharedTitleForSelection().isMixed
                    let cMixed = store.sharedCaptionForSelection().isMixed
                    TextField(tMixed ? "<Multiple Titles> (type to set all \(selCount))..." : (selCount > 1 ? "Add Title to \(selCount) selected..." : "Add a Title..."), text: titleBinding)
                        .textFieldStyle(.roundedBorder).font(.caption)
                    TextField(cMixed ? "<Multiple Captions> (type to set all \(selCount))..." : (selCount > 1 ? "Add Caption to \(selCount) selected..." : "Add a Caption..."), text: captionBinding)
                        .textFieldStyle(.roundedBorder).font(.caption2)
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("APPLE PHOTOS & FILE INFO").font(.caption2.bold()).foregroundColor(.orange)
                    infoRow("Filename", store.exifInfo.fileName)
                    infoRow("Format", "\(store.exifInfo.fileFormat) • \(store.exifInfo.fileSize)")
                    infoRow("Dimensions", store.exifInfo.dimensions)
                    infoRow("Color Profile", store.exifInfo.colorProfile)
                    infoRow("Date", store.exifInfo.dateString)
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    Text("CAMERA & EXPOSURE").font(.caption2.bold()).foregroundColor(.orange)
                    infoRow("Camera", store.exifInfo.camera)
                    infoRow("Lens", store.exifInfo.lens)
                    infoRow("Exposure", store.exifInfo.settings)
                    if !store.exifInfo.exposureDetails.isEmpty { infoRow("Details", store.exifInfo.exposureDetails) }
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("KEYWORDS").font(.caption2.bold()).foregroundColor(.orange)
                        Spacer()
                        Button("Manager (⌘K)") { NotificationCenter.default.post(name: NSNotification.Name("MenuAction"), object: "keywordManager") }
                            .buttonStyle(.plain).font(.caption2).foregroundColor(.secondary)
                    }
                    TextField(store.effectiveSelectedCount > 1 ? "Tag \(store.effectiveSelectedCount) selected photos..." : "Type keyword (e.g. Lo → London)...", text: $newKeyword).textFieldStyle(.roundedBorder).font(.caption2).onSubmit {
                        let typed = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines); guard !typed.isEmpty else { return }
                        let top = store.suggestKeywords(matching: typed, excluding: savedKeywords, limit: 1).first(where: { $0.lowercased().hasPrefix(typed.lowercased()) })
                        store.addKeywordToSelection(top ?? typed)
                        newKeyword = ""
                    }
                    let kwSuggestions = store.suggestKeywords(matching: newKeyword, excluding: savedKeywords, limit: 6)
                    if !kwSuggestions.isEmpty {
                        FlowKeywordLayout(spacing: 4) {
                            ForEach(kwSuggestions, id: \.self) { sug in
                                Button(action: {
                                    store.addKeywordToSelection(sug)
                                    newKeyword = ""
                                }) {
                                    HStack(spacing: 3) { Image(systemName: "plus.circle.fill").font(.system(size: 8)); Text(sug).font(.system(size: 10, weight: .semibold)) }
                                        .padding(.horizontal, 6).padding(.vertical, 2).background(Color.orange.opacity(0.22), in: Capsule()).foregroundColor(.orange)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                    let kwSummary = store.keywordSummaryForSelection()
                    if !kwSummary.isEmpty {
                        FlowKeywordLayout(spacing: 4) {
                            ForEach(kwSummary, id: \.self) { item in
                                HStack(spacing: 3) {
                                    Button(action: {
                                        if item.isPartial { store.addKeywordToSelection(item.keyword) }
                                    }) {
                                        Text(item.isPartial ? "\(item.keyword)*" : item.keyword)
                                            .font(.system(size: 10, weight: item.isPartial ? .regular : .medium))
                                            .foregroundColor(item.isPartial ? .orange : .primary)
                                    }.buttonStyle(.plain)
                                    .help(item.isPartial ? "Applied to some selected photos — click to apply to all" : "Applied to all selected photos")
                                    Button(action: { store.removeKeywordFromSelection(item.keyword) }) { Image(systemName: "xmark").font(.system(size: 8)) }.buttonStyle(.plain)
                                }
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(item.isPartial ? Color.orange.opacity(0.12) : Color.white.opacity(0.10), in: Capsule())
                                .overlay(Capsule().stroke(item.isPartial ? Color.orange.opacity(0.45) : Color.clear, style: StrokeStyle(lineWidth: 0.8, dash: [2, 2])))
                            }
                        }
                    }
                }
                if let lat = store.exifInfo.gpsLat ?? store.selectedAsset?.location?.coordinate.latitude, let lon = store.exifInfo.gpsLon ?? store.selectedAsset?.location?.coordinate.longitude {
                    let coord = CLLocationCoordinate2D(latitude: lat, longitude: lon)
                    Divider()
                    Text("LOCATION").font(.caption2.bold()).foregroundColor(.orange)
                    if !placeLabel.isEmpty { Text(placeLabel).font(.caption.weight(.medium)) }
                    Map(initialPosition: .region(MKCoordinateRegion(center: coord, span: MKCoordinateSpan(latitudeDelta: 0.015, longitudeDelta: 0.015)))) { Marker("", coordinate: coord).tint(.orange) }.id(assetID).frame(height: 150).clipShape(RoundedRectangle(cornerRadius: 8)).overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.15), lineWidth: 1))
                    Text(String(format: "GPS: %.5f°, %.5f°", lat, lon)).font(.caption2.monospacedDigit()).foregroundColor(.secondary)
                    if let onJumpToMap { Button("Open Full Places Map", action: onJumpToMap).buttonStyle(.borderedProminent).tint(.orange).controlSize(.small) }
                }
            }.padding(12)
        }.onChange(of: assetID) { _, _ in resolvePlace() }.onAppear { resolvePlace() }
    }
    private func resolvePlace() {
        placeLabel = ""
        guard let lat = store.exifInfo.gpsLat ?? store.selectedAsset?.location?.coordinate.latitude, let lon = store.exifInfo.gpsLon ?? store.selectedAsset?.location?.coordinate.longitude else { return }
        let location = CLLocation(latitude: lat, longitude: lon)
        if #available(macOS 26.0, *) {
            Task {
                let request = MKReverseGeocodingRequest(location: location)
                do {
                    let mapItems = try await request?.mapItems ?? []
                    let item = mapItems.first
                    let rep = item?.addressRepresentations
                    let label = rep?.cityWithContext ?? item?.name ?? ""
                    let parts = label.isEmpty ? [] : [label]
                    await MainActor.run { self.placeLabel = parts.joined(separator: ", ") }
                } catch {
                    _ = error
                }
            }
        } else {
            CLGeocoder().reverseGeocodeLocation(location) { marks, _ in
                if let m = marks?.first { let parts = [m.locality, m.administrativeArea, m.country].compactMap { $0 }; DispatchQueue.main.async { self.placeLabel = parts.joined(separator: ", ") } }
            }
        }
    }
}

struct AdjustmentsVerticalScrollStabilizer: NSViewRepresentable {
    let assetID: String

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        DispatchQueue.main.async { context.coordinator.attach(to: v) }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.attach(to: nsView)
        if context.coordinator.lastAssetID != assetID {
            context.coordinator.lastAssetID = assetID
            context.coordinator.lockedY = 0
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject {
        weak var scrollView: NSScrollView?
        var lockedY: CGFloat = 0
        var lastAssetID: String = ""
        private var isRestoring = false

        func attach(to view: NSView) {
            var cur: NSView? = view
            while let p = cur?.superview {
                if let sv = p as? NSScrollView {
                    if scrollView !== sv {
                        NotificationCenter.default.removeObserver(self)
                        scrollView = sv
                        lockedY = sv.contentView.bounds.origin.y
                        sv.contentView.postsBoundsChangedNotifications = true
                        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged(_:)), name: NSView.boundsDidChangeNotification, object: sv.contentView)
                        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled(_:)), name: NSScrollView.willStartLiveScrollNotification, object: sv)
                        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled(_:)), name: NSScrollView.didLiveScrollNotification, object: sv)
                    }
                    return
                }
                cur = p
            }
        }

        @objc func userScrolled(_ note: Notification) {
            if let sv = scrollView { lockedY = sv.contentView.bounds.origin.y }
        }

        @objc func boundsChanged(_ note: Notification) {
            guard !isRestoring, let sv = scrollView else { return }
            let curY = sv.contentView.bounds.origin.y
            let evType = NSApp.currentEvent?.type
            let isUserScroll = (evType == .scrollWheel || evType == .keyDown)
            let isScrollbarDrag = (evType == .leftMouseDragged && (NSApp.currentEvent?.window?.firstResponder is NSScroller))
            if isUserScroll || isScrollbarDrag {
                lockedY = curY
                return
            }
            if abs(curY - lockedY) > 1.0 {
                let maxY = max(0, (sv.documentView?.bounds.height ?? 0) - sv.contentView.bounds.height)
                let targetY = min(maxY, max(0, lockedY))
                isRestoring = true
                sv.contentView.setBoundsOrigin(NSPoint(x: sv.contentView.bounds.origin.x, y: targetY))
                sv.reflectScrolledClipView(sv.contentView)
                isRestoring = false
            }
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}

struct AdjustmentsInspectorView: View {
    @ObservedObject var store: LibraryStore
    @State private var expandedPanels: Set<String> = ["darktable"]
    @State private var mixerBand: Int = 0
    @State private var showLensPickerSheet: Bool = false
    @State private var showPanelCustomizer: Bool = false
    @State private var draggingPanelID: String? = nil
    @AppStorage("adjustmentsSoloMode") private var soloMode: Bool = false
    @AppStorage("pcAdjustmentsPanelOrder") private var panelOrderRaw: String = ""
    @AppStorage("pcHiddenAdjustmentPanels") private var hiddenPanelsRaw: String = ""

    private static let defaultPanelOrder = ["darktable"]
    private static let panelTitles: [String: String] = [
        "darktable": "RAW Studio Engine", "aimasks": "Layers / Masks", "gcremove": "Generative Remove", "light": "Light", "wb": "White Balance",
        "detail": "Detail", "curves": "Tone Curve", "color": "Color & Tint", "mixer": "Color Editor",
        "grading": "Color Grading", "bw": "Black & White", "geometry": "Geometry", "lens": "Lens",
        "vignette": "Vignette", "grain": "Grain & Effects", "denoise": "Denoise", "sharpen": "Sharpen", "aimodels": "AI Models"
    ]
    private static let allPanels = defaultPanelOrder

    private var panelOrder: [String] {
        let stored = panelOrderRaw.split(separator: ",").map(String.init).filter { Self.defaultPanelOrder.contains($0) }
        var seen = Set<String>()
        var result = stored.filter { seen.insert($0).inserted }
        for id in Self.defaultPanelOrder where !seen.contains(id) { result.append(id); seen.insert(id) }
        return result
    }

    private var hiddenPanels: Set<String> {
        Set(hiddenPanelsRaw.split(separator: ",").map(String.init).filter { Self.defaultPanelOrder.contains($0) })
    }

    private var panelOrderBinding: Binding<[String]> {
        Binding(get: { panelOrder }, set: { setPanelOrder($0) })
    }

    private var hiddenPanelsBinding: Binding<Set<String>> {
        Binding(get: { hiddenPanels }, set: { setHiddenPanels($0) })
    }

    private func setPanelOrder(_ order: [String]) {
        panelOrderRaw = order.filter { Self.defaultPanelOrder.contains($0) }.joined(separator: ",")
    }

    private func setHiddenPanels(_ hidden: Set<String>) {
        hiddenPanelsRaw = Self.defaultPanelOrder.filter { hidden.contains($0) }.joined(separator: ",")
    }

    private func movePanels(from source: IndexSet, to destination: Int) {
        var order = panelOrder
        order.move(fromOffsets: source, toOffset: destination)
        setPanelOrder(order)
    }

    private func bindingForPanel(_ id: String) -> Binding<Bool> {
        Binding(get: { expandedPanels.contains(id) }, set: { o in
            if soloMode { expandedPanels = o ? [id] : [] } else if o { expandedPanels.insert(id) } else { expandedPanels.remove(id) }
        })
    }

    private func togglePanel(_ id: String) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if soloMode { expandedPanels = expandedPanels.contains(id) ? [] : [id] }
            else if expandedPanels.contains(id) { expandedPanels.remove(id) }
            else { expandedPanels.insert(id) }
        }
    }

    @ViewBuilder private func panelView(_ id: String) -> some View {
        switch id {
        case "darktable": DarktableEngineInspectorSection(store: store)
        default: EmptyView()
        }
    }

    private var panelCustomizerSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Customize Tool Panels").font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Reset Order") {
                    panelOrderRaw = Self.defaultPanelOrder.joined(separator: ",")
                    hiddenPanelsRaw = ""
                }.controlSize(.small)
            }
            Text("Drag to rearrange. Uncheck to hide a panel.")
                .font(.system(size: 11)).foregroundColor(.secondary)
            List {
                ForEach(panelOrder, id: \.self) { id in
                    HStack(spacing: 10) {
                        Image(systemName: "line.3.horizontal").foregroundColor(.secondary)
                        Toggle(isOn: Binding(get: { !hiddenPanels.contains(id) }, set: { show in
                            var hidden = hiddenPanels
                            if show { hidden.remove(id) } else { hidden.insert(id) }
                            setHiddenPanels(hidden)
                        })) {
                            Text(Self.panelTitles[id] ?? id).font(.system(size: 12))
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                .onMove(perform: movePanels)
            }
            .frame(minHeight: 320)
            HStack {
                Spacer()
                Button("Done") { showPanelCustomizer = false }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 420, height: 470)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Menu {
                    Button("New Filled Layer") {
                        expandedPanels.insert("aimasks")
                        store.addFilledLayer()
                    }
                    Divider()
                    Button("AI Subject Layer") {
                        expandedPanels.insert("aimasks")
                        store.addGcAIMask(kind: "subject", label: "Subject")
                    }
                    Button("AI Background Layer") {
                        expandedPanels.insert("aimasks")
                        store.addGcAIMask(kind: "background", label: "Background")
                    }
                    Button("AI Sky Layer") {
                        expandedPanels.insert("aimasks")
                        store.addGcAIMask(kind: "sky", label: "Sky")
                    }
                    Button("AI Object Layer") {
                        expandedPanels.insert("aimasks")
                        store.addGcAIMask(kind: "object", label: "Object")
                    }
                    Button("Depth Range Layer") {
                        expandedPanels.insert("aimasks")
                        store.addGcAIMask(kind: "depth", label: "Depth")
                    }
                } label: {
                    Label("Layer", systemImage: "square.3.layers.3d.top.filled")
                        .font(.system(size: 11, weight: .semibold))
                } primaryAction: {
                    expandedPanels.insert("aimasks")
                    store.addFilledLayer()
                }
                .menuStyle(.borderedButton)
                .tint(.orange)
                .controlSize(.mini)
                .help("Add Adjustment Layer (Click for Filled Layer, or open menu for AI Mask Layers)")
            }.frame(height: 28).padding(.horizontal, 10).padding(.vertical, 6)
            Divider().opacity(0.3)
            StudioEVHistogramView(store: store).frame(height: 84, alignment: .top).padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 2).clipped()
            Divider().opacity(0.3)
            ScrollViewReader { scrollProxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 6) {
                        ON1EffectsStackSection(store: store).id("on1effects")
                        DarktableEngineInspectorSection(store: store)
                            .id("darktable")
                    }.padding(.horizontal, 10).padding(.vertical, 8).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .background(AdjustmentsVerticalScrollStabilizer(assetID: store.selectedAsset?.localIdentifier ?? "").frame(width: 0, height: 0))
                }.transaction { $0.animation = nil }
                .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("PCScrollToAdjustmentPanel"))) { note in
                    if let id = note.object as? String {
                        withAnimation(.easeOut(duration: 0.18)) { scrollProxy.scrollTo(id, anchor: .top) }
                    }
                }
            }
            Divider().opacity(0.4)
            Button(action: { store.revertToOriginal() }) {
                Text("Revert to Original").font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 8).background(Color(white: 0.24), in: Capsule())
            }.buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 10)
        }.background(Color(white: 0.15)).frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        .sheet(isPresented: $showLensPickerSheet) {
            LensProfilePickerSheet(store: store, initialQuery: store.exifInfo.lens == "—" ? "" : store.exifInfo.lens, isPresented: $showLensPickerSheet)
        }
        .sheet(isPresented: $showPanelCustomizer) {
            panelCustomizerSheet
        }
    }
}

struct PhotoCommanderHUDView: View {
    @ObservedObject var store: LibraryStore
    @Binding var isPresented: Bool
    @State private var hudTab: Int = 0
    @State private var offset: CGSize = .zero
    @GestureState private var dragOffset: CGSize = .zero

    var body: some View {
        VStack(spacing: 0) {
            // Classic PhotoCommander HUD smoked-glass title bar (draggable)
            HStack(spacing: 8) {
                Button(action: { isPresented = false }) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundColor(.white.opacity(0.65))
                }.buttonStyle(.plain)
                Spacer()
                Picker("", selection: $hudTab) {
                    Text("Adjustments").tag(0)
                    Text("Metadata").tag(1)
                }.pickerStyle(.segmented).frame(width: 175).controlSize(.mini)
                Spacer()
                Image(systemName: "line.3.horizontal").font(.caption2).foregroundColor(.white.opacity(0.45))
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color.black.opacity(0.72))
            .gesture(
                DragGesture()
                    .updating($dragOffset) { v, state, _ in state = v.translation }
                    .onEnded { v in offset.width += v.translation.width; offset.height += v.translation.height }
            )

            Divider().background(Color.white.opacity(0.2))

            if hudTab == 0 {
                AdjustmentsInspectorView(store: store)
            } else {
                MetadataInspectorView(store: store)
            }
        }
        .frame(width: 285, height: 560)
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.22), lineWidth: 1))
        .shadow(color: .black.opacity(0.75), radius: 22, x: 0, y: 10)
        .offset(x: offset.width + dragOffset.width, y: offset.height + dragOffset.height)
    }
}

struct LoupeScrollCatcher: NSViewRepresentable {
    var onScroll: (CGFloat) -> Void
    func makeNSView(context: Context) -> ScrollNSView {
        let v = ScrollNSView()
        v.onScroll = onScroll
        return v
    }
    func updateNSView(_ nsView: ScrollNSView, context: Context) {
        nsView.onScroll = onScroll
    }
    final class ScrollNSView: NSView {
        var onScroll: ((CGFloat) -> Void)?
        override func scrollWheel(with event: NSEvent) {
            let d = event.isDirectionInvertedFromDevice ? -event.scrollingDeltaY : event.scrollingDeltaY
            onScroll?(d)
        }
        override func rightMouseDown(with event: NSEvent) { onScroll?(9999) }
        override func mouseDown(with event: NSEvent) { if event.modifierFlags.contains(.control) { onScroll?(9999) } else { super.mouseDown(with: event) } }
    }
}

struct PhotoCommanderLoupeOverlay: View {
    let image: NSImage
    @Binding var isPresented: Bool
    @State private var normPos: CGPoint = CGPoint(x: 0.5, y: 0.5)
    @State private var zoomPercent: CGFloat = 0.0
    @State private var isLocked: Bool = false
    @State private var loupeOffset: CGSize = .zero
    @GestureState private var dragDelta: CGSize = .zero

    private var effectiveMultiplier: CGFloat {
        1.0 + (zoomPercent / 100.0)
    }

    private func croppedPatchAndRGB(cg: CGImage, at norm: CGPoint, mult: CGFloat, diameter: CGFloat) -> (CGImage?, (Int, Int, Int)) {
        let cw = cg.width, ch = cg.height
        guard cw > 0, ch > 0 else { return (nil, (0, 0, 0)) }
        let px = max(0, min(cw - 1, Int(norm.x * CGFloat(cw))))
        let py = max(0, min(ch - 1, Int(norm.y * CGFloat(ch))))

        var rgb = (0, 0, 0)
        if let pix = cg.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)),
           let dp = pix.dataProvider, let data = dp.data, CFDataGetLength(data) >= 3, let ptr = CFDataGetBytePtr(data) {
            rgb = (Int(ptr[0]), Int(ptr[1]), Int(ptr[2]))
        }

        let srcSide = max(8, Int(round(diameter / max(0.5, mult))))
        let half = srcSide / 2
        let x0 = max(0, min(cw - srcSide, px - half))
        let y0 = max(0, min(ch - srcSide, py - half))
        let rect = CGRect(x: x0, y: y0, width: min(cw, srcSide), height: min(ch, srcSide))
        return (cg.cropping(to: rect), rgb)
    }

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width), h = max(1, geo.size.height)
            let diameter: CGFloat = 220
            let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
            let imgW = CGFloat(cg?.width ?? Int(max(1, image.size.width)))
            let imgH = CGFloat(cg?.height ?? Int(max(1, image.size.height)))
            let fitScale = min(w / max(1, imgW), h / max(1, imgH))
            let dispW = imgW * fitScale, dispH = imgH * fitScale
            let offX = (w - dispW) * 0.5, offY = (h - dispH) * 0.5
            let cx = offX + normPos.x * dispW
            let cy = offY + normPos.y * dispH
            let (patchCG, rgb) = cg != nil ? croppedPatchAndRGB(cg: cg!, at: normPos, mult: effectiveMultiplier, diameter: diameter) : (nil, (0, 0, 0))

            ZStack {
                Color.clear.contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0).onChanged { v in
                            normPos = CGPoint(
                                x: max(0, min(1, (v.location.x - offX) / max(1, dispW))),
                                y: max(0, min(1, (v.location.y - offY) / max(1, dispH)))
                            )
                        }
                    )

                if isLocked {
                    Circle().stroke(Color.orange, lineWidth: 2).frame(width: 18, height: 18)
                        .overlay(Circle().fill(Color.white).frame(width: 4, height: 4))
                        .position(x: cx, y: cy)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                            normPos = CGPoint(
                                x: max(0, min(1, (v.location.x - offX) / max(1, dispW))),
                                y: max(0, min(1, (v.location.y - offY) / max(1, dispH)))
                            )
                        })
                }

                ZStack {
                    Color.black
                    if let patch = patchCG {
                        Image(decorative: patch, scale: 1.0, orientation: .up)
                            .resizable()
                            .interpolation(zoomPercent >= 100.0 ? .none : .high)
                            .scaledToFill()
                            .frame(width: diameter, height: diameter)
                    }

                    LoupeScrollCatcher { deltaY in
                        if deltaY > 9000 { let c = Int(round(zoomPercent / 100.0)) * 100; zoomPercent = CGFloat(c >= 400 ? 0 : c + 100) } else { zoomPercent = max(0.0, min(400.0, zoomPercent + deltaY * 3.0)) }
                    }

                    Path { p in
                        p.move(to: CGPoint(x: diameter * 0.5 - 10, y: diameter * 0.5))
                        p.addLine(to: CGPoint(x: diameter * 0.5 + 10, y: diameter * 0.5))
                        p.move(to: CGPoint(x: diameter * 0.5, y: diameter * 0.5 - 10))
                        p.addLine(to: CGPoint(x: diameter * 0.5, y: diameter * 0.5 + 10))
                    }.stroke(Color.orange.opacity(0.85), lineWidth: 1)
                    .allowsHitTesting(false)

                    Circle().stroke(LinearGradient(colors: [Color(white: 0.45), Color(white: 0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 7)
                        .allowsHitTesting(false)
                    Circle().stroke(Color.orange.opacity(0.75), lineWidth: 1.2)
                        .allowsHitTesting(false)

                    VStack {
                        HStack(spacing: 6) {
                            Button(action: { isPresented = false }) {
                                Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundColor(.white.opacity(0.85))
                            }.buttonStyle(.plain)
                            Button(action: {
                                isLocked.toggle()
                                if !isLocked { loupeOffset = .zero }
                            }) {
                                Image(systemName: isLocked ? "scope" : "arrow.up.and.down.and.arrow.left.and.right")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(isLocked ? .orange : .white.opacity(0.85))
                            }.buttonStyle(.plain).help(isLocked ? "Unlock to Follow Cursor" : "Lock Target & Drag Loupe")
                        }
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .padding(.top, 10)

                        Spacer()

                        VStack(spacing: 3) {
                            Text("\(Int(round(zoomPercent)))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.black)
                                .padding(.horizontal, 8).padding(.vertical, 2)
                                .background(Color.orange, in: Capsule())
                                .onTapGesture {
                                    zoomPercent = zoomPercent < 100 ? 100 : (zoomPercent < 200 ? 200 : (zoomPercent < 400 ? 400 : 0))
                                }

                            Text("R:\(rgb.0) G:\(rgb.1) B:\(rgb.2)")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundColor(.white)
                                .padding(.horizontal, 6).padding(.vertical, 1)
                                .background(Color.black.opacity(0.75), in: Capsule())
                        }
                        .padding(.bottom, 10)
                    }
                }
                .frame(width: diameter, height: diameter)
                .clipShape(Circle())
                .contentShape(Circle())
                .shadow(color: .black.opacity(0.85), radius: 16, y: 8)
                .position(
                    x: cx + (isLocked ? loupeOffset.width + dragDelta.width : 0),
                    y: cy + (isLocked ? loupeOffset.height + dragDelta.height : 0)
                )
                .highPriorityGesture(
                    DragGesture(minimumDistance: 1)
                        .updating($dragDelta) { v, st, _ in
                            if isLocked { st = v.translation }
                        }
                        .onChanged { v in
                            if !isLocked {
                                normPos = CGPoint(
                                    x: max(0, min(1, (v.location.x - offX) / max(1, dispW))),
                                    y: max(0, min(1, (v.location.y - offY) / max(1, dispH)))
                                )
                            }
                        }
                        .onEnded { v in
                            if isLocked {
                                loupeOffset.width += v.translation.width
                                loupeOffset.height += v.translation.height
                            }
                        }
                )
            }
        }
    }
}

@inline(__always) func L(_ key: String) -> String { NSLocalizedString(key, comment: "") }

struct FlowKeywordLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? 260
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > maxW && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            rowH = max(rowH, sz.height); x += sz.width + spacing
        }
        return CGSize(width: maxW, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x + sz.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            rowH = max(rowH, sz.height); x += sz.width + spacing
        }
    }
}

extension GridThumbCache {
    /// Grid thumbnails are written and read at the same size; the two used to disagree.
    static let minPixels: CGFloat = 260
    static var requestPixels: CGFloat { max(520, 260 * (NSScreen.main?.backingScaleFactor ?? 2)) }

    /// True when the cached file exists and is big enough to be worth keeping.
    static func hasValidFile(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber, size.intValue > 4096 else { return false }
        return true
    }

    // Created once instead of on every grid cell / Library Doctor asset (50k syscalls).
    private static let thumbsDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("PhotoCommander/Thumbs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static func diskURL(_ id: String) -> URL {
        let safe = id.replacingOccurrences(of: "/", with: "_")
        let dir = Self.thumbsDir
        // Versioned: the old cache holds 220 px / .fast thumbnails, which are what made the grid
        // look blurry. Bumping the name retires them without deleting anything by hand.
        return dir.appendingPathComponent("\(safe)_v2.jpg")
    }

    static func clearDisk() {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: thumbsDir, includingPropertiesForKeys: nil) else { return }
        for f in files where f.pathExtension == "jpg" {
            try? fm.removeItem(at: f)
        }
        shared.removeAllObjects()
    }
}

private struct AdjustmentPanelDropDelegate: DropDelegate {
    let targetID: String
    @Binding var draggingID: String?
    let onMove: (String, String) -> Void
    func dropEntered(info: DropInfo) { if let s = draggingID, s != targetID { onMove(s, targetID) } }
    func performDrop(info: DropInfo) -> Bool { draggingID = nil; return true }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
}

private struct SliderScrollWheelCatcher: NSViewRepresentable {
    var onScroll: (CGFloat, Bool) -> Void
    var onCommit: () -> Void
    func makeNSView(context: Context) -> ScrollCatcherNSView {
        let v = ScrollCatcherNSView(); v.onScroll = onScroll; v.onCommit = onCommit; return v
    }
    func updateNSView(_ nsView: ScrollCatcherNSView, context: Context) { nsView.onScroll = onScroll; nsView.onCommit = onCommit }
    final class ScrollCatcherNSView: NSView {
        var onScroll: ((CGFloat, Bool) -> Void)?
        var onCommit: (() -> Void)?
        private var work: DispatchWorkItem?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func scrollWheel(with event: NSEvent) {
            guard !event.modifierFlags.intersection([.command, .option]).isEmpty else { super.scrollWheel(with: event); return }
            let dy = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
            guard abs(dy) > 0.01 else { super.scrollWheel(with: event); return }
            let scale: CGFloat = event.hasPreciseScrollingDeltas ? 0.15 : 1.0
            onScroll?(dy * scale, true)
            work?.cancel()
            let item = DispatchWorkItem { [weak self] in self?.onCommit?() }
            work = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
        }
    }
}


/// The results `performVisualLookUp` collects had no view reading them, so the feature was
/// complete but unreachable. This panel runs the lookup and lists what was recognised.
struct VisualLookUpPanel: View {
    @ObservedObject var store: LibraryStore

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("Visual Look Up", systemImage: "sparkle.magnifyingglass")
                    .font(.system(size: 10.5, weight: .semibold)).foregroundColor(.orange)
                Spacer()
                if store.isAnalyzingVisualLookUp {
                    ProgressView().controlSize(.mini)
                } else {
                    Button(action: { store.performVisualLookUp() }) {
                        Text(store.visualLookUpResults.isEmpty ? "Analyze" : "Refresh")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Color.orange.opacity(0.85), in: Capsule())
                    .foregroundColor(.black)
                    .disabled(store.selectedAsset == nil)
                }
            }
            if !store.visualLookUpResults.isEmpty {
                ForEach(store.visualLookUpResults) { r in
                    HStack(spacing: 6) {
                        Image(systemName: r.sfSymbol).font(.system(size: 10)).foregroundColor(.orange).frame(width: 14)
                        Text(r.title).font(.system(size: 10.5)).lineLimit(1)
                        Spacer()
                        Text(r.category).font(.system(size: 9)).foregroundColor(.secondary).lineLimit(1)
                        Text(String(format: "%.0f%%", r.confidence * 100))
                            .font(.system(size: 9, design: .monospaced)).foregroundColor(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.loadVisualLookUpInfo(for: r.title) }
                }
                if store.isLoadingLookUpInfo {
                    ProgressView().controlSize(.mini)
                } else if !store.selectedLookUpSummary.isEmpty {
                    Divider().opacity(0.3)
                    Text(store.selectedLookUpSummary)
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                        .lineLimit(4)
                    if let url = store.selectedLookUpURL {
                        Link("Read more on Wikipedia / Web ↗", destination: url)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(.orange)
                    }
                }
            } else if !store.isAnalyzingVisualLookUp {
                Text("Run a lookup to see what the photo shows.").font(.system(size: 10)).foregroundColor(.secondary)
            }
        }
        .padding(8)
        .background(Color(white: 0.19), in: RoundedRectangle(cornerRadius: 6))
    }
}