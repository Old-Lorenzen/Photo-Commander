import CoreLocation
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
                    let opts = PHImageRequestOptions()
                    opts.deliveryMode = .opportunistic
                    // .fast skips interpolation, which is what made the grid look blurry at any
                    // size above the old 220 px request. .exact scales properly.
                    opts.resizeMode = .exact
                    opts.isNetworkAccessAllowed = true
                    // Ask for a retina-sharp thumbnail for the largest grid cell (260 pt).
                    let px: CGFloat = GridThumbCache.requestPixels
                    reqID = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: px, height: px), contentMode: .aspectFit, options: opts) { im, info in
                        guard let im else { return }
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
                                if let tiff = im.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                                   let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) {
                                    try? jpg.write(to: dURL, options: .atomic)
                                }
                            }
                        }
                    }
                }
            }
        }
        .onDisappear {
            if reqID != PHInvalidImageRequestID {
                PHImageManager.default().cancelImageRequest(reqID)
                reqID = PHInvalidImageRequestID
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("RefreshAssetThumb"))) { note in
            guard let targetID = note.object as? String, targetID == asset.localIdentifier else { return }
            let key = targetID as NSString
            // The cached library thumbnail does not know about a rotate/crop, so drop it and ask
            // Photos again; otherwise the cell showed the OLD orientation while the editor showed
            // the new one, which reads as "rotation did nothing".
            GridThumbCache.shared.removeObject(forKey: key)
            try? FileManager.default.removeItem(at: GridThumbCache.diskURL(targetID))
            // An edited thumbnail (rotate/crop/tone) may already be in memory; show it before
            // falling back to another library request.
            if let edited = LibraryStore.shared?.editedThumbnails[targetID] {
                GridThumbCache.shared.setObject(edited, forKey: key)
                self.img = edited
            } else if let fresh = GridThumbCache.shared.object(forKey: key) {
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
            if let cached = GridThumbCache.shared.object(forKey: key) { self.thumb = cached }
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
        Binding(get: { UserDefaults.standard.string(forKey: "ApertureMetaTitle_" + assetID) ?? store.exifInfo.title },
                set: { UserDefaults.standard.set($0, forKey: "ApertureMetaTitle_" + assetID); store.exifInfo.title = $0 })
    }
    private var captionBinding: Binding<String> {
        Binding(get: { UserDefaults.standard.string(forKey: "ApertureMetaCaption_" + assetID) ?? store.exifInfo.caption },
                set: { UserDefaults.standard.set($0, forKey: "ApertureMetaCaption_" + assetID); store.exifInfo.caption = $0 })
    }
    private var savedKeywords: [String] {
        store.recipe.keywords.isEmpty ? (UserDefaults.standard.stringArray(forKey: "ApertureMetaKW_" + assetID) ?? store.exifInfo.keywords) : store.recipe.keywords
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
                    TextField("Add a Title...", text: titleBinding).textFieldStyle(.roundedBorder).font(.caption)
                    TextField("Add a Caption...", text: captionBinding).textFieldStyle(.roundedBorder).font(.caption2)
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
                    Text("KEYWORDS").font(.caption2.bold()).foregroundColor(.orange)
                    TextField("Add keyword...", text: $newKeyword).textFieldStyle(.roundedBorder).font(.caption2).onSubmit {
                        let k = newKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !k.isEmpty, !assetID.isEmpty else { return }
                        var cur = savedKeywords; if !cur.contains(k) { cur.append(k); UserDefaults.standard.set(cur, forKey: "ApertureMetaKW_" + assetID); store.exifInfo.keywords = cur; store.recipe.keywords = cur; store.saveSidecar(for: assetID) }
                        newKeyword = ""
                    }
                    if !savedKeywords.isEmpty {
                        FlowKeywordLayout(spacing: 4) {
                            ForEach(savedKeywords, id: \.self) { kw in
                                HStack(spacing: 3) {
                                    Text(kw).font(.system(size: 10))
                                    Button(action: { var cur = savedKeywords; cur.removeAll { $0 == kw }; UserDefaults.standard.set(cur, forKey: "ApertureMetaKW_" + assetID); store.exifInfo.keywords = cur; store.recipe.keywords = cur; store.saveSidecar(for: assetID) }) { Image(systemName: "xmark").font(.system(size: 8)) }.buttonStyle(.plain)
                                }.padding(.horizontal, 6).padding(.vertical, 2).background(Color.white.opacity(0.10), in: Capsule())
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
    @State private var expandedPanels: Set<String> = ["light", "wb", "detail"]
    @State private var mixerBand: Int = 0
    @State private var showLensPickerSheet: Bool = false
    @AppStorage("adjustmentsSoloMode") private var soloMode: Bool = false

    private static let allPanels = ["aimasks","gcremove","light","wb","detail","curves","color","mixer","grading","bw","geometry","lens","vignette","grain","denoise","sharpen","aimodels"]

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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Button(action: { store.toggleFavorite() }) { Image(systemName: (store.selectedAsset?.isFavorite ?? false) ? "heart.fill" : "heart").font(.system(size: 13.5)).foregroundColor((store.selectedAsset?.isFavorite ?? false) ? .red : .secondary) }.buttonStyle(.plain)
                Button(action: { store.setRating(store.recipe.rating == 5 ? 0 : 5) }) { Image(systemName: store.recipe.rating > 0 ? "star.fill" : "star").font(.system(size: 13.5)).foregroundColor(store.recipe.rating > 0 ? .yellow : .secondary) }.buttonStyle(.plain)
                Divider().frame(height: 14).opacity(0.35)
                Button(action: { soloMode = false; withAnimation { expandedPanels = Set(Self.allPanels) } }) { Image(systemName: "rectangle.expand.vertical").font(.system(size: 13)).foregroundColor(.secondary) }.buttonStyle(.plain)
                Button(action: { withAnimation { expandedPanels.removeAll() } }) { Image(systemName: "rectangle.compress.vertical").font(.system(size: 13)).foregroundColor(.secondary) }.buttonStyle(.plain)
                Button(action: { soloMode.toggle() }) { Image(systemName: soloMode ? "1.circle.fill" : "1.circle").font(.system(size: 13.5)).foregroundColor(soloMode ? .orange : .secondary) }.buttonStyle(.plain)
                Spacer(minLength: 0)
                Text("RENDER").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundColor(.orange.opacity(0.85))
            }.frame(height: 28).padding(.horizontal, 12).padding(.vertical, 6)
            Divider().opacity(0.4)
            StudioEVHistogramView(store: store).frame(height: 112, alignment: .top).padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 4).clipped()
            Divider().opacity(0.35)
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    gcAIMasksSection
                    gcGenerativeRemoveSection
                    gcLightSection
                    gcWhiteBalanceSection
                    gcDetailSection
                    gcCurvesSection
                    gcColorSection
                    gcMixerSection
                    gcGradingSection
                    gcBWSection
                    gcGeometrySection
                    gcLensSection
                    gcVignetteSection
                    gcGrainSection
                    gcDenoiseSection
                    gcSharpenSection
                    gcAIModelsSection
                }.padding(12).frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .background(AdjustmentsVerticalScrollStabilizer(assetID: store.selectedAsset?.localIdentifier ?? "").frame(width: 0, height: 0))
            }.transaction { $0.animation = nil }
            Divider().opacity(0.4)
            Button(action: { store.resetAdjustments() }) {
                Text("Reset Adjustments").font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 8).background(Color(white: 0.24), in: Capsule())
            }.buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 10)
        }.background(Color(white: 0.15)).frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        .sheet(isPresented: $showLensPickerSheet) {
            LensProfilePickerSheet(store: store, initialQuery: store.exifInfo.lens == "—" ? "" : store.exifInfo.lens, isPresented: $showLensPickerSheet)
        }
    }

    @ViewBuilder private var gcLightSection: some View {
        let active = abs(store.recipe.gc.light.exposure) > 0.004 || abs(store.recipe.gc.light.tone.contrast - 1.0) > 0.004 || abs(store.recipe.gc.light.tone.highlights) > 0.004 || abs(store.recipe.gc.light.tone.midtones) > 0.004 || abs(store.recipe.gc.light.tone.shadows) > 0.004 || abs(store.recipe.gc.light.tone.whites) > 0.004 || abs(store.recipe.gc.light.tone.blacks) > 0.004
        ApplePhotosSection(title: "Light", systemImage: "sun.max", isActive: active, isExpanded: bindingForPanel("light"), onToggleExpand: { togglePanel("light") }, onReset: { store.recipe.gc.light = RenderEdit.GcLight(); store.recipe.gc.display_curve = "channels"; store.renderPreview() }, onToggleActive: { store.recipe.gc.light.enabled.toggle(); store.renderPreview() }) {
            Picker("Curve", selection: $store.recipe.gc.display_curve) { Text("Per channel").tag("channels"); }.pickerStyle(.segmented).controlSize(.mini).onChange(of: store.recipe.gc.display_curve) { _, _ in store.renderPreview() }
            ApplePhotosGraySlider(title: "Exposure", value: $store.recipe.gc.light.exposure, range: -4...4, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Contrast", value: $store.recipe.gc.light.tone.contrast, range: 0.5...1.6, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Highlights", value: $store.recipe.gc.light.tone.highlights, range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Midtones", value: $store.recipe.gc.light.tone.midtones, range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Shadows", value: $store.recipe.gc.light.tone.shadows, range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Whites", value: $store.recipe.gc.light.tone.whites, range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Blacks", value: $store.recipe.gc.light.tone.blacks, range: -0.3...0.3, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcWhiteBalanceSection: some View {
        let isCustom = store.recipe.gc.white_balance.mode == "custom"
        let tempB = Binding<Double>(get: { store.recipe.gc.white_balance.temperature ?? (5500.0 + (store.recipe.warmth - 6500.0)) }, set: { store.recipe.gc.white_balance.mode = "custom"; store.recipe.gc.white_balance.temperature = $0; store.recipe.warmth = 6500.0 + ($0 - 5500.0); if store.recipe.gc.white_balance.tint == nil { store.recipe.gc.white_balance.tint = min(0.05, max(-0.05, store.recipe.tint / 1000.0)) } })
        let tintB = Binding<Double>(get: { (store.recipe.gc.white_balance.tint ?? (store.recipe.tint / 1000.0)) * 1000.0 }, set: { let duv = min(0.05, max(-0.05, $0 / 1000.0)); store.recipe.gc.white_balance.mode = "custom"; store.recipe.gc.white_balance.tint = duv; store.recipe.tint = duv * 1000.0; if store.recipe.gc.white_balance.temperature == nil { let curT = 5500.0 + (store.recipe.warmth - 6500.0); store.recipe.gc.white_balance.temperature = curT } })
        ApplePhotosSection(title: "White Balance", systemImage: "eyedropper.halffull", isActive: isCustom, isExpanded: bindingForPanel("wb"), onToggleExpand: { togglePanel("wb") }, onReset: { store.recipe.gc.white_balance = RenderEdit.GcWhiteBalance(); store.recipe.warmth = 6500.0; store.recipe.tint = 0.0; store.renderPreview() }, onToggleActive: { store.recipe.gc.white_balance.mode = isCustom ? "as_shot" : "custom"; if !isCustom { if store.recipe.gc.white_balance.temperature == nil { store.recipe.gc.white_balance.temperature = 5500.0; store.recipe.gc.white_balance.tint = 0.0 }; store.recipe.warmth = store.recipe.gc.white_balance.temperature ?? 5500.0; store.recipe.tint = (store.recipe.gc.white_balance.tint ?? 0.0) * 1000.0 } else { store.recipe.warmth = 6500.0; store.recipe.tint = 0.0 }; store.renderPreview() }) {
            Picker("WB", selection: $store.recipe.gc.white_balance.mode) { Text("As Shot").tag("as_shot"); Text("Custom").tag("custom") }.pickerStyle(.segmented).controlSize(.mini).onChange(of: store.recipe.gc.white_balance.mode) { _, m in if m == "custom" && store.recipe.gc.white_balance.temperature == nil { store.recipe.gc.white_balance.temperature = 5500.0; store.recipe.gc.white_balance.tint = 0.0 }; if m == "custom" { store.recipe.warmth = store.recipe.gc.white_balance.temperature ?? 5500.0; store.recipe.tint = (store.recipe.gc.white_balance.tint ?? 0.0) * 1000.0 }; store.renderPreview() }
            ApplePhotosGraySlider(title: "Temperature", value: tempB, range: 2000...12000, defaultValue: 5500, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Tint (Duv)", value: tintB, range: -50...50, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }
        @ViewBuilder private var gcDetailSection: some View {
        let d = store.recipe.gc.detail
        let active = d.enabled && (abs(d.texture) > 0.004 || abs(d.clarity) > 0.004 || abs(d.structure) > 0.004 || abs(d.dehaze) > 0.004)
        ApplePhotosSection(title: "Detail", systemImage: "triangle.righthalf.filled", isActive: active, isExpanded: bindingForPanel("detail"), onToggleExpand: { togglePanel("detail") }, onReset: { store.recipe.gc.detail = RenderEdit.GcDetail(); store.renderPreview() }, onToggleActive: { store.recipe.gc.detail.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Texture", value: $store.recipe.gc.detail.texture, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Clarity", value: $store.recipe.gc.detail.clarity, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Structure", value: $store.recipe.gc.detail.structure, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Dehaze", value: $store.recipe.gc.detail.dehaze, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcCurvesSection: some View {
        let p = store.recipe.gc.curves.parametric
        let active = store.recipe.gc.curves.enabled && (abs(p.highlights) > 0.004 || abs(p.lights) > 0.004 || abs(p.darks) > 0.004 || abs(p.shadows) > 0.004)
        ApplePhotosSection(title: "Parametric Curve", systemImage: "point.topleft.down.curvedto.point.bottomright.up", isActive: active, isExpanded: bindingForPanel("curves"), onToggleExpand: { togglePanel("curves") }, onReset: { store.recipe.gc.curves = RenderEdit.GcCurves(); store.renderPreview() }, onToggleActive: { store.recipe.gc.curves.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Highlights", value: $store.recipe.gc.curves.parametric.highlights, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Lights", value: $store.recipe.gc.curves.parametric.lights, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Darks", value: $store.recipe.gc.curves.parametric.darks, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Shadows", value: $store.recipe.gc.curves.parametric.shadows, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcColorSection: some View {
        let c = store.recipe.gc.color
        let active = c.enabled && (abs(c.saturation) > 0.004 || abs(c.vibrance) > 0.004 || abs(store.recipe.gc.tint.amount) > 0.004)
        ApplePhotosSection(title: "Color & Tint", systemImage: "paintpalette", isActive: active, isExpanded: bindingForPanel("color"), onToggleExpand: { togglePanel("color") }, onReset: { store.recipe.gc.color = RenderEdit.GcColor(); store.recipe.gc.tint = RenderEdit.GcTint(); store.renderPreview() }, onToggleActive: { store.recipe.gc.color.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Saturation", value: $store.recipe.gc.color.saturation, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Vibrance", value: $store.recipe.gc.color.vibrance, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Tint Hue", value: $store.recipe.gc.tint.hue, range: 0...360, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Tint Amount", value: $store.recipe.gc.tint.amount, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcMixerSection: some View {
        let m = store.recipe.gc.mixer
        let active = m.enabled && (m.hue.contains { abs($0) > 0.1 } || m.saturation.contains { abs($0) > 0.004 } || m.luminance.contains { abs($0) > 0.004 })
        let bands = ["Red", "Org", "Yel", "Grn", "Aqu", "Blu", "Pur", "Mag"]
        ApplePhotosSection(title: "Color Mixer", systemImage: "slider.horizontal.below.rectangle", isActive: active, isExpanded: bindingForPanel("mixer"), onToggleExpand: { togglePanel("mixer") }, onReset: { store.recipe.gc.mixer = RenderEdit.GcMixer(); store.renderPreview() }, onToggleActive: { store.recipe.gc.mixer.enabled.toggle(); store.renderPreview() }) {
            Picker("Band", selection: $mixerBand) { ForEach(0..<8, id: \.self) { i in Text(bands[i]).tag(i) } }.pickerStyle(.segmented).controlSize(.mini)
            ApplePhotosGraySlider(title: "Hue", value: $store.recipe.gc.mixer.hue[mixerBand], range: -45...45, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Saturation", value: $store.recipe.gc.mixer.saturation[mixerBand], range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Luminance", value: $store.recipe.gc.mixer.luminance[mixerBand], range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }
        @ViewBuilder private var gcGradingSection: some View {
        let g = store.recipe.gc.grading
        let active = g.enabled && (g.shadows.saturation > 0.004 || g.midtones.saturation > 0.004 || g.highlights.saturation > 0.004)
        ApplePhotosSection(title: "Color Grading", systemImage: "circle.hexagongrid", isActive: active, isExpanded: bindingForPanel("grading"), onToggleExpand: { togglePanel("grading") }, onReset: { store.recipe.gc.grading = RenderEdit.GcGrading(); store.renderPreview() }, onToggleActive: { store.recipe.gc.grading.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Shadows Hue", value: $store.recipe.gc.grading.shadows.hue, range: 0...360, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Shadows Sat", value: $store.recipe.gc.grading.shadows.saturation, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Midtones Hue", value: $store.recipe.gc.grading.midtones.hue, range: 0...360, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Midtones Sat", value: $store.recipe.gc.grading.midtones.saturation, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Highlights Hue", value: $store.recipe.gc.grading.highlights.hue, range: 0...360, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Highlights Sat", value: $store.recipe.gc.grading.highlights.saturation, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Balance", value: $store.recipe.gc.grading.balance, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcBWSection: some View {
        let bw = store.recipe.gc.bw
        let names = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
        ApplePhotosSection(title: "Black & White", systemImage: "circle.lefthalf.filled", isActive: bw.enabled, isExpanded: bindingForPanel("bw"), onToggleExpand: { togglePanel("bw") }, onReset: { store.recipe.gc.bw = RenderEdit.GcBlackWhite(); store.renderPreview() }, onToggleActive: { store.recipe.gc.bw.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Strength", value: $store.recipe.gc.bw.strength, range: 0...3, defaultValue: 1.0, onInteractive: { store.recipe.gc.bw.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ForEach(0..<8, id: \.self) { i in ApplePhotosGraySlider(title: names[i], value: $store.recipe.gc.bw.weights[i], range: -1...1, defaultValue: 0, onInteractive: { store.recipe.gc.bw.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() } }
        }
    }

    @ViewBuilder private var gcGeometrySection: some View {
        let g = store.recipe.gc.geometry
        let active = abs(g.angle) > 0.05 || abs(g.vertical) > 0.05 || abs(g.horizontal) > 0.05 || abs(g.stretch) > 0.05 || abs(g.shear) > 0.05 || g.flip || g.turns != 0
        ApplePhotosSection(title: "Geometry", systemImage: "crop.rotate", isActive: active, isExpanded: bindingForPanel("geometry"), onToggleExpand: { togglePanel("geometry") }, onReset: { store.recipe.gc.geometry = RenderEdit.GcGeometry(); store.renderPreview() }, onToggleActive: { store.recipe.gc.geometry = RenderEdit.GcGeometry(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Straighten", value: $store.recipe.gc.geometry.angle, range: -45...45, defaultValue: 0, onInteractive: { store.recipe.straightenAngle = store.recipe.gc.geometry.angle; store.renderPreview(isInteractive: true) }) { store.recipe.straightenAngle = store.recipe.gc.geometry.angle; store.renderPreview() }
            ApplePhotosGraySlider(title: "Vertical", value: $store.recipe.gc.geometry.vertical, range: -40...40, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Horizontal", value: $store.recipe.gc.geometry.horizontal, range: -40...40, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Stretch", value: $store.recipe.gc.geometry.stretch, range: -140...140, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Shear", value: $store.recipe.gc.geometry.shear, range: -20...20, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }
        @ViewBuilder private var gcLensSection: some View {
        let l = store.recipe.gc.lens
        let hasActiveLens = l.enabled && (l.distortion || l.chromatic_aberration || l.vignetting || abs(l.manual) > 0.001 || abs(l.ca_red) > 0.0001 || abs(l.ca_blue) > 0.0001 || l.defringe)
        ApplePhotosSection(title: "Lens Correction", systemImage: "camera.metering.center.weighted", isActive: hasActiveLens, isExpanded: bindingForPanel("lens"), onToggleExpand: { togglePanel("lens") }, onReset: { store.recipe.gc.lens = RenderEdit.GcLens(); store.renderPreview() }, onToggleActive: {
            if hasActiveLens {
                store.recipe.gc.lens.enabled.toggle()
            } else {
                store.recipe.gc.lens.enabled = true
                store.recipe.gc.lens.profile = true
                store.recipe.gc.lens.distortion = true
                store.recipe.gc.lens.chromatic_aberration = true
                store.recipe.gc.lens.vignetting = true
            }
            store.renderPreview()
        }) {
            let exifLens = store.exifInfo.lens
            let autoMatched = LensCatalog.shared.matchExifLens(exifLens)
            let activeLensLabel = store.recipe.gc.lens.chosen?.database ?? store.recipe.gc.lens.chosen?.lcp ?? autoMatched?.displayName ?? (exifLens == "—" || exifLens.isEmpty ? "No Lens Detected" : exifLens)
            let hasProfileMatch = (store.recipe.gc.lens.chosen?.database != nil || store.recipe.gc.lens.chosen?.lcp != nil || autoMatched != nil)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    Image(systemName: hasProfileMatch ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.system(size: 10)).foregroundColor(hasProfileMatch ? .green : .orange)
                    Text(store.recipe.gc.lens.chosen != nil ? "Selected Lens:" : "Detected Lens:")
                        .font(.system(size: 9.5, weight: .semibold)).foregroundColor(.secondary)
                    Spacer()
                    if store.recipe.gc.lens.chosen != nil {
                        Button("Auto") { store.recipe.gc.lens.chosen = nil; store.renderPreview() }.font(.system(size: 9.5)).buttonStyle(.bordered).controlSize(.mini)
                    }
                }
                Text(activeLensLabel).font(.system(size: 10.5, weight: .medium)).foregroundColor(.white).lineLimit(2)
                Button(action: { showLensPickerSheet = true }) {
                    HStack { Image(systemName: "camera.filters"); Text("Choose Lens Profile (\(LensCatalog.shared.entries.count))..."); Spacer(); Image(systemName: "chevron.right").font(.system(size: 9)) }
                        .font(.system(size: 10.5, weight: .medium)).padding(.horizontal, 8).padding(.vertical, 5).background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
                }.buttonStyle(.plain)

            }.padding(6).background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 8) {
                Toggle("Distortion", isOn: $store.recipe.gc.lens.distortion).font(.system(size: 10)).onChange(of: store.recipe.gc.lens.distortion) { _, v in if v { store.recipe.gc.lens.enabled = true; store.recipe.gc.lens.profile = true }; store.renderPreview() }
                Toggle("CA", isOn: $store.recipe.gc.lens.chromatic_aberration).font(.system(size: 10)).onChange(of: store.recipe.gc.lens.chromatic_aberration) { _, v in if v { store.recipe.gc.lens.enabled = true; store.recipe.gc.lens.profile = true }; store.renderPreview() }
                Toggle("Vignette", isOn: $store.recipe.gc.lens.vignetting).font(.system(size: 10)).onChange(of: store.recipe.gc.lens.vignetting) { _, v in if v { store.recipe.gc.lens.enabled = true; store.recipe.gc.lens.profile = true }; store.renderPreview() }
            }
            ApplePhotosGraySlider(title: "Manual Distortion", value: $store.recipe.gc.lens.manual, range: -1...1, defaultValue: 0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "CA Red", value: $store.recipe.gc.lens.ca_red, range: -0.05...0.05, defaultValue: 0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "CA Blue", value: $store.recipe.gc.lens.ca_blue, range: -0.05...0.05, defaultValue: 0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            HStack(spacing: 10) {
                Toggle("Auto Scale", isOn: $store.recipe.gc.lens.auto_scale).font(.system(size: 10)).onChange(of: store.recipe.gc.lens.auto_scale) { _, _ in store.renderPreview() }
                Toggle("Defringe", isOn: $store.recipe.gc.lens.defringe).font(.system(size: 10)).onChange(of: store.recipe.gc.lens.defringe) { _, v in if v { store.recipe.gc.lens.enabled = true }; store.renderPreview() }
            }
            if l.defringe {
                ApplePhotosGraySlider(title: "Defringe Radius", value: $store.recipe.gc.lens.defringe_radius, range: 0.5...8.0, defaultValue: 2.0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                ApplePhotosGraySlider(title: "Defringe Threshold", value: $store.recipe.gc.lens.defringe_threshold, range: 1...50, defaultValue: 13.0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                ApplePhotosGraySlider(title: "Purple Amount", value: $store.recipe.gc.lens.defringe_purple_amount, range: 0...2.0, defaultValue: 1.0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                ApplePhotosGraySlider(title: "Green Amount", value: $store.recipe.gc.lens.defringe_green_amount, range: 0...2.0, defaultValue: 1.0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            }
            if !l.auto_scale {
                ApplePhotosGraySlider(title: "Scale", value: $store.recipe.gc.lens.scale, range: 0.8...1.3, defaultValue: 1.0, onInteractive: { store.recipe.gc.lens.enabled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            }
        }
    }

    @ViewBuilder private var gcVignetteSection: some View {
        let v = store.recipe.gc.vignette
        ApplePhotosSection(title: "Vignette", systemImage: "camera.aperture", isActive: v.enabled && abs(v.amount) > 0.004, isExpanded: bindingForPanel("vignette"), onToggleExpand: { togglePanel("vignette") }, onReset: { store.recipe.gc.vignette = RenderEdit.GcVignette(); store.renderPreview() }, onToggleActive: { store.recipe.gc.vignette.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Amount", value: $store.recipe.gc.vignette.amount, range: -3...3, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Midpoint", value: $store.recipe.gc.vignette.midpoint, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Feather", value: $store.recipe.gc.vignette.feather, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Roundness", value: $store.recipe.gc.vignette.roundness, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcGrainSection: some View {
        let gr = store.recipe.gc.grain
        ApplePhotosSection(title: "Film Grain", systemImage: "aqi.medium", isActive: gr.enabled && gr.amount > 0.004, isExpanded: bindingForPanel("grain"), onToggleExpand: { togglePanel("grain") }, onReset: { store.recipe.gc.grain = RenderEdit.GcGrain(); store.renderPreview() }, onToggleActive: { store.recipe.gc.grain.enabled.toggle(); store.renderPreview() }) {
            Picker("Grain Kind", selection: $store.recipe.gc.grain.kind) { Text("Cubic").tag("cubic"); Text("Tabular").tag("tabular") }.pickerStyle(.segmented).controlSize(.mini).onChange(of: store.recipe.gc.grain.kind) { _, _ in store.renderPreview() }
            ApplePhotosGraySlider(title: "Amount", value: $store.recipe.gc.grain.amount, range: 0...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Size", value: $store.recipe.gc.grain.size, range: 0.1...2.0, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Roughness", value: $store.recipe.gc.grain.roughness, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
        }
    }

    @ViewBuilder private var gcDenoiseSection: some View {
        let n = store.recipe.gc.noise
        let isAIOn = n.learned == "fast" || n.learned == "balanced" || n.learned == "best"
        let isClassicOn = n.learned == "classic"
        ApplePhotosSection(title: "Noise Reduction", systemImage: "sparkles", isActive: n.enabled && (isAIOn || isClassicOn || n.profiled), isExpanded: bindingForPanel("denoise"), onToggleExpand: { togglePanel("denoise") }, onReset: {
            store.recipe.gc.noise = RenderEdit.GcNoise()
            store.recipe.denoise = 0; store.recipe.colorDenoise = 0.5
            store.recipe.waveletLuma = 0; store.recipe.waveletChroma = 0
            store.recipe.gc.demosaic = "amaze-vng4"; store.renderPreview()
        }, onToggleActive: { store.recipe.gc.noise.enabled.toggle(); store.renderPreview() }) {
            if let prog = store.gcDenoiseProgress {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(store.gcDenoiseLabel).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.orange)
                        Spacer()
                        Text("\(Int((prog * 100).rounded()))%").font(.system(size: 9.5, weight: .bold, design: .monospaced)).foregroundColor(.orange)
                    }
                    ProgressView(value: prog, total: 1.0).tint(.orange).controlSize(.small)
                }.padding(6).background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
            }
            if isAIOn {
                let dId = n.learned == "fast" ? "greycard-denoise-fast-v19" : (n.learned == "best" ? "greycard-denoise-best-v20" : "greycard-denoise-balanced-v15")
                let installed = store.gcModelStatus[dId] ?? RenderBridge.shared.isModelInstalled(dId)
                if !installed {
                    HStack(spacing: 6) {
                        Text("AI model not downloaded").font(.system(size: 10)).foregroundColor(.orange)
                        Spacer()
                        if store.gcDownloadingModels.contains(dId) { ProgressView().controlSize(.mini) }
                        else { Button("Download Model") { store.downloadGcModel(dId, label: "AI Noise Reduction") }.controlSize(.mini).buttonStyle(.borderedProminent).tint(.orange) }
                    }.padding(.vertical, 2)
                }
            }
            Picker("Denoise Mode", selection: $store.recipe.gc.noise.learned) {
                Text("None").tag("off"); Text("Classic").tag("classic"); Text("Light").tag("fast"); Text("Natural").tag("balanced"); Text("Studio AI").tag("best")
            }.pickerStyle(.menu).controlSize(.mini).onChange(of: store.recipe.gc.noise.learned) { _, tier in
                if tier == "classic" {
                    // No model download / no AI pass — use the engine's classic NR + wavelet path.
                    store.recipe.gc.noise.enabled = true
                    store.renderPreview()
                } else if tier != "off" {
                    store.recipe.gc.noise.enabled = true
                    let lbl = tier == "best" ? "Studio AI" : (tier == "balanced" ? "Natural" : "Light")
                    store.triggerGcDenoiseWithProgress(tierLabel: lbl)
                } else {
                    store.renderPreview()
                }
            }
            if isAIOn {
                ApplePhotosGraySlider(title: "Luminance (Grain)", value: $store.recipe.gc.noise.learned_strength, range: 0...1.5, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.triggerGcDenoiseWithProgress(tierLabel: "AI") }
                ApplePhotosGraySlider(title: "Color Noise", value: $store.recipe.gc.noise.learned_chroma_strength, range: 0...1.5, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.triggerGcDenoiseWithProgress(tierLabel: "AI") }
            }
            if isClassicOn {
                Divider().opacity(0.25)
                Text("Classic · no AI model").font(.system(size: 9.5, weight: .semibold)).foregroundColor(.secondary)
                ApplePhotosGraySlider(title: "Luminance", value: $store.recipe.denoise, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                ApplePhotosGraySlider(title: "Color Noise", value: $store.recipe.colorDenoise, range: 0...1, defaultValue: 0.5, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                ApplePhotosGraySlider(title: "Wavelet Luma", value: $store.recipe.waveletLuma, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                ApplePhotosGraySlider(title: "Wavelet Chroma", value: $store.recipe.waveletChroma, range: 0...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            }
            Divider().opacity(0.25)
            HStack {
                Text("RAW Sensor & Detail").font(.system(size: 9.5, weight: .semibold)).foregroundColor(.secondary)
                Spacer()
                Picker("", selection: $store.recipe.gc.demosaic) {
                    Text("Standard (AMaZE)").tag("amaze-vng4"); Text("Fine Detail (RCD)").tag("rcd-vng4"); Text("Fuji X-Trans").tag("markesteijn-3")
                }.labelsHidden().pickerStyle(.menu).controlSize(.mini).onChange(of: store.recipe.gc.demosaic) { _, _ in store.renderPreview() }
            }
            Toggle("Camera ISO Profile", isOn: $store.recipe.gc.noise.profiled).font(.system(size: 10.5)).onChange(of: store.recipe.gc.noise.profiled) { _, v in if v { store.recipe.gc.noise.enabled = true }; store.renderPreview() }
            if n.profiled {
                ApplePhotosGraySlider(title: "ISO Profile Strength", value: $store.recipe.gc.noise.strength, range: 0.1...3.0, defaultValue: 1.5, onInteractive: { store.recipe.gc.noise.profiled = true; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            }
        }
    }

    @ViewBuilder private var gcAIMasksSection: some View {
        let masks = store.recipe.gc.adjustments
        ApplePhotosSection(title: "AI Masks", systemImage: "person.crop.rectangle", isActive: !masks.isEmpty, isExpanded: bindingForPanel("aimasks"), onToggleExpand: { togglePanel("aimasks") }, onReset: { store.recipe.gc.adjustments.removeAll(); store.selectedGcMaskID = nil; store.gcObjectMaskOverlay = nil; if store.activeBrushTool == 4 { store.activeBrushTool = 0 }; store.renderPreview() }) {
            let reqM: [(String, String)] = [("birefnet-lite-2024-fp16-webgpu", "Subject/BG"), ("eomt-s-coco-panoptic-640", "Sky/Landscape"), ("sam2.1-hiera-small-fp32", "Object"), ("sam3-fp16-top16-1", "People/Face"), ("da3-metric-large-1", "Depth")]
            if let miss = reqM.first(where: { !(store.gcModelStatus[$0.0] ?? false) }) {
                HStack(spacing: 6) {
                    Text("Missing \(miss.1) model").font(.system(size: 10)).foregroundColor(.orange)
                    Spacer()
                    if store.gcDownloadingModels.contains(miss.0) { ProgressView().controlSize(.mini) }
                    else { Button("Download Model") { store.downloadGcModel(miss.0, label: miss.1) }.controlSize(.mini).buttonStyle(.borderedProminent).tint(.orange) }
                }.padding(.vertical, 2)
            }
            HStack(spacing: 4) {
                Button("Subject") { store.addGcAIMask(kind: "subject", label: "Subject") }.controlSize(.mini)
                Button("Background") { store.addGcAIMask(kind: "background", label: "Background") }.controlSize(.mini)
                Button("Sky") { store.addGcAIMask(kind: "sky", label: "Sky") }.controlSize(.mini)
                Button("Object") { store.addGcAIMask(kind: "object", label: "Object") }.controlSize(.mini)
            }.buttonStyle(.bordered).tint(.orange)
            HStack(spacing: 4) {
                Menu("People & Face") {
                    Button("Whole Person") { store.addGcAIMask(kind: "part", label: "Person", phrase: "person", route: "whole") }
                    Button("Face") { store.addGcAIMask(kind: "part", label: "Face", phrase: "face", route: "whole") }
                    Button("Facial Skin") { store.addGcAIMask(kind: "part", label: "Facial Skin", phrase: "facial skin", route: "whole") }
                    Button("Eyes") { store.addGcAIMask(kind: "part", label: "Eyes", phrase: "eyes", route: "whole") }
                    Button("Iris") { store.addGcAIMask(kind: "part", label: "Iris", phrase: "iris of the eye", route: "eye") }
                    Button("Lips") { store.addGcAIMask(kind: "part", label: "Lips", phrase: "lips", route: "mouth") }
                    Button("Teeth") { store.addGcAIMask(kind: "part", label: "Teeth", phrase: "teeth", route: "mouth") }
                    Button("Hair") { store.addGcAIMask(kind: "part", label: "Hair", phrase: "hair", route: "whole") }
                    Button("Skin (Body)") { store.addGcAIMask(kind: "part", label: "Skin", phrase: "skin", route: "whole") }
                    Button("Clothing") { store.addGcAIMask(kind: "part", label: "Clothing", phrase: "clothing", route: "whole") }
                }.controlSize(.mini)
                Menu("Landscape & Depth") {
                    Button("Water") { store.addGcAIMask(kind: "landscape", label: "Water", group: "water") }
                    Button("Foliage") { store.addGcAIMask(kind: "landscape", label: "Foliage", group: "foliage") }
                    Button("Mountain") { store.addGcAIMask(kind: "landscape", label: "Mountain", group: "mountain") }
                    Button("Building") { store.addGcAIMask(kind: "landscape", label: "Building", group: "building") }
                    Button("Depth Range") { store.addGcAIMask(kind: "depth", label: "Depth") }
                }.controlSize(.mini)
            }
            ForEach(Array(masks.enumerated()), id: \.element.id) { idx, m in
                let isSel = (store.selectedGcMaskID ?? masks.first?.id) == m.id
                let shapeKind = m.mask.components.first?.shape.kind ?? ""
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Button(action: {
                            store.selectedGcMaskID = m.id
                            if store.activeBrushTool == 4 && shapeKind != "object" && shapeKind != "sky" { store.activeBrushTool = 0 }
                        }) {
                            HStack(spacing: 4) { Circle().fill(isSel ? Color.orange : Color.white.opacity(0.3)).frame(width: 6, height: 6); Text(m.name).font(.system(size: 11, weight: .semibold)).foregroundColor(.white) }
                        }.buttonStyle(.plain)
                        Spacer()
                        Toggle("", isOn: $store.recipe.gc.adjustments[idx].enabled).labelsHidden().controlSize(.mini).onChange(of: store.recipe.gc.adjustments[idx].enabled) { _, _ in store.renderPreview() }
                        Button(action: {
                            if store.selectedGcMaskID == m.id { store.selectedGcMaskID = nil; store.gcObjectMaskOverlay = nil; if store.activeBrushTool == 4 { store.activeBrushTool = 0 } }
                            store.recipe.gc.adjustments.remove(at: idx)
                            store.renderPreview()
                        }) { Image(systemName: "trash").font(.system(size: 10)).foregroundColor(.secondary) }.buttonStyle(.plain)
                    }
                    if isSel {
                        HStack(spacing: 6) {
                            Toggle("Invert", isOn: $store.recipe.gc.adjustments[idx].mask.invert).font(.system(size: 10)).onChange(of: store.recipe.gc.adjustments[idx].mask.invert) { _, _ in store.renderPreview() }
                            if shapeKind == "object" || shapeKind == "sky" {
                                Button(store.activeBrushTool == 4 ? "Done Picking" : (shapeKind == "object" ? "Pick Object" : "Refine Sky")) {
                                    store.selectedGcMaskID = m.id
                                    store.activeBrushTool = (store.activeBrushTool == 4 ? 0 : 4)
                                }.controlSize(.mini).buttonStyle(.borderedProminent).tint(.orange)
                                if let picks = m.mask.components.first?.shape.picks, !picks.isEmpty {
                                    Button("Clear (\(picks.count))") { store.clearGcMaskPicks(for: m.id) }.controlSize(.mini).buttonStyle(.bordered)
                                }
                            }
                        }
                        if shapeKind == "depth" && !m.mask.components.isEmpty {
                            let nearB = Binding<Double>(get: { store.recipe.gc.adjustments[idx].mask.components[0].shape.near ?? 0.0 }, set: { store.recipe.gc.adjustments[idx].mask.components[0].shape.near = $0 })
                            let farB = Binding<Double>(get: { store.recipe.gc.adjustments[idx].mask.components[0].shape.far ?? 0.35 }, set: { store.recipe.gc.adjustments[idx].mask.components[0].shape.far = $0 })
                            let nfB = Binding<Double>(get: { store.recipe.gc.adjustments[idx].mask.components[0].shape.near_feather ?? 0.0 }, set: { store.recipe.gc.adjustments[idx].mask.components[0].shape.near_feather = $0 })
                            let ffB = Binding<Double>(get: { store.recipe.gc.adjustments[idx].mask.components[0].shape.far_feather ?? 0.1 }, set: { store.recipe.gc.adjustments[idx].mask.components[0].shape.far_feather = $0 })
                            ApplePhotosGraySlider(title: "Near", value: nearB, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Far", value: farB, range: 0...1, defaultValue: 0.35, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Near Feather", value: nfB, range: 0...0.5, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                            ApplePhotosGraySlider(title: "Far Feather", value: ffB, range: 0...0.5, defaultValue: 0.1, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        }
                        ApplePhotosGraySlider(title: "Opacity", value: $store.recipe.gc.adjustments[idx].opacity, range: 0...1, defaultValue: 1.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Refine Edge", value: $store.recipe.gc.adjustments[idx].mask.refine, range: 0...1, defaultValue: 0.0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Exposure", value: $store.recipe.gc.adjustments[idx].look.light.exposure, range: -4...4, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Highlights", value: $store.recipe.gc.adjustments[idx].look.light.tone.highlights, range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Shadows", value: $store.recipe.gc.adjustments[idx].look.light.tone.shadows, range: -2...2, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Clarity", value: $store.recipe.gc.adjustments[idx].look.detail.clarity, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Dehaze", value: $store.recipe.gc.adjustments[idx].look.detail.dehaze, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                        ApplePhotosGraySlider(title: "Saturation", value: $store.recipe.gc.adjustments[idx].look.color.saturation, range: -1...1, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
                    }
                }.padding(6).background(Color.white.opacity(isSel ? 0.08 : 0.03), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    @ViewBuilder private var gcGenerativeRemoveSection: some View {
        let patches = store.recipe.gc.retouch.patches
        ApplePhotosSection(title: "Generative Remove", systemImage: "wand.and.stars", isActive: store.recipe.gc.retouch.enabled && !patches.isEmpty, isExpanded: bindingForPanel("gcremove"), onToggleExpand: { togglePanel("gcremove") }, onReset: { store.recipe.gc.retouch.patches.removeAll(); store.activeBrushTool = 0; store.renderPreview() }, onToggleActive: { store.recipe.gc.retouch.enabled.toggle(); store.renderPreview() }) {
            let rId = store.gcRemoveMode == 1 ? "rorem-mixed-fast-fp16" : (store.gcRemoveMode == 2 ? "big-lama-dynamic-fp32" : "rorem-mixed-fp16")
            if !(store.gcModelStatus[rId] ?? false) {
                HStack(spacing: 6) {
                    Text("Remove model missing").font(.system(size: 10)).foregroundColor(.orange)
                    Spacer()
                    if store.gcDownloadingModels.contains(rId) { ProgressView().controlSize(.mini) }
                    else { Button("Download Model") { store.downloadGcModel(rId, label: "Generative Remove") }.controlSize(.mini).buttonStyle(.borderedProminent).tint(.orange) }
                }.padding(.vertical, 2)
            }
            Picker("Engine", selection: $store.gcRemoveMode) {
                Text("Gen Remove").tag(0); Text("Gen Fast").tag(1); Text("Patch (LaMa)").tag(2)
            }.pickerStyle(.segmented).controlSize(.mini)
            HStack(spacing: 6) {
                Button(action: { store.activeBrushTool = (store.activeBrushTool == 3 ? 0 : 3) }) {
                    Label(store.activeBrushTool == 3 ? "Stop Brush" : "Paint Remove", systemImage: "paintbrush.pointed.fill")
                }.buttonStyle(.borderedProminent).tint(store.activeBrushTool == 3 ? .orange : .gray).controlSize(.mini)
                Button(action: { store.autoDetectDust() }) {
                    Label("Auto Dust", systemImage: "wand.and.stars")
                }.buttonStyle(.bordered).tint(.orange).controlSize(.mini)
                if !patches.isEmpty { Button("Undo") { store.recipe.gc.retouch.patches.removeLast(); if !store.recipe.spots.isEmpty { store.recipe.spots.removeLast() }; store.renderPreview() }.controlSize(.mini) }
            }
            ApplePhotosGraySlider(title: "Dust Sensitivity", value: $store.dustSensitivity, range: 0.1...1.0, defaultValue: 0.65, onInteractive: {}) {}
            ApplePhotosGraySlider(title: "Brush Size", value: $store.brushRadius, range: 0.005...0.15, defaultValue: 0.03, onInteractive: {}) {}
            ForEach(Array(patches.enumerated()), id: \.element.id) { idx, pt in
                HStack(spacing: 6) {
                    Text("Fill #\(pt.id) (\(pt.remove ? (pt.fast ? "Fast" : "RORem") : "LaMa"))").font(.system(size: 10))
                    Spacer()
                    Button(action: { store.recipe.gc.retouch.patches[idx].seed &+= 1; store.renderPreview() }) { Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 10)) }.buttonStyle(.plain)
                    Button(action: { store.recipe.gc.retouch.patches.remove(at: idx); store.renderPreview() }) { Image(systemName: "xmark.circle").font(.system(size: 10)).foregroundColor(.secondary) }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder private var gcAIModelsSection: some View {
        let items: [(id: String, name: String, size: String)] = [
            ("birefnet-lite-2024-fp16-webgpu", "Subject & Background AI", "114 MB"),
            ("eomt-s-coco-panoptic-640", "Sky & Landscape AI", "96 MB"),
            ("sam2.1-hiera-small-fp32", "Object Selection (SAM 2.1)", "184 MB"),
            ("sam3-fp16-top16-1", "People & Face AI (SAM 3)", "1.0 GB"),
            ("da3-metric-large-1", "Depth Range AI", "1.3 GB"),
            ("greycard-denoise-fast-v19", "AI Denoise Fast", "5 MB"),
            ("greycard-denoise-balanced-v15", "AI Denoise Balanced", "9 MB"),
            ("greycard-denoise-best-v20", "AI Denoise Best", "20 MB"),
            ("big-lama-dynamic-fp32", "Patch Fill Eraser (LaMa)", "209 MB"),
            ("rorem-mixed-fp16", "Generative Remove (RORem)", "5.5 GB")
        ]
        ApplePhotosSection(title: "AI Models (Local)", systemImage: "arrow.down.circle", isActive: !store.gcModelStatus.values.filter({ $0 }).isEmpty, isExpanded: bindingForPanel("aimodels"), onToggleExpand: { togglePanel("aimodels"); store.refreshGcModelsStatus() }) {
            Button(action: { NotificationCenter.default.post(name: Notification.Name("OpenAIModelsSheet"), object: nil) }) { Label("Open AI Models Manager...", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }.buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
            ForEach(items, id: \.id) { item in
                let installed = store.gcModelStatus[item.id] ?? false
                let busy = store.gcDownloadingModels.contains(item.id)
                HStack(spacing: 6) {
                    Image(systemName: installed ? "checkmark.circle.fill" : "circle.dashed").font(.system(size: 10)).foregroundColor(installed ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) { Text(item.name).font(.system(size: 10.5, weight: .medium)).lineLimit(1); Text(item.size).font(.system(size: 9)).foregroundColor(.secondary) }
                    Spacer()
                    if busy { ProgressView().controlSize(.mini) }
                    else if !installed { Button("Download") { store.downloadGcModel(item.id, label: item.name) }.buttonStyle(.bordered).tint(.orange).controlSize(.mini) }
                    else { Text("Ready").font(.system(size: 9.5, weight: .semibold)).foregroundColor(.green) }
                }
            }
        }.onAppear { store.histogramPanelVisible = true; store.requestHistogramRefresh(); store.refreshGcModelsStatus() }
    }

    @ViewBuilder private var gcSharpenSection: some View {
        let sh = store.recipe.gc.sharpen
        ApplePhotosSection(title: "Sharpen", systemImage: "wand.and.rays", isActive: sh.enabled, isExpanded: bindingForPanel("sharpen"), onToggleExpand: { togglePanel("sharpen") }, onReset: { store.recipe.gc.sharpen = RenderEdit.GcSharpen(); store.recipe.gc.output_sharpen = RenderEdit.GcOutputSharpen(); store.renderPreview() }, onToggleActive: { store.recipe.gc.sharpen.enabled.toggle(); store.renderPreview() }) {
            ApplePhotosGraySlider(title: "Capture Radius", value: $store.recipe.gc.sharpen.radius, range: 0.3...2.0, defaultValue: 0.75, onInteractive: { store.recipe.gc.sharpen.auto_radius = false; store.renderPreview(isInteractive: true) }) { store.renderPreview() }
            ApplePhotosGraySlider(title: "Output Sharpen", value: $store.recipe.gc.output_sharpen.amount, range: 0...2.0, defaultValue: 0, onInteractive: { store.renderPreview(isInteractive: true) }) { store.renderPreview() }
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
